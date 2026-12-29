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
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/system.dart';
import 'add.dart';
import 'detail.dart';
import 'feeds.dart';
import 'format.dart';
import 'list.dart';
import 'make.dart';
import 'mark.dart';
import 'networks.dart';
import 'parts.dart';
import 'settings.dart';
import 'theme.dart';
import 'update.dart';

const _pages = [
  ('Downloads', Icons.south_rounded),
  ('Feeds', Icons.rss_feed_rounded),
  ('Networks', Icons.lan_outlined),
  ('Settings', Icons.tune_rounded),
];

class Shell extends StatefulWidget {
  final App app;

  /// Ends the program, where the system leaves that to the app.
  final Future<void> Function()? onQuit;
  const Shell({super.key, required this.app, this.onQuit});
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  int page = 0;
  String filter = 'all', search = '';
  bool searching = false;
  final picked = <String>{};
  final _find = TextEditingController(), _findFocus = FocusNode();
  StreamSubscription<Json>? _links;
  StreamSubscription<String>? _notes, _finished;

  App get app => widget.app;

  @override
  void initState() {
    super.initState();
    _links = app.links.stream.listen((l) async {
      if (!mounted) return;
      var text = '${l['text'] ?? ''}';
      final torrent = l['torrent'] as Uint8List?;
      if (app.look['quick'] == true) {
        // only what could not be added by itself needs the window
        text = await app.quickAdd(text: text, torrent: torrent);
        if (text.isEmpty || !mounted) return;
        showAdd(context, app, text: text);
        return;
      }
      setState(() => page = 0);
      showAdd(context, app, text: text, torrent: torrent);
    });
    _notes = app.notes.stream.listen((n) {
      if (mounted) say(context, n);
    });
    _finished = app.finished.stream.listen(_whenDone);
    app.addListener(_askAboutUpdate);
  }

  bool _asking = false;

  Future<void> _askAboutUpdate() async {
    final v = app.updatePrompt;
    if (v == null || _asking || !mounted) return;
    _asking = true;
    await showDialog<void>(context: context, barrierDismissible: false, builder: (_) => UpdatePrompt(app, v));
    _asking = false;
  }

  static const _doneNames = {
    '': 'Nothing',
    'quit': 'Quit OpenFetch',
    'sleep': 'Put the computer to sleep',
    'off': 'Shut the computer down',
  };

  /// Everything is finished and the user asked for something to happen then. There is half a
  /// minute to say no.
  Future<void> _whenDone(String what) async {
    if (!mounted) return;
    var left = 30;
    Timer? timer;
    final go = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => StatefulBuilder(
        builder: (context, set) {
          timer ??= Timer.periodic(const Duration(seconds: 1), (_) {
            if (--left <= 0) {
              Navigator.pop(context, true);
            } else {
              set(() {});
            }
          });
          return AlertDialog(
            title: const Text('Everything is finished'),
            content: Text('${_doneNames[what]} in $left seconds.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Do it now')),
            ],
          );
        },
      ),
    );
    timer?.cancel();
    if (go != true) return;
    switch (what) {
      case 'quit':
        await widget.onQuit?.call();
      case 'sleep':
        await System.sleep();
      case 'off':
        await app.close();
        await System.shutDown();
    }
  }

  Widget _whenDoneButton() {
    final t = Tone.of(context), now = app.whenDone;
    return PopupMenuButton<String>(
      tooltip: 'When everything is finished',
      initialValue: now,
      onSelected: (v) {
        app.whenDone = v;
        app.poke();
      },
      itemBuilder: (_) => [
        const PopupMenuItem(enabled: false, height: 30, child: Text('When everything is finished')),
        for (final e in _doneNames.entries) PopupMenuItem(value: e.key, height: 38, child: Text(e.value)),
      ],
      child: Padding(
        padding: const EdgeInsets.all(6),
        child: Icon(
          now.isEmpty ? Icons.power_settings_new_rounded : Icons.power_rounded,
          size: 17,
          color: now.isEmpty ? t.muted : t.accent,
        ),
      ),
    );
  }

  Future<void> _slow() =>
      attempt(context, () => app.saveSettings({...app.settings, 'slow': app.settings['slow'] != true}));

  /// What is left of everything that runs, and the room on the disk.
  Widget _statusBar() {
    final t = Tone.of(context), s = app.state;
    var size = 0, got = 0, n = 0, speedNow = 0, starting = 0;
    for (final r in app.rows) {
      if (r['want'] != true || isDone(r)) continue;
      final total = r['size'] as int? ?? -1;
      // its size is not known yet, so it cannot be part of the sum
      if (total <= 0) {
        if ('${r['waiting'] ?? ''}'.isEmpty && r['status'] != 'failed') starting++;
        continue;
      }
      n++;
      size += total;
      got += (r['got'] as int? ?? 0).clamp(0, total);
      speedNow += r['speed'] as int? ?? 0;
    }
    final free = s['free'] as int?;
    final left = size - got;
    final style = TextStyle(fontSize: 12, color: t.muted, fontFeatures: figures);
    return Container(
      height: 34,
      padding: const EdgeInsets.symmetric(horizontal: 18),
      decoration: BoxDecoration(
        color: t.paper,
        border: Border(top: BorderSide(color: t.line)),
      ),
      child: Row(
        children: [
          if (n > 0) ...[
            SizedBox(width: 120, child: Bar(got / size, height: 4)),
            const SizedBox(width: 10),
            Flexible(
              child: Text(
                '${percent(got, size)} of $n running  ·  ${sizeText(left)} to go'
                '${speedNow > 0 ? '  ·  ${span(left ~/ speedNow)}' : ''}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: style,
              ),
            ),
          ] else
            Text(starting > 0 ? '$starting getting started' : 'Nothing is running', style: style),
          const Spacer(),
          if (free != null && left > free)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Chip2('Not enough room for what is running', t.bad),
            ),
          if (free != null) Text('${sizeText(free)} free', style: style),
        ],
      ),
    );
  }

  @override
  void dispose() {
    app.removeListener(_askAboutUpdate);
    _links?.cancel();
    _notes?.cancel();
    _finished?.cancel();
    _find.dispose();
    _findFocus.dispose();
    super.dispose();
  }

  void _add() => showAdd(context, app);

  Future<void> _paste() async {
    final text = (await Clipboard.getData('text/plain'))?.text?.trim() ?? '';
    if (!mounted) return;
    showAdd(context, app, text: text);
  }

  Future<void> _fromFile() async {
    final text = await linksFromFile(context);
    if (text != null && mounted) showAdd(context, app, text: text);
  }

  void _pick(String id) => setState(() => picked.contains(id) ? picked.remove(id) : picked.add(id));

  List<Json> get _shown => [
    for (final r in app.rows)
      if (passes(r, filter) && (search.isEmpty || '${r['name']}'.toLowerCase().contains(search))) r,
  ];

  Future<void> _all(bool run) => attempt(context, () => app.ask<Object?>('wantAll', {'run': run}));

  Future<void> _each(Iterable<Json> rows, bool run) => attempt(context, () async {
    for (final r in rows) {
      if (r['status'] != 'done') await app.ask<Object?>('want', {'id': r['id'], 'run': run});
    }
  });

  Future<void> _removeDone() => removeEntries(context, app, [
    for (final r in app.rows)
      if (r['status'] == 'done') r,
  ]);

  String get _filterName => [...states, ...kinds].where((s) => s.$1 == filter).map((s) => s.$2).firstOrNull ?? 'All';

  @override
  Widget build(BuildContext context) {
    final t = Tone.of(context);
    if (app.startProblem != null) {
      return Scaffold(
        body: Empty(icon: Icons.error_outline_rounded, title: 'OpenFetch could not start', text: '${app.startProblem}'),
      );
    }
    if (!app.ready) {
      return Scaffold(
        body: Center(child: Mark(size: 56, tile: false, color: t.faint)),
      );
    }
    picked.removeWhere((id) => app.row(id) == null);
    final mod = defaultTargetPlatformIsApple ? LogicalKeyboardKey.meta : LogicalKeyboardKey.control;
    return CallbackShortcuts(
      bindings: {
        LogicalKeySet(mod, LogicalKeyboardKey.keyN): _add,
        LogicalKeySet(mod, LogicalKeyboardKey.keyF): () {
          setState(() {
            page = 0;
            searching = true;
          });
          _findFocus.requestFocus();
        },
        if (page == 0 && !_findFocus.hasFocus) LogicalKeySet(mod, LogicalKeyboardKey.keyV): _paste,
        if (picked.isNotEmpty) const SingleActivator(LogicalKeyboardKey.escape): () => setState(picked.clear),
      },
      child: Focus(
        autofocus: true,
        child: LayoutBuilder(builder: (context, box) => box.maxWidth >= 900 ? _wide(context, box) : _narrow(context)),
      ),
    );
  }

  bool get defaultTargetPlatformIsApple =>
      Theme.of(context).platform == TargetPlatform.macOS || Theme.of(context).platform == TargetPlatform.iOS;

  // --- wide: sidebar, list, detail next to each other ---

  Widget _wide(BuildContext context, BoxConstraints box) {
    final t = Tone.of(context);
    final Widget body = switch (page) {
      1 => _titled('Feeds', 'New items that match a rule are added by themselves', FeedsPage(app: app)),
      2 => _titled('Networks', 'What OpenFetch may use to reach the internet, and why', NetworksPage(app: app)),
      3 => SettingsPage(app: app, wide: true),
      _ => _downloadsWide(context, box.maxWidth - 232),
    };
    return Scaffold(
      body: Row(
        children: [
          Container(
            width: 232,
            decoration: BoxDecoration(
              color: t.side,
              border: Border(right: BorderSide(color: t.line)),
            ),
            child: _sidebar(context),
          ),
          Expanded(child: body),
        ],
      ),
    );
  }

  Widget _titled(String title, String sub, Widget child) {
    final t = Tone.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 22, 28, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700, letterSpacing: -0.3)),
              const SizedBox(height: 2),
              Text(sub, style: TextStyle(fontSize: 13, color: t.muted)),
            ],
          ),
        ),
        Expanded(child: child),
      ],
    );
  }

  Widget _sidebar(BuildContext context) {
    final t = Tone.of(context), s = app.state, rows = app.rows;
    Widget item(String label, IconData icon, bool on, VoidCallback go, {int? count, Color? dot}) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 1),
      child: Material(
        color: on ? t.ink.withValues(alpha: t.dark ? 0.10 : 0.07) : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: go,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            child: Row(
              children: [
                Icon(icon, size: 17, color: on ? t.accent : (dot ?? t.muted)),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: on ? FontWeight.w600 : FontWeight.w500,
                      color: on ? t.ink : t.muted,
                    ),
                  ),
                ),
                if (count != null && count > 0)
                  Text(
                    '$count',
                    style: TextStyle(fontSize: 12, color: t.faint, fontFeatures: figures),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    Widget head(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 6),
      child: Text(
        text.toUpperCase(),
        style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, letterSpacing: 0.8, color: t.faint),
      ),
    );
    void show(String f) => setState(() {
      page = 0;
      filter = f;
      picked.clear();
    });
    return SafeArea(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 18, 18, 14),
            child: Row(
              children: [
                const Mark(size: 30),
                const SizedBox(width: 10),
                const Text(
                  'OpenFetch',
                  style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700, letterSpacing: -0.2),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: FilledButton.icon(
              onPressed: _add,
              icon: const Icon(Icons.add_rounded, size: 19),
              label: const Text('Add'),
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.only(bottom: 8),
              children: [
                head('Downloads'),
                for (final (id, name, icon) in states)
                  item(
                    name,
                    icon,
                    page == 0 && filter == id,
                    () => show(id),
                    count: rows.where((r) => passes(r, id)).length,
                  ),
                head('Kinds'),
                for (final (id, name, icon) in kinds)
                  if (rows.any((r) => passes(r, id)) || filter == id)
                    item(
                      name,
                      icon,
                      page == 0 && filter == id,
                      () => show(id),
                      count: rows.where((r) => passes(r, id)).length,
                    ),
                if (!rows.any((r) => kinds.any((k) => passes(r, k.$1))))
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 2),
                    child: Text('Shown once there is something', style: TextStyle(fontSize: 12, color: t.faint)),
                  ),
              ],
            ),
          ),
          // these stay in sight however short the window is
          Divider(height: 1, indent: 14, endIndent: 14, color: t.line),
          const SizedBox(height: 6),
          for (var i = 1; i < _pages.length; i++)
            item(_pages[i].$1, _pages[i].$2, page == i, () => setState(() => page = i)),
          Container(
            margin: const EdgeInsets.fromLTRB(12, 8, 12, 12),
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
            decoration: BoxDecoration(
              color: t.surface,
              border: Border.all(color: t.line),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.south_rounded, size: 14, color: t.accent),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        speed(s['down'] as num?),
                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, fontFeatures: figures),
                      ),
                    ),
                    Icon(Icons.north_rounded, size: 13, color: t.muted),
                    const SizedBox(width: 3),
                    Text(
                      speed(s['up'] as num?),
                      style: TextStyle(fontSize: 12, color: t.muted, fontFeatures: figures),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Sparkline(down: app.downHistory, up: app.upHistory, height: 34),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: Tooltip(
                        message: 'A second, slower set of limits. They are set under Settings, Speed.',
                        child: InkWell(
                          borderRadius: BorderRadius.circular(7),
                          onTap: _slow,
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 140),
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                            decoration: BoxDecoration(
                              color: s['slow'] == true ? t.soft : Colors.transparent,
                              border: Border.all(color: s['slow'] == true ? t.accent.withValues(alpha: 0.5) : t.line),
                              borderRadius: BorderRadius.circular(7),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.slow_motion_video_rounded,
                                  size: 15,
                                  color: s['slow'] == true ? t.accent : t.muted,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  s['slow'] == true ? 'Slow mode is on' : 'Slow mode',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: s['slow'] == true ? t.ink : t.muted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (!Platform.isAndroid) _whenDoneButton(),
                  ],
                ),
                if (s['held'] == true || s['vpn'] != null || s['warp'] == true) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 4,
                    runSpacing: 4,
                    children: [
                      if (s['held'] == true) Chip2('Held by schedule', t.warn),
                      if (s['vpn'] != null) Chip2('VPN', t.good),
                      if (s['warp'] == true) Chip2('WARP', t.good),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _downloadsWide(BuildContext context, double width) {
    final t = Tone.of(context);
    final open = app.selected != null && app.row(app.selected!) != null;
    final detailWidth = (width * 0.46).clamp(380.0, 620.0);
    return Column(
      children: [
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 140),
          child: picked.isEmpty ? _toolbar(context, width) : _pickedBar(context),
        ),
        Divider(color: t.line),
        Expanded(
          child: Row(
            children: [
              Expanded(
                child: Column(
                  children: [
                    Expanded(child: _list()),
                    _statusBar(),
                  ],
                ),
              ),
              TweenAnimationBuilder<double>(
                tween: Tween(end: open ? 1 : 0),
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeOutCubic,
                builder: (context, v, child) => v == 0
                    ? const SizedBox()
                    : ClipRect(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          widthFactor: v,
                          child: SizedBox(width: detailWidth, child: child),
                        ),
                      ),
                child: Container(
                  decoration: BoxDecoration(
                    color: t.surface,
                    border: Border(left: BorderSide(color: t.line)),
                  ),
                  child: Detail(app: app, onClose: () => app.select(null)),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _list() => EntryList(
    app: app,
    filter: filter,
    search: search,
    picked: picked,
    onAdd: _add,
    onPick: _pick,
    onOpen: (id) => app.select(app.selected == id ? null : id),
  );

  Widget _searchField({bool auto = false}) => TextField(
    controller: _find,
    focusNode: _findFocus,
    autofocus: auto,
    style: const TextStyle(fontSize: 13),
    decoration: InputDecoration(
      hintText: 'Search',
      prefixIcon: const Icon(Icons.search_rounded, size: 18),
      prefixIconConstraints: const BoxConstraints(minWidth: 38),
      suffixIcon: search.isEmpty
          ? null
          : IconButton(
              icon: const Icon(Icons.close_rounded, size: 16),
              onPressed: () => setState(() {
                _find.clear();
                search = '';
              }),
            ),
      suffixIconConstraints: const BoxConstraints(maxHeight: 34),
    ),
    onChanged: (v) => setState(() => search = v.trim().toLowerCase()),
  );

  Widget _sortButton() {
    final t = Tone.of(context), by = '${app.look['sort']}', down = app.look['newestFirst'] != false;
    return PopupMenuButton<String>(
      tooltip: 'Sort',
      onSelected: (v) => v == 'dir' ? app.setLook('newestFirst', !down) : app.setLook('sort', v),
      itemBuilder: (_) => [
        for (final e in sorts.entries)
          PopupMenuItem(
            value: e.key,
            height: 38,
            child: Row(
              children: [
                SizedBox(width: 24, child: e.key == by ? Icon(Icons.check_rounded, size: 16, color: t.accent) : null),
                Text(e.value),
              ],
            ),
          ),
        const PopupMenuDivider(),
        PopupMenuItem(
          value: 'dir',
          height: 38,
          child: Row(
            children: [
              SizedBox(
                width: 24,
                child: Icon(down ? Icons.south_rounded : Icons.north_rounded, size: 15, color: t.muted),
              ),
              Text(down ? 'Largest or newest first' : 'Smallest or oldest first'),
            ],
          ),
        ),
      ],
      child: Container(
        height: 38,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: t.surface,
          border: Border.all(color: t.line),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.swap_vert_rounded, size: 17, color: t.muted),
            const SizedBox(width: 6),
            Text(sorts[by] ?? 'Date added', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          ],
        ),
      ),
    );
  }

  Widget _moreButton() => PopupMenuButton<String>(
    tooltip: 'More',
    icon: const Icon(Icons.more_horiz_rounded),
    onSelected: (v) {
      switch (v) {
        case 'start':
          _all(true);
        case 'pause':
          _all(false);
        case 'done':
          _removeDone();
        case 'pick':
          setState(() => picked.addAll(_shown.map((r) => '${r['id']}')));
        case 'paste':
          _paste();
        case 'slow':
          _slow();
        case 'make':
          showMakeTorrent(context, app);
        case 'file':
          _fromFile();
      }
    },
    itemBuilder: (_) => [
      const PopupMenuItem(value: 'start', height: 38, child: Text('Start all')),
      const PopupMenuItem(value: 'pause', height: 38, child: Text('Pause all')),
      PopupMenuItem(
        value: 'slow',
        height: 38,
        child: Text(app.state['slow'] == true ? 'Leave slow mode' : 'Slow mode'),
      ),
      const PopupMenuDivider(),
      const PopupMenuItem(value: 'paste', height: 38, child: Text('Add from the clipboard')),
      const PopupMenuItem(value: 'file', height: 38, child: Text('Add links from a text file')),
      if (!Platform.isAndroid) const PopupMenuItem(value: 'make', height: 38, child: Text('Make a torrent')),
      const PopupMenuItem(value: 'pick', height: 38, child: Text('Select all shown')),
      const PopupMenuItem(value: 'done', height: 38, child: Text('Remove finished')),
    ],
  );

  Widget _toolbar(BuildContext context, double width) {
    final t = Tone.of(context), n = _shown.length;
    final roomy = width >= 760;
    return Padding(
      key: const ValueKey('tools'),
      padding: const EdgeInsets.fromLTRB(24, 16, 16, 14),
      child: Row(
        children: [
          Text(_filterName, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700, letterSpacing: -0.3)),
          const SizedBox(width: 10),
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Text(
              '$n',
              style: TextStyle(fontSize: 15, color: t.faint, fontWeight: FontWeight.w600, fontFeatures: figures),
            ),
          ),
          const Spacer(),
          SizedBox(width: roomy ? 240 : 170, child: _searchField()),
          const SizedBox(width: 8),
          _sortButton(),
          const SizedBox(width: 8),
          if (roomy) ...[
            OutlinedButton.icon(
              onPressed: () => _all(true),
              icon: const Icon(Icons.play_arrow_rounded, size: 18),
              label: const Text('Start all'),
            ),
            const SizedBox(width: 8),
            OutlinedButton.icon(
              onPressed: () => _all(false),
              icon: const Icon(Icons.pause_rounded, size: 18),
              label: const Text('Pause all'),
            ),
            const SizedBox(width: 4),
          ],
          _moreButton(),
        ],
      ),
    );
  }

  Widget _pickedBar(BuildContext context) {
    final t = Tone.of(context);
    final rows = [
      for (final r in app.rows)
        if (picked.contains(r['id'])) r,
    ];
    return Container(
      key: const ValueKey('picked'),
      color: t.soft,
      padding: const EdgeInsets.fromLTRB(12, 14, 12, 14),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Stop selecting',
            icon: const Icon(Icons.close_rounded),
            onPressed: () => setState(picked.clear),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Text('${picked.length} selected', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
          ),
          IconButton(
            tooltip: 'Select all shown',
            icon: const Icon(Icons.select_all_rounded),
            onPressed: () => setState(() => picked.addAll(_shown.map((r) => '${r['id']}'))),
          ),
          IconButton(tooltip: 'Start', icon: const Icon(Icons.play_arrow_rounded), onPressed: () => _each(rows, true)),
          IconButton(tooltip: 'Pause', icon: const Icon(Icons.pause_rounded), onPressed: () => _each(rows, false)),
          IconButton(
            tooltip: 'Remove',
            icon: Icon(Icons.delete_outline_rounded, color: t.bad),
            onPressed: () => removeEntries(context, app, rows),
          ),
        ],
      ),
    );
  }

  // --- narrow: one thing at a time, for phones and small windows ---

  Widget _narrow(BuildContext context) {
    final t = Tone.of(context), s = app.state;
    final Widget body = switch (page) {
      1 => FeedsPage(app: app),
      2 => NetworksPage(app: app),
      3 => SettingsPage(app: app, wide: false),
      _ => Column(
        children: [
          if (picked.isEmpty) _chips(context),
          Expanded(
            child: EntryList(
              app: app,
              filter: filter,
              search: search,
              picked: picked,
              onAdd: _add,
              onPick: _pick,
              onOpen: _openNarrow,
            ),
          ),
        ],
      ),
    };
    final PreferredSizeWidget bar;
    if (page == 0 && picked.isNotEmpty) {
      bar = PreferredSize(
        preferredSize: const Size.fromHeight(64),
        child: SafeArea(child: _pickedBar(context)),
      );
    } else if (page == 0 && searching) {
      bar = AppBar(
        titleSpacing: 0,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: () => setState(() {
            searching = false;
            search = '';
            _find.clear();
          }),
        ),
        title: Padding(padding: const EdgeInsets.only(right: 12), child: _searchField(auto: true)),
      );
    } else {
      bar = AppBar(
        titleSpacing: 16,
        title: page == 0
            ? Row(
                children: [
                  const Mark(size: 26),
                  const SizedBox(width: 10),
                  Flexible(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('OpenFetch', style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700)),
                        Text(
                          '↓ ${speed(s['down'] as num?)}   ↑ ${speed(s['up'] as num?)}${s['slow'] == true ? '   slow mode' : ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w500,
                            color: t.muted,
                            fontFeatures: figures,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              )
            : Text(_pages[page].$1),
        actions: page == 0
            ? [
                IconButton(
                  tooltip: 'Search',
                  icon: const Icon(Icons.search_rounded),
                  onPressed: () => setState(() => searching = true),
                ),
                IconButton(
                  tooltip: 'Sort',
                  icon: const Icon(Icons.swap_vert_rounded),
                  onPressed: () => _sortSheet(context),
                ),
                _moreButton(),
                const SizedBox(width: 4),
              ]
            : null,
      );
    }
    return Scaffold(
      appBar: bar,
      body: body,
      floatingActionButton: page == 0 && picked.isEmpty
          ? FloatingActionButton.extended(
              onPressed: _add,
              icon: const Icon(Icons.add_rounded),
              label: const Text('Add'),
            )
          : null,
      bottomNavigationBar: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: t.line)),
        ),
        child: NavigationBar(
          selectedIndex: page,
          onDestinationSelected: (i) => setState(() {
            page = i;
            picked.clear();
          }),
          destinations: [for (final (name, icon) in _pages) NavigationDestination(icon: Icon(icon), label: name)],
        ),
      ),
    );
  }

  Widget _chips(BuildContext context) {
    final t = Tone.of(context), rows = app.rows;
    Widget chip(String id, String name) {
      final on = filter == id, n = rows.where((r) => passes(r, id)).length;
      return Padding(
        padding: const EdgeInsets.only(right: 6),
        child: Material(
          color: on ? t.ink : t.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(color: on ? t.ink : t.line),
          ),
          child: InkWell(
            customBorder: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
            onTap: () => setState(() => filter = id),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              child: Text(
                n > 0 ? '$name  $n' : name,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: on ? t.paper : t.muted,
                  fontFeatures: figures,
                ),
              ),
            ),
          ),
        ),
      );
    }

    return SizedBox(
      height: 46,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(14, 4, 8, 8),
        children: [
          for (final (id, name, _) in states) chip(id, name),
          for (final (id, name, _) in kinds)
            if (rows.any((r) => passes(r, id)) || filter == id) chip(id, name),
        ],
      ),
    );
  }

  void _sortSheet(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => ListenableBuilder(
        listenable: app,
        builder: (context, _) {
          final t = Tone.of(context), by = '${app.look['sort']}', down = app.look['newestFirst'] != false;
          return SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final e in sorts.entries)
                  ListTile(
                    dense: true,
                    title: Text(e.value, style: const TextStyle(fontSize: 14)),
                    trailing: e.key == by ? Icon(Icons.check_rounded, color: t.accent) : null,
                    onTap: () => app.setLook('sort', e.key),
                  ),
                const Divider(),
                SwitchListTile(
                  dense: true,
                  title: const Text('Largest or newest first', style: TextStyle(fontSize: 14)),
                  value: down,
                  onChanged: (v) => app.setLook('newestFirst', v),
                ),
                const SizedBox(height: 8),
              ],
            ),
          );
        },
      ),
    );
  }

  void _openNarrow(String id) {
    app.select(id);
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ListenableBuilder(
          listenable: app,
          builder: (context, _) => Scaffold(
            body: SafeArea(
              child: Detail(
                app: app,
                onBack: () {
                  app.select(null);
                  Navigator.of(context).maybePop();
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
