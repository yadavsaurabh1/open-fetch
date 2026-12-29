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
//
//    The way updates are listed and signed is the one of OpenAir, by the same author.

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import '../files/disk.dart';
import '../files/ed25519.dart';
import '../files/hash.dart';

/// Whether version [a] is newer than [b], for versions like 1.0.10.
bool isNewer(String a, String b) {
  List<int> parts(String v) => [for (final p in v.split(RegExp(r'[.+-]'))) int.tryParse(p) ?? 0];
  final x = parts(a), y = parts(b);
  for (var i = 0; i < x.length || i < y.length; i++) {
    final d = (i < x.length ? x[i] : 0) - (i < y.length ? y[i] : 0);
    if (d != 0) return d > 0;
  }
  return false;
}

class UpdateProblem implements Exception {
  final String text;
  const UpdateProblem(this.text);
  @override
  String toString() => text;
}

typedef Getter = Future<Uint8List> Function(String link, {int most, Duration timeout});

/// Updates come from the GitHub release. Each release carries latest.json, which lists every package
/// with its size and SHA-256, and latest.json.sig, the signature the release run made for that list.
/// Nothing is kept unless the signature fits the key below, so a package that someone swapped on the
/// way is never installed.
class Updates {
  static const releases = 'https://github.com/yadavsaurabh1/open-fetch/releases';
  static const publicKey = 'aja/yhUUkgNg9ZgYr2iSeq0vjU6K4+FES13x+u+GK00=';

  /// Where packages are kept until they are installed.
  final String dir;
  final Getter get;

  /// Another place to ask and another key, for tests.
  String source, key;
  Updates(this.dir, this.get, {this.source = releases, this.key = publicKey});

  Map<String, Object?>? latest;
  Future<String>? _fetching;

  String _link(String? version, String name) =>
      version == null ? '$source/latest/download/$name' : '$source/download/v$version/$name';

  static final _plain = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._+-]*$');

  /// The signed list of a release, the newest one when [version] is null.
  Future<Map<String, Object?>> list([String? version]) async {
    final body = await get(_link(version, 'latest.json'), most: 1 << 16, timeout: const Duration(seconds: 30));
    final sig = await get(_link(version, 'latest.json.sig'), most: 1024, timeout: const Duration(seconds: 30));
    final k = base64.decode(key);
    if (!await Isolate.run(() => ed25519Verify(k, body, sig))) {
      throw const UpdateProblem('The list of updates is not signed by OpenFetch');
    }
    final Object? m;
    try {
      m = jsonDecode(utf8.decode(body));
    } on FormatException {
      throw const UpdateProblem('The list of updates cannot be read');
    }
    if (m is! Map<String, Object?> || m['version'] is! String || !_plain.hasMatch(m['version'] as String)) {
      throw const UpdateProblem('The list of updates cannot be read');
    }
    if (version != null && m['version'] != version) {
      throw UpdateProblem('Asked for $version and got ${m['version']}');
    }
    return m;
  }

  /// Looks for the newest release. Says its version and how big each kind of package is.
  Future<Map<String, Object?>> check() async {
    final m = latest = await list();
    _sweep('${m['version']}');
    final files = m['files'];
    return {
      'version': m['version'],
      'sizes': {
        if (files is Map)
          for (final e in files.entries)
            if (e.value is Map && e.value['size'] is int) '${e.key}': e.value['size'],
      },
    };
  }

  /// Fetches the [kind] package of the newest release and says where it is. It is only kept when its
  /// size and SHA-256 are the ones in the signed list.
  Future<String> fetch(String kind) => _fetching ??= _fetch(kind).whenComplete(() => _fetching = null);

  Future<String> _fetch(String kind) async {
    // asked again first: the list from the last look may be hours old
    Map<String, Object?> m;
    try {
      m = latest = await list();
    } catch (_) {
      m = latest ?? (throw const UpdateProblem('The list of updates could not be reached'));
    }
    final version = m['version'] as String, files = m['files'];
    final f = files is Map ? files[kind] : null;
    if (f is! Map || f['name'] is! String || f['size'] is! int || f['sha256'] is! String) {
      throw UpdateProblem('OpenFetch $version has no package for this system ($kind)');
    }
    final name = f['name'] as String, size = f['size'] as int, sum = (f['sha256'] as String).toLowerCase();
    if (!_plain.hasMatch(name)) throw UpdateProblem('The list of updates names a file that cannot be kept: $name');
    if (size <= 0 || size > 1 << 30) throw const UpdateProblem('The list of updates gives a size that cannot be right');
    final folder = Directory('$dir${Platform.pathSeparator}$version')..createSync(recursive: true);
    final out = File('${folder.path}${Platform.pathSeparator}$name');
    if (out.existsSync() && out.lengthSync() == size && await hashFile(out.path, 'sha256') == sum) return out.path;

    final free = freeSpace(folder.path);
    if (free != null && free < size * 2) {
      throw const UpdateProblem('There is not enough room on the disk for the update');
    }
    final body = await get(_link(version, name), most: size, timeout: const Duration(minutes: 15));
    final part = File('${out.path}.part');
    try {
      await part.writeAsBytes(body, flush: true);
      if (body.length != size || await hashFile(part.path, 'sha256') != sum) {
        throw UpdateProblem('$name is not the file OpenFetch $version was released with. Nothing was kept.');
      }
      if (out.existsSync()) out.deleteSync();
      await renameFile(part.path, out.path);
    } finally {
      if (part.existsSync()) part.deleteSync();
    }
    return out.path;
  }

  /// Packages of other versions than [keep] are of no use any more.
  void _sweep(String keep) {
    try {
      for (final d in Directory(dir).listSync()) {
        if (d.path.split(Platform.pathSeparator).last != keep) d.deleteSync(recursive: true);
      }
    } on FileSystemException {
      // nothing there yet, or in use: the next look tries again
    }
  }
}
