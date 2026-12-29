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

import 'link.dart';
import 'native.dart';
import 'network.dart';
import 'rate.dart';

class HttpProblem implements Exception {
  final String text;
  const HttpProblem(this.text);
  @override
  String toString() => text;
}

/// Header lines, in the order and spelling they came in.
class Headers {
  final List<(String, String)> all;
  const Headers(this.all);
  String? operator [](String name) => every(name).firstOrNull;
  Iterable<String> every(String name) sync* {
    final n = name.toLowerCase();
    for (final (k, v) in all) {
      if (k.toLowerCase() == n) yield v;
    }
  }
}

class Answer {
  final int code;
  final String reason;
  final Headers headers;

  /// Size of the body, or null when the server didn't say.
  final int? length;
  final Stream<Uint8List> body;
  const Answer(this.code, this.reason, this.headers, this.length, this.body);
}

/// How long each step of a connection took, in milliseconds, and where it went.
class Journey {
  int? lookup, connect, tls, answer;
  String? local, remote, protocol, certificate;
}

/// One connection to a web server. It can be used again once an answer has been read to its end.
class HttpLine {
  final TcpLink _link;
  final Journey journey;
  late final StreamSubscription<Uint8List> _sub;
  final _head = BytesBuilder();
  Completer<Answer>? _wait;
  StreamController<Uint8List>? _body;
  String _method = 'GET';

  /// What is left of the body, or of a chunk of it. Null means until the server hangs up.
  int? _left;
  bool _chunked = false, _keep = false, _over = false, _held = false;
  int _asked = 0;
  _Chunk _at = _Chunk.size;

  HttpLine._(this._link, this.journey, this.origin) {
    _sub = _link.input.listen(_data, onError: (Object e) => _end(e), onDone: () => _end(null));
  }

  /// [any] accepts certificates that can't be checked, which the user has to ask for.
  static Future<HttpLine> open(
    Network net,
    Uri to, {
    Duration timeout = const Duration(seconds: 20),
    bool any = false,
  }) async {
    final secure = to.scheme == 'https', port = to.hasPort ? to.port : (secure ? 443 : 80);
    final j = Journey();
    final w = Stopwatch()..start();
    int lap() {
      final t = w.elapsedMilliseconds;
      w.reset();
      return t;
    }

    final Pipe p;
    if (net.proxy != null) {
      p = await net.proxy!.connect(to.host, port, timeout: timeout);
    } else {
      final ips = await net
          .lookup(to.host)
          .timeout(timeout, onTimeout: () => throw SocketException('Could not find ${to.host} in time'));
      j.lookup = lap();
      p = await net.connect(ips, port, timeout: timeout);
      j.remote = p.socket.remoteAddress.address;
      j.local = p.socket.address.address;
    }
    j.connect = lap();
    if (!secure) return HttpLine._(TcpLink(p.socket, p.events), j, to.origin);
    p.events?.onData(null);
    try {
      final s = await RawSecureSocket.secure(
        p.socket,
        subscription: p.events,
        host: to.host,
        supportedProtocols: const ['http/1.1'],
        onBadCertificate: any ? (_) => true : null,
      ).timeout(timeout, onTimeout: () => throw const SocketException('No answer'));
      j.tls = lap();
      j.protocol = 'TLS';
      j.certificate = s.peerCertificate?.issuer;
      return HttpLine._(TcpLink(s), j, to.origin);
    } catch (_) {
      p.socket.close();
      rethrow;
    }
  }

  bool get usable => !_over && _wait == null && _body == null;

  /// Scheme, host and port of the server this goes to.
  final String origin;

  Future<Answer> send(
    String method,
    Uri to,
    Map<String, String> headers, {
    Uint8List? data,
    Duration timeout = const Duration(seconds: 30),
  }) {
    if (!usable) return Future.error(StateError('This connection is busy'));
    final port = to.hasPort && to.port != (to.scheme == 'https' ? 443 : 80) ? ':${to.port}' : '';
    final host = to.host.contains(':') ? '[${to.host}]' : to.host;
    final b = StringBuffer(
      '$method ${to.path.isEmpty ? '/' : to.path}${to.hasQuery ? '?${to.query}' : ''} HTTP/1.1\r\n',
    );
    void line(String k, String v) {
      // a line break in a header would let its value add headers of its own
      if ('$k$v'.contains(RegExp(r'[\r\n\x00]'))) throw HttpProblem('The header $k has a line break in it');
      b.write('$k: $v\r\n');
    }

    if (!headers.keys.any((k) => k.toLowerCase() == 'host')) line('Host', '$host$port');
    headers.forEach(line);
    if (data != null) line('Content-Length', '${data.length}');
    b.write('\r\n');
    _method = method;
    _asked = ticks();
    final wait = _wait = Completer<Answer>();
    _link.add(utf8.encode(b.toString()));
    if (data != null) _link.add(data);
    return wait.future.timeout(
      timeout,
      onTimeout: () {
        close();
        throw const SocketException('The server did not answer in time');
      },
    );
  }

  void _letGo() {
    if (!_held) return;
    _held = false;
    if (!_over) _sub.resume();
  }

  void close() => _end(const HttpProblem('Closed'));

  void _end(Object? e) {
    if (_over) return;
    _over = true;
    _link.close();
    _wait?.completeError(e ?? const HttpProblem('The server hung up without an answer'));
    _wait = null;
    final b = _body;
    _body = null;
    if (b == null || b.isClosed) return;
    if (e != null || _chunked || _left != null) {
      b.addError(e ?? const HttpProblem('The server hung up in the middle'));
    }
    b.close();
  }

  void _data(Uint8List b) {
    var at = 0;
    while (at < b.length && !_over) {
      if (_wait != null) {
        at = _readHead(b, at);
      } else if (_body == null) {
        return _end(null); // talks without being asked
      } else if (_chunked) {
        at = _readChunk(b, at);
      } else {
        final n = _left == null ? b.length - at : min(_left!, b.length - at);
        if (n > 0) _body!.add(Uint8List.sublistView(b, at, at + n));
        at += n;
        if (_left != null && (_left = _left! - n) == 0) _finish();
      }
    }
  }

  int _readHead(Uint8List b, int at) {
    // byte by byte only looks slow: a head is a few hundred of them
    for (var i = at; i < b.length; i++) {
      _head.addByte(b[i]);
      if (b[i] != 10) continue;
      if (_head.length > 65536) return _tooLong(b);
      final h = _head.toBytes();
      final n = h.length;
      if (n == 1 || n == 2 && h[0] == 13) {
        _head.clear(); // empty lines before an answer are allowed
      } else if (n >= 2 && h[n - 2] == 10 || n >= 3 && h[n - 2] == 13 && h[n - 3] == 10) {
        _head.clear();
        _parse(h);
        return i + 1;
      }
    }
    return b.length;
  }

  int _tooLong(Uint8List b) {
    _end(const HttpProblem('The answer starts with too many headers'));
    return b.length;
  }

  void _parse(Uint8List raw) {
    String text;
    try {
      text = utf8.decode(raw);
    } on FormatException {
      text = latin1.decode(raw);
    }
    final lines = text.split('\n').map((l) => l.endsWith('\r') ? l.substring(0, l.length - 1) : l).toList();
    final first = RegExp(r'^HTTP/(\d)\.(\d) (\d{3})(?: (.*))?$').firstMatch(lines.first);
    if (first == null) return _end(const HttpProblem('The server does not speak HTTP'));
    final code = int.parse(first[3]!);
    final all = <(String, String)>[];
    for (final l in lines.skip(1)) {
      if (l.isEmpty) continue;
      if ((l.startsWith(' ') || l.startsWith('\t')) && all.isNotEmpty) {
        final (k, v) = all.removeLast();
        all.add((k, '$v ${l.trim()}'));
        continue;
      }
      final c = l.indexOf(':');
      if (c > 0) all.add((l.substring(0, c).trim(), l.substring(c + 1).trim()));
    }
    if (code >= 100 && code < 200) return; // the real answer is still to come
    final h = Headers(all);
    final says = (h['connection'] ?? '').toLowerCase();
    _keep = first[2] == '0' ? says.contains('keep-alive') : !says.contains('close');
    _chunked = (h['transfer-encoding'] ?? '').toLowerCase().contains('chunked');
    final size = int.tryParse(h['content-length'] ?? '');
    final empty = _method == 'HEAD' || code == 204 || code == 304;
    _left = empty ? 0 : (size != null && size >= 0 ? size : null);
    if (empty) _chunked = false;
    _at = _Chunk.size;
    journey.answer = ticks() - _asked;
    final body = _body = StreamController<Uint8List>(sync: true);
    // only the answer that is being read may hold the connection back
    body
      ..onPause = () {
        if (_over || _held || !identical(_body, body)) return;
        _held = true;
        _sub.pause();
      }
      ..onResume = _letGo;
    body.onCancel = () {
      if (identical(_body, body)) close();
    };
    final wait = _wait!;
    _wait = null;
    wait.complete(Answer(code, first[4] ?? '', h, _chunked ? null : size, body.stream));
    if (!_chunked && _left == 0) _finish();
  }

  int _readChunk(Uint8List b, int at) {
    if (_at == _Chunk.data) {
      final n = min(_left!, b.length - at);
      _body!.add(Uint8List.sublistView(b, at, at + n));
      if ((_left = _left! - n) == 0) _at = _Chunk.gap;
      return at + n;
    }
    final end = b.indexOf(10, at);
    _head.add(Uint8List.sublistView(b, at, end < 0 ? b.length : end));
    if (_head.length > 65536) return _tooLong(b);
    if (end < 0) return b.length;
    final line = latin1.decode(_head.takeBytes()).trim();
    switch (_at) {
      case _Chunk.gap:
        _at = _Chunk.size;
      case _Chunk.size:
        final n = int.tryParse(line.split(';').first.trim(), radix: 16);
        if (n == null || n < 0) {
          _end(const HttpProblem('The server sent parts of an unknown size'));
        } else if (n == 0) {
          _at = _Chunk.trailer;
        } else {
          _left = n;
          _at = _Chunk.data;
        }
      case _Chunk.trailer:
        if (line.isEmpty) _finish();
      case _Chunk.data:
        break;
    }
    return end + 1;
  }

  void _finish() {
    final b = _body!;
    _body = null;
    _chunked = false;
    if (!_keep) {
      _over = true;
      _link.close();
    } else {
      _letGo();
    }
    b.close();
  }
}

enum _Chunk { size, data, gap, trailer }

/// Gets something small, such as a feed or what a tracker says, following redirects.
Future<({int code, Headers headers, Uint8List body, Uri at})> fetch(
  Network net,
  Uri from, {
  Map<String, String> headers = const {},
  int most = 8 << 20,
  Duration timeout = const Duration(seconds: 30),
}) async {
  final end = Stopwatch()..start();
  Duration left() => timeout - end.elapsed;
  for (var hop = 0; hop < 10; hop++) {
    if (left().isNegative) throw const SocketException('No answer in time');
    final line = await HttpLine.open(net, from, timeout: left());
    final late = Timer(left(), line.close);
    try {
      final a = await line.send('GET', from, {
        'User-Agent': userAgent,
        'Accept': '*/*',
        'Accept-Encoding': 'gzip',
        'Connection': 'close',
        ...headers,
      }, timeout: left());
      final to = a.headers['location'];
      if (const {301, 302, 303, 307, 308}.contains(a.code) && to != null) {
        final next = from.resolve(to);
        if (next.scheme != 'http' && next.scheme != 'https') {
          throw HttpProblem('Sent on to $next, which is not a web address');
        }
        from = next;
        continue;
      }
      final b = BytesBuilder(copy: false);
      await for (final d in a.body) {
        b.add(d);
        if (b.length > most) throw const HttpProblem('The answer is too long');
      }
      var body = b.takeBytes();
      if ((a.headers['content-encoding'] ?? '').contains('gzip')) body = _unzip(body, most);
      return (code: a.code, headers: a.headers, body: body, at: from);
    } finally {
      late.cancel();
      line.close();
    }
  }
  throw const HttpProblem('Sent from one address to the next without end');
}

/// A few kilobytes can unpack to gigabytes, so this stops at [most].
Uint8List _unzip(Uint8List b, int most) {
  final out = BytesBuilder(copy: false);
  final f = RawZLibFilter.inflateFilter()..process(b, 0, b.length);
  for (List<int>? d; (d = f.processed(end: false)) != null;) {
    out.add(d!);
    if (out.length > most) throw const HttpProblem('The answer is too long');
  }
  return out.takeBytes();
}

const userAgent = 'OpenFetch/0.1';
