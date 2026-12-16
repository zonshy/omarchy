# Omarchy 4.6 — MacBook Pro 2016 Hardware Fix

Script and bundled firmware for **Omarchy 4.6** (`NetworkManager`, `linux-omarchy`) on **2016–2017 Touch Bar MacBook Pros** (`MacBookPro13,2` / `13,3`, Apple T1 + Broadcom `BCM43602`).

## What's Included

- **`firmware/brcmfmac43602-pcie.txt`**: Proven Omarchy T1 BCM43602 Apple NVRAM calibration file (pure Unix LF, `boardtype=0x61b`, `boardrev=0x1421`, `ccode=00`, `regrev=245` — lifts signal by ~26–32 dB and unlocks 5 GHz Band 2).
- **`--wifi`**: Zero-risk Wi-Fi tuning (`power_save off` via udev + NetworkManager, `wifi.scan-rand-mac-address=no`, `99-wifi-txpower`, `wireless-regdb` + `cfg80211` country code).
- **`--wifi-nvram`**: Installs the bundled `firmware/brcmfmac43602-pcie.txt` (plus `MacBookPro13,x` symlink) with a real or deterministic `02:...` MAC, without live-unloading `brcmfmac` (reboot / `--poweroff` activates it cleanly).
- **`--touchbar`**: Installs `AJ-dev-i60/t1-touchbar` via DKMS (auto-detecting `linux-omarchy-headers` from `/usr/lib/modules/$(uname -r)/pkgbase`) with mandatory `options apple_ibridge skip_acpi_power=1`.
- **`--dns` / `--mirrors` / `--diag` / `--rollback-wifi` / `--poweroff`**.

## Recommended Sequence on `MacBookPro13,2`

```bash
git pull

# 1. Fix -86 dBm / 1 Mbps Wi-Fi using bundled Omarchy T1 NVRAM + NetworkManager tuning, then cold power-off
sudo ./omarchy-mbp2016-fix.sh --wifi --wifi-nvram --country CN --poweroff
# (Wait ~15s after shutdown, then power back on)

# 2. Verify signal, 5 GHz Band 2, and download speed
sudo ./omarchy-mbp2016-fix.sh --diag

# 3. Once Wi-Fi is fast, optimize DNS/mirrors and install the T1 Touch Bar driver
sudo ./omarchy-mbp2016-fix.sh --dns --mirrors --touchbar --country CN
```

## Rollback / Recovery

```bash
# Undo Wi-Fi/NVRAM/DNS changes and cold power-off to reset BCM43602 SRAM
sudo ./omarchy-mbp2016-fix.sh --rollback-wifi --poweroff
```

If boot hangs after enabling the Touch Bar driver, press `E` in Limine and append:
```text
modprobe.blacklist=apple_ibridge,apple_touchbar
```
