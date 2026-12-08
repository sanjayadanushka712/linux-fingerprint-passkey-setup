# Changelog

## 2026-12-08 — SDDM password wait

- Capped `pam_fprintd` in `/etc/pam.d/sddm` to `timeout=4 max-tries=1`. SDDM
  runs a single serialised PAM stack, so the default 30-second fingerprint
  timeout made a typed password appear to hang. The password is still applied
  after the short timeout; no retyping needed.
- Documented the serial limitation in `docs/SETUP.md` and
  `docs/TROUBLESHOOTING.md`; `scripts/configure-desktop.sh` now applies and
  refreshes the timeout options (configurable with `FPRINTD_TIMEOUT` /
  `FPRINTD_MAX_TRIES`).

## 2026-12-07 — initial working setup

Reference machine: ASUS VivoBook X512JP, Arch Linux, KDE Plasma 6.8.3,
kernel 7.3.6-zen1-2-zen.

### Fingerprint driver
- Installed `libfprint-elanspi-press-git` (AUR) from the
  [elanspi-press](https://github.com/sanjayadanushka712/elanspi-press) project.
- Isolated patched library at `/opt/elanspi-press/lib`; stock `libfprint`
  untouched.
- Added `/etc/udev/rules.d/99-elan-fingerprint.rules` to bind `ELAN7001` to
  `spidev` with group `input`.
- Enrolled `right-index-finger`; device reports `(press)`.

### Desktop integration
- Added `auth sufficient pam_fprintd.so` to `/etc/pam.d/sddm` (boot login).
- Fixed the lock-screen sensor conflict: removed duplicate `pam_fprintd` from
  `/etc/pam.d/kde`; kept it only in the kscreenlocker `kde-fingerprint` stack.
- Enabled `LockOnResume=true` in `~/.config/kscreenlockerrc`.
- Repaired the third-party McSur-dark SDDM theme for Qt 6.8
  (`VirtualKeyboardLoader` → `VirtualKeyboard`, `showHide()` → `toggle()`, plus
  Breeze component symlinks).
- Removed a `fprint-notify` popup helper that added noise and was unnecessary.

### Chrome / WebAuthn passkeys
- Installed `linux-id` 0.2.6 (AUR), a TPM2-backed virtual FIDO2 token.
- Relied on the package udev rule (`60-linux-id-fido-tpm.rules`) for
  `uaccess` ACLs on `/dev/uhid` and `/dev/tpmrm0`.
- Overrode the user service to `--auth fprintd` so WebAuthn user verification
  uses the fingerprint sensor.
- Verified the virtual token (`HID 15d9:0a37`, CTAP2, `rk/up/uv`).
- Registered and authenticated a passkey with Chrome at
  <https://webauthn.io>.

### Documentation
- Captured the whole process in `docs/SETUP.md`,
  `docs/WEBAUTHN.md`, and `docs/TROUBLESHOOTING.md`.
- Added idempotent `scripts/configure-desktop.sh` and
  `scripts/install-webauthn.sh`, a `scripts/verify.sh` health check, and
  `scripts/rollback.sh`.
