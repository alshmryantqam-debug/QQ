import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

class PaymentRecord {
  final int? id;
  final String username;
  final String fullName;
  final double amount;
  final int days;
  final String newExpiry;
  final String kind; // 'pay_only' | 'renew'
  final String createdAt; // YYYY-MM-DD HH:MM

  const PaymentRecord({
    this.id,
    required this.username,
    required this.fullName,
    required this.amount,
    required this.days,
    required this.newExpiry,
    required this.kind,
    required this.createdAt,
  });

  Map<String, dynamic> toMap() => {
        if (id != null) 'id': id,
        'username': username,
        'full_name': fullName,
        'amount': amount,
        'days': days,
        'new_expiry': newExpiry,
        'kind': kind,
        'created_at': createdAt,
      };

  factory PaymentRecord.fromMap(Map<String, dynamic> m) => PaymentRecord(
        id: m['id'] is int ? m['id'] as int : null,
        username: (m['username'] ?? '').toString(),
        fullName: (m['full_name'] ?? '').toString(),
        amount: (m['amount'] is num) ? (m['amount'] as num).toDouble() : double.tryParse('${m['amount']}') ?? 0,
        days: (m['days'] is int) ? m['days'] as int : int.tryParse('${m['days']}') ?? 0,
        newExpiry: (m['new_expiry'] ?? '').toString(),
        kind: (m['kind'] ?? 'pay_only').toString(),
        createdAt: (m['created_at'] ?? '').toString(),
      );
}

class NovaDb {
  NovaDb._();
  static final NovaDb instance = NovaDb._();

  Database? _db;
  bool _fallbackMemory = false;

  final Map<String, Map<String, dynamic>> _memMeta = {};
  final List<PaymentRecord> _memPayments = [];
  final Set<String> _memTowers = {};

  Future<Database?> _open() async {
    if (_fallbackMemory) return null;
    if (_db != null) return _db;
    try {
      final base = await getDatabasesPath();
      final dbPath = p.join(base, 'nova_isp_v2.db');
      _db = await openDatabase(
        dbPath,
        version: 1,
        onCreate: (db, version) async {
          await db.execute('''
            CREATE TABLE subscriber_meta (
              username TEXT PRIMARY KEY,
              full_name TEXT DEFAULT '',
              tower TEXT DEFAULT '',
              price TEXT DEFAULT '',
              expiry TEXT DEFAULT '',
              script_tail TEXT DEFAULT '',
              gps TEXT DEFAULT '',
              phone TEXT DEFAULT '',
              router_port TEXT DEFAULT '80',
              frozen_days INTEGER DEFAULT 0
            )
          ''');
          await db.execute('''
            CREATE TABLE payments (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              username TEXT NOT NULL,
              full_name TEXT DEFAULT '',
              amount REAL NOT NULL,
              days INTEGER DEFAULT 0,
              new_expiry TEXT DEFAULT '',
              kind TEXT DEFAULT 'pay_only',
              created_at TEXT NOT NULL
            )
          ''');
          await db.execute('''
            CREATE TABLE towers (
              name TEXT PRIMARY KEY
            )
          ''');
        },
      );
      return _db;
    } catch (_) {
      _fallbackMemory = true;
      return null;
    }
  }

  Future<Map<String, Map<String, dynamic>>> getAllMeta() async {
    final db = await _open();
    if (db == null) return Map<String, Map<String, dynamic>>.from(_memMeta);
    final rows = await db.query('subscriber_meta');
    final map = <String, Map<String, dynamic>>{};
    for (final r in rows) {
      final u = (r['username'] ?? '').toString();
      if (u.isNotEmpty) map[u] = Map<String, dynamic>.from(r);
    }
    return map;
  }

  Future<void> upsertMeta(String username, Map<String, dynamic> patch) async {
    final u = username.trim();
    if (u.isEmpty) return;
    final db = await _open();
    if (db == null) {
      final cur = Map<String, dynamic>.from(_memMeta[u] ?? {'username': u});
      cur.addAll(patch);
      _memMeta[u] = cur;
      return;
    }
    final existing = await db.query('subscriber_meta', where: 'username = ?', whereArgs: [u], limit: 1);
    final merged = <String, dynamic>{
      'username': u,
      'full_name': '',
      'tower': '',
      'price': '',
      'expiry': '',
      'script_tail': '',
      'gps': '',
      'phone': '',
      'router_port': '80',
      'frozen_days': 0,
    };
    if (existing.isNotEmpty) merged.addAll(existing.first);
    merged.addAll(patch);
    merged['username'] = u;
    await db.insert('subscriber_meta', merged, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> deleteMeta(String username) async {
    final db = await _open();
    if (db == null) {
      _memMeta.remove(username);
      return;
    }
    await db.delete('subscriber_meta', where: 'username = ?', whereArgs: [username]);
  }

  Future<void> addPayment(PaymentRecord rec) async {
    final db = await _open();
    if (db == null) {
      _memPayments.insert(0, rec);
      return;
    }
    await db.insert('payments', rec.toMap());
  }

  Future<List<PaymentRecord>> getPayments({String? username, int limit = 300}) async {
    final db = await _open();
    if (db == null) {
      final list = username == null
          ? _memPayments
          : _memPayments.where((e) => e.username == username).toList();
      return list.take(limit).toList();
    }
    final rows = await db.query(
      'payments',
      where: username != null ? 'username = ?' : null,
      whereArgs: username != null ? [username] : null,
      orderBy: 'id DESC',
      limit: limit,
    );
    return rows.map(PaymentRecord.fromMap).toList();
  }

  Future<List<String>> getCustomTowers() async {
    final db = await _open();
    if (db == null) return _memTowers.toList()..sort();
    final rows = await db.query('towers', orderBy: 'name ASC');
    return rows.map((r) => (r['name'] ?? '').toString()).where((e) => e.isNotEmpty).toList();
  }

  Future<void> addTower(String name) async {
    final clean = name.trim();
    if (clean.isEmpty) return;
    final db = await _open();
    if (db == null) {
      _memTowers.add(clean);
      return;
    }
    await db.insert('towers', {'name': clean}, conflictAlgorithm: ConflictAlgorithm.ignore);
  }

  Future<void> deleteTower(String name) async {
    final db = await _open();
    if (db == null) {
      _memTowers.remove(name);
      return;
    }
    await db.delete('towers', where: 'name = ?', whereArgs: [name]);
  }
}
