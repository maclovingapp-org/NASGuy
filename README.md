<p align="center">
  <a href="https://macloving.app/apps/nasguy"><img src="docs/icon.png" width="128" height="128" alt="NAS Guy app icon"></a>
</p>

<h1 align="center">NAS Guy for Mac</h1>

<p align="center"><strong>Your NAS. Handled.</strong></p>

<p align="center">
  <img alt="macOS: 26+" src="https://img.shields.io/badge/macOS-26%2B-1f6feb">
  <img alt="Mac: Apple silicon" src="https://img.shields.io/badge/Mac-Apple%20silicon-444">
  <img alt="License: GPL-3.0" src="https://img.shields.io/badge/License-GPL--3.0-2ea043">
  <img alt="Price: Free" src="https://img.shields.io/badge/Price-Free-8957e5">
</p>

<p align="center">
  <a href="https://macloving.app/download/nasguy"><strong>Download</strong></a> ·
  <a href="https://macloving.app/apps/nasguy">Website</a> ·
  <a href="#features">Features</a> ·
  <a href="#questions">Questions</a> ·
  <a href="https://macloving.app/support">Support</a>
</p>

Look after your Synology's files, downloads and health from a Mac app, with no DSM tab open in a browser.

<!-- screenshot: docs/screenshot-light.png and docs/screenshot-dark.png go here once they exist -->

## What it does

NAS Guy is a Mac app for people who own a Synology NAS and would rather not do everything in DSM in a browser tab. It connects by address, custom domain or QuickConnect ID, whether you're at home or away.

NAS Guy is an independent application and is not affiliated with or endorsed by Synology Inc.

Use it to:

- Move files between your Mac and the NAS by dragging them
- Send a download to the NAS and check on it from your Mac
- See how your disks and storage are doing without signing in to DSM

## Features

- **Files:** Browse shared folders, rename, copy, move and delete, and preview with Quick Look.
- **Transfers:** Upload files and folders by drag and drop, and download to a folder you choose.
- **Search:** Search the NAS from the Files view, with results as you type.
- **Share links:** Create share links, with a password and expiry when your NAS offers them.
- **Download Station:** Add web, FTP or magnet links or .torrent files, then pause, resume or remove tasks. Set speed limits and turn the download schedule on or off.
- **System health:** See live charts for CPU, memory, network and disk activity, and check storage pools, volumes and disk health.
- **Restart and shutdown:** Restart or shut down the NAS after a clear confirmation.
- **Secure sign-in:** HTTPS by default, two-factor codes, Trust this Mac and a certificate pin for each NAS.

## Install

1. [Download NAS Guy](https://macloving.app/download/nasguy) from macloving.app.
2. Open the disk image and drag NAS Guy to Applications.
3. Open it. NAS Guy checks macloving.app for updates and installs them when you agree.

The download is signed and notarized by Apple. It's free, with no Macloving account.

## Requirements

- macOS 26 or later
- A Mac with Apple silicon
- A Synology NAS you can sign in to. The Downloads view needs Download Station on the NAS, and restart, shutdown and some system details usually need an administrator account.

### Permissions

| Permission | Why |
| --- | --- |
| Local Network | To reach your NAS on your home or office network. |

## Privacy

- **Network:** Only the NAS you add, plus macloving.app, to check for updates, and Macloving's file storage when it downloads one. If you use a QuickConnect ID, Synology's QuickConnect servers locate your NAS and may relay the connection.
- **Your data:** Passwords, trusted-device tokens and certificate pins stay in this Mac's Keychain. Connection details, settings and transfer history stay on your Mac, and exported diagnostics are redacted. There are no accounts, analytics or cloud sync.

Read the full [privacy policy](https://macloving.app/privacy).

## Questions

### Does it have to save my password?

No. Turn off Remember password and it stays in memory only until you quit.

### Can I connect without HTTPS?

Only on a trusted local network. Plain HTTP sits under Advanced, is marked unsafe, and isn't available with QuickConnect.

### What happens if my NAS's certificate changes?

NAS Guy blocks the connection and shows you the old and new fingerprints, so you can decide what to do.

### Will QuickConnect always work?

It relies on a Synology protocol that isn't publicly documented. If that changes, you'll see a clear message, and direct and custom-domain connections keep working.

## Build from source

You need Xcode 27 or later.

```bash
git clone https://github.com/maclovingapp-org/NASGuy.git
cd NASGuy
open NASGuy.xcodeproj
```

Pick the **NASGuy** scheme, choose your own team under Signing & Capabilities, and press Run.

[docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) explains how the code is laid out and tested.

## Help and contributing

- Found a bug or have an idea? [Open an issue](https://github.com/maclovingapp-org/NASGuy/issues).
- Want to send a change? Read [CONTRIBUTING.md](CONTRIBUTING.md) first.
- Found a security problem? Please report it privately. [SECURITY.md](SECURITY.md) explains how.

## More free Mac apps from Macloving

- [ArchiveKit](https://macloving.app/apps/archivekit): A focused archive studio for the Mac.
- [DietPDF](https://macloving.app/apps/dietpdf): Make PDFs smaller without losing what matters.
- [Maestro PDF](https://github.com/maclovingapp-org/maestropdf): Read, edit and sign PDFs, all on your Mac.
- [Mountwell](https://github.com/maclovingapp-org/Mountwell): Put S3 buckets, SFTP servers and WebDAV shares in Finder's sidebar and work with them like a drive.

See [all apps](https://macloving.app/apps).

## License

NAS Guy is released under the [GPL-3.0 license](LICENSE). Third-party parts keep their own licenses.

The Macloving and NAS Guy names, logos and icons are not covered by that license. Please use your own if you publish a changed version.

© 2026 Macloving, a Space Cherries LLC product.
