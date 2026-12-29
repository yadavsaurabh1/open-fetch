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
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../net/packets.dart';
import '../net/rate.dart';
import 'address.dart';
import 'bencode.dart';
import 'metainfo.dart' show hex;
import 'sha1.dart';

class Node {
  final Uint8List id;
  final PeerAddress at;
  int seen, fails = 0;
  Node(this.id, this.at, this.seen);
}

/// Negative when [a] is closer to [to] than [b] is.
int closer(Uint8List to, Uint8List a, Uint8List b) {
  for (var i = 0; i < 20; i++) {
    final x = a[i] ^ to[i], y = b[i] ^ to[i];
    if (x != y) return x - y;
  }
  return 0;
}

int _shared(Uint8List a, Uint8List b) {
  for (var i = 0; i < 20; i++) {
    final x = a[i] ^ b[i];
    if (x != 0) return i * 8 + 8 - x.bitLength;
  }
  return 160;
}

class _Question {
  final PeerAddress to;
  final Completer<Map<String, Object>?> answer;
  final Timer late;
  _Question(this.to, this.answer, this.late);
}

/// Finds peers without a tracker (BEP 5): every client remembers a small part of who has what.
class Dht {
  static const bucket = 8, _alike = 160;
  static const helpers = [
    'router.bittorrent.com:6881',
    'dht.transmissionbt.com:6881',
    'router.utorrent.com:6881',
    'dht.libtorrent.org:25401',
  ];

  final Packets packets;
  final Uint8List id;
  final Duration patience;
  final _table = List.generate(_alike, (_) => <Node>[]);
  final _open = <int, _Question>{};
  final _stored = <String, Map<PeerAddress, int>>{};
  final _random = Random.secure();
  late Uint8List _secret = _noise(20), _before = _secret;
  int _turned = ticks(), _next = 0, _refreshed = 0;
  Timer? _timer;
  final _pinged = <PeerAddress, int>{};
  bool _closed = false;

  Dht(this.packets, {Uint8List? id, this.patience = const Duration(seconds: 3)}) : id = id ?? _randomId();

  static Uint8List _randomId() {
    final r = Random.secure();
    return Uint8List.fromList([for (var i = 0; i < 20; i++) r.nextInt(256)]);
  }

  Uint8List _noise(int n) => Uint8List.fromList([for (var i = 0; i < n; i++) _random.nextInt(256)]);

  int get size => _table.fold(0, (n, b) => n + b.length);
  Iterable<Node> get nodes => _table.expand((b) => b);

  /// How many peers of a torrent others have told us about.
  int stored(Uint8List hash) => _stored[hex(hash)]?.length ?? 0;

  /// Nodes worth trying first next time.
  List<String> get saved => [
    for (final n in nodes)
      if (n.fails == 0) '${n.at}',
  ].take(200).toList();

  /// Asks its way in through [through], then keeps itself up to date.
  Future<void> start(Iterable<PeerAddress> through) async {
    _timer = Timer.periodic(const Duration(seconds: 10), (_) => _tick());
    await Future.wait([
      for (final p in through.toSet()) _ask(p, 'find_node', {'target': id}),
    ]);
    if (!_closed) await _walk(id, 'find_node');
    _refreshed = ticks();
  }

  void close() {
    _closed = true;
    _timer?.cancel();
    for (final q in _open.values.toList()) {
      q.late.cancel();
      if (!q.answer.isCompleted) q.answer.complete(null);
    }
    _open.clear();
  }

  void ping(PeerAddress to) {
    if (!_closed) unawaited(_ask(to, 'ping', {}));
  }

  void _tick() {
    final now = ticks();
    if (now - _turned > 300000) {
      _turned = now;
      _before = _secret;
      _secret = _noise(20);
    }
    for (final m in _stored.values) {
      m.removeWhere((_, at) => now - at > 1800000);
    }
    _stored.removeWhere((_, m) => m.isEmpty);
    // whoever was quiet for a quarter of an hour has to show that it is still there
    for (final n in nodes.where((n) => now - n.seen > 900000).take(5).toList()) {
      unawaited(_ask(n.at, 'ping', {}));
    }
    if (now - _refreshed > (size < 50 ? 60000 : 900000)) {
      _refreshed = now;
      unawaited(_walk(size < 50 ? id : _noise(20), 'find_node'));
    }
  }

  // --- asking ---

  Future<Map<String, Object>?> _ask(PeerAddress to, String what, Map<String, Object> about) {
    if (_closed) return Future.value();
    _next = (_next + 1) & 0xffff;
    if (_open.containsKey(_next)) return Future.value();
    final t = _next, c = Completer<Map<String, Object>?>();
    _open[t] = _Question(
      to,
      c,
      Timer(patience, () {
        _open.remove(t);
        _failed(to);
        c.complete(null);
      }),
    );
    packets.send(
      Bencode.encode({
        'a': {'id': id, ...about},
        'q': what,
        't': Uint8List.fromList([t >> 8, t & 0xff]),
        'v': Uint8List.fromList([79, 70, 0, 1]),
        'y': 'q',
      }),
      to.ip,
      to.port,
    );
    return c.future;
  }

  void _failed(PeerAddress at) {
    for (final b in _table) {
      for (final n in b) {
        if (n.at != at) continue;
        if (++n.fails >= 3) b.remove(n);
        return;
      }
    }
  }

  void _saw(Uint8List nodeId, PeerAddress at) {
    final n = _shared(nodeId, id);
    if (n == 160) return;
    final b = _table[n];
    for (final o in b) {
      if (o.at == at) {
        if (_shared(o.id, nodeId) != 160) {
          b.remove(o);
          break;
        }
        o
          ..seen = ticks()
          ..fails = 0;
        return;
      }
    }
    // one address could otherwise pretend to be many nodes and take the table over
    if (!at.ip.isLoopback && nodes.any((o) => o.at.ip == at.ip)) return;
    if (b.length >= bucket) {
      final bad = b.where((o) => o.fails > 0).firstOrNull;
      if (bad == null) return;
      b.remove(bad);
    }
    b.add(Node(nodeId, at, ticks()));
  }

  List<Node> _near(Uint8List target, [int n = bucket]) =>
      (nodes.toList()..sort((a, b) => closer(target, a.id, b.id))).take(n).toList();

  static List<(Uint8List, PeerAddress)> _read(Object? packed) => [
    if (packed is Uint8List)
      for (var i = 0; i + 26 <= packed.length; i += 26)
        if (PeerAddress.compact(Uint8List.sublistView(packed, i + 20, i + 26)) case [final at])
          (Uint8List.fromList(Uint8List.sublistView(packed, i, i + 20)), at),
  ];

  /// Goes from node to node, each time asking those that are closest to [target], until nobody
  /// knows of anyone closer. Returns the closest that answered, with the tokens they gave.
  Future<List<(Node, Uint8List?)>> _walk(Uint8List target, String what, {void Function(List<PeerAddress>)? onPeers}) {
    final done = Completer<List<(Node, Uint8List?)>>();
    final known = <PeerAddress, Uint8List>{for (final n in _near(target, 16)) n.at: n.id};
    final asked = <PeerAddress>{};
    final good = <(Node, Uint8List?)>[];
    var busy = 0;
    void go() {
      if (done.isCompleted) return;
      good.sort((a, b) => closer(target, a.$1.id, b.$1.id));
      final best = good.length >= bucket ? good[bucket - 1].$1.id : null;
      final next = [
        for (final e in known.entries)
          if (!asked.contains(e.key) && (best == null || closer(target, e.value, best) < 0)) e,
      ]..sort((a, b) => closer(target, a.value, b.value));
      for (final e in next) {
        if (busy >= 6 || asked.length >= 300) break;
        asked.add(e.key);
        busy++;
        _ask(e.key, what, {what == 'get_peers' ? 'info_hash' : 'target': target}).then((r) {
          busy--;
          if (r != null) {
            final token = r['token'], from = r['id'];
            if (from is Uint8List && from.length == 20) {
              good.add((Node(from, e.key, ticks()), token is Uint8List ? token : null));
            }
            for (final (id, at) in _read(r['nodes'])) {
              // others have us in their tables and hand us our own address: we are not asked
              if (known.length < 2000 && _shared(id, this.id) != 160) known.putIfAbsent(at, () => id);
            }
            if (r['values'] case final List<Object> l when onPeers != null) {
              final found = [
                for (final v in l)
                  if (v is Uint8List && v.length == 6) ...PeerAddress.compact(v),
              ];
              if (found.isNotEmpty) onPeers(found);
            }
          }
          go();
        });
      }
      if (busy == 0) done.complete(good.take(bucket).toList());
    }

    go();
    return done.future;
  }

  /// Looks for peers of a torrent, and leaves word that we have it when [port] is given.
  Future<int> peers(Uint8List hash, void Function(List<PeerAddress>) onPeers, {int? port}) async {
    final near = await _walk(hash, 'get_peers', onPeers: onPeers);
    if (port == null || port == 0) return near.length;
    for (final (n, token) in near) {
      if (token != null) {
        unawaited(_ask(n.at, 'announce_peer', {'info_hash': hash, 'port': port, 'token': token, 'implied_port': 0}));
      }
    }
    return near.length;
  }

  // --- answering ---

  Uint8List _token(InternetAddress ip, Uint8List secret) =>
      sha1(Uint8List.fromList([...ip.rawAddress, ...secret])).sublist(0, 8);

  /// Whether this packet was one of ours.
  bool handle(Uint8List b, InternetAddress ip, int port) {
    if (b.isEmpty || b.first != 100 || _closed) return false;
    final Object v;
    try {
      v = Bencode.partial(b).value;
    } on FormatException {
      return false;
    }
    if (v is! Map<String, Object>) return false;
    final t = v['t'], y = v['y'];
    if (t is! Uint8List || y is! Uint8List || y.length != 1) return false;
    final at = PeerAddress(ip, port);
    if (y[0] == 113) {
      _answer(v, t, at);
      return true;
    }
    if (t.length != 2) return true;
    final q = _open[t[0] << 8 | t[1]];
    if (q == null || q.to != at) return true;
    _open.remove(t[0] << 8 | t[1]);
    q.late.cancel();
    final r = v['r'];
    if (y[0] == 114 && r is Map<String, Object> && r['id'] is Uint8List && (r['id'] as Uint8List).length == 20) {
      _saw(r['id'] as Uint8List, at);
      q.answer.complete(r);
    } else {
      q.answer.complete(null);
    }
    return true;
  }

  void _answer(Map<String, Object> v, Uint8List t, PeerAddress at) {
    final a = v['a'], q = v['q'];
    if (a is! Map<String, Object> || q is! Uint8List || t.length > 32) return;
    void say(String kind, Object what) => packets.send(Bencode.encode({kind: what, 't': t, 'y': kind}), at.ip, at.port);
    void error(int code, String why) => say('e', [code, why]);
    final from = a['id'];
    if (from is! Uint8List || from.length != 20) return error(203, 'No valid id');
    Uint8List? twenty(String k) => a[k] is Uint8List && (a[k] as Uint8List).length == 20 ? a[k] as Uint8List : null;
    Uint8List near(Uint8List to) => Uint8List.fromList([
      for (final n in _near(to))
        if (!n.at.v6) ...[...n.id, ...n.at.bytes],
    ]);
    switch (String.fromCharCodes(q)) {
      case 'ping':
        say('r', {'id': id});
      case 'find_node':
        final to = twenty('target');
        if (to == null) return error(203, 'No valid target');
        say('r', {'id': id, 'nodes': near(to)});
      case 'get_peers':
        final hash = twenty('info_hash');
        if (hash == null) return error(203, 'No valid info_hash');
        final have = (_stored[hex(hash)]?.keys.toList() ?? [])..shuffle(_random);
        say('r', {
          'id': id,
          'nodes': near(hash),
          'token': _token(at.ip, _secret),
          if (have.isNotEmpty) 'values': [for (final p in have.take(50)) Uint8List.fromList(p.bytes)],
        });
      case 'announce_peer':
        final hash = twenty('info_hash'), token = a['token'];
        if (hash == null) return error(203, 'No valid info_hash');
        final fits = [_secret, _before].any((s) => token is Uint8List && hex(token) == hex(_token(at.ip, s)));
        if (!fits) return error(203, 'Bad token');
        final port = a['implied_port'] == 1 ? at.port : a['port'];
        if (port is! int || port < 1 || port > 65535) return error(203, 'No valid port');
        if (_stored.length < 2000 || _stored.containsKey(hex(hash))) {
          final m = _stored[hex(hash)] ??= {};
          if (m.length < 500) m[PeerAddress(at.ip, port)] = ticks();
        }
        say('r', {'id': id});
      default:
        return error(204, 'Unknown question');
    }
    // whoever asks can probably be asked too, but only an answer proves that the address is its own
    if (a['ro'] != 1 &&
        v['ro'] != 1 &&
        _shared(from, id) != 160 &&
        _table[min(159, _shared(from, id))].length < bucket &&
        !nodes.any((n) => n.at == at)) {
      // once per address in a quarter of an hour: two nodes that cannot take each other in would
      // otherwise ping back and forth without end, and anyone could make us ping a stranger
      final now = ticks(), last = _pinged[at];
      if (last != null && now - last < 900000) return;
      if (_pinged.length >= 2000) _pinged.removeWhere((_, t) => now - t >= 900000);
      if (_pinged.length >= 2000) return;
      _pinged[at] = now;
      ping(at);
    }
  }
}
