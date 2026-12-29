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
import 'dart:math';
import 'dart:typed_data';

import 'package:openfetch_engine/src/torrent/bits.dart';
import 'package:openfetch_engine/src/torrent/metainfo.dart';
import 'package:openfetch_engine/src/torrent/wire.dart';

final _random = Random();

enum Manner { forgets, honest, corrupt, mute, garbage, otherTorrent, chokesAfter, silentAfter }

/// A peer for tests that has everything and behaves the way it is told to. It knows none of the
/// newer extensions, like an old client.
class FakePeer {
  final ServerSocket _l;
  final TorrentInfo info;
  final Uint8List data;
  final Manner manner;
  final int after;
  int served = 0, connections = 0, requests = 0;
  final _open = <Socket>{};

  FakePeer._(this._l, this.info, this.data, this.manner, this.after) {
    _l.listen(_serve);
  }

  static Future<FakePeer> start(TorrentInfo info, Uint8List data, Manner manner, {int after = 20}) async =>
      FakePeer._(await ServerSocket.bind(InternetAddress.loopbackIPv4, 0), info, data, manner, after);

  String get address => '127.0.0.1:${_l.port}';

  Future<void> stop() async {
    await _l.close();
    for (final s in _open.toList()) {
      s.destroy();
    }
  }

  void _serve(Socket s) {
    connections++;
    _open.add(s);
    s.done.catchError((_) {}).whenComplete(() => _open.remove(s));
    final reader = MessageReader();
    var greeted = false, quiet = false;
    bool? forgot;
    final hash = manner == Manner.otherTorrent ? Uint8List(20) : info.hash;
    final id = Uint8List.fromList([for (var i = 0; i < 20; i++) _random.nextInt(256)]);
    var first = true;
    s.listen((b) {
      if (first && !Handshake.begins(b)) return s.destroy(); // an old client knows no encryption
      if (first) {
        s.add(Handshake(hash, id, fast: false, extended: false, dht: false).encode());
        if (manner == Manner.garbage) s.add([0x7f, 0xff, 0xff, 0xff, 1, 2, 3]);
      }
      first = false;
      reader.add(b);
      if (!greeted) {
        if (reader.take(Handshake.length) == null) return;
        greeted = true;
        s.add(encodeMessage(Bitfield((Bits(info.pieces)..fill()).bytes)));
        if (manner != Manner.mute) s.add(encodeMessage(const Unchoke()));
      }
      for (Message? m; (m = reader.next()) != null;) {
        if (m is Cancel) forgot = false;
        if (m is! Request || quiet) continue;
        if (manner == Manner.forgets && served >= after && (forgot ?? true)) {
          forgot = true;
          continue;
        }
        requests++;
        if (served >= after && manner == Manner.chokesAfter) {
          quiet = true;
          s.add(encodeMessage(const Choke()));
          continue;
        }
        if (served >= after && manner == Manner.silentAfter) continue;
        final at = m.piece * info.pieceSize + m.begin;
        final part = Uint8List.fromList(Uint8List.sublistView(data, at, at + m.length));
        if (manner == Manner.corrupt) part[0] ^= 0xff;
        served++;
        s.add(encodeMessage(Piece(m.piece, m.begin, part)));
      }
    }, onError: (_) {});
  }
}
