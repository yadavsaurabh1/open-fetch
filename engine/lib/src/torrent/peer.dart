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

import 'dart:collection';
import 'dart:math';
import 'dart:typed_data';

import '../net/link.dart';
import '../net/rate.dart';
import 'address.dart';
import 'bits.dart';
import 'picker.dart';
import 'sha1.dart';
import 'wire.dart';

/// Someone we have heard of, connected or not. What we learn here outlives the connection.
class Known {
  final PeerAddress address;
  final String source;
  int fails = 0, next = 0, gave = 0;

  /// When it was last tried.
  int tried = 0;
  bool banned = false;

  /// It didn't take encryption. / What reached it last: TCP or uTP.
  bool plain = false;
  String? way;
  Peer? peer;
  bool dialing = false;
  String? last;
  Known(this.address, this.source);
}

class Peer {
  final Link link;
  final Known? known;
  final bool incoming;
  final MessageReader reader;
  Handshake? hello;
  String client = '';

  /// Null until we know what the torrent contains. Until then [early] keeps what was said.
  Bits? has;
  final early = <Message>[];

  /// Slots and wishes, ours and theirs.
  bool open = false, want = false, openToUs = false, wantsUs = false;
  bool everOpen = false, gone = false, pumping = false;

  /// Pieces we may take without a slot, and those we give without one.
  final free = <int>{};
  Set<int> given = const {};

  final asked = <Block, int>{};
  final queue = Queue<Block>();
  final down = Meter(), up = Meter();
  int most = 250, metadataId = 0, pexId = 0, metadataSize = 0, doubts = 0;
  int joined = ticks(), heard = ticks(), said = ticks(), changed = ticks(), fed = 0, restUntil = 0;
  final told = <PeerAddress>{};

  Peer(this.link, {this.known, this.incoming = false, MessageReader? reader}) : reader = reader ?? MessageReader();

  bool get fast => hello?.fast ?? false;
  String get name => known?.address.toString() ?? '${link.remote.address}:${link.remotePort}';

  void send(Message m) {
    if (gone) return;
    link.add(encodeMessage(m));
    said = ticks();
  }

  /// How many requests to keep on their way: some seconds' worth, so that the line never runs dry
  /// between an answer and the next request.
  int get pipeline => stalled ? 2 : min(most, max(16, down.rate * 5 ~/ 2 ~/ blockSize + 8));

  /// It had a slot for us and requests of ours, and sent nothing for half a minute.
  bool stalled = false;

  /// It was caught sending damaged data or nonsense.
  bool shutOut = false;
  int askedAgain = 0;

  String get state => hello == null
      ? 'greeting'
      : !want
      ? (wantsUs && open ? 'taking from us' : 'has nothing we need')
      : openToUs
      ? (asked.isEmpty
            ? 'ready'
            : ticks() - max(fed, changed) > 20000
            ? 'silent'
            : 'sending')
      : asked.isNotEmpty
      ? 'sending a few pieces without a slot'
      : 'waiting for a slot';
}

/// The pieces a peer may take without a slot (BEP 6). Both sides can work them out from its address.
Set<int> freePieces(Uint8List ip, Uint8List hash, int pieces, [int n = 10]) {
  if (ip.length != 4) return {};
  final out = <int>{};
  var x = Uint8List.fromList([ip[0], ip[1], ip[2], 0, ...hash]);
  while (out.length < min(n, pieces)) {
    x = sha1(x);
    final v = ByteData.sublistView(x);
    for (var i = 0; i < 5 && out.length < min(n, pieces); i++) {
      out.add(v.getUint32(i * 4) % pieces);
    }
  }
  return out;
}
