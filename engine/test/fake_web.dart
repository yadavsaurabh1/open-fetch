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

/// What a file of the fake server contains at each place, so that any part can be checked.
Uint8List content(int from, int to, [int seed = 0]) {
  final b = Uint8List(to - from);
  for (var i = 0; i < b.length; i++) {
    final x = (from + i) * 2654435761 + seed * 40503;
    b[i] = (x >> 11) ^ (x >> 23) ^ x;
  }
  return b;
}

class Asked {
  final String path;
  final int? from, to;
  final Map<String, String> headers;
  Asked(this.path, this.from, this.to, this.headers);
  @override
  String toString() => '$path $from-$to';
}

/// A web server that can be made to fail in the ways real ones do.
class FakeWeb {
  final HttpServer _s;
  int size, seed;

  /// Bytes per second for each connection, connections at a time, where to hang up and how often,
  /// and how many answers stop dead half way.
  int speed = 0, most = 0, dropAt = 0, drops = 0, hang = 0, status = 0;
  bool noParts = false, liar = false, noSize = false;
  String? etag, modified, disposition, type, needs;
  String? Function(HttpRequest r)? redirect;
  final asked = <Asked>[];
  int open = 0, peak = 0, sent = 0;
  final _sockets = <Socket>{};

  FakeWeb._(this._s, this.size, this.seed) {
    _s.listen(_serve);
  }
  static Future<FakeWeb> start(int size, {int seed = 0}) async =>
      FakeWeb._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0), size, seed);

  String get url => 'http://127.0.0.1:${_s.port}/files/data.bin';
  int get port => _s.port;
  Future<void> stop() async {
    await _s.close(force: true);
    for (final s in _sockets.toList()) {
      s.destroy();
    }
  }

  Future<void> _serve(HttpRequest r) async {
    final m = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(r.headers.value('range') ?? '');
    final headers = <String, String>{};
    r.headers.forEach((k, v) => headers[k] = v.join(', '));
    var from = m == null ? null : int.parse(m[1]!), to = m == null || m[2]!.isEmpty ? null : int.parse(m[2]!) + 1;
    asked.add(Asked(r.uri.path, from, to, headers));
    final s = await r.response.detachSocket(writeHeaders: false);
    _sockets.add(s);
    var left = false, counted = false;
    void gone() {
      left = true;
      if (counted) open--;
      counted = false;
    }

    s.listen((_) {}, onError: (_) => gone(), onDone: gone);
    unawaited(
      s.done.catchError((_) {}).whenComplete(() {
        gone();
        _sockets.remove(s);
      }),
    );
    void head(int code, Map<String, String> h) => s.add(
      'HTTP/1.1 $code X\r\n${h.entries.map((e) => '${e.key}: ${e.value}\r\n').join()}Connection: close\r\n\r\n'
          .codeUnits,
    );
    Future<void> end() async {
      try {
        await s.flush();
        await s.close();
      } catch (_) {
        // the client left first
      }
    }

    final to2 = redirect?.call(r);
    if (to2 != null) {
      head(302, {'Location': to2, 'Content-Length': '0'});
      return end();
    }
    if (needs != null && !headers.values.any((v) => v.contains(needs!))) {
      head(401, {'Content-Length': '0'});
      return end();
    }
    if (status != 0) {
      head(status, {'Content-Length': '0'});
      return end();
    }
    if (most > 0 && open >= most) {
      head(503, {'Content-Length': '0', 'Retry-After': '1'});
      return end();
    }
    if (from != null && from >= size) {
      head(416, {'Content-Range': 'bytes */$size', 'Content-Length': '0'});
      return end();
    }
    final parts = from != null && !noParts && !(liar && from > 0);
    if (!parts) (from, to) = (0, size);
    to = (to ?? size).clamp(0, size);
    final common = {
      'ETag': ?etag,
      'Last-Modified': ?modified,
      'Content-Disposition': ?disposition,
      'Content-Type': type ?? 'application/octet-stream',
      if (!noParts) 'Accept-Ranges': 'bytes',
    };
    if (parts) {
      head(206, {...common, 'Content-Range': 'bytes $from-${to - 1}/$size', 'Content-Length': '${to - from}'});
    } else {
      head(200, {...common, if (!noSize) 'Content-Length': '$size'});
    }
    open++;
    counted = true;
    if (open > peak) peak = open;
    try {
      var gone = 0;
      final stopAt = hang > 0 ? (to - from) ~/ 2 : -1;
      if (hang > 0) hang--;
      for (var at = from; at < to;) {
        final n = (to - at).clamp(0, speed > 0 ? (speed ~/ 20).clamp(1, 65536) : 65536);
        if (left) {
          s.destroy();
          return;
        }
        if (drops > 0 && sent + n > dropAt && dropAt > 0 || status != 0) {
          if (drops > 0) drops--;
          s.destroy();
          return;
        }
        if (stopAt >= 0 && gone >= stopAt) {
          await Future<void>.delayed(const Duration(seconds: 30));
          s.destroy();
          return;
        }
        s.add(content(at, at + n, seed));
        at += n;
        gone += n;
        sent += n;
        if (speed > 0) {
          await s.flush();
          await Future<void>.delayed(const Duration(milliseconds: 50));
        } else if (gone % (1 << 20) < n) {
          await s.flush();
        }
      }
      await end();
    } catch (_) {
      s.destroy();
    } finally {
      gone();
    }
  }
}
