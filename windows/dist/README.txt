==========================================================================
  BKTRANSLATION for Windows - version 1.1 (14 Nov 2026)
  - Sends a microphone to one multicast address and up to three servers,
    the same way as the Raspberry Pi encoder.
  - Listens to a multicast stream and plays it on this PC.
  - Can start with Windows and run in the background (system tray).
==========================================================================

WHAT YOU NEED
  - Windows 10 or Windows 11 with .NET Framework 4.8.

INSTALL OR RUN PORTABLE
  - Installer: run BK-Translate-Windows-Setup.exe. It installs for your
    Windows account and adds BK Translate to the Start menu.
  - Portable: extract BK-Translate-Windows-Portable.zip to a folder you
    control, then run bktranslation.exe. Use a stable path if you enable
    Start with Windows. Both editions use the same per-user settings.
  - These builds are unsigned unless your distributor signs them.

UNINSTALL
  - Right-click the tray icon and choose Exit. Closing the window can leave
    the app running.
  - Installer: remove BK Translate from Settings > Apps. Its uninstaller
    removes the Start menu shortcut and the startup entry if it points to
    this installation.
  - Portable: turn off Start with Windows before exiting, then remove
    the extracted files. Settings are retained. For a full reset of
    either edition, remove %APPDATA%\bktranslation after closing the app.


SEND (stream a microphone)
  1. MICROPHONE: choose your microphone. Plugged one in after opening
     the app? Click "Refresh". "Test tone" sends beeps instead, so you
     can test receivers without speaking.

  2. OUTPUTS: tick the outputs you want and check address and port.
     They start with the Pi's settings:
         Multicast   239.100.0.1             port 20203
         Server 1    172.16.0.99             port 20203
         Server 2    tl.brahmakumaris.com    port 20203
         Server 3    tl2.brahmakumaris.com   port 20203
     Any row can hold a multicast address. So to send to a second
     multicast port, put e.g. 239.100.0.1 in Server 3 with another port.

  3. MULTICAST NETWORK: choose the network adapter that connects to the
     receivers, e.g. "192.168.20.31   20 Vlan". "Automatic" lets Windows
     choose, which can pick the wrong adapter on PCs with a VPN
     (ZeroTier) or Dante adapter. This setting is also used for
     listening.

  4. Click "Start streaming" and speak. The level bar should move
     (mostly green, sometimes yellow). Each output shows
     "OK: <address>, <number> sent".

  5. Listen on every receiver. Packets leaving the PC do not prove they
     arrive.


LISTEN ON THIS PC
  1. ADDRESS and PORT: the multicast stream to play, e.g. 239.100.0.1
     port 20203 (the Pi's stream), or any other multicast address/port.
     Leave Address empty to play audio that is sent straight to this
     PC's own IP address on that port.
  2. PLAY ON: choose speakers or headphones.
  3. Click "Start listening". The status shows who is sending, e.g.
     "Playing from 192.168.20.109: 1,234 packets, 0 lost".
  4. VOLUME can be changed while playing.

  - Listening works on its own: you can listen to the Pi without
    streaming from this PC. If this PC streams to the same multicast
    address, you hear your own stream (use headphones to avoid echo).
  - About 0.1 s of audio is buffered to smooth out network timing.
  - "Two senders on this address ... Stop one of them!" means two
    devices (e.g. the Pi and a PC) stream to the same address and port.
    Receivers then get broken audio. The app keeps playing the first
    one.
  - WINDOWS FIREWALL: the first time you listen, Windows may ask whether
    bktranslation may use the network. Allow it (at least on private
    networks), or audio from other devices cannot arrive. If you clicked
    Cancel: Start > "Allow an app through Windows Firewall" > Change
    settings > tick bktranslation. (If you move the exe to another
    folder, Windows asks again.)


START WITH WINDOWS AND BACKGROUND (SYSTEM TRAY)
  In "Startup and background":
  - Start with Windows (in the system tray): the app starts hidden in
    the system tray when you sign in to Windows. Turning this on also
    ticks "Start streaming when the app opens" if neither start option
    was ticked (untick it if you only want the app to start).
  - Keep running in the system tray when closed (on by default): the X
    button and Minimize hide the window; streaming and listening go on.
  - Start streaming / Start listening when the app opens: start
    automatically, also after Windows starts.

  System tray icon (near the clock; click ^ if it is hidden):
  - Double-click: open the window.
  - Right-click: Open, Start/Stop streaming, Start/Stop listening, Exit.
  - To really close the app, right-click the tray icon > Exit.
  - Opening bktranslation.exe again while it runs shows the window.
  - If you move the exe, open it once from the new place; "Start with
    Windows" is updated to the new location.


IMPORTANT
  - Do NOT stream from this PC and the Pi to the same receivers at the
    same time. Stop the Pi first (log in to it and run
    "systemctl stop encode.service"; start it again later with
    "systemctl start encode.service").
  - Settings are saved automatically in
        %APPDATA%\bktranslation\settings.ini
    (each Windows user and each PC has its own settings).
  - Only one copy of the app runs at a time.
  - While streaming, send settings are locked; while listening, listen
    settings are locked. Stop first to change them.


WHAT THE STATUS MESSAGES MEAN
  Sending:
  OK: 45.112.29.204, 1,234 sent   Packets are going out to that address.
  Looking up address...           Finding the server name (DNS).
  Can't find address: ...         Name lookup failed. Retried every 5 s.
                                  Other outputs keep working.
  Waiting for audio (...)         Address OK, no audio yet (microphone
                                  missing or starting).
  Send error: ...                 The network refused the packet (no
                                  route, cable unplugged).
  Microphone "Problem: ..."       E.g. microphone unplugged. Retried every
                                  3 s; continues by itself when it is back.
  Listening:
  Playing from <address>: ...     Audio is arriving and playing.
  Waiting for audio on ...        Nothing received yet.
  No audio on ... yet. Check ...  Nothing for 5 s: check the sender, the
                                  Multicast network adapter, the firewall.
  No audio for N s                The stream stopped.
  Two senders on this address     See "Listen on this PC".


TROUBLESHOOTING
  Level bar does not move / shows "silent"
    - Wrong microphone, or the microphone is muted.
    - Windows privacy blocks the microphone: Settings > Privacy &
      security > Microphone > turn on "Microphone access" and "Let
      desktop apps access your microphone".
  Multicast receivers (or the Listen section) get nothing
    - Choose the correct "Multicast network" adapter.
    - Allow bktranslation in Windows Firewall (see "Listen on this PC").
  Sound too loud or distorted (sending)
    - Lower "Gain", or untick "Limiter".
  The saved microphone/speaker shows "(not connected - waiting for it)"
    - Plug it in; it is used as soon as Windows sees it. Or choose
      another one.


AUDIO FORMAT (same as the Pi)
  RTP, Opus, 48000 Hz, mono, 96 kbit/s (changeable), 20 ms packets,
  payload type 96. RTCP sender reports go to the RTP port + 1 every
  5 seconds. Gain +3 dB and a limiter tuned like the Pi's FFmpeg
  "alimiter" filter (similar sound, not bit-identical).
  Receiver SDP line:  a=rtpmap:96 opus/48000/2


COMMAND LINE (advanced, optional)
  --background         start hidden in the system tray
  --autostart          start streaming when the app opens
  --listen             start listening when the app opens
  --config <file>      use this settings file instead of %APPDATA%
  --exit-after <sec>   stop and close after this many seconds
  --log <file>         also write the log (with 5-second statistics)
                       to a file


REBUILDING FROM SOURCE
  The source code is in the bktranslation folder (src\*.cs). Install the
  .NET SDK, then run build.ps1. It needs lib\Concentus.dll (Concentus
  1.1.7 from nuget.org).


LICENSE NOTICE
  Opus encoding and decoding is done by Concentus 1.1.7, a C# port of
  the Opus codec by Logan Stromberg (https://github.com/lostromb/concentus),
  which is embedded in bktranslation.exe. It is distributed under the
  Opus license (https://opus-codec.org/license/):

  Copyright 2001-2011 Xiph.Org, Skype Limited, Octasic,
                      Jean-Marc Valin, Timothy B. Terriberry,
                      CSIRO, Gregory Maxwell, Mark Borgerding,
                      Erik de Castro Lopo

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions
  are met:

  - Redistributions of source code must retain the above copyright
  notice, this list of conditions and the following disclaimer.

  - Redistributions in binary form must reproduce the above copyright
  notice, this list of conditions and the following disclaimer in the
  documentation and/or other materials provided with the distribution.

  - Neither the name of Internet Society, IETF or IETF Trust, nor the
  names of specific contributors, may be used to endorse or promote
  products derived from this software without specific prior written
  permission.

  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
  "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
  LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
  A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
  OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
  SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
  LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
  THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
  OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
========================================================== END OF README ==
