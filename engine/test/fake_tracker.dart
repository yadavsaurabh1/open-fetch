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
import 'dart:typed_data';

import 'package:openfetch_engine/src/torrent/address.dart';
import 'package:openfetch_engine/src/torrent/bencode.dart';
import 'package:openfetch_engine/src/torrent/metainfo.dart';

class Told {
  final String hash, event;
  final PeerAddress from;
  final int up, down, left;
  Told(this.hash, this.event, this.from, this.up, this.down, this.left);
  @override
  String toString() => '$event from $from: up $up, down $down, left $left';
}

/// A tracker for tests that speaks both HTTP and UDP on the same port number.
class FakeTracker {
  final HttpServer _http;
  final RawDatagramSocket _udp;
  final told = <Told>[];
  final _swarm = <String, Set<PeerAddress>>{};

  /// What to answer instead of peers, the number of UDP packets to ignore first, and the seconds
  /// between two announces.
  String? failure;
  int deaf = 0, interval = 1800;
  bool garbage = false;

  FakeTracker._(this._http, this._udp) {
    _http.listen(_web);
    _udp.listen((_) {
      for (Datagram? d; (d = _udp.receive()) != null;) {
        _packet(d!);
      }
    });
  }

  static Future<FakeTracker> start() async {
    final http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    return FakeTracker._(http, await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, http.port));
  }

  int get port => _http.port;
  String get http => 'http://127.0.0.1:$port/announce';
  String get udp => 'udp://127.0.0.1:$port/announce';
  Iterable<Told> of(String event) => told.where((t) => t.event == event);

  Future<void> stop() async {
    await _http.close(force: true);
    _udp.close();
  }

  List<PeerAddress> _note(Told t) {
    told.add(t);
    final all = _swarm[t.hash] ??= {};
    t.event == 'stopped' ? all.remove(t.from) : all.add(t.from);
    return [
      for (final p in all)
        if (p != t.from) p,
    ];
  }

  static Uint8List _unescape(String s) {
    final out = <int>[];
    for (var i = 0; i < s.length; i++) {
      if (s[i] == '%') {
        out.add(int.parse(s.substring(i + 1, i + 3), radix: 16));
        i += 2;
      } else {
        out.add(s.codeUnitAt(i));
      }
    }
    return Uint8List.fromList(out);
  }

  Future<void> _web(HttpRequest r) async {
    final q = {
      for (final p in r.uri.query.split('&'))
        p.split('=').first: p.contains('=') ? p.substring(p.indexOf('=') + 1) : '',
    };
    Object answer;
    if (garbage) {
      answer = '<html>Not a tracker</html>';
    } else if (failure != null) {
      answer = {'failure reason': failure!};
    } else {
      int n(String k) => int.tryParse(q[k] ?? '') ?? -1;
      final from = PeerAddress(r.connectionInfo!.remoteAddress, n('port'));
      final others = _note(
        Told(hex(_unescape(q['info_hash'] ?? '')), q['event'] ?? '', from, n('uploaded'), n('downloaded'), n('left')),
      );
      answer = {
        'interval': interval,
        'complete': 1,
        'incomplete': 2,
        'peers': Uint8List.fromList([for (final p in others) ...p.bytes]),
      };
    }
    r.response.add(answer is String ? utf8.encode(answer) : Bencode.encode(answer));
    await r.response.close();
  }

  void _packet(Datagram d) {
    if (deaf > 0) {
      deaf--;
      return;
    }
    final v = ByteData.sublistView(d.data);
    Uint8List reply(int action, List<int> rest) =>
        Uint8List.fromList([0, 0, 0, action, ...d.data.sublist(12, 16), ...rest]);
    if (d.data.length == 16 && v.getUint64(0) == 0x41727101980 && v.getUint32(8) == 0) {
      _udp.send(reply(0, [1, 2, 3, 4, 5, 6, 7, 8]), d.address, d.port);
    } else if (d.data.length >= 98 && v.getUint32(8) == 1) {
      if (v.getUint64(0) != 0x0102030405060708) return;
      if (failure != null) {
        _udp.send(reply(3, utf8.encode(failure!)), d.address, d.port);
        return;
      }
      final event = const ['', 'completed', 'started', 'stopped'][v.getUint32(80)];
      final others = _note(
        Told(
          hex(d.data.sublist(16, 36)),
          event,
          PeerAddress(d.address, v.getUint16(96)),
          v.getUint64(72),
          v.getUint64(56),
          v.getUint64(64),
        ),
      );
      final head = ByteData(12)
        ..setUint32(0, interval)
        ..setUint32(4, 2)
        ..setUint32(8, 1);
      _udp.send(reply(1, [...head.buffer.asUint8List(), for (final p in others) ...p.bytes]), d.address, d.port);
    }
  }
}
