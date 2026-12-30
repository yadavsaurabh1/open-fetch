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
import 'dart:typed_data';

import 'package:openfetch_engine/src/net/rate.dart';
import 'package:openfetch_engine/src/torrent/address.dart';

/// A small SOCKS5 server that carries TCP and UDP, like OpenAir's WARP port.
class SocksServer {
  final ServerSocket _l;
  final _open = <Socket>{};
  final String? user, password;
  int tcp = 0, udp = 0, carried = 0;

  /// How much this stand-in for a network carries per second, and whether it has gone deaf.
  final limit = Limiter();
  bool deaf = false;
  final asked = <String>[];
  SocksServer._(this._l, this.user, this.password) {
    _l.listen((c) {
      _open.add(c);
      _serve(c).catchError((_) {}).whenComplete(() {
        c.destroy();
        _open.remove(c);
      });
    });
  }
  static Future<SocksServer> start({String? user, String? password, int port = 0}) async =>
      SocksServer._(await ServerSocket.bind(InternetAddress.loopbackIPv4, port), user, password);

  PeerAddress get address => PeerAddress(InternetAddress.loopbackIPv4, _l.port);

  Future<void> stop() async {
    await _l.close();
    for (final c in _open.toList()) {
      c.destroy();
    }
  }

  Future<void> _serve(Socket c) async {
    final got = <int>[];
    final more = StreamController<void>.broadcast();
    Socket? out;
    var over = false;
    void gone() {
      over = true;
      more.add(null);
      out?.destroy();
    }

    final sub = c.listen(
      (b) {
        if (out != null) {
          out.add(b);
        } else {
          got.addAll(b);
          more.add(null);
        }
      },
      // a client that hangs up with data still on its way to it shows as an error, not as an end
      onError: (_) => gone(),
      onDone: gone,
    );
    Future<List<int>> read(int n) async {
      while (got.length < n) {
        if (over) throw StateError('gone');
        await more.stream.first;
      }
      final r = got.sublist(0, n);
      got.removeRange(0, n);
      return r;
    }

    await read((await read(2))[1]);
    if (user != null) {
      c.add([5, 2]);
      final name = await read((await read(2))[1]), word = await read((await read(1))[0]);
      final ok = String.fromCharCodes(name) == user && String.fromCharCodes(word) == password;
      c.add([1, ok ? 0 : 1]);
      if (!ok) return c.flush();
    } else {
      c.add([5, 0]);
    }
    final head = await read(4);
    final host = switch (head[3]) {
      3 => String.fromCharCodes(await read((await read(1))[0])),
      _ => InternetAddress.fromRawAddress(Uint8List.fromList(await read(head[3] == 1 ? 4 : 16))).address,
    };
    final p = await read(2), port = p[0] << 8 | p[1];
    asked.add(host);
    if (deaf) return Future<void>.delayed(const Duration(seconds: 30));
    if (head[1] == 3) return _packets(c, sub);
    final Socket s;
    try {
      s = await Socket.connect(host == 'files.example' ? '127.0.0.1' : host, port, timeout: const Duration(seconds: 5));
    } catch (_) {
      c.add([5, 5, 0, 1, 0, 0, 0, 0, 0, 0]);
      return c.flush();
    }
    tcp++;
    s.done.ignore();
    c.done.then((_) => gone(), onError: (_) => gone());
    c.add([5, 0, 0, 1, 0, 0, 0, 0, 0, 0]);
    if (got.isNotEmpty) s.add(got);
    out = s;
    try {
      await for (final b in s) {
        // what a client that left still had coming must not use up what the others may have
        for (var i = 0; i < b.length && !over; i += 16384) {
          final part = b.sublist(i, i + 16384 > b.length ? b.length : i + 16384);
          await limit.take(part.length);
          c.add(part);
          carried += part.length;
        }
        if (over) break;
        if (limit.limited) await c.flush();
      }
      // what is still on its way must arrive before the line is cut
      await c.flush();
    } catch (_) {
      // one side went away
    }
    s.destroy();
  }

  Future<void> _packets(Socket c, StreamSubscription<Uint8List> sub) async {
    final inside = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0),
        outside = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    Datagram? client;
    inside.listen((_) {
      for (Datagram? d; (d = inside.receive()) != null;) {
        client = d;
        final b = d!.data;
        if (b.length < 10 || b[3] != 1) continue;
        udp++;
        outside.send(b.sublist(10), InternetAddress.fromRawAddress(b.sublist(4, 8)), b[8] << 8 | b[9]);
      }
    });
    outside.listen((_) {
      for (Datagram? d; (d = outside.receive()) != null;) {
        udp++;
        final to = client;
        if (to != null) {
          inside.send(
            [0, 0, 0, 1, ...d!.address.rawAddress, d.port >> 8, d.port & 255, ...d.data],
            to.address,
            to.port,
          );
        }
      }
    });
    c.add([5, 0, 0, 1, 127, 0, 0, 1, inside.port >> 8, inside.port & 255]);
    final gone = Completer<void>();
    sub.onDone(gone.complete);
    await gone.future;
    inside.close();
    outside.close();
  }
}
