# OBS scripts

<!-- LTeX: rules-=KEY_WORDS rules-=CUSTOM_PERIOD_COMMA_INSIDE_QUOTE -->
The key words "MUST", "MUST NOT", "REQUIRED", "SHALL", "SHALL NOT",
"SHOULD", "SHOULD NOT", "RECOMMENDED", "NOT RECOMMENDED", "MAY", and
"OPTIONAL" in this document are to be interpreted as described in BCP 14
[RFC2119] [RFC8174] when, and only when, they appear in all capitals, as
shown here.
<!-- LTeX: rules#=KEY_WORDS rules#=CUSTOM_PERIOD_COMMA_INSIDE_QUOTE -->

dotfiles deploys Python scripts that OBS Studio loads from **Tools ->
Scripts**. This covers where they live, how to write one, and the srtrelay
tiler.

## Where a script lives

A script named `<name>.py` has these parts:

- Its source, `home/dot_config/obs-studio/scripts/<name>.py`. macOS and
  Windows deploy it to `~/.config/obs-studio/scripts`, which OBS's own
  `scripts` directory links to there.
- For Linux, `home/dot_local/share/obs-studio/scripts/<name>.py.tmpl`, which
  includes the source.
- Also for Linux, an entry that links `scripts/<name>.py` under
  `.config/obs-studio`'s `[stateLinks.links]` in
  `home/.chezmoidata/state-links.toml`.

Headless hosts get none of this: `.chezmoiignore.tmpl` leaves out OBS's
directories whole.

A module that scripts import sits beside them, as `archipelago_client.py`
does. It takes the same source and Linux template, but no state link, so a
script that imports it MUST append its own resolved folder,
`Path(__file__).resolve().parent`, to `sys.path` first.

A scene collection loads a script by its path, so a script that any
collection loads MUST keep its filename.

## Writing one

A script imports `obspython` as `obs`, which binds libobs and OBS's frontend
API under their C names. See OBS's
[scripting guide](https://docs.obsproject.com/scripting) and
[API reference](https://docs.obsproject.com/reference-core). Not every libobs
function is there: `obspython` binds the headers that
[`obspython.i`](https://github.com/obsproject/obs-studio/blob/33.0.3/shared/obs-scripting/obspython/obspython.i)
includes, so `obs_db_to_mul`, for one, is missing.

OBS calls whichever of these functions a script defines:

| Function | Called to |
| --- | --- |
| `script_description()` | get the text shown in the **Scripts** window |
| `script_properties()` | build the settings shown there, with `obs_properties_add_*` |
| `script_defaults(settings)` | set defaults, with `obs_data_set_default_*` |
| `script_update(settings)` | apply changed settings, read with `obs_data_get_*` |
| `script_load(settings)` | start up |
| `script_unload()` | clean up |

- A script MUST release what it creates or takes a reference to, as in C:
  `obs_data_release`, `obs_source_release`, `sceneitem_list_release`.
- `obs.timer_add(callback, milliseconds)` runs on OBS's graphics thread,
  where a slow callback delays frames. Slow work, such as a network request,
  SHOULD run on a worker thread that touches no OBS object, with a timer
  picking up the result.
- OBS 33.0.3 opens a script's settings without running their
  `obs_property_set_modified_callback` callbacks, which then run only as a
  setting changes. A script whose callbacks show, hide or disable settings
  SHOULD end `script_properties()` with `obs_properties_apply_settings`, on
  the settings that `script_update` was given.
- `obs.script_log(obs.LOG_INFO, message)` writes to the script log.
- A script SHOULD need only Python's standard library.

The srtrelay tiler does all of these.

## The license

Each script's file MUST open with the SPDX lines and the AGPL notice, as the
[srtrelay tiler](../home/dot_config/obs-studio/scripts/chronotv-relay-tiles.py)
does. Copy the notice from [`LICENSE.md`](../LICENSE.md), not from memory.

Each script's description MUST end with its own paragraph, which is one link
to the script on `master` and gives the copyright and license:

```python
SOURCE_URL = (
    "https://github.com/regulad/dotfiles/blob/master/"
    "home/dot_config/obs-studio/scripts/<name>.py"
)


def script_description():
    return (
        "<b>Name of the script</b><br>What it does."
        f'<p><a href="{SOURCE_URL}">Copyright (C) <year> Parker Wahle. Licensed under the GNU '
        "AGPLv3 or later, with no warranty.</a></p>"
    )
```

The description is rich text. OBS asks for confirmation before it opens a
link in it.

## Testing and applying

- Lint with `ruff check`, and format with `ruff format --line-length 100`.
- `obspython` exists only inside OBS. To run a script's logic outside it, put
  a stand-in, such as a `MagicMock`, in `sys.modules["obspython"]` before
  importing the script.
- On Windows,
  [`uv run tools/test-srtrelay-tiler.py`](../tools/test-srtrelay-tiler.py)
  checks the srtrelay tiler in the installed OBS, with Media Sources and a
  stand-in relay, on a desktop that nothing shows. Where ChronoTV is installed,
  it checks hardware decoding on its receivers too. Your own setup stays
  untouched: OBS runs from a temporary folder of junctions to its
  installation, with `--portable`, which keeps the configuration there. Try
  another script the same way.
- Edit the source, never the deployed file. On Windows, OBS's `scripts`
  directory is a link to the deployed one, so editing a script "in OBS" edits
  that, and `chezmoi` then stops to ask before it overwrites it.
- Apply one script with `chezmoi apply` and its deployed path, then reload it
  in **Tools -> Scripts**.

## Python

OBS on Windows and macOS needs a
[Python install path](https://docs.obsproject.com/scripting). On desktop
hosts, chezmoi updates only `[Python]` -> `Path64bit` in the OBS settings.
Close OBS before applying so it can't overwrite the update on exit. Check the
loaded version under **Tools -> Scripts -> Python Settings**.

- Windows uses the native CPython 3.12 directory that `00-nt/501-python`
  provisions through uv. The directory follows patch updates. OBS 33.0.3
  [searches up to 3.12](https://github.com/obsproject/obs-studio/blob/33.0.3/shared/obs-scripting/obs-scripting-python-import.c#L26-L84).
- On macOS 13 and newer, the native Homebrew install adds `python@3.12` for
  OBS. The Catalina through Monterey casks use their existing Python formula
  and store the path in `global.ini`. OBS 31 and newer use `user.ini`.
- Linux uses the Python runtime linked into its OBS build.

## The srtrelay tiler

The srtrelay tiler is `chronotv-relay-tiles.py`, a name it keeps from before.
Load `~/.config/obs-studio/scripts/chronotv-relay-tiles.py` in the scene
collection that should show the relay. That path works in every OBS on Linux
too, the Flatpak included, though the script itself is in
`~/.local/share/obs-studio/scripts` there.

The ChronoTV plugin is optional. On x86-64 Linux with Flatpak, it comes as an
add-on to OBS ([hookscripts.md](hookscripts.md#linux-obs-plugins)). Elsewhere
on Linux, unpack it into `~/.local/share/obs-studio/plugins`, as ChronoTV's
README says.

One worker polls `/streams`. An OBS timer updates the scene after a successful
response. Leave **Stream prefix** blank for all streams, or enter a
case-sensitive prefix such as `cam-` to select `cam-1` and `cam-2`. The next
successful poll removes excluded tiles. Matching streams keep their tiles until
three consecutive misses. A failed request leaves the tiles alone.

Where OBS has loaded the ChronoTV plugin, the settings show **Use ChronoTV
receiver**, on by default, and the tiles are ChronoTV Receivers. With it off,
or without the plugin, each tile is OBS's Media Source, named
`<stream> (relay media)`, without ChronoTV's alignment. It stays connected
off-air, as a receiver does. Switching replaces the tiles at the next
successful poll, so filters and volume set on a tile are lost. That includes a
collection with receivers, opened where the plugin isn't loaded. OBS 33.0.3 can
[write a Media Source's URL](https://github.com/obsproject/obs-studio/blob/33.0.3/shared/media-playback/media-playback/media.c#L700),
play password included, to its log when a stream fails to open.

**Set hardware acceleration to on for new sources**, on by default, turns on
the `hw_decode` setting of each new tile, which OBS shows as **Use hardware
decoding when available**, on a Media Source and a ChronoTV Receiver alike. Off
leaves the source's own default, which is off for a Media Source and on for a
receiver. Tiles already there keep their setting.

**Default volume (multiplier)** is the volume a new tile starts at, from 0 to
20: 1, the default, is -0.0 dB. Tiles already there keep their volume.

**Cycle through stream audio** plays one stream at a time, in turn by name,
for **Audio cycle length (s)**, 20 s by default, and mutes the rest. It takes
over from **Mute new tiles**, which is grayed out. A color source named
`srtrelay tiler border` borders the playing tile in **Border color**, red by
default. It sits just under the tiles, so a background stays under it, and it
is as thick as the margin: raise **Margin (px)** above its default for a
border that shows well. Only tiles with a strip in OBS's audio mixer take a
turn, however quiet they are. Every Media Source and ChronoTV Receiver has
one, a stream without audio included. Turning the toggle off removes the
border and leaves each tile muted or not as it was.

**Tile area X (px)**, **Y**, **width** and **height** confine the tiles to part
of the canvas of the scene they're in. A width or height of 0 reaches the
canvas's edge, so the defaults of 0 use the whole canvas.

Tiles keep their aspect ratios and stream order. Streams with the same aspect
ratio share one pane size. The script assumes 16:9 until a tile reports
dimensions, then checks for changes on each successful poll. **Margin (px)**
sets the minimum gap between tiles and around the tile area. Adjacent tiles
share a single gap. The default is 1 px. Set it to 0 for no added spacing.
Oversized margins shrink to keep every tile on screen.

For mixed ratios, the worker searches ordered rows for high coverage of the
tile area. **Coverage tolerance (%)** lets it trade up to that many percentage
points of the best coverage found for more equal pane areas. The default is 5.
Set it to 0 to prioritize coverage or 100 to aim for equal areas.

To migrate an existing collection from the Lua script, close OBS, back up the
collection JSON, and change the script filename from
`chronotv-relay-tiles.lua` to `chronotv-relay-tiles.py` under `modules` ->
`scripts-tool`. This keeps the settings and existing receivers. Keep
collection files and backups local because they can contain the play password.

## The Archipelago timer

`archipelago-timer.py` times an Archipelago multiworld on a LiveSplit One
source, from a start time until every slot has reached its goal. LiveSplit One
is the [obs-livesplit-one](https://github.com/LiveSplit/obs-livesplit-one)
plugin ([hookscripts.md](hookscripts.md#windows-obs-plugins)).

Add a LiveSplit One source, load
`~/.config/obs-studio/scripts/archipelago-timer.py`, and set:

- **LiveSplit One source:** the source to drive.
- **Epoch:** when the run started, or will, as ISO 8601, such as
  `2026-12-24T18:00:00Z`. A time with no zone is UTC.
- **Server hostname, port, slot name and password:** the Archipelago server.
  The script joins as a tracker, which sends no checks.

The timer shows the time since the epoch, however late OBS started, and counts
down to an epoch still ahead. It starts once the server has said how far along
the slots are, and stops when the last one reaches its goal. If every slot had
done so already, it shows 0 as a finished run.

The script gives the source a splits file of its own, a temporary one with a
single segment, and turns the source's auto-save off, so nothing is saved. The
source's layout stays as it is set. Resetting the timer sets it up again.

## The DeathLink counter

`deathlink-counter.py` adds one to a text source for each DeathLink in an
Archipelago room. Add it under **Tools -> Scripts** and set:

- **Text source:** the GDI+ or FreeType 2 source that shows the count.
- **Width (digits):** the count is padded with zeros to this, and shows all 9s
  if it doesn't fit.
- **Server hostname, port, slot name and password:** as for the timer.

The count is the source's text and nothing else, which OBS keeps with the scene
collection. Type a number there to set or reset it. Text that isn't a number
becomes as many `?` as the width, and stays so until a number is typed.

It counts the DeathLinks that arrive while it's connected, whoever sent them.
The server keeps no record, so those sent while OBS is closed are lost. A
DeathLink isn't a death: a player with DeathLink off sends none, and some games
can hold some back.

## What the Archipelago scripts share

`archipelago_client.py` holds the connection to the server and its settings,
which the timer and the counter import. It isn't a script to add in OBS. They
need the `websockets` package, which dotfiles installs
(`home/.chezmoidata/obs.toml`), except on macOS, where neither runs, as Parker
decided.
