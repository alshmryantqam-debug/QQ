import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

class NovaDb {
  NovaDb._();
  static final instance = NovaDb._();
  Database? _db;
  Future<Database> get database async => _db ??= await _open();
  Future<Database> _open() async {
    final root = await getDatabasesPath();
    return openDatabase(p.join(root, 'nova_isp.db'), version: 1, onCreate: (db, _) async {
      await db.execute('CREATE TABLE subscriber_meta (username TEXT PRIMARY KEY, full_name TEXT, tower TEXT, price TEXT, expiry TEXT, script_tail TEXT, gps TEXT, phone TEXT, router_port INTEGER, frozen_days INTEGER DEFAULT 0)');
      await db.execute("CREATE TABLE payments (id INTEGER PRIMARY KEY AUTOINCREMENT, username TEXT, full_name TEXT, amount REAL, days INTEGER, new_expiry TEXT, kind TEXT CHECK(kind IN ('pay_only','renew')), created_at TEXT)");
      await db.execute('CREATE TABLE towers (name TEXT PRIMARY KEY)');
    });
  }
  Future<void> addPayment(Map<String, Object?> values) async { await (await database).insert('payments', values); }
  Future<List<Map<String, Object?>>> payments() async { final db = await database; return db.query('payments', orderBy: 'created_at DESC'); }
  Future<void> addTower(String name) async { final value = name.trim(); if (value.isNotEmpty) await (await database).insert('towers', {'name': value}, conflictAlgorithm: ConflictAlgorithm.ignore); }
  Future<List<String>> towers() async { final db = await database; final rows = await db.query('towers', columns: ['name']); return rows.map((row) => row['name'] as String).toList(); }
}
