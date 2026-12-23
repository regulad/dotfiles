# Language servers

Every file type handled regularly has a language server, prose included, and each is configured for the LLM harnesses (Claude Code and Codex), Vim through `coc.nvim`, Neovim and VS Code (AGENTS.md, "Language servers"). This page says what each server is set up with and where its settings come from.

## LTeX+

LTeX+ checks prose with a LanguageTool of its own, skipping the markup around it in Markdown, MDX, LaTeX and others ([supported languages](https://ltex-plus.github.io/ltex-plus/supported-languages.html)). Plain `languagetool` checks the markup as prose: on a Markdown file with front matter, inline code, a link, a fenced code block and a table, it reported nine false positives and LTeX+ none (2026-12-01).

The `ltex-ls-plus` package brings both the language server, `ltex-ls-plus`, and `ltex-cli-plus`, which checks files from the command line with the same parser. Homebrew installs it on Linux, and on macOS except the brew eras whose taps predate 2025 (Catalina, Big Sur and Monterey; `030-brew-extras`, `brew-extras-macos.sh`); scoop installs it on Windows (`200-scoop-install`).

While upstream hasn't released every pull request of regulad's that LTeX+ needs, the package is regulad's build of them: [`regulad/jobs`](https://github.com/regulad/jobs) builds the fork's `combo/<N>-<M>` branch and deploys it to Nexus, and the package lists name its packages, `regulad/tap/ltex-ls-plus@<version>-pr<N>.pr<M>` for brew and `regulad_patched/ltex-ls-plus` for scoop. Each replaces the upstream package, which has the same commands. For brew, `brew-pr-builds.sh` uninstalls the upstream formula of every such `regulad/tap` entry and links the entry, which is keg-only; for scoop, `:check_install_user` uninstalls the app a `bucket/app` entry names when another bucket installed it. Once upstream has released them all, the lists go back to `ltex-ls-plus`, and on each machine `regulad/tap`'s formula, or the `regulad_patched` app, has to be uninstalled before the upstream package can take its place.

### What it checks, and in which clients

LTeX+ checks prose in markup only: Markdown, MDX, LaTeX, reStructuredText, AsciiDoc, Org and Typst, the formats [`regulad/pre-commit-hooks`](https://github.com/regulad/pre-commit-hooks)'s `ltex-plus` hook checks. `enabled` in `ltex.toml` lists their LSP language IDs. Comments in code aren't checked, by any tool: LTeX+ can't tell a doc comment from any other comment, and checking doc comments alone is planned separately. Harper, which Neovim used to run on comments and Markdown, is gone (`105-retired-packages` and the brew scripts uninstall it); it's the fallback should LanguageTool stop being maintained.

| Client | Where | How |
|---|---|---|
| Neovim | `dot_config/nvim/init.lua` | `ltex_plus` on the markup filetypes, reading `settings.json` and `initialization-options.json` |
| Vim (coc) | `.chezmoitemplates/coc-settings.json`, merged into `~/.vim/coc-settings.json` | `languageserver.ltex-plus`, with `ltex.toml`'s `enabled` as its filetypes; the vimrc maps `rst` to `restructuredtext` and points coc at `~/.vim` on every platform |
| VS Code | `.chezmoitemplates/vscode-settings.json`, `.chezmoidata/vscode.toml` | The `ltex-plus.vscode-ltex-plus` extension with `ltex.*` settings, running the build dotfiles installs, through `ltex.ltex-ls.path` |
| Claude Code | `dot_local/share/claude-plugins/ltex-plus/dot_lsp.json.tmpl` | A plugin in the local marketplace that dotfiles renders, `dotfiles`, which the plugin bootstrap adds; on Windows its command is Java itself, as Claude Code can't run `ltex-ls-plus.bat` |
| Codex | none | No language servers |

Every client but VS Code sends `ltex.externalFiles.managedByEditor` as `false` (`initialization-options.json`), so that the server reads the project's own dictionary, `.vscode/ltex.dictionary.en-US.txt`, and the rules it turns off, `.vscode/ltex.disabledRules.en-US.txt`, through `:` entries the settings add, against the workspace folder: the project's root. VS Code's LTeX+ reads those files by itself.

### Settings

The settings every client shares are in `.chezmoidata/ltex.toml`, under LTeX+'s own names less the `ltex.` prefix, so a change there reaches every client. `.chezmoitemplates/ltex-settings.json` renders them for each, and `dot_config/ltex-plus/settings.json.tmpl` writes them to `~/.config/ltex-plus/settings.json`, in the nested form that is an LSP client's `ltex` section and what `ltex-cli-plus` takes:

```sh
ltex-cli-plus --client-configuration="$HOME/.config/ltex-plus/settings.json" docs/language-servers.md
```

Upstream's `ltex-cli-plus` 19.0.0 can stop partway and never exit, waiting for a file's diagnostics, often given several files and sometimes given one ([`ltex-plus/ltex-ls-plus#231`](https://github.com/ltex-plus/ltex-ls-plus/issues/231)): its server blocks once the pipe for its log is full. regulad's build has the fix, [`ltex-plus/lsp-cli-plus#68`](https://github.com/ltex-plus/lsp-cli-plus/pull/68), so it can check many files in one run.

The file is deployed on those older Macs too, where nothing reads it.

Prose is American English only (`language: en-US`), and British spelling is an error: LanguageTool's en-US speller rejects most of it and names it (`'colour' is British English`), and our own rules below catch what it accepts. The shared dictionary (`dictionary`) holds the names it doesn't know, such as LTeX and `regulad`.

LanguageTool runs at its highest level, with its picky rules on (`additionalRules.enablePickyRules`), less the rules whose only point is typography outside ASCII: curly quotes, en and em dashes, `…`, arrows, `±`, `×`, `©`, `™` and `®`. `ltex.toml`'s `disabledRules` lists them, and the rules it keeps even though their suggestions use non-ASCII. `--` and `---` stand in for en and em dashes, and pass, spaced or not. LanguageTool has no rule of its own on whether a full stop or comma goes inside closing quotation marks, at any level (LanguageTool 6.6's CLI and the English rules on master, 2026-12-01); ours is below.

### Custom rules

LanguageTool loads `org/languagetool/rules/<language>/grammar_custom.xml` from its class path beside its built-in rules, and LTeX+'s launchers put `CLASSPATH_PREFIX` ahead of their own class path. `dot_config/ltex-plus/rules/` holds ours, in LanguageTool's own rule format (the English file is a template, rendered partly from `.chezmoidata/languagetool.toml`), and `.commonprofile` (macOS and Linux) and `registry-user.reg` (Windows) set `CLASSPATH_PREFIX` to `~/.config/ltex-plus/rules` for every process, so the CLI and every editor's server load them. A program started before the variable was set needs restarting to pick it up.

`en/grammar_custom.xml` holds two kinds of rule:

- **British spellings the en-US speller accepts:** `whilst`, `amongst`, `catalogue`, `learnt`, a doubled l before `-ed` and `-ing` (`travelled`, `cancelling`) and others, each with its American spelling as the suggestion. `languagetool.toml` lists them, and says how they were found; add a word there when another one gets through.
- **Punctuation at a closing quotation mark:** a full stop or comma inside it, a colon or semicolon outside. These rules make no suggestion, so editors offer no quick fix: with picky rules on, `EN_QUOTES` still runs even though `disabledRules` lists it, and LanguageTool drops any overlapping match that suggests a punctuation-only change in favor of the `EN_QUOTES` match, which LTeX+ then hides ([`ltex-plus/ltex-ls-plus#229`](https://github.com/ltex-plus/ltex-ls-plus/issues/229)). The file's header has the details.

### MDX

LTeX+ parses MDX as Markdown (its "Basic" support, since 18.3.0): Markdown's markup, code, links and JSX tags are skipped, and the prose is checked, but nothing in it knows MDX's JavaScript.

- **ESM.** Each `import` or `export` paragraph reaches LanguageTool as a sentence. `ltex.toml`'s `hiddenFalsePositives` hides the rules that fire on such code, in sentences that start with `import` or `export`. A full stop inside a string, as in `description: 'How to set things up.'`, ends LanguageTool's sentence there, and what follows it in the same paragraph is checked as prose again; a blank line after that statement puts the next one in a sentence of its own.
- **Components.** A JSX element written over several lines with no blank line inside is one HTML block to the parser, and the prose inside it is not checked.
- **Magic comments.** `<!-- LTeX: … -->` is a syntax error in MDX, and LTeX+ does not read `{/* LTeX: … */}`. Markdown's other form, `[comment]: <> "LTeX: enabled=false"` (a link reference definition), works in MDX: LTeX+ honors it, and MDX 3.1.1 compiles it to nothing.

## Codebook

[Codebook](https://github.com/blopker/codebook) checks the spelling of the names code defines: the functions, types, parameters, fields, variables, constants, and modules a program declares, split at `camelCase` and `snake_case`, where they're defined rather than where they're used. It parses code with tree-sitter, and spells with Hunspell's `en_us` dictionary. It replaced Code Spell Checker, which checked everything in a file by regular expression, in VS Code alone.

The `codebook-lsp` package brings both the language server, `codebook-lsp serve`, and a check from the command line, `codebook-lsp lint`. It's regulad's build, with two changes upstream hasn't released: [`blopker/codebook#154`](https://github.com/blopker/codebook/pull/154), word lists from local files as dictionaries, ported onto Codebook's `main`, and on top of it `relative_to = "project"` for them, which reads a word list from whichever project is checked. [`regulad/codebook`](https://github.com/regulad/codebook)'s `ci` branch builds and releases `combo/154-project-relative`.

- **On Linux and macOS,** Homebrew builds that commit from source with regulad/tap's `codebook-lsp@0.4.1-pr154.project-relative`, except on the brew eras whose taps predate homebrew-core's `codebook-lsp` (Catalina through Ventura: it arrived on 2025-09-13). `brew-pr-builds.sh` uninstalls homebrew-core's and links the tap's.
- **On Windows,** scoop installs the release from `regulad_patched` (`200-scoop-install`), in place of the regulad bucket's `codebook-lsp`.

Once Codebook releases both changes, the two go back to the upstream packages.

### Configuration

`.chezmoitemplates/codebook.toml` is its global configuration, which Codebook reads from `%APPDATA%\codebook\codebook.toml` on Windows and `~/.config/codebook/codebook.toml` elsewhere.

- **Identifiers only** (`include_tags = ["identifier"]`): comments and strings aren't checked. Prose is LTeX+'s, and comments in code aren't checked by any tool.
- **The shared dictionary:** its `words` are `ltex.toml`'s `dictionary`, so a word added there reaches both. Codebook splits a name before it looks the parts up, so an entry such as `ConPTY` never matches whole; its parts have to be words.
- **A project's own words** are its LTeX+ dictionary, `.vscode/ltex.dictionary.en-US.txt`, as well. The `project-words` dictionary reads it from the project being checked (`relative_to = "project"`): the workspace root in an editor, the current directory for `codebook-lsp lint`. A project without one is checked without it, and the language server logs that at `info`. Codebook's "Add to 'project-words' dictionary" appends to the file once it exists. Its plain "Add to dictionary" still writes the project's `codebook.toml`. Upstream, this is [`blopker/codebook#85`](https://github.com/blopker/codebook/issues/85).

### Clients

| Client | Where | How |
|---|---|---|
| Neovim | `dot_config/nvim/init.lua` | `codebook`, from `nvim-lspconfig` |
| Vim (coc) | `.chezmoitemplates/coc-settings.json` | `languageserver.codebook`, on Vim's names for the programming languages Codebook supports |
| VS Code | none | Codebook's extension isn't in the Marketplace yet |
| Claude Code | `dot_local/share/claude-plugins/codebook/dot_lsp.json` | A plugin in the `dotfiles` marketplace, on those languages' file extensions |
| Codex | none | No language servers |
| pre-commit | [`regulad/pre-commit-hooks`](https://github.com/regulad/pre-commit-hooks)' `codebook` hook | `codebook-lsp lint` on the same extensions |

Claude Code runs one language server per file extension, the first one registered, and logs `extension .rs already handled by "plugin:rust-analyzer-lsp:rust-analyzer"; "plugin:codebook:codebook" will not be used for .rs files` (2026-12-03). So Codebook covers in Claude Code only the languages no other plugin serves there: on Windows, not C and C++, C#, Go, Java, Python, or Rust. The pre-commit hook checks every language at each commit. Kotlin, PowerShell, and Groovy aren't languages Codebook supports.
