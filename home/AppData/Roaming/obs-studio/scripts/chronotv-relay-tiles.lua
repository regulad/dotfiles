-- ChronoTV relay tiles
--
-- Shows every stream on an srtrelay as a ChronoTV Receiver, tiled in one
-- scene. The receivers keep the streams in step themselves, by their stamps,
-- on ChronoTV's frame grid, under its clock slide; this script only finds the
-- streams, adds and removes receivers, and lays them out.
--
-- Everything runs on OBS's UI thread, from a Win32 timer, never from obslua's
-- timer_add, which runs inside a libobs tick callback on OBS's graphics thread
-- (lua_tick in shared/obs-scripting/obs-scripting-lua.c, OBS 33.0.0). There:
--   * starting curl takes 2 to 7 ms of a 16.7 ms frame at 59.94 fps;
--   * a receiver's create() adds a tick callback of its own
--     (receiver_source.rs in ChronoTV) to the list that libobs is going
--     through on that same thread (tick_sources in libobs/obs-video.c,
--     obs_add_tick_callback in libobs/obs.c), so another tick callback misses
--     that frame.
-- The UI thread is where OBS's frontend creates sources itself. Each of this
-- script's callbacks runs there, which is what keeps its Lua state from being
-- entered from two threads at once: don't give it a timer_add or a
-- script_tick.
--
-- The Win32 timer only signals a libobs signal handler of the script's own,
-- whose callback does the work. OBS calls that callback as it calls each of
-- the script's callbacks, under the script's lock and with the thread-local
-- that obslua's script_log and print read (current_lua_script, set by
-- lock_callback in shared/obs-scripting/obs-scripting-lua.h). Called straight
-- from the timer, script_log dereferenced it as NULL, and Windows swallowed
-- the access violation, as it does any exception in a TimerProc
-- (UOI_TIMERPROC_EXCEPTION_SUPPRESSION), so OBS went on with the script
-- broken.
--
-- The relay is asked for its streams (GET /streams, srtrelay's api/server.go)
-- by Windows' own curl, started as a process of its own, with no window and
-- no inherited handles, so that it holds none of OBS's sockets
-- (https://github.com/obsproject/obs-studio/issues/13506). Each tick only asks
-- whether it has exited.
--
-- Windows only: it calls Win32 through LuaJIT's FFI.

obs = obslua
local ffi = require("ffi")

local RECEIVER_ID = "chronotv_receiver"
-- The private setting that marks a receiver as one of this script's tiles,
-- holding its stream's name. libobs saves it with the source.
local MARK = "chronotv_relay_tiles_stream"
-- What a tile's source is named after its stream's name.
local NAME_SUFFIX = " (relay)"
local TICK_MS = 250
-- How many answers in a row a stream may be missing from before its tile
-- goes, so that a sender that reconnects keeps its tile.
local GRACE_POLLS = 3
local CURL_MAX_TIME_S = 2
-- srtrelay's default SRT port (its README's examples).
local DEFAULT_SRT_PORT = 1337
-- The largest answer read from the relay.
local MAX_BODY = 4 * 1024 * 1024
-- OBS_ALIGN_LEFT | OBS_ALIGN_TOP, and OBS_ALIGN_CENTER (libobs/obs-defs.h),
-- which obslua doesn't export.
local ALIGN_TOP_LEFT = 5
local ALIGN_CENTER = 0
-- Each tile's box is 16:9, whatever the canvas's shape; its stream is fitted
-- inside it.
local TILE_ASPECT_W, TILE_ASPECT_H = 16, 9

local windows = ffi.os == "Windows"
local user32

if windows then
	ffi.cdef([[
	typedef struct {
		uint32_t cb; void *reserved, *desktop, *title;
		uint32_t x, y, xsize, ysize, xchars, ychars, fill, flags;
		uint16_t show, reserved2; void *reserved3, *std_in, *std_out, *std_err;
	} STARTUPINFOW;
	typedef struct { void *process, *thread; uint32_t pid, tid; } PROCESS_INFORMATION;
	typedef void (*TIMERPROC)(void *hwnd, uint32_t msg, uintptr_t id, uint32_t time);
	int CreateProcessW(const uint16_t *app, uint16_t *cmd, void *pa, void *ta, int inherit,
		uint32_t flags, void *env, const uint16_t *cwd, STARTUPINFOW *si, PROCESS_INFORMATION *pi);
	uint32_t WaitForSingleObject(void *h, uint32_t ms);
	int GetExitCodeProcess(void *h, uint32_t *code);
	int TerminateProcess(void *h, uint32_t code);
	int CloseHandle(void *h);
	void *CreateFileW(const uint16_t *name, uint32_t access, uint32_t share, void *sa,
		uint32_t disposition, uint32_t flags, void *template_file);
	int GetFileSizeEx(void *h, int64_t *size);
	int ReadFile(void *h, void *buf, uint32_t n, uint32_t *read, void *overlapped);
	int DeleteFileW(const uint16_t *name);
	uint32_t GetTempPathW(uint32_t n, uint16_t *buf);
	uint32_t GetTempFileNameW(const uint16_t *path, const uint16_t *prefix, uint32_t unique,
		uint16_t *name);
	int MultiByteToWideChar(uint32_t cp, uint32_t flags, const char *s, int n, uint16_t *w, int wn);
	int WideCharToMultiByte(uint32_t cp, uint32_t flags, const uint16_t *w, int wn, char *s, int n,
		const char *default_char, int *used_default);
	uintptr_t SetTimer(void *hwnd, uintptr_t id, uint32_t ms, TIMERPROC proc);
	int KillTimer(void *hwnd, uintptr_t id);
	]])
	user32 = ffi.load("user32")
end

local CP_UTF8 = 65001
local CREATE_NO_WINDOW = 0x08000000
local WAIT_OBJECT_0, WAIT_TIMEOUT = 0, 0x102
local GENERIC_READ, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL = 0x80000000, 3, 0x80
local FILE_SHARE_ALL = 7
local MAX_PATH = 260

-- Settings, as script_update read them. api and srt are nil where they're
-- missing or unusable.
local cfg = { api = nil, srt = nil, password = "", scene = "", interval_ns = 3000000000, mute = true }

local curl_path -- Windows' own curl
local out_path -- the file curl writes the relay's answer to
local job -- the running curl's process handle
local next_poll_ns = 0
local timer_id, timer_cb
-- The signal handler the timer signals. It's never destroyed: obslua connects
-- a callback to it later, on a thread of its own (defer_connect in
-- obs-scripting-lua.c), so a handler destroyed as the script unloads could be
-- used after it was freed. One is left behind for each time the script loads.
local tick_handler
local missing = {} -- stream name -> answers in a row it was missing from
local last_layout -- what the scene was last tiled for
local said = {} -- what was last logged under each key, so it's logged once

local function say_once(key, level, message)
	if said[key] ~= message then
		said[key] = message
		obs.script_log(level, message)
	end
end

local function clear(key)
	said[key] = nil
end

local function trim(s)
	return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

-- Win32 strings ------------------------------------------------------------

local function wide(s)
	local n = ffi.C.MultiByteToWideChar(CP_UTF8, 0, s, -1, nil, 0)
	local w = ffi.new("uint16_t[?]", math.max(n, 1))
	ffi.C.MultiByteToWideChar(CP_UTF8, 0, s, -1, w, n)
	return w
end

local function narrow(w)
	local n = ffi.C.WideCharToMultiByte(CP_UTF8, 0, w, -1, nil, 0, nil, nil)
	local s = ffi.new("char[?]", math.max(n, 1))
	ffi.C.WideCharToMultiByte(CP_UTF8, 0, w, -1, s, n, nil, nil)
	return ffi.string(s)
end

-- Files and processes ------------------------------------------------------

-- A new, empty file of the system's own temporary files, named by Windows.
local function make_temp_file()
	local dir = ffi.new("uint16_t[?]", MAX_PATH + 1)
	local n = ffi.C.GetTempPathW(MAX_PATH + 1, dir)
	if n == 0 or n > MAX_PATH then
		return nil
	end
	local name = ffi.new("uint16_t[?]", MAX_PATH)
	if ffi.C.GetTempFileNameW(dir, wide("ctv"), 0, name) == 0 then
		return nil
	end
	return narrow(name)
end

-- The file's contents, or nil. Read through Win32, since Lua's io.open takes
-- the ANSI code page, and a temporary folder's path can hold any character.
local function read_file(path)
	local h = ffi.C.CreateFileW(wide(path), GENERIC_READ, FILE_SHARE_ALL, nil, OPEN_EXISTING,
		FILE_ATTRIBUTE_NORMAL, nil)
	if ffi.cast("intptr_t", h) == -1 then
		return nil
	end
	local body
	local size = ffi.new("int64_t[1]")
	if ffi.C.GetFileSizeEx(h, size) ~= 0 and size[0] <= MAX_BODY then
		local n = tonumber(size[0])
		if n == 0 then
			body = ""
		else
			local buf = ffi.new("char[?]", n)
			local got = ffi.new("uint32_t[1]")
			if ffi.C.ReadFile(h, buf, n, got, nil) ~= 0 then
				body = ffi.string(buf, got[0])
			end
		end
	end
	ffi.C.CloseHandle(h)
	return body
end

-- Starts app with args, without a window, and with none of OBS's handles.
-- Returns its process handle, or nil.
local function start_process(app, args)
	local si = ffi.new("STARTUPINFOW")
	si.cb = ffi.sizeof(si)
	local pi = ffi.new("PROCESS_INFORMATION")
	local cmd = wide('"' .. app .. '" ' .. args)
	if ffi.C.CreateProcessW(wide(app), cmd, nil, nil, 0, CREATE_NO_WINDOW, nil, nil, si, pi) == 0 then
		return nil
	end
	ffi.C.CloseHandle(pi.thread)
	return pi.process
end

-- The process's exit code once it has exited, closing its handle, or nil
-- while it runs. Never waits.
local function exit_code(process)
	local wait = ffi.C.WaitForSingleObject(process, 0)
	if wait == WAIT_TIMEOUT then
		return nil
	end
	local code = ffi.new("uint32_t[1]", 0xFFFFFFFF)
	if wait ~= WAIT_OBJECT_0 or ffi.C.GetExitCodeProcess(process, code) == 0 then
		code[0] = 0xFFFFFFFF
	end
	ffi.C.CloseHandle(process)
	return tonumber(code[0])
end

local function stop_job()
	if job ~= nil then
		ffi.C.TerminateProcess(job, 1)
		ffi.C.CloseHandle(job)
		job = nil
	end
end

-- The relay --------------------------------------------------------------

-- The API's base URL, or nil where it isn't an http(s) URL.
local function api_base(text)
	local url = trim(text):gsub("/+$", "")
	if url:match('^https?://[^%s"]+$') then
		return url
	end
end

-- The relay's SRT address, host:port: as given, or the API's host on
-- srtrelay's default port. An IPv6 host keeps its brackets.
local function srt_address(api, text)
	local given = trim(text):gsub("^srt://", ""):gsub("/+$", "")
	if given ~= "" then
		return given
	end
	local host = api:match("^https?://(%[[^%]]+%])") or api:match("^https?://([^/:%?#]+)")
	if host then
		return host .. ":" .. DEFAULT_SRT_PORT
	end
end

-- Percent-encoded for a URL's query, but for the slashes that separate a
-- stream ID's parts: FFmpeg's libsrt decodes the streamid option
-- (ff_urldecode in libavformat/libsrt.c), and reads + as a space.
local function percent_encode(s)
	return (s:gsub("[^%w%-%._~/]", function(c)
		return string.format("%%%02X", c:byte())
	end))
end

-- srtrelay's stream ID for playing the stream, play/<name>/<password>, or
-- play/<name> without a password. Its static auth matches its allow list
-- against the whole stream ID as written (StreamID.Match in stream/streamid.go),
-- so the password is part of what's matched.
local function stream_url(stream)
	local streamid = "play/" .. stream
	if cfg.password ~= "" then
		streamid = streamid .. "/" .. cfg.password
	end
	return string.format("srt://%s?streamid=%s", cfg.srt, percent_encode(streamid))
end

-- The relay's stream names, sorted, or nil where the answer isn't srtrelay's
-- list. libobs parses it, and takes only an object, so it's wrapped in one.
local function parse_streams(body)
	local trimmed = trim(body)
	if trimmed == "null" then
		return {}
	end
	if not trimmed:match("^%[") then
		return nil
	end
	local data = obs.obs_data_create_from_json('{"streams":' .. trimmed .. "}")
	if data == nil then
		return nil
	end
	local array = obs.obs_data_get_array(data, "streams")
	local names
	if array ~= nil then
		names = {}
		for i = 0, obs.obs_data_array_count(array) - 1 do
			local item = obs.obs_data_array_item(array, i)
			local name = obs.obs_data_get_string(item, "name")
			if name ~= "" then
				names[#names + 1] = name
			end
			obs.obs_data_release(item)
		end
		obs.obs_data_array_release(array)
		table.sort(names)
	end
	obs.obs_data_release(data)
	return names
end

-- Tiles --------------------------------------------------------------------

-- The stream a source shows as one of this script's tiles, or nil.
local function tile_stream(source)
	if source == nil or obs.obs_source_get_unversioned_id(source) ~= RECEIVER_ID then
		return nil
	end
	local private = obs.obs_source_get_private_settings(source)
	local stream = obs.obs_data_get_string(private, MARK)
	obs.obs_data_release(private)
	if stream ~= "" then
		return stream
	end
end

-- Adds the stream's tile to the scene, making its receiver where there's
-- none. Returns its scene item, or nil.
local function add_tile(scene, stream)
	local name = stream .. NAME_SUFFIX
	local source = obs.obs_get_source_by_name(name)
	if source ~= nil and tile_stream(source) ~= stream then
		obs.obs_source_release(source)
		say_once("name:" .. stream, obs.LOG_WARNING,
			string.format('A source named "%s" already exists, so stream "%s" has no tile', name, stream))
		return nil
	end
	clear("name:" .. stream)
	if source == nil then
		local settings = obs.obs_data_create()
		obs.obs_data_set_string(settings, "url", stream_url(stream))
		source = obs.obs_source_create(RECEIVER_ID, name, settings, nil)
		obs.obs_data_release(settings)
		local private = obs.obs_source_get_private_settings(source)
		obs.obs_data_set_string(private, MARK, stream)
		obs.obs_data_release(private)
		if cfg.mute then
			obs.obs_source_set_muted(source, true)
		end
	end
	obs.script_log(obs.LOG_INFO, string.format('Tiling stream "%s" as "%s"', stream, name))
	local item = obs.obs_scene_add(scene, source)
	obs.obs_source_release(source)
	return item
end

-- Points the tile's receiver at the relay's current address for its stream.
local function aim_tile(item, stream)
	local source = obs.obs_sceneitem_get_source(item)
	local url = stream_url(stream)
	local settings = obs.obs_source_get_settings(source)
	local current = obs.obs_data_get_string(settings, "url")
	obs.obs_data_release(settings)
	if current ~= url then
		local update = obs.obs_data_create()
		obs.obs_data_set_string(update, "url", url)
		obs.obs_source_update(source, update)
		obs.obs_data_release(update)
	end
end

local function round(x)
	return math.floor(x + 0.5)
end

-- Lays the tiles out in their streams' order, in a grid of 16:9 boxes as
-- large as fit on the canvas, with as many columns as that size allows. The
-- grid is centered on the canvas, and a last row that isn't full is centered
-- in it. Each stream is fitted inside its box. Only when the tiles or the
-- canvas changed, so that a tile moved by hand stays where it was put until
-- then.
local function lay_out(tiles, changed)
	local ovi = obs.obs_video_info()
	if not obs.obs_get_video_info(ovi) then
		return
	end
	local streams = {}
	for stream in pairs(tiles) do
		streams[#streams + 1] = stream
	end
	table.sort(streams)
	local key = string.format("%dx%d|%s", ovi.base_width, ovi.base_height, table.concat(streams, "\n"))
	if not changed and key == last_layout then
		return
	end
	last_layout = key
	local n = #streams
	if n == 0 then
		return
	end
	local width, height = ovi.base_width, ovi.base_height
	local cols, rows, w = 1, 1, 0
	for c = 1, n do
		local r = math.ceil(n / c)
		local cw = math.min(width / c, height / r * TILE_ASPECT_W / TILE_ASPECT_H)
		if cw >= w - 1e-6 then
			cols, rows, w = c, r, cw
		end
	end
	local h = w * TILE_ASPECT_H / TILE_ASPECT_W
	local top = (height - rows * h) / 2
	for i, stream in ipairs(streams) do
		local col, row = (i - 1) % cols, math.floor((i - 1) / cols)
		local left = (width - math.min(cols, n - row * cols) * w) / 2
		local x0, x1 = round(left + col * w), round(left + (col + 1) * w)
		local y0, y1 = round(top + row * h), round(top + (row + 1) * h)
		local item = tiles[stream]
		local pos, bounds = obs.vec2(), obs.vec2()
		pos.x, pos.y = x0, y0
		bounds.x, bounds.y = x1 - x0, y1 - y0
		obs.obs_sceneitem_set_rot(item, 0)
		obs.obs_sceneitem_set_alignment(item, ALIGN_TOP_LEFT)
		obs.obs_sceneitem_set_pos(item, pos)
		obs.obs_sceneitem_set_bounds_type(item, obs.OBS_BOUNDS_SCALE_INNER)
		obs.obs_sceneitem_set_bounds_alignment(item, ALIGN_CENTER)
		obs.obs_sceneitem_set_bounds(item, bounds)
	end
end

-- Makes the scene's tiles the relay's streams.
local function reconcile(streams)
	if obs.obs_source_get_display_name(RECEIVER_ID) == nil then
		say_once("receiver", obs.LOG_WARNING, "ChronoTV isn't loaded, so there's no ChronoTV Receiver to tile")
		return
	end
	clear("receiver")
	local scene_source = obs.obs_get_source_by_name(cfg.scene)
	local scene = scene_source ~= nil and obs.obs_scene_from_source(scene_source) or nil
	if scene == nil then
		if scene_source ~= nil then
			obs.obs_source_release(scene_source)
		end
		say_once("scene", obs.LOG_WARNING, string.format('There\'s no scene named "%s"', cfg.scene))
		return
	end
	clear("scene")

	local wanted = {}
	for _, stream in ipairs(streams) do
		wanted[stream] = true
	end

	local tiles, changed = {}, false
	local items = obs.obs_scene_enum_items(scene)
	for _, item in ipairs(items) do
		local stream = tile_stream(obs.obs_sceneitem_get_source(item))
		if stream ~= nil then
			if tiles[stream] == nil then
				tiles[stream] = item
			else
				obs.obs_sceneitem_remove(item) -- a second tile of one stream
				changed = true
			end
		end
	end

	for stream, item in pairs(tiles) do
		if wanted[stream] then
			missing[stream] = nil
			aim_tile(item, stream)
		else
			missing[stream] = (missing[stream] or 0) + 1
			if missing[stream] >= GRACE_POLLS then
				obs.script_log(obs.LOG_INFO, string.format('Stream "%s" left the relay: removing its tile', stream))
				obs.obs_sceneitem_remove(item)
				tiles[stream] = nil
				missing[stream] = nil
				changed = true
			end
		end
	end

	for _, stream in ipairs(streams) do
		if tiles[stream] == nil then
			local item = add_tile(scene, stream)
			if item ~= nil then
				tiles[stream] = item
				changed = true
			end
		end
	end

	lay_out(tiles, changed)
	obs.sceneitem_list_release(items)
	obs.obs_source_release(scene_source)
end

-- The timer ----------------------------------------------------------------

local function poll()
	if job ~= nil then
		local code = exit_code(job)
		if code == nil then
			return
		end
		job = nil
		if code ~= 0 then
			say_once("api", obs.LOG_WARNING,
				string.format("The relay's API at %s didn't answer (curl exited with %d)", cfg.api, code))
		else
			local streams = parse_streams(read_file(out_path) or "")
			if streams == nil then
				say_once("api", obs.LOG_WARNING,
					string.format("The relay's API at %s didn't answer with a list of streams", cfg.api))
			else
				if said.api ~= nil then
					obs.script_log(obs.LOG_INFO, "The relay's API answers again")
				end
				clear("api")
				reconcile(streams)
			end
		end
	end
	if cfg.api == nil or cfg.srt == nil or cfg.scene == "" or out_path == nil then
		return
	end
	local now = obs.os_gettime_ns()
	if now < next_poll_ns then
		return
	end
	next_poll_ns = now + cfg.interval_ns
	job = start_process(curl_path,
		string.format('-s -f --max-time %d -o "%s" "%s/streams"', CURL_MAX_TIME_S, out_path, cfg.api))
	if job == nil then
		say_once("curl", obs.LOG_WARNING, "Couldn't start " .. curl_path)
	else
		clear("curl")
	end
end

-- The tick signal's callback, which OBS calls as a callback of the script's.
local function on_tick()
	local ok, err = pcall(poll)
	if not ok then
		say_once("error", obs.LOG_ERROR, tostring(err))
	end
end

local function start_timer()
	if timer_id ~= nil then
		return
	end
	-- Nothing here may raise: Windows would swallow it, with the Lua state
	-- half way through a call.
	timer_cb = ffi.cast("TIMERPROC", function()
		pcall(obs.signal_handler_signal, tick_handler, "tick", nil)
	end)
	local id = user32.SetTimer(nil, 0, TICK_MS, timer_cb)
	if id == 0 then
		timer_cb:free()
		timer_cb = nil
		obs.script_log(obs.LOG_ERROR, "Couldn't start a timer on OBS's UI thread")
		return
	end
	timer_id = id
end

-- Stops the timer before the script's Lua state goes, since Windows would
-- otherwise call into it afterward.
local function stop_timer()
	if timer_id ~= nil then
		user32.KillTimer(nil, timer_id)
		timer_id = nil
	end
	if timer_cb ~= nil then
		timer_cb:free()
		timer_cb = nil
	end
	stop_job()
end

local function on_event(event)
	if event == obs.OBS_FRONTEND_EVENT_EXIT or event == obs.OBS_FRONTEND_EVENT_SCRIPTING_SHUTDOWN
		or event == obs.OBS_FRONTEND_EVENT_SCENE_COLLECTION_CHANGING then
		stop_timer()
	end
end

-- OBS's script API ---------------------------------------------------------

function script_description()
	return "<b>ChronoTV relay tiles</b><br>Shows every stream on an srtrelay as a ChronoTV Receiver, "
		.. "tiled in the scene you pick. ChronoTV's clock slide sets how far behind real time they all are."
end

function script_properties()
	local props = obs.obs_properties_create()
	local api = obs.obs_properties_add_text(props, "api", "Relay API URL", obs.OBS_TEXT_DEFAULT)
	obs.obs_property_set_long_description(api, "srtrelay's API, such as http://relay.example:8080")
	local srt = obs.obs_properties_add_text(props, "srt", "Relay SRT address", obs.OBS_TEXT_DEFAULT)
	obs.obs_property_set_long_description(srt,
		"host:port that receivers call; empty for the API's host on port " .. DEFAULT_SRT_PORT)
	local password = obs.obs_properties_add_text(props, "password", "Play password", obs.OBS_TEXT_PASSWORD)
	obs.obs_property_set_long_description(password,
		"srtrelay's password for playing: receivers call with the stream ID play/<stream>/<password>; "
			.. "empty for play/<stream>")
	local list = obs.obs_properties_add_list(props, "scene", "Scene", obs.OBS_COMBO_TYPE_LIST,
		obs.OBS_COMBO_FORMAT_STRING)
	for _, name in ipairs(obs.obs_frontend_get_scene_names() or {}) do
		obs.obs_property_list_add_string(list, name, name)
	end
	obs.obs_properties_add_int(props, "interval", "Ask the relay every (s)", 1, 60, 1)
	obs.obs_properties_add_bool(props, "mute", "Mute new tiles")
	return props
end

function script_defaults(settings)
	obs.obs_data_set_default_int(settings, "interval", 3)
	obs.obs_data_set_default_bool(settings, "mute", true)
end

function script_update(settings)
	stop_job()
	local api_text = obs.obs_data_get_string(settings, "api")
	cfg.api = api_base(api_text)
	cfg.srt = cfg.api ~= nil and srt_address(cfg.api, obs.obs_data_get_string(settings, "srt")) or nil
	cfg.password = obs.obs_data_get_string(settings, "password")
	if cfg.password:find("/", 1, true) then
		-- srtrelay refuses a stream ID whose password has a slash
		-- (ErrInvalidNamePassword in stream/streamid.go).
		say_once("password", obs.LOG_WARNING, "The play password can't contain a slash, so it isn't used")
		cfg.password = ""
	else
		clear("password")
	end
	cfg.scene = obs.obs_data_get_string(settings, "scene")
	cfg.interval_ns = math.max(1, obs.obs_data_get_int(settings, "interval")) * 1000000000
	cfg.mute = obs.obs_data_get_bool(settings, "mute")
	next_poll_ns, last_layout, missing = 0, nil, {}
	if trim(api_text) ~= "" and cfg.api == nil then
		say_once("config", obs.LOG_WARNING, "The relay's API URL has to start with http:// or https://")
	else
		clear("config")
	end
end

function script_load(settings)
	if not windows then
		obs.script_log(obs.LOG_WARNING, "ChronoTV relay tiles runs only on Windows")
		return
	end
	curl_path = (os.getenv("SystemRoot") or "C:\\Windows") .. "\\System32\\curl.exe"
	out_path = make_temp_file()
	if out_path == nil then
		obs.script_log(obs.LOG_ERROR, "Couldn't make a temporary file for the relay's answers")
	end
	obs.obs_frontend_add_event_callback(on_event)
	tick_handler = obs.signal_handler_create()
	obs.signal_handler_add(tick_handler, "void tick()")
	obs.signal_handler_connect(tick_handler, "tick", on_tick)
	start_timer()
end

function script_unload()
	if not windows then
		return
	end
	stop_timer()
	if out_path ~= nil then
		ffi.C.DeleteFileW(wide(out_path))
		out_path = nil
	end
end
