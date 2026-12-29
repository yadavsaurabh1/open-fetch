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

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

/// What peers say to each other (BEP 3), with the fast extension (BEP 6) and extensions (BEP 10).
sealed class Message {
  const Message();
}

class KeepAlive extends Message {
  const KeepAlive();
}

/// The peer gives us no upload slot, or takes it away.
class Choke extends Message {
  const Choke();
}

class Unchoke extends Message {
  const Unchoke();
}

class Interested extends Message {
  const Interested();
}

class NotInterested extends Message {
  const NotInterested();
}

class Have extends Message {
  final int piece;
  const Have(this.piece);
}

class Bitfield extends Message {
  final Uint8List bits;
  const Bitfield(this.bits);
}

class HaveAll extends Message {
  const HaveAll();
}

class HaveNone extends Message {
  const HaveNone();
}

/// A stretch of a piece, usually 16 KB. Requests, their cancelling and their refusal look alike.
sealed class BlockMessage extends Message {
  final int piece, begin, length;
  const BlockMessage(this.piece, this.begin, this.length);
}

class Request extends BlockMessage {
  const Request(super.piece, super.begin, super.length);
}

class Cancel extends BlockMessage {
  const Cancel(super.piece, super.begin, super.length);
}

class Reject extends BlockMessage {
  const Reject(super.piece, super.begin, super.length);
}

class Piece extends Message {
  final int piece, begin;
  final Uint8List data;
  const Piece(this.piece, this.begin, this.data);
}

/// A piece the peer would like us to take, because it has it at hand.
class Suggest extends Message {
  final int piece;
  const Suggest(this.piece);
}

/// A piece we may take without having a slot.
class AllowedFast extends Message {
  final int piece;
  const AllowedFast(this.piece);
}

/// The port of the peer's DHT node (BEP 5).
class DhtPort extends Message {
  final int port;
  const DhtPort(this.port);
}

class Extended extends Message {
  final int id;
  final Uint8List payload;
  const Extended(this.id, this.payload);
}

/// Something newer than this program. It is skipped, as the protocol asks.
class Unknown extends Message {
  final int id;
  const Unknown(this.id);
}

class Handshake {
  static const length = 68;
  static final _name = latin1.encode('\x13BitTorrent protocol');

  final Uint8List hash, peerId;
  final bool fast, extended, dht;
  const Handshake(this.hash, this.peerId, {this.fast = true, this.extended = true, this.dht = true});

  Uint8List encode() {
    final b = Uint8List(length)
      ..setAll(0, _name)
      ..setAll(28, hash)
      ..setAll(48, peerId);
    if (extended) b[25] |= 0x10;
    if (fast) b[27] |= 0x04;
    if (dht) b[27] |= 0x01;
    return b;
  }

  /// Whether [b] starts the way a handshake does.
  static bool begins(Uint8List b) {
    for (var i = 0; i < _name.length && i < b.length; i++) {
      if (b[i] != _name[i]) return false;
    }
    return true;
  }

  static Handshake? decode(Uint8List b) {
    if (b.length < length) return null;
    for (var i = 0; i < _name.length; i++) {
      if (b[i] != _name[i]) return null;
    }
    return Handshake(
      Uint8List.fromList(Uint8List.sublistView(b, 28, 48)),
      Uint8List.fromList(Uint8List.sublistView(b, 48, 68)),
      extended: b[25] & 0x10 != 0,
      fast: b[27] & 0x04 != 0,
      dht: b[27] & 0x01 != 0,
    );
  }
}

Uint8List encodeMessage(Message m) {
  Uint8List make(int id, [int size = 0, void Function(ByteData)? fill]) {
    final b = Uint8List(5 + size);
    final v = ByteData.sublistView(b)..setUint32(0, 1 + size);
    b[4] = id;
    fill?.call(ByteData.sublistView(v, 5));
    return b;
  }

  Uint8List bytes(int id, Uint8List data) => make(id, data.length)..setAll(5, data);
  Uint8List number(int id, int n) => make(id, 4, (v) => v.setUint32(0, n));
  Uint8List block(int id, BlockMessage m) => make(id, 12, (v) {
    v
      ..setUint32(0, m.piece)
      ..setUint32(4, m.begin)
      ..setUint32(8, m.length);
  });

  return switch (m) {
    KeepAlive() => Uint8List(4),
    Choke() => make(0),
    Unchoke() => make(1),
    Interested() => make(2),
    NotInterested() => make(3),
    Have() => number(4, m.piece),
    Bitfield() => bytes(5, m.bits),
    Request() => block(6, m),
    Piece() => make(7, 8 + m.data.length, (v) {
      v
        ..setUint32(0, m.piece)
        ..setUint32(4, m.begin);
    })..setAll(13, m.data),
    Cancel() => block(8, m),
    DhtPort() => make(9, 2, (v) => v.setUint16(0, m.port)),
    Suggest() => number(13, m.piece),
    HaveAll() => make(14),
    HaveNone() => make(15),
    Reject() => block(16, m),
    AllowedFast() => number(17, m.piece),
    Extended() => make(20, 1 + m.payload.length, (v) => v.setUint8(0, m.id))..setAll(6, m.payload),
    Unknown() => throw ArgumentError('Nothing to send'),
  };
}

/// Cuts the stream of bytes from a peer into messages, however it was split up on the way.
class MessageReader {
  /// The longest message we accept. A bitfield for four million pieces still fits.
  static const longest = 1 << 20;

  Uint8List _b = Uint8List(32 << 10);
  int _from = 0, _to = 0;

  void add(List<int> data) {
    if (_to + data.length > _b.length) {
      final have = _to - _from;
      final into = have + data.length > _b.length ? Uint8List(max(_b.length * 2, have + data.length)) : _b;
      into.setRange(0, have, _b, _from);
      _b = into;
      _from = 0;
      _to = have;
    }
    _b.setRange(_to, _to += data.length, data);
  }

  /// Takes [n] bytes that are not a message, such as the handshake.
  Uint8List? take(int n) {
    if (_to - _from < n) return null;
    return Uint8List.fromList(Uint8List.sublistView(_b, _from, _from += n));
  }

  /// The next message, or null when more has to come in first. Throws a [FormatException] when the
  /// peer makes no sense, after which the connection is of no use.
  Message? next() {
    if (_to - _from < 4) return null;
    final v = ByteData.sublistView(_b, _from, _to);
    final n = v.getUint32(0);
    if (n > longest) throw FormatException('A message of $n bytes');
    if (_to - _from < 4 + n) return null;
    final at = _from + 5;
    _from += 4 + n;
    if (n == 0) return const KeepAlive();
    final id = v.getUint8(4), size = n - 1;
    Never bad() => throw FormatException('Message $id has $size bytes');
    int number(int i) => v.getUint32(5 + i * 4);
    Uint8List rest(int skip) => Uint8List.fromList(Uint8List.sublistView(_b, at + skip, at + size));
    T sized<T>(int want, T Function() make) => size == want ? make() : bad();
    return switch (id) {
      0 => sized(0, () => const Choke()),
      1 => sized(0, () => const Unchoke()),
      2 => sized(0, () => const Interested()),
      3 => sized(0, () => const NotInterested()),
      4 => sized(4, () => Have(number(0))),
      5 => Bitfield(rest(0)),
      6 => sized(12, () => Request(number(0), number(1), number(2))),
      7 => size >= 8 ? Piece(number(0), number(1), rest(8)) : bad(),
      8 => sized(12, () => Cancel(number(0), number(1), number(2))),
      9 => sized(2, () => DhtPort(v.getUint16(5))),
      13 => sized(4, () => Suggest(number(0))),
      14 => sized(0, () => const HaveAll()),
      15 => sized(0, () => const HaveNone()),
      16 => sized(12, () => Reject(number(0), number(1), number(2))),
      17 => sized(4, () => AllowedFast(number(0))),
      20 => size >= 1 ? Extended(v.getUint8(5), rest(1)) : bad(),
      _ => Unknown(id),
    };
  }
}
