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
import 'dart:typed_data';

import '../core/xml.dart';
import 'outbox.dart';

typedef Gateways = Future<List<InternetAddress>> Function();

bool _lan(InternetAddress a) {
  if (a.type != InternetAddressType.IPv4) return false;
  final r = a.rawAddress;
  return r[0] == 10 ||
      r[0] == 172 && r[1] & 0xf0 == 16 ||
      r[0] == 192 && r[1] == 168 ||
      r[0] == 169 && r[1] == 254 ||
      r[0] == 100 && r[1] & 0xc0 == 64;
}

/// The default routes in what `netstat -rn`, `ip route` or `route print 0.0.0.0` wrote.
List<InternetAddress> readRoutes(String out) {
  final found = <InternetAddress>[];
  for (final line in const LineSplitter().convert(out)) {
    final w = line.trim().split(RegExp(r'\s+'));
    String? via;
    if (w[0] == 'default') {
      via = w.skip(1).where((x) => x != 'via').firstOrNull;
    } else if (w.length > 2 && w[0] == '0.0.0.0' && w[1] == '0.0.0.0') {
      via = w[2];
    }
    final a = via == null ? null : InternetAddress.tryParse(via);
    if (a != null && a.type == InternetAddressType.IPv4 && !found.contains(a)) found.add(a);
  }
  return found;
}

/// Where the router probably is. Asks the system, and guesses x.y.z.1 when it does not say.
Future<List<InternetAddress>> findGateways() async {
  final ask = Platform.isMacOS
      ? ['netstat', '-rn']
      : Platform.isLinux
      ? ['ip', 'route']
      : Platform.isWindows
      ? ['route', 'print', '0.0.0.0']
      : null;
  if (ask != null) {
    try {
      final r = await Process.run(ask.first, ask.sublist(1)).timeout(const Duration(seconds: 2));
      final found = readRoutes('${r.stdout}');
      if (found.isNotEmpty) return found;
    } on Exception {
      // guessing is still possible
    }
  }
  final guesses = <InternetAddress>[];
  for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
    for (final a in i.addresses) {
      final r = a.rawAddress;
      if (!_lan(a) || r[0] == 169 || r[3] == 1) continue;
      final g = InternetAddress.fromRawAddress(Uint8List.fromList([r[0], r[1], r[2], 1]));
      if (!guesses.contains(g)) guesses.add(g);
    }
  }
  return guesses;
}

class _Made {
  final int port, outsidePort;
  final String how;
  final InternetAddress? outside, gateway;
  final Uri? control;
  final String kind;
  final Duration? life;
  _Made(this.port, this.how, this.outsidePort, this.outside, {this.gateway, this.control, this.kind = '', this.life});
}

class _Pmp {
  final RawDatagramSocket s;
  final int port;
  List<InternetAddress> _to = const [];
  int _op = -1;
  Completer<Datagram?>? _c;
  final _out = Outbox();

  _Pmp(this.s, this.port) {
    s.listen((e) {
      if (e != RawSocketEvent.read) return;
      for (var d = s.receive(); d != null; d = s.receive()) {
        final b = d.data;
        if (d.port != port || !_to.contains(d.address) || b.length < 4 || b[0] != 0 || b[1] != _op + 128) continue;
        if (_c?.isCompleted == false) _c!.complete(d);
      }
    }, onError: (_) {});
  }

  void close() {
    _out.close();
    s.close();
  }

  /// Sends [q] again and again, waiting twice as long each time, for [wait] in total.
  Future<Datagram?> ask(List<InternetAddress> to, Uint8List q, Duration wait) async {
    _to = to;
    _op = q[1];
    final c = _c = Completer<Datagram?>();
    final spent = Stopwatch()..start();
    var step = wait ~/ 12;
    // a timer may ring a moment early, and what is left then is no time to ask once more
    const moment = Duration(milliseconds: 5);
    while (true) {
      for (final a in to) {
        // a guessed address that cannot be reached throws, and is left out
        _out.add(() => s.send(q, a, port));
      }
      final left = wait - spent.elapsed;
      final d = await c.future.timeout(step < left ? step : left + moment, onTimeout: () => null);
      if (d != null) return d;
      if (wait - spent.elapsed < moment) return null;
      step *= 2;
    }
  }
}

Iterable<Node> _under(Node n) sync* {
  yield n;
  for (final c in n.children) {
    yield* _under(c);
  }
}

Uri? _location(Datagram d) {
  final lines = const LineSplitter().convert(latin1.decode(d.data));
  if (lines.isEmpty || !lines[0].startsWith('HTTP/1.') || !lines[0].contains(' 200')) return null;
  var where = '', what = '';
  for (final l in lines.skip(1)) {
    final c = l.indexOf(':');
    if (c < 0) continue;
    final name = l.substring(0, c).trim().toLowerCase();
    if (name == 'location') where = l.substring(c + 1).trim();
    if (name == 'st') what = l.substring(c + 1).trim();
  }
  if (!what.contains('InternetGatewayDevice')) return null;
  final u = Uri.tryParse(where);
  if (u == null || u.scheme != 'http' || u.host.isEmpty) return null;
  // anybody on the network can answer a search, so the address it names has to be nearby
  final host = InternetAddress.tryParse(u.host);
  return host != null && (host == d.address || _lan(host)) ? u : null;
}

/// Asks the router to let others reach the port we listen on.
class PortMap {
  static const _service = 'urn:schemas-upnp-org:service:';
  static const _kinds = ['WANIPConnection:2', 'WANIPConnection:1', 'WANPPPConnection:1'];

  final int pmpPort, ssdpPort;
  final InternetAddress ssdp;
  final Gateways gateways;
  final Duration lease, renew, retry, patience;

  /// '', 'NAT-PMP' or 'UPnP'.
  String how = '';
  String state = '';

  /// The public address the router says it has.
  InternetAddress? outside;

  /// The port on the router. NAT-PMP may hand out another one than was asked for.
  int outsidePort = 0;
  void Function()? onChange;

  int _port = 0, _run = 0;
  bool _refused = false;
  Timer? _timer;
  _Made? _made;
  Future<void> _busy = Future.value();

  PortMap({
    this.pmpPort = 5351,
    InternetAddress? ssdp,
    this.ssdpPort = 1900,
    this.gateways = findGateways,
    this.lease = const Duration(hours: 1),
    this.renew = const Duration(minutes: 20),
    this.retry = const Duration(minutes: 5),
    this.patience = const Duration(seconds: 3),
  }) : ssdp = ssdp ?? InternetAddress('239.255.255.250');

  /// Asks the router to send [port] (TCP and UDP) to this machine. Tries NAT-PMP, then UPnP, and
  /// renews by itself. With another port the mapping moves. How it went is in [state].
  Future<void> open(int port) {
    final run = ++_run;
    _timer?.cancel();
    _port = port;
    _show(null, 'Asking the router');
    return _busy = _busy.then((_) => _map(run));
  }

  /// Takes the mapping away again. Does not wait longer than three seconds for the router.
  Future<void> close() async {
    _run++;
    _timer?.cancel();
    _port = 0;
    _show(null, '');
    final done = _busy = _busy.then((_) => _undo());
    try {
      await done.timeout(const Duration(seconds: 3));
    } on TimeoutException {
      // it goes on by itself
    }
  }

  void _show(_Made? m, String words) {
    how = m?.how ?? '';
    outside = m?.outside;
    outsidePort = m?.outsidePort ?? 0;
    state = words;
    onChange?.call();
  }

  Future<void> _map(int run) async {
    if (run != _run) return;
    final port = _port;
    if (_made != null && _made!.port != port) await _undo();
    _refused = false;
    _Made? made;
    try {
      made = await _natPmp(port) ?? await _upnp(port);
    } on Exception {
      // the same as no answer
    }
    if (made != null) _made = made;
    if (run != _run) return;
    var next = made == null ? retry : renew;
    final life = made?.life;
    if (life != null && life < next * 2) next = life ~/ 2;
    _timer = Timer(next, () => _busy = _busy.then((_) => _map(run)));
    if (made == null) {
      _show(
        null,
        _refused ? 'The router refuses to forward port $port' : 'The router does not answer to port forwarding',
      );
    } else {
      final words = made.outsidePort == port
          ? 'The router forwards port $port'
          : 'The router forwards its port ${made.outsidePort} to port $port';
      final outer = made.outside;
      _show(made, outer != null && _lan(outer) ? '$words, but it is behind another router' : words);
    }
  }

  Future<void> _undo() async {
    final m = _made;
    _made = null;
    if (m == null) return;
    try {
      if (m.gateway != null) {
        final pmp = _Pmp(await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0), pmpPort);
        try {
          for (final op in [1, 2]) {
            await _pmpMap(pmp, [m.gateway!], op, m.port, 0, 0, patience ~/ 3);
          }
        } finally {
          pmp.close();
        }
      } else {
        final http = HttpClient()..connectionTimeout = patience;
        try {
          for (final proto in ['TCP', 'UDP']) {
            await _delete(http, m.control!, m.kind, m.outsidePort, proto);
          }
        } finally {
          http.close(force: true);
        }
      }
    } on Exception {
      // the lease ends it then
    }
  }

  // --- NAT-PMP (RFC 6886) ---

  Future<_Made?> _natPmp(int port) async {
    var to = await gateways();
    if (to.isEmpty) return null;
    final pmp = _Pmp(await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0), pmpPort);
    try {
      final udp = await _pmpMap(pmp, to, 1, port, port, lease.inSeconds, patience);
      if (udp == null) return null;
      to = [udp.$1];
      final tcp = await _pmpMap(pmp, to, 2, port, udp.$2, lease.inSeconds, patience);
      if (tcp == null) {
        await _pmpMap(pmp, to, 1, port, 0, 0, patience ~/ 3);
        return null;
      }
      final a = await pmp.ask(to, Uint8List(2), patience);
      final known = a != null && a.data.length >= 12 && a.data[2] == 0 && a.data[3] == 0;
      final outer = known ? InternetAddress.fromRawAddress(a.data.sublist(8, 12)) : null;
      final life = Duration(seconds: udp.$3 < tcp.$3 ? udp.$3 : tcp.$3);
      return _Made(port, 'NAT-PMP', tcp.$2, outer, gateway: to.first, life: life);
    } finally {
      pmp.close();
    }
  }

  /// Who answered, the port on the router and for how many seconds. Zero [secs] takes a mapping away.
  Future<(InternetAddress, int, int)?> _pmpMap(
    _Pmp pmp,
    List<InternetAddress> to,
    int op,
    int port,
    int want,
    int secs,
    Duration wait,
  ) async {
    final q = ByteData(12)
      ..setUint8(1, op)
      ..setUint16(4, port)
      ..setUint16(6, want)
      ..setUint32(8, secs);
    final d = await pmp.ask(to, q.buffer.asUint8List(), wait);
    if (d == null) return null;
    final b = ByteData.sublistView(d.data);
    final ok = b.getUint16(2) == 0 && b.lengthInBytes >= 16 && b.getUint16(8) == port;
    if (!ok || secs > 0 && (b.getUint16(10) == 0 || b.getUint32(12) == 0)) {
      _refused = true;
      return null;
    }
    return (d.address, b.getUint16(10), b.getUint32(12));
  }

  // --- UPnP ---

  Future<_Made?> _upnp(int port) async {
    for (final at in await _search()) {
      final http = HttpClient()..connectionTimeout = patience;
      String? local;
      // the router wants to hear our address as it sees it, and that is the one this connection leaves from
      http.connectionFactory = (uri, _, _) async {
        final t = await Socket.startConnect(uri.host, uri.port);
        t.socket.then((s) => local = s.address.address).ignore();
        return t;
      };
      try {
        final (code, text) = await _call(http, at);
        final root = code == 200 ? readXml(text) : null;
        if (root == null || local == null) continue;
        for (final (kind, control) in _controls(root, at)) {
          final made = await _forward(http, control, kind, port, local!);
          if (made != null) return made;
        }
      } on Exception {
        // another device may do better
      } finally {
        http.close(force: true);
      }
    }
    return null;
  }

  Future<List<Uri>> _search() async {
    var from = <InternetAddress>[];
    if (ssdp.isMulticast) {
      // one socket for every network, or the search leaves through the default one only
      try {
        from = [
          for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4))
            for (final a in i.addresses)
              if (_lan(a)) a,
        ];
      } on Exception {
        // the default network then
      }
    }
    if (from.isEmpty) from = [InternetAddress.anyIPv4];
    final found = <Uri>[];
    final first = Completer<void>();
    final socks = <RawDatagramSocket>[];
    final out = Outbox();
    try {
      for (final a in from) {
        final RawDatagramSocket s;
        try {
          s = await RawDatagramSocket.bind(a, 0);
          socks.add(s);
          s.multicastHops = 2;
        } on Exception {
          continue;
        }
        s.listen((e) {
          if (e != RawSocketEvent.read) return;
          for (var d = s.receive(); d != null; d = s.receive()) {
            final u = _location(d);
            if (u == null || found.contains(u)) continue;
            found.add(u);
            if (!first.isCompleted) first.complete();
          }
        }, onError: (_) {});
      }
      for (var i = 0; i < 2 && found.isEmpty; i++) {
        for (final s in socks) {
          for (final v in [1, 2]) {
            final q =
                'M-SEARCH * HTTP/1.1\r\n'
                'HOST: ${ssdp.address}:$ssdpPort\r\n'
                'MAN: "ssdp:discover"\r\n'
                'MX: 1\r\n'
                'ST: urn:schemas-upnp-org:device:InternetGatewayDevice:$v\r\n\r\n';
            // a network without a way there throws, and is left out
            out.add(() => s.send(latin1.encode(q), ssdp, ssdpPort));
          }
        }
        await first.future.timeout(patience ~/ 2, onTimeout: () {});
      }
      // a second router gets a moment to answer too
      if (found.isNotEmpty) await Future<void>.delayed(patience ~/ 10);
    } finally {
      out.close();
      for (final s in socks) {
        s.close();
      }
    }
    return found;
  }

  List<(String, Uri)> _controls(Node root, Uri at) {
    final named = Uri.tryParse(root.textOf('URLBase'));
    final base = named != null && named.scheme == 'http' && named.host == at.host ? named : at;
    final found = <(String, Uri)>[];
    for (final kind in _kinds) {
      for (final s in _under(root).where((n) => n.name == 'service' && n.textOf('serviceType') == '$_service$kind')) {
        final path = s.textOf('controlURL');
        if (path.isEmpty) continue;
        try {
          final to = base.resolve(path);
          if (to.scheme == 'http' && to.host == at.host) found.add(('$_service$kind', to));
        } on FormatException {
          continue;
        }
      }
    }
    return found;
  }

  Future<_Made?> _forward(HttpClient http, Uri control, String kind, int port, String local) async {
    var secs = lease.inSeconds;
    Future<int> add(String proto) async => (await _soap(http, control, kind, 'AddPortMapping', {
      'NewRemoteHost': '',
      'NewExternalPort': port,
      'NewProtocol': proto,
      'NewInternalPort': port,
      'NewInternalClient': local,
      'NewEnabled': 1,
      'NewPortMappingDescription': 'OpenFetch',
      'NewLeaseDuration': secs,
    })).$1;
    for (final proto in ['TCP', 'UDP']) {
      var e = await add(proto);
      // 725: this router only makes mappings that never run out
      if (e == 725 && secs != 0) {
        secs = 0;
        e = await add(proto);
      }
      if (e == 0) continue;
      _refused = true;
      if (proto == 'UDP') await _delete(http, control, kind, port, 'TCP');
      return null;
    }
    InternetAddress? outer;
    try {
      final (e, root) = await _soap(http, control, kind, 'GetExternalIPAddress', {});
      final a = e != 0 || root == null ? null : _under(root).where((n) => n.name == 'NewExternalIPAddress').firstOrNull;
      outer = InternetAddress.tryParse(a?.text ?? '');
    } on Exception {
      // the port is open all the same
    }
    return _Made(port, 'UPnP', port, outer, control: control, kind: kind);
  }

  Future<void> _delete(HttpClient http, Uri control, String kind, int port, String proto) => _soap(
    http,
    control,
    kind,
    'DeletePortMapping',
    {'NewRemoteHost': '', 'NewExternalPort': port, 'NewProtocol': proto},
  );

  /// Zero when the router did it, else its error code.
  Future<(int, Node?)> _soap(HttpClient http, Uri control, String kind, String what, Map<String, Object> args) async {
    final body =
        '<?xml version="1.0"?>\r\n'
        '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" '
        's:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">'
        '<s:Body><u:$what xmlns:u="$kind">'
        '${args.entries.map((e) => '<${e.key}>${e.value}</${e.key}>').join()}'
        '</u:$what></s:Body></s:Envelope>\r\n';
    final (code, text) = await _call(http, control, action: '$kind#$what', body: body);
    final root = readXml(text);
    if (code == 200) return (0, root);
    final e = root == null ? null : _under(root).where((n) => n.name == 'errorCode').firstOrNull;
    return (int.tryParse(e?.text ?? '') ?? code, root);
  }

  Future<(int, String)> _call(HttpClient http, Uri to, {String? action, String body = ''}) {
    Future<(int, String)> go() async {
      final q = await (action == null ? http.getUrl(to) : http.postUrl(to));
      q.followRedirects = false;
      if (action != null) {
        // old routers want the length up front and the names spelled their way
        final b = utf8.encode(body);
        q.headers.set('Content-Type', 'text/xml; charset="utf-8"', preserveHeaderCase: true);
        q.headers.set('SOAPAction', '"$action"', preserveHeaderCase: true);
        q.contentLength = b.length;
        q.add(b);
      }
      final r = await q.close();
      final got = BytesBuilder(copy: false);
      await for (final part in r) {
        got.add(part);
        if (got.length > 1 << 20) throw const HttpException('too long');
      }
      return (r.statusCode, decodeText(got.takeBytes()));
    }

    return go().timeout(patience);
  }
}
