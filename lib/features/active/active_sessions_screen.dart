import 'dart:async';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/mikrotik/mikrotik_client.dart';
import '../../core/storage/nova_db.dart';
import '../../core/theme/nova_theme.dart';
import '../../core/theme/nova_theme_pro.dart';
import '../../core/utils/router_parsers.dart';

/// ============================================================================
/// NOVA ACTIVE SESSIONS WAR ROOM PRO — TWO LAYERS DEEPER
/// File: lib/features/active/active_sessions_screen.dart
///
/// The raw, real-time operational truth of every active PPPoE & Hotspot session:
///  • Live 1.5s Streaming Telemetry Engine (Pause / Resume toggle)
///  • Smooth Cubic Bézier Dual-Wave Aggregate Oscilloscope (↓/↑ Mbps + Peak)
///  • True Per-Session Live Speed (↓/↑ Mbps) + Per-Card Live Mini Sparkline
///  • 5-Table Live Forensics & Anomaly Detection:
///      - Speed Leaks (Active PPPoE without active Simple Queue)
///      - Expired Accounts Still Online (cross-checked with Router comment + NovaDb)
///      - Duplicate Simultaneous Logins (same username 2+ active sessions)
///      - Active Temporary Throttles (`NOVA_CAP:`) with instant 1-tap release
///      - Hardware Vendor Identification (TP-Link / Ubiquiti / Tenda / Apple / etc.)
///  • Deep Session X-Ray Inspector Sheet:
///      - Dedicated 1s live subscriber traffic wave & real-time speed telemetry
///      - Live MikroTik /ping directly to subscriber CPE/router
///      - Live /ip/firewall/connection forensics (TCP/UDP count & top ports)
///      - 1-Tap Live Speed Brake (`1M`, `2M`, `4M`, `8M`, or Release Cap)
///      - Instant Browser Launch (`http://<ip>`), WhatsApp ping, Kick, or Kill+Disable
///  • Multi-Select Bulk War Mode (Bulk Kick, Bulk 2M Cap, Bulk Uncap)
///  • 100% Reactive to all 4 NovaThemePro palettes (NovaBackdrop + NovaProCard)
/// ============================================================================

const String _kCapTag = 'NOVA_CAP:';

enum _SessType { pppoe, hotspot }

enum _SortMode { liveSpeed, totalBytes, newest, oldest, name }

class _ActiveSession {
  final String key; // unique key: ppp_<id> or hs_<id>
  final String activeId;
  final _SessType type;
  final String username;
  final String fullName;
  final String address;
  final String mac;
  final String vendor;
  final String uptimeRaw;
  final int uptimeSec;
  final String profile;
  final String tower;
  final String expiry;
  final String phone;
  final String secretId;

  // Live traffic & totals
  final double dlMbps;
  final double ulMbps;
  final double totalBytes;
  final List<double> spark;

  // Forensics flags (The Raw Truth)
  final bool expiredOnline;
  final bool speedLeak;
  final bool duplicateLogin;
  final String capQueueId;
  final String capLimit;

  const _ActiveSession({
    required this.key,
    required this.activeId,
    required this.type,
    required this.username,
    required this.fullName,
    required this.address,
    required this.mac,
    required this.vendor,
    required this.uptimeRaw,
    required this.uptimeSec,
    required this.profile,
    required this.tower,
    required this.expiry,
    required this.phone,
    required this.secretId,
    required this.dlMbps,
    required this.ulMbps,
    required this.totalBytes,
    required this.spark,
    required this.expiredOnline,
    required this.speedLeak,
    required this.duplicateLogin,
    required this.capQueueId,
    required this.capLimit,
  });

  String get displayName => fullName.isNotEmpty ? fullName : username;
  bool get isCapped => capQueueId.isNotEmpty;
  bool get isHog => dlMbps >= 3.0;
  bool get hasAnomaly => expiredOnline || speedLeak || duplicateLogin;
}

int _durToSec(String raw) {
  final s = raw.trim();
  if (s.isEmpty || s == '0s') return 0;
  final w = int.tryParse(RegExp(r'(\d+)w').firstMatch(s)?.group(1) ?? '') ?? 0;
  final d = int.tryParse(RegExp(r'(\d+)d').firstMatch(s)?.group(1) ?? '') ?? 0;
  final h = int.tryParse(RegExp(r'(\d+)h').firstMatch(s)?.group(1) ?? '') ?? 0;
  final m = int.tryParse(RegExp(r'(\d+)m(?!s)').firstMatch(s)?.group(1) ?? '') ?? 0;
  final sec = int.tryParse(RegExp(r'(\d+)s').firstMatch(s)?.group(1) ?? '') ?? 0;
  return w * 604800 + d * 86400 + h * 3600 + m * 60 + sec;
}

String _fmtSecAr(int sec) {
  if (sec < 60) return '${sec}ث';
  final d = sec ~/ 86400;
  final h = (sec % 86400) ~/ 3600;
  final m = (sec % 3600) ~/ 60;
  if (d > 0) return '$dي ${h}س';
  if (h > 0) return '$hس ${m}د';
  return '$mد';
}

void _hTap() {
  try {
    HapticFeedback.selectionClick();
  } catch (_) {}
}

void _hMed() {
  try {
    HapticFeedback.lightImpact();
  } catch (_) {}
}

void _hHeavy() {
  try {
    HapticFeedback.mediumImpact();
  } catch (_) {}
}

class ActiveSessionsScreen extends StatefulWidget {
  const ActiveSessionsScreen({super.key});

  @override
  State<ActiveSessionsScreen> createState() => _ActiveSessionsScreenState();
}

class _ActiveSessionsScreenState extends State<ActiveSessionsScreen> {
  bool _loading = true;
  bool _liveEnabled = true;
  bool _tickBusy = false;
  bool _actionBusy = false;
  String _error = '';

  Timer? _liveTimer;

  // Cached metadata (refreshed on full load)
  Map<String, Map<String, String>> _secretByUser = {};
  Map<String, Map<String, dynamic>> _metaByUser = {};
  bool _hasQueues = false;
  Set<String> _queueNames = {};
  Set<String> _queueTargets = {};
  Map<String, (String id, String limit)> _capByUser = {};

  // Live byte delta & sparkline memory
  Map<String, (double rx, double tx)> _prevPppIfBytes = {};
  Map<String, (double bi, double bo)> _prevHsBytes = {};
  DateTime? _prevSnapAt;
  final Map<String, List<double>> _userSparks = {};

  // Aggregate live wave history (48 points)
  final List<double> _aggDlWave = List<double>.filled(48, 0.0, growable: true);
  final List<double> _aggUlWave = List<double>.filled(48, 0.0, growable: true);
  double _totalDlMbps = 0;
  double _totalUlMbps = 0;
  double _peakDlMbps = 0;

  List<_ActiveSession> _sessions = [];

  // UI filters, sort & bulk select
  final _searchCtrl = TextEditingController();
  String _filter = 'all'; // all | pppoe | hotspot | hogs | anomalies | capped
  _SortMode _sort = _SortMode.liveSpeed;
  bool _selectMode = false;
  final Set<String> _selectedKeys = {};

  @override
  void initState() {
    super.initState();
    _fullRefresh();
  }

  @override
  void dispose() {
    _stopTimer();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _startTimer() {
    _stopTimer();
    if (!_liveEnabled || !mounted) return;
    _liveTimer = Timer(const Duration(milliseconds: 1500), _liveTick);
  }

  void _stopTimer() {
    _liveTimer?.cancel();
    _liveTimer = null;
  }

  Future<void> _fullRefresh() async {
    _stopTimer();
    setState(() {
      _loading = true;
      _error = '';
    });
    final api = MikroTikClient.instance;
    try {
      final secRes = await api.command('/ppp/secret/print', {'.proplist': '.id,name,profile,comment'});
      if (!secRes.ok) {
        if (mounted) {
          setState(() {
            _error = secRes.error;
            _loading = false;
          });
        }
        return;
      }
      final qRes = await api.command('/queue/simple/print', {'.proplist': '.id,name,target,max-limit,comment,disabled'});
      final meta = await NovaDb.instance.getAllMeta();

      _secretByUser = {for (final r in secRes.rows) (r['name'] ?? '').trim(): r};
      _metaByUser = meta;
      _indexQueues(qRes.ok ? qRes.rows : const []);

      await _pollSessions(initial: true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _loading = false;
        });
      }
    } finally {
      _startTimer();
    }
  }

  void _indexQueues(List<Map<String, String>> rows) {
    final qNames = <String>{};
    final qTargets = <String>{};
    final caps = <String, (String, String)>{};
    for (final q in rows) {
      if (isRouterTrue(q['disabled'])) continue;
      final n = (q['name'] ?? '').trim();
      final t = (q['target'] ?? '').trim();
      final cmt = (q['comment'] ?? '').trim();
      if (n.isNotEmpty) qNames.add(n);
      if (t.isNotEmpty) qTargets.add(t);
      if (cmt.startsWith(_kCapTag)) {
        final u = cmt.substring(_kCapTag.length).trim();
        if (u.isNotEmpty) {
          caps[u] = (q['.id'] ?? '', (q['max-limit'] ?? '').trim());
        }
      }
    }
    _hasQueues = rows.isNotEmpty;
    _queueNames = qNames;
    _queueTargets = qTargets;
    _capByUser = caps;
  }

  Future<void> _liveTick() async {
    if (!mounted || !_liveEnabled || _tickBusy || _loading) return;
    _tickBusy = true;
    try {
      await _pollSessions(initial: false);
    } catch (_) {
      // resilient live loop
    } finally {
      _tickBusy = false;
      if (mounted && _liveEnabled) {
        _liveTimer = Timer(const Duration(milliseconds: 1500), _liveTick);
      }
    }
  }

  Future<void> _pollSessions({required bool initial}) async {
    final api = MikroTikClient.instance;
    final pppRes = await api.command('/ppp/active/print', {'.proplist': '.id,name,address,caller-id,uptime'}, const Duration(seconds: 7));
    final hsRes = await api.command('/ip/hotspot/active/print', {'.proplist': '.id,user,address,mac-address,uptime,bytes-in,bytes-out'}, const Duration(seconds: 7));
    final ifRes = await api.command('/interface/print', {'.proplist': 'name,rx-byte,tx-byte'}, const Duration(seconds: 7));
    if (!mounted) return;

    final now = DateTime.now();
    final dt = _prevSnapAt != null
        ? (now.difference(_prevSnapAt!).inMilliseconds / 1000.0).clamp(0.4, 12.0)
        : 1.5;

    // 1. Parse <pppoe-USER> interface counters for real-time speed
    final nextPppIf = <String, (double rx, double tx)>{};
    final pppSpeedByUser = <String, (double dlMbps, double ulMbps, double totBytes)>{};
    if (ifRes.ok) {
      for (final row in ifRes.rows) {
        final name = (row['name'] ?? '').trim();
        if (!name.startsWith('<pppoe-') || !name.endsWith('>')) continue;
        final u = name.substring(7, name.length - 1);
        final rx = parseNum(row['rx-byte']);
        final tx = parseNum(row['tx-byte']);
        nextPppIf[u] = (rx, tx);
        double dl = 0;
        double ul = 0;
        final prev = _prevPppIfBytes[u];
        if (prev != null && !initial) {
          // On RouterOS PPPoE interface: tx-byte = download TO subscriber, rx-byte = upload FROM subscriber
          dl = (((tx >= prev.$2 ? tx - prev.$2 : 0.0) * 8.0) / dt) / 1e6;
          ul = (((rx >= prev.$1 ? rx - prev.$1 : 0.0) * 8.0) / dt) / 1e6;
        }
        pppSpeedByUser[u] = (dl, ul, rx + tx);
      }
    }

    // Detect duplicate usernames in PPPoE active
    final pppUserCounts = <String, int>{};
    if (pppRes.ok) {
      for (final r in pppRes.rows) {
        final u = (r['name'] ?? '').trim();
        if (u.isNotEmpty) pppUserCounts[u] = (pppUserCounts[u] ?? 0) + 1;
      }
    }

    final built = <_ActiveSession>[];
    double sumDl = 0;
    double sumUl = 0;

    // 2. Build PPPoE active sessions
    if (pppRes.ok) {
      for (final r in pppRes.rows) {
        final aid = (r['.id'] ?? '').trim();
        final u = (r['name'] ?? '').trim();
        if (u.isEmpty) continue;
        final ip = (r['address'] ?? '').trim();
        final mac = (r['caller-id'] ?? '').trim().toUpperCase();
        final upRaw = (r['uptime'] ?? '').trim();

        final sec = _secretByUser[u];
        final meta = _metaByUser[u];
        final info = parseRouterComment(sec?['comment'], storedMeta: meta);
        final expired = computeExpiryInfo(info.expiry).kind == ExpiryKind.expired;
        final phone = (meta?['phone'] ?? '').toString().trim();

        final spd = pppSpeedByUser[u] ?? (0.0, 0.0, 0.0);
        sumDl += spd.$1;
        sumUl += spd.$2;

        final hasQ = !_hasQueues ||
            _queueNames.contains('<pppoe-$u>') ||
            (ip.isNotEmpty && _queueTargets.any((t) => t == ip || t == '$ip/32' || t.startsWith('$ip/')));
        final cap = _capByUser[u];

        final key = 'ppp_${aid.isNotEmpty ? aid : u}';
        final spark = _userSparks.putIfAbsent(key, () => List<double>.filled(12, 0.0, growable: true));
        spark.add(spd.$1);
        if (spark.length > 12) spark.removeAt(0);

        built.add(_ActiveSession(
          key: key,
          activeId: aid,
          type: _SessType.pppoe,
          username: u,
          fullName: info.fullName,
          address: ip,
          mac: mac,
          vendor: vendorOfMac(mac),
          uptimeRaw: upRaw,
          uptimeSec: _durToSec(upRaw),
          profile: (sec?['profile'] ?? '').trim(),
          tower: info.tower,
          expiry: info.expiry,
          phone: phone,
          secretId: (sec?['.id'] ?? '').trim(),
          dlMbps: spd.$1,
          ulMbps: spd.$2,
          totalBytes: spd.$3,
          spark: List<double>.from(spark),
          expiredOnline: expired,
          speedLeak: !hasQ,
          duplicateLogin: (pppUserCounts[u] ?? 0) >= 2,
          capQueueId: cap?.$1 ?? '',
          capLimit: cap?.$2 ?? '',
        ));
      }
    }

    // 3. Build Hotspot active sessions
    final nextHsBytes = <String, (double bi, double bo)>{};
    if (hsRes.ok) {
      for (final r in hsRes.rows) {
        final aid = (r['.id'] ?? '').trim();
        final u = (r['user'] ?? '').trim();
        final ip = (r['address'] ?? '').trim();
        final mac = (r['mac-address'] ?? '').trim().toUpperCase();
        final upRaw = (r['uptime'] ?? '').trim();
        final bi = parseNum(r['bytes-in']);
        final bo = parseNum(r['bytes-out']);
        final key = 'hs_${aid.isNotEmpty ? aid : (u.isNotEmpty ? u : ip)}';
        nextHsBytes[key] = (bi, bo);

        double dl = 0;
        double ul = 0;
        final prev = _prevHsBytes[key];
        if (prev != null && !initial) {
          dl = (((bo >= prev.$2 ? bo - prev.$2 : 0.0) * 8.0) / dt) / 1e6;
          ul = (((bi >= prev.$1 ? bi - prev.$1 : 0.0) * 8.0) / dt) / 1e6;
        }
        sumDl += dl;
        sumUl += ul;

        final spark = _userSparks.putIfAbsent(key, () => List<double>.filled(12, 0.0, growable: true));
        spark.add(dl);
        if (spark.length > 12) spark.removeAt(0);

        final cap = _capByUser[u];
        built.add(_ActiveSession(
          key: key,
          activeId: aid,
          type: _SessType.hotspot,
          username: u.isNotEmpty ? u : ip,
          fullName: '',
          address: ip,
          mac: mac,
          vendor: vendorOfMac(mac),
          uptimeRaw: upRaw,
          uptimeSec: _durToSec(upRaw),
          profile: 'Hotspot',
          tower: '',
          expiry: '',
          phone: '',
          secretId: '',
          dlMbps: dl,
          ulMbps: ul,
          totalBytes: bi + bo,
          spark: List<double>.from(spark),
          expiredOnline: false,
          speedLeak: false,
          duplicateLogin: false,
          capQueueId: cap?.$1 ?? '',
          capLimit: cap?.$2 ?? '',
        ));
      }
    }

    _prevPppIfBytes = nextPppIf;
    _prevHsBytes = nextHsBytes;
    _prevSnapAt = now;

    // Prune dead keys from spark memory
    final liveKeys = built.map((e) => e.key).toSet();
    _userSparks.removeWhere((k, _) => !liveKeys.contains(k));

    if (!mounted) return;
    setState(() {
      _sessions = built;
      _totalDlMbps = sumDl;
      _totalUlMbps = sumUl;
      if (sumDl > _peakDlMbps) _peakDlMbps = sumDl;
      if (!initial) {
        _aggDlWave.add(sumDl);
        if (_aggDlWave.length > 48) _aggDlWave.removeAt(0);
        _aggUlWave.add(sumUl);
        if (_aggUlWave.length > 48) _aggUlWave.removeAt(0);
      }
      _selectedKeys.removeWhere((k) => !liveKeys.contains(k));
      if (_selectedKeys.isEmpty) _selectMode = false;
      _loading = false;
    });
  }

  List<_ActiveSession> _visibleSessions() {
    final q = _searchCtrl.text.trim().toLowerCase();
    final list = _sessions.where((s) {
      if (_filter == 'pppoe' && s.type != _SessType.pppoe) return false;
      if (_filter == 'hotspot' && s.type != _SessType.hotspot) return false;
      if (_filter == 'hogs' && s.dlMbps < 1.5) return false;
      if (_filter == 'anomalies' && !s.hasAnomaly) return false;
      if (_filter == 'capped' && !s.isCapped) return false;
      if (q.isNotEmpty) {
        final hay = '${s.username} ${s.fullName} ${s.address} ${s.mac} ${s.vendor} ${s.tower} ${s.profile}'.toLowerCase();
        if (!hay.contains(q)) return false;
      }
      return true;
    }).toList();

    list.sort((a, b) {
      switch (_sort) {
        case _SortMode.liveSpeed:
          final c = b.dlMbps.compareTo(a.dlMbps);
          return c != 0 ? c : b.totalBytes.compareTo(a.totalBytes);
        case _SortMode.totalBytes:
          return b.totalBytes.compareTo(a.totalBytes);
        case _SortMode.newest:
          return a.uptimeSec.compareTo(b.uptimeSec);
        case _SortMode.oldest:
          return b.uptimeSec.compareTo(a.uptimeSec);
        case _SortMode.name:
          return a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase());
      }
    });
    return list;
  }

  // ---------------------------------------------------------------------------
  // OPERATIONS: KICK, DISABLE+KICK, LIVE SPEED BRAKE (NOVA_CAP), BULK WAR OPS
  // ---------------------------------------------------------------------------

  Future<void> _kickSession(_ActiveSession s, {bool silent = false}) async {
    _hMed();
    final path = s.type == _SessType.pppoe ? '/ppp/active/remove' : '/ip/hotspot/active/remove';
    final r = await MikroTikClient.instance.command(path, {'.id': s.activeId});
    if (!mounted) return;
    if (!silent) {
      showNovaToast(context, r.ok ? 'تم فصل جلسة ${s.displayName} ✓' : r.error, error: !r.ok);
    }
    if (r.ok && !silent) _pollSessions(initial: false);
  }

  Future<void> _disableAndKill(_ActiveSession s) async {
    if (s.type != _SessType.pppoe || s.secretId.isEmpty) {
      await _kickSession(s);
      return;
    }
    _hHeavy();
    final api = MikroTikClient.instance;
    final r1 = await api.command('/ppp/secret/set', {'.id': s.secretId, 'disabled': 'yes'});
    await api.command('/ppp/active/remove', {'.id': s.activeId});
    if (!mounted) return;
    showNovaToast(context, r1.ok ? 'تم تعطيل الحساب وفصل ${s.displayName} نهائياً ✓' : r1.error, error: !r1.ok);
    if (r1.ok) _fullRefresh();
  }

  Future<void> _applyTempCap(_ActiveSession s, String? maxLimit, {bool silent = false}) async {
    if (s.address.isEmpty) {
      if (!silent && mounted) showNovaToast(context, 'تعذر تحديد عنوان IP للجلسة', error: true);
      return;
    }
    _hHeavy();
    final api = MikroTikClient.instance;
    try {
      final qs = await api.command('/queue/simple/print', {'.proplist': '.id,comment,dynamic'});
      String firstStatic = '';
      if (qs.ok) {
        for (final r in qs.rows) {
          if ((r['comment'] ?? '').trim() == '$_kCapTag${s.username}') {
            await api.command('/queue/simple/remove', {'.id': r['.id'] ?? ''});
          }
          if (firstStatic.isEmpty && !isRouterTrue(r['dynamic']) && (r['.id'] ?? '').isNotEmpty) {
            firstStatic = r['.id']!;
          }
        }
      }
      if (maxLimit != null && maxLimit.isNotEmpty) {
        final params = <String, String>{
          'name': 'NOVA_CAP_${s.username}',
          'target': '${s.address}/32',
          'max-limit': maxLimit,
          'comment': '$_kCapTag${s.username}',
          if (firstStatic.isNotEmpty) 'place-before': firstStatic,
        };
        var r = await api.command('/queue/simple/add', params);
        if (!r.ok && params.containsKey('place-before')) {
          params.remove('place-before');
          r = await api.command('/queue/simple/add', params);
        }
        if (!r.ok) throw Exception(r.error);
      }

      // Refresh queue index immediately
      final qAfter = await api.command('/queue/simple/print', {'.proplist': '.id,name,target,max-limit,comment,disabled'});
      if (qAfter.ok) _indexQueues(qAfter.rows);

      if (!mounted) return;
      if (!silent) {
        showNovaToast(
          context,
          maxLimit != null ? 'تم فرملة ${s.displayName} فوراً على $maxLimit ✓' : 'تم فك الفرملة عن ${s.displayName} ✓',
        );
        _pollSessions(initial: false);
      }
    } catch (e) {
      if (!silent && mounted) {
        showNovaToast(context, e.toString().replaceFirst('Exception: ', ''), error: true);
      }
    }
  }

  Future<void> _purgeAllExpiredOnline() async {
    final targets = _sessions.where((s) => s.expiredOnline && s.secretId.isNotEmpty).toList();
    if (targets.isEmpty) {
      showNovaToast(context, 'لا يوجد مشتركون منتهون متصلون حالياً ✓');
      return;
    }
    final pal = NovaThemeScope.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: pal.cardTop,
        title: Text('فصل وتعطيل المنتهين (${targets.length})', style: TextStyle(color: pal.err, fontWeight: FontWeight.w700)),
        content: Text('سيتم تعطيل وفصل ${targets.length} مشترك منتهي الصلاحية ما زالوا متصلين الآن. متأكد؟'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('إلغاء')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: pal.err, foregroundColor: Colors.white),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('تنفيذ الآن'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _actionBusy = true);
    int done = 0;
    try {
      for (final t in targets) {
        final r = await MikroTikClient.instance.command('/ppp/secret/set', {'.id': t.secretId, 'disabled': 'yes'});
        await MikroTikClient.instance.command('/ppp/active/remove', {'.id': t.activeId});
        if (r.ok) done++;
      }
    } finally {
      if (mounted) {
        setState(() => _actionBusy = false);
        showNovaToast(context, 'تم تعطيل وفصل $done حساب منتهٍ ✓');
        _fullRefresh();
      }
    }
  }

  Future<void> _bulkExecute(String op) async {
    final targets = _sessions.where((s) => _selectedKeys.contains(s.key)).toList();
    if (targets.isEmpty) return;
    _hHeavy();
    setState(() => _actionBusy = true);
    try {
      for (final s in targets) {
        if (op == 'kick') {
          await _kickSession(s, silent: true);
        } else if (op == 'cap2m') {
          await _applyTempCap(s, '2M/2M', silent: true);
        } else if (op == 'uncap') {
          await _applyTempCap(s, null, silent: true);
        }
      }
    } finally {
      if (mounted) {
        setState(() {
          _actionBusy = false;
          _selectedKeys.clear();
          _selectMode = false;
        });
        final msg = op == 'kick'
            ? 'تم فصل ${targets.length} جلسة محددة ✓'
            : (op == 'cap2m' ? 'تم فرملة ${targets.length} جلسة على 2M/2M ✓' : 'تم فك الفرملة عن ${targets.length} جلسة ✓');
        showNovaToast(context, msg);
        _fullRefresh();
      }
    }
  }

  Future<void> _openXRaySheet(_ActiveSession s) async {
    _hTap();
    _stopTimer();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _SessionXRaySheet(
        session: s,
        onApplyCap: (limit) => _applyTempCap(s, limit),
        onKick: () => _kickSession(s),
        onDisableAndKill: () => _disableAndKill(s),
      ),
    );
    if (!mounted) return;
    _fullRefresh();
  }

  // ---------------------------------------------------------------------------
  // BUILD
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final visible = _visibleSessions();

    final pppCnt = _sessions.where((s) => s.type == _SessType.pppoe).length;
    final hsCnt = _sessions.where((s) => s.type == _SessType.hotspot).length;
    final hogCnt = _sessions.where((s) => s.isHog).length;
    final anomCnt = _sessions.where((s) => s.hasAnomaly).length;
    final expCnt = _sessions.where((s) => s.expiredOnline).length;
    final capCnt = _sessions.where((s) => s.isCapped).length;

    return Scaffold(
      backgroundColor: pal.bg,
      body: NovaBackdrop(
        child: SafeArea(
          child: Column(
            children: [
              // ===============================================================
              // 1. FROSTED GLASS HEADER
              // ===============================================================
              ClipRect(
                child: BackdropFilter(
                  filter: ui.ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                    decoration: BoxDecoration(
                      color: pal.bg.withAlpha(0xB8),
                      border: Border(bottom: BorderSide(color: pal.g2.withAlpha(0x2E), width: 1)),
                    ),
                    child: Row(
                      children: [
                        _TopBtn(icon: Icons.arrow_back_ios_new_rounded, onTap: () => Navigator.of(context).pop()),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      'رادار الأكتف الحي',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(color: pal.text, fontSize: 17, fontWeight: FontWeight.w700),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: _liveEnabled ? pal.okBg : pal.pill,
                                      borderRadius: BorderRadius.circular(99),
                                      border: Border.all(color: _liveEnabled ? pal.ok.withAlpha(0x88) : pal.muted.withAlpha(0x44)),
                                    ),
                                    child: Text(
                                      _liveEnabled ? 'LIVE 1.5s' : 'متوقف',
                                      style: TextStyle(color: _liveEnabled ? pal.ok : pal.muted, fontSize: 9, fontWeight: FontWeight.w800),
                                    ),
                                  ),
                                ],
                              ),
                              Text(
                                '${_sessions.length} متصل ($pppCnt برودباند • $hsCnt هوتسبوت)',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: pal.muted, fontSize: 11),
                              ),
                            ],
                          ),
                        ),
                        _TopBtn(
                          icon: _liveEnabled ? Icons.pause_rounded : Icons.play_arrow_rounded,
                          ok: _liveEnabled,
                          onTap: () {
                            _hTap();
                            setState(() => _liveEnabled = !_liveEnabled);
                            if (_liveEnabled) {
                              _startTimer();
                            } else {
                              _stopTimer();
                            }
                          },
                        ),
                        const SizedBox(width: 6),
                        _TopBtn(
                          icon: _selectMode ? Icons.checklist_rtl_rounded : Icons.select_all_rounded,
                          gold: _selectMode,
                          onTap: () {
                            _hTap();
                            setState(() {
                              _selectMode = !_selectMode;
                              if (!_selectMode) _selectedKeys.clear();
                            });
                          },
                        ),
                        const SizedBox(width: 6),
                        _TopBtn(icon: Icons.refresh_rounded, onTap: _loading ? null : _fullRefresh),
                      ],
                    ),
                  ),
                ),
              ),

              // ===============================================================
              // 2. MAIN SCROLLABLE WAR ROOM
              // ===============================================================
              Expanded(
                child: RefreshIndicator(
                  color: pal.g1,
                  backgroundColor: pal.cardTop,
                  onRefresh: _fullRefresh,
                  child: CustomScrollView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    slivers: [
                      if (_error.isNotEmpty)
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(14, 10, 14, 0),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                              decoration: BoxDecoration(color: pal.errBg, borderRadius: BorderRadius.circular(14)),
                              child: Row(
                                children: [
                                  Icon(Icons.warning_amber_rounded, color: pal.err, size: 18),
                                  const SizedBox(width: 8),
                                  Expanded(child: Text(_error, style: TextStyle(color: pal.err, fontSize: 12))),
                                  TextButton(onPressed: _fullRefresh, child: Text('إعادة', style: TextStyle(color: pal.g1, fontWeight: FontWeight.w700))),
                                ],
                              ),
                            ),
                          ),
                        ),

                      // A. LIVE OSCILLOSCOPE HERO DECK
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
                          child: NovaProCard(
                            radius: 26,
                            goldTint: true,
                            padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text('إجمالي السحب الحي للجلسات', style: TextStyle(color: pal.muted, fontSize: 11, fontWeight: FontWeight.w600)),
                                          const SizedBox(height: 2),
                                          Row(
                                            crossAxisAlignment: CrossAxisAlignment.baseline,
                                            textBaseline: TextBaseline.alphabetic,
                                            children: [
                                              _Ltr(_totalDlMbps.toStringAsFixed(1), style: TextStyle(color: pal.g1, fontSize: 30, fontWeight: FontWeight.w300, height: 1.05)),
                                              const SizedBox(width: 5),
                                              Text('Mbps ↓', style: TextStyle(color: pal.g2, fontSize: 12, fontWeight: FontWeight.w700)),
                                            ],
                                          ),
                                        ],
                                      ),
                                    ),
                                    Column(
                                      crossAxisAlignment: CrossAxisAlignment.end,
                                      children: [
                                        _Ltr('↑ ${_totalUlMbps.toStringAsFixed(1)} Mbps', style: TextStyle(color: pal.sky, fontSize: 13, fontWeight: FontWeight.w700)),
                                        const SizedBox(height: 3),
                                        _Ltr('الذروة: ${_peakDlMbps.toStringAsFixed(1)}M', style: TextStyle(color: pal.muted, fontSize: 10.5)),
                                      ],
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                SizedBox(
                                  height: 68,
                                  child: RepaintBoundary(
                                    child: CustomPaint(
                                      painter: _OscilloscopePainter(_aggDlWave, _aggUlWave, pal),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),

                      // B. 4-KPI FORENSIC RADAR STRIP
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
                          child: Row(
                            children: [
                              _kpi('PPPoE', '$pppCnt', 'برودباند', pal.ok, _filter == 'pppoe', () => setState(() => _filter = _filter == 'pppoe' ? 'all' : 'pppoe'), pal),
                              const SizedBox(width: 7),
                              _kpi('هوتسبوت', '$hsCnt', 'كروت', pal.sky, _filter == 'hotspot', () => setState(() => _filter = _filter == 'hotspot' ? 'all' : 'hotspot'), pal),
                              const SizedBox(width: 7),
                              _kpi('سحب عالي', '$hogCnt', '>3M الآن', pal.warn, _filter == 'hogs', () => setState(() => _filter = _filter == 'hogs' ? 'all' : 'hogs'), pal),
                              const SizedBox(width: 7),
                              _kpi('مخالفات', '$anomCnt', expCnt > 0 ? '$expCnt منتهي' : 'سليم', anomCnt > 0 ? pal.err : pal.muted, _filter == 'anomalies', () => setState(() => _filter = _filter == 'anomalies' ? 'all' : 'anomalies'), pal),
                            ],
                          ),
                        ),
                      ),

                      // Instant Urgent Banner if Expired-Online accounts detected!
                      if (expCnt > 0)
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                              decoration: BoxDecoration(
                                color: pal.errBg,
                                borderRadius: BorderRadius.circular(15),
                                border: Border.all(color: pal.err.withAlpha(0x66)),
                              ),
                              child: Row(
                                children: [
                                  Icon(Icons.gpp_bad_outlined, color: pal.err, size: 19),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      'تنبيه الحقيقة: يوجد $expCnt حساب منتهي الصلاحية وما زال يسحب نت الآن!',
                                      style: TextStyle(color: pal.err, fontSize: 11.5, fontWeight: FontWeight.w700),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  InkWell(
                                    onTap: _actionBusy ? null : _purgeAllExpiredOnline,
                                    borderRadius: BorderRadius.circular(99),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                      decoration: BoxDecoration(color: pal.err, borderRadius: BorderRadius.circular(99)),
                                      child: const Text('فصل وتعطيل', style: TextStyle(color: Colors.white, fontSize: 10.5, fontWeight: FontWeight.w800)),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),

                      // C. SEARCH + FILTER PILLS + SORT BAR
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
                          child: Column(
                            children: [
                              TextField(
                                controller: _searchCtrl,
                                onChanged: (_) => setState(() {}),
                                style: TextStyle(color: pal.text, fontSize: 13.5),
                                decoration: InputDecoration(
                                  hintText: 'بحث بالاسم، اليوزر، IP، MAC، البرج، أو نوع الراوتر…',
                                  prefixIcon: Icon(Icons.search_rounded, color: pal.g2),
                                  suffixIcon: _searchCtrl.text.isNotEmpty
                                      ? IconButton(
                                          icon: Icon(Icons.close_rounded, color: pal.muted, size: 18),
                                          onPressed: () {
                                            _searchCtrl.clear();
                                            setState(() {});
                                          },
                                        )
                                      : null,
                                ),
                              ),
                              const SizedBox(height: 8),
                              SizedBox(
                                height: 30,
                                child: ListView(
                                  scrollDirection: Axis.horizontal,
                                  children: [
                                    _pill('الكل (${_sessions.length})', _filter == 'all', () => setState(() => _filter = 'all'), pal),
                                    _pill('الأعلى سحباً', _filter == 'hogs', () => setState(() => _filter = 'hogs'), pal),
                                    _pill('مخالفات ($anomCnt)', _filter == 'anomalies', () => setState(() => _filter = 'anomalies'), pal),
                                    _pill('مفرملين ($capCnt)', _filter == 'capped', () => setState(() => _filter = 'capped'), pal),
                                    _pill('PPPoE ($pppCnt)', _filter == 'pppoe', () => setState(() => _filter = 'pppoe'), pal),
                                    _pill('هوتسبوت ($hsCnt)', _filter == 'hotspot', () => setState(() => _filter = 'hotspot'), pal),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 6),
                              SizedBox(
                                height: 28,
                                child: ListView(
                                  scrollDirection: Axis.horizontal,
                                  children: [
                                    _pill('ترتيب: الأعلى سرعة', _sort == _SortMode.liveSpeed, () => setState(() => _sort = _SortMode.liveSpeed), pal, subtle: true),
                                    _pill('الأكثر سحباً (GB)', _sort == _SortMode.totalBytes, () => setState(() => _sort = _SortMode.totalBytes), pal, subtle: true),
                                    _pill('الأحدث اتصالاً', _sort == _SortMode.newest, () => setState(() => _sort = _SortMode.newest), pal, subtle: true),
                                    _pill('الأقدم استقراراً', _sort == _SortMode.oldest, () => setState(() => _sort = _SortMode.oldest), pal, subtle: true),
                                    _pill('أبجدياً', _sort == _SortMode.name, () => setState(() => _sort = _SortMode.name), pal, subtle: true),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),

                      // D. BULK WAR ACTION BAR
                      if (_selectMode)
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
                            child: NovaProCard(
                              radius: 16,
                              goldTint: true,
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                              child: Row(
                                children: [
                                  Text('${_selectedKeys.length} محدد', style: TextStyle(color: pal.g1, fontSize: 12, fontWeight: FontWeight.w700)),
                                  const SizedBox(width: 8),
                                  _miniBarBtn('تحديد الكل', Icons.done_all_rounded, pal.g1, () {
                                    setState(() {
                                      if (_selectedKeys.length == visible.length) {
                                        _selectedKeys.clear();
                                      } else {
                                        _selectedKeys
                                          ..clear()
                                          ..addAll(visible.map((e) => e.key));
                                      }
                                    });
                                  }),
                                  const Spacer(),
                                  _miniBarBtn('فرملة 2M', Icons.speed_rounded, pal.warn, _actionBusy ? null : () => _bulkExecute('cap2m')),
                                  const SizedBox(width: 5),
                                  _miniBarBtn('فك', Icons.lock_open_rounded, pal.ok, _actionBusy ? null : () => _bulkExecute('uncap')),
                                  const SizedBox(width: 5),
                                  _miniBarBtn('فصل', Icons.link_off_rounded, pal.err, _actionBusy ? null : () => _bulkExecute('kick')),
                                ],
                              ),
                            ),
                          ),
                        ),

                      // E. VIRTUALIZED LIVE SESSIONS LIST
                      if (_loading)
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 46),
                            child: Center(child: CircularProgressIndicator(color: pal.g1)),
                          ),
                        )
                      else if (visible.isEmpty)
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 48, horizontal: 20),
                            child: Center(
                              child: Text('لا توجد جلسات نشطة مطابقة للفلتر الحالي', style: TextStyle(color: pal.muted, fontSize: 13.5)),
                            ),
                          ),
                        )
                      else
                        SliverPadding(
                          padding: const EdgeInsets.fromLTRB(14, 2, 14, 36),
                          sliver: SliverList.builder(
                            itemCount: visible.length,
                            itemBuilder: (context, idx) {
                              final s = visible[idx];
                              final checked = _selectedKeys.contains(s.key);
                              return _ActiveSessionCard(
                                session: s,
                                selectMode: _selectMode,
                                checked: checked,
                                onTap: () {
                                  if (_selectMode) {
                                    _hTap();
                                    setState(() {
                                      if (checked) {
                                        _selectedKeys.remove(s.key);
                                      } else {
                                        _selectedKeys.add(s.key);
                                      }
                                    });
                                  } else {
                                    _openXRaySheet(s);
                                  }
                                },
                                onLongPress: () {
                                  _hMed();
                                  setState(() {
                                    _selectMode = true;
                                    _selectedKeys.add(s.key);
                                  });
                                },
                                onQuickCap: () => _applyTempCap(s, s.isCapped ? null : '2M/2M'),
                                onQuickKick: () => _kickSession(s),
                              );
                            },
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _kpi(String label, String val, String sub, Color col, bool active, VoidCallback onTap, NovaPalette pal) {
    return Expanded(
      child: NovaProCard(
        radius: 18,
        goldTint: active,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 9),
        onTap: onTap,
        child: Column(
          children: [
            _Ltr(val, style: TextStyle(color: col, fontSize: 18, fontWeight: FontWeight.w700, height: 1.05)),
            const SizedBox(height: 2),
            Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 9.8, fontWeight: FontWeight.w600)),
            const SizedBox(height: 1),
            Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.muted, fontSize: 9.2)),
          ],
        ),
      ),
    );
  }

  Widget _pill(String label, bool on, VoidCallback onTap, NovaPalette pal, {bool subtle = false}) {
    return Padding(
      padding: const EdgeInsets.only(left: 6),
      child: InkWell(
        onTap: () {
          _hTap();
          onTap();
        },
        borderRadius: BorderRadius.circular(99),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11),
          decoration: BoxDecoration(
            gradient: on ? pal.gold : null,
            color: on ? null : (subtle ? pal.input : pal.pill),
            borderRadius: BorderRadius.circular(99),
            border: on ? null : Border.all(color: pal.g1.withAlpha(subtle ? 0x1A : 0x28)),
          ),
          child: Center(child: Text(label, style: TextStyle(color: on ? pal.gDark : pal.muted, fontSize: subtle ? 10.5 : 11, fontWeight: FontWeight.w600))),
        ),
      ),
    );
  }

  Widget _miniBarBtn(String label, IconData icon, Color col, VoidCallback? onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
        decoration: BoxDecoration(color: col.withAlpha(0x22), borderRadius: BorderRadius.circular(10)),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: col, size: 13.5),
            const SizedBox(width: 3),
            Text(label, style: TextStyle(color: col, fontSize: 10.5, fontWeight: FontWeight.w700)),
          ],
        ),
      ),
    );
  }
}

/* ============================================================================
 * ACTIVE SESSION LIVE CARD WITH MINI SPARKLINE & FORENSIC BADGES
 * ==========================================================================*/

class _ActiveSessionCard extends StatelessWidget {
  final _ActiveSession session;
  final bool selectMode;
  final bool checked;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final VoidCallback onQuickCap;
  final VoidCallback onQuickKick;

  const _ActiveSessionCard({
    required this.session,
    required this.selectMode,
    required this.checked,
    required this.onTap,
    required this.onLongPress,
    required this.onQuickCap,
    required this.onQuickKick,
  });

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final s = session;

    final Color stripeCol = s.expiredOnline || s.speedLeak
        ? pal.err
        : (s.isCapped || s.duplicateLogin ? pal.warn : (s.isHog ? pal.g1 : (s.type == _SessType.pppoe ? pal.ok : pal.sky)));

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: GestureDetector(
        onLongPress: onLongPress,
        child: NovaProCard(
          radius: 22,
          goldTint: checked || s.isHog,
          accentStripe: stripeCol,
          padding: const EdgeInsets.fromLTRB(12, 11, 12, 10),
          onTap: onTap,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Row 1: Identity + Live Speed & Mini Sparkline
              Row(
                children: [
                  if (selectMode) ...[
                    Icon(checked ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded, color: checked ? pal.g1 : pal.muted, size: 22),
                    const SizedBox(width: 8),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                s.displayName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: pal.text, fontSize: 14.5, fontWeight: FontWeight.w700),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 1.5),
                              decoration: BoxDecoration(
                                color: (s.type == _SessType.pppoe ? pal.ok : pal.sky).withAlpha(0x22),
                                borderRadius: BorderRadius.circular(99),
                              ),
                              child: _Ltr(
                                s.type == _SessType.pppoe ? 'PPPoE' : 'HS',
                                style: TextStyle(color: s.type == _SessType.pppoe ? pal.ok : pal.sky, fontSize: 9, fontWeight: FontWeight.w800),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        _Ltr(
                          '${s.username}${s.address.isNotEmpty ? ' • ${s.address}' : ''}${s.vendor.isNotEmpty ? ' • ${s.vendor}' : ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: pal.muted, fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  // Mini Live Sparkline + Speed Readout
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      _Ltr(
                        '↓ ${s.dlMbps.toStringAsFixed(1)}M',
                        style: TextStyle(color: s.isHog ? pal.g1 : pal.ok, fontSize: 14, fontWeight: FontWeight.w800),
                      ),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox(
                            width: 44,
                            height: 15,
                            child: CustomPaint(painter: _MiniSparkPainter(s.spark, stripeCol)),
                          ),
                          const SizedBox(width: 5),
                          _Ltr('↑ ${s.ulMbps.toStringAsFixed(1)}M', style: TextStyle(color: pal.sky, fontSize: 10.5, fontWeight: FontWeight.w600)),
                        ],
                      ),
                    ],
                  ),
                ],
              ),

              const SizedBox(height: 7),

              // Row 2: Forensic Truth Badges + Metadata
              Wrap(
                spacing: 6,
                runSpacing: 5,
                children: [
                  if (s.expiredOnline) _badge('منتهي وشغّال!', pal.err),
                  if (s.speedLeak) _badge('تسريب سرعة (بدون Queue)', pal.err),
                  if (s.duplicateLogin) _badge('دخول مكرّر', pal.warn),
                  if (s.isCapped) _badge('مفرمل ${s.capLimit}', pal.warn),
                  _metaChip('مدة ${_fmtSecAr(s.uptimeSec)}', pal.text, pal),
                  if (s.totalBytes > 0) _metaChip('سحب ${fmtBytes(s.totalBytes)}', pal.g1, pal),
                  if (s.profile.isNotEmpty && s.type == _SessType.pppoe) _metaChip(s.profile, pal.sky, pal),
                  if (s.tower.isNotEmpty) _metaChip(s.tower, pal.muted, pal),
                ],
              ),

              const SizedBox(height: 8),

              // Row 3: Quick War Controls
              Row(
                children: [
                  Expanded(
                    child: _quickBtn(
                      'فحص X-Ray',
                      Icons.biotech_rounded,
                      pal.g1,
                      onTap,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: _quickBtn(
                      s.isCapped ? 'فك الفرملة' : 'فرملة 2M',
                      s.isCapped ? Icons.lock_open_rounded : Icons.speed_rounded,
                      s.isCapped ? pal.ok : pal.warn,
                      onQuickCap,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: _quickBtn(
                      'فصل الآن',
                      Icons.link_off_rounded,
                      pal.err,
                      onQuickKick,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _badge(String text, Color col) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
        decoration: BoxDecoration(color: col.withAlpha(0x2A), borderRadius: BorderRadius.circular(99), border: Border.all(color: col.withAlpha(0x66))),
        child: Text(text, style: TextStyle(color: col, fontSize: 10, fontWeight: FontWeight.w800)),
      );

  Widget _metaChip(String text, Color col, NovaPalette pal) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
        decoration: BoxDecoration(color: pal.pill, borderRadius: BorderRadius.circular(8)),
        child: Text(text, style: TextStyle(color: col, fontSize: 10, fontWeight: FontWeight.w600)),
      );

  Widget _quickBtn(String label, IconData icon, Color col, VoidCallback onTap) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(11),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 6.5, horizontal: 6),
          decoration: BoxDecoration(color: col.withAlpha(0x1E), borderRadius: BorderRadius.circular(11), border: Border.all(color: col.withAlpha(0x45))),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, color: col, size: 14),
              const SizedBox(width: 4),
              Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: col, fontSize: 11, fontWeight: FontWeight.w700))),
            ],
          ),
        ),
      );
}

/* ============================================================================
 * DEEP SESSION X-RAY INSPECTOR SHEET
 * Dedicated 1s live subscriber oscilloscope + Live Ping + Firewall Connection
 * Forensics (TCP/UDP & Top Ports) + Multi-Level Speed Brake!
 * ==========================================================================*/

class _SessionXRaySheet extends StatefulWidget {
  final _ActiveSession session;
  final Future<void> Function(String? limit) onApplyCap;
  final Future<void> Function() onKick;
  final Future<void> Function() onDisableAndKill;

  const _SessionXRaySheet({
    required this.session,
    required this.onApplyCap,
    required this.onKick,
    required this.onDisableAndKill,
  });

  @override
  State<_SessionXRaySheet> createState() => _SessionXRaySheetState();
}

class _SessionXRaySheetState extends State<_SessionXRaySheet> {
  Timer? _timer;
  bool _tickBusy = false;
  (double rx, double tx)? _prevBytes;
  DateTime? _prevAt;

  late double _dlMbps;
  late double _ulMbps;
  late double _peakDl;
  late List<double> _dlWave;
  late List<double> _ulWave;

  // Live Ping state
  bool _pinging = false;
  String _pingSummary = '';
  bool _pingOk = true;

  // Live Firewall Connection Forensics state
  bool _loadingConns = true;
  int _connTotal = 0;
  int _connTcp = 0;
  int _connUdp = 0;
  List<(String portLabel, int count)> _topPorts = [];

  bool _actionBusy = false;
  late String _activeCap;

  @override
  void initState() {
    super.initState();
    _dlMbps = widget.session.dlMbps;
    _ulMbps = widget.session.ulMbps;
    _peakDl = _dlMbps;
    _activeCap = widget.session.capLimit;
    _dlWave = List<double>.filled(30, 0.0, growable: true);
    _ulWave = List<double>.filled(30, 0.0, growable: true);
    for (final v in widget.session.spark) {
      _dlWave.add(v);
      if (_dlWave.length > 30) _dlWave.removeAt(0);
    }
    _loadConnForensics();
    _startLiveUserStream();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _startLiveUserStream() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(milliseconds: 1000), (_) => _tickUser());
  }

  Future<void> _tickUser() async {
    if (!mounted || _tickBusy) return;
    _tickBusy = true;
    try {
      final api = MikroTikClient.instance;
      final now = DateTime.now();
      double? rx;
      double? tx;

      if (widget.session.type == _SessType.pppoe) {
        final r = await api.command(
          '/interface/print',
          {'?name': '<pppoe-${widget.session.username}>', '.proplist': 'rx-byte,tx-byte'},
          const Duration(seconds: 4),
        );
        if (r.ok && r.rows.isNotEmpty) {
          rx = parseNum(r.rows.first['rx-byte']);
          tx = parseNum(r.rows.first['tx-byte']);
        }
      } else {
        final r = await api.command(
          '/ip/hotspot/active/print',
          {'?user': widget.session.username, '.proplist': 'bytes-in,bytes-out'},
          const Duration(seconds: 4),
        );
        if (r.ok && r.rows.isNotEmpty) {
          rx = parseNum(r.rows.first['bytes-in']);
          tx = parseNum(r.rows.first['bytes-out']);
        }
      }

      if (rx != null && tx != null && mounted) {
        if (_prevBytes != null && _prevAt != null) {
          final dt = (now.difference(_prevAt!).inMilliseconds / 1000.0).clamp(0.4, 8.0);
          final dl = (((tx >= _prevBytes!.$2 ? tx - _prevBytes!.$2 : 0.0) * 8.0) / dt) / 1e6;
          final ul = (((rx >= _prevBytes!.$1 ? rx - _prevBytes!.$1 : 0.0) * 8.0) / dt) / 1e6;
          setState(() {
            _dlMbps = dl;
            _ulMbps = ul;
            if (dl > _peakDl) _peakDl = dl;
            _dlWave.add(dl);
            if (_dlWave.length > 30) _dlWave.removeAt(0);
            _ulWave.add(ul);
            if (_ulWave.length > 30) _ulWave.removeAt(0);
          });
        }
        _prevBytes = (rx, tx);
        _prevAt = now;
      }
    } catch (_) {
      // ignore transient tick errors
    } finally {
      _tickBusy = false;
    }
  }

  Future<void> _loadConnForensics() async {
    final ip = widget.session.address;
    if (ip.isEmpty) {
      if (mounted) setState(() => _loadingConns = false);
      return;
    }
    setState(() => _loadingConns = true);
    try {
      final r = await MikroTikClient.instance.command(
        '/ip/firewall/connection/print',
        {'?src-address': ip, '.proplist': 'protocol,dst-address'},
        const Duration(seconds: 6),
      );
      List<Map<String, String>> rows = r.ok ? r.rows : [];
      // RouterOS stores src-address as "IP:port" in connection tracking; fallback to prefix filter if exact match empty
      if (rows.isEmpty) {
        final all = await MikroTikClient.instance.command(
          '/ip/firewall/connection/print',
          {'.proplist': 'protocol,src-address,dst-address'},
          const Duration(seconds: 7),
        );
        if (all.ok) {
          rows = all.rows.where((row) {
            final sa = (row['src-address'] ?? '').trim();
            return sa == ip || sa.startsWith('$ip:');
          }).toList();
        }
      }

      int tcp = 0;
      int udp = 0;
      final portCounts = <String, int>{};

      for (final row in rows) {
        final proto = (row['protocol'] ?? '').toLowerCase();
        if (proto == 'tcp') {
          tcp++;
        } else if (proto == 'udp') {
          udp++;
        }
        final dst = (row['dst-address'] ?? '').trim();
        final colon = dst.lastIndexOf(':');
        if (colon > 0 && colon + 1 < dst.length) {
          final p = dst.substring(colon + 1);
          final lbl = _portLabel(p, proto);
          portCounts[lbl] = (portCounts[lbl] ?? 0) + 1;
        }
      }

      final sorted = portCounts.entries.map((e) => (e.key, e.value)).toList()
        ..sort((a, b) => b.$2.compareTo(a.$2));

      if (!mounted) return;
      setState(() {
        _connTotal = rows.length;
        _connTcp = tcp;
        _connUdp = udp;
        _topPorts = sorted.take(5).toList();
        _loadingConns = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadingConns = false);
    }
  }

  String _portLabel(String port, String proto) {
    switch (port) {
      case '443':
        return proto == 'udp' ? '443 (QUIC/YouTube)' : '443 (HTTPS)';
      case '80':
        return '80 (HTTP)';
      case '53':
        return '53 (DNS)';
      case '3478':
      case '3479':
        return '$port (WhatsApp Call)';
      case '5222':
        return '5222 (WhatsApp)';
      case '123':
        return '123 (NTP)';
      default:
        final pn = int.tryParse(port) ?? 0;
        if (pn >= 10000 && pn <= 20000 && proto == 'udp') return '$port (ألعاب/بث)';
        return '$port ($proto)';
    }
  }

  Future<void> _runPing() async {
    final ip = widget.session.address;
    if (ip.isEmpty || _pinging) return;
    _hTap();
    setState(() {
      _pinging = true;
      _pingSummary = 'جارٍ فحص Ping إلى $ip…';
    });
    final api = MikroTikClient.instance;
    try {
      var r = await api.command('/ping', {'address': ip, 'count': '4', 'interval': '250ms'}, const Duration(seconds: 8));
      if (!r.ok) r = await api.command('/ping', {'address': ip, 'count': '4'}, const Duration(seconds: 8));
      int sent = 4;
      int recv = 0;
      final times = <double>[];
      if (r.ok) {
        for (final row in r.rows) {
          if (row['sent'] != null) sent = parseIntVal(row['sent']);
          if (row['received'] != null) recv = parseIntVal(row['received']);
          if ((row['status'] ?? '').trim().isEmpty && row['time'] != null) {
            final ms = parsePingMs(row['time']);
            if (ms != null) times.add(ms);
          }
        }
        if (recv == 0 && times.isNotEmpty) recv = times.length;
      }
      final avg = times.isEmpty ? 0.0 : times.reduce((a, b) => a + b) / times.length;
      if (!mounted) return;
      setState(() {
        _pinging = false;
        _pingOk = recv > 0;
        _pingSummary = recv > 0
            ? 'الراوتر يستجيب: $recv/$sent • متوسط ${avg.toStringAsFixed(1)} ms ✓'
            : 'لا رد ICMP (0/$sent) — غالباً راوتر TP-Link يغلق الـ Ping من WAN لكن الجلسة شغّالة';
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _pinging = false;
          _pingOk = false;
          _pingSummary = 'تعذر تنفيذ فحص Ping';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final s = widget.session;

    return Container(
      constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.90),
      padding: EdgeInsets.fromLTRB(18, 12, 18, 20 + MediaQuery.paddingOf(context).bottom),
      decoration: BoxDecoration(
        gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [pal.cardTop, pal.cardBot]),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        border: Border(top: BorderSide(color: pal.g1.withAlpha(0x4D), width: 1.2)),
        boxShadow: novaDepth(pal),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(child: Container(width: 42, height: 4, decoration: BoxDecoration(color: const Color(0x26FFFFFF), borderRadius: BorderRadius.circular(4)))),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(s.displayName, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.g1, fontSize: 18, fontWeight: FontWeight.w800)),
                    _Ltr('${s.username} • ${s.address} • ${s.vendor.isNotEmpty ? s.vendor : s.mac}', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.muted, fontSize: 11.5)),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(color: pal.okBg, borderRadius: BorderRadius.circular(99)),
                child: Text('X-RAY LIVE', style: TextStyle(color: pal.ok, fontSize: 10, fontWeight: FontWeight.w800)),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // 1. Dedicated 1-Second Live Subscriber Oscilloscope
                  NovaProCard(
                    radius: 20,
                    goldTint: true,
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            _Ltr('↓ ${_dlMbps.toStringAsFixed(2)} Mbps', style: TextStyle(color: pal.g1, fontSize: 18, fontWeight: FontWeight.w800)),
                            _Ltr('↑ ${_ulMbps.toStringAsFixed(2)} Mbps', style: TextStyle(color: pal.sky, fontSize: 14, fontWeight: FontWeight.w700)),
                          ],
                        ),
                        const SizedBox(height: 6),
                        SizedBox(
                          height: 66,
                          child: CustomPaint(painter: _OscilloscopePainter(_dlWave, _ulWave, pal)),
                        ),
                        const SizedBox(height: 4),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text('الذروة: ${_peakDl.toStringAsFixed(1)}M', style: TextStyle(color: pal.muted, fontSize: 10.5)),
                            Text('الاستهلاك: ${fmtBytes(s.totalBytes)} • المدة: ${_fmtSecAr(s.uptimeSec)}', style: TextStyle(color: pal.muted, fontSize: 10.5)),
                          ],
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 10),

                  // 2. Live Speed Brake Panel (No Disconnect!)
                  NovaProCard(
                    radius: 20,
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text('فرملة السرعة الحية (بدون قطع)', style: TextStyle(color: pal.g2, fontSize: 12.5, fontWeight: FontWeight.w700)),
                            if (_activeCap.isNotEmpty)
                              Text('مفعّلة: $_activeCap', style: TextStyle(color: pal.warn, fontSize: 11, fontWeight: FontWeight.w800)),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            for (final spd in const ['1M/1M', '2M/2M', '4M/4M', '8M/8M']) ...[
                              Expanded(
                                child: InkWell(
                                  onTap: _actionBusy
                                      ? null
                                      : () async {
                                          setState(() => _actionBusy = true);
                                          await widget.onApplyCap(spd);
                                          if (mounted) setState(() { _activeCap = spd; _actionBusy = false; });
                                        },
                                  borderRadius: BorderRadius.circular(11),
                                  child: Container(
                                    height: 36,
                                    decoration: BoxDecoration(
                                      gradient: _activeCap == spd ? pal.gold : null,
                                      color: _activeCap == spd ? null : pal.pill,
                                      borderRadius: BorderRadius.circular(11),
                                      border: _activeCap == spd ? null : Border.all(color: pal.g1.withAlpha(0x28)),
                                    ),
                                    child: Center(
                                      child: _Ltr(
                                        spd.split('/').first,
                                        style: TextStyle(color: _activeCap == spd ? pal.gDark : pal.g1, fontSize: 12, fontWeight: FontWeight.w800),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 5),
                            ],
                            Expanded(
                              child: InkWell(
                                onTap: _actionBusy
                                    ? null
                                    : () async {
                                        setState(() => _actionBusy = true);
                                        await widget.onApplyCap(null);
                                        if (mounted) setState(() { _activeCap = ''; _actionBusy = false; });
                                      },
                                borderRadius: BorderRadius.circular(11),
                                child: Container(
                                  height: 36,
                                  decoration: BoxDecoration(
                                    color: pal.okBg,
                                    borderRadius: BorderRadius.circular(11),
                                    border: Border.all(color: pal.ok.withAlpha(0x66)),
                                  ),
                                  child: Center(child: Text('فك', style: TextStyle(color: pal.ok, fontSize: 12, fontWeight: FontWeight.w800))),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 10),

                  // 3. Firewall Connection Forensics (The Deep Truth!)
                  NovaProCard(
                    radius: 20,
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text('تشريح الاتصالات الحية (Connections)', style: TextStyle(color: pal.g2, fontSize: 12.5, fontWeight: FontWeight.w700)),
                            InkWell(
                              onTap: _loadingConns ? null : _loadConnForensics,
                              child: Icon(Icons.refresh_rounded, color: pal.g1, size: 17),
                            ),
                          ],
                        ),
                        const SizedBox(height: 7),
                        if (_loadingConns)
                          Padding(padding: const EdgeInsets.symmetric(vertical: 10), child: Center(child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: pal.g1))))
                        else ...[
                          Row(
                            children: [
                              _connStat('الإجمالي', '$_connTotal', _connTotal > 180 ? pal.err : pal.g1, pal),
                              const SizedBox(width: 7),
                              _connStat('TCP', '$_connTcp', pal.ok, pal),
                              const SizedBox(width: 7),
                              _connStat('UDP', '$_connUdp', _connUdp > 90 ? pal.warn : pal.sky, pal),
                            ],
                          ),
                          if (_topPorts.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 6,
                              runSpacing: 5,
                              children: _topPorts
                                  .map((e) => Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
                                        decoration: BoxDecoration(color: pal.pill, borderRadius: BorderRadius.circular(9), border: Border.all(color: pal.g1.withAlpha(0x22))),
                                        child: _Ltr('${e.$1} ×${e.$2}', style: TextStyle(color: pal.sub, fontSize: 10.5, fontWeight: FontWeight.w600)),
                                      ))
                                  .toList(),
                            ),
                          ],
                        ],
                      ],
                    ),
                  ),

                  const SizedBox(height: 10),

                  // 4. Live Ping Feedback
                  if (_pingSummary.isNotEmpty) ...[
                    Container(
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.all(11),
                      decoration: BoxDecoration(
                        color: (_pingOk ? pal.ok : pal.warn).withAlpha(0x22),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Text(_pingSummary, style: TextStyle(color: _pingOk ? pal.ok : pal.warn, fontSize: 12, fontWeight: FontWeight.w600)),
                    ),
                  ],

                  // 5. Action Dock
                  Row(
                    children: [
                      Expanded(
                        child: _SheetBtn(
                          label: _pinging ? 'جارٍ…' : 'فحص Ping',
                          icon: Icons.network_ping_rounded,
                          primary: true,
                          onTap: _pinging ? null : _runPing,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _SheetBtn(
                          label: 'فتح الراوتر',
                          icon: Icons.open_in_browser_rounded,
                          onTap: s.address.isEmpty ? null : () => openExternalUrl('http://${s.address}'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      if (s.phone.isNotEmpty) ...[
                        Expanded(
                          child: _SheetBtn(
                            label: 'واتساب',
                            icon: Icons.chat_bubble_outline_rounded,
                            gradient: pal.waGrad,
                            textColor: Colors.white,
                            onTap: () {
                              var d = s.phone.replaceAll(RegExp(r'\D'), '');
                              if (d.startsWith('0')) d = '963${d.substring(1)}';
                              openExternalUrl('https://wa.me/$d');
                            },
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      Expanded(
                        child: _SheetBtn(
                          label: 'فصل الجلسة',
                          icon: Icons.link_off_rounded,
                          danger: true,
                          onTap: () async {
                            Navigator.of(context).pop();
                            await widget.onKick();
                          },
                        ),
                      ),
                    ],
                  ),
                  if (s.expiredOnline && s.secretId.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    _SheetBtn(
                      label: 'تعطيل الحساب المنتهي وفصله نهائياً',
                      icon: Icons.block_rounded,
                      danger: true,
                      onTap: () async {
                        Navigator.of(context).pop();
                        await widget.onDisableAndKill();
                      },
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _connStat(String k, String v, Color col, NovaPalette pal) => Expanded(
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 6),
          decoration: BoxDecoration(color: pal.pill, borderRadius: BorderRadius.circular(11), border: Border.all(color: col.withAlpha(0x35))),
          child: Column(
            children: [
              _Ltr(v, style: TextStyle(color: col, fontSize: 15, fontWeight: FontWeight.w800)),
              Text(k, style: TextStyle(color: pal.muted, fontSize: 10)),
            ],
          ),
        ),
      );
}

/* ============================================================================
 * SMOOTH CUBIC BÉZIER OSCILLOSCOPE & MINI SPARK PAINTERS
 * ==========================================================================*/

class _OscilloscopePainter extends CustomPainter {
  final List<double> dl;
  final List<double> ul;
  final NovaPalette pal;

  _OscilloscopePainter(this.dl, this.ul, this.pal);

  @override
  void paint(Canvas canvas, Size size) {
    if (dl.length < 2) return;
    double mx = 1.0;
    for (final v in dl) {
      if (v > mx) mx = v;
    }
    for (final v in ul) {
      if (v > mx) mx = v;
    }
    mx *= 1.18;

    // Subtle horizontal oscilloscope grid lines
    final gridPaint = Paint()
      ..color = const Color(0x12FFFFFF)
      ..strokeWidth = 0.8;
    for (int g = 1; g <= 2; g++) {
      final y = size.height * (g / 3);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }

    Path build(List<double> pts) {
      final p = Path();
      final dx = size.width / (pts.length - 1);
      for (int i = 0; i < pts.length; i++) {
        final x = i * dx;
        final y = size.height - 4 - (pts[i] / mx).clamp(0.0, 1.0) * (size.height - 10);
        if (i == 0) {
          p.moveTo(x, y);
        } else {
          final px = (i - 1) * dx;
          final py = size.height - 4 - (pts[i - 1] / mx).clamp(0.0, 1.0) * (size.height - 10);
          final cx = (px + x) * 0.5;
          p.cubicTo(cx, py, cx, y, x, y);
        }
      }
      return p;
    }

    final dlP = build(dl);
    final fill = Path.from(dlP)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(
      fill,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [pal.g1.withAlpha(0x55), pal.g1.withAlpha(0)],
        ).createShader(Rect.fromLTWH(0, 0, size.width, size.height)),
    );
    canvas.drawPath(
      dlP,
      Paint()
        ..color = pal.g1
        ..strokeWidth = 2.0
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round,
    );

    if (ul.length >= 2) {
      canvas.drawPath(
        build(ul),
        Paint()
          ..color = pal.sky
          ..strokeWidth = 1.5
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _OscilloscopePainter old) => true;
}

class _MiniSparkPainter extends CustomPainter {
  final List<double> data;
  final Color color;
  _MiniSparkPainter(this.data, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    if (data.length < 2) return;
    double mx = 0.5;
    for (final v in data) {
      if (v > mx) mx = v;
    }
    final p = Path();
    final dx = size.width / (data.length - 1);
    for (int i = 0; i < data.length; i++) {
      final x = i * dx;
      final y = size.height - 1.5 - (data[i] / mx).clamp(0.0, 1.0) * (size.height - 3);
      if (i == 0) {
        p.moveTo(x, y);
      } else {
        final px = (i - 1) * dx;
        final py = size.height - 1.5 - (data[i - 1] / mx).clamp(0.0, 1.0) * (size.height - 3);
        final cx = (px + x) * 0.5;
        p.cubicTo(cx, py, cx, y, x, y);
      }
    }
    canvas.drawPath(
      p,
      Paint()
        ..color = color
        ..strokeWidth = 1.5
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant _MiniSparkPainter old) => true;
}

/* ============================================================================
 * MICRO CONTROLS
 * ==========================================================================*/

class _Ltr extends StatelessWidget {
  final String text;
  final TextStyle? style;
  final int? maxLines;
  final TextOverflow? overflow;
  const _Ltr(this.text, {this.style, this.maxLines, this.overflow});

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Text(
        text,
        maxLines: maxLines,
        overflow: overflow,
        style: (style ?? const TextStyle()).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
      ),
    );
  }
}

class _TopBtn extends StatelessWidget {
  final IconData icon;
  final bool gold;
  final bool ok;
  final VoidCallback? onTap;
  const _TopBtn({required this.icon, this.gold = false, this.ok = false, this.onTap});

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    return InkWell(
      onTap: onTap == null
          ? null
          : () {
              _hTap();
              onTap!();
            },
      borderRadius: BorderRadius.circular(13),
      child: Container(
        width: 37,
        height: 37,
        decoration: BoxDecoration(
          gradient: gold ? pal.gold : (ok ? null : pal.cardBg),
          color: ok ? pal.okBg : null,
          borderRadius: BorderRadius.circular(13),
          border: gold ? null : Border.all(color: ok ? pal.ok.withAlpha(0x88) : pal.g1.withAlpha(0x32)),
        ),
        child: Icon(icon, size: 18.5, color: gold ? pal.gDark : (ok ? pal.ok : pal.g1)),
      ),
    );
  }
}

class _SheetBtn extends StatelessWidget {
  final String label;
  final IconData? icon;
  final bool primary;
  final bool danger;
  final Gradient? gradient;
  final Color? textColor;
  final VoidCallback? onTap;

  const _SheetBtn({
    required this.label,
    this.icon,
    this.primary = false,
    this.danger = false,
    this.gradient,
    this.textColor,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final grad = gradient ?? (primary ? pal.gold : null);
    final fg = textColor ?? (primary ? pal.gDark : (danger ? pal.err : pal.g1));
    return Opacity(
      opacity: onTap == null ? 0.45 : 1.0,
      child: InkWell(
        onTap: onTap == null
            ? null
            : () {
                _hTap();
                onTap!();
              },
        borderRadius: BorderRadius.circular(14),
        child: Container(
          height: 43,
          decoration: BoxDecoration(
            gradient: grad,
            color: grad == null ? pal.pill : null,
            borderRadius: BorderRadius.circular(14),
            border: grad != null ? null : Border.all(color: danger ? pal.err.withAlpha(0x66) : pal.g1.withAlpha(0x30)),
          ),
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (icon != null) ...[Icon(icon, color: fg, size: 17), const SizedBox(width: 6)],
                  Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: fg, fontSize: 12.5, fontWeight: FontWeight.w700))),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
