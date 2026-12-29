# Background from the OpenAir chat

What was said, measured and assumed about torrents and this app between 11 and 28 Dec 2026.
Measurements are from one filtered Wi-Fi network unless a line says otherwise.

## Why this app exists

Some networks filter and throttle. OpenAir gets past that in two ways:

- **Unblock** disguises the first packet of HTTPS connections. It keeps normal ping. It does
  nothing for torrents, because peer traffic is not HTTPS.
- **WARP** is a Cloudflare tunnel (WireGuard or MASQUE through xray). It carries everything,
  with more ping.

On the network that was measured, torrents only work through WARP. A torrent client that knows about OpenAir can use
WARP by itself and leave the rest of the device on Unblock.

## What was measured about torrents on that network

- Trackers answer and the usual torrent ports are open. A server that answers on every port
  connected on 6881, 51413 and others in about 0.3 s each.
- Direct peer connections still fail. With PicoTorrent taken off WARP and encryption required,
  5 peers connected and 125 never answered. Upload fell from about 800 kbps to about 40 kbps.
  So the filter drops peer connections themselves, and requiring encryption does not help.
- Through WARP, peers take a while to connect even on popular torrents. Once connected, the
  user found it fast and stable.
- WARP measured 55 Mbit/s up and 72 Mbit/s down on the PC, while PicoTorrent used under 2% of
  that when only seeding. Seeding speed there was set by demand, not by WARP.
- Nobody can connect in. The network shares one address among many devices, and WARP blocks
  packets it did not expect. A port-forwarding VPN or an outside server would be needed for
  incoming connections.
- Both that network and WARP give each destination a different outside port (strict NAT,
  measured 28 Dec). UDP hole punching between two such peers will not work.
- Most torrent clients ignore the system proxy. On Windows, PicoTorrent only went through WARP
  once WARP covered the whole device.
- Requiring encryption through WARP only loses peers, because the filter cannot see inside
  the tunnel anyway.

## What OpenAir offers this app

- When WARP is running, OpenAir has a SOCKS5 proxy on `127.0.0.1:1090` (the default; the port
  is a setting, see `engine/lib/src/settings.dart` in OpenAir). It carries UDP as well as TCP.
  That is true in WARP mode and in "Unblock with WARP backup" mode on desktop.
- OpenAir's per-app rules (Advanced, Rules, Apps) can send one program through WARP, Unblock
  or neither. WARP also has an excluded apps list.
- OpenAir's engine has an HTTP API on `127.0.0.1:47853`. It needs a token that only the engine
  and the OpenAir app can read, so this app should not count on it. Checking whether port 1090
  answers is enough to tell that WARP is up.
- On Android, OpenAir is a VPN app. How another app would reach its WARP there was not
  worked out.

## The plan as proposed on 15 Dec

The helper in Go was recommended because `anacrolix/torrent` already has DHT, magnet links,
encryption, uTP and reading a file in order while it downloads (for streaming), and Go builds
for all four platforms without the work that libtorrent with Boost and OpenSSL needs on
Android. Writing BitTorrent in pure Dart was ruled out as months of work.

Features as described to the user:

- **ADM-style downloads:** split a normal download over many connections, pause and resume,
  a queue, retry on failure, catch links shared from the browser or copied to the clipboard.
- **Stream while downloading:** play a video from a torrent before it finishes.
- **Schedule and limits:** speed limits, other limits at set hours, night-only downloads,
  stop on mobile data, battery rules on Android.
- **RSS auto-download:** watch feeds and add torrents that match rules.

## Not checked yet

- Whether `anacrolix/torrent` can send its UDP (DHT, uTP, UDP trackers) through a SOCKS5
  proxy. If it can't, on such a network only TCP peers and HTTP trackers would work through port 1090,
  unless the device is fully on WARP. Check this before building on it.
- Running a Go helper on Android (OpenAir ships its helpers there as `lib*.so` files in the
  APK) and keeping downloads alive in the background.
- A real torrent through port 1090 from any client. It was suggested but never tried.
- Legal note given to the user earlier: none of this hides traffic volume from the network,
  and copyright notices go to the network's owner. Test with legal torrents such as Ubuntu's.
