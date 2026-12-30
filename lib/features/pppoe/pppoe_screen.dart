import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show FontFeature, ImageFilter;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/mikrotik/mikrotik_client.dart';
import '../../core/storage/nova_db.dart';
import '../../core/theme/nova_theme.dart';
import '../../core/theme/nova_theme_pro.dart';
import '../../core/utils/router_parsers.dart';
import '../billing/billing_screen.dart';
import '../towers/towers_screen.dart';
import 'pppoe_models.dart';
import 'proof_card_sheet.dart';

/// ============================================================================
/// NOVA PLATINUM FLAGSHIP — SLIM PPPoE COCKPIT (lib/features/pppoe/pppoe_screen.dart)
/// High-contrast Deep-Navy & Brushed-Platinum edition matching HomeScreen:
///  • Adapts seamlessly to all 4 Nova luxury themes via NovaThemeScope
///  • Slim Specular-Rim Telemetry Hero (Mini Swiss Arc + Total DL + Peak Jump + 4 Tap Counters)
///  • Compact Search + Metallic Status Pills + Slim Towers Rail (more subscribers on screen)
///  • Real Multi-Select Bulk Mode (long-press or header button: Renew 30d / Kick / Disable)
///  • Tower Blackout Radar banner with 1-tap isolate & WhatsApp outage copy
///  • Crisp Platinum Subscriber Cards with 1s live Swiss Speed Ring (zero list rebuilds)
///  • Unified Luxury Platinum Bottom Sheets (Control, Payment, Turbo, Profile, Ping Lab, Add/Edit)
/// ============================================================================

const String _kTurboTag = 'NOVA_PPP_TURBO:';

void _hapticLight() {
  try {
    HapticFeedback.selectionClick();
  } catch (_) {}
}

void _hapticMedium() {
  try {
    HapticFeedback.lightImpact();
  } catch (_) {}
}

void _hapticHeavy() {
  try {
    HapticFeedback.mediumImpact();
  } catch (_) {}
}

class PppoeScreen extends StatefulWidget {
  final String initialTowerFilter;
  final bool enableLivePolling;

  const PppoeScreen({
    super.key,
    this.initialTowerFilter = '',
    this.enableLivePolling = true,
  });

  @override
  State<PppoeScreen> createState() => _PppoeScreenState();
}

class _PppoeScreenState extends State<PppoeScreen> {
  final _searchCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  bool _selectMode = false;
  final Set<String> _selectedUsers = {};
  final ValueNotifier<Map<String, LiveSpeed>> _speedsVN = ValueNotifier({});
  final ValueNotifier<double> _totalDlVN = ValueNotifier(0);

  List<PppoeSubscriber> _items = [];
  List<String> _profiles = [];
  Map<String, String> _profileRateLimits = {};
  List<String> _towers = [];
  OutageAlert? _outage;

  String _search = '';
  String _filter = 'all'; // all | online | offline | fresh | flapping | disabled | expired | top
  String _towerFilter = '';
  Set<String>? _outageUsersFilter;

  bool _loading = false;
  bool _actionBusy = false;
  bool _paused = false;
  bool _tickBusy = false;
  String _error = '';

  Map<String, (double rx, double tx)> _prevIfBytes = {};
  DateTime? _prevSnapAt;
  Timer? _liveTimer;

  @override
  void initState() {
    super.initState();
    _towerFilter = widget.initialTowerFilter;
    if (widget.enableLivePolling) {
      _refresh();
    }
  }

  @override
  void dispose() {
    _stopLive();
    _searchCtrl.dispose();
    _scrollCtrl.dispose();
    _speedsVN.dispose();
    _totalDlVN.dispose();
    super.dispose();
  }

  void _startLive() {
    _stopLive();
    if (!widget.enableLivePolling || _paused || !mounted) return;
    _liveTimer = Timer(const Duration(milliseconds: 1000), _liveTick);
  }

  void _stopLive() {
    _liveTimer?.cancel();
    _liveTimer = null;
  }

  Future<void> _refresh({bool silent = false}) async {
    if (_loading) return;
    _stopLive();
    if (!silent) {
      setState(() {
        _loading = true;
        _error = '';
      });
    }

    final api = MikroTikClient.instance;
    try {
      // 1. Secrets
      var secRes = await api.command(
        '/ppp/secret/print',
        {'.proplist': '.id,name,password,profile,service,disabled,caller-id,remote-address,comment,last-logged-out'},
        const Duration(seconds: 25),
      );
      if (!secRes.ok) {
        secRes = await api.command('/ppp/secret/print', null, const Duration(seconds: 25));
      }
      if (!secRes.ok) {
        if (mounted) {
          setState(() {
            _error = secRes.error;
            _loading = false;
          });
        }
        return;
      }

      // 2. Actives
      var actRes = await api.command(
        '/ppp/active/print',
        {'.proplist': '.id,name,address,caller-id,uptime,service'},
        const Duration(seconds: 20),
      );
      if (!actRes.ok) {
        actRes = await api.command('/ppp/active/print', null, const Duration(seconds: 20));
      }

      // 3. Profiles, Clock, Simple Queues (Turbo), Logs (Flapping)
      final profRes = await api.command('/ppp/profile/print', {'.proplist': 'name,rate-limit'}, const Duration(seconds: 15));
      final clkRes = await api.command('/system/clock/print', null, const Duration(seconds: 8));
      final qRes = await api.command('/queue/simple/print', {'.proplist': '.id,max-limit,comment'}, const Duration(seconds: 15));
      final logRes = await api.command('/log/print', {'.proplist': 'message'}, const Duration(seconds: 12));

      // Router clock reference
      DateTime routerNow = DateTime.now();
      if (clkRes.ok && clkRes.rows.isNotEmpty) {
        final rDate = clkRes.rows.first['date'] ?? '';
        final rTime = clkRes.rows.first['time'] ?? '';
        final parsed = parseRouterDateTime('$rDate $rTime');
        if (parsed != null) routerNow = parsed;
      }

      // Turbo map
      final turbos = <String, TurboInfo>{};
      if (qRes.ok) {
        for (final r in qRes.rows) {
          final c = r['comment'] ?? '';
          if (c.startsWith(_kTurboTag)) {
            final u = c.substring(_kTurboTag.length).trim();
            turbos[u] = TurboInfo(r['.id'] ?? '', r['max-limit'] ?? '');
          }
        }
      }

      // Flapping detector (last 150 logs)
      final flapsMap = <String, int>{};
      if (logRes.ok && logRes.rows.isNotEmpty) {
        final startIdx = math.max(0, logRes.rows.length - 150);
        final flapRe = RegExp(r'<pppoe-([^>]+)>', caseSensitive: false);
        for (int i = startIdx; i < logRes.rows.length; i++) {
          final msg = (logRes.rows[i]['message'] ?? '');
          final low = msg.toLowerCase();
          if (low.contains('disconnected') || low.contains('terminating')) {
            final m = flapRe.firstMatch(msg);
            if (m != null) {
              final u = m.group(1)!.trim();
              flapsMap[u] = (flapsMap[u] ?? 0) + 1;
            }
          }
        }
      }

      // Local SQLite metadata & custom towers
      final metaMap = await NovaDb.instance.getAllMeta();
      final customTowers = await NovaDb.instance.getCustomTowers();

      // Build active lookup
      final activeMap = <String, Map<String, String>>{};
      if (actRes.ok) {
        for (final a in actRes.rows) {
          final n = (a['name'] ?? '').trim();
          if (n.isNotEmpty) activeMap[n] = a;
        }
      }

      final towerSet = <String>{...customTowers};
      final list = <PppoeSubscriber>[];

      for (final s in secRes.rows) {
        final svc = (s['service'] ?? 'any').toLowerCase();
        if (svc.isNotEmpty && svc != 'any' && svc != 'pppoe') continue;
        final uname = (s['name'] ?? '').trim();
        if (uname.isEmpty) continue;

        final act = activeMap[uname];
        final disabled = isRouterTrue(s['disabled']);
        final online = act != null;
        final lastOut = (s['last-logged-out'] ?? '').trim();
        final droppedAt = parseRouterDateTime(lastOut, referenceNow: routerNow);

        int? droppedSec;
        if (!online && !disabled && droppedAt != null) {
          final diff = routerNow.difference(droppedAt).inSeconds;
          droppedSec = diff < 0 ? 0 : diff;
        }

        // Exact 4-state color classification
        final ConnState cState;
        if (disabled) {
          cState = ConnState.disabled;
        } else if (online) {
          cState = ConnState.online;
        } else if (droppedAt == null) {
          cState = ConnState.fresh; // Yellow: never logged in yet
        } else {
          cState = ConnState.offline; // Red: disconnected with exact drop time
        }

        final stored = metaMap[uname];
        final info = parseRouterComment(s['comment'], storedMeta: stored);
        if (info.tower.isNotEmpty) towerSet.add(info.tower);

        list.add(PppoeSubscriber(
          secretId: s['.id'] ?? '',
          activeId: act?['.id'] ?? '',
          username: uname,
          password: s['password'] ?? '',
          profile: (s['profile'] ?? 'default').trim(),
          disabled: disabled,
          online: online,
          connState: cState,
          ip: (act?['address'] ?? s['remote-address'] ?? '').trim(),
          mac: ((act?['caller-id'] ?? s['caller-id'] ?? '').trim()).toUpperCase(),
          boundMac: (s['caller-id'] ?? '').trim().toUpperCase(),
          uptime: act?['uptime'] ?? '',
          uptimeShort: online ? fmtUptimeAr(act['uptime']) : '',
          lastLoggedOut: lastOut,
          droppedAt: droppedAt,
          droppedSecondsAgo: droppedSec,
          justDropped: droppedSec != null && droppedSec <= 600,
          fullName: info.fullName,
          tower: info.tower,
          price: info.price,
          expiry: info.expiry,
          scriptTail: info.scriptTail,
          expiryInfo: computeExpiryInfo(info.expiry),
          gps: info.gps,
          phone: (stored?['phone'] ?? '').toString().trim(),
          routerPort: (stored?['router_port'] ?? '80').toString().trim(),
          frozenDays: parseIntVal(stored?['frozen_days']?.toString()),
          flaps: flapsMap[uname] ?? 0,
          turbo: turbos[uname],
        ));
      }

      final profiles = profRes.ok
          ? profRes.rows.map((e) => (e['name'] ?? '').trim()).where((e) => e.isNotEmpty).toList()
          : <String>[];
      final profileRateLimits = <String, String>{};
      if (profRes.ok) {
        for (final row in profRes.rows) {
          final name = (row['name'] ?? '').trim();
          if (name.isNotEmpty) profileRateLimits[name] = (row['rate-limit'] ?? '').trim();
        }
      }
      final towersList = towerSet.toList()..sort();
      final outage = _detectMassOutage(list);

      if (!mounted) return;
      setState(() {
        _items = list;
        _profiles = profiles;
        _profileRateLimits = profileRateLimits;
        _towers = towersList;
        _outage = outage;
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _loading = false;
        });
      }
    } finally {
      _startLive();
    }
  }

  /// Tower Blackout Radar: detects >=3 drops in same tower OR >=5 general drops within 90s in last 2 hours.
  OutageAlert? _detectMassOutage(List<PppoeSubscriber> items) {
    final recent = items
        .where((x) =>
            x.connState == ConnState.offline &&
            x.droppedSecondsAgo != null &&
            x.droppedSecondsAgo! <= 7200)
        .toList()
      ..sort((a, b) => a.droppedSecondsAgo!.compareTo(b.droppedSecondsAgo!));

    if (recent.length < 3) return null;

    // Check per tower first
    final byTower = <String, List<PppoeSubscriber>>{};
    for (final x in recent) {
      if (x.tower.isNotEmpty) {
        byTower.putIfAbsent(x.tower, () => []).add(x);
      }
    }
    for (final entry in byTower.entries) {
      final cluster = _findTightCluster(entry.value, 90, 3);
      if (cluster != null) {
        return OutageAlert(
          scopeLabel: 'برج ${entry.key}',
          towerName: entry.key,
          affectedUsers: cluster.map((e) => e.username).toList(),
          agoSeconds: cluster.first.droppedSecondsAgo ?? 0,
        );
      }
    }

    // Check general cluster
    final genCluster = _findTightCluster(recent, 90, 5);
    if (genCluster != null) {
      return OutageAlert(
        scopeLabel: 'انقطاع جماعي بالشبكة',
        towerName: '',
        affectedUsers: genCluster.map((e) => e.username).toList(),
        agoSeconds: genCluster.first.droppedSecondsAgo ?? 0,
      );
    }
    return null;
  }

  List<PppoeSubscriber>? _findTightCluster(List<PppoeSubscriber> sorted, int windowSec, int minCount) {
    for (int i = 0; i < sorted.length; i++) {
      final base = sorted[i].droppedSecondsAgo!;
      final bucket = <PppoeSubscriber>[sorted[i]];
      for (int j = i + 1; j < sorted.length; j++) {
        if ((sorted[j].droppedSecondsAgo! - base).abs() <= windowSec) {
          bucket.add(sorted[j]);
        }
      }
      if (bucket.length >= minCount) return bucket;
    }
    return null;
  }

  /// 1-Second Rolling Snapshot live traffic polling (updates ValueNotifier ONLY — zero list rebuilds!).
  Future<void> _liveTick() async {
    if (!mounted || _paused || _tickBusy || _loading || _actionBusy) return;
    _tickBusy = true;
    try {
      final res = await MikroTikClient.instance.command(
        '/interface/print',
        {'.proplist': 'name,rx-byte,tx-byte'},
        const Duration(seconds: 6),
      );
      if (!mounted || _paused) return;
      if (res.ok) {
        final now = DateTime.now();
        final dt = _prevSnapAt != null
            ? (now.difference(_prevSnapAt!).inMilliseconds / 1000.0).clamp(0.4, 10.0)
            : 1.0;

        final nextSnap = <String, (double, double)>{};
        final nextSpeeds = <String, LiveSpeed>{};
        double sumDl = 0;

        for (final r in res.rows) {
          final name = r['name'] ?? '';
          if (!name.startsWith('<pppoe-') || !name.endsWith('>')) continue;
          final uname = name.substring(7, name.length - 1);
          final rx = parseNum(r['rx-byte']);
          final tx = parseNum(r['tx-byte']);
          nextSnap[uname] = (rx, tx);

          final prev = _prevIfBytes[uname];
          double dlBps = 0;
          double ulBps = 0;
          if (prev != null) {
            final dTx = tx >= prev.$2 ? (tx - prev.$2) : 0.0;
            final dRx = rx >= prev.$1 ? (rx - prev.$1) : 0.0;
            dlBps = (dTx * 8.0) / dt;
            ulBps = (dRx * 8.0) / dt;
          }
          sumDl += dlBps;
          nextSpeeds[uname] = LiveSpeed(dlBps: dlBps, ulBps: ulBps, dlTotal: tx, ulTotal: rx);
        }

        _prevIfBytes = nextSnap;
        _prevSnapAt = now;
        _speedsVN.value = nextSpeeds;
        _totalDlVN.value = sumDl;
      }
    } catch (_) {
      // keep silent on transient hiccup
    } finally {
      _tickBusy = false;
      if (mounted && !_paused) {
        _liveTimer = Timer(const Duration(milliseconds: 1000), _liveTick);
      }
    }
  }

  List<PppoeSubscriber> _filteredItems() {
    final needle = _search.trim().toLowerCase();
    final spMap = _speedsVN.value;

    final list = _items.where((x) {
      if (_outageUsersFilter != null && !_outageUsersFilter!.contains(x.username)) return false;
      if (_towerFilter.isNotEmpty && x.tower != _towerFilter) return false;

      switch (_filter) {
        case 'online':
          if (x.connState != ConnState.online) return false;
          break;
        case 'offline':
          if (x.connState != ConnState.offline) return false;
          break;
        case 'fresh':
          if (x.connState != ConnState.fresh) return false;
          break;
        case 'flapping':
          if (x.flaps < 3) return false;
          break;
        case 'disabled':
          if (x.connState != ConnState.disabled) return false;
          break;
        case 'expired':
          if (x.expiryInfo.kind != ExpiryKind.expired && x.expiryInfo.kind != ExpiryKind.soon) return false;
          break;
        case 'turbo':
          if (x.turbo == null) return false;
          break;
        default:
          break;
      }

      if (needle.isNotEmpty) {
        final hay = '${x.username} ${x.fullName} ${x.ip} ${x.mac} ${x.tower} ${x.profile}'.toLowerCase();
        if (!hay.contains(needle)) return false;
      }
      return true;
    }).toList();

    if (_filter == 'offline') {
      list.sort((a, b) => (a.droppedSecondsAgo ?? 99999999).compareTo(b.droppedSecondsAgo ?? 99999999));
    } else if (_filter == 'top') {
      list.sort((a, b) => (spMap[b.username]?.dlBps ?? 0).compareTo(spMap[a.username]?.dlBps ?? 0));
    } else if (_filter == 'flapping') {
      list.sort((a, b) => b.flaps.compareTo(a.flaps));
    } else {
      list.sort((a, b) {
        if (a.online != b.online) return a.online ? -1 : 1;
        final dSp = (spMap[b.username]?.dlBps ?? 0).compareTo(spMap[a.username]?.dlBps ?? 0);
        if (dSp != 0) return dSp;
        return a.username.compareTo(b.username);
      });
    }
    return list;
  }

  Future<T?> _withPausedSheet<T>(Future<T?> Function() builder) async {
    _paused = true;
    _stopLive();
    try {
      return await builder();
    } finally {
      if (mounted) {
        _paused = false;
        _startLive();
      }
    }
  }

  Future<bool> _runOp(Future<void> Function() op) async {
    if (_actionBusy) return false;
    setState(() => _actionBusy = true);
    _paused = true;
    _stopLive();
    try {
      await op();
      return true;
    } catch (e) {
      if (mounted) showNovaToast(context, e.toString().replaceFirst('Exception: ', ''), error: true);
      return false;
    } finally {
      if (mounted) {
        setState(() => _actionBusy = false);
        _paused = false;
        _startLive();
      }
    }
  }

  /* ==================== BULK MULTI-SELECT OPERATIONS ==================== */

  void _toggleSelectMode([String? initialUser]) {
    _hapticMedium();
    setState(() {
      if (_selectMode && initialUser == null) {
        _selectMode = false;
        _selectedUsers.clear();
      } else {
        _selectMode = true;
        if (initialUser != null) {
          if (_selectedUsers.contains(initialUser)) {
            _selectedUsers.remove(initialUser);
          } else {
            _selectedUsers.add(initialUser);
          }
        }
      }
    });
  }

  void _toggleUserSelected(String username) {
    _hapticLight();
    setState(() {
      if (_selectedUsers.contains(username)) {
        _selectedUsers.remove(username);
        if (_selectedUsers.isEmpty) _selectMode = false;
      } else {
        _selectedUsers.add(username);
      }
    });
  }

  Future<void> _bulkKickSelected() async {
    final targets = _items.where((x) => _selectedUsers.contains(x.username) && x.online && x.activeId.isNotEmpty).toList();
    if (targets.isEmpty) {
      showNovaToast(context, 'لا توجد جلسات متصلة ضمن المحددين', error: true);
      return;
    }
    int done = 0;
    final ok = await _runOp(() async {
      for (final sub in targets) {
        final r = await MikroTikClient.instance.command('/ppp/active/remove', {'.id': sub.activeId});
        if (r.ok) done++;
      }
    });
    if (ok && mounted) {
      _hapticHeavy();
      setState(() {
        _selectMode = false;
        _selectedUsers.clear();
      });
      showNovaToast(context, 'تم قطع $done جلسة بنجاح ✓');
      await _refresh(silent: true);
    }
  }

  Future<void> _bulkDisableSelected() async {
    final targets = _items.where((x) => _selectedUsers.contains(x.username) && !x.disabled && x.secretId.isNotEmpty).toList();
    if (targets.isEmpty) {
      showNovaToast(context, 'كل المحددين معطّلون مسبقاً', error: true);
      return;
    }
    int done = 0;
    final ok = await _runOp(() async {
      final api = MikroTikClient.instance;
      for (final sub in targets) {
        final r = await api.command('/ppp/secret/set', {'.id': sub.secretId, 'disabled': 'yes'});
        if (sub.activeId.isNotEmpty) {
          await api.command('/ppp/active/remove', {'.id': sub.activeId});
        }
        if (r.ok) done++;
      }
    });
    if (ok && mounted) {
      _hapticHeavy();
      setState(() {
        _selectMode = false;
        _selectedUsers.clear();
      });
      showNovaToast(context, 'تم تعطيل $done حساب بنجاح ✓');
      await _refresh(silent: true);
    }
  }

  Future<void> _bulkRenewSelected(int days) async {
    final targets = _items.where((x) => _selectedUsers.contains(x.username) && x.secretId.isNotEmpty).toList();
    if (targets.isEmpty) return;
    int done = 0;
    final ok = await _runOp(() async {
      final api = MikroTikClient.instance;
      final now = DateTime.now();
      final stamp = '${fmtDateIso(now)} ${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
      for (final sub in targets) {
        final newExp = addDaysIso(sub.expiry, days, fromToday: false);
        final amt = double.tryParse(sub.price.replaceAll(',', '.')) ?? 0;
        final cmt = composeRouterComment(
          fullName: sub.fullName,
          price: sub.price,
          tower: sub.tower,
          expiry: newExp,
          scriptTail: sub.scriptTail,
          gps: sub.gps,
        );
        final params = <String, String>{'.id': sub.secretId, 'comment': cmt};
        if (sub.disabled) params['disabled'] = 'no';
        final r = await api.command('/ppp/secret/set', params);
        if (r.ok) {
          done++;
          await NovaDb.instance.upsertMeta(sub.username, {'expiry': newExp});
          if (amt > 0) {
            await NovaDb.instance.addPayment(PaymentRecord(
              username: sub.username,
              fullName: sub.displayTitle,
              amount: amt,
              days: days,
              newExpiry: newExp,
              kind: 'renew',
              createdAt: stamp,
            ));
          }
        }
      }
    });
    if (ok && mounted) {
      _hapticHeavy();
      setState(() {
        _selectMode = false;
        _selectedUsers.clear();
      });
      showNovaToast(context, 'تم تجديد $done مشترك لمدة $days يوماً ✓');
      await _refresh(silent: true);
    }
  }

  /* ==================== ACTIONS & LUXURY PLATINUM SHEETS ==================== */

  void _openSubscriberSheet(PppoeSubscriber sub) {
    _hapticLight();
    _withPausedSheet(() {
      return showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (ctx) => _buildControlSheet(ctx, sub),
      );
    });
  }

  Widget _buildControlSheet(BuildContext ctx, PppoeSubscriber sub) {
    final pal = NovaThemeScope.of(ctx);
    final accentPrimary = _accentPrimary(pal);
    final accentDeep = _accentDeep(pal);
    final color = _stateColor(sub.connState, pal);
    final label = _stateLabel(sub);
    final sp = _speedsVN.value[sub.username] ?? const LiveSpeed();

    return _PlatinumSheetShell(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Identity Header
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: color.withAlpha(0x88), width: 1),
                  gradient: RadialGradient(
                    center: const Alignment(-0.35, -0.85),
                    radius: 1.25,
                    colors: [color.withAlpha(0x45), pal.bg.withAlpha(0xEE)],
                  ),
                  boxShadow: [BoxShadow(color: color.withAlpha(0x38), blurRadius: 14, offset: const Offset(0, 5))],
                ),
                child: Icon(
                  sub.online
                      ? Icons.router_rounded
                      : (sub.disabled ? Icons.block_rounded : Icons.wifi_off_rounded),
                  color: color,
                  size: 22,
                ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      sub.displayTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: pal.text, fontSize: 16.5, fontWeight: FontWeight.w800),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 5,
                      runSpacing: 4,
                      children: [
                        _MicroPill(text: sub.username, color: accentPrimary, ltr: true),
                        _MicroPill(text: sub.profile, color: pal.g1, ltr: true),
                        if (sub.ip.isNotEmpty) _MicroPill(text: sub.ip, color: pal.sub, ltr: true),
                        if (sub.tower.isNotEmpty) _MicroPill(text: sub.tower, icon: Icons.cell_tower_rounded, color: pal.sky),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
                decoration: BoxDecoration(
                  color: color.withAlpha(0x22),
                  borderRadius: BorderRadius.circular(99),
                  border: Border.all(color: color.withAlpha(0x66)),
                ),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: color, fontSize: 10.8, fontWeight: FontWeight.w800),
                ),
              ),
            ],
          ),

          if (sub.online) ...[
            const SizedBox(height: 11),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: Colors.white.withAlpha(0x08),
                borderRadius: BorderRadius.circular(15),
                border: Border.all(color: Colors.white.withAlpha(0x14)),
              ),
              child: Row(
                children: [
                  Expanded(child: _SheetStatMini(label: 'التنزيل الحي', value: fmtMbps(sp.dlBps), color: accentPrimary)),
                  Container(width: 1, height: 24, color: Colors.white.withAlpha(0x14)),
                  Expanded(child: _SheetStatMini(label: 'الرفع الحي', value: fmtMbps(sp.ulBps), color: pal.ok)),
                  Container(width: 1, height: 24, color: Colors.white.withAlpha(0x14)),
                  Expanded(child: _SheetStatMini(label: 'الاستهلاك', value: fmtBytes(sp.dlTotal), color: pal.g1)),
                ],
              ),
            ),
          ],

          const SizedBox(height: 12),

          // Primary CTA 1: Emerald Payment / Renewal
          _PlatBtn(
            label: 'تسجيل الدفع / التمديد',
            icon: Icons.payments_rounded,
            height: 46,
            gradient: const LinearGradient(
              begin: Alignment.topRight,
              end: Alignment.bottomLeft,
              colors: [Color(0xFF16A36E), Color(0xFF0E6F4E)],
            ),
            textColor: Colors.white,
            onTap: () {
              Navigator.of(ctx).pop();
              _openPaymentDialog(sub);
            },
          ),
          const SizedBox(height: 8),

          // Primary CTA 2: Metallic Proof of Innocence Card
          _PlatBtn(
            label: 'بطاقة إثبات البراءة + مقارنة الجيران',
            icon: Icons.verified_user_rounded,
            height: 46,
            primary: true,
            onTap: () {
              Navigator.of(ctx).pop();
              _withPausedSheet(() {
                return showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  backgroundColor: Colors.transparent,
                  builder: (_) => ProofCardSheet(
                    subscriber: sub,
                    liveSpeed: sp,
                    allSubscribers: _items,
                  ),
                );
              });
            },
          ),
          const SizedBox(height: 13),

          Text('التحكم السريع', style: TextStyle(color: pal.muted, fontSize: 11.5, fontWeight: FontWeight.w700)),
          const SizedBox(height: 7),
          GridView.count(
            crossAxisCount: 2,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            mainAxisSpacing: 7,
            crossAxisSpacing: 7,
            mainAxisExtent: 58,
            children: [
              _SheetTile(
                icon: Icons.bolt_rounded,
                title: 'Turbo Boost',
                subtitle: sub.turbo != null ? 'نشط: ${sub.turbo!.maxLimit}' : 'رفع سرعة مؤقت',
                color: sub.turbo != null ? pal.sky : pal.g1,
                deep: accentDeep,
                onTap: () {
                  Navigator.of(ctx).pop();
                  _openTurboDialog(sub);
                },
              ),
              _SheetTile(
                icon: Icons.inventory_2_outlined,
                title: 'تغيير الباقة',
                subtitle: sub.profile,
                color: accentPrimary,
                deep: accentDeep,
                onTap: () {
                  Navigator.of(ctx).pop();
                  _openChangeProfileDialog(sub);
                },
              ),
              _SheetTile(
                icon: Icons.network_ping_rounded,
                title: 'مختبر البنج',
                subtitle: sub.online ? 'Ping + Jitter' : 'غير متصل',
                color: pal.sky,
                deep: accentDeep,
                onTap: !sub.online
                    ? null
                    : () {
                        Navigator.of(ctx).pop();
                        _openPingLab(sub);
                      },
              ),
              _SheetTile(
                icon: sub.disabled ? Icons.check_circle_outline_rounded : Icons.power_settings_new_rounded,
                title: sub.disabled ? 'تفعيل الحساب' : 'قطع / تعطيل',
                subtitle: sub.disabled ? 'إعادة التشغيل' : 'فصل أو إيقاف',
                color: sub.disabled ? pal.ok : pal.err,
                deep: sub.disabled ? pal.ok : pal.err,
                onTap: () {
                  Navigator.of(ctx).pop();
                  _openCutDisableDialog(sub);
                },
              ),
              _SheetTile(
                icon: sub.boundMac.isNotEmpty ? Icons.lock_open_rounded : Icons.lock_rounded,
                title: sub.boundMac.isNotEmpty ? 'فك قفل الماك' : 'قفل على الماك',
                subtitle: sub.boundMac.isNotEmpty ? sub.boundMac : (sub.mac.isNotEmpty ? sub.mac : 'لا يوجد MAC'),
                color: pal.g1,
                deep: accentDeep,
                onTap: (sub.boundMac.isEmpty && sub.mac.isEmpty)
                    ? null
                    : () {
                        Navigator.of(ctx).pop();
                        _toggleMacLock(sub);
                      },
              ),
              _SheetTile(
                icon: sub.frozenDays > 0 ? Icons.local_fire_department_rounded : Icons.ac_unit_rounded,
                title: sub.frozenDays > 0 ? 'فك التجميد' : 'تجميد الاشتراك',
                subtitle: sub.frozenDays > 0 ? 'إرجاع ${sub.frozenDays} يوم' : 'حفظ الأيام المتبقية',
                color: pal.sky,
                deep: accentDeep,
                onTap: () {
                  Navigator.of(ctx).pop();
                  _toggleFreeze(sub);
                },
              ),
            ],
          ),

          const SizedBox(height: 12),
          Text('أدوات الفني', style: TextStyle(color: pal.muted, fontSize: 11.5, fontWeight: FontWeight.w700)),
          const SizedBox(height: 7),
          Row(
            children: [
              Expanded(
                child: _UtilBtn(
                  icon: Icons.public_rounded,
                  label: 'الراوتر',
                  accent: accentPrimary,
                  enabled: sub.ip.isNotEmpty,
                  onTap: () {
                    Navigator.of(ctx).pop();
                    _openRouterBrowserDialog(sub);
                  },
                ),
              ),
              const SizedBox(width: 7),
              Expanded(
                child: _UtilBtn(
                  icon: Icons.location_on_rounded,
                  label: 'GPS',
                  accent: pal.sky,
                  onTap: () {
                    Navigator.of(ctx).pop();
                    _openGpsDialog(sub);
                  },
                ),
              ),
              const SizedBox(width: 7),
              Expanded(
                child: _UtilBtn(
                  icon: Icons.edit_rounded,
                  label: 'تعديل',
                  accent: pal.g1,
                  onTap: () {
                    Navigator.of(ctx).pop();
                    _openAddEditDialog(existing: sub);
                  },
                ),
              ),
              const SizedBox(width: 7),
              Expanded(
                child: _UtilBtn(
                  icon: Icons.chat_rounded,
                  label: 'واتساب',
                  accent: const Color(0xFF3DDC97),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    _sendWhatsAppReminder(sub);
                  },
                ),
              ),
            ],
          ),

          const SizedBox(height: 10),
          _PlatBtn(
            label: 'حذف الحساب نهائياً',
            icon: Icons.delete_forever_rounded,
            height: 44,
            danger: true,
            onTap: () {
              Navigator.of(ctx).pop();
              _confirmDeleteAccount(sub);
            },
          ),
        ],
      ),
    );
  }

  /* ---- 1. Free-Days Payment & Renewal ---- */
  void _openPaymentDialog(PppoeSubscriber sub) {
    final amtCtrl = TextEditingController(text: sub.price.isNotEmpty ? sub.price : '10');
    final daysCtrl = TextEditingController(text: '0');
    bool fromToday = false;
    bool enableIfDisabled = sub.disabled;

    _withPausedSheet(() {
      return showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setS) {
            final pal = NovaThemeScope.of(ctx);
            final accentPrimary = _accentPrimary(pal);
            final days = int.tryParse(daysCtrl.text.trim()) ?? 0;
            final previewExpiry = days > 0 ? addDaysIso(sub.expiry, days, fromToday: fromToday) : sub.expiry;

            return _PlatinumSheetShell(
              title: 'تسجيل الدفع — ${sub.displayTitle}',
              subtitle: 'الحساب: ${sub.username} • الباقة: ${sub.profile}',
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: amtCtrl,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    style: TextStyle(color: pal.text, fontSize: 15, fontWeight: FontWeight.w700),
                    decoration: InputDecoration(
                      labelText: 'المبلغ المستلم (\$)',
                      prefixIcon: Icon(Icons.attach_money_rounded, color: pal.ok),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: daysCtrl,
                    keyboardType: TextInputType.number,
                    onChanged: (_) => setS(() {}),
                    style: TextStyle(color: pal.text, fontSize: 15, fontWeight: FontWeight.w700),
                    decoration: InputDecoration(
                      labelText: 'عدد أيام التمديد (0 = تسجيل دفع فقط)',
                      prefixIcon: Icon(Icons.calendar_today_rounded, color: accentPrimary),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [0, 7, 15, 30, 60].map((d) {
                      final active = days == d;
                      return _TactileWrap(
                        onTap: () => setS(() => daysCtrl.text = d.toString()),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6.5),
                          decoration: BoxDecoration(
                            gradient: active ? _metallicGrad(pal) : null,
                            color: active ? null : Colors.white.withAlpha(0x0B),
                            borderRadius: BorderRadius.circular(11),
                            border: Border.all(color: active ? Colors.white.withAlpha(0x88) : Colors.white.withAlpha(0x18)),
                          ),
                          child: Text(
                            d == 0 ? '0 (دفع فقط)' : '$d يوم',
                            style: TextStyle(
                              color: active ? pal.gDark : pal.text,
                              fontSize: 11.8,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                  if (days > 0) ...[
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: _PlatBtn(
                            label: 'فوق الانتهاء الحالي',
                            height: 38,
                            primary: !fromToday,
                            onTap: () => setS(() => fromToday = false),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _PlatBtn(
                            label: 'من اليوم',
                            height: 38,
                            primary: fromToday,
                            onTap: () => setS(() => fromToday = true),
                          ),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.all(11),
                    decoration: BoxDecoration(
                      color: accentPrimary.withAlpha(0x18),
                      borderRadius: BorderRadius.circular(13),
                      border: Border.all(color: accentPrimary.withAlpha(0x45)),
                    ),
                    child: Text(
                      days <= 0
                          ? 'سيُحفظ الدفع في الصندوق فقط — لن يتغير تاريخ الانتهاء أو تعليق الراوتر.'
                          : 'تاريخ الانتهاء الجديد: $previewExpiry (+$days يوم)',
                      style: TextStyle(color: pal.text, fontSize: 12, fontWeight: FontWeight.w700),
                    ),
                  ),
                  if (sub.disabled) ...[
                    const SizedBox(height: 4),
                    CheckboxListTile(
                      value: enableIfDisabled,
                      onChanged: (v) => setS(() => enableIfDisabled = v ?? false),
                      activeColor: accentPrimary,
                      contentPadding: EdgeInsets.zero,
                      title: Text('تفعيل الحساب المعطّل تلقائياً', style: TextStyle(color: pal.text, fontSize: 12.8)),
                    ),
                  ],
                  const SizedBox(height: 12),
                  _PlatBtn(
                    label: days <= 0 ? 'تأكيد تسجيل الدفع' : 'تأكيد الدفع والتمديد',
                    icon: Icons.check_circle_rounded,
                    gradient: const LinearGradient(colors: [Color(0xFF16A36E), Color(0xFF0E6F4E)]),
                    textColor: Colors.white,
                    onTap: () async {
                      final amt = double.tryParse(amtCtrl.text.trim().replaceAll(',', '.')) ?? 0;
                      if (amt <= 0) {
                        showNovaToast(ctx, 'أدخل مبلغاً صحيحاً', error: true);
                        return;
                      }
                      Navigator.of(ctx).pop();
                      final newExp = days > 0 ? addDaysIso(sub.expiry, days, fromToday: fromToday) : sub.expiry;
                      final ok = await _runOp(() async {
                        final api = MikroTikClient.instance;
                        if (days > 0) {
                          if (sub.secretId.isEmpty) throw Exception('لا يوجد معرّف للحساب على الراوتر');
                          final comment = composeRouterComment(
                            fullName: sub.fullName,
                            price: amt % 1 == 0 ? amt.toInt().toString() : amt.toString(),
                            tower: sub.tower,
                            expiry: newExp,
                            scriptTail: sub.scriptTail,
                            gps: sub.gps,
                          );
                          final params = <String, String>{'.id': sub.secretId, 'comment': comment};
                          if (enableIfDisabled && sub.disabled) params['disabled'] = 'no';
                          final res = await api.command('/ppp/secret/set', params);
                          if (!res.ok) throw Exception(res.error);
                          await NovaDb.instance.upsertMeta(sub.username, {
                            'expiry': newExp,
                            'price': amt % 1 == 0 ? amt.toInt().toString() : amt.toString(),
                          });
                        } else if (enableIfDisabled && sub.disabled && sub.secretId.isNotEmpty) {
                          final res = await api.command('/ppp/secret/set', {'.id': sub.secretId, 'disabled': 'no'});
                          if (!res.ok) throw Exception(res.error);
                        }

                        final now = DateTime.now();
                        final stamp = '${fmtDateIso(now)} ${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
                        await NovaDb.instance.addPayment(PaymentRecord(
                          username: sub.username,
                          fullName: sub.displayTitle,
                          amount: amt,
                          days: days,
                          newExpiry: newExp,
                          kind: days > 0 ? 'renew' : 'pay_only',
                          createdAt: stamp,
                        ));
                      });

                      if (ok && mounted) {
                        _hapticHeavy();
                        showNovaToast(context, days > 0 ? 'تم الدفع والتمديد حتى $newExp ✓' : 'تم تسجيل الدفع في الصندوق ✓');
                        await _refresh(silent: true);
                        if (mounted) {
                          _withPausedSheet(() => showModalBottomSheet<void>(
                                context: context,
                                isScrollControlled: true,
                                backgroundColor: Colors.transparent,
                                builder: (_) => VipReceiptSheet(
                                  username: sub.username,
                                  fullName: sub.fullName,
                                  profile: sub.profile,
                                  amount: amt,
                                  days: days,
                                  newExpiry: newExp,
                                ),
                              ));
                        }
                      }
                    },
                  ),
                ],
              ),
            );
          },
        ),
      );
    });
  }

  /* ---- 2. Ping Lab (with TP-Link ICMP awareness) ---- */
  void _openPingLab(PppoeSubscriber sub) {
    _hapticLight();
    _withPausedSheet(() {
      return showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (ctx) => _PingLabModal(subscriber: sub),
      );
    });
  }

  /* ---- 3. Turbo Boost ---- */
  void _openTurboDialog(PppoeSubscriber sub) {
    if (sub.ip.isEmpty) {
      showNovaToast(context, 'يجب أن يكون المشترك متصلاً وله عنوان IP', error: true);
      return;
    }
    _withPausedSheet(() {
      return showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (ctx) => _PlatinumSheetShell(
          title: 'Turbo Boost — ${sub.username}',
          subtitle: 'Target: ${sub.ip}/32 • رفع سرعة فوري مؤقت عبر Simple Queue',
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              GridView.count(
                crossAxisCount: 2,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
                mainAxisExtent: 46,
                children: ['4M/4M', '8M/8M', '15M/15M', '30M/30M'].map((lim) {
                  return _PlatBtn(
                    label: lim,
                    primary: true,
                    ltr: true,
                    onTap: () {
                      Navigator.of(ctx).pop();
                      _applyTurbo(sub, lim);
                    },
                  );
                }).toList(),
              ),
              if (sub.turbo != null) ...[
                const SizedBox(height: 10),
                _PlatBtn(
                  label: 'إيقاف Turbo Boost (${sub.turbo!.maxLimit})',
                  icon: Icons.stop_circle_outlined,
                  danger: true,
                  onTap: () {
                    Navigator.of(ctx).pop();
                    _applyTurbo(sub, '');
                  },
                ),
              ],
            ],
          ),
        ),
      );
    });
  }

  Future<void> _applyTurbo(PppoeSubscriber sub, String maxLimit) async {
    final ok = await _runOp(() async {
      final api = MikroTikClient.instance;
      if (sub.turbo != null && sub.turbo!.queueId.isNotEmpty) {
        await api.command('/queue/simple/remove', {'.id': sub.turbo!.queueId});
      }
      if (maxLimit.isNotEmpty) {
        final qList = await api.command('/queue/simple/print', {'.proplist': '.id,dynamic'});
        String firstStatic = '';
        if (qList.ok) {
          for (final r in qList.rows) {
            if (!isRouterTrue(r['dynamic']) && (r['.id'] ?? '').isNotEmpty) {
              firstStatic = r['.id']!;
              break;
            }
          }
        }
        final params = <String, String>{
          'name': 'NOVA_TURBO_${sub.username}',
          'target': '${sub.ip}/32',
          'max-limit': maxLimit,
          'comment': '$_kTurboTag${sub.username}',
          if (firstStatic.isNotEmpty) 'place-before': firstStatic,
        };
        var res = await api.command('/queue/simple/add', params);
        if (!res.ok && params.containsKey('place-before')) {
          params.remove('place-before');
          res = await api.command('/queue/simple/add', params);
        }
        if (!res.ok) throw Exception(res.error);
      }
    });
    if (ok && mounted) {
      _hapticHeavy();
      showNovaToast(context, maxLimit.isNotEmpty ? 'تم تفعيل Turbo Boost ($maxLimit) ✓' : 'تم إيقاف Turbo Boost ✓');
      await _refresh(silent: true);
    }
  }

  /* ---- 4. Change Profile ---- */
  void _openChangeProfileDialog(PppoeSubscriber sub) {
    final allProfs = _profiles.isNotEmpty ? _profiles : [sub.profile];
    String selected = allProfs.contains(sub.profile) ? sub.profile : allProfs.first;
    _withPausedSheet(() {
      return showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setS) {
            final pal = NovaThemeScope.of(ctx);
            return _PlatinumSheetShell(
              title: 'تغيير باقة ${sub.username}',
              subtitle: 'الباقة الحالية: ${sub.profile}',
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  DropdownButtonFormField<String>(
                    value: selected,
                    dropdownColor: pal.cardTop,
                    style: TextStyle(color: pal.text, fontSize: 14, fontWeight: FontWeight.w600),
                    decoration: const InputDecoration(labelText: 'الباقة الجديدة'),
                    items: allProfs.map((p) => DropdownMenuItem(value: p, child: LtrText(p))).toList(),
                    onChanged: (v) {
                      if (v != null) setS(() => selected = v);
                    },
                  ),
                  const SizedBox(height: 12),
                  _PlatBtn(
                    label: 'حفظ وإعادة ربط الجلسة فوراً',
                    icon: Icons.bolt_rounded,
                    primary: true,
                    onTap: () async {
                      Navigator.of(ctx).pop();
                      final ok = await _runOp(() async {
                        final r = await MikroTikClient.instance.command('/ppp/secret/set', {'.id': sub.secretId, 'profile': selected});
                        if (!r.ok) throw Exception(r.error);
                        if (sub.activeId.isNotEmpty) {
                          await MikroTikClient.instance.command('/ppp/active/remove', {'.id': sub.activeId});
                        }
                      });
                      if (ok && mounted) {
                        _hapticMedium();
                        showNovaToast(context, 'تم تغيير الباقة إلى $selected ✓');
                        await _refresh(silent: true);
                      }
                    },
                  ),
                  const SizedBox(height: 8),
                  _PlatBtn(
                    label: 'حفظ بدون قطع الجلسة',
                    icon: Icons.save_outlined,
                    onTap: () async {
                      Navigator.of(ctx).pop();
                      final ok = await _runOp(() async {
                        final r = await MikroTikClient.instance.command('/ppp/secret/set', {'.id': sub.secretId, 'profile': selected});
                        if (!r.ok) throw Exception(r.error);
                      });
                      if (ok && mounted) {
                        showNovaToast(context, 'تم تغيير الباقة إلى $selected ✓');
                        await _refresh(silent: true);
                      }
                    },
                  ),
                ],
              ),
            );
          },
        ),
      );
    });
  }

  /* ---- 5. Kick / Disable / Enable ---- */
  void _openCutDisableDialog(PppoeSubscriber sub) {
    _withPausedSheet(() {
      return showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (ctx) => _PlatinumSheetShell(
          title: 'إدارة اتصال ${sub.username}',
          subtitle: sub.online ? 'متصل حالياً • IP: ${sub.ip}' : (sub.disabled ? 'الحساب معطّل حالياً' : 'غير متصل حالياً'),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (sub.online) ...[
                _PlatBtn(
                  label: 'قطع الجلسة الحالية فقط',
                  icon: Icons.refresh_rounded,
                  primary: true,
                  onTap: () async {
                    Navigator.of(ctx).pop();
                    final ok = await _runOp(() async {
                      final r = await MikroTikClient.instance.command('/ppp/active/remove', {'.id': sub.activeId});
                      if (!r.ok) throw Exception(r.error);
                    });
                    if (ok && mounted) {
                      _hapticMedium();
                      showNovaToast(context, 'تم قطع جلسة ${sub.username} ✓');
                      await _refresh(silent: true);
                    }
                  },
                ),
                const SizedBox(height: 8),
              ],
              if (sub.disabled)
                _PlatBtn(
                  label: 'تفعيل الحساب الآن',
                  icon: Icons.check_circle_rounded,
                  gradient: const LinearGradient(colors: [Color(0xFF16A36E), Color(0xFF0E6F4E)]),
                  textColor: Colors.white,
                  onTap: () async {
                    Navigator.of(ctx).pop();
                    final ok = await _runOp(() async {
                      final r = await MikroTikClient.instance.command('/ppp/secret/set', {'.id': sub.secretId, 'disabled': 'no'});
                      if (!r.ok) throw Exception(r.error);
                    });
                    if (ok && mounted) {
                      _hapticMedium();
                      showNovaToast(context, 'تم تفعيل حساب ${sub.username} ✓');
                      await _refresh(silent: true);
                    }
                  },
                )
              else
                _PlatBtn(
                  label: 'تعطيل الحساب وقطع الاتصال',
                  icon: Icons.block_rounded,
                  danger: true,
                  onTap: () async {
                    Navigator.of(ctx).pop();
                    final ok = await _runOp(() async {
                      final r = await MikroTikClient.instance.command('/ppp/secret/set', {'.id': sub.secretId, 'disabled': 'yes'});
                      if (!r.ok) throw Exception(r.error);
                      if (sub.activeId.isNotEmpty) {
                        await MikroTikClient.instance.command('/ppp/active/remove', {'.id': sub.activeId});
                      }
                    });
                    if (ok && mounted) {
                      _hapticHeavy();
                      showNovaToast(context, 'تم تعطيل حساب ${sub.username} ✓');
                      await _refresh(silent: true);
                    }
                  },
                ),
            ],
          ),
        ),
      );
    });
  }

  /* ---- 6. One-Tap MAC Lock / Unlock ---- */
  Future<void> _toggleMacLock(PppoeSubscriber sub) async {
    final locking = sub.boundMac.isEmpty;
    final targetMac = locking ? sub.mac : '';
    final ok = await _runOp(() async {
      final r = await MikroTikClient.instance.command('/ppp/secret/set', {'.id': sub.secretId, 'caller-id': targetMac});
      if (!r.ok) throw Exception(r.error);
    });
    if (ok && mounted) {
      _hapticMedium();
      showNovaToast(context, locking ? 'تم قفل الحساب على الماك $targetMac ✓' : 'تم فك قفل الماك ✓');
      await _refresh(silent: true);
    }
  }

  /* ---- 7. Smart Freeze / Unfreeze ---- */
  Future<void> _toggleFreeze(PppoeSubscriber sub) async {
    if (sub.frozenDays > 0) {
      final newExp = addDaysIso('', sub.frozenDays, fromToday: true);
      final ok = await _runOp(() async {
        final cmt = composeRouterComment(
          fullName: sub.fullName,
          price: sub.price,
          tower: sub.tower,
          expiry: newExp,
          scriptTail: sub.scriptTail,
          gps: sub.gps,
        );
        final r = await MikroTikClient.instance.command('/ppp/secret/set', {'.id': sub.secretId, 'disabled': 'no', 'comment': cmt});
        if (!r.ok) throw Exception(r.error);
        await NovaDb.instance.upsertMeta(sub.username, {'frozen_days': 0, 'expiry': newExp});
      });
      if (ok && mounted) {
        _hapticMedium();
        showNovaToast(context, 'تم فك التجميد وتمديد ${sub.frozenDays} يوماً حتى $newExp ✓');
        await _refresh(silent: true);
      }
    } else {
      final rem = sub.expiryInfo.daysLeft ?? 0;
      if (rem <= 0) {
        showNovaToast(context, 'لا توجد أيام متبقية لحفظها في التجميد', error: true);
        return;
      }
      final ok = await _runOp(() async {
        final r = await MikroTikClient.instance.command('/ppp/secret/set', {'.id': sub.secretId, 'disabled': 'yes'});
        if (!r.ok) throw Exception(r.error);
        if (sub.activeId.isNotEmpty) {
          await MikroTikClient.instance.command('/ppp/active/remove', {'.id': sub.activeId});
        }
        await NovaDb.instance.upsertMeta(sub.username, {'frozen_days': rem});
      });
      if (ok && mounted) {
        _hapticMedium();
        showNovaToast(context, 'تم تجميد الاشتراك وحفظ $rem يوماً ✓');
        await _refresh(silent: true);
      }
    }
  }

  /* ---- 8. Safe Delete Account ---- */
  void _confirmDeleteAccount(PppoeSubscriber sub) {
    final pal = NovaThemeScope.of(context);
    _withPausedSheet(() {
      return showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: pal.cardTop,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(22),
            side: BorderSide(color: pal.err.withAlpha(0xAA), width: 1.2),
          ),
          title: Text('حذف الحساب نهائياً', style: TextStyle(color: pal.err, fontWeight: FontWeight.w800)),
          content: Text(
            'سيتم طرد الجلسة وحذف الحساب "${sub.username}" (${sub.displayTitle}) من الراوتر نهائياً.\nملاحظة: دفعاته السابقة ستبقى محفوظة في صندوق التحصيل.',
            style: TextStyle(color: pal.sub, fontSize: 13.5, height: 1.5),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text('إلغاء', style: TextStyle(color: pal.muted, fontWeight: FontWeight.w700)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: pal.err, foregroundColor: Colors.white),
              onPressed: () async {
                Navigator.of(ctx).pop();
                final ok = await _runOp(() async {
                  final api = MikroTikClient.instance;
                  if (sub.activeId.isNotEmpty) {
                    final active = await api.command('/ppp/active/remove', {'.id': sub.activeId});
                    if (!active.ok) throw Exception(active.error);
                  }
                  if (sub.turbo != null && sub.turbo!.queueId.isNotEmpty) {
                    final queue = await api.command('/queue/simple/remove', {'.id': sub.turbo!.queueId});
                    if (!queue.ok) throw Exception(queue.error);
                  }
                  final r = await api.command('/ppp/secret/remove', {'.id': sub.secretId});
                  if (!r.ok) throw Exception(r.error);
                  final verify = await api.command(
                    '/ppp/secret/print',
                    {'.proplist': 'name'},
                    const Duration(seconds: 20),
                  );
                  if (!verify.ok) throw Exception(verify.error);
                  if (verify.rows.any((row) => (row['name'] ?? '') == sub.username)) {
                    throw Exception('ما زال الحساب ظاهراً في الراوتر بعد طلب الحذف');
                  }
                  await NovaDb.instance.deleteMeta(sub.username);
                });
                if (ok && mounted) {
                  _hapticHeavy();
                  showNovaToast(context, 'تم حذف حساب ${sub.username} نهائياً ✓');
                  await _refresh(silent: true);
                }
              },
              child: const Text('حذف نهائي', style: TextStyle(fontWeight: FontWeight.w800)),
            ),
          ],
        ),
      );
    });
  }

  /* ---- 9. Native External Browser for Customer Router ---- */
  void _openRouterBrowserDialog(PppoeSubscriber sub) {
    final portCtrl = TextEditingController(text: sub.routerPort.isNotEmpty ? sub.routerPort : '80');
    _withPausedSheet(() {
      return showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (ctx) => _PlatinumSheetShell(
          title: 'راوتر المشترك',
          subtitle: 'افتح لوحة راوتر ${sub.username} مباشرة بالمتصفح',
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Directionality(
                textDirection: TextDirection.ltr,
                child: TextField(
                  readOnly: true,
                  controller: TextEditingController(text: sub.ip),
                  decoration: const InputDecoration(labelText: 'عنوان IP'),
                ),
              ),
              const SizedBox(height: 10),
              Directionality(
                textDirection: TextDirection.ltr,
                child: TextField(
                  controller: portCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'المنفذ (Port)', hintText: '80 أو 8080'),
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: _PlatBtn(
                      label: 'فتح بالمتصفح',
                      icon: Icons.open_in_browser_rounded,
                      primary: true,
                      onTap: () async {
                        final rawP = portCtrl.text.replaceAll(RegExp(r'[^0-9]'), '');
                        final pNum = int.tryParse(rawP);
                        final port = (pNum != null && pNum >= 1 && pNum <= 65535) ? pNum.toString() : '80';
                        await NovaDb.instance.upsertMeta(sub.username, {'router_port': port});
                        final url = 'http://${sub.ip}${port == '80' ? '' : ':$port'}';
                        if (ctx.mounted) Navigator.of(ctx).pop();
                        final ok = await openExternalUrl(url);
                        if (!ok && mounted) {
                          await copyToClipboard(url);
                          showNovaToast(context, 'تم نسخ الرابط: $url');
                        }
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _PlatBtn(
                      label: 'نسخ IP',
                      icon: Icons.copy_rounded,
                      onTap: () async {
                        await copyToClipboard(sub.ip);
                        if (ctx.mounted) showNovaToast(ctx, 'تم نسخ ${sub.ip} ✓');
                      },
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    });
  }

  /* ---- 10. GPS & Google Maps ---- */
  void _openGpsDialog(PppoeSubscriber sub) {
    final gpsCtrl = TextEditingController(text: sub.gps);
    _withPausedSheet(() {
      return showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (ctx) => _PlatinumSheetShell(
          title: 'موقع GPS — ${sub.username}',
          subtitle: 'احفظ إحداثيات منزل المشترك للوصول الفوري عبر خرائط جوجل',
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Directionality(
                textDirection: TextDirection.ltr,
                child: TextField(
                  controller: gpsCtrl,
                  decoration: const InputDecoration(labelText: 'الإحداثيات (Lat,Lng)', hintText: '35.3358,40.1408'),
                ),
              ),
              const SizedBox(height: 12),
              _PlatBtn(
                label: 'حفظ الموقع',
                icon: Icons.save_rounded,
                primary: true,
                onTap: () async {
                  final coords = gpsCtrl.text.trim();
                  Navigator.of(ctx).pop();
                  await NovaDb.instance.upsertMeta(sub.username, {'gps': coords});
                  if (mounted) {
                    showNovaToast(context, 'تم حفظ موقع GPS ✓');
                    await _refresh(silent: true);
                  }
                },
              ),
              if (sub.gps.isNotEmpty) ...[
                const SizedBox(height: 8),
                _PlatBtn(
                  label: 'فتح في خرائط جوجل',
                  icon: Icons.map_rounded,
                  onTap: () async {
                    final url = 'https://maps.google.com/?q=${Uri.encodeComponent(sub.gps)}';
                    Navigator.of(ctx).pop();
                    await openExternalUrl(url);
                  },
                ),
              ],
            ],
          ),
        ),
      );
    });
  }

  /* ---- 11. WhatsApp Reminder ---- */
  Future<void> _sendWhatsAppReminder(PppoeSubscriber sub) async {
    final msg = [
      'مرحباً ${sub.displayTitle}',
      'تذكير باشتراك الإنترنت للحساب (${sub.username}) — باقة ${sub.profile}.',
      if (sub.expiry.isNotEmpty) 'تاريخ الاستحقاق: ${sub.expiry}',
      if (sub.price.isNotEmpty) 'قيمة الاشتراك: ${sub.price}\$',
      'يرجى التجديد لضمان استمرار الخدمة بدون انقطاع.',
    ].join('\n');

    final digits = sub.phone.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.length >= 8) {
      final url = 'https://wa.me/$digits?text=${Uri.encodeComponent(msg)}';
      final ok = await openExternalUrl(url);
      if (ok) return;
    }
    await copyToClipboard(msg);
    if (mounted) showNovaToast(context, 'تم نسخ رسالة الواتساب للحافظة ✓');
  }

  /* ---- 12. Add / Edit Subscriber ---- */
  void _openAddEditDialog({PppoeSubscriber? existing}) {
    final isAdd = existing == null;
    final userCtrl = TextEditingController(text: existing?.username ?? '');
    final passCtrl = TextEditingController(text: existing?.password ?? '');
    final fullCtrl = TextEditingController(text: existing?.fullName ?? '');
    final towerCtrl = TextEditingController(text: existing?.tower ?? '');
    final priceCtrl = TextEditingController(text: existing?.price ?? '10');
    final expCtrl = TextEditingController(text: existing?.expiry ?? addDaysIso('', 30, fromToday: true));
    final phoneCtrl = TextEditingController(text: existing?.phone ?? '');

    final profList = _profiles.isNotEmpty ? _profiles : [existing?.profile ?? 'default'];
    String selectedProf = profList.contains(existing?.profile) ? existing!.profile : profList.first;

    _withPausedSheet(() {
      return showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setS) {
            final pal = NovaThemeScope.of(ctx);
            final accentPrimary = _accentPrimary(pal);
            return _PlatinumSheetShell(
              title: isAdd ? 'إضافة مشترك جديد' : 'تعديل الحساب (${existing.username})',
              subtitle: isAdd ? 'إنشاء حساب PPPoE مباشر على الراوتر' : 'تحديث بيانات الحساب والباقة والتاريخ',
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Directionality(
                    textDirection: TextDirection.ltr,
                    child: TextField(
                      controller: userCtrl,
                      autocorrect: false,
                      enableSuggestions: false,
                      style: TextStyle(color: pal.text),
                      decoration: InputDecoration(
                        labelText: 'اسم المستخدم (PPPoE)',
                        hintText: 'مثال: AHMAD_01',
                        helperText: isAdd ? 'اسم الدخول الذي سيستخدمه المشترك' : 'يمكنك تغيير اسم الدخول الحالي',
                        prefixIcon: Icon(Icons.person_outline_rounded, color: accentPrimary),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: Directionality(
                          textDirection: TextDirection.ltr,
                          child: TextField(
                            controller: passCtrl,
                            style: TextStyle(color: pal.text),
                            decoration: const InputDecoration(labelText: 'كلمة المرور'),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: selectedProf,
                          dropdownColor: pal.cardTop,
                          style: TextStyle(color: pal.text, fontSize: 13.5),
                          decoration: const InputDecoration(labelText: 'الباقة'),
                          items: profList.map((p) => DropdownMenuItem(value: p, child: LtrText(p))).toList(),
                          onChanged: (v) {
                            if (v != null) setS(() => selectedProf = v);
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: fullCtrl,
                    style: TextStyle(color: pal.text),
                    decoration: const InputDecoration(labelText: 'الاسم الكامل للمشترك', hintText: 'مثال: أحمد محمد'),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: towerCtrl,
                          style: TextStyle(color: pal.text),
                          decoration: const InputDecoration(labelText: 'البرج / القطاع', hintText: 'موحسن'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: priceCtrl,
                          style: TextStyle(color: pal.text),
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: const InputDecoration(labelText: 'السعر (\$)'),
                        ),
                      ),
                    ],
                  ),
                  if (_towers.isNotEmpty) ...[
                    const SizedBox(height: 7),
                    SizedBox(
                      height: 28,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: _towers.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 6),
                        itemBuilder: (_, i) => _TactileWrap(
                          onTap: () => setS(() => towerCtrl.text = _towers[i]),
                          child: _MicroPill(text: _towers[i], icon: Icons.cell_tower_rounded, color: pal.sky),
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: Directionality(
                          textDirection: TextDirection.ltr,
                          child: TextField(
                            controller: expCtrl,
                            style: TextStyle(color: pal.text),
                            decoration: const InputDecoration(labelText: 'تاريخ الانتهاء', hintText: '2026-12-30'),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Directionality(
                          textDirection: TextDirection.ltr,
                          child: TextField(
                            controller: phoneCtrl,
                            style: TextStyle(color: pal.text),
                            keyboardType: TextInputType.phone,
                            decoration: const InputDecoration(labelText: 'واتساب', hintText: '9639...'),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  _PlatBtn(
                    label: 'حفظ على الراوتر',
                    icon: Icons.check_rounded,
                    primary: true,
                    onTap: () async {
                      final uname = userCtrl.text.trim();
                      final oldUsername = existing?.username ?? '';
                      final pwd = passCtrl.text.trim();
                      if (uname.isEmpty || (isAdd && pwd.isEmpty)) {
                        showNovaToast(ctx, 'أدخل اسم المستخدم وكلمة المرور', error: true);
                        return;
                      }
                      if (!isAdd && uname != oldUsername && _items.any((x) => x.username.toLowerCase() == uname.toLowerCase())) {
                        showNovaToast(ctx, 'اسم المستخدم موجود مسبقاً، اختر اسماً آخر', error: true);
                        return;
                      }
                      Navigator.of(ctx).pop();

                      final tower = towerCtrl.text.trim();
                      if (tower.isNotEmpty) await NovaDb.instance.addTower(tower);

                      final cmt = composeRouterComment(
                        fullName: fullCtrl.text.trim(),
                        price: priceCtrl.text.trim(),
                        tower: tower,
                        expiry: expCtrl.text.trim(),
                        scriptTail: existing?.scriptTail ?? '',
                        gps: existing?.gps ?? '',
                      );

                      final ok = await _runOp(() async {
                        final api = MikroTikClient.instance;
                        if (isAdd) {
                          final r = await api.command('/ppp/secret/add', {
                            'name': uname,
                            'password': pwd,
                            'service': 'pppoe',
                            'profile': selectedProf,
                            'comment': cmt,
                          });
                          if (!r.ok) throw Exception(r.error);
                        } else {
                          final params = <String, String>{
                            '.id': existing.secretId,
                            'name': uname,
                            'profile': selectedProf,
                            'comment': cmt,
                            if (pwd.isNotEmpty) 'password': pwd,
                          };
                          final r = await api.command('/ppp/secret/set', params);
                          if (!r.ok) throw Exception(r.error);
                        }

                        final metaPatch = <String, dynamic>{
                          'full_name': fullCtrl.text.trim(),
                          'tower': tower,
                          'price': priceCtrl.text.trim(),
                          'expiry': expCtrl.text.trim(),
                          'script_tail': existing?.scriptTail ?? '',
                          'phone': phoneCtrl.text.trim(),
                        };
                        if (!isAdd && uname != oldUsername) {
                          final previousMeta = (await NovaDb.instance.getAllMeta())[oldUsername] ?? <String, dynamic>{};
                          await NovaDb.instance.upsertMeta(uname, {...previousMeta, ...metaPatch});
                          await NovaDb.instance.deleteMeta(oldUsername);
                        } else {
                          await NovaDb.instance.upsertMeta(uname, metaPatch);
                        }
                      });

                      if (ok && mounted) {
                        _hapticHeavy();
                        showNovaToast(context, isAdd ? 'تم إنشاء حساب $uname ✓' : 'تم حفظ تعديلات $uname ✓');
                        await _refresh(silent: true);
                      }
                    },
                  ),
                ],
              ),
            );
          },
        ),
      );
    });
  }

  /* ---- 13. Quick Add Tower ---- */
  void _openAddTowerDialog() {
    final pal = NovaThemeScope.of(context);
    final ctrl = TextEditingController();
    _withPausedSheet(() {
      return showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: pal.cardTop,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(22),
            side: BorderSide(color: _accentPrimary(pal).withAlpha(0x66)),
          ),
          title: Text('إضافة برج جديد', style: TextStyle(color: pal.text, fontWeight: FontWeight.w800)),
          content: TextField(
            controller: ctrl,
            autofocus: true,
            style: TextStyle(color: pal.text),
            decoration: const InputDecoration(labelText: 'اسم البرج / القطاع', hintText: 'مثال: موحسن الشرقي'),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text('إلغاء', style: TextStyle(color: pal.muted))),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: _accentPrimary(pal), foregroundColor: pal.gDark),
              onPressed: () async {
                final name = ctrl.text.trim();
                if (name.isEmpty) return;
                await NovaDb.instance.addTower(name);
                if (ctx.mounted) Navigator.of(ctx).pop();
                if (mounted) {
                  showNovaToast(context, 'تمت إضافة البرج «$name» ✓');
                  await _refresh(silent: true);
                }
              },
              child: const Text('إضافة', style: TextStyle(fontWeight: FontWeight.w800)),
            ),
          ],
        ),
      );
    });
  }

  /* ==================== HELPERS FOR 4-COLOR UI ==================== */

  Color _accentPrimary(NovaPalette pal) => pal.id == NovaThemeId.obsidianGold ? pal.g1 : pal.sky;
  Color _accentDeep(NovaPalette pal) => pal.id == NovaThemeId.obsidianGold ? pal.g3 : pal.blue;

  Color _stateColor(ConnState s, NovaPalette pal) {
    switch (s) {
      case ConnState.online:
        return pal.ok;
      case ConnState.offline:
        return pal.err;
      case ConnState.fresh:
        return pal.warn;
      case ConnState.disabled:
        return pal.muted;
    }
  }

  String _stateLabel(PppoeSubscriber sub) {
    switch (sub.connState) {
      case ConnState.online:
        return 'شغّال';
      case ConnState.offline:
        return sub.droppedSecondsAgo != null ? fmtDropAgoAr(sub.droppedSecondsAgo!) : 'فاصل';
      case ConnState.fresh:
        return 'جديد لم يشتغل';
      case ConnState.disabled:
        return sub.frozenDays > 0 ? 'مجمّد (${sub.frozenDays} ي)' : 'معطّل';
    }
  }

  void _toggleQuickFilter(String key) {
    _hapticLight();
    setState(() {
      _outageUsersFilter = null;
      _filter = _filter == key ? 'all' : key;
    });
  }

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final accentPrimary = _accentPrimary(pal);
    final accentDeep = _accentDeep(pal);
    final animDur = widget.enableLivePolling ? const Duration(milliseconds: 620) : Duration.zero;

    final filtered = _filteredItems();
    final onlineCnt = _items.where((x) => x.connState == ConnState.online).length;
    final offlineCnt = _items.where((x) => x.connState == ConnState.offline).length;
    final freshCnt = _items.where((x) => x.connState == ConnState.fresh).length;
    final disCnt = _items.where((x) => x.connState == ConnState.disabled).length;
    final flapCnt = _items.where((x) => x.flaps >= 3).length;
    final expCnt = _items.where((x) => x.expiryInfo.kind == ExpiryKind.expired || x.expiryInfo.kind == ExpiryKind.soon).length;
    final turboCnt = _items.where((x) => x.turbo != null).length;

    return Scaffold(
      backgroundColor: pal.bg,
      body: Stack(
        fit: StackFit.expand,
        children: [
          NovaBackdrop(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(0, -1.1),
                  radius: 1.0,
                  colors: [accentDeep.withAlpha(0x46), Colors.transparent],
                ),
              ),
              child: SafeArea(
                child: Column(
                  children: [
                    // =========================================================
                    // 1. SLIM EXECUTIVE TOP BAR (Crisp, Balanced, Zero Clutter)
                    // =========================================================
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
                      child: Row(
                        children: [
                          _GlassBtn(
                            icon: _selectMode ? Icons.close_rounded : Icons.arrow_back_rounded,
                            onTap: _selectMode ? () => _toggleSelectMode() : () => Navigator.of(context).pop(),
                          ),
                          const SizedBox(width: 9),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  _selectMode ? 'تم تحديد ${_selectedUsers.length}' : 'البرودباند',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(color: pal.text, fontSize: 18, fontWeight: FontWeight.w800, height: 1.12),
                                ),
                                Text(
                                  _selectMode
                                      ? 'اختر المشتركين لتنفيذ إجراء جماعي'
                                      : 'الإجمالي: ${_items.length}${_towerFilter.isNotEmpty ? ' • برج $_towerFilter' : ''}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(color: pal.muted, fontSize: 10.8, fontWeight: FontWeight.w500),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 6),
                          if (_selectMode)
                            _GlassBtn(
                              icon: _selectedUsers.length == filtered.length ? Icons.deselect_rounded : Icons.select_all_rounded,
                              iconColor: accentPrimary,
                              tooltip: 'تحديد الكل',
                              onTap: () {
                                _hapticLight();
                                setState(() {
                                  if (_selectedUsers.length == filtered.length) {
                                    _selectedUsers.clear();
                                  } else {
                                    _selectedUsers
                                      ..clear()
                                      ..addAll(filtered.map((e) => e.username));
                                  }
                                });
                              },
                            )
                          else ...[
                            _GlassBtn(
                              icon: Icons.checklist_rounded,
                              iconColor: pal.sub,
                              tooltip: 'تحديد متعدد',
                              onTap: () => _toggleSelectMode(),
                            ),
                            const SizedBox(width: 5),
                            _GlassBtn(
                              icon: Icons.account_balance_wallet_outlined,
                              iconColor: pal.g1,
                              tooltip: 'صندوق التحصيل',
                              onTap: () => _withPausedSheet(() => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const BillingScreen()))),
                            ),
                            const SizedBox(width: 5),
                            _GlassBtn(
                              icon: Icons.cell_tower_rounded,
                              iconColor: accentPrimary,
                              tooltip: 'غرفة الأبراج',
                              onTap: () async {
                                await _withPausedSheet(() => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const TowersScreen())));
                                if (mounted) _refresh(silent: true);
                              },
                            ),
                            const SizedBox(width: 5),
                            _GlassBtn(
                              icon: Icons.refresh_rounded,
                              tooltip: 'تحديث',
                              onTap: _loading ? null : () => _refresh(),
                            ),
                            const SizedBox(width: 5),
                            _GlassBtn(
                              icon: Icons.person_add_alt_1_rounded,
                              metallic: true,
                              tooltip: 'مشترك جديد',
                              onTap: () => _openAddEditDialog(),
                            ),
                          ],
                        ],
                      ),
                    ),

                    // =========================================================
                    // 2. SLIM SPECULAR-RIM TELEMETRY STAGE (Compact & High-Contrast)
                    // =========================================================
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 7),
                      child: Container(
                        padding: const EdgeInsets.all(1.1),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(20),
                          gradient: LinearGradient(
                            begin: Alignment.topRight,
                            end: Alignment.bottomLeft,
                            colors: [
                              Colors.white.withAlpha(0x4A),
                              Colors.white.withAlpha(0x0B),
                              accentPrimary.withAlpha(0x78),
                            ],
                          ),
                          boxShadow: [
                            BoxShadow(color: Colors.black.withAlpha(0x72), blurRadius: 20, offset: const Offset(0, 8)),
                          ],
                        ),
                        child: Container(
                          padding: const EdgeInsets.fromLTRB(12, 9, 12, 8),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(19),
                            gradient: LinearGradient(
                              begin: Alignment.topRight,
                              end: Alignment.bottomLeft,
                              colors: [
                                Color.alphaBlend(accentDeep.withAlpha(0x24), pal.cardTop),
                                pal.cardBot,
                              ],
                            ),
                          ),
                          child: Column(
                            children: [
                              // Compact Live Swiss Mini-Arc + Total DL + Peak Hog Pill
                              Row(
                                children: [
                                  ValueListenableBuilder<double>(
                                    valueListenable: _totalDlVN,
                                    builder: (_, bps, __) {
                                      final mbps = bps / 1000000.0;
                                      final ceiling = mbps > 250 ? 500.0 : (mbps > 120 ? 300.0 : 150.0);
                                      final frac = (mbps / ceiling).clamp(0.0, 1.0);
                                      return Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          SizedBox(
                                            width: 44,
                                            height: 36,
                                            child: TweenAnimationBuilder<double>(
                                              tween: Tween<double>(end: frac),
                                              duration: animDur,
                                              curve: Curves.easeOutCubic,
                                              builder: (_, v, __) => CustomPaint(
                                                painter: _MiniArcPainter(
                                                  fraction: v,
                                                  startColor: accentDeep,
                                                  endColor: accentPrimary,
                                                ),
                                                child: Center(
                                                  child: Padding(
                                                    padding: const EdgeInsets.only(top: 5),
                                                    child: Icon(Icons.speed_rounded, color: accentPrimary, size: 14),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              _NumText(
                                                fmtMbps(bps),
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(color: pal.text, fontSize: 16.5, fontWeight: FontWeight.w800, height: 1.1),
                                              ),
                                              Text('السحب الحي', style: TextStyle(color: pal.muted, fontSize: 9.8, fontWeight: FontWeight.w600)),
                                            ],
                                          ),
                                        ],
                                      );
                                    },
                                  ),
                                  const Spacer(),
                                  ValueListenableBuilder<Map<String, LiveSpeed>>(
                                    valueListenable: _speedsVN,
                                    builder: (_, speeds, __) {
                                      PppoeSubscriber? top;
                                      double peak = 0;
                                      for (final sub in _items) {
                                        final value = speeds[sub.username]?.dlBps ?? 0;
                                        if (sub.online && value > peak) {
                                          peak = value;
                                          top = sub;
                                        }
                                      }
                                      if (top == null) {
                                        return Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                                          decoration: BoxDecoration(
                                            color: Colors.white.withAlpha(0x0B),
                                            borderRadius: BorderRadius.circular(99),
                                          ),
                                          child: Text(
                                            turboCnt > 0 ? 'تيربو $turboCnt' : 'بث حي 1ث',
                                            style: TextStyle(color: pal.muted, fontSize: 10.2, fontWeight: FontWeight.w600),
                                          ),
                                        );
                                      }
                                      final topSub = top;
                                      return _TactileWrap(
                                        onTap: () => _openSubscriberSheet(topSub),
                                        child: Container(
                                          constraints: const BoxConstraints(maxWidth: 162),
                                          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                                          decoration: BoxDecoration(
                                            color: accentPrimary.withAlpha(0x1E),
                                            borderRadius: BorderRadius.circular(99),
                                            border: Border.all(color: accentPrimary.withAlpha(0x4C)),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Icon(Icons.trending_up_rounded, color: pal.g1, size: 13),
                                              const SizedBox(width: 4),
                                              Flexible(
                                                child: _NumText(
                                                  '${topSub.username} • ${fmtMbps(peak)}',
                                                  maxLines: 1,
                                                  overflow: TextOverflow.ellipsis,
                                                  style: TextStyle(color: accentPrimary, fontSize: 10.2, fontWeight: FontWeight.w700),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                                ],
                              ),

                              const SizedBox(height: 8),
                              Container(height: 1, color: Colors.white.withAlpha(0x12)),
                              const SizedBox(height: 6),

                              // 4 Slim Interactive Status Counters
                              Row(
                                children: [
                                  _StageCounter(
                                    value: '$onlineCnt',
                                    label: 'شغّال',
                                    color: pal.ok,
                                    active: _filter == 'online',
                                    onTap: () => _toggleQuickFilter('online'),
                                  ),
                                  _stageSep(),
                                  _StageCounter(
                                    value: '$offlineCnt',
                                    label: 'فاصل',
                                    color: pal.err,
                                    active: _filter == 'offline',
                                    onTap: () => _toggleQuickFilter('offline'),
                                  ),
                                  _stageSep(),
                                  _StageCounter(
                                    value: '$freshCnt',
                                    label: 'جديد',
                                    color: pal.warn,
                                    active: _filter == 'fresh',
                                    onTap: () => _toggleQuickFilter('fresh'),
                                  ),
                                  _stageSep(),
                                  _StageCounter(
                                    value: '$disCnt',
                                    label: 'معطّل',
                                    color: pal.muted,
                                    active: _filter == 'disabled',
                                    onTap: () => _toggleQuickFilter('disabled'),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),

                    // =========================================================
                    // 3. COMPACT SEARCH + METALLIC FILTER PILLS + SLIM TOWERS RAIL
                    // =========================================================
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: SizedBox(
                        height: 40,
                        child: Container(
                          decoration: BoxDecoration(
                            color: pal.cardTop.withAlpha(0xE2),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: Colors.white.withAlpha(0x1A)),
                          ),
                          child: TextField(
                            controller: _searchCtrl,
                            onChanged: (v) => setState(() => _search = v),
                            style: TextStyle(color: pal.text, fontSize: 13),
                            decoration: InputDecoration(
                              hintText: 'ابحث بالاسم، اليوزر، الآيبي، الماك أو البرج...',
                              hintStyle: TextStyle(color: pal.muted, fontSize: 12),
                              border: InputBorder.none,
                              enabledBorder: InputBorder.none,
                              focusedBorder: InputBorder.none,
                              filled: false,
                              isDense: true,
                              prefixIcon: Icon(Icons.search_rounded, color: accentPrimary, size: 19),
                              prefixIconConstraints: const BoxConstraints(minWidth: 38, minHeight: 38),
                              suffixIcon: _search.isNotEmpty
                                  ? IconButton(
                                      padding: EdgeInsets.zero,
                                      constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                                      icon: Icon(Icons.close_rounded, color: pal.muted, size: 17),
                                      onPressed: () {
                                        _searchCtrl.clear();
                                        setState(() => _search = '');
                                      },
                                    )
                                  : null,
                              contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 7),

                    // Slim Status Filter Pills (height 30)
                    SizedBox(
                      height: 30,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        children: [
                          _FilterPill('الكل (${_items.length})', _filter == 'all' && _outageUsersFilter == null, () => setState(() { _filter = 'all'; _outageUsersFilter = null; })),
                          _FilterPill('شغّال ($onlineCnt)', _filter == 'online', () => setState(() { _filter = 'online'; _outageUsersFilter = null; }), dot: pal.ok),
                          _FilterPill('فاصل ($offlineCnt)', _filter == 'offline', () => setState(() { _filter = 'offline'; _outageUsersFilter = null; }), dot: pal.err),
                          _FilterPill('جديد ($freshCnt)', _filter == 'fresh', () => setState(() { _filter = 'fresh'; _outageUsersFilter = null; }), dot: pal.warn),
                          if (flapCnt > 0)
                            _FilterPill('متقطّع ($flapCnt)', _filter == 'flapping', () => setState(() { _filter = 'flapping'; _outageUsersFilter = null; }), dot: pal.warn),
                          _FilterPill('معطّل ($disCnt)', _filter == 'disabled', () => setState(() { _filter = 'disabled'; _outageUsersFilter = null; }), dot: pal.muted),
                          _FilterPill('منتهي ($expCnt)', _filter == 'expired', () => setState(() { _filter = 'expired'; _outageUsersFilter = null; }), dot: pal.err),
                          if (turboCnt > 0)
                            _FilterPill('تيربو ($turboCnt)', _filter == 'turbo', () => setState(() { _filter = 'turbo'; _outageUsersFilter = null; }), dot: pal.sky),
                          _FilterPill('أعلى سحب', _filter == 'top', () => setState(() { _filter = 'top'; _outageUsersFilter = null; }), dot: pal.g1),
                        ],
                      ),
                    ),

                    // Slim Towers Rail (height 27)
                    const SizedBox(height: 5),
                    SizedBox(
                      height: 27,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(left: 5),
                            child: _TactileWrap(
                              onTap: _openAddTowerDialog,
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10),
                                decoration: BoxDecoration(
                                  gradient: _metallicGrad(pal),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Center(
                                  child: Text('+ برج', style: TextStyle(color: pal.gDark, fontSize: 10.8, fontWeight: FontWeight.w800)),
                                ),
                              ),
                            ),
                          ),
                          _TowerChip('كل الأبراج', _towerFilter.isEmpty, () => setState(() => _towerFilter = '')),
                          ..._towers.map((t) {
                            final cnt = _items.where((x) => x.tower == t).length;
                            return _TowerChip('$t ($cnt)', _towerFilter == t, () => setState(() => _towerFilter = t));
                          }),
                        ],
                      ),
                    ),

                    // =========================================================
                    // 4. TOWER BLACKOUT RADAR BANNER (Compact)
                    // =========================================================
                    if (_outage != null)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topRight,
                              end: Alignment.bottomLeft,
                              colors: [pal.err.withAlpha(0x36), const Color(0xFF1A0B14)],
                            ),
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: pal.err.withAlpha(0x99), width: 1.1),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(Icons.warning_amber_rounded, color: pal.err, size: 18),
                                  const SizedBox(width: 7),
                                  Expanded(
                                    child: Text(
                                      'اشتباه سقوط ${_outage!.scopeLabel}: فصل ${_outage!.affectedUsers.length} مشتركين معاً (${fmtDropAgoAr(_outage!.agoSeconds)})',
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(color: Colors.white, fontSize: 11.8, fontWeight: FontWeight.w800),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              Row(
                                children: [
                                  Expanded(
                                    child: _PlatBtn(
                                      label: _outageUsersFilter != null ? 'عرض الكل' : 'عرض المتأثرين',
                                      height: 33,
                                      danger: true,
                                      onTap: () => setState(() {
                                        if (_outageUsersFilter != null) {
                                          _outageUsersFilter = null;
                                        } else {
                                          _outageUsersFilter = _outage!.affectedUsers.toSet();
                                        }
                                      }),
                                    ),
                                  ),
                                  const SizedBox(width: 7),
                                  Expanded(
                                    child: _PlatBtn(
                                      label: 'نسخ تنبيه واتساب',
                                      height: 33,
                                      onTap: () async {
                                        final txt = 'تنبيه صيانة: تم رصد انقطاع مفاجئ على ${_outage!.scopeLabel} شمل ${_outage!.affectedUsers.length} مشتركين (${fmtDropAgoAr(_outage!.agoSeconds)}) وجارٍ المتابعة الفنية فوراً.';
                                        await copyToClipboard(txt);
                                        if (mounted) showNovaToast(context, 'تم نسخ تنبيه العطل للواتساب ✓');
                                      },
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),

                    // =========================================================
                    // 5. MAIN SUBSCRIBER LIST (Airy, High-Contrast, 100% Items)
                    // =========================================================
                    Expanded(
                      child: _error.isNotEmpty
                          ? Center(
                              child: Padding(
                                padding: const EdgeInsets.all(20),
                                child: Container(
                                  padding: const EdgeInsets.all(16),
                                  decoration: BoxDecoration(
                                    color: pal.cardTop,
                                    borderRadius: BorderRadius.circular(20),
                                    border: Border.all(color: pal.err.withAlpha(0x77)),
                                  ),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(Icons.cloud_off_rounded, color: pal.err, size: 32),
                                      const SizedBox(height: 8),
                                      Text(_error, style: TextStyle(color: pal.err, fontSize: 12.8), textAlign: TextAlign.center),
                                      const SizedBox(height: 12),
                                      _PlatBtn(label: 'إعادة المحاولة', icon: Icons.refresh_rounded, primary: true, onTap: _refresh),
                                    ],
                                  ),
                                ),
                              ),
                            )
                          : _loading && _items.isEmpty
                              ? Center(child: CircularProgressIndicator(color: accentPrimary))
                              : filtered.isEmpty
                                  ? Center(
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(Icons.people_outline_rounded, color: pal.muted.withAlpha(0x90), size: 38),
                                          const SizedBox(height: 7),
                                          Text('لا يوجد مشتركون مطابقون للفلتر الحالي', style: TextStyle(color: pal.muted, fontSize: 13)),
                                        ],
                                      ),
                                    )
                                  : RefreshIndicator(
                                      color: accentPrimary,
                                      backgroundColor: pal.cardTop,
                                      onRefresh: () => _refresh(),
                                      child: ListView.builder(
                                        controller: _scrollCtrl,
                                        padding: EdgeInsets.fromLTRB(12, 8, 12, _selectMode ? 96 : 24),
                                        itemCount: filtered.length,
                                        itemBuilder: (_, idx) => _buildSubCard(filtered[idx], pal),
                                      ),
                                    ),
                    ),
                  ],
                ),
              ),
            ),
          ),

          // ===================================================================
          // 6. FLOATING MULTI-SELECT BULK ACTION BAR
          // ===================================================================
          if (_selectMode && _selectedUsers.isNotEmpty)
            Positioned(
              left: 14,
              right: 14,
              bottom: 12 + MediaQuery.of(context).padding.bottom,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(22),
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                    decoration: BoxDecoration(
                      color: pal.cardBot.withAlpha(0xEC),
                      borderRadius: BorderRadius.circular(22),
                      border: Border.all(color: accentPrimary.withAlpha(0x55)),
                      boxShadow: const [BoxShadow(color: Color(0xAA000000), blurRadius: 24, offset: Offset(0, 10))],
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: _PlatBtn(
                            label: 'تجديد 30ي',
                            icon: Icons.event_repeat_rounded,
                            height: 40,
                            gradient: const LinearGradient(colors: [Color(0xFF16A36E), Color(0xFF0E6F4E)]),
                            textColor: Colors.white,
                            onTap: _actionBusy ? null : () => _bulkRenewSelected(30),
                          ),
                        ),
                        const SizedBox(width: 7),
                        Expanded(
                          child: _PlatBtn(
                            label: 'قطع الجلسة',
                            icon: Icons.refresh_rounded,
                            height: 40,
                            primary: true,
                            onTap: _actionBusy ? null : _bulkKickSelected,
                          ),
                        ),
                        const SizedBox(width: 7),
                        Expanded(
                          child: _PlatBtn(
                            label: 'تعطيل',
                            icon: Icons.block_rounded,
                            height: 40,
                            danger: true,
                            onTap: _actionBusy ? null : _bulkDisableSelected,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _stageSep() => Container(width: 1, height: 22, color: Colors.white.withAlpha(0x14));

  Widget _buildSubCard(PppoeSubscriber x, NovaPalette pal) {
    final accent = _stateColor(x.connState, pal);
    final accentPrimary = _accentPrimary(pal);
    final selected = _selectedUsers.contains(x.username);

    return Opacity(
      opacity: x.connState == ConnState.disabled ? 0.72 : 1.0,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 7.5),
        child: GestureDetector(
          onLongPress: () => _toggleSelectMode(x.username),
          child: _TactileWrap(
            onTap: _selectMode ? () => _toggleUserSelected(x.username) : () => _openSubscriberSheet(x),
            child: Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topRight,
                  end: Alignment.bottomLeft,
                  colors: [
                    selected ? Color.alphaBlend(accentPrimary.withAlpha(0x22), pal.cardTop) : pal.cardTop,
                    pal.cardBot,
                  ],
                ),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(
                  color: selected
                      ? accentPrimary.withAlpha(0xCC)
                      : (x.justDropped ? pal.err.withAlpha(0xBB) : Colors.white.withAlpha(0x16)),
                  width: (selected || x.justDropped) ? 1.2 : 1,
                ),
                boxShadow: [
                  const BoxShadow(color: Color(0x5A000000), blurRadius: 14, offset: Offset(0, 7)),
                  if (x.justDropped) BoxShadow(color: pal.err.withAlpha(0x26), blurRadius: 14),
                ],
              ),
              clipBehavior: Clip.antiAlias,
              child: Stack(
                children: [
                  // Crisp glowing status edge bar
                  Positioned.directional(
                    textDirection: Directionality.of(context),
                    top: 10,
                    bottom: 10,
                    start: 0,
                    child: Container(
                      width: 3,
                      decoration: BoxDecoration(
                        color: selected ? accentPrimary : accent,
                        borderRadius: const BorderRadius.horizontal(left: Radius.circular(6)),
                        boxShadow: [BoxShadow(color: (selected ? accentPrimary : accent).withAlpha(0xAA), blurRadius: 7)],
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(10, 9.5, 12, 9.5),
                    child: Row(
                      children: [
                        if (_selectMode) ...[
                          Container(
                            width: 22,
                            height: 22,
                            margin: const EdgeInsets.only(left: 9),
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: selected ? accentPrimary : Colors.transparent,
                              border: Border.all(color: selected ? accentPrimary : pal.muted, width: 1.6),
                            ),
                            child: selected ? Icon(Icons.check_rounded, size: 14, color: pal.gDark) : null,
                          ),
                        ],
                        // Subscriber Core Details (Single-Line Name + Clean Micro-Pills)
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Container(
                                    width: 7.5,
                                    height: 7.5,
                                    decoration: BoxDecoration(
                                      color: accent,
                                      shape: BoxShape.circle,
                                      boxShadow: [BoxShadow(color: accent.withAlpha(0xB8), blurRadius: 7)],
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Flexible(
                                    flex: 3,
                                    child: _NumText(
                                      x.username,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(color: pal.text, fontSize: 14.5, fontWeight: FontWeight.w800),
                                    ),
                                  ),
                                  if (x.fullName.isNotEmpty) ...[
                                    const SizedBox(width: 5),
                                    Expanded(
                                      flex: 4,
                                      child: Text(
                                        '• ${x.fullName}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(color: pal.sub, fontSize: 12, fontWeight: FontWeight.w500),
                                      ),
                                    ),
                                  ],
                                  if (x.boundMac.isNotEmpty) ...[
                                    const SizedBox(width: 4),
                                    Icon(Icons.lock_rounded, color: pal.g1, size: 12.5),
                                  ],
                                ],
                              ),
                              const SizedBox(height: 6),
                              Wrap(
                                spacing: 4.5,
                                runSpacing: 4.5,
                                children: [
                                  _MicroPill(text: x.profile, color: accentPrimary, ltr: true),
                                  if (x.connState == ConnState.offline)
                                    _MicroPill(
                                      text: x.droppedSecondsAgo != null ? fmtDropAgoAr(x.droppedSecondsAgo!) : 'فاصل',
                                      color: pal.err,
                                    ),
                                  if (x.connState == ConnState.fresh)
                                    _MicroPill(text: 'جديد لم يشتغل', color: pal.warn),
                                  if (x.connState == ConnState.disabled)
                                    _MicroPill(
                                      text: x.frozenDays > 0 ? 'مجمّد (${x.frozenDays} ي)' : 'معطّل',
                                      icon: x.frozenDays > 0 ? Icons.ac_unit_rounded : Icons.block_rounded,
                                      color: x.frozenDays > 0 ? pal.sky : pal.muted,
                                    ),
                                  if (x.flaps >= 3)
                                    _MicroPill(text: 'متقطّع ×${x.flaps}', icon: Icons.bolt_rounded, color: pal.warn),
                                  if (x.tower.isNotEmpty)
                                    _MicroPill(text: x.tower, icon: Icons.cell_tower_rounded, color: pal.sky),
                                  if (x.price.isNotEmpty)
                                    _MicroPill(text: '${x.price}\$', color: pal.g1, ltr: true),
                                  if (x.turbo != null)
                                    _MicroPill(text: x.turbo!.maxLimit, icon: Icons.bolt_rounded, color: pal.sky, ltr: true),
                                  if (x.expiryInfo.label.isNotEmpty)
                                    _MicroPill(
                                      text: x.expiryInfo.label,
                                      color: x.expiryInfo.kind == ExpiryKind.expired
                                          ? pal.err
                                          : (x.expiryInfo.kind == ExpiryKind.soon ? pal.warn : pal.ok),
                                    ),
                                  if (x.online && x.uptimeShort.isNotEmpty)
                                    _MicroPill(text: x.uptimeShort, icon: Icons.schedule_rounded, color: pal.muted),
                                ],
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),

                        // Compact Live 1s Swiss Speed Ring (Zero list rebuilds)
                        ValueListenableBuilder<Map<String, LiveSpeed>>(
                          valueListenable: _speedsVN,
                          builder: (_, spMap, __) {
                            final sp = spMap[x.username] ?? const LiveSpeed();
                            return GestureDetector(
                              onTap: _selectMode
                                  ? () => _toggleUserSelected(x.username)
                                  : (x.online ? () => _openPingLab(x) : () => _openSubscriberSheet(x)),
                              child: _SpeedRing(
                                online: x.online,
                                speed: sp,
                                assignedLimit: x.turbo?.maxLimit.isNotEmpty == true
                                    ? x.turbo!.maxLimit
                                    : (_profileRateLimits[x.profile] ?? ''),
                              ),
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/* ============================================================================
 * NOVA PLATINUM FLAGSHIP — SLIM PPPoE PRIMITIVES
 * ==========================================================================*/

LinearGradient _metallicGrad(NovaPalette pal) {
  if (pal.id == NovaThemeId.obsidianGold) {
    return LinearGradient(
      begin: Alignment.topRight,
      end: Alignment.bottomLeft,
      colors: [pal.g0, pal.g1, pal.g2, pal.g3],
      stops: const [0.0, 0.35, 0.72, 1.0],
    );
  }
  return const LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [Color(0xFFFFFFFF), Color(0xFFB4C3DC), Color(0xFFEEF4FF), Color(0xFF8A9AB8)],
    stops: [0.0, 0.45, 0.72, 1.0],
  );
}

class _TactileWrap extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  const _TactileWrap({required this.child, this.onTap});

  @override
  State<_TactileWrap> createState() => _TactileWrapState();
}

class _TactileWrapState extends State<_TactileWrap> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    if (widget.onTap == null) return widget.child;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => setState(() => _down = true),
      onTapCancel: () => setState(() => _down = false),
      onTapUp: (_) => setState(() => _down = false),
      onTap: () {
        _hapticLight();
        widget.onTap?.call();
      },
      child: AnimatedScale(
        scale: _down ? 0.966 : 1.0,
        duration: const Duration(milliseconds: 100),
        curve: Curves.easeOutCubic,
        child: widget.child,
      ),
    );
  }
}

class _NumText extends StatelessWidget {
  final String text;
  final TextStyle? style;
  final int? maxLines;
  final TextOverflow? overflow;

  const _NumText(this.text, {this.style, this.maxLines, this.overflow});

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

class _GlassBtn extends StatelessWidget {
  final IconData icon;
  final Color? iconColor;
  final bool metallic;
  final String? tooltip;
  final VoidCallback? onTap;

  const _GlassBtn({
    required this.icon,
    this.iconColor,
    this.metallic = false,
    this.tooltip,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final Widget btn = Opacity(
      opacity: onTap == null ? 0.45 : 1.0,
      child: _TactileWrap(
        onTap: onTap,
        child: Container(
          width: 37,
          height: 37,
          decoration: metallic
              ? BoxDecoration(
                  gradient: _metallicGrad(pal),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.white.withAlpha(0x66), width: 0.8),
                  boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 12, offset: Offset(0, 5))],
                )
              : BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topRight,
                    end: Alignment.bottomLeft,
                    colors: [pal.cardTop, pal.cardBot],
                  ),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.white.withAlpha(0x1A), width: 1),
                  boxShadow: const [BoxShadow(color: Color(0x50000000), blurRadius: 12, offset: Offset(0, 5))],
                ),
          child: Icon(icon, size: 18, color: metallic ? pal.gDark : (iconColor ?? pal.text)),
        ),
      ),
    );
    return tooltip != null ? Tooltip(message: tooltip!, child: btn) : btn;
  }
}

class _MiniArcPainter extends CustomPainter {
  final double fraction;
  final Color startColor;
  final Color endColor;

  const _MiniArcPainter({
    required this.fraction,
    required this.startColor,
    required this.endColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2;
    final cy = size.height * 0.62;
    final r = math.min(size.width * 0.44, size.height * 0.56);
    final rect = Rect.fromCircle(center: Offset(cx, cy), radius: r);
    const startRad = 140.0 * math.pi / 180.0;
    const totalRad = 260.0 * math.pi / 180.0;

    canvas.drawArc(
      rect,
      startRad,
      totalRad,
      false,
      Paint()
        ..color = Colors.white.withAlpha(0x1A)
        ..strokeWidth = 4.2
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round,
    );

    final active = math.max(0.06, fraction) * totalRad;
    final shader = SweepGradient(
      startAngle: startRad,
      endAngle: startRad + totalRad,
      colors: [startColor, endColor, Colors.white],
      stops: const [0.0, 0.72, 1.0],
    ).createShader(rect);

    canvas.drawArc(
      rect,
      startRad,
      active,
      false,
      Paint()
        ..shader = shader
        ..strokeWidth = 7.2
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
    );
    canvas.drawArc(
      rect,
      startRad,
      active,
      false,
      Paint()
        ..shader = shader
        ..strokeWidth = 4.2
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant _MiniArcPainter old) =>
      old.fraction != fraction || old.startColor != startColor || old.endColor != endColor;
}

class _StageCounter extends StatelessWidget {
  final String value;
  final String label;
  final Color color;
  final bool active;
  final VoidCallback onTap;

  const _StageCounter({
    required this.value,
    required this.label,
    required this.color,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    return Expanded(
      child: _TactileWrap(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 3.5, horizontal: 2),
          decoration: BoxDecoration(
            color: active ? color.withAlpha(0x24) : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            border: active ? Border.all(color: color.withAlpha(0x75)) : null,
          ),
          child: Column(
            children: [
              _NumText(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: active ? color : pal.text, fontSize: 15.5, fontWeight: FontWeight.w800, height: 1.12),
              ),
              const SizedBox(height: 1.5),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(width: 5.5, height: 5.5, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: active ? pal.text : pal.muted, fontSize: 10, fontWeight: FontWeight.w600),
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
}

class _MicroPill extends StatelessWidget {
  final String text;
  final IconData? icon;
  final Color color;
  final bool ltr;

  const _MicroPill({required this.text, this.icon, required this.color, this.ltr = false});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
      decoration: BoxDecoration(
        color: color.withAlpha(0x1C),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withAlpha(0x46), width: 0.75),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 10.5, color: color),
            const SizedBox(width: 3),
          ],
          Flexible(
            child: ltr
                ? _NumText(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: color, fontSize: 10, fontWeight: FontWeight.w700))
                : Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: color, fontSize: 10, fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
  }
}

class _FilterPill extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;
  final Color? dot;

  const _FilterPill(this.label, this.active, this.onTap, {this.dot});

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    return Padding(
      padding: const EdgeInsets.only(left: 5),
      child: _TactileWrap(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11),
          decoration: BoxDecoration(
            gradient: active ? _metallicGrad(pal) : null,
            color: active ? null : pal.cardTop.withAlpha(0xDF),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: active ? Colors.white.withAlpha(0x88) : Colors.white.withAlpha(0x1A), width: 0.9),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (dot != null && !active) ...[
                Container(width: 6, height: 6, decoration: BoxDecoration(color: dot, shape: BoxShape.circle)),
                const SizedBox(width: 5),
              ],
              Text(
                label,
                style: TextStyle(
                  color: active ? pal.gDark : pal.text,
                  fontSize: 11.2,
                  fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TowerChip extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _TowerChip(this.label, this.active, this.onTap);

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final accent = pal.id == NovaThemeId.obsidianGold ? pal.g1 : pal.sky;
    return Padding(
      padding: const EdgeInsets.only(left: 5),
      child: _TactileWrap(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: active ? accent.withAlpha(0x28) : Colors.white.withAlpha(0x09),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: active ? accent.withAlpha(0xAA) : Colors.white.withAlpha(0x16), width: 0.9),
          ),
          child: Center(
            child: Text(
              label,
              style: TextStyle(
                color: active ? accent : pal.sub,
                fontSize: 10.6,
                fontWeight: active ? FontWeight.w800 : FontWeight.w600,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PlatinumSheetShell extends StatelessWidget {
  final String? title;
  final String? subtitle;
  final Widget child;

  const _PlatinumSheetShell({this.title, this.subtitle, required this.child});

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final accent = pal.id == NovaThemeId.obsidianGold ? pal.g2 : pal.sky;
    return Container(
      constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.90),
      decoration: BoxDecoration(
        gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [pal.cardTop, pal.cardBot]),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
        border: Border(top: BorderSide(color: accent.withAlpha(0x88), width: 1.2)),
      ),
      padding: EdgeInsets.fromLTRB(16, 10, 16, 18 + MediaQuery.of(context).viewInsets.bottom + MediaQuery.of(context).padding.bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(child: Container(width: 40, height: 3.8, decoration: BoxDecoration(color: Colors.white.withAlpha(0x2C), borderRadius: BorderRadius.circular(99)))),
          if (title != null && title!.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(title!, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 16.5, fontWeight: FontWeight.w800)),
          ],
          if (subtitle != null && subtitle!.isNotEmpty) ...[
            const SizedBox(height: 2.5),
            Text(subtitle!, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.muted, fontSize: 11.6)),
          ],
          const SizedBox(height: 12),
          Flexible(child: SingleChildScrollView(child: child)),
        ],
      ),
    );
  }
}

class _PlatBtn extends StatelessWidget {
  final String label;
  final IconData? icon;
  final bool primary;
  final bool danger;
  final bool ltr;
  final double height;
  final Gradient? gradient;
  final Color? textColor;
  final VoidCallback? onTap;

  const _PlatBtn({
    required this.label,
    this.icon,
    this.primary = false,
    this.danger = false,
    this.ltr = false,
    this.height = 46,
    this.gradient,
    this.textColor,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final grad = gradient ?? (primary ? _metallicGrad(pal) : null);
    final fg = textColor ?? (primary ? pal.gDark : (danger ? pal.err : pal.text));
    return Opacity(
      opacity: onTap == null ? 0.45 : 1.0,
      child: _TactileWrap(
        onTap: onTap,
        child: Container(
          height: height,
          decoration: BoxDecoration(
            gradient: grad,
            color: grad == null ? (danger ? pal.errBg : Colors.white.withAlpha(0x0C)) : null,
            borderRadius: BorderRadius.circular(14),
            border: grad != null
                ? Border.all(color: Colors.white.withAlpha(0x45), width: 0.8)
                : Border.all(color: danger ? pal.err.withAlpha(0x70) : Colors.white.withAlpha(0x1C)),
            boxShadow: grad == null
                ? null
                : [const BoxShadow(color: Color(0x45000000), blurRadius: 14, offset: Offset(0, 5))],
          ),
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (icon != null) ...[Icon(icon, color: fg, size: 17), const SizedBox(width: 6)],
                  Flexible(
                    child: ltr
                        ? _NumText(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: fg, fontSize: 13.2, fontWeight: FontWeight.w800))
                        : Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: fg, fontSize: 13.2, fontWeight: FontWeight.w800)),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SheetStatMini extends StatelessWidget {
  final String label;
  final String value;
  final Color color;
  const _SheetStatMini({required this.label, required this.value, required this.color});

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    return Column(
      children: [
        _NumText(value, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: color, fontSize: 13.5, fontWeight: FontWeight.w800)),
        const SizedBox(height: 1.5),
        Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.muted, fontSize: 9.8)),
      ],
    );
  }
}

double _assignedLimitBps(String raw) {
  if (raw.trim().isEmpty || raw == '0/0') return 0;
  final match = RegExp(r'(\d+(?:\.\d+)?)([KMG]?)', caseSensitive: false).allMatches(raw);
  double maxBps = 0;
  for (final m in match) {
    final n = double.tryParse(m.group(1) ?? '') ?? 0;
    final unit = (m.group(2) ?? '').toUpperCase();
    final multiplier = unit == 'G' ? 1000000000.0 : unit == 'M' ? 1000000.0 : unit == 'K' ? 1000.0 : 1.0;
    maxBps = math.max(maxBps, n * multiplier);
  }
  return maxBps;
}

class _SpeedRing extends StatelessWidget {
  final bool online;
  final LiveSpeed speed;
  final String assignedLimit;

  const _SpeedRing({required this.online, required this.speed, required this.assignedLimit});

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final dl = fmtSpeedParts(speed.dlBps);
    final ul = fmtSpeedParts(speed.ulBps);
    final limitBps = _assignedLimitBps(assignedLimit);
    final pct = online
        ? (limitBps > 0 ? (speed.dlBps / limitBps).clamp(0.05, 1.0) : (speed.dlBps > 0 ? 0.25 : 0.0))
        : 0.0;
    final col = !online
        ? pal.muted.withAlpha(0x55)
        : (speed.dlBps >= 3500000
            ? pal.err
            : (speed.dlBps >= 1500000 ? pal.warn : pal.ok));

    return SizedBox(
      width: 52,
      child: Column(
        children: [
          SizedBox(
            width: 46,
            height: 46,
            child: CustomPaint(
              painter: _RingPainter(pct: pct, color: col),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _NumText(dl.value, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 11.4, fontWeight: FontWeight.w800, height: 1.05)),
                    _NumText(dl.unit, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.muted, fontSize: 7.6, fontWeight: FontWeight.w600)),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 2),
          _NumText(
            '↑ ${ul.value}${ul.unit == 'Mbps' ? 'M' : 'K'}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: pal.sub, fontSize: 8.8, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  final double pct;
  final Color color;
  const _RingPainter({required this.pct, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (size.width / 2) - 4;
    final rect = Rect.fromCircle(center: center, radius: radius);

    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..color = Colors.white.withAlpha(0x16)
        ..strokeWidth = 3.6
        ..style = PaintingStyle.stroke,
    );

    if (pct > 0) {
      final sweep = 2 * math.pi * pct;
      canvas.drawArc(
        rect,
        -math.pi / 2,
        sweep,
        false,
        Paint()
          ..color = color.withAlpha(0x66)
          ..strokeWidth = 6.5
          ..strokeCap = StrokeCap.round
          ..style = PaintingStyle.stroke
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3.5),
      );
      canvas.drawArc(
        rect,
        -math.pi / 2,
        sweep,
        false,
        Paint()
          ..color = color
          ..strokeWidth = 3.6
          ..strokeCap = StrokeCap.round
          ..style = PaintingStyle.stroke,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _RingPainter oldDelegate) =>
      oldDelegate.pct != pct || oldDelegate.color != color;
}

class _SheetTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final Color color;
  final Color deep;
  final VoidCallback? onTap;

  const _SheetTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.color,
    required this.deep,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    return Opacity(
      opacity: onTap == null ? 0.42 : 1.0,
      child: _TactileWrap(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
          decoration: BoxDecoration(
            color: Colors.white.withAlpha(0x09),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: Colors.white.withAlpha(0x16)),
          ),
          child: Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.white.withAlpha(0x20)),
                  gradient: RadialGradient(
                    center: const Alignment(-0.3, -0.8),
                    radius: 1.2,
                    colors: [color.withAlpha(0x45), pal.bg.withAlpha(0xEE)],
                  ),
                  boxShadow: [BoxShadow(color: deep.withAlpha(0x35), blurRadius: 8)],
                ),
                child: Icon(icon, color: color, size: 18),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(title, style: TextStyle(color: pal.text, fontSize: 12, fontWeight: FontWeight.w700), maxLines: 1, overflow: TextOverflow.ellipsis),
                    Text(subtitle, style: TextStyle(color: pal.muted, fontSize: 9.8), maxLines: 1, overflow: TextOverflow.ellipsis),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _UtilBtn extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color accent;
  final VoidCallback onTap;
  final bool enabled;

  const _UtilBtn({
    required this.icon,
    required this.label,
    required this.accent,
    required this.onTap,
    this.enabled = true,
  });

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    return Opacity(
      opacity: enabled ? 1.0 : 0.4,
      child: _TactileWrap(
        onTap: enabled ? onTap : null,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 4),
          decoration: BoxDecoration(
            color: Colors.white.withAlpha(0x09),
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: Colors.white.withAlpha(0x16)),
          ),
          child: Column(
            children: [
              Icon(icon, color: accent, size: 19),
              const SizedBox(height: 3.5),
              Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 10.8, fontWeight: FontWeight.w700)),
            ],
          ),
        ),
      ),
    );
  }
}

class _PingLabModal extends StatefulWidget {
  final PppoeSubscriber subscriber;
  const _PingLabModal({required this.subscriber});

  @override
  State<_PingLabModal> createState() => _PingLabModalState();
}

class _PingLabModalState extends State<_PingLabModal> {
  bool _loading = true;
  int _loss = 0;
  double _avg = 0;
  double _jitter = 0;
  List<double> _samples = [];
  int _recv = 0;

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    setState(() => _loading = true);
    final res = await runRouterPing(widget.subscriber.ip, count: 4, interval: '500ms');
    if (!mounted) return;
    setState(() {
      _loss = res.lossPct;
      _avg = res.avgMs;
      _jitter = res.jitterMs;
      _samples = res.samples;
      _recv = res.recv;
      _loading = false;
    });
  }

  String _f(double v) => v < 10 ? v.toStringAsFixed(1) : v.round().toString();

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final sub = widget.subscriber;
    final blockedIcmp = !_loading && _recv == 0 && sub.online;
    final statusLabel = blockedIcmp
        ? 'متصل فعلياً (الراوتر يحجب ICMP مثل TP-Link)'
        : (_loss > 0 || _avg > 65 || _jitter > 22)
            ? 'غير مستقر / ضعف إشارة'
            : (_avg <= 15 ? 'ممتاز جداً' : 'جيد ومستقر');
    final statusColor = blockedIcmp
        ? pal.sky
        : (_loss > 0 || _avg > 65)
            ? pal.warn
            : pal.ok;

    return _PlatinumSheetShell(
      title: 'مختبر الاستجابة (Ping Lab)',
      subtitle: '${sub.username}  •  ${sub.ip}',
      child: _loading
          ? Padding(
              padding: const EdgeInsets.symmetric(vertical: 26),
              child: Center(child: CircularProgressIndicator(color: pal.sky)),
            )
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(child: _MicroPill(text: statusLabel, color: statusColor)),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 10),
                  decoration: BoxDecoration(
                    color: Colors.white.withAlpha(0x08),
                    borderRadius: BorderRadius.circular(15),
                    border: Border.all(color: Colors.white.withAlpha(0x14)),
                  ),
                  child: Row(
                    children: [
                      Expanded(child: _SheetStatMini(label: 'المتوسط', value: _recv > 0 ? '${_f(_avg)}ms' : '—', color: pal.g1)),
                      Container(width: 1, height: 26, color: Colors.white.withAlpha(0x14)),
                      Expanded(child: _SheetStatMini(label: 'الاهتزاز', value: _recv > 0 ? '${_f(_jitter)}ms' : '—', color: pal.sky)),
                      Container(width: 1, height: 26, color: Colors.white.withAlpha(0x14)),
                      Expanded(child: _SheetStatMini(label: 'الفقدان', value: '$_loss%', color: _loss > 0 ? pal.err : pal.ok)),
                    ],
                  ),
                ),
                if (_samples.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 6,
                    runSpacing: 6,
                    children: _samples.map((e) => _MicroPill(text: '${_f(e)}ms', color: e <= 45 ? pal.ok : pal.warn, ltr: true)).toList(),
                  ),
                ],
                const SizedBox(height: 14),
                _PlatBtn(label: 'إعادة الفحص', icon: Icons.refresh_rounded, primary: true, onTap: _run),
              ],
            ),
    );
  }
}
