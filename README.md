[中文](README_ZH.md) | **English**

# KeeStone

[![Release](https://img.shields.io/github/v/release/lyj404/keestone)](https://github.com/lyj404/keestone/releases/latest)
[![License](https://img.shields.io/badge/license-Apache--2.0-blue)](LICENSE)
[![Platform](https://img.shields.io/badge/platform-Windows%20%7C%20Linux%20%7C%20macOS%20%7C%20Android-lightgrey)](#install)

A cross-platform KeePass-compatible password manager built with Flutter.

<p align="center">
  <img src="assets/images/screenshot_en.png" width="600" alt="Desktop">
</p>

## Features

- Full KDBX 3.x / 4.x compatibility (read/write, merge sync)
- Cloud sync via WebDAV, Git (GitHub / Gitee / GitLab), or S3-compatible object storage
- TOTP, fingerprint unlock, key file dual-factor auth
- CSV / KDBX import & export (Chrome, 1Password, LastPass, Bitwarden, etc.)
- File attachments, entry history, custom fields, tags & groups
- Password generator, auto-lock/save, clipboard auto-clear, expiry reminders
- Local password health audit (weak / reused / expired passwords; no network)
- Optional Have I Been Pwned password breach checks
- Android autofill for browsers and apps, plus AutoType on Windows and Linux (X11)
- [Chrome and Chromium extension](#browser-extension) for filling and saving website logins, copying TOTP codes, and generating passwords
- Favorites and pinned entries, entry templates, username suggestions
- System tray, keyboard shortcuts, light/dark theme, Chinese/English

## Install

Download the package for your platform from the [latest stable release](https://github.com/lyj404/keestone/releases/latest). The release page links directly to each package.

| Platform | Download |
| --- | --- |
| Windows | Setup (`-setup.exe`) or portable ZIP for x64 and ARM64 |
| Debian / Ubuntu | DEB for amd64 and arm64 |
| Other Linux distributions | Portable tar.gz for x64 and arm64 |
| Arch Linux | `yay -S keestone-bin` or `paru -S keestone-bin` |
| macOS | PKG or ZIP for Apple Silicon (arm64) and Intel (x64) |
| Android | APK for arm64-v8a, armeabi-v7a and x86_64 |

**Browser extension for Chrome and Chromium** · [![Latest extension release (ZIP)](https://img.shields.io/github/v/release/lyj404/keestone-browser-extension?label=ZIP)](https://github.com/lyj404/keestone-browser-extension/releases/latest) · [Setup instructions](#browser-extension)

macOS builds have limited device testing. Bug reports and feedback are welcome
via [GitHub Issues](https://github.com/lyj404/keestone/issues).

### Check for updates

Open **About → Check for updates** on Windows, Linux, macOS or Android.
Windows Setup installations and Android release builds can download and verify
a matching installer in KeeStone, then open it after you confirm.
For other packages, follow the release page link or update through your package manager.

## Build from Source

Use Flutter 3.50.3 with Dart 3.14.3.

```bash
git clone https://github.com/lyj404/keestone
cd keestone
flutter pub get
flutter run -d windows    # or linux / macos / android
```

## Tech Stack

[Flutter](https://flutter.dev) · [Riverpod](https://pub.dev/packages/flutter_riverpod) · [go_router](https://pub.dev/packages/go_router) · [kpasslib](https://pub.dev/packages/kpasslib) · [WebDAV](https://pub.dev/packages/webdav_client) · [local_auth](https://pub.dev/packages/local_auth)

## Logs

When reporting a bug, attaching the log file helps a lot. KeeStone records
**warning and error** level messages, rotating at 2 MB per file with 5
generations kept (10 MB total) — the oldest files are removed automatically.

Log files are named `keestone-error.log` (plus older generations
`.1`–`.4`), located at:

| Platform | Location |
| -------- | -------- |
| Windows | `C:\Users\<user>\Documents\KeeStone\logs\`¹ |
| Linux | `~/Documents/KeeStone/logs/` |
| macOS | `~/Library/Containers/com.keestone.keestone/Data/Documents/KeeStone/logs/` (app sandbox) |
| Android | `/storage/emulated/0/Android/data/com.keestone.keestone/files/KeeStone/logs/` |

¹ Follows the system "Documents" known folder, which may differ if it has been
relocated.

On **macOS and Android**, where the path is hard to reach manually, use
**Settings → General → Export Logs** to save the log files to a chosen location.

## Password Health

Open **Password Health** from Tools, the overflow menu, or Settings (available on desktop and mobile). The standard scan is fully local.

| Check | Description |
| ----- | ----------- |
| Empty password | Entry has no password |
| Weak / fair password | Strength score is weak or fair |
| Reused password | The same password is used by two or more entries |
| Expired | Expiry date is in the past |
| Expiring soon | Expires within 7 days |

Results are ranked by severity. Tap a finding to open the entry and fix it. The report never includes plaintext passwords.

The optional **Check for breaches** action queries Have I Been Pwned's Pwned
Passwords service after confirmation. It uses k-anonymity: only the first five
characters of each password's SHA-1 hash are sent; the full hash and password
stay on the device. Network failures are reported separately from a clean result.

## Browser Extension

The KeeStone extension for Chrome and Chromium connects to KeeStone on Windows, Linux, and macOS. It fills matching website logins, copies TOTP codes, and generates passwords.

1. Download the ZIP from the [latest extension release](https://github.com/lyj404/keestone-browser-extension/releases/latest) and extract it. Open `chrome://extensions`, enable **Developer mode**, and use **Load unpacked** to select the extracted directory containing `manifest.json`.
2. Windows Setup, macOS PKG, Linux DEB and AUR packages register the native host. For ZIP and tar.gz bundles, [run the included registration script](native/keestone-browser-host/README.md). Unlock the vault, enable **Browser integration** in KeeStone under **Settings → General**, and use the pairing code in the extension popup.
3. In the extension popup, turn on **Autofill for saved sites** and grant HTTPS site access once. With the vault unlocked, click the username or password field and choose a saved account from the dropdown. You submit the form when ready.

Enable **Ask to save after signing in** and grant site access to review and save logins on supported HTTP or HTTPS sites. You can also generate a password for the current site and save the new login after signing in or registering. If the desktop app is disconnected, **Start KeeStone** opens it through a compatible native host. Unlock your vault and refresh the popup to continue. See the [browser extension guide](https://github.com/lyj404/keestone-browser-extension) for details.

## Autofill and AutoType

On Android, enable **Autofill** in KeeStone's settings and select KeeStone as
the system autofill service. Unlock the database, then select a suggested entry
in a supported app or browser. Store a full URL such as
`https://example.com/login` in the entry's URL field; Android app package IDs
can be specified as `androidapp://com.example.app`. Filling requires device
authentication, independently of the app's biometric unlock setting.

To configure an Android app entry:

1. Find the app's package ID. For an app listed on Google Play, it is the
   value of `id` in its listing URL. Alternatively, connect the device with USB
   debugging enabled and run `adb shell pm list packages -3` to list installed
   third-party package IDs.
2. Edit the entry and put `androidapp://com.example.app` in its **URL** field,
   replacing `com.example.app` with the app's package ID. To use one entry for
   both a website and an app, separate values with a semicolon or a newline, for
   example: `https://example.com/login; androidapp://com.example.app`.
3. Save the entry, unlock the database, open the app's login screen and tap a
   username or password field. Select the KeeStone suggestion and authenticate
   when prompted. The target app must expose its login fields to Android autofill.

When manually choosing an entry for a supported Android app, select **Remember
this app** to associate that app with the entry for future autofill.

On Windows and Linux (X11), AutoType uses **Ctrl+Alt+A** by default to choose an
entry and type into the previously focused window. You can change the shortcut
in **Settings → General** and customize the KeePass AutoType sequence per entry.
AutoType is currently unavailable on macOS and Wayland.

An iOS Credential Provider extension is included in the source, but requires
Apple Developer signing and device setup and has not been presented as a tested
release feature. See [iOS setup and verification](ios/CredentialProvider/README.md).

## Organizing entries

Mark entries as favorites or pin them to the top; a favorites view is available
on desktop and mobile. New entries can use built-in templates for logins, bank
accounts, cards, secure notes, servers, identities and software licenses.
Username suggestions draw from the current database and can be disabled in settings.

## Cloud Sync

Choose one active backend under **Settings → Sync**.

- **WebDAV** — any standards-compliant server (Nextcloud, Jianguoyun, etc.).
- **Git** — stores the database in a private Gist (GitHub / Gitee) or
  Snippet (GitLab, including self-hosted). No repository needed: the first
  sync creates the gist/snippet automatically and later syncs update it.
  Requires a personal access token with gist/snippet write permission.
- **S3** — stores the KDBX file in an existing bucket on AWS S3 or an
  S3-compatible service such as MinIO. Enter the endpoint, region, bucket,
  access key ID, and secret access key. You can set a remote folder and
  filename, enable path-style addressing, or provide a session token for
  temporary credentials.

When KeeStone detects a remote change during upload, it keeps your local changes
and reports a conflict. You can review the conflict before choosing whether to
download the cloud version or overwrite it with your local copy. If an upload
fails, you can retry it using the saved local copy.

## Friendly Links

- [LINUX DO Community](https://linux.do/)

## License

[Apache License 2.0](LICENSE)
