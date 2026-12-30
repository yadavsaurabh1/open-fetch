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
import 'dart:collection';

/// Datagrams a socket did not take at once. Windows lets a socket send one at a time: until that one
/// has left, a moment later, Dart's send answers 0 and the packet is gone. Here it waits for its turn
/// and leaves in order.
class Outbox {
  Outbox({this.room = 512});

  /// How many may wait. One more than that is lost, as UDP allows.
  final int room;
  final _waiting = Queue<int Function()>();
  Timer? _timer;
  final _refused = Stopwatch();
  bool _closed = false;

  int get waiting => _waiting.length;

  /// [send] says how many bytes left: 0 when the socket does not take it now, less than that when
  /// there is no point in trying again. False when nothing was sent and nothing is kept.
  bool add(int Function() send) {
    if (_closed) return false;
    if (_waiting.isEmpty) {
      final n = _try(send);
      if (n != 0) return n > 0;
    } else if (_waiting.length >= room) {
      return false;
    }
    _waiting.add(send);
    _timer ??= Timer(Duration.zero, _go);
    return true;
  }

  static int _try(int Function() send) {
    try {
      return send();
    } on Object {
      return -1;
    }
  }

  void _go() {
    _timer = null;
    while (_waiting.isNotEmpty) {
      if (_try(_waiting.first) == 0) {
        // Windows is free again within the blink it takes to come back here. A full buffer needs
        // longer, and a socket that takes nothing for a quarter of a second is not going to.
        _refused.start();
        final ms = _refused.elapsedMilliseconds;
        if (ms > 250) return clear();
        _timer = Timer(ms < 5 ? Duration.zero : const Duration(milliseconds: 1), _go);
        return;
      }
      _waiting.removeFirst();
      _refused
        ..stop()
        ..reset();
    }
  }

  void clear() {
    _timer?.cancel();
    _timer = null;
    _waiting.clear();
    _refused
      ..stop()
      ..reset();
  }

  void close() {
    _closed = true;
    clear();
  }
}
