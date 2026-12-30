# OpenFetch

A torrent client and download manager in one app, by Saurabh Kumar Yadav, the author of OpenAir.
This folder was set up on 28 Dec 2026 from an OpenAir chat, and building started the same day. `docs/BACKGROUND.md` has everything that was said and measured before.

## The idea

The user asked on 15 Dec 2026 for "a full fledged torrenting app that takes different features
from all and makes it good", and that the same app should work "like ADM on Android does"
(Advanced Download Manager: normal downloads split over many connections, pause and resume,
links caught from the browser).

## Decided (15 Dec 2026, engine changed 28 Dec)

| Question | Answer |
|---|---|
| Own app or part of OpenAir | A separate app. It uses OpenAir's WARP when OpenAir is running and works without it. |
| What does the downloading | Our own engine in Dart, from scratch, no torrent library (28 Dec: the user knows Dart, not Go, and wants the app to stand on its own). It lives in `engine/` and runs inside the app, not as a helper program. BitTorrent is written from the public BEP specs. |
| Combining networks | Automatic with a switch (28 Dec): use every network that has internet, mobile data only once allowed. While a VPN is on, stay inside it. |
| Torrent goal | Better at getting data from peers than other clients, proven by measuring against another engine in the same swarm. No faked reports to trackers or peers. |
| Platforms for the first version | All four at once: Android, Windows, macOS, Linux. |
| Features for the first version | ADM-style downloads, stream while downloading, schedule and limits, RSS auto-download. |
| UI | Flutter, like OpenAir (implied by the plan, never questioned). |
| License | GPL-3.0-or-later with the same extra terms as OpenAir (29 Dec 2026): `LICENSE`, `NOTICE`, `AGENTS.md`. Every source file starts with the notice. |
| Name | OpenFetch, chosen 28 Dec 2026. Package ID `app.openfetch.openfetch`, like OpenAir's `app.openair.openair`. Not checked against existing apps of that name. |

## Not decided: ask the user first

- **Which features to borrow from which clients.** The user named none besides ADM. They use
  PicoTorrent on Windows.

## How the user works

- Do not commit. Stop at `git add`. The user commits, pushes and tags. Put the commit message
  in a file for `git commit -F`.
- Few comments in code. Write it the way a person would.
- Plain writing in replies and UI text: no em dashes, sentence case, no filler.
- Every feature works the same on every platform. A fix goes to all of them.
- Test the ways it can fail before calling it done, and say exactly what was and was not tested.
  The user is tired of bugs found after release.
- Ask before installing anything. Never print keys, passwords or tokens.
- Stop only programs you started.
- On a network that filters, look for a direct way first and use WARP last.

## Machines

- This Mac: Flutter 3.50.3 at `/Users/chiku/flutter`. Go 1.27.5 from Homebrew, only for `go_partner/`.
- `go_partner/` is one small Go program on `anacrolix/torrent`: the other client in tests of the Dart
  engine. It is not part of the app. The first engine in Go that used to be there was removed on 29 Dec;
  a copy and the research reports are in `/Users/chiku/Projects/OpenFetch-left-out`, outside the repo.
- OpenAir's source is at `/Users/chiku/Projects/OpenAir`. Its release workflow shows how a Go
  helper (usque) is built in CI for all four platforms and bundled: `tools/fetch_helpers.sh`,
  `tools/fetch_helpers.ps1`, `.github/workflows/release.yml`. That first CI run had not happened
  yet on 28 Dec.
- Code copied from OpenAir keeps its notice and follows OpenAir's `AGENTS.md`.
- Windows PCs used for OpenAir tests belong to friends. Ask the user before using one.

## Layout (29 Dec 2026)

- `engine/`: everything that downloads, in Dart. `lib/src/net` (networks, sockets bound to one network, SOCKS, HTTP, uTP),
  `lib/src/torrent`, `lib/src/download` (normal downloads), `lib/src/media` (video: our own HLS and page finder, yt-dlp as a
  helper program when it is on the machine), `lib/src/core` (queue, settings, schedule, feeds, play server,
  `host.dart` is what the app talks to). Tests: `cd engine && dart test --exclude-tags bench`. They need
  `go_partner/.bin/partner` (`cd go_partner && GOWORK=off go build -o .bin/partner ./cmd/partner`).
- The folder itself is the Flutter app, laid out like OpenAir (moved up from `app/` on 29 Dec): `lib/`, the four platform folders, `pubspec.yaml`. It uses only packages OpenAir already uses. `flutter test integration_test/app_test.dart -d macos`
  (or `-d <android device>`) drives the real app with the real engine.
- `integration_test/shots_test.dart` takes pictures of every screen (`--dart-define=SHOTS=/some/folder`). Look at them
  after any UI change, wide and narrow, light and dark. With `-d macos` it needs its window in view: it stands still
  while another app covers it. `flutter test test/shots_test.dart --dart-define=HEADLESS=true --dart-define=SHOTS=...`
  draws the same pictures without a window, in Roboto, with button labels as blocks. Use that while the user is at the Mac.
- A test that passes its own state folder to `App.start` sends no system notifications (`App.told` has them instead).
- `tools/icons.sh` redraws the icons of all platforms from `lib/ui/mark.dart`.
- Helper programs live in `<state folder>/tools`: yt-dlp as one file, ffmpeg in `ffmpeg-build/` (Windows and Linux only,
  `Core.getTool`). `engine/lib/src/net/windows.dart` is the Windows policy that keeps Wi-Fi next to a cable.
- Every datagram goes out through `engine/lib/src/net/outbox.dart`. A socket on Windows sends one at a time, and
  Dart's `send` answers 0 for the next one, which used to lose it. Never call `send` on a datagram socket twice in a row.
- `close()` on a socket does not wait: the port is taken a moment longer. A test must not open a port to see that it is
  free and then close it.
- `docs/FEATURES.md` is the feature plan with what is there, what is partly there and what was never tried for real.
- `engine/lib/src/core/journal.dart` keeps `journal.log` in the state folder (about 2 MB): starts, states, each entry's log
  lines, network changes, sleep, stalls. Settings, About, "Save a report" hands it out. Ask for that file first when a
  user reports something. `measure.dart` is the speed test of the Networks page (after OpenAir's).
- Android side: `Bridge.kt` owns the Flutter engine for the whole process, so downloads go on when the window is gone.
- Tests that wait (some take 30 s on purpose) fail when this Mac goes to sleep on battery. Run them under `caffeinate -i`.
  The tests that drive the app stand still when the display sleeps (after 5 minutes here): run those under `caffeinate -d -i`.
- `.github/workflows/release.yml` (after OpenAir's): engine tests on three systems, the four packaged builds, a signed
  `latest.json`, and a GitHub release when a `v*` tag is pushed. Nothing is released while an engine test fails.
  Secrets it wants: `OPENFETCH_UPDATE_KEY` (signs the update list; public half in `engine/lib/src/core/update.dart`),
  `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`.
  The keys themselves are in `/Users/chiku/openfetch-keys`, outside the repo. Losing them means no more updates
  to copies that are already installed.
- Updates: `engine/lib/src/core/update.dart` fetches and checks, `lib/core/updates.dart` puts the package in place
  per platform, `tools/openfetch.iss`, `tools/make_dmg.sh`, `tools/make_appimage.sh`, `linux/packaging/` make the packages.
  A build without `--dart-define=OPENFETCH_VERSION=x.y.z` never updates itself. `OPENFETCH_UPDATES=<url>` points a
  test build at another place; the list there still has to carry the real signature.

Tested on this Mac and on the Android emulator. On Windows and Linux only the engine's tests have run, on GitHub
(29 Dec); the app itself, its installers and its updates were never started there. Nothing has run against a real
torrent swarm, through a real WARP, or over two real networks at once.
