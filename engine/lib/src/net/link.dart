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
import 'dart:io';
import 'dart:typed_data';

/// A connection to a peer, whatever carries it.
abstract interface class Link {
  /// Ends when the other side hangs up, with an error when the connection broke.
  Stream<Uint8List> get input;
  void add(Uint8List data);

  /// Done when little enough is waiting to be sent that adding more makes sense.
  Future<void> get ready;
  void close();
  String get kind;
  InternetAddress get remote;
  int get remotePort;
}

class TcpLink implements Link {
  // Dart closes a socket when the system is briefly out of buffers, so it never gets much at once.
  static const _step = 32 << 10, _enough = 128 << 10;

  final RawSocket _s;
  final _in = StreamController<Uint8List>(sync: true);
  final _out = Queue<Uint8List>();
  int _sent = 0, _waiting = 0;
  bool _closed = false;
  Completer<void>? _ready;
  @override
  final InternetAddress remote;
  @override
  final int remotePort;

  /// [events] is what already listens to the socket, if anything does.
  TcpLink(this._s, [StreamSubscription<RawSocketEvent>? events])
    : remote = _s.remoteAddress,
      remotePort = _s.remotePort {
    if (_s is! RawSecureSocket) _s.setOption(SocketOption.tcpNoDelay, true);
    _s.writeEventsEnabled = false;
    if (events == null) {
      _s.listen(_event, onError: _fail, onDone: close, cancelOnError: false);
    } else {
      events
        ..onData(_event)
        ..onError(_fail)
        ..onDone(close);
      _s.readEventsEnabled = true;
    }
    _in
      ..onPause = (() => _closed ? null : _s.readEventsEnabled = false)
      ..onResume = () => _closed ? null : _s.readEventsEnabled = true;
  }

  @override
  String get kind => 'TCP';
  @override
  Stream<Uint8List> get input => _in.stream;
  @override
  Future<void> get ready => _closed || _waiting <= _enough ? Future.value() : (_ready ??= Completer()).future;

  void _event(RawSocketEvent e) {
    if (e == RawSocketEvent.read) {
      final b = _s.read();
      if (b != null && b.isNotEmpty && !_in.isClosed) _in.add(b);
    } else if (e == RawSocketEvent.write) {
      _flush();
    } else {
      close();
    }
  }

  void _fail(Object e) {
    if (!_in.isClosed && _in.hasListener) _in.addError(e);
    close();
  }

  @override
  void add(Uint8List data) {
    if (_closed || data.isEmpty) return;
    _out.add(data);
    _waiting += data.length;
    if (_out.length == 1) _flush();
  }

  void _flush() {
    while (_out.isNotEmpty && !_closed) {
      final b = _out.first;
      final want = (b.length - _sent).clamp(0, _step);
      final n = _s.write(b, _sent, want);
      _sent += n;
      _waiting -= n;
      if (_sent == b.length) {
        _out.removeFirst();
        _sent = 0;
      }
      if (n < want) break;
    }
    if (_waiting <= _enough) _release();
    if (_out.isNotEmpty && !_closed) _s.writeEventsEnabled = true;
  }

  void _release() {
    _ready?.complete();
    _ready = null;
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    _s.close();
    _in.close();
    _release();
  }
}
