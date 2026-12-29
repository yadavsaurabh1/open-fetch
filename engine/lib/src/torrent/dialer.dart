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
import 'dart:typed_data';

import '../net/link.dart';
import '../net/network.dart';
import 'address.dart';
import 'crypt.dart';
import 'peer.dart';

/// Reaches a peer, one way or another. What didn't work for it is remembered, so that the next try
/// takes a different way.
class Dialer {
  Crypt crypt;

  /// The way out for a new connection: the system's route, one chosen network, or a proxy.
  Network Function() network;

  /// Opens a uTP connection, when that is turned on.
  Future<Link> Function(PeerAddress to)? utp;
  Duration timeout;

  Dialer({this.crypt = Crypt.prefer, Network Function()? network, this.utp, this.timeout = const Duration(seconds: 12)})
    : network = network ?? (() => Network.system);

  Future<Link> call(Known k, Uint8List hash) async {
    final link = await _reach(k);
    if (crypt == Crypt.off || crypt == Crypt.prefer && k.plain) return link;
    try {
      return await CryptLink.start(link, hash, only: crypt == Crypt.require);
    } catch (_) {
      if (crypt == Crypt.require) rethrow;
      // it may simply not know encryption: once more, in the open
      k.plain = true;
      return _reach(k);
    }
  }

  Future<Link> _reach(Known k) async {
    final net = network(), packets = utp;
    Future<Link> tcp() async {
      final p = await net.connect([k.address.ip], k.address.port, timeout: timeout);
      return TcpLink(p.socket, p.events);
    }

    if (packets == null || k.way == 'TCP') return tcp();
    if (k.way == 'uTP') return packets(k.address);
    // Nothing is known yet. TCP costs us less, so it gets a head start, and uTP follows for those
    // who can't be reached that way. Whichever stands first is used and the other is let go.
    final done = Completer<Link>();
    Object? first;
    var open = 2;
    Timer? head;
    void one(String way, Future<Link> f) => f.then<void>(
      (l) {
        head?.cancel();
        if (done.isCompleted) return l.close();
        k.way = way;
        done.complete(l);
      },
      onError: (Object e) {
        first ??= e;
        if (--open == 0 && !done.isCompleted) done.completeError(first!);
        if (way == 'TCP' && (head?.isActive ?? false)) {
          head!.cancel();
          one('uTP', packets(k.address));
        }
      },
    );
    head = Timer(const Duration(milliseconds: 400), () => one('uTP', packets(k.address)));
    one('TCP', tcp());
    return done.future;
  }
}
