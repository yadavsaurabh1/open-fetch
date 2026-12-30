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

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:openfetch_engine/openfetch_engine.dart';
import 'package:path_provider/path_provider.dart';

import '../ui/format.dart';
import 'system.dart';
import 'updates.dart';

typedef Json = Map<String, Object?>;

/// What the screens look at and act through. It holds the engine and the latest picture of it.
class App extends ChangeNotifier {
  Engine? _engine;
  Json state = const {};
  Json settings = const {};
  List<Json> feeds = const [];
  Json? detail;
  String? selected;
  String? startProblem;
  bool ready = false;
  Timer? _detailTimer;
  StreamSubscription<Json>? _sub;
  final _channel = const MethodChannel('openfetch');

  /// How the app looks and behaves, apart from the engine: theme, accent, order of the list.
  Json look = {
    'mode': 'system',
    'accent': 'Ember',
    'sort': 'added',
    'newestFirst': true,
    'black': false,
    'compact': false,
    'bits': false,
    'quick': false,
    'clip': false,
    'clipKinds': 'zip rar 7z iso dmg exe msi apk deb mp4 mkv mp3 flac pdf epub torrent',
    'notify': true,
    'tray': true,
    'toTray': false,
    'updates': true,
    'autoUpdate': true,
    'skipUpdate': '',
    'triedUpdate': '',
    'updateReady': '',
  };
  File? _lookFile;

  /// The speed of the last two minutes, one value a second, for the small graph.
  final List<int> downHistory = [], upHistory = [];
  DateTime _lastTick = DateTime.fromMillisecondsSinceEpoch(0);

  /// Links that arrived from outside: another app, the command line, a file that was opened.
  final links = StreamController<Json>.broadcast();
  bool _kept = false;

  /// What to do once nothing is left to fetch: '', 'quit', 'sleep' or 'off'. Chosen for this run only.
  String whenDone = '';

  /// Fires when [whenDone] is due. The screen counts down before anything happens.
  final finished = StreamController<String>.broadcast();

  /// Short words for the user about something that happened without them.
  final notes = StreamController<String>.broadcast();
  StreamSubscription<String>? _troubles;
  final _statusBefore = <String, String>{};
  bool _sawState = false, _wasBusy = false;
  _Leaving? _leaving;
  Timer? _clipTimer;
  String _clipSeen = '';

  List<Json> get rows => [
    for (final r in (state['rows'] as List? ?? const []))
      if (_leaving == null || !_leaving!.ids.contains(r['id'])) (r as Map).cast<String, Object?>(),
  ];
  Json? row(String id) => rows.where((r) => r['id'] == id).firstOrNull;
  List<Json> get networks => [
    for (final n in (state['networks'] as List? ?? const [])) (n as Map).cast<String, Object?>(),
  ];

  /// [stateDir] and [downloads] are for tests. Without them the system's usual places are taken.
  Future<void> start(List<String> args, {String? stateDir, String? downloads}) async {
    // a test's downloads are nobody's news: they stay out of the system's notifications
    _silent = stateDir != null;
    try {
      stateDir ??= '${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}state';
      _lookFile = File('$stateDir${Platform.pathSeparator}look.json');
      try {
        look = {...look, ...(jsonDecode(_lookFile!.readAsStringSync()) as Map).cast<String, Object?>()};
      } catch (_) {
        // no choices made yet
      }
      speedInBits = look['bits'] == true;
      final e = _engine = await Engine.start(stateDir, downloads ?? await _downloads());
      _sub = e.states.listen((s) {
        state = s;
        _remember();
        _afterState();
        notifyListeners();
      });
      var told = DateTime(0);
      _troubles = e.troubles.listen((_) {
        // one mistake can repeat every second: once a minute is enough to say so
        if (DateTime.now().difference(told).inSeconds < 60) return;
        told = DateTime.now();
        notes.add('Something went wrong inside OpenFetch. It carries on. Settings, About can save a report of it.');
      });
      unawaited(e.call<Object?>('note', {'text': 'The app is $_appWords'}).catchError((_) => null));
      settings = (await e.call<Map>('settings')).cast();
      feeds = [for (final f in await e.call<List>('feeds')) (f as Map).cast<String, Object?>()];
      state = (await e.call<Map>('state')).cast();
      ready = true;
      if (Platform.isAndroid) await _android();
      _watchClipboard();
      unawaited(_startUpdates());
      for (final a in args) {
        _fromOutside(a);
      }
    } catch (e) {
      startProblem = '$e';
    }
    notifyListeners();
  }

  Future<String> _downloads() async {
    if (Platform.isAndroid) {
      final shared = await _channel.invokeMethod<String>('downloads'),
          own = await _channel.invokeMethod<String>('ownFiles');
      final dir = Directory('$shared/OpenFetch');
      try {
        dir.createSync(recursive: true);
        final probe = File('${dir.path}/.probe')..writeAsStringSync('');
        probe.deleteSync();
        return dir.path;
      } on FileSystemException {
        return own ?? (await getApplicationDocumentsDirectory()).path;
      }
    }
    final d = await getDownloadsDirectory();
    if (d != null) return d.path;
    final home = Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? Directory.current.path;
    return '$home${Platform.pathSeparator}Downloads';
  }

  Future<void> _android() async {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'networks') {
        await _engine?.call<Object?>('networks', {'list': call.arguments});
      } else if (call.method == 'link') {
        _hand((call.arguments as Map).cast());
      } else if (call.method == 'all') {
        await _engine?.call<Object?>('wantAll', {'run': call.arguments == true});
      } else if (call.method == 'installFailed') {
        _installOver('${call.arguments ?? ''}');
      }
    });
    await _channel.invokeMethod<void>('askRights');
    await _channel.invokeMethod<void>('watch');
    await _holdMobile();
    final list = await _channel.invokeMethod<List>('networks');
    await _engine?.call<Object?>('networks', {'list': list ?? const []});
    final first = await _channel.invokeMethod<Map>('link');
    if (first != null) _hand(first.cast());
  }

  /// Mobile data stays up next to Wi-Fi only when the user allowed both of them.
  Future<void> _holdMobile() async {
    if (!Platform.isAndroid) return;
    await _channel.invokeMethod<void>('holdMobile', settings['metered'] == true && settings['combine'] != false);
  }

  void _remember() {
    final now = DateTime.now();
    if (now.difference(_lastTick).inMilliseconds < 900) return;
    _lastTick = now;
    downHistory.add(state['down'] as int? ?? 0);
    upHistory.add(state['up'] as int? ?? 0);
    if (downHistory.length > 120) {
      downHistory.removeAt(0);
      upHistory.removeAt(0);
    }
  }

  /// Tells the screens to draw again after something changed that only they keep.
  void poke() => notifyListeners();

  void setLook(String key, Object? value) {
    look = {...look, key: value};
    speedInBits = look['bits'] == true;
    if (key == 'clip') _watchClipboard();
    notifyListeners();
    try {
      _lookFile?.writeAsStringSync(jsonEncode(look));
    } on FileSystemException {
      // it stays for this run only
    }
  }

  /// A link, magnet or torrent file handed to the app: the add window opens with it.
  void offer(String text) => _fromOutside(text.trim());

  /// The links in a piece of text. What other apps share is often a title with a link after it.
  static List<String> linksOf(String text) => [
    for (final m in RegExp(r'''(magnet:\?[^\s"'<>]+|https?://[^\s"'<>]+)''', caseSensitive: false).allMatches(text))
      m[0]!,
  ];

  void _hand(Json m) {
    final text = m['text'];
    if (text is! String) return links.add(m);
    final found = linksOf(text).toSet();
    if (found.isNotEmpty) links.add({'text': found.join('\n')});
  }

  void _fromOutside(String a) {
    if (linksOf(a).isNotEmpty) {
      _hand({'text': a});
    } else if (a.toLowerCase().endsWith('.torrent') && File(a).existsSync()) {
      links.add({'torrent': File(a).readAsBytesSync()});
    }
  }

  // --- removing, with a moment to take it back ---

  /// Takes [rows] off the list at once and off the engine a few seconds later, unless
  /// [undoRemove] comes first. They are paused meanwhile.
  Future<void> removeSoon(List<Json> rows, {required bool files}) async {
    await _leaveNow();
    if (rows.isEmpty) return;
    final l = _leaving = _Leaving(
      {for (final r in rows) '${r['id']}'},
      {
        for (final r in rows)
          if (r['want'] == true) '${r['id']}',
      },
      files,
    );
    if (rows.any((r) => r['id'] == selected)) select(null);
    notifyListeners();
    for (final id in l.wanted) {
      try {
        await ask<Object?>('want', {'id': id, 'run': false});
      } on EngineError {
        // gone by itself
      }
    }
    l.timer = Timer(const Duration(seconds: 7), _leaveNow);
  }

  bool get canUndoRemove => _leaving != null;

  Future<void> undoRemove() async {
    final l = _leaving;
    if (l == null) return;
    l.timer?.cancel();
    _leaving = null;
    notifyListeners();
    for (final id in l.wanted) {
      try {
        await ask<Object?>('want', {'id': id, 'run': true});
      } on EngineError {
        // gone by itself
      }
    }
  }

  Future<void> _leaveNow() async {
    final l = _leaving;
    if (l == null) return;
    l.timer?.cancel();
    for (final id in l.ids) {
      try {
        await ask<Object?>('remove', {'id': id, 'files': l.files});
      } on EngineError {
        // gone by itself
      }
    }
    if (identical(_leaving, l)) _leaving = null;
    notifyListeners();
  }

  // --- the clipboard ---

  /// Copies [text] without the watcher taking it for something new.
  Future<void> copy(String text) {
    _clipSeen = text.trim();
    return Clipboard.setData(ClipboardData(text: text));
  }

  static bool get _desktop => Platform.isMacOS || Platform.isWindows || Platform.isLinux;

  void _watchClipboard() {
    _clipTimer?.cancel();
    _clipTimer = null;
    if (look['clip'] != true) return;
    // what is there when the watching starts is old news
    Clipboard.getData('text/plain').then((d) => _clipSeen = d?.text?.trim() ?? '', onError: (_) {});
    // a phone only lets the app in front read it, so there it is looked at when the app comes back
    if (_desktop) _clipTimer = Timer.periodic(const Duration(milliseconds: 1500), (_) => lookAtClipboard());
  }

  /// Which of the links in [text] the clipboard watcher takes, by the endings the user listed.
  static List<String> wantedFrom(String text, String kinds) {
    final ends = kinds.toLowerCase().split(RegExp(r'[\s,;.]+')).where((e) => e.isNotEmpty).toSet();
    return [
      for (final l in linksOf(text))
        if (l.toLowerCase().startsWith('magnet:') ||
            ends.isEmpty ||
            ends.contains((Uri.tryParse(l)?.path ?? '').split('.').last.toLowerCase()))
          l,
    ];
  }

  Future<void> lookAtClipboard() async {
    if (look['clip'] != true || !ready) return;
    final String text;
    try {
      text = (await Clipboard.getData('text/plain'))?.text?.trim() ?? '';
    } catch (_) {
      return;
    }
    if (text == _clipSeen || text.length > 20000) return;
    _clipSeen = text;
    final found = wantedFrom(text, '${look['clipKinds'] ?? ''}').toSet();
    if (found.isNotEmpty) links.add({'text': found.join('\n'), 'clip': true});
  }

  // --- adding without the window ---

  /// Adds what [text] or [torrent] holds with the usual choices. What needs a decision or went
  /// wrong comes back as the links that are left over, for the add window.
  Future<String> quickAdd({String text = '', Uint8List? torrent}) async {
    final todo = torrent != null ? [''] : [for (final l in linksOf(text)) ...expandNumbers(l)];
    final left = <String>[];
    var added = 0, twice = 0;
    String? name;
    for (final link in todo) {
      try {
        final seen = (await ask<Map>('inspect', {'text': link, 'torrent': torrent})).cast<String, Object?>();
        final Json a = {'url': link, 'torrent': seen['torrent'] ?? torrent};
        if (seen['kind'] == 'media') {
          final choices = seen['choices'] as List? ?? const [];
          if (choices.isEmpty) throw const EngineError('nothing to choose');
          final c = (choices.first as Map).cast<String, Object?>();
          if (c['how'] == 'file') {
            a['url'] = c['id'];
          } else {
            a['media'] = {
              'how': c['how'],
              'choice': c['id'],
              'sound': c['sound'],
              'title': seen['title'],
              'site': seen['site'],
              'picture': seen['picture'],
              'audioOnly': c['audioOnly'],
            };
          }
        } else if (seen['kind'] == 'file' && seen['page'] == true) {
          throw const EngineError('a page');
        }
        await ask<String>('add', a);
        added++;
        name ??= '${seen['name'] ?? ''}';
      } on EngineError catch (e) {
        if (e.code == 'twice') {
          twice++;
        } else {
          left.add(link);
        }
      }
    }
    if (added > 0) notes.add(added == 1 ? 'Added $name' : 'Added $added downloads');
    if (twice > 0 && added == 0 && left.isEmpty) notes.add('This is in the list already');
    return left.join('\n');
  }

  // --- what happened since the last look ---

  void _events() {
    final now = {for (final r in rows) '${r['id']}': r};
    if (_sawState && look['notify'] != false) {
      for (final r in now.values) {
        final was = _statusBefore[r['id']], st = '${r['status']}';
        if (was == null || was == st) continue;
        final end = st == 'done' || st == 'seeding' && const {'downloading', 'metadata', 'checking'}.contains(was);
        if (end && r['got'] != 0) {
          _tell('Finished', '${r['name']}');
        } else if (st == 'failed') {
          _tell('Failed', '${r['name']}: ${(r['fault'] as Map?)?['text'] ?? 'no reason given'}');
        }
      }
    }
    _statusBefore
      ..clear()
      ..addAll({for (final e in now.entries) e.key: '${e.value['status']}'});
    _sawState = true;

    final busy = now.values.any((r) => r['want'] == true && r['status'] != 'seeding' && r['status'] != 'done');
    if (_wasBusy && !busy && whenDone.isNotEmpty) {
      final what = whenDone;
      whenDone = '';
      finished.add(what);
    }
    _wasBusy = busy;
  }

  bool _silent = false;

  /// What the system was asked to announce, newest last. A test reads it here instead.
  final told = <String>[];

  void _tell(String title, String text) {
    told.add('$title: $text');
    if (told.length > 50) told.removeAt(0);
    if (_silent) return;
    if (Platform.isAndroid) {
      unawaited(_channel.invokeMethod<void>('notify', {'title': title, 'text': text}).catchError((_) {}));
    } else {
      unawaited(System.notify('$title: OpenFetch', text));
    }
  }

  void _afterState() {
    _events();
    if (_package != null) unawaited(_installQuietly());
    if (!Platform.isAndroid) return;
    final busy = rows
        .where((r) => const {'running', 'downloading', 'metadata', 'checking', 'seeding'}.contains(r['status']))
        .length;
    if ((busy > 0) == _kept && busy == 0) return;
    _kept = busy > 0;
    final down = state['down'] as int? ?? 0;
    unawaited(
      _channel
          .invokeMethod<void>('keepAlive', {'on': _kept, 'text': '$busy active, ${speed(down)}'})
          .catchError((_) {}),
    );
  }

  /// Any request to the engine. Throws [EngineError] with words for the user.
  Future<T> ask<T>(String method, [Json args = const {}]) {
    final e = _engine;
    if (e == null) return Future.error(const EngineError('The engine is not running'));
    return e.call<T>(method, args);
  }

  void select(String? id) {
    selected = id;
    detail = null;
    _detailTimer?.cancel();
    if (id != null) {
      _detailTimer = Timer.periodic(const Duration(seconds: 1), (_) => _loadDetail());
      _loadDetail();
    }
    notifyListeners();
  }

  Future<void> _loadDetail() async {
    final id = selected;
    if (id == null) return;
    try {
      final d = (await ask<Map>('detail', {'id': id})).cast<String, Object?>();
      if (selected != id) return;
      detail = d;
    } on EngineError {
      if (selected == id) {
        selected = null;
        detail = null;
        _detailTimer?.cancel();
      }
    }
    notifyListeners();
  }

  Future<void> refreshDetail() => _loadDetail();

  String get _appWords => 'OpenFetch ${appVersion.isEmpty ? 'built by hand' : appVersion}';

  /// What happened lately, as text to save and send to whoever looks into a problem.
  Future<String> report() => ask<String>('report', {'app': _appWords});

  int _mistakes = 0;

  /// A mistake in the app itself goes into the same journal as everything else. Some repeat with
  /// every frame, so only the first few of a run are kept.
  void mistake(Object error, StackTrace? trace) {
    if (++_mistakes > 20) return;
    final lines = '$trace'.split('\n').take(8).join('\n');
    _engine?.call<Object?>('note', {'text': 'A mistake in the app: $error\n$lines'}).catchError((_) => null);
  }

  Future<void> saveSettings(Json s) async {
    await ask<Object?>('setSettings', s);
    settings = (await ask<Map>('settings')).cast();
    await _holdMobile();
    notifyListeners();
  }

  Future<void> loadSettings() async {
    settings = (await ask<Map>('settings')).cast();
    await loadFeeds();
  }

  Future<void> saveFeeds(List<Json> list) async {
    await ask<Object?>('setFeeds', {'feeds': list});
    await loadFeeds();
  }

  Future<void> loadFeeds() async {
    feeds = [for (final f in await ask<List>('feeds')) (f as Map).cast<String, Object?>()];
    notifyListeners();
  }

  // --- updates ---

  /// The newest release as of the last look: its version and the size of each package.
  Json? update;

  /// The version the update window is asking about, if it is open.
  String? updatePrompt;
  bool checkingUpdate = false, installing = false;
  String installLine = '';

  /// Set by the window's owner: saves and closes everything, so that the app can be replaced.
  Future<void> Function()? leave;

  /// Whether the window is out of sight. A small update only goes in then, or right after a start
  /// that found it fetched already.
  Future<bool> Function()? hidden;
  String _snoozed = '';
  String? _package;
  bool _quietly = false, _fresh = false;
  Timer? _updateTimer;

  /// The version of a release that is newer than this copy, if one is known.
  String? get newVersion {
    final v = update?['version'];
    return v is String && updatesItself && isNewer(v, appVersion) ? v : null;
  }

  /// How much this copy downloads to update, in bytes.
  int? get updateSize => (update?['sizes'] as Map?)?[updateKind()] as int?;

  bool get _downloading =>
      rows.any((r) => const {'running', 'downloading', 'metadata', 'checking'}.contains(r['status']));

  // Android asks its user for every install, so nothing goes in quietly there. Neither does an
  // update that was put in before and left this copy as old as it was.
  bool _small(String v) =>
      look['autoUpdate'] != false && !Platform.isAndroid && isSmallUpdate(v, appVersion) && look['triedUpdate'] != v;

  Future<void> _startUpdates() async {
    if (!updatesItself) return;
    try {
      if (updateSource.isNotEmpty) await ask<Object?>('updatesFrom', {'source': updateSource});
    } on EngineError {
      return;
    }
    // a package that was fetched last time goes in before anything is started
    final waiting = _fresh = look['updateReady'] != '' && isNewer('${look['updateReady']}', appVersion);
    _updateTimer = Timer(Duration(seconds: waiting ? 1 : 20), () {
      if (look['updates'] != false) _lookForUpdate();
      Timer(const Duration(minutes: 1), () => _fresh = false);
      _updateTimer = Timer.periodic(const Duration(hours: 6), (_) {
        if (look['updates'] != false) _lookForUpdate();
      });
    });
  }

  Future<void> _lookForUpdate() async {
    try {
      update = (await ask<Map>('checkUpdate')).cast();
    } on EngineError {
      // no way out right now: the next look is in a few hours
      return;
    }
    final v = newVersion;
    if (v == null || installing) return;
    if (!_small(v)) {
      if (v != look['skipUpdate'] && v != _snoozed && updatePrompt == null) updatePrompt = v;
      notifyListeners();
      return;
    }
    try {
      _package = await ask<String>('getUpdate', {'kind': updateKind()});
      if (look['updateReady'] != v) setLook('updateReady', v);
    } on EngineError {
      return;
    }
    await _installQuietly();
  }

  /// A small update goes in when it is in nobody's way: nothing is coming in, and the window is
  /// closed or the app has only just started.
  Future<void> _installQuietly() async {
    final v = newVersion;
    if (_package == null || v == null || _quietly || installing || _downloading) return;
    _quietly = true;
    try {
      final out = await hidden?.call() ?? false;
      if (!out && !(_fresh && look['updateReady'] == v)) return;
      if (_downloading) return;
      await installUpdate(hidden: out);
    } finally {
      _quietly = false;
    }
  }

  /// Asked for by the user. Says what it found.
  Future<void> checkForUpdate() async {
    if (!updatesItself || checkingUpdate) return;
    checkingUpdate = true;
    notifyListeners();
    try {
      update = (await ask<Map>('checkUpdate')).cast();
      final v = newVersion;
      if (v == null) {
        notes.add('OpenFetch $appVersion is the newest');
      } else {
        updatePrompt = v;
      }
    } on EngineError catch (e) {
      notes.add(e.text);
    } finally {
      checkingUpdate = false;
      notifyListeners();
    }
  }

  void dismissUpdate({required bool skip}) {
    final v = updatePrompt;
    updatePrompt = null;
    if (v != null) {
      if (skip) {
        setLook('skipUpdate', v);
      } else {
        _snoozed = v;
      }
    }
    notifyListeners();
  }

  /// Fetches the newest release, puts it in place of this copy and starts it.
  Future<void> installUpdate({bool hidden = false}) async {
    final v = newVersion;
    if (v == null || installing) return;
    installing = true;
    installLine = 'Downloading OpenFetch $v';
    notifyListeners();
    try {
      final kind = updateKind();
      final path = _package ?? await ask<String>('getUpdate', {'kind': kind});
      installLine = Platform.isAndroid ? 'Handing OpenFetch $v to Android' : 'Installing OpenFetch $v';
      notifyListeners();
      if (Platform.isAndroid) {
        // Android takes it from here and stops the app itself when the user agrees
        await _channel.invokeMethod<void>('install', {'path': path});
        return;
      }
      final swap = await stageUpdate(kind, File(path), hidden: hidden);
      // remembered first: if this copy is still the old one next time, the update did not take
      setLook('triedUpdate', v);
      setLook('updateReady', '');
      await (leave ?? close)();
      await swap();
      exit(0);
    } on EngineError catch (e) {
      _installOver(e.text);
    } on FormatException catch (e) {
      _installOver(e.message);
    } catch (e) {
      _installOver('$e');
    }
  }

  void _installOver(String why) {
    installing = false;
    installLine = '';
    updatePrompt = null;
    _package = null;
    if (why.isNotEmpty) notes.add('The update did not go in: $why');
    notifyListeners();
  }

  Future<void> close() async {
    _updateTimer?.cancel();
    _clipTimer?.cancel();
    await _leaveNow();
    _detailTimer?.cancel();
    await _sub?.cancel();
    await _troubles?.cancel();
    await _engine?.close();
    _engine = null;
  }
}

class _Leaving {
  final Set<String> ids, wanted;
  final bool files;
  Timer? timer;
  _Leaving(this.ids, this.wanted, this.files);
}
