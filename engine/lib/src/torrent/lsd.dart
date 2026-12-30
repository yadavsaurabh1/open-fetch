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

import '../net/outbox.dart';
import '../net/rate.dart';
import 'address.dart';
import 'metainfo.dart' show hex, unhex;

/// Finds peers on the same local network (BEP 14): every client tells a multicast group which torrents it has.
class Lsd {
  static final group4 = InternetAddress('239.192.152.143'), group6 = InternetAddress('ff15::efc0:988f');
  static const groupPort = 6771, _most = 1400, _longest = 4096;

  final int port;
  final void Function(Uint8List hash, PeerAddress peer) found;
  final Duration every;
  final int perSecond;

  /// Why nothing is sent or heard. Null when the group port is open.
  final String? problem;

  final InternetAddress _g4, _g6;
  final int _gport;
  final List<RawDatagramSocket> _socks;
  final Future<List<NetworkInterface>> Function() _list;
  final _cookie = Random.secure().nextInt(1 << 32).toRadixString(16).padLeft(8, '0');
  final _sent = <String, int>{}, _heard = <String, int>{};
  var _ifs = <NetworkInterface>[];
  int _listed = 0, _second = 0, _given = 0;
  bool _closed = false;
  final _out = Outbox();

  Lsd._(
    this.port,
    this.found,
    this.every,
    this.perSecond,
    this.problem,
    this._g4,
    this._g6,
    this._gport,
    this._socks,
    this._list,
  );

  /// [port] is our torrent listen port. [found] is called with a torrent's 20-byte hash and the peer's address.
  /// A torrent is announced at most once per [every]. [interfaces] says which networks to use, all by default.
  static Future<Lsd> start({
    required int port,
    required void Function(Uint8List hash, PeerAddress peer) found,
    InternetAddress? group4,
    InternetAddress? group6,
    int groupPort = Lsd.groupPort,
    Duration every = const Duration(minutes: 1),
    int perSecond = 50,
    Future<List<NetworkInterface>> Function()? interfaces,
  }) async {
    final socks = <RawDatagramSocket>[];
    String? problem;
    for (final any in [InternetAddress.anyIPv4, InternetAddress.anyIPv6]) {
      try {
        socks.add(await _bind(any, groupPort));
      } on Object catch (e) {
        problem ??= '$e';
      }
    }
    final l = Lsd._(
      port,
      found,
      every,
      perSecond,
      socks.isEmpty ? problem : null,
      group4 ?? Lsd.group4,
      group6 ?? Lsd.group6,
      groupPort,
      socks,
      interfaces ?? NetworkInterface.list,
    );
    for (final s in socks) {
      s.listen((e) {
        if (e != RawSocketEvent.read) return;
        for (var d = s.receive(); d != null; d = s.receive()) {
          l._hear(d);
        }
      }, onError: (Object _) {});
    }
    await l._join();
    return l;
  }

  static Future<RawDatagramSocket> _bind(InternetAddress any, int port) async {
    if (!Platform.isWindows) {
      try {
        return await RawDatagramSocket.bind(any, port, reuseAddress: true, reusePort: true);
      } on Object {
        // Not every system can share a port this way.
      }
    }
    return RawDatagramSocket.bind(any, port, reuseAddress: true);
  }

  bool _v6(RawDatagramSocket s) => s.address.type == InternetAddressType.IPv6;

  // Joining again is how a network that came back is picked up. Where we are still a member it fails, which is fine.
  Future<void> _join() async {
    _listed = ticks();
    try {
      _ifs = await _list();
    } on Object {
      return;
    }
    if (_closed) return;
    for (final s in _socks) {
      for (final i in _ifs) {
        try {
          s.joinMulticast(_v6(s) ? _g6 : _g4, i);
        } on Object {
          continue;
        }
      }
    }
  }

  /// Tells the local network about these torrents now (hashes are 20 bytes). Several hashes go into one packet where
  /// they fit. A torrent that was announced less than [every] ago is left out.
  void announce(Iterable<Uint8List> hashes) {
    if (_closed || _socks.isEmpty) return;
    final now = ticks(), gap = every.inMilliseconds;
    _sent.removeWhere((_, at) => now - at >= gap);
    final due = <String>[];
    for (final h in hashes) {
      final x = hex(h);
      if (h.length != 20 || _sent.containsKey(x)) continue;
      _sent[x] = now;
      due.add(x);
    }
    if (due.isNotEmpty) unawaited(_tell(due));
  }

  Future<void> _tell(List<String> due) async {
    if (ticks() - _listed > 60000) await _join();
    if (_closed) return;
    for (final s in _socks) {
      final g = _v6(s) ? _g6 : _g4;
      final head = 'BT-SEARCH * HTTP/1.1\r\nHost: ${_v6(s) ? '[${g.address}]' : g.address}:$_gport\r\nPort: $port\r\n';
      final tail = 'cookie: $_cookie\r\n\r\n\r\n';
      final room = (_most - head.length - tail.length) ~/ 52;
      for (var i = 0; i < due.length; i += room) {
        final lines = [for (final x in due.skip(i).take(room)) 'Infohash: $x\r\n'];
        _send(s, g, ascii.encode(head + lines.join() + tail));
      }
    }
  }

  void _send(RawDatagramSocket s, InternetAddress g, List<int> data) {
    if (_ifs.isEmpty) _out.add(() => s.send(data, g, _gport));
    for (final i in _ifs) {
      final a = i.addresses.where((a) => a.type == g.type).firstOrNull;
      if (a == null) continue;
      // one after the other: the choice of network holds for the packet that follows it
      _out.add(() {
        s.setRawOption(
          _v6(s)
              ? RawSocketOption.fromInt(RawSocketOption.levelIPv6, RawSocketOption.IPv6MulticastInterface, i.index)
              : RawSocketOption(RawSocketOption.levelIPv4, RawSocketOption.IPv4MulticastInterface, a.rawAddress),
        );
        return s.send(data, g, _gport);
      });
    }
  }

  void _hear(Datagram d) {
    if (_closed || d.data.length > _longest) return;
    final lines = latin1.decode(d.data).split(RegExp(r'\r?\n'));
    if (!lines.first.startsWith('BT-SEARCH ')) return;
    int? port;
    String? cookie;
    final hashes = <String>[];
    for (final l in lines.skip(1)) {
      if (l.isEmpty) break;
      final at = l.indexOf(':');
      if (at < 0) continue;
      final v = l.substring(at + 1).trim();
      switch (l.substring(0, at).trim().toLowerCase()) {
        case 'port':
          port = int.tryParse(v);
        case 'infohash':
          hashes.add(v.toLowerCase());
        case 'cookie':
          cookie = v;
      }
    }
    if (cookie == _cookie || port == null || port < 1 || port > 65535) return;
    final peer = PeerAddress(d.address, port);
    final now = ticks(), gap = every.inMilliseconds ~/ 2;
    if (now - _second >= 1000) {
      _second = now;
      _given = 0;
      _heard.removeWhere((_, at) => now - at >= gap);
    }
    for (final x in hashes) {
      final h = x.length == 40 ? unhex(x) : null;
      if (h == null) continue;
      if (_given >= perSecond) return;
      // A peer has no reason to repeat itself this soon. It is the same packet arriving over two networks.
      final key = '$x $peer';
      if (now - (_heard[key] ?? -gap) < gap) continue;
      _heard[key] = now;
      _given++;
      try {
        found(h, peer);
      } on Object {
        continue;
      }
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _out.close();
    for (final s in _socks) {
      s.close();
    }
  }
}
