//    OpenFetch
//    Copyright (C) 2026 Saurabh Kumar Yadav
//
//    This program is free software: you can redistribute it and/or modify
//    it under the terms of the GNU General Public License as published by
//    the Free Software Foundation, either version 3 of the License, or
//    (at your option) any later version.
//
//    This program is distributed in the hope that it will be useful,
//    but WITHOUT ANY WARRANTY; without even the implied warranty of
//    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
//    GNU General Public License for more details.
//
//    You should have received a copy of the GNU General Public License
//    along with this program.  If not, see <https://www.gnu.org/licenses/>.

import 'dart:io';

import '../torrent/address.dart';

/// When OpenAir's WARP is used.
class Warp {
  static const never = 'never', fallback = 'fallback', always = 'always', only = 'only';
  static const all = {never, fallback, always, only};
}

/// A stretch of the week with its own speed, or with everything paused.
class Schedule {
  bool on, pause;

  /// From Sunday.
  List<bool> days;

  /// Minutes after midnight. [to] may be earlier than [from]: then it runs past midnight.
  int from, to, down, up;
  Schedule({
    this.on = true,
    List<bool>? days,
    this.from = 0,
    this.to = 0,
    this.pause = false,
    this.down = 0,
    this.up = 0,
  }) : days = days ?? List.filled(7, true);

  factory Schedule.fromJson(Map<String, dynamic> m) => Schedule(
    on: m['on'] != false,
    days: [for (var i = 0; i < 7; i++) (m['days'] as List?)?.elementAtOrNull(i) == true],
    from: m['from'] as int? ?? 0,
    to: m['to'] as int? ?? 0,
    pause: m['pause'] == true,
    down: m['down'] as int? ?? 0,
    up: m['up'] as int? ?? 0,
  );
  Map<String, Object?> toJson() => {
    'on': on,
    'days': days,
    'from': from,
    'to': to,
    'pause': pause,
    'down': down,
    'up': up,
  };

  bool covers(DateTime t) {
    if (!on) return false;
    final at = t.hour * 60 + t.minute, day = t.weekday % 7;
    if (from < to) return days[day] && at >= from && at < to;
    return days[day] && at >= from || days[(day + 6) % 7] && at < to;
  }
}

class Limits {
  final bool paused, slow;
  final int down, up, rule;
  const Limits(this.down, this.up, {this.paused = false, this.rule = -1, this.slow = false});
}

class Settings {
  String dir;

  /// Folders by kind of file: video, music and so on. Empty means [dir].
  Map<String, String> folders = {};
  int active = 3, conns = 8, minPart = 512 << 10, down = 0, up = 0;
  List<Schedule> rules = [];
  bool partEnding = true, keepTime = true;
  String userAgent = 'OpenFetch/0.1';
  int stallSeconds = 20, giveUpMinutes = 5;

  /// Use every network that has internet for one download.
  bool combine = true;
  List<String> offNetworks = [];

  /// Networks to use even when the check finds no internet on them: the check can be wrong where a
  /// network blocks the address it asks.
  List<String> trustedNetworks = [];
  bool metered = false, aroundVpn = false;
  String warpAddress = '127.0.0.1:1090', warpDownloads = Warp.fallback, warpTorrents = Warp.always;

  /// Stop seeding at this ratio or after this many minutes. 0 means never.
  double ratio = 0;
  int seedMinutes = 0;
  int port = 0, maxPeers = 80;
  String encryption = 'prefer';
  bool dht = true, utp = true, exchange = true;

  /// Ask the router to let peers in, and look for peers on the local network.
  bool forward = true, local = true;

  /// Added to every new torrent that is not private.
  List<String> trackers = [];

  /// At the seeding limit: 'stop', or 'remove' to take it off the list as well. The files stay.
  String seedEnd = 'stop';

  /// Torrent files dropped here are added by themselves.
  String watchDir = '';

  /// The slower set of limits, for when the line is needed for something else.
  bool slow = false;
  int slowDown = 100000, slowUp = 20000;

  /// 'none', 'socks5' or 'http'. The password is kept in the settings file as it is.
  String proxyKind = 'none', proxyHost = '', proxyUser = '', proxyPassword = '';
  int proxyPort = 1080;
  bool proxyDownloads = true, proxyTorrents = true;

  /// Keep the machine from sleeping while something runs.
  bool awake = false;

  Settings(this.dir);

  factory Settings.fromJson(Map<String, dynamic> m, String dir) {
    final d = Settings(dir);
    return Settings(m['dir'] as String? ?? dir)
      ..folders = {for (final e in (m['folders'] as Map? ?? const {}).entries) '${e.key}': '${e.value}'}
      ..active = m['active'] as int? ?? d.active
      ..conns = m['conns'] as int? ?? d.conns
      ..minPart = m['minPart'] as int? ?? d.minPart
      ..down = m['down'] as int? ?? 0
      ..up = m['up'] as int? ?? 0
      ..rules = [for (final r in (m['rules'] as List? ?? const [])) Schedule.fromJson((r as Map).cast())]
      ..partEnding = m['partEnding'] != false
      ..keepTime = m['keepTime'] != false
      ..userAgent = m['userAgent'] as String? ?? d.userAgent
      ..stallSeconds = m['stallSeconds'] as int? ?? d.stallSeconds
      ..giveUpMinutes = m['giveUpMinutes'] as int? ?? d.giveUpMinutes
      ..combine = m['combine'] != false
      ..offNetworks = [...(m['offNetworks'] as List? ?? const []).map((e) => '$e')]
      ..trustedNetworks = [...(m['trustedNetworks'] as List? ?? const []).map((e) => '$e')]
      ..metered = m['metered'] == true
      ..aroundVpn = m['aroundVpn'] == true
      ..warpAddress = m['warpAddress'] as String? ?? d.warpAddress
      ..warpDownloads = m['warpDownloads'] as String? ?? d.warpDownloads
      ..warpTorrents = m['warpTorrents'] as String? ?? d.warpTorrents
      ..ratio = (m['ratio'] as num? ?? 0).toDouble()
      ..seedMinutes = m['seedMinutes'] as int? ?? 0
      ..port = m['port'] as int? ?? 0
      ..maxPeers = m['maxPeers'] as int? ?? d.maxPeers
      ..encryption = m['encryption'] as String? ?? d.encryption
      ..dht = m['dht'] != false
      ..utp = m['utp'] != false
      ..exchange = m['exchange'] != false
      ..forward = m['forward'] != false
      ..local = m['local'] != false
      ..trackers = [...(m['trackers'] as List? ?? const []).map((e) => '$e'.trim()).where((e) => e.isNotEmpty)]
      ..seedEnd = m['seedEnd'] as String? ?? d.seedEnd
      ..watchDir = m['watchDir'] as String? ?? ''
      ..slow = m['slow'] == true
      ..slowDown = m['slowDown'] as int? ?? d.slowDown
      ..slowUp = m['slowUp'] as int? ?? d.slowUp
      ..proxyKind = m['proxyKind'] as String? ?? d.proxyKind
      ..proxyHost = (m['proxyHost'] as String? ?? '').trim()
      ..proxyPort = m['proxyPort'] as int? ?? d.proxyPort
      ..proxyUser = m['proxyUser'] as String? ?? ''
      ..proxyPassword = m['proxyPassword'] as String? ?? ''
      ..proxyDownloads = m['proxyDownloads'] != false
      ..proxyTorrents = m['proxyTorrents'] != false
      ..awake = m['awake'] == true;
  }

  Map<String, Object?> toJson() => {
    'dir': dir,
    'folders': folders,
    'active': active,
    'conns': conns,
    'minPart': minPart,
    'down': down,
    'up': up,
    'rules': [for (final r in rules) r.toJson()],
    'partEnding': partEnding,
    'keepTime': keepTime,
    'userAgent': userAgent,
    'stallSeconds': stallSeconds,
    'giveUpMinutes': giveUpMinutes,
    'combine': combine,
    'offNetworks': offNetworks,
    'trustedNetworks': trustedNetworks,
    'metered': metered,
    'aroundVpn': aroundVpn,
    'warpAddress': warpAddress,
    'warpDownloads': warpDownloads,
    'warpTorrents': warpTorrents,
    'ratio': ratio,
    'seedMinutes': seedMinutes,
    'port': port,
    'maxPeers': maxPeers,
    'encryption': encryption,
    'dht': dht,
    'utp': utp,
    'exchange': exchange,
    'forward': forward,
    'local': local,
    'trackers': trackers,
    'seedEnd': seedEnd,
    'watchDir': watchDir,
    'slow': slow,
    'slowDown': slowDown,
    'slowUp': slowUp,
    'proxyKind': proxyKind,
    'proxyHost': proxyHost,
    'proxyPort': proxyPort,
    'proxyUser': proxyUser,
    'proxyPassword': proxyPassword,
    'proxyDownloads': proxyDownloads,
    'proxyTorrents': proxyTorrents,
    'awake': awake,
  };

  bool get proxyOn => proxyKind != 'none' && proxyHost.isNotEmpty;

  PeerAddress? get warp => PeerAddress.parse(warpAddress);

  /// What is wrong with these settings, in words for the user. Null when nothing is.
  String? check() {
    String? between(String name, int v, int low, int high) =>
        v < low || v > high ? '$name has to be between $low and $high' : null;
    if (!File(dir).isAbsolute) return 'Choose a download folder';
    for (final e in folders.entries) {
      if (e.value.isNotEmpty && !File(e.value).isAbsolute) return 'The folder for ${e.key} needs a full path';
    }
    for (final r in rules) {
      if (r.from < 0 || r.from >= 1440 || r.to < 0 || r.to >= 1440 || r.down < 0 || r.up < 0 || r.days.length != 7) {
        return 'A schedule entry has a time or speed that makes no sense';
      }
    }
    if (down < 0 || up < 0 || ratio < 0 || seedMinutes < 0) return 'Limits cannot be negative';
    if (warp == null) return 'The WARP address has to look like 127.0.0.1:1090';
    if (!Warp.all.contains(warpDownloads) || !Warp.all.contains(warpTorrents)) return 'Unknown WARP setting';
    if (warpTorrents == Warp.fallback) return 'Torrents can use WARP always, only or never';
    if (!const {'prefer', 'require', 'off'}.contains(encryption)) return 'Unknown encryption setting';
    if (!const {'stop', 'remove'}.contains(seedEnd)) return 'Unknown choice for the end of seeding';
    if (!const {'none', 'socks5', 'http'}.contains(proxyKind)) return 'Unknown kind of proxy';
    if (proxyKind != 'none' && proxyHost.isEmpty) return 'The proxy needs an address';
    if (proxyHost.contains(RegExp(r'[\s/]'))) return 'The proxy address is a name or a number, without http://';
    if (proxyUser.length > 255 || proxyPassword.length > 255) return 'The proxy login is too long';
    if (slowDown < 0 || slowUp < 0) return 'Limits cannot be negative';
    if (watchDir.isNotEmpty && !File(watchDir).isAbsolute) return 'The watched folder needs a full path';
    for (final t in trackers) {
      final u = Uri.tryParse(t);
      if (u == null || !const {'http', 'https', 'udp'}.contains(u.scheme) || u.host.isEmpty) {
        return 'This is not a tracker address: $t';
      }
    }
    return between('Downloads at a time', active, 1, 50) ??
        between('Connections', conns, 1, 64) ??
        between('The smallest part in KB', minPart >> 10, 16, 1 << 20) ??
        between('Waiting for a silent server', stallSeconds, 5, 600) ??
        between('Giving up', giveUpMinutes, 1, 24 * 60) ??
        between('The torrent port', port, 0, 65535) ??
        between('The proxy port', proxyPort, 1, 65535) ??
        between('Peers', maxPeers, 1, 1000);
  }

  /// The limits at a moment: the first schedule entry that covers it, else the usual ones.
  Limits at(DateTime t) {
    for (var i = 0; i < rules.length; i++) {
      final r = rules[i];
      if (!r.covers(t)) continue;
      if (slow && !r.pause) break;
      return Limits(r.down, r.up, paused: r.pause, rule: i);
    }
    return slow ? Limits(slowDown, slowUp, slow: true) : Limits(down, up);
  }
}

const _kinds = {
  'video': 'mp4 mkv avi mov webm m4v wmv flv ts mpg mpeg 3gp',
  'music': 'mp3 flac m4a aac ogg opus wav wma',
  'pictures': 'jpg jpeg png gif webp bmp svg heic tif tiff',
  'documents': 'pdf doc docx xls xlsx ppt pptx txt epub odt ods csv md',
  'archives': 'zip rar 7z tar gz bz2 xz zst iso dmg',
  'programs': 'exe msi apk deb rpm pkg appimage',
};

/// The kind of a file by its ending, or 'other'.
String kindOf(String name) {
  final dot = name.lastIndexOf('.');
  if (dot < 0) return 'other';
  final end = name.substring(dot + 1).toLowerCase();
  for (final e in _kinds.entries) {
    if (e.value.split(' ').contains(end)) return e.key;
  }
  return 'other';
}
