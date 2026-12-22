# WSL: `wsl-deploy`, `wsl-enter` and `wsl-update`

Three Windows-side helpers in `~/.local/bin`, exposed to `cmd` by doskey macros in `.doskey.mac`, which run them under pwsh by full path, since `cmd` can't run a `.ps1` by name. At a PowerShell prompt, `~/.local/bin` on the user `PATH` (`00-nt/066-local-bin-path`) runs them directly, in that prompt's own PowerShell, so they work under Windows PowerShell 5.1 as well as pwsh 7.

When WSL's service is stuck, every `wsl.exe` command that needs it waits forever without a word, and `wsl --version`, which doesn't need it, still answers. So the helpers, `wslpersist` and `00-nt/105-retired-packages` give `wsl --list` 60 s to answer, through the `.chezmoitemplates/wsl-distributions.ps1` partial. When it doesn't answer, they fail, saying to run `wsl --shutdown --force`, WSL's own way to end its VM while an operation is in progress, which its help warns can lose data, and to restart Windows if that hangs too. Killing `wslservice` instead gets `wsl.exe` answering again, but leaves the old VM running with its disks attached: attaching `wslpersist.vhdx` then fails with `ERROR_SHARING_VIOLATION`. On 2026-12-16, `hcsdiag kill` hung on that VM too, and only a restart of Windows freed it.

`wsl-deploy [fedora|ubuntu]` installs the newest built image as `regulad-<flavor>`:

```console
wsl-deploy                    # newest ubuntu image for this architecture
wsl-deploy fedora
wsl-deploy.ps1 -SetDefault    # and make it what a bare `wsl` starts
```

It finds the newest unexpired `wsl-<flavor>-<arch>` artifact, downloads it to `~\Downloads` with a progress readout, and imports it to `%LOCALAPPDATA%\wsl\regulad-<flavor>`. The `.wsl` is deleted afterwards unless `-KeepDownload` is passed. Notable behaviour:

- **It is destructive.** If `regulad-<flavor>` already exists, continuing *unregisters* it — the VHD and everything in it is gone, with no undo. `~/repositories` is the exception: it lives on the [wslpersist](#wslpersist) volume. It prompts first; `-Force` skips the prompt. The unregister waits until the new image has fully downloaded, so a failed or interrupted download leaves the old instance intact.
- After the import, before the first launch, it runs `wslpersist.ps1 -Fresh` on the new instance, so OOBE's apply finds the volume mounted and `~/repositories` already linked to it.
- Every image carries the commit it was built from in `/etc/dotfiles-commit`, written by the overlay step of `.github/workflows/wsl-package.yml` and checked against the run's commit before upload. `wsl-deploy` reads it back from an installed instance (`wsl -d regulad-<flavor> -u root --exec cat /etc/dotfiles-commit`, no login shell, no OOBE) to say whether it is already the newest build or behind one; nothing in WSL tracks this on its own. Images built before the file existed report "unknown". (`wsl-deploy` used to keep this in a `deployed-from.json` beside the VHD; that is gone, and a leftover copy is inert.)
- Afterwards it offers, y/N, to make the instance the default distribution — worth taking, since the default is otherwise whatever was installed first (on older setups, Docker Desktop's `docker-desktop` distro).
- Images are published as Actions artifacts rather than release assets because they are ~5 GB against a 2 GB release-asset cap. Artifacts expire after 14 days, so if none is found, push to `master` or re-run the Docker workflow.
- Unless `-NoLaunch` is passed, the import opens a shell, which is what triggers `/etc/oobe.sh`. That reads the Bitwarden API credentials from the Windows host's own `%USERPROFILE%\.secrets\.bwrc` over DrvFs and runs the privileged apply; it will ask for the vault master password. To re-run it later: `wsl -d regulad-<flavor> -u root -- /etc/oobe.sh`.

`wsl-enter [fedora|ubuntu]` opens a shell in an already-deployed instance, in the directory you called it from:

```console
D:\repositories\foo> wsl-enter        # lands in /mnt/d/repositories/foo
```

It installs nothing and destroys nothing. Where the current directory is something WSL cannot see — a UNC path, a mapped network drive, or a non-filesystem PowerShell provider like `HKLM:` — it starts at `$HOME` and says so, rather than failing the launch and leaving you with no shell. `-NoCd` always starts at `$HOME`.

`wsl-update [fedora|ubuntu]` brings an installed instance's dotfiles up to HEAD of the chezmoi source on the Windows side, without redeploying:

```console
wsl-update                    # ubuntu: patch to HEAD, then a full apply
wsl-update fedora
wsl-update.ps1 -DryRun        # show the patch and check it applies; change nothing
wsl-update.ps1 -NoApply       # patch and re-init now, apply later
```

An instance's chezmoi source is a plain copy of the tree its image was built from (a git repository with no commits), and `/etc/dotfiles-commit` names that commit. `wsl-update` reads the file the way `wsl-deploy` does, builds the patch from that commit to HEAD with git on the Windows side (fetching first if the image's commit is not in the clone), checks it with `git apply --check` inside the instance and applies it. It then writes HEAD to `/etc/dotfiles-commit`, re-renders the chezmoi config with `chezmoi init`, keeping the instance's `populateCredentials` as it is (`useHeadless` is always off in WSL), runs `wslpersist.ps1` (below), and runs the full `chezmoi apply`, interactively, since it may ask for the Bitwarden master password. Notable behaviour:

- **The commit is recorded before the apply**, as soon as the patch is in, because the file says what the source tree is. If the apply fails, running `wsl-update` again finds nothing to patch and retries the apply.
- **Only HEAD travels.** Uncommitted changes on the Windows side are left out, with a note.
- **A patch that does not apply changes nothing**: `git apply` is all or nothing, and the check runs first. That happens when the instance's source was edited where the patch touches it.
- **HEAD behind or beside the instance's commit** (a rollback, a diverged branch) still works, since the patch makes the instance's tree HEAD's, but that undoes whatever the instance has that HEAD lacks, so it asks first; `-Force` skips the question.
- The patch is written by git itself (`--output`), never through PowerShell's pipeline, so the binary hunks for the age-encrypted files survive, and it is built with CRLF conversion, textconv and external diff tools off and `a/`/`b/` prefixes fixed, whatever the local git config says.

## wslpersist

Instances are disposable; what should outlive them lives on one more VHDX per Windows host, `%LOCALAPPDATA%\wslpersist.vhdx`, mounted at `/mnt/wsl/wslpersist` in every distro. `~/repositories` in an instance is a symlink into it (`symlink_repositories.tmpl`), as on Windows it is a symlink to `D:\repositories`. Its name, filesystem and mount options are in `.chezmoidata/wslpersist.toml`.

Linux tools working straight from `/mnt/d` are still far slower than on a Linux filesystem, even over virtiofs; `dot_wslconfig` has the measurements.

- **`wslpersist.ps1 <distro>` sets it up**, and `wsl-deploy` and `wsl-update` run it. It creates the VHDX the way WSL creates a distro's disk, sparse and without elevation, and formats it as XFS, for reflinks, with the instance's own `mkfs.xfs`. It mounts it and moves the instance's `~/repositories` onto it, entry by entry, leaving the symlink in its place. Each step is skipped once done. An entry already on the volume stops the move, except with `-Fresh`, which `wsl-deploy` passes: there the new instance's copy is dropped, since it is only what the image's apply made.
- **Space comes back to C: as files are deleted:** the VHDX is sparse and mounted with `discard`, as WSL's own disks are. It lives on C: and not on the D: Dev Drive, which is itself a VHDX that can't be sparse and never gives space back to C: (`00-nt/050-dev-drive`).
- **It is attached again at each start of the WSL VM** by `wslpersist.service`, a user unit running `~/.local/bin/wslpersist`. WSL keeps attached disks across the VM's idle shutdowns, but drops them at `wsl --shutdown` and at reboot, and has no setting to attach one at start ([microsoft/WSL#11187](https://github.com/microsoft/WSL/issues/11187)). The unit only attaches; it never formats.
- **The guard.** chezmoi turns a directory into a symlink by deleting it, contents and all, without asking. `00-linux/000-wslpersist` runs before any file is written and stops the apply while `~/repositories` is still a directory with contents in it, or while the volume isn't mounted.

## `/tmp`

Inside an instance, `/tmp` is a tmpfs, mounted by systemd's own `tmp.mount` as on a native Fedora or Ubuntu: it holds at most half the instance's memory and is emptied whenever the instance stops (`wsl --terminate`, `wsl --shutdown`, or WSL idling it out). Anything that must survive that goes in `/var/tmp`. WSL binds the WSLg X11 socket back onto `/tmp/.X11-unix` after the mount (its generated `wslg.service`). Images used to mask `tmp.mount`, which kept `/tmp` on the instance's disk; the system instance's `00-linux/003-wsl-tmp-tmpfs` unmasks it on an instance imported from one of those, and it takes effect at the instance's next boot.

## Notifications

Every Linux desktop notification goes to `org.freedesktop.Notifications` on the session bus, and nothing in WSL serves that name ([`microsoft/WSL#2466`](https://github.com/microsoft/WSL/issues/2466)). So `notify-send`, Chromium, and Claude Code's hooks in WSLg's VS Code (`toastify`, from `notify-hook.sh`) all had their notifications refused. `wsl-notify-bridge` serves the name and shows each notification as a Windows toast:

- **`~/.local/bin/wsl-notify-bridge` owns the name**, in Python with `dbus-fast` (`python3-dbus-fast`). D-Bus starts its unit, `wsl-notify-bridge.service`, at the first notification (`~/.local/share/dbus-1/services/org.freedesktop.Notifications.service`), so nothing enables it.
- **`~/.local/share/wsl-notify-bridge/toast-host.ps1` is its Windows half:** one Windows PowerShell 5.1, started through interop, which shows the toasts through WinRT and reports each one's clicks, dismissals, and failures back over the same pipe. Windows PowerShell can't subscribe to a WinRT event itself, so a few lines of C#, compiled as the host starts, relay them.
- **Each instance is an app of its own on Windows:** an AppUserModelID registered for the user, `HKCU\Software\Classes\AppUserModelId\regulad.WslNotifyBridge.<distro>`, named after the instance, so Fedora's and Ubuntu's toasts never meet. The sending program's name is the toast's attribution line.
- **It supports version 1.3 of the [specification](https://specifications.freedesktop.org/notification/1.3/)** but for icons, body markup, and sounds: actions (a click on the toast is the default action, and up to five others are its buttons), replacement, closing, expiry, urgency, persistence (a toast that times out stays in the notification center), and the `transient`, `resident` and `suppress-sound` hints. The script's header says how each maps to a toast.
- **`00-linux/151-wsl-desktop-session`** reloads the session bus's service files and restarts the bridge whenever one of its files changes.

[`ultrabig/WslNotifyd`](https://github.com/ultrabig/WslNotifyd) is the one earlier bridge that covers most of the specification. It wasn't taken: it runs on .NET 8, out of support since November 2026, and hasn't changed since March 2025; its Windows half connects back over gRPC on localhost, which needs WSL's `localhostForwarding`; its README says it doesn't support several instances running at once; and nobody packages it.

## Taskbar icons

A Wayland window whose app ID contains a dot, such as VS Code's `com.microsoft.VSCode`, shows Tux on the Windows taskbar instead of its own icon, in WSLg 1.0.79 ([`microsoft/wslg#944`](https://github.com/microsoft/wslg/issues/944)). WSLg's Weston gives a Wayland window the icon of the `.desktop` entry that matches its app ID, but it files each entry under only the last dot-separated part of the file's name (`VSCode`), and looks the window up by its whole app ID, so a dotted app ID never matches. No `.desktop` file name can work around it, and a Wayland app has no way to hand WSLg an icon of its own. An X11 window does get its own icon, but VS Code stays a Wayland client (`XDG_SESSION_TYPE` in `.chezmoitemplates/registry-user.reg`) for its scaling. The Start-menu entries WSLg makes from the same `.desktop` files do have their icons.

- [`app_list_key_from_file()`](https://github.com/microsoft/weston-mirror/blob/a7e35fdab455dce5774b43b8aff682f748307e31/rdprail-shell/app-list.c#L652-L678) files the entries.
- [`shell_surface_set_window_icon()`](https://github.com/microsoft/weston-mirror/blob/a7e35fdab455dce5774b43b8aff682f748307e31/rdprail-shell/shell.c#L378-L472) looks a window up.
