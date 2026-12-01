# Language servers

Every filetype handled regularly has a language server, prose included, and each is configured for the LLM harnesses (Claude Code and Codex), Vim through coc.nvim, Neovim and VS Code (AGENTS.md, "Language servers"). This page says what each server is set up with and where its settings come from.

## LTeX+

LTeX+ checks prose with a LanguageTool of its own, skipping the markup around it in Markdown, MDX, LaTeX and others ([supported languages](https://ltex-plus.github.io/ltex-plus/supported-languages.html)). Plain `languagetool` checks the markup as prose: on a Markdown file with front matter, inline code, a link, a fenced code block and a table, it reported nine false positives and LTeX+ none (2026-12-01).

The `ltex-ls-plus` package brings both the language server, `ltex-ls-plus`, and `ltex-cli-plus`, which checks files from the command line with the same parser. brew installs it on Linux, and on macOS except the brew eras whose taps predate 2025 (Catalina, Big Sur and Monterey; `030-brew-extras`, `brew-extras-macos.sh`); scoop installs it from the regulad bucket on Windows (`200-scoop-install`).

### Settings

The settings every client shares are in `.chezmoidata/ltex.toml`, under LTeX+'s own names less the `ltex.` prefix, so a change there reaches every client. `dot_config/ltex-plus/settings.json.tmpl` renders them as `~/.config/ltex-plus/settings.json`, in the nested form that is an LSP client's `ltex` section and what `ltex-cli-plus` takes:

```sh
ltex-cli-plus --client-configuration="$HOME/.config/ltex-plus/settings.json" docs/
```

The file is deployed on those older Macs too, where nothing reads it.

LanguageTool runs at its highest level, with its picky rules on (`additionalRules.enablePickyRules`), less the rules whose only point is typography outside ASCII: curly quotes, en and em dashes, `…`, arrows, `±`, `×`, `©`, `™` and `®`. `ltex.toml`'s `disabledRules` lists them, and the rules it keeps even though their suggestions use non-ASCII. LanguageTool has no rule on whether a full stop or comma goes inside closing quotation marks, at any level (LanguageTool 6.6's CLI and the English rules on master, 2026-12-01).

### MDX

LTeX+ parses MDX as Markdown (its "Basic" support, since 18.3.0): Markdown's markup, code, links and JSX tags are skipped and the prose is checked, but nothing in it knows MDX's JavaScript.

- **ESM.** An `import` or `export` paragraph reaches LanguageTool as a sentence. `ltex.toml`'s `hiddenFalsePositives` hides the rules that fire on such code, in sentences that start with `import` or `export`. A full stop inside a string, as in `description: 'How to set things up.'`, ends LanguageTool's sentence there, and what follows it in the same paragraph is checked as prose again; a blank line after that statement puts the next one in a sentence of its own.
- **Components.** A JSX element written over several lines with no blank line inside is one HTML block to the parser, and the prose inside it is not checked.
- **Magic comments.** `<!-- LTeX: … -->` is a syntax error in MDX, and LTeX+ does not read `{/* LTeX: … */}`. Markdown's other form, `[comment]: <> "LTeX: enabled=false"` (a link reference definition), works in MDX: LTeX+ honours it, and MDX 3.1.1 compiles it to nothing.
