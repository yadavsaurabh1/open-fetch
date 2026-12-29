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

import '../net/link.dart';
import 'crypt.dart';
import 'metainfo.dart';
import 'peer.dart';
import 'swarm.dart';
import 'wire.dart';

/// Takes peers that connect to us, finds out which torrent they are after, and hands them over.
class Greeter {
  final Map<String, Swarm> swarms;
  Crypt crypt;
  int _greeting = 0;
  Greeter(this.swarms, {this.crypt = Crypt.prefer});

  void welcome(Link link) {
    if (_greeting >= 200) return link.close();
    _greeting++;
    var held = Uint8List(0), over = false;
    late final Timer late;
    void done() {
      if (over) return;
      over = true;
      late.cancel();
      _greeting--;
    }

    late = Timer(const Duration(seconds: 15), () {
      done();
      link.close();
    });
    late final StreamSubscription<Uint8List> sub;
    sub = link.input.listen(
      (b) {
        held = held.isEmpty ? b : Uint8List.fromList([...held, ...b]);
        if (held.length < 20) return;
        if (!Handshake.begins(held)) {
          // nothing readable: it wants to agree on a key first
          if (crypt == Crypt.off) {
            done();
            return link.close();
          }
          CryptLink.answer(
            _Rest(link, sub, held),
            () => [for (final s in swarms.values) s.hash],
            only: crypt == Crypt.require,
          ).then((r) {
            done();
            final swarm = swarms[hex(r.$2)];
            swarm == null ? r.$1.close() : swarm.join(Peer(r.$1, incoming: true));
          }, onError: (_) => done());
          return;
        }
        if (held.length < 48) return;
        done();
        final swarm = swarms[hex(Uint8List.sublistView(held, 28, 48))];
        if (swarm == null || crypt == Crypt.require) return link.close();
        swarm.join(Peer(_Rest(link, sub, held), incoming: true));
      },
      onError: (_) => done(),
      onDone: () {
        done();
        link.close();
      },
    );
  }
}

/// Waits for TCP connections.
class Listener {
  final RawServerSocket _server;
  Listener._(this._server, Greeter greeter, bool Function()? allow) {
    _server.listen((s) => allow?.call() ?? true ? greeter.welcome(TcpLink(s)) : s.close(), onError: (_) {});
  }

  int get port => _server.port;

  /// Any free port is used when [port] is taken.
  static Future<Listener> open(int port, Greeter greeter, {InternetAddress? on, bool Function()? allow}) async {
    on ??= InternetAddress.anyIPv4;
    try {
      return Listener._(await RawServerSocket.bind(on, port), greeter, allow);
    } on SocketException {
      return Listener._(await RawServerSocket.bind(on, 0), greeter, allow);
    }
  }

  Future<void> close() => _server.close();
}

/// A connection whose beginning has been read already: [held] comes first, then the rest.
class _Rest implements Link {
  final Link _link;
  final _in = StreamController<Uint8List>(sync: true);
  _Rest(this._link, StreamSubscription<Uint8List> sub, Uint8List held) {
    _in.add(held);
    sub
      ..onData(_in.add)
      ..onError(_in.addError)
      ..onDone(_in.close);
    _in
      ..onPause = sub.pause
      ..onResume = sub.resume;
  }

  @override
  Stream<Uint8List> get input => _in.stream;
  @override
  void add(Uint8List data) => _link.add(data);
  @override
  Future<void> get ready => _link.ready;
  @override
  void close() => _link.close();
  @override
  String get kind => _link.kind;
  @override
  InternetAddress get remote => _link.remote;
  @override
  int get remotePort => _link.remotePort;
}
