#!/usr/bin/env bash
# Omarchy 4.6 (Arch Linux) hardware fix script for 2016-2017 MacBook Pro (T1 / BCM43602)
# Covers:
#   1. Broadcom BCM43602 Wi-Fi (Apple NVRAM calibration, regdom, power_save off)
#   2. Apple T1 Touch Bar DKMS driver (AJ-dev-i60/t1-touchbar + mandatory skip_acpi_power=1 guard)
#   3. Optional systemd-resolved DNS drop-in and Arch mirror refresh
#   4. Built-in Wi-Fi/DNS rollback (--rollback-wifi) and hardware diagnostics (--diag)

set -euo pipefail

COUNTRY="CN"
DO_WIFI=0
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
  --all               Run --wifi, --touchbar, and --dns (default if no section flags given)
  --wifi              Fix Broadcom BCM43602 Wi-Fi (NVRAM, regdom, power_save off)
  --touchbar          Install T1 Touch Bar DKMS driver (with skip_acpi_power=1 freeze guard)
  --dns               Configure fast fallback DNS in systemd-resolved
  --mirrors           Refresh Arch pacman mirrorlist using reflector
  --rollback-wifi     Undo Wi-Fi/DNS changes, remove all brcmfmac43602*.txt, reload driver
  --poweroff          Cold power-off after rollback/fix (clears wedged BCM43602 firmware SRAM)
  --diag              Print hardware, PCI, Wi-Fi interface, rfkill, and dmesg diagnostics
  --country <CC>      2-letter ISO country code for wireless-regdb (default: CN)
  -h, --help          Show this help

Examples:
  sudo ./omarchy-mbp2016-fix.sh --rollback-wifi
  sudo ./omarchy-mbp2016-fix.sh --diag
  sudo ./omarchy-mbp2016-fix.sh --country CN
  sudo ./omarchy-mbp2016-fix.sh --wifi --country US
  sudo ./omarchy-mbp2016-fix.sh --touchbar
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --all)
      DO_WIFI=1; DO_TOUCHBAR=1; DO_DNS=1; EXPLICIT_SECTION=1
      shift
      ;;
    --wifi)
      DO_WIFI=1; EXPLICIT_SECTION=1
      shift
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
  DO_TOUCHBAR=1
  DO_DNS=1
fi

if [[ "$EUID" -ne 0 ]]; then
  echo "Error: please run as root (e.g. sudo $0 $*)" >&2
  exit 1
fi

if [[ ! "$COUNTRY" =~ ^[A-Z]{2}$ ]]; then
  echo "Error: invalid --country '$COUNTRY' (expected 2-letter ISO code like CN, HK, US)" >&2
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

detect_kernel_headers_pkg() {
  local krel
  krel="$(uname -r)"
  case "$krel" in
    *lts*)      echo "linux-lts-headers" ;;
    *zen*)      echo "linux-zen-headers" ;;
    *hardened*) echo "linux-hardened-headers" ;;
    *)          echo "linux-headers" ;;
  esac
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
  log "Hardware & Wi-Fi diagnostics"
  echo "--- Product ---"
  detect_product
  echo "--- Kernel ---"
  uname -a
  echo "--- PCI Network Devices ---"
  lspci -nn | grep -iE "network|broadcom|wireless|wifi" || echo "(none found)"
  echo "--- Loaded Wi-Fi / T1 Modules ---"
  lsmod | grep -iE "^(brcm|wl|apple_ibridge|apple_touchbar)" || echo "(none loaded)"
  echo "--- Modprobe Blacklists / Options ---"
  grep -rn -iE "brcm|broadcom|apple_ibridge|apple_touchbar" /etc/modprobe.d/ /usr/lib/modprobe.d/ 2>/dev/null || echo "(none)"
  echo "--- Firmware Files (brcmfmac43602*) ---"
  ls -la /lib/firmware/brcm/brcmfmac43602* 2>/dev/null || echo "(none)"
  echo "--- rfkill ---"
  rfkill list 2>/dev/null || echo "(rfkill unavailable)"
  echo "--- ip link ---"
  ip link
  echo "--- iw dev ---"
  iw dev 2>/dev/null || echo "(iw unavailable)"
  echo "--- Network Services ---"
  for svc in iwd NetworkManager systemd-networkd systemd-resolved; do
    printf "%-20s %s\n" "$svc" "$(systemctl is-active "$svc" 2>/dev/null || true)"
  done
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
  # Remove all custom/model-specific brcmfmac43602-pcie*.txt files & symlinks first
  rm -f /lib/firmware/brcm/brcmfmac43602-pcie*.txt
  if [[ -f "${nvram_path}.bak" ]]; then
    mv -f "${nvram_path}.bak" "$nvram_path"
    echo "Restored original ${nvram_path} from backup."
  else
    echo "Removed all /lib/firmware/brcm/brcmfmac43602-pcie*.txt files."
  fi

  rm -f /etc/modprobe.d/brcmfmac.conf \
        /etc/udev/rules.d/81-wifi-powersave.rules \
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
    ip link show "$wifi_if" || true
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

wait_for_wifi_if() {
  local i wifi_if=""
  for i in 1 2 3 4 5; do
    wifi_if="$(iw dev 2>/dev/null | awk '/Interface/{print $2; exit}' || true)"
    if [[ -n "$wifi_if" ]]; then
      echo "$wifi_if"
      return 0
    fi
    sleep 1
  done
  return 1
}

fix_wifi() {
  log "Fixing Broadcom BCM43602 Wi-Fi (country=${COUNTRY})"

  if ! lspci -nn | grep -qi "14e4:43ba"; then
    err "Broadcom BCM43602 (PCI ID 14e4:43ba) not detected by lspci."
    lspci -nn | grep -iE "network|broadcom|wireless" || true
    err "Refusing to install BCM43602 NVRAM onto a different Wi-Fi chip."
    return 1
  fi

  pacman -S --needed --noconfirm iw wireless-regdb curl

  local wifi_if=""
  wifi_if="$(iw dev 2>/dev/null | awk '/Interface/{print $2; exit}' || true)"
  if [[ -z "$wifi_if" ]]; then
    err "No active Wi-Fi interface found via 'iw dev'. Cannot safely read your real MAC address."
    err "Run 'sudo $0 --rollback-wifi' (and reboot/poweroff if wedged) first, then re-run --wifi."
    return 1
  fi

  local real_mac=""
  real_mac="$(cat "/sys/class/net/${wifi_if}/address" 2>/dev/null || true)"
  if [[ ! "$real_mac" =~ ^([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}$ ]] || [[ "$real_mac" == "00:90:4c:0d:f4:3e" ]]; then
    err "Invalid or placeholder MAC address detected ('${real_mac}'). Aborting NVRAM install."
    return 1
  fi
  echo "Wireless interface: ${wifi_if} (MAC: ${real_mac})"

  # 1. Install Apple NVRAM calibration file for BCM43602 (strip CRLF and keep Apple ccode/regrev)
  local nvram_path="/lib/firmware/brcm/brcmfmac43602-pcie.txt"
  local product
  product="$(detect_product)"
  mkdir -p /lib/firmware/brcm
  if [[ -f "$nvram_path" && ! -f "${nvram_path}.bak" ]]; then
    cp -a "$nvram_path" "${nvram_path}.bak"
  fi

  local tmp_nvram
  tmp_nvram="$(mktemp)"
  trap 'rm -f "$tmp_nvram"' RETURN

  curl -fsSL "https://bugzilla.kernel.org/attachment.cgi?id=285753" | tr -d '\r' > "$tmp_nvram"
  if ! grep -q '^devid=0x43ba' "$tmp_nvram" || ! grep -q '^macaddr=' "$tmp_nvram"; then
    err "Downloaded NVRAM file failed validation (missing devid=0x43ba or macaddr=); aborting."
    return 1
  fi

  # Replace only the placeholder MAC; keep Apple's ccode=X3 / regrev=15 so firmware CLM loads cleanly.
  sed -i "s/^macaddr=.*/macaddr=${real_mac}/" "$tmp_nvram"

  install -m 0644 "$tmp_nvram" "$nvram_path"
  if [[ "$product" == MacBookPro13,* || "$product" == MacBookPro14,* ]]; then
    ln -sf "brcmfmac43602-pcie.txt" "/lib/firmware/brcm/brcmfmac43602-pcie.Apple Inc.-${product}.txt"
  fi
  rm -f "$tmp_nvram"
  trap - RETURN

  # 2. Persistent wireless regulatory domain
  if [[ -f /etc/conf.d/wireless-regdom ]]; then
    sed -i 's/^WIRELESS_REGDOM=/#WIRELESS_REGDOM=/' /etc/conf.d/wireless-regdom
    if grep -q "^#WIRELESS_REGDOM=\"${COUNTRY}\"" /etc/conf.d/wireless-regdom; then
      sed -i "s/^#WIRELESS_REGDOM=\"${COUNTRY}\"/WIRELESS_REGDOM=\"${COUNTRY}\"/" /etc/conf.d/wireless-regdom
    else
      echo "WIRELESS_REGDOM=\"${COUNTRY}\"" >> /etc/conf.d/wireless-regdom
    fi
  fi
  iw reg set "$COUNTRY" || true

  # 3. Persistent udev rule to disable Wi-Fi power saving
  cat > /etc/udev/rules.d/81-wifi-powersave.rules <<'EOF'
ACTION=="add", SUBSYSTEM=="net", KERNEL=="wl*", RUN+="/usr/bin/iw dev $name set power_save off"
EOF
  udevadm control --reload-rules || true

  # 4. Reload brcmfmac and verify interface comes back (auto-rollback if it does not)
  log "Reloading brcmfmac module..."
  modprobe -r brcmfmac_wcc brcmfmac 2>/dev/null || modprobe -r brcmfmac 2>/dev/null || true
  sleep 1
  modprobe brcmfmac || true

  if wifi_if="$(wait_for_wifi_if)"; then
    iw dev "$wifi_if" set power_save off || true
    for svc in iwd NetworkManager; do
      if systemctl is-active --quiet "$svc" 2>/dev/null; then
        systemctl restart "$svc" || true
      fi
    done
    sleep 2
    iw dev "$wifi_if" link || true
    echo "Wi-Fi fix applied (${wifi_if} is active)."
  else
    err "Wi-Fi interface did not come back after loading NVRAM! Auto-rolling back..."
    rollback_wifi
    return 1
  fi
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

  local headers_pkg
  headers_pkg="$(detect_kernel_headers_pkg)"
  echo "Installing build dependencies (${headers_pkg}, dkms, base-devel, pahole, git, usbutils)..."
  pacman -S --needed --noconfirm "$headers_pkg" dkms base-devel pahole git usbutils

  # Write freeze guard BEFORE building or loading anything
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
  dkms build -m "$pkg_name" -v "$pkg_ver"
  dkms install -m "$pkg_name" -v "$pkg_ver"

  local rule_file
  while IFS= read -r rule_file; do
    [[ -n "$rule_file" ]] || continue
    install -m 0644 "$rule_file" "/etc/udev/rules.d/$(basename "$rule_file")"
    echo "Installed udev rule: $(basename "$rule_file")"
  done < <(find "$repo_dir" -maxdepth 2 -name '*.rules')
  udevadm control --reload-rules || true

  cat > /etc/modules-load.d/apple-touchbar.conf <<'EOF'
apple_ibridge
apple_touchbar
EOF

  modprobe apple_ibridge || warn "modprobe apple_ibridge returned non-zero (check dmesg)"
  modprobe apple_touchbar || warn "modprobe apple_touchbar returned non-zero (check dmesg)"

  dmesg | grep -iE 'ibridge|touchbar' | tail -n 20 || true
  echo "Touch Bar DKMS driver installed."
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
  log "Refreshing Arch mirrorlist with reflector"
  pacman -S --needed --noconfirm reflector
  cp -a /etc/pacman.d/mirrorlist /etc/pacman.d/mirrorlist.bak
  reflector --latest 10 --protocol https --sort rate --save /etc/pacman.d/mirrorlist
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

  [[ "$DO_MIRRORS" -eq 1 ]] && fix_mirrors
  [[ "$DO_DNS" -eq 1 ]] && fix_dns
  [[ "$DO_WIFI" -eq 1 ]] && fix_wifi
  [[ "$DO_TOUCHBAR" -eq 1 ]] && fix_touchbar

  if [[ "$DO_POWEROFF" -eq 1 ]]; then
    log "Done! Powering off in 5s for cold hardware reset (wait 15s, then power on)..."
    sleep 5
    poweroff
  fi

  log "Done!"
  cat <<'EOF'
Next steps:
  1. Perform a FULL COLD POWER-OFF (sudo poweroff, wait ~10s, then power on)
     so Apple's EFI cleanly initializes the T1 chip and Broadcom firmware.
  2. If Wi-Fi ever stops working, run:
       sudo ./omarchy-mbp2016-fix.sh --rollback-wifi
       sudo ./omarchy-mbp2016-fix.sh --diag
  3. If boot ever hangs due to the Touch Bar module, press 'E' in Limine and append:
       modprobe.blacklist=apple_ibridge,apple_touchbar
     then remove /etc/modules-load.d/apple-touchbar.conf once booted.
EOF
}

main
