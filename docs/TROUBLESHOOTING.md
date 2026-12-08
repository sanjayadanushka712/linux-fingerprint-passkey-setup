# Troubleshooting

Every failure encountered while building this setup, with the diagnosis and the
fix that actually worked.

---

## Fingerprint driver

### `swipe too short` / `timed out waiting for image` / always `no-match`

**Cause:** stock `libfprint` drives the ELAN7001 as a swipe strip. An area sensor
produces no motion, so frames are discarded.

**Check:**

```bash
fprintd-list "$USER" | grep -E '\((swipe|press)\)'
```

`(swipe)` on this hardware is wrong.

**Fix:** install `libfprint-elanspi-press-git`, restart `fprintd`, delete old
prints, re-enroll. See [SETUP.md](SETUP.md#a1-install-the-patched-library-aur).

---

### `(swipe)` still shown after installing the patch

**Check:**

```bash
systemctl show fprintd -p Environment --value
```

Expected: `LD_LIBRARY_PATH=/opt/elanspi-press/lib`.

If empty:

```bash
ls -l /usr/lib/systemd/system/fprintd.service.d/90-elanspi-press.conf
sudo systemctl daemon-reload
sudo systemctl restart fprintd
```

Note: `fprintd` is a D-Bus activated service. `systemctl restart` is enough; no
reboot required.

---

### `<init/otp> timed out waiting for vcom detection`

```text
fprintd[...]: <init/otp> timed out waiting for vcom detection
```

**Harmless.** The driver polls an OTP register that never reports the expected
VCOM value on this sensor variant. It does not prevent enrollment or
verification. Ignore it. It appears once per fprintd start.

---

### Verification fails immediately after enrollment

- Only `right-index-finger` was enrolled — use that finger.
- Press flat, cover the pad, hold **1–2 s**; do not tap or swipe.
- Cold boot: the first scan after `fprintd` starts can take ~2 s longer.

Test outside the desktop:

```bash
fprintd-verify -f right-index-finger
```

If this matches on the first try but the lock screen does not, the problem is
PAM or timing, not the sensor.

---

## Boot login (SDDM)

### Fingerprint does nothing at the login screen

The McSur-dark theme hides the login arrow until the password field is
non-empty. The fingerprint step runs when SDDM submits a login.

**Use it:** leave the password field **empty**, press **Enter**, then touch the
sensor.

**Check the PAM order:**

```bash
grep -n pam_fprintd /etc/pam.d/sddm
# 2:auth       sufficient pam_fprintd.so
```

`sufficient` must come **before** `auth include system-login`. If it is after,
a match cannot short-circuit the password check.

---

### Typing a password takes ~30 seconds at the login screen

**This is not a bug — it is how PAM works.** SDDM runs one serialised PAM stack.
`pam_fprintd.so` is first, so it scans for a finger until it times out before PAM
ever reaches `pam_unix` (the password check). The module's default timeout is
**30 seconds**, so a typed password appears to wait.

`pam_fprintd(8)` is explicit about the limitation:

> The PAM stack is by design a serialised authentication, so it is not possible
> for pam_fprintd to allow authentication through passwords and fingerprints at
> the same time. It is up to the application using the PAM services to implement
> separate PAM processes and run separate authentication stacks separately.

**Fix:** cap the scan wait. Edit `/etc/pam.d/sddm`:

```pam
auth       sufficient pam_fprintd.so timeout=4 max-tries=1
```

- `timeout=4` — give up after 4 s and fall through to the password.
- `max-tries=1` — one scan attempt, no 3× retry loop.

The password typed during those 4 s is still used automatically when PAM reaches
`pam_unix`; you do not need to retype it. Re-run
`sudo ./scripts/configure-desktop.sh` to apply, or set
`FPRINTD_TIMEOUT=2` for an even shorter wait.

True **parallel** password + fingerprint needs two PAM processes. Plasma's lock
screen does this; SDDM 0.21 does not. GDM is the common display manager that
does. With SDDM, a short timeout is the practical fix.

---

## KDE lock screen

### `verify-no-match` twice, then the password unlocks

This was the main trap. Plasma 6.8 runs **two** PAM stacks in parallel:

- `kde` — password (Regular authenticator);
- `kde-fingerprint` — implicit fingerprint authenticator.

If **both** contain `pam_fprintd`, they open the sensor simultaneously. One grabs
it, the other times out (`verify-no-match` after ~30 s), and the UI stays on the
password view.

**Diagnose:**

```bash
grep -rn pam_fprintd /etc/pam.d/kde* /usr/lib/pam.d/kde* 2>/dev/null
```

Only `kde-fingerprint` (or its `/etc` override) may contain it.

**Fix:**

```bash
sudo cp -a /etc/pam.d/kde /var/backups/pam.d-kde.$(date +%Y%m%d)
sudo sed -i '/pam_fprintd\.so/d' /etc/pam.d/kde
```

Then lock and test. `scripts/configure-desktop.sh` does this idempotently.

> `/etc/pam.d/kde` **shadows** `/usr/lib/pam.d/kde`. `kscreenlocker` ≥ 6.8 ships
> correct vendor files; a hand-written `/etc` copy is what usually introduces
> the duplicate. Deleting both `/etc/pam.d/kde` and `/etc/pam.d/kde-fingerprint`
> is the cleanest long-term state.

---

### Lock screen shows "Regular", never "Fingerprint"

**This is normal.** KDE's implicit fingerprint authenticator has no visible
descriptor; it runs in the background and unlocks on success even while the
password view is displayed. The log line:

```text
PamAuthenticators: Authenticator changed to PamAuthenticators::Authenticator::Regular
```

is expected. Do not try to force the UI to "Fingerprint".

---

### `Worker did not terminate in time, killing it`

A stale PAM worker from a previous lock cycle. It resolves itself on the next
lock. If it repeats:

```bash
pkill -f kscreenlocker_greet || true
sudo systemctl restart fprintd
```

---

### `Received prompt response, but no pending prompt was found!`

Benign D-Bus race between the greeter and a PAM worker that already closed its
conversation. Ignore it.

---

### Sensor is armed but the finger never matches

From the D-Bus monitor:

```text
VerifyFingerSelected  "right-index-finger"
VerifyStatus          "verify-no-match"
```

The stack is correct; the capture did not match. Test immediately with:

```bash
fprintd-verify -f right-index-finger
```

If that matches, the lock-screen miss was finger placement, timing, or the wrong
finger. Use the enrolled finger and hold 1–2 s.

---

### Lock screen still asks for a password after a match

Check that only the fingerprint stack talks to the sensor (previous section) and
that `fprintd` is healthy:

```bash
systemctl is-active fprintd
fprintd-list "$USER"
journalctl -b --no-pager | grep -iE 'fprintd|kscreenlocker|pam'
```

---

### Typing the password at the lock screen seems to wait

Unlike SDDM, Plasma's greeter really does start both stacks at once:
`PamAuthenticators::startAuthenticating()` calls `tryUnlock()` on the Regular
(password) authenticator **and** on the implicit fingerprint authenticator. So
the password is authenticated by its own PAM worker and does not wait for the
fingerprint scan.

If it still waits:

1. Confirm the password stack has no fingerprint module:
   ```bash
   grep -n pam_fprintd /etc/pam.d/kde /usr/lib/pam.d/kde
   ```
   The vendor `/usr/lib/pam.d/kde` should not contain it; if a custom
   `/etc/pam.d/kde` does, strip it (see above).
2. Check the journal for a **fail delay** after a failed fingerprint attempt:
   ```bash
   journalctl -b --no-pager | grep -iE 'loginFailedDelay|pam_fprintd|kscreenlocker'
   ```
   KDE delays the *next* attempt after a failure; that delay is expected.
3. Do a single measurement: lock, wait 2 s, type the password immediately, and
   note whether it unlocks before the fingerprint worker prints its 30 s result.
   If it does, password and fingerprint are running in parallel as intended.

---

## Suspend / resume

### Waking does not show the lock screen

```bash
kwriteconfig6 --file kscreenlockerrc --group Daemon --key LockOnResume true
kreadconfig6 --file kscreenlockerrc --group Daemon --key LockOnResume
```

Check the sleep mode:

```bash
cat /sys/power/mem_sleep      # e.g. s2idle [deep]
```

On this laptop the ELAN sensor is **not** a wakeup source, so the finger cannot
wake the machine. Wake with the keyboard/power button, then unlock with the
finger.

---

## SDDM theme

### `VirtualKeyboardLoader is not a type` / "Fallback to embedded theme"

A Qt 6.8 QML incompatibility in the third-party McSur-dark theme.

**Fix:** in `/usr/share/sddm/themes/McSur-dark/Main.qml`:

- `VirtualKeyboardLoader` → `VirtualKeyboard`
- `showHide()` → `toggle()`

and symlink the components:

```bash
sudo ln -sfn /usr/share/sddm/themes/breeze/VirtualKeyboard.qml    /usr/share/sddm/themes/McSur-dark/VirtualKeyboard.qml
sudo ln -sfn /usr/share/sddm/themes/breeze/QtVirtualKeyboard.qml  /usr/share/sddm/themes/McSur-dark/QtVirtualKeyboard.qml
```

Test QML without logging out:

```bash
sddm-greeter-qt6 --test-mode --theme /usr/share/sddm/themes/McSur-dark 2>&1 | head -40
```

`The theme "…" uses the legacy metadata.desktop` is a non-fatal warning.

---

## WebAuthn / Chrome

### Chrome does not offer a security key

1. Service running?
   ```bash
   systemctl --user is-active linux-id.service
   ```
2. Token present?
   ```bash
   grep -l 'HID_NAME=linux-id' /sys/class/hidraw/hidraw*/device/uevent
   ```
3. **Restart Chrome.** Browsers enumerate HID devices at startup/attach.

---

### Chrome prompts for a PIN or a desktop dialog instead of a finger

The service is still in `pinentry` mode. The override is missing or wrong:

```bash
systemctl --user cat linux-id.service | grep ExecStart
# ExecStart=/usr/bin/linux-id --auth fprintd
```

Create `~/.config/systemd/user/linux-id.service.d/override.conf`:

```ini
[Service]
ExecStart=
ExecStart=/usr/bin/linux-id --auth fprintd
```

```bash
systemctl --user daemon-reload
systemctl --user restart linux-id.service
```

---

### `Permission denied` opening `/dev/tpmrm0` or `/dev/uhid`

```bash
getfacl /dev/tpmrm0 /dev/uhid
```

Expected: `user:<you>:rw-`. If missing:

```bash
sudo udevadm control --reload-rules
sudo udevadm trigger --subsystem-match=misc
sudo udevadm trigger --subsystem-match=tpmrm
```

Worst case, log out and back in so `systemd-logind` re-applies the seat ACL.

---

### Fingerprint verify fails during passkey registration

`linux-id` calls the same `fprintd` as the desktop. Confirm:

```bash
fprintd-verify -f right-index-finger
```

If the desktop lock screen and Chrome both fail while this succeeds, a stale
`fprintd` session may be held by a lock-screen worker. Unlock, then retry.

---

### Passkey works but the site says "user verification required"

Some sites require `uv=true`. Ensure `--auth fprintd` is active (uv is set only
in fingerprint mode). `pinentry` mode sets `up` only.

---

## Not used on purpose

### "Touch the sensor" popup notifications (`fprint-notify`)

A user service that displayed a notification whenever `fprintd` was busy was
tried and removed. It duplicated the lock screen's own prompt, fired on PAM
checks, and added noise. SDDM and Plasma 6.8 need no helper. If you find a guide
that installs one, it is optional.

---

## Where backups live

This setup backs up PAM files before editing them. Recommended location:
`/var/backups/linux-fingerprint-passkey-setup/<timestamp>/`.

Files worth keeping:

- `/etc/pam.d/sddm` (SDDM)
- `/etc/pam.d/kde` (lock screen Regular stack)
- `/etc/pam.d/kde-fingerprint` (lock screen Fingerprint stack)
- `~/.config/kscreenlockerrc`
- `~/.config/systemd/user/linux-id.service.d/override.conf`
- `~/.config/linux-id/creds.json` (encrypted storage only)

Do **not** keep PAM backups in `/tmp` — they disappear on reboot.
