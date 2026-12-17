import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

class RouterProfile {
  final String id;
  final String label;
  final String host;
  final int port;
  final String username;
  final String password;
  final bool isDefault;

  const RouterProfile({
    required this.id,
    required this.label,
    required this.host,
    this.port = 8728,
    required this.username,
    required this.password,
    this.isDefault = false,
  });

  RouterProfile copyWith({
    String? id,
    String? label,
    String? host,
    int? port,
    String? username,
    String? password,
    bool? isDefault,
  }) {
    return RouterProfile(
      id: id ?? this.id,
      label: label ?? this.label,
      host: host ?? this.host,
      port: port ?? this.port,
      username: username ?? this.username,
      password: password ?? this.password,
      isDefault: isDefault ?? this.isDefault,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'label': label,
        'host': host,
        'port': port,
        'username': username,
        'password': password,
        'isDefault': isDefault,
      };

  factory RouterProfile.fromJson(Map<String, dynamic> m) => RouterProfile(
        id: (m['id'] ?? '').toString(),
        label: (m['label'] ?? '').toString(),
        host: (m['host'] ?? '').toString(),
        port: (m['port'] is int) ? m['port'] as int : int.tryParse('${m['port']}') ?? 8728,
        username: (m['username'] ?? 'admin').toString(),
        password: (m['password'] ?? '').toString(),
        isDefault: m['isDefault'] == true,
      );
}

class RouterStore {
  static const _kRouters = 'nova_isp_routers_v1';
  static const _kNetName = 'nova_isp_network_name_v1';

  static Future<List<RouterProfile>> loadAll() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(_kRouters);
      if (raw == null || raw.isEmpty) return [];
      final list = jsonDecode(raw) as List<dynamic>;
      return list
          .whereType<Map<String, dynamic>>()
          .map(RouterProfile.fromJson)
          .toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> saveAll(List<RouterProfile> list) async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_kRouters, jsonEncode(list.map((e) => e.toJson()).toList()));
    } catch (_) {}
  }

  static Future<void> upsert(RouterProfile profile, {bool makeDefault = true}) async {
    final all = await loadAll();
    final updated = <RouterProfile>[];
    bool found = false;
    for (final r in all) {
      if (r.id == profile.id) {
        updated.add(profile.copyWith(isDefault: makeDefault ? true : profile.isDefault));
        found = true;
      } else {
        updated.add(makeDefault ? r.copyWith(isDefault: false) : r);
      }
    }
    if (!found) {
      updated.insert(0, profile.copyWith(isDefault: makeDefault || all.isEmpty));
    }
    await saveAll(updated);
  }

  static Future<void> remove(String id) async {
    final all = await loadAll();
    all.removeWhere((e) => e.id == id);
    if (all.isNotEmpty && !all.any((e) => e.isDefault)) {
      all[0] = all[0].copyWith(isDefault: true);
    }
    await saveAll(all);
  }

  static Future<String> getNetworkName() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final v = (sp.getString(_kNetName) ?? '').trim();
      return v.isEmpty ? 'SAIF.NET' : v;
    } catch (_) {
      return 'SAIF.NET';
    }
  }

  static Future<void> setNetworkName(String name) async {
    try {
      final sp = await SharedPreferences.getInstance();
      final clean = name.trim().isEmpty ? 'SAIF.NET' : name.trim();
      await sp.setString(_kNetName, clean);
    } catch (_) {}
  }
}
