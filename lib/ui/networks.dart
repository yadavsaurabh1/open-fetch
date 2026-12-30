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

import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../core/app.dart';
import 'format.dart';
import 'parts.dart';
import 'theme.dart';

/// Which ways out there are, which of them are used, and why the others are not.
class NetworksPage extends StatelessWidget {
  final App app;
  const NetworksPage({super.key, required this.app});

  @override
  Widget build(BuildContext context) {
    final t = Tone.of(context), s = app.state, set = app.settings;
    final off = (set['offNetworks'] as List? ?? const []).cast<String>();
    final trusted = (set['trustedNetworks'] as List? ?? const []).cast<String>();
    Future<void> trust(Json n, bool on) => app.saveSettings({
      ...set,
      'trustedNetworks': on ? [...trusted, '${n['id']}'] : ([...trusted]..remove(n['id'])),
    });
    String why(Json n) {
      if (n['used'] == true) return 'In use';
      if (n['error'] != null) return '${n['error']}';
      if (off.contains(n['id'])) return 'Switched off in the settings';
      if (n['kind'] == 'vpn') return 'A VPN is not one of several ways: it carries all of them';
      if (n['metered'] == true && set['metered'] != true) return 'Metered, and those are not allowed in the settings';
      if (s['vpn'] != null && set['aroundVpn'] != true) return 'Left alone so that nothing goes around the VPN';
      if (set['combine'] == false) return 'Only the main network is used: combining is off';
      return 'Not in use';
    }

    Widget tile(String label, String value, IconData icon, {Color? color, String? note}) => Panel(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 15, color: color ?? t.muted),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: t.muted),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700, fontFeatures: figures),
          ),
          if (note != null)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                note,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: t.muted, height: 1.3),
              ),
            ),
        ],
      ),
    );
    final limitDown = s['limitDown'] as int? ?? 0, limitUp = s['limitUp'] as int? ?? 0;
    final tiles = [
      tile(
        'Down',
        speed(s['down'] as num?),
        Icons.south_rounded,
        color: t.accent,
        note: limitDown > 0 ? 'Limited to ${speed(limitDown)}' : 'No limit',
      ),
      tile(
        'Up',
        speed(s['up'] as num?),
        Icons.north_rounded,
        note: limitUp > 0 ? 'Limited to ${speed(limitUp)}' : 'No limit',
      ),
      tile(
        'Schedule',
        s['held'] == true
            ? 'Holding'
            : (s['rule'] as int? ?? -1) >= 0
            ? 'Entry ${(s['rule'] as int) + 1}'
            : 'Free',
        Icons.schedule_rounded,
        color: s['held'] == true ? t.warn : null,
        note: s['held'] == true
            ? 'Everything is held by entry ${(s['rule'] as int) + 1}'
            : (s['rule'] as int? ?? -1) >= 0
            ? 'It sets the speed right now'
            : 'No entry covers this hour',
      ),
      tile(
        'VPN',
        s['vpn'] == null ? 'None' : '${s['vpn']}',
        Icons.vpn_lock_outlined,
        color: s['vpn'] == null ? null : t.good,
        note: s['vpn'] == null
            ? 'Nothing to stay inside of'
            : set['aroundVpn'] == true
            ? 'The settings allow going around it'
            : 'Everything stays inside it',
      ),
      tile(
        'OpenAir WARP',
        s['warp'] == true ? 'Answers' : 'Silent',
        Icons.shield_outlined,
        color: s['warp'] == true ? t.good : null,
        note: 'at ${set['warpAddress']}',
      ),
      tile('Torrents', 'Port ${s['port'] ?? 'closed'}', Icons.hub_outlined, note: '${s['nodes'] ?? 0} DHT nodes known'),
    ];
    return LayoutBuilder(
      builder: (context, box) {
        final cols = box.maxWidth >= 900
            ? 3
            : box.maxWidth >= 520
            ? 2
            : 1;
        final pad = box.maxWidth >= 600 ? 28.0 : 16.0;
        final w = (box.maxWidth - pad * 2 - (cols - 1) * 12) / cols;
        return ListView(
          padding: EdgeInsets.fromLTRB(pad, 4, pad, 28),
          children: [
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [for (final x in tiles) SizedBox(width: w, child: x)],
            ),
            if (s['problem'] != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text('${s['problem']}', style: TextStyle(fontSize: 13, color: t.bad)),
              ),
            _SpeedTest(app: app),
            const Heading('Ways out'),
            if (app.networks.isEmpty)
              Panel(
                padding: const EdgeInsets.all(16),
                child: Text(
                  'The system chooses the way. No separate networks were found.',
                  style: TextStyle(color: t.muted, fontSize: 13),
                ),
              ),
            for (final n in app.networks)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Panel(
                  padding: const EdgeInsets.all(14),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      KindTile(switch ('${n['kind']}') {
                        'wifi' => Icons.wifi_rounded,
                        'ethernet' => Icons.settings_ethernet_rounded,
                        'mobile' => Icons.signal_cellular_alt_rounded,
                        'vpn' => Icons.vpn_lock_outlined,
                        _ => Icons.lan_outlined,
                      }, n['used'] == true ? t.good : t.faint),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text('${n['name']}', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                                if (n['used'] == true) Chip2('In use', t.good),
                                if (n['default'] == true) Chip2('Main', t.muted),
                                if (n['metered'] == true) Chip2('Metered', t.warn),
                              ],
                            ),
                            if (n['used'] != true)
                              Padding(
                                padding: const EdgeInsets.only(top: 3),
                                child: Text(
                                  why(n),
                                  style: TextStyle(fontSize: 12.5, color: n['error'] != null ? t.warn : t.muted),
                                ),
                              )
                            else if (n['error'] != null)
                              Padding(
                                padding: const EdgeInsets.only(top: 3),
                                child: Text(
                                  trusted.contains(n['id'])
                                      ? 'The check says: ${n['error']}. It is used anyway, as you asked'
                                      : 'The check got through on no network, so it says nothing and all are used',
                                  style: TextStyle(fontSize: 12.5, color: t.warn),
                                ),
                              ),
                            if (n['error'] != null && !off.contains(n['id']) || trusted.contains(n['id']))
                              Padding(
                                padding: const EdgeInsets.only(top: 6),
                                child: OutlinedButton(
                                  style: OutlinedButton.styleFrom(
                                    minimumSize: const Size(0, 32),
                                    padding: const EdgeInsets.symmetric(horizontal: 12),
                                    textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                                  ),
                                  onPressed: () => attempt(context, () => trust(n, !trusted.contains(n['id']))),
                                  child: Text(trusted.contains(n['id']) ? 'Go by the check again' : 'Use it anyway'),
                                ),
                              ),
                            const SizedBox(height: 6),
                            SelectableText(
                              ['${n['id']}', ...(n['addresses'] as List? ?? const []).map((a) => '$a')].join('\n'),
                              style: mono.copyWith(color: t.muted),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            if (s['keepsBoth'] != null) _KeepBoth(app: app, on: s['keepsBoth'] == true),
          ],
        );
      },
    );
  }
}

/// Windows lets go of Wi-Fi when a cable has internet. This asks it not to.
class _KeepBoth extends StatefulWidget {
  final App app;
  final bool on;
  const _KeepBoth({required this.app, required this.on});
  @override
  State<_KeepBoth> createState() => _KeepBothState();
}

class _KeepBothState extends State<_KeepBoth> {
  bool busy = false;

  Future<void> set(bool on) async {
    setState(() => busy = true);
    await attempt(context, () async {
      await widget.app.ask<bool>('keepBoth', {'on': on});
      if (mounted) say(context, on ? 'Windows keeps both from its next restart' : 'Windows decides by itself again');
    });
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final t = Tone.of(context);
    return Panel(
      padding: const EdgeInsets.all(14),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Keep Wi-Fi when a cable is plugged in',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 3),
                Text(
                  'Windows lets go of Wi-Fi as soon as a cable has internet, which leaves nothing to combine. '
                  'Switched on, it keeps both. Windows asks for administrator rights, and it holds from the next restart.',
                  style: TextStyle(fontSize: 12.5, color: t.muted, height: 1.35),
                ),
                const SizedBox(height: 4),
                Text(
                  'Some laptops switch Wi-Fi off by themselves when a cable goes in. That is their own setting, and stays.',
                  style: TextStyle(fontSize: 12.5, color: t.faint, height: 1.35),
                ),
              ],
            ),
          ),
          const SizedBox(width: 14),
          Toggle(value: widget.on, onChanged: busy ? null : set),
        ],
      ),
    );
  }
}

/// How fast each network is on its own, and how fast they are together.
class _SpeedTest extends StatelessWidget {
  final App app;
  const _SpeedTest({required this.app});

  @override
  Widget build(BuildContext context) {
    final t = Tone.of(context);
    final test = (app.state['speedTest'] as Map?)?.cast<String, Object?>();
    final rows = [for (final r in test?['rows'] as List? ?? const []) (r as Map).cast<String, Object?>()];
    final running = test?['running'] == true;
    final names = {for (final n in app.networks) '${n['id']}': '${n['name']}'};
    final most = rows.fold(1.0, (m, r) => [m, r['down'] as num? ?? 0, r['up'] as num? ?? 0].reduce(max).toDouble());
    final alone = [
      for (final r in rows)
        if (r['together'] != true) r['down'] as num? ?? 0,
    ];
    final both = rows.where((r) => r['together'] == true && r['stage'] == 'done' && r['down'] != null).firstOrNull;
    final best = alone.isEmpty ? 0 : alone.reduce(max);

    String verdict() {
      final all = both!['down'] as num;
      if (best <= 0) return 'Only together did anything come through';
      final gain = all / best;
      return gain >= 1.1
          ? 'Together they are ${gain.toStringAsFixed(gain >= 10 ? 0 : 1)} times as fast as the best one alone'
          : 'Together they are no faster than the best one alone';
    }

    Widget figure(IconData icon, num? v, Color color) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 13, color: color),
        const SizedBox(width: 3),
        Text(
          v == null ? '–' : speed(v),
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, fontFeatures: figures),
        ),
      ],
    );

    Widget line(Json r) {
      final together = r['together'] == true, stage = '${r['stage']}';
      final down = r['down'] as num?, up = r['up'] as num?, latency = r['latency'] as num?;
      final parts = (r['downOf'] as Map? ?? const {}).entries.where((e) => (e.value as num) > 0);
      final busy = running && stage != 'waiting' && stage != 'done';
      final note = r['error'] != null
          ? '${r['error']}'
          : busy
          ? switch (stage) {
              'latency' => 'Measuring how long an answer takes',
              'upload' => 'Uploading',
              _ => 'Downloading',
            }
          : stage == 'waiting'
          ? (running ? 'Waiting for its turn' : 'Not measured')
          : together && parts.length > 1
          ? parts.map((e) => '${names[e.key] ?? e.key} ${speed(e.value as num)}').join('  +  ')
          : latency != null
          ? 'An answer takes ${latency >= 10 ? latency.round() : latency.toStringAsFixed(1)} ms'
          : '';
      return Padding(
        padding: const EdgeInsets.only(top: 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 14,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  '${r['name']}',
                  style: TextStyle(fontSize: 13.5, fontWeight: together ? FontWeight.w700 : FontWeight.w600),
                ),
                figure(Icons.south_rounded, down, t.accent),
                figure(Icons.north_rounded, up, t.muted),
              ],
            ),
            const SizedBox(height: 7),
            Bar(
              (down ?? 0) / most,
              height: together ? 6 : 4,
              color: together ? t.accent : t.accent.withValues(alpha: 0.6),
              busy: busy && down == null,
            ),
            if (note.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 5),
                child: Text(
                  note,
                  style: TextStyle(fontSize: 12, color: r['error'] != null ? t.warn : t.muted, fontFeatures: figures),
                ),
              ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Heading(
          'Speed test',
          trailing: running
              ? OutlinedButton(
                  onPressed: () => attempt(context, () => app.ask<Object?>('stopSpeedTest')),
                  child: const Text('Stop'),
                )
              : FilledButton(
                  onPressed: () => attempt(context, () => app.ask<Object?>('speedTest')),
                  child: Text(rows.isEmpty ? 'Test' : 'Test again'),
                ),
        ),
        Panel(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                rows.isEmpty
                    ? 'Measures every network that is in use on its own, and then all of them at once, the way a '
                          'download uses them. It runs against Cloudflare\'s test servers and takes about ten seconds '
                          'for each. On a fast line that is a few hundred megabytes of data.'
                    : both != null && !running
                    ? verdict()
                    : running
                    ? 'Each network on its own, then all of them at once'
                    : rows.length == 1
                    ? 'One network is in use, so there is nothing to add up'
                    : 'Stopped before the networks were measured together',
                style: TextStyle(
                  fontSize: 13,
                  height: 1.4,
                  color: both != null && !running ? t.ink : t.muted,
                  fontWeight: both != null && !running ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
              for (final r in rows) line(r),
              if (rows.isNotEmpty && !running)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    '${clock(test?['at'] as num?)}, against ${test?['server']}, ${size(test?['used'] as num?)} of data used',
                    style: TextStyle(fontSize: 12, color: t.muted, fontFeatures: figures),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
