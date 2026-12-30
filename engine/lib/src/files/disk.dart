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

import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

final _c = Platform.isWindows ? DynamicLibrary.open('kernel32.dll') : DynamicLibrary.process();

const _noRoom = {28, 69, 122, 112, 39}; // ENOSPC, EDQUOT on macOS and Linux, two from Windows

/// A disk error in words that name the file and what the system said about it.
String diskProblem(FileSystemException e) {
  if (isDiskFull(e)) return 'The disk is full';
  final name = (e.path ?? '').split(RegExp(r'[/\\]')).last;
  final why = (e.osError?.message ?? '').trim().replaceFirst(RegExp(r'\.$'), '');
  return [
    '${e.message}${name.isEmpty ? '' : ': $name'}',
    if (why.isNotEmpty) '$why (${e.osError!.errorCode})',
  ].join(', ');
}

bool isDiskFull(Object e) => e is FileSystemException && _full(e.osError?.errorCode);

bool _full(int? code) =>
    code != null &&
    _noRoom.contains(code) &&
    (Platform.isWindows ? code == 112 || code == 39 : code == 28 || code == (Platform.isMacOS ? 69 : 122));

/// Free bytes where [dir] is, or null when the system won't say.
int? freeSpace(String dir) {
  while (!Directory(dir).existsSync()) {
    final up = Directory(dir).parent.path;
    if (up == dir) return null;
    dir = up;
  }
  return using((a) {
    try {
      if (Platform.isWindows) {
        final free = a<Uint64>();
        final f = _c
            .lookupFunction<
              Int32 Function(Pointer<Utf16>, Pointer<Uint64>, Pointer<Void>, Pointer<Void>),
              int Function(Pointer<Utf16>, Pointer<Uint64>, Pointer<Void>, Pointer<Void>)
            >('GetDiskFreeSpaceExW');
        return f(dir.toNativeUtf16(allocator: a), free, nullptr, nullptr) == 0 ? null : free.value;
      }
      final b = a<Uint8>(512);
      final f = _c
          .lookupFunction<Int32 Function(Pointer<Utf8>, Pointer<Uint8>), int Function(Pointer<Utf8>, Pointer<Uint8>)>(
            'statvfs',
          );
      if (f(dir.toNativeUtf8(allocator: a), b) != 0) return null;
      final v = ByteData.sublistView(b.asTypedList(512));
      final unit = v.getUint64(8, Endian.host);
      // f_bavail is a 32-bit field on macOS and a 64-bit one on Linux and Android
      return unit * (Platform.isMacOS ? v.getUint32(24, Endian.host) : v.getUint64(32, Endian.host));
    } on ArgumentError {
      return null;
    }
  });
}

/// Makes a new file at its full size, taking the room on the disk where the system can.
/// Fails when the file is there already.
void createFull(String path, int size) {
  final file = File(path)..parent.createSync(recursive: true);
  file.createSync(exclusive: true);
  try {
    _reserve(path, size);
    final f = file.openSync(mode: FileMode.append);
    try {
      if (f.lengthSync() != size) f.truncateSync(size);
    } finally {
      f.closeSync();
    }
  } catch (_) {
    file.deleteSync();
    rethrow;
  }
}

/// [createFull] off to the side, for files big enough that making them would hold everything up.
/// It stands here on its own so that only the path and the size travel to the other isolate.
Future<void> createFullAside(String path, int size) => Isolate.run(() => createFull(path, size));

void _reserve(String path, int size) {
  if (size == 0) return;
  Never full() =>
      throw FileSystemException('No room', path, OSError('The disk is full', Platform.isWindows ? 112 : 28));
  using((a) {
    try {
      if (Platform.isWindows) {
        // a sparse file takes no room yet, so nothing here would notice that it cannot fit
        final free = freeSpace(File(path).parent.path);
        if (free != null && free < size) full();
        return _sparse(path, a);
      }
      final open = _c
          .lookupFunction<
            Int32 Function(Pointer<Utf8>, Int32, VarArgs<(Int32,)>),
            int Function(Pointer<Utf8>, int, int)
          >('open');
      final close = _c.lookupFunction<Int32 Function(Int32), int Function(int)>('close');
      final fd = open(path.toNativeUtf8(allocator: a), 2, 0);
      if (fd < 0) return;
      try {
        if (Platform.isMacOS) {
          final before = freeSpace(File(path).parent.path);
          final want = a<Uint8>(32);
          ByteData.sublistView(want.asTypedList(32))
            ..setUint32(0, 4, Endian.host) // F_ALLOCATEALL
            ..setInt32(4, 3, Endian.host) // F_PEOFPOSMODE
            ..setInt64(16, size, Endian.host);
          final fcntl = _c
              .lookupFunction<
                Int32 Function(Int32, Int32, VarArgs<(Pointer<Uint8>,)>),
                int Function(int, int, Pointer<Uint8>)
              >('fcntl');
          if (fcntl(fd, 42, want) != 0 && before != null && before < size) full();
        } else {
          final f = _c.lookupFunction<Int32 Function(Int32, Int64, Int64), int Function(int, int, int)>(
            'posix_fallocate64',
          );
          if (f(fd, 0, size) == 28) full();
        }
      } finally {
        close(fd);
      }
    } on ArgumentError {
      // the file is still made at full size, only without its room taken
    }
  });
}

/// Without this, the first write near the end of a big file makes Windows fill everything before it
/// with zeroes, which can take minutes. File systems that don't know the flag ignore it.
void _sparse(String path, Allocator a) {
  final create = _c
      .lookupFunction<
        IntPtr Function(Pointer<Utf16>, Uint32, Uint32, Pointer<Void>, Uint32, Uint32, IntPtr),
        int Function(Pointer<Utf16>, int, int, Pointer<Void>, int, int, int)
      >('CreateFileW');
  final control = _c
      .lookupFunction<
        Int32 Function(IntPtr, Uint32, Pointer<Void>, Uint32, Pointer<Void>, Uint32, Pointer<Uint32>, Pointer<Void>),
        int Function(int, int, Pointer<Void>, int, Pointer<Void>, int, Pointer<Uint32>, Pointer<Void>)
      >('DeviceIoControl');
  final close = _c.lookupFunction<Int32 Function(IntPtr), int Function(int)>('CloseHandle');
  final h = create(path.toNativeUtf16(allocator: a), 0x40000000, 3, nullptr, 3, 0, 0);
  if (h == -1) return;
  control(h, 0x900c4, nullptr, 0, nullptr, 0, a<Uint32>(), nullptr);
  close(h);
}

/// Gives a file another name in the same place. On Windows a file that something else is looking at,
/// a virus scanner right after the last write for one, cannot be renamed, so it is tried for a while.
Future<void> renameFile(String from, String to) async {
  for (var tries = 0; ; tries++) {
    try {
      await File(from).rename(to);
      return;
    } on FileSystemException catch (e) {
      final code = e.osError?.errorCode;
      if (!Platform.isWindows || tries >= 20 || code != 32 && code != 5) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }
}

/// Moves a file, also to another disk, where it has to be copied first.
Future<void> moveFile(String from, String to) async {
  if (from == to) return;
  Directory(File(to).parent.path).createSync(recursive: true);
  try {
    await renameFile(from, to);
  } on FileSystemException {
    try {
      await File(from).copy(to);
    } on FileSystemException {
      try {
        File(to).deleteSync();
      } on FileSystemException {
        // nothing was written
      }
      rethrow;
    }
    await File(from).delete();
  }
}
