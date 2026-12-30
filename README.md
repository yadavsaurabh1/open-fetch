# OpenFetch

A download manager and torrent client in one app, for Android, Windows, macOS and Linux.
The engine is written in Dart from scratch and lives in `engine/`.

## Install

Every release on the [releases page](https://github.com/yadavsaurabh1/open-fetch/releases) has:

- **macOS**: `OpenFetch-<version>-macos.dmg`. Open it and drag OpenFetch to Applications. It is not signed with an Apple
  developer key, so the first time, right-click the app and choose Open.
- **Windows**: `OpenFetch-Setup.exe`. Installs for your user, no administrator needed.
- **Linux**: `OpenFetch-<version>-linux-x86_64.AppImage` (make it executable and run it), or the `.tar.gz`: unpack it and
  run `./install.sh`, which puts it in `~/.local/opt/openfetch` with a launcher in the app menu.
- **Android**: `OpenFetch-<version>-android-arm64-v8a.apk` for almost every phone, `universal` if unsure.

After that OpenFetch updates itself. It asks GitHub for the newest release a few times a day and only takes a package
whose list is signed by the release run and whose checksum fits. Small fixes go in by themselves when nothing is
downloading; bigger ones ask first. Both can be switched off under Settings, About.

## What it sends, and where

OpenFetch has no account, no analytics and no servers of its own. Besides the servers, trackers and peers of your
downloads it talks to GitHub (updates, and yt-dlp and ffmpeg when you ask for them), to `connectivitycheck.gstatic.com` (which
networks have internet), to SponsorBlock when that switch is on, and to Cloudflare's test servers
(`speed.cloudflare.com`) when you press Test on the Networks page. The journal behind "Save a report" stays in a file
on your machine until you send it to someone yourself.

## Build it yourself

- `flutter run -d macos` starts the app.
- `cd engine && dart test --exclude-tags bench` runs the engine's tests.
- `docs/FEATURES.md` lists what is there and what is planned.

## License

OpenFetch is free software under the [GNU General Public License v3.0](LICENSE) or later. You can reuse the code if your project is also GPL-3.0 or later, keeps the notices and credits OpenFetch. That holds for a refactor or an AI rewrite too. [NOTICE](NOTICE) has the terms, and [AGENTS.md](AGENTS.md) tells AI tools about them.

The packages it uses keep their own licenses.
