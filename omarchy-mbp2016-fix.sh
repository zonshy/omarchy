#!/usr/bin/env bash
# Omarchy 4.6 (Arch Linux) hardware fix script for 2016-2017 MacBook Pro (T1 / BCM43602)
# Covers:
#   1. Safe Wi-Fi tuning (--wifi): disable power_save + NetworkManager tuning + regdb country code
#   2. BCM43602 Apple NVRAM (--wifi-nvram): uses bundled proven Omarchy T1 NVRAM (fixes -86 dBm / 2.4GHz-only)
#   3. Fast DNS (--dns) & Arch mirrorlist optimization (--mirrors)
#   4. Apple T1 Touch Bar DKMS driver (--touchbar): AJ-dev-i60/t1-touchbar + skip_acpi_power=1 guard
#   5. Diagnostics (--diag) & Wi-Fi rollback (--rollback-wifi [--poweroff])

set -euo pipefail

SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
COUNTRY="CN"
CUSTOM_MAC=""
DO_WIFI=0
DO_WIFI_NVRAM=0
DO_TOUCHBAR=0
DO_DNS=0
DO_MIRRORS=0
DO_ROLLBACK_WIFI=0
DO_DIAG=0
DO_POWEROFF=0
EXPLICIT_SECTION=0

usage() {
  cat <<'EOF'
Usage: sudo ./omarchy-mbp2016-fix.sh [OPTIONS]

Options:
  --all               Run safe --wifi, --dns, --mirrors, and --touchbar (default if no flags given)
  --wifi              Safe Wi-Fi tuning: power_save off, NetworkManager configs, wireless-regdb
  --wifi-nvram        Install bundled BCM43602 Apple NVRAM (fixes -86 dBm signal & unlocks 5 GHz)
                      Does NOT live-unload brcmfmac; reboot or add --poweroff to activate cleanly
  --mac <MAC>         Optional Wi-Fi MAC for --wifi-nvram (default: real MAC or deterministic 02:...)
  --dns               Configure fast DNS servers in systemd-resolved
  --mirrors           Refresh Arch pacman mirrorlist using reflector (uses --country when CN)
  --touchbar          Install T1 Touch Bar DKMS driver (with skip_acpi_power=1 freeze guard)
  --diag              Show hardware, Wi-Fi signal/bitrate/power_save/regdom, curl speed test & dmesg
  --rollback-wifi     Undo Wi-Fi/DNS/NVRAM changes, remove brcmfmac43602*.txt, reload driver
  --poweroff          Cold power-off after fix/rollback (resets BCM43602 SRAM & T1 EFI cleanly)
  --country <CC>      2-letter ISO country code for wireless-regdb/cfg80211 (default: CN)
  -h, --help          Show this help

Examples:
  sudo ./omarchy-mbp2016-fix.sh --diag
  sudo ./omarchy-mbp2016-fix.sh --wifi --wifi-nvram --country CN --poweroff
  sudo ./omarchy-mbp2016-fix.sh --dns --mirrors --country CN
  sudo ./omarchy-mbp2016-fix.sh --touchbar
  sudo ./omarchy-mbp2016-fix.sh --rollback-wifi --poweroff
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --all)
      DO_WIFI=1; DO_DNS=1; DO_MIRRORS=1; DO_TOUCHBAR=1; EXPLICIT_SECTION=1
      shift
      ;;
    --wifi)
      DO_WIFI=1; EXPLICIT_SECTION=1
      shift
      ;;
    --wifi-nvram)
      DO_WIFI_NVRAM=1; EXPLICIT_SECTION=1
      shift
      ;;
    --mac)
      [[ $# -ge 2 ]] || { echo "Error: --mac requires AA:BB:CC:DD:EE:FF" >&2; exit 2; }
      CUSTOM_MAC="${2,,}"
      shift 2
      ;;
    --touchbar)
      DO_TOUCHBAR=1; EXPLICIT_SECTION=1
      shift
      ;;
    --dns)
      DO_DNS=1; EXPLICIT_SECTION=1
      shift
      ;;
    --mirrors)
      DO_MIRRORS=1; EXPLICIT_SECTION=1
      shift
      ;;
    --rollback-wifi|--restore-wifi)
      DO_ROLLBACK_WIFI=1; EXPLICIT_SECTION=1
      shift
      ;;
    --poweroff)
      DO_POWEROFF=1
      shift
      ;;
    --diag)
      DO_DIAG=1; EXPLICIT_SECTION=1
      shift
      ;;
    --country)
      [[ $# -ge 2 ]] || { echo "Error: --country requires a 2-letter code" >&2; exit 2; }
      COUNTRY="${2^^}"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Error: unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ "$EXPLICIT_SECTION" -eq 0 ]]; then
  DO_WIFI=1
  DO_DNS=1
  DO_MIRRORS=1
  DO_TOUCHBAR=1
fi

if [[ "$EUID" -ne 0 ]]; then
  echo "Error: please run as root (e.g. sudo $0 $*)" >&2
  exit 1
fi

if [[ ! "$COUNTRY" =~ ^[A-Z]{2}$ ]]; then
  echo "Error: invalid --country '$COUNTRY' (expected 2-letter ISO code like CN, HK, US)" >&2
  exit 2
fi

if [[ -n "$CUSTOM_MAC" && ! "$CUSTOM_MAC" =~ ^([0-9a-f]{2}:){5}[0-9a-f]{2}$ ]]; then
  echo "Error: invalid --mac '$CUSTOM_MAC' (expected aa:bb:cc:dd:ee:ff)" >&2
  exit 2
fi

log()  { printf '\n\033[1;32m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[WARN]\033[0m %s\n' "$*" >&2; }
err()  { printf '\033[1;31m[ERR]\033[0m %s\n' "$*" >&2; }

detect_product() {
  if [[ -r /sys/class/dmi/id/product_name ]]; then
    cat /sys/class/dmi/id/product_name
  else
    echo "unknown"
  fi
}

detect_kernel_pkgbase() {
  local krel pkgbase
  krel="$(uname -r)"
  if [[ -r "/usr/lib/modules/${krel}/pkgbase" ]]; then
    pkgbase="$(cat "/usr/lib/modules/${krel}/pkgbase")"
    if [[ -n "$pkgbase" ]]; then
      echo "$pkgbase"
      return 0
    fi
  fi
  case "$krel" in
    *omarchy*)  echo "linux-omarchy" ;;
    *lts*)      echo "linux-lts" ;;
    *zen*)      echo "linux-zen" ;;
    *hardened*) echo "linux-hardened" ;;
    *)          echo "linux" ;;
  esac
}

resolve_target_kernel() {
  local running kdir kver best=""
  running="$(uname -r)"
  # Prefer running kernel if both its modules tree and headers exist
  if [[ -d "/usr/lib/modules/${running}/kernel" && -d "/usr/lib/modules/${running}/build" ]]; then
    echo "$running"
    return 0
  fi
  # Otherwise pick the newest installed kernel that has BOTH kernel/ and build/
  while IFS= read -r kdir; do
    [[ -n "$kdir" ]] || continue
    kver="$(basename "$kdir")"
    if [[ -d "${kdir}/kernel" && -d "${kdir}/build" ]]; then
      best="$kver"
    fi
  done < <(find /usr/lib/modules -mindepth 1 -maxdepth 1 -type d | sort -V)

  if [[ -n "$best" ]]; then
    echo "$best"
    return 0
  fi
  return 1
}

choose_wifi_mac() {
  if [[ -n "$CUSTOM_MAC" ]]; then
    echo "$CUSTOM_MAC"
    return 0
  fi

  local wifi_if cur_mac=""
  wifi_if="$(iw dev 2>/dev/null | awk '/Interface/{print $2; exit}' || true)"
  if [[ -n "$wifi_if" && -r "/sys/class/net/${wifi_if}/address" ]]; then
    cur_mac="$(tr '[:upper:]' '[:lower:]' < "/sys/class/net/${wifi_if}/address")"
  fi

  # If current MAC is a real non-Broadcom-fallback MAC, keep it
  if [[ "$cur_mac" =~ ^([0-9a-f]{2}:){5}[0-9a-f]{2}$ ]] && [[ "$cur_mac" != 00:90:4c:* ]]; then
    echo "$cur_mac"
    return 0
  fi

  # Otherwise derive a deterministic, valid locally-administered unicast MAC from machine-id
  local seed hex
  if [[ -r /etc/machine-id ]]; then
    seed="$(cat /etc/machine-id)"
  else
    seed="$(hostname)-$(detect_product)"
  fi
  hex="$(printf '%s' "$seed" | sha256sum | awk '{print $1}')"
  printf '02:%s:%s:%s:%s:%s\n' "${hex:0:2}" "${hex:2:2}" "${hex:4:2}" "${hex:6:2}" "${hex:8:2}"
}

check_hardware() {
  local product
  product="$(detect_product)"
  log "Detected hardware: ${product} | Kernel: $(uname -r)"
  if [[ "$product" != MacBookPro13,* && "$product" != MacBookPro14,* ]]; then
    warn "Product '$product' is not MacBookPro13,x or 14,x. Proceeding anyway, verify your hardware."
  fi
}

run_diag() {
  log "Hardware, Wi-Fi & network speed diagnostics"
  echo "--- Product ---"
  detect_product
  echo "--- Kernel ---"
  uname -a
  echo "--- PCI Network Devices ---"
  lspci -nn | grep -iE "network|broadcom|wireless|wifi" || echo "(none found)"
  echo "--- Loaded Wi-Fi / T1 Modules ---"
  lsmod | grep -iE "^(brcm|wl|apple_ibridge|apple_touchbar)" || echo "(none loaded)"
  echo "--- Modprobe Blacklists / Options ---"
  grep -rn -iE "brcm|broadcom|cfg80211|apple_ibridge|apple_touchbar" /etc/modprobe.d/ /usr/lib/modprobe.d/ 2>/dev/null || echo "(none)"
  echo "--- Firmware Files (brcmfmac43602*) ---"
  ls -la /lib/firmware/brcm/brcmfmac43602* 2>/dev/null || echo "(none)"
  echo "--- rfkill ---"
  rfkill list 2>/dev/null || echo "(rfkill unavailable)"
  echo "--- ip link ---"
  ip -br link
  echo "--- Wi-Fi Bands / Link / Power Save / Regdom ---"
  iw phy 2>/dev/null | grep -E "^\s*Band [0-9]:" || true
  local wifi_if
  wifi_if="$(iw dev 2>/dev/null | awk '/Interface/{print $2; exit}' || true)"
  if [[ -n "$wifi_if" ]]; then
    echo "Interface: ${wifi_if}"
    iw dev "$wifi_if" link || true
    iw dev "$wifi_if" get power_save || true
  else
    echo "(no active Wi-Fi interface)"
  fi
  iw reg get 2>/dev/null | head -n 6 || true
  echo "--- Network Services ---"
  for svc in iwd NetworkManager systemd-networkd systemd-resolved; do
    printf "%-20s %s\n" "$svc" "$(systemctl is-active "$svc" 2>/dev/null || true)"
  done
  echo "--- DNS & Download Speed Probe (TUNA Arch core.db) ---"
  if command -v curl >/dev/null 2>&1; then
    curl --max-time 15 -w "dns:%{time_namelookup}s connect:%{time_connect}s total:%{time_total}s speed:%{speed_download}B/s\n" \
      -o /dev/null -s https://mirrors.tuna.tsinghua.edu.cn/archlinux/core/os/x86_64/core.db || echo "(curl probe failed)"
  else
    echo "(curl not installed)"
  fi
  echo "--- Recent dmesg (brcm / ibridge / touchbar) ---"
  dmesg | grep -iE "brcm|ibridge|touchbar" | tail -n 30 || true
  if dmesg | grep -qiE "brcmf_fw_crashed|dongle is not responding"; then
    warn "Detected BCM43602 firmware crash (brcmf_fw_crashed / dongle not responding)."
    warn "Run: sudo $0 --rollback-wifi --poweroff  (then unplug charger, wait 15s, power on)."
  fi
}

rollback_wifi() {
  log "Rolling back Wi-Fi and DNS changes"

  local nvram_path="/lib/firmware/brcm/brcmfmac43602-pcie.txt"
  rm -f /lib/firmware/brcm/brcmfmac43602-pcie*.txt
  if [[ -f "${nvram_path}.bak" ]]; then
    mv -f "${nvram_path}.bak" "$nvram_path"
    echo "Restored original ${nvram_path} from backup."
  else
    echo "Removed all /lib/firmware/brcm/brcmfmac43602-pcie*.txt files."
  fi

  rm -f /etc/modprobe.d/brcmfmac.conf \
        /etc/modprobe.d/cfg80211.conf \
        /etc/udev/rules.d/81-wifi-powersave.rules \
        /etc/NetworkManager/conf.d/no-mac-rand.conf \
        /etc/NetworkManager/conf.d/wifi-powersave.conf \
        /etc/NetworkManager/dispatcher.d/99-wifi-txpower \
        /etc/systemd/resolved.conf.d/99-omarchy-fast-dns.conf

  echo "--- Remaining brcmfmac43602 firmware files (should be stock .bin/.bin.zst only) ---"
  ls -la /lib/firmware/brcm/brcmfmac43602* 2>/dev/null || echo "(none)"

  udevadm control --reload-rules || true
  rfkill unblock all 2>/dev/null || true

  log "Reloading brcmfmac and restarting network services"
  modprobe -r brcmfmac_wcc brcmfmac 2>/dev/null || modprobe -r brcmfmac 2>/dev/null || true
  sleep 1
  modprobe brcmfmac || warn "modprobe brcmfmac failed (check dmesg below)"
  sleep 2

  for svc in iwd NetworkManager systemd-networkd systemd-resolved; do
    if systemctl is-enabled --quiet "$svc" 2>/dev/null || systemctl is-active --quiet "$svc" 2>/dev/null; then
      systemctl restart "$svc" || true
    fi
  done

  local wifi_if
  wifi_if="$(iw dev 2>/dev/null | awk '/Interface/{print $2; exit}' || true)"
  if [[ -n "$wifi_if" ]]; then
    echo "Wi-Fi interface is up: ${wifi_if}"
    ip -br link show "$wifi_if" || true
  else
    warn "No Wi-Fi interface appeared after reload."
    if dmesg | grep -qiE "brcmf_fw_crashed|dongle is not responding"; then
      warn "BCM43602 firmware is halted/crashed in SRAM (brcmf_fw_crashed / err=-5)."
    fi
    warn "A normal 'reboot' does NOT reset BCM43602 PCIe standby power!"
    warn "You MUST do a full cold power-off: run 'sudo poweroff', unplug charger, wait 15s, then power on."
    dmesg | grep -i brcm | tail -n 25 || true
  fi
}

fix_wifi_safe() {
  log "Applying zero-risk Wi-Fi optimizations (country=${COUNTRY}, power_save=off, NetworkManager)"

  if ! command -v iw >/dev/null 2>&1 || [[ ! -f /etc/conf.d/wireless-regdom ]]; then
    pacman -S --needed --noconfirm iw wireless-regdb || warn "pacman skipped (offline/slow); continuing local configs"
  fi

  # 1. Persistent wireless regulatory domain (cfg80211 + wireless-regdom)
  printf 'options cfg80211 ieee80211_regdom=%s\n' "$COUNTRY" > /etc/modprobe.d/cfg80211.conf
  if [[ -f /etc/conf.d/wireless-regdom ]]; then
    sed -i 's/^WIRELESS_REGDOM=/#WIRELESS_REGDOM=/' /etc/conf.d/wireless-regdom
    if grep -q "^#WIRELESS_REGDOM=\"${COUNTRY}\"" /etc/conf.d/wireless-regdom; then
      sed -i "s/^#WIRELESS_REGDOM=\"${COUNTRY}\"/WIRELESS_REGDOM=\"${COUNTRY}\"/" /etc/conf.d/wireless-regdom
    else
      echo "WIRELESS_REGDOM=\"${COUNTRY}\"" >> /etc/conf.d/wireless-regdom
    fi
  fi
  iw reg set "$COUNTRY" 2>/dev/null || true

  # 2. Persistent udev rule to keep Wi-Fi power_save off
  cat > /etc/udev/rules.d/81-wifi-powersave.rules <<'EOF'
ACTION=="add", SUBSYSTEM=="net", KERNEL=="wl*", RUN+="/usr/bin/iw dev $name set power_save off"
EOF
  udevadm control --reload-rules || true

  # 3. NetworkManager optimizations for BCM43602 (disable scan MAC randomization & Wi-Fi powersave)
  if [[ -d /etc/NetworkManager ]]; then
    mkdir -p /etc/NetworkManager/conf.d /etc/NetworkManager/dispatcher.d
    cat > /etc/NetworkManager/conf.d/no-mac-rand.conf <<'EOF'
[device]
wifi.scan-rand-mac-address=no
EOF
    cat > /etc/NetworkManager/conf.d/wifi-powersave.conf <<'EOF'
[connection]
wifi.powersave = 2
EOF
    cat > /etc/NetworkManager/dispatcher.d/99-wifi-txpower <<'EOF'
#!/bin/sh
case "$1" in
    wl*)
        if [ "$2" = "up" ] && command -v iw >/dev/null 2>&1; then
            iw dev "$1" set power_save off 2>/dev/null || true
            iw dev "$1" set txpower fixed 2300 2>/dev/null || true
        fi
        ;;
esac
EOF
    chmod 0755 /etc/NetworkManager/dispatcher.d/99-wifi-txpower
  fi

  local wifi_if
  wifi_if="$(iw dev 2>/dev/null | awk '/Interface/{print $2; exit}' || true)"
  if [[ -n "$wifi_if" ]]; then
    iw dev "$wifi_if" set power_save off 2>/dev/null || true
    echo "Current Wi-Fi status (${wifi_if}):"
    iw dev "$wifi_if" link || true
    iw dev "$wifi_if" get power_save || true
  else
    warn "No active Wi-Fi interface found via 'iw dev'."
  fi
  iw reg get 2>/dev/null | head -n 5 || true
  echo "Safe Wi-Fi optimization applied."
}

fix_wifi_nvram() {
  log "Installing proven Omarchy T1 BCM43602 NVRAM (fixes -86 dBm / 2.4GHz-only)"

  if ! lspci -nn | grep -qi "14e4:43ba"; then
    err "Broadcom BCM43602 (PCI ID 14e4:43ba) not detected by lspci."
    lspci -nn | grep -iE "network|broadcom|wireless" || true
    err "Refusing to install BCM43602 NVRAM onto a different Wi-Fi chip."
    return 1
  fi

  local src_nvram="${SCRIPT_DIR}/firmware/brcmfmac43602-pcie.txt"
  local tmp_nvram
  tmp_nvram="$(mktemp)"
  trap 'rm -f "$tmp_nvram"' RETURN

  if [[ -r "$src_nvram" ]]; then
    echo "Using bundled NVRAM: ${src_nvram}"
    tr -d '\r' < "$src_nvram" > "$tmp_nvram"
  else
    echo "Bundled NVRAM not found; fetching from nohzafk/omarchy-macbookpro-t1..."
    curl -fsSL "https://raw.githubusercontent.com/nohzafk/omarchy-macbookpro-t1/main/firmware/brcmfmac43602-pcie.txt" \
      | tr -d '\r' > "$tmp_nvram"
  fi

  if ! grep -q '^devid=0x43ba' "$tmp_nvram" || ! grep -q '^macaddr=' "$tmp_nvram"; then
    err "NVRAM file failed validation (missing devid=0x43ba or macaddr=); aborting."
    return 1
  fi

  local target_mac
  target_mac="$(choose_wifi_mac)"
  echo "Setting macaddr=${target_mac} (keeping Apple ccode=00 / regrev=245 / boardflags untouched)"
  sed -i "s/^macaddr=.*/macaddr=${target_mac}/" "$tmp_nvram"

  # Remove any old modprobe brcmfmac.conf that could conflict
  rm -f /etc/modprobe.d/brcmfmac.conf

  local nvram_path="/lib/firmware/brcm/brcmfmac43602-pcie.txt"
  local product
  product="$(detect_product)"
  mkdir -p /lib/firmware/brcm
  if [[ -f "$nvram_path" && ! -f "${nvram_path}.bak" ]]; then
    cp -a "$nvram_path" "${nvram_path}.bak"
  fi

  install -m 0644 "$tmp_nvram" "$nvram_path"
  if [[ "$product" == MacBookPro13,* || "$product" == MacBookPro14,* ]]; then
    ln -sf "brcmfmac43602-pcie.txt" "/lib/firmware/brcm/brcmfmac43602-pcie.Apple Inc.-${product}.txt"
  fi
  rm -f "$tmp_nvram"
  trap - RETURN

  echo "Installed ${nvram_path}:"
  ls -la /lib/firmware/brcm/brcmfmac43602*

  # IMPORTANT: Do NOT live-unload brcmfmac while NetworkManager holds it (can wedge BCM43602).
  echo
  echo "NVRAM installed cleanly. A full reboot/cold power-off is required to load it"
  echo "(skipping live rmmod because NetworkManager holds brcmfmac and live reload can wedge BCM43602)."
  echo "After reboot, verify with: sudo $0 --diag"
}

fix_touchbar() {
  log "Installing Apple T1 Touch Bar DKMS driver (AJ-dev-i60/t1-touchbar)"

  if command -v lsusb >/dev/null 2>&1; then
    if lsusb | grep -qi "05ac:8600"; then
      echo "Found Apple iBridge T1 device (05ac:8600)."
    elif lsusb | grep -qi "05ac:1281"; then
      warn "T1 chip is in recovery mode (05ac:1281) — EFI/APPLE/EMBEDDEDOS firmware is missing!"
      warn "Restore T1 firmware with https://github.com/niconistal/t1-revive before expecting the Touch Bar to light up."
    else
      warn "Apple iBridge (05ac:8600) not seen in lsusb. You may need to restore T1 EFI firmware (t1-revive) and cold-boot."
    fi
  fi

  local running_krel pkgbase headers_pkg target_krel
  running_krel="$(uname -r)"
  pkgbase="$(detect_kernel_pkgbase)"
  headers_pkg="${pkgbase}-headers"

  if [[ -d "/usr/lib/modules/${running_krel}/build" && -d "/usr/lib/modules/${running_krel}/kernel" ]]; then
    echo "Matching headers already present for running kernel ${running_krel}."
    pacman -S --needed --noconfirm dkms base-devel pahole git usbutils
  else
    # Sync ONLY the kernel, its headers, and all installed repo-backed ${pkgbase}-* modules
    # (e.g. linux-omarchy-xpadneo) together. This avoids unrelated broken desktop packages
    # during full -Syu (like hyprgraphics / dotnet-runtime / pinta) while keeping kernel deps matched.
    echo "Syncing ${pkgbase}, ${headers_pkg}, and installed ${pkgbase}-* modules together..."
    pacman -Sy --noconfirm
    local kernel_deps=()
    mapfile -t kernel_deps < <(comm -12 <(pacman -Qq | grep "^${pkgbase}-" | sort || true) <(pacman -Slq | sort))
    echo "Kernel package set: ${pkgbase} ${headers_pkg} ${kernel_deps[*]:-}"
    pacman -S --needed --noconfirm "$pkgbase" "$headers_pkg" ${kernel_deps[@]+"${kernel_deps[@]}"} dkms base-devel pahole git usbutils
  fi

  if ! target_krel="$(resolve_target_kernel)"; then
    err "Could not find any kernel under /usr/lib/modules with both kernel/ and build/ directories."
    ls -la /usr/lib/modules/ || true
    return 1
  fi
  echo "Target DKMS kernel: ${target_krel} (currently running: ${running_krel})"

  cat > /etc/modprobe.d/apple-touchbar.conf <<'EOF'
# Mandatory on 2016-2017 T1 MacBook Pros: prevents ACPI ASOC.SOCW(1) hard freeze
options apple_ibridge skip_acpi_power=1
EOF

  if ! grep -qx 'options apple_ibridge skip_acpi_power=1' /etc/modprobe.d/apple-touchbar.conf; then
    err "Safety check failed: skip_acpi_power=1 missing from /etc/modprobe.d/apple-touchbar.conf"
    return 1
  fi

  local repo_dir="/usr/local/src/t1-touchbar"
  if [[ -d "${repo_dir}/.git" ]]; then
    git -C "$repo_dir" pull --ff-only
  else
    rm -rf "$repo_dir"
    git clone https://github.com/AJ-dev-i60/t1-touchbar.git "$repo_dir"
  fi

  local dkms_conf
  dkms_conf="$(find "$repo_dir" -maxdepth 2 -name dkms.conf | head -n 1)"
  if [[ -z "$dkms_conf" ]]; then
    err "Could not find dkms.conf inside ${repo_dir}"
    return 1
  fi
  local src_dir pkg_name pkg_ver
  src_dir="$(dirname "$dkms_conf")"
  pkg_name="$(awk -F= '/^PACKAGE_NAME/{gsub(/["'\'' \t]/,"",$2); print $2; exit}' "$dkms_conf")"
  pkg_ver="$(awk -F= '/^PACKAGE_VERSION/{gsub(/["'\'' \t]/,"",$2); print $2; exit}' "$dkms_conf")"

  if [[ -z "$pkg_name" || -z "$pkg_ver" ]]; then
    err "Failed to parse PACKAGE_NAME/PACKAGE_VERSION from ${dkms_conf}"
    return 1
  fi
  echo "DKMS package: ${pkg_name}/${pkg_ver} (from ${src_dir})"

  if dkms status | grep -q "^${pkg_name}/"; then
    while IFS= read -r existing; do
      [[ -n "$existing" ]] && dkms remove "$existing" --all || true
    done < <(dkms status | awk -F'[,:]' "/^${pkg_name}\//{print \$1}" | sort -u)
  fi

  rm -rf "/usr/src/${pkg_name}-${pkg_ver}"
  cp -a "$src_dir" "/usr/src/${pkg_name}-${pkg_ver}"

  dkms add -m "$pkg_name" -v "$pkg_ver"
  dkms build -m "$pkg_name" -v "$pkg_ver" -k "$target_krel"
  dkms install -m "$pkg_name" -v "$pkg_ver" -k "$target_krel"

  local rule_file
  while IFS= read -r rule_file; do
    [[ -n "$rule_file" ]] || continue
    install -m 0644 "$rule_file" "/etc/udev/rules.d/$(basename "$rule_file")"
    echo "Installed udev rule: $(basename "$rule_file")"
  done < <(find "$repo_dir" -maxdepth 4 -name '*.rules')
  udevadm control --reload-rules || true

  cat > /etc/modules-load.d/apple-touchbar.conf <<'EOF'
apple_ibridge
apple_touchbar
EOF

  if [[ "$target_krel" == "$running_krel" ]]; then
    modprobe apple_ibridge || warn "modprobe apple_ibridge returned non-zero (check dmesg)"
    modprobe apple_touchbar || warn "modprobe apple_touchbar returned non-zero (check dmesg)"
    dmesg | grep -iE 'ibridge|touchbar' | tail -n 20 || true
    echo "Touch Bar DKMS driver installed and loaded for ${target_krel}."
  else
    warn "Built Touch Bar DKMS driver for upgraded kernel ${target_krel} (currently running ${running_krel})."
    warn "Skipping live modprobe; reboot (or cold power-off) into ${target_krel} to activate the Touch Bar."
  fi
}

fix_dns() {
  log "Configuring fast DNS servers in systemd-resolved"
  mkdir -p /etc/systemd/resolved.conf.d
  cat > /etc/systemd/resolved.conf.d/99-omarchy-fast-dns.conf <<'EOF'
[Resolve]
DNS=1.1.1.1 223.5.5.5 8.8.8.8
FallbackDNS=1.0.0.1 8.8.4.4
Cache=yes
DNSOverTLS=no
EOF
  if systemctl is-active --quiet systemd-resolved; then
    systemctl restart systemd-resolved
  else
    systemctl enable --now systemd-resolved
  fi
  ln -sf /run/systemd/resolve/stub-resolv.conf /etc/resolv.conf
  resolvectl status | head -n 20 || true
}

fix_mirrors() {
  log "Refreshing Arch mirrorlist with reflector (country=${COUNTRY})"
  pacman -S --needed --noconfirm reflector
  if [[ -f /etc/pacman.d/mirrorlist && ! -f /etc/pacman.d/mirrorlist.bak ]]; then
    cp -a /etc/pacman.d/mirrorlist /etc/pacman.d/mirrorlist.bak
  fi
  if [[ "$COUNTRY" == "CN" ]]; then
    reflector --country China --latest 10 --protocol https --sort rate --save /etc/pacman.d/mirrorlist \
      || reflector --latest 10 --protocol https --sort rate --save /etc/pacman.d/mirrorlist
  else
    reflector --country "$COUNTRY" --latest 10 --protocol https --sort rate --save /etc/pacman.d/mirrorlist \
      || reflector --latest 10 --protocol https --sort rate --save /etc/pacman.d/mirrorlist
  fi
  echo "Updated /etc/pacman.d/mirrorlist (backup at /etc/pacman.d/mirrorlist.bak)."
}

main() {
  check_hardware

  if [[ "$DO_DIAG" -eq 1 ]]; then
    run_diag
    exit 0
  fi

  if [[ "$DO_ROLLBACK_WIFI" -eq 1 ]]; then
    rollback_wifi
    if [[ "$DO_POWEROFF" -eq 1 ]]; then
      log "Powering off in 5s to cold-reset BCM43602 PCIe SRAM (unplug charger, wait 15s, then power on)..."
      sleep 5
      poweroff
    fi
    exit 0
  fi

  [[ "$DO_DNS" -eq 1 ]] && fix_dns
  [[ "$DO_MIRRORS" -eq 1 ]] && fix_mirrors
  [[ "$DO_WIFI" -eq 1 ]] && fix_wifi_safe
  [[ "$DO_WIFI_NVRAM" -eq 1 ]] && fix_wifi_nvram
  [[ "$DO_TOUCHBAR" -eq 1 ]] && fix_touchbar

  if [[ "$DO_POWEROFF" -eq 1 ]]; then
    log "Done! Powering off in 5s for cold hardware reset (wait 15s, then power on)..."
    sleep 5
    poweroff
  fi

  log "Done!"
  cat <<'EOF'
Next steps:
  1. If you ran --wifi-nvram or --touchbar, do a FULL COLD POWER-OFF (sudo poweroff, wait ~15s, power on).
  2. After booting back up, run 'sudo ./omarchy-mbp2016-fix.sh --diag' to confirm:
     - MAC is no longer 00:90:4c:...
     - iw phy shows Band 1 AND Band 2 (5 GHz)
     - signal improves from -86 dBm to ~ -40..-55 dBm
  3. If Wi-Fi ever fails after NVRAM, run:
       sudo ./omarchy-mbp2016-fix.sh --rollback-wifi --poweroff
  4. If boot ever hangs due to the Touch Bar module, press 'E' in Limine and append:
       modprobe.blacklist=apple_ibridge,apple_touchbar
EOF
}

main
