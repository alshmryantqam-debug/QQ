import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'api_result.dart';

class MikrotikClient {
  MikrotikClient({required this.host, required this.username, required this.password, this.port = 8728});
  final String host, username, password;
  final int port;
  Socket? _socket;
  StreamSubscription<List<int>>? _sub;
  final List<int> _buffer = [];
  final List<List<String>> _packets = [];
  Completer<List<List<String>>>? _waiter;
  Future<void> _serial = Future.value();
  bool _logged = false, _dead = true;

  Future<void> connect() async {
    if (!_dead && _socket != null && _logged) return;
    _dead = false; _buffer.clear(); _packets.clear();
    _socket = await Socket.connect(host, port, timeout: const Duration(seconds: 8));
    _sub = _socket!.listen(_receive, onError: (Object _) => _drop(), onDone: _drop, cancelOnError: true);
    final response = await _exchange(['/login', '=name=$username', '=password=$password'], const Duration(seconds: 8));
    final challenges = response.expand((p) => p).where((w) => w.startsWith('=ret=')).toList();
    final challenge = challenges.isEmpty ? null : challenges.first;
    if (challenge != null) {
      final digest = md5.convert([0, ...utf8.encode(password), ..._decodeHex(challenge.substring(5))]).toString();
      final legacy = await _exchange(['/login', '=name=$username', '=response=00$digest'], const Duration(seconds: 8));
      final error = _error(legacy); if (error != null) throw Exception(error);
    } else { final error = _error(response); if (error != null) throw Exception(error); }
    _logged = true;
  }

  Future<ApiResult> command(String path, [Map<String, String>? params, Duration? timeout]) {
    final result = Completer<ApiResult>();
    _serial = _serial.then((_) async {
      try {
        if (!_logged || _dead) await connect();
        final words = <String>[path]; params?.forEach((key, value) => words.add('=$key=$value'));
        final reply = await _exchange(words, timeout ?? const Duration(seconds: 12));
        final error = _error(reply); final rows = <Map<String, String>>[];
        for (final packet in reply) { if (packet.isEmpty || packet.first != '!re') continue; final row = <String, String>{}; for (final word in packet.skip(1)) { if (!word.startsWith('=')) continue; final split = word.indexOf('=', 1); if (split > 0) row[word.substring(1, split)] = word.substring(split + 1); } rows.add(row); }
        result.complete(ApiResult(ok: error == null, rows: rows, error: error));
      } catch (e) { _drop(); result.complete(ApiResult(ok: false, error: e.toString().replaceFirst('Exception: ', ''))); }
    });
    return result.future;
  }

  Future<List<List<String>>> _exchange(List<String> words, Duration timeout) async {
    final socket = _socket; if (socket == null || _dead) throw const SocketException('Not connected');
    if (_waiter != null) throw StateError('RouterOS request already in progress');
    _packets.clear(); final completer = Completer<List<List<String>>>(); _waiter = completer;
    try { socket.add(encodeSentence(words)); await socket.flush(); return await completer.future.timeout(timeout, onTimeout: () => throw TimeoutException('انتهت مهلة استجابة الراوتر')); }
    finally { if (identical(_waiter, completer)) _waiter = null; }
  }

  void _receive(List<int> data) {
    _buffer.addAll(data);
    while (_buffer.isNotEmpty) {
      final words = <String>[]; var position = 0; var ended = false;
      while (position < _buffer.length) {
        final decoded = _decodeLength(_buffer, position); if (decoded == null) break;
        final length = decoded.$1; position += decoded.$2;
        if (length == 0) { ended = true; break; }
        if (_buffer.length - position < length) { position -= decoded.$2; break; }
        words.add(utf8.decode(_buffer.sublist(position, position + length), allowMalformed: true)); position += length;
      }
      if (!ended) break;
      _buffer.removeRange(0, position); _packets.add(words);
      if (words.isNotEmpty && const ['!done', '!trap', '!fatal'].contains(words.first)) {
        final waiter = _waiter;
        if (waiter != null && !waiter.isCompleted) { final packets = List<List<String>>.from(_packets); _packets.clear(); waiter.complete(packets); }
      }
    }
  }

  static List<int> encodeSentence(List<String> words) { final output = <int>[]; for (final word in words) { final bytes = utf8.encode(word); output.addAll(_encodeLength(bytes.length)); output.addAll(bytes); } output.add(0); return output; }
  static List<int> _encodeLength(int n) {
    if (n < 0x80) return [n];
    if (n < 0x4000) return [(n >> 8) | 0x80, n & 0xff];
    if (n < 0x200000) return [(n >> 16) | 0xc0, (n >> 8) & 0xff, n & 0xff];
    if (n < 0x10000000) return [(n >> 24) | 0xe0, (n >> 16) & 0xff, (n >> 8) & 0xff, n & 0xff];
    return [0xf0, (n >> 24) & 0xff, (n >> 16) & 0xff, (n >> 8) & 0xff, n & 0xff];
  }
  static (int, int)? _decodeLength(List<int> b, int i) {
    if (i >= b.length) return null; final a = b[i];
    if (a < 0x80) return (a, 1);
    if (a < 0xc0) return i + 1 < b.length ? (((a & 0x3f) << 8) | b[i + 1], 2) : null;
    if (a < 0xe0) return i + 2 < b.length ? (((a & 0x1f) << 16) | (b[i + 1] << 8) | b[i + 2], 3) : null;
    if (a < 0xf0) return i + 3 < b.length ? (((a & 0x0f) << 24) | (b[i + 1] << 16) | (b[i + 2] << 8) | b[i + 3], 4) : null;
    if (a == 0xf0) return i + 4 < b.length ? ((b[i + 1] << 24) | (b[i + 2] << 16) | (b[i + 3] << 8) | b[i + 4], 5) : null;
    throw const FormatException('Invalid RouterOS length');
  }
  static List<int> _decodeHex(String value) { if (value.length.isOdd || !RegExp(r'^[0-9a-fA-F]*$').hasMatch(value)) throw const FormatException('Invalid RouterOS login challenge'); return [for (var i = 0; i < value.length; i += 2) int.parse(value.substring(i, i + 2), radix: 16)]; }
  static String? _error(List<List<String>> packets) { for (final packet in packets) { if (packet.isEmpty || (packet.first != '!trap' && packet.first != '!fatal')) continue; for (final word in packet) { if (word.startsWith('=message=')) return word.substring(9); } return 'رفض الراوتر تنفيذ الأمر'; } return null; }
  void _drop() { _dead = true; _logged = false; final socket = _socket; _socket = null; socket?.destroy(); _sub?.cancel(); _sub = null; _buffer.clear(); _packets.clear(); final waiter = _waiter; _waiter = null; if (waiter != null && !waiter.isCompleted) waiter.completeError(const SocketException('Connection closed')); }
  Future<void> close() async { _drop(); }
}
