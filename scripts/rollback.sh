#!/usr/bin/env bash
# Undo any layer of this setup.
#
# Usage:
#   sudo ./scripts/rollback.sh --webauthn
#   sudo ./scripts/rollback.sh --desktop
#   sudo ./scripts/rollback.sh --fingerprint
#   sudo ./scripts/rollback.sh --all
#
# Options:
#   --purge   also remove the linux-id package when rolling back webauthn
set -Eeuo pipefail

if [[ $EUID -ne 0 ]]; then
  echo "Run with sudo: sudo $0 <layer>" >&2
  exit 1
fi

TARGET_USER="${SUDO_USER:-}"
if [[ -z "$TARGET_USER" || "$TARGET_USER" == "root" ]]; then
  TARGET_USER="$(loginctl list-users --no-legend | awk 'NR==1{print $2}')"
fi
if [[ -n "${TARGET_USER:-}" ]]; then
  TARGET_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6)"
  TARGET_UID="$(id -u "$TARGET_USER")"
fi

BACKUP_ROOT="/var/backups/linux-fingerprint-passkey-setup"
STAMP="$(date +%Y%m%d-%H%M%S)"

info() { printf '==> %s\n' "$*"; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }

as_user() {
  sudo -u "$TARGET_USER" env \
    HOME="$TARGET_HOME" \
    XDG_RUNTIME_DIR="/run/user/$TARGET_UID" \
    "$@"
}

backup_file() {
  local src="$1"
  [[ -e "$src" ]] || return 0
  local dest="$BACKUP_ROOT/$STAMP$src"
  mkdir -p "$(dirname "$dest")"
  cp -a "$src" "$dest"
}

do_webauthn() {
  info "Rolling back WebAuthn (linux-id)"
  if [[ -n "${TARGET_USER:-}" ]]; then
    as_user systemctl --user disable --now linux-id.service 2>/dev/null || \
      warn "could not stop the user service (log in and run: systemctl --user disable --now linux-id)"
    rm -rf "$TARGET_HOME/.config/systemd/user/linux-id.service.d"
    info "removed user service override"
  fi
  if [[ "${PURGE:-0}" == "1" ]] && pacman -Q linux-id >/dev/null 2>&1; then
    pacman -Rns --noconfirm linux-id
    info "removed linux-id package"
  else
    info "linux-id package left installed (use --purge to remove it)"
  fi
  echo "  Passkey credentials remain in $TARGET_HOME/.config/linux-id/creds.json"
}

do_desktop() {
  info "Rolling back desktop integration"
  local sddm=/etc/pam.d/sddm
  if [[ -f "$sddm" ]] && grep -q 'pam_fprintd\.so' "$sddm"; then
    backup_file "$sddm"
    sed -i '/pam_fprintd\.so/d' "$sddm"
    info "removed pam_fprintd from $sddm"
  fi

  # Make kscreenlocker's implicit fingerprint authenticator unavailable by
  # overriding it with a deny stack. Re-run configure-desktop.sh to restore.
  local fp=/etc/pam.d/kde-fingerprint
  backup_file "$fp"
  cat > "$fp" <<'EOF'
#%PAM-1.0
# Fingerprint authenticator disabled by rollback.sh
auth       required   pam_deny.so
account    include    system-auth
password   required   pam_deny.so
session    include    system-auth
EOF
  info "disabled the lock-screen fingerprint PAM service"

  if [[ -n "${TARGET_USER:-}" ]] && command -v kwriteconfig6 >/dev/null 2>&1; then
    as_user kwriteconfig6 --file kscreenlockerrc --group Daemon --key LockOnResume false
    info "LockOnResume=false for $TARGET_USER"
  fi
}

do_fingerprint() {
  info "Rolling back the fingerprint driver"
  if pacman -Q libfprint-elanspi-press-git >/dev/null 2>&1; then
    pacman -R --noconfirm libfprint-elanspi-press-git
    info "removed libfprint-elanspi-press-git"
  else
    info "libfprint-elanspi-press-git was not installed"
  fi
  systemctl daemon-reload
  systemctl try-restart fprintd 2>/dev/null || true
  warn "old press-mode fingerprints remain in /var/lib/fprint and will not match the stock driver"
  echo "  Clear them with: fprintd-delete \"\$USER\""
}

PURGE=0
DO_WEB=0; DO_DESK=0; DO_FP=0
for arg in "$@"; do
  case "$arg" in
    --webauthn) DO_WEB=1 ;;
    --desktop) DO_DESK=1 ;;
    --fingerprint) DO_FP=1 ;;
    --all) DO_WEB=1; DO_DESK=1; DO_FP=1 ;;
    --purge) PURGE=1 ;;
    -h|--help)
      sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'
      exit 0 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

if [[ $DO_WEB -eq 0 && $DO_DESK -eq 0 && $DO_FP -eq 0 ]]; then
  echo "Choose a layer: --webauthn, --desktop, --fingerprint, or --all" >&2
  exit 2
fi

[[ $DO_WEB -eq 1 ]] && do_webauthn
[[ $DO_DESK -eq 1 ]] && do_desktop
[[ $DO_FP -eq 1 ]] && do_fingerprint

echo
info "Rollback complete. Backups (if any): $BACKUP_ROOT/$STAMP"
