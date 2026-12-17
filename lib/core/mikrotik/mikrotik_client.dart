import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';

class ApiResult {
  final bool ok;
  final List<Map<String, String>> rows;
  final String error;

  const ApiResult({
    required this.ok,
    this.rows = const [],
    this.error = '',
  });
}

class MikroTikClient {
  MikroTikClient._();
  static final MikroTikClient instance = MikroTikClient._();

  Socket? _socket;
  StreamSubscription<List<int>>? _sub;
  final List<int> _rxBuf = <int>[];
  final List<String> _currentWords = <String>[];
  final StreamController<List<String>> _sentenceCtrl = StreamController<List<String>>.broadcast();

  Future<void> _queue = Future<void>.value();
  bool _connected = false;

  String _host = '';
  int _port = 8728;
  String _username = '';
  String _password = '';

  bool get isConnected => _connected && _socket != null;
  String get currentHost => _host;
  int get currentPort => _port;
  String get currentUser => _username;

  Future<ApiResult> connect({
    required String host,
    required int port,
    required String username,
    required String password,
    Duration timeout = const Duration(seconds: 10),
  }) {
    _host = host.trim();
    _port = port;
    _username = username.trim();
    _password = password;
    return _enqueue(() => _connectInternal(timeout));
  }

  Future<void> disconnect() {
    return _enqueue(() async {
      await _dropSocket();
    });
  }

  Future<ApiResult> command(
    String path, [
    Map<String, String>? params,
    Duration timeout = const Duration(seconds: 20),
  ]) {
    return _enqueue(() => _runWithReconnect(path, params, timeout));
  }

  Future<T> _enqueue<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _queue = _queue.then((_) async {
      try {
        final res = await action();
        if (!completer.isCompleted) completer.complete(res);
      } catch (e) {
        if (!completer.isCompleted) completer.completeError(e);
      }
    });
    return completer.future;
  }

  Future<ApiResult> _runWithReconnect(
    String path,
    Map<String, String>? params,
    Duration timeout,
  ) async {
    if (!isConnected) {
      if (_host.isEmpty) {
        return const ApiResult(ok: false, error: 'لم يتم الاتصال بأي راوتر');
      }
      final conn = await _connectInternal(const Duration(seconds: 10));
      if (!conn.ok) return conn;
    }

    final first = await _execSingle(path, params, timeout);
    if (first.ok) return first;

    // Auto-reconnect once on socket drop / timeout
    if (!isConnected && _host.isNotEmpty) {
      final reconn = await _connectInternal(const Duration(seconds: 10));
      if (reconn.ok) {
        return await _execSingle(path, params, timeout);
      }
    }
    return first;
  }

  Future<ApiResult> _connectInternal(Duration timeout) async {
    await _dropSocket();
    if (_host.isEmpty) {
      return const ApiResult(ok: false, error: 'يرجى إدخال عنوان IP الراوتر');
    }
    try {
      final sock = await Socket.connect(_host, _port, timeout: timeout);
      sock.setOption(SocketOption.tcpNoDelay, true);
      _socket = sock;
      _rxBuf.clear();
      _currentWords.clear();

      _sub = sock.listen(
        _onBytes,
        onError: (_) {
          _connected = false;
        },
        onDone: () {
          _connected = false;
        },
        cancelOnError: false,
      );

      // RouterOS v6.43+ & v7 direct login
      final loginRes = await _execRaw(
        ['/login', '=name=$_username', '=password=$_password'],
        timeout,
      );

      if (!loginRes.ok) {
        await _dropSocket();
        return ApiResult(ok: false, error: _translateError(loginRes.error));
      }

      // Legacy RouterOS < 6.43 challenge-response fallback
      final challenge = loginRes.rows.isNotEmpty ? (loginRes.rows.first['ret'] ?? '') : '';
      if (challenge.isNotEmpty) {
        final chalBytes = _hexToBytes(challenge);
        final payload = <int>[0, ...utf8.encode(_password), ...chalBytes];
        final digest = md5.convert(payload).toString();
        final legRes = await _execRaw(
          ['/login', '=name=$_username', '=response=00$digest'],
          timeout,
        );
        if (!legRes.ok) {
          await _dropSocket();
          return ApiResult(ok: false, error: _translateError(legRes.error));
        }
      }

      _connected = true;
      return const ApiResult(ok: true);
    } on SocketException catch (e) {
      await _dropSocket();
      return ApiResult(ok: false, error: _translateError(e.message));
    } on TimeoutException {
      await _dropSocket();
      return const ApiResult(ok: false, error: 'انتهت مهلة الاتصال بالراوتر — تحقق من IP وبورت 8728');
    } catch (e) {
      await _dropSocket();
      return ApiResult(ok: false, error: _translateError(e.toString()));
    }
  }

  Future<void> _dropSocket() async {
    _connected = false;
    final sub = _sub;
    _sub = null;
    try {
      await sub?.cancel();
    } catch (_) {}
    final sock = _socket;
    _socket = null;
    try {
      sock?.destroy();
    } catch (_) {}
    _rxBuf.clear();
    _currentWords.clear();
  }

  Future<ApiResult> _execSingle(
    String path,
    Map<String, String>? params,
    Duration timeout,
  ) async {
    final cleanPath = path.trim().startsWith('/') ? path.trim() : '/${path.trim()}';
    final words = <String>[cleanPath];
    if (params != null) {
      params.forEach((k, v) {
        final key = k.trim();
        if (key.isEmpty) return;
        if (key.startsWith('?') || key.startsWith('=')) {
          words.add(v.isEmpty ? key : '$key=$v');
        } else {
          words.add('=$key=$v');
        }
      });
    }
    return _execRaw(words, timeout);
  }

  Future<ApiResult> _execRaw(List<String> words, Duration timeout) async {
    final sock = _socket;
    if (sock == null) {
      return const ApiResult(ok: false, error: 'الاتصال بالراوتر غير مفتوح');
    }

    final rows = <Map<String, String>>[];
    String trapError = '';
    final doneCompleter = Completer<void>();

    late StreamSubscription<List<String>> listener;
    listener = _sentenceCtrl.stream.listen((sentence) {
      if (sentence.isEmpty) return;
      final tag = sentence.first;
      final attrs = _parseAttrs(sentence);

      if (tag == '!re') {
        rows.add(attrs);
      } else if (tag == '!trap') {
        trapError = attrs['message'] ?? attrs['category'] ?? 'رفض الراوتر تنفيذ الأمر';
      } else if (tag == '!fatal') {
        trapError = attrs['message'] ?? 'انقطع الاتصال بالراوتر';
        _connected = false;
        if (!doneCompleter.isCompleted) doneCompleter.complete();
      } else if (tag == '!done') {
        if (attrs.isNotEmpty) rows.add(attrs);
        if (!doneCompleter.isCompleted) doneCompleter.complete();
      }
    });

    try {
      final bytes = _encodeSentence(words);
      sock.add(bytes);
      await sock.flush();
      await doneCompleter.future.timeout(timeout);
      if (trapError.isNotEmpty) {
        return ApiResult(ok: false, rows: rows, error: _translateError(trapError));
      }
      return ApiResult(ok: true, rows: rows);
    } on TimeoutException {
      // Reset socket so stale replies from a hanging command never desync future commands
      await _dropSocket();
      return const ApiResult(ok: false, error: 'انتهت مهلة الرد من الراوتر');
    } catch (e) {
      await _dropSocket();
      return ApiResult(ok: false, error: _translateError(e.toString()));
    } finally {
      await listener.cancel();
    }
  }

  void _onBytes(List<int> chunk) {
    _rxBuf.addAll(chunk);
    while (_rxBuf.isNotEmpty) {
      final header = _tryReadLength(_rxBuf);
      if (header == null) break;
      final wordLen = header.$1;
      final headerLen = header.$2;

      if (_rxBuf.length < headerLen + wordLen) break;

      if (wordLen == 0) {
        _rxBuf.removeRange(0, headerLen);
        final sentence = List<String>.from(_currentWords);
        _currentWords.clear();
        if (sentence.isNotEmpty && !_sentenceCtrl.isClosed) {
          _sentenceCtrl.add(sentence);
        }
      } else {
        final wordBytes = _rxBuf.sublist(headerLen, headerLen + wordLen);
        _rxBuf.removeRange(0, headerLen + wordLen);
        final word = utf8.decode(wordBytes, allowMalformed: true);
        _currentWords.add(word);
      }
    }
  }

  List<int> _encodeSentence(List<String> words) {
    final out = <int>[];
    for (final w in words) {
      final wb = utf8.encode(w);
      out.addAll(_encodeLength(wb.length));
      out.addAll(wb);
    }
    out.add(0);
    return out;
  }

  List<int> _encodeLength(int len) {
    if (len < 0x80) {
      return [len];
    } else if (len < 0x4000) {
      final v = len | 0x8000;
      return [(v >> 8) & 0xFF, v & 0xFF];
    } else if (len < 0x200000) {
      final v = len | 0xC00000;
      return [(v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF];
    } else if (len < 0x10000000) {
      final v = len | 0xE0000000;
      return [(v >> 24) & 0xFF, (v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF];
    } else {
      return [
        0xF0,
        (len >> 24) & 0xFF,
        (len >> 16) & 0xFF,
        (len >> 8) & 0xFF,
        len & 0xFF,
      ];
    }
  }

  (int, int)? _tryReadLength(List<int> buf) {
    if (buf.isEmpty) return null;
    final b0 = buf[0];
    if ((b0 & 0x80) == 0) {
      return (b0, 1);
    } else if ((b0 & 0xC0) == 0x80) {
      if (buf.length < 2) return null;
      return ((((b0 & ~0xC0) << 8) | buf[1]), 2);
    } else if ((b0 & 0xE0) == 0xC0) {
      if (buf.length < 3) return null;
      return ((((b0 & ~0xE0) << 16) | (buf[1] << 8) | buf[2]), 3);
    } else if ((b0 & 0xF0) == 0xE0) {
      if (buf.length < 4) return null;
      return ((((b0 & ~0xF0) << 24) | (buf[1] << 16) | (buf[2] << 8) | buf[3]), 4);
    } else if (b0 == 0xF0) {
      if (buf.length < 5) return null;
      return (((buf[1] << 24) | (buf[2] << 16) | (buf[3] << 8) | buf[4]), 5);
    }
    return (0, 1);
  }

  Map<String, String> _parseAttrs(List<String> sentence) {
    final map = <String, String>{};
    for (int i = 1; i < sentence.length; i++) {
      final w = sentence[i];
      if (!w.startsWith('=')) continue;
      final idx = w.indexOf('=', 1);
      if (idx == -1) {
        map[w.substring(1)] = '';
      } else {
        map[w.substring(1, idx)] = w.substring(idx + 1);
      }
    }
    return map;
  }

  List<int> _hexToBytes(String hex) {
    final out = <int>[];
    final clean = hex.trim();
    for (int i = 0; i + 1 < clean.length; i += 2) {
      out.add(int.parse(clean.substring(i, i + 2), radix: 16));
    }
    return out;
  }

  String _translateError(String raw) {
    final s = raw.trim();
    final low = s.toLowerCase();
    if (low.contains('invalid user name or password') || low.contains('cannot log in')) {
      return 'اسم المستخدم أو كلمة المرور غير صحيحة';
    }
    if (low.contains('refused')) {
      return 'تم رفض الاتصال — تأكد أن خدمة API مفعّلة على بورت $_port';
    }
    if (low.contains('network is unreachable') || low.contains('no route to host') || low.contains('host lookup')) {
      return 'تعذر الوصول لعنوان الراوتر — تحقق من اتصال الواي فاي والشبكة';
    }
    if (low.contains('timed out') || low.contains('timeout')) {
      return 'انتهت مهلة الاتصال بالراوتر';
    }
    if (low.contains('not enough permissions')) {
      return 'صلاحيات الحساب غير كافية لتنفيذ هذا الأمر';
    }
    return s.isEmpty ? 'حدث خطأ غير متوقع في الاتصال بالراوتر' : s;
  }
}
