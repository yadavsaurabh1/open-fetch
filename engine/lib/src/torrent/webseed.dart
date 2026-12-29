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

import 'dart:typed_data';

import '../net/http.dart';
import '../net/network.dart';
import '../net/rate.dart';
import 'metainfo.dart';

/// A web server that has the same files (BEP 19). It needs no upload slot and never makes us wait.
class WebSeed {
  final Uri url;
  String state = 'waiting';
  bool retired = false, busy = false;
  int fails = 0, next = 0;
  final down = Meter();
  HttpLine? _line;
  WebSeed(this.url);

  Uri fileUrl(TorrentInfo info, TorrentFile f) {
    final single = info.files.length == 1 && f.path.length == 1;
    if (single && !url.path.endsWith('/')) return url;
    final base = url.path.endsWith('/') ? url.path : '${url.path}/';
    return url.replace(path: base + f.path.map(Uri.encodeComponent).join('/'));
  }

  void close() {
    _line?.close();
    _line = null;
  }

  /// Part of a file. Throws [Gone] when asking again would not help.
  Future<Uint8List> part(Network net, Uri at, int from, int length, int whole, List<Limiter> limits) async {
    for (var hop = 0; hop < 5; hop++) {
      var line = _line;
      if (line == null || !line.usable) line = _line = await HttpLine.open(net, at);
      final a = await line.send('GET', at, {
        'User-Agent': userAgent,
        'Accept': '*/*',
        'Accept-Encoding': 'identity',
        'Range': 'bytes=$from-${from + length - 1}',
      });
      final to = a.headers['location'];
      if (const {301, 302, 303, 307, 308}.contains(a.code) && to != null) {
        close();
        at = at.resolve(to);
        if (at.scheme != 'http' && at.scheme != 'https') throw Gone('Sent on to something that is not a web address');
        continue;
      }
      if (a.code != 206 && !(a.code == 200 && from == 0 && length == whole)) {
        close();
        if (a.code == 200) throw const Gone('This server only gives whole files');
        if (const {429, 500, 502, 503, 504}.contains(a.code)) throw HttpProblem('The server is busy (${a.code})');
        throw Gone('The server does not have this file (${a.code})');
      }
      final out = Uint8List(length);
      var n = 0;
      try {
        await for (final b in a.body) {
          if (n + b.length > length) throw const Gone('The server sent more than was asked for');
          out.setAll(n, b);
          n += b.length;
          down.add(b.length);
          for (final l in limits) {
            await l.take(b.length);
          }
        }
      } catch (_) {
        close();
        rethrow;
      }
      if (n != length) {
        close();
        throw const HttpProblem('The server hung up in the middle');
      }
      return out;
    }
    throw const Gone('Sent from one address to the next without end');
  }
}

class Gone implements Exception {
  final String text;
  const Gone(this.text);
  @override
  String toString() => text;
}
