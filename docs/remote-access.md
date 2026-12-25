# Remote access

Linux desktops serve their desktop with
[Sunshine](https://docs.lizardbyte.dev/projects/sunshine/latest/), which
[Moonlight](https://moonlight-stream.org/) connects to. Sunshine was chosen for
its low latency. GNOME's own Desktop Sharing (RDP) also stops while the screen
is locked, and Sunshine's KMS capture reads the display underneath GNOME.

## What every host gets

- **Sunshine**, on headful Linux machines of their own: from LizardByte's COPR
  on Fedora, layered on an atomic host, and from their Cloudsmith repository on
  Ubuntu 26.04. `150-user-services` enables its unit, which starts with the
  graphical session. Its settings and pairings live in
  `~/.local/state/sunshine` (`.chezmoidata/state-links.toml`).
  It captures through KMS only and listens on IPv4 and IPv6.
- **Moonlight**, on every headful host.
- **No suspend on mains**, for a desktop (`.chassis.type`), so that it stays
  reachable: `032-desktop-power` for GNOME's login screen and for macOS,
  `155-desktop-idle` for a GNOME session, `232-desktop-power` for Windows. On
  a UPS's battery, and on a laptop, nothing changes.
- **Wake-on-LAN**, for a desktop, on its wired interfaces: the two
  `desktop-power` scripts turn it on. The firmware has to allow it too. On
  `minilith`'s ASRock board that is under ACPI Configuration: `PCIE Devices
  Power On` and `I219 LAN Power On`.

Windows and macOS hosts don't serve Sunshine, as the operator decided.

## What a single host gets

`.chezmoidata/remote-access.toml` names the hosts.

- **A virtual display**, for a host whose monitors can all be away, as behind a
  KVM. A connector with nothing in it is forced on with an EDID that
  `tools/make-virtual-edid.py` writes: 2560x1440, at 120 Hz or 60 Hz. GNOME
  keeps a layout for each set of monitors, so with the real ones connected,
  turn the virtual one off once in Settings, under Displays. GNOME then uses it
  only when it is the only one. Atomic Fedora only.
- **Unattended**: GDM logs the user in at boot, and the session never blanks or
  locks on its own. Locking it by hand still works, and Moonlight can type the
  password.

## Setting up a host

1. Apply, and reboot: an atomic host layers Sunshine and takes the virtual
   display's kernel arguments at the next boot.
2. Apply again, which enables Sunshine's unit, and log out and back in, or
   reboot.
3. Set a username and password on Sunshine's web page, and enter there the PIN
   that Moonlight shows when it first connects. Open the page as
   `https://localhost:47990`, on the host or through
   `ssh -L 47990:localhost:47990 <host>`: from any other address it refuses to
   save, as the operator is content to leave it. Over plain `http://` it sends
   an empty reply.

Fedora Workstation's firewall zone already allows Sunshine's ports.

Two things stand before an unattended boot, and neither is set up here:

- An encrypted disk asks for its passphrase before the system starts. Bazzite
  can unlock it with the TPM instead (`ujust setup-luks-tpm-unlock`).
- An automatic login leaves the login keyring locked, so the first program that
  wants a secret from it asks for the password.
