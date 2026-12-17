import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../../core/mikrotik/mikrotik_client.dart';
import '../../core/storage/nova_db.dart';
import '../../core/theme/nova_theme.dart';
import '../../core/utils/router_parsers.dart';
import '../billing/billing_screen.dart';
import '../towers/towers_screen.dart';
import 'pppoe_models.dart';
import 'proof_card_sheet.dart';

const String _kTurboTag = 'NOVA_PPP_TURBO:';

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
  final ValueNotifier<Map<String, LiveSpeed>> _speedsVN = ValueNotifier({});
  final ValueNotifier<double> _totalDlVN = ValueNotifier(0);

  List<PppoeSubscriber> _items = [];
  List<String> _profiles = [];
  List<String> _towers = [];
  OutageAlert? _outage;

  String _search = '';
  String _filter = 'all'; // all | online | offline | fresh | flapping | disabled | expired | turbo | top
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
      // Do not mark all users offline when RouterOS cannot provide active sessions.
      if (!actRes.ok) {
        if (mounted) {
          setState(() {
            _error = 'تعذرت قراءة الجلسات النشطة؛ احتفظنا بآخر حالات موثوقة. ${actRes.error}';
            _loading = false;
          });
        }
        return;
      }

      // 3. Profiles, Clock, Simple Queues (Turbo), Logs (Flapping)
      final profRes = await api.command('/ppp/profile/print', {'.proplist': 'name'}, const Duration(seconds: 15));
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
      final towersList = towerSet.toList()..sort();
      final outage = _detectMassOutage(list);

      if (!mounted) return;
      setState(() {
        _items = list;
        _profiles = profiles;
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

  /* ==================== ACTIONS & SHEETS ==================== */

  void _openSubscriberSheet(PppoeSubscriber sub) {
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
    final color = _stateColor(sub.connState);
    final label = _stateLabel(sub);
    final sp = _speedsVN.value[sub.username] ?? const LiveSpeed();

    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF151D30), Color(0xFF080B13)],
        ),
        borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
        border: Border(top: BorderSide(color: NovaColors.gold, width: 2)),
      ),
      padding: EdgeInsets.fromLTRB(16, 12, 16, 22 + MediaQuery.of(ctx).padding.bottom),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 44,
                height: 4,
                decoration: BoxDecoration(color: NovaColors.borderGold, borderRadius: BorderRadius.circular(99)),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(sub.displayTitle, style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w900)),
                      const SizedBox(height: 4),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          NovaTag(text: sub.username, color: NovaColors.goldLight, bgColor: NovaColors.goldBg, ltr: true),
                          NovaTag(text: sub.profile, color: NovaColors.sky, bgColor: NovaColors.skyBg, ltr: true),
                          if (sub.ip.isNotEmpty) NovaTag(text: sub.ip, ltr: true),
                          if (sub.tower.isNotEmpty) NovaTag(text: '📡 ${sub.tower}', color: NovaColors.sky, bgColor: NovaColors.skyBg),
                        ],
                      ),
                    ],
                  ),
                ),
                NovaTag(text: label, color: color, bgColor: color.withAlpha(36)),
              ],
            ),
            const SizedBox(height: 14),

            // Primary Action 1: Payment / Free-Days Extension
            NovaGoldButton(
              label: 'تسجيل الدفع / التمديد',
              icon: Icons.payments_rounded,
              gradient: NovaColors.okGradient,
              textColor: const Color(0xFF031B0D),
              onPressed: () {
                Navigator.of(ctx).pop();
                _openPaymentDialog(sub);
              },
            ),
            const SizedBox(height: 9),
            NovaGhostButton(label: 'سجل دفعات المشترك وإيصالاته', icon: Icons.receipt_long_rounded, color: NovaColors.goldLight, borderColor: NovaColors.borderGold, onPressed: () { Navigator.of(ctx).pop(); _openPaymentHistory(sub); }),
            const SizedBox(height: 9),

            // Primary Action 2: Proof of Innocence Card + Neighbor Alibi
            NovaGoldButton(
              label: 'بطاقة إثبات البراءة + مقارنة الجيران',
              icon: Icons.verified_user_rounded,
              onPressed: () {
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
            const SizedBox(height: 14),

            const Text('التحكم السريع', style: TextStyle(color: NovaColors.goldLight, fontSize: 12.5, fontWeight: FontWeight.w900)),
            const SizedBox(height: 8),
            GridView.count(
              crossAxisCount: 2,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
              childAspectRatio: 2.35,
              children: [
                _SheetTile(
                  icon: Icons.flash_on_rounded,
                  title: 'Turbo Boost',
                  subtitle: sub.turbo != null ? 'نشط: ${sub.turbo!.maxLimit}' : 'رفع سرعة مؤقت',
                  color: sub.turbo != null ? NovaColors.sky : NovaColors.goldLight,
                  onTap: () {
                    Navigator.of(ctx).pop();
                    _openTurboDialog(sub);
                  },
                ),
                _SheetTile(
                  icon: Icons.inventory_2_outlined,
                  title: 'تغيير الباقة',
                  subtitle: sub.profile,
                  color: NovaColors.goldLight,
                  onTap: () {
                    Navigator.of(ctx).pop();
                    _openChangeProfileDialog(sub);
                  },
                ),
                _SheetTile(
                  icon: Icons.network_ping_rounded,
                  title: 'مختبر البنج',
                  subtitle: sub.online ? 'Ping + Jitter' : 'غير متصل',
                  color: NovaColors.sky,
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
                  color: sub.disabled ? NovaColors.online : NovaColors.offline,
                  onTap: () {
                    Navigator.of(ctx).pop();
                    _openCutDisableDialog(sub);
                  },
                ),
                _SheetTile(
                  icon: sub.boundMac.isNotEmpty ? Icons.lock_open_rounded : Icons.lock_rounded,
                  title: sub.boundMac.isNotEmpty ? 'فك قفل الماك' : 'قفل على الماك',
                  subtitle: sub.boundMac.isNotEmpty ? sub.boundMac : (sub.mac.isNotEmpty ? sub.mac : 'لا يوجد MAC'),
                  color: NovaColors.goldLight,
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
                  color: NovaColors.sky,
                  onTap: () {
                    Navigator.of(ctx).pop();
                    _toggleFreeze(sub);
                  },
                ),
              ],
            ),

            const SizedBox(height: 14),
            const Text('أدوات الفني', style: TextStyle(color: NovaColors.goldLight, fontSize: 12.5, fontWeight: FontWeight.w900)),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: _UtilBtn(
                    icon: Icons.public_rounded,
                    label: 'الراوتر',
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
                    onTap: () {
                      Navigator.of(ctx).pop();
                      _sendWhatsAppReminder(sub);
                    },
                  ),
                ),
              ],
            ),

            const SizedBox(height: 12),
            NovaGhostButton(
              label: 'حذف الحساب نهائياً',
              icon: Icons.delete_forever_rounded,
              color: const Color(0xFFFCA5A5),
              borderColor: const Color(0x66EF4444),
              onPressed: () {
                Navigator.of(ctx).pop();
                _confirmDeleteAccount(sub);
              },
            ),
          ],
        ),
      ),
    );
  }

  /* ---- Subscriber payment history and direct receipt ---- */
  void _openPaymentHistory(PppoeSubscriber sub) {
    _withPausedSheet(() async {
      final payments = await NovaDb.instance.getPayments(username: sub.username, limit: 8);
      if (!mounted) return;
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (ctx) => Container(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * .78),
          decoration: const BoxDecoration(
            color: Color(0xFF0C101B),
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
            border: Border(top: BorderSide(color: NovaColors.gold, width: 2)),
          ),
          padding: EdgeInsets.fromLTRB(16, 16, 16, 22 + MediaQuery.of(ctx).padding.bottom),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('سجل دفعات ${sub.displayTitle}', style: const TextStyle(color: NovaColors.goldLight, fontSize: 16, fontWeight: FontWeight.w900)),
            const SizedBox(height: 10),
            if (payments.isEmpty)
              const Padding(padding: EdgeInsets.all(24), child: Text('لا توجد دفعات محفوظة لهذا المشترك بعد.', textAlign: TextAlign.center, style: TextStyle(color: NovaColors.muted)))
            else
              Flexible(child: ListView.separated(
                shrinkWrap: true,
                itemCount: payments.length,
                separatorBuilder: (_, __) => const Divider(color: NovaColors.border),
                itemBuilder: (_, i) {
                  final payment = payments[i];
                  final receipt = [
                    'NOVA — إيصال دفع',
                    'المشترك: ${payment.fullName}',
                    'الحساب: ${payment.username}',
                    'المبلغ: ${payment.amount.toStringAsFixed(payment.amount % 1 == 0 ? 0 : 2)} \$',
                    if (payment.days > 0) 'التمديد: ${payment.days} يوم',
                    if (payment.newExpiry.isNotEmpty) 'الانتهاء: ${payment.newExpiry}',
                    'العملية: ${payment.kind == 'renew' ? 'دفع وتمديد' : 'تسجيل دفع'}',
                    'التاريخ: ${payment.createdAt}',
                  ].join('\n');
                  return ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('${payment.amount.toStringAsFixed(payment.amount % 1 == 0 ? 0 : 2)} \$', style: const TextStyle(color: NovaColors.online, fontWeight: FontWeight.w900)),
                    subtitle: Text('${payment.createdAt} • ${payment.days > 0 ? '+${payment.days} يوم' : 'دفع فقط'}', style: const TextStyle(color: NovaColors.muted, fontSize: 11)),
                    trailing: Wrap(spacing: 2, children: [
                      IconButton(tooltip: 'نسخ الإيصال', icon: const Icon(Icons.copy_rounded, color: NovaColors.goldLight, size: 19), onPressed: () async { await copyToClipboard(receipt); if (ctx.mounted) showNovaToast(ctx, 'تم نسخ الإيصال'); }),
                      IconButton(tooltip: 'إرسال واتساب', icon: const Icon(Icons.chat_rounded, color: NovaColors.online, size: 20), onPressed: sub.phone.trim().isEmpty ? null : () async { final phone = sub.phone.replaceAll(RegExp(r'[^0-9]'), ''); await openExternalUrl('https://wa.me/$phone?text=${Uri.encodeComponent(receipt)}'); }),
                    ]),
                  );
                },
              )),
            const SizedBox(height: 8),
            NovaGhostButton(label: 'إغلاق', icon: Icons.close_rounded, onPressed: () => Navigator.of(ctx).pop()),
          ]),
        ),
      );
    });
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
            final days = int.tryParse(daysCtrl.text.trim()) ?? 0;
            final previewExpiry = days > 0 ? addDaysIso(sub.expiry, days, fromToday: fromToday) : sub.expiry;

            return Container(
              decoration: const BoxDecoration(
                color: Color(0xFF0C101B),
                borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
                border: Border(top: BorderSide(color: NovaColors.gold, width: 2)),
              ),
              padding: EdgeInsets.fromLTRB(16, 14, 16, 22 + MediaQuery.of(ctx).viewInsets.bottom),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'تسجيل الدفع — ${sub.displayTitle}',
                            style: const TextStyle(color: NovaColors.goldLight, fontSize: 16, fontWeight: FontWeight.w900),
                          ),
                        ),
                        NovaIconButton(icon: Icons.close_rounded, onTap: () => Navigator.of(ctx).pop()),
                      ],
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: amtCtrl,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(
                        labelText: 'المبلغ المستلم (\$)',
                        prefixIcon: Icon(Icons.attach_money_rounded, color: NovaColors.online),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: daysCtrl,
                      keyboardType: TextInputType.number,
                      onChanged: (_) => setS(() {}),
                      decoration: const InputDecoration(
                        labelText: 'عدد أيام التمديد (0 = تسجيل دفع فقط)',
                        prefixIcon: Icon(Icons.calendar_today_rounded, color: NovaColors.gold),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [0, 7, 15, 30, 60].map((d) {
                        final active = days == d;
                        return InkWell(
                          onTap: () => setS(() => daysCtrl.text = d.toString()),
                          borderRadius: BorderRadius.circular(10),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                            decoration: BoxDecoration(
                              gradient: active ? NovaColors.goldGradient : null,
                              color: active ? null : const Color(0xFF141B2B),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: active ? NovaColors.goldLight : NovaColors.borderStrong),
                            ),
                            child: Text(
                              d == 0 ? '0 (دفع فقط)' : '$d يوم',
                              style: TextStyle(
                                color: active ? const Color(0xFF090C12) : NovaColors.text,
                                fontSize: 12,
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
                            child: NovaGhostButton(
                              label: 'فوق الانتهاء الحالي',
                              height: 38,
                              color: !fromToday ? NovaColors.goldLight : NovaColors.muted,
                              borderColor: !fromToday ? NovaColors.gold : NovaColors.border,
                              onPressed: () => setS(() => fromToday = false),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: NovaGhostButton(
                              label: 'من اليوم',
                              height: 38,
                              color: fromToday ? NovaColors.goldLight : NovaColors.muted,
                              borderColor: fromToday ? NovaColors.gold : NovaColors.border,
                              onPressed: () => setS(() => fromToday = true),
                            ),
                          ),
                        ],
                      ),
                    ],

                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.all(11),
                      decoration: BoxDecoration(
                        color: const Color(0xFF121826),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: NovaColors.borderGold),
                      ),
                      child: Text(
                        days <= 0
                            ? 'سيُحفظ الدفع في الصندوق فقط — لن يتغير تاريخ الانتهاء أو تعليق الراوتر.'
                            : 'تاريخ الانتهاء الجديد: $previewExpiry (+$days يوم)',
                        style: const TextStyle(color: NovaColors.goldLight, fontSize: 12.5, fontWeight: FontWeight.w800),
                      ),
                    ),

                    if (sub.disabled) ...[
                      const SizedBox(height: 6),
                      CheckboxListTile(
                        value: enableIfDisabled,
                        onChanged: (v) => setS(() => enableIfDisabled = v ?? false),
                        activeColor: NovaColors.gold,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('تفعيل الحساب المعطّل تلقائياً', style: TextStyle(color: NovaColors.text, fontSize: 13)),
                      ),
                    ],

                    const SizedBox(height: 14),
                    NovaGoldButton(
                      label: days <= 0 ? 'تأكيد تسجيل الدفع' : 'تأكيد الدفع والتمديد',
                      icon: Icons.check_circle_rounded,
                      gradient: NovaColors.okGradient,
                      textColor: const Color(0xFF031B0D),
                      onPressed: () async {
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
              ),
            );
          },
        ),
      );
    });
  }

  /* ---- 2. Ping Lab (with TP-Link ICMP awareness) ---- */
  void _openPingLab(PppoeSubscriber sub) {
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
        backgroundColor: Colors.transparent,
        builder: (ctx) => Container(
          decoration: const BoxDecoration(
            color: Color(0xFF0C101B),
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
            border: Border(top: BorderSide(color: NovaColors.gold, width: 2)),
          ),
          padding: EdgeInsets.fromLTRB(16, 16, 16, 22 + MediaQuery.of(ctx).padding.bottom),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('⚡ Turbo Boost — ${sub.username}', style: const TextStyle(color: NovaColors.goldLight, fontSize: 16, fontWeight: FontWeight.w900)),
              const SizedBox(height: 4),
              LtrText('Target: ${sub.ip}/32', style: const TextStyle(color: NovaColors.muted, fontSize: 12)),
              const SizedBox(height: 14),
              GridView.count(
                crossAxisCount: 2,
                shrinkWrap: true,
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
                childAspectRatio: 2.8,
                children: ['4M/4M', '8M/8M', '15M/15M', '30M/30M'].map((lim) {
                  return NovaGoldButton(
                    label: lim,
                    height: 44,
                    onPressed: () {
                      Navigator.of(ctx).pop();
                      _applyTurbo(sub, lim);
                    },
                  );
                }).toList(),
              ),
              if (sub.turbo != null) ...[
                const SizedBox(height: 10),
                NovaGoldButton(
                  label: 'إيقاف Turbo Boost',
                  gradient: NovaColors.dangerGradient,
                  textColor: Colors.white,
                  onPressed: () {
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
      showNovaToast(context, maxLimit.isNotEmpty ? 'تم تفعيل Turbo Boost ($maxLimit) ⚡' : 'تم إيقاف Turbo Boost ✓');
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
        backgroundColor: Colors.transparent,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setS) => Container(
            decoration: const BoxDecoration(
              color: Color(0xFF0C101B),
              borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
              border: Border(top: BorderSide(color: NovaColors.gold, width: 2)),
            ),
            padding: EdgeInsets.fromLTRB(16, 16, 16, 22 + MediaQuery.of(ctx).padding.bottom),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('تغيير باقة ${sub.username}', style: const TextStyle(color: NovaColors.goldLight, fontSize: 16, fontWeight: FontWeight.w900)),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  value: selected,
                  dropdownColor: NovaColors.surface2,
                  decoration: const InputDecoration(labelText: 'الباقة الجديدة'),
                  items: allProfs.map((p) => DropdownMenuItem(value: p, child: LtrText(p))).toList(),
                  onChanged: (v) {
                    if (v != null) setS(() => selected = v);
                  },
                ),
                const SizedBox(height: 14),
                NovaGoldButton(
                  label: 'حفظ وإعادة ربط الجلسة فوراً',
                  onPressed: () async {
                    Navigator.of(ctx).pop();
                    final ok = await _runOp(() async {
                      final r = await MikroTikClient.instance.command('/ppp/secret/set', {'.id': sub.secretId, 'profile': selected});
                      if (!r.ok) throw Exception(r.error);
                      if (sub.activeId.isNotEmpty) {
                        await MikroTikClient.instance.command('/ppp/active/remove', {'.id': sub.activeId});
                      }
                    });
                    if (ok && mounted) {
                      showNovaToast(context, 'تم تغيير الباقة إلى $selected ✓');
                      await _refresh(silent: true);
                    }
                  },
                ),
                const SizedBox(height: 8),
                NovaGhostButton(
                  label: 'حفظ بدون قطع الجلسة',
                  onPressed: () async {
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
          ),
        ),
      );
    });
  }

  /* ---- 5. Kick / Disable / Enable ---- */
  void _openCutDisableDialog(PppoeSubscriber sub) {
    _withPausedSheet(() {
      return showModalBottomSheet<void>(
        context: context,
        backgroundColor: Colors.transparent,
        builder: (ctx) => Container(
          decoration: const BoxDecoration(
            color: Color(0xFF0C101B),
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
            border: Border(top: BorderSide(color: NovaColors.gold, width: 2)),
          ),
          padding: EdgeInsets.fromLTRB(16, 16, 16, 22 + MediaQuery.of(ctx).padding.bottom),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('إدارة اتصال ${sub.username}', style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w900)),
              const SizedBox(height: 14),
              if (sub.online) ...[
                NovaGoldButton(
                  label: 'قطع الجلسة الحالية فقط',
                  icon: Icons.refresh_rounded,
                  onPressed: () async {
                    Navigator.of(ctx).pop();
                    final ok = await _runOp(() async {
                      final r = await MikroTikClient.instance.command('/ppp/active/remove', {'.id': sub.activeId});
                      if (!r.ok) throw Exception(r.error);
                    });
                    if (ok && mounted) {
                      showNovaToast(context, 'تم قطع جلسة ${sub.username} ✓');
                      await _refresh(silent: true);
                    }
                  },
                ),
                const SizedBox(height: 8),
              ],
              if (sub.disabled)
                NovaGoldButton(
                  label: 'تفعيل الحساب الآن',
                  icon: Icons.check_circle_rounded,
                  gradient: NovaColors.okGradient,
                  textColor: const Color(0xFF031B0D),
                  onPressed: () async {
                    Navigator.of(ctx).pop();
                    final ok = await _runOp(() async {
                      final r = await MikroTikClient.instance.command('/ppp/secret/set', {'.id': sub.secretId, 'disabled': 'no'});
                      if (!r.ok) throw Exception(r.error);
                    });
                    if (ok && mounted) {
                      showNovaToast(context, 'تم تفعيل حساب ${sub.username} ✓');
                      await _refresh(silent: true);
                    }
                  },
                )
              else
                NovaGoldButton(
                  label: 'تعطيل الحساب وقطع الاتصال',
                  icon: Icons.block_rounded,
                  gradient: NovaColors.dangerGradient,
                  textColor: Colors.white,
                  onPressed: () async {
                    Navigator.of(ctx).pop();
                    final ok = await _runOp(() async {
                      final r = await MikroTikClient.instance.command('/ppp/secret/set', {'.id': sub.secretId, 'disabled': 'yes'});
                      if (!r.ok) throw Exception(r.error);
                      if (sub.activeId.isNotEmpty) {
                        await MikroTikClient.instance.command('/ppp/active/remove', {'.id': sub.activeId});
                      }
                    });
                    if (ok && mounted) {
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
      showNovaToast(context, locking ? 'تم قفل الحساب على الماك $targetMac 🔒' : 'تم فك قفل الماك 🔓');
      await _refresh(silent: true);
    }
  }

  /* ---- 7. Smart Freeze / Unfreeze ---- */
  Future<void> _toggleFreeze(PppoeSubscriber sub) async {
    if (sub.frozenDays > 0) {
      // Unfreeze and restore saved days from today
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
        showNovaToast(context, 'تم فك التجميد وتمديد ${sub.frozenDays} يوماً حتى $newExp 🔥');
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
        showNovaToast(context, 'تم تجميد الاشتراك وحفظ $rem يوماً ❄️');
        await _refresh(silent: true);
      }
    }
  }

  /* ---- 8. Safe Delete Account ---- */
  void _confirmDeleteAccount(PppoeSubscriber sub) {
    _withPausedSheet(() {
      return showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF101624),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: const BorderSide(color: NovaColors.offline, width: 1.4),
          ),
          title: const Text('حذف الحساب نهائياً', style: TextStyle(color: Color(0xFFFCA5A5), fontWeight: FontWeight.w900)),
          content: Text(
            'سيتم طرد الجلسة وحذف الحساب "${sub.username}" (${sub.displayTitle}) من الراوتر نهائياً.\nملاحظة: دفعاته السابقة ستبقى محفوظة في صندوق التحصيل.',
            style: const TextStyle(color: NovaColors.textSub, fontSize: 13.5, height: 1.5),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('إلغاء', style: TextStyle(color: NovaColors.muted, fontWeight: FontWeight.w800)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: NovaColors.offline, foregroundColor: Colors.white),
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
                  showNovaToast(context, 'تم حذف حساب ${sub.username} نهائياً ✓');
                  await _refresh(silent: true);
                }
              },
              child: const Text('حذف نهائي', style: TextStyle(fontWeight: FontWeight.w900)),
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
        builder: (ctx) => Container(
          decoration: const BoxDecoration(
            color: Color(0xFF0C101B),
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
            border: Border(top: BorderSide(color: NovaColors.gold, width: 2)),
          ),
          padding: EdgeInsets.fromLTRB(16, 16, 16, 22 + MediaQuery.of(ctx).viewInsets.bottom),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('راوتر المشترك', style: TextStyle(color: NovaColors.goldLight, fontSize: 16.5, fontWeight: FontWeight.w900)),
                const SizedBox(height: 12),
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
                      child: NovaGoldButton(
                        label: 'فتح بالمتصفح',
                        icon: Icons.open_in_browser_rounded,
                        onPressed: () async {
                          final rawP = portCtrl.text.replaceAll(RegExp(r'[^0-9]'), '');
                          final pNum = int.tryParse(rawP);
                          final port = (pNum != null && pNum >= 1 && pNum <= 65535) ? pNum.toString() : '80';
                          await NovaDb.instance.upsertMeta(sub.username, {'router_port': port});
                          final url = 'http://${sub.ip}${port == '80' ? '' : ':$port'}';
                          Navigator.of(ctx).pop();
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
                      child: NovaGhostButton(
                        label: 'نسخ IP',
                        icon: Icons.copy_rounded,
                        onPressed: () async {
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
        builder: (ctx) => Container(
          decoration: const BoxDecoration(
            color: Color(0xFF0C101B),
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
            border: Border(top: BorderSide(color: NovaColors.gold, width: 2)),
          ),
          padding: EdgeInsets.fromLTRB(16, 16, 16, 22 + MediaQuery.of(ctx).viewInsets.bottom),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('موقع GPS — ${sub.username}', style: const TextStyle(color: NovaColors.goldLight, fontSize: 16, fontWeight: FontWeight.w900)),
                const SizedBox(height: 12),
                Directionality(
                  textDirection: TextDirection.ltr,
                  child: TextField(
                    controller: gpsCtrl,
                    decoration: const InputDecoration(labelText: 'الإحداثيات (Lat,Lng)', hintText: '35.3358,40.1408'),
                  ),
                ),
                const SizedBox(height: 12),
                NovaGoldButton(
                  label: 'حفظ الموقع',
                  icon: Icons.save_rounded,
                  onPressed: () async {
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
                  NovaGhostButton(
                    label: 'فتح في خرائط جوجل',
                    icon: Icons.map_rounded,
                    color: NovaColors.sky,
                    onPressed: () async {
                      final url = 'https://maps.google.com/?q=${Uri.encodeComponent(sub.gps)}';
                      Navigator.of(ctx).pop();
                      await openExternalUrl(url);
                    },
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    });
  }

  /* ---- 11. WhatsApp Reminder ---- */
  Future<void> _sendWhatsAppReminder(PppoeSubscriber sub) async {
    final msg = [
      '👋 مرحباً ${sub.displayTitle}',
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
    final macCtrl = TextEditingController(text: existing?.boundMac ?? '');

    final profList = _profiles.isNotEmpty ? _profiles : [existing?.profile ?? 'default'];
    String selectedProf = profList.contains(existing?.profile) ? existing!.profile : profList.first;

    _withPausedSheet(() {
      return showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setS) => Container(
            decoration: const BoxDecoration(
              color: Color(0xFF0C101B),
              borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
              border: Border(top: BorderSide(color: NovaColors.gold, width: 2)),
            ),
            padding: EdgeInsets.fromLTRB(16, 14, 16, 22 + MediaQuery.of(ctx).viewInsets.bottom),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          isAdd ? 'إضافة مشترك جديد' : 'تعديل الحساب (${existing.username})',
                          style: const TextStyle(color: NovaColors.goldLight, fontSize: 16, fontWeight: FontWeight.w900),
                        ),
                      ),
                      NovaIconButton(icon: Icons.close_rounded, onTap: () => Navigator.of(ctx).pop()),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (isAdd) ...[
                    Directionality(
                      textDirection: TextDirection.ltr,
                      child: TextField(
                        controller: userCtrl,
                        decoration: const InputDecoration(labelText: 'PPPoE Username', hintText: 'AHMAD'),
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  Row(
                    children: [
                      Expanded(
                        child: Directionality(
                          textDirection: TextDirection.ltr,
                          child: TextField(
                            controller: passCtrl,
                            decoration: const InputDecoration(labelText: 'كلمة المرور'),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: selectedProf,
                          dropdownColor: NovaColors.surface2,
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
                    decoration: const InputDecoration(labelText: 'الاسم الكامل للمشترك', hintText: 'مثال: أحمد محمد'),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: towerCtrl,
                          decoration: const InputDecoration(labelText: 'البرج / القطاع', hintText: 'موحسن'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: priceCtrl,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: const InputDecoration(labelText: 'السعر (\$)'),
                        ),
                      ),
                    ],
                  ),
                  if (_towers.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    SizedBox(
                      height: 32,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: _towers.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 6),
                        itemBuilder: (_, i) => InkWell(
                          onTap: () => setS(() => towerCtrl.text = _towers[i]),
                          child: NovaTag(text: '📡 ${_towers[i]}', color: NovaColors.sky, bgColor: NovaColors.skyBg),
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
                            keyboardType: TextInputType.phone,
                            decoration: const InputDecoration(labelText: 'واتساب', hintText: '9639...'),
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (!isAdd) ...[
                    const SizedBox(height: 10),
                    Directionality(
                      textDirection: TextDirection.ltr,
                      child: TextField(
                        controller: macCtrl,
                        decoration: InputDecoration(labelText: 'ربط الماك (Caller-ID)', hintText: existing.mac),
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  NovaGoldButton(
                    label: 'حفظ على الراوتر',
                    icon: Icons.check_rounded,
                    onPressed: () async {
                      final uname = isAdd ? userCtrl.text.trim() : existing.username;
                      final pwd = passCtrl.text.trim();
                      if (uname.isEmpty || (isAdd && pwd.isEmpty)) {
                        showNovaToast(ctx, 'أدخل اسم المستخدم وكلمة المرور', error: true);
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
                            'profile': selectedProf,
                            'caller-id': macCtrl.text.trim().toUpperCase(),
                            'comment': cmt,
                            if (pwd.isNotEmpty) 'password': pwd,
                          };
                          final r = await api.command('/ppp/secret/set', params);
                          if (!r.ok) throw Exception(r.error);
                        }

                        await NovaDb.instance.upsertMeta(uname, {
                          'full_name': fullCtrl.text.trim(),
                          'tower': tower,
                          'price': priceCtrl.text.trim(),
                          'expiry': expCtrl.text.trim(),
                          'script_tail': existing?.scriptTail ?? '',
                          'phone': phoneCtrl.text.trim(),
                        });
                      });

                      if (ok && mounted) {
                        showNovaToast(context, isAdd ? 'تم إنشاء حساب $uname ✓' : 'تم حفظ تعديلات $uname ✓');
                        await _refresh(silent: true);
                      }
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    });
  }

  /* ---- 13. Quick Add Tower ---- */
  void _openAddTowerDialog() {
    final ctrl = TextEditingController();
    _withPausedSheet(() {
      return showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF101624),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: const BorderSide(color: NovaColors.borderGold),
          ),
          title: const Text('إضافة برج جديد', style: TextStyle(color: NovaColors.goldLight, fontWeight: FontWeight.w900)),
          content: TextField(
            controller: ctrl,
            autofocus: true,
            decoration: const InputDecoration(labelText: 'اسم البرج / القطاع', hintText: 'مثال: موحسن الشرقي'),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('إلغاء', style: TextStyle(color: NovaColors.muted))),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: NovaColors.gold, foregroundColor: const Color(0xFF090C12)),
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
              child: const Text('إضافة', style: TextStyle(fontWeight: FontWeight.w900)),
            ),
          ],
        ),
      );
    });
  }

  /* ==================== HELPERS FOR 4-COLOR UI ==================== */

  Color _stateColor(ConnState s) {
    switch (s) {
      case ConnState.online:
        return NovaColors.online;
      case ConnState.offline:
        return NovaColors.offline;
      case ConnState.fresh:
        return NovaColors.fresh;
      case ConnState.disabled:
        return NovaColors.disabled;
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

  @override
  Widget build(BuildContext context) {
    final filtered = _filteredItems();
    final onlineCnt = _items.where((x) => x.connState == ConnState.online).length;
    final offlineCnt = _items.where((x) => x.connState == ConnState.offline).length;
    final freshCnt = _items.where((x) => x.connState == ConnState.fresh).length;
    final disCnt = _items.where((x) => x.connState == ConnState.disabled).length;
    final flapCnt = _items.where((x) => x.flaps >= 3).length;
    final expCnt = _items.where((x) => x.expiryInfo.kind == ExpiryKind.expired || x.expiryInfo.kind == ExpiryKind.soon).length;
    final turboCnt = _items.where((x) => x.turbo != null).length;

    return Scaffold(
      backgroundColor: NovaColors.bg,
      body: NovaScaffoldBg(
        child: SafeArea(
          child: Column(
            children: [
              // Sticky Luxury Top Header
              Container(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                decoration: const BoxDecoration(
                  color: Color(0xEB05070C),
                  border: Border(bottom: BorderSide(color: Color(0x33D4AF37))),
                ),
                child: Column(
                  children: [
                    // Row 1: Title & Action Buttons
                    Row(
                      children: [
                        NovaIconButton(icon: Icons.arrow_back_rounded, onTap: () => Navigator.of(context).pop()),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('البرودباند', style: TextStyle(color: NovaColors.goldLight, fontSize: 19, fontWeight: FontWeight.w900)),
                              Text(
                                'الإجمالي: ${_items.length}${_towerFilter.isNotEmpty ? ' • برج $_towerFilter' : ''}',
                                style: const TextStyle(color: NovaColors.muted, fontSize: 11.5, fontWeight: FontWeight.w700),
                              ),
                            ],
                          ),
                        ),
                        NovaIconButton(
                          icon: Icons.account_balance_wallet_rounded,
                          color: NovaColors.goldLight,
                          tooltip: 'صندوق التحصيل',
                          onTap: () => _withPausedSheet(() => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const BillingScreen()))),
                        ),
                        const SizedBox(width: 6),
                        NovaIconButton(
                          icon: Icons.cell_tower_rounded,
                          color: NovaColors.sky,
                          tooltip: 'غرفة الأبراج',
                          onTap: () async {
                            await _withPausedSheet(() => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const TowersScreen())));
                            if (mounted) _refresh(silent: true);
                          },
                        ),
                        const SizedBox(width: 6),
                        NovaIconButton(
                          icon: Icons.person_add_alt_1_rounded,
                          gold: true,
                          tooltip: 'مشترك جديد',
                          onTap: () => _openAddEditDialog(),
                        ),
                        const SizedBox(width: 6),
                        NovaIconButton(
                          icon: Icons.refresh_rounded,
                          onTap: _loading ? null : () => _refresh(),
                          tooltip: 'تحديث',
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),

                    // Row 2: 4 Clean Stat Boxes (Number stacked above label — NEVER overlaps!)
                    Row(
                      children: [
                        Expanded(child: _TopMiniStat(value: '$onlineCnt', label: 'شغّال', color: NovaColors.online)),
                        const SizedBox(width: 6),
                        Expanded(child: _TopMiniStat(value: '$offlineCnt', label: 'فاصل', color: NovaColors.offline)),
                        const SizedBox(width: 6),
                        Expanded(child: _TopMiniStat(value: '$freshCnt', label: 'جديد', color: NovaColors.fresh)),
                        const SizedBox(width: 6),
                        Expanded(
                          child: ValueListenableBuilder<double>(
                            valueListenable: _totalDlVN,
                            builder: (_, bps, __) => _TopMiniStat(
                              value: fmtMbps(bps),
                              label: 'السحب الحي',
                              color: NovaColors.goldLight,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 9),

                    // Row 3: Search Bar
                    TextField(
                      controller: _searchCtrl,
                      onChanged: (v) => setState(() => _search = v),
                      decoration: InputDecoration(
                        hintText: 'ابحث بالاسم، اليوزر، الآيبي، الماك أو البرج...',
                        prefixIcon: const Icon(Icons.search_rounded, color: NovaColors.gold),
                        suffixIcon: _search.isNotEmpty
                            ? IconButton(
                                icon: const Icon(Icons.clear_rounded, color: NovaColors.muted, size: 19),
                                onPressed: () {
                                  _searchCtrl.clear();
                                  setState(() => _search = '');
                                },
                              )
                            : null,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      ),
                    ),
                    const SizedBox(height: 8),

                    // Row 4: Status Filter Pills
                    SizedBox(
                      height: 36,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        children: [
                          _FilterPill('الكل (${_items.length})', _filter == 'all' && _outageUsersFilter == null, () => setState(() { _filter = 'all'; _outageUsersFilter = null; })),
                          _FilterPill('شغّال ($onlineCnt)', _filter == 'online', () => setState(() { _filter = 'online'; _outageUsersFilter = null; }), dot: NovaColors.online),
                          _FilterPill('فاصل ($offlineCnt)', _filter == 'offline', () => setState(() { _filter = 'offline'; _outageUsersFilter = null; }), dot: NovaColors.offline),
                          _FilterPill('جديد ($freshCnt)', _filter == 'fresh', () => setState(() { _filter = 'fresh'; _outageUsersFilter = null; }), dot: NovaColors.fresh),
                          if (flapCnt > 0)
                            _FilterPill('⚡ متقطّع ($flapCnt)', _filter == 'flapping', () => setState(() { _filter = 'flapping'; _outageUsersFilter = null; }), dot: NovaColors.warn),
                          _FilterPill('معطّل ($disCnt)', _filter == 'disabled', () => setState(() { _filter = 'disabled'; _outageUsersFilter = null; }), dot: NovaColors.disabled),
                          _FilterPill('منتهي ($expCnt)', _filter == 'expired', () => setState(() { _filter = 'expired'; _outageUsersFilter = null; })),
                          if (turboCnt > 0)
                            _FilterPill('⚡ Turbo ($turboCnt)', _filter == 'turbo', () => setState(() { _filter = 'turbo'; _outageUsersFilter = null; }), dot: NovaColors.sky),
                          _FilterPill('أعلى سحب', _filter == 'top', () => setState(() { _filter = 'top'; _outageUsersFilter = null; })),
                        ],
                      ),
                    ),

                    // Row 5: Towers Strip + "+ برج" Button
                    const SizedBox(height: 6),
                    SizedBox(
                      height: 33,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(left: 6),
                            child: InkWell(
                              onTap: _openAddTowerDialog,
                              borderRadius: BorderRadius.circular(999),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 12),
                                decoration: BoxDecoration(
                                  gradient: NovaColors.goldGradient,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: const Center(
                                  child: Text('+ برج', style: TextStyle(color: Color(0xFF090C12), fontSize: 12, fontWeight: FontWeight.w900)),
                                ),
                              ),
                            ),
                          ),
                          _TowerChip('كل الأبراج', _towerFilter.isEmpty, () => setState(() => _towerFilter = '')),
                          ..._towers.map((t) {
                            final cnt = _items.where((x) => x.tower == t).length;
                            return _TowerChip('📡 $t ($cnt)', _towerFilter == t, () => setState(() => _towerFilter = t));
                          }),
                        ],
                      ),
                    ),
                  ],
                ),
              ),

              // Tower Blackout Radar Banner (only when mass drop is detected)
              if (_outage != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(colors: [Color(0x45EF4444), Color(0x227F1D1D)]),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: NovaColors.offline, width: 1.4),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.warning_rounded, color: Color(0xFFFCA5A5), size: 20),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                '🚨 اشتباه سقوط ${_outage!.scopeLabel}: فصل ${_outage!.affectedUsers.length} مشتركين معاً (${fmtDropAgoAr(_outage!.agoSeconds)})',
                                style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w900),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: NovaGhostButton(
                                label: _outageUsersFilter != null ? 'عرض الكل' : 'عرض المتأثرين',
                                height: 34,
                                color: Colors.white,
                                borderColor: NovaColors.offline,
                                onPressed: () => setState(() {
                                  if (_outageUsersFilter != null) {
                                    _outageUsersFilter = null;
                                  } else {
                                    _outageUsersFilter = _outage!.affectedUsers.toSet();
                                  }
                                }),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: NovaGhostButton(
                                label: 'نسخ تنبيه واتساب',
                                height: 34,
                                color: NovaColors.goldLight,
                                borderColor: NovaColors.borderGold,
                                onPressed: () async {
                                  final txt = '⚠️ تنبيه صيانة: تم رصد انقطاع مفاجئ على ${_outage!.scopeLabel} شمل ${_outage!.affectedUsers.length} مشتركين (${fmtDropAgoAr(_outage!.agoSeconds)}) وجارٍ المتابعة الفنية فوراً.';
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

              // Main Subscriber List (ALL items — NO "Show more" button!)
              Expanded(
                child: _error.isNotEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(20),
                          child: NovaCard(
                            borderColor: NovaColors.offline,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(_error, style: const TextStyle(color: Color(0xFFFCA5A5)), textAlign: TextAlign.center),
                                const SizedBox(height: 12),
                                NovaGoldButton(label: 'إعادة المحاولة', onPressed: _refresh),
                              ],
                            ),
                          ),
                        ),
                      )
                    : _loading && _items.isEmpty
                        ? const Center(child: CircularProgressIndicator(color: NovaColors.goldLight))
                        : filtered.isEmpty
                            ? const Center(
                                child: Text('لا يوجد مشتركون مطابقون للفلتر الحالي', style: TextStyle(color: NovaColors.muted, fontSize: 14)),
                              )
                            : RefreshIndicator(
                                color: NovaColors.goldLight,
                                backgroundColor: NovaColors.surface2,
                                onRefresh: () => _refresh(),
                                child: ListView.builder(
                                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 26),
                                  itemCount: filtered.length,
                                  itemBuilder: (_, idx) => _buildSubCard(filtered[idx]),
                                ),
                              ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSubCard(PppoeSubscriber x) {
    final accent = _stateColor(x.connState);
    return Opacity(
      opacity: x.connState == ConnState.disabled ? 0.78 : 1.0,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 9),
        child: NovaCard(
          accentStripe: accent,
          borderColor: x.justDropped ? NovaColors.offline : NovaColors.border,
          padding: const EdgeInsets.fromLTRB(10, 12, 12, 12),
          onTap: () => _openSubscriberSheet(x),
          child: Row(
            children: [
              // Main info
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 9,
                          height: 9,
                          decoration: BoxDecoration(
                            color: accent,
                            shape: BoxShape.circle,
                            boxShadow: [BoxShadow(color: accent.withAlpha(170), blurRadius: 8)],
                          ),
                        ),
                        const SizedBox(width: 7),
                        LtrText(
                          x.username,
                          style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w900),
                        ),
                        if (x.fullName.isNotEmpty) ...[
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              '• ${x.fullName}',
                              style: const TextStyle(color: Color(0xFFE2E8F0), fontSize: 13.5, fontWeight: FontWeight.w700),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 7),
                    Wrap(
                      spacing: 5,
                      runSpacing: 5,
                      children: [
                        NovaTag(text: x.profile, color: NovaColors.goldLight, bgColor: NovaColors.goldBg, ltr: true),
                        if (x.connState == ConnState.offline)
                          NovaTag(
                            text: x.droppedSecondsAgo != null ? fmtDropAgoAr(x.droppedSecondsAgo!) : 'فاصل',
                            color: const Color(0xFFFCA5A5),
                            bgColor: NovaColors.offlineBg,
                          ),
                        if (x.connState == ConnState.fresh)
                          const NovaTag(text: '✨ جديد — لم يشتغل', color: NovaColors.fresh, bgColor: NovaColors.freshBg),
                        if (x.connState == ConnState.disabled)
                          NovaTag(
                            text: x.frozenDays > 0 ? '❄️ مجمّد (${x.frozenDays} ي)' : '⛔ معطّل',
                            color: x.frozenDays > 0 ? NovaColors.sky : const Color(0xFFCBD5E1),
                            bgColor: x.frozenDays > 0 ? NovaColors.skyBg : NovaColors.disabledBg,
                          ),
                        if (x.flaps >= 3)
                          NovaTag(text: '⚡ متقطّع ×${x.flaps}', color: NovaColors.warn, bgColor: NovaColors.warnBg),
                        if (x.tower.isNotEmpty)
                          NovaTag(text: '📡 ${x.tower}', color: NovaColors.sky, bgColor: NovaColors.skyBg),
                        if (x.price.isNotEmpty)
                          NovaTag(text: '${x.price}\$', ltr: true),
                        if (x.turbo != null)
                          NovaTag(text: '⚡ ${x.turbo!.maxLimit}', color: NovaColors.sky, bgColor: NovaColors.skyBg, ltr: true),
                        if (x.expiryInfo.label.isNotEmpty)
                          NovaTag(
                            text: x.expiryInfo.label,
                            color: x.expiryInfo.kind == ExpiryKind.expired
                                ? const Color(0xFFFCA5A5)
                                : (x.expiryInfo.kind == ExpiryKind.soon ? NovaColors.warn : const Color(0xFF86EFAC)),
                            bgColor: x.expiryInfo.kind == ExpiryKind.expired
                                ? NovaColors.offlineBg
                                : (x.expiryInfo.kind == ExpiryKind.soon ? NovaColors.warnBg : NovaColors.onlineBg),
                          ),
                        if (x.online && x.uptimeShort.isNotEmpty)
                          NovaTag(text: '⏱ ${x.uptimeShort}'),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),

              // Live 1s Circular Speed Gauge (listens ONLY to ValueNotifier)
              ValueListenableBuilder<Map<String, LiveSpeed>>(
                valueListenable: _speedsVN,
                builder: (_, spMap, __) {
                  final sp = spMap[x.username] ?? const LiveSpeed();
                  return GestureDetector(
                    onTap: x.online ? () => _openPingLab(x) : () => _openSubscriberSheet(x),
                    child: RepaintBoundary(child: _SpeedRing(online: x.online, speed: sp)),
                  );
                },
              ),
              const SizedBox(width: 6),
              Container(
                width: 34,
                height: 40,
                decoration: BoxDecoration(
                  color: const Color(0xFF141B2B),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: NovaColors.borderStrong),
                ),
                child: const Icon(Icons.more_vert_rounded, color: NovaColors.textSub, size: 19),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TopMiniStat extends StatelessWidget {
  final String value;
  final String label;
  final Color color;

  const _TopMiniStat({required this.value, required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 4),
      decoration: BoxDecoration(
        gradient: NovaColors.cardGradient,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: NovaColors.border),
      ),
      child: Column(
        children: [
          LtrText(value, style: TextStyle(color: color, fontSize: 16.5, fontWeight: FontWeight.w900), maxLines: 1, overflow: TextOverflow.ellipsis),
          const SizedBox(height: 2),
          Text(label, style: const TextStyle(color: NovaColors.textSub, fontSize: 10.5, fontWeight: FontWeight.w700), maxLines: 1, overflow: TextOverflow.ellipsis),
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
    return Padding(
      padding: const EdgeInsets.only(left: 6),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 13),
          decoration: BoxDecoration(
            gradient: active ? NovaColors.goldGradient : null,
            color: active ? null : const Color(0xFF141B2B),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: active ? NovaColors.goldLight : NovaColors.borderStrong),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (dot != null && !active) ...[
                Container(width: 7, height: 7, decoration: BoxDecoration(color: dot, shape: BoxShape.circle)),
                const SizedBox(width: 6),
              ],
              Text(
                label,
                style: TextStyle(
                  color: active ? const Color(0xFF090C12) : NovaColors.text,
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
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
    return Padding(
      padding: const EdgeInsets.only(left: 6),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: active ? NovaColors.sky : const Color(0x1838BDF8),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: active ? const Color(0xFF7DD3FC) : const Color(0x4538BDF8)),
          ),
          child: Center(
            child: Text(
              label,
              style: TextStyle(
                color: active ? const Color(0xFF061522) : const Color(0xFF93C5FD),
                fontSize: 11.5,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SpeedRing extends StatelessWidget {
  final bool online;
  final LiveSpeed speed;

  const _SpeedRing({required this.online, required this.speed});

  @override
  Widget build(BuildContext context) {
    final dl = fmtSpeedParts(speed.dlBps);
    final ul = fmtSpeedParts(speed.ulBps);
    final pct = online ? (speed.dlBps / 6000000.0).clamp(0.06, 1.0) : 0.0;
    final col = !online
        ? const Color(0xFF334155)
        : (speed.dlBps >= 3500000
            ? NovaColors.offline
            : (speed.dlBps >= 1500000 ? NovaColors.warn : NovaColors.online));

    return SizedBox(
      width: 58,
      child: Column(
        children: [
          SizedBox(
            width: 52,
            height: 52,
            child: CustomPaint(
              painter: _RingPainter(pct: pct, color: col),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    LtrText(dl.value, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w900)),
                    LtrText(dl.unit, style: const TextStyle(color: NovaColors.muted, fontSize: 8, fontWeight: FontWeight.w700)),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 2),
          LtrText(
            '↑ ${ul.value}${ul.unit == 'Mbps' ? 'M' : 'K'}',
            style: const TextStyle(color: NovaColors.textSub, fontSize: 9.5, fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  final double pct;
  final Color color;
  _RingPainter({required this.pct, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (size.width / 2) - 4;
    final track = Paint()
      ..color = const Color(0x1CFFFFFF)
      ..strokeWidth = 4.4
      ..style = PaintingStyle.stroke;
    canvas.drawCircle(center, radius, track);

    if (pct > 0) {
      final arc = Paint()
        ..color = color
        ..strokeWidth = 4.4
        ..strokeCap = StrokeCap.round
        ..style = PaintingStyle.stroke;
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        -math.pi / 2,
        2 * math.pi * pct,
        false,
        arc,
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
  final VoidCallback? onTap;

  const _SheetTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.color,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: onTap == null ? 0.45 : 1.0,
      child: NovaCard(
        onTap: onTap,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        radius: 14,
        borderColor: color.withAlpha(75),
        child: Row(
          children: [
            Icon(icon, color: color, size: 22),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(title, style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w900), maxLines: 1, overflow: TextOverflow.ellipsis),
                  Text(subtitle, style: const TextStyle(color: NovaColors.muted, fontSize: 10.5), maxLines: 1, overflow: TextOverflow.ellipsis),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _UtilBtn extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool enabled;

  const _UtilBtn({
    required this.icon,
    required this.label,
    required this.onTap,
    this.enabled = true,
  });

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: enabled ? 1.0 : 0.4,
      child: NovaCard(
        onTap: enabled ? onTap : null,
        padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 4),
        radius: 13,
        borderColor: NovaColors.borderStrong,
        child: Column(
          children: [
            Icon(icon, color: NovaColors.goldLight, size: 20),
            const SizedBox(height: 4),
            Text(label, style: const TextStyle(color: NovaColors.text, fontSize: 11.5, fontWeight: FontWeight.w800)),
          ],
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
    final sub = widget.subscriber;
    final blockedIcmp = !_loading && _recv == 0 && sub.online;
    final statusLabel = blockedIcmp
        ? 'متصل فعلياً (الراوتر يحجب ICMP مثل TP-Link)'
        : (_loss > 0 || _avg > 65 || _jitter > 22)
            ? 'غير مستقر / ضعف إشارة'
            : (_avg <= 15 ? 'ممتاز جداً' : 'جيد ومستقر');
    final statusColor = blockedIcmp
        ? NovaColors.sky
        : (_loss > 0 || _avg > 65)
            ? NovaColors.warn
            : NovaColors.online;

    return Container(
      decoration: const BoxDecoration(
        color: Color(0xFF0C101B),
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(top: BorderSide(color: NovaColors.gold, width: 2)),
      ),
      padding: EdgeInsets.fromLTRB(16, 16, 16, 22 + MediaQuery.of(context).padding.bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('مختبر الاستجابة (Ping Lab)', style: TextStyle(color: NovaColors.goldLight, fontSize: 16, fontWeight: FontWeight.w900)),
                    LtrText('${sub.username}  •  ${sub.ip}', style: const TextStyle(color: NovaColors.muted, fontSize: 12)),
                  ],
                ),
              ),
              NovaIconButton(icon: Icons.close_rounded, onTap: () => Navigator.of(context).pop()),
            ],
          ),
          const SizedBox(height: 14),
          if (_loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 26),
              child: Center(child: CircularProgressIndicator(color: NovaColors.goldLight)),
            )
          else ...[
            Center(child: NovaTag(text: statusLabel, color: statusColor, bgColor: statusColor.withAlpha(32))),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(child: _TopMiniStat(value: _recv > 0 ? '${_f(_avg)}ms' : '—', label: 'المتوسط', color: NovaColors.goldLight)),
                const SizedBox(width: 8),
                Expanded(child: _TopMiniStat(value: _recv > 0 ? '${_f(_jitter)}ms' : '—', label: 'الاهتزاز', color: NovaColors.sky)),
                const SizedBox(width: 8),
                Expanded(child: _TopMiniStat(value: '$_loss%', label: 'الفقدان', color: _loss > 0 ? NovaColors.offline : NovaColors.online)),
              ],
            ),
            if (_samples.isNotEmpty) ...[
              const SizedBox(height: 10),
              Center(
                child: LtrText(
                  _samples.map((e) => '${_f(e)}ms').join('  •  '),
                  style: const TextStyle(color: NovaColors.textSub, fontSize: 12),
                ),
              ),
            ],
            const SizedBox(height: 14),
            NovaGoldButton(label: 'إعادة الفحص', icon: Icons.refresh_rounded, onPressed: _run),
          ],
        ],
      ),
    );
  }
}
,
                    if (payment.days > 0) 'التمديد: ${payment.days} يوم',
                    if (payment.newExpiry.isNotEmpty) 'الانتهاء: ${payment.newExpiry}',
                    'العملية: ${payment.kind == 'renew' ? 'دفع وتمديد' : 'تسجيل دفع'}',
                    'التاريخ: ${payment.createdAt}',
                  ].join('\n');
                  return ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('${payment.amount.toStringAsFixed(payment.amount % 1 == 0 ? 0 : 2)} $', style: const TextStyle(color: NovaColors.online, fontWeight: FontWeight.w900)),
                    subtitle: Text('${payment.createdAt} • ${payment.days > 0 ? '+${payment.days} يوم' : 'دفع فقط'}', style: const TextStyle(color: NovaColors.muted, fontSize: 11)),
                    trailing: Wrap(spacing: 2, children: [
                      IconButton(tooltip: 'نسخ الإيصال', icon: const Icon(Icons.copy_rounded, color: NovaColors.goldLight, size: 19), onPressed: () async { await copyToClipboard(receipt); if (ctx.mounted) showNovaToast(ctx, 'تم نسخ الإيصال'); }),
                      IconButton(tooltip: 'إرسال واتساب', icon: const Icon(Icons.chat_rounded, color: NovaColors.online, size: 20), onPressed: sub.phone.trim().isEmpty ? null : () async { final phone = sub.phone.replaceAll(RegExp(r'[^0-9]'), ''); await openExternalUrl('https://wa.me/$phone?text=${Uri.encodeComponent(receipt)}'); }),
                    ]),
                  );
                },
              )),
            const SizedBox(height: 8),
            NovaGhostButton(label: 'إغلاق', icon: Icons.close_rounded, onPressed: () => Navigator.of(ctx).pop()),
          ]),
        ),
      );
    });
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
            final days = int.tryParse(daysCtrl.text.trim()) ?? 0;
            final previewExpiry = days > 0 ? addDaysIso(sub.expiry, days, fromToday: fromToday) : sub.expiry;

            return Container(
              decoration: const BoxDecoration(
                color: Color(0xFF0C101B),
                borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
                border: Border(top: BorderSide(color: NovaColors.gold, width: 2)),
              ),
              padding: EdgeInsets.fromLTRB(16, 14, 16, 22 + MediaQuery.of(ctx).viewInsets.bottom),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'تسجيل الدفع — ${sub.displayTitle}',
                            style: const TextStyle(color: NovaColors.goldLight, fontSize: 16, fontWeight: FontWeight.w900),
                          ),
                        ),
                        NovaIconButton(icon: Icons.close_rounded, onTap: () => Navigator.of(ctx).pop()),
                      ],
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: amtCtrl,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(
                        labelText: 'المبلغ المستلم (\$)',
                        prefixIcon: Icon(Icons.attach_money_rounded, color: NovaColors.online),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: daysCtrl,
                      keyboardType: TextInputType.number,
                      onChanged: (_) => setS(() {}),
                      decoration: const InputDecoration(
                        labelText: 'عدد أيام التمديد (0 = تسجيل دفع فقط)',
                        prefixIcon: Icon(Icons.calendar_today_rounded, color: NovaColors.gold),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [0, 7, 15, 30, 60].map((d) {
                        final active = days == d;
                        return InkWell(
                          onTap: () => setS(() => daysCtrl.text = d.toString()),
                          borderRadius: BorderRadius.circular(10),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                            decoration: BoxDecoration(
                              gradient: active ? NovaColors.goldGradient : null,
                              color: active ? null : const Color(0xFF141B2B),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: active ? NovaColors.goldLight : NovaColors.borderStrong),
                            ),
                            child: Text(
                              d == 0 ? '0 (دفع فقط)' : '$d يوم',
                              style: TextStyle(
                                color: active ? const Color(0xFF090C12) : NovaColors.text,
                                fontSize: 12,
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
                            child: NovaGhostButton(
                              label: 'فوق الانتهاء الحالي',
                              height: 38,
                              color: !fromToday ? NovaColors.goldLight : NovaColors.muted,
                              borderColor: !fromToday ? NovaColors.gold : NovaColors.border,
                              onPressed: () => setS(() => fromToday = false),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: NovaGhostButton(
                              label: 'من اليوم',
                              height: 38,
                              color: fromToday ? NovaColors.goldLight : NovaColors.muted,
                              borderColor: fromToday ? NovaColors.gold : NovaColors.border,
                              onPressed: () => setS(() => fromToday = true),
                            ),
                          ),
                        ],
                      ),
                    ],

                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.all(11),
                      decoration: BoxDecoration(
                        color: const Color(0xFF121826),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: NovaColors.borderGold),
                      ),
                      child: Text(
                        days <= 0
                            ? 'سيُحفظ الدفع في الصندوق فقط — لن يتغير تاريخ الانتهاء أو تعليق الراوتر.'
                            : 'تاريخ الانتهاء الجديد: $previewExpiry (+$days يوم)',
                        style: const TextStyle(color: NovaColors.goldLight, fontSize: 12.5, fontWeight: FontWeight.w800),
                      ),
                    ),

                    if (sub.disabled) ...[
                      const SizedBox(height: 6),
                      CheckboxListTile(
                        value: enableIfDisabled,
                        onChanged: (v) => setS(() => enableIfDisabled = v ?? false),
                        activeColor: NovaColors.gold,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('تفعيل الحساب المعطّل تلقائياً', style: TextStyle(color: NovaColors.text, fontSize: 13)),
                      ),
                    ],

                    const SizedBox(height: 14),
                    NovaGoldButton(
                      label: days <= 0 ? 'تأكيد تسجيل الدفع' : 'تأكيد الدفع والتمديد',
                      icon: Icons.check_circle_rounded,
                      gradient: NovaColors.okGradient,
                      textColor: const Color(0xFF031B0D),
                      onPressed: () async {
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
              ),
            );
          },
        ),
      );
    });
  }

  /* ---- 2. Ping Lab (with TP-Link ICMP awareness) ---- */
  void _openPingLab(PppoeSubscriber sub) {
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
        backgroundColor: Colors.transparent,
        builder: (ctx) => Container(
          decoration: const BoxDecoration(
            color: Color(0xFF0C101B),
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
            border: Border(top: BorderSide(color: NovaColors.gold, width: 2)),
          ),
          padding: EdgeInsets.fromLTRB(16, 16, 16, 22 + MediaQuery.of(ctx).padding.bottom),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('⚡ Turbo Boost — ${sub.username}', style: const TextStyle(color: NovaColors.goldLight, fontSize: 16, fontWeight: FontWeight.w900)),
              const SizedBox(height: 4),
              LtrText('Target: ${sub.ip}/32', style: const TextStyle(color: NovaColors.muted, fontSize: 12)),
              const SizedBox(height: 14),
              GridView.count(
                crossAxisCount: 2,
                shrinkWrap: true,
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
                childAspectRatio: 2.8,
                children: ['4M/4M', '8M/8M', '15M/15M', '30M/30M'].map((lim) {
                  return NovaGoldButton(
                    label: lim,
                    height: 44,
                    onPressed: () {
                      Navigator.of(ctx).pop();
                      _applyTurbo(sub, lim);
                    },
                  );
                }).toList(),
              ),
              if (sub.turbo != null) ...[
                const SizedBox(height: 10),
                NovaGoldButton(
                  label: 'إيقاف Turbo Boost',
                  gradient: NovaColors.dangerGradient,
                  textColor: Colors.white,
                  onPressed: () {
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
      showNovaToast(context, maxLimit.isNotEmpty ? 'تم تفعيل Turbo Boost ($maxLimit) ⚡' : 'تم إيقاف Turbo Boost ✓');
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
        backgroundColor: Colors.transparent,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setS) => Container(
            decoration: const BoxDecoration(
              color: Color(0xFF0C101B),
              borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
              border: Border(top: BorderSide(color: NovaColors.gold, width: 2)),
            ),
            padding: EdgeInsets.fromLTRB(16, 16, 16, 22 + MediaQuery.of(ctx).padding.bottom),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('تغيير باقة ${sub.username}', style: const TextStyle(color: NovaColors.goldLight, fontSize: 16, fontWeight: FontWeight.w900)),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  value: selected,
                  dropdownColor: NovaColors.surface2,
                  decoration: const InputDecoration(labelText: 'الباقة الجديدة'),
                  items: allProfs.map((p) => DropdownMenuItem(value: p, child: LtrText(p))).toList(),
                  onChanged: (v) {
                    if (v != null) setS(() => selected = v);
                  },
                ),
                const SizedBox(height: 14),
                NovaGoldButton(
                  label: 'حفظ وإعادة ربط الجلسة فوراً',
                  onPressed: () async {
                    Navigator.of(ctx).pop();
                    final ok = await _runOp(() async {
                      final r = await MikroTikClient.instance.command('/ppp/secret/set', {'.id': sub.secretId, 'profile': selected});
                      if (!r.ok) throw Exception(r.error);
                      if (sub.activeId.isNotEmpty) {
                        await MikroTikClient.instance.command('/ppp/active/remove', {'.id': sub.activeId});
                      }
                    });
                    if (ok && mounted) {
                      showNovaToast(context, 'تم تغيير الباقة إلى $selected ✓');
                      await _refresh(silent: true);
                    }
                  },
                ),
                const SizedBox(height: 8),
                NovaGhostButton(
                  label: 'حفظ بدون قطع الجلسة',
                  onPressed: () async {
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
          ),
        ),
      );
    });
  }

  /* ---- 5. Kick / Disable / Enable ---- */
  void _openCutDisableDialog(PppoeSubscriber sub) {
    _withPausedSheet(() {
      return showModalBottomSheet<void>(
        context: context,
        backgroundColor: Colors.transparent,
        builder: (ctx) => Container(
          decoration: const BoxDecoration(
            color: Color(0xFF0C101B),
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
            border: Border(top: BorderSide(color: NovaColors.gold, width: 2)),
          ),
          padding: EdgeInsets.fromLTRB(16, 16, 16, 22 + MediaQuery.of(ctx).padding.bottom),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('إدارة اتصال ${sub.username}', style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w900)),
              const SizedBox(height: 14),
              if (sub.online) ...[
                NovaGoldButton(
                  label: 'قطع الجلسة الحالية فقط',
                  icon: Icons.refresh_rounded,
                  onPressed: () async {
                    Navigator.of(ctx).pop();
                    final ok = await _runOp(() async {
                      final r = await MikroTikClient.instance.command('/ppp/active/remove', {'.id': sub.activeId});
                      if (!r.ok) throw Exception(r.error);
                    });
                    if (ok && mounted) {
                      showNovaToast(context, 'تم قطع جلسة ${sub.username} ✓');
                      await _refresh(silent: true);
                    }
                  },
                ),
                const SizedBox(height: 8),
              ],
              if (sub.disabled)
                NovaGoldButton(
                  label: 'تفعيل الحساب الآن',
                  icon: Icons.check_circle_rounded,
                  gradient: NovaColors.okGradient,
                  textColor: const Color(0xFF031B0D),
                  onPressed: () async {
                    Navigator.of(ctx).pop();
                    final ok = await _runOp(() async {
                      final r = await MikroTikClient.instance.command('/ppp/secret/set', {'.id': sub.secretId, 'disabled': 'no'});
                      if (!r.ok) throw Exception(r.error);
                    });
                    if (ok && mounted) {
                      showNovaToast(context, 'تم تفعيل حساب ${sub.username} ✓');
                      await _refresh(silent: true);
                    }
                  },
                )
              else
                NovaGoldButton(
                  label: 'تعطيل الحساب وقطع الاتصال',
                  icon: Icons.block_rounded,
                  gradient: NovaColors.dangerGradient,
                  textColor: Colors.white,
                  onPressed: () async {
                    Navigator.of(ctx).pop();
                    final ok = await _runOp(() async {
                      final r = await MikroTikClient.instance.command('/ppp/secret/set', {'.id': sub.secretId, 'disabled': 'yes'});
                      if (!r.ok) throw Exception(r.error);
                      if (sub.activeId.isNotEmpty) {
                        await MikroTikClient.instance.command('/ppp/active/remove', {'.id': sub.activeId});
                      }
                    });
                    if (ok && mounted) {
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
      showNovaToast(context, locking ? 'تم قفل الحساب على الماك $targetMac 🔒' : 'تم فك قفل الماك 🔓');
      await _refresh(silent: true);
    }
  }

  /* ---- 7. Smart Freeze / Unfreeze ---- */
  Future<void> _toggleFreeze(PppoeSubscriber sub) async {
    if (sub.frozenDays > 0) {
      // Unfreeze and restore saved days from today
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
        showNovaToast(context, 'تم فك التجميد وتمديد ${sub.frozenDays} يوماً حتى $newExp 🔥');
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
        showNovaToast(context, 'تم تجميد الاشتراك وحفظ $rem يوماً ❄️');
        await _refresh(silent: true);
      }
    }
  }

  /* ---- 8. Safe Delete Account ---- */
  void _confirmDeleteAccount(PppoeSubscriber sub) {
    _withPausedSheet(() {
      return showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF101624),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: const BorderSide(color: NovaColors.offline, width: 1.4),
          ),
          title: const Text('حذف الحساب نهائياً', style: TextStyle(color: Color(0xFFFCA5A5), fontWeight: FontWeight.w900)),
          content: Text(
            'سيتم طرد الجلسة وحذف الحساب "${sub.username}" (${sub.displayTitle}) من الراوتر نهائياً.\nملاحظة: دفعاته السابقة ستبقى محفوظة في صندوق التحصيل.',
            style: const TextStyle(color: NovaColors.textSub, fontSize: 13.5, height: 1.5),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('إلغاء', style: TextStyle(color: NovaColors.muted, fontWeight: FontWeight.w800)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: NovaColors.offline, foregroundColor: Colors.white),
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
                  showNovaToast(context, 'تم حذف حساب ${sub.username} نهائياً ✓');
                  await _refresh(silent: true);
                }
              },
              child: const Text('حذف نهائي', style: TextStyle(fontWeight: FontWeight.w900)),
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
        builder: (ctx) => Container(
          decoration: const BoxDecoration(
            color: Color(0xFF0C101B),
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
            border: Border(top: BorderSide(color: NovaColors.gold, width: 2)),
          ),
          padding: EdgeInsets.fromLTRB(16, 16, 16, 22 + MediaQuery.of(ctx).viewInsets.bottom),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('راوتر المشترك', style: TextStyle(color: NovaColors.goldLight, fontSize: 16.5, fontWeight: FontWeight.w900)),
                const SizedBox(height: 12),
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
                      child: NovaGoldButton(
                        label: 'فتح بالمتصفح',
                        icon: Icons.open_in_browser_rounded,
                        onPressed: () async {
                          final rawP = portCtrl.text.replaceAll(RegExp(r'[^0-9]'), '');
                          final pNum = int.tryParse(rawP);
                          final port = (pNum != null && pNum >= 1 && pNum <= 65535) ? pNum.toString() : '80';
                          await NovaDb.instance.upsertMeta(sub.username, {'router_port': port});
                          final url = 'http://${sub.ip}${port == '80' ? '' : ':$port'}';
                          Navigator.of(ctx).pop();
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
                      child: NovaGhostButton(
                        label: 'نسخ IP',
                        icon: Icons.copy_rounded,
                        onPressed: () async {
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
        builder: (ctx) => Container(
          decoration: const BoxDecoration(
            color: Color(0xFF0C101B),
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
            border: Border(top: BorderSide(color: NovaColors.gold, width: 2)),
          ),
          padding: EdgeInsets.fromLTRB(16, 16, 16, 22 + MediaQuery.of(ctx).viewInsets.bottom),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('موقع GPS — ${sub.username}', style: const TextStyle(color: NovaColors.goldLight, fontSize: 16, fontWeight: FontWeight.w900)),
                const SizedBox(height: 12),
                Directionality(
                  textDirection: TextDirection.ltr,
                  child: TextField(
                    controller: gpsCtrl,
                    decoration: const InputDecoration(labelText: 'الإحداثيات (Lat,Lng)', hintText: '35.3358,40.1408'),
                  ),
                ),
                const SizedBox(height: 12),
                NovaGoldButton(
                  label: 'حفظ الموقع',
                  icon: Icons.save_rounded,
                  onPressed: () async {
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
                  NovaGhostButton(
                    label: 'فتح في خرائط جوجل',
                    icon: Icons.map_rounded,
                    color: NovaColors.sky,
                    onPressed: () async {
                      final url = 'https://maps.google.com/?q=${Uri.encodeComponent(sub.gps)}';
                      Navigator.of(ctx).pop();
                      await openExternalUrl(url);
                    },
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    });
  }

  /* ---- 11. WhatsApp Reminder ---- */
  Future<void> _sendWhatsAppReminder(PppoeSubscriber sub) async {
    final msg = [
      '👋 مرحباً ${sub.displayTitle}',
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
    final macCtrl = TextEditingController(text: existing?.boundMac ?? '');

    final profList = _profiles.isNotEmpty ? _profiles : [existing?.profile ?? 'default'];
    String selectedProf = profList.contains(existing?.profile) ? existing!.profile : profList.first;

    _withPausedSheet(() {
      return showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setS) => Container(
            decoration: const BoxDecoration(
              color: Color(0xFF0C101B),
              borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
              border: Border(top: BorderSide(color: NovaColors.gold, width: 2)),
            ),
            padding: EdgeInsets.fromLTRB(16, 14, 16, 22 + MediaQuery.of(ctx).viewInsets.bottom),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          isAdd ? 'إضافة مشترك جديد' : 'تعديل الحساب (${existing.username})',
                          style: const TextStyle(color: NovaColors.goldLight, fontSize: 16, fontWeight: FontWeight.w900),
                        ),
                      ),
                      NovaIconButton(icon: Icons.close_rounded, onTap: () => Navigator.of(ctx).pop()),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (isAdd) ...[
                    Directionality(
                      textDirection: TextDirection.ltr,
                      child: TextField(
                        controller: userCtrl,
                        decoration: const InputDecoration(labelText: 'PPPoE Username', hintText: 'AHMAD'),
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  Row(
                    children: [
                      Expanded(
                        child: Directionality(
                          textDirection: TextDirection.ltr,
                          child: TextField(
                            controller: passCtrl,
                            decoration: const InputDecoration(labelText: 'كلمة المرور'),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: selectedProf,
                          dropdownColor: NovaColors.surface2,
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
                    decoration: const InputDecoration(labelText: 'الاسم الكامل للمشترك', hintText: 'مثال: أحمد محمد'),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: towerCtrl,
                          decoration: const InputDecoration(labelText: 'البرج / القطاع', hintText: 'موحسن'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: priceCtrl,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: const InputDecoration(labelText: 'السعر (\$)'),
                        ),
                      ),
                    ],
                  ),
                  if (_towers.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    SizedBox(
                      height: 32,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: _towers.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 6),
                        itemBuilder: (_, i) => InkWell(
                          onTap: () => setS(() => towerCtrl.text = _towers[i]),
                          child: NovaTag(text: '📡 ${_towers[i]}', color: NovaColors.sky, bgColor: NovaColors.skyBg),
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
                            keyboardType: TextInputType.phone,
                            decoration: const InputDecoration(labelText: 'واتساب', hintText: '9639...'),
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (!isAdd) ...[
                    const SizedBox(height: 10),
                    Directionality(
                      textDirection: TextDirection.ltr,
                      child: TextField(
                        controller: macCtrl,
                        decoration: InputDecoration(labelText: 'ربط الماك (Caller-ID)', hintText: existing.mac),
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  NovaGoldButton(
                    label: 'حفظ على الراوتر',
                    icon: Icons.check_rounded,
                    onPressed: () async {
                      final uname = isAdd ? userCtrl.text.trim() : existing.username;
                      final pwd = passCtrl.text.trim();
                      if (uname.isEmpty || (isAdd && pwd.isEmpty)) {
                        showNovaToast(ctx, 'أدخل اسم المستخدم وكلمة المرور', error: true);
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
                            'profile': selectedProf,
                            'caller-id': macCtrl.text.trim().toUpperCase(),
                            'comment': cmt,
                            if (pwd.isNotEmpty) 'password': pwd,
                          };
                          final r = await api.command('/ppp/secret/set', params);
                          if (!r.ok) throw Exception(r.error);
                        }

                        await NovaDb.instance.upsertMeta(uname, {
                          'full_name': fullCtrl.text.trim(),
                          'tower': tower,
                          'price': priceCtrl.text.trim(),
                          'expiry': expCtrl.text.trim(),
                          'script_tail': existing?.scriptTail ?? '',
                          'phone': phoneCtrl.text.trim(),
                        });
                      });

                      if (ok && mounted) {
                        showNovaToast(context, isAdd ? 'تم إنشاء حساب $uname ✓' : 'تم حفظ تعديلات $uname ✓');
                        await _refresh(silent: true);
                      }
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    });
  }

  /* ---- 13. Quick Add Tower ---- */
  void _openAddTowerDialog() {
    final ctrl = TextEditingController();
    _withPausedSheet(() {
      return showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF101624),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: const BorderSide(color: NovaColors.borderGold),
          ),
          title: const Text('إضافة برج جديد', style: TextStyle(color: NovaColors.goldLight, fontWeight: FontWeight.w900)),
          content: TextField(
            controller: ctrl,
            autofocus: true,
            decoration: const InputDecoration(labelText: 'اسم البرج / القطاع', hintText: 'مثال: موحسن الشرقي'),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('إلغاء', style: TextStyle(color: NovaColors.muted))),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: NovaColors.gold, foregroundColor: const Color(0xFF090C12)),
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
              child: const Text('إضافة', style: TextStyle(fontWeight: FontWeight.w900)),
            ),
          ],
        ),
      );
    });
  }

  /* ==================== HELPERS FOR 4-COLOR UI ==================== */

  Color _stateColor(ConnState s) {
    switch (s) {
      case ConnState.online:
        return NovaColors.online;
      case ConnState.offline:
        return NovaColors.offline;
      case ConnState.fresh:
        return NovaColors.fresh;
      case ConnState.disabled:
        return NovaColors.disabled;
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

  @override
  Widget build(BuildContext context) {
    final filtered = _filteredItems();
    final onlineCnt = _items.where((x) => x.connState == ConnState.online).length;
    final offlineCnt = _items.where((x) => x.connState == ConnState.offline).length;
    final freshCnt = _items.where((x) => x.connState == ConnState.fresh).length;
    final disCnt = _items.where((x) => x.connState == ConnState.disabled).length;
    final flapCnt = _items.where((x) => x.flaps >= 3).length;
    final expCnt = _items.where((x) => x.expiryInfo.kind == ExpiryKind.expired || x.expiryInfo.kind == ExpiryKind.soon).length;
    final turboCnt = _items.where((x) => x.turbo != null).length;

    return Scaffold(
      backgroundColor: NovaColors.bg,
      body: NovaScaffoldBg(
        child: SafeArea(
          child: Column(
            children: [
              // Sticky Luxury Top Header
              Container(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                decoration: const BoxDecoration(
                  color: Color(0xEB05070C),
                  border: Border(bottom: BorderSide(color: Color(0x33D4AF37))),
                ),
                child: Column(
                  children: [
                    // Row 1: Title & Action Buttons
                    Row(
                      children: [
                        NovaIconButton(icon: Icons.arrow_back_rounded, onTap: () => Navigator.of(context).pop()),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('البرودباند', style: TextStyle(color: NovaColors.goldLight, fontSize: 19, fontWeight: FontWeight.w900)),
                              Text(
                                'الإجمالي: ${_items.length}${_towerFilter.isNotEmpty ? ' • برج $_towerFilter' : ''}',
                                style: const TextStyle(color: NovaColors.muted, fontSize: 11.5, fontWeight: FontWeight.w700),
                              ),
                            ],
                          ),
                        ),
                        NovaIconButton(
                          icon: Icons.account_balance_wallet_rounded,
                          color: NovaColors.goldLight,
                          tooltip: 'صندوق التحصيل',
                          onTap: () => _withPausedSheet(() => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const BillingScreen()))),
                        ),
                        const SizedBox(width: 6),
                        NovaIconButton(
                          icon: Icons.cell_tower_rounded,
                          color: NovaColors.sky,
                          tooltip: 'غرفة الأبراج',
                          onTap: () async {
                            await _withPausedSheet(() => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const TowersScreen())));
                            if (mounted) _refresh(silent: true);
                          },
                        ),
                        const SizedBox(width: 6),
                        NovaIconButton(
                          icon: Icons.person_add_alt_1_rounded,
                          gold: true,
                          tooltip: 'مشترك جديد',
                          onTap: () => _openAddEditDialog(),
                        ),
                        const SizedBox(width: 6),
                        NovaIconButton(
                          icon: Icons.refresh_rounded,
                          onTap: _loading ? null : () => _refresh(),
                          tooltip: 'تحديث',
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),

                    // Row 2: 4 Clean Stat Boxes (Number stacked above label — NEVER overlaps!)
                    Row(
                      children: [
                        Expanded(child: _TopMiniStat(value: '$onlineCnt', label: 'شغّال', color: NovaColors.online)),
                        const SizedBox(width: 6),
                        Expanded(child: _TopMiniStat(value: '$offlineCnt', label: 'فاصل', color: NovaColors.offline)),
                        const SizedBox(width: 6),
                        Expanded(child: _TopMiniStat(value: '$freshCnt', label: 'جديد', color: NovaColors.fresh)),
                        const SizedBox(width: 6),
                        Expanded(
                          child: ValueListenableBuilder<double>(
                            valueListenable: _totalDlVN,
                            builder: (_, bps, __) => _TopMiniStat(
                              value: fmtMbps(bps),
                              label: 'السحب الحي',
                              color: NovaColors.goldLight,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 9),

                    // Row 3: Search Bar
                    TextField(
                      controller: _searchCtrl,
                      onChanged: (v) => setState(() => _search = v),
                      decoration: InputDecoration(
                        hintText: 'ابحث بالاسم، اليوزر، الآيبي، الماك أو البرج...',
                        prefixIcon: const Icon(Icons.search_rounded, color: NovaColors.gold),
                        suffixIcon: _search.isNotEmpty
                            ? IconButton(
                                icon: const Icon(Icons.clear_rounded, color: NovaColors.muted, size: 19),
                                onPressed: () {
                                  _searchCtrl.clear();
                                  setState(() => _search = '');
                                },
                              )
                            : null,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      ),
                    ),
                    const SizedBox(height: 8),

                    // Row 4: Status Filter Pills
                    SizedBox(
                      height: 36,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        children: [
                          _FilterPill('الكل (${_items.length})', _filter == 'all' && _outageUsersFilter == null, () => setState(() { _filter = 'all'; _outageUsersFilter = null; })),
                          _FilterPill('شغّال ($onlineCnt)', _filter == 'online', () => setState(() { _filter = 'online'; _outageUsersFilter = null; }), dot: NovaColors.online),
                          _FilterPill('فاصل ($offlineCnt)', _filter == 'offline', () => setState(() { _filter = 'offline'; _outageUsersFilter = null; }), dot: NovaColors.offline),
                          _FilterPill('جديد ($freshCnt)', _filter == 'fresh', () => setState(() { _filter = 'fresh'; _outageUsersFilter = null; }), dot: NovaColors.fresh),
                          if (flapCnt > 0)
                            _FilterPill('⚡ متقطّع ($flapCnt)', _filter == 'flapping', () => setState(() { _filter = 'flapping'; _outageUsersFilter = null; }), dot: NovaColors.warn),
                          _FilterPill('معطّل ($disCnt)', _filter == 'disabled', () => setState(() { _filter = 'disabled'; _outageUsersFilter = null; }), dot: NovaColors.disabled),
                          _FilterPill('منتهي ($expCnt)', _filter == 'expired', () => setState(() { _filter = 'expired'; _outageUsersFilter = null; })),
                          if (turboCnt > 0)
                            _FilterPill('⚡ Turbo ($turboCnt)', _filter == 'turbo', () => setState(() { _filter = 'turbo'; _outageUsersFilter = null; }), dot: NovaColors.sky),
                          _FilterPill('أعلى سحب', _filter == 'top', () => setState(() { _filter = 'top'; _outageUsersFilter = null; })),
                        ],
                      ),
                    ),

                    // Row 5: Towers Strip + "+ برج" Button
                    const SizedBox(height: 6),
                    SizedBox(
                      height: 33,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(left: 6),
                            child: InkWell(
                              onTap: _openAddTowerDialog,
                              borderRadius: BorderRadius.circular(999),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 12),
                                decoration: BoxDecoration(
                                  gradient: NovaColors.goldGradient,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: const Center(
                                  child: Text('+ برج', style: TextStyle(color: Color(0xFF090C12), fontSize: 12, fontWeight: FontWeight.w900)),
                                ),
                              ),
                            ),
                          ),
                          _TowerChip('كل الأبراج', _towerFilter.isEmpty, () => setState(() => _towerFilter = '')),
                          ..._towers.map((t) {
                            final cnt = _items.where((x) => x.tower == t).length;
                            return _TowerChip('📡 $t ($cnt)', _towerFilter == t, () => setState(() => _towerFilter = t));
                          }),
                        ],
                      ),
                    ),
                  ],
                ),
              ),

              // Tower Blackout Radar Banner (only when mass drop is detected)
              if (_outage != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(colors: [Color(0x45EF4444), Color(0x227F1D1D)]),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: NovaColors.offline, width: 1.4),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.warning_rounded, color: Color(0xFFFCA5A5), size: 20),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                '🚨 اشتباه سقوط ${_outage!.scopeLabel}: فصل ${_outage!.affectedUsers.length} مشتركين معاً (${fmtDropAgoAr(_outage!.agoSeconds)})',
                                style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w900),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: NovaGhostButton(
                                label: _outageUsersFilter != null ? 'عرض الكل' : 'عرض المتأثرين',
                                height: 34,
                                color: Colors.white,
                                borderColor: NovaColors.offline,
                                onPressed: () => setState(() {
                                  if (_outageUsersFilter != null) {
                                    _outageUsersFilter = null;
                                  } else {
                                    _outageUsersFilter = _outage!.affectedUsers.toSet();
                                  }
                                }),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: NovaGhostButton(
                                label: 'نسخ تنبيه واتساب',
                                height: 34,
                                color: NovaColors.goldLight,
                                borderColor: NovaColors.borderGold,
                                onPressed: () async {
                                  final txt = '⚠️ تنبيه صيانة: تم رصد انقطاع مفاجئ على ${_outage!.scopeLabel} شمل ${_outage!.affectedUsers.length} مشتركين (${fmtDropAgoAr(_outage!.agoSeconds)}) وجارٍ المتابعة الفنية فوراً.';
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

              // Main Subscriber List (ALL items — NO "Show more" button!)
              Expanded(
                child: _error.isNotEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(20),
                          child: NovaCard(
                            borderColor: NovaColors.offline,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(_error, style: const TextStyle(color: Color(0xFFFCA5A5)), textAlign: TextAlign.center),
                                const SizedBox(height: 12),
                                NovaGoldButton(label: 'إعادة المحاولة', onPressed: _refresh),
                              ],
                            ),
                          ),
                        ),
                      )
                    : _loading && _items.isEmpty
                        ? const Center(child: CircularProgressIndicator(color: NovaColors.goldLight))
                        : filtered.isEmpty
                            ? const Center(
                                child: Text('لا يوجد مشتركون مطابقون للفلتر الحالي', style: TextStyle(color: NovaColors.muted, fontSize: 14)),
                              )
                            : RefreshIndicator(
                                color: NovaColors.goldLight,
                                backgroundColor: NovaColors.surface2,
                                onRefresh: () => _refresh(),
                                child: ListView.builder(
                                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 26),
                                  itemCount: filtered.length,
                                  itemBuilder: (_, idx) => _buildSubCard(filtered[idx]),
                                ),
                              ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSubCard(PppoeSubscriber x) {
    final accent = _stateColor(x.connState);
    return Opacity(
      opacity: x.connState == ConnState.disabled ? 0.78 : 1.0,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 9),
        child: NovaCard(
          accentStripe: accent,
          borderColor: x.justDropped ? NovaColors.offline : NovaColors.border,
          padding: const EdgeInsets.fromLTRB(10, 12, 12, 12),
          onTap: () => _openSubscriberSheet(x),
          child: Row(
            children: [
              // Main info
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 9,
                          height: 9,
                          decoration: BoxDecoration(
                            color: accent,
                            shape: BoxShape.circle,
                            boxShadow: [BoxShadow(color: accent.withAlpha(170), blurRadius: 8)],
                          ),
                        ),
                        const SizedBox(width: 7),
                        LtrText(
                          x.username,
                          style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w900),
                        ),
                        if (x.fullName.isNotEmpty) ...[
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              '• ${x.fullName}',
                              style: const TextStyle(color: Color(0xFFE2E8F0), fontSize: 13.5, fontWeight: FontWeight.w700),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 7),
                    Wrap(
                      spacing: 5,
                      runSpacing: 5,
                      children: [
                        NovaTag(text: x.profile, color: NovaColors.goldLight, bgColor: NovaColors.goldBg, ltr: true),
                        if (x.connState == ConnState.offline)
                          NovaTag(
                            text: x.droppedSecondsAgo != null ? fmtDropAgoAr(x.droppedSecondsAgo!) : 'فاصل',
                            color: const Color(0xFFFCA5A5),
                            bgColor: NovaColors.offlineBg,
                          ),
                        if (x.connState == ConnState.fresh)
                          const NovaTag(text: '✨ جديد — لم يشتغل', color: NovaColors.fresh, bgColor: NovaColors.freshBg),
                        if (x.connState == ConnState.disabled)
                          NovaTag(
                            text: x.frozenDays > 0 ? '❄️ مجمّد (${x.frozenDays} ي)' : '⛔ معطّل',
                            color: x.frozenDays > 0 ? NovaColors.sky : const Color(0xFFCBD5E1),
                            bgColor: x.frozenDays > 0 ? NovaColors.skyBg : NovaColors.disabledBg,
                          ),
                        if (x.flaps >= 3)
                          NovaTag(text: '⚡ متقطّع ×${x.flaps}', color: NovaColors.warn, bgColor: NovaColors.warnBg),
                        if (x.tower.isNotEmpty)
                          NovaTag(text: '📡 ${x.tower}', color: NovaColors.sky, bgColor: NovaColors.skyBg),
                        if (x.price.isNotEmpty)
                          NovaTag(text: '${x.price}\$', ltr: true),
                        if (x.turbo != null)
                          NovaTag(text: '⚡ ${x.turbo!.maxLimit}', color: NovaColors.sky, bgColor: NovaColors.skyBg, ltr: true),
                        if (x.expiryInfo.label.isNotEmpty)
                          NovaTag(
                            text: x.expiryInfo.label,
                            color: x.expiryInfo.kind == ExpiryKind.expired
                                ? const Color(0xFFFCA5A5)
                                : (x.expiryInfo.kind == ExpiryKind.soon ? NovaColors.warn : const Color(0xFF86EFAC)),
                            bgColor: x.expiryInfo.kind == ExpiryKind.expired
                                ? NovaColors.offlineBg
                                : (x.expiryInfo.kind == ExpiryKind.soon ? NovaColors.warnBg : NovaColors.onlineBg),
                          ),
                        if (x.online && x.uptimeShort.isNotEmpty)
                          NovaTag(text: '⏱ ${x.uptimeShort}'),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),

              // Live 1s Circular Speed Gauge (listens ONLY to ValueNotifier)
              ValueListenableBuilder<Map<String, LiveSpeed>>(
                valueListenable: _speedsVN,
                builder: (_, spMap, __) {
                  final sp = spMap[x.username] ?? const LiveSpeed();
                  return GestureDetector(
                    onTap: x.online ? () => _openPingLab(x) : () => _openSubscriberSheet(x),
                    child: RepaintBoundary(child: _SpeedRing(online: x.online, speed: sp)),
                  );
                },
              ),
              const SizedBox(width: 6),
              Container(
                width: 34,
                height: 40,
                decoration: BoxDecoration(
                  color: const Color(0xFF141B2B),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: NovaColors.borderStrong),
                ),
                child: const Icon(Icons.more_vert_rounded, color: NovaColors.textSub, size: 19),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TopMiniStat extends StatelessWidget {
  final String value;
  final String label;
  final Color color;

  const _TopMiniStat({required this.value, required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 4),
      decoration: BoxDecoration(
        gradient: NovaColors.cardGradient,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: NovaColors.border),
      ),
      child: Column(
        children: [
          LtrText(value, style: TextStyle(color: color, fontSize: 16.5, fontWeight: FontWeight.w900), maxLines: 1, overflow: TextOverflow.ellipsis),
          const SizedBox(height: 2),
          Text(label, style: const TextStyle(color: NovaColors.textSub, fontSize: 10.5, fontWeight: FontWeight.w700), maxLines: 1, overflow: TextOverflow.ellipsis),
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
    return Padding(
      padding: const EdgeInsets.only(left: 6),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 13),
          decoration: BoxDecoration(
            gradient: active ? NovaColors.goldGradient : null,
            color: active ? null : const Color(0xFF141B2B),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: active ? NovaColors.goldLight : NovaColors.borderStrong),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (dot != null && !active) ...[
                Container(width: 7, height: 7, decoration: BoxDecoration(color: dot, shape: BoxShape.circle)),
                const SizedBox(width: 6),
              ],
              Text(
                label,
                style: TextStyle(
                  color: active ? const Color(0xFF090C12) : NovaColors.text,
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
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
    return Padding(
      padding: const EdgeInsets.only(left: 6),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: active ? NovaColors.sky : const Color(0x1838BDF8),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: active ? const Color(0xFF7DD3FC) : const Color(0x4538BDF8)),
          ),
          child: Center(
            child: Text(
              label,
              style: TextStyle(
                color: active ? const Color(0xFF061522) : const Color(0xFF93C5FD),
                fontSize: 11.5,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SpeedRing extends StatelessWidget {
  final bool online;
  final LiveSpeed speed;

  const _SpeedRing({required this.online, required this.speed});

  @override
  Widget build(BuildContext context) {
    final dl = fmtSpeedParts(speed.dlBps);
    final ul = fmtSpeedParts(speed.ulBps);
    final pct = online ? (speed.dlBps / 6000000.0).clamp(0.06, 1.0) : 0.0;
    final col = !online
        ? const Color(0xFF334155)
        : (speed.dlBps >= 3500000
            ? NovaColors.offline
            : (speed.dlBps >= 1500000 ? NovaColors.warn : NovaColors.online));

    return SizedBox(
      width: 58,
      child: Column(
        children: [
          SizedBox(
            width: 52,
            height: 52,
            child: CustomPaint(
              painter: _RingPainter(pct: pct, color: col),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    LtrText(dl.value, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w900)),
                    LtrText(dl.unit, style: const TextStyle(color: NovaColors.muted, fontSize: 8, fontWeight: FontWeight.w700)),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 2),
          LtrText(
            '↑ ${ul.value}${ul.unit == 'Mbps' ? 'M' : 'K'}',
            style: const TextStyle(color: NovaColors.textSub, fontSize: 9.5, fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  final double pct;
  final Color color;
  _RingPainter({required this.pct, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (size.width / 2) - 4;
    final track = Paint()
      ..color = const Color(0x1CFFFFFF)
      ..strokeWidth = 4.4
      ..style = PaintingStyle.stroke;
    canvas.drawCircle(center, radius, track);

    if (pct > 0) {
      final arc = Paint()
        ..color = color
        ..strokeWidth = 4.4
        ..strokeCap = StrokeCap.round
        ..style = PaintingStyle.stroke;
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        -math.pi / 2,
        2 * math.pi * pct,
        false,
        arc,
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
  final VoidCallback? onTap;

  const _SheetTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.color,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: onTap == null ? 0.45 : 1.0,
      child: NovaCard(
        onTap: onTap,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        radius: 14,
        borderColor: color.withAlpha(75),
        child: Row(
          children: [
            Icon(icon, color: color, size: 22),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(title, style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w900), maxLines: 1, overflow: TextOverflow.ellipsis),
                  Text(subtitle, style: const TextStyle(color: NovaColors.muted, fontSize: 10.5), maxLines: 1, overflow: TextOverflow.ellipsis),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _UtilBtn extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool enabled;

  const _UtilBtn({
    required this.icon,
    required this.label,
    required this.onTap,
    this.enabled = true,
  });

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: enabled ? 1.0 : 0.4,
      child: NovaCard(
        onTap: enabled ? onTap : null,
        padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 4),
        radius: 13,
        borderColor: NovaColors.borderStrong,
        child: Column(
          children: [
            Icon(icon, color: NovaColors.goldLight, size: 20),
            const SizedBox(height: 4),
            Text(label, style: const TextStyle(color: NovaColors.text, fontSize: 11.5, fontWeight: FontWeight.w800)),
          ],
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
    final sub = widget.subscriber;
    final blockedIcmp = !_loading && _recv == 0 && sub.online;
    final statusLabel = blockedIcmp
        ? 'متصل فعلياً (الراوتر يحجب ICMP مثل TP-Link)'
        : (_loss > 0 || _avg > 65 || _jitter > 22)
            ? 'غير مستقر / ضعف إشارة'
            : (_avg <= 15 ? 'ممتاز جداً' : 'جيد ومستقر');
    final statusColor = blockedIcmp
        ? NovaColors.sky
        : (_loss > 0 || _avg > 65)
            ? NovaColors.warn
            : NovaColors.online;

    return Container(
      decoration: const BoxDecoration(
        color: Color(0xFF0C101B),
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(top: BorderSide(color: NovaColors.gold, width: 2)),
      ),
      padding: EdgeInsets.fromLTRB(16, 16, 16, 22 + MediaQuery.of(context).padding.bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('مختبر الاستجابة (Ping Lab)', style: TextStyle(color: NovaColors.goldLight, fontSize: 16, fontWeight: FontWeight.w900)),
                    LtrText('${sub.username}  •  ${sub.ip}', style: const TextStyle(color: NovaColors.muted, fontSize: 12)),
                  ],
                ),
              ),
              NovaIconButton(icon: Icons.close_rounded, onTap: () => Navigator.of(context).pop()),
            ],
          ),
          const SizedBox(height: 14),
          if (_loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 26),
              child: Center(child: CircularProgressIndicator(color: NovaColors.goldLight)),
            )
          else ...[
            Center(child: NovaTag(text: statusLabel, color: statusColor, bgColor: statusColor.withAlpha(32))),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(child: _TopMiniStat(value: _recv > 0 ? '${_f(_avg)}ms' : '—', label: 'المتوسط', color: NovaColors.goldLight)),
                const SizedBox(width: 8),
                Expanded(child: _TopMiniStat(value: _recv > 0 ? '${_f(_jitter)}ms' : '—', label: 'الاهتزاز', color: NovaColors.sky)),
                const SizedBox(width: 8),
                Expanded(child: _TopMiniStat(value: '$_loss%', label: 'الفقدان', color: _loss > 0 ? NovaColors.offline : NovaColors.online)),
              ],
            ),
            if (_samples.isNotEmpty) ...[
              const SizedBox(height: 10),
              Center(
                child: LtrText(
                  _samples.map((e) => '${_f(e)}ms').join('  •  '),
                  style: const TextStyle(color: NovaColors.textSub, fontSize: 12),
                ),
              ),
            ],
            const SizedBox(height: 14),
            NovaGoldButton(label: 'إعادة الفحص', icon: Icons.refresh_rounded, onPressed: _run),
          ],
        ],
      ),
    );
  }
}
, style: const TextStyle(color: NovaColors.online, fontWeight: FontWeight.w900)),
                    subtitle: Text('${payment.createdAt} • ${payment.days > 0 ? '+${payment.days} يوم' : 'دفع فقط'}', style: const TextStyle(color: NovaColors.muted, fontSize: 11)),
                    trailing: Wrap(spacing: 2, children: [
                      IconButton(tooltip: 'نسخ الإيصال', icon: const Icon(Icons.copy_rounded, color: NovaColors.goldLight, size: 19), onPressed: () async { await copyToClipboard(receipt); if (ctx.mounted) showNovaToast(ctx, 'تم نسخ الإيصال'); }),
                      IconButton(tooltip: 'إرسال واتساب', icon: const Icon(Icons.chat_rounded, color: NovaColors.online, size: 20), onPressed: sub.phone.trim().isEmpty ? null : () async { final phone = sub.phone.replaceAll(RegExp(r'[^0-9]'), ''); await openExternalUrl('https://wa.me/$phone?text=${Uri.encodeComponent(receipt)}'); }),
                    ]),
                  );
                },
              )),
            const SizedBox(height: 8),
            NovaGhostButton(label: 'إغلاق', icon: Icons.close_rounded, onPressed: () => Navigator.of(ctx).pop()),
          ]),
        ),
      );
    });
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
            final days = int.tryParse(daysCtrl.text.trim()) ?? 0;
            final previewExpiry = days > 0 ? addDaysIso(sub.expiry, days, fromToday: fromToday) : sub.expiry;

            return Container(
              decoration: const BoxDecoration(
                color: Color(0xFF0C101B),
                borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
                border: Border(top: BorderSide(color: NovaColors.gold, width: 2)),
              ),
              padding: EdgeInsets.fromLTRB(16, 14, 16, 22 + MediaQuery.of(ctx).viewInsets.bottom),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'تسجيل الدفع — ${sub.displayTitle}',
                            style: const TextStyle(color: NovaColors.goldLight, fontSize: 16, fontWeight: FontWeight.w900),
                          ),
                        ),
                        NovaIconButton(icon: Icons.close_rounded, onTap: () => Navigator.of(ctx).pop()),
                      ],
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: amtCtrl,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(
                        labelText: 'المبلغ المستلم (\$)',
                        prefixIcon: Icon(Icons.attach_money_rounded, color: NovaColors.online),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: daysCtrl,
                      keyboardType: TextInputType.number,
                      onChanged: (_) => setS(() {}),
                      decoration: const InputDecoration(
                        labelText: 'عدد أيام التمديد (0 = تسجيل دفع فقط)',
                        prefixIcon: Icon(Icons.calendar_today_rounded, color: NovaColors.gold),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [0, 7, 15, 30, 60].map((d) {
                        final active = days == d;
                        return InkWell(
                          onTap: () => setS(() => daysCtrl.text = d.toString()),
                          borderRadius: BorderRadius.circular(10),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                            decoration: BoxDecoration(
                              gradient: active ? NovaColors.goldGradient : null,
                              color: active ? null : const Color(0xFF141B2B),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: active ? NovaColors.goldLight : NovaColors.borderStrong),
                            ),
                            child: Text(
                              d == 0 ? '0 (دفع فقط)' : '$d يوم',
                              style: TextStyle(
                                color: active ? const Color(0xFF090C12) : NovaColors.text,
                                fontSize: 12,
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
                            child: NovaGhostButton(
                              label: 'فوق الانتهاء الحالي',
                              height: 38,
                              color: !fromToday ? NovaColors.goldLight : NovaColors.muted,
                              borderColor: !fromToday ? NovaColors.gold : NovaColors.border,
                              onPressed: () => setS(() => fromToday = false),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: NovaGhostButton(
                              label: 'من اليوم',
                              height: 38,
                              color: fromToday ? NovaColors.goldLight : NovaColors.muted,
                              borderColor: fromToday ? NovaColors.gold : NovaColors.border,
                              onPressed: () => setS(() => fromToday = true),
                            ),
                          ),
                        ],
                      ),
                    ],

                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.all(11),
                      decoration: BoxDecoration(
                        color: const Color(0xFF121826),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: NovaColors.borderGold),
                      ),
                      child: Text(
                        days <= 0
                            ? 'سيُحفظ الدفع في الصندوق فقط — لن يتغير تاريخ الانتهاء أو تعليق الراوتر.'
                            : 'تاريخ الانتهاء الجديد: $previewExpiry (+$days يوم)',
                        style: const TextStyle(color: NovaColors.goldLight, fontSize: 12.5, fontWeight: FontWeight.w800),
                      ),
                    ),

                    if (sub.disabled) ...[
                      const SizedBox(height: 6),
                      CheckboxListTile(
                        value: enableIfDisabled,
                        onChanged: (v) => setS(() => enableIfDisabled = v ?? false),
                        activeColor: NovaColors.gold,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('تفعيل الحساب المعطّل تلقائياً', style: TextStyle(color: NovaColors.text, fontSize: 13)),
                      ),
                    ],

                    const SizedBox(height: 14),
                    NovaGoldButton(
                      label: days <= 0 ? 'تأكيد تسجيل الدفع' : 'تأكيد الدفع والتمديد',
                      icon: Icons.check_circle_rounded,
                      gradient: NovaColors.okGradient,
                      textColor: const Color(0xFF031B0D),
                      onPressed: () async {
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
              ),
            );
          },
        ),
      );
    });
  }

  /* ---- 2. Ping Lab (with TP-Link ICMP awareness) ---- */
  void _openPingLab(PppoeSubscriber sub) {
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
        backgroundColor: Colors.transparent,
        builder: (ctx) => Container(
          decoration: const BoxDecoration(
            color: Color(0xFF0C101B),
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
            border: Border(top: BorderSide(color: NovaColors.gold, width: 2)),
          ),
          padding: EdgeInsets.fromLTRB(16, 16, 16, 22 + MediaQuery.of(ctx).padding.bottom),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('⚡ Turbo Boost — ${sub.username}', style: const TextStyle(color: NovaColors.goldLight, fontSize: 16, fontWeight: FontWeight.w900)),
              const SizedBox(height: 4),
              LtrText('Target: ${sub.ip}/32', style: const TextStyle(color: NovaColors.muted, fontSize: 12)),
              const SizedBox(height: 14),
              GridView.count(
                crossAxisCount: 2,
                shrinkWrap: true,
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
                childAspectRatio: 2.8,
                children: ['4M/4M', '8M/8M', '15M/15M', '30M/30M'].map((lim) {
                  return NovaGoldButton(
                    label: lim,
                    height: 44,
                    onPressed: () {
                      Navigator.of(ctx).pop();
                      _applyTurbo(sub, lim);
                    },
                  );
                }).toList(),
              ),
              if (sub.turbo != null) ...[
                const SizedBox(height: 10),
                NovaGoldButton(
                  label: 'إيقاف Turbo Boost',
                  gradient: NovaColors.dangerGradient,
                  textColor: Colors.white,
                  onPressed: () {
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
      showNovaToast(context, maxLimit.isNotEmpty ? 'تم تفعيل Turbo Boost ($maxLimit) ⚡' : 'تم إيقاف Turbo Boost ✓');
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
        backgroundColor: Colors.transparent,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setS) => Container(
            decoration: const BoxDecoration(
              color: Color(0xFF0C101B),
              borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
              border: Border(top: BorderSide(color: NovaColors.gold, width: 2)),
            ),
            padding: EdgeInsets.fromLTRB(16, 16, 16, 22 + MediaQuery.of(ctx).padding.bottom),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('تغيير باقة ${sub.username}', style: const TextStyle(color: NovaColors.goldLight, fontSize: 16, fontWeight: FontWeight.w900)),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  value: selected,
                  dropdownColor: NovaColors.surface2,
                  decoration: const InputDecoration(labelText: 'الباقة الجديدة'),
                  items: allProfs.map((p) => DropdownMenuItem(value: p, child: LtrText(p))).toList(),
                  onChanged: (v) {
                    if (v != null) setS(() => selected = v);
                  },
                ),
                const SizedBox(height: 14),
                NovaGoldButton(
                  label: 'حفظ وإعادة ربط الجلسة فوراً',
                  onPressed: () async {
                    Navigator.of(ctx).pop();
                    final ok = await _runOp(() async {
                      final r = await MikroTikClient.instance.command('/ppp/secret/set', {'.id': sub.secretId, 'profile': selected});
                      if (!r.ok) throw Exception(r.error);
                      if (sub.activeId.isNotEmpty) {
                        await MikroTikClient.instance.command('/ppp/active/remove', {'.id': sub.activeId});
                      }
                    });
                    if (ok && mounted) {
                      showNovaToast(context, 'تم تغيير الباقة إلى $selected ✓');
                      await _refresh(silent: true);
                    }
                  },
                ),
                const SizedBox(height: 8),
                NovaGhostButton(
                  label: 'حفظ بدون قطع الجلسة',
                  onPressed: () async {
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
          ),
        ),
      );
    });
  }

  /* ---- 5. Kick / Disable / Enable ---- */
  void _openCutDisableDialog(PppoeSubscriber sub) {
    _withPausedSheet(() {
      return showModalBottomSheet<void>(
        context: context,
        backgroundColor: Colors.transparent,
        builder: (ctx) => Container(
          decoration: const BoxDecoration(
            color: Color(0xFF0C101B),
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
            border: Border(top: BorderSide(color: NovaColors.gold, width: 2)),
          ),
          padding: EdgeInsets.fromLTRB(16, 16, 16, 22 + MediaQuery.of(ctx).padding.bottom),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('إدارة اتصال ${sub.username}', style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w900)),
              const SizedBox(height: 14),
              if (sub.online) ...[
                NovaGoldButton(
                  label: 'قطع الجلسة الحالية فقط',
                  icon: Icons.refresh_rounded,
                  onPressed: () async {
                    Navigator.of(ctx).pop();
                    final ok = await _runOp(() async {
                      final r = await MikroTikClient.instance.command('/ppp/active/remove', {'.id': sub.activeId});
                      if (!r.ok) throw Exception(r.error);
                    });
                    if (ok && mounted) {
                      showNovaToast(context, 'تم قطع جلسة ${sub.username} ✓');
                      await _refresh(silent: true);
                    }
                  },
                ),
                const SizedBox(height: 8),
              ],
              if (sub.disabled)
                NovaGoldButton(
                  label: 'تفعيل الحساب الآن',
                  icon: Icons.check_circle_rounded,
                  gradient: NovaColors.okGradient,
                  textColor: const Color(0xFF031B0D),
                  onPressed: () async {
                    Navigator.of(ctx).pop();
                    final ok = await _runOp(() async {
                      final r = await MikroTikClient.instance.command('/ppp/secret/set', {'.id': sub.secretId, 'disabled': 'no'});
                      if (!r.ok) throw Exception(r.error);
                    });
                    if (ok && mounted) {
                      showNovaToast(context, 'تم تفعيل حساب ${sub.username} ✓');
                      await _refresh(silent: true);
                    }
                  },
                )
              else
                NovaGoldButton(
                  label: 'تعطيل الحساب وقطع الاتصال',
                  icon: Icons.block_rounded,
                  gradient: NovaColors.dangerGradient,
                  textColor: Colors.white,
                  onPressed: () async {
                    Navigator.of(ctx).pop();
                    final ok = await _runOp(() async {
                      final r = await MikroTikClient.instance.command('/ppp/secret/set', {'.id': sub.secretId, 'disabled': 'yes'});
                      if (!r.ok) throw Exception(r.error);
                      if (sub.activeId.isNotEmpty) {
                        await MikroTikClient.instance.command('/ppp/active/remove', {'.id': sub.activeId});
                      }
                    });
                    if (ok && mounted) {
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
      showNovaToast(context, locking ? 'تم قفل الحساب على الماك $targetMac 🔒' : 'تم فك قفل الماك 🔓');
      await _refresh(silent: true);
    }
  }

  /* ---- 7. Smart Freeze / Unfreeze ---- */
  Future<void> _toggleFreeze(PppoeSubscriber sub) async {
    if (sub.frozenDays > 0) {
      // Unfreeze and restore saved days from today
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
        showNovaToast(context, 'تم فك التجميد وتمديد ${sub.frozenDays} يوماً حتى $newExp 🔥');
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
        showNovaToast(context, 'تم تجميد الاشتراك وحفظ $rem يوماً ❄️');
        await _refresh(silent: true);
      }
    }
  }

  /* ---- 8. Safe Delete Account ---- */
  void _confirmDeleteAccount(PppoeSubscriber sub) {
    _withPausedSheet(() {
      return showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF101624),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: const BorderSide(color: NovaColors.offline, width: 1.4),
          ),
          title: const Text('حذف الحساب نهائياً', style: TextStyle(color: Color(0xFFFCA5A5), fontWeight: FontWeight.w900)),
          content: Text(
            'سيتم طرد الجلسة وحذف الحساب "${sub.username}" (${sub.displayTitle}) من الراوتر نهائياً.\nملاحظة: دفعاته السابقة ستبقى محفوظة في صندوق التحصيل.',
            style: const TextStyle(color: NovaColors.textSub, fontSize: 13.5, height: 1.5),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('إلغاء', style: TextStyle(color: NovaColors.muted, fontWeight: FontWeight.w800)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: NovaColors.offline, foregroundColor: Colors.white),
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
                  showNovaToast(context, 'تم حذف حساب ${sub.username} نهائياً ✓');
                  await _refresh(silent: true);
                }
              },
              child: const Text('حذف نهائي', style: TextStyle(fontWeight: FontWeight.w900)),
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
        builder: (ctx) => Container(
          decoration: const BoxDecoration(
            color: Color(0xFF0C101B),
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
            border: Border(top: BorderSide(color: NovaColors.gold, width: 2)),
          ),
          padding: EdgeInsets.fromLTRB(16, 16, 16, 22 + MediaQuery.of(ctx).viewInsets.bottom),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('راوتر المشترك', style: TextStyle(color: NovaColors.goldLight, fontSize: 16.5, fontWeight: FontWeight.w900)),
                const SizedBox(height: 12),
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
                      child: NovaGoldButton(
                        label: 'فتح بالمتصفح',
                        icon: Icons.open_in_browser_rounded,
                        onPressed: () async {
                          final rawP = portCtrl.text.replaceAll(RegExp(r'[^0-9]'), '');
                          final pNum = int.tryParse(rawP);
                          final port = (pNum != null && pNum >= 1 && pNum <= 65535) ? pNum.toString() : '80';
                          await NovaDb.instance.upsertMeta(sub.username, {'router_port': port});
                          final url = 'http://${sub.ip}${port == '80' ? '' : ':$port'}';
                          Navigator.of(ctx).pop();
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
                      child: NovaGhostButton(
                        label: 'نسخ IP',
                        icon: Icons.copy_rounded,
                        onPressed: () async {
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
        builder: (ctx) => Container(
          decoration: const BoxDecoration(
            color: Color(0xFF0C101B),
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
            border: Border(top: BorderSide(color: NovaColors.gold, width: 2)),
          ),
          padding: EdgeInsets.fromLTRB(16, 16, 16, 22 + MediaQuery.of(ctx).viewInsets.bottom),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('موقع GPS — ${sub.username}', style: const TextStyle(color: NovaColors.goldLight, fontSize: 16, fontWeight: FontWeight.w900)),
                const SizedBox(height: 12),
                Directionality(
                  textDirection: TextDirection.ltr,
                  child: TextField(
                    controller: gpsCtrl,
                    decoration: const InputDecoration(labelText: 'الإحداثيات (Lat,Lng)', hintText: '35.3358,40.1408'),
                  ),
                ),
                const SizedBox(height: 12),
                NovaGoldButton(
                  label: 'حفظ الموقع',
                  icon: Icons.save_rounded,
                  onPressed: () async {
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
                  NovaGhostButton(
                    label: 'فتح في خرائط جوجل',
                    icon: Icons.map_rounded,
                    color: NovaColors.sky,
                    onPressed: () async {
                      final url = 'https://maps.google.com/?q=${Uri.encodeComponent(sub.gps)}';
                      Navigator.of(ctx).pop();
                      await openExternalUrl(url);
                    },
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    });
  }

  /* ---- 11. WhatsApp Reminder ---- */
  Future<void> _sendWhatsAppReminder(PppoeSubscriber sub) async {
    final msg = [
      '👋 مرحباً ${sub.displayTitle}',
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
    final macCtrl = TextEditingController(text: existing?.boundMac ?? '');

    final profList = _profiles.isNotEmpty ? _profiles : [existing?.profile ?? 'default'];
    String selectedProf = profList.contains(existing?.profile) ? existing!.profile : profList.first;

    _withPausedSheet(() {
      return showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setS) => Container(
            decoration: const BoxDecoration(
              color: Color(0xFF0C101B),
              borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
              border: Border(top: BorderSide(color: NovaColors.gold, width: 2)),
            ),
            padding: EdgeInsets.fromLTRB(16, 14, 16, 22 + MediaQuery.of(ctx).viewInsets.bottom),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          isAdd ? 'إضافة مشترك جديد' : 'تعديل الحساب (${existing.username})',
                          style: const TextStyle(color: NovaColors.goldLight, fontSize: 16, fontWeight: FontWeight.w900),
                        ),
                      ),
                      NovaIconButton(icon: Icons.close_rounded, onTap: () => Navigator.of(ctx).pop()),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (isAdd) ...[
                    Directionality(
                      textDirection: TextDirection.ltr,
                      child: TextField(
                        controller: userCtrl,
                        decoration: const InputDecoration(labelText: 'PPPoE Username', hintText: 'AHMAD'),
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  Row(
                    children: [
                      Expanded(
                        child: Directionality(
                          textDirection: TextDirection.ltr,
                          child: TextField(
                            controller: passCtrl,
                            decoration: const InputDecoration(labelText: 'كلمة المرور'),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: selectedProf,
                          dropdownColor: NovaColors.surface2,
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
                    decoration: const InputDecoration(labelText: 'الاسم الكامل للمشترك', hintText: 'مثال: أحمد محمد'),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: towerCtrl,
                          decoration: const InputDecoration(labelText: 'البرج / القطاع', hintText: 'موحسن'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: priceCtrl,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: const InputDecoration(labelText: 'السعر (\$)'),
                        ),
                      ),
                    ],
                  ),
                  if (_towers.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    SizedBox(
                      height: 32,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: _towers.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 6),
                        itemBuilder: (_, i) => InkWell(
                          onTap: () => setS(() => towerCtrl.text = _towers[i]),
                          child: NovaTag(text: '📡 ${_towers[i]}', color: NovaColors.sky, bgColor: NovaColors.skyBg),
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
                            keyboardType: TextInputType.phone,
                            decoration: const InputDecoration(labelText: 'واتساب', hintText: '9639...'),
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (!isAdd) ...[
                    const SizedBox(height: 10),
                    Directionality(
                      textDirection: TextDirection.ltr,
                      child: TextField(
                        controller: macCtrl,
                        decoration: InputDecoration(labelText: 'ربط الماك (Caller-ID)', hintText: existing.mac),
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  NovaGoldButton(
                    label: 'حفظ على الراوتر',
                    icon: Icons.check_rounded,
                    onPressed: () async {
                      final uname = isAdd ? userCtrl.text.trim() : existing.username;
                      final pwd = passCtrl.text.trim();
                      if (uname.isEmpty || (isAdd && pwd.isEmpty)) {
                        showNovaToast(ctx, 'أدخل اسم المستخدم وكلمة المرور', error: true);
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
                            'profile': selectedProf,
                            'caller-id': macCtrl.text.trim().toUpperCase(),
                            'comment': cmt,
                            if (pwd.isNotEmpty) 'password': pwd,
                          };
                          final r = await api.command('/ppp/secret/set', params);
                          if (!r.ok) throw Exception(r.error);
                        }

                        await NovaDb.instance.upsertMeta(uname, {
                          'full_name': fullCtrl.text.trim(),
                          'tower': tower,
                          'price': priceCtrl.text.trim(),
                          'expiry': expCtrl.text.trim(),
                          'script_tail': existing?.scriptTail ?? '',
                          'phone': phoneCtrl.text.trim(),
                        });
                      });

                      if (ok && mounted) {
                        showNovaToast(context, isAdd ? 'تم إنشاء حساب $uname ✓' : 'تم حفظ تعديلات $uname ✓');
                        await _refresh(silent: true);
                      }
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    });
  }

  /* ---- 13. Quick Add Tower ---- */
  void _openAddTowerDialog() {
    final ctrl = TextEditingController();
    _withPausedSheet(() {
      return showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF101624),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: const BorderSide(color: NovaColors.borderGold),
          ),
          title: const Text('إضافة برج جديد', style: TextStyle(color: NovaColors.goldLight, fontWeight: FontWeight.w900)),
          content: TextField(
            controller: ctrl,
            autofocus: true,
            decoration: const InputDecoration(labelText: 'اسم البرج / القطاع', hintText: 'مثال: موحسن الشرقي'),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('إلغاء', style: TextStyle(color: NovaColors.muted))),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: NovaColors.gold, foregroundColor: const Color(0xFF090C12)),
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
              child: const Text('إضافة', style: TextStyle(fontWeight: FontWeight.w900)),
            ),
          ],
        ),
      );
    });
  }

  /* ==================== HELPERS FOR 4-COLOR UI ==================== */

  Color _stateColor(ConnState s) {
    switch (s) {
      case ConnState.online:
        return NovaColors.online;
      case ConnState.offline:
        return NovaColors.offline;
      case ConnState.fresh:
        return NovaColors.fresh;
      case ConnState.disabled:
        return NovaColors.disabled;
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

  @override
  Widget build(BuildContext context) {
    final filtered = _filteredItems();
    final onlineCnt = _items.where((x) => x.connState == ConnState.online).length;
    final offlineCnt = _items.where((x) => x.connState == ConnState.offline).length;
    final freshCnt = _items.where((x) => x.connState == ConnState.fresh).length;
    final disCnt = _items.where((x) => x.connState == ConnState.disabled).length;
    final flapCnt = _items.where((x) => x.flaps >= 3).length;
    final expCnt = _items.where((x) => x.expiryInfo.kind == ExpiryKind.expired || x.expiryInfo.kind == ExpiryKind.soon).length;
    final turboCnt = _items.where((x) => x.turbo != null).length;

    return Scaffold(
      backgroundColor: NovaColors.bg,
      body: NovaScaffoldBg(
        child: SafeArea(
          child: Column(
            children: [
              // Sticky Luxury Top Header
              Container(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                decoration: const BoxDecoration(
                  color: Color(0xEB05070C),
                  border: Border(bottom: BorderSide(color: Color(0x33D4AF37))),
                ),
                child: Column(
                  children: [
                    // Row 1: Title & Action Buttons
                    Row(
                      children: [
                        NovaIconButton(icon: Icons.arrow_back_rounded, onTap: () => Navigator.of(context).pop()),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('البرودباند', style: TextStyle(color: NovaColors.goldLight, fontSize: 19, fontWeight: FontWeight.w900)),
                              Text(
                                'الإجمالي: ${_items.length}${_towerFilter.isNotEmpty ? ' • برج $_towerFilter' : ''}',
                                style: const TextStyle(color: NovaColors.muted, fontSize: 11.5, fontWeight: FontWeight.w700),
                              ),
                            ],
                          ),
                        ),
                        NovaIconButton(
                          icon: Icons.account_balance_wallet_rounded,
                          color: NovaColors.goldLight,
                          tooltip: 'صندوق التحصيل',
                          onTap: () => _withPausedSheet(() => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const BillingScreen()))),
                        ),
                        const SizedBox(width: 6),
                        NovaIconButton(
                          icon: Icons.cell_tower_rounded,
                          color: NovaColors.sky,
                          tooltip: 'غرفة الأبراج',
                          onTap: () async {
                            await _withPausedSheet(() => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const TowersScreen())));
                            if (mounted) _refresh(silent: true);
                          },
                        ),
                        const SizedBox(width: 6),
                        NovaIconButton(
                          icon: Icons.person_add_alt_1_rounded,
                          gold: true,
                          tooltip: 'مشترك جديد',
                          onTap: () => _openAddEditDialog(),
                        ),
                        const SizedBox(width: 6),
                        NovaIconButton(
                          icon: Icons.refresh_rounded,
                          onTap: _loading ? null : () => _refresh(),
                          tooltip: 'تحديث',
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),

                    // Row 2: 4 Clean Stat Boxes (Number stacked above label — NEVER overlaps!)
                    Row(
                      children: [
                        Expanded(child: _TopMiniStat(value: '$onlineCnt', label: 'شغّال', color: NovaColors.online)),
                        const SizedBox(width: 6),
                        Expanded(child: _TopMiniStat(value: '$offlineCnt', label: 'فاصل', color: NovaColors.offline)),
                        const SizedBox(width: 6),
                        Expanded(child: _TopMiniStat(value: '$freshCnt', label: 'جديد', color: NovaColors.fresh)),
                        const SizedBox(width: 6),
                        Expanded(
                          child: ValueListenableBuilder<double>(
                            valueListenable: _totalDlVN,
                            builder: (_, bps, __) => _TopMiniStat(
                              value: fmtMbps(bps),
                              label: 'السحب الحي',
                              color: NovaColors.goldLight,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 9),

                    // Row 3: Search Bar
                    TextField(
                      controller: _searchCtrl,
                      onChanged: (v) => setState(() => _search = v),
                      decoration: InputDecoration(
                        hintText: 'ابحث بالاسم، اليوزر، الآيبي، الماك أو البرج...',
                        prefixIcon: const Icon(Icons.search_rounded, color: NovaColors.gold),
                        suffixIcon: _search.isNotEmpty
                            ? IconButton(
                                icon: const Icon(Icons.clear_rounded, color: NovaColors.muted, size: 19),
                                onPressed: () {
                                  _searchCtrl.clear();
                                  setState(() => _search = '');
                                },
                              )
                            : null,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      ),
                    ),
                    const SizedBox(height: 8),

                    // Row 4: Status Filter Pills
                    SizedBox(
                      height: 36,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        children: [
                          _FilterPill('الكل (${_items.length})', _filter == 'all' && _outageUsersFilter == null, () => setState(() { _filter = 'all'; _outageUsersFilter = null; })),
                          _FilterPill('شغّال ($onlineCnt)', _filter == 'online', () => setState(() { _filter = 'online'; _outageUsersFilter = null; }), dot: NovaColors.online),
                          _FilterPill('فاصل ($offlineCnt)', _filter == 'offline', () => setState(() { _filter = 'offline'; _outageUsersFilter = null; }), dot: NovaColors.offline),
                          _FilterPill('جديد ($freshCnt)', _filter == 'fresh', () => setState(() { _filter = 'fresh'; _outageUsersFilter = null; }), dot: NovaColors.fresh),
                          if (flapCnt > 0)
                            _FilterPill('⚡ متقطّع ($flapCnt)', _filter == 'flapping', () => setState(() { _filter = 'flapping'; _outageUsersFilter = null; }), dot: NovaColors.warn),
                          _FilterPill('معطّل ($disCnt)', _filter == 'disabled', () => setState(() { _filter = 'disabled'; _outageUsersFilter = null; }), dot: NovaColors.disabled),
                          _FilterPill('منتهي ($expCnt)', _filter == 'expired', () => setState(() { _filter = 'expired'; _outageUsersFilter = null; })),
                          if (turboCnt > 0)
                            _FilterPill('⚡ Turbo ($turboCnt)', _filter == 'turbo', () => setState(() { _filter = 'turbo'; _outageUsersFilter = null; }), dot: NovaColors.sky),
                          _FilterPill('أعلى سحب', _filter == 'top', () => setState(() { _filter = 'top'; _outageUsersFilter = null; })),
                        ],
                      ),
                    ),

                    // Row 5: Towers Strip + "+ برج" Button
                    const SizedBox(height: 6),
                    SizedBox(
                      height: 33,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(left: 6),
                            child: InkWell(
                              onTap: _openAddTowerDialog,
                              borderRadius: BorderRadius.circular(999),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 12),
                                decoration: BoxDecoration(
                                  gradient: NovaColors.goldGradient,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: const Center(
                                  child: Text('+ برج', style: TextStyle(color: Color(0xFF090C12), fontSize: 12, fontWeight: FontWeight.w900)),
                                ),
                              ),
                            ),
                          ),
                          _TowerChip('كل الأبراج', _towerFilter.isEmpty, () => setState(() => _towerFilter = '')),
                          ..._towers.map((t) {
                            final cnt = _items.where((x) => x.tower == t).length;
                            return _TowerChip('📡 $t ($cnt)', _towerFilter == t, () => setState(() => _towerFilter = t));
                          }),
                        ],
                      ),
                    ),
                  ],
                ),
              ),

              // Tower Blackout Radar Banner (only when mass drop is detected)
              if (_outage != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(colors: [Color(0x45EF4444), Color(0x227F1D1D)]),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: NovaColors.offline, width: 1.4),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.warning_rounded, color: Color(0xFFFCA5A5), size: 20),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                '🚨 اشتباه سقوط ${_outage!.scopeLabel}: فصل ${_outage!.affectedUsers.length} مشتركين معاً (${fmtDropAgoAr(_outage!.agoSeconds)})',
                                style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w900),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: NovaGhostButton(
                                label: _outageUsersFilter != null ? 'عرض الكل' : 'عرض المتأثرين',
                                height: 34,
                                color: Colors.white,
                                borderColor: NovaColors.offline,
                                onPressed: () => setState(() {
                                  if (_outageUsersFilter != null) {
                                    _outageUsersFilter = null;
                                  } else {
                                    _outageUsersFilter = _outage!.affectedUsers.toSet();
                                  }
                                }),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: NovaGhostButton(
                                label: 'نسخ تنبيه واتساب',
                                height: 34,
                                color: NovaColors.goldLight,
                                borderColor: NovaColors.borderGold,
                                onPressed: () async {
                                  final txt = '⚠️ تنبيه صيانة: تم رصد انقطاع مفاجئ على ${_outage!.scopeLabel} شمل ${_outage!.affectedUsers.length} مشتركين (${fmtDropAgoAr(_outage!.agoSeconds)}) وجارٍ المتابعة الفنية فوراً.';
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

              // Main Subscriber List (ALL items — NO "Show more" button!)
              Expanded(
                child: _error.isNotEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(20),
                          child: NovaCard(
                            borderColor: NovaColors.offline,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(_error, style: const TextStyle(color: Color(0xFFFCA5A5)), textAlign: TextAlign.center),
                                const SizedBox(height: 12),
                                NovaGoldButton(label: 'إعادة المحاولة', onPressed: _refresh),
                              ],
                            ),
                          ),
                        ),
                      )
                    : _loading && _items.isEmpty
                        ? const Center(child: CircularProgressIndicator(color: NovaColors.goldLight))
                        : filtered.isEmpty
                            ? const Center(
                                child: Text('لا يوجد مشتركون مطابقون للفلتر الحالي', style: TextStyle(color: NovaColors.muted, fontSize: 14)),
                              )
                            : RefreshIndicator(
                                color: NovaColors.goldLight,
                                backgroundColor: NovaColors.surface2,
                                onRefresh: () => _refresh(),
                                child: ListView.builder(
                                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 26),
                                  itemCount: filtered.length,
                                  itemBuilder: (_, idx) => _buildSubCard(filtered[idx]),
                                ),
                              ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSubCard(PppoeSubscriber x) {
    final accent = _stateColor(x.connState);
    return Opacity(
      opacity: x.connState == ConnState.disabled ? 0.78 : 1.0,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 9),
        child: NovaCard(
          accentStripe: accent,
          borderColor: x.justDropped ? NovaColors.offline : NovaColors.border,
          padding: const EdgeInsets.fromLTRB(10, 12, 12, 12),
          onTap: () => _openSubscriberSheet(x),
          child: Row(
            children: [
              // Main info
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 9,
                          height: 9,
                          decoration: BoxDecoration(
                            color: accent,
                            shape: BoxShape.circle,
                            boxShadow: [BoxShadow(color: accent.withAlpha(170), blurRadius: 8)],
                          ),
                        ),
                        const SizedBox(width: 7),
                        LtrText(
                          x.username,
                          style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w900),
                        ),
                        if (x.fullName.isNotEmpty) ...[
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              '• ${x.fullName}',
                              style: const TextStyle(color: Color(0xFFE2E8F0), fontSize: 13.5, fontWeight: FontWeight.w700),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 7),
                    Wrap(
                      spacing: 5,
                      runSpacing: 5,
                      children: [
                        NovaTag(text: x.profile, color: NovaColors.goldLight, bgColor: NovaColors.goldBg, ltr: true),
                        if (x.connState == ConnState.offline)
                          NovaTag(
                            text: x.droppedSecondsAgo != null ? fmtDropAgoAr(x.droppedSecondsAgo!) : 'فاصل',
                            color: const Color(0xFFFCA5A5),
                            bgColor: NovaColors.offlineBg,
                          ),
                        if (x.connState == ConnState.fresh)
                          const NovaTag(text: '✨ جديد — لم يشتغل', color: NovaColors.fresh, bgColor: NovaColors.freshBg),
                        if (x.connState == ConnState.disabled)
                          NovaTag(
                            text: x.frozenDays > 0 ? '❄️ مجمّد (${x.frozenDays} ي)' : '⛔ معطّل',
                            color: x.frozenDays > 0 ? NovaColors.sky : const Color(0xFFCBD5E1),
                            bgColor: x.frozenDays > 0 ? NovaColors.skyBg : NovaColors.disabledBg,
                          ),
                        if (x.flaps >= 3)
                          NovaTag(text: '⚡ متقطّع ×${x.flaps}', color: NovaColors.warn, bgColor: NovaColors.warnBg),
                        if (x.tower.isNotEmpty)
                          NovaTag(text: '📡 ${x.tower}', color: NovaColors.sky, bgColor: NovaColors.skyBg),
                        if (x.price.isNotEmpty)
                          NovaTag(text: '${x.price}\$', ltr: true),
                        if (x.turbo != null)
                          NovaTag(text: '⚡ ${x.turbo!.maxLimit}', color: NovaColors.sky, bgColor: NovaColors.skyBg, ltr: true),
                        if (x.expiryInfo.label.isNotEmpty)
                          NovaTag(
                            text: x.expiryInfo.label,
                            color: x.expiryInfo.kind == ExpiryKind.expired
                                ? const Color(0xFFFCA5A5)
                                : (x.expiryInfo.kind == ExpiryKind.soon ? NovaColors.warn : const Color(0xFF86EFAC)),
                            bgColor: x.expiryInfo.kind == ExpiryKind.expired
                                ? NovaColors.offlineBg
                                : (x.expiryInfo.kind == ExpiryKind.soon ? NovaColors.warnBg : NovaColors.onlineBg),
                          ),
                        if (x.online && x.uptimeShort.isNotEmpty)
                          NovaTag(text: '⏱ ${x.uptimeShort}'),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),

              // Live 1s Circular Speed Gauge (listens ONLY to ValueNotifier)
              ValueListenableBuilder<Map<String, LiveSpeed>>(
                valueListenable: _speedsVN,
                builder: (_, spMap, __) {
                  final sp = spMap[x.username] ?? const LiveSpeed();
                  return GestureDetector(
                    onTap: x.online ? () => _openPingLab(x) : () => _openSubscriberSheet(x),
                    child: RepaintBoundary(child: _SpeedRing(online: x.online, speed: sp)),
                  );
                },
              ),
              const SizedBox(width: 6),
              Container(
                width: 34,
                height: 40,
                decoration: BoxDecoration(
                  color: const Color(0xFF141B2B),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: NovaColors.borderStrong),
                ),
                child: const Icon(Icons.more_vert_rounded, color: NovaColors.textSub, size: 19),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TopMiniStat extends StatelessWidget {
  final String value;
  final String label;
  final Color color;

  const _TopMiniStat({required this.value, required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 4),
      decoration: BoxDecoration(
        gradient: NovaColors.cardGradient,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: NovaColors.border),
      ),
      child: Column(
        children: [
          LtrText(value, style: TextStyle(color: color, fontSize: 16.5, fontWeight: FontWeight.w900), maxLines: 1, overflow: TextOverflow.ellipsis),
          const SizedBox(height: 2),
          Text(label, style: const TextStyle(color: NovaColors.textSub, fontSize: 10.5, fontWeight: FontWeight.w700), maxLines: 1, overflow: TextOverflow.ellipsis),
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
    return Padding(
      padding: const EdgeInsets.only(left: 6),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 13),
          decoration: BoxDecoration(
            gradient: active ? NovaColors.goldGradient : null,
            color: active ? null : const Color(0xFF141B2B),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: active ? NovaColors.goldLight : NovaColors.borderStrong),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (dot != null && !active) ...[
                Container(width: 7, height: 7, decoration: BoxDecoration(color: dot, shape: BoxShape.circle)),
                const SizedBox(width: 6),
              ],
              Text(
                label,
                style: TextStyle(
                  color: active ? const Color(0xFF090C12) : NovaColors.text,
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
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
    return Padding(
      padding: const EdgeInsets.only(left: 6),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: active ? NovaColors.sky : const Color(0x1838BDF8),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: active ? const Color(0xFF7DD3FC) : const Color(0x4538BDF8)),
          ),
          child: Center(
            child: Text(
              label,
              style: TextStyle(
                color: active ? const Color(0xFF061522) : const Color(0xFF93C5FD),
                fontSize: 11.5,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SpeedRing extends StatelessWidget {
  final bool online;
  final LiveSpeed speed;

  const _SpeedRing({required this.online, required this.speed});

  @override
  Widget build(BuildContext context) {
    final dl = fmtSpeedParts(speed.dlBps);
    final ul = fmtSpeedParts(speed.ulBps);
    final pct = online ? (speed.dlBps / 6000000.0).clamp(0.06, 1.0) : 0.0;
    final col = !online
        ? const Color(0xFF334155)
        : (speed.dlBps >= 3500000
            ? NovaColors.offline
            : (speed.dlBps >= 1500000 ? NovaColors.warn : NovaColors.online));

    return SizedBox(
      width: 58,
      child: Column(
        children: [
          SizedBox(
            width: 52,
            height: 52,
            child: CustomPaint(
              painter: _RingPainter(pct: pct, color: col),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    LtrText(dl.value, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w900)),
                    LtrText(dl.unit, style: const TextStyle(color: NovaColors.muted, fontSize: 8, fontWeight: FontWeight.w700)),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 2),
          LtrText(
            '↑ ${ul.value}${ul.unit == 'Mbps' ? 'M' : 'K'}',
            style: const TextStyle(color: NovaColors.textSub, fontSize: 9.5, fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  final double pct;
  final Color color;
  _RingPainter({required this.pct, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (size.width / 2) - 4;
    final track = Paint()
      ..color = const Color(0x1CFFFFFF)
      ..strokeWidth = 4.4
      ..style = PaintingStyle.stroke;
    canvas.drawCircle(center, radius, track);

    if (pct > 0) {
      final arc = Paint()
        ..color = color
        ..strokeWidth = 4.4
        ..strokeCap = StrokeCap.round
        ..style = PaintingStyle.stroke;
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        -math.pi / 2,
        2 * math.pi * pct,
        false,
        arc,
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
  final VoidCallback? onTap;

  const _SheetTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.color,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: onTap == null ? 0.45 : 1.0,
      child: NovaCard(
        onTap: onTap,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        radius: 14,
        borderColor: color.withAlpha(75),
        child: Row(
          children: [
            Icon(icon, color: color, size: 22),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(title, style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w900), maxLines: 1, overflow: TextOverflow.ellipsis),
                  Text(subtitle, style: const TextStyle(color: NovaColors.muted, fontSize: 10.5), maxLines: 1, overflow: TextOverflow.ellipsis),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _UtilBtn extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool enabled;

  const _UtilBtn({
    required this.icon,
    required this.label,
    required this.onTap,
    this.enabled = true,
  });

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: enabled ? 1.0 : 0.4,
      child: NovaCard(
        onTap: enabled ? onTap : null,
        padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 4),
        radius: 13,
        borderColor: NovaColors.borderStrong,
        child: Column(
          children: [
            Icon(icon, color: NovaColors.goldLight, size: 20),
            const SizedBox(height: 4),
            Text(label, style: const TextStyle(color: NovaColors.text, fontSize: 11.5, fontWeight: FontWeight.w800)),
          ],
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
    final sub = widget.subscriber;
    final blockedIcmp = !_loading && _recv == 0 && sub.online;
    final statusLabel = blockedIcmp
        ? 'متصل فعلياً (الراوتر يحجب ICMP مثل TP-Link)'
        : (_loss > 0 || _avg > 65 || _jitter > 22)
            ? 'غير مستقر / ضعف إشارة'
            : (_avg <= 15 ? 'ممتاز جداً' : 'جيد ومستقر');
    final statusColor = blockedIcmp
        ? NovaColors.sky
        : (_loss > 0 || _avg > 65)
            ? NovaColors.warn
            : NovaColors.online;

    return Container(
      decoration: const BoxDecoration(
        color: Color(0xFF0C101B),
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(top: BorderSide(color: NovaColors.gold, width: 2)),
      ),
      padding: EdgeInsets.fromLTRB(16, 16, 16, 22 + MediaQuery.of(context).padding.bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('مختبر الاستجابة (Ping Lab)', style: TextStyle(color: NovaColors.goldLight, fontSize: 16, fontWeight: FontWeight.w900)),
                    LtrText('${sub.username}  •  ${sub.ip}', style: const TextStyle(color: NovaColors.muted, fontSize: 12)),
                  ],
                ),
              ),
              NovaIconButton(icon: Icons.close_rounded, onTap: () => Navigator.of(context).pop()),
            ],
          ),
          const SizedBox(height: 14),
          if (_loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 26),
              child: Center(child: CircularProgressIndicator(color: NovaColors.goldLight)),
            )
          else ...[
            Center(child: NovaTag(text: statusLabel, color: statusColor, bgColor: statusColor.withAlpha(32))),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(child: _TopMiniStat(value: _recv > 0 ? '${_f(_avg)}ms' : '—', label: 'المتوسط', color: NovaColors.goldLight)),
                const SizedBox(width: 8),
                Expanded(child: _TopMiniStat(value: _recv > 0 ? '${_f(_jitter)}ms' : '—', label: 'الاهتزاز', color: NovaColors.sky)),
                const SizedBox(width: 8),
                Expanded(child: _TopMiniStat(value: '$_loss%', label: 'الفقدان', color: _loss > 0 ? NovaColors.offline : NovaColors.online)),
              ],
            ),
            if (_samples.isNotEmpty) ...[
              const SizedBox(height: 10),
              Center(
                child: LtrText(
                  _samples.map((e) => '${_f(e)}ms').join('  •  '),
                  style: const TextStyle(color: NovaColors.textSub, fontSize: 12),
                ),
              ),
            ],
            const SizedBox(height: 14),
            NovaGoldButton(label: 'إعادة الفحص', icon: Icons.refresh_rounded, onPressed: _run),
          ],
        ],
      ),
    );
  }
}
,
                    if (payment.days > 0) 'التمديد: ${payment.days} يوم',
                    if (payment.newExpiry.isNotEmpty) 'الانتهاء: ${payment.newExpiry}',
                    'العملية: ${payment.kind == 'renew' ? 'دفع وتمديد' : 'تسجيل دفع'}',
                    'التاريخ: ${payment.createdAt}',
                  ].join('\n');
                  return ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('${payment.amount.toStringAsFixed(payment.amount % 1 == 0 ? 0 : 2)} $', style: const TextStyle(color: NovaColors.online, fontWeight: FontWeight.w900)),
                    subtitle: Text('${payment.createdAt} • ${payment.days > 0 ? '+${payment.days} يوم' : 'دفع فقط'}', style: const TextStyle(color: NovaColors.muted, fontSize: 11)),
                    trailing: Wrap(spacing: 2, children: [
                      IconButton(tooltip: 'نسخ الإيصال', icon: const Icon(Icons.copy_rounded, color: NovaColors.goldLight, size: 19), onPressed: () async { await copyToClipboard(receipt); if (ctx.mounted) showNovaToast(ctx, 'تم نسخ الإيصال'); }),
                      IconButton(tooltip: 'إرسال واتساب', icon: const Icon(Icons.chat_rounded, color: NovaColors.online, size: 20), onPressed: sub.phone.trim().isEmpty ? null : () async { final phone = sub.phone.replaceAll(RegExp(r'[^0-9]'), ''); await openExternalUrl('https://wa.me/$phone?text=${Uri.encodeComponent(receipt)}'); }),
                    ]),
                  );
                },
              )),
            const SizedBox(height: 8),
            NovaGhostButton(label: 'إغلاق', icon: Icons.close_rounded, onPressed: () => Navigator.of(ctx).pop()),
          ]),
        ),
      );
    });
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
            final days = int.tryParse(daysCtrl.text.trim()) ?? 0;
            final previewExpiry = days > 0 ? addDaysIso(sub.expiry, days, fromToday: fromToday) : sub.expiry;

            return Container(
              decoration: const BoxDecoration(
                color: Color(0xFF0C101B),
                borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
                border: Border(top: BorderSide(color: NovaColors.gold, width: 2)),
              ),
              padding: EdgeInsets.fromLTRB(16, 14, 16, 22 + MediaQuery.of(ctx).viewInsets.bottom),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'تسجيل الدفع — ${sub.displayTitle}',
                            style: const TextStyle(color: NovaColors.goldLight, fontSize: 16, fontWeight: FontWeight.w900),
                          ),
                        ),
                        NovaIconButton(icon: Icons.close_rounded, onTap: () => Navigator.of(ctx).pop()),
                      ],
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: amtCtrl,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(
                        labelText: 'المبلغ المستلم (\$)',
                        prefixIcon: Icon(Icons.attach_money_rounded, color: NovaColors.online),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: daysCtrl,
                      keyboardType: TextInputType.number,
                      onChanged: (_) => setS(() {}),
                      decoration: const InputDecoration(
                        labelText: 'عدد أيام التمديد (0 = تسجيل دفع فقط)',
                        prefixIcon: Icon(Icons.calendar_today_rounded, color: NovaColors.gold),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [0, 7, 15, 30, 60].map((d) {
                        final active = days == d;
                        return InkWell(
                          onTap: () => setS(() => daysCtrl.text = d.toString()),
                          borderRadius: BorderRadius.circular(10),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                            decoration: BoxDecoration(
                              gradient: active ? NovaColors.goldGradient : null,
                              color: active ? null : const Color(0xFF141B2B),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: active ? NovaColors.goldLight : NovaColors.borderStrong),
                            ),
                            child: Text(
                              d == 0 ? '0 (دفع فقط)' : '$d يوم',
                              style: TextStyle(
                                color: active ? const Color(0xFF090C12) : NovaColors.text,
                                fontSize: 12,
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
                            child: NovaGhostButton(
                              label: 'فوق الانتهاء الحالي',
                              height: 38,
                              color: !fromToday ? NovaColors.goldLight : NovaColors.muted,
                              borderColor: !fromToday ? NovaColors.gold : NovaColors.border,
                              onPressed: () => setS(() => fromToday = false),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: NovaGhostButton(
                              label: 'من اليوم',
                              height: 38,
                              color: fromToday ? NovaColors.goldLight : NovaColors.muted,
                              borderColor: fromToday ? NovaColors.gold : NovaColors.border,
                              onPressed: () => setS(() => fromToday = true),
                            ),
                          ),
                        ],
                      ),
                    ],

                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.all(11),
                      decoration: BoxDecoration(
                        color: const Color(0xFF121826),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: NovaColors.borderGold),
                      ),
                      child: Text(
                        days <= 0
                            ? 'سيُحفظ الدفع في الصندوق فقط — لن يتغير تاريخ الانتهاء أو تعليق الراوتر.'
                            : 'تاريخ الانتهاء الجديد: $previewExpiry (+$days يوم)',
                        style: const TextStyle(color: NovaColors.goldLight, fontSize: 12.5, fontWeight: FontWeight.w800),
                      ),
                    ),

                    if (sub.disabled) ...[
                      const SizedBox(height: 6),
                      CheckboxListTile(
                        value: enableIfDisabled,
                        onChanged: (v) => setS(() => enableIfDisabled = v ?? false),
                        activeColor: NovaColors.gold,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('تفعيل الحساب المعطّل تلقائياً', style: TextStyle(color: NovaColors.text, fontSize: 13)),
                      ),
                    ],

                    const SizedBox(height: 14),
                    NovaGoldButton(
                      label: days <= 0 ? 'تأكيد تسجيل الدفع' : 'تأكيد الدفع والتمديد',
                      icon: Icons.check_circle_rounded,
                      gradient: NovaColors.okGradient,
                      textColor: const Color(0xFF031B0D),
                      onPressed: () async {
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
              ),
            );
          },
        ),
      );
    });
  }

  /* ---- 2. Ping Lab (with TP-Link ICMP awareness) ---- */
  void _openPingLab(PppoeSubscriber sub) {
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
        backgroundColor: Colors.transparent,
        builder: (ctx) => Container(
          decoration: const BoxDecoration(
            color: Color(0xFF0C101B),
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
            border: Border(top: BorderSide(color: NovaColors.gold, width: 2)),
          ),
          padding: EdgeInsets.fromLTRB(16, 16, 16, 22 + MediaQuery.of(ctx).padding.bottom),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('⚡ Turbo Boost — ${sub.username}', style: const TextStyle(color: NovaColors.goldLight, fontSize: 16, fontWeight: FontWeight.w900)),
              const SizedBox(height: 4),
              LtrText('Target: ${sub.ip}/32', style: const TextStyle(color: NovaColors.muted, fontSize: 12)),
              const SizedBox(height: 14),
              GridView.count(
                crossAxisCount: 2,
                shrinkWrap: true,
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
                childAspectRatio: 2.8,
                children: ['4M/4M', '8M/8M', '15M/15M', '30M/30M'].map((lim) {
                  return NovaGoldButton(
                    label: lim,
                    height: 44,
                    onPressed: () {
                      Navigator.of(ctx).pop();
                      _applyTurbo(sub, lim);
                    },
                  );
                }).toList(),
              ),
              if (sub.turbo != null) ...[
                const SizedBox(height: 10),
                NovaGoldButton(
                  label: 'إيقاف Turbo Boost',
                  gradient: NovaColors.dangerGradient,
                  textColor: Colors.white,
                  onPressed: () {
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
      showNovaToast(context, maxLimit.isNotEmpty ? 'تم تفعيل Turbo Boost ($maxLimit) ⚡' : 'تم إيقاف Turbo Boost ✓');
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
        backgroundColor: Colors.transparent,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setS) => Container(
            decoration: const BoxDecoration(
              color: Color(0xFF0C101B),
              borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
              border: Border(top: BorderSide(color: NovaColors.gold, width: 2)),
            ),
            padding: EdgeInsets.fromLTRB(16, 16, 16, 22 + MediaQuery.of(ctx).padding.bottom),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('تغيير باقة ${sub.username}', style: const TextStyle(color: NovaColors.goldLight, fontSize: 16, fontWeight: FontWeight.w900)),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  value: selected,
                  dropdownColor: NovaColors.surface2,
                  decoration: const InputDecoration(labelText: 'الباقة الجديدة'),
                  items: allProfs.map((p) => DropdownMenuItem(value: p, child: LtrText(p))).toList(),
                  onChanged: (v) {
                    if (v != null) setS(() => selected = v);
                  },
                ),
                const SizedBox(height: 14),
                NovaGoldButton(
                  label: 'حفظ وإعادة ربط الجلسة فوراً',
                  onPressed: () async {
                    Navigator.of(ctx).pop();
                    final ok = await _runOp(() async {
                      final r = await MikroTikClient.instance.command('/ppp/secret/set', {'.id': sub.secretId, 'profile': selected});
                      if (!r.ok) throw Exception(r.error);
                      if (sub.activeId.isNotEmpty) {
                        await MikroTikClient.instance.command('/ppp/active/remove', {'.id': sub.activeId});
                      }
                    });
                    if (ok && mounted) {
                      showNovaToast(context, 'تم تغيير الباقة إلى $selected ✓');
                      await _refresh(silent: true);
                    }
                  },
                ),
                const SizedBox(height: 8),
                NovaGhostButton(
                  label: 'حفظ بدون قطع الجلسة',
                  onPressed: () async {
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
          ),
        ),
      );
    });
  }

  /* ---- 5. Kick / Disable / Enable ---- */
  void _openCutDisableDialog(PppoeSubscriber sub) {
    _withPausedSheet(() {
      return showModalBottomSheet<void>(
        context: context,
        backgroundColor: Colors.transparent,
        builder: (ctx) => Container(
          decoration: const BoxDecoration(
            color: Color(0xFF0C101B),
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
            border: Border(top: BorderSide(color: NovaColors.gold, width: 2)),
          ),
          padding: EdgeInsets.fromLTRB(16, 16, 16, 22 + MediaQuery.of(ctx).padding.bottom),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('إدارة اتصال ${sub.username}', style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w900)),
              const SizedBox(height: 14),
              if (sub.online) ...[
                NovaGoldButton(
                  label: 'قطع الجلسة الحالية فقط',
                  icon: Icons.refresh_rounded,
                  onPressed: () async {
                    Navigator.of(ctx).pop();
                    final ok = await _runOp(() async {
                      final r = await MikroTikClient.instance.command('/ppp/active/remove', {'.id': sub.activeId});
                      if (!r.ok) throw Exception(r.error);
                    });
                    if (ok && mounted) {
                      showNovaToast(context, 'تم قطع جلسة ${sub.username} ✓');
                      await _refresh(silent: true);
                    }
                  },
                ),
                const SizedBox(height: 8),
              ],
              if (sub.disabled)
                NovaGoldButton(
                  label: 'تفعيل الحساب الآن',
                  icon: Icons.check_circle_rounded,
                  gradient: NovaColors.okGradient,
                  textColor: const Color(0xFF031B0D),
                  onPressed: () async {
                    Navigator.of(ctx).pop();
                    final ok = await _runOp(() async {
                      final r = await MikroTikClient.instance.command('/ppp/secret/set', {'.id': sub.secretId, 'disabled': 'no'});
                      if (!r.ok) throw Exception(r.error);
                    });
                    if (ok && mounted) {
                      showNovaToast(context, 'تم تفعيل حساب ${sub.username} ✓');
                      await _refresh(silent: true);
                    }
                  },
                )
              else
                NovaGoldButton(
                  label: 'تعطيل الحساب وقطع الاتصال',
                  icon: Icons.block_rounded,
                  gradient: NovaColors.dangerGradient,
                  textColor: Colors.white,
                  onPressed: () async {
                    Navigator.of(ctx).pop();
                    final ok = await _runOp(() async {
                      final r = await MikroTikClient.instance.command('/ppp/secret/set', {'.id': sub.secretId, 'disabled': 'yes'});
                      if (!r.ok) throw Exception(r.error);
                      if (sub.activeId.isNotEmpty) {
                        await MikroTikClient.instance.command('/ppp/active/remove', {'.id': sub.activeId});
                      }
                    });
                    if (ok && mounted) {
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
      showNovaToast(context, locking ? 'تم قفل الحساب على الماك $targetMac 🔒' : 'تم فك قفل الماك 🔓');
      await _refresh(silent: true);
    }
  }

  /* ---- 7. Smart Freeze / Unfreeze ---- */
  Future<void> _toggleFreeze(PppoeSubscriber sub) async {
    if (sub.frozenDays > 0) {
      // Unfreeze and restore saved days from today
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
        showNovaToast(context, 'تم فك التجميد وتمديد ${sub.frozenDays} يوماً حتى $newExp 🔥');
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
        showNovaToast(context, 'تم تجميد الاشتراك وحفظ $rem يوماً ❄️');
        await _refresh(silent: true);
      }
    }
  }

  /* ---- 8. Safe Delete Account ---- */
  void _confirmDeleteAccount(PppoeSubscriber sub) {
    _withPausedSheet(() {
      return showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF101624),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: const BorderSide(color: NovaColors.offline, width: 1.4),
          ),
          title: const Text('حذف الحساب نهائياً', style: TextStyle(color: Color(0xFFFCA5A5), fontWeight: FontWeight.w900)),
          content: Text(
            'سيتم طرد الجلسة وحذف الحساب "${sub.username}" (${sub.displayTitle}) من الراوتر نهائياً.\nملاحظة: دفعاته السابقة ستبقى محفوظة في صندوق التحصيل.',
            style: const TextStyle(color: NovaColors.textSub, fontSize: 13.5, height: 1.5),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('إلغاء', style: TextStyle(color: NovaColors.muted, fontWeight: FontWeight.w800)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: NovaColors.offline, foregroundColor: Colors.white),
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
                  showNovaToast(context, 'تم حذف حساب ${sub.username} نهائياً ✓');
                  await _refresh(silent: true);
                }
              },
              child: const Text('حذف نهائي', style: TextStyle(fontWeight: FontWeight.w900)),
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
        builder: (ctx) => Container(
          decoration: const BoxDecoration(
            color: Color(0xFF0C101B),
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
            border: Border(top: BorderSide(color: NovaColors.gold, width: 2)),
          ),
          padding: EdgeInsets.fromLTRB(16, 16, 16, 22 + MediaQuery.of(ctx).viewInsets.bottom),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('راوتر المشترك', style: TextStyle(color: NovaColors.goldLight, fontSize: 16.5, fontWeight: FontWeight.w900)),
                const SizedBox(height: 12),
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
                      child: NovaGoldButton(
                        label: 'فتح بالمتصفح',
                        icon: Icons.open_in_browser_rounded,
                        onPressed: () async {
                          final rawP = portCtrl.text.replaceAll(RegExp(r'[^0-9]'), '');
                          final pNum = int.tryParse(rawP);
                          final port = (pNum != null && pNum >= 1 && pNum <= 65535) ? pNum.toString() : '80';
                          await NovaDb.instance.upsertMeta(sub.username, {'router_port': port});
                          final url = 'http://${sub.ip}${port == '80' ? '' : ':$port'}';
                          Navigator.of(ctx).pop();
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
                      child: NovaGhostButton(
                        label: 'نسخ IP',
                        icon: Icons.copy_rounded,
                        onPressed: () async {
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
        builder: (ctx) => Container(
          decoration: const BoxDecoration(
            color: Color(0xFF0C101B),
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
            border: Border(top: BorderSide(color: NovaColors.gold, width: 2)),
          ),
          padding: EdgeInsets.fromLTRB(16, 16, 16, 22 + MediaQuery.of(ctx).viewInsets.bottom),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('موقع GPS — ${sub.username}', style: const TextStyle(color: NovaColors.goldLight, fontSize: 16, fontWeight: FontWeight.w900)),
                const SizedBox(height: 12),
                Directionality(
                  textDirection: TextDirection.ltr,
                  child: TextField(
                    controller: gpsCtrl,
                    decoration: const InputDecoration(labelText: 'الإحداثيات (Lat,Lng)', hintText: '35.3358,40.1408'),
                  ),
                ),
                const SizedBox(height: 12),
                NovaGoldButton(
                  label: 'حفظ الموقع',
                  icon: Icons.save_rounded,
                  onPressed: () async {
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
                  NovaGhostButton(
                    label: 'فتح في خرائط جوجل',
                    icon: Icons.map_rounded,
                    color: NovaColors.sky,
                    onPressed: () async {
                      final url = 'https://maps.google.com/?q=${Uri.encodeComponent(sub.gps)}';
                      Navigator.of(ctx).pop();
                      await openExternalUrl(url);
                    },
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    });
  }

  /* ---- 11. WhatsApp Reminder ---- */
  Future<void> _sendWhatsAppReminder(PppoeSubscriber sub) async {
    final msg = [
      '👋 مرحباً ${sub.displayTitle}',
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
    final macCtrl = TextEditingController(text: existing?.boundMac ?? '');

    final profList = _profiles.isNotEmpty ? _profiles : [existing?.profile ?? 'default'];
    String selectedProf = profList.contains(existing?.profile) ? existing!.profile : profList.first;

    _withPausedSheet(() {
      return showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setS) => Container(
            decoration: const BoxDecoration(
              color: Color(0xFF0C101B),
              borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
              border: Border(top: BorderSide(color: NovaColors.gold, width: 2)),
            ),
            padding: EdgeInsets.fromLTRB(16, 14, 16, 22 + MediaQuery.of(ctx).viewInsets.bottom),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          isAdd ? 'إضافة مشترك جديد' : 'تعديل الحساب (${existing.username})',
                          style: const TextStyle(color: NovaColors.goldLight, fontSize: 16, fontWeight: FontWeight.w900),
                        ),
                      ),
                      NovaIconButton(icon: Icons.close_rounded, onTap: () => Navigator.of(ctx).pop()),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (isAdd) ...[
                    Directionality(
                      textDirection: TextDirection.ltr,
                      child: TextField(
                        controller: userCtrl,
                        decoration: const InputDecoration(labelText: 'PPPoE Username', hintText: 'AHMAD'),
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  Row(
                    children: [
                      Expanded(
                        child: Directionality(
                          textDirection: TextDirection.ltr,
                          child: TextField(
                            controller: passCtrl,
                            decoration: const InputDecoration(labelText: 'كلمة المرور'),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: selectedProf,
                          dropdownColor: NovaColors.surface2,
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
                    decoration: const InputDecoration(labelText: 'الاسم الكامل للمشترك', hintText: 'مثال: أحمد محمد'),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: towerCtrl,
                          decoration: const InputDecoration(labelText: 'البرج / القطاع', hintText: 'موحسن'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: priceCtrl,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: const InputDecoration(labelText: 'السعر (\$)'),
                        ),
                      ),
                    ],
                  ),
                  if (_towers.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    SizedBox(
                      height: 32,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: _towers.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 6),
                        itemBuilder: (_, i) => InkWell(
                          onTap: () => setS(() => towerCtrl.text = _towers[i]),
                          child: NovaTag(text: '📡 ${_towers[i]}', color: NovaColors.sky, bgColor: NovaColors.skyBg),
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
                            keyboardType: TextInputType.phone,
                            decoration: const InputDecoration(labelText: 'واتساب', hintText: '9639...'),
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (!isAdd) ...[
                    const SizedBox(height: 10),
                    Directionality(
                      textDirection: TextDirection.ltr,
                      child: TextField(
                        controller: macCtrl,
                        decoration: InputDecoration(labelText: 'ربط الماك (Caller-ID)', hintText: existing.mac),
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  NovaGoldButton(
                    label: 'حفظ على الراوتر',
                    icon: Icons.check_rounded,
                    onPressed: () async {
                      final uname = isAdd ? userCtrl.text.trim() : existing.username;
                      final pwd = passCtrl.text.trim();
                      if (uname.isEmpty || (isAdd && pwd.isEmpty)) {
                        showNovaToast(ctx, 'أدخل اسم المستخدم وكلمة المرور', error: true);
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
                            'profile': selectedProf,
                            'caller-id': macCtrl.text.trim().toUpperCase(),
                            'comment': cmt,
                            if (pwd.isNotEmpty) 'password': pwd,
                          };
                          final r = await api.command('/ppp/secret/set', params);
                          if (!r.ok) throw Exception(r.error);
                        }

                        await NovaDb.instance.upsertMeta(uname, {
                          'full_name': fullCtrl.text.trim(),
                          'tower': tower,
                          'price': priceCtrl.text.trim(),
                          'expiry': expCtrl.text.trim(),
                          'script_tail': existing?.scriptTail ?? '',
                          'phone': phoneCtrl.text.trim(),
                        });
                      });

                      if (ok && mounted) {
                        showNovaToast(context, isAdd ? 'تم إنشاء حساب $uname ✓' : 'تم حفظ تعديلات $uname ✓');
                        await _refresh(silent: true);
                      }
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    });
  }

  /* ---- 13. Quick Add Tower ---- */
  void _openAddTowerDialog() {
    final ctrl = TextEditingController();
    _withPausedSheet(() {
      return showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF101624),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: const BorderSide(color: NovaColors.borderGold),
          ),
          title: const Text('إضافة برج جديد', style: TextStyle(color: NovaColors.goldLight, fontWeight: FontWeight.w900)),
          content: TextField(
            controller: ctrl,
            autofocus: true,
            decoration: const InputDecoration(labelText: 'اسم البرج / القطاع', hintText: 'مثال: موحسن الشرقي'),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('إلغاء', style: TextStyle(color: NovaColors.muted))),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: NovaColors.gold, foregroundColor: const Color(0xFF090C12)),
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
              child: const Text('إضافة', style: TextStyle(fontWeight: FontWeight.w900)),
            ),
          ],
        ),
      );
    });
  }

  /* ==================== HELPERS FOR 4-COLOR UI ==================== */

  Color _stateColor(ConnState s) {
    switch (s) {
      case ConnState.online:
        return NovaColors.online;
      case ConnState.offline:
        return NovaColors.offline;
      case ConnState.fresh:
        return NovaColors.fresh;
      case ConnState.disabled:
        return NovaColors.disabled;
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

  @override
  Widget build(BuildContext context) {
    final filtered = _filteredItems();
    final onlineCnt = _items.where((x) => x.connState == ConnState.online).length;
    final offlineCnt = _items.where((x) => x.connState == ConnState.offline).length;
    final freshCnt = _items.where((x) => x.connState == ConnState.fresh).length;
    final disCnt = _items.where((x) => x.connState == ConnState.disabled).length;
    final flapCnt = _items.where((x) => x.flaps >= 3).length;
    final expCnt = _items.where((x) => x.expiryInfo.kind == ExpiryKind.expired || x.expiryInfo.kind == ExpiryKind.soon).length;
    final turboCnt = _items.where((x) => x.turbo != null).length;

    return Scaffold(
      backgroundColor: NovaColors.bg,
      body: NovaScaffoldBg(
        child: SafeArea(
          child: Column(
            children: [
              // Sticky Luxury Top Header
              Container(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                decoration: const BoxDecoration(
                  color: Color(0xEB05070C),
                  border: Border(bottom: BorderSide(color: Color(0x33D4AF37))),
                ),
                child: Column(
                  children: [
                    // Row 1: Title & Action Buttons
                    Row(
                      children: [
                        NovaIconButton(icon: Icons.arrow_back_rounded, onTap: () => Navigator.of(context).pop()),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('البرودباند', style: TextStyle(color: NovaColors.goldLight, fontSize: 19, fontWeight: FontWeight.w900)),
                              Text(
                                'الإجمالي: ${_items.length}${_towerFilter.isNotEmpty ? ' • برج $_towerFilter' : ''}',
                                style: const TextStyle(color: NovaColors.muted, fontSize: 11.5, fontWeight: FontWeight.w700),
                              ),
                            ],
                          ),
                        ),
                        NovaIconButton(
                          icon: Icons.account_balance_wallet_rounded,
                          color: NovaColors.goldLight,
                          tooltip: 'صندوق التحصيل',
                          onTap: () => _withPausedSheet(() => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const BillingScreen()))),
                        ),
                        const SizedBox(width: 6),
                        NovaIconButton(
                          icon: Icons.cell_tower_rounded,
                          color: NovaColors.sky,
                          tooltip: 'غرفة الأبراج',
                          onTap: () async {
                            await _withPausedSheet(() => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const TowersScreen())));
                            if (mounted) _refresh(silent: true);
                          },
                        ),
                        const SizedBox(width: 6),
                        NovaIconButton(
                          icon: Icons.person_add_alt_1_rounded,
                          gold: true,
                          tooltip: 'مشترك جديد',
                          onTap: () => _openAddEditDialog(),
                        ),
                        const SizedBox(width: 6),
                        NovaIconButton(
                          icon: Icons.refresh_rounded,
                          onTap: _loading ? null : () => _refresh(),
                          tooltip: 'تحديث',
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),

                    // Row 2: 4 Clean Stat Boxes (Number stacked above label — NEVER overlaps!)
                    Row(
                      children: [
                        Expanded(child: _TopMiniStat(value: '$onlineCnt', label: 'شغّال', color: NovaColors.online)),
                        const SizedBox(width: 6),
                        Expanded(child: _TopMiniStat(value: '$offlineCnt', label: 'فاصل', color: NovaColors.offline)),
                        const SizedBox(width: 6),
                        Expanded(child: _TopMiniStat(value: '$freshCnt', label: 'جديد', color: NovaColors.fresh)),
                        const SizedBox(width: 6),
                        Expanded(
                          child: ValueListenableBuilder<double>(
                            valueListenable: _totalDlVN,
                            builder: (_, bps, __) => _TopMiniStat(
                              value: fmtMbps(bps),
                              label: 'السحب الحي',
                              color: NovaColors.goldLight,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 9),

                    // Row 3: Search Bar
                    TextField(
                      controller: _searchCtrl,
                      onChanged: (v) => setState(() => _search = v),
                      decoration: InputDecoration(
                        hintText: 'ابحث بالاسم، اليوزر، الآيبي، الماك أو البرج...',
                        prefixIcon: const Icon(Icons.search_rounded, color: NovaColors.gold),
                        suffixIcon: _search.isNotEmpty
                            ? IconButton(
                                icon: const Icon(Icons.clear_rounded, color: NovaColors.muted, size: 19),
                                onPressed: () {
                                  _searchCtrl.clear();
                                  setState(() => _search = '');
                                },
                              )
                            : null,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      ),
                    ),
                    const SizedBox(height: 8),

                    // Row 4: Status Filter Pills
                    SizedBox(
                      height: 36,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        children: [
                          _FilterPill('الكل (${_items.length})', _filter == 'all' && _outageUsersFilter == null, () => setState(() { _filter = 'all'; _outageUsersFilter = null; })),
                          _FilterPill('شغّال ($onlineCnt)', _filter == 'online', () => setState(() { _filter = 'online'; _outageUsersFilter = null; }), dot: NovaColors.online),
                          _FilterPill('فاصل ($offlineCnt)', _filter == 'offline', () => setState(() { _filter = 'offline'; _outageUsersFilter = null; }), dot: NovaColors.offline),
                          _FilterPill('جديد ($freshCnt)', _filter == 'fresh', () => setState(() { _filter = 'fresh'; _outageUsersFilter = null; }), dot: NovaColors.fresh),
                          if (flapCnt > 0)
                            _FilterPill('⚡ متقطّع ($flapCnt)', _filter == 'flapping', () => setState(() { _filter = 'flapping'; _outageUsersFilter = null; }), dot: NovaColors.warn),
                          _FilterPill('معطّل ($disCnt)', _filter == 'disabled', () => setState(() { _filter = 'disabled'; _outageUsersFilter = null; }), dot: NovaColors.disabled),
                          _FilterPill('منتهي ($expCnt)', _filter == 'expired', () => setState(() { _filter = 'expired'; _outageUsersFilter = null; })),
                          if (turboCnt > 0)
                            _FilterPill('⚡ Turbo ($turboCnt)', _filter == 'turbo', () => setState(() { _filter = 'turbo'; _outageUsersFilter = null; }), dot: NovaColors.sky),
                          _FilterPill('أعلى سحب', _filter == 'top', () => setState(() { _filter = 'top'; _outageUsersFilter = null; })),
                        ],
                      ),
                    ),

                    // Row 5: Towers Strip + "+ برج" Button
                    const SizedBox(height: 6),
                    SizedBox(
                      height: 33,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(left: 6),
                            child: InkWell(
                              onTap: _openAddTowerDialog,
                              borderRadius: BorderRadius.circular(999),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 12),
                                decoration: BoxDecoration(
                                  gradient: NovaColors.goldGradient,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: const Center(
                                  child: Text('+ برج', style: TextStyle(color: Color(0xFF090C12), fontSize: 12, fontWeight: FontWeight.w900)),
                                ),
                              ),
                            ),
                          ),
                          _TowerChip('كل الأبراج', _towerFilter.isEmpty, () => setState(() => _towerFilter = '')),
                          ..._towers.map((t) {
                            final cnt = _items.where((x) => x.tower == t).length;
                            return _TowerChip('📡 $t ($cnt)', _towerFilter == t, () => setState(() => _towerFilter = t));
                          }),
                        ],
                      ),
                    ),
                  ],
                ),
              ),

              // Tower Blackout Radar Banner (only when mass drop is detected)
              if (_outage != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(colors: [Color(0x45EF4444), Color(0x227F1D1D)]),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: NovaColors.offline, width: 1.4),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.warning_rounded, color: Color(0xFFFCA5A5), size: 20),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                '🚨 اشتباه سقوط ${_outage!.scopeLabel}: فصل ${_outage!.affectedUsers.length} مشتركين معاً (${fmtDropAgoAr(_outage!.agoSeconds)})',
                                style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w900),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: NovaGhostButton(
                                label: _outageUsersFilter != null ? 'عرض الكل' : 'عرض المتأثرين',
                                height: 34,
                                color: Colors.white,
                                borderColor: NovaColors.offline,
                                onPressed: () => setState(() {
                                  if (_outageUsersFilter != null) {
                                    _outageUsersFilter = null;
                                  } else {
                                    _outageUsersFilter = _outage!.affectedUsers.toSet();
                                  }
                                }),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: NovaGhostButton(
                                label: 'نسخ تنبيه واتساب',
                                height: 34,
                                color: NovaColors.goldLight,
                                borderColor: NovaColors.borderGold,
                                onPressed: () async {
                                  final txt = '⚠️ تنبيه صيانة: تم رصد انقطاع مفاجئ على ${_outage!.scopeLabel} شمل ${_outage!.affectedUsers.length} مشتركين (${fmtDropAgoAr(_outage!.agoSeconds)}) وجارٍ المتابعة الفنية فوراً.';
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

              // Main Subscriber List (ALL items — NO "Show more" button!)
              Expanded(
                child: _error.isNotEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(20),
                          child: NovaCard(
                            borderColor: NovaColors.offline,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(_error, style: const TextStyle(color: Color(0xFFFCA5A5)), textAlign: TextAlign.center),
                                const SizedBox(height: 12),
                                NovaGoldButton(label: 'إعادة المحاولة', onPressed: _refresh),
                              ],
                            ),
                          ),
                        ),
                      )
                    : _loading && _items.isEmpty
                        ? const Center(child: CircularProgressIndicator(color: NovaColors.goldLight))
                        : filtered.isEmpty
                            ? const Center(
                                child: Text('لا يوجد مشتركون مطابقون للفلتر الحالي', style: TextStyle(color: NovaColors.muted, fontSize: 14)),
                              )
                            : RefreshIndicator(
                                color: NovaColors.goldLight,
                                backgroundColor: NovaColors.surface2,
                                onRefresh: () => _refresh(),
                                child: ListView.builder(
                                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 26),
                                  itemCount: filtered.length,
                                  itemBuilder: (_, idx) => _buildSubCard(filtered[idx]),
                                ),
                              ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSubCard(PppoeSubscriber x) {
    final accent = _stateColor(x.connState);
    return Opacity(
      opacity: x.connState == ConnState.disabled ? 0.78 : 1.0,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 9),
        child: NovaCard(
          accentStripe: accent,
          borderColor: x.justDropped ? NovaColors.offline : NovaColors.border,
          padding: const EdgeInsets.fromLTRB(10, 12, 12, 12),
          onTap: () => _openSubscriberSheet(x),
          child: Row(
            children: [
              // Main info
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 9,
                          height: 9,
                          decoration: BoxDecoration(
                            color: accent,
                            shape: BoxShape.circle,
                            boxShadow: [BoxShadow(color: accent.withAlpha(170), blurRadius: 8)],
                          ),
                        ),
                        const SizedBox(width: 7),
                        LtrText(
                          x.username,
                          style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w900),
                        ),
                        if (x.fullName.isNotEmpty) ...[
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              '• ${x.fullName}',
                              style: const TextStyle(color: Color(0xFFE2E8F0), fontSize: 13.5, fontWeight: FontWeight.w700),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 7),
                    Wrap(
                      spacing: 5,
                      runSpacing: 5,
                      children: [
                        NovaTag(text: x.profile, color: NovaColors.goldLight, bgColor: NovaColors.goldBg, ltr: true),
                        if (x.connState == ConnState.offline)
                          NovaTag(
                            text: x.droppedSecondsAgo != null ? fmtDropAgoAr(x.droppedSecondsAgo!) : 'فاصل',
                            color: const Color(0xFFFCA5A5),
                            bgColor: NovaColors.offlineBg,
                          ),
                        if (x.connState == ConnState.fresh)
                          const NovaTag(text: '✨ جديد — لم يشتغل', color: NovaColors.fresh, bgColor: NovaColors.freshBg),
                        if (x.connState == ConnState.disabled)
                          NovaTag(
                            text: x.frozenDays > 0 ? '❄️ مجمّد (${x.frozenDays} ي)' : '⛔ معطّل',
                            color: x.frozenDays > 0 ? NovaColors.sky : const Color(0xFFCBD5E1),
                            bgColor: x.frozenDays > 0 ? NovaColors.skyBg : NovaColors.disabledBg,
                          ),
                        if (x.flaps >= 3)
                          NovaTag(text: '⚡ متقطّع ×${x.flaps}', color: NovaColors.warn, bgColor: NovaColors.warnBg),
                        if (x.tower.isNotEmpty)
                          NovaTag(text: '📡 ${x.tower}', color: NovaColors.sky, bgColor: NovaColors.skyBg),
                        if (x.price.isNotEmpty)
                          NovaTag(text: '${x.price}\$', ltr: true),
                        if (x.turbo != null)
                          NovaTag(text: '⚡ ${x.turbo!.maxLimit}', color: NovaColors.sky, bgColor: NovaColors.skyBg, ltr: true),
                        if (x.expiryInfo.label.isNotEmpty)
                          NovaTag(
                            text: x.expiryInfo.label,
                            color: x.expiryInfo.kind == ExpiryKind.expired
                                ? const Color(0xFFFCA5A5)
                                : (x.expiryInfo.kind == ExpiryKind.soon ? NovaColors.warn : const Color(0xFF86EFAC)),
                            bgColor: x.expiryInfo.kind == ExpiryKind.expired
                                ? NovaColors.offlineBg
                                : (x.expiryInfo.kind == ExpiryKind.soon ? NovaColors.warnBg : NovaColors.onlineBg),
                          ),
                        if (x.online && x.uptimeShort.isNotEmpty)
                          NovaTag(text: '⏱ ${x.uptimeShort}'),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),

              // Live 1s Circular Speed Gauge (listens ONLY to ValueNotifier)
              ValueListenableBuilder<Map<String, LiveSpeed>>(
                valueListenable: _speedsVN,
                builder: (_, spMap, __) {
                  final sp = spMap[x.username] ?? const LiveSpeed();
                  return GestureDetector(
                    onTap: x.online ? () => _openPingLab(x) : () => _openSubscriberSheet(x),
                    child: RepaintBoundary(child: _SpeedRing(online: x.online, speed: sp)),
                  );
                },
              ),
              const SizedBox(width: 6),
              Container(
                width: 34,
                height: 40,
                decoration: BoxDecoration(
                  color: const Color(0xFF141B2B),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: NovaColors.borderStrong),
                ),
                child: const Icon(Icons.more_vert_rounded, color: NovaColors.textSub, size: 19),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TopMiniStat extends StatelessWidget {
  final String value;
  final String label;
  final Color color;

  const _TopMiniStat({required this.value, required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 4),
      decoration: BoxDecoration(
        gradient: NovaColors.cardGradient,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: NovaColors.border),
      ),
      child: Column(
        children: [
          LtrText(value, style: TextStyle(color: color, fontSize: 16.5, fontWeight: FontWeight.w900), maxLines: 1, overflow: TextOverflow.ellipsis),
          const SizedBox(height: 2),
          Text(label, style: const TextStyle(color: NovaColors.textSub, fontSize: 10.5, fontWeight: FontWeight.w700), maxLines: 1, overflow: TextOverflow.ellipsis),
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
    return Padding(
      padding: const EdgeInsets.only(left: 6),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 13),
          decoration: BoxDecoration(
            gradient: active ? NovaColors.goldGradient : null,
            color: active ? null : const Color(0xFF141B2B),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: active ? NovaColors.goldLight : NovaColors.borderStrong),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (dot != null && !active) ...[
                Container(width: 7, height: 7, decoration: BoxDecoration(color: dot, shape: BoxShape.circle)),
                const SizedBox(width: 6),
              ],
              Text(
                label,
                style: TextStyle(
                  color: active ? const Color(0xFF090C12) : NovaColors.text,
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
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
    return Padding(
      padding: const EdgeInsets.only(left: 6),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: active ? NovaColors.sky : const Color(0x1838BDF8),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: active ? const Color(0xFF7DD3FC) : const Color(0x4538BDF8)),
          ),
          child: Center(
            child: Text(
              label,
              style: TextStyle(
                color: active ? const Color(0xFF061522) : const Color(0xFF93C5FD),
                fontSize: 11.5,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SpeedRing extends StatelessWidget {
  final bool online;
  final LiveSpeed speed;

  const _SpeedRing({required this.online, required this.speed});

  @override
  Widget build(BuildContext context) {
    final dl = fmtSpeedParts(speed.dlBps);
    final ul = fmtSpeedParts(speed.ulBps);
    final pct = online ? (speed.dlBps / 6000000.0).clamp(0.06, 1.0) : 0.0;
    final col = !online
        ? const Color(0xFF334155)
        : (speed.dlBps >= 3500000
            ? NovaColors.offline
            : (speed.dlBps >= 1500000 ? NovaColors.warn : NovaColors.online));

    return SizedBox(
      width: 58,
      child: Column(
        children: [
          SizedBox(
            width: 52,
            height: 52,
            child: CustomPaint(
              painter: _RingPainter(pct: pct, color: col),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    LtrText(dl.value, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w900)),
                    LtrText(dl.unit, style: const TextStyle(color: NovaColors.muted, fontSize: 8, fontWeight: FontWeight.w700)),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 2),
          LtrText(
            '↑ ${ul.value}${ul.unit == 'Mbps' ? 'M' : 'K'}',
            style: const TextStyle(color: NovaColors.textSub, fontSize: 9.5, fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  final double pct;
  final Color color;
  _RingPainter({required this.pct, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (size.width / 2) - 4;
    final track = Paint()
      ..color = const Color(0x1CFFFFFF)
      ..strokeWidth = 4.4
      ..style = PaintingStyle.stroke;
    canvas.drawCircle(center, radius, track);

    if (pct > 0) {
      final arc = Paint()
        ..color = color
        ..strokeWidth = 4.4
        ..strokeCap = StrokeCap.round
        ..style = PaintingStyle.stroke;
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        -math.pi / 2,
        2 * math.pi * pct,
        false,
        arc,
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
  final VoidCallback? onTap;

  const _SheetTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.color,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: onTap == null ? 0.45 : 1.0,
      child: NovaCard(
        onTap: onTap,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        radius: 14,
        borderColor: color.withAlpha(75),
        child: Row(
          children: [
            Icon(icon, color: color, size: 22),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(title, style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w900), maxLines: 1, overflow: TextOverflow.ellipsis),
                  Text(subtitle, style: const TextStyle(color: NovaColors.muted, fontSize: 10.5), maxLines: 1, overflow: TextOverflow.ellipsis),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _UtilBtn extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool enabled;

  const _UtilBtn({
    required this.icon,
    required this.label,
    required this.onTap,
    this.enabled = true,
  });

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: enabled ? 1.0 : 0.4,
      child: NovaCard(
        onTap: enabled ? onTap : null,
        padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 4),
        radius: 13,
        borderColor: NovaColors.borderStrong,
        child: Column(
          children: [
            Icon(icon, color: NovaColors.goldLight, size: 20),
            const SizedBox(height: 4),
            Text(label, style: const TextStyle(color: NovaColors.text, fontSize: 11.5, fontWeight: FontWeight.w800)),
          ],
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
    final sub = widget.subscriber;
    final blockedIcmp = !_loading && _recv == 0 && sub.online;
    final statusLabel = blockedIcmp
        ? 'متصل فعلياً (الراوتر يحجب ICMP مثل TP-Link)'
        : (_loss > 0 || _avg > 65 || _jitter > 22)
            ? 'غير مستقر / ضعف إشارة'
            : (_avg <= 15 ? 'ممتاز جداً' : 'جيد ومستقر');
    final statusColor = blockedIcmp
        ? NovaColors.sky
        : (_loss > 0 || _avg > 65)
            ? NovaColors.warn
            : NovaColors.online;

    return Container(
      decoration: const BoxDecoration(
        color: Color(0xFF0C101B),
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(top: BorderSide(color: NovaColors.gold, width: 2)),
      ),
      padding: EdgeInsets.fromLTRB(16, 16, 16, 22 + MediaQuery.of(context).padding.bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('مختبر الاستجابة (Ping Lab)', style: TextStyle(color: NovaColors.goldLight, fontSize: 16, fontWeight: FontWeight.w900)),
                    LtrText('${sub.username}  •  ${sub.ip}', style: const TextStyle(color: NovaColors.muted, fontSize: 12)),
                  ],
                ),
              ),
              NovaIconButton(icon: Icons.close_rounded, onTap: () => Navigator.of(context).pop()),
            ],
          ),
          const SizedBox(height: 14),
          if (_loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 26),
              child: Center(child: CircularProgressIndicator(color: NovaColors.goldLight)),
            )
          else ...[
            Center(child: NovaTag(text: statusLabel, color: statusColor, bgColor: statusColor.withAlpha(32))),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(child: _TopMiniStat(value: _recv > 0 ? '${_f(_avg)}ms' : '—', label: 'المتوسط', color: NovaColors.goldLight)),
                const SizedBox(width: 8),
                Expanded(child: _TopMiniStat(value: _recv > 0 ? '${_f(_jitter)}ms' : '—', label: 'الاهتزاز', color: NovaColors.sky)),
                const SizedBox(width: 8),
                Expanded(child: _TopMiniStat(value: '$_loss%', label: 'الفقدان', color: _loss > 0 ? NovaColors.offline : NovaColors.online)),
              ],
            ),
            if (_samples.isNotEmpty) ...[
              const SizedBox(height: 10),
              Center(
                child: LtrText(
                  _samples.map((e) => '${_f(e)}ms').join('  •  '),
                  style: const TextStyle(color: NovaColors.textSub, fontSize: 12),
                ),
              ),
            ],
            const SizedBox(height: 14),
            NovaGoldButton(label: 'إعادة الفحص', icon: Icons.refresh_rounded, onPressed: _run),
          ],
        ],
      ),
    );
  }
}
