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

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:openfetch_engine/openfetch_engine.dart';

import '../core/app.dart';
import 'format.dart';
import 'parts.dart';
import 'theme.dart';

/// Makes a torrent file from something on this machine, to share it with others.
Future<void> showMakeTorrent(BuildContext context, App app) => showDialog<void>(
  context: context,
  barrierDismissible: false,
  builder: (_) => _Make(app: app),
);

class _Make extends StatefulWidget {
  final App app;
  const _Make({required this.app});
  @override
  State<_Make> createState() => _MakeState();
}

class _MakeState extends State<_Make> {
  String path = '';
  late final trackers = TextEditingController(text: (widget.app.settings['trackers'] as List? ?? const []).join('\n'));
  final seeds = TextEditingController(), comment = TextEditingController();
  bool private = false, seed = true, working = false;
  int pieceSize = 0;
  String? problem, saved;

  List<String> _lines(TextEditingController c) => [
    for (final l in c.text.split('\n'))
      if (l.trim().isNotEmpty) l.trim(),
  ];

  Future<void> _go() async {
    final name = path.split(Platform.pathSeparator).where((p) => p.isNotEmpty).last;
    final to = await getSaveLocation(
      suggestedName: '$name.torrent',
      acceptedTypeGroups: const [
        XTypeGroup(label: 'Torrent files', extensions: ['torrent']),
      ],
    );
    if (to == null || !mounted) return;
    setState(() {
      working = true;
      problem = null;
    });
    try {
      final made = (await widget.app.ask<Map>('makeTorrent', {
        'path': path,
        'trackers': _lines(trackers),
        'webSeeds': _lines(seeds),
        'private': private,
        'comment': comment.text.trim(),
        'pieceSize': pieceSize,
        'seed': seed,
      })).cast<String, Object?>();
      await File(to.path).writeAsBytes(made['torrent'] as Uint8List);
      if (mounted) setState(() => saved = to.path);
    } on EngineError catch (e) {
      if (mounted) setState(() => problem = e.text);
    } on FileSystemException catch (e) {
      final why = e.osError?.message ?? e.message;
      if (mounted) setState(() => problem = 'The torrent file could not be written: $why');
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Tone.of(context);
    Widget label(String text) => Padding(
      padding: const EdgeInsets.only(top: 14, bottom: 6),
      child: Text(
        text,
        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: t.muted),
      ),
    );
    return ListenableBuilder(
      listenable: widget.app,
      builder: (context, _) {
        final m = (widget.app.state['making'] as Map?)?.cast<String, Object?>();
        final done = m?['done'] as int? ?? 0, total = m?['total'] as int? ?? 0;
        return AlertDialog(
          title: const Text('Make a torrent'),
          content: SizedBox(
            width: 520,
            child: saved != null
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.check_circle_outline_rounded, color: t.good),
                          const SizedBox(width: 10),
                          const Expanded(child: Text('The torrent file is written.')),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(saved!, style: mono.copyWith(color: t.muted)),
                      if (seed)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(
                            'It is in the list now and offered to others from where the files lie. Do not move them.',
                            style: TextStyle(fontSize: 12.5, color: t.muted),
                          ),
                        ),
                    ],
                  )
                : SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Panel(
                          padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  path.isEmpty ? 'Nothing chosen yet' : path,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: path.isEmpty
                                      ? TextStyle(fontSize: 13, color: t.faint)
                                      : mono.copyWith(color: t.ink),
                                ),
                              ),
                              TextButton(
                                onPressed: working
                                    ? null
                                    : () async {
                                        final f = await openFile();
                                        if (f != null) setState(() => path = f.path);
                                      },
                                child: const Text('A file'),
                              ),
                              TextButton(
                                onPressed: working
                                    ? null
                                    : () async {
                                        final d = await getDirectoryPath();
                                        if (d != null) setState(() => path = d);
                                      },
                                child: const Text('A folder'),
                              ),
                            ],
                          ),
                        ),
                        label('Trackers, one per line'),
                        TextField(
                          controller: trackers,
                          minLines: 2,
                          maxLines: 4,
                          style: mono,
                          decoration: const InputDecoration(hintText: 'udp://tracker.example:6969/announce'),
                        ),
                        label('Web addresses that have the same files (optional)'),
                        TextField(controller: seeds, minLines: 1, maxLines: 3, style: mono),
                        label('Comment (optional)'),
                        TextField(controller: comment, style: const TextStyle(fontSize: 13)),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            const Expanded(child: Text('Piece size', style: TextStyle(fontSize: 13.5))),
                            PopupMenuButton<int>(
                              tooltip: '',
                              initialValue: pieceSize,
                              onSelected: (v) => setState(() => pieceSize = v),
                              itemBuilder: (_) => [
                                const PopupMenuItem(value: 0, height: 36, child: Text('Chosen by size')),
                                for (var s = 1 << 16; s <= 1 << 24; s <<= 1)
                                  PopupMenuItem(value: s, height: 36, child: Text(size(s))),
                              ],
                              child: Padding(
                                padding: const EdgeInsets.all(6),
                                child: Text(
                                  pieceSize == 0 ? 'Chosen by size' : size(pieceSize),
                                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: t.accent),
                                ),
                              ),
                            ),
                          ],
                        ),
                        Row(
                          children: [
                            const Expanded(
                              child: Text('Private: peers only from its trackers', style: TextStyle(fontSize: 13.5)),
                            ),
                            Toggle(value: private, onChanged: (v) => setState(() => private = v)),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            const Expanded(
                              child: Text('Start offering it right away', style: TextStyle(fontSize: 13.5)),
                            ),
                            Toggle(value: seed, onChanged: (v) => setState(() => seed = v)),
                          ],
                        ),
                        if (working) ...[
                          const SizedBox(height: 14),
                          Bar(total > 0 ? done / total : 0, busy: total == 0),
                          const SizedBox(height: 6),
                          Text(
                            total > 0 ? 'Reading ${size(done)} of ${size(total)}' : 'Looking at the files',
                            style: TextStyle(fontSize: 12, color: t.muted, fontFeatures: figures),
                          ),
                        ],
                        if (problem != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 10),
                            child: Text(problem!, style: TextStyle(fontSize: 12.5, color: t.bad)),
                          ),
                      ],
                    ),
                  ),
          ),
          actions: saved != null
              ? [FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Done'))]
              : [
                  TextButton(
                    onPressed: () {
                      if (working) widget.app.ask<Object?>('stopMaking').catchError((_) => null);
                      Navigator.pop(context);
                    },
                    child: Text(working ? 'Stop' : 'Cancel'),
                  ),
                  FilledButton(onPressed: path.isEmpty || working ? null : _go, child: const Text('Make it')),
                ],
        );
      },
    );
  }
}
