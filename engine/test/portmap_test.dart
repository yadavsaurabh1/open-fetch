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

import 'package:openfetch_engine/src/core/xml.dart';
import 'package:openfetch_engine/src/net/portmap.dart';
import 'package:test/test.dart';

final here = InternetAddress.loopbackIPv4;

class FakePmp {
  final RawDatagramSocket s;
  final asked = <(int op, int port, int want, int secs)>[];
  bool silent = false, tiny = false;
  int result = 0, sizes = 0, client = 0, refuse = -1;
  int? give, grant;
  List<int> outside = [203, 0, 113, 7];

  FakePmp(this.s) {
    s.listen((e) {
      if (e != RawSocketEvent.read) return;
      for (var d = s.receive(); d != null; d = s.receive()) {
        final b = ByteData.sublistView(d.data);
        final op = b.getUint8(1);
        sizes += d.data.length;
        client = d.port;
        if (tiny) {
          s.send([0, op + 128, 0, 0], d.address, d.port);
          continue;
        }
        if (op == 0) {
          asked.add((0, 0, 0, 0));
          if (!silent) s.send([0, 128, 0, result, 0, 0, 0, 1, ...outside], d.address, d.port);
          continue;
        }
        asked.add((op, b.getUint16(4), b.getUint16(6), b.getUint32(8)));
        if (silent) continue;
        final secs = b.getUint32(8);
        final a = ByteData(16)
          ..setUint8(1, op + 128)
          ..setUint16(2, op == refuse && secs != 0 ? 3 : result)
          ..setUint32(4, 1)
          ..setUint16(4 + 4, b.getUint16(4))
          ..setUint16(10, secs == 0 ? 0 : give ?? b.getUint16(6))
          ..setUint32(12, secs == 0 ? 0 : grant ?? secs);
        s.send(a.buffer.asUint8List(), d.address, d.port);
      }
    });
  }

  int get port => s.port;
  Iterable<(int, int, int, int)> get maps => asked.where((a) => a.$1 != 0 && a.$4 != 0);
  Iterable<(int, int, int, int)> get unmaps => asked.where((a) => a.$1 != 0 && a.$4 == 0);
}

class FakeIgd {
  final RawDatagramSocket s;
  final HttpServer web;
  final calls = <(String what, Map<String, String> args)>[];
  final actions = <String>[], types = <String>[], paths = <String>[];
  final searches = <String>[];
  String kind = 'WANIPConnection:1', control = 'ctl/ip', base = '', outside = '203.0.113.9';
  String? description, answer;
  bool onlyForever = false, hang = false, chunked = false;
  int fail = 0;

  FakeIgd(this.s, this.web) {
    s.listen((e) {
      if (e != RawSocketEvent.read) return;
      for (var d = s.receive(); d != null; d = s.receive()) {
        final q = latin1.decode(d.data);
        searches.add(q);
        final a =
            answer ??
            'HTTP/1.1 200 OK\r\nCACHE-CONTROL: max-age=120\r\nST: urn:schemas-upnp-org:device:InternetGatewayDevice:1\r\n'
                'Location: http://127.0.0.1:${web.port}/root/desc.xml\r\nEXT:\r\n\r\n';
        s.send(latin1.encode(a), d.address, d.port);
      }
    });
    web.listen((q) async {
      if (hang) return;
      final r = q.response;
      if (q.method == 'GET') {
        r.headers.contentType = ContentType('text', 'xml');
        r.write(
          description ??
              '<?xml version="1.0"?><root xmlns="urn:schemas-upnp-org:device-1-0">'
                  '${base.isEmpty ? '' : '<URLBase>$base</URLBase>'}'
                  '<device><deviceType>urn:schemas-upnp-org:device:InternetGatewayDevice:1</deviceType>'
                  '<serviceList><service><serviceType>urn:schemas-upnp-org:service:Layer3Forwarding:1</serviceType>'
                  '<controlURL>/l3f</controlURL></service></serviceList>'
                  '<deviceList><device><deviceList><device><serviceList><service>'
                  '<serviceType>urn:schemas-upnp-org:service:$kind</serviceType>'
                  '<controlURL>$control</controlURL></service></serviceList></device></deviceList></device></deviceList>'
                  '</device></root>',
        );
        return r.close();
      }
      final body = await utf8.decodeStream(q);
      final call = readXml(body)!.child('Body')!.children.first;
      final args = {for (final c in call.children) c.name: c.text};
      calls.add((call.name, args));
      actions.add(q.headers.value('SOAPAction') ?? '');
      types.add('${q.headers.contentType?.mimeType} ${q.headers.contentLength}');
      paths.add(q.uri.path);
      var code = fail;
      if (call.name == 'AddPortMapping' && onlyForever && args['NewLeaseDuration'] != '0') code = 725;
      if (code != 0 && call.name != 'GetExternalIPAddress') {
        r.statusCode = 500;
        r.write(
          '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body><s:Fault>'
          '<faultcode>s:Client</faultcode><faultstring>UPnPError</faultstring><detail>'
          '<UPnPError xmlns="urn:schemas-upnp-org:control-1-0"><errorCode>$code</errorCode>'
          '<errorDescription>No</errorDescription></UPnPError></detail></s:Fault></s:Body></s:Envelope>',
        );
        return r.close();
      }
      final inner = call.name == 'GetExternalIPAddress' ? '<NewExternalIPAddress>$outside</NewExternalIPAddress>' : '';
      r.write(
        '<?xml version="1.0"?><s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"><s:Body>'
        '<u:${call.name}Response xmlns:u="urn:schemas-upnp-org:service:$kind">$inner</u:${call.name}Response>'
        '</s:Body></s:Envelope>',
      );
      return r.close();
    });
  }

  Iterable<Map<String, String>> of(String what) => calls.where((c) => c.$1 == what).map((c) => c.$2);
}

void main() {
  Future<void> wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));
  const short = Duration(milliseconds: 400);

  Future<FakePmp> pmp() async {
    final s = await RawDatagramSocket.bind(here, 0);
    addTearDown(s.close);
    return FakePmp(s);
  }

  Future<FakeIgd> igd() async {
    final s = await RawDatagramSocket.bind(here, 0);
    final web = await HttpServer.bind(here, 0);
    addTearDown(() {
      s.close();
      return web.close(force: true);
    });
    return FakeIgd(s, web);
  }

  // a port where nobody answers, so that no test reaches a real router
  Future<int> nobody() async {
    final s = await RawDatagramSocket.bind(here, 0);
    addTearDown(s.close);
    return s.port;
  }

  Future<PortMap> map({
    FakePmp? router,
    FakeIgd? upnp,
    Duration patience = short,
    Duration renew = const Duration(minutes: 20),
    Duration retry = const Duration(minutes: 5),
  }) async {
    final m = PortMap(
      pmpPort: router?.port ?? 1,
      gateways: () async => router == null ? [] : [here],
      ssdp: here,
      ssdpPort: upnp?.s.port ?? await nobody(),
      patience: patience,
      renew: renew,
      retry: retry,
    );
    addTearDown(m.close);
    return m;
  }

  group('gateway', () {
    test('macOS netstat', () {
      const out = '''
Routing tables

Internet:
Destination        Gateway            Flags               Netif Expire
default            192.168.1.1        UGScg                 en0
default            link#22            UCSIg           bridge100      !
127                127.0.0.1          UCS                   lo0
192.168.1          link#14            UCS                   en0      !

Internet6:
Destination                             Gateway                                 Flags               Netif Expire
default                                 fe80::%utun0                            UGcIg               utun0
''';
      expect(readRoutes(out), [InternetAddress('192.168.1.1')]);
    });

    test('Linux ip route', () {
      const out = '''
default via 10.0.0.138 dev wlan0 proto dhcp metric 600
default dev tun0 scope link
10.0.0.0/24 dev wlan0 proto kernel scope link src 10.0.0.5 metric 600
''';
      expect(readRoutes(out), [InternetAddress('10.0.0.138')]);
    });

    test('Windows route print', () {
      const out =
          'IPv4 Route Table\r\n'
          '===========================================================================\r\n'
          'Active Routes:\r\n'
          'Network Destination        Netmask          Gateway       Interface  Metric\r\n'
          '          0.0.0.0          0.0.0.0      192.168.0.1    192.168.0.23     25\r\n'
          '          0.0.0.0          0.0.0.0         On-link       10.8.0.2      5\r\n'
          '===========================================================================\r\n';
      expect(readRoutes(out), [InternetAddress('192.168.0.1')]);
    });

    test('nothing useful', () {
      expect(readRoutes(''), isEmpty);
      expect(readRoutes('default\n0.0.0.0 0.0.0.0\ndefault via nowhere\n\n   \n'), isEmpty);
    });
  });

  group('NAT-PMP', () {
    test('maps both protocols and learns the public address', () async {
      final r = await pmp();
      final m = await map(router: r);
      final said = <String>[];
      m.onChange = () => said.add(m.state);
      expect(m.how, '');
      expect(m.state, '');
      await m.open(51413);
      expect(m.how, 'NAT-PMP');
      expect(m.state, 'The router forwards port 51413');
      expect(m.outside, InternetAddress('203.0.113.7'));
      expect(m.outsidePort, 51413);
      expect(r.asked, [(1, 51413, 51413, 3600), (2, 51413, 51413, 3600), (0, 0, 0, 0)]);
      expect(r.sizes, 12 + 12 + 2);
      expect(said, ['Asking the router', 'The router forwards port 51413']);
    });

    test('another port moves the mapping', () async {
      final r = await pmp();
      final m = await map(router: r);
      await m.open(5000);
      await m.open(5001);
      expect(r.unmaps, [(1, 5000, 0, 0), (2, 5000, 0, 0)]);
      expect(r.maps.map((a) => a.$2), [5000, 5000, 5001, 5001]);
      expect(r.asked.indexOf((2, 5000, 0, 0)), lessThan(r.asked.indexOf((1, 5001, 5001, 3600))));
      expect(m.state, 'The router forwards port 5001');
    });

    test('two calls in a row end with the last port', () async {
      final r = await pmp();
      final m = await map(router: r);
      final first = m.open(5000);
      await m.open(5001);
      await first;
      expect(m.state, 'The router forwards port 5001');
      await m.close();
      expect(r.unmaps.map((a) => a.$2).toSet(), contains(5001));
    });

    test('close takes the mapping away', () async {
      final r = await pmp();
      final m = await map(router: r);
      await m.open(5000);
      await m.close();
      expect(r.unmaps, [(1, 5000, 0, 0), (2, 5000, 0, 0)]);
      expect(m.how, '');
      expect(m.state, '');
      expect(m.outside, isNull);
      await m.close();
      expect(r.unmaps.length, 2);
    });

    test('close while it is still asking leaves nothing behind', () async {
      final r = await pmp();
      final m = await map(router: r);
      unawaited(m.open(5000));
      await m.close();
      expect(m.state, '');
      expect(r.maps.length, r.unmaps.length);
      await wait(100);
      expect(m.state, '');
    });

    test('the router picks another outside port', () async {
      final r = await pmp()
        ..give = 40000;
      final m = await map(router: r);
      await m.open(5000);
      expect(m.outsidePort, 40000);
      expect(m.state, 'The router forwards its port 40000 to port 5000');
    });

    test('a router behind another router is named', () async {
      final r = await pmp()
        ..outside = [100, 70, 1, 2];
      final m = await map(router: r);
      await m.open(5000);
      expect(m.state, 'The router forwards port 5000, but it is behind another router');
    });

    test('a silent router is asked again, then UPnP gets its turn', () async {
      final r = await pmp()
        ..silent = true;
      final u = await igd();
      final m = await map(router: r, upnp: u);
      final took = Stopwatch()..start();
      await m.open(5000);
      expect(r.asked.length, inInclusiveRange(3, 5));
      expect(r.asked.toSet(), {(1, 5000, 5000, 3600)});
      expect(took.elapsed, greaterThanOrEqualTo(short));
      expect(m.how, 'UPnP');
      expect(m.state, 'The router forwards port 5000');
    });

    test('silence everywhere', () async {
      final r = await pmp()
        ..silent = true;
      final m = await map(router: r);
      final took = Stopwatch()..start();
      await m.open(5000);
      expect(m.how, '');
      expect(m.state, 'The router does not answer to port forwarding');
      expect(took.elapsed, lessThan(short * 4));
    });

    test('a refusal is told apart from silence, and UPnP is tried at once', () async {
      final r = await pmp()
        ..result = 2;
      final m = await map(router: r);
      await m.open(5000);
      expect(m.how, '');
      expect(m.state, 'The router refuses to forward port 5000');
      expect(r.asked.length, 1);

      final u = await igd();
      final n = await map(router: r, upnp: u);
      final took = Stopwatch()..start();
      await n.open(5000);
      expect(n.how, 'UPnP');
      expect(took.elapsed, lessThan(short));
    });

    test('a refusal for TCP alone takes UDP back', () async {
      final r = await pmp()
        ..refuse = 2;
      final m = await map(router: r);
      await m.open(5000);
      expect(m.how, '');
      expect(m.state, 'The router refuses to forward port 5000');
      expect(r.asked.take(3), [(1, 5000, 5000, 3600), (2, 5000, 5000, 3600), (1, 5000, 0, 0)]);
    });

    test('an answer from another port is not believed', () async {
      final r = await pmp()
        ..silent = true;
      final m = await map(router: r);
      final liar = await RawDatagramSocket.bind(here, 0);
      addTearDown(liar.close);
      final done = m.open(5000);
      await wait(100);
      expect(r.client, isNot(0));
      final a = ByteData(16)
        ..setUint8(1, 129)
        ..setUint16(8, 5000)
        ..setUint16(10, 5000)
        ..setUint32(12, 3600);
      liar.send(a.buffer.asUint8List(), here, r.client);
      await done;
      expect(m.how, '');
      expect(m.state, 'The router does not answer to port forwarding');
    });

    test('an answer that is cut short is a refusal', () async {
      final r = await pmp()
        ..tiny = true;
      final m = await map(router: r);
      await m.open(5000);
      expect(m.how, '');
      expect(m.state, 'The router refuses to forward port 5000');
    });

    test('renews before the lease ends and stops on close', () async {
      final r = await pmp();
      final m = await map(router: r, renew: const Duration(milliseconds: 120));
      await m.open(5000);
      await wait(500);
      final n = r.maps.length;
      expect(n, greaterThanOrEqualTo(6));
      expect(r.unmaps, isEmpty);
      expect(m.state, 'The router forwards port 5000');
      await m.close();
      final after = r.asked.length;
      await wait(400);
      expect(r.asked.length, after);
    });

    test('a lease shorter than asked for is renewed at half its time', () async {
      final r = await pmp()
        ..grant = 1;
      final m = await map(router: r);
      await m.open(5000);
      expect(r.maps.length, 2);
      await wait(800);
      expect(r.maps.length, 4);
    });

    test('tries again after a failure', () async {
      final r = await pmp()
        ..silent = true;
      final m = await map(
        router: r,
        patience: const Duration(milliseconds: 150),
        retry: const Duration(milliseconds: 200),
      );
      await m.open(5000);
      expect(m.how, '');
      r.silent = false;
      await wait(900);
      expect(m.how, 'NAT-PMP');
      expect(m.state, 'The router forwards port 5000');
    });

    test('a router that falls silent later does not hold close up for long', () async {
      final r = await pmp();
      final m = await map(router: r, patience: const Duration(seconds: 5));
      await m.open(5000);
      r.silent = true;
      final took = Stopwatch()..start();
      await m.close();
      expect(took.elapsed, lessThan(const Duration(milliseconds: 3500)));
      expect(took.elapsed, greaterThan(const Duration(milliseconds: 2500)));
    });
  });

  group('UPnP', () {
    test('searches the way the spec says', () async {
      final u = await igd();
      final m = await map(upnp: u);
      await m.open(5000);
      expect(u.searches.length, 2);
      for (final v in [1, 2]) {
        expect(
          u.searches,
          contains(
            'M-SEARCH * HTTP/1.1\r\nHOST: 127.0.0.1:${u.s.port}\r\nMAN: "ssdp:discover"\r\nMX: 1\r\n'
            'ST: urn:schemas-upnp-org:device:InternetGatewayDevice:$v\r\n\r\n',
          ),
        );
      }
      final real = PortMap();
      expect(real.ssdp.address, '239.255.255.250');
      expect(real.ssdpPort, 1900);
      expect(real.pmpPort, 5351);
      expect(real.lease.inSeconds, 3600);
      expect(real.renew.inMinutes, 20);
      expect(real.retry.inMinutes, 5);
    });

    test('maps both protocols through a relative control address', () async {
      final u = await igd();
      final m = await map(upnp: u);
      await m.open(51413);
      expect(m.how, 'UPnP');
      expect(m.state, 'The router forwards port 51413');
      expect(m.outside, InternetAddress('203.0.113.9'));
      expect(u.calls.map((c) => c.$1), ['AddPortMapping', 'AddPortMapping', 'GetExternalIPAddress']);
      expect(u.paths.toSet(), {'/root/ctl/ip'});
      expect(u.calls[0].$2, {
        'NewRemoteHost': '',
        'NewExternalPort': '51413',
        'NewProtocol': 'TCP',
        'NewInternalPort': '51413',
        'NewInternalClient': '127.0.0.1',
        'NewEnabled': '1',
        'NewPortMappingDescription': 'OpenFetch',
        'NewLeaseDuration': '3600',
      });
      expect(u.calls[0].$2.keys.toList(), [
        'NewRemoteHost',
        'NewExternalPort',
        'NewProtocol',
        'NewInternalPort',
        'NewInternalClient',
        'NewEnabled',
        'NewPortMappingDescription',
        'NewLeaseDuration',
      ]);
      expect(u.calls[1].$2['NewProtocol'], 'UDP');
      expect(u.actions[0], '"urn:schemas-upnp-org:service:WANIPConnection:1#AddPortMapping"');
      expect(u.actions[2], '"urn:schemas-upnp-org:service:WANIPConnection:1#GetExternalIPAddress"');
      expect(u.types[0], startsWith('text/xml '));
      expect(int.parse(u.types[0].split(' ')[1]), greaterThan(0), reason: 'a length, not chunks');
    });

    test('URLBase, an absolute path and the other service kinds', () async {
      for (final kind in ['WANIPConnection:2', 'WANPPPConnection:1']) {
        final u = await igd()
          ..kind = kind
          ..control = '/upnp/control/wan';
        u.base = 'http://127.0.0.1:${u.web.port}/elsewhere/';
        final m = await map(upnp: u);
        await m.open(5000);
        expect(m.how, 'UPnP', reason: kind);
        expect(u.paths.toSet(), {'/upnp/control/wan'});
        expect(u.actions[0], '"urn:schemas-upnp-org:service:$kind#AddPortMapping"');
      }
      final u = await igd()
        ..control = 'c';
      u.base = 'http://127.0.0.1:${u.web.port}/b/';
      final m = await map(upnp: u);
      await m.open(5000);
      expect(u.paths.toSet(), {'/b/c'});
    });

    test('a control address on another machine is not used', () async {
      final u = await igd()
        ..control = 'http://192.0.2.1/ctl';
      final m = await map(upnp: u);
      await m.open(5000);
      expect(m.how, '');
      expect(u.calls, isEmpty);
    });

    test('a router that only makes lasting mappings (725)', () async {
      final u = await igd()
        ..onlyForever = true;
      final m = await map(upnp: u);
      await m.open(5000);
      expect(m.how, 'UPnP');
      expect(u.of('AddPortMapping').map((a) => '${a['NewProtocol']} ${a['NewLeaseDuration']}'), [
        'TCP 3600',
        'TCP 0',
        'UDP 0',
      ]);
    });

    test('close deletes both mappings', () async {
      final u = await igd();
      final m = await map(upnp: u);
      await m.open(5000);
      await m.close();
      expect(u.of('DeletePortMapping'), [
        {'NewRemoteHost': '', 'NewExternalPort': '5000', 'NewProtocol': 'TCP'},
        {'NewRemoteHost': '', 'NewExternalPort': '5000', 'NewProtocol': 'UDP'},
      ]);
      expect(u.actions.last, '"urn:schemas-upnp-org:service:WANIPConnection:1#DeletePortMapping"');
      expect(m.state, '');
      expect(m.how, '');
    });

    test('another port moves the mapping', () async {
      final u = await igd();
      final m = await map(upnp: u);
      await m.open(5000);
      await m.open(5001);
      expect(u.of('DeletePortMapping').map((a) => a['NewExternalPort']), ['5000', '5000']);
      expect(u.of('AddPortMapping').map((a) => a['NewExternalPort']), ['5000', '5000', '5001', '5001']);
      expect(m.state, 'The router forwards port 5001');
    });

    test('a port somebody else has (718) is a refusal', () async {
      final u = await igd()
        ..fail = 718;
      final m = await map(upnp: u);
      await m.open(5000);
      expect(m.how, '');
      expect(m.state, 'The router refuses to forward port 5000');
    });

    test('garbage instead of a description', () async {
      for (final junk in [
        '',
        '<<<>>>&&&',
        '<root><device><serviceList><service><serviceType>',
        '\u0000\u0001 not xml',
      ]) {
        final u = await igd()
          ..description = junk;
        final m = await map(upnp: u);
        await m.open(5000);
        expect(m.how, '', reason: junk);
        expect(m.state, 'The router does not answer to port forwarding');
        expect(u.calls, isEmpty);
      }
    });

    test('garbage instead of a search answer', () async {
      for (final junk in [
        '',
        'hello',
        'HTTP/1.1 200 OK\r\n\r\n',
        'HTTP/1.1 200 OK\r\nST: urn:schemas-upnp-org:device:InternetGatewayDevice:1\r\nLOCATION: ::::\r\n\r\n',
        'HTTP/1.1 200 OK\r\nST: urn:schemas-upnp-org:device:InternetGatewayDevice:1\r\nLOCATION: http://example.com/d\r\n\r\n',
        'HTTP/1.1 200 OK\r\nST: urn:schemas-upnp-org:device:InternetGatewayDevice:1\r\nLOCATION: http://8.8.8.8/d\r\n\r\n',
        'HTTP/1.1 200 OK\r\nST: upnp:rootdevice\r\nLOCATION: http://127.0.0.1:1/d\r\n\r\n',
        'HTTP/1.1 404 Not Found\r\nST: urn:schemas-upnp-org:device:InternetGatewayDevice:1\r\nLOCATION: http://127.0.0.1:1/d\r\n\r\n',
      ]) {
        final u = await igd()
          ..answer = junk;
        final m = await map(upnp: u, patience: const Duration(milliseconds: 100));
        await m.open(5000);
        expect(m.how, '', reason: junk);
        expect(u.calls, isEmpty);
      }
    });

    test('a router that takes the connection and says nothing', () async {
      final u = await igd()
        ..hang = true;
      final m = await map(upnp: u);
      final took = Stopwatch()..start();
      await m.open(5000);
      expect(m.state, 'The router does not answer to port forwarding');
      expect(took.elapsed, lessThan(short * 3));
    });

    test('renews and stops on close', () async {
      final u = await igd();
      final m = await map(
        upnp: u,
        renew: const Duration(milliseconds: 150),
        patience: const Duration(milliseconds: 100),
      );
      await m.open(5000);
      await wait(700);
      expect(u.of('AddPortMapping').length, greaterThanOrEqualTo(6));
      expect(u.of('DeletePortMapping'), isEmpty);
      await m.close();
      final after = u.calls.length;
      await wait(400);
      expect(u.calls.length, after);
    });
  });
}
