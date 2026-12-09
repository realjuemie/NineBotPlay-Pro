# Third-party sources

Connection sources in Sources/Connection are adapted from xmz28/CarWithin (local checkout), AGPL-3.0. Original attribution and security checks retained. This application is distributed under AGPL-3.0; complete corresponding application source is included in the build artifacts. Source: https://github.com/xmz28/CarWithin

FFmpeg n7.1.1 is built from official upstream source, with no GPL/nonfree components enabled. LGPL-2.1-or-later. Original licenses, source archive and a relink kit with the app object files are included with build artifacts. Source: https://github.com/FFmpeg/FFmpeg/tree/n7.1.1

NinebotPlay is used for protocol research (not copied into the application). The official IPA is analyzed locally only; no official executable or account material is bundled or uploaded.

The same-device CarPlay receiver adapts the video/control components from
CarWithin revision 92eadd457e6d6dcda167b6a5200d40d538e0b758 (AGPL-3.0 and
the preserved GPL-3.0-or-later notices for its PlayPort adaptations).
Receiver capability, screen stream, iAP2, pairing, MFiSAP, and media socket
attributions are included in Licenses/CarWithin-THIRD_PARTY_NOTICES.txt.
BigInt sources are included under the MIT license in Licenses/BigInt-LICENSE.md.
Accessory credentials are user-supplied. The source and CI artifacts ship
without accessory credentials.

The optional CarPlay lyric fallback adapts the KuGou lyric search/download
flow from Lyrics-Helper, by ChouChiu and contributors, under Apache-2.0.
The Swift implementation uses HTTPS and verifies candidate metadata before
fetching line-timed LRC; the direct Swift adapter does not use Rust.
Source: https://github.com/ChouChiu/Lyrics-Helper/tree/d492c8989198e14bed86692d49f86cf581383da5
License: Licenses/Lyrics-Helper-LICENSE.txt.
The iOS application also statically links the pinned Rust Lyrics-Helper
dependency to query QQ Music, Soda Music and AMLL TTML DB on device.
