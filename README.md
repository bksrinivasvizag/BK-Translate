# BK Translate

BK Translate sends and receives live translation audio over a local network.

## Download

These links always give the newest version.

| Computer | Download |
|---|---|
| **Windows 10 and 11** (installer) | [BK-Translate-Windows-Setup.exe](https://github.com/bksrinivasvizag/BK-Translate/releases/latest/download/BK-Translate-Windows-Setup.exe) |
| **Windows** (portable, no install) | [BK-Translate-Windows-Portable.zip](https://github.com/bksrinivasvizag/BK-Translate/releases/latest/download/BK-Translate-Windows-Portable.zip) |
| **Mac, macOS 13 and newer** | [bktranslation.dmg](https://github.com/bksrinivasvizag/BK-Translate/releases/latest/download/bktranslation.dmg) |
| **Mac** (portable) | [BK-Translate-macOS-Portable.zip](https://github.com/bksrinivasvizag/BK-Translate/releases/latest/download/BK-Translate-macOS-Portable.zip) |

All versions are on the [Releases page](https://github.com/bksrinivasvizag/BK-Translate/releases). The packages are not code-signed (see below), so Windows or macOS may ask for confirmation the first time.

## Packages

| Platform | Installer | Portable |
| --- | --- | --- |
| Windows 10 and 11 | `BK-Translate-Windows-Setup.exe` installs for the current user and adds a Start menu shortcut. | Extract `BK-Translate-Windows-Portable.zip` and run `bktranslation.exe`. |
| macOS 13 and newer | Open `bktranslation.dmg` and drag the app to Applications. | Extract `BK-Translate-macOS-Portable.zip` and open the app from a folder you control. |

Each package includes a platform guide with uninstall steps. Both editions on a platform share per-user settings. Turn off any startup option before removing a portable copy.

The Windows packages are unsigned. The macOS packages use an ad-hoc signature and are unnotarized. For public distribution, sign the Windows executable and installer with a trusted code-signing identity, and sign the Mac app with Apple Developer ID and notarize the distributed packages.

## Build on GitHub

**Build BK Translate** runs on pushes to `main` and on pull requests. To run it manually, choose **Actions → Build BK Translate → Run workflow**. Download **BK-Translate-Windows** and **BK-Translate-macOS-Universal** from the run's artifacts.

## Build locally

### Windows

Install the .NET 8 SDK, .NET Framework 4.8, and Inno Setup 6. From the repository root:

```powershell
.\windows\package.ps1
```

The setup EXE and portable ZIP are written to `windows/dist/`. To build only the standalone executable, run `.\windows\build.ps1`. See the [Windows guide](windows/dist/README.txt) for setup and for the bundled Concentus license notice.

### macOS

Install Xcode Command Line Tools on macOS 13 or later and run:

```bash
bash mac/build-mac.sh
```

The universal app, DMG, and portable ZIP are written to `mac/build/` and support Apple Silicon and Intel. See the [macOS guide](mac/README-mac.txt) for setup.
