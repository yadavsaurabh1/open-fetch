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
import 'dart:async';
import 'dart:io';

/// What happened and when, in a file, so that a download that stopped can be explained afterwards.
/// It holds about the last two megabytes: `journal.log` and the one before it, `journal.old.log`.
class Journal {
  static const most = 1 << 20;
  final File _file, _old;
  final _waiting = StringBuffer();
  Timer? _timer;
  DateTime Function() clock = DateTime.now;

  Journal(String dir)
    : _file = File('$dir${Platform.pathSeparator}journal.log'),
      _old = File('$dir${Platform.pathSeparator}journal.old.log');

  void note(String text) {
    final t = clock().toIso8601String();
    _waiting.writeln('${t.substring(0, 10)} ${t.substring(11, 19)}  ${text.replaceAll(RegExp(r'[\r\n]+'), ' | ')}');
    _timer ??= Timer(const Duration(seconds: 1), flush);
  }

  void flush() {
    _timer?.cancel();
    _timer = null;
    if (_waiting.isEmpty) return;
    try {
      if (_file.existsSync() && _file.lengthSync() > most) {
        if (_old.existsSync()) _old.deleteSync();
        _file.renameSync(_old.path);
      }
      _file.writeAsStringSync(_waiting.toString(), mode: FileMode.append);
      _waiting.clear();
    } on FileSystemException {
      // a full or locked disk: the lines wait for the next try, up to a point
      if (_waiting.length > most) _waiting.clear();
    }
  }

  /// Everything that is kept, oldest first.
  String read() {
    flush();
    final out = StringBuffer();
    for (final f in [_old, _file]) {
      try {
        if (f.existsSync()) out.write(String.fromCharCodes(f.readAsBytesSync()));
      } on FileSystemException {
        // then the report is shorter
      }
    }
    return out.toString();
  }
}
