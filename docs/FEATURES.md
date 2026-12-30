# OpenFetch feature list

Written 29 Dec 2026 from four research reports (torrent clients, desktop download
managers, Android downloaders, video downloaders: about 700 features across 45 apps, with what users
praise and complain about). This file is the plan that came out of them.

Marks: **have** works today · **part** partly there · **next** being built now, in this order ·
**later** worth having, after the rest · **no** left out on purpose, with the reason.

The rule for where things go: everyday actions are on the main screen, per-entry things are in the
entry's menu and detail panel, and everything else is in Settings under one of a few sections. Nothing
gets its own window unless it is a task of its own (adding, creating a torrent).

## 1. Adding (the Add window, share sheet, clipboard, browser)

| Feature | Seen in | Status |
|---|---|---|
| Paste a link, magnet or torrent file and see name, size, resumable before it starts | IDM, ADM, qBittorrent | have |
| Link looked at as you type, no button | Gopeed, ABDM | have |
| Says what kind of link it is (file, magnet, torrent, video page, stream) | 1DM, Gopeed | part (file, magnet, torrent, video page, stream; the label still says only Web link until the page was looked at) |
| Several links at once, each checked, pick which to take | IDM, ABDM, JDownloader | have |
| Numbered patterns like `file[01-20].zip` | IDM, aria2, 1DM | have |
| Import links from a text file | aria2, ADM | have |
| Picks up a copied link when the Add window opens | ADM, 1DM | have |
| Watch the clipboard all the time, with a filter by file type | IDM, ADM | have (off by default; desktop looks every 1.5 s, Android when the app comes back) |
| Cmd/Ctrl+V anywhere in the list adds what is copied | | have |
| Drag a link or torrent file onto the window | IDM, Tixati | later (needs a package we do not use yet) |
| Android: shows up under Share and "Open with", takes magnets and torrent files | ADM, 1DM, Flud | have for Share and magnets (tried on the emulator: a shared title with a link opens the add screen with the link) |
| Start without the Add window ("quick add") | Seal, 1DM, qBittorrent | have (setting under Behaviour) |
| Add without starting | all | have |
| Already in the list: say so, offer to download again | IDM, ABDM | have |
| Other links to the same file (mirrors), used together | aria2, FDM | have |
| Checksum to compare with at the end | aria2, ABDM | have |
| Own headers, cookies, login, referer for one download | aria2, Gopeed, 1DM | have |
| Browser extension that hands downloads over | IDM, FDM, all | later (a project of its own: Chrome and Firefox) |
| All links on a web page, filtered by kind | IDM, 1DM, JDownloader | later |
| Watch a folder for torrent files | qBittorrent, Flud | have |
| Create a torrent from a file or folder | qBittorrent, all | have (menu, "Make a torrent") |

## 2. The list (main screen)

| Feature | Seen in | Status |
|---|---|---|
| Start all, Pause all as visible buttons | all | have |
| Sidebar: by state and by kind, with counts | IDM, qBittorrent | have |
| Search | all | have |
| Sort by date, name, size, progress, speed, state | all | have |
| Select several, then start, pause, remove | all | have |
| Right-click menu on an entry | all | have |
| Remove finished | ADM, FDM | have |
| Move to top or bottom of the queue | qBittorrent, IDM | have |
| Open file, show in folder, copy link | all | have |
| Speed graph of the last two minutes | qBittorrent, ADM | have |
| Colour by kind of file and by state | Tixati, uTorrent | have |
| Says why something is not moving, in words | missing in most: top complaint | have |
| Tags, several per entry, own filters | qBittorrent, Folx | later |
| Categories with their own folder | qBittorrent, IDM | part (a folder for each kind of file) |
| Filter torrents by tracker | qBittorrent | later |
| Undo after removing | Tixati | have (7 seconds) |
| Total progress and free disk space at the bottom | 1DM, qBittorrent | have |
| Compact rows | Transmission | have (setting under Look) |
| Statistics: totals for today and all time | qBittorrent | later |

## 3. One download (detail panel)

| Feature | Seen in | Status |
|---|---|---|
| Every connection with its range, speed, timings, certificate | IDM (praised) | have |
| Map of what is here | IDM | have |
| Log for this entry | Tixati | have |
| Carry on from a new link when the old one ran out | IDM, XDM, 1DM (praised) | have |
| Start over | all | have |
| Speed limit for this entry | all | have |
| Change the number of connections while it runs | IDM, NeatDM | have |
| Rename, move to another folder | IDM, qBittorrent | have (files and videos: both; torrents: move only) |
| Server says it changed: compare samples, never glue two files together | | have |
| Full disk or missing folder pauses and keeps progress | XDM | part (reported as a fault; not tried on a full disk) |

## 4. Torrents

| Feature | Seen in | Status |
|---|---|---|
| Magnets, torrent files, choose files, priorities | all | have |
| Peers, trackers, pieces shown | all | have |
| Add trackers and peers by hand | qBittorrent | have |
| Sequential download: a switch in the entry's buttons, in its menu, in the Files tab and when adding; also switched on later, and with files put first. Play while it downloads | qBittorrent, LibreTorrent | have (order tested against our own client as the seed; never in a real swarm) |
| DHT, peer exchange, uTP, encryption | all | have |
| Seeding limits by ratio and time | all | have |
| Web seeds | qBittorrent | have |
| Check files again | all | have |
| Stay inside the VPN, said clearly | qBittorrent (most praised) | have |
| Port forwarding by itself (UPnP, NAT-PMP) | all | have (tested against a pretend router only, never a real one) |
| Test whether the port can be reached | Transmission, uTorrent | later |
| Peers on the same local network (LSD) | all | have (tested between two of our own on one machine, never with another client) |
| A list of trackers added to every new torrent | qBittorrent, Motrix | have |
| Block lists of addresses | qBittorrent, Transmission | later |
| What happens at the seeding limit: stop or remove | qBittorrent | have |
| Rename files inside a torrent | qBittorrent | later |
| Super seeding, embedded tracker, I2P, search plugins | qBittorrent, BiglyBT | no (few people use them; search plugins point at sites we should not ship) |

## 5. Speed and schedule (Settings → Speed)

| Feature | Seen in | Status |
|---|---|---|
| Limits down and up | all | have |
| Weekly schedule: pause or limit by hour and day | uTorrent, qBittorrent | have |
| One click to a second, slower set of limits | Transmission "turtle", FDM "snail" (loved) | have (button in the sidebar) |
| When everything is finished: nothing, quit, sleep, shut down | IDM, qBittorrent | have (the sleep and shut down commands were never let run) |
| Keep the computer awake while downloading | qBittorrent, ABDM | have (desktop; a phone is always kept working while something runs) |
| Data allowance for a day or month | IDM, 1DM | later |

## 6. Networks (Networks page, Settings → Networks)

| Feature | Seen in | Status |
|---|---|---|
| One download over several networks at once | Turbo Download Manager, aria2 | have (never tried on two real networks) |
| Mobile data only when allowed; Wi-Fi only | all Android | have |
| Why each network is or is not used | none | have |
| Use a network anyway when the internet check fails on it | none | have (29 Dec; tested with stand-in networks) |
| Windows: keep Wi-Fi when a cable is plugged in (a switch on the Networks page that sets the Windows policy, with the question for administrator rights) | none | written, never run on Windows (29 Dec; tested with a stand-in for the registry. Holds from the next restart of Windows, and cannot change laptops that switch Wi-Fi off themselves) |
| Speed test: each network alone, then all together, with what each one gave | OpenAir (one way at a time), Speedify | have (29 Dec; against Cloudflare's test servers. Tested with stand-in networks of known speed; never run on two real networks) |
| OpenAir WARP: never, when direct fails, always, only | | have |
| Proxy (SOCKS5, HTTP) with login | IDM, aria2, qBittorrent | have (password is kept as plain text in the settings file) |
| Only when charging, pause below a battery level | Flud, LibreTorrent | later |

## 7. Notifications and the system

| Feature | Seen in | Status |
|---|---|---|
| Android: notification with progress while downloading | all | part (text only, never tried on a phone) |
| Pause, resume, stop from the notification | 1DM, LibreTorrent | part (Pause all in the notification; written, not yet seen on a phone) |
| Notification when a download finishes or fails | all | have on desktop through the system's own tools, written for Android; no banner was looked at on any system |
| Tray icon with a menu; close to tray | qBittorrent, IDM | have (written; never clicked on any system) |
| Start with the system | all | have (written; never tried across a real restart) |
| Sound when done | IDM | later |
| Keeps running after the app is swiped away (Android) | all | have (written; not yet tried on a phone) |
| A second start hands its link to the running app | all desktop | have (written; never tried with two real starts) |
| Installers: DMG, Windows setup, AppImage and tar with an install script, APKs per processor | all | have (written 29 Dec after OpenAir's; only the DMG was made and opened on a real machine) |
| Updates itself from the GitHub release, signed list, checked package | OpenAir, qBittorrent asks only | have (tried for real on macOS and on the Android emulator: fetch, refuse a changed package, replace, start again. On Android the user allows installs from OpenFetch once, and Play Protect asks about a copy it has not seen. Windows and Linux written, never run) |
| Small fixes install by themselves, bigger ones ask; can be switched off | OpenAir | have (same) |
| A journal of what happened (starts, states, errors, networks, sleep, stalls) and "Save a report" under Settings, About | qBittorrent's log, OpenAir's report | have (29 Dec; the file never leaves the machine by itself) |

## 8. Look (Settings → General)

| Feature | Seen in | Status |
|---|---|---|
| Light, dark, follow the system | all | have |
| Accent colour | Gopeed, ABDM | have |
| Wide layout with sidebar, phone layout with tabs | Gopeed | have |
| Black theme for OLED screens | LibreTorrent, Flud | have |
| Bits or bytes, compact rows | Transmission, 1DM | have |
| Search in settings | 1DM | later |
| Other languages | all | later |
| Back up and restore settings and the list | 1DM, Tixati | have |

## 9. Video sites and streams (decided 29 Dec: both our own code and yt-dlp)

| Feature | Seen in | Status |
|---|---|---|
| Stream links (HLS `.m3u8`): fetch every piece over many connections and join them | Gopeed, XDM, 1DM | have (our own, in Dart: AES-128 pieces, separate sound, resume by piece; joined to MP4 when ffmpeg is there, else kept as `.ts`) |
| DASH `.mpd` | XDM | have (our own; protected and live streams are refused) |
| Find the video in an ordinary web page | IDM, ADM | have (our own: video tags, stream and file links in the page and its scripts) |
| YouTube and the other 1800 sites | Seal, YTDLnis | have on desktop (through yt-dlp when it is there; OpenFetch fetches it into its own folder on request and checks its checksum) |
| ffmpeg fetched on request, for the qualities that come as picture and sound apart | Seal, YTDLnis (bundled) | have on Windows and Linux (29 Dec; from the FFmpeg-Builds of yt-dlp's makers, checksum compared, unpacked with our own zip reader or the system's tar, started once to see that it runs. Both real packages were fetched and unpacked on a Mac; never run on Windows or Linux). A Mac is pointed to Homebrew |
| Choose quality, audio only | all | have |
| Subtitles, thumbnail, title | Seal, YTDLnis | part (subtitles through yt-dlp, never run against a real site) |
| Playlists: pick the items | Seal, 4K | part (written, one quality for all; not yet tried on a real playlist) |
| Cut a time range, SponsorBlock | YTDLnis | part (SponsorBlock through yt-dlp, never run against a real site) |
| Android | Seal, YTDLnis | later: needs Python inside the app (GPL-3.0 library, 40 to 60 MB more). To decide together with the license. |
| Anything with DRM | none | no |

## 10. Deliberately left out

- Ads, accounts, telemetry, paid tiers. The loudest complaints about ADM, 1DM, uTorrent and Folx.
- A built-in web browser. ADM and 1DM have one; it is a second app to keep safe and up to date.
- Faked speed claims ("500% faster") and faked reports to trackers.
- File hosters with waiting times and captchas (JDownloader's field).

## What people complain about most elsewhere, and what we do about it

1. "Stalled" with no reason given → every waiting or failed entry says why in words.
2. Settings overload → seven sections, each change saved at once, refusals said next to the field.
3. Expired links that force a restart from zero → carry on from a new link.
4. Killed in the background on Android → still to do, see section 7.
5. VPN leaks → stays inside the VPN unless told otherwise, and says so on the Networks page.
6. Different behaviour on each platform → one code base, one engine, same screens.
