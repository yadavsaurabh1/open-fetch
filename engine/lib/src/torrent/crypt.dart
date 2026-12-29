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
import 'dart:math';
import 'dart:typed_data';

import '../net/link.dart';
import 'sha1.dart';

class Rc4 {
  final _s = Uint8List(256);
  int _i = 0, _j = 0;

  Rc4(Uint8List key) {
    for (var i = 0; i < 256; i++) {
      _s[i] = i;
    }
    for (var i = 0, j = 0; i < 256; i++) {
      j = (j + _s[i] + key[i % key.length]) & 0xff;
      final t = _s[i];
      _s[i] = _s[j];
      _s[j] = t;
    }
  }

  Uint8List call(Uint8List b) {
    final s = _s, out = Uint8List(b.length);
    var i = _i, j = _j;
    for (var n = 0; n < b.length; n++) {
      i = (i + 1) & 0xff;
      final a = s[i];
      j = (j + a) & 0xff;
      final c = s[j];
      s[i] = c;
      s[j] = a;
      out[n] = b[n] ^ s[(a + c) & 0xff];
    }
    _i = i;
    _j = j;
    return out;
  }
}

/// How connections to peers are made.
enum Crypt { off, prefer, require }

class CryptProblem implements Exception {
  final String text;
  const CryptProblem(this.text);
  @override
  String toString() => text;
}

final _prime = BigInt.parse(
  'FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74020BBEA63B139B22514A08798E3404DD'
  'EF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245E485B576625E7EC6F44C42E9A63A36210000000000090563',
  radix: 16,
);
final _random = Random.secure();
Uint8List _noise(int n) => Uint8List.fromList([for (var i = 0; i < n; i++) _random.nextInt(256)]);
BigInt _number(Uint8List b) => b.fold(BigInt.zero, (n, x) => n << 8 | BigInt.from(x));
Uint8List _bytes(BigInt n) {
  final b = Uint8List(96);
  for (var i = 95; i >= 0; i--, n >>= 8) {
    b[i] = (n & BigInt.from(0xff)).toInt();
  }
  return b;
}

Uint8List _hash(String word, List<Uint8List> parts) =>
    sha1(Uint8List.fromList([...word.codeUnits, for (final p in parts) ...p]));
Uint8List _xor(Uint8List a, Uint8List b) => Uint8List.fromList([for (var i = 0; i < a.length; i++) a[i] ^ b[i]]);
bool _same(Uint8List a, Uint8List b) {
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

class _Key {
  final BigInt _own = _number(_noise(20));
  late final Uint8List public = _bytes(BigInt.two.modPow(_own, _prime));
  Uint8List shared(Uint8List other) => _bytes(_number(other).modPow(_own, _prime));
}

/// Hides what a connection is about (message stream encryption), because some networks slow
/// torrents down or cut them off. It is not meant to keep secrets.
class CryptLink implements Link {
  final Link _link;
  final _in = StreamController<Uint8List>(sync: true);
  late final StreamSubscription<Uint8List> _sub;
  Rc4? _read, _write;
  Uint8List _held = Uint8List(0);
  Completer<void>? _more;
  bool _through = false, _over = false;

  CryptLink._(this._link) {
    _sub = _link.input.listen(
      (b) {
        if (_through) {
          if (!_in.isClosed) _in.add(_read?.call(b) ?? b);
        } else {
          _held = _held.isEmpty ? b : Uint8List.fromList([..._held, ...b]);
          _wake();
        }
      },
      onError: (Object e) {
        _over = true;
        _wake();
        if (_through && !_in.isClosed) _in.addError(e);
      },
      onDone: () {
        _over = true;
        _wake();
        _in.close();
      },
    );
    _in
      ..onPause = _sub.pause
      ..onResume = _sub.resume;
  }

  void _wake() {
    _more?.complete();
    _more = null;
  }

  Future<Uint8List> _take(int n) async {
    while (_held.length < n) {
      if (_over) throw const CryptProblem('Hung up while agreeing on a key');
      await (_more = Completer()).future;
    }
    final b = Uint8List.fromList(Uint8List.sublistView(_held, 0, n));
    _held = Uint8List.sublistView(_held, n);
    return b;
  }

  /// Skips padding of an unknown length, up to and with [mark].
  Future<void> _find(Uint8List mark) async {
    for (var skipped = 0; skipped <= 512; skipped++) {
      while (_held.length < mark.length) {
        if (_over) throw const CryptProblem('Hung up while agreeing on a key');
        await (_more = Completer()).future;
      }
      if (_same(mark, _held)) {
        _held = Uint8List.sublistView(_held, mark.length);
        return;
      }
      _held = Uint8List.sublistView(_held, 1);
    }
    throw const CryptProblem('Does not speak this kind of encryption');
  }

  Future<Uint8List> _plain(int n) async => _read!(await _take(n));

  void _keys(Uint8List secret, Uint8List hash, {required bool first}) {
    Rc4 key(String w) => Rc4(_hash(w, [secret, hash]))..call(Uint8List(1024));
    _write = key(first ? 'keyA' : 'keyB');
    _read = key(first ? 'keyB' : 'keyA');
  }

  void _go({required bool rc4}) {
    if (!rc4) _read = _write = null;
    _through = true;
    final rest = _held;
    _held = Uint8List(0);
    if (rest.isNotEmpty) {
      scheduleMicrotask(() => _in.isClosed ? null : _in.add(_read?.call(rest) ?? Uint8List.fromList(rest)));
    }
  }

  static Future<T> _within<T>(CryptLink c, Future<T> Function() what) async {
    try {
      return await what().timeout(
        const Duration(seconds: 12),
        onTimeout: () => throw const CryptProblem('No answer while agreeing on a key'),
      );
    } catch (_) {
      c.close();
      rethrow;
    }
  }

  /// Starts it. Both ways of going on after the greeting are offered unless [only] allows just the
  /// encrypted one.
  static Future<CryptLink> start(Link link, Uint8List hash, {bool only = false}) {
    final c = CryptLink._(link);
    return _within(c, () async {
      final key = _Key();
      link.add(Uint8List.fromList([...key.public, ..._noise(_random.nextInt(512))]));
      final secret = key.shared(await c._take(96));
      c._keys(secret, hash, first: true);
      link
        ..add(_hash('req1', [secret]))
        ..add(_xor(_hash('req2', [hash]), _hash('req3', [secret])))
        ..add(c._write!(Uint8List.fromList([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, only ? 2 : 3, 0, 0, 0, 0])));
      final zero = Uint8List(8);
      await c._find(c._read!(zero));
      final how = await c._plain(6);
      await c._plain(how[4] << 8 | how[5]);
      if (how[3] != 1 && how[3] != 2 || only && how[3] == 1) {
        throw const CryptProblem('Wants another kind of encryption');
      }
      c._go(rc4: how[3] == 2);
      return c;
    });
  }

  /// Answers it. [first] is what came in already and [hashes] what we could be asked for.
  static Future<(CryptLink, Uint8List)> answer(Link link, Iterable<Uint8List> Function() hashes, {bool only = false}) {
    final c = CryptLink._(link);
    return _within(c, () async {
      final key = _Key();
      final secret = key.shared(await c._take(96));
      link.add(Uint8List.fromList([...key.public, ..._noise(_random.nextInt(512))]));
      await c._find(_hash('req1', [secret]));
      final about = _xor(await c._take(20), _hash('req3', [secret]));
      final hash = hashes().where((h) => _same(_hash('req2', [h]), about)).firstOrNull;
      if (hash == null) throw const CryptProblem('Asks for a torrent we do not have');
      c._keys(secret, hash, first: false);
      final head = await c._plain(14);
      if (head.take(8).any((b) => b != 0)) throw const CryptProblem('Does not speak this kind of encryption');
      await c._plain(head[12] << 8 | head[13]);
      final n = await c._plain(2);
      final early = await c._plain(n[0] << 8 | n[1]);
      final rc4 = head[11] & 2 != 0;
      if (!rc4 && (only || head[11] & 1 == 0)) throw const CryptProblem('Wants another kind of encryption');
      link.add(c._write!(Uint8List.fromList([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, rc4 ? 2 : 1, 0, 0])));
      if (early.isNotEmpty) c._in.add(early);
      c._go(rc4: rc4);
      return (c, hash);
    });
  }

  @override
  Stream<Uint8List> get input => _in.stream;
  @override
  void add(Uint8List data) => _link.add(_write?.call(data) ?? data);
  @override
  Future<void> get ready => _link.ready;
  @override
  void close() {
    _over = true;
    _wake();
    _link.close();
    _in.close();
  }

  /// Some peers only want the beginning hidden, which is enough to get past most filters.
  bool get hidden => _write != null;
  @override
  String get kind => '${_link.kind}, encrypted${hidden ? '' : ' start'}';
  @override
  InternetAddress get remote => _link.remote;
  @override
  int get remotePort => _link.remotePort;
}
