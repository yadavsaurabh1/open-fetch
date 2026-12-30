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
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../torrent/address.dart';
import 'http.dart';
import 'native.dart';
import 'rate.dart';
import 'socks.dart';

enum NetKind { wifi, ethernet, mobile, vpn, warp, other }

/// One of the device's ways to the internet.
class Network {
  final String id, name;
  final NetKind kind;
  final List<InternetAddress> addresses;
  final bool metered, isDefault;
  final int index;
  final int? handle;
  final Socks? proxy;

  const Network(
    this.id,
    this.name,
    this.kind, {
    this.addresses = const [],
    this.metered = false,
    this.isDefault = false,
    this.index = 0,
    this.handle,
    this.proxy,
  });

  /// Leaves the choice of the way to the system.
  static const system = Network('system', 'System default', NetKind.other, isDefault: true);

  static Network warp(PeerAddress at) => Network('warp', 'OpenAir WARP', NetKind.warp, proxy: Socks(at));

  Future<List<InternetAddress>> lookup(String host) async {
    final ip = InternetAddress.tryParse(host);
    if (ip != null) return [ip];
    if (proxy != null) return _lookupThere(host);
    final h = handle;
    final all = h == null ? await InternetAddress.lookup(host) : await _lookupAside(h, host);
    if (all.isEmpty) throw SocketException('Could not find $host');
    if (addresses.isEmpty) return all;
    // an address of a kind that this network doesn't have can't be reached over it
    final kinds = {for (final a in addresses) a.type};
    final fit = [
      for (final a in all)
        if (kinds.contains(a.type)) a,
    ];
    return fit.isEmpty ? all : fit;
  }

  static final _found = <String, (int, List<InternetAddress>)>{};

  /// Asking the system would tell the network around the proxy what is being looked for, so the
  /// question goes through the proxy too, as DNS over HTTPS.
  Future<List<InternetAddress>> _lookupThere(String host) async {
    if (_found['$id $host'] case (final until, final ips) when until > ticks()) return ips;
    final r = await fetch(
      this,
      Uri.https('cloudflare-dns.com', '/dns-query', {'name': host, 'type': 'A'}),
      headers: const {'Accept': 'application/dns-json'},
      timeout: const Duration(seconds: 10),
    );
    final d = r.code == 200 ? jsonDecode(utf8.decode(r.body)) : null;
    final out = [
      if (d is Map && d['Answer'] is List)
        for (final a in d['Answer'] as List)
          if (a is Map && a['type'] == 1) ?InternetAddress.tryParse('${a['data']}'),
    ];
    if (out.isEmpty) throw SocketException('Could not find $host');
    if (_found.length > 500) _found.clear();
    _found['$id $host'] = (ticks() + 300000, out);
    return out;
  }

  /// Tries the addresses one after the other. The next one doesn't wait for a slow one to fail.
  Future<Pipe> connect(List<InternetAddress> to, int port, {Duration timeout = const Duration(seconds: 20)}) {
    final done = Completer<Pipe>();
    var next = 0, open = 0;
    Object? first;
    Timer? timer;
    void go() {
      timer?.cancel();
      if (done.isCompleted || next >= to.length) return;
      final ip = to[next++];
      open++;
      if (next < to.length) timer = Timer(const Duration(milliseconds: 400), go);
      _one(ip, port, timeout).then<void>(
        (p) {
          if (done.isCompleted) {
            p.socket.close();
            return;
          }
          timer?.cancel();
          done.complete(p);
        },
        onError: (Object e) {
          open--;
          first ??= e;
          if (done.isCompleted) return;
          if (next < to.length) return go();
          if (open == 0) done.completeError(first!);
        },
      );
    }

    if (to.isEmpty) return Future.error(const SocketException('No address to connect to'));
    go();
    return done.future;
  }

  Future<Pipe> _one(InternetAddress ip, int port, Duration timeout) async {
    if (proxy != null) return proxy!.connect(ip.address, port, timeout: timeout);
    // this machine itself is not reached through any of its networks
    if (id == system.id || ip.isLoopback) return Pipe(await RawSocket.connect(ip, port, timeout: timeout));
    if (!Platform.isWindows) {
      try {
        return await connectOver(ip, port, index: index, device: id, handle: handle, timeout: timeout);
      } on NetworkUnbound {
        if (Platform.isAndroid) rethrow;
      }
    }
    final from = addresses.where((a) => a.type == ip.type).firstOrNull;
    if (from == null) throw SocketException('This network has no way there', address: ip, port: port);
    return Pipe(await RawSocket.connect(ip, port, sourceAddress: from, timeout: timeout));
  }

  @override
  String toString() => '$name ($id, ${kind.name}${isDefault ? ', default' : ''})';
}

// on its own so that only the two values travel to the other isolate
Future<List<InternetAddress>> _lookupAside(int handle, String host) =>
    Isolate.run(() => lookupOnAndroid(handle, host));

/// Picks the networks that work may be spread over. While a VPN carries the default route, going
/// out through Wi-Fi directly would slip past it, so only the system's own route is left.
({List<Network> networks, String? vpn}) usable(List<Network> all, {bool aroundVpn = false}) {
  final vpn = all.where((n) => n.isDefault && n.kind == NetKind.vpn).firstOrNull;
  if (vpn != null && !aroundVpn) return (networks: const [Network.system], vpn: vpn.name);
  final out = [
    for (final n in all)
      if (n.kind != NetKind.vpn) n,
  ];
  if (out.isEmpty) return (networks: const [Network.system], vpn: vpn?.name);
  return (networks: [...out.where((n) => n.isDefault), ...out.where((n) => !n.isDefault)], vpn: vpn?.name);
}

/// The networks as Android's ConnectivityManager reported them. The app keeps this up to date.
List<Network> androidNetworks = const [];

final _one = InternetAddress('1.1.1.1'), _oneV6 = InternetAddress('2606:4700:4700::1111');

Future<List<Network>> listNetworks() async {
  if (Platform.isAndroid) return androidNetworks;
  if (Platform.isWindows) return _onWindows();
  final from = {sourceFor(_one), sourceFor(_oneV6)};
  final found = <(NetworkInterface, List<InternetAddress>)>[];
  for (final i in await NetworkInterface.list()) {
    final addresses = [
      for (final a in i.addresses)
        if (!a.isLinkLocal && !a.isLoopback) a,
    ];
    if (addresses.isNotEmpty) found.add((i, addresses));
  }
  final ports = Platform.isMacOS
      ? await _macPorts.of([for (final x in found) x.$1.name], DateTime.now().millisecondsSinceEpoch)
      : null;
  final routed = ports == null
      ? defaultRoutes(_text('/proc/net/route'), _text('/proc/net/ipv6_route'))
      : const <String>{};
  final out = <Network>[];
  for (final (i, addresses) in found) {
    final (NetKind, String)? what;
    if (ports != null) {
      final port = ports[i.name];
      what = _tunnel(i.name)
          ? (NetKind.vpn, 'VPN (${i.name})')
          : port == null
          ? null
          : (portKind(port), port);
    } else {
      final direct = (int.tryParse(_text('/sys/class/net/${i.name}/flags').trim()) ?? 0) & 0x10 != 0;
      what = _tunnel(i.name) || direct && !i.name.startsWith('ww')
          ? (NetKind.vpn, 'VPN (${i.name})')
          : !routed.contains(i.name)
          ? null // Docker, virtual machines
          : Directory('/sys/class/net/${i.name}/wireless').existsSync()
          ? (NetKind.wifi, 'Wi-Fi (${i.name})')
          : i.name.startsWith('ww')
          ? (NetKind.mobile, 'Mobile data (${i.name})')
          : i.name.startsWith('e')
          ? (NetKind.ethernet, 'Ethernet (${i.name})')
          : (NetKind.other, i.name);
    }
    if (what == null) continue;
    out.add(
      Network(
        i.name,
        what.$2,
        what.$1,
        addresses: addresses,
        index: i.index,
        metered: what.$1 == NetKind.mobile,
        isDefault: addresses.any(from.contains),
      ),
    );
  }
  return out;
}

String _text(String path) {
  try {
    return File(path).readAsStringSync();
  } on FileSystemException {
    return '';
  }
}

bool _tunnel(String name) => const [
  'utun', 'tun', 'tap', 'wg', 'ppp', 'ipsec', 'tailscale', 'warp', 'nordlynx', 'proton', //
].any(name.toLowerCase().startsWith);

NetKind portKind(String port) {
  final p = port.toLowerCase();
  if (p.contains('wi-fi')) return NetKind.wifi;
  if (const ['iphone', 'ipad', 'bluetooth', 'modem'].any(p.contains)) return NetKind.mobile;
  return const ['ethernet', 'lan', 'thunderbolt'].any(p.contains) ? NetKind.ethernet : NetKind.other;
}

final _macPorts = PortNames();

/// The names macOS gives its ports. They are asked for again every half minute, and at once when an
/// interface turns up that the list we kept does not name: a phone that was plugged in a moment ago.
class PortNames {
  PortNames([this.ask = _askMac]);

  final Future<String?> Function() ask;
  Map<String, String> _ports = const {};
  Map<String, int> _unnamed = const {};
  int? _at;

  Future<Map<String, String>> of(Iterable<String> interfaces, int now) async {
    _unnamed = {
      for (final i in interfaces)
        if (!_ports.containsKey(i) && !_tunnel(i)) i: _unnamed[i] ?? now,
    };
    final at = _at;
    if (at == null || now - at > 30000 || _unnamed.values.any((since) => now - since < 15000)) {
      final s = await ask();
      if (s != null) _ports = parsePorts(s);
      _at = now;
    }
    return _ports;
  }

  static Future<String?> _askMac() async {
    final r = await Process.run('/usr/sbin/networksetup', ['-listallhardwareports']);
    return r.exitCode == 0 ? '${r.stdout}' : null;
  }
}

Map<String, String> parsePorts(String s) => {
  for (final m in RegExp(r'Hardware Port: (.+)\s+Device: (\S+)').allMatches(s)) m[2]!: m[1]!.trim(),
};

/// The interfaces with a way out to the internet, from Linux's own tables.
Set<String> defaultRoutes(String v4, String v6) => {
  for (final f in v4.split('\n').map((l) => l.trim().split(RegExp(r'\s+'))))
    if (f.length >= 8 && f[1] == '00000000' && f[7] == '00000000' && (int.tryParse(f[3], radix: 16) ?? 0) & 1 != 0)
      f[0],
  for (final f in v6.split('\n').map((l) => l.trim().split(RegExp(r'\s+'))))
    if (f.length == 10 && f[0].replaceAll('0', '').isEmpty && f[1] == '00' && f[9] != 'lo') f[9],
};

List<Network> _onWindows() => using((a) {
  final ip = DynamicLibrary.open('iphlpapi.dll');
  final best = a<Uint32>();
  final hasBest =
      ip.lookupFunction<Uint32 Function(Uint32, Pointer<Uint32>), int Function(int, Pointer<Uint32>)>(
        'GetBestInterface',
      )(0x01010101, best) ==
      0;
  final get = ip
      .lookupFunction<
        Uint32 Function(Uint32, Uint32, Pointer<Void>, Pointer<Uint8>, Pointer<Uint32>),
        int Function(int, int, Pointer<Void>, Pointer<Uint8>, Pointer<Uint32>)
      >('GetAdaptersAddresses');
  final size = a<Uint32>()..value = 64 << 10;
  for (var i = 0; i < 4; i++) {
    final b = a<Uint8>(size.value);
    final r = get(0, 0x80, nullptr, b, size); // with gateways
    if (r == 111) continue; // more room needed, size says how much
    return r == 0 ? _adapters(b, hasBest ? best.value : null) : const <Network>[];
  }
  return const <Network>[];
});

List<Network> _adapters(Pointer<Uint8> first, int? best) {
  int u32(Pointer<Uint8> p, int at) => (p + at).cast<Uint32>().value;
  Pointer<Uint8> ptr(Pointer<Uint8> p, int at) => (p + at).cast<Pointer<Uint8>>().value;
  final out = <Network>[];
  for (var p = first; p != nullptr; p = ptr(p, 8)) {
    final type = u32(p, 100), index = u32(p, 4) == 0 ? u32(p, 108) : u32(p, 4);
    if (u32(p, 104) != 1 || type == 24) continue;
    final addresses = <InternetAddress>[];
    for (var u = ptr(p, 24); u != nullptr; u = ptr(u, 8)) {
      final s = ptr(u, 16), v6 = s.cast<Uint16>().value == 23;
      final ip = InternetAddress.fromRawAddress(Uint8List.fromList((s + (v6 ? 8 : 4)).asTypedList(v6 ? 16 : 4)));
      if (!ip.isLinkLocal && !ip.isLoopback) addresses.add(ip);
    }
    if (addresses.isEmpty) continue;
    final name = ptr(p, 72).cast<Utf16>().toDartString();
    final about = '$name ${ptr(p, 64).cast<Utf16>().toDartString()}'.toLowerCase();
    final NetKind kind;
    if (type == 131 || type == 23 || type == 53 || const ['wintun', 'wireguard', 'tap-', 'vpn'].any(about.contains)) {
      kind = NetKind.vpn;
    } else if (ptr(p, 208) == nullptr) {
      continue; // Hyper-V, VirtualBox and the like
    } else {
      kind = switch (type) {
        71 => NetKind.wifi,
        243 || 244 => NetKind.mobile,
        6 => NetKind.ethernet,
        _ => NetKind.other,
      };
    }
    out.add(
      Network(
        ptr(p, 16).cast<Utf8>().toDartString(),
        name,
        kind,
        addresses: addresses,
        index: index,
        metered: kind == NetKind.mobile,
        isDefault: index == best,
      ),
    );
  }
  return out;
}

/// Hands out networks in turn, more often to the faster ones.
class Spread {
  final _random = Random();
  Network pick(List<Network> all, double Function(Network) weight) {
    final w = [for (final n in all) max(0.0001, weight(n))];
    var x = _random.nextDouble() * w.fold(0.0, (a, b) => a + b);
    for (var i = 0; i < all.length; i++) {
      if ((x -= w[i]) <= 0) return all[i];
    }
    return all.last;
  }
}
