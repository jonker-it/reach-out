<p align="center">
  <img src="images/logo.png" alt="Reach Out" width="260">
</p>

<p align="center">
  <b>Remote support for Windows: fast, end-to-end encrypted, self-hosted.</b><br>
  <a href="https://arnoldit.nl/software/reach-out/#download"><b>Download Reach Out</b></a> ·
  <a href="https://arnoldit.nl/software/reach-out/">Website</a> ·
  <a href="BUILDING.md">Build from source</a> ·
  <a href="Docs/PROTOCOL.md">Protocol</a>
</p>

---

Reach Out lets one person get help and another give it. The helped PC shows
a 9-digit ID and **asks before anything is shared**; the helper sees the
screen and, when allowed, takes control. Sessions go **directly between the
two PCs** whenever the network allows it, and are encrypted end to end, so
not even the server in between can read them. You run that server yourself.

<p align="center">
  <img src="images/main-light.png" alt="Reach Out main window, light" width="49%">
  <img src="images/main-dark.png" alt="Reach Out main window, dark" width="49%">
</p>

This repository is the **open edition** of the Reach Out program
(Reach.exe), licensed AGPL-3.0. It is the same program as the free download,
without the Pro parts.

## Features

- **Consent first:** the helped person chooses View only, Allow control or
  Deny, can pause or stop at any time, and an on-screen bar shows that a
  session is running.
- **Fast picture:** up to **60 frames per second** (up to **120** in gaming
  mode), H.264 video encoded *and* decoded on the graphics card when it can
  (see below), or changed tiles only. The helper's window draws the scaled
  picture with Direct2D.
- **Gaming mode** (free): play a game on the other PC with as little delay as
  possible. It starts at 60 fps and only steps up to the other screen's
  refresh rate (at most 120) while the link and that PC keep up easily; keys
  go by scan code, and while a game hides the mouse pointer your mouse is held
  in the picture and sends raw movements (Ctrl+Alt+G frees it). Keyboard and
  mouse; direct link only.
- Chat, **shared clipboard** (text, pictures and copied files: copy in
  Explorer on one PC, paste on the other), **file transfer** both ways with
  whole folders by drag and drop, sound from the helped PC, choice of screen
  on multi-monitor PCs.
- **Restart and reconnect:** restart the helped PC and get back in at the
  Windows sign-in screen, with a one-time ticket instead of a new consent.
- Optional support service for UAC prompts and the secure desktop, only
  inside a session the person allowed.
- Address book with encrypted sync between your own PCs, session history,
  session reports.
- Day, night and automatic look in a Windows 11 style window.
- One small exe, no installation needed, no account, no cloud.

<p align="center">
  <img src="images/dialog-light.png" alt="Reach Out dialog" width="60%">
</p>

## How it works (technical)

**Encryption.** All cryptography uses Windows CNG (bcrypt.dll); nothing
extra ships with the exe.
- Every connection to the server starts with a handshake: a fresh ECDH P-256
  key per attempt, and the server proves who it is with its long-term
  ECDSA P-256 identity key. Reach Out pins that key on first use and refuses a
  server whose key changes.
- For a session, both PCs make a shared secret with **ECDH P-256** and derive
  separate **AES-256-GCM** keys per direction with HKDF-SHA-256. Every packet
  is authenticated; forged, damaged or **replayed** packets are dropped.
- Both PCs show a **check number** (from SHA-256 over both public keys), so
  the two people can confirm over the phone that nobody sits in between.
- When no direct path is possible, the server only passes the already
  encrypted packets on. It cannot read or change them.

**Network.** One UDP socket does everything: register with the server,
**UDP hole punching** for a direct PC-to-PC path (also inside the same LAN),
and relay forwarding as the last way out. Networks that block UDP fall back
to TCP (ports 8445, 443, 80) and then to a WebSocket (`wss://`), also through
the system proxy. Backup servers are tried by themselves when the main one
cannot be reached.

**Screen capture and video.**
- Capture through the graphics card with **DXGI Desktop Duplication** (GDI
  only as a fallback), so a still screen costs almost nothing.
- **H.264 through Windows Media Foundation**, using the hardware encoder when
  there is one (**Intel Quick Sync, NVIDIA NVENC, AMD AMF**) and the Microsoft
  software encoder otherwise; it switches by itself if the hardware encoder
  fails. No B-frames and no lookahead: every frame goes out at once.
- Without H.264: only the 64×64 tiles that changed, zlib-compressed.
- Several frames in flight with per-frame ACK/NACK and resend of only the
  missing pieces, so **60 fps holds over links with a 40 ms round trip**. The
  helped PC picks 60 or 30 fps by itself from how busy the PC and link are.
- Input events are numbered and resent until acknowledged, and applied once,
  in order.
- **On the helper's side** the H.264 stream is decoded with **DXVA** (a D3D11
  device handed to the Media Foundation decoder) and the scaled picture is
  drawn by **Direct2D** with cubic filtering in a child window over the
  picture (about 1.4 ms per 1080p frame instead of 6 ms with GDI). Software
  decoding and GDI stay as automatic fallbacks.

**Gaming mode.** Turned on by the helper, refused while the session goes
through the server (it needs the direct link).
- Frame rate in steps 30 / 60 / top, where top is the helped screen's refresh
  rate (at most 120). It starts where the session is and only goes up after
  three clean two-second looks (no frames waiting for room, capture + encode
  under 60% of the frame time); two bad looks step down again. A steady 60
  beats a stuttering 120, and 120 costs about a quarter more bandwidth than
  60, not double.
- A thread with a **high-resolution waitable timer** ticks every 2 ms (a
  Windows timer would give 10-16 ms while Reach Out is minimized). With
  Desktop Duplication an unchanged screen costs almost nothing, so a new game
  frame leaves within about 2 ms of being drawn.
- Fastest encoder setting (hardware encoders too) and at most 3 frames queued
  on the link instead of 4.
- Input: **raw input** on the helper's PC. Keys go as **scan codes**
  (`KEYEVENTF_SCANCODE`), which games read. When a game on the helped PC hides
  the pointer, the helper's mouse is locked in the picture (`ClipCursor`) and
  sends **relative movement**, gathered for 3 ms, plus buttons (including the
  side buttons) and wheel without any absolute jump.

**Shared clipboard.** Text, pictures (PNG) and files copied in Explorer
(offered first, sent only when the other PC asks; at most 2000 files and
200 MB, then Ctrl+V pastes them). Dropped folders go with their contents.

**Sound.** WASAPI loopback of what the helped PC plays, mono 16 kHz, G.711
mu-law in 20 ms packets that are never resent (a lost packet is a tiny gap,
never a delay).

**Built with** Delphi (Object Pascal), VCL and Indy, for Windows 10 and 11.
The full wire protocol is in [Docs/PROTOCOL.md](Docs/PROTOCOL.md).

## Open edition and Reach Out Pro

| | Open edition (this source) | Reach Out Pro |
|---|---|---|
| Screen sharing, control, consent, pause/stop | yes | yes |
| Chat, clipboard (text, pictures, files), file transfer, sound, several screens | yes | yes |
| Gaming mode (up to 120 fps, raw mouse and keys) | yes | yes |
| Restart and reconnect, sign-in screen, support service | yes | yes |
| Address book with sync, history, session reports | yes | yes |
| IT menu: health checks, clean-up, scripts | - | yes |
| PC Move (move settings to a new PC) | - | yes |

The server you connect to decides the rest: a free Reach Out server serves
up to 5 PCs; with a Pro server licence there is no limit, full relay speed,
your company name and logo in Reach Out, backup servers, unattended access
and more. The server (Reach Out Relay server and its Manager) is a free
download from [arnoldit.nl](https://arnoldit.nl/software/reach-out/); it is
not part of this repository.

**Going Pro** needs no new install: the official download already contains
everything, and a server licence entered in the Manager switches it on.

## Building

See [BUILDING.md](BUILDING.md). In short: open `Source\Reach.dproj` in
Delphi 13 (the free Community Edition works) and build Release.

`Source\ReachExtensions.pas` (and a few hooks in `ReachSession.pas` and
`ReachCapture.pas`) are where the closed Pro units plug in. In this edition
the hooks are empty, so the IT menu stays hidden and a helper asking for IT
checks or scripts is told they are not part of this build.

## Licence

Copyright (C) 2025-2026 Jonker IT.

Reach Out open edition is free software: you can redistribute it and/or
modify it under the terms of the **GNU Affero General Public License,
version 3** ([LICENSE](LICENSE), SPDX: `AGPL-3.0-only`). It comes with
no warranty. A commercial licence without the AGPL terms is available from
Jonker IT. Contributions are welcome, see [CONTRIBUTING.md](CONTRIBUTING.md).
Third-party parts: [THIRD-PARTY.md](THIRD-PARTY.md).

"Reach Out" and its logo are the name and mark of Jonker IT; a changed build
you publish must use another name.
