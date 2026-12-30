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
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import '../net/network.dart';
import '../torrent/dht.dart';
import 'core.dart';
import 'play.dart';
import 'rss.dart';
import 'settings.dart';

/// What went wrong with a request, in words for the user. [code] is 'twice' when the thing is in
/// the list already, with its [id].
class EngineError implements Exception {
  final String text, code;
  final String? id;
  const EngineError(this.text, {this.code = 'refused', this.id});
  @override
  String toString() => text;
}

/// The engine as the app sees it. Everything runs in an isolate of its own, so a big torrent
/// being checked never makes the screen stutter.
class Engine {
  final Isolate _isolate;
  final SendPort _to;
  final ReceivePort _from;
  final _waiting = <int, Completer<Object?>>{};
  final _states = StreamController<Map<String, Object?>>.broadcast();
  final _troubles = StreamController<String>.broadcast();
  int _next = 0;
  bool _closed = false;
  Map<String, Object?>? last;

  Engine._(this._isolate, this._to, this._from, Stream<Object?> messages) {
    messages.listen((m) {
      if (m is! List) return;
      if (m[0] == 'state') {
        last = (m[1] as Map).cast<String, Object?>();
        _states.add(last!);
      } else if (m[0] == 'trouble') {
        _troubles.add('${m[1]}');
      } else if (m[0] == 'answer') {
        final c = _waiting.remove(m[1]);
        if (c == null) return;
        if (m[2] == true) {
          c.complete(m[3]);
        } else {
          final e = (m[3] as Map).cast<String, Object?>();
          c.completeError(EngineError('${e['text']}', code: '${e['code']}', id: e['id'] as String?));
        }
      }
    });
  }

  /// [stateDir] keeps the list and the settings, [downloads] is the folder for a first start.
  /// [local] is for tests: torrents stay on this machine.
  static Future<Engine> start(String stateDir, String downloads, {bool local = false}) async {
    final from = ReceivePort();
    final messages = from.asBroadcastStream();
    final first = messages.first;
    final isolate = await Isolate.spawn(_main, [from.sendPort, stateDir, downloads, local], debugName: 'engine');
    final hello = await first;
    if (hello is! SendPort) {
      from.close();
      isolate.kill();
      throw EngineError('$hello', code: 'start');
    }
    return Engine._(isolate, hello, from, messages);
  }

  /// Errors inside the engine that nothing was prepared for. It carries on after them, and they
  /// are also written to `trouble.log` next to the settings.
  Stream<String> get troubles => _troubles.stream;

  /// The list and the totals, once a second and when something changes.
  Stream<Map<String, Object?>> get states => _states.stream;

  Future<T> call<T>(String method, [Map<String, Object?> args = const {}]) {
    if (_closed) return Future.error(const EngineError('The engine is closed', code: 'closed'));
    final c = Completer<Object?>();
    _waiting[++_next] = c;
    _to.send([_next, method, args]);
    return c.future.then((v) => v as T);
  }

  Future<void> close() async {
    if (_closed) return;
    try {
      await call<Object?>('close').timeout(const Duration(seconds: 20));
    } catch (_) {
      // then it is ended the hard way
    }
    _closed = true;
    _isolate.kill();
    _from.close();
    await _states.close();
    await _troubles.close();
    for (final c in _waiting.values) {
      c.completeError(const EngineError('The engine is closed', code: 'closed'));
    }
    _waiting.clear();
  }
}

Network _network(Map<String, Object?> m) => Network(
  '${m['id']}',
  '${m['name'] ?? m['id']}',
  NetKind.values.asNameMap()['${m['kind']}'] ?? NetKind.other,
  addresses: [for (final a in (m['addresses'] as List? ?? const [])) ?InternetAddress.tryParse('$a')],
  metered: m['metered'] == true,
  isDefault: m['default'] == true,
  index: m['index'] as int? ?? 0,
  handle: m['handle'] as int?,
);

/// One mistake somewhere must not end every download: what nothing caught is written down and
/// told to the app, and the engine goes on.
void _main(List<Object?> args) {
  final to = args[0] as SendPort, log = File('${args[1]}${Platform.pathSeparator}trouble.log');
  runZonedGuarded(() => _run(args), (e, trace) {
    try {
      if (log.existsSync() && log.lengthSync() > 1 << 20) log.deleteSync();
      log.writeAsStringSync('${DateTime.now()}  $e\n$trace\n', mode: FileMode.append);
    } on FileSystemException {
      // then only the app hears of it
    }
    to.send(['trouble', '$e']);
  });
}

Future<void> _run(List<Object?> args) async {
  final to = args[0] as SendPort, local = args[3] == true;
  final Core core;
  try {
    core = await Core.open(
      args[1] as String,
      args[2] as String,
      prepare: (c) {
        if (!local) return;
        c.tuneTorrents = (s) => s
          ..on = InternetAddress.loopbackIPv4
          ..dhtHelpers = []
          ..patience = const Duration(milliseconds: 400);
      },
    );
  } catch (e) {
    to.send('The engine could not start: $e');
    return;
  }
  if (!local && Dht.helpers.isEmpty) to.send(['log', 'no DHT helpers']);
  final r = Random.secure();
  final play = await PlayServer.start(
    (id) => core.items.where((i) => i.id == id).firstOrNull?.torrent,
    [for (var i = 0; i < 16; i++) r.nextInt(256).toRadixString(16).padLeft(2, '0')].join(),
  );
  final commands = ReceivePort();
  var sentAt = 0, pending = false, closed = false;
  void push() {
    if (closed) return;
    pending = false;
    sentAt = DateTime.now().millisecondsSinceEpoch;
    to.send(['state', core.state()]);
  }

  // changes come in bursts: the app hears of them at most five times a second
  core.onChange = () {
    if (pending || closed) return;
    final wait = 200 - (DateTime.now().millisecondsSinceEpoch - sentAt);
    if (wait <= 0) return push();
    pending = true;
    Timer(Duration(milliseconds: wait), push);
  };
  final beat = Timer.periodic(const Duration(seconds: 1), (_) => push());

  Future<dynamic> run(String method, Map<String, Object?> a) async {
    String id() => '${a['id']}';
    switch (method) {
      case 'state':
        return core.state();
      case 'detail':
        return core.detail(id());
      case 'add':
        return core.add(AddRequest.fromJson(a.cast()));
      case 'inspect':
        final t = a['torrent'];
        return core.inspect(
          text: '${a['text'] ?? ''}',
          torrent: t is String ? base64.decode(t) : t as Uint8List?,
          headers: (a['headers'] as Map?)?.map((k, v) => MapEntry('$k', '$v')),
        );
      case 'want':
        return core.want(id(), a['run'] == true);
      case 'wantAll':
        return core.wantAll(a['run'] == true);
      case 'restart':
        return core.restart(id());
      case 'relink':
        final r = await core.relink(id(), '${a['link']}', force: a['force'] == true);
        return {'samples': r.samples, 'matched': r.matched};
      case 'remove':
        return core.remove(id(), files: a['files'] == true);
      case 'move':
        return core.move(id(), a['to'] as int);
      case 'setLimit':
        return core.setLimit(id(), down: a['down'] as int?, up: a['up'] as int?);
      case 'setConnections':
        return core.setConnections(id(), a['n'] as int);
      case 'setChecksum':
        return core.setChecksum(id(), '${a['sum'] ?? ''}');
      case 'setNetwork':
        return core.setNetwork(id(), a['network'] as String?);
      case 'addMirror':
        return core.addMirror(id(), '${a['link']}');
      case 'chooseFiles':
        return core.chooseFiles(id(), (a['want'] as List).cast<int>());
      case 'setOrdered':
        return core.setOrdered(id(), a['on'] == true);
      case 'recheck':
        return core.recheck(id());
      case 'setSeeding':
        return core.setSeeding(id(), ratio: (a['ratio'] as num?)?.toDouble(), minutes: a['minutes'] as int?);
      case 'addTracker':
        return core.addTracker(id(), '${a['url']}');
      case 'addPeer':
        return core.addPeer(id(), '${a['address']}');
      case 'playUrl':
        final t = core.item(id()).torrent, n = a['file'] as int;
        if (t?.info == null || n < 0 || n >= t!.info!.files.length) {
          throw const Refused('This file cannot be played yet');
        }
        return play.urlOf(id(), n, t.info!.files[n].path.last);
      case 'magnet':
        return core.magnet(id());
      case 'makeTorrent':
        List<String> lines(Object? v) => [for (final x in v as List? ?? const []) '$x'];
        return core.makeTorrent(
          '${a['path']}',
          trackers: lines(a['trackers']),
          webSeeds: lines(a['webSeeds']),
          private: a['private'] == true,
          pieceSize: a['pieceSize'] as int? ?? 0,
          comment: '${a['comment'] ?? ''}',
          seed: a['seed'] == true,
        );
      case 'stopMaking':
        return core.making?.stop();
      case 'relocate':
        return core.relocate(id(), dir: a['dir'] as String?, name: a['name'] as String?);
      case 'magnetInfo':
        return core.magnetInfo('${a['text'] ?? ''}');
      case 'magnetState':
        return core.magnetState('${a['text'] ?? ''}');
      case 'stopMagnetInfo':
        return core.stopMagnetInfo('${a['text'] ?? ''}');
      case 'backup':
        return core.backup();
      case 'restore':
        return core.restore((a['backup'] as Map).cast(), settings: a['settings'] != false, list: a['list'] != false);
      case 'settings':
        return core.settings.toJson();
      case 'setSettings':
        return core.setSettings(Settings.fromJson(a.cast(), core.settings.dir));
      case 'feeds':
        return [for (final f in core.feeds) f.toJson()];
      case 'setFeeds':
        return core.setFeeds([for (final f in a['feeds'] as List) Feed.fromJson((f as Map).cast())]);
      case 'checkFeed':
        return core.checkFeed('${a['url']}');
      case 'networks':
        // Android tells us what it has: there the system cannot be asked from here
        androidNetworks = [for (final n in a['list'] as List) _network((n as Map).cast())];
        return core.networksChanged();
      case 'updatesFrom':
        // a test build of the app asks somewhere else; the signature still has to fit
        core.updates.source = '${a['source']}';
        return null;
      case 'speedTest':
        return core.startSpeedTest(upload: a['upload'] != false);
      case 'stopSpeedTest':
        return core.stopSpeedTest();
      case 'note':
        return core.journal.note('${a['text']}');
      case 'report':
        return core.report(app: '${a['app'] ?? ''}');
      case 'checkUpdate':
        return core.checkUpdate();
      case 'getUpdate':
        return core.getUpdate('${a['kind']}');
      case 'getTool':
        return core.getTool('${a['name']}');
      case 'stopTool':
        return core.stopTool();
      case 'keepBoth':
        return core.keepBoth(a['on'] == true);
      case 'tools':
        return {
          for (final n in const ['yt-dlp', 'ffmpeg', 'deno']) n: core.program(n),
        };
      case 'networksChanged':
        return core.networksChanged();
      case 'close':
        closed = true;
        beat.cancel();
        await play.close();
        await core.close();
        return null;
    }
    throw Refused('The engine does not know "$method"');
  }

  commands.listen((m) async {
    if (m is! List) return;
    final n = m[0];
    try {
      final v = await run(m[1] as String, (m[2] as Map).cast());
      to.send(['answer', n, true, v]);
    } on Twice catch (e) {
      to.send([
        'answer',
        n,
        false,
        {'text': '$e', 'code': 'twice', 'id': e.id},
      ]);
    } on Refused catch (e) {
      to.send([
        'answer',
        n,
        false,
        {'text': e.text, 'code': 'refused'},
      ]);
    } catch (e) {
      to.send([
        'answer',
        n,
        false,
        {'text': '$e', 'code': 'error'},
      ]);
    }
    if (m[1] == 'close') commands.close();
  });
  to.send(commands.sendPort);
  push();
}
