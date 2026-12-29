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
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

/// A connected socket. [events] is set when someone listened to it on the way, since that can only
/// be done once.
class Pipe {
  final RawSocket socket;
  final StreamSubscription<RawSocketEvent>? events;
  const Pipe(this.socket, [this.events]);
}

final _c = DynamicLibrary.process();
final _apple = Platform.isMacOS || Platform.isIOS;
final _socket = _c.lookupFunction<Int32 Function(Int32, Int32, Int32), int Function(int, int, int)>('socket');
final _connect = _c
    .lookupFunction<Int32 Function(Int32, Pointer<Uint8>, Uint32), int Function(int, Pointer<Uint8>, int)>('connect');
final _close = _c.lookupFunction<Int32 Function(Int32), int Function(int)>('close');
final _setOption = _c
    .lookupFunction<
      Int32 Function(Int32, Int32, Int32, Pointer<Void>, Uint32),
      int Function(int, int, int, Pointer<Void>, int)
    >('setsockopt');
final _fcntl = _c.lookupFunction<Int32 Function(Int32, Int32, VarArgs<(Int32,)>), int Function(int, int, int)>('fcntl');
final _sendMessage = _c
    .lookupFunction<IntPtr Function(Int32, Pointer<Uint8>, Int32), int Function(int, Pointer<Uint8>, int)>('sendmsg');
final _name = _c
    .lookupFunction<
      Int32 Function(Int32, Pointer<Uint8>, Pointer<Uint32>),
      int Function(int, Pointer<Uint8>, Pointer<Uint32>)
    >('getsockname');
final _android = DynamicLibrary.open('libandroid.so');
final _setNetwork = _android.lookupFunction<Int32 Function(Uint64, Int32), int Function(int, int)>(
  'android_setsocknetwork',
);

int _family(InternetAddress a) => a.type == InternetAddressType.IPv4 ? 2 : (_apple ? 30 : 10);

(Pointer<Uint8>, int) _address(Allocator a, InternetAddress ip, int port) {
  final v6 = ip.type == InternetAddressType.IPv6, size = v6 ? 28 : 16;
  final p = a<Uint8>(28), b = p.asTypedList(28)..fillRange(0, 28, 0);
  if (_apple) {
    b[0] = size;
    b[1] = _family(ip);
  } else {
    b[0] = _family(ip);
  }
  b[2] = port >> 8;
  b[3] = port & 0xff;
  b.setAll(v6 ? 8 : 4, ip.rawAddress);
  return (p, size);
}

/// Where the system would send from to reach [to], or null without a way there. Sends nothing.
InternetAddress? sourceFor(InternetAddress to) => using((a) {
  // Windows has other names for these calls, and its networks are listed without them
  if (Platform.isWindows) return null;
  final fd = _socket(_family(to), 2, 0);
  if (fd < 0) return null;
  try {
    final (at, size) = _address(a, to, 53);
    if (_connect(fd, at, size) != 0) return null;
    final got = a<Uint8>(28), n = a<Uint32>()..value = 28;
    if (_name(fd, got, n) != 0) return null;
    final v6 = to.type == InternetAddressType.IPv6, b = got.asTypedList(28);
    return InternetAddress.fromRawAddress(Uint8List.fromList(v6 ? b.sublist(8, 24) : b.sublist(4, 8)));
  } finally {
    _close(fd);
  }
});

/// Connects over one network, whatever the system's routes say. macOS knows networks by [index],
/// Linux by their [device] name and Android by a [handle].
Future<Pipe> connectOver(
  InternetAddress to,
  int port, {
  int index = 0,
  String? device,
  int? handle,
  Duration timeout = const Duration(seconds: 20),
}) async {
  final fd = _socket(_family(to), _apple ? 1 : 1 | 0x80000, 0);
  if (fd < 0) throw const SocketException('The system has no more sockets to give');
  final RawSocket s;
  try {
    using((a) {
      final v6 = to.type == InternetAddressType.IPv6;
      final int bad;
      if (handle != null) {
        bad = _setNetwork(handle, fd);
      } else if (_apple) {
        final i = a<Int32>()..value = index;
        bad = _setOption(fd, v6 ? 41 : 0, v6 ? 125 : 25, i.cast(), 4);
      } else {
        final name = utf8.encode(device!), p = a<Uint8>(name.length + 1);
        p.asTypedList(name.length + 1).setAll(0, [...name, 0]);
        bad = _setOption(fd, 1, 25, p.cast(), name.length + 1);
      }
      if (bad != 0) throw const NetworkUnbound();
      if (_fcntl(fd, 4, _apple ? 4 : 0x800) != 0) throw const SocketException('Could not prepare the socket');
      final (at, size) = _address(a, to, port);
      _connect(fd, at, size); // goes on in the background, the outcome comes as an event
    });
    s = await _handover(fd);
  } finally {
    _close(fd);
  }
  final up = Completer<void>();
  void look([Object? e]) {
    if (up.isCompleted) return;
    if (e != null) return up.completeError(e);
    try {
      final code = ByteData.sublistView(
        s.getRawOption(RawSocketOption(_apple ? 0xffff : 1, _apple ? 0x1007 : 4, Uint8List(4))),
      ).getInt32(0, Endian.host);
      if (code != 0) {
        return up.completeError(
          SocketException(_why(code), osError: OSError(_why(code), code), address: to, port: port),
        );
      }
      s.remoteAddress;
      up.complete();
    } on SocketException {
      up.completeError(SocketException('This network has no way there', address: to, port: port));
    }
  }

  final events = s.listen((_) => look(), onError: look, onDone: look);
  try {
    await up.future.timeout(
      timeout,
      onTimeout: () => throw SocketException('No answer', address: to, port: port),
    );
  } catch (_) {
    s.close();
    rethrow;
  }
  return Pipe(s, events);
}

/// The system doesn't let us choose the network of a connection.
class NetworkUnbound implements Exception {
  const NetworkUnbound();
  @override
  String toString() => 'The system does not let apps choose the network';
}

String _why(int code) => switch (code) {
  61 || 111 => 'Connection refused',
  60 || 110 => 'No answer',
  54 || 104 => 'Connection reset',
  51 || 101 => 'This network has no way there',
  65 || 113 => 'No route to this host',
  13 || 1 => 'The system does not allow this',
  _ => 'Connection failed ($code)',
};

Future<void> _turn = Future.value();
({int fd, Stream<RawSocket> out})? _door;

/// Dart only takes over a socket that comes in through another one, so it is sent to ourselves.
Future<RawSocket> _handover(int fd) {
  final done = _turn.then((_) async {
    final d = _door ??= await _openDoor();
    final next = d.out.first;
    try {
      using((a) {
        final data = a<Uint8>()..value = 1, part = a<Uint64>(2);
        part[0] = data.address;
        part[1] = 1;
        final note = a<Uint8>(24), msg = a<Uint8>(56);
        final n = ByteData.sublistView(note.asTypedList(24)..fillRange(0, 24, 0)),
            m = ByteData.sublistView(msg.asTypedList(56)..fillRange(0, 56, 0));
        m.setUint64(16, part.address, Endian.host);
        m.setUint32(24, 1, Endian.host);
        m.setUint64(32, note.address, Endian.host);
        if (_apple) {
          n
            ..setUint32(0, 16, Endian.host)
            ..setUint32(4, 0xffff, Endian.host)
            ..setUint32(8, 1, Endian.host)
            ..setInt32(12, fd, Endian.host);
          m.setUint32(40, 16, Endian.host);
        } else {
          n
            ..setUint64(0, 20, Endian.host)
            ..setInt32(8, 1, Endian.host)
            ..setInt32(12, 1, Endian.host)
            ..setInt32(16, fd, Endian.host);
          m.setUint64(40, 24, Endian.host);
        }
        if (_sendMessage(d.fd, msg, 0) != 1) throw const SocketException('Could not pass the socket on');
      });
      return await next.timeout(const Duration(seconds: 5));
    } catch (_) {
      next.ignore();
      _door = null;
      rethrow;
    }
  });
  _turn = done.then((_) {}, onError: (_) {});
  return done;
}

Future<({int fd, Stream<RawSocket> out})> _openDoor() async {
  final dir = await Directory.systemTemp.createTemp('of');
  final path = '${dir.path}/s';
  final server = await RawServerSocket.bind(InternetAddress(path, type: InternetAddressType.unix), 0);
  try {
    final fd = _socket(1, 1, 0);
    using((a) {
      final p = a<Uint8>(110), b = p.asTypedList(110)..fillRange(0, 110, 0);
      b[_apple ? 1 : 0] = 1;
      b.setAll(2, utf8.encode(path));
      if (_connect(fd, p, _apple ? 106 : 110) != 0) throw const SocketException('Could not reach ourselves');
    });
    final s = await server.first.timeout(const Duration(seconds: 5));
    final out = StreamController<RawSocket>.broadcast();
    s.listen((e) {
      if (e != RawSocketEvent.read) return;
      for (final m in s.readMessage()?.controlMessages ?? const <SocketControlMessage>[]) {
        for (final h in m.extractHandles()) {
          out.add(h.toRawSocket());
        }
      }
    }, onError: (_) {});
    return (fd: fd, out: out.stream);
  } finally {
    await dir.delete(recursive: true);
  }
}

/// Looks a name up the way one Android network would. The call waits for its answer, so it gets a
/// thread of its own.
List<InternetAddress> lookupOnAndroid(int handle, String host) => using((a) {
  final find = _android
      .lookupFunction<
        Int32 Function(Uint64, Pointer<Utf8>, Pointer<Utf8>, Pointer<Uint8>, Pointer<Pointer<Uint8>>),
        int Function(int, Pointer<Utf8>, Pointer<Utf8>, Pointer<Uint8>, Pointer<Pointer<Uint8>>)
      >('android_getaddrinfofornetwork');
  final free = _c.lookupFunction<Void Function(Pointer<Uint8>), void Function(Pointer<Uint8>)>('freeaddrinfo');
  final hints = a<Uint8>(48)..asTypedList(48).fillRange(0, 48, 0);
  hints[8] = 1;
  final got = a<Pointer<Uint8>>();
  if (find(handle, host.toNativeUtf8(allocator: a), nullptr, hints, got) != 0) return const [];
  final out = <InternetAddress>[];
  for (var p = got.value; p != nullptr;) {
    // struct addrinfo of 64-bit Android: family at 4, name at 24, address at 32, next at 40
    final v = ByteData.sublistView(p.asTypedList(48));
    final family = v.getInt32(4, Endian.host), at = Pointer<Uint8>.fromAddress(v.getUint64(32, Endian.host));
    if (at != nullptr && (family == 2 || family == 10)) {
      final v6 = family == 10;
      out.add(InternetAddress.fromRawAddress(Uint8List.fromList((at + (v6 ? 8 : 4)).asTypedList(v6 ? 16 : 4))));
    }
    p = Pointer<Uint8>.fromAddress(v.getUint64(40, Endian.host));
  }
  free(got.value);
  return out;
});
