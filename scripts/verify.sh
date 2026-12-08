#!/usr/bin/env bash
# Read-only health check for the fingerprint + WebAuthn setup.
#
# Usage:
#   ./scripts/verify.sh              # non-interactive checks
#   ./scripts/verify.sh --fingerprint # also run an interactive fprintd-verify
set -Euo pipefail

RUN_FP=0
[[ "${1:-}" == "--fingerprint" ]] && RUN_FP=1

PASS=0; FAIL=0; WARN=0
ok()   { printf '  [ OK ] %s\n' "$*"; PASS=$((PASS+1)); }
bad()  { printf '  [FAIL] %s\n' "$*"; FAIL=$((FAIL+1)); }
warn() { printf '  [WARN] %s\n' "$*"; WARN=$((WARN+1)); }
head_() { printf '\n%s\n' "$*"; }

head_ "System"
printf '  %s\n' "$(grep PRETTY_NAME /etc/os-release | cut -d= -f2- | tr -d '\"')"
printf '  kernel %s\n' "$(uname -r)"
printf '  user %s\n' "$USER"

head_ "Fingerprint driver"
if pacman -Q libfprint-elanspi-press-git >/dev/null 2>&1; then
  ok "libfprint-elanspi-press-git $(pacman -Q libfprint-elanspi-press-git | awk '{print $2}')"
else
  warn "libfprint-elanspi-press-git not installed (stock libfprint in use)"
fi

ENV_LINE="$(systemctl show fprintd -p Environment --value 2>/dev/null || true)"
if [[ "$ENV_LINE" == *"/opt/elanspi-press/lib"* ]]; then
  ok "fprintd loads /opt/elanspi-press/lib"
else
  bad "fprintd is not pointed at the patched library (Environment: $ENV_LINE)"
fi

if [[ -f /etc/udev/rules.d/99-elan-fingerprint.rules ]]; then
  ok "ELAN7001 spidev udev rule present"
else
  warn "missing /etc/udev/rules.d/99-elan-fingerprint.rules"
fi

if systemctl is-active --quiet fprintd; then
  ok "fprintd is active"
elif [[ "$(systemctl show fprintd -p LoadState --value 2>/dev/null)" == "loaded" ]]; then
  ok "fprintd is loaded and D-Bus activated on demand"
else
  bad "fprintd unit is not available (is fprintd installed?)"
fi

head_ "Enrollment"
LIST="$(fprintd-list "$USER" 2>/dev/null || true)"
if printf '%s' "$LIST" | grep -qi 'press'; then
  ok "device reports (press)"
elif printf '%s' "$LIST" | grep -qi 'swipe'; then
  bad "device reports (swipe) — press-mode patch not active"
else
  warn "could not read scan type"
fi

if printf '%s' "$LIST" | grep -qE '[-#][0-9]+:'; then
  ok "enrolled finger(s): $(printf '%s' "$LIST" | grep -oE '[-#][0-9]+: [a-z-]+' | awk '{print $2}' | paste -sd, -)"
else
  bad "no fingerprints enrolled (fprintd-enroll -f right-index-finger)"
fi

if [[ $RUN_FP -eq 1 ]]; then
  printf '  Touch the enrolled finger now...\n'
  if fprintd-verify -f right-index-finger 2>&1 | grep -q 'verify-match'; then
    ok "live verify matched"
  else
    bad "live verify did not match"
  fi
fi

head_ "Boot login (SDDM)"
if grep -q 'pam_fprintd\.so' /etc/pam.d/sddm 2>/dev/null; then
  ok "pam_fprintd present in /etc/pam.d/sddm"
  if grep -qE 'pam_fprintd\.so.*timeout=[0-9]+' /etc/pam.d/sddm; then
    ok "fingerprint scan capped ($(grep -oE 'timeout=[0-9]+|max-tries=[0-9-]+' /etc/pam.d/sddm | paste -sd' ' -))"
  else
    warn "no timeout= on pam_fprintd; a typed password can wait the 30s default"
  fi
else
  bad "pam_fprintd missing from /etc/pam.d/sddm"
fi

head_ "KDE lock screen"
KDE_PAM=/etc/pam.d/kde
KDE_FP=/etc/pam.d/kde-fingerprint
VENDOR_FP=/usr/lib/pam.d/kde-fingerprint
REG_HAS=0; FP_HAS=0
grep -qs 'pam_fprintd\.so' "$KDE_PAM" && REG_HAS=1
if grep -qs 'pam_fprintd\.so' "$KDE_FP" || grep -qs 'pam_fprintd\.so' "$VENDOR_FP"; then
  FP_HAS=1
fi
if [[ $FP_HAS -eq 1 ]]; then
  ok "fingerprint PAM stack calls pam_fprintd"
else
  bad "kde-fingerprint PAM stack does not call pam_fprintd"
fi
if [[ $REG_HAS -eq 0 ]]; then
  ok "password stack does not call pam_fprintd (no sensor contention)"
else
  bad "pam_fprintd also in $KDE_PAM (two stacks will fight for the sensor)"
fi

head_ "Lock on resume"
if [[ -f "$HOME/.config/kscreenlockerrc" ]] && \
   grep -A5 '\[Daemon\]' "$HOME/.config/kscreenlockerrc" | grep -q 'LockOnResume=true'; then
  ok "LockOnResume=true"
else
  warn "LockOnResume not true in ~/.config/kscreenlockerrc"
fi

head_ "WebAuthn token (linux-id)"
if pacman -Q linux-id >/dev/null 2>&1; then
  ok "linux-id $(pacman -Q linux-id | awk '{print $2}')"
else
  warn "linux-id not installed (no browser passkeys)"
fi

if systemctl --user is-active --quiet linux-id.service 2>/dev/null; then
  ok "linux-id user service active"
else
  bad "linux-id user service not active"
fi

OVERRIDE="$HOME/.config/systemd/user/linux-id.service.d/override.conf"
if [[ -f "$OVERRIDE" ]] && grep -q -- '--auth fprintd' "$OVERRIDE"; then
  ok "service uses --auth fprintd (UV enabled)"
else
  warn "service override missing; linux-id uses pinentry (no UV)"
fi

TOKEN="$(grep -l 'HID_NAME=linux-id' /sys/class/hidraw/hidraw*/device/uevent 2>/dev/null | head -n1 || true)"
if [[ -n "$TOKEN" ]]; then
  ok "virtual FIDO2 token present: $TOKEN"
  grep -E 'HID_NAME|HID_ID' "$TOKEN" | sed 's/^/           /'
else
  bad "virtual FIDO2 token not found in /sys/class/hidraw"
fi

if [[ -e /dev/tpmrm0 ]]; then
  if getfacl -p /dev/tpmrm0 2>/dev/null | grep -q "user:$USER:"; then
    ok "ACL on /dev/tpmrm0 for $USER"
  else
    warn "/dev/tpmrm0 has no ACL for $USER (udev uaccess may not have applied)"
  fi
fi
if [[ -e /dev/uhid ]]; then
  if getfacl -p /dev/uhid 2>/dev/null | grep -q "user:$USER:"; then
    ok "ACL on /dev/uhid for $USER"
  else
    warn "/dev/uhid has no ACL for $USER"
  fi
fi

if [[ -f "$HOME/.config/linux-id/creds.json" ]] && command -v jq >/dev/null 2>&1; then
  ok "resident credentials stored: $(jq 'length' "$HOME/.config/linux-id/creds.json")"
fi

head_ "Summary"
printf '  %d ok, %d warning(s), %d failure(s)\n' "$PASS" "$WARN" "$FAIL"
[[ $FAIL -eq 0 ]]
