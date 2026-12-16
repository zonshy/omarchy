# Omarchy 4.6 — MacBook Pro 2016 Hardware Fix

Script for **Omarchy 4.6** (Arch Linux) on **2016–2017 Touch Bar MacBook Pros** (Apple T1 / Broadcom `BCM43602`).

## What `omarchy-mbp2016-fix.sh` Fixes

- **Broadcom `BCM43602` Wi-Fi (`--wifi`)**: Installs the Apple NVRAM calibration file (`/lib/firmware/brcm/brcmfmac43602-pcie.txt`) with your real MAC address and country code, adds `options brcmfmac feature_disable=0x82000`, configures `wireless-regdb` (`/etc/conf.d/wireless-regdom`), adds a persistent udev rule to keep `power_save off`, and reloads `brcmfmac`.
- **Apple T1 Touch Bar (`--touchbar`)**: Installs `AJ-dev-i60/t1-touchbar` via DKMS with the mandatory `options apple_ibridge skip_acpi_power=1` freeze guard, installs bundled udev rules, and enables auto-load at boot. *(Note: if `lsusb` shows `05ac:1281` instead of `05ac:8600`, restore T1 EFI firmware first via [t1-revive](https://github.com/niconistal/t1-revive).)*
- **Fast DNS (`--dns`)**: Adds a `systemd-resolved` drop-in (`/etc/systemd/resolved.conf.d/99-omarchy-fast-dns.conf`).
- **Arch Mirrors (`--mirrors`)**: Optional Arch mirrorlist refresh via `reflector`.

## Usage

```bash
git clone git@github.com:zonshy/omarchy.git
cd omarchy
chmod +x omarchy-mbp2016-fix.sh

# Run Wi-Fi + Touch Bar + DNS fixes (set your 2-letter country code, e.g. CN, HK, US)
sudo ./omarchy-mbp2016-fix.sh --country CN

# Or run individual sections:
sudo ./omarchy-mbp2016-fix.sh --wifi --country CN
sudo ./omarchy-mbp2016-fix.sh --touchbar
sudo ./omarchy-mbp2016-fix.sh --dns --mirrors
```

After finishing, perform a **full cold shutdown** (`sudo poweroff`, wait ~10s, then power on) so Apple's EFI initializes the T1 and Wi-Fi hardware cleanly.

## Emergency Boot Recovery

If boot hangs after enabling the Touch Bar driver, press `E` in Limine and append:

```text
modprobe.blacklist=apple_ibridge,apple_touchbar
```
