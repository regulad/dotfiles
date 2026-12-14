# Agent forwarding fails on a Universal Blue host (SELinux)

Found on 2026-12-14 on `minilith`, a Bazzite host. Bazzite isn't a platform this repository applies to (the preamble refuses any `ID` but `fedora`, `bluefin`, `ubuntu` and macOS), so nothing here is automated. It is written down because Bluefin is the same kind of host: atomic Fedora, `/home` a symlink to `/var/home`. It is not known whether Bluefin hits the same denial.

It matters here because `sudo` over ssh authenticates through the forwarded agent (`00-linux/025-pam-sudo-rssh`, [Hookscripts](hookscripts.md)). Without forwarding, that falls back to the password.

## Symptom

`ssh -A -vvv` ends with the server refusing to relay the agent:

```
debug1: Requesting authentication agent forwarding.
debug1: Remote: Agent forwarding disabled: couldn't create listener socket
```

`debug1: pledge: network` above it is the client's own noise. `$SSH_AUTH_SOCK` is empty in the session. Nothing is logged by `sshd` itself.

## Cause

SELinux denies `sshd-session` a read of the directory `/var/home` (label `home_root_t`), which is `/home`'s target on these images:

```
avc: denied { read } for comm="sshd-session" name="home" dev="dm-0" ino=256
  scontext=system_u:system_r:sshd_session_t:s0-s0:c0.c1023
  tcontext=system_u:object_r:home_root_t:s0 tclass=dir permissive=0
```

Inode 256 is a btrfs subvolume root. `~/.ssh` is labeled correctly (`ssh_home_t`), so `restorecon` changes nothing. OpenSSH 10.1 and later puts the forwarding socket in `~/.ssh/agent/` and not in `/tmp`, which is probably what walks the path to the home directory, but the denial alone doesn't show that.

## Check

```bash
sudo ausearch -m avc -c sshd-session -ts recent
```

A fresh denial after each `ssh -A` attempt, with the context above, is this. `sudo setenforce 0` for one test connection (from a second session, so as not to lock yourself out) and `setenforce 1` after confirms it.

## Fix

A local policy module, as CIL, which `semodule` installs without `checkpolicy` (absent on the image):

```bash
cat >/tmp/sshd-homeroot.cil <<'EOF'
(allow sshd_session_t home_root_t (dir (read)))
EOF
sudo semodule -i /tmp/sshd-homeroot.cil
```

It lives in `/etc/selinux`, which an `rpm-ostree` or `bootc` upgrade keeps. Remove it with `sudo semodule -r sshd-homeroot`. `semodule -l | grep sshd-homeroot` shows it is in.

If forwarding still fails, a `dontaudit` rule may be hiding the next denial: `sudo semodule -DB`, retry, read `ausearch` again, add what it shows to the module, then `sudo semodule -B` puts the `dontaudit` rules back.

The `audit2allow -M` route gives the same rule, but needs `policycoreutils-python-utils` (a distrobox has it).

## If it should be automated

A script in the system instance's `02-bluefin` layer (`system/.chezmoiscripts/02-bluefin/`, gated on `ID=bluefin` by `system/.chezmoiignore.tmpl`) would install the CIL module with a `run_onchange_` script. It was left out until the same denial is seen on a Bluefin host: an allow rule isn't added to a host's policy on a guess. Bazzite hosts would first need a `bazzite` case in `posix-preamble-core.sh`.
