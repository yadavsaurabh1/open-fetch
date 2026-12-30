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

import '../torrent/address.dart';
import 'outbox.dart';
import 'rate.dart';
import 'socks.dart';

typedef OnPacket = void Function(Uint8List data, InternetAddress from, int port);

/// A UDP port for DHT, uTP and trackers. Packets go straight out, or through a proxy when [via]
/// names one. What can't be sent is lost, as UDP allows, and never goes around the proxy instead.
class Packets {
  final Socks? Function() via;
  OnPacket onPacket;
  void Function(PeerAddress to)? onUnreachable;
  RawDatagramSocket? _direct;
  int _port;
  final InternetAddress _on;
  bool _closed = false, _opening = false;
  final _dead = <PeerAddress, int>{};
  (InternetAddress, int)? _last;
  _Relay? _relay;
  bool _joining = false;
  int _retry = 0;
  int sent = 0, received = 0, reopened = 0;
  final _out = Outbox();

  Packets._(this._on, this._port, this.via, this.onPacket);

  static Future<Packets> open(int port, {InternetAddress? on, Socks? Function()? via, OnPacket? onPacket}) async {
    final p = Packets._(on ?? InternetAddress.anyIPv4, port, via ?? () => null, onPacket ?? (_, _, _) {});
    await p._bind(port);
    return p;
  }

  int get port => _port;
  bool get closed => _closed;

  Future<void> _bind(int port) async {
    final s = await RawDatagramSocket.bind(_on, port, reuseAddress: false);
    if (_closed) return s.close();
    _port = s.port;
    _direct = s;
    _grow(s);
    s.listen(
      (e) {
        if (e != RawSocketEvent.read) return;
        for (Datagram? d; (d = s.receive()) != null;) {
          if (via() == null) _got(d!.data, d.address, d.port);
        }
      },
      onError: (Object e) => _lost(s, e),
      onDone: () => _lost(s),
    );
    s.writeEventsEnabled = false;
  }

  static void _grow(RawDatagramSocket s) {
    final mac = Platform.isMacOS, win = Platform.isWindows;
    final size = Uint8List(4)..buffer.asByteData().setInt32(0, 2 << 20, Endian.host);
    for (final option in [mac || win ? 0x1002 : 8, mac || win ? 0x1001 : 7]) {
      try {
        s.setRawOption(RawSocketOption(mac || win ? 0xffff : 1, option, size));
      } catch (_) {
        // the usual size will do
      }
    }
  }

  void _got(Uint8List data, InternetAddress from, int port) {
    received += data.length;
    onPacket(data, from, port);
  }

  /// Dart gives a UDP socket up after a single packet that could not be sent. The port is opened
  /// again and the address that caused it is left alone for a while.
  void _lost(RawDatagramSocket s, [Object? e]) {
    if (!identical(s, _direct) || _closed) return;
    _direct = null;
    s.close();
    // out of buffers for a moment, or Windows telling us about an earlier packet: nobody's fault
    const passing = {55, 105, 35, 11, 10055, 10035, 10054};
    final code = e is SocketException ? e.osError?.errorCode : null;
    if (_last case (final ip, final port) when !passing.contains(code)) {
      if (_dead.length > 2000) _dead.clear();
      _dead[PeerAddress(ip, port)] = ticks() + 60000;
      onUnreachable?.call(PeerAddress(ip, port));
    }
    unawaited(_reopen());
  }

  Future<void> _reopen() async {
    if (_opening) return;
    _opening = true;
    for (var wait = 1; !_closed && _direct == null; wait = (wait * 2).clamp(1, 5000)) {
      try {
        await _bind(_port);
        reopened++;
      } on SocketException {
        await Future<void>.delayed(Duration(milliseconds: wait));
      }
    }
    _opening = false;
  }

  /// False when it was not sent and there is no point in trying right now.
  bool send(Uint8List data, InternetAddress to, int port) {
    if (_closed || port <= 0 || port > 65535) return false;
    final proxy = via();
    if (proxy != null) return _through(proxy, data, to, port);
    if (_relay != null) _hangUp();
    final s = _direct;
    if (s == null || to.type != _on.type) return false;
    if (_dead.isNotEmpty) {
      final at = PeerAddress(to, port), until = _dead[at];
      if (until != null) {
        if (ticks() < until) return false;
        _dead.remove(at);
      }
    }
    return _out.add(() {
      if (!identical(s, _direct)) return -1;
      _last = (to, port);
      final n = s.send(data, to, port);
      sent += n;
      return n;
    });
  }

  bool _through(Socks proxy, Uint8List data, InternetAddress to, int port) {
    final r = _relay;
    if (r == null || r.over || r.proxy.address != proxy.address) {
      _hangUp();
      if (!_joining && ticks() >= _retry) unawaited(_join(proxy));
      return false;
    }
    final head = [0, 0, 0, to.type == InternetAddressType.IPv4 ? 1 : 4, ...to.rawAddress, port >> 8, port & 0xff];
    final packet = Uint8List(head.length + data.length)
      ..setAll(0, head)
      ..setAll(head.length, data);
    return _out.add(() {
      if (r.over) return -1;
      final n = r.socket.send(packet, r.to.ip, r.to.port);
      sent += n;
      return n;
    });
  }

  Future<void> _join(Socks proxy) async {
    _joining = true;
    try {
      final (pipe, to) = await proxy.associate();
      final s = await RawDatagramSocket.bind(
        to.ip.isLoopback ? InternetAddress.loopbackIPv4 : InternetAddress.anyIPv4,
        0,
      );
      final r = _Relay(proxy, pipe.socket, s, to);
      if (_closed) return r.close();
      _relay = r;
      _grow(s);
      pipe.events!
        ..onData((e) => e == RawSocketEvent.readClosed || e == RawSocketEvent.closed ? r.close() : pipe.socket.read())
        ..onError((_) => r.close())
        ..onDone(r.close);
      pipe.socket.readEventsEnabled = true;
      s
        ..writeEventsEnabled = false
        ..listen(
          (e) {
            if (e != RawSocketEvent.read) return;
            for (Datagram? d; (d = s.receive()) != null;) {
              if (via()?.address == proxy.address) _unwrap(d!.data);
            }
          },
          onError: (_) => r.close(),
          onDone: r.close,
        );
    } catch (_) {
      _retry = ticks() + 2000;
    } finally {
      _joining = false;
    }
  }

  void _unwrap(Uint8List b) {
    if (b.length < 10 || b[2] != 0) return;
    final n = b[3] == 1
        ? 4
        : b[3] == 4
        ? 16
        : 0;
    if (n == 0 || b.length < 6 + n) return;
    _got(
      Uint8List.sublistView(b, 6 + n),
      InternetAddress.fromRawAddress(Uint8List.fromList(b.sublist(4, 4 + n))),
      b[4 + n] << 8 | b[5 + n],
    );
  }

  void _hangUp() {
    _relay?.close();
    _relay = null;
  }

  void close() {
    _closed = true;
    _out.close();
    _hangUp();
    _direct?.close();
    _direct = null;
  }
}

class _Relay {
  final Socks proxy;
  final RawSocket _control;
  final RawDatagramSocket socket;
  final PeerAddress to;
  bool over = false;
  _Relay(this.proxy, this._control, this.socket, this.to);

  void close() {
    if (over) return;
    over = true;
    _control.close();
    socket.close();
  }
}
