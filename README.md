# Omarchy 4.6 — MacBook Pro 2016 Hardware Fix

Script for **Omarchy 4.6** (Arch Linux) on **2016–2017 Touch Bar MacBook Pros** (Apple T1 / Broadcom `BCM43602`).

## What `omarchy-mbp2016-fix.sh` Does

- **Safe Wi-Fi Speed Fix (`--wifi`, zero crash risk)**: Installs `iw` + `wireless-regdb`, sets your country code (`/etc/conf.d/wireless-regdom` + `iw reg set`) to unlock 5 GHz channels/TX power, and disables Wi-Fi `power_save` immediately and persistently via udev (never unloads `brcmfmac`).
- **Fast DNS (`--dns`)**: Adds a `systemd-resolved` drop-in (`/etc/systemd/resolved.conf.d/99-omarchy-fast-dns.conf`).
- **Arch Mirrors (`--mirrors`)**: Refreshes `/etc/pacman.d/mirrorlist` with `reflector` (prioritizing China mirrors when `--country CN`).
- **Opt-in BCM43602 NVRAM (`--wifi-nvram`)**: Separate opt-in flag (not included in `--all` or `--wifi`). Verifies PCI ID `14e4:43ba`, strips CRLF, injects your real MAC while keeping Apple's `ccode=X3`/`regrev=15`, and **auto-rolls back** if the Wi-Fi interface doesn't come back.
- **Apple T1 Touch Bar (`--touchbar`)**: Installs `AJ-dev-i60/t1-touchbar` via DKMS with the mandatory `options apple_ibridge skip_acpi_power=1` freeze guard, installs bundled udev rules, and enables auto-load at boot. *(If `lsusb` shows `05ac:1281` instead of `05ac:8600`, restore T1 EFI firmware first via [t1-revive](https://github.com/niconistal/t1-revive).)*
- **Diagnostics & Rollback (`--diag`, `--rollback-wifi`, `--poweroff`)**: Inspects hardware, signal/bitrate, `power_save`, `regdom`, `curl` DNS/download speed, and `dmesg` (`brcmf_fw_crashed` detection), with one-command rollback + cold power-off.

## Usage

```bash
git clone git@github.com:zonshy/omarchy.git
cd omarchy
chmod +x omarchy-mbp2016-fix.sh

# 1. Diagnose signal, power_save, regdom, DNS latency, and download speed
sudo ./omarchy-mbp2016-fix.sh --diag

# 2. Safe network speed optimization (Wi-Fi power_save off + regdom + DNS + fast mirrors)
sudo ./omarchy-mbp2016-fix.sh --wifi --dns --mirrors --country CN

# 3. Install T1 Touch Bar DKMS driver
sudo ./omarchy-mbp2016-fix.sh --touchbar

# 4. Undo Wi-Fi/DNS/NVRAM changes (add --poweroff if BCM43602 crashed)
sudo ./omarchy-mbp2016-fix.sh --rollback-wifi --poweroff
```

## Emergency Boot Recovery

If boot hangs after enabling the Touch Bar driver, press `E` in Limine and append:

```text
modprobe.blacklist=apple_ibridge,apple_touchbar
```
