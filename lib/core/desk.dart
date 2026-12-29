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

// The window package keeps its older calls for now; they are used here until its new ones are tried on all platforms.
// ignore_for_file: deprecated_member_use

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:launch_at_startup/legacy.dart';
import 'package:tray_manager/legacy.dart';
import 'package:window_manager/legacy.dart';

import '../ui/format.dart';
import 'app.dart';

/// What only desktops have: one running copy that later starts hand their links to, the icon
/// next to the clock, and starting together with the system.
class Desk with TrayListener {
  final App app;
  final Future<void> Function() quit;
  ServerSocket? _door;
  File? _note;
  bool _tray = false;
  String _menu = '';
  Timer? _timer;
  Desk(this.app, this.quit);

  static File _noteIn(String stateDir) => File('$stateDir${Platform.pathSeparator}running');

  /// Gives [args] to the copy that runs already. False when there is none.
  static Future<bool> handOver(String stateDir, List<String> args) async {
    Socket? s;
    try {
      final lines = _noteIn(stateDir).readAsLinesSync();
      s = await Socket.connect(
        InternetAddress.loopbackIPv4,
        int.parse(lines[0]),
        timeout: const Duration(milliseconds: 600),
      );
      s.writeln(jsonEncode({'key': lines[1], 'args': args}));
      await s.flush();
      final answer = await utf8.decoder.bind(s).join().timeout(const Duration(seconds: 3));
      return answer.trim() == 'ok';
    } catch (_) {
      return false;
    } finally {
      s?.destroy();
    }
  }

  /// Becomes the copy that the others report to.
  Future<void> open(String stateDir) async {
    try {
      final door = _door = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final r = Random.secure();
      final key = [for (var i = 0; i < 16; i++) r.nextInt(256).toRadixString(16).padLeft(2, '0')].join();
      _note = _noteIn(stateDir)
        ..createSync(recursive: true)
        ..writeAsStringSync('${door.port}\n$key\n');
      door.listen((c) async {
        try {
          final line = await utf8.decoder
              .bind(c)
              .transform(const LineSplitter())
              .first
              .timeout(const Duration(seconds: 3));
          final m = jsonDecode(line);
          if (m is! Map || m['key'] != key) return;
          c.writeln('ok');
          await c.flush();
          await show();
          for (final a in m['args'] as List? ?? const []) {
            app.offer('$a');
          }
        } catch (_) {
          // someone else knocked: nothing happens
        } finally {
          c.destroy();
        }
      });
    } on SocketException {
      // without the door a second start simply opens a second window
    }
  }

  Future<void> show() async {
    await windowManager.show();
    if (await windowManager.isMinimized()) await windowManager.restore();
    await windowManager.focus();
  }

  bool get trayOn => _tray;

  Future<void> tray(bool on) async {
    if (on == _tray) return;
    _tray = on;
    try {
      if (on) {
        await trayManager.setIcon(
          Platform.isMacOS ? 'assets/tray.png' : 'assets/icon.png',
          isTemplate: Platform.isMacOS,
        );
        trayManager.addListener(this);
        _menu = '';
        await _refresh();
        _timer = Timer.periodic(const Duration(seconds: 2), (_) => _refresh());
      } else {
        _timer?.cancel();
        trayManager.removeListener(this);
        await trayManager.destroy();
      }
    } catch (_) {
      // a desktop without a place for such icons
      _tray = false;
    }
  }

  Future<void> _refresh() async {
    if (!_tray) return;
    final s = app.state, slow = s['slow'] == true, busy = app.rows.where(isActive).length;
    final key = '$slow';
    try {
      if (key != _menu) {
        _menu = key;
        await trayManager.setContextMenu(
          Menu(
            items: [
              MenuItem(key: 'show', label: 'Show OpenFetch'),
              MenuItem.separator(),
              MenuItem(key: 'start', label: 'Start all'),
              MenuItem(key: 'pause', label: 'Pause all'),
              MenuItem.checkbox(key: 'slow', label: 'Slow mode', checked: slow),
              MenuItem.separator(),
              MenuItem(key: 'quit', label: 'Quit'),
            ],
          ),
        );
      }
      await trayManager.setToolTip(
        busy == 0
            ? 'OpenFetch'
            : 'OpenFetch: $busy running, ${speed(s['down'] as num?)} down, ${speed(s['up'] as num?)} up',
      );
    } catch (_) {
      // the icon went away with the panel
    }
  }

  @override
  void onTrayIconMouseDown() => Platform.isMacOS ? trayManager.popUpContextMenu() : show();

  @override
  void onTrayIconRightMouseDown() => trayManager.popUpContextMenu();

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    switch (menuItem.key) {
      case 'show':
        show();
      case 'start':
        app.ask<Object?>('wantAll', {'run': true}).catchError((_) => null);
      case 'pause':
        app.ask<Object?>('wantAll', {'run': false}).catchError((_) => null);
      case 'slow':
        app.saveSettings({...app.settings, 'slow': app.settings['slow'] != true}).catchError((_) {});
      case 'quit':
        quit();
    }
  }

  static const _native = MethodChannel('openfetch');

  /// macOS hands magnet links and torrent files over as events, not as words at the start.
  /// Called once the app can take them.
  Future<void> links() async {
    if (!Platform.isMacOS) return;
    _native.setMethodCallHandler((call) async {
      if (call.method != 'link') return;
      app.offer('${call.arguments}');
      await show();
    });
    try {
      for (final l in await _native.invokeMethod<List>('links') ?? const []) {
        app.offer('$l');
      }
    } on Exception {
      // an older shell around the app: then only what came at the start counts
    }
  }

  static String get _desktopFile =>
      '${Platform.environment['XDG_DATA_HOME'] ?? '${Platform.environment['HOME']}/.local/share'}/applications/app.openfetch.openfetch.desktop';

  /// Whether a click on a magnet link somewhere else opens this app. Null when that cannot be told.
  static Future<bool?> opensMagnets() async {
    try {
      if (Platform.isMacOS) return await _native.invokeMethod<bool>('opensMagnets');
      if (Platform.isWindows) {
        final r = await Process.run('reg', ['query', r'HKCU\Software\Classes\magnet\shell\open\command', '/ve']);
        return r.exitCode == 0 && '${r.stdout}'.toLowerCase().contains(Platform.resolvedExecutable.toLowerCase());
      }
      final r = await Process.run('xdg-mime', ['query', 'default', 'x-scheme-handler/magnet']);
      return r.exitCode == 0 && '${r.stdout}'.trim() == 'app.openfetch.openfetch.desktop';
    } on Exception {
      return null;
    }
  }

  /// Makes this app the one for magnet links, and offers it for torrent files. Throws with words
  /// for the user when the system does not go along.
  static Future<void> openMagnets() async {
    Never no(Object why) => throw FormatException('The system did not take the change: $why');
    final exe = _program;
    try {
      if (Platform.isMacOS) {
        final problem = await _native.invokeMethod<String>('openMagnets');
        if (problem != null) no(problem);
      } else if (Platform.isWindows) {
        Future<void> reg(String key, String name, String value) async {
          final r = await Process.run('reg', [
            'add',
            'HKCU\\Software\\Classes\\$key',
            if (name.isEmpty) '/ve' else ...['/v', name],
            '/d',
            value,
            '/f',
          ]);
          if (r.exitCode != 0) no('${r.stderr}'.trim());
        }

        final open = '"$exe" "%1"';
        await reg('magnet', '', 'URL:Magnet link');
        await reg('magnet', 'URL Protocol', '');
        await reg('magnet\\shell\\open\\command', '', open);
        await reg('OpenFetch.torrent', '', 'Torrent file');
        await reg('OpenFetch.torrent\\shell\\open\\command', '', open);
        await reg('.torrent\\OpenWithProgids', 'OpenFetch.torrent', '');
      } else {
        final f = File(_desktopFile)..parent.createSync(recursive: true);
        f.writeAsStringSync(
          '[Desktop Entry]\nType=Application\nName=OpenFetch\nGenericName=Download Manager\n'
          'Comment=Downloads and torrents in one place\nExec="$exe" %U\nIcon=app.openfetch.openfetch\n'
          'Terminal=false\nCategories=Network;FileTransfer;P2P;\n'
          'MimeType=x-scheme-handler/magnet;application/x-bittorrent;\n'
          'StartupWMClass=app.openfetch.openfetch\nStartupNotify=true\n',
        );
        for (final kind in ['x-scheme-handler/magnet', 'application/x-bittorrent']) {
          final r = await Process.run('xdg-mime', ['default', 'app.openfetch.openfetch.desktop', kind]);
          if (r.exitCode != 0) no('${r.stderr}'.trim());
        }
      }
    } on FormatException {
      rethrow;
    } on Exception catch (e) {
      no(e);
    }
  }

  /// The file that starts the app. An AppImage runs from a folder that is gone afterwards, so there it
  /// is the AppImage itself.
  static String get _program =>
      (Platform.isLinux ? Platform.environment['APPIMAGE'] : null) ?? Platform.resolvedExecutable;

  static void _setup() => launchAtStartup.setup(appName: 'OpenFetch', appPath: _program, args: const ['--hidden']);

  static Future<bool> startsWithSystem() async {
    try {
      _setup();
      return await launchAtStartup.isEnabled();
    } catch (_) {
      return false;
    }
  }

  /// Throws with words for the user when the system does not go along.
  static Future<void> startWithSystem(bool on) async {
    try {
      _setup();
      if (!await (on ? launchAtStartup.enable() : launchAtStartup.disable())) {
        throw const FormatException('The system did not take the change');
      }
    } on FormatException {
      rethrow;
    } catch (e) {
      throw FormatException('The system did not take the change: $e');
    }
  }

  Future<void> close() async {
    _timer?.cancel();
    await _door?.close();
    try {
      _note?.deleteSync();
    } on FileSystemException {
      // gone already
    }
    if (_tray) {
      try {
        await trayManager.destroy();
      } catch (_) {
        // nothing to take away
      }
    }
  }
}
