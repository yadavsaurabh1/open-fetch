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

import '../files/disk.dart';
import '../files/names.dart';
import 'bits.dart';
import 'metainfo.dart';
import 'sha1.dart';

class _Slot {
  final TorrentFile file;
  final String path;
  bool finished = false;
  Future<RandomAccessFile>? open;
  Future<void> turn = Future.value();
  _Slot(this.file, this.path);
  String get current => finished ? path : '$path.part';
}

/// The files of a torrent. Unfinished ones end in ".part" and have their full size from the start.
class TorrentStorage {
  final TorrentInfo info;
  final String dir;
  final List<_Slot> _files;

  TorrentStorage(this.info, this.dir) : _files = _lay(info, dir) {
    for (final f in _files) {
      f.finished = File(f.path).existsSync();
    }
  }

  static List<_Slot> _lay(TorrentInfo info, String dir) {
    final seen = <String>{};
    return [
      for (final f in info.files)
        () {
          final parts = [for (final p in f.path) cleanName(p)];
          final (base, end) = splitName(parts.last);
          // names that only differ in what was cleaned, or in case, must not share a file
          for (var i = 1; !f.padding && !seen.add(parts.join('/').toLowerCase()); i++) {
            parts.last = '$base ($i)$end';
          }
          return _Slot(f, [dir, ...parts].join(Platform.pathSeparator));
        }(),
    ];
  }

  String pathOf(int file) => _files[file].path;
  bool finished(int file) => _files[file].finished;
  bool exists(int file) => File(_files[file].current).existsSync();

  /// Whether a file has the size it should have. One that was cut short can't be trusted.
  bool whole(int file) {
    final f = _files[file];
    try {
      return f.file.padding || File(f.current).lengthSync() == f.file.size;
    } on FileSystemException {
      return false;
    }
  }

  /// Which pieces hold a part of a file, first and one past the last.
  (int, int) piecesOf(int file) {
    final f = info.files[file];
    if (f.size == 0) return (0, 0);
    return (f.offset ~/ info.pieceSize, (f.offset + f.size - 1) ~/ info.pieceSize + 1);
  }

  /// Makes a file at its full size. Returns false when it is there already.
  bool create(int file) {
    final f = _files[file];
    if (f.file.padding || exists(file)) return false;
    createFull(f.current, f.file.size);
    return true;
  }

  Iterable<(_Slot, int, int, int)> _spread(int at, int length) sync* {
    var low = 0, high = _files.length;
    while (low < high) {
      final mid = (low + high) >> 1;
      final f = _files[mid].file;
      f.offset + f.size <= at ? low = mid + 1 : high = mid;
    }
    for (var done = 0; done < length; low++) {
      final f = _files[low];
      final inside = at + done - f.file.offset;
      final n = (f.file.size - inside).clamp(0, length - done);
      if (n > 0) yield (f, inside, done, n);
      done += n;
    }
  }

  /// How many files are held open at once. Systems allow a program a few hundred, sockets included.
  static const mostOpen = 40;
  final _used = <_Slot>[];

  int get open => _files.where((f) => f.open != null).length;

  /// Files are used by one caller at a time, since each has a single position.
  Future<T> _use<T>(_Slot f, Future<T> Function(RandomAccessFile) what) {
    _used
      ..remove(f)
      ..add(f);
    while (_used.length > mostOpen) {
      _shut(_used.removeAt(0));
    }
    final out = f.turn.then((_) async => what(await (f.open ??= _open(f))));
    f.turn = out.then((_) {}, onError: (_) => f.open = null);
    return out;
  }

  Future<RandomAccessFile> _open(_Slot f) async {
    if (f.finished) return File(f.path).open();
    // a file that was not chosen still gets the ends of its neighbours' pieces, and its folder may not be there
    final part = File(f.current);
    await part.parent.create(recursive: true);
    return part.open(mode: FileMode.append);
  }

  void _shut(_Slot f) {
    f.turn = f.turn.then((_) async {
      final o = f.open;
      f.open = null;
      try {
        await (await o)?.close();
      } on FileSystemException {
        // it is closed or was never open
      }
    });
  }

  Future<void> write(int piece, int begin, Uint8List data) async {
    for (final (f, at, from, n) in _spread(piece * info.pieceSize + begin, data.length)) {
      if (f.file.padding || f.finished) continue;
      await _use(f, (o) async {
        await o.setPosition(at);
        await o.writeFrom(data, from, from + n);
      });
    }
  }

  /// Null when a part of it isn't on the disk.
  Future<Uint8List?> read(int piece, int begin, int length) async {
    final out = Uint8List(length);
    for (final (f, at, from, n) in _spread(piece * info.pieceSize + begin, length)) {
      if (f.file.padding) continue;
      if (f.open == null && !File(f.current).existsSync()) return null;
      final got = await _use(f, (o) async {
        await o.setPosition(at);
        return o.readInto(out, from, from + n);
      });
      if (got != n) return null;
    }
    return out;
  }

  Future<bool> check(int piece) async {
    final data = await read(piece, 0, info.sizeOf(piece));
    if (data == null) return false;
    final got = sha1(data), want = info.hashOf(piece);
    for (var i = 0; i < 20; i++) {
      if (got[i] != want[i]) return false;
    }
    return true;
  }

  /// A file that had its final name but turns out to have holes goes back to being unfinished,
  /// at its full size, so that the holes can be filled.
  Future<void> reopen(Bits have) async {
    for (var i = 0; i < _files.length; i++) {
      final f = _files[i];
      if (f.file.padding || f.file.size == 0) continue;
      final (from, to) = piecesOf(i);
      if (!Iterable.generate(to - from, (k) => from + k).any((p) => !have[p])) continue;
      final done = f.turn.then((_) async {
        final o = await f.open;
        f.open = null;
        await o?.close();
        if (f.finished) {
          await renameFile(f.path, '${f.path}.part');
          f.finished = false;
        }
        final part = File(f.current);
        if (part.existsSync() && part.lengthSync() != f.file.size) {
          final w = await part.open(mode: FileMode.append);
          try {
            await w.truncate(f.file.size);
          } finally {
            await w.close();
          }
        }
      });
      f.turn = done.then((_) {}, onError: (_) {});
      await done;
    }
  }

  /// Gives files their final name once all of their pieces are there. Returns which ones got it.
  Future<List<int>> settle(Bits have) async {
    final out = <int>[];
    for (var i = 0; i < _files.length; i++) {
      final f = _files[i];
      if (f.finished || f.file.padding) continue;
      final (from, to) = piecesOf(i);
      if (Iterable.generate(to - from, (k) => from + k).any((p) => !have[p])) continue;
      if (f.file.size == 0 && !exists(i)) create(i);
      if (!exists(i)) continue;
      final done = f.turn.then((_) async {
        // two pieces that end together both come here, and the second finds it done
        if (f.finished) return false;
        final o = await f.open;
        f.open = null;
        await o?.flush();
        await o?.close();
        await renameFile(f.current, f.path);
        return f.finished = true;
      });
      f.turn = done.then((_) {}, onError: (_) {});
      if (await done) out.add(i);
    }
    return out;
  }

  Future<void> flush() => Future.wait([
    for (final f in _files)
      if (f.open != null && !f.finished) _use(f, (o) => o.flush()),
  ]);

  Future<void> close() async {
    for (final f in _files) {
      await f.turn;
      final o = f.open;
      f.open = null;
      await (await o)?.close();
    }
  }

  /// Takes every file that is here to the same place below [to]. Empty folders left behind go.
  Future<void> move(String to) async {
    await close();
    final folders = <String>{};
    for (final f in _files) {
      final at = f.current;
      if (!File(at).existsSync()) continue;
      await moveFile(at, '$to${at.substring(dir.length)}');
      for (var d = File(f.path).parent.path; d.length > dir.length; d = Directory(d).parent.path) {
        folders.add(d);
      }
    }
    for (final d in folders.toList()..sort((a, b) => b.length.compareTo(a.length))) {
      final o = Directory(d);
      if (o.existsSync() && o.listSync().isEmpty) o.deleteSync();
    }
  }

  /// Deletes what belongs to the torrent. Folders only go when nothing else is in them.
  Future<void> delete() async {
    await close();
    final folders = <String>{};
    for (final f in _files) {
      for (final p in [f.path, '${f.path}.part']) {
        if (File(p).existsSync()) File(p).deleteSync();
      }
      for (var d = File(f.path).parent.path; d.length > dir.length; d = Directory(d).parent.path) {
        folders.add(d);
      }
    }
    for (final d in folders.toList()..sort((a, b) => b.length.compareTo(a.length))) {
      final o = Directory(d);
      if (o.existsSync() && o.listSync().isEmpty) o.deleteSync();
    }
  }
}
