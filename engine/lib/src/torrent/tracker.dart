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

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../net/http.dart';
import '../net/network.dart';
import '../net/packets.dart';
import '../net/rate.dart';
import '../net/socks.dart';
import 'address.dart';
import 'bencode.dart';

enum Event { none, completed, started, stopped }

/// What we tell a tracker about ourselves. The numbers are always the real ones.
class Announce {
  final Uint8List hash, peerId;
  final int port, up, down, left, want;
  final Event event;
  const Announce(
    this.hash,
    this.peerId, {
    required this.port,
    this.up = 0,
    this.down = 0,
    this.left = 0,
    this.want = 100,
    this.event = Event.none,
  });
}

class Reply {
  final List<PeerAddress> peers;
  final Duration interval;
  final Duration? least;
  final int? seeds, leeches;
  final String? warning, id;
  const Reply(this.peers, this.interval, {this.least, this.seeds, this.leeches, this.warning, this.id});
}

class TrackerProblem implements Exception {
  final String text;
  const TrackerProblem(this.text);
  @override
  String toString() => text;
}

String percent(Uint8List b) => [
  for (final c in b)
    if (c >= 48 && c <= 57 || c >= 65 && c <= 90 || c >= 97 && c <= 122 || c == 45 || c == 46 || c == 95 || c == 126)
      String.fromCharCode(c)
    else
      '%${c.toRadixString(16).padLeft(2, '0')}',
].join();

Uri httpAnnounce(Uri tracker, Announce a, {String? id, int key = 0}) {
  final query = [
    if (tracker.hasQuery && tracker.query.isNotEmpty) tracker.query,
    'info_hash=${percent(a.hash)}',
    'peer_id=${percent(a.peerId)}',
    'port=${a.port}&uploaded=${a.up}&downloaded=${a.down}&left=${a.left}&compact=1&numwant=${a.event == Event.stopped ? 0 : a.want}&supportcrypto=1',
    'key=${key.toRadixString(16).padLeft(8, '0')}',
    if (a.event != Event.none) 'event=${a.event.name}',
    if (id != null) 'trackerid=${Uri.encodeQueryComponent(id)}',
  ].join('&');
  return tracker.replace(query: query);
}

Map<String, Object> _map(Uint8List body) {
  try {
    final d = Bencode.partial(body).value;
    if (d is Map<String, Object>) return d;
  } on FormatException {
    // falls through to the same message
  }
  throw const TrackerProblem('The tracker answered with something else');
}

Reply readHttpReply(Uint8List body) {
  final d = _map(body);
  String? text(String k) => d[k] is Uint8List ? utf8.decode(d[k] as Uint8List, allowMalformed: true) : null;
  int? number(String k) => d[k] is int ? d[k] as int : null;
  final failure = text('failure reason');
  if (failure != null) throw TrackerProblem(failure);
  final peers = <PeerAddress>[];
  if (d['peers'] case final Uint8List b) {
    peers.addAll(PeerAddress.compact(b));
  } else if (d['peers'] case final List<Object> l) {
    for (final p in l) {
      if (p is! Map<String, Object> || p['ip'] is! Uint8List || p['port'] is! int) continue;
      final ip = InternetAddress.tryParse(latin1.decode(p['ip'] as Uint8List)), port = p['port'] as int;
      if (ip != null && port > 0 && port < 65536) peers.add(PeerAddress(ip, port));
    }
  }
  if (d['peers6'] case final Uint8List b) peers.addAll(PeerAddress.compact(b, v6: true));
  final least = number('min interval');
  return Reply(
    peers,
    Duration(seconds: (number('interval') ?? 1800).clamp(30, 86400)),
    least: least == null ? null : Duration(seconds: least.clamp(0, 86400)),
    seeds: number('complete'),
    leeches: number('incomplete'),
    warning: text('warning message'),
    id: text('tracker id'),
  );
}

/// Trackers that are asked with packets (BEP 15). All torrents share this, and the port with it.
class UdpTrackers {
  final Packets packets;
  final _random = Random.secure();
  final _open = <int, Completer<Uint8List>>{};
  final _ids = <PeerAddress, (int, int, int)>{};

  /// How long the first try waits. Each further one waits twice as long.
  final Duration patience;
  UdpTrackers(this.packets, {this.patience = const Duration(seconds: 4)});

  /// Whether this packet was meant for a tracker request.
  bool handle(Uint8List b) {
    if (b.length < 8) return false;
    final v = ByteData.sublistView(b);
    if (v.getUint32(0) > 3) return false;
    final c = _open.remove(v.getUint32(4));
    if (c == null) return false;
    c.complete(b);
    return true;
  }

  Future<Uint8List> _ask(PeerAddress to, Uint8List Function(int transaction) make, Duration wait) async {
    int t;
    do {
      t = _random.nextInt(1 << 32);
    } while (_open.containsKey(t));
    final c = _open[t] = Completer<Uint8List>();
    try {
      packets.send(make(t), to.ip, to.port);
      return await c.future.timeout(wait, onTimeout: () => throw const TrackerProblem('No answer'));
    } finally {
      _open.remove(t);
    }
  }

  Future<Reply> announce(Uri tracker, List<InternetAddress> at, Announce a, {int key = 0}) async {
    final ip = at.where((i) => i.type == InternetAddressType.IPv4).firstOrNull ?? at.first;
    final to = PeerAddress(ip, tracker.hasPort ? tracker.port : 80);
    for (var n = 0; ; n++) {
      try {
        return await _try(tracker, to, a, key, patience * (1 << n));
      } on TrackerProblem catch (e) {
        if (n == 2 || e.text != 'No answer') rethrow;
      }
    }
  }

  Future<Reply> _try(Uri tracker, PeerAddress to, Announce a, int key, Duration wait) async {
    var id = _ids[to];
    if (id == null || id.$3 < ticks()) {
      final r = await _ask(
        to,
        (t) =>
            (ByteData(16)
                  ..setUint32(0, 0x417)
                  ..setUint32(4, 0x27101980)
                  ..setUint32(12, t))
                .buffer
                .asUint8List(),
        wait,
      );
      final v = _checked(r, 0, 16);
      id = _ids[to] = (v.getUint32(8), v.getUint32(12), ticks() + 55000);
    }
    final path = utf8.encode('${tracker.path}${tracker.hasQuery ? '?${tracker.query}' : ''}');
    final extra = path.length > 1 && path.length < 256 ? [2, path.length, ...path] : const <int>[];
    final ask = Uint8List(98 + extra.length)
      ..setAll(16, a.hash)
      ..setAll(36, a.peerId)
      ..setAll(98, extra);
    final v = ByteData.sublistView(ask)
      ..setUint32(0, id.$1)
      ..setUint32(4, id.$2)
      ..setUint32(8, 1)
      ..setUint64(56, a.down)
      ..setUint64(64, a.left)
      ..setUint64(72, a.up)
      ..setUint32(80, a.event.index)
      ..setUint32(88, key)
      ..setInt32(92, a.event == Event.stopped ? 0 : a.want)
      ..setUint16(96, a.port);
    final Uint8List r;
    final ByteData got;
    try {
      r = await _ask(to, (t) {
        v.setUint32(12, t);
        return ask;
      }, wait);
      got = _checked(r, 1, 20);
    } catch (_) {
      _ids.remove(to); // the tracker may have forgotten us
      rethrow;
    }
    return Reply(
      PeerAddress.compact(Uint8List.sublistView(r, 20), v6: to.v6),
      Duration(seconds: got.getUint32(8).clamp(30, 86400)),
      seeds: got.getUint32(16),
      leeches: got.getUint32(12),
    );
  }

  static ByteData _checked(Uint8List b, int action, int size) {
    final v = ByteData.sublistView(b);
    if (v.getUint32(0) == 3) throw TrackerProblem(utf8.decode(Uint8List.sublistView(b, 8), allowMalformed: true));
    if (v.getUint32(0) != action || b.length < size) {
      throw const TrackerProblem('The tracker answered with something else');
    }
    return v;
  }
}

/// One tracker of a torrent and how it went, for the user to see.
class Tracker {
  final Uri url;
  String state = 'waiting';
  int? seeds, leeches;
  int peers = 0, next = 0, least = 0, fails = 0;
  bool busy = false, told = false;
  String? id;
  Tracker(this.url);
}

/// Keeps the trackers of one torrent up to date. All are asked at once: the more of them, the more
/// peers, and one that is down costs nothing.
class Trackers {
  final List<Tracker> all = [];
  final Network Function() network;
  final UdpTrackers? udp;
  final Announce Function(Event) about;
  final void Function(List<PeerAddress>) onPeers;
  final void Function(String level, String text) log;
  final int _key = Random.secure().nextInt(1 << 32);
  bool _stopped = false, _completed = false;

  Trackers(
    Iterable<String> urls, {
    required this.network,
    required this.about,
    required this.onPeers,
    this.udp,
    void Function(String, String)? log,
  }) : log = log ?? ((_, _) {}) {
    urls.forEach(add);
  }

  bool add(String url) {
    final u = Uri.tryParse(url.trim());
    if (u == null ||
        u.host.isEmpty ||
        !const {'http', 'https', 'udp'}.contains(u.scheme) ||
        all.any((t) => t.url == u)) {
      return false;
    }
    all.add(Tracker(u));
    return true;
  }

  void remove(String url) => all.removeWhere((t) => '${t.url}' == url);

  /// Called often. Asks whoever is due. [hungry] when more peers would help right now.
  void tick({bool hungry = false}) {
    if (_stopped) return;
    final now = ticks();
    for (final t in all) {
      if (t.busy || now < t.next && !(hungry && t.peers > 0 && now >= t.least)) continue;
      unawaited(_ask(t, t.told ? Event.none : Event.started));
    }
  }

  /// For the user's "ask now". Trackers that asked for more patience are still left alone.
  void now() {
    for (final t in all) {
      if (ticks() >= t.least) t.next = 0;
    }
    tick();
  }

  void completed() {
    if (_completed || _stopped) return;
    _completed = true;
    for (final t in all.where((t) => t.told && !t.busy)) {
      unawaited(_ask(t, Event.completed));
    }
  }

  Future<void> stop() async {
    if (_stopped) return;
    _stopped = true;
    await Future.wait([for (final t in all.where((t) => t.told)) _ask(t, Event.stopped)])
        .timeout(const Duration(seconds: 3), onTimeout: () => []);
  }

  Future<void> _ask(Tracker t, Event event) async {
    t.busy = true;
    if (event != Event.stopped) t.state = 'asking';
    try {
      final a = about(event), net = network();
      final Reply r;
      if (t.url.scheme == 'udp') {
        if (udp == null) throw const TrackerProblem('Packets are turned off');
        final at = await net
            .lookup(t.url.host)
            .timeout(
              const Duration(seconds: 15),
              onTimeout: () => throw TrackerProblem('Could not find ${t.url.host}'),
            );
        r = await udp!.announce(t.url, at, a, key: _key);
      } else {
        final got = await fetch(
          net,
          httpAnnounce(t.url, a, id: t.id, key: _key),
          timeout: const Duration(seconds: 25),
          most: 2 << 20,
        );
        if (got.code != 200 && (got.body.isEmpty || got.body.first != 100)) {
          throw TrackerProblem('The tracker answered ${got.code}');
        }
        r = readHttpReply(got.body);
      }
      t
        ..told = true
        ..fails = 0
        ..id = r.id ?? t.id
        ..seeds = r.seeds ?? t.seeds
        ..leeches = r.leeches ?? t.leeches
        ..peers = r.peers.length
        ..next = ticks() + r.interval.inMilliseconds
        ..least = ticks() + (r.least ?? const Duration(minutes: 5)).inMilliseconds
        ..state = r.warning ?? 'working';
      if (event != Event.stopped && r.peers.isNotEmpty) onPeers(r.peers);
    } catch (e) {
      final why = e is SocketException ? e.message : '$e';
      if (event != Event.stopped && t.state != why && t.fails == 0) log('info', 'Tracker ${t.url.host}: $why');
      t
        ..fails += 1
        ..state = why
        ..next = ticks() + (e is ProxyDown ? 10000 : min(1800000, 15000 << min(t.fails, 7)))
        ..least = ticks() + 10000;
    } finally {
      t.busy = false;
    }
  }
}
