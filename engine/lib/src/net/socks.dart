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

import '../torrent/address.dart';
import 'native.dart';

/// A SOCKS5 proxy (RFC 1928, RFC 1929). OpenAir offers WARP as one. With [http] it is an HTTP
/// proxy instead, asked with CONNECT: that one carries connections but no packets.
class Socks {
  final PeerAddress address;
  final String? user, password;
  final bool http;
  const Socks(this.address, {this.user, this.password, this.http = false});

  /// The way other programs want it written.
  String get url {
    final login = user == null ? '' : '${Uri.encodeComponent(user!)}:${Uri.encodeComponent(password ?? '')}@';
    final at = address.ip.type == InternetAddressType.IPv6 ? '[${address.ip.address}]' : address.ip.address;
    return '${http ? 'http' : 'socks5h'}://$login$at:${address.port}';
  }

  /// The proxy looks the name up itself, so nothing about it leaves around the proxy.
  Future<Pipe> connect(String host, int port, {Duration timeout = const Duration(seconds: 20)}) async {
    if (http) return _tunnel(host, port, timeout);
    final (pipe, _) = await _ask(1, host, port, timeout);
    return pipe;
  }

  Future<Pipe> _tunnel(String host, int port, Duration timeout) async {
    final RawSocket s;
    try {
      s = await RawSocket.connect(address.ip, address.port, timeout: timeout);
    } on SocketException {
      throw const ProxyDown();
    }
    final late = Timer(timeout, s.close);
    try {
      s.writeEventsEnabled = false;
      final read = _Exact(s), to = host.contains(':') ? '[$host]:$port' : '$host:$port';
      final ask = utf8.encode(
        'CONNECT $to HTTP/1.1\r\nHost: $to\r\n'
        '${user == null ? '' : 'Proxy-Authorization: Basic ${base64.encode(utf8.encode('$user:${password ?? ''}'))}\r\n'}'
        '\r\n',
      );
      for (var n = 0; n < ask.length;) {
        final w = s.write(ask, n);
        if (w == 0) await Future<void>.delayed(const Duration(milliseconds: 5));
        n += w;
      }
      final head = <int>[];
      while (head.length < 4 || String.fromCharCodes(head.sublist(head.length - 4)) != '\r\n\r\n') {
        if (head.length > 8192) throw const SocketException('This is not an HTTP proxy');
        head.addAll(await read(1));
      }
      final first = String.fromCharCodes(head).split('\r\n').first.split(' ');
      final code = first.length > 1 ? int.tryParse(first[1]) : null;
      if (first.isEmpty || !first[0].startsWith('HTTP/') || code == null) {
        throw const SocketException('This is not an HTTP proxy');
      }
      if (code == 407) {
        throw SocketException(user == null ? 'The proxy wants a password' : 'The proxy refused the password');
      }
      if (code ~/ 100 != 2) throw SocketException('The proxy answered $code');
      s.readEventsEnabled = false;
      read.events.onData(null);
      return Pipe(s, read.events);
    } catch (_) {
      s.close();
      rethrow;
    } finally {
      late.cancel();
    }
  }

  /// Opens the way for packets. It lasts as long as the connection it was asked for on.
  Future<(Pipe, PeerAddress)> associate({Duration timeout = const Duration(seconds: 5)}) async {
    if (http) throw const SocketException('The proxy does not carry packets');
    final (pipe, to) = await _ask(3, '0.0.0.0', 0, timeout);
    final any = to.ip.rawAddress.every((b) => b == 0);
    return (pipe, any ? PeerAddress(address.ip, to.port) : to);
  }

  Future<(Pipe, PeerAddress)> _ask(int what, String host, int port, Duration timeout) async {
    final RawSocket s;
    try {
      s = await RawSocket.connect(address.ip, address.port, timeout: timeout);
    } on SocketException {
      throw const ProxyDown();
    }
    final late = Timer(timeout, s.close);
    try {
      s.writeEventsEnabled = false;
      final read = _Exact(s);
      Future<void> send(List<int> b) async {
        for (var n = 0; n < b.length;) {
          final w = s.write(b, n);
          if (w == 0) await Future<void>.delayed(const Duration(milliseconds: 5));
          n += w;
        }
      }

      final login = user != null;
      await send([5, 1, login ? 2 : 0]);
      final how = await read(2);
      if (how[0] != 5) throw const SocketException('This is not a SOCKS5 proxy');
      if (how[1] == 2 && login) {
        final u = utf8.encode(user!), p = utf8.encode(password ?? '');
        await send([1, u.length, ...u, p.length, ...p]);
        if ((await read(2))[1] != 0) throw const SocketException('The proxy refused the password');
      } else if (how[1] != 0) {
        throw const SocketException('The proxy wants a password');
      }
      await send([5, what, 0, ...addressOf(host, port)]);
      final r = await read(4);
      if (r[1] != 0) throw SocketException(_reason(r[1], what));
      final n = r[3] == 1
          ? 4
          : r[3] == 4
          ? 16
          : r[3] == 3
          ? (await read(1))[0]
          : 0;
      final rest = await read(n + 2);
      s.readEventsEnabled = false;
      read.events.onData(null);
      final ip = r[3] == 3
          ? InternetAddress.anyIPv4
          : InternetAddress.fromRawAddress(Uint8List.fromList(rest.sublist(0, n)));
      return (Pipe(s, read.events), PeerAddress(ip, rest[n] << 8 | rest[n + 1]));
    } catch (_) {
      s.close();
      rethrow;
    } finally {
      late.cancel();
    }
  }

  static List<int> addressOf(String host, int port) {
    final ip = InternetAddress.tryParse(host);
    final name = ip == null ? utf8.encode(host) : const <int>[];
    if (name.length > 255) throw const SocketException('This name is too long');
    return [
      if (ip == null) ...[
        3,
        name.length,
        ...name,
      ] else ...[
        ip.type == InternetAddressType.IPv4 ? 1 : 4,
        ...ip.rawAddress,
      ],
      port >> 8,
      port & 0xff,
    ];
  }

  static String _reason(int code, int what) => switch (code) {
    2 => 'The proxy does not allow this',
    3 => 'The proxy has no way there',
    4 => 'The proxy cannot reach this host',
    5 => 'Connection refused',
    6 => 'No answer',
    7 when what == 3 => 'The proxy does not carry packets',
    _ => 'The proxy failed ($code)',
  };
}

/// The proxy itself can't be reached, which says nothing about where we wanted to go.
class ProxyDown implements Exception {
  const ProxyDown();
  @override
  String toString() => 'The proxy is not running';
}

/// Reads exactly as much as asked for, so that what follows is left for whoever comes next.
class _Exact {
  final RawSocket _s;
  late final StreamSubscription<RawSocketEvent> events;
  Completer<void>? _more;
  bool _over = false;
  _Exact(this._s) {
    void end([Object? _]) {
      _over = true;
      _more?.complete();
      _more = null;
    }

    events = _s.listen(
      (e) {
        if (e == RawSocketEvent.readClosed || e == RawSocketEvent.closed) return end();
        _more?.complete();
        _more = null;
      },
      onError: end,
      onDone: end,
    );
  }

  Future<Uint8List> call(int n) async {
    final out = BytesBuilder(copy: false);
    while (out.length < n) {
      final b = _over ? null : _s.read(n - out.length);
      if (b != null && b.isNotEmpty) {
        out.add(b);
      } else if (_over) {
        throw const SocketException('The proxy hung up');
      } else {
        await (_more = Completer()).future;
      }
    }
    return out.takeBytes();
  }
}
