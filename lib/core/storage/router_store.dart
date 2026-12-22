import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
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
  static final FlutterSecureStorage _secure = FlutterSecureStorage();

  static String _passwordKey(String id) => 'nova.router.$id.password';

  static Future<List<RouterProfile>> loadAll() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(_kRouters);
      if (raw == null || raw.isEmpty) return [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];

      final profiles = <RouterProfile>[];
      var migratedLegacyPasswords = false;

      for (final entry in decoded.whereType<Map>()) {
        final data = Map<String, dynamic>.from(entry);
        final id = (data['id'] ?? '').toString().trim();
        final legacyPassword = (data['password'] ?? '').toString();
        var password = '';

        if (id.isNotEmpty) {
          try {
            password = await _secure.read(key: _passwordKey(id)) ?? '';
          } catch (_) {
            // Fall back to the legacy value below so an upgrade cannot lock
            // the operator out if Android Keystore is temporarily unavailable.
          }

          if (password.isEmpty && legacyPassword.isNotEmpty) {
            try {
              await _secure.write(key: _passwordKey(id), value: legacyPassword);
              final verified = await _secure.read(key: _passwordKey(id));
              if (verified == legacyPassword) {
                password = verified!;
                migratedLegacyPasswords = true;
              }
            } catch (_) {
              // Keep the legacy credential in memory and preserve it on disk
              // until secure storage is available; never silently discard it.
            }
          }
        } else {
          password = legacyPassword;
        }

        data['password'] = password.isNotEmpty ? password : legacyPassword;
        profiles.add(RouterProfile.fromJson(data));
      }

      if (migratedLegacyPasswords) {
        // saveAll removes plaintext passwords from SharedPreferences only after
        // the secure write has been verified.
        await saveAll(profiles);
      }
      return profiles;
    } catch (_) {
      return [];
    }
  }

  static Future<void> saveAll(List<RouterProfile> list) async {
    try {
      final sp = await SharedPreferences.getInstance();
      final metadata = <Map<String, dynamic>>[];

      for (final profile in list) {
        final data = profile.toJson();
        if (profile.id.isEmpty) {
          // Profiles without a stable ID cannot be securely keyed; preserve
          // their value rather than deleting a credential.
          if (profile.password.isEmpty) {
            data.remove('password');
          }
        } else if (profile.password.isEmpty) {
          try {
            await _secure.delete(key: _passwordKey(profile.id));
          } catch (_) {}
          data.remove('password');
        } else {
          var secured = false;
          try {
            await _secure.write(key: _passwordKey(profile.id), value: profile.password);
            secured = (await _secure.read(key: _passwordKey(profile.id))) == profile.password;
          } catch (_) {}
          if (secured) {
            data.remove('password');
          } else {
            // Fail safely: keep the existing app usable if Keystore reports an
            // error, and retry secure migration on the next load.
            data['password'] = profile.password;
          }
        }
        metadata.add(data);
      }

      await sp.setString(_kRouters, jsonEncode(metadata));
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

    // Verify the metadata removal before deleting the corresponding secret.
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(_kRouters) ?? '';
      final decoded = raw.isEmpty ? <dynamic>[] : jsonDecode(raw) as List<dynamic>;
      final stillExists = decoded.whereType<Map>().any((m) => (m['id'] ?? '').toString() == id);
      if (!stillExists) await _secure.delete(key: _passwordKey(id));
    } catch (_) {}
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
