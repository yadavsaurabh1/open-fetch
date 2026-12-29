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

@Tags(['bench'])
library;

import 'dart:io';

import 'package:openfetch_engine/src/torrent/client.dart';
import 'package:openfetch_engine/src/torrent/metainfo.dart';
import 'package:test/test.dart';

import 'partner.dart';

/// Not a pass or fail: one seed with a limited line, and their client and ours pulling on it at
/// the same time. Run with: dart test test/bench_test.dart
void main() {
  for (final up in [4000000, 4000001, 4000002, 12000000]) {
    test('same swarm, seed gives ${up ~/ 1000000} MB/s', skip: Partner.missing, () async {
      final a = Directory.systemTemp.createTempSync('ofa'), b = Directory.systemTemp.createTempSync('ofb');
      final c = Directory.systemTemp.createTempSync('ofc'), state = Directory.systemTemp.createTempSync('ofs');
      addTearDown(() {
        for (final d in [a, b, c, state]) {
          d.deleteSync(recursive: true);
        }
      });
      makeFiles(a, {'Big/a.bin': 48 << 20});
      final seed = await Partner.start(['-piece', '262144', '-up', '$up', 'seed', a.path]);
      addTearDown(seed.stop);
      final ours = await TorrentClient.start(
        ClientSettings()
          ..on = InternetAddress.loopbackIPv4
          ..dhtHelpers = [],
        state.path,
      );
      addTearDown(ours.close);
      final w = Stopwatch()..start();
      final theirs = await Partner.start(['get', c.path, seed.magnet]);
      addTearDown(theirs.stop);
      final t = ours.add(Source.magnet(seed.magnet), b.path);
      double? mine, other;
      var said = false;
      theirs.more.firstWhere((m) => m['done'] == true).then((_) => other = w.elapsedMilliseconds / 1000);
      await until('both', () {
        if (t.state == TorrentState.seeding) mine ??= w.elapsedMilliseconds / 1000;
        if (w.elapsedMilliseconds > 35000 && !said) {
          said = true;
          print(
            'SLOW at 35 s: ${t.state} ${t.got} of ${t.size}, theirs done: ${other != null}, peers '
            '${[for (final p in t.swarm!.peers) '${p.name} ${p.link.kind} ${p.state} asked ${p.asked.length} down ${p.down.rate} up ${p.up.rate} theyWant ${p.wantsUs} open ${p.open} has ${p.has?.count}']}, '
            'under way ${t.swarm!.picker!.underWay.length}, log ${t.log.map((l) => l.text).toList()}',
          );
        }
        return mine != null && other != null;
      }, seconds: 120);
      print(
        'seed ${up ~/ 1000000} MB/s, 48 MB each: ours ${mine!.toStringAsFixed(1)} s, theirs ${other!.toStringAsFixed(1)} s, we wasted ${t.wasted} bytes',
      );
    }, timeout: const Timeout(Duration(seconds: 150)));
  }
}
