# Chrome, passkeys, and WebAuthn

How the fingerprint reader becomes a browser passkey authenticator on this
machine.

---

## The problem

Chrome can use a fingerprint sensor for WebAuthn only if the operating system
exposes a **FIDO2/CTAP2 authenticator** that supports **user verification (UV)**.
Linux has no built-in one, and `fprintd` does not speak CTAP.

`linux-id` bridges the gap:

```
Chrome ──USB HID/CTAP2──▶ linux-id (virtual FIDO2 token, /dev/uhid)
                              │
                              ├── credential keys ──▶ TPM 2.0 (/dev/tpmrm0)
                              └── user verification ─▶ fprintd ─▶ ELAN7001
```

The browser sees an ordinary USB security key. The private keys are sealed by the
TPM, and the "touch your key" step is replaced by a fingerprint check.

---

## Why `linux-id` and not libwebauthn

`libwebauthn` (the library behind `fprintd`'s WebAuthn experiments) was evaluated
and rejected at the time of writing: its TPM keystore and PIN flows were not
implemented, so it could not produce durable, UV-capable resident credentials.
`linux-id` supports CTAP2, resident keys (`rk`), user presence (`up`), and user
verification (`uv`) today.

---

## Authentication modes

`linux-id` has two presence modes:

| Mode | Flag | UP | UV | Browser experience |
| --- | --- | --- | --- | --- |
| pinentry (default) | *(none)* | yes | **no** | a desktop dialog asks you to confirm |
| fingerprint | `--auth fprintd` | yes | **yes** | "touch your security key" → finger |

Sites that require a user-verifying authenticator (many passkey flows) need
`--auth fprintd`. The AUR package defaults to pinentry, so an override is
required.

The override used on this machine:

`~/.config/systemd/user/linux-id.service.d/override.conf`

```ini
[Service]
ExecStart=
ExecStart=/usr/bin/linux-id --auth fprintd
```

The first `ExecStart=` clears the packaged command; the second sets the new one.
Restart the unit after editing:

```bash
systemctl --user daemon-reload
systemctl --user restart linux-id.service
```

---

## Device access

`linux-id` needs:

- `/dev/uhid` — to create the virtual HID device;
- `/dev/tpmrm0` — the TPM resource manager.

The package ships `/usr/lib/udev/rules.d/60-linux-id-fido-tpm.rules`:

```udev
KERNEL=="uhid",   SUBSYSTEM=="misc",   TAG+="uaccess"
KERNEL=="tpmrm0", SUBSYSTEM=="tpmrm",  TAG+="uaccess"
```

`TAG+="uaccess"` makes `systemd-logind` grant an ACL to the active seat user.
Verify:

```bash
getfacl /dev/uhid /dev/tpmrm0
# user:<you>:rw-
udevadm info -q all -n /dev/tpmrm0 | grep TAGS
# E: TAGS=:seat:systemd:uaccess:
```

If the ACL is missing, re-plug nothing — just:

```bash
sudo udevadm control --reload-rules
sudo udevadm trigger --subsystem-match=misc
sudo udevadm trigger --subsystem-match=tpmrm
```

---

## The virtual token

While the user service runs:

```bash
for f in /sys/class/hidraw/hidraw*/device/uevent; do
  grep -H -E 'HID_NAME|HID_ID' "$f"
done
```

```text
HID_ID=0003:000015D9:00000A37
HID_NAME=linux-id
```

- Vendor `0x15d9` (Sondrel/…) and product `0x0a37` are the identifiers
  `linux-id` presents. This is how you tell the virtual token apart from a real
  USB key.
- `/dev/hidrawN` number is **not stable**; always match on `HID_NAME`.
- The token disappears when `linux-id.service` stops. That is expected.

Inspect CTAP2 capabilities with any FIDO2 tool (e.g. `fido2-token -I`):

```text
versions: FIDO_2_0, FIDO_2_1
extensions: hmac-secret
options: rk, up, uv
```

`uv` is present because `--auth fprintd` is active.

---

## Chrome setup

There is **no Chrome configuration**. No policies, no `chrome://flags`, no
enterprise knobs. Chrome discovers the HID token.

Practical steps:

1. Make sure the service is running:
   ```bash
   systemctl --user is-active linux-id.service
   ```
2. **Restart Chrome** if it was already open when the service started. Chrome
   enumerates authenticators at device-attach time.
3. Open a test site:
   - <https://webauthn.io>
   - <https://demo.yubico.com/webauthn-technical/registration>
4. Register:
   - username → *Register*
   - when asked for an authenticator, choose **security key** / **this device**
   - Chrome shows "touch your security key"
   - `linux-id` triggers a fingerprint verify prompt via `fprintd`
   - touch the enrolled finger (`right-index-finger` here)
5. Authenticate:
   - sign out, choose *Authenticate*
   - touch the same finger

If the fingerprint does not match, `linux-id` returns a CTAP error and Chrome
shows a failure. Re-touch with the correct finger; there is no password fallback
inside the token itself.

---

## Credential storage

Resident credentials (`rk=true`) are written to:

```
~/.config/linux-id/creds.json
```

The file contains credential IDs, key handles, and per-credential seeds — **not**
raw private keys. The TPM derives and holds the actual signing keys. Copying the
file to another machine without the same TPM will not let the credentials work.

Back it up only to encrypted storage. Never commit it.

```bash
jq 'length' ~/.config/linux-id/creds.json   # count
```

To reset all passkeys (destructive):

```bash
systemctl --user stop linux-id.service
mv ~/.config/linux-id/creds.json ~/.config/linux-id/creds.json.bak
systemctl --user start linux-id.service
```

Sites will then require re-registration.

---

## Systemd unit hardening (what the package does)

`/usr/lib/systemd/user/linux-id.service` runs with a tight sandbox. Relevant
lines:

```ini
ConditionSecurity=tpm2
ConditionKernelModuleLoaded=uhid
ExecStart=/usr/bin/linux-id
DeviceAllow=/dev/tpmrm0
DeviceAllow=/dev/uhid
ProtectSystem=strict
ProtectHome=tmpfs
PrivateUsers=true
```

Because the service is sandboxed, do not move the TPM/uhid paths or run it as a
system unit. The override only changes `ExecStart`.

---

## Firefox / other browsers

`linux-id` is a normal HID authenticator, so other WebAuthn-capable browsers
should enumerate it too. This record only claims **Chrome 158** as tested. If a
browser does not see it:

1. confirm the service is running and `/dev/hidraw*` shows `HID_NAME=linux-id`;
2. fully quit and relaunch the browser;
3. check the browser was not started before the token existed;
4. try <https://webauthn.io> to separate site bugs from token bugs.

---

## Troubleshooting quick reference

| Symptom | Check | Fix |
| --- | --- | --- |
| No token in `hidraw` | `systemctl --user status linux-id` | start/enable service |
| Chrome never prompts | token attach time | restart Chrome |
| Chrome sees key, no fingerprint prompt | override missing | add `--auth fprintd` |
| `Permission denied` on `/dev/tpmrm0` | `getfacl /dev/tpmrm0` | reload udev, re-login |
| Fingerprint always `no-match` | `fprintd-verify -f right-index-finger` | re-enroll / use correct finger |
| Passkey works on one site only | site requires resident key or UV | expected; token supports `rk`+`uv` |
| Credentials vanish after reboot | `creds.json` missing | restore backup / re-register |

Full list: [TROUBLESHOOTING.md](TROUBLESHOOTING.md).
