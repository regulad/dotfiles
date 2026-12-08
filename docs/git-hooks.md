# Git hooks

`init.templateDir` points at `~/.config/git/template` on every host, so every `git init` and `git clone` copies its hooks into the new repository's `.git/hooks`:

| Hook | Does | Comes from |
|---|---|---|
| `pre-commit` | runs [pre-commit](https://pre-commit.com)'s pre-commit-stage hooks in a repository with a `.pre-commit-config.yaml` | `pre-commit init-templatedir`, from a hookscript, on every host |
| `commit-msg` | runs pre-commit's commit-msg-stage hooks, such as conventional-commits, in a repository with a `.pre-commit-config.yaml` | the same `pre-commit init-templatedir` run |
| `pre-push` | runs `pre-push.legacy`, then pre-commit's pre-push-stage hooks in a repository with a `.pre-commit-config.yaml` | the same `pre-commit init-templatedir` run |
| `pre-push.legacy` | uploads a push's Git LFS objects ([Git LFS](#git-lfs)) | `dot_config/git/template`, on every host |
| `sendemail-validate` | signs `git send-email` patches with patatt ([git send-email](git-send-email.md)) | `dot_config/git/template`, with credentials only |

A repository that predates a hook gets it from `git init` inside it, which only adds what is missing and never replaces a hook that is already there. The loop in [git send-email](git-send-email.md#signing) does every repository under `~/repositories` at once.

## pre-commit

The `pre-commit`, `commit-msg` and `pre-push` hooks are pre-commit's own. `00-{linux,macos}/101-pre-commit-templatedir` (sharing `.chezmoitemplates/pre-commit-templatedir.sh`) and `00-nt/502-pre-commit-templatedir` run `pre-commit init-templatedir --hook-type pre-commit --hook-type commit-msg --hook-type pre-push ~/.config/git/template` on every apply, after the python-tooling scripts install pre-commit: brew's formula on macOS and Linux, a uv tool on Windows. That way the hook follows pre-commit's template as it changes. Each host writes its own copy, because the hook has the absolute path of pre-commit's Python written into it. On brew hosts that path is under `opt/`, which survives upgrades. On Windows the file has CRLF line endings, which Git for Windows runs fine.

- **No `.pre-commit-config.yaml`:** pre-commit says it is skipping, and the commit goes ahead.
- **Not installed:** with neither its interpreter path nor `pre-commit` on `PATH` working, the hook stops every commit, in any repository. `git commit --no-verify` gets past it.
- **`pre-commit install`** in a repository replaces the copy with its per-repository hook, as usual. It recognizes the copy as its own by its `# ID:` line, so it keeps no `pre-commit.legacy`.

## Git LFS

<!-- LTeX: rules-=UPPERCASE_SENTENCE_START -->
Git LFS uploads the objects a push's commits point to from a pre-push hook, which `git lfs install` and `git lfs update` write as `hooks/pre-push`. Here that is pre-commit's, which Git LFS won't replace, so the template carries Git LFS's hook as `hooks/pre-push.legacy`. pre-commit's `pre-push` runs it first, with the same arguments and the refs on its standard input, and a failure stops the push (`_run_legacy` in pre-commit's `hook_impl.py`). Without it, a push sends the pointers and not the files.

It is the hook `git lfs update` writes (`git-lfs` 3.8.1), but for two lines:

- **Its shebang is `#!/usr/bin/env sh`,** not `#!/bin/sh`. pre-commit reads a `.legacy` hook's shebang itself, finding a program on `PATH` only through `env`, and Windows has no `/bin/sh`: a push there failed with ``Executable `/bin/sh` not found`` until it changed.
<!-- LTeX: rules#=UPPERCASE_SENTENCE_START -->
- **Without `git-lfs` it does nothing,** where Git LFS's stops the push. It is in every repository, and with `filter.lfs.required` set (`dot_gitconfig.tmpl`), no LFS file can be committed without `git-lfs`.

`pre-commit init-templatedir` installs with overwrite, which deletes a hook's `.legacy`, so the hookscripts above move `pre-push.legacy` out of the template while it runs and put it back. `pre-commit install -f` in a repository deletes it the same way, and `git init` brings it back; without `-f`, pre-commit keeps it.

Git LFS's other hooks, `post-checkout`, `post-commit` and `post-merge`, aren't in the template: they serve only file locking, making files marked `lockable` read-only until they are locked.
