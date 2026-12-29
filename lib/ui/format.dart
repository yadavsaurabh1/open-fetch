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

String size(num? n) {
  if (n == null || n < 0) return 'unknown';
  if (n < 1000) return '${n.toInt()} B';
  var v = n.toDouble();
  var unit = '';
  for (unit in const ['kB', 'MB', 'GB', 'TB']) {
    v /= 1000;
    if (v < 1000) break;
  }
  return '${v >= 100
      ? v.toStringAsFixed(0)
      : v >= 10
      ? v.toStringAsFixed(1)
      : v.toStringAsFixed(2)} $unit';
}

/// Speeds in bits, the way internet plans are sold, when the user asks for that.
bool speedInBits = false;

String sizeText(num? n) => size(n);

String speed(num? n) {
  if (n == null || n <= 0) return speedInBits ? '0 bit/s' : '0 B/s';
  if (!speedInBits) return '${size(n)}/s';
  var v = n * 8.0;
  var unit = 'bit/s';
  for (final u in const ['kbit/s', 'Mbit/s', 'Gbit/s']) {
    if (v < 1000) break;
    v /= 1000;
    unit = u;
  }
  return '${v >= 100 ? v.toStringAsFixed(0) : v.toStringAsFixed(1)} $unit';
}

String span(num? seconds) {
  if (seconds == null || seconds < 0) return '';
  final s = seconds.toInt();
  if (s < 60) return '$s s';
  if (s < 3600) return '${s ~/ 60} min ${s % 60} s';
  if (s < 86400) return '${s ~/ 3600} h ${s % 3600 ~/ 60} min';
  return '${s ~/ 86400} d ${s % 86400 ~/ 3600} h';
}

String two(int n) => n.toString().padLeft(2, '0');

String when(num? ms) {
  if (ms == null || ms <= 0) return 'never';
  final t = DateTime.fromMillisecondsSinceEpoch(ms.toInt()), now = DateTime.now();
  final clock = '${two(t.hour)}:${two(t.minute)}';
  if (t.year == now.year && t.month == now.month && t.day == now.day) return 'today $clock';
  return '${t.year}-${two(t.month)}-${two(t.day)} $clock';
}

String clock(num? ms) {
  if (ms == null) return '';
  final t = DateTime.fromMillisecondsSinceEpoch(ms.toInt());
  return '${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
}

String percent(num got, num of) =>
    of <= 0 ? '' : '${(got * 100 / of).clamp(0, 100).toStringAsFixed(got >= of ? 0 : 1)}%';

/// What an entry is doing, in words.
String statusText(Map<String, Object?> r) {
  final fault = r['fault'];
  if (fault is Map) return '${fault['text']}';
  final waiting = '${r['waiting'] ?? ''}';
  if (r['want'] == true && waiting.isNotEmpty) {
    return switch (waiting) {
      'queue' => 'Waiting for its turn',
      'schedule' => 'Held by the schedule',
      'network' => 'Waiting for a network',
      'metered' => 'Waiting for Wi-Fi',
      'warp' => 'Waiting for WARP',
      'proxy' => 'Waiting for the proxy',
      'retry' => 'No connection, trying again soon',
      _ => waiting,
    };
  }
  final step = '${r['step'] ?? ''}';
  if (step.isNotEmpty && const {'running', 'checking'}.contains(r['status'])) return step;
  return switch ('${r['status']}') {
    'running' || 'downloading' => 'Downloading',
    'paused' => 'Paused',
    'checking' => 'Checking',
    'metadata' => 'Getting details',
    'seeding' => 'Seeding',
    'done' => 'Done',
    'failed' => 'Failed',
    final s => s,
  };
}

/// Busy with something that has no amount to show yet: connecting, making room, joining.
bool isPreparing(Map<String, Object?> r) =>
    r['want'] == true &&
    '${r['waiting'] ?? ''}'.isEmpty &&
    ('${r['step'] ?? ''}'.isNotEmpty &&
            const {'running', 'checking'}.contains(r['status']) &&
            const {
              'Connecting',
              'Making room for the file',
              'Reading the list',
              'Putting it together',
              'Joining picture and sound',
            }.contains(r['step']) ||
        r['status'] == 'metadata');

bool isActive(Map<String, Object?> r) => const {'running', 'downloading', 'metadata', 'checking'}.contains(r['status']);
