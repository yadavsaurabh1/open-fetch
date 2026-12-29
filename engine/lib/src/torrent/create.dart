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

import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'bencode.dart';
import 'sha1.dart';

const _smallest = 1 << 14, _largest = 1 << 24, _chunk = 1 << 20;

/// One run of [makeTorrent]: how far it is, and a way to stop it.
class Making {
  int done = 0, total = 0;
  bool stopped = false;
  void stop() => stopped = true;
}

/// A power of two from 16 kB to 16 MB that gives about 1000 to 2000 pieces.
int pieceSizeFor(int total) {
  var p = _smallest;
  while (p < _largest && total > p * 2000) {
    p <<= 1;
  }
  return p;
}

typedef _Entry = ({List<String> parts, String at, int size});

/// Reads [path] (a file or a folder) and returns the bytes of a torrent file for it.
///
/// Each tracker gets a tier of its own. Throws a [FormatException] with words for the user, or a
/// [StateError] once [making] is stopped.
Future<Uint8List> makeTorrent(
  String path, {
  List<String> trackers = const [],
  List<String> webSeeds = const [],
  bool private = false,
  int pieceSize = 0,
  String comment = '',
  String name = '',
  Making? making,
}) async {
  if (pieceSize != 0 && (pieceSize < _smallest || pieceSize > _largest || pieceSize & (pieceSize - 1) != 0)) {
    throw const FormatException('The piece size must be a power of two from 16 kB to 16 MB');
  }
  final m = making ?? Making();
  void check() {
    if (m.stopped) throw StateError('stopped');
  }

  try {
    final root = _withoutEnd(File(path).absolute.path);
    final files = <_Entry>[];
    final type = await FileSystemEntity.type(root);
    if (type == FileSystemEntityType.directory) {
      await _walk(Directory(root), const [], files, check);
      if (files.isEmpty) throw const FormatException('This folder has no files');
      files.sort((a, b) => _compare(a.parts, b.parts));
    } else if (type == FileSystemEntityType.file) {
      files.add((parts: const [], at: root, size: await File(root).length()));
    } else {
      throw FormatException('There is no file or folder at $path');
    }
    final folder = type == FileSystemEntityType.directory;
    final total = files.fold(0, (n, f) => n + f.size);
    if (total == 0) throw FormatException(folder ? 'Every file in this folder is empty' : 'This file is empty');
    m
      ..done = 0
      ..total = total;

    final size = pieceSize == 0 ? pieceSizeFor(total) : pieceSize;
    final piece = Uint8List(min(size, total)), hashes = BytesBuilder(copy: false);
    var fill = 0;
    for (final f in files) {
      if (f.size == 0) continue;
      final o = await File(f.at).open();
      try {
        for (var left = f.size; left > 0;) {
          check();
          final n = await o.readInto(piece, fill, fill + min(left, min(piece.length - fill, _chunk)));
          if (n <= 0) throw FormatException('${f.at} changed while it was read');
          left -= n;
          fill += n;
          m.done += n;
          if (fill == size) {
            hashes.add(sha1(piece));
            fill = 0;
          }
        }
      } finally {
        await o.close();
      }
    }
    check();
    if (fill > 0) hashes.add(sha1(Uint8List.sublistView(piece, 0, fill)));

    final urls = _clean(trackers), seeds = _clean(webSeeds);
    return Bencode.encode({
      'info': {
        'name': name.isEmpty ? _lastPart(root) : name,
        'piece length': size,
        'pieces': hashes.takeBytes(),
        if (folder)
          'files': [
            for (final f in files) {'length': f.size, 'path': f.parts},
          ]
        else
          'length': total,
        if (private) 'private': 1,
      },
      if (urls.isNotEmpty) 'announce': urls.first,
      if (urls.isNotEmpty)
        'announce-list': [
          for (final u in urls) [u],
        ],
      if (seeds.isNotEmpty) 'url-list': seeds,
      if (comment.isNotEmpty) 'comment': comment,
      'created by': 'OpenFetch',
      'creation date': DateTime.now().millisecondsSinceEpoch ~/ 1000,
    });
  } on FileSystemException catch (e) {
    throw FormatException('Could not read ${e.path ?? path}');
  }
}

Future<void> _walk(Directory dir, List<String> above, List<_Entry> out, void Function() check) async {
  await for (final e in dir.list(followLinks: false)) {
    check();
    final name = e.path.substring(dir.path.length + 1);
    if (e is Directory) {
      await _walk(e, [...above, name], out, check);
    } else if (e is File && !_junk(name)) {
      out.add((parts: [...above, name], at: e.path, size: await e.length()));
    }
  }
}

bool _junk(String name) {
  final n = name.toLowerCase();
  return n == '.ds_store' || n == 'thumbs.db' || n == 'desktop.ini' || n.endsWith('.part');
}

// By code units and not by the system's own order, so every platform makes the same torrent.
int _compare(List<String> a, List<String> b) {
  for (var i = 0; i < a.length && i < b.length; i++) {
    final c = a[i].compareTo(b[i]);
    if (c != 0) return c;
  }
  return a.length - b.length;
}

bool _isSeparator(int c) => c == 0x2f || Platform.isWindows && c == 0x5c;

String _withoutEnd(String path) {
  var end = path.length;
  while (end > 1 && _isSeparator(path.codeUnitAt(end - 1))) {
    end--;
  }
  return path.substring(0, end);
}

String _lastPart(String path) {
  final parts = Uri.file(path).normalizePath().pathSegments.where((s) => s.isNotEmpty);
  return parts.isEmpty ? 'torrent' : parts.last;
}

List<String> _clean(List<String> urls) => {
  for (final u in urls)
    if (u.trim().isNotEmpty) u.trim(),
}.toList();
