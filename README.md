# Omarchy 4.6 — MacBook Pro 2016 Hardware Fix

Script for **Omarchy 4.6** (Arch Linux) on **2016–2017 Touch Bar MacBook Pros** (Apple T1 / Broadcom `BCM43602`).

## What `omarchy-mbp2016-fix.sh` Does

- **Broadcom `BCM43602` Wi-Fi (`--wifi`)**: Verifies PCI ID `14e4:43ba`, strips CRLF from the Apple NVRAM calibration file (`/lib/firmware/brcm/brcmfmac43602-pcie.txt` + model symlink), injects your real MAC address (preserving Apple's `ccode=X3`/`regrev=15`), configures `wireless-regdb` (`/etc/conf.d/wireless-regdom`), adds a persistent udev rule to keep `power_save off`, reloads `brcmfmac`, and **auto-rolls back** if the Wi-Fi interface doesn't come back.
- **Apple T1 Touch Bar (`--touchbar`)**: Installs `AJ-dev-i60/t1-touchbar` via DKMS with the mandatory `options apple_ibridge skip_acpi_power=1` freeze guard, installs bundled udev rules, and enables auto-load at boot. *(If `lsusb` shows `05ac:1281` instead of `05ac:8600`, restore T1 EFI firmware first via [t1-revive](https://github.com/niconistal/t1-revive).)*
- **Fast DNS (`--dns`)**: Adds a `systemd-resolved` drop-in (`/etc/systemd/resolved.conf.d/99-omarchy-fast-dns.conf`).
- **Arch Mirrors (`--mirrors`)**: Optional Arch mirrorlist refresh via `reflector`.
- **Rollback & Diagnostics (`--rollback-wifi`, `--diag`)**: Restores/removes Wi-Fi/DNS overrides, reloads `brcmfmac` + network services, and prints PCI/module/rfkill/`dmesg` diagnostics.

## Usage

```bash
git clone git@github.com:zonshy/omarchy.git
cd omarchy
chmod +x omarchy-mbp2016-fix.sh

# Undo Wi-Fi/DNS changes & reload driver (add --poweroff for cold reset if BCM43602 crashed)
sudo ./omarchy-mbp2016-fix.sh --rollback-wifi
sudo ./omarchy-mbp2016-fix.sh --rollback-wifi --poweroff

# Inspect PCI, firmware, rfkill, and dmesg
sudo ./omarchy-mbp2016-fix.sh --diag

# Run Wi-Fi + Touch Bar + DNS fixes (set your 2-letter country code, e.g. CN, HK, US)
sudo ./omarchy-mbp2016-fix.sh --country CN

# Or run individual sections:
sudo ./omarchy-mbp2016-fix.sh --wifi --country CN
sudo ./omarchy-mbp2016-fix.sh --touchbar
sudo ./omarchy-mbp2016-fix.sh --dns --mirrors
```

After finishing (or if BCM43602 stays wedged after a failed reload), perform a **full cold shutdown** (`sudo poweroff`, wait ~10s, then power on) so Apple's EFI resets the PCIe Wi-Fi card and T1 chip cleanly.

## Emergency Boot Recovery

If boot hangs after enabling the Touch Bar driver, press `E` in Limine and append:

```text
modprobe.blacklist=apple_ibridge,apple_touchbar
```
