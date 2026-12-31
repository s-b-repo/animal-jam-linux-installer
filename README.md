# Animal Jam on Linux (unofficial Wine installer)

Automated installer for **Animal Jam (Play Wild)** on Debian / Ubuntu / Kali
Linux, plus a Lutris installer.

Unofficial community project. The official Animal Jam desktop apps are
Windows/Mac only and Linux is not supported by WildWorks
([help page](https://help.animaljam.com/hc/en-us/articles/1260800788590-AJ-and-AJ-Classic-Desktop-Apps)).
This repo does not contain the game: it downloads WildWorks' official Windows
payload from their CDN (`ajpw-download.animaljam.com`, resolved dynamically
from `launcher.ini`) and runs it under Wine. Animal Jam / WildWorks are
trademarks of WildWorks, Inc.

## Quick install (script)

```bash
git clone https://github.com/s-b-repo/animal-jam-linux-installer.git
cd animal-jam-linux-installer
./install-animal-jam.sh
```

Or without cloning:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/s-b-repo/animal-jam-linux-installer/main/install-animal-jam.sh)"
```

The script:

1. Enables i386 and installs `wine wine32:i386 curl p7zip-full file icoutils`
   (plus `gcc` if needed for the IPv6 shim) — Debian/Ubuntu/Kali (apt) only.
2. Reads `launcher.ini` to find the current game version and payload URL
   (the URL is a rotating hash, so nothing is pinned in the script).
3. Downloads the payload (~242 MB) and the official NSIS installer, creates a
   `win64` Wine prefix, and extracts the game (~1.2 GB) to
   `…/AppData/Local/Programs/WildWorks/Animal Jam/build/Play Wild.exe`.
4. Builds the IPv6-fix shim (below), writes a launcher
   (`run-animal-jam.sh` next to the prefix) and a **Animal Jam** desktop entry
   in your applications menu.

Defaults: prefix `~/.local/share/animal-jam/prefix`. Options:

| Option | Effect |
|---|---|
| `--prefix DIR` | Use a different Wine prefix (e.g. `/tmp/opencode/animal-jam/prefix`) |
| `--temp` | Install into `/tmp/animal-jam` (wiped on reboot) |
| `--no-shim` | Skip the IPv4 shim |
| `--ipv6-sysctl` | Launcher temporarily disables IPv6 system-wide while playing |
| `--skip-apt` | Skip package installation (packages must already exist) |
| `--uninstall` | Remove prefix, launcher, shim and desktop entry |

Re-running the script updates the game when `launcher.ini` reports a new
version. AJ Classic is not covered by this script (different installer/app).

## The IPv6 quirk — and the fix

Some Wine/Proton users report Animal Jam showing a
"connect device to internet" prompt with IPv6 enabled, fixed by disabling
IPv6 / forcing IPv4 (see the reports on
[ProtonDB](https://www.protondb.com/app/822240)). Forcing IPv4 system-wide is
heavy-handed, so this repo fixes it **per-process**:

- **Default — `LD_PRELOAD` shim (`ipv4-force.c` → `ipv4-force.so`)**
  Overrides `getaddrinfo`: `AF_UNSPEC` lookups try `AF_INET` first, explicit
  `AF_INET6` requests and IPv6 literals are honoured, and if IPv4 has no
  result it falls back to the original query. No sudo, no system change, and
  it only applies to the game process (Wine + its CEF browser helper inherit
  the environment). Disable for a run with `ANIMALJAM_IPV4_ONLY=0`.
- **Opt-in — temporary sysctl mode**: run the launcher with
  `ANIMALJAM_DISABLE_IPV6=1` (or install with `--ipv6-sysctl`). While the game
  runs it sets `net.ipv6.conf.all.disable_ipv6=1` /
  `net.ipv6.conf.default.disable_ipv6=1` (via `pkexec`/`sudo`) and restores
  your previous values on exit.

Manual equivalent of the sysctl mode:

```bash
sudo sysctl -w net.ipv6.conf.all.disable_ipv6=1 net.ipv6.conf.default.disable_ipv6=1
# play, then:
sudo sysctl -w net.ipv6.conf.all.disable_ipv6=0 net.ipv6.conf.default.disable_ipv6=0
```

## Lutris

`lutris/animal-jam.yml` is a Lutris installer (Wine runner) that does the same
install and sets `LD_PRELOAD` to the compiled shim for the game entry.

- Install Lutris for your distro (e.g. `sudo apt install lutris` on Kali/Debian).
- In Lutris: **+ → Install a game from a file…** and pick `lutris/animal-jam.yml`,
  or from a terminal: `lutris -i lutris/animal-jam.yml`.
- The YAML pins the payload URL for `win64_128.1.11_2590`. When WildWorks
  rotates the payload hash in `launcher.ini`, update `version:` and the
  `payload:` URL in the YAML — or just use the script installer above, which
  resolves the current URL automatically.
- The YAML pins Lutris' `wine-ge-8-26-x86_64` build, which Lutris downloads
  automatically if you don't already have it. The IPv4 shim source is embedded
  in the YAML (`write_file`) and compiled with `/usr/bin/gcc` at install time,
  so no system Wine or network fetch is needed for the shim. Tested against
  Lutris 0.5.23 on Kali.

## Troubleshooting

- **Black screen / immediate crash**: make sure `wine32:i386` is installed
  (the downloaded components are mixed 32/64-bit), and try a fresh prefix with
  `--prefix` pointing somewhere new.
- **Wayland session**: Wine games run through XWayland here; if graphics
  misbehave, try an X11 session.
- **Game works but won't update itself**: the launcher runs `Play Wild.exe`
  directly (the same executable Steam launches). Re-run
  `install-animal-jam.sh` to pull the latest version from `launcher.ini`.
- **Not enough disk**: budget ~242 MB download + ~1.2 GB extracted game +
  the Wine prefix.

## Files

- `install-animal-jam.sh` — main automated installer/launcher generator
- `ipv4-force.c` — per-process IPv4-preference `getaddrinfo` shim (source)
- `lutris/animal-jam.yml` — Lutris installer

MIT licence for the scripts in this repo (see `LICENSE`). The game itself is
proprietary WildWorks software; no game files are distributed here.
