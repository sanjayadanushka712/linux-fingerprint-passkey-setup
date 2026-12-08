#!/usr/bin/env bash
# Configure Arch/KDE desktop integration for the fingerprint reader:
#   * SDDM boot login via pam_fprintd
#   * KDE lock screen via kscreenlocker's kde-fingerprint service
#   * lock the session when waking from suspend
#
# Safe and idempotent. Backs up every PAM file it touches to
# /var/backups/linux-fingerprint-passkey-setup/<timestamp>/.
#
# Usage:
#   sudo ./scripts/configure-desktop.sh
set -Eeuo pipefail

if [[ $EUID -ne 0 ]]; then
  echo "Run with sudo: sudo $0" >&2
  exit 1
fi

TARGET_USER="${SUDO_USER:-}"
if [[ -z "$TARGET_USER" || "$TARGET_USER" == "root" ]]; then
  echo "Run this via sudo from your normal user account (SUDO_USER is unset)." >&2
  exit 1
fi
TARGET_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6)"

BACKUP_ROOT="/var/backups/linux-fingerprint-passkey-setup"
STAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP_DIR="$BACKUP_ROOT/$STAMP"
mkdir -p "$BACKUP_DIR"
ln -sfn "$STAMP" "$BACKUP_ROOT/latest"

info() { printf '  %s\n' "$*"; }
warn() { printf '  WARNING: %s\n' "$*" >&2; }

backup() {
  local src="$1"
  [[ -e "$src" ]] || return 0
  local dest="$BACKUP_DIR$src"
  mkdir -p "$(dirname "$dest")"
  cp -a "$src" "$dest"
}

# Insert "auth sufficient pam_fprintd.so <opts>" before the first auth line.
insert_fprintd_before_auth() {
  local file="$1" line="$2" tmp
  tmp="$(mktemp)"
  awk -v line="$line" '
    !done && /^[[:space:]]*auth[[:space:]]/ {
      print line
      done = 1
    }
    { print }
  ' "$file" > "$tmp"
  install -m 0644 "$tmp" "$file"
  rm -f "$tmp"
}

# SDDM runs a single serialised PAM stack, so pam_fprintd blocks the password
# prompt until it times out. Keep the wait short (default 30s is far too long).
FPRINTD_TIMEOUT="${FPRINTD_TIMEOUT:-4}"
FPRINTD_MAX_TRIES="${FPRINTD_MAX_TRIES:-1}"
FPRINTD_SDDM_LINE="auth       sufficient pam_fprintd.so timeout=$FPRINTD_TIMEOUT max-tries=$FPRINTD_MAX_TRIES"

echo "==> Boot login (SDDM)"
SDDM_PAM="/etc/pam.d/sddm"
if [[ ! -f "$SDDM_PAM" ]]; then
  warn "$SDDM_PAM not found; is SDDM installed?"
elif grep -q 'pam_fprintd\.so' "$SDDM_PAM"; then
  backup "$SDDM_PAM"
  sed -i "s|^\(auth[[:space:]]\+sufficient[[:space:]]\+pam_fprintd\.so\).*$|\1 timeout=$FPRINTD_TIMEOUT max-tries=$FPRINTD_MAX_TRIES|" "$SDDM_PAM"
  info "pam_fprintd in $SDDM_PAM limited to ${FPRINTD_TIMEOUT}s / ${FPRINTD_MAX_TRIES} try"
else
  backup "$SDDM_PAM"
  insert_fprintd_before_auth "$SDDM_PAM" "$FPRINTD_SDDM_LINE"
  info "added pam_fprintd to $SDDM_PAM (${FPRINTD_TIMEOUT}s timeout)"
fi

echo "==> KDE lock screen (kscreenlocker)"
# The Regular (password) stack must NOT call pam_fprintd. If an /etc override
# exists and contains it, strip the line so the vendor stack is used.
KDE_PAM="/etc/pam.d/kde"
if [[ -f "$KDE_PAM" ]] && grep -q 'pam_fprintd\.so' "$KDE_PAM"; then
  backup "$KDE_PAM"
  sed -i '/pam_fprintd\.so/d' "$KDE_PAM"
  info "removed duplicate pam_fprintd from $KDE_PAM"
else
  info "$KDE_PAM has no pam_fprintd (good)"
fi

# The Fingerprint stack must call pam_fprintd. Prefer the vendor file; only
# patch an /etc override if one exists.
KDE_FP="/etc/pam.d/kde-fingerprint"
VENDOR_FP="/usr/lib/pam.d/kde-fingerprint"
if [[ -f "$KDE_FP" ]]; then
  if grep -q 'pam_fprintd\.so' "$KDE_FP"; then
    info "$KDE_FP already calls pam_fprintd"
  else
    backup "$KDE_FP"
    insert_fprintd_before_auth "$KDE_FP" "auth       sufficient pam_fprintd.so"
    info "added pam_fprintd to $KDE_FP"
  fi
elif [[ -f "$VENDOR_FP" ]]; then
  info "no /etc override; using vendor $VENDOR_FP (already correct)"
else
  warn "no kde-fingerprint PAM service found; lock-screen fingerprint unavailable"
fi

# Sanity: warn if more than one stack still calls pam_fprintd on the lock screen.
if grep -qs 'pam_fprintd\.so' "$KDE_PAM" && grep -qs 'pam_fprintd\.so' "$KDE_FP"; then
  warn "pam_fprintd is still in both lock-screen stacks; sensor contention may occur"
fi

echo "==> Lock on resume"
if command -v kwriteconfig6 >/dev/null 2>&1; then
  sudo -u "$TARGET_USER" env HOME="$TARGET_HOME" \
    kwriteconfig6 --file kscreenlockerrc --group Daemon --key LockOnResume true
  info "LockOnResume=true for $TARGET_USER"
else
  warn "kwriteconfig6 not found; set LockOnResume=true manually in ~/.config/kscreenlockerrc"
fi

echo
echo "==> Done. Backups: $BACKUP_DIR"
echo
echo "Next:"
echo "  * Boot login: leave password empty, press Enter, then touch the sensor."
echo "  * Lock screen: touch the enrolled finger (hold 1-2 s)."
echo "  * Re-login or reboot for the SDDM PAM change to be fully picked up."
