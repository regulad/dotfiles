# Update pass for both editors' plugin managers; runs on every apply, shared
# verbatim by the linux and macos hooks. The Windows half is
# .chezmoiscripts/00-nt/run_after_806-vim-plugin-update.cmd. Installation and
# pinning live in the vim-plugins bootstrap (165 / 805); this pass only moves
# what is already declared forward.

# An image build installs what is missing and upgrades nothing
# (DOTFILES_IMAGE_BUILD, docs/hookscripts.md): Vim's plugins stay as the
# bootstrap installed them, and Neovim's are installed, not synced.
if [ -n "${DOTFILES_IMAGE_BUILD:-}" ]; then
	echo "debug: an image build updates no Vim plugin" >&2
elif command -v vim &>/dev/null && [ -d "$HOME/.vim/bundle/Vundle.vim" ]; then
	# :PluginUpdate is a `git pull` of each checkout's own tracking branch
	# (vundle/installer.vim s:sync), so the coc.nvim release pin set by the
	# bootstrap moves along origin/release rather than being dragged back to
	# the default branch. Same headless caveats as the bootstrap: -E -s
	# because a normal-mode headless vim stops on the startup "Press ENTER"
	# prompt and never reaches the queued commands, and Vundle exits non-zero
	# from ex mode even on success, so the exit code means nothing here.
	echo "debug: updating vim plugins with Vundle" >&2
	vim -E -s -N -u "$HOME/.vimrc" -c 'PluginUpdate' -c 'qall!' </dev/null >/dev/null || true
else
	echo "notice: vim or Vundle not present, skipping Vundle update" >&2
fi

if command -v nvim &>/dev/null && [ -n "${DOTFILES_IMAGE_BUILD:-}" ]; then
	echo "debug: installing missing nvim plugins with lazy.nvim" >&2
	nvim --headless '+Lazy! install' +qa </dev/null
elif command -v nvim &>/dev/null; then
	# Lazy! sync rather than Lazy! update: install what is missing, update
	# the rest, and delete anything no longer declared in lua/plugins.lua --
	# the plugin list is the whole truth on every apply, the same contract as
	# the VS Code extension list (.chezmoidata/vscode.toml) and
	# .chezmoidata/vim.toml. The bang makes
	# headless nvim block until the tasks finish instead of quitting
	# mid-flight, and a fresh machine's first run also bootstraps lazy.nvim
	# itself via config.lazy.
	echo "debug: syncing nvim plugins with lazy.nvim" >&2
	nvim --headless '+Lazy! sync' +qa </dev/null
else
	echo "notice: nvim is not installed, skipping lazy.nvim sync" >&2
fi

# blink.cmp keeps its prebuilt fuzzy matcher in its plugin directory, under
# ~/.local/share, which a dotfiles container keeps read-only
# (docs/containers.md), so the matcher must be whole before nvim first starts
# there. blink.cmp's setup downloads it in the background as it loads, so the
# headless nvim above quits with that half done. This downloads it in a bare
# nvim (-u NONE: no setup, so one download runs at a time), through blink.cmp's
# own ensure_downloaded (fuzzy/download in v1.10.2), which leaves a matcher
# already in place alone, waiting up to five minutes. ensure_downloaded passes
# no error when it falls back to Lua, so only "rust" counts as success, and the
# cquit after the script fails one that stopped early.
#
# The curl of a download outlives the nvim that started it, so this also waits,
# before and after, for every such curl to end: two write the same file, and
# an image build's step kills whatever still runs as it ends.
blink_curls_done() {
	local n=0
	while pgrep -f 'curl .*blink\.cmp/target/' >/dev/null 2>&1 && [ "$n" -lt 300 ]; do
		sleep 1
		n=$((n + 1))
	done
}
if command -v nvim &>/dev/null; then
	blink_curls_done
	blink_lua='vim.opt.rtp:prepend(vim.fn.stdpath("data") .. "/lazy/blink.cmp"); local done, err, got = false, nil, nil; require("blink.cmp.fuzzy.download").ensure_downloaded(function(e, implementation) err, got, done = e, implementation, true end); vim.wait(300000, function() return done end, 200); if got == "rust" then vim.cmd("qa!") end; io.stderr:write("blink.cmp: " .. tostring(err or (done and "fell back to its Lua matcher") or "timed out") .. "\n")'
	if nvim --headless -u NONE -i NONE -c "lua $blink_lua" -c 'cquit 1' </dev/null; then
		echo "debug: blink.cmp's fuzzy matcher is in place" >&2
	else
		echo "warning: blink.cmp's fuzzy matcher couldn't be fetched; nvim fetches it as it starts" >&2
	fi
	blink_curls_done
fi
