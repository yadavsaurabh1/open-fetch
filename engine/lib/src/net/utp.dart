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
import 'dart:collection';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'link.dart';
import 'packets.dart';
import 'rate.dart';

const _data = 0, _fin = 1, _state = 2, _reset = 3, _syn = 4;

class _Sent {
  final Uint8List packet;
  final int seq, size;
  int sentAt = 0, sends = 0;
  bool acked = false, lost = false;
  _Sent(this.packet, this.seq, this.size);
}

enum _Phase { calling, called, open, closing, gone }

/// uTP (BEP 29): connections on top of UDP that slow down as soon as they notice that they are
/// filling up the line, so that the rest of what the user does stays quick.
class Utp {
  /// Room for a packet where the smallest common line has 1280 bytes, as WARP does.
  static const packetSize = 1250, _most = packetSize - 20;

  final Packets packets;
  void Function(Link link)? onIncoming;
  final _links = <int, List<UtpLink>>{};
  final _acks = <UtpLink>{};
  final _random = Random.secure();
  late final Timer _timer;
  int _resets = 0, _resetAt = 0, count = 0;

  static final _clock = Stopwatch()..start();
  static int _now() => _clock.elapsedMicroseconds;

  Utp(this.packets) {
    _timer = Timer.periodic(const Duration(milliseconds: 50), (_) {
      final now = ticks();
      for (final l in _links.values.expand((l) => l).toList()) {
        l._tick(now);
      }
    });
  }

  void close() {
    _timer.cancel();
    for (final l in _links.values.expand((l) => l).toList()) {
      _refuse(l.remote, l.remotePort, l._sendId, l._ack, always: true);
      l._end(null);
    }
  }

  UtpLink? _find(InternetAddress ip, int port, int id) {
    final all = _links[port << 16 | id];
    if (all == null) return null;
    for (final l in all) {
      if (l.remote == ip) return l;
    }
    return null;
  }

  void _add(UtpLink l) {
    (_links[l.remotePort << 16 | l._receiveId] ??= []).add(l);
    count++;
  }

  void _remove(UtpLink l) {
    final key = l.remotePort << 16 | l._receiveId, all = _links[key];
    if (all == null || !all.remove(l)) return;
    count--;
    if (all.isEmpty) _links.remove(key);
    _acks.remove(l);
  }

  Future<UtpLink> connect(InternetAddress to, int port) {
    int id;
    do {
      id = _random.nextInt(0xffff);
    } while (_find(to, port, id) != null);
    final l = UtpLink._(this, to, port, id, id + 1, _random.nextInt(0xffff) + 1, _Phase.calling);
    _add(l);
    l._queuePacket(_syn, null, 0, 0);
    return l._calling!.future;
  }

  /// Whether this packet was one of ours.
  bool handle(Uint8List b, InternetAddress ip, int port) {
    if (b.length < 20 || b[0] & 0xf != 1 || b[0] >> 4 > _syn) return false;
    final type = b[0] >> 4, id = b[2] << 8 | b[3];
    var l = _find(ip, port, type == _syn ? (id + 1) & 0xffff : id);
    if (type == _reset) {
      // the number is one of the two that belong to the connection, and it doesn't say which
      l ??= [
        _find(ip, port, (id + 1) & 0xffff),
        _find(ip, port, (id - 1) & 0xffff),
      ].where((o) => o?._sendId == id).firstOrNull;
      l?._end(const SocketException('Connection reset'));
      return true;
    }
    if (l == null) {
      final seq = b[16] << 8 | b[17];
      if (type != _syn) {
        _refuse(ip, port, id, seq);
      } else if (onIncoming != null && count < 3000) {
        l = UtpLink._(this, ip, port, (id + 1) & 0xffff, id, _random.nextInt(0xffff), _Phase.called).._ack = seq;
        _add(l);
        l._heard(b);
        onIncoming!(l);
      }
      return true;
    }
    l._heard(b);
    return true;
  }

  void _refuse(InternetAddress ip, int port, int id, int seq, {bool always = false}) {
    final now = ticks();
    if (now - _resetAt > 1000) {
      _resetAt = now;
      _resets = 0;
    }
    if (++_resets > 20 && !always) return;
    final b = Uint8List(20);
    ByteData.sublistView(b)
      ..setUint8(0, _reset << 4 | 1)
      ..setUint16(2, id)
      ..setUint32(4, _now() & 0xffffffff)
      ..setUint16(16, _random.nextInt(0xffff))
      ..setUint16(18, seq);
    packets.send(b, ip, port);
  }

  void _owes(UtpLink l) {
    if (_acks.isEmpty) scheduleMicrotask(_settle);
    _acks.add(l);
  }

  /// One answer for everything that came in at once, not one for each packet.
  void _settle() {
    final all = _acks.toList();
    _acks.clear();
    for (final l in all) {
      if (l._owed && l._phase != _Phase.gone) l._sendState();
    }
  }
}

class UtpLink implements Link {
  static const _room = 1 << 20, _enough = 96 << 10, _target = 100000;

  final Utp _u;
  @override
  final InternetAddress remote;
  @override
  final int remotePort;
  final int _receiveId, _sendId;
  _Phase _phase;
  Completer<UtpLink>? _calling;

  // what we send
  int _seq;
  final _queue = Queue<Uint8List>();
  int _queueAt = 0, _queued = 0;
  final _out = ListQueue<_Sent>();
  int _flying = 0, _lost = 0;
  double _window = Utp._most * 2;
  int _theirRoom = 1 << 20, _threshold = 1 << 30;
  bool _slow = true, _finSent = false;
  int _rtt = 0, _spread = 0, _patience = 1000, _lateAt = 0, _timeouts = 0;
  int _same = 0, _resendFrom = 0, _halved = 0, _full = 0, _askAt = 0;
  Completer<void>? _ready;

  // what we get
  int _ack = 0, _end_ = -1;
  final _ahead = <int, Uint8List>{};
  int _aheadBytes = 0;
  final _in = StreamController<Uint8List>(sync: true);
  final _held = Queue<Uint8List>();
  int _heldBytes = 0, _answer = 0;
  bool _owed = false, _closedIn = false;

  // how long our packets take, by their own account
  int? _zero;
  final _lows = <int>[0];
  int _lowMinute = 0;
  final _recent = <int>[];
  int _lastHeard = ticks(), _lastSent = ticks();
  int resent = 0;

  UtpLink._(this._u, this.remote, this.remotePort, this._receiveId, int sendId, this._seq, this._phase)
    : _sendId = sendId & 0xffff {
    if (_phase == _Phase.calling) _calling = Completer();
    _in
      ..onListen = _release
      ..onResume = _release;
  }

  @override
  String get kind => 'uTP';
  @override
  Stream<Uint8List> get input => _in.stream;
  @override
  Future<void> get ready =>
      _phase == _Phase.gone || _queued <= _enough ? Future.value() : (_ready ??= Completer()).future;

  /// Round trip in milliseconds, and how much may be on its way at once.
  int get rtt => _rtt ~/ 1000;
  int get window => _window.round();

  int get _space => max(0, _room - _heldBytes - _aheadBytes);

  // --- sending ---

  Uint8List _header(int type, int seq, int extra) {
    final b = Uint8List(20 + extra);
    ByteData.sublistView(b)
      ..setUint8(0, type << 4 | 1)
      ..setUint16(2, type == _syn ? _receiveId : _sendId)
      ..setUint16(16, seq);
    return b;
  }

  void _stamp(Uint8List b) {
    ByteData.sublistView(b)
      ..setUint32(4, Utp._now() & 0xffffffff)
      ..setUint32(8, _answer)
      ..setUint32(12, _space)
      ..setUint16(18, _ack);
  }

  /// Something that has to arrive: it gets a number and is sent again until it is confirmed.
  void _queuePacket(int type, Uint8List? from, int at, int n) {
    final b = _header(type, _seq, n);
    if (n > 0) b.setRange(20, 20 + n, from!, at);
    final p = _Sent(b, _seq, n);
    _seq = (_seq + 1) & 0xffff;
    if (_out.isEmpty) _lateAt = ticks() + _patience;
    _out.add(p);
    _flying += n;
    if (!_transmit(p)) _setLost(p);
  }

  bool _transmit(_Sent p) {
    _stamp(p.packet);
    p
      ..sentAt = Utp._now()
      ..sends += 1;
    _lastSent = ticks();
    if (_ahead.isEmpty) _owed = false;
    return _u.packets.send(p.packet, remote, remotePort);
  }

  void _setLost(_Sent p) {
    if (p.lost || p.acked) return;
    p.lost = true;
    _lost++;
    _flying -= p.size;
  }

  void _sendState() {
    _owed = false;
    Uint8List b;
    if (_ahead.isEmpty) {
      b = _header(_state, _seq, 0);
    } else {
      // which of the packets after a gap are here already, one bit each, starting two after the last in line
      var far = 0;
      for (final s in _ahead.keys) {
        far = max(far, (s - _ack) & 0xffff);
      }
      final n = min(128, ((far - 1 + 31) >> 5) << 2);
      b = _header(_state, _seq, 2 + n)
        ..[1] = 1
        ..[21] = n;
      for (final s in _ahead.keys) {
        final bit = ((s - _ack) & 0xffff) - 2;
        if (bit >= 0 && bit < n * 8) b[22 + (bit >> 3)] |= 1 << (bit & 7);
      }
    }
    _stamp(b);
    _lastSent = ticks();
    _u.packets.send(b, remote, remotePort);
  }

  @override
  void add(Uint8List data) {
    if (_phase.index >= _Phase.closing.index || data.isEmpty) return;
    if (_queued == 0) scheduleMicrotask(_fill);
    _queue.add(data);
    _queued += data.length;
  }

  void _fill() {
    if (_phase != _Phase.open && _phase != _Phase.called) return;
    final limit = min(_window, _theirRoom.toDouble());
    if (_lost > 0) {
      for (final p in _out) {
        if (!p.lost) continue;
        if (_flying > 0 && _flying + p.size > limit) return;
        p.lost = false;
        _lost--;
        _flying += p.size;
        resent++;
        if (!_transmit(p)) return _setLost(p);
      }
    }
    while (_queued > 0 && _out.length < 1000) {
      final n = min(_queued, Utp._most);
      if (_flying + n > limit) {
        if (_flying > 0) {
          _full = ticks();
          break;
        }
        // The other side has no room. It says so when it has again, and in case that gets lost
        // we ask now and then.
        if (_theirRoom < n) {
          if (ticks() < _askAt) break;
          _askAt = ticks() + 3000;
        }
      }
      final b = _header(_data, _seq, n);
      for (var done = 0; done < n;) {
        final first = _queue.first, take = min(n - done, first.length - _queueAt);
        b.setRange(20 + done, 20 + done + take, first, _queueAt);
        done += take;
        if ((_queueAt += take) == first.length) {
          _queue.removeFirst();
          _queueAt = 0;
        }
      }
      _queued -= n;
      final p = _Sent(b, _seq, n);
      _seq = (_seq + 1) & 0xffff;
      if (_out.isEmpty) _lateAt = ticks() + _patience;
      _out.add(p);
      _flying += n;
      if (!_transmit(p)) {
        _setLost(p);
        break;
      }
    }
    if (_queued <= _enough) {
      _ready?.complete();
      _ready = null;
    }
  }

  // --- receiving ---

  void _heard(Uint8List b) {
    if (_phase == _Phase.gone) return;
    final v = ByteData.sublistView(b);
    final type = b[0] >> 4, seq = v.getUint16(16), ack = v.getUint16(18);
    Uint8List? gaps;
    var at = 20;
    for (var kind = b[1]; kind != 0;) {
      if (at + 2 > b.length || at + 2 + b[at + 1] > b.length) return;
      if (kind == 1) gaps = Uint8List.sublistView(b, at + 2, at + 2 + b[at + 1]);
      kind = b[at];
      at += 2 + b[at + 1];
    }
    final now = ticks();
    if (type == _syn) {
      // our answer got lost on the way
      if (_phase == _Phase.called && seq == _ack) _sendState();
      return;
    }
    final behind = (_seq - 1 - ack) & 0xffff;
    if (behind > _out.length + 2000) return; // confirms something that was never sent
    if (_phase == _Phase.calling) {
      if (type != _state || behind != 0) return;
      _ack = (seq - 1) & 0xffff;
      _phase = _Phase.open;
    } else if (_phase == _Phase.called) {
      _phase = _Phase.open;
    }
    _lastHeard = now;
    _answer = (Utp._now() - v.getUint32(4)) & 0xffffffff;
    _theirRoom = v.getUint32(12);

    var bytes = 0;
    int? trip;
    void confirmed(_Sent p) {
      if (p.lost) {
        _lost--;
      } else {
        _flying -= p.size;
      }
      p
        ..acked = true
        ..lost = false;
      bytes += p.size;
      if (p.sends == 1) trip = Utp._now() - p.sentAt;
    }

    final inLine = behind <= _out.length ? _out.length - behind : 0;
    for (var i = 0; i < inLine; i++) {
      final p = _out.removeFirst();
      if (!p.acked) confirmed(p);
    }
    var missing = false;
    if (gaps != null && _out.isNotEmpty) {
      final first = _out.first.seq;
      for (var bit = 0; bit < gaps.length * 8; bit++) {
        if (gaps[bit >> 3] & (1 << (bit & 7)) == 0) continue;
        final i = (ack + 2 + bit - first) & 0xffff;
        if (i < _out.length && !_out.elementAt(i).acked) confirmed(_out.elementAt(i));
      }
      // three that left later have arrived: this one won't any more
      var after = 0, again = 0;
      final list = _out.toList();
      for (var i = list.length - 1; i >= 0; i--) {
        final p = list[i];
        if (p.acked) {
          after++;
        } else if (after >= 3 && !p.lost && ((p.seq - _resendFrom) & 0xffff) < 0x8000 && again < 8) {
          again++;
          resent++;
          missing = true;
          _transmit(p);
        }
      }
      if (missing) _resendFrom = _seq;
    }
    final packetOnly = type == _state && b.length == at;
    if (inLine == 0 && bytes == 0 && packetOnly && gaps == null && _out.isNotEmpty) {
      if (++_same == 3) {
        missing = true;
        resent++;
        _transmit(_out.first);
      }
    } else if (inLine > 0) {
      _same = 0;
    }
    if (missing && now - _halved > max(100, rtt)) {
      _halved = now;
      _window = max(Utp._most.toDouble(), _window / 2);
      _slow = false;
      _threshold = _window.round();
    }
    if (inLine > 0 || bytes > 0) {
      _timeouts = 0;
      if (trip != null) _measure(trip!);
      _lateAt = now + _patience;
      if (bytes > 0) _steer(v.getUint32(8), bytes, now);
    }
    if (_calling != null) {
      _calling!.complete(this);
      _calling = null;
    }

    if (type == _data || type == _fin) {
      final off = (seq - _ack - 1) & 0xffff;
      if (type == _fin) _end_ = seq;
      final body = type == _fin ? Uint8List(0) : Uint8List.sublistView(b, at);
      if (off == 0 && _heldBytes > _room * 2) {
        // far more than we offered to take: not confirmed, so it comes again later
      } else if (off == 0) {
        _take(body);
        _ack = seq;
        for (Uint8List? next; (next = _ahead.remove((_ack + 1) & 0xffff)) != null;) {
          _aheadBytes -= next!.length;
          _take(next);
          _ack = (_ack + 1) & 0xffff;
        }
      } else if (off < 2000 && _aheadBytes + _heldBytes < _room * 2) {
        if (_ahead[seq] == null) {
          _ahead[seq] = body;
          _aheadBytes += body.length;
        }
      }
      _owed = true;
      _u._owes(this);
      if (_end_ >= 0 && _ack == _end_ && !_closedIn) {
        _closedIn = true;
        if (_held.isEmpty) _in.close();
      }
    }
    if (_finSent && _out.isEmpty) {
      if (_owed) _sendState();
      return _end(null);
    }
    _fill();
  }

  void _take(Uint8List body) {
    if (body.isEmpty || _closedIn || _phase.index >= _Phase.closing.index) return;
    if (_held.isEmpty && _in.hasListener && !_in.isPaused) return _in.add(body);
    _held.add(body);
    _heldBytes += body.length;
  }

  void _release() {
    final before = _space;
    while (_held.isNotEmpty && _in.hasListener && !_in.isPaused && !_in.isClosed) {
      final b = _held.removeFirst();
      _heldBytes -= b.length;
      _in.add(b);
    }
    if (_held.isEmpty && _closedIn && !_in.isClosed) _in.close();
    // the other side may be waiting for room
    if (before < Utp._most && _space >= Utp._most && _phase == _Phase.open) _sendState();
  }

  void _measure(int trip) {
    if (_rtt == 0) {
      _rtt = trip;
      _spread = trip ~/ 2;
    } else {
      _spread += ((_rtt - trip).abs() - _spread) ~/ 4;
      _rtt += (trip - _rtt) ~/ 8;
    }
    _patience = ((_rtt + _spread * 4) ~/ 1000).clamp(500, 10000);
  }

  /// Our packets say when they left and the other side says how long they took. Once that grows
  /// by more than a tenth of a second over the best it has been, the line is filling up.
  void _steer(int took, int bytes, int now) {
    var delay = 0;
    if (took != 0) {
      _zero ??= took;
      final sample = ((took - _zero!) & 0xffffffff).toSigned(32);
      final minute = now ~/ 60000;
      if (minute != _lowMinute) {
        _lowMinute = minute;
        _lows.add(sample);
        if (_lows.length > 5) _lows.removeAt(0);
      } else if (sample < _lows.last) {
        _lows.last = sample;
      }
      _recent.add(sample);
      if (_recent.length > 3) _recent.removeAt(0);
      delay = max(0, _recent.reduce(min) - _lows.reduce(min));
    }
    final share = min(bytes, _window) / max(_window, bytes);
    var gain = 3000 * share * (_target - delay) / _target;
    // a window that wasn't used up says nothing about what the line can take
    if (gain > 0 && now - _full > 1000) gain = 0;
    if (_slow) {
      if (delay > _target * 0.9 || _window + bytes > _threshold) {
        _slow = false;
        _threshold = _window.round();
      } else if (now - _full <= 1000) {
        gain = max(gain, bytes.toDouble());
      }
    }
    _window = (_window + gain).clamp(Utp._most.toDouble(), (8 << 20).toDouble());
  }

  void _tick(int now) {
    if (_phase == _Phase.gone) return;
    if (_out.isNotEmpty && now >= _lateAt) {
      if (++_timeouts > (_phase == _Phase.calling ? 2 : 5)) return _end(const SocketException('No answer'));
      _patience = min(_patience * 2, 10000);
      _lateAt = now + _patience;
      if (_phase == _Phase.calling || _finSent && _out.length == 1) {
        _transmit(_out.first);
      } else {
        // nothing came back: start over small, and send again what is still open
        _window = Utp._most.toDouble();
        _slow = true;
        _out.forEach(_setLost);
        _resendFrom = _seq;
      }
    }
    if (_lost > 0 || _queued > 0) _fill();
    if (_phase == _Phase.called && now - _lastHeard > 10000) return _end(null);
    if (_phase == _Phase.closing && now - _lastHeard > 10000) return _end(null);
    if (_phase == _Phase.open && now - _lastSent > 29000) _sendState();
  }

  @override
  void close() {
    if (_phase.index >= _Phase.closing.index) return;
    if (_phase == _Phase.calling) return _end(const SocketException('Closed'));
    _phase = _Phase.closing;
    _queue.clear();
    _queued = 0;
    _held.clear();
    _heldBytes = 0;
    _ready?.complete();
    _ready = null;
    if (!_in.isClosed) _in.close();
    _finSent = true;
    _lastHeard = ticks();
    _queuePacket(_fin, null, 0, 0);
  }

  void _end(Object? e) {
    if (_phase == _Phase.gone) return;
    final was = _phase;
    _phase = _Phase.gone;
    _u._remove(this);
    _ready?.complete();
    _ready = null;
    final c = _calling;
    _calling = null;
    if (c != null) return c.completeError(e ?? const SocketException('Closed'));
    if (_in.isClosed) return;
    if (e != null && was == _Phase.open && _in.hasListener) _in.addError(e);
    _in.close();
  }
}
