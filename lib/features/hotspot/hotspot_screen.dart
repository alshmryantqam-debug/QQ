import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show FontFeature, ImageFilter;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/mikrotik/mikrotik_client.dart';
import '../../core/theme/nova_theme.dart';
import '../../core/theme/nova_theme_pro.dart';
import '../../core/utils/router_parsers.dart';

/// ============================================================================
/// NOVA PLATINUM FLAGSHIP — HOTSPOT COMMAND CENTER (lib/features/hotspot/hotspot_screen.dart)
/// High-contrast Deep-Navy & Brushed-Platinum voucher cockpit matching Home & PPPoE:
///  • Adapts seamlessly to all 4 Nova luxury themes via NovaThemeScope
///  • Slim Specular-Rim Telemetry Stage (Mini Swiss Arc, Live DL, Peak User, 4 Tap Counters)
///  • Compact Search + Metallic Status Pills + Profiles Rail with '+ باقة'
///  • Real MikroTik RouterOS v7 Hotspot API (Users, Active Sessions, Profiles, Reset Counters)
///  • Batch Voucher Generator (1–100 cards, User=Pass or User+Pass, Time/Data Quotas, Share/Print)
///  • Real Multi-Select Bulk Mode (Copy Cards / Kick Active / Delete Selected)
///  • Crisp Platinum Voucher Cards with 1.5s live Swiss Speed Ring (zero list rebuilds)
/// ============================================================================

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

enum _CardState { active, unused, used, expired, disabled }

class _HsSpeed {
  final double dlBps;
  final double ulBps;

  const _HsSpeed({
    this.dlBps = 0,
    this.ulBps = 0,
  });
}

class _HsVoucher {
  final String id;
  final String activeId;
  final String name;
  final String password;
  final String profile;
  final String limitUptime;
  final double limitBytesTotal;
  final String uptime;
  final double bytesIn;
  final double bytesOut;
  final String mac;
  final String activeIp;
  final String activeMac;
  final String sessionTimeLeft;
  final bool disabled;
  final bool online;
  final String comment;
  final _CardState state;

  const _HsVoucher({
    required this.id,
    required this.activeId,
    required this.name,
    required this.password,
    required this.profile,
    required this.limitUptime,
    required this.limitBytesTotal,
    required this.uptime,
    required this.bytesIn,
    required this.bytesOut,
    required this.mac,
    required this.activeIp,
    required this.activeMac,
    required this.sessionTimeLeft,
    required this.disabled,
    required this.online,
    required this.comment,
    required this.state,
  });

  double get totalBytes => bytesIn + bytesOut;
}

class _HsProfile {
  final String name;
  final String rateLimit;
  final String sharedUsers;
  final String sessionTimeout;

  const _HsProfile({
    required this.name,
    required this.rateLimit,
    required this.sharedUsers,
    required this.sessionTimeout,
  });
}

int _parseRouterDurationSec(String raw) {
  final s = raw.trim().toLowerCase();
  if (s.isEmpty || s == '0s') return 0;
  int sec = 0;
  final w = int.tryParse(RegExp(r'(\d+)w').firstMatch(s)?.group(1) ?? '') ?? 0;
  final d = int.tryParse(RegExp(r'(\d+)d').firstMatch(s)?.group(1) ?? '') ?? 0;
  final h = int.tryParse(RegExp(r'(\d+)h').firstMatch(s)?.group(1) ?? '') ?? 0;
  final m = int.tryParse(RegExp(r'(\d+)m').firstMatch(s)?.group(1) ?? '') ?? 0;
  final sc = int.tryParse(RegExp(r'(\d+)s').firstMatch(s)?.group(1) ?? '') ?? 0;
  sec = w * 604800 + d * 86400 + h * 3600 + m * 60 + sc;
  if (sec == 0 && s.contains(':')) {
    final parts = s.split(':');
    if (parts.length == 3) {
      sec = (int.tryParse(parts[0]) ?? 0) * 3600 +
          (int.tryParse(parts[1]) ?? 0) * 60 +
          (int.tryParse(parts[2]) ?? 0);
    }
  }
  return sec;
}

class HotspotScreen extends StatefulWidget {
  final bool autoLoad;
  final bool enableLivePolling;

  const HotspotScreen({
    super.key,
    this.autoLoad = true,
    this.enableLivePolling = true,
  });

  @override
  State<HotspotScreen> createState() => _HotspotScreenState();
}

class _HotspotScreenState extends State<HotspotScreen> {
  final _searchCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  final ValueNotifier<Map<String, _HsSpeed>> _speedsVN = ValueNotifier({});
  final ValueNotifier<double> _totalDlVN = ValueNotifier(0);

  List<_HsVoucher> _items = [];
  List<_HsProfile> _profiles = [];
  Map<String, String> _profileRates = {};

  String _search = '';
  String _filter = 'all'; // all | active | unused | used | expired | disabled | top
  String _profileFilter = '';

  bool _selectMode = false;
  final Set<String> _selectedIds = {};

  bool _loading = false;
  bool _actionBusy = false;
  bool _paused = false;
  bool _tickBusy = false;
  String _error = '';

  Map<String, (double inB, double outB)> _prevActiveBytes = {};
  DateTime? _prevSnapAt;
  Timer? _liveTimer;

  bool get _shouldPoll => widget.autoLoad && widget.enableLivePolling;

  @override
  void initState() {
    super.initState();
    if (_shouldPoll) {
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
    if (!_shouldPoll || _paused || !mounted) return;
    _liveTimer = Timer(const Duration(milliseconds: 1500), _liveTick);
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
      var usrRes = await api.command(
        '/ip/hotspot/user/print',
        {
          '.proplist':
              '.id,name,password,profile,server,limit-uptime,limit-bytes-total,uptime,bytes-in,bytes-out,mac-address,disabled,comment,dynamic,default',
        },
        const Duration(seconds: 25),
      );
      if (!usrRes.ok) {
        usrRes = await api.command('/ip/hotspot/user/print', null, const Duration(seconds: 25));
      }
      if (!usrRes.ok) {
        if (mounted) {
          setState(() {
            _error = usrRes.error;
            _loading = false;
          });
        }
        return;
      }

      var actRes = await api.command(
        '/ip/hotspot/active/print',
        {'.proplist': '.id,user,address,mac-address,uptime,session-time-left,bytes-in,bytes-out,server'},
        const Duration(seconds: 18),
      );
      if (!actRes.ok) {
        actRes = await api.command('/ip/hotspot/active/print', null, const Duration(seconds: 18));
      }

      final profRes = await api.command(
        '/ip/hotspot/user/profile/print',
        {'.proplist': '.id,name,rate-limit,shared-users,session-timeout'},
        const Duration(seconds: 15),
      );

      final activeMap = <String, Map<String, String>>{};
      final initSnap = <String, (double, double)>{};
      if (actRes.ok) {
        for (final a in actRes.rows) {
          final u = (a['user'] ?? '').trim();
          if (u.isEmpty) continue;
          activeMap[u] = a;
          initSnap[u] = (parseNum(a['bytes-in']), parseNum(a['bytes-out']));
        }
      }

      final vouchers = <_HsVoucher>[];
      for (final row in usrRes.rows) {
        if (isRouterTrue(row['dynamic']) || isRouterTrue(row['default'])) continue;
        final name = (row['name'] ?? '').trim();
        if (name.isEmpty) continue;

        final act = activeMap[name];
        final online = act != null;
        final disabled = isRouterTrue(row['disabled']);
        final limUp = (row['limit-uptime'] ?? '').trim();
        final limBytes = parseNum(row['limit-bytes-total']);
        final upStr = (online ? (act['uptime'] ?? row['uptime']) : row['uptime'])?.trim() ?? '';
        final bIn = parseNum(row['bytes-in']) + (online ? parseNum(act['bytes-in']) : 0);
        final bOut = parseNum(row['bytes-out']) + (online ? parseNum(act['bytes-out']) : 0);

        final upSec = _parseRouterDurationSec(row['uptime'] ?? '');
        final limSec = _parseRouterDurationSec(limUp);
        final isTimeExhausted = limSec > 0 && upSec >= limSec;
        final isDataExhausted = limBytes > 0 && (parseNum(row['bytes-in']) + parseNum(row['bytes-out'])) >= limBytes;

        final _CardState st;
        if (disabled) {
          st = _CardState.disabled;
        } else if (online) {
          st = _CardState.active;
        } else if (isTimeExhausted || isDataExhausted) {
          st = _CardState.expired;
        } else if (upSec == 0 && bIn == 0 && bOut == 0) {
          st = _CardState.unused;
        } else {
          st = _CardState.used;
        }

        vouchers.add(_HsVoucher(
          id: row['.id'] ?? '',
          activeId: act?['.id'] ?? '',
          name: name,
          password: (row['password'] ?? '').trim(),
          profile: (row['profile'] ?? 'default').trim(),
          limitUptime: limUp,
          limitBytesTotal: limBytes,
          uptime: upStr,
          bytesIn: bIn,
          bytesOut: bOut,
          mac: (row['mac-address'] ?? '').trim().toUpperCase(),
          activeIp: (act?['address'] ?? '').trim(),
          activeMac: (act?['mac-address'] ?? '').trim().toUpperCase(),
          sessionTimeLeft: (act?['session-time-left'] ?? '').trim(),
          disabled: disabled,
          online: online,
          comment: (row['comment'] ?? '').trim(),
          state: st,
        ));
      }

      final profList = <_HsProfile>[];
      final rateMap = <String, String>{};
      if (profRes.ok) {
        for (final p in profRes.rows) {
          final pName = (p['name'] ?? '').trim();
          if (pName.isEmpty) continue;
          final rl = (p['rate-limit'] ?? '').trim();
          profList.add(_HsProfile(
            name: pName,
            rateLimit: rl,
            sharedUsers: (p['shared-users'] ?? '1').trim(),
            sessionTimeout: (p['session-timeout'] ?? '').trim(),
          ));
          rateMap[pName] = rl;
        }
      }

      _prevActiveBytes = initSnap;
      _prevSnapAt = DateTime.now();

      if (!mounted) return;
      setState(() {
        _items = vouchers;
        _profiles = profList;
        _profileRates = rateMap;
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

  /// 1.5s Rolling Active Traffic Polling (Updates ValueNotifier ONLY — zero list rebuilds)
  Future<void> _liveTick() async {
    if (!mounted || _paused || _tickBusy || _loading || _actionBusy) return;
    _tickBusy = true;
    try {
      final res = await MikroTikClient.instance.command(
        '/ip/hotspot/active/print',
        {'.proplist': '.id,user,bytes-in,bytes-out,uptime'},
        const Duration(seconds: 6),
      );
      if (!mounted || _paused) return;
      if (res.ok) {
        final now = DateTime.now();
        final dt = _prevSnapAt != null
            ? (now.difference(_prevSnapAt!).inMilliseconds / 1000.0).clamp(0.5, 10.0)
            : 1.5;

        final nextSnap = <String, (double, double)>{};
        final nextSpeeds = <String, _HsSpeed>{};
        double sumDl = 0;

        for (final r in res.rows) {
          final u = (r['user'] ?? '').trim();
          if (u.isEmpty) continue;
          final bIn = parseNum(r['bytes-in']);
          final bOut = parseNum(r['bytes-out']);
          nextSnap[u] = (bIn, bOut);

          final prev = _prevActiveBytes[u];
          double dlBps = 0;
          double ulBps = 0;
          if (prev != null) {
            // For MikroTik Hotspot active: bytes-out is router -> client (Download), bytes-in is client -> router (Upload)
            final dOut = bOut >= prev.$2 ? (bOut - prev.$2) : 0.0;
            final dIn = bIn >= prev.$1 ? (bIn - prev.$1) : 0.0;
            dlBps = (dOut * 8.0) / dt;
            ulBps = (dIn * 8.0) / dt;
          }
          sumDl += dlBps;
          nextSpeeds[u] = _HsSpeed(
            dlBps: dlBps,
            ulBps: ulBps,
          );
        }

        _prevActiveBytes = nextSnap;
        _prevSnapAt = now;
        _speedsVN.value = nextSpeeds;
        _totalDlVN.value = sumDl;
      }
    } catch (_) {
      // resilient live loop
    } finally {
      _tickBusy = false;
      if (mounted && !_paused) {
        _liveTimer = Timer(const Duration(milliseconds: 1500), _liveTick);
      }
    }
  }

  List<_HsVoucher> _filteredItems() {
    final q = _search.trim().toLowerCase();
    final spMap = _speedsVN.value;

    final list = _items.where((x) {
      if (_profileFilter.isNotEmpty && x.profile != _profileFilter) return false;
      switch (_filter) {
        case 'active':
          if (x.state != _CardState.active) return false;
          break;
        case 'unused':
          if (x.state != _CardState.unused) return false;
          break;
        case 'used':
          if (x.state != _CardState.used) return false;
          break;
        case 'expired':
          if (x.state != _CardState.expired) return false;
          break;
        case 'disabled':
          if (x.state != _CardState.disabled) return false;
          break;
        default:
          break;
      }
      if (q.isNotEmpty) {
        final hay = '${x.name} ${x.password} ${x.profile} ${x.activeIp} ${x.mac} ${x.activeMac} ${x.comment}'.toLowerCase();
        if (!hay.contains(q)) return false;
      }
      return true;
    }).toList();

    if (_filter == 'top') {
      list.sort((a, b) => (spMap[b.name]?.dlBps ?? 0).compareTo(spMap[a.name]?.dlBps ?? 0));
    } else {
      list.sort((a, b) {
        if (a.online != b.online) return a.online ? -1 : 1;
        if (a.online && b.online) {
          final ds = (spMap[b.name]?.dlBps ?? 0).compareTo(spMap[a.name]?.dlBps ?? 0);
          if (ds != 0) return ds;
        }
        return a.state.index.compareTo(b.state.index);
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

  /* ==================== MULTI-SELECT BULK OPERATIONS ==================== */

  void _toggleSelectMode([String? initialId]) {
    _hapticMedium();
    setState(() {
      if (_selectMode && initialId == null) {
        _selectMode = false;
        _selectedIds.clear();
      } else {
        _selectMode = true;
        if (initialId != null) {
          if (_selectedIds.contains(initialId)) {
            _selectedIds.remove(initialId);
          } else {
            _selectedIds.add(initialId);
          }
        }
      }
    });
  }

  void _toggleIdSelected(String id) {
    _hapticLight();
    setState(() {
      if (_selectedIds.contains(id)) {
        _selectedIds.remove(id);
        if (_selectedIds.isEmpty) _selectMode = false;
      } else {
        _selectedIds.add(id);
      }
    });
  }

  Future<void> _bulkCopySelected() async {
    final targets = _items.where((x) => _selectedIds.contains(x.id)).toList();
    if (targets.isEmpty) return;
    final lines = targets.map((c) {
      final passPart = (c.password.isNotEmpty && c.password != c.name) ? ' / ${c.password}' : '';
      return '${c.name}$passPart (${c.profile})';
    }).join('\n');
    await copyToClipboard(lines);
    if (mounted) {
      _hapticMedium();
      showNovaToast(context, 'تم نسخ ${targets.length} كرت للحافظة ✓');
    }
  }

  Future<void> _bulkKickSelected() async {
    final targets = _items.where((x) => _selectedIds.contains(x.id) && x.online && x.activeId.isNotEmpty).toList();
    if (targets.isEmpty) {
      showNovaToast(context, 'لا توجد جلسات متصلة ضمن المحددين', error: true);
      return;
    }
    int done = 0;
    final ok = await _runOp(() async {
      for (final v in targets) {
        final r = await MikroTikClient.instance.command('/ip/hotspot/active/remove', {'.id': v.activeId});
        if (r.ok) done++;
      }
    });
    if (ok && mounted) {
      _hapticHeavy();
      setState(() {
        _selectMode = false;
        _selectedIds.clear();
      });
      showNovaToast(context, 'تم قطع $done جلسة هوتسبوت ✓');
      await _refresh(silent: true);
    }
  }

  Future<void> _bulkDeleteSelected() async {
    final targets = _items.where((x) => _selectedIds.contains(x.id) && x.id.isNotEmpty).toList();
    if (targets.isEmpty) return;
    final pal = NovaThemeScope.of(context);
    _withPausedSheet(() {
      return showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: pal.cardTop,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(22),
            side: BorderSide(color: pal.err.withAlpha(0x99), width: 1.2),
          ),
          title: Text('حذف ${targets.length} كرت نهائياً', style: TextStyle(color: pal.err, fontWeight: FontWeight.w800)),
          content: Text(
            'سيتم طرد أي جلسة نشطة وحذف الكروت المحددة من الراوتر نهائياً.',
            style: TextStyle(color: pal.sub, fontSize: 13.5, height: 1.45),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text('إلغاء', style: TextStyle(color: pal.muted))),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: pal.err, foregroundColor: Colors.white),
              onPressed: () async {
                Navigator.of(ctx).pop();
                int done = 0;
                final ok = await _runOp(() async {
                  final api = MikroTikClient.instance;
                  for (final v in targets) {
                    if (v.activeId.isNotEmpty) {
                      await api.command('/ip/hotspot/active/remove', {'.id': v.activeId});
                    }
                    final r = await api.command('/ip/hotspot/user/remove', {'.id': v.id});
                    if (r.ok) done++;
                  }
                });
                if (ok && mounted) {
                  _hapticHeavy();
                  setState(() {
                    _selectMode = false;
                    _selectedIds.clear();
                  });
                  showNovaToast(context, 'تم حذف $done كرت نهائياً ✓');
                  await _refresh(silent: true);
                }
              },
              child: const Text('حذف الكل', style: TextStyle(fontWeight: FontWeight.w800)),
            ),
          ],
        ),
      );
    });
  }

  /* ==================== VOUCHER CONTROL SHEET ==================== */

  void _openVoucherSheet(_HsVoucher v) {
    _hapticLight();
    _withPausedSheet(() {
      return showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (ctx) => _buildVoucherControlSheet(ctx, v),
      );
    });
  }

  Widget _buildVoucherControlSheet(BuildContext ctx, _HsVoucher v) {
    final pal = NovaThemeScope.of(ctx);
    final accentPrimary = _accentPrimary(pal);
    final accentDeep = _accentDeep(pal);
    final stColor = _stateColor(v.state, pal);
    final stLabel = _stateLabel(v.state);
    final sp = _speedsVN.value[v.name] ?? const _HsSpeed();
    final macToBind = v.activeMac.isNotEmpty ? v.activeMac : v.mac;

    return _PlatinumSheetShell(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header Row
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: stColor.withAlpha(0x88), width: 1),
                  gradient: RadialGradient(
                    center: const Alignment(-0.35, -0.85),
                    radius: 1.25,
                    colors: [stColor.withAlpha(0x45), pal.bg.withAlpha(0xEE)],
                  ),
                ),
                child: Icon(Icons.confirmation_number_outlined, color: stColor, size: 22),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _NumText(
                      v.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: pal.text, fontSize: 17, fontWeight: FontWeight.w800),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 5,
                      runSpacing: 4,
                      children: [
                        _MicroPill(text: v.profile, color: accentPrimary, ltr: true),
                        if (v.password.isNotEmpty && v.password != v.name)
                          _MicroPill(text: 'Pass: ${v.password}', color: pal.g1, ltr: true),
                        if (v.activeIp.isNotEmpty) _MicroPill(text: v.activeIp, color: pal.sub, ltr: true),
                        if (v.comment.isNotEmpty) _MicroPill(text: v.comment, color: pal.muted),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
                decoration: BoxDecoration(
                  color: stColor.withAlpha(0x22),
                  borderRadius: BorderRadius.circular(99),
                  border: Border.all(color: stColor.withAlpha(0x66)),
                ),
                child: Text(stLabel, style: TextStyle(color: stColor, fontSize: 10.8, fontWeight: FontWeight.w800)),
              ),
            ],
          ),

          const SizedBox(height: 11),

          // Telemetry Strip (DL / Usage / Time)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            decoration: BoxDecoration(
              color: Colors.white.withAlpha(0x08),
              borderRadius: BorderRadius.circular(15),
              border: Border.all(color: Colors.white.withAlpha(0x14)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: _SheetStatMini(
                    label: v.online ? 'السحب الآن' : 'الاستهلاك',
                    value: v.online ? fmtMbps(sp.dlBps) : fmtBytes(v.totalBytes),
                    color: accentPrimary,
                  ),
                ),
                Container(width: 1, height: 24, color: Colors.white.withAlpha(0x14)),
                Expanded(
                  child: _SheetStatMini(
                    label: v.limitBytesTotal > 0 ? 'السقف' : 'الإجمالي',
                    value: v.limitBytesTotal > 0 ? fmtBytes(v.limitBytesTotal) : fmtBytes(v.totalBytes),
                    color: pal.g1,
                  ),
                ),
                Container(width: 1, height: 24, color: Colors.white.withAlpha(0x14)),
                Expanded(
                  child: _SheetStatMini(
                    label: v.sessionTimeLeft.isNotEmpty ? 'المتبقي' : 'الوقت',
                    value: v.sessionTimeLeft.isNotEmpty
                        ? v.sessionTimeLeft
                        : (v.uptime.isNotEmpty ? fmtUptimeAr(v.uptime) : (v.limitUptime.isNotEmpty ? v.limitUptime : 'مفتوح')),
                    color: pal.ok,
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 12),

          // Primary CTA: Copy & WhatsApp VIP Card Share
          Row(
            children: [
              Expanded(
                child: _PlatBtn(
                  label: 'نسخ الكود',
                  icon: Icons.copy_rounded,
                  height: 45,
                  primary: true,
                  onTap: () async {
                    final txt = (v.password.isNotEmpty && v.password != v.name)
                        ? '${v.name}\n${v.password}'
                        : v.name;
                    await copyToClipboard(txt);
                    if (ctx.mounted) Navigator.of(ctx).pop();
                    if (mounted) showNovaToast(context, 'تم نسخ كود الكرت ✓');
                  },
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _PlatBtn(
                  label: 'إرسال واتساب VIP',
                  icon: Icons.chat_rounded,
                  height: 45,
                  gradient: const LinearGradient(colors: [Color(0xFF16A36E), Color(0xFF0E6F4E)]),
                  textColor: Colors.white,
                  onTap: () async {
                    Navigator.of(ctx).pop();
                    await _shareVoucherWhatsApp(v);
                  },
                ),
              ),
            ],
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
                icon: Icons.power_settings_new_rounded,
                title: 'قطع الجلسة',
                subtitle: v.online ? 'طرد المتصل الآن' : 'غير متصل',
                color: pal.err,
                deep: pal.err,
                onTap: !v.online
                    ? null
                    : () async {
                        Navigator.of(ctx).pop();
                        final ok = await _runOp(() async {
                          final r = await MikroTikClient.instance.command('/ip/hotspot/active/remove', {'.id': v.activeId});
                          if (!r.ok) throw Exception(r.error);
                        });
                        if (ok && mounted) {
                          _hapticMedium();
                          showNovaToast(context, 'تم قطع جلسة ${v.name} ✓');
                          await _refresh(silent: true);
                        }
                      },
              ),
              _SheetTile(
                icon: v.disabled ? Icons.check_circle_outline_rounded : Icons.block_rounded,
                title: v.disabled ? 'تفعيل الكرت' : 'تعطيل الكرت',
                subtitle: v.disabled ? 'إعادة السماح بالدخول' : 'إيقاف مؤقت',
                color: v.disabled ? pal.ok : pal.warn,
                deep: accentDeep,
                onTap: () async {
                  Navigator.of(ctx).pop();
                  final ok = await _runOp(() async {
                    final api = MikroTikClient.instance;
                    final r = await api.command('/ip/hotspot/user/set', {'.id': v.id, 'disabled': v.disabled ? 'no' : 'yes'});
                    if (!r.ok) throw Exception(r.error);
                    if (!v.disabled && v.activeId.isNotEmpty) {
                      await api.command('/ip/hotspot/active/remove', {'.id': v.activeId});
                    }
                  });
                  if (ok && mounted) {
                    _hapticMedium();
                    showNovaToast(context, v.disabled ? 'تم تفعيل الكرت ✓' : 'تم تعطيل الكرت ✓');
                    await _refresh(silent: true);
                  }
                },
              ),
              _SheetTile(
                icon: Icons.restart_alt_rounded,
                title: 'تصفير العداد',
                subtitle: 'إعادة الوقت والرصيد',
                color: accentPrimary,
                deep: accentDeep,
                onTap: () async {
                  Navigator.of(ctx).pop();
                  final ok = await _runOp(() async {
                    final r = await MikroTikClient.instance.command('/ip/hotspot/user/reset-counters', {'numbers': v.id});
                    if (!r.ok) {
                      final r2 = await MikroTikClient.instance.command('/ip/hotspot/user/reset-counters', {'.id': v.id});
                      if (!r2.ok) throw Exception(r2.error);
                    }
                  });
                  if (ok && mounted) {
                    _hapticMedium();
                    showNovaToast(context, 'تم تصفير عداد الكرت ${v.name} ✓');
                    await _refresh(silent: true);
                  }
                },
              ),
              _SheetTile(
                icon: Icons.layers_outlined,
                title: 'تغيير الباقة',
                subtitle: v.profile,
                color: pal.g1,
                deep: accentDeep,
                onTap: () {
                  Navigator.of(ctx).pop();
                  _openChangeProfileSheet(v);
                },
              ),
              _SheetTile(
                icon: v.mac.isNotEmpty ? Icons.lock_open_rounded : Icons.lock_rounded,
                title: v.mac.isNotEmpty ? 'فك قفل الماك' : 'قفل على الماك',
                subtitle: macToBind.isNotEmpty ? macToBind : 'لا يوجد MAC',
                color: pal.sky,
                deep: accentDeep,
                onTap: macToBind.isEmpty
                    ? null
                    : () async {
                        Navigator.of(ctx).pop();
                        final locking = v.mac.isEmpty;
                        final ok = await _runOp(() async {
                          final r = await MikroTikClient.instance.command('/ip/hotspot/user/set', {
                            '.id': v.id,
                            'mac-address': locking ? macToBind : '00:00:00:00:00:00',
                          });
                          if (!r.ok) throw Exception(r.error);
                        });
                        if (ok && mounted) {
                          _hapticMedium();
                          showNovaToast(context, locking ? 'تم ربط الكرت بالماك $macToBind ✓' : 'تم فك قفل الماك ✓');
                          await _refresh(silent: true);
                        }
                      },
              ),
              _SheetTile(
                icon: Icons.edit_rounded,
                title: 'تعديل الكرت',
                subtitle: 'الكود، الوقت، البيانات',
                color: pal.g1,
                deep: accentDeep,
                onTap: () {
                  Navigator.of(ctx).pop();
                  _openEditVoucherSheet(v);
                },
              ),
            ],
          ),
          const SizedBox(height: 10),
          _PlatBtn(
            label: 'حذف الكرت نهائياً',
            icon: Icons.delete_forever_rounded,
            height: 44,
            danger: true,
            onTap: () {
              Navigator.of(ctx).pop();
              _confirmDeleteSingle(v);
            },
          ),
        ],
      ),
    );
  }

  Future<void> _shareVoucherWhatsApp(_HsVoucher v) async {
    final msg = [
      'بطاقة إنترنت — الهوتسبوت',
      'كود الدخول: ${v.name}',
      if (v.password.isNotEmpty && v.password != v.name) 'كلمة المرور: ${v.password}',
      'الباقة: ${v.profile}',
      if (v.limitUptime.isNotEmpty) 'المدة: ${v.limitUptime}',
      if (v.limitBytesTotal > 0) 'الرصيد: ${fmtBytes(v.limitBytesTotal)}',
    ].join('\n');
    final url = 'https://wa.me/?text=${Uri.encodeComponent(msg)}';
    final ok = await openExternalUrl(url);
    if (!ok) {
      await copyToClipboard(msg);
      if (mounted) showNovaToast(context, 'تم نسخ تفاصيل الكرت للواتساب ✓');
    }
  }

  void _confirmDeleteSingle(_HsVoucher v) {
    final pal = NovaThemeScope.of(context);
    _withPausedSheet(() {
      return showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: pal.cardTop,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(22),
            side: BorderSide(color: pal.err.withAlpha(0x99), width: 1.2),
          ),
          title: Text('حذف الكرت ${v.name}', style: TextStyle(color: pal.err, fontWeight: FontWeight.w800)),
          content: Text('هل تريد حذف هذا الكرت نهائياً من الراوتر؟', style: TextStyle(color: pal.sub, fontSize: 13.5)),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text('إلغاء', style: TextStyle(color: pal.muted))),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: pal.err, foregroundColor: Colors.white),
              onPressed: () async {
                Navigator.of(ctx).pop();
                final ok = await _runOp(() async {
                  final api = MikroTikClient.instance;
                  if (v.activeId.isNotEmpty) {
                    await api.command('/ip/hotspot/active/remove', {'.id': v.activeId});
                  }
                  final r = await api.command('/ip/hotspot/user/remove', {'.id': v.id});
                  if (!r.ok) throw Exception(r.error);
                });
                if (ok && mounted) {
                  _hapticHeavy();
                  showNovaToast(context, 'تم حذف الكرت ${v.name} ✓');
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

  void _openEditVoucherSheet(_HsVoucher v) {
    final profNames = _profiles.isNotEmpty ? _profiles.map((e) => e.name).toList() : [v.profile];
    if (!profNames.contains(v.profile)) profNames.insert(0, v.profile);
    String selectedProfile = v.profile;

    final nameCtrl = TextEditingController(text: v.name);
    final passCtrl = TextEditingController(text: v.password);
    final uptimeCtrl = TextEditingController(text: v.limitUptime);
    final gbInit = v.limitBytesTotal > 0 ? (v.limitBytesTotal / 1073741824.0) : 0.0;
    final gbCtrl = TextEditingController(
      text: gbInit > 0 ? (gbInit % 1 == 0 ? gbInit.toInt().toString() : gbInit.toStringAsFixed(2)) : '',
    );
    final macCtrl = TextEditingController(text: v.mac);
    final commentCtrl = TextEditingController(text: v.comment);
    bool kickIfOnline = v.online;

    _withPausedSheet(() {
      return showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setS) {
            final pal = NovaThemeScope.of(ctx);
            final accentPrimary = _accentPrimary(pal);
            final curUp = uptimeCtrl.text.trim();

            return _PlatinumSheetShell(
              title: 'تعديل الكرت (${v.name})',
              subtitle: 'تحديث بيانات الكرت وسقف الوقت والبيانات مباشرة على MikroTik',
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Directionality(
                          textDirection: TextDirection.ltr,
                          child: TextField(
                            controller: nameCtrl,
                            autocorrect: false,
                            enableSuggestions: false,
                            style: TextStyle(color: pal.text, fontWeight: FontWeight.w700),
                            decoration: InputDecoration(
                              labelText: 'الكود / اسم المستخدم',
                              prefixIcon: Icon(Icons.confirmation_number_outlined, color: accentPrimary, size: 19),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Directionality(
                          textDirection: TextDirection.ltr,
                          child: TextField(
                            controller: passCtrl,
                            autocorrect: false,
                            enableSuggestions: false,
                            style: TextStyle(color: pal.text),
                            decoration: const InputDecoration(
                              labelText: 'كلمة المرور',
                              hintText: 'فارغ = بدون',
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    value: selectedProfile,
                    dropdownColor: pal.cardTop,
                    style: TextStyle(color: pal.text, fontSize: 13.8, fontWeight: FontWeight.w600),
                    decoration: const InputDecoration(labelText: 'الباقة'),
                    items: profNames.map((p) => DropdownMenuItem(value: p, child: LtrText(p))).toList(),
                    onChanged: (val) {
                      if (val != null) setS(() => selectedProfile = val);
                    },
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: Directionality(
                          textDirection: TextDirection.ltr,
                          child: TextField(
                            controller: uptimeCtrl,
                            onChanged: (_) => setS(() {}),
                            style: TextStyle(color: pal.text),
                            decoration: const InputDecoration(
                              labelText: 'سقف الوقت',
                              hintText: '1d أو 12h (فارغ=مفتوح)',
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Directionality(
                          textDirection: TextDirection.ltr,
                          child: TextField(
                            controller: gbCtrl,
                            keyboardType: const TextInputType.numberWithOptions(decimal: true),
                            style: TextStyle(color: pal.text),
                            decoration: const InputDecoration(
                              labelText: 'سقف البيانات (GB)',
                              hintText: 'فارغ = مفتوح',
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: const [
                      ('', 'مفتوح'),
                      ('1h', '1 ساعة'),
                      ('12h', '12 ساعة'),
                      ('1d', '1 يوم'),
                      ('7d', '7 أيام'),
                      ('30d', '30 يوم'),
                    ].map((opt) {
                      final active = curUp == opt.$1;
                      return _TactileWrap(
                        onTap: () => setS(() => uptimeCtrl.text = opt.$1),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5.5),
                          decoration: BoxDecoration(
                            gradient: active ? _metallicGrad(pal) : null,
                            color: active ? null : Colors.white.withAlpha(0x0B),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: active ? Colors.white.withAlpha(0x88) : Colors.white.withAlpha(0x18)),
                          ),
                          child: Text(
                            opt.$2,
                            style: TextStyle(
                              color: active ? pal.gDark : pal.text,
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: Directionality(
                          textDirection: TextDirection.ltr,
                          child: TextField(
                            controller: macCtrl,
                            style: TextStyle(color: pal.text, fontSize: 12.8),
                            decoration: const InputDecoration(
                              labelText: 'ربط الماك (MAC)',
                              hintText: 'فارغ = غير مقفول',
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: commentCtrl,
                          style: TextStyle(color: pal.text),
                          decoration: const InputDecoration(
                            labelText: 'الملاحظة / التسمية',
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (v.online) ...[
                    const SizedBox(height: 4),
                    CheckboxListTile(
                      value: kickIfOnline,
                      onChanged: (val) => setS(() => kickIfOnline = val ?? false),
                      activeColor: accentPrimary,
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        'فصل الجلسة الحالية لتطبيق التعديلات فوراً',
                        style: TextStyle(color: pal.text, fontSize: 12.5),
                      ),
                    ),
                  ],
                  const SizedBox(height: 13),
                  _PlatBtn(
                    label: 'حفظ التعديلات على الراوتر',
                    icon: Icons.check_rounded,
                    primary: true,
                    onTap: () async {
                      final newName = nameCtrl.text.trim();
                      if (newName.isEmpty) {
                        showNovaToast(ctx, 'أدخل كود أو اسم الكرت', error: true);
                        return;
                      }
                      if (newName.toLowerCase() != v.name.toLowerCase() &&
                          _items.any((x) => x.id != v.id && x.name.toLowerCase() == newName.toLowerCase())) {
                        showNovaToast(ctx, 'هذا الكود موجود مسبقاً على الراوتر', error: true);
                        return;
                      }
                      Navigator.of(ctx).pop();

                      final newPass = passCtrl.text.trim();
                      final newUp = uptimeCtrl.text.trim();
                      final gbVal = double.tryParse(gbCtrl.text.trim().replaceAll(',', '.')) ?? 0;
                      final newBytes = gbVal > 0 ? (gbVal * 1073741824).round().toString() : '0';
                      final newMac = macCtrl.text.trim().toUpperCase();
                      final newCmt = commentCtrl.text.trim();

                      final ok = await _runOp(() async {
                        final api = MikroTikClient.instance;
                        final params = <String, String>{
                          '.id': v.id,
                          'name': newName,
                          'password': newPass,
                          'profile': selectedProfile,
                          'limit-uptime': newUp.isEmpty ? '0s' : newUp,
                          'limit-bytes-total': newBytes,
                          'mac-address': newMac.isEmpty ? '00:00:00:00:00:00' : newMac,
                          'comment': newCmt,
                        };
                        final r = await api.command('/ip/hotspot/user/set', params);
                        if (!r.ok) throw Exception(r.error);
                        if (kickIfOnline && v.activeId.isNotEmpty) {
                          await api.command('/ip/hotspot/active/remove', {'.id': v.activeId});
                        }
                      });
                      if (ok && mounted) {
                        _hapticHeavy();
                        showNovaToast(context, 'تم حفظ تعديلات الكرت $newName ✓');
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

  void _openChangeProfileSheet(_HsVoucher v) {
    final names = _profiles.isNotEmpty ? _profiles.map((e) => e.name).toList() : [v.profile];
    String selected = names.contains(v.profile) ? v.profile : names.first;
    _withPausedSheet(() {
      return showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setS) {
            final pal = NovaThemeScope.of(ctx);
            return _PlatinumSheetShell(
              title: 'تغيير باقة الكرت ${v.name}',
              subtitle: 'الباقة الحالية: ${v.profile}',
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  DropdownButtonFormField<String>(
                    value: selected,
                    dropdownColor: pal.cardTop,
                    style: TextStyle(color: pal.text, fontSize: 14, fontWeight: FontWeight.w600),
                    decoration: const InputDecoration(labelText: 'الباقة الجديدة'),
                    items: names.map((p) => DropdownMenuItem(value: p, child: LtrText(p))).toList(),
                    onChanged: (val) {
                      if (val != null) setS(() => selected = val);
                    },
                  ),
                  const SizedBox(height: 14),
                  _PlatBtn(
                    label: 'حفظ الباقة الجديدة',
                    icon: Icons.check_rounded,
                    primary: true,
                    onTap: () async {
                      Navigator.of(ctx).pop();
                      final ok = await _runOp(() async {
                        final r = await MikroTikClient.instance.command('/ip/hotspot/user/set', {'.id': v.id, 'profile': selected});
                        if (!r.ok) throw Exception(r.error);
                      });
                      if (ok && mounted) {
                        showNovaToast(context, 'تم تغيير باقة ${v.name} إلى $selected ✓');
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

  /* ==================== BATCH VOUCHER GENERATOR ==================== */

  void _openBatchGeneratorSheet() {
    final profNames = _profiles.isNotEmpty ? _profiles.map((e) => e.name).toList() : ['default'];
    String selectedProfile = (_profileFilter.isNotEmpty && profNames.contains(_profileFilter)) ? _profileFilter : profNames.first;
    final countCtrl = TextEditingController(text: '10');
    final prefixCtrl = TextEditingController();
    final uptimeCtrl = TextEditingController();
    final gbCtrl = TextEditingController();
    final commentCtrl = TextEditingController(text: 'Batch-${fmtDateIso(DateTime.now())}');
    int codeLen = 8;
    bool samePass = true;
    bool digitsOnly = true;
    bool generating = false;
    int progressDone = 0;
    int progressTotal = 0;

    String randCode(math.Random rng, int len, bool numeric) {
      const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
      const nums = '0123456789';
      final src = numeric ? nums : chars;
      final buf = StringBuffer();
      for (int i = 0; i < len; i++) {
        buf.write(src[rng.nextInt(src.length)]);
      }
      return buf.toString();
    }

    _withPausedSheet(() {
      return showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setS) {
            final pal = NovaThemeScope.of(ctx);
            final accentPrimary = _accentPrimary(pal);
            final curCount = int.tryParse(countCtrl.text.trim()) ?? 10;

            return _PlatinumSheetShell(
              title: 'مولّد كروت الهوتسبوت',
              subtitle: 'توليد دفعة كروت مباشرة على MikroTik مع معاينة ونسخ فوري',
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [1, 5, 10, 20, 50].map((c) {
                      final active = curCount == c;
                      return _TactileWrap(
                        onTap: generating ? null : () => setS(() => countCtrl.text = '$c'),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6.5),
                          decoration: BoxDecoration(
                            gradient: active ? _metallicGrad(pal) : null,
                            color: active ? null : Colors.white.withAlpha(0x0B),
                            borderRadius: BorderRadius.circular(11),
                            border: Border.all(color: active ? Colors.white.withAlpha(0x88) : Colors.white.withAlpha(0x18)),
                          ),
                          child: Text(
                            c == 1 ? 'كرت واحد' : '$c كروت',
                            style: TextStyle(color: active ? pal.gDark : pal.text, fontSize: 11.5, fontWeight: FontWeight.w800),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: Directionality(
                          textDirection: TextDirection.ltr,
                          child: TextField(
                            controller: countCtrl,
                            enabled: !generating,
                            keyboardType: TextInputType.number,
                            onChanged: (_) => setS(() {}),
                            style: TextStyle(color: pal.text, fontWeight: FontWeight.w700),
                            decoration: const InputDecoration(labelText: 'العدد (1-100)'),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 2,
                        child: DropdownButtonFormField<String>(
                          value: selectedProfile,
                          dropdownColor: pal.cardTop,
                          style: TextStyle(color: pal.text, fontSize: 13.5),
                          decoration: const InputDecoration(labelText: 'الباقة'),
                          items: profNames.map((p) => DropdownMenuItem(value: p, child: LtrText(p))).toList(),
                          onChanged: generating
                              ? null
                              : (v) {
                                  if (v != null) setS(() => selectedProfile = v);
                                },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: Directionality(
                          textDirection: TextDirection.ltr,
                          child: TextField(
                            controller: prefixCtrl,
                            enabled: !generating,
                            style: TextStyle(color: pal.text),
                            decoration: const InputDecoration(labelText: 'بادئة (اختياري)', hintText: 'SF'),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: DropdownButtonFormField<int>(
                          value: codeLen,
                          dropdownColor: pal.cardTop,
                          style: TextStyle(color: pal.text, fontSize: 13.5),
                          decoration: const InputDecoration(labelText: 'طول الكود'),
                          items: const [6, 8, 10, 12]
                              .map((l) => DropdownMenuItem(value: l, child: _NumText('$l خانات')))
                              .toList(),
                          onChanged: generating
                              ? null
                              : (v) {
                                  if (v != null) setS(() => codeLen = v);
                                },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: Directionality(
                          textDirection: TextDirection.ltr,
                          child: TextField(
                            controller: uptimeCtrl,
                            enabled: !generating,
                            style: TextStyle(color: pal.text),
                            decoration: const InputDecoration(labelText: 'سقف الوقت', hintText: '1d أو 12h'),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Directionality(
                          textDirection: TextDirection.ltr,
                          child: TextField(
                            controller: gbCtrl,
                            enabled: !generating,
                            keyboardType: const TextInputType.numberWithOptions(decimal: true),
                            style: TextStyle(color: pal.text),
                            decoration: const InputDecoration(labelText: 'سقف البيانات (GB)', hintText: 'مثال: 5'),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: commentCtrl,
                    enabled: !generating,
                    style: TextStyle(color: pal.text),
                    decoration: const InputDecoration(labelText: 'ملاحظة الدفعة (Batch Tag)'),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: _PlatBtn(
                          label: samePass ? 'كود فقط (User=Pass)' : 'يوزر + باسورد منفصل',
                          height: 38,
                          primary: samePass,
                          onTap: generating ? null : () => setS(() => samePass = !samePass),
                        ),
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: _PlatBtn(
                          label: digitsOnly ? 'أرقام فقط' : 'أحرف وأرقام',
                          height: 38,
                          primary: !digitsOnly,
                          onTap: generating ? null : () => setS(() => digitsOnly = !digitsOnly),
                        ),
                      ),
                    ],
                  ),
                  if (generating) ...[
                    const SizedBox(height: 12),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(99),
                      child: LinearProgressIndicator(
                        value: progressTotal > 0 ? progressDone / progressTotal : null,
                        minHeight: 6,
                        color: accentPrimary,
                        backgroundColor: Colors.white.withAlpha(0x18),
                      ),
                    ),
                    const SizedBox(height: 5),
                    Center(
                      child: Text(
                        'جارٍ التوليد على الراوتر ($progressDone / $progressTotal)...',
                        style: TextStyle(color: accentPrimary, fontSize: 11.5, fontWeight: FontWeight.w700),
                      ),
                    ),
                  ],
                  const SizedBox(height: 14),
                  _PlatBtn(
                    label: generating ? 'جارٍ الإنشاء...' : 'توليد وحفظ على الراوتر',
                    icon: Icons.bolt_rounded,
                    primary: true,
                    onTap: generating
                        ? null
                        : () async {
                            final total = (int.tryParse(countCtrl.text.trim()) ?? 0).clamp(1, 100);
                            final pref = prefixCtrl.text.trim();
                            final limUp = uptimeCtrl.text.trim();
                            final gb = double.tryParse(gbCtrl.text.trim().replaceAll(',', '.')) ?? 0;
                            final limBytes = gb > 0 ? (gb * 1073741824).round().toString() : '';
                            final cmt = commentCtrl.text.trim();

                            setS(() {
                              generating = true;
                              progressDone = 0;
                              progressTotal = total;
                            });

                            final rng = math.Random.secure();
                            final existingNames = _items.map((e) => e.name.toLowerCase()).toSet();
                            final created = <(String user, String pass)>[];
                            final api = MikroTikClient.instance;

                            for (int i = 0; i < total; i++) {
                              String u = '';
                              for (int tries = 0; tries < 10; tries++) {
                                final cand = '$pref${randCode(rng, codeLen, digitsOnly)}';
                                if (!existingNames.contains(cand.toLowerCase())) {
                                  u = cand;
                                  existingNames.add(cand.toLowerCase());
                                  break;
                                }
                              }
                              if (u.isEmpty) continue;
                              final p = samePass ? u : randCode(rng, math.max(4, codeLen - 2), digitsOnly);
                              final params = <String, String>{
                                'name': u,
                                'password': p,
                                'profile': selectedProfile,
                                if (limUp.isNotEmpty) 'limit-uptime': limUp,
                                if (limBytes.isNotEmpty) 'limit-bytes-total': limBytes,
                                if (cmt.isNotEmpty) 'comment': cmt,
                              };
                              final r = await api.command('/ip/hotspot/user/add', params);
                              if (r.ok) {
                                created.add((u, p));
                              }
                              if (ctx.mounted) {
                                setS(() => progressDone = i + 1);
                              }
                            }

                            if (ctx.mounted) Navigator.of(ctx).pop();
                            if (mounted) {
                              _hapticHeavy();
                              showNovaToast(context, 'تم توليد ${created.length} كرت بنجاح ✓');
                              await _refresh(silent: true);
                              if (created.isNotEmpty && mounted) {
                                _openGeneratedBatchPreview(created, selectedProfile, limUp, gb);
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

  void _openGeneratedBatchPreview(List<(String, String)> cards, String profile, String limUp, double gb) {
    _withPausedSheet(() {
      return showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (ctx) {
          final pal = NovaThemeScope.of(ctx);
          final accentPrimary = _accentPrimary(pal);
          final summary = [
            'دفعة كروت هوتسبوت ($profile) — العدد: ${cards.length}',
            if (limUp.isNotEmpty) 'الوقت: $limUp',
            if (gb > 0) 'الرصيد: ${gb % 1 == 0 ? gb.toInt() : gb} GB',
            '——————————',
            ...cards.map((c) => c.$1 == c.$2 ? c.$1 : '${c.$1}  |  ${c.$2}'),
          ].join('\n');

          return _PlatinumSheetShell(
            title: 'دفعة الكروت الجاهزة (${cards.length})',
            subtitle: 'باقة $profile • جاهزة للنسخ أو المشاركة عبر واتساب',
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                GridView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 2,
                    mainAxisSpacing: 7,
                    crossAxisSpacing: 7,
                    mainAxisExtent: 64,
                  ),
                  itemCount: math.min(cards.length, 24),
                  itemBuilder: (_, i) {
                    final c = cards[i];
                    return Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      decoration: BoxDecoration(
                        color: Colors.white.withAlpha(0x09),
                        borderRadius: BorderRadius.circular(13),
                        border: Border.all(color: accentPrimary.withAlpha(0x45)),
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          _NumText(
                            c.$1,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: pal.text, fontSize: 14, fontWeight: FontWeight.w800),
                          ),
                          const SizedBox(height: 2),
                          _NumText(
                            c.$1 == c.$2 ? profile : 'Pass: ${c.$2}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: accentPrimary, fontSize: 10, fontWeight: FontWeight.w600),
                          ),
                        ],
                      ),
                    );
                  },
                ),
                if (cards.length > 24)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Center(
                      child: Text(
                        '+ ${cards.length - 24} كرت إضافي ستُنسخ جميعها بالكامل',
                        style: TextStyle(color: pal.muted, fontSize: 11),
                      ),
                    ),
                  ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: _PlatBtn(
                        label: 'نسخ كل الكروت',
                        icon: Icons.copy_all_rounded,
                        primary: true,
                        onTap: () async {
                          await copyToClipboard(summary);
                          if (ctx.mounted) Navigator.of(ctx).pop();
                          if (mounted) showNovaToast(context, 'تم نسخ ${cards.length} كرت للحافظة ✓');
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _PlatBtn(
                        label: 'مشاركة واتساب',
                        icon: Icons.chat_rounded,
                        gradient: const LinearGradient(colors: [Color(0xFF16A36E), Color(0xFF0E6F4E)]),
                        textColor: Colors.white,
                        onTap: () async {
                          final url = 'https://wa.me/?text=${Uri.encodeComponent(summary)}';
                          Navigator.of(ctx).pop();
                          final ok = await openExternalUrl(url);
                          if (!ok) {
                            await copyToClipboard(summary);
                            if (mounted) showNovaToast(context, 'تم نسخ الدفعة للحافظة ✓');
                          }
                        },
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      );
    });
  }

  /* ==================== PROFILES MANAGER & ADD PROFILE ==================== */

  void _openProfilesSheet() {
    final nameCtrl = TextEditingController();
    final rateCtrl = TextEditingController(text: '2M/4M');
    final sharedCtrl = TextEditingController(text: '1');
    final timeoutCtrl = TextEditingController();

    _withPausedSheet(() {
      return showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (ctx) {
          final pal = NovaThemeScope.of(ctx);
          final accentPrimary = _accentPrimary(pal);
          return _PlatinumSheetShell(
            title: 'باقات الهوتسبوت (${_profiles.length})',
            subtitle: 'عرض الباقات الحالية أو إنشاء باقة جديدة مباشرة على الراوتر',
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_profiles.isNotEmpty) ...[
                  ..._profiles.take(14).map((p) {
                    final cnt = _items.where((x) => x.profile == p.name).length;
                    return Container(
                      margin: const EdgeInsets.only(bottom: 7),
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      decoration: BoxDecoration(
                        color: Colors.white.withAlpha(0x08),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: Colors.white.withAlpha(0x14)),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                _NumText(p.name, style: TextStyle(color: pal.text, fontSize: 13.5, fontWeight: FontWeight.w800)),
                                const SizedBox(height: 2),
                                Text(
                                  'أجهزة: ${p.sharedUsers} • كروت: $cnt${p.sessionTimeout.isNotEmpty ? ' • جلسة: ${p.sessionTimeout}' : ''}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(color: pal.muted, fontSize: 10.8),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          _MicroPill(
                            text: p.rateLimit.isNotEmpty ? p.rateLimit : 'مفتوح',
                            color: accentPrimary,
                            ltr: p.rateLimit.isNotEmpty,
                          ),
                        ],
                      ),
                    );
                  }),
                  const SizedBox(height: 10),
                  Container(height: 1, color: Colors.white.withAlpha(0x14)),
                  const SizedBox(height: 12),
                ],
                Text('إضافة باقة جديدة', style: TextStyle(color: pal.text, fontSize: 13.5, fontWeight: FontWeight.w800)),
                const SizedBox(height: 9),
                Row(
                  children: [
                    Expanded(
                      child: Directionality(
                        textDirection: TextDirection.ltr,
                        child: TextField(
                          controller: nameCtrl,
                          style: TextStyle(color: pal.text),
                          decoration: const InputDecoration(labelText: 'اسم الباقة', hintText: 'VIP-4M'),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Directionality(
                        textDirection: TextDirection.ltr,
                        child: TextField(
                          controller: rateCtrl,
                          style: TextStyle(color: pal.text),
                          decoration: const InputDecoration(labelText: 'السرعة (rx/tx)', hintText: '2M/4M'),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 9),
                Row(
                  children: [
                    Expanded(
                      child: Directionality(
                        textDirection: TextDirection.ltr,
                        child: TextField(
                          controller: sharedCtrl,
                          keyboardType: TextInputType.number,
                          style: TextStyle(color: pal.text),
                          decoration: const InputDecoration(labelText: 'الأجهزة المسموحة'),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Directionality(
                        textDirection: TextDirection.ltr,
                        child: TextField(
                          controller: timeoutCtrl,
                          style: TextStyle(color: pal.text),
                          decoration: const InputDecoration(labelText: 'مهلة الجلسة', hintText: '1d (اختياري)'),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 13),
                _PlatBtn(
                  label: 'إنشاء الباقة على الراوتر',
                  icon: Icons.add_rounded,
                  primary: true,
                  onTap: () async {
                    final n = nameCtrl.text.trim();
                    if (n.isEmpty) {
                      showNovaToast(ctx, 'أدخل اسم الباقة', error: true);
                      return;
                    }
                    Navigator.of(ctx).pop();
                    final ok = await _runOp(() async {
                      final params = <String, String>{
                        'name': n,
                        'shared-users': sharedCtrl.text.trim().isEmpty ? '1' : sharedCtrl.text.trim(),
                        if (rateCtrl.text.trim().isNotEmpty) 'rate-limit': rateCtrl.text.trim(),
                        if (timeoutCtrl.text.trim().isNotEmpty) 'session-timeout': timeoutCtrl.text.trim(),
                      };
                      final r = await MikroTikClient.instance.command('/ip/hotspot/user/profile/add', params);
                      if (!r.ok) throw Exception(r.error);
                    });
                    if (ok && mounted) {
                      _hapticMedium();
                      showNovaToast(context, 'تمت إضافة الباقة $n ✓');
                      await _refresh(silent: true);
                    }
                  },
                ),
              ],
            ),
          );
        },
      );
    });
  }

  /* ==================== HELPERS ==================== */

  Color _accentPrimary(NovaPalette pal) => pal.id == NovaThemeId.obsidianGold ? pal.g1 : pal.sky;
  Color _accentDeep(NovaPalette pal) => pal.id == NovaThemeId.obsidianGold ? pal.g3 : pal.blue;

  Color _stateColor(_CardState st, NovaPalette pal) {
    switch (st) {
      case _CardState.active:
        return pal.ok;
      case _CardState.unused:
        return _accentPrimary(pal);
      case _CardState.used:
        return pal.warn;
      case _CardState.expired:
        return pal.err;
      case _CardState.disabled:
        return pal.muted;
    }
  }

  String _stateLabel(_CardState st) {
    switch (st) {
      case _CardState.active:
        return 'متصل';
      case _CardState.unused:
        return 'جديد';
      case _CardState.used:
        return 'مستخدم';
      case _CardState.expired:
        return 'منتهي';
      case _CardState.disabled:
        return 'معطّل';
    }
  }

  void _toggleQuickFilter(String key) {
    _hapticLight();
    setState(() => _filter = _filter == key ? 'all' : key);
  }

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final accentPrimary = _accentPrimary(pal);
    final accentDeep = _accentDeep(pal);
    final animDur = _shouldPoll ? const Duration(milliseconds: 620) : Duration.zero;

    final filtered = _filteredItems();
    final activeCnt = _items.where((x) => x.state == _CardState.active).length;
    final unusedCnt = _items.where((x) => x.state == _CardState.unused).length;
    final usedCnt = _items.where((x) => x.state == _CardState.used).length;
    final expiredCnt = _items.where((x) => x.state == _CardState.expired).length;
    final disabledCnt = _items.where((x) => x.state == _CardState.disabled).length;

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
                    // 1. SLIM EXECUTIVE TOP BAR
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
                                  _selectMode ? 'تم تحديد ${_selectedIds.length}' : 'الهوتسبوت',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(color: pal.text, fontSize: 18, fontWeight: FontWeight.w800, height: 1.12),
                                ),
                                Text(
                                  _selectMode
                                      ? 'اختر الكروت للنسخ أو الفصل أو الحذف'
                                      : 'الإجمالي: ${_items.length} كرت • $activeCnt متصل',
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
                              icon: _selectedIds.length == filtered.length ? Icons.deselect_rounded : Icons.select_all_rounded,
                              iconColor: accentPrimary,
                              tooltip: 'تحديد الكل',
                              onTap: () {
                                _hapticLight();
                                setState(() {
                                  if (_selectedIds.length == filtered.length) {
                                    _selectedIds.clear();
                                  } else {
                                    _selectedIds
                                      ..clear()
                                      ..addAll(filtered.map((e) => e.id));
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
                              icon: Icons.layers_outlined,
                              iconColor: pal.g1,
                              tooltip: 'الباقات',
                              onTap: _openProfilesSheet,
                            ),
                            const SizedBox(width: 5),
                            _GlassBtn(
                              icon: Icons.refresh_rounded,
                              tooltip: 'تحديث',
                              onTap: _loading ? null : () => _refresh(),
                            ),
                            const SizedBox(width: 5),
                            _GlassBtn(
                              icon: Icons.add_card_rounded,
                              metallic: true,
                              tooltip: 'توليد كروت',
                              onTap: _openBatchGeneratorSheet,
                            ),
                          ],
                        ],
                      ),
                    ),

                    // =========================================================
                    // 2. SLIM SPECULAR-RIM TELEMETRY STAGE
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
                              Row(
                                children: [
                                  ValueListenableBuilder<double>(
                                    valueListenable: _totalDlVN,
                                    builder: (_, bps, __) {
                                      final mbps = bps / 1000000.0;
                                      final ceiling = mbps > 200 ? 400.0 : (mbps > 90 ? 200.0 : 100.0);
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
                                                    child: Icon(Icons.wifi_rounded, color: accentPrimary, size: 14),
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
                                              Text('سحب الهوتسبوت الحي', style: TextStyle(color: pal.muted, fontSize: 9.8, fontWeight: FontWeight.w600)),
                                            ],
                                          ),
                                        ],
                                      );
                                    },
                                  ),
                                  const Spacer(),
                                  ValueListenableBuilder<Map<String, _HsSpeed>>(
                                    valueListenable: _speedsVN,
                                    builder: (_, speeds, __) {
                                      _HsVoucher? top;
                                      double peak = 0;
                                      for (final v in _items) {
                                        final val = speeds[v.name]?.dlBps ?? 0;
                                        if (v.online && val > peak) {
                                          peak = val;
                                          top = v;
                                        }
                                      }
                                      if (top == null) {
                                        return _TactileWrap(
                                          onTap: _openBatchGeneratorSheet,
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4.5),
                                            decoration: BoxDecoration(
                                              color: accentPrimary.withAlpha(0x1E),
                                              borderRadius: BorderRadius.circular(99),
                                              border: Border.all(color: accentPrimary.withAlpha(0x4C)),
                                            ),
                                            child: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Icon(Icons.add_rounded, color: accentPrimary, size: 13),
                                                const SizedBox(width: 3),
                                                Text('توليد دفعة', style: TextStyle(color: accentPrimary, fontSize: 10.2, fontWeight: FontWeight.w700)),
                                              ],
                                            ),
                                          ),
                                        );
                                      }
                                      final topCard = top;
                                      return _TactileWrap(
                                        onTap: () => _openVoucherSheet(topCard),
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
                                                  '${topCard.name} • ${fmtMbps(peak)}',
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

                              Row(
                                children: [
                                  _StageCounter(
                                    value: '$activeCnt',
                                    label: 'متصل',
                                    color: pal.ok,
                                    active: _filter == 'active',
                                    onTap: () => _toggleQuickFilter('active'),
                                  ),
                                  _stageSep(),
                                  _StageCounter(
                                    value: '$unusedCnt',
                                    label: 'جديد',
                                    color: accentPrimary,
                                    active: _filter == 'unused',
                                    onTap: () => _toggleQuickFilter('unused'),
                                  ),
                                  _stageSep(),
                                  _StageCounter(
                                    value: '$usedCnt',
                                    label: 'مستخدم',
                                    color: pal.warn,
                                    active: _filter == 'used',
                                    onTap: () => _toggleQuickFilter('used'),
                                  ),
                                  _stageSep(),
                                  _StageCounter(
                                    value: '${expiredCnt + disabledCnt}',
                                    label: 'منتهي',
                                    color: pal.err,
                                    active: _filter == 'expired',
                                    onTap: () => _toggleQuickFilter('expired'),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),

                    // =========================================================
                    // 3. COMPACT SEARCH + FILTER PILLS + PROFILES RAIL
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
                              hintText: 'ابحث بالكود، الباقة، الـ IP، الماك أو الملاحظة...',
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

                    // Status Filter Pills
                    SizedBox(
                      height: 30,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        children: [
                          _FilterPill('الكل (${_items.length})', _filter == 'all', () => setState(() => _filter = 'all')),
                          _FilterPill('متصل ($activeCnt)', _filter == 'active', () => setState(() => _filter = 'active'), dot: pal.ok),
                          _FilterPill('جديد ($unusedCnt)', _filter == 'unused', () => setState(() => _filter = 'unused'), dot: accentPrimary),
                          _FilterPill('مستخدم ($usedCnt)', _filter == 'used', () => setState(() => _filter = 'used'), dot: pal.warn),
                          _FilterPill('منتهي ($expiredCnt)', _filter == 'expired', () => setState(() => _filter = 'expired'), dot: pal.err),
                          if (disabledCnt > 0)
                            _FilterPill('معطّل ($disabledCnt)', _filter == 'disabled', () => setState(() => _filter = 'disabled'), dot: pal.muted),
                          _FilterPill('أعلى سحب', _filter == 'top', () => setState(() => _filter = 'top'), dot: pal.g1),
                        ],
                      ),
                    ),

                    // Profiles Rail + '+ باقة'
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
                              onTap: _openProfilesSheet,
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10),
                                decoration: BoxDecoration(
                                  gradient: _metallicGrad(pal),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Center(
                                  child: Text('+ باقة', style: TextStyle(color: pal.gDark, fontSize: 10.8, fontWeight: FontWeight.w800)),
                                ),
                              ),
                            ),
                          ),
                          _ProfileChip('كل الباقات', _profileFilter.isEmpty, () => setState(() => _profileFilter = '')),
                          ..._profiles.map((p) {
                            final cnt = _items.where((x) => x.profile == p.name).length;
                            return _ProfileChip('${p.name} ($cnt)', _profileFilter == p.name, () => setState(() => _profileFilter = p.name));
                          }),
                        ],
                      ),
                    ),

                    // =========================================================
                    // 4. VOUCHERS LIST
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
                                          Icon(Icons.confirmation_number_outlined, color: pal.muted.withAlpha(0x90), size: 38),
                                          const SizedBox(height: 7),
                                          Text('لا توجد كروت مطابقة للفلتر الحالي', style: TextStyle(color: pal.muted, fontSize: 13)),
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
                                        itemBuilder: (_, idx) => _buildVoucherCard(filtered[idx], pal),
                                      ),
                                    ),
                    ),
                  ],
                ),
              ),
            ),
          ),

          // ===================================================================
          // 5. FLOATING MULTI-SELECT BULK BAR
          // ===================================================================
          if (_selectMode && _selectedIds.isNotEmpty)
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
                            label: 'نسخ الكروت',
                            icon: Icons.copy_all_rounded,
                            height: 40,
                            primary: true,
                            onTap: _bulkCopySelected,
                          ),
                        ),
                        const SizedBox(width: 7),
                        Expanded(
                          child: _PlatBtn(
                            label: 'قطع الجلسة',
                            icon: Icons.refresh_rounded,
                            height: 40,
                            onTap: _actionBusy ? null : _bulkKickSelected,
                          ),
                        ),
                        const SizedBox(width: 7),
                        Expanded(
                          child: _PlatBtn(
                            label: 'حذف',
                            icon: Icons.delete_outline_rounded,
                            height: 40,
                            danger: true,
                            onTap: _actionBusy ? null : _bulkDeleteSelected,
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

  Widget _buildVoucherCard(_HsVoucher v, NovaPalette pal) {
    final accent = _stateColor(v.state, pal);
    final accentPrimary = _accentPrimary(pal);
    final selected = _selectedIds.contains(v.id);
    final hasQuota = v.limitBytesTotal > 0;
    final quotaRatio = hasQuota ? (v.totalBytes / v.limitBytesTotal).clamp(0.0, 1.0) : 0.0;

    return Opacity(
      opacity: v.state == _CardState.disabled ? 0.72 : 1.0,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 7.5),
        child: GestureDetector(
          onLongPress: () => _toggleSelectMode(v.id),
          child: _TactileWrap(
            onTap: _selectMode ? () => _toggleIdSelected(v.id) : () => _openVoucherSheet(v),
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
                  color: selected ? accentPrimary.withAlpha(0xCC) : Colors.white.withAlpha(0x16),
                  width: selected ? 1.2 : 1,
                ),
                boxShadow: const [BoxShadow(color: Color(0x5A000000), blurRadius: 14, offset: Offset(0, 7))],
              ),
              clipBehavior: Clip.antiAlias,
              child: Stack(
                children: [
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
                        if (_selectMode)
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

                        // Voucher Info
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
                                    child: _NumText(
                                      v.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(color: pal.text, fontSize: 15, fontWeight: FontWeight.w800, letterSpacing: 0.3),
                                    ),
                                  ),
                                  if (v.password.isNotEmpty && v.password != v.name) ...[
                                    const SizedBox(width: 5),
                                    Flexible(
                                      child: _NumText(
                                        '/ ${v.password}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(color: pal.muted, fontSize: 11.5, fontWeight: FontWeight.w600),
                                      ),
                                    ),
                                  ],
                                  if (v.mac.isNotEmpty) ...[
                                    const SizedBox(width: 5),
                                    Icon(Icons.lock_rounded, color: pal.g1, size: 12.5),
                                  ],
                                ],
                              ),
                              const SizedBox(height: 6),
                              Wrap(
                                spacing: 4.5,
                                runSpacing: 4.5,
                                children: [
                                  _MicroPill(text: v.profile, color: accentPrimary, ltr: true),
                                  _MicroPill(text: _stateLabel(v.state), color: accent),
                                  if (v.limitUptime.isNotEmpty)
                                    _MicroPill(text: v.limitUptime, icon: Icons.timer_outlined, color: pal.g1, ltr: true),
                                  if (v.totalBytes > 0)
                                    _MicroPill(
                                      text: hasQuota ? '${fmtBytes(v.totalBytes)} / ${fmtBytes(v.limitBytesTotal)}' : fmtBytes(v.totalBytes),
                                      icon: Icons.data_usage_rounded,
                                      color: pal.sub,
                                      ltr: true,
                                    ),
                                  if (v.activeIp.isNotEmpty)
                                    _MicroPill(text: v.activeIp, color: pal.sky, ltr: true),
                                  if (v.comment.isNotEmpty)
                                    _MicroPill(text: v.comment, color: pal.muted),
                                ],
                              ),
                              if (hasQuota && v.totalBytes > 0) ...[
                                const SizedBox(height: 6),
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(99),
                                  child: Container(
                                    height: 3,
                                    color: Colors.white.withAlpha(0x16),
                                    alignment: AlignmentDirectional.centerStart,
                                    child: FractionallySizedBox(
                                      widthFactor: quotaRatio.clamp(0.03, 1.0),
                                      child: Container(color: quotaRatio > 0.85 ? pal.err : accentPrimary),
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),

                        // Right Gauge (Live Speed Ring when online, Quick Copy Pill when offline)
                        if (v.online)
                          ValueListenableBuilder<Map<String, _HsSpeed>>(
                            valueListenable: _speedsVN,
                            builder: (_, spMap, __) {
                              final sp = spMap[v.name] ?? const _HsSpeed();
                              return _SpeedRing(
                                speed: sp,
                                assignedLimit: _profileRates[v.profile] ?? '',
                              );
                            },
                          )
                        else
                          _TactileWrap(
                            onTap: _selectMode
                                ? () => _toggleIdSelected(v.id)
                                : () async {
                                    final txt = (v.password.isNotEmpty && v.password != v.name)
                                        ? '${v.name}\n${v.password}'
                                        : v.name;
                                    await copyToClipboard(txt);
                                    if (mounted) showNovaToast(context, 'تم نسخ ${v.name} ✓');
                                  },
                            child: Container(
                              width: 40,
                              height: 40,
                              decoration: BoxDecoration(
                                color: Colors.white.withAlpha(0x09),
                                borderRadius: BorderRadius.circular(13),
                                border: Border.all(color: Colors.white.withAlpha(0x18)),
                              ),
                              child: Icon(Icons.copy_rounded, color: accentPrimary, size: 17),
                            ),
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
 * NOVA PLATINUM FLAGSHIP — HOTSPOT PRIMITIVES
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

class _ProfileChip extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _ProfileChip(this.label, this.active, this.onTap);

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
  final double height;
  final Gradient? gradient;
  final Color? textColor;
  final VoidCallback? onTap;

  const _PlatBtn({
    required this.label,
    this.icon,
    this.primary = false,
    this.danger = false,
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
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: fg, fontSize: 13.2, fontWeight: FontWeight.w800),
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
  final _HsSpeed speed;
  final String assignedLimit;

  const _SpeedRing({required this.speed, required this.assignedLimit});

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final dl = fmtSpeedParts(speed.dlBps);
    final ul = fmtSpeedParts(speed.ulBps);
    final limitBps = _assignedLimitBps(assignedLimit);
    final pct = limitBps > 0 ? (speed.dlBps / limitBps).clamp(0.05, 1.0) : (speed.dlBps > 0 ? 0.28 : 0.08);
    final col = speed.dlBps >= 3500000
        ? pal.err
        : (speed.dlBps >= 1500000 ? pal.warn : pal.ok);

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
