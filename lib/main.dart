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

import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:window_manager/legacy.dart';

import 'core/app.dart';
import 'core/desk.dart';
import 'ui/shell.dart';
import 'ui/theme.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  final desktop = !kIsWeb && (Platform.isMacOS || Platform.isWindows || Platform.isLinux);
  final app = App();
  final before = FlutterError.onError;
  FlutterError.onError = (d) {
    app.mistake(d.exception, d.stack);
    before?.call(d);
  };
  PlatformDispatcher.instance.onError = (e, trace) {
    app.mistake(e, trace);
    return false;
  };
  Desk? desk;
  if (desktop) {
    final stateDir = '${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}state';
    final given = [
      for (final a in args)
        if (!a.startsWith('--')) a,
    ];
    // one copy runs: a second start only hands over what it was given and goes
    if (await Desk.handOver(stateDir, given)) exit(0);
    desk = Desk(app, () => _quit(app, desk));
    await desk.open(stateDir);
    app
      ..leave = () async {
        await windowManager.hide();
        await app.close();
        await desk?.close();
      }
      ..hidden = () async => !await windowManager.isVisible();
    await windowManager.ensureInitialized();
    final hidden = args.contains('--hidden');
    await windowManager.waitUntilReadyToShow(
      const WindowOptions(size: Size(1180, 760), minimumSize: Size(420, 520), title: 'OpenFetch'),
      () async {
        if (hidden) return;
        await windowManager.show();
        await windowManager.focus();
      },
    );
  }
  runApp(OpenFetch(app: app, desktop: desktop, desk: desk));
  await app.start(args);
  if (desk != null) {
    await desk.links();
    await desk.tray(app.look['tray'] != false);
    // started with the system and nowhere to sit: then the window has to show after all
    if (args.contains('--hidden') && !desk.trayOn) await desk.show();
    app.addListener(() => desk!.tray(app.look['tray'] != false));
  }
}

Future<void> _quit(App app, Desk? desk) async {
  await windowManager.hide();
  await app.close();
  await desk?.close();
  await windowManager.destroy();
}

class OpenFetch extends StatefulWidget {
  final App app;
  final bool desktop;
  final Desk? desk;
  const OpenFetch({super.key, required this.app, required this.desktop, this.desk});
  @override
  State<OpenFetch> createState() => _OpenFetchState();
}

class _OpenFetchState extends State<OpenFetch> with WindowListener {
  AppLifecycleListener? _life;

  @override
  void initState() {
    super.initState();
    // quitting from the menu or the keyboard does not close the window first
    _life = AppLifecycleListener(
      onExitRequested: () async {
        await widget.app.close();
        await widget.desk?.close();
        return AppExitResponse.exit;
      },
      onResume: widget.app.lookAtClipboard,
    );
    if (widget.desktop) {
      windowManager.addListener(this);
      // the list is saved before the window goes, so that nothing has to be checked again next time
      windowManager.setPreventClose(true);
    }
  }

  @override
  void dispose() {
    if (widget.desktop) windowManager.removeListener(this);
    _life?.dispose();
    super.dispose();
  }

  @override
  void onWindowClose() => _leave();

  Future<void> _leave() async {
    final d = widget.desk;
    // closing the window keeps things running when the icon by the clock is there to come back by
    if (d != null && d.trayOn && widget.app.look['toTray'] == true) return windowManager.hide();
    await _quit(widget.app, d);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.app,
    builder: (_, _) {
      final look = widget.app.look, accent = '${look['accent']}';
      return MaterialApp(
        title: 'OpenFetch',
        debugShowCheckedModeBanner: false,
        themeMode: switch (look['mode']) {
          'light' => ThemeMode.light,
          'dark' => ThemeMode.dark,
          _ => ThemeMode.system,
        },
        theme: themeOf(Tone.make(Brightness.light, accent)),
        darkTheme: themeOf(Tone.make(Brightness.dark, accent, black: look['black'] == true)),
        themeAnimationDuration: const Duration(milliseconds: 180),
        home: Shell(app: widget.app, onQuit: widget.desktop ? () => _quit(widget.app, widget.desk) : null),
      );
    },
  );
}
