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

/// Another torrent client, so that our own mistakes can't cancel each other out.
class Partner {
  static final path = File('../go_partner/.bin/partner').absolute.path;
  static bool get missing => !File(path).existsSync();

  final Process _p;
  final Map<String, dynamic> first;
  final Stream<Map<String, dynamic>> more;
  Partner._(this._p, this.first, this.more);

  int get port => first['port'] as int;
  String get hash => first['hash'] as String;
  Uint8List get hashBytes =>
      Uint8List.fromList([for (var i = 0; i < 40; i += 2) int.parse(hash.substring(i, i + 2), radix: 16)]);
  Uint8List get torrent => base64.decode(first['torrent'] as String);
  String get magnet => 'magnet:?xt=urn:btih:$hash&x.pe=127.0.0.1:$port';

  static Future<Partner> start(List<String> args) async {
    final p = await Process.start(path, args);
    p.stderr.transform(utf8.decoder).listen((_) {});
    final lines = p.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .map((l) => jsonDecode(l) as Map<String, dynamic>)
        .asBroadcastStream();
    final first = await lines.first.timeout(const Duration(seconds: 20));
    if (first['error'] != null) throw StateError('${first['error']}');
    return Partner._(p, first, lines);
  }

  Future<void> stop() async {
    await _p.stdin.close();
    await _p.exitCode.timeout(
      const Duration(seconds: 5),
      onTimeout: () {
        _p.kill(ProcessSignal.sigkill);
        return -1;
      },
    );
  }
}

/// Fills [dir] with files that have nothing in common, and returns them by path.
Map<String, Uint8List> makeFiles(Directory dir, Map<String, int> sizes, {int seed = 1}) {
  final r = Random(seed);
  return sizes.map((name, size) {
    final b = Uint8List(size);
    final words = Uint32List.sublistView(b, 0, size & ~3);
    for (var i = 0; i < words.length; i++) {
      words[i] = r.nextInt(1 << 32);
    }
    File('${dir.path}/$name')
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(b);
    return MapEntry(name, b);
  });
}

bool equal(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

Future<void> until(String what, bool Function() ok, {int seconds = 20, String Function()? why}) async {
  final w = Stopwatch()..start();
  while (!ok()) {
    if (w.elapsed.inSeconds >= seconds) throw TimeoutException('$what never happened. ${why?.call() ?? ''}');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}
