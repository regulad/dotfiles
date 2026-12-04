-- Plugin
require("config.lazy")

-- Map Treesitter highlight groups to traditional Vim syntax groups
vim.api.nvim_create_autocmd("ColorScheme", {
    pattern = "*",
    callback = function()
        -- Link Treesitter groups to standard Vim syntax groups
        local links = {
            ['@variable'] = 'Identifier',
            ['@function'] = 'Function',
            ['@function.call'] = 'Function',
            ['@keyword'] = 'Keyword',
            ['@keyword.function'] = 'Keyword',
            ['@string'] = 'String',
            ['@number'] = 'Number',
            ['@boolean'] = 'Boolean',
            ['@comment'] = 'Comment',
            ['@type'] = 'Type',
            ['@constant'] = 'Constant',
            ['@operator'] = 'Operator',
            ['@punctuation.bracket'] = 'Delimiter',
            ['@punctuation.delimiter'] = 'Delimiter'
        }

        for treesitter_group, vim_group in pairs(links) do
            vim.api.nvim_set_hl(0, treesitter_group, {link = vim_group})
        end
    end
})

if vim.g.vscode then
    -- Neovim in VSCode extension

    local vscode = require('vscode')
    vim.notify = vscode.notify

    -- dd, yy, x and the rest use the system clipboard, as outside VS Code
    -- (below), through VS Code's own clipboard API: vscode-neovim's
    -- g:vscode_clipboard, which it picks by itself only in WSL. Without these,
    -- nothing sets 'clipboard' here (the vimrc leaves it to Neovim) and they
    -- stay in Neovim's registers.
    vim.g.clipboard = vim.g.vscode_clipboard
    vim.o.clipboard = "unnamedplus"
else
    -- ordinary Neovim

    -- LSP
    -- https://github.com/neovim/nvim-lspconfig/blob/master/doc/configs.md
    vim.lsp.enable('clangd')
    vim.lsp.enable('jdtls')
    -- kotlin_language_server (fwcd), not kotlin_lsp (JetBrains): the fwcd
    -- server is what the platform package scripts actually install (brew
    -- kotlin-language-server); kotlin_lsp's intellij-server binary is
    -- installed nowhere, so enabling it was a dead config on every platform.
    vim.lsp.enable('kotlin_language_server')
    vim.lsp.enable('ts_ls')
    vim.lsp.enable('ty')
    vim.lsp.enable('ruff')
    vim.lsp.enable('rust_analyzer')
    vim.lsp.enable('bashls')
    vim.lsp.enable('yamlls')
    vim.lsp.enable('ruby_lsp')
    --vim.lsp.enable('autohotkey_lsp')
    vim.lsp.enable('gopls')

    -- LTeX+ on prose in markup only, the formats regulad/pre-commit-hooks's
    -- ltex-plus hook checks; never comments in code. Its settings and
    -- initialization options are the files dotfiles writes for every client
    -- whose server reads external setting files itself
    -- (.chezmoitemplates/ltex-settings.json, docs/language-servers.md), so the
    -- project's .vscode/ltex.dictionary.en-US.txt is read, against the root
    -- that ltex_plus's root_markers find.
    local function ltex_file(name)
        local path = vim.fn.expand('~/.config/ltex-plus/' .. name)
        if vim.fn.filereadable(path) == 0 then
            return nil
        end
        return vim.json.decode(table.concat(vim.fn.readfile(path), '\n'))
    end
    vim.lsp.config('ltex_plus', {
        filetypes = { 'markdown', 'mdx', 'tex', 'rst', 'asciidoc', 'org', 'typst' },
        settings = { ltex = ltex_file('settings.json') },
        init_options = ltex_file('initialization-options.json'),
    })
    vim.lsp.enable('ltex_plus')

    -- Codebook on the names code defines, with the global codebook.toml
    -- dotfiles writes (.chezmoitemplates/codebook.toml): identifiers only,
    -- LTeX+'s shared dictionary as its words. nvim-lspconfig's filetypes
    -- include markup, where there are no identifiers to check.
    vim.lsp.enable('codebook')

    -- statuscol bug; will not update statuscol on each cursor move
    vim.api.nvim_create_autocmd({"CursorMoved", "CursorMovedI"}, {
        -- double underscore on the redraw method because it is "experimental" (even after being included in 2 major releases without regressions)
        callback = function() vim.api.nvim__redraw({statuscolumn = true}) end
    })

    vim.api.nvim_create_autocmd("BufWritePre", {
        pattern = "*",
        callback = function() vim.lsp.buf.format({async = false}) end
    })

  -- osc52 copying & native pasting
  -- written by Sonnet 4.6, checked by PW
  local function get_paste_cmd()
    if vim.fn.has("mac") == 1 then
      return { "pbpaste" }

    elseif vim.fn.has("wsl") == 1 then
      return {
        "/mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe", 
        "-NoLogo", "-NoProfile", "-c",
        "[Console]::Out.Write($(Get-Clipboard -Raw).tostring().replace(\"`r\", \"\"))",
      }

    elseif vim.fn.has("win32") == 1 then
      if vim.fn.executable("win32yank") == 1 then
        return { "win32yank", "-o", "--lf" }
      end

    elseif vim.env.TMUX ~= nil then
      return { "tmux", "save-buffer", "-" }

    elseif vim.env.PREFIX ~= nil and vim.fn.executable("termux-clipboard-get") == 1 then
      -- PREFIX is set by Termux
      return { "termux-clipboard-get" }

    elseif vim.env.WAYLAND_DISPLAY ~= nil then
      if vim.fn.executable("wl-paste") == 1 then
        return { "wl-paste", "--no-newline" }
      elseif vim.fn.executable("waypaste") == 1 then
        return { "waypaste", "-t", "text/plain" }
      end

    elseif vim.env.DISPLAY ~= nil then
      if vim.fn.executable("xclip") == 1 then
        return { "xclip", "-selection", "clipboard", "-o" }
      elseif vim.fn.executable("xsel") == 1 then
        return { "xsel", "--clipboard", "--output" }
      end
    end

    return nil
  end

  -- Mirrors get_paste_cmd: prefer a native tool when the session owns a real
  -- clipboard, and only fall back to OSC 52 when it doesn't (ssh, bare tty).
  -- OSC 52 is not universally supported -- notably VTE (GNOME Terminal,
  -- Ptyxis) ignores it -- so it must not be the local path.
  local function get_copy_cmd()
    --if vim.env.TMUX ~= nil then
    --  return { "tmux", "load-buffer", "-" }

    --else
    if vim.fn.has("mac") == 1 then
      return { "pbcopy" }

    elseif vim.fn.has("wsl") == 1 then
      return { "clip.exe" }

    elseif vim.fn.has("win32") == 1 then
      if vim.fn.executable("win32yank") == 1 then
        return { "win32yank", "-i", "--crlf" }
      end

    elseif vim.env.PREFIX ~= nil and vim.fn.executable("termux-clipboard-set") == 1 then
      -- PREFIX is set by Termux
      return { "termux-clipboard-set" }

    elseif vim.env.WAYLAND_DISPLAY ~= nil then
      if vim.fn.executable("wl-copy") == 1 then
        return { "wl-copy", "--type", "text/plain" }
      end

    elseif vim.env.DISPLAY ~= nil then
      if vim.fn.executable("xclip") == 1 then
        return { "xclip", "-selection", "clipboard", "-i" }
      elseif vim.fn.executable("xsel") == 1 then
        return { "xsel", "--clipboard", "--input" }
      end
    end

    return nil
  end

  local osc52 = require("vim.ui.clipboard.osc52")
  local copy_cmd = get_copy_cmd()
  local paste_cmd = get_paste_cmd()

  local function make_copy(reg)
    if copy_cmd then
      return copy_cmd
    end
    return osc52.copy(reg)
  end

  local function native_paste(_)
    if paste_cmd == nil then
      return { vim.fn.split(vim.fn.getreg('"'), "\n"), vim.fn.getregtype('"') }
    end
    local ok, result = pcall(vim.fn.systemlist, paste_cmd)
    if ok and vim.v.shell_error == 0 then
      return { result, "v" }
    end
    return { vim.fn.split(vim.fn.getreg('"'), "\n"), vim.fn.getregtype('"') }
  end

  vim.g.clipboard = {
    name = "native-with-osc52-fallback",
    copy = {
      ["+"] = make_copy("+"),
      ["*"] = make_copy("*"),
    },
    paste = {
      ["+"] = native_paste,
      ["*"] = native_paste,
    },
  }

  vim.o.clipboard = "unnamedplus"
end

-- Legacy
vim.cmd('source ' .. vim.fn.stdpath('config') .. '/legacy.vim')
