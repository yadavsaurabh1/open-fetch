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

class PeerAddress {
  final InternetAddress ip;
  final int port;
  const PeerAddress(this.ip, this.port);

  static PeerAddress? parse(String s) {
    final at = s.lastIndexOf(':');
    if (at < 0) return null;
    final ip = InternetAddress.tryParse(s.substring(0, at).replaceAll(RegExp(r'[\[\]]'), ''));
    final port = int.tryParse(s.substring(at + 1));
    return ip == null || port == null || port < 1 || port > 65535 ? null : PeerAddress(ip, port);
  }

  /// The compact form of trackers, DHT and peer exchange (BEP 23, BEP 7): address and port, end to end.
  static List<PeerAddress> compact(Uint8List b, {bool v6 = false}) {
    final n = v6 ? 16 : 4;
    return [
      for (var i = 0; i + n + 2 <= b.length; i += n + 2)
        if (b[i + n] << 8 | b[i + n + 1] case final port when port > 0)
          PeerAddress(InternetAddress.fromRawAddress(Uint8List.fromList(b.sublist(i, i + n))), port),
    ];
  }

  bool get v6 => ip.type == InternetAddressType.IPv6;
  List<int> get bytes => [...ip.rawAddress, port >> 8, port & 0xff];

  @override
  bool operator ==(Object other) => other is PeerAddress && other.ip == ip && other.port == port;
  @override
  int get hashCode => Object.hash(ip, port);
  @override
  String toString() => v6 ? '[${ip.address}]:$port' : '${ip.address}:$port';
}
