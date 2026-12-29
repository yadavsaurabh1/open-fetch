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
import 'dart:typed_data';

import 'package:openfetch_engine/src/net/packets.dart';
import 'package:openfetch_engine/src/torrent/address.dart';
import 'package:openfetch_engine/src/torrent/bencode.dart';
import 'package:openfetch_engine/src/torrent/dht.dart';
import 'package:test/test.dart';

void main() {
  Future<(Packets, Dht)> node() async {
    final p = await Packets.open(0, on: InternetAddress.loopbackIPv4);
    final d = Dht(p, patience: const Duration(milliseconds: 300));
    p.onPacket = d.handle;
    addTearDown(() {
      d.close();
      p.close();
    });
    return (p, d);
  }

  Future<void> wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

  test('a node that is handed its own address does not ping itself without end', () async {
    final (p, d) = await node();
    d.ping(PeerAddress(InternetAddress.loopbackIPv4, p.port));
    await wait(600);
    expect(p.sent, lessThan(400), reason: 'bytes: one question and one answer, not a storm');
  });

  test('two nodes that keep asking each other settle down', () async {
    final (pa, a) = await node();
    final (pb, b) = await node();
    await a.start([PeerAddress(InternetAddress.loopbackIPv4, pb.port)]);
    await b.start([PeerAddress(InternetAddress.loopbackIPv4, pa.port)]);
    await wait(300);
    final before = pa.sent + pb.sent;
    await wait(800);
    expect(pa.sent + pb.sent - before, lessThan(400), reason: 'bytes');
    expect(a.size, 1);
    expect(b.size, 1);
  });

  test('whoever asks is pinged back once, not once for every question', () async {
    final (p, _) = await node();
    final stranger = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(stranger.close);
    var answers = 0, pings = 0;
    stranger.listen((e) {
      if (e != RawSocketEvent.read) return;
      for (var g = stranger.receive(); g != null; g = stranger.receive()) {
        final m = Bencode.partial(g.data).value as Map<String, Object>;
        String.fromCharCodes(m['y'] as Uint8List) == 'q' ? pings++ : answers++;
      }
    });
    final id = Uint8List.fromList(List.generate(20, (i) => i + 1));
    for (var i = 0; i < 40; i++) {
      stranger.send(
        Bencode.encode({
          'a': {'id': id},
          'q': 'ping',
          't': Uint8List.fromList([0, i]),
          'y': 'q',
        }),
        InternetAddress.loopbackIPv4,
        p.port,
      );
      await wait(5);
    }
    await wait(300);
    expect(answers, 40);
    expect(pings, 1);
  });
}
