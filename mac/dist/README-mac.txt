==========================================================================
  BKTRANSLATION for Mac - version 1.1 (14 Nov 2026)
  - Sends a microphone to one multicast address and up to three servers,
    the same way as the Raspberry Pi encoder and the Windows app.
  - Listens to a multicast stream and plays it on this Mac.
  - Can start at login and run in the background (menu bar).
==========================================================================

WHAT YOU NEED
  - macOS 13 (Ventura) or newer. Apple Silicon (M1-M4) and Intel Macs.
  - Nothing else to install. The app uses macOS's own Opus audio codec.


INSTALL OR RUN PORTABLE
  - Disk image: open bktranslation.dmg, drag bktranslation to Applications,
    and eject the disk image. Open the copy in Applications.
  - Portable: extract BK-Translate-macOS-Portable.zip to a writable folder
    and launch the extracted app. Both editions use the same settings.
  - These builds are ad-hoc signed and unnotarized unless your distributor
    provides a notarized build. macOS may refuse to open unnotarized downloads.

UNINSTALL
  1. Open bktranslation and turn off Start at login under Startup and background.
  2. Quit bktranslation from the menu bar or the application menu.
  3. Move the app in Applications (or the extracted portable app) to Trash.
  4. If the app was already removed and a startup entry remains, remove
     the app-owned ~/Library/LaunchAgents/app.bktranslation.plist and
     sign out and back in. This stops it from loading at the next login.
  Settings stay in ~/Library/Application Support/bktranslation. For a
  full reset, remove that folder after quitting the app.

FIRST START
  macOS may ask two questions - click "Allow" for both:
  - "bktranslation would like to access the microphone"
  - "Allow bktranslation to find devices on local networks?"
  Without Local Network permission the app cannot send to or receive
  from devices on your network (the log then says "No route to host").
  To change them later: System Settings > Privacy & Security >
  Microphone / Local Network.


SEND (stream a microphone)
  1. MICROPHONE: choose your microphone. "Refresh" reloads the lists.
     "Test tone" sends beeps instead, to test receivers without speaking.
     Note: virtual devices such as "Wave Link MicrophoneFX" only carry
     sound while their app (e.g. Elgato Wave Link) is running.
  2. OUTPUTS: tick the outputs you want and check address and port.
     They start with the Pi's settings:
         Multicast   239.100.0.1             port 20203
         Server 1    172.16.0.99             port 20203
         Server 2    tl.brahmakumaris.com    port 20203
         Server 3    tl2.brahmakumaris.com   port 20203
     Any row can hold a multicast address (e.g. a second multicast port).
  3. MULTICAST NETWORK: choose the adapter that connects to the
     receivers, e.g. "192.168.20.38   en0 (Ethernet)" - not the Dante
     adapter. Also used for listening.
  4. Click "Start streaming" and speak. The level bar should move.
     Each output shows "OK: <address>, <number> sent".
  5. Listen on every receiver to confirm.


LISTEN ON THIS MAC
  1. ADDRESS and PORT of the stream, e.g. 239.100.0.1 port 20203 (the
     Pi). Leave Address empty for audio sent straight to this Mac.
  2. PLAY ON: choose speakers or headphones.
  3. Click "Start listening". The status shows who is sending, e.g.
     "Playing from 192.168.20.109: 1,234 packets, 0 lost".
  - Works without streaming. Use headphones if this Mac's microphone is
    streaming to the same address, to avoid echo.
  - "Two senders on this address ... Stop one of them!" means two
    devices stream to the same address and port.


START AT LOGIN AND BACKGROUND (MENU BAR)
  In "Startup and background":
  - Start at login (in the menu bar): bktranslation starts hidden in the
    menu bar when you log in. Turning it on also ticks "Start streaming
    when the app opens" if neither start option was ticked (untick it if
    you only want the app to start). macOS may show "Background Items
    Added" - that is this setting. It is listed in System Settings >
    General > Login Items & Extensions.
  - Keep running in the menu bar when the window is closed (on by
    default): closing the window keeps streaming and listening going;
    the Dock icon disappears.
  - Start streaming / Start listening when the app opens.

  Menu bar icon (waveform; filled circle while streaming or listening):
  click it for Open, Start/Stop streaming, Start/Stop listening, Quit.
  To really quit: menu bar icon > Quit bktranslation (or Cmd+Q).
  Opening bktranslation again while it runs shows the window.
  If you move the app, open it once from the new place; "Start at
  login" is updated automatically.


IMPORTANT
  - Do NOT stream from this Mac and the Pi (or a PC) to the same
    receivers at the same time.
  - Settings are saved in
        ~/Library/Application Support/bktranslation/settings.ini
  - While streaming, send settings are locked; while listening, listen
    settings are locked. Stop first to change them.


STATUS MESSAGES AND TROUBLESHOOTING
  Same as the Windows app (see its README). Mac-specific:
  - "No route to host (... allow Local Network ...)": turn on
    bktranslation in System Settings > Privacy & Security > Local Network.
  - "waiting for permission to use the microphone" / "microphone access
    is not allowed": System Settings > Privacy & Security > Microphone >
    turn on bktranslation.
  - Level bar shows "silent": the selected input carries no sound (check
    the device, or the app behind a virtual device).


AUDIO FORMAT (same as the Pi and the Windows app)
  RTP, Opus, 48000 Hz, mono, 96 kbit/s (changeable), 20 ms packets,
  payload type 96, RTCP sender reports to port + 1 every 5 seconds.
  Gain +3 dB and a limiter tuned like the Pi's (similar sound).
  Receiver SDP line:  a=rtpmap:96 opus/48000/2


REBUILDING FROM SOURCE
  Source: the "mac" folder (src/*.swift, Info.plist, make-icon.swift).
  On a Mac with the Xcode Command Line Tools (xcode-select --install):
      ./build-mac.sh
  It creates build/bktranslation.app and build/bktranslation.dmg.
  After a rebuild macOS asks for Microphone and Local Network
  permission again (the app is signed locally, not by Apple).
========================================================== END OF README ==
