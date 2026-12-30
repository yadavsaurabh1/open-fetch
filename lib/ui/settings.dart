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
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import '../core/desk.dart';
import '../core/updates.dart';
import 'format.dart';
import 'mark.dart';
import 'parts.dart';
import 'theme.dart';
import 'tools.dart';

const _days = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
const _kinds = ['video', 'music', 'pictures', 'documents', 'archives', 'programs', 'torrents'];

const _sections = <(String, String, IconData)>[
  ('General', 'Look, folders', Icons.palette_outlined),
  ('Behaviour', 'Adding links, messages, running in the background', Icons.tune_rounded),
  ('Downloads', 'Connections, queue, patience', Icons.south_rounded),
  ('Speed', 'Limits, slow mode and the weekly schedule', Icons.speed_rounded),
  ('Networks', 'Combining, mobile data, VPN, WARP, proxy', Icons.lan_outlined),
  ('Torrents', 'Port, peers, seeding', Icons.hub_outlined),
  ('About', 'Version, updates, report, backup', Icons.info_outline_rounded),
];

/// Settings in sections. Every change is saved right away; what the engine refuses is said next to the field.
class SettingsPage extends StatefulWidget {
  final App app;
  final bool wide;
  const SettingsPage({super.key, required this.app, required this.wide});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  int section = 0;
  final problems = <String, String>{};
  bool? withSystem, magnets;

  @override
  void initState() {
    super.initState();
    if (!Platform.isAndroid) {
      Desk.startsWithSystem().then((v) {
        withSystem = v;
        if (mounted) app.poke();
      });
      Desk.opensMagnets().then((v) {
        magnets = v;
        if (mounted) app.poke();
      });
    }
  }

  App get app => widget.app;
  Json get s => app.settings;

  /// Saves one changed setting. A refusal stays next to its field until the next try.
  Future<void> put(String key, Object? value) async {
    try {
      await app.saveSettings({...s, key: value});
      if (mounted) setState(() => problems.remove(key));
    } catch (e) {
      if (mounted) setState(() => problems[key] = '$e');
    }
    app.poke();
  }

  @override
  Widget build(BuildContext context) {
    final t = Tone.of(context);
    if (!widget.wide) {
      return ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          Panel(
            child: Column(
              children: [
                for (var i = 0; i < _sections.length; i++) ...[
                  if (i > 0) Divider(indent: 60, color: t.line),
                  ListTile(
                    leading: KindTile(_sections[i].$3, t.muted, size: 34),
                    title: Text(_sections[i].$1, style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600)),
                    subtitle: Text(_sections[i].$2, style: TextStyle(fontSize: 12.5, color: t.muted)),
                    trailing: Icon(Icons.chevron_right_rounded, color: t.faint),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => ListenableBuilder(
                          listenable: app,
                          builder: (context, _) => Scaffold(
                            appBar: AppBar(title: Text(_sections[i].$1)),
                            body: StatefulBuilder(
                              builder: (context, set) => ListView(
                                padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
                                children: _body(context, i, () => set(() {})),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 230,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 22, 8, 16),
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(12, 0, 0, 14),
                child: Text(
                  'Settings',
                  style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, letterSpacing: -0.3),
                ),
              ),
              for (var i = 0; i < _sections.length; i++)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 1),
                  child: Material(
                    color: section == i ? t.ink.withValues(alpha: t.dark ? 0.10 : 0.07) : Colors.transparent,
                    borderRadius: BorderRadius.circular(8),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => setState(() => section = i),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                        child: Row(
                          children: [
                            Icon(_sections[i].$3, size: 18, color: section == i ? t.accent : t.muted),
                            const SizedBox(width: 12),
                            Text(
                              _sections[i].$1,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: section == i ? FontWeight.w600 : FontWeight.w500,
                                color: section == i ? t.ink : t.muted,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        VerticalDivider(width: 1, color: t.line),
        Expanded(
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 140),
            child: ListView(
              key: ValueKey(section),
              padding: const EdgeInsets.fromLTRB(32, 26, 32, 40),
              children: [
                Align(
                  alignment: Alignment.topLeft,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 680),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          _sections[section].$1,
                          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700, letterSpacing: -0.2),
                        ),
                        const SizedBox(height: 2),
                        Text(_sections[section].$2, style: TextStyle(fontSize: 13, color: t.muted)),
                        ..._body(context, section, () => setState(() {})),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  // --- the rows ---

  Widget group(String? title, List<Widget> rows, {Widget? trailing}) {
    final t = Tone.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(4, title == null ? 16 : 24, 0, title == null ? 0 : 8),
          child: title == null
              ? null
              : Row(
                  children: [
                    Expanded(
                      child: Text(
                        title,
                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: t.muted),
                      ),
                    ),
                    ?trailing,
                  ],
                ),
        ),
        Panel(
          child: Column(
            children: [
              for (var i = 0; i < rows.length; i++) ...[if (i > 0) Divider(indent: 16, color: t.line), rows[i]],
            ],
          ),
        ),
      ],
    );
  }

  Widget row(String label, Widget control, {String? help, String? problem, bool below = false}) {
    final t = Tone.of(context);
    if (below) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 11, 12, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(label, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500)),
            if (help != null)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(help, style: TextStyle(fontSize: 12, color: t.muted, height: 1.35)),
              ),
            const SizedBox(height: 8),
            control,
            if (problem != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(problem, style: TextStyle(fontSize: 12, color: t.bad)),
              ),
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 11, 12, 11),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500)),
                if (help != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(help, style: TextStyle(fontSize: 12, color: t.muted, height: 1.35)),
                  ),
                if (problem != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Text(problem, style: TextStyle(fontSize: 12, color: t.bad)),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 16),
          control,
        ],
      ),
    );
  }

  Widget toggle(String label, String key, {String? help}) => row(
    label,
    Toggle(value: s[key] == true, onChanged: (v) => put(key, v)),
    help: help,
    problem: problems[key],
  );

  Widget look(String label, String key, {String? help}) => row(
    label,
    Toggle(value: app.look[key] == true, onChanged: (v) => app.setLook(key, v)),
    help: help,
  );

  Widget number(String label, String key, {int scale = 1, String? help, String? unit}) => row(
    label,
    _Field(
      key: ValueKey(key),
      value: '${((s[key] as num? ?? 0) / scale).round()}',
      unit: unit,
      number: true,
      bad: problems[key] != null,
      onCommit: (v) => put(key, (int.tryParse(v.trim()) ?? 0) * scale),
    ),
    help: help,
    problem: problems[key],
  );

  Widget text(String label, String key, {String? help, double width = 250, bool secret = false}) => row(
    label,
    _Field(
      key: ValueKey(key),
      value: '${s[key] ?? ''}',
      width: MediaQuery.sizeOf(context).width < 600 ? double.infinity : width,
      bad: problems[key] != null,
      secret: secret,
      onCommit: (v) => put(key, v.trim()),
    ),
    help: help,
    problem: problems[key],
    below: MediaQuery.sizeOf(context).width < 600,
  );

  Widget choice(String label, String key, Map<String, String> options, {String? help}) {
    final t = Tone.of(context);
    final now = options.containsKey(s[key]) ? s[key] as String : options.keys.first;
    return row(
      label,
      PopupMenuButton<String>(
        tooltip: '',
        initialValue: now,
        onSelected: (v) => put(key, v),
        itemBuilder: (_) => [
          for (final e in options.entries) PopupMenuItem(value: e.key, height: 38, child: Text(e.value)),
        ],
        child: Container(
          height: 36,
          padding: const EdgeInsets.only(left: 12, right: 6),
          decoration: BoxDecoration(
            color: t.dark ? t.raised : t.surface,
            border: Border.all(color: t.line),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(options[now]!, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
              Icon(Icons.unfold_more_rounded, size: 16, color: t.muted),
            ],
          ),
        ),
      ),
      help: help,
      problem: problems[key],
    );
  }

  Widget folder(
    String label,
    String value,
    void Function(String) set, {
    bool clearable = true,
    IconData? icon,
    String empty = 'Goes to the main folder',
    String clear = 'Back to the main folder',
  }) {
    final t = Tone.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
      child: Row(
        children: [
          if (icon != null) ...[Icon(icon, size: 18, color: t.muted), const SizedBox(width: 12)],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500)),
                const SizedBox(height: 2),
                Text(
                  value.isEmpty ? empty : value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: value.isEmpty ? TextStyle(fontSize: 12, color: t.faint) : mono.copyWith(color: t.muted),
                ),
              ],
            ),
          ),
          if (value.isNotEmpty && clearable)
            IconButton(tooltip: clear, icon: const Icon(Icons.close_rounded, size: 16), onPressed: () => set('')),
          if (!Platform.isAndroid)
            TextButton(
              onPressed: () async {
                final d = await getDirectoryPath(initialDirectory: value.isEmpty ? null : value);
                if (d != null) set(d);
              },
              child: const Text('Choose'),
            ),
        ],
      ),
    );
  }

  List<Widget> _body(BuildContext context, int which, VoidCallback redraw) {
    final t = Tone.of(context), st = app.state;
    final folders = (s['folders'] as Map? ?? const {}).cast<String, Object?>();
    final rules = [for (final r in s['rules'] as List? ?? const []) (r as Map).cast<String, Object?>()];
    final off = (s['offNetworks'] as List? ?? const []).cast<String>();
    const warp = {
      'never': 'Never',
      'fallback': 'When the direct way fails',
      'always': 'Whenever it runs',
      'only': 'Only through it',
    };
    switch (_sections[which].$1) {
      case 'General':
        return [
          group('Look', [
            row(
              'Theme',
              _Segments(
                value: '${app.look['mode']}',
                options: const {'system': 'System', 'light': 'Light', 'dark': 'Dark'},
                onChanged: (v) => app.setLook('mode', v),
              ),
            ),
            row(
              'Accent',
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final e in accents.entries)
                    Tooltip(
                      message: e.key,
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: () => app.setLook('accent', e.key),
                        child: Container(
                          width: 26,
                          height: 26,
                          margin: const EdgeInsets.only(left: 6),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: t.dark ? e.value.$2 : e.value.$1,
                            border: Border.all(
                              color: app.look['accent'] == e.key ? t.ink : Colors.transparent,
                              width: 2,
                              strokeAlign: BorderSide.strokeAlignOutside,
                            ),
                          ),
                          child: app.look['accent'] == e.key
                              ? Icon(Icons.check_rounded, size: 15, color: t.onAccent)
                              : null,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            look('Pure black when dark', 'black', help: 'Saves power on OLED screens'),
            look('Compact rows', 'compact', help: 'More downloads fit on the screen'),
            look('Speeds in bits', 'bits', help: 'Mbit/s, the way internet plans are sold'),
          ]),
          group('Where downloads go', [
            folder('Main folder', '${s['dir']}', (v) => put('dir', v), clearable: false, icon: Icons.folder_outlined),
            if (problems['dir'] != null) row('', const SizedBox(), problem: problems['dir']),
          ]),
          group('A folder for each kind', [
            for (final k in _kinds)
              folder(
                '${k[0].toUpperCase()}${k.substring(1)}',
                '${folders[k] ?? ''}',
                (v) => put('folders', v.isEmpty ? ({...folders}..remove(k)) : {...folders, k: v}),
              ),
          ]),
        ];
      case 'Behaviour':
        final small = MediaQuery.sizeOf(context).width < 600;
        return [
          group('Adding', [
            look(
              'Add without asking',
              'quick',
              help: 'A link that is opened or shared starts right away with the usual choices',
            ),
            look(
              'Watch the clipboard',
              'clip',
              help: Platform.isAndroid
                  ? 'Looked at when you come back to the app'
                  : 'A copied link to a file is offered for download',
            ),
            if (app.look['clip'] == true)
              row(
                'Endings that count',
                _Field(
                  key: const ValueKey('clipKinds'),
                  value: '${app.look['clipKinds'] ?? ''}',
                  width: small ? double.infinity : 300,
                  onCommit: (v) => app.setLook('clipKinds', v.trim().toLowerCase()),
                ),
                help: 'Magnet and torrent links always count',
                below: true,
              ),
          ]),
          if (!Platform.isAndroid)
            group('Links from other apps', [
              row(
                'Magnet links and torrent files open in OpenFetch',
                magnets == true
                    ? Text(
                        'Yes',
                        style: TextStyle(fontSize: 13, color: t.good, fontWeight: FontWeight.w600),
                      )
                    : OutlinedButton(
                        onPressed: () async {
                          try {
                            await Desk.openMagnets();
                            magnets = await Desk.opensMagnets();
                            if (context.mounted) say(context, 'Magnet links now open in OpenFetch');
                          } on FormatException catch (e) {
                            if (context.mounted) say(context, e.message);
                          }
                          app.poke();
                        },
                        child: const Text('Use OpenFetch'),
                      ),
                help: magnets == true
                    ? 'A click on a magnet link in the browser brings up the Add window'
                    : 'Another app, or none, takes them now',
              ),
            ]),
          group('Messages', [look('Tell me when a download finishes or fails', 'notify')]),
          // a phone is always kept working while something runs: with the screen off nothing would move
          if (!Platform.isAndroid)
            group('While downloading', [
              toggle('Keep the computer awake', 'awake', help: 'Only while something is being downloaded or seeded'),
            ]),
          if (!Platform.isAndroid)
            group('In the background', [
              look('Icon in the ${Platform.isMacOS ? 'menu bar' : 'tray'}', 'tray'),
              if (app.look['tray'] != false)
                look('Closing the window keeps OpenFetch running', 'toTray', help: 'Quit from the icon or the menu'),
              row(
                'Start with the system',
                Toggle(
                  value: withSystem == true,
                  onChanged: (v) async {
                    try {
                      await Desk.startWithSystem(v);
                      withSystem = v;
                    } on FormatException catch (e) {
                      if (context.mounted) say(context, e.message);
                    }
                    app.poke();
                  },
                ),
                help: 'Opens without a window and goes on with what was left',
              ),
            ]),
        ];
      case 'Downloads':
        return [
          group('Queue', [number('Downloads at a time', 'active', help: 'The rest wait for their turn')]),
          group('One file', [
            number('Connections', 'conns', help: 'A file is split into this many parts at most'),
            number('Smallest part', 'minPart', scale: 1024, unit: 'kB', help: 'A part is not split below this size'),
            toggle('Mark unfinished files with .part', 'partEnding'),
            toggle("Keep the server's date on the file", 'keepTime'),
          ]),
          group('Patience', [
            number(
              'Replace a silent connection after',
              'stallSeconds',
              unit: 's',
              help: 'Its part goes to another connection',
            ),
            number('Give up after', 'giveUpMinutes', unit: 'min', help: 'Without any data at all'),
          ]),
          group('How OpenFetch names itself', [
            text('User agent', 'userAgent', help: 'Some servers only answer to a browser'),
          ]),
        ];
      case 'Speed':
        return [
          group('Limits', [
            number('Download', 'down', scale: 1000, unit: 'kB/s', help: '0 means no limit'),
            number('Upload', 'up', scale: 1000, unit: 'kB/s', help: '0 means no limit'),
          ]),
          group('Slow mode', [
            toggle('Slow mode', 'slow', help: 'For when someone else needs the line. It wins over the schedule'),
            number('Download', 'slowDown', scale: 1000, unit: 'kB/s'),
            number('Upload', 'slowUp', scale: 1000, unit: 'kB/s'),
          ]),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 24, 0, 8),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Schedule',
                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: t.muted),
                      ),
                      Text(
                        'The first entry that covers the hour decides',
                        style: TextStyle(fontSize: 12, color: t.faint),
                      ),
                    ],
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: () => put('rules', [
                    ...rules,
                    {
                      'on': true,
                      'days': List.filled(7, true),
                      'from': 0,
                      'to': 360,
                      'pause': false,
                      'down': 0,
                      'up': 0,
                    },
                  ]),
                  icon: const Icon(Icons.add_rounded, size: 17),
                  label: const Text('Add an entry'),
                ),
              ],
            ),
          ),
          if (rules.isEmpty)
            Panel(
              padding: const EdgeInsets.all(18),
              child: Text(
                'No entries. Add one to pause everything or change the limits at certain hours, for example at night.',
                style: TextStyle(fontSize: 13, color: t.muted, height: 1.4),
              ),
            ),
          if (problems['rules'] != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(problems['rules']!, style: TextStyle(fontSize: 12, color: t.bad)),
            ),
          for (var i = 0; i < rules.length; i++)
            _Rule(
              key: ValueKey('rule $i ${rules.length}'),
              rule: rules[i],
              onChange: (r) => put('rules', [...rules]..[i] = r),
              onRemove: () => put('rules', [...rules]..removeAt(i)),
            ),
        ];
      case 'Networks':
        return [
          group('Several networks at once', [
            toggle(
              'Use every network that has internet',
              'combine',
              help: 'One download goes over Wi-Fi, Ethernet and the rest together',
            ),
            toggle('Use mobile data and other metered networks', 'metered'),
            toggle('Go around a VPN', 'aroundVpn', help: 'Off keeps everything inside the VPN while one is on'),
          ]),
          if (app.networks.isNotEmpty)
            group('Allowed networks', [
              for (final n in app.networks)
                row(
                  '${n['name']}',
                  Toggle(
                    value: !off.contains(n['id']),
                    onChanged: (v) => put('offNetworks', v ? ([...off]..remove(n['id'])) : [...off, '${n['id']}']),
                  ),
                  help: '${n['id']}${n['error'] != null ? ', ${n['error']}' : ''}',
                ),
            ]),
          group('OpenAir WARP', [
            text(
              'Address',
              'warpAddress',
              width: 160,
              help: st['warp'] == true ? 'OpenAir answers there right now' : 'Nothing answers there right now',
            ),
            choice('Downloads use it', 'warpDownloads', warp),
            choice('Torrents use it', 'warpTorrents', {...warp}..remove('fallback')),
          ]),
          group('Proxy', [
            choice('Kind', 'proxyKind', const {
              'none': 'None',
              'socks5': 'SOCKS5',
              'http': 'HTTP',
            }, help: '${st['proxy'] ?? ''}'.isEmpty ? null : '${st['proxy']}'),
            if ('${s['proxyKind'] ?? 'none'}' != 'none') ...[
              text('Address', 'proxyHost', width: 200),
              number('Port', 'proxyPort'),
              text('User name', 'proxyUser', width: 200, help: 'Empty when it asks for none'),
              text(
                'Password',
                'proxyPassword',
                width: 200,
                secret: true,
                help: 'Kept as plain text in the settings file and in backups',
              ),
              toggle('Downloads go through it', 'proxyDownloads'),
              toggle(
                'Torrents go through it',
                'proxyTorrents',
                help: s['proxyKind'] == 'http'
                    ? 'An HTTP proxy carries no packets: DHT, uTP and UDP trackers stay off so nothing goes around it'
                    : 'What it cannot carry stays off, so nothing goes around it',
              ),
            ],
          ]),
        ];
      case 'Torrents':
        return [
          group('Connection', [
            number('Port', 'port', help: '0 lets the system choose. Open now: ${st['port'] ?? 'none'}'),
            number('Peers for one torrent', 'maxPeers'),
            choice('Encryption', 'encryption', const {'prefer': 'Preferred', 'require': 'Required', 'off': 'Off'}),
            toggle('uTP next to TCP', 'utp', help: 'Gets through to more peers and is gentler on the line'),
            toggle(
              'Ask the router to open the port',
              'forward',
              help: [
                'Lets peers reach you from outside (UPnP, NAT-PMP)',
                if ('${st['forward'] ?? ''}'.isNotEmpty) '${st['forward']}',
                if (st['outside'] != null) 'Seen from outside as ${st['outside']}',
              ].join('. '),
            ),
          ]),
          group('Finding peers', [
            toggle('Without trackers (DHT)', 'dht', help: '${st['nodes'] ?? 0} nodes known'),
            toggle('Trade peers with peers', 'exchange'),
            toggle('Look on this network', 'local', help: 'Finds others in the same house or office'),
            row(
              'Trackers for every torrent',
              _Field(
                key: const ValueKey('trackers'),
                value: (s['trackers'] as List? ?? const []).join('\n'),
                width: double.infinity,
                lines: 4,
                bad: problems['trackers'] != null,
                onCommit: (v) => put('trackers', [
                  for (final l in v.split('\n'))
                    if (l.trim().isNotEmpty) l.trim(),
                ]),
              ),
              help: 'One address on a line. Private torrents are left alone',
              problem: problems['trackers'],
              below: true,
            ),
          ]),
          group('Watched folder', [
            folder(
              'Torrent files put here are added',
              '${s['watchDir'] ?? ''}',
              (v) => put('watchDir', v),
              icon: Icons.visibility_outlined,
              empty: 'No folder is watched',
              clear: 'Stop watching',
            ),
            if (problems['watchDir'] != null) row('', const SizedBox(), problem: problems['watchDir']),
          ]),
          group('Seeding', [
            row(
              'Stop at ratio',
              _Field(
                key: const ValueKey('ratio'),
                value: '${s['ratio'] ?? 0}',
                number: true,
                bad: problems['ratio'] != null,
                onCommit: (v) => put('ratio', double.tryParse(v.trim()) ?? 0),
              ),
              help: 'Uploaded divided by downloaded. 0 means never',
              problem: problems['ratio'],
            ),
            number('Stop after', 'seedMinutes', unit: 'min', help: '0 means never'),
            choice('When seeding ends', 'seedEnd', const {
              'stop': 'The torrent stays in the list',
              'remove': 'It leaves the list',
            }, help: 'The files stay either way'),
          ]),
        ];
      default:
        return [
          const SizedBox(height: 20),
          Panel(
            padding: const EdgeInsets.all(20),
            child: Row(
              children: [
                const Mark(size: 52),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('OpenFetch', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                      const SizedBox(height: 2),
                      Text(
                        '${appVersion.isEmpty ? 'Built by hand' : 'Version $appVersion'}. '
                        'Downloads and torrents in one place, with its own engine.',
                        style: TextStyle(fontSize: 13, color: t.muted, height: 1.4),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          group('Updates', [
            if (!updatesItself)
              row(
                'This copy was built by hand',
                const SizedBox(),
                help: 'It does not update itself. The released ones do',
              )
            else ...[
              row(
                app.newVersion == null ? 'OpenFetch $appVersion' : 'OpenFetch ${app.newVersion} is out',
                OutlinedButton(
                  onPressed: app.checkingUpdate || app.installing
                      ? null
                      : app.newVersion == null
                      ? app.checkForUpdate
                      : () {
                          app.updatePrompt = app.newVersion;
                          app.poke();
                        },
                  child: Text(
                    app.checkingUpdate
                        ? 'Looking'
                        : app.newVersion == null
                        ? 'Look now'
                        : 'Update',
                  ),
                ),
                help: app.newVersion == null ? null : 'You have $appVersion',
              ),
              look('Look for updates', 'updates', help: 'Asks GitHub for the newest release, a few times a day'),
              if (!Platform.isAndroid && app.look['updates'] != false)
                look(
                  'Small fixes install by themselves',
                  'autoUpdate',
                  help: 'When nothing is downloading and the window is closed, or at the next start. Bigger ones ask',
                ),
            ],
          ]),
          group('Helper programs for video sites', [
            for (final (name, missing) in const [
              ('yt-dlp', 'not found. Sites like YouTube need it'),
              ('ffmpeg', 'not found. Picture and sound of high qualities cannot be joined without it'),
              ('deno', 'not found. YouTube needs it next to yt-dlp'),
            ])
              row(
                name,
                name == 'yt-dlp' && !Platform.isAndroid
                    ? OutlinedButton(
                        onPressed: () => attempt(context, () async {
                          say(context, 'Fetching yt-dlp');
                          await app.ask<String>('getTool', {'name': 'yt-dlp'});
                          if (context.mounted) say(context, 'yt-dlp is in place');
                        }),
                        child: Text((st['tools'] as Map?)?[name] == null ? 'Get it' : 'Get the newest'),
                      )
                    : name == 'ffmpeg'
                    ? ffmpegButton(context, app, found: (st['tools'] as Map?)?[name] != null) ?? const SizedBox()
                    : const SizedBox(),
                help: Platform.isAndroid
                    ? 'cannot run on Android'
                    : name == 'ffmpeg' && st['tool'] != null
                    ? ffmpegProgress(app)
                    : name == 'ffmpeg' && (st['tools'] as Map?)?[name] == null
                    ? canFetchFfmpeg(app)
                          ? '$missing. Comes from the makers of yt-dlp, $ffmpegSize'
                          : '$missing. Homebrew has it: $brewFfmpeg'
                    : '${(st['tools'] as Map?)?[name] ?? missing}',
              ),
          ]),
          group('When something goes wrong', [
            row(
              'What happened lately',
              OutlinedButton(onPressed: () => _saveReport(context), child: const Text('Save a report')),
              help:
                  'Every start, stop, error and change of network of the last days, as a text file. '
                  'It names your downloads, so read it before you send it to anyone',
              below: MediaQuery.sizeOf(context).width < 600,
            ),
          ]),
          group('Backup', [
            row(
              'Settings, feeds and unfinished downloads',
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  OutlinedButton(onPressed: () => _saveBackup(context), child: const Text('Save')),
                  const SizedBox(width: 8),
                  OutlinedButton(onPressed: () => _bringBack(context), child: const Text('Bring back')),
                ],
              ),
              help: 'One file to carry to another machine. A proxy password is in it as plain text',
              below: MediaQuery.sizeOf(context).width < 600,
            ),
          ]),
          group('Right now', [
            row('Entries', Text('${app.rows.length}', style: const TextStyle(fontSize: 13, fontFeatures: figures))),
            row('Torrent port', Text('${st['port'] ?? 'not open'}', style: const TextStyle(fontSize: 13))),
            row('DHT nodes', Text('${st['nodes'] ?? 0}', style: const TextStyle(fontSize: 13, fontFeatures: figures))),
            row('Speed', Text('${speed(st['down'] as num?)} down, ${speed(st['up'] as num?)} up')),
          ]),
        ];
    }
  }

  Future<void> _saveBackup(BuildContext context) => attempt(context, () async {
    final b = await app.ask<Map>('backup', const {});
    final text = const JsonEncoder.withIndent(' ').convert(b);
    final String path;
    if (Platform.isAndroid) {
      path = '${s['dir']}/openfetch-backup.json';
    } else {
      final to = await getSaveLocation(
        suggestedName: 'openfetch-backup.json',
        acceptedTypeGroups: const [
          XTypeGroup(label: 'Backup', extensions: ['json']),
        ],
      );
      if (to == null) return;
      path = to.path;
    }
    try {
      await File(path).writeAsString(text);
    } on FileSystemException catch (e) {
      throw 'The backup could not be written: ${e.osError?.message ?? e.message}';
    }
    if (context.mounted) say(context, 'Backup saved to $path');
  });

  Future<void> _saveReport(BuildContext context) => attempt(context, () async {
    final text = await app.report();
    final String path;
    if (Platform.isAndroid) {
      path = '${s['dir']}/openfetch-report.txt';
    } else {
      final to = await getSaveLocation(
        suggestedName: 'openfetch-report.txt',
        acceptedTypeGroups: const [
          XTypeGroup(label: 'Text', extensions: ['txt']),
        ],
      );
      if (to == null) return;
      path = to.path;
    }
    try {
      await File(path).writeAsString(text);
    } on FileSystemException catch (e) {
      throw 'The report could not be written: ${e.osError?.message ?? e.message}';
    }
    if (context.mounted) say(context, 'Report saved to $path');
  });

  Future<void> _bringBack(BuildContext context) => attempt(context, () async {
    final f = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(label: 'Backup', extensions: ['json']),
      ],
    );
    if (f == null) return;
    final Object? b;
    try {
      b = jsonDecode(await f.readAsString());
    } catch (_) {
      throw 'This is not a backup made by OpenFetch';
    }
    if (b is! Map) throw 'This is not a backup made by OpenFetch';
    final r = (await app.ask<Map>('restore', {'backup': b})).cast<String, Object?>();
    await app.loadSettings();
    if (!context.mounted) return;
    final added = r['added'] as int? ?? 0, skipped = r['skipped'] as int? ?? 0;
    say(
      context,
      [
        added == 0 ? 'No downloads were added' : '$added ${added == 1 ? 'download' : 'downloads'} added, not started',
        if (skipped > 0) '$skipped already here or not usable',
        if (r['note'] != null) '${r['note']}',
      ].join('. '),
    );
  });
}

/// A box for a number or a few words. It hands the value over when the user leaves it or presses Enter.
class _Field extends StatefulWidget {
  final String value;
  final String? unit;
  final bool number, bad, secret;
  final int lines;
  final double? width;
  final void Function(String) onCommit;
  const _Field({
    super.key,
    required this.value,
    required this.onCommit,
    this.unit,
    this.number = false,
    this.bad = false,
    this.secret = false,
    this.lines = 1,
    this.width,
  });
  @override
  State<_Field> createState() => _FieldState();
}

class _FieldState extends State<_Field> {
  late final c = TextEditingController(text: widget.value);
  final focus = FocusNode();

  @override
  void initState() {
    super.initState();
    focus.addListener(() {
      if (!focus.hasFocus) _commit();
    });
  }

  @override
  void didUpdateWidget(_Field old) {
    super.didUpdateWidget(old);
    if (old.value != widget.value && !focus.hasFocus && !widget.bad) c.text = widget.value;
  }

  void _commit() {
    if (c.text.trim() != widget.value || widget.bad) widget.onCommit(c.text);
  }

  @override
  void dispose() {
    c.dispose();
    focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = Tone.of(context);
    return SizedBox(
      width: widget.width ?? (widget.unit == null ? 84 : 122),
      child: TextField(
        controller: c,
        focusNode: focus,
        keyboardType: widget.number
            ? TextInputType.number
            : widget.lines > 1
            ? TextInputType.multiline
            : TextInputType.text,
        obscureText: widget.secret,
        minLines: widget.lines > 1 ? 2 : 1,
        maxLines: widget.lines,
        textAlign: widget.number ? TextAlign.end : TextAlign.start,
        style: const TextStyle(fontSize: 13, fontFeatures: figures),
        onSubmitted: widget.lines > 1 ? null : (_) => _commit(),
        decoration: InputDecoration(
          suffixText: widget.unit,
          suffixStyle: TextStyle(fontSize: 12, color: t.faint),
          contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          enabledBorder: widget.bad
              ? OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: t.bad),
                )
              : null,
        ),
      ),
    );
  }
}

/// Two or three choices next to each other, one of them picked.
class _Segments extends StatelessWidget {
  final String value;
  final Map<String, String> options;
  final void Function(String) onChanged;
  const _Segments({required this.value, required this.options, required this.onChanged});
  @override
  Widget build(BuildContext context) {
    final t = Tone.of(context);
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(color: t.track, borderRadius: BorderRadius.circular(9)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final e in options.entries)
            GestureDetector(
              onTap: () => onChanged(e.key),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 140),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: e.key == value ? t.surface : Colors.transparent,
                  borderRadius: BorderRadius.circular(7),
                  boxShadow: e.key == value
                      ? [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.10),
                            blurRadius: 3,
                            offset: const Offset(0, 1),
                          ),
                        ]
                      : null,
                ),
                child: Text(
                  e.value,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: e.key == value ? t.ink : t.muted,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _Rule extends StatelessWidget {
  final Json rule;
  final void Function(Json) onChange;
  final VoidCallback onRemove;
  const _Rule({super.key, required this.rule, required this.onChange, required this.onRemove});

  @override
  Widget build(BuildContext context) {
    final t = Tone.of(context);
    final days = (rule['days'] as List).cast<bool>();
    final pause = rule['pause'] == true;
    Future<void> pick(String key) async {
      final m = rule[key] as int;
      final got = await showTimePicker(
        context: context,
        initialTime: TimeOfDay(hour: m ~/ 60, minute: m % 60),
      );
      if (got != null) onChange({...rule, key: got.hour * 60 + got.minute});
    }

    String hm(int m) => '${two(m ~/ 60)}:${two(m % 60)}';
    Widget time(String key) => OutlinedButton(
      onPressed: () => pick(key),
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 34),
        padding: const EdgeInsets.symmetric(horizontal: 10),
      ),
      child: Text(hm(rule[key] as int), style: const TextStyle(fontFeatures: figures)),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Panel(
        padding: const EdgeInsets.fromLTRB(14, 10, 8, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                time('from'),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Text('to', style: TextStyle(fontSize: 13, color: t.muted)),
                ),
                time('to'),
                const Spacer(),
                Toggle(value: rule['on'] == true, onChanged: (v) => onChange({...rule, 'on': v})),
                IconButton(
                  tooltip: 'Remove this entry',
                  icon: const Icon(Icons.delete_outline_rounded, size: 19),
                  onPressed: onRemove,
                ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 5,
              runSpacing: 5,
              children: [
                for (var d = 0; d < 7; d++)
                  GestureDetector(
                    onTap: () => onChange({
                      ...rule,
                      'days': [...days]..[d] = !days[d],
                    }),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 120),
                      width: 42,
                      height: 30,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: days[d] ? t.soft : Colors.transparent,
                        border: Border.all(color: days[d] ? t.accent.withValues(alpha: 0.5) : t.line),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        _days[d],
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: days[d] ? t.ink : t.faint),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _Segments(
                  value: pause ? 'pause' : 'limit',
                  options: const {'pause': 'Pause everything', 'limit': 'Set limits'},
                  onChanged: (v) => onChange({...rule, 'pause': v == 'pause'}),
                ),
                if (!pause)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.south_rounded, size: 15, color: t.muted),
                      const SizedBox(width: 4),
                      _Field(
                        value: '${(rule['down'] as int) ~/ 1000}',
                        unit: 'kB/s',
                        number: true,
                        onCommit: (v) => onChange({...rule, 'down': (int.tryParse(v.trim()) ?? 0) * 1000}),
                      ),
                      const SizedBox(width: 12),
                      Icon(Icons.north_rounded, size: 15, color: t.muted),
                      const SizedBox(width: 4),
                      _Field(
                        value: '${(rule['up'] as int) ~/ 1000}',
                        unit: 'kB/s',
                        number: true,
                        onCommit: (v) => onChange({...rule, 'up': (int.tryParse(v.trim()) ?? 0) * 1000}),
                      ),
                    ],
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
