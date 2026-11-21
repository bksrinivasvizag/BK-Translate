# BK Translate

BK Translate sends and receives live translation audio over a local network. This repository contains the Windows and macOS apps.

## Build on GitHub

The **Build BK Translate** workflow runs on pushes to `main` and on pull requests. You can also start it from **Actions → Build BK Translate → Run workflow**. When both jobs finish, open the run and download its artifacts:

- **BK-Translate-Windows** contains `bktranslation.exe` and the Windows guide, including the bundled Opus license notice.
- **BK-Translate-macOS-Universal** contains `bktranslation.dmg` for Apple Silicon and Intel.

GitHub Actions artifacts are available to people with access to the repository. The builds use an unsigned Windows executable and an ad-hoc signed, unnotarized macOS app.

## Build locally

### Windows

From the repository root on 64-bit Windows with the .NET 8 SDK and .NET Framework 4.8 installed:

```powershell
.\windows\build.ps1
```

The executable is written to `windows/dist/bktranslation.exe`. The build embeds the checked-in Concentus DLL. See the [Windows guide](windows/dist/README.txt) for setup and license details.

### macOS

From the repository root on macOS 13 or later with Xcode Command Line Tools installed:

```bash
bash mac/build-mac.sh
```

The universal app and disk image are written to `mac/build/`. See the [macOS guide](mac/README-mac.txt) for setup.
