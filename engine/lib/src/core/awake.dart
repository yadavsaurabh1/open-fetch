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
import 'dart:ffi';
import 'dart:io';

/// Keeps the machine from going to sleep while something runs. The screen may still go dark.
/// On Android the app holds a lock of its own instead.
class Awake {
  Process? _holder;
  Timer? _timer;
  bool on = false;

  /// For tests: what is started instead of the system's own program.
  List<String>? command;

  void set(bool want) {
    if (want == on) return;
    on = want;
    want ? _hold() : _release();
  }

  Future<void> _hold() async {
    if (Platform.isWindows && command == null) {
      // ES_SYSTEM_REQUIRED only resets the idle clock, so it is said again every half minute
      final poke = DynamicLibrary.open('kernel32.dll')
          .lookupFunction<Uint32 Function(Uint32), int Function(int)>('SetThreadExecutionState');
      poke(1);
      _timer = Timer.periodic(const Duration(seconds: 30), (_) => poke(1));
      return;
    }
    final c =
        command ??
        (Platform.isMacOS
            ? ['caffeinate', '-i', '-w', '$pid']
            : Platform.isLinux
            ? [
                'systemd-inhibit',
                '--what=sleep:idle',
                '--who=OpenFetch',
                '--why=Downloads are running',
                'sleep',
                'infinity',
              ]
            : null);
    if (c == null) return;
    try {
      final p = await Process.start(c.first, c.sublist(1));
      unawaited(p.stdout.drain<void>().catchError((_) {}));
      unawaited(p.stderr.drain<void>().catchError((_) {}));
      if (on && _holder == null) {
        _holder = p;
      } else {
        p.kill();
      }
    } on ProcessException {
      // then the machine sleeps when it wants to
    }
  }

  void _release() {
    _timer?.cancel();
    _timer = null;
    _holder?.kill();
    _holder = null;
  }
}
