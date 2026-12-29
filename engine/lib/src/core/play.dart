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

import '../torrent/client.dart';

const _types = {
  'mp4': 'video/mp4',
  'm4v': 'video/mp4',
  'mkv': 'video/x-matroska',
  'webm': 'video/webm',
  'avi': 'video/x-msvideo',
  'mov': 'video/quicktime',
  'ts': 'video/mp2t',
  'mp3': 'audio/mpeg',
  'flac': 'audio/flac',
  'm4a': 'audio/mp4',
  'ogg': 'audio/ogg',
  'opus': 'audio/ogg',
  'wav': 'audio/wav',
  'srt': 'application/x-subrip',
  'pdf': 'application/pdf',
  'jpg': 'image/jpeg',
  'png': 'image/png',
};

/// Hands torrent files to a player on this machine while they are still coming in. A player asks
/// for the part it wants and that part is fetched first.
class PlayServer {
  final HttpServer _server;
  final String _key;
  final Torrent? Function(String id) _find;
  PlayServer._(this._server, this._key, this._find) {
    _server.listen(_serve, onError: (_) {});
  }

  /// Only this machine can reach it, and only with the key in the address.
  static Future<PlayServer> start(Torrent? Function(String id) find, String key) async =>
      PlayServer._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0), key, find);

  String urlOf(String id, int file, String name) =>
      'http://127.0.0.1:${_server.port}/$_key/$id/$file/${Uri.encodeComponent(name)}';
  Future<void> close() => _server.close(force: true);

  Future<void> _serve(HttpRequest r) async {
    final out = r.response;
    Future<void> refuse(int code) async {
      out.statusCode = code;
      await out.close();
    }

    try {
      final p = r.uri.pathSegments;
      if (p.length < 3 || p[0] != _key) return await refuse(HttpStatus.notFound);
      if (r.method != 'GET' && r.method != 'HEAD') return await refuse(HttpStatus.methodNotAllowed);
      final t = _find(p[1]), n = int.tryParse(p[2]), info = t?.info;
      if (t == null || info == null || n == null || n < 0 || n >= info.files.length) {
        return await refuse(HttpStatus.notFound);
      }
      final f = info.files[n], name = f.path.last;
      var from = 0, to = f.size;
      final m = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(r.headers.value('range') ?? '');
      final part = m != null && (m[1]!.isNotEmpty || m[2]!.isNotEmpty);
      if (part) {
        if (m[1]!.isEmpty) {
          from = (f.size - int.parse(m[2]!)).clamp(0, f.size);
        } else {
          from = int.parse(m[1]!);
          if (m[2]!.isNotEmpty) to = (int.parse(m[2]!) + 1).clamp(0, f.size);
        }
        if (from >= to) {
          out.headers.set('Content-Range', 'bytes */${f.size}');
          return await refuse(HttpStatus.requestedRangeNotSatisfiable);
        }
      }
      out
        ..statusCode = part ? HttpStatus.partialContent : HttpStatus.ok
        ..headers.set('Accept-Ranges', 'bytes')
        ..headers.set(
          'Content-Type',
          _types[name.substring(name.lastIndexOf('.') + 1).toLowerCase()] ?? 'application/octet-stream',
        )
        ..headers.set('Content-Length', to - from);
      if (part) out.headers.set('Content-Range', 'bytes $from-${to - 1}/${f.size}');
      if (r.method == 'HEAD') return await out.close();
      await out.addStream(t.read(n, start: from, end: to));
      await out.close();
    } catch (_) {
      // the player went away, or the torrent was stopped: either way this answer is over
      try {
        if (out.headers.contentLength < 0) out.statusCode = HttpStatus.serviceUnavailable;
        await out.close();
      } catch (_) {
        // gone already
      }
    }
  }
}
