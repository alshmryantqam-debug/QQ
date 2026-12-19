import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show FontFeature, ImageFilter;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/mikrotik/mikrotik_client.dart';
import '../../core/storage/nova_db.dart';
import '../../core/storage/router_store.dart';
import '../../core/theme/nova_theme.dart';
import '../../core/theme/nova_theme_pro.dart';
import '../../core/utils/router_parsers.dart';
import '../auth/login_screen.dart';
import '../billing/billing_screen.dart';
import '../hotspot/hotspot_screen.dart';
import '../pppoe/pppoe_screen.dart';
import '../pppoe/proof_card_sheet.dart';
import '../towers/towers_screen.dart';

/// ============================================================================
/// NOVA CLASSIC LUXURY — TWO LAYERS DEEPER (lib/features/dashboard/home_screen.dart)
/// Preserves the exact beloved Nova classic arrangement while elevating visual
/// craftsmanship and real RouterOS v7 operational depth:
///  • Staggered entrance choreography + smooth cubic Bézier sparklines + haptics
///  • Every Bento card unlocks deep live tools on tap without adding clutter:
///      - CPU/Temp/Storage -> System Telemetry Inspector (RAM, HDD, Sensors, Arch)
///      - Volt/Ping -> Multi-Target Latency Matrix (Google, Cloudflare, Gaming, DNS)
///      - Model/Board -> Instant Saved-Router Quick Switcher (zero logout)
///      - Speed Blue -> Live Dual Wave + Multi-WAN Load-Split Bar + Top-5 Hogs + 1-Tap Cap
///      - WAN Picker -> Persisted across restarts via SharedPreferences
///  • Spinning Conic-Gold Orb displays subtle live Health Index & launches:
///      Deep Health Check + 4-Table Ghost Hunter (Speed Leaks, Expired Online + Bulk Purge,
///      ARP Duplicate MAC + Make Static, Worst Flappers, Copy Report)
///  • Classic 2x2 Grid upgraded internally:
///      - Active Sessions Quick-Control (PPPoE/Hotspot tabs, Search, Kick, Open Router)
///      - Broadcast CPEs with Interface Filter Pills, Search & 1-Tap Browser Open
///      - Alerts & Filterable Live Router Logs (All/Errors/PPPoE/System + Search)
///      - WhatsApp Smart Reminder Center with Editable Saved Template
///      - Black-Box Snapshots (Backup/RSC/Restore/Delete/JSON DB Export)
///      - Tools & CLI + 1-Tap Cleanup of Temp Throttle Queues
///      - ShamCash SMS Auto-Parser -> Instant Renew + VIP PNG Receipt
///      - 4-Tab Multi-WAN / Failover (D:1 <-> D:20) / PCC Mangle / WireGuard VPN
///      - Frosted 4-Digit Obsidian PIN Vault & Global Omni-Search in Header
/// ============================================================================

const String _kPinKey = 'nova_vault_pin_v1';
const String _kWanKey = 'nova_selected_wan_v1';
const String _kWaTplKey = 'nova_wa_tpl_v1';
const String _kCapTag = 'NOVA_CAP:';
const String _kDefaultWaTpl =
    'السلام عليكم {name}، اشتراك الإنترنت ({user}) ينتهي بتاريخ {date}. نرجو التجديد لضمان استمرار الخدمة. شكراً لك';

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

class _LiveHog {
  final String username;
  final double dlMbps;
  final double ulMbps;
  const _LiveHog(this.username, this.dlMbps, this.ulMbps);
}

class _WanShare {
  final String name;
  final double dlMbps;
  final double ulMbps;
  const _WanShare(this.name, this.dlMbps, this.ulMbps);
}

class _PingResult {
  final int sent;
  final int recv;
  final double avgMs;
  const _PingResult(this.sent, this.recv, this.avgMs);
}

Future<_PingResult> _pingHost(String address, {int count = 3, String interval = '280ms'}) async {
  final api = MikroTikClient.instance;
  var res = await api.command(
    '/ping',
    {'address': address, 'count': '$count', 'interval': interval},
    const Duration(seconds: 9),
  );
  if (!res.ok) {
    res = await api.command('/ping', {'address': address, 'count': '$count'}, const Duration(seconds: 9));
  }
  final times = <double>[];
  int sent = count;
  int recv = 0;
  if (res.ok) {
    for (final row in res.rows) {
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
  return _PingResult(sent > 0 ? sent : count, recv, avg);
}

String _fmtUptimeAr(String? raw) {
  final s = (raw ?? '').trim();
  if (s.isEmpty || s == '0s') return 'أقل من دقيقة';
  final w = int.tryParse(RegExp(r'(\d+)w').firstMatch(s)?.group(1) ?? '') ?? 0;
  final d = int.tryParse(RegExp(r'(\d+)d').firstMatch(s)?.group(1) ?? '') ?? 0;
  final h = int.tryParse(RegExp(r'(\d+)h').firstMatch(s)?.group(1) ?? '') ?? 0;
  final m = int.tryParse(RegExp(r'(\d+)m').firstMatch(s)?.group(1) ?? '') ?? 0;
  final totalDays = w * 7 + d;
  if (totalDays > 0) return '$totalDays يوم و $h ساعة';
  if (h > 0) return '$h ساعة و $m د';
  return '$m دقيقة';
}

class HomeScreen extends StatefulWidget {
  final RouterProfile routerProfile;
  final bool enableLivePolling;

  const HomeScreen({
    super.key,
    required this.routerProfile,
    this.enableLivePolling = true,
  });

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with TickerProviderStateMixin {
  late final AnimationController _orbCtrl;
  late final AnimationController _shimmerCtrl;
  late final AnimationController _pulseCtrl;
  late final AnimationController _introCtrl;

  String _identity = 'Nova';
  String _board = '—';
  String _version = '—';
  String _arch = '';
  String _uptime = '—';

  int _cpu = 0;
  int _cpuCores = 0;
  int _ramPct = 0;
  double _memUsedBytes = 0;
  double _memTotalBytes = 0;
  int _tempC = 0;
  bool _hasTemp = false;
  String _voltStr = '';
  List<Map<String, String>> _healthRows = [];
  int _wanPingMs = 0;
  int _wanLossPct = 0;
  bool _hasWanPing = false;

  int _hddUsedMb = 0;
  int _hddTotalMb = 0;
  int _hddPct = 0;

  int _pppActive = 0;
  int _pppTotal = 0;
  int _hsActive = 0;
  int _hsCardsTotal = 0;
  int _neighborsCount = 0;
  int _towersCount = 0;
  int _etherUp = 0;
  int _etherTotal = 0;
  int _wgPeersCount = 0;
  int _arpConflicts = 0;
  double _monthIncome = 0;
  final List<String> _alerts = [];

  List<String> _selectableIfaces = [];
  String _selectedIface = '';

  double _dlMbps = 0;
  double _ulMbps = 0;
  final List<double> _cpuSpark = List<double>.filled(24, 0.0, growable: true);
  final List<double> _dlSpark = List<double>.filled(24, 0.0, growable: true);
  final List<double> _dlHistory = List<double>.filled(54, 0.0, growable: true);
  final List<double> _ulHistory = List<double>.filled(54, 0.0, growable: true);
  List<(String, double)> _topIfaces = [];
  List<_WanShare> _wanShares = [];
  List<_LiveHog> _topHogs = [];

  int? _clkBaseSec;
  DateTime? _clkSyncedAt;
  String _clkDateStr = '';
  String _clockDisplay = '—';
  Timer? _clockTimer;

  Map<String, (double rx, double tx)> _prevIfBytes = {};
  DateTime? _prevSnapAt;

  // Vault PIN state
  String _savedPin = '';
  bool _vaultLocked = false;

  bool _loading = false;
  bool _hasLoadedOnce = false;
  bool _paused = false;
  bool _tickBusy = false;
  bool _scanning = false;
  String _error = '';
  Timer? _liveTimer;
  DateTime? _lastBackAt;

  @override
  void initState() {
    super.initState();
    _identity = widget.routerProfile.label.isNotEmpty ? widget.routerProfile.label : 'Nova';
    _orbCtrl = AnimationController(vsync: this, duration: const Duration(seconds: 9));
    _shimmerCtrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 4600));
    _pulseCtrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 1800));
    _introCtrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 780));

    if (widget.enableLivePolling) {
      _introCtrl.forward();
      _orbCtrl.repeat();
      _shimmerCtrl.repeat();
      _pulseCtrl.repeat();
      _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) => _tickClock());
      _initPrefsAndRefresh();
    } else {
      _introCtrl.value = 1.0;
    }
  }

  @override
  void dispose() {
    _stopLive();
    _clockTimer?.cancel();
    _orbCtrl.dispose();
    _shimmerCtrl.dispose();
    _pulseCtrl.dispose();
    _introCtrl.dispose();
    super.dispose();
  }

  Future<void> _initPrefsAndRefresh() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final p = (sp.getString(_kPinKey) ?? '').trim();
      final savedWan = (sp.getString(_kWanKey) ?? '').trim();
      if (mounted) {
        setState(() {
          if (savedWan.isNotEmpty) _selectedIface = savedWan;
          if (p.length == 4) {
            _savedPin = p;
            _vaultLocked = true;
          }
        });
      }
    } catch (_) {}
    await _refreshAll();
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

  void _tickClock() {
    if (!mounted || _clkBaseSec == null || _clkSyncedAt == null) return;
    final elapsed = DateTime.now().difference(_clkSyncedAt!).inSeconds;
    final s = (_clkBaseSec! + elapsed) % 86400;
    final hh = (s ~/ 3600).toString().padLeft(2, '0');
    final mm = ((s % 3600) ~/ 60).toString().padLeft(2, '0');
    final ss = (s % 60).toString().padLeft(2, '0');
    final next = '$hh:$mm:$ss${_clkDateStr.isNotEmpty ? '  $_clkDateStr' : ''}';
    if (next != _clockDisplay) {
      setState(() => _clockDisplay = next);
    }
  }

  int _computeHealthScore() {
    int s = 100;
    if (_cpu > 85) {
      s -= 26;
    } else if (_cpu > 65) {
      s -= 12;
    } else if (_cpu > 45) {
      s -= 4;
    }
    if (_ramPct > 85) s -= 12;
    if (_hddPct > 90) s -= 10;
    if (_hasTemp && _tempC > 72) {
      s -= 18;
    } else if (_hasTemp && _tempC > 62) {
      s -= 6;
    }
    if (_hasWanPing) {
      if (_wanLossPct >= 50) {
        s -= 30;
      } else if (_wanLossPct > 0) {
        s -= 14;
      }
      if (_wanPingMs > 120) {
        s -= 10;
      } else if (_wanPingMs > 75) {
        s -= 4;
      }
    }
    if (_arpConflicts > 0) s -= math.min(12, _arpConflicts * 4);
    if (_alerts.isNotEmpty && s > 94) s = 94;
    return s.clamp(15, 100);
  }

  Future<void> _refreshAll() async {
    if (_loading) return;
    _stopLive();
    setState(() {
      _loading = true;
      _error = '';
    });

    final api = MikroTikClient.instance;
    try {
      final idRes = await api.command('/system/identity/print');
      if (!idRes.ok) {
        if (mounted) {
          setState(() {
            _error = idRes.error;
            _loading = false;
          });
        }
        return;
      }

      final resRes = await api.command('/system/resource/print');
      final hlRes = await api.command('/system/health/print');
      final clkRes = await api.command('/system/clock/print');
      final pppActRes = await api.command('/ppp/active/print', {'.proplist': '.id'});
      final pppSecRes = await api.command('/ppp/secret/print', {'.proplist': '.id,service'});
      final hsActRes = await api.command('/ip/hotspot/active/print', {'.proplist': '.id'});
      final hsUsrRes = await api.command('/ip/hotspot/user/print', {'.proplist': '.id,dynamic,default'});
      final nbrRes = await api.command('/ip/neighbor/print', {'.proplist': '.id'});
      final ifRes = await api.command('/interface/print', {'.proplist': 'name,type,running,disabled,rx-byte,tx-byte'});
      final wgRes = await api.command('/interface/wireguard/peers/print', {'.proplist': '.id'});
      final arpRes = await api.command('/ip/arp/print', {'.proplist': 'address,mac-address'});

      final customTowers = await NovaDb.instance.getCustomTowers();
      final ym = fmtDateIso(DateTime.now()).substring(0, 7);
      final pays = await NovaDb.instance.getPayments(limit: 400);
      final monthSum = pays.where((x) => x.createdAt.startsWith(ym)).fold<double>(0, (s, x) => s + x.amount);

      String volt = '';
      int tempVal = 0;
      bool foundTemp = false;
      for (final h in hlRes.rows) {
        final n = (h['name'] ?? '').toLowerCase();
        final v = (h['value'] ?? '').trim();
        if (n.contains('volt') && v.isNotEmpty && volt.isEmpty) {
          final nv = parseNum(v);
          final scaled = nv > 100 ? nv / 10.0 : nv;
          volt = '${scaled % 1 == 0 ? scaled.toInt() : scaled.toStringAsFixed(1)}V';
        }
        if ((h['voltage'] ?? '').isNotEmpty && volt.isEmpty) {
          final nv = parseNum(h['voltage']);
          final scaled = nv > 100 ? nv / 10.0 : nv;
          volt = '${scaled % 1 == 0 ? scaled.toInt() : scaled.toStringAsFixed(1)}V';
        }
        if (n.contains('temp') && v.isNotEmpty && !foundTemp) {
          tempVal = parseIntVal(v);
          foundTemp = true;
        }
        if ((h['temperature'] ?? '').isNotEmpty && !foundTemp) {
          tempVal = parseIntVal(h['temperature']);
          foundTemp = true;
        }
      }

      // Always run a fast 2-packet WAN ping for Health Score & fallback when no voltage sensor
      final p = await _pingHost('8.8.8.8', count: 2, interval: '250ms');
      final pingMs = p.recv > 0 ? p.avgMs.round() : 0;
      final lossPct = p.sent > 0 ? (((p.sent - p.recv) / p.sent) * 100).round().clamp(0, 100) : 100;

      int conflicts = 0;
      if (arpRes.ok) {
        final macToIps = <String, Set<String>>{};
        for (final row in arpRes.rows) {
          final mac = (row['mac-address'] ?? '').trim().toUpperCase();
          final ip = (row['address'] ?? '').trim();
          if (mac.isNotEmpty && ip.isNotEmpty) {
            macToIps.putIfAbsent(mac, () => <String>{}).add(ip);
          }
        }
        conflicts = macToIps.values.where((s) => s.length >= 2).length;
      }

      if (!mounted) return;

      final idName = idRes.rows.isNotEmpty ? (idRes.rows.first['name'] ?? '') : '';
      final r = resRes.rows.isNotEmpty ? resRes.rows.first : const <String, String>{};
      final totMem = parseNum(r['total-memory']);
      final freeMem = parseNum(r['free-memory']);
      final ramPct = totMem > 0 ? (((totMem - freeMem) / totMem) * 100).round().clamp(0, 100) : 0;
      final totHdd = parseNum(r['total-hdd-space']);
      final freeHdd = parseNum(r['free-hdd-space']);
      final hddTotMb = (totHdd / 1048576.0).round();
      final hddUsedMb = ((totHdd - freeHdd) / 1048576.0).round().clamp(0, hddTotMb > 0 ? hddTotMb : 99999);
      final hddPct = totHdd > 0 ? (((totHdd - freeHdd) / totHdd) * 100).round().clamp(0, 100) : 0;

      if (clkRes.ok && clkRes.rows.isNotEmpty) {
        final tStr = (clkRes.rows.first['time'] ?? '').trim();
        var dStr = (clkRes.rows.first['date'] ?? '').trim();
        if (RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(dStr)) {
          final pts = dStr.split('-');
          dStr = '${pts[2]}-${pts[1]}-${pts[0]}';
        }
        final tp = tStr.split(':');
        if (tp.length == 3) {
          _clkBaseSec = (int.tryParse(tp[0]) ?? 0) * 3600 + (int.tryParse(tp[1]) ?? 0) * 60 + (int.tryParse(tp[2]) ?? 0);
          _clkSyncedAt = DateTime.now();
          _clkDateStr = dStr;
          _clockDisplay = '$tStr${dStr.isNotEmpty ? '  $dStr' : ''}';
        }
      }

      int ethUp = 0;
      int ethTot = 0;
      final newAlerts = <String>[];
      final ifaceNames = <String>[];
      final snap = <String, (double, double)>{};

      for (final row in ifRes.rows) {
        final name = row['name'] ?? '';
        final type = (row['type'] ?? '').toLowerCase();
        if (name.startsWith('<pppoe-')) {
          snap[name] = (parseNum(row['rx-byte']), parseNum(row['tx-byte']));
          continue;
        }
        if (type == 'ether' || type == 'sfp' || type == 'sfp-sfpplus') {
          ethTot++;
          if (isRouterTrue(row['running'])) {
            ethUp++;
          } else if (!isRouterTrue(row['disabled'])) {
            newAlerts.add('الواجهة $name متوقفة');
          }
        }
        if (name.isNotEmpty) {
          ifaceNames.add(name);
          snap[name] = (parseNum(row['rx-byte']), parseNum(row['tx-byte']));
        }
      }
      _prevIfBytes = snap;
      _prevSnapAt = DateTime.now();

      String chosen = _selectedIface;
      if (ifaceNames.isNotEmpty && (chosen.isEmpty || !ifaceNames.contains(chosen))) {
        chosen = ifaceNames.contains('ether2')
            ? 'ether2'
            : (ifaceNames.contains('ether1') ? 'ether1' : ifaceNames.first);
      }

      final cpuVal = parseIntVal(r['cpu-load']).clamp(0, 100);
      if (cpuVal > 80) newAlerts.insert(0, 'المعالج مرتفع $cpuVal%');
      if (foundTemp && tempVal > 70) newAlerts.insert(0, 'حرارة الجهاز مرتفعة $tempVal°');
      if (conflicts > 0) newAlerts.insert(0, 'درع L2: تم رصد $conflicts جهاز بأكثر من IP في ARP');

      final pppSecCount = pppSecRes.ok
          ? pppSecRes.rows.where((s) {
              final svc = (s['service'] ?? 'any').toLowerCase();
              return svc.isEmpty || svc == 'any' || svc == 'pppoe';
            }).length
          : _pppTotal;
      final hsCards = hsUsrRes.ok
          ? hsUsrRes.rows.where((u) => !isRouterTrue(u['dynamic']) && !isRouterTrue(u['default'])).length
          : _hsCardsTotal;

      setState(() {
        _identity = idName.isNotEmpty ? idName : widget.routerProfile.label;
        _board = (r['board-name'] ?? '').isNotEmpty ? r['board-name']! : '—';
        final vp = (r['version'] ?? '').split(' ').take(2).join(' ').trim();
        _version = vp.isNotEmpty ? vp : '—';
        _arch = (r['architecture-name'] ?? '').trim();
        _uptime = _fmtUptimeAr(r['uptime']);
        _cpu = cpuVal;
        _cpuCores = parseIntVal(r['cpu-count']);
        _ramPct = ramPct;
        _memTotalBytes = totMem;
        _memUsedBytes = (totMem - freeMem).clamp(0, double.infinity);
        _tempC = tempVal;
        _hasTemp = foundTemp;
        _voltStr = volt;
        _healthRows = hlRes.ok ? hlRes.rows : [];
        _wanPingMs = pingMs;
        _wanLossPct = lossPct;
        _hasWanPing = true;
        _hddUsedMb = hddUsedMb;
        _hddTotalMb = hddTotMb;
        _hddPct = hddPct;
        _pppActive = pppActRes.ok ? pppActRes.rows.length : _pppActive;
        _pppTotal = pppSecCount;
        _hsActive = hsActRes.ok ? hsActRes.rows.length : _hsActive;
        _hsCardsTotal = hsCards;
        _neighborsCount = nbrRes.ok ? nbrRes.rows.length : _neighborsCount;
        _towersCount = customTowers.length;
        _etherUp = ethUp;
        _etherTotal = ethTot;
        _wgPeersCount = wgRes.ok ? wgRes.rows.length : 0;
        _arpConflicts = conflicts;
        _monthIncome = monthSum;
        _selectableIfaces = ifaceNames;
        _selectedIface = chosen;
        _alerts
          ..clear()
          ..addAll(newAlerts);
        _cpuSpark.add(cpuVal.toDouble());
        if (_cpuSpark.length > 24) _cpuSpark.removeAt(0);
        _hasLoadedOnce = true;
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

  Future<void> _liveTick() async {
    if (!mounted || _paused || _tickBusy || _loading || _vaultLocked) return;
    _tickBusy = true;
    try {
      final api = MikroTikClient.instance;
      final ifRes = await api.command('/interface/print', {'.proplist': 'name,type,running,rx-byte,tx-byte'}, const Duration(seconds: 6));
      final resRes = await api.command('/system/resource/print', {'.proplist': 'cpu-load,uptime,total-memory,free-memory'}, const Duration(seconds: 6));
      if (!mounted || _paused) return;

      if (ifRes.ok) {
        final now = DateTime.now();
        final dt = _prevSnapAt != null
            ? (now.difference(_prevSnapAt!).inMilliseconds / 1000.0).clamp(0.4, 10.0)
            : 1.0;

        double dlBps = 0;
        double ulBps = 0;
        double pppDl = 0;
        double pppUl = 0;
        int activePpp = 0;
        bool foundSel = false;
        final nextSnap = <String, (double, double)>{};
        final speeds = <(String, double)>[];
        final wans = <_WanShare>[];
        final hogs = <_LiveHog>[];

        for (final row in ifRes.rows) {
          final name = row['name'] ?? '';
          if (name.isEmpty) continue;
          final type = (row['type'] ?? '').toLowerCase();
          final rx = parseNum(row['rx-byte']);
          final tx = parseNum(row['tx-byte']);
          nextSnap[name] = (rx, tx);
          final prev = _prevIfBytes[name];

          if (name.startsWith('<pppoe-') && name.endsWith('>')) {
            activePpp++;
            if (prev != null) {
              final dB = ((tx >= prev.$2 ? tx - prev.$2 : 0.0) * 8.0) / dt;
              final uB = ((rx >= prev.$1 ? rx - prev.$1 : 0.0) * 8.0) / dt;
              pppDl += dB;
              pppUl += uB;
              if (dB > 50000) {
                hogs.add(_LiveHog(name.substring(7, name.length - 1), dB / 1e6, uB / 1e6));
              }
            }
            continue;
          }

          double rBps = 0;
          double tBps = 0;
          if (prev != null) {
            rBps = ((rx >= prev.$1 ? rx - prev.$1 : 0.0) * 8.0) / dt;
            tBps = ((tx >= prev.$2 ? tx - prev.$2 : 0.0) * 8.0) / dt;
          }
          speeds.add((name, rBps + tBps));
          if ((type == 'ether' || type == 'sfp' || type == 'sfp-sfpplus' || type == 'vlan') &&
              isRouterTrue(row['running']) &&
              rBps > 250000) {
            wans.add(_WanShare(name, rBps / 1e6, tBps / 1e6));
          }
          if (name == _selectedIface) {
            foundSel = true;
            dlBps = rBps;
            ulBps = tBps;
          }
        }

        if (!foundSel) {
          dlBps = pppDl;
          ulBps = pppUl;
        }
        speeds.sort((a, b) => b.$2.compareTo(a.$2));
        wans.sort((a, b) => b.dlMbps.compareTo(a.dlMbps));
        hogs.sort((a, b) => b.dlMbps.compareTo(a.dlMbps));
        _prevIfBytes = nextSnap;
        _prevSnapAt = now;

        final dlM = dlBps / 1000000.0;
        final ulM = ulBps / 1000000.0;
        final r = resRes.ok && resRes.rows.isNotEmpty ? resRes.rows.first : null;

        setState(() {
          _dlMbps = dlM;
          _ulMbps = ulM;
          _topIfaces = speeds.take(5).toList();
          _wanShares = wans.take(4).toList();
          _topHogs = hogs.take(5).toList();
          if (activePpp > 0) _pppActive = activePpp;
          _dlSpark.add(dlM);
          if (_dlSpark.length > 24) _dlSpark.removeAt(0);
          _dlHistory.add(dlM);
          if (_dlHistory.length > 54) _dlHistory.removeAt(0);
          _ulHistory.add(ulM);
          if (_ulHistory.length > 54) _ulHistory.removeAt(0);
          if (r != null) {
            final c = parseIntVal(r['cpu-load']).clamp(0, 100);
            _cpu = c;
            _cpuSpark.add(c.toDouble());
            if (_cpuSpark.length > 24) _cpuSpark.removeAt(0);
            _uptime = _fmtUptimeAr(r['uptime']);
            final tm = parseNum(r['total-memory']);
            final fm = parseNum(r['free-memory']);
            if (tm > 0) {
              _memTotalBytes = tm;
              _memUsedBytes = (tm - fm).clamp(0, double.infinity);
              _ramPct = (((tm - fm) / tm) * 100).round().clamp(0, 100);
            }
          }
        });
      }
    } catch (_) {
      // resilient live loop
    } finally {
      _tickBusy = false;
      if (mounted && !_paused) {
        _liveTimer = Timer(const Duration(milliseconds: 1000), _liveTick);
      }
    }
  }

  Future<void> _openRoute(Widget screen) async {
    _hapticLight();
    _paused = true;
    _stopLive();
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => screen));
    if (!mounted) return;
    _paused = false;
    _refreshAll();
  }

  Future<void> _openSheet(Widget sheet) async {
    _hapticLight();
    _paused = true;
    _stopLive();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => sheet,
    );
    if (!mounted) return;
    _paused = false;
    _startLive();
  }

  Future<void> _runOrbScan() async {
    if (_scanning) return;
    _hapticHeavy();
    setState(() => _scanning = true);
    if (widget.enableLivePolling) {
      _orbCtrl.duration = const Duration(milliseconds: 900);
      _orbCtrl.repeat();
    }
    await _openSheet(const _SuperScannerSheet());
    if (!mounted) return;
    setState(() => _scanning = false);
    if (widget.enableLivePolling) {
      _orbCtrl.duration = const Duration(seconds: 9);
      _orbCtrl.repeat();
    }
  }

  void _openSystemInspector() {
    final pal = NovaThemeScope.of(context);
    _openSheet(_SheetShell(
      title: 'معلومات الراوتر والعتاد',
      subtitle: '$_board${_arch.isNotEmpty ? ' • $_arch' : ''}',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: _HairlineCard(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('المعالج', style: TextStyle(color: pal.g2, fontSize: 12, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 4),
                      _NumText('$_cpu%', style: TextStyle(color: pal.g1, fontSize: 26, fontWeight: FontWeight.w300)),
                      Text(_cpuCores > 0 ? '$_cpuCores نواة فعلية' : 'RouterOS', style: TextStyle(color: pal.muted, fontSize: 11)),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _HairlineCard(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('الذاكرة RAM', style: TextStyle(color: pal.g2, fontSize: 12, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 4),
                      _NumText('$_ramPct%', style: TextStyle(color: pal.sky, fontSize: 26, fontWeight: FontWeight.w300)),
                      _NumText(
                        _memTotalBytes > 0 ? '${fmtBytes(_memUsedBytes)} / ${fmtBytes(_memTotalBytes)}' : '—',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: pal.muted, fontSize: 11),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          _HairlineCard(
            padding: const EdgeInsets.all(13),
            child: Column(
              children: [
                _kv('النظام', _version, ltr: true),
                _kv('مدة التشغيل', _uptime),
                _kv('مساحة التخزين', _hddTotalMb > 0 ? '$_hddUsedMb MB / $_hddTotalMb MB ($_hddPct%)' : '—', ltr: true),
                if (_hasTemp) _kv('درجة الحرارة', '$_tempC°C', ltr: true),
                if (_voltStr.isNotEmpty) _kv('الفولت', _voltStr, ltr: true),
                ..._healthRows.take(6).map((h) {
                  final n = (h['name'] ?? '').trim();
                  final v = (h['value'] ?? '').trim();
                  if (n.isEmpty || v.isEmpty) return const SizedBox.shrink();
                  return _kv(n, '$v${(h['type'] ?? '').isNotEmpty ? ' ${h['type']}' : ''}', ltr: true);
                }),
              ],
            ),
          ),
        ],
      ),
    ));
  }

  Widget _kv(String k, String v, {bool ltr = false}) {
    final pal = NovaThemeScope.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          Expanded(child: Text(k, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.muted, fontSize: 12.5))),
          const SizedBox(width: 8),
          Flexible(
            child: ltr
                ? _NumText(v, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 13, fontWeight: FontWeight.w600))
                : Text(v, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 13, fontWeight: FontWeight.w600)),
          ),
        ],
      ),
    );
  }

  void _openQuickRouterSwitcher() {
    _openSheet(_QuickRouterSwitcherSheet(
      currentId: widget.routerProfile.id,
      onSwitched: (profile) {
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(builder: (_) => HomeScreen(routerProfile: profile)),
        );
      },
      onAddNew: _switchRouter,
    ));
  }

  void _openWanPicker() {
    if (_selectableIfaces.isEmpty) {
      showNovaToast(context, 'اضغط تحديث لتحميل قائمة الواجهات');
      return;
    }
    _openSheet(_SheetShell(
      title: 'اختر خط السحب (WAN)',
      subtitle: 'يُحفظ اختيارك تلقائياً ويظهر في بطاقة السرعة والقياس',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: _selectableIfaces.take(18).map((name) {
          final on = name == _selectedIface;
          return Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _LuxBtn(
              label: name,
              primary: on,
              ltr: true,
              onTap: () async {
                _hapticLight();
                setState(() {
                  _selectedIface = name;
                  _dlSpark.fillRange(0, _dlSpark.length, 0.0);
                });
                try {
                  final sp = await SharedPreferences.getInstance();
                  await sp.setString(_kWanKey, name);
                } catch (_) {}
                if (mounted) Navigator.of(context).pop();
              },
            ),
          );
        }).toList(),
      ),
    ));
  }

  void _openPinSettings() {
    final pal = NovaThemeScope.of(context);
    final ctrl = TextEditingController();
    _openSheet(_SheetShell(
      title: 'خزنة القفل برمز PIN',
      subtitle: _savedPin.length == 4
          ? 'القفل مفعّل حالياً لحماية لوحة الراوتر'
          : 'عيّن رمزاً من 4 أرقام لقفل التطبيق عند فتحه',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_savedPin.length == 4) ...[
            _LuxBtn(
              label: 'قفل الشاشة الآن فوراً',
              icon: Icons.lock_rounded,
              primary: true,
              onTap: () {
                Navigator.of(context).pop();
                _hapticHeavy();
                setState(() => _vaultLocked = true);
              },
            ),
            const SizedBox(height: 10),
          ],
          Directionality(
            textDirection: TextDirection.ltr,
            child: TextField(
              controller: ctrl,
              keyboardType: TextInputType.number,
              maxLength: 4,
              obscureText: true,
              style: TextStyle(color: pal.text, fontSize: 18, letterSpacing: 6),
              decoration: InputDecoration(
                labelText: _savedPin.length == 4 ? 'رمز PIN جديد (4 أرقام)' : 'أدخل رمز PIN (4 أرقام)',
                counterText: '',
              ),
            ),
          ),
          const SizedBox(height: 10),
          _LuxBtn(
            label: _savedPin.length == 4 ? 'تحديث الرمز' : 'تفعيل قفل الخزنة',
            icon: Icons.shield_outlined,
            primary: _savedPin.length != 4,
            onTap: () async {
              final p = ctrl.text.trim();
              if (!RegExp(r'^\d{4}$').hasMatch(p)) {
                showNovaToast(context, 'أدخل 4 أرقام بالضبط', error: true);
                return;
              }
              final sp = await SharedPreferences.getInstance();
              await sp.setString(_kPinKey, p);
              if (mounted) {
                setState(() => _savedPin = p);
                Navigator.of(context).pop();
                showNovaToast(context, 'تم تفعيل قفل الخزنة PIN بنجاح 🔒');
              }
            },
          ),
          if (_savedPin.length == 4) ...[
            const SizedBox(height: 8),
            _LuxBtn(
              label: 'إلغاء القفل وإزالة الرمز',
              icon: Icons.lock_open_rounded,
              danger: true,
              onTap: () async {
                final sp = await SharedPreferences.getInstance();
                await sp.remove(_kPinKey);
                if (mounted) {
                  setState(() {
                    _savedPin = '';
                    _vaultLocked = false;
                  });
                  Navigator.of(context).pop();
                  showNovaToast(context, 'تم إيقاف قفل الخزنة 🔓');
                }
              },
            ),
          ],
        ],
      ),
    ));
  }

  Future<void> _openThemePicker() async {
    _hapticLight();
    _paused = true;
    _stopLive();
    await showNovaThemePicker(context);
    if (!mounted) return;
    _paused = false;
    _startLive();
  }

  void _openAlertsAndLogs() {
    _openSheet(_AlertsAndLogsSheet(alerts: List<String>.from(_alerts)));
  }

  void _switchRouter() {
    _hapticMedium();
    _stopLive();
    MikroTikClient.instance.disconnect();
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => const LoginScreen(autoConnect: false)),
    );
  }

  Widget _stagger(double start, Widget child) {
    if (!widget.enableLivePolling) return child;
    final end = (start + 0.48).clamp(0.0, 1.0);
    final anim = CurvedAnimation(parent: _introCtrl, curve: Interval(start, end, curve: Curves.easeOutCubic));
    return AnimatedBuilder(
      animation: anim,
      builder: (_, c) => Opacity(
        opacity: anim.value,
        child: Transform.translate(offset: Offset(0, (1.0 - anim.value) * 18), child: c),
      ),
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final wanLabel = _selectedIface.isNotEmpty ? _selectedIface : 'WAN';
    final healthScore = _computeHealthScore();
    final salesSub = _monthIncome > 0
        ? '${_monthIncome % 1 == 0 ? _monthIncome.toInt() : _monthIncome.toStringAsFixed(1)}\$'
        : '';

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        final now = DateTime.now();
        if (_lastBackAt == null || now.difference(_lastBackAt!).inSeconds > 2) {
          _lastBackAt = now;
          showNovaToast(context, 'اضغط رجوع مرة ثانية للخروج');
        } else {
          Navigator.of(context).maybePop();
        }
      },
      child: Scaffold(
        backgroundColor: pal.bg,
        body: Stack(
          fit: StackFit.expand,
          children: [
            NovaBackdrop(
              child: SafeArea(
                child: Column(
                  children: [
                    // ===========================================================
                    // 1. FROSTED GLASS TOP BAR (Classic Nova Header + Search + Vault)
                    // ===========================================================
                    ClipRect(
                      child: BackdropFilter(
                        filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                        child: Container(
                          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                          decoration: BoxDecoration(
                            color: pal.bg.withAlpha(0xB8),
                            border: Border(bottom: BorderSide(color: pal.g2.withAlpha(0x2E), width: 1)),
                          ),
                          child: Row(
                            children: [
                              _TopBadgeBtn(
                                icon: Icons.grid_view_rounded,
                                gold: true,
                                onTap: _loading ? null : () {
                                  _hapticLight();
                                  _refreshAll();
                                },
                              ),
                              const SizedBox(width: 9),
                              Expanded(
                                child: GestureDetector(
                                  onTap: _openQuickRouterSwitcher,
                                  child: Row(
                                    children: [
                                      Flexible(
                                        child: _NumText(
                                          _identity,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: pal.text,
                                            fontSize: 17.5,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 2),
                                      Icon(Icons.keyboard_arrow_down_rounded, color: pal.g2, size: 16),
                                    ],
                                  ),
                                ),
                              ),
                              _TopBadgeBtn(
                                icon: Icons.palette_outlined,
                                onTap: _openThemePicker,
                              ),
                              const SizedBox(width: 5),
                              _TopBadgeBtn(
                                icon: Icons.search_rounded,
                                onTap: () => _openSheet(const _GlobalSearchSheet()),
                              ),
                              const SizedBox(width: 5),
                              _TopBadgeBtn(
                                icon: _savedPin.length == 4 ? Icons.lock_rounded : Icons.lock_open_rounded,
                                onTap: _openPinSettings,
                              ),
                              const SizedBox(width: 5),
                              _TopBadgeBtn(
                                icon: Icons.notifications_none_rounded,
                                dot: _alerts.isNotEmpty,
                                onTap: _openAlertsAndLogs,
                              ),
                              const SizedBox(width: 5),
                              _TopBadgeBtn(
                                icon: Icons.logout_rounded,
                                onTap: _switchRouter,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),

                    // ===========================================================
                    // 2. CLASSIC NOVA ARRANGEMENT WITH TWO-LAYERS-DEEPER INTERACTIVITY
                    // ===========================================================
                    Expanded(
                      child: RefreshIndicator(
                        color: pal.g1,
                        backgroundColor: pal.cardTop,
                        onRefresh: _refreshAll,
                        child: SingleChildScrollView(
                          physics: const AlwaysScrollableScrollPhysics(),
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 42),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (_error.isNotEmpty) ...[
                                Container(
                                  margin: const EdgeInsets.only(bottom: 12),
                                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                                  decoration: BoxDecoration(
                                    color: pal.errBg,
                                    borderRadius: BorderRadius.circular(16),
                                  ),
                                  child: Row(
                                    children: [
                                      Icon(Icons.warning_amber_rounded, color: pal.err, size: 19),
                                      const SizedBox(width: 8),
                                      Expanded(child: Text(_error, style: TextStyle(color: pal.err, fontSize: 12.5))),
                                      TextButton(
                                        onPressed: _refreshAll,
                                        child: Text('إعادة', style: TextStyle(color: pal.g1, fontWeight: FontWeight.w700)),
                                      ),
                                    ],
                                  ),
                                ),
                              ],

                              // -------------------------------------------------
                              // A. CLASSIC 2-COLUMN BENTO GRID (height 392px)
                              // -------------------------------------------------
                              _stagger(
                                0.0,
                                SizedBox(
                                  height: 392,
                                  child: Row(
                                    crossAxisAlignment: CrossAxisAlignment.stretch,
                                    children: [
                                      // RIGHT COLUMN: CPU (12) + Uptime (6) + Model (6) + Storage (7)
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.stretch,
                                          children: [
                                            // CPU Gold Card (tap -> System Telemetry Inspector)
                                            Expanded(
                                              flex: 12,
                                              child: _TactileWrap(
                                                onTap: _openSystemInspector,
                                                child: _GlassBento(
                                                  gradient: pal.cpuGrad,
                                                  borderColor: const Color(0x66FFFFFF),
                                                  glowColor: pal.g2.withAlpha(0x4A),
                                                  child: Stack(
                                                    fit: StackFit.expand,
                                                    children: [
                                                      AnimatedBuilder(
                                                        animation: _shimmerCtrl,
                                                        builder: (_, __) {
                                                          final x = 2.4 - (_shimmerCtrl.value * 4.8);
                                                          return IgnorePointer(
                                                            child: DecoratedBox(
                                                              decoration: BoxDecoration(
                                                                gradient: LinearGradient(
                                                                  begin: Alignment(x - 0.6, -1),
                                                                  end: Alignment(x + 0.6, 1),
                                                                  colors: const [
                                                                    Color(0x00FFFFFF),
                                                                    Color(0x58FFFFFF),
                                                                    Color(0x00FFFFFF),
                                                                  ],
                                                                ),
                                                              ),
                                                            ),
                                                          );
                                                        },
                                                      ),
                                                      Positioned(
                                                        left: 0,
                                                        right: 0,
                                                        bottom: 0,
                                                        height: 46,
                                                        child: CustomPaint(
                                                          painter: _SmoothSparkPainter(_cpuSpark, pal.gDark, 10),
                                                        ),
                                                      ),
                                                      Center(
                                                        child: Padding(
                                                          padding: const EdgeInsets.symmetric(horizontal: 8),
                                                          child: Column(
                                                            mainAxisSize: MainAxisSize.min,
                                                            children: [
                                                              Text(
                                                                'المعالج',
                                                                style: TextStyle(color: pal.gDark, fontSize: 12.5, fontWeight: FontWeight.w600, height: 1.2),
                                                              ),
                                                              _NumText(
                                                                '$_cpu%',
                                                                style: TextStyle(
                                                                  color: pal.gDark,
                                                                  fontSize: 48,
                                                                  fontWeight: FontWeight.w200,
                                                                  height: 1.02,
                                                                  letterSpacing: -2,
                                                                ),
                                                              ),
                                                              const SizedBox(height: 2),
                                                              Text(
                                                                'الرام $_ramPct%',
                                                                maxLines: 1,
                                                                overflow: TextOverflow.ellipsis,
                                                                style: TextStyle(color: pal.gDark.withAlpha(0xCC), fontSize: 10.5, fontWeight: FontWeight.w700, height: 1.2),
                                                              ),
                                                            ],
                                                          ),
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                              ),
                                            ),
                                            const SizedBox(height: 10),

                                            // Uptime Royal Purple Card (tap -> System Inspector)
                                            Expanded(
                                              flex: 6,
                                              child: _TactileWrap(
                                                onTap: _openSystemInspector,
                                                child: _GlassBento(
                                                  gradient: pal.uptimeGrad,
                                                  glowColor: const Color(0x455A3AA8),
                                                  child: Padding(
                                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                                    child: Column(
                                                      mainAxisAlignment: MainAxisAlignment.center,
                                                      children: [
                                                        const Text('مدة التشغيل', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: Color(0xFFD9CCFF), fontSize: 11, fontWeight: FontWeight.w500, height: 1.2)),
                                                        const SizedBox(height: 3),
                                                        Text(
                                                          _uptime,
                                                          maxLines: 1,
                                                          overflow: TextOverflow.ellipsis,
                                                          textAlign: TextAlign.center,
                                                          style: const TextStyle(color: Colors.white, fontSize: 13.5, fontWeight: FontWeight.w600, height: 1.2),
                                                        ),
                                                      ],
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                            const SizedBox(height: 10),

                                            // Model & Version Hairline Card (tap -> Instant Saved Router Switcher!)
                                            Expanded(
                                              flex: 6,
                                              child: _HairlineCard(
                                                radius: 24,
                                                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                                                onTap: _openQuickRouterSwitcher,
                                                child: Column(
                                                  mainAxisAlignment: MainAxisAlignment.center,
                                                  crossAxisAlignment: CrossAxisAlignment.start,
                                                  children: [
                                                    _NumText(
                                                      _board,
                                                      maxLines: 1,
                                                      overflow: TextOverflow.ellipsis,
                                                      style: TextStyle(color: pal.text, fontSize: 12.5, fontWeight: FontWeight.w600, height: 1.2),
                                                    ),
                                                    const SizedBox(height: 2),
                                                    _NumText(
                                                      _version,
                                                      maxLines: 1,
                                                      overflow: TextOverflow.ellipsis,
                                                      style: TextStyle(color: pal.g2, fontSize: 11, fontWeight: FontWeight.w500, height: 1.2),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            ),
                                            const SizedBox(height: 10),

                                            // Storage Hairline Card (tap -> Black-Box Snapshots)
                                            Expanded(
                                              flex: 7,
                                              child: _HairlineCard(
                                                radius: 24,
                                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                                                onTap: () => _openSheet(const _BackupSheet()),
                                                child: Column(
                                                  mainAxisAlignment: MainAxisAlignment.center,
                                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                                  children: [
                                                    Text(
                                                      _hddTotalMb > 0 ? 'التخزين المستخدم $_hddUsedMb من $_hddTotalMb م' : 'التخزين',
                                                      maxLines: 1,
                                                      overflow: TextOverflow.ellipsis,
                                                      style: TextStyle(color: pal.muted, fontSize: 10, fontWeight: FontWeight.w500, height: 1.2),
                                                    ),
                                                    const SizedBox(height: 7),
                                                    Container(
                                                      height: 20,
                                                      decoration: BoxDecoration(
                                                        color: const Color(0x12FFFFFF),
                                                        borderRadius: BorderRadius.circular(10),
                                                      ),
                                                      clipBehavior: Clip.antiAlias,
                                                      child: Stack(
                                                        alignment: Alignment.center,
                                                        children: [
                                                          Align(
                                                            alignment: AlignmentDirectional.centerStart,
                                                            child: AnimatedFractionallySizedBox(
                                                              duration: const Duration(milliseconds: 900),
                                                              curve: Curves.easeOutCubic,
                                                              widthFactor: (_hddPct / 100.0).clamp(0.14, 1.0),
                                                              child: Container(
                                                                decoration: BoxDecoration(
                                                                  gradient: LinearGradient(colors: [pal.g3, pal.g1]),
                                                                  borderRadius: BorderRadius.all(Radius.circular(10)),
                                                                  boxShadow: [BoxShadow(color: pal.g2.withAlpha(0x88), blurRadius: 12)],
                                                                ),
                                                              ),
                                                            ),
                                                          ),
                                                          _NumText(
                                                            '$_hddPct%',
                                                            style: TextStyle(color: pal.gDark, fontSize: 10.5, fontWeight: FontWeight.w700),
                                                          ),
                                                        ],
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),

                                      const SizedBox(width: 10),

                                      // LEFT COLUMN: [Volt/Ping + Temp] (6) + Speed (12) + [WAN + SpeedTest] (6)
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.stretch,
                                          children: [
                                            Expanded(
                                              flex: 6,
                                              child: Row(
                                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                                children: [
                                                  // Emerald Volt/Ping Card (tap -> Multi-Target Latency Matrix!)
                                                  Expanded(
                                                    child: _TactileWrap(
                                                      onTap: () => _openSheet(const _PingMatrixSheet()),
                                                      child: _GlassBento(
                                                        gradient: pal.voltGrad,
                                                        glowColor: const Color(0x4517A574),
                                                        child: Column(
                                                          mainAxisAlignment: MainAxisAlignment.center,
                                                          children: [
                                                            Text(
                                                              _voltStr.isNotEmpty ? 'الفولت' : 'بنج',
                                                              maxLines: 1,
                                                              overflow: TextOverflow.ellipsis,
                                                              style: const TextStyle(color: Color(0xFFC6F5E2), fontSize: 11, fontWeight: FontWeight.w500, height: 1.2),
                                                            ),
                                                            const SizedBox(height: 2),
                                                            _NumText(
                                                              _voltStr.isNotEmpty
                                                                  ? _voltStr
                                                                  : (_hasWanPing ? (_wanLossPct == 100 ? 'فشل' : '${_wanPingMs}ms') : '—'),
                                                              maxLines: 1,
                                                              overflow: TextOverflow.ellipsis,
                                                              style: const TextStyle(color: Colors.white, fontSize: 14.5, fontWeight: FontWeight.w600, height: 1.2),
                                                            ),
                                                          ],
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                  const SizedBox(width: 10),
                                                  // Copper Temp Card (tap -> System Telemetry Inspector)
                                                  Expanded(
                                                    child: _TactileWrap(
                                                      onTap: _openSystemInspector,
                                                      child: _GlassBento(
                                                        gradient: pal.tempGrad,
                                                        glowColor: const Color(0x45D0662A),
                                                        child: Column(
                                                          mainAxisAlignment: MainAxisAlignment.center,
                                                          children: [
                                                            _NumText(
                                                              _hasTemp ? '$_tempC' : '—',
                                                              style: const TextStyle(color: Colors.white, fontSize: 28, fontWeight: FontWeight.w300, height: 1.05),
                                                            ),
                                                            const Text('مئوية', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: Color(0xFFFFE0CB), fontSize: 10, fontWeight: FontWeight.w500, height: 1.2)),
                                                          ],
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                            const SizedBox(height: 10),

                                            // Sapphire Live Speed Card (tap -> Live Dual Wave + Multi-WAN Split + Top-5 Hogs + 1-Tap Throttle!)
                                            Expanded(
                                              flex: 12,
                                              child: _TactileWrap(
                                                onTap: () => _openSheet(_TrafficAndHogsSheet(
                                                  ifaceName: wanLabel,
                                                  dlSamples: List<double>.from(_dlHistory),
                                                  ulSamples: List<double>.from(_ulHistory),
                                                  wanShares: _wanShares,
                                                  topIfaces: _topIfaces,
                                                  topHogs: _topHogs,
                                                )),
                                                child: _GlassBento(
                                                  gradient: pal.speedGrad,
                                                  glowColor: const Color(0x522A74FF),
                                                  child: Stack(
                                                    fit: StackFit.expand,
                                                    children: [
                                                      Positioned(
                                                        left: 0,
                                                        right: 0,
                                                        bottom: 0,
                                                        height: 68,
                                                        child: CustomPaint(
                                                          painter: _SmoothSparkPainter(_dlSpark, const Color(0xFFCFE0FF), 1.0),
                                                        ),
                                                      ),
                                                      Center(
                                                        child: Padding(
                                                          padding: const EdgeInsets.symmetric(horizontal: 8),
                                                          child: Column(
                                                            mainAxisSize: MainAxisSize.min,
                                                            children: [
                                                              const Text('سرعة النت', style: TextStyle(color: Color(0xFFCFE0FF), fontSize: 12, fontWeight: FontWeight.w500, height: 1.2)),
                                                              const SizedBox(height: 2),
                                                              Directionality(
                                                                textDirection: TextDirection.ltr,
                                                                child: FittedBox(
                                                                  fit: BoxFit.scaleDown,
                                                                  child: Row(
                                                                    mainAxisSize: MainAxisSize.min,
                                                                    crossAxisAlignment: CrossAxisAlignment.baseline,
                                                                    textBaseline: TextBaseline.alphabetic,
                                                                    children: [
                                                                      _NumText(
                                                                        _dlMbps.toStringAsFixed(1),
                                                                        style: const TextStyle(color: Colors.white, fontSize: 34, fontWeight: FontWeight.w200, height: 1.05),
                                                                      ),
                                                                      const SizedBox(width: 4),
                                                                      const Text('م/ثا', style: TextStyle(color: Color(0xFFCFE0FF), fontSize: 12, fontWeight: FontWeight.w500)),
                                                                    ],
                                                                  ),
                                                                ),
                                                              ),
                                                              const SizedBox(height: 4),
                                                              Directionality(
                                                                textDirection: TextDirection.ltr,
                                                                child: FittedBox(
                                                                  fit: BoxFit.scaleDown,
                                                                  child: Row(
                                                                    mainAxisSize: MainAxisSize.min,
                                                                    children: [
                                                                      Icon(Icons.arrow_upward_rounded, color: pal.g1, size: 14),
                                                                      const SizedBox(width: 3),
                                                                      _NumText(
                                                                        _ulMbps.toStringAsFixed(1),
                                                                        style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w500),
                                                                      ),
                                                                      const SizedBox(width: 3),
                                                                      const Text('م/ثا', style: TextStyle(color: Color(0xFFCFE0FF), fontSize: 11.5)),
                                                                    ],
                                                                  ),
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
                                            ),
                                            const SizedBox(height: 10),

                                            // WAN Picker (Persisted) + Real 3s Speed Test
                                            Expanded(
                                              flex: 6,
                                              child: Row(
                                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                                children: [
                                                  Expanded(
                                                    child: _HairlineCard(
                                                      radius: 24,
                                                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                                                      onTap: _openWanPicker,
                                                      child: Column(
                                                        mainAxisAlignment: MainAxisAlignment.center,
                                                        children: [
                                                          const _GoldIcon(Icons.tune_rounded, size: 22),
                                                          const SizedBox(height: 4),
                                                          _NumText(
                                                            wanLabel,
                                                            maxLines: 1,
                                                            overflow: TextOverflow.ellipsis,
                                                            style: TextStyle(color: pal.text, fontSize: 10.5, fontWeight: FontWeight.w600, height: 1.2),
                                                          ),
                                                        ],
                                                      ),
                                                    ),
                                                  ),
                                                  const SizedBox(width: 10),
                                                  Expanded(
                                                    child: _HairlineCard(
                                                      radius: 24,
                                                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                                                      onTap: () => _openSheet(_SpeedMeasureSheet(ifaceName: wanLabel)),
                                                      child: Column(
                                                        mainAxisAlignment: MainAxisAlignment.center,
                                                        children: [
                                                          _GoldIcon(Icons.speed_rounded, size: 22),
                                                          SizedBox(height: 4),
                                                          Text(
                                                            'قياس السرعة',
                                                            maxLines: 1,
                                                            overflow: TextOverflow.ellipsis,
                                                            style: TextStyle(color: pal.text, fontSize: 10, fontWeight: FontWeight.w600, height: 1.2),
                                                          ),
                                                        ],
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),

                              const SizedBox(height: 12),

                              // -------------------------------------------------
                              // B. NETWORK TIME & LIVE PULSE BAR (Silent Alert Badge if needed)
                              // -------------------------------------------------
                              _stagger(
                                0.14,
                                _HairlineCard(
                                  radius: 18,
                                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                                  onTap: _alerts.isNotEmpty ? _openAlertsAndLogs : null,
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      AnimatedBuilder(
                                        animation: _pulseCtrl,
                                        builder: (_, __) {
                                          final p = _pulseCtrl.value;
                                          final dotCol = _alerts.isNotEmpty ? pal.warn : pal.g2;
                                          return Container(
                                            width: 8,
                                            height: 8,
                                            decoration: BoxDecoration(
                                              color: dotCol,
                                              shape: BoxShape.circle,
                                              boxShadow: [
                                                BoxShadow(
                                                  color: dotCol.withAlpha(((1.0 - p) * 190).round()),
                                                  blurRadius: 2 + (p * 8),
                                                  spreadRadius: p * 4,
                                                ),
                                              ],
                                            ),
                                          );
                                        },
                                      ),
                                      const SizedBox(width: 10),
                                      Flexible(
                                        child: Text(
                                          'وقت الشبكة: $_clockDisplay',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(color: pal.muted, fontSize: 12, fontWeight: FontWeight.w500, letterSpacing: 0.4),
                                        ),
                                      ),
                                      if (_alerts.isNotEmpty) ...[
                                        const SizedBox(width: 8),
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
                                          decoration: BoxDecoration(color: pal.warnBg, borderRadius: BorderRadius.circular(99)),
                                          child: Text(
                                            '${_alerts.length} تنبيه',
                                            style: TextStyle(color: pal.warn, fontSize: 10.5, fontWeight: FontWeight.w700),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ),

                              const SizedBox(height: 28),

                              // -------------------------------------------------
                              // C. CENTERPIECE SPINNING CONIC GOLD ORB
                              //    (Subtle Live Health % + Deep 4-Table Ghost Hunter!)
                              // -------------------------------------------------
                              _stagger(
                                0.24,
                                Center(
                                  child: _TactileWrap(
                                    onTap: _runOrbScan,
                                    child: SizedBox(
                                      width: 204,
                                      height: 204,
                                      child: Stack(
                                        clipBehavior: Clip.none,
                                        alignment: Alignment.center,
                                        children: [
                                          AnimatedBuilder(
                                            animation: _orbCtrl,
                                            builder: (_, child) => Transform.rotate(
                                              angle: -_orbCtrl.value * 2 * math.pi * 0.3,
                                              child: child,
                                            ),
                                            child: CustomPaint(size: const Size(198, 198), painter: _DashedHaloPainter(pal.g2.withAlpha(0x59))),
                                          ),
                                          AnimatedBuilder(
                                            animation: _orbCtrl,
                                            builder: (_, child) => Transform.rotate(
                                              angle: _orbCtrl.value * 2 * math.pi,
                                              child: child,
                                            ),
                                            child: Container(
                                              width: 170,
                                              height: 170,
                                              decoration: BoxDecoration(
                                                shape: BoxShape.circle,
                                                gradient: SweepGradient(
                                                  colors: [pal.g3, pal.g1, pal.g0, pal.g2, pal.g3],
                                                ),
                                                boxShadow: [
                                                  BoxShadow(color: pal.g2.withAlpha(0x8C), blurRadius: 48, spreadRadius: -6),
                                                ],
                                              ),
                                            ),
                                          ),
                                          Container(
                                            width: 164,
                                            height: 164,
                                            decoration: BoxDecoration(
                                              shape: BoxShape.circle,
                                              gradient: RadialGradient(
                                                center: Alignment(0, -0.45),
                                                radius: 0.9,
                                                colors: [Color.lerp(pal.bg, pal.g3, 0.24)!, pal.bg],
                                              ),
                                            ),
                                            child: Center(
                                              child: SizedBox(
                                                width: 122,
                                                child: Column(
                                                  mainAxisSize: MainAxisSize.min,
                                                  children: [
                                                    ShaderMask(
                                                      blendMode: BlendMode.srcIn,
                                                      shaderCallback: (b) => LinearGradient(
                                                        begin: Alignment.topCenter,
                                                        end: Alignment.bottomCenter,
                                                        colors: [Colors.white, pal.g1],
                                                      ).createShader(b),
                                                      child: Text(
                                                        _scanning ? 'جارٍ الفحص…' : 'البحث عن المشاكل',
                                                        textAlign: TextAlign.center,
                                                        style: const TextStyle(color: Colors.white, fontSize: 18.5, fontWeight: FontWeight.w600, height: 1.3),
                                                      ),
                                                    ),
                                                    if (_hasLoadedOnce && !_scanning) ...[
                                                      const SizedBox(height: 5),
                                                      Container(
                                                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 2),
                                                        decoration: BoxDecoration(
                                                          color: (healthScore >= 85 ? pal.ok : (healthScore >= 65 ? pal.warn : pal.err)).withAlpha(30),
                                                          borderRadius: BorderRadius.circular(99),
                                                        ),
                                                        child: _NumText(
                                                          'صحة الشبكة $healthScore%',
                                                          style: TextStyle(
                                                            color: healthScore >= 85 ? pal.ok : (healthScore >= 65 ? pal.warn : pal.err),
                                                            fontSize: 10.5,
                                                            fontWeight: FontWeight.w700,
                                                          ),
                                                        ),
                                                      ),
                                                    ],
                                                  ],
                                                ),
                                              ),
                                            ),
                                          ),
                                          Positioned(
                                            bottom: 4,
                                            right: 4,
                                            child: Container(
                                              width: 56,
                                              height: 56,
                                              decoration: BoxDecoration(
                                                gradient: pal.gold,
                                                borderRadius: BorderRadius.circular(19),
                                                border: Border.all(color: pal.bg, width: 3),
                                                boxShadow: [
                                                  BoxShadow(color: pal.g2.withAlpha(0x99), blurRadius: 22, spreadRadius: -4, offset: const Offset(0, 8)),
                                                ],
                                              ),
                                              child: Icon(Icons.search_rounded, color: pal.gDark, size: 27),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),

                              const SizedBox(height: 32),

                              // -------------------------------------------------
                              // D. EXACT CLASSIC 2x2 SERVICES GRID
                              // -------------------------------------------------
                              _stagger(
                                0.34,
                                Column(
                                  children: [
                                    _gridPair(
                                      _ServiceCard(
                                        title: 'الأكتف',
                                        sub: '${_pppActive + _hsActive}',
                                        icon: Icons.smartphone_rounded,
                                        goldTint: true,
                                        onTap: () => _openSheet(_ActiveSessionsSheet(
                                          onOpenFullPppoe: () {
                                            Navigator.of(context).pop();
                                            _openRoute(const PppoeScreen());
                                          },
                                        )),
                                      ),
                                      _ServiceCard(
                                        title: 'البرودباند',
                                        sub: '$_pppActive من $_pppTotal',
                                        icon: Icons.router_rounded,
                                        onTap: () => _openRoute(const PppoeScreen()),
                                      ),
                                    ),
                                    const SizedBox(height: 12),
                                    _gridPair(
                                      _ServiceCard(
                                        title: 'يوزر منجر',
                                        icon: Icons.groups_rounded,
                                        onTap: () => _openSheet(const _ProfilesAndUmSheet()),
                                      ),
                                      _ServiceCard(
                                        title: 'هوتسبوت',
                                        sub: '$_hsCardsTotal',
                                        icon: Icons.confirmation_number_rounded,
                                        goldTint: true,
                                        onTap: () => _openRoute(const HotspotScreen()),
                                      ),
                                    ),
                                    const SizedBox(height: 12),
                                    _gridPair(
                                      _ServiceCard(
                                        title: 'الإضافات و CLI',
                                        icon: Icons.terminal_rounded,
                                        goldTint: true,
                                        onTap: () => _openSheet(const _ToolsCliSheet()),
                                      ),
                                      _ServiceCard(
                                        title: 'نسخة/استعادة',
                                        icon: Icons.storage_rounded,
                                        outlineBox: true,
                                        onTap: () => _openSheet(const _BackupSheet()),
                                      ),
                                    ),
                                    const SizedBox(height: 12),
                                    _gridPair(
                                      _ServiceCard(
                                        title: 'المبيعات',
                                        sub: salesSub,
                                        icon: Icons.show_chart_rounded,
                                        outlineBox: true,
                                        onTap: () => _openRoute(const BillingScreen()),
                                      ),
                                      _ServiceCard(
                                        title: 'الاشعارات',
                                        sub: _alerts.isNotEmpty ? '${_alerts.length} تنبيه' : '',
                                        icon: Icons.send_rounded,
                                        goldTint: true,
                                        onTap: _openAlertsAndLogs,
                                      ),
                                    ),
                                    const SizedBox(height: 12),
                                    _gridPair(
                                      _ServiceCard(
                                        title: 'قطع البث',
                                        sub: '$_neighborsCount',
                                        icon: Icons.sensors_rounded,
                                        goldTint: true,
                                        onTap: () => _openSheet(const _NeighborsSheet()),
                                      ),
                                      _ServiceCard(
                                        title: 'تكامل واتساب',
                                        icon: Icons.chat_bubble_outline_rounded,
                                        waStyle: true,
                                        onTap: () => _openSheet(const _WhatsAppQuickSheet()),
                                      ),
                                    ),
                                  ],
                                ),
                              ),

                              const SizedBox(height: 12),

                              // -------------------------------------------------
                              // E. FULL-WIDTH BANNERS (ShamCash, Towers, Interfaces/Multi-WAN/Failover/VPN)
                              // -------------------------------------------------
                              _stagger(
                                0.48,
                                Column(
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: [
                                    _HairlineCard(
                                      radius: 26,
                                      goldTint: true,
                                      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
                                      onTap: () => _openSheet(const _ShamCashSheet()),
                                      child: Row(
                                        children: [
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                Text('محلّل حوالات شام كاش', style: TextStyle(color: pal.text, fontSize: 15.5, fontWeight: FontWeight.w600)),
                                                SizedBox(height: 4),
                                                Text(
                                                  'الصق رسالة الحوالة ← تجديد فوري + وصل VIP كصورة PNG',
                                                  maxLines: 2,
                                                  overflow: TextOverflow.ellipsis,
                                                  style: TextStyle(color: pal.muted, fontSize: 12),
                                                ),
                                              ],
                                            ),
                                          ),
                                          const SizedBox(width: 12),
                                          const _IconPod(icon: Icons.bolt_rounded, waStyle: true, size: 58, iconSize: 28),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(height: 12),
                                    _HairlineCard(
                                      radius: 26,
                                      goldTint: true,
                                      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
                                      onTap: () => _openRoute(const TowersScreen()),
                                      child: Row(
                                        children: [
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                Text('غرفة الأبراج والقطاعات', style: TextStyle(color: pal.text, fontSize: 15.5, fontWeight: FontWeight.w600)),
                                                const SizedBox(height: 4),
                                                Text(
                                                  _towersCount > 0 ? '$_towersCount برج مسجّل • إدارة القطاعات والربط الجماعي' : 'إدارة الأبراج والربط الجماعي للمشتركين',
                                                  maxLines: 1,
                                                  overflow: TextOverflow.ellipsis,
                                                  style: TextStyle(color: pal.muted, fontSize: 12),
                                                ),
                                              ],
                                            ),
                                          ),
                                          const SizedBox(width: 12),
                                          const _IconPod(icon: Icons.cell_tower_rounded, size: 58, iconSize: 27),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(height: 12),
                                    _HairlineCard(
                                      radius: 26,
                                      goldTint: true,
                                      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 20),
                                      onTap: () => _openSheet(const _MultiWanPccSheet()),
                                      child: Column(
                                        children: [
                                          const Row(
                                            mainAxisAlignment: MainAxisAlignment.center,
                                            children: [
                                              _IconPod(icon: Icons.cable_rounded, size: 54, iconSize: 26),
                                              SizedBox(width: 12),
                                              _IconPod(icon: Icons.alt_route_rounded, size: 54, iconSize: 25),
                                            ],
                                          ),
                                          const SizedBox(height: 12),
                                          Text(
                                            'الواجهات و Multi-WAN / Failover / VPN',
                                            textAlign: TextAlign.center,
                                            style: TextStyle(color: pal.text, fontSize: 15.5, fontWeight: FontWeight.w600),
                                          ),
                                          const SizedBox(height: 4),
                                          Text(
                                            '$_etherUp من $_etherTotal منفذ يعمل${_wgPeersCount > 0 ? ' • $_wgPeersCount WireGuard' : ''}',
                                            style: TextStyle(color: pal.g2, fontSize: 14, fontWeight: FontWeight.w500),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),

                              const SizedBox(height: 30),

                              // -------------------------------------------------
                              // F. METALLIC GOLD FOOTER
                              // -------------------------------------------------
                              Column(
                                children: [
                                  ShaderMask(
                                    blendMode: BlendMode.srcIn,
                                    shaderCallback: (b) => LinearGradient(colors: [pal.g3, pal.g0, pal.g3]).createShader(b),
                                    child: const _NumText(
                                      'Nova',
                                      style: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w600, letterSpacing: 0.6),
                                    ),
                                  ),
                                  const SizedBox(height: 5),
                                  Text(
                                    'متصل مباشرة بالراوتر عبر API (${widget.routerProfile.host})',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(color: pal.muted, fontSize: 12),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),

            // Optional 4-Digit Frosted PIN Vault Overlay
            if (_vaultLocked && _savedPin.length == 4)
              _PinVaultOverlay(
                expectedPin: _savedPin,
                routerLabel: _identity,
                onUnlocked: () {
                  _hapticMedium();
                  setState(() => _vaultLocked = false);
                },
              ),
          ],
        ),
      ),
    );
  }

  Widget _gridPair(Widget right, Widget left) {
    return SizedBox(
      height: 164,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: right),
          const SizedBox(width: 12),
          Expanded(child: left),
        ],
      ),
    );
  }
}

/* ============================================================================
 * TACTILE LUXURY PRIMITIVES & SMOOTH BÉZIER PAINTERS
 * ==========================================================================*/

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
        scale: _down ? 0.962 : 1.0,
        duration: const Duration(milliseconds: 110),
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

class _GoldIcon extends StatelessWidget {
  final IconData icon;
  final double size;
  const _GoldIcon(this.icon, {this.size = 24});

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    return ShaderMask(
      blendMode: BlendMode.srcIn,
      shaderCallback: (b) => LinearGradient(
        begin: Alignment.topRight,
        end: Alignment.bottomLeft,
        colors: [pal.g1, pal.g3],
      ).createShader(b),
      child: Icon(icon, size: size, color: Colors.white),
    );
  }
}

class _HairlineCard extends StatelessWidget {
  final Widget child;
  final double radius;
  final EdgeInsetsGeometry padding;
  final bool goldTint;
  final Color? accentStripe;
  final VoidCallback? onTap;

  const _HairlineCard({
    required this.child,
    this.radius = 22,
    this.padding = const EdgeInsets.all(14),
    this.goldTint = false,
    this.accentStripe,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return NovaProCard(
      radius: radius,
      padding: padding,
      goldTint: goldTint,
      accentStripe: accentStripe,
      onTap: onTap,
      child: child,
    );
  }
}

class _GlassBento extends StatelessWidget {
  final Gradient gradient;
  final Color borderColor;
  final Color glowColor;
  final Widget child;

  const _GlassBento({
    required this.gradient,
    this.borderColor = const Color(0x22FFFFFF),
    this.glowColor = const Color(0x45000000),
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        gradient: gradient,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: borderColor, width: 1),
        boxShadow: [BoxShadow(color: glowColor, blurRadius: 24, spreadRadius: -10, offset: const Offset(0, 14))],
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          const IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topRight,
                  end: Alignment.bottomLeft,
                  colors: [Color(0x2EFFFFFF), Color(0x00FFFFFF)],
                  stops: [0.0, 0.42],
                ),
              ),
            ),
          ),
          child,
        ],
      ),
    );
  }
}

class _TopBadgeBtn extends StatelessWidget {
  final IconData icon;
  final bool gold;
  final bool dot;
  final VoidCallback? onTap;

  const _TopBadgeBtn({required this.icon, this.gold = false, this.dot = false, this.onTap});

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final Widget box = gold
        ? Container(
            width: 39,
            height: 39,
            decoration: BoxDecoration(
              gradient: pal.gold,
              borderRadius: BorderRadius.circular(13),
              boxShadow: novaDepth(pal, lift: 0.45),
            ),
            child: Icon(icon, size: 20, color: pal.gDark),
          )
        : Container(
            width: 35,
            height: 35,
            padding: const EdgeInsets.all(1),
            decoration: BoxDecoration(gradient: pal.hairline, borderRadius: BorderRadius.circular(12)),
            child: Container(
              decoration: BoxDecoration(gradient: pal.cardBg, borderRadius: BorderRadius.circular(11)),
              child: Icon(icon, size: 17.5, color: pal.g2),
            ),
          );

    return _TactileWrap(
      onTap: onTap,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          box,
          if (dot)
            Positioned(
              top: 5,
              left: 6,
              child: Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: pal.err,
                  shape: BoxShape.circle,
                  border: Border.all(color: pal.bg, width: 1.5),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _IconPod extends StatelessWidget {
  final IconData icon;
  final bool outlineBox;
  final bool waStyle;
  final double size;
  final double iconSize;

  const _IconPod({
    required this.icon,
    this.outlineBox = false,
    this.waStyle = false,
    this.size = 60,
    this.iconSize = 28,
  });

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: waStyle ? pal.waGrad : (outlineBox ? null : pal.iconBox),
        color: outlineBox ? Colors.transparent : null,
        borderRadius: BorderRadius.circular(size * 0.34),
        border: Border.all(
          color: outlineBox ? pal.g2 : (waStyle ? const Color(0x40FFFFFF) : pal.g1.withAlpha(0x4D)),
          width: outlineBox ? 2.0 : 1.0,
        ),
        boxShadow: outlineBox
            ? null
            : const [BoxShadow(color: Color(0x55D4AF6A), blurRadius: 20, spreadRadius: -10, offset: Offset(0, 10))],
      ),
      child: Center(
        child: waStyle ? Icon(icon, color: Colors.white, size: iconSize) : _GoldIcon(icon, size: iconSize),
      ),
    );
  }
}

class _ServiceCard extends StatelessWidget {
  final String title;
  final String sub;
  final IconData icon;
  final bool goldTint;
  final bool outlineBox;
  final bool waStyle;
  final VoidCallback onTap;

  const _ServiceCard({
    required this.title,
    this.sub = '',
    required this.icon,
    this.goldTint = false,
    this.outlineBox = false,
    this.waStyle = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    return _HairlineCard(
      radius: 26,
      goldTint: goldTint,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 13),
      onTap: onTap,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          _IconPod(icon: icon, outlineBox: outlineBox, waStyle: waStyle),
          const SizedBox(height: 10),
          Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: TextStyle(color: pal.text, fontSize: 15, fontWeight: FontWeight.w600, height: 1.25),
          ),
          const SizedBox(height: 3),
          SizedBox(
            height: 20,
            child: sub.isNotEmpty
                ? Text(
                    sub,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: pal.g2, fontSize: 13.5, fontWeight: FontWeight.w500, height: 1.2),
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }
}

class _SmoothSparkPainter extends CustomPainter {
  final List<double> data;
  final Color color;
  final double minMax;
  _SmoothSparkPainter(this.data, this.color, this.minMax);

  @override
  void paint(Canvas canvas, Size size) {
    if (data.length < 2) return;
    double mx = minMax;
    for (final v in data) {
      if (v > mx) mx = v;
    }
    final line = Path();
    final dx = size.width / (data.length - 1);
    for (int i = 0; i < data.length; i++) {
      final x = i * dx;
      final y = size.height - 3 - (data[i] / mx).clamp(0.0, 1.0) * (size.height - 8);
      if (i == 0) {
        line.moveTo(x, y);
      } else {
        final px = (i - 1) * dx;
        final py = size.height - 3 - (data[i - 1] / mx).clamp(0.0, 1.0) * (size.height - 8);
        final cx = (px + x) * 0.5;
        line.cubicTo(cx, py, cx, y, x, y);
      }
    }
    final fill = Path.from(line)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();

    canvas.drawPath(
      fill,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [color.withAlpha(64), color.withAlpha(0)],
        ).createShader(Rect.fromLTWH(0, 0, size.width, size.height)),
    );
    canvas.drawPath(
      line,
      Paint()
        ..color = color
        ..strokeWidth = 1.7
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant _SmoothSparkPainter oldDelegate) => true;
}

class _DashedHaloPainter extends CustomPainter {
  final Color color;
  _DashedHaloPainter(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    final r = (size.width / 2) - 1;
    final p = Paint()
      ..color = color
      ..strokeWidth = 1.1
      ..style = PaintingStyle.stroke;
    const n = 48;
    const step = (2 * math.pi) / n;
    for (int i = 0; i < n; i++) {
      canvas.drawArc(Rect.fromCircle(center: c, radius: r), i * step, step * 0.5, false, p);
    }
  }

  @override
  bool shouldRepaint(covariant _DashedHaloPainter oldDelegate) => oldDelegate.color != color;
}

/* ============================================================================
 * PIN VAULT OVERLAY
 * ==========================================================================*/

class _PinVaultOverlay extends StatefulWidget {
  final String expectedPin;
  final String routerLabel;
  final VoidCallback onUnlocked;

  const _PinVaultOverlay({
    required this.expectedPin,
    required this.routerLabel,
    required this.onUnlocked,
  });

  @override
  State<_PinVaultOverlay> createState() => _PinVaultOverlayState();
}

class _PinVaultOverlayState extends State<_PinVaultOverlay> with SingleTickerProviderStateMixin {
  String _entered = '';
  bool _wrong = false;
  late final AnimationController _shakeCtrl;

  @override
  void initState() {
    super.initState();
    _shakeCtrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 360));
  }

  @override
  void dispose() {
    _shakeCtrl.dispose();
    super.dispose();
  }

  void _press(String d) {
    if (_entered.length >= 4) return;
    _hapticLight();
    setState(() {
      _wrong = false;
      _entered += d;
    });
    if (_entered.length == 4) {
      if (_entered == widget.expectedPin) {
        widget.onUnlocked();
      } else {
        _hapticHeavy();
        setState(() => _wrong = true);
        _shakeCtrl.forward(from: 0).then((_) {
          if (mounted) {
            setState(() {
              _entered = '';
              _wrong = false;
            });
          }
        });
      }
    }
  }

  void _backspace() {
    if (_entered.isEmpty) return;
    _hapticLight();
    setState(() => _entered = _entered.substring(0, _entered.length - 1));
  }

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    return BackdropFilter(
      filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
      child: Container(
        color: pal.bg.withAlpha(0xEB),
        child: SafeArea(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 68,
                height: 68,
                decoration: BoxDecoration(
                  gradient: pal.gold,
                  borderRadius: BorderRadius.circular(22),
                  boxShadow: const [BoxShadow(color: Color(0x70D4AF6A), blurRadius: 32)],
                ),
                child: Icon(Icons.lock_rounded, color: pal.gDark, size: 32),
              ),
              const SizedBox(height: 14),
              Text('خزنة Nova', style: TextStyle(color: pal.g1, fontSize: 21, fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              _NumText(widget.routerLabel, style: TextStyle(color: pal.muted, fontSize: 13)),
              const SizedBox(height: 24),
              AnimatedBuilder(
                animation: _shakeCtrl,
                builder: (_, child) => Transform.translate(offset: Offset(math.sin(_shakeCtrl.value * math.pi * 6) * 10, 0), child: child),
                child: Directionality(
                  textDirection: TextDirection.ltr,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: List.generate(4, (i) {
                      final filled = i < _entered.length;
                      return AnimatedContainer(
                        duration: const Duration(milliseconds: 140),
                        margin: const EdgeInsets.symmetric(horizontal: 10),
                        width: filled ? 18 : 14,
                        height: filled ? 18 : 14,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: _wrong ? pal.err : (filled ? pal.g1 : Colors.transparent),
                          border: Border.all(color: _wrong ? pal.err : pal.g2, width: 1.8),
                        ),
                      );
                    }),
                  ),
                ),
              ),
              const SizedBox(height: 30),
              Directionality(
                textDirection: TextDirection.ltr,
                child: SizedBox(
                  width: 264,
                  child: Column(
                    children: [
                      _padRow(['1', '2', '3']),
                      const SizedBox(height: 12),
                      _padRow(['4', '5', '6']),
                      const SizedBox(height: 12),
                      _padRow(['7', '8', '9']),
                      const SizedBox(height: 12),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const SizedBox(width: 72, height: 64),
                          _keyBtn('0', () => _press('0')),
                          _TactileWrap(
                            onTap: _backspace,
                            child: SizedBox(width: 72, height: 64, child: Center(child: Icon(Icons.backspace_outlined, color: pal.g2, size: 24))),
                          ),
                        ],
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

  Widget _padRow(List<String> keys) => Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: keys.map((k) => _keyBtn(k, () => _press(k))).toList());

  Widget _keyBtn(String d, VoidCallback onTap) {
    final pal = NovaThemeScope.of(context);
    return _TactileWrap(
      onTap: onTap,
      child: Container(
        width: 72,
        height: 64,
        padding: const EdgeInsets.all(1),
        decoration: BoxDecoration(gradient: pal.hairline, borderRadius: BorderRadius.circular(20)),
        child: Container(
          decoration: BoxDecoration(gradient: pal.cardBg, borderRadius: BorderRadius.circular(19)),
          child: Center(child: _NumText(d, style: TextStyle(color: pal.text, fontSize: 26, fontWeight: FontWeight.w300))),
        ),
      ),
    );
  }
}

/* ============================================================================
 * DEEP OPERATIONAL SHEETS (Invisible Power Behind the Clean Classic Surface)
 * ==========================================================================*/

class _SheetShell extends StatelessWidget {
  final String title;
  final String? subtitle;
  final Widget child;
  const _SheetShell({required this.title, this.subtitle, required this.child});

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    return Container(
      constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.89),
      decoration: BoxDecoration(
        gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [pal.cardTop, pal.cardBot]),
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        border: Border(top: BorderSide(color: Color(0x4DF6E4B0), width: 1.2)),
      ),
      padding: EdgeInsets.fromLTRB(18, 12, 18, 20 + MediaQuery.of(context).viewInsets.bottom + MediaQuery.of(context).padding.bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(child: Container(width: 42, height: 4, decoration: BoxDecoration(color: const Color(0x26FFFFFF), borderRadius: BorderRadius.circular(4)))),
          const SizedBox(height: 14),
          Text(title, style: TextStyle(color: pal.g1, fontSize: 18.5, fontWeight: FontWeight.w600)),
          if (subtitle != null && subtitle!.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(subtitle!, style: TextStyle(color: pal.muted, fontSize: 12.5)),
          ],
          const SizedBox(height: 14),
          Flexible(child: SingleChildScrollView(child: child)),
        ],
      ),
    );
  }
}

class _LuxBtn extends StatelessWidget {
  final String label;
  final IconData? icon;
  final bool primary;
  final bool danger;
  final bool ltr;
  final bool loading;
  final Gradient? gradient;
  final Color? textColor;
  final VoidCallback? onTap;

  const _LuxBtn({
    required this.label,
    this.icon,
    this.primary = false,
    this.danger = false,
    this.ltr = false,
    this.loading = false,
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
      opacity: (onTap == null && !loading) ? 0.45 : 1.0,
      child: _TactileWrap(
        onTap: loading ? null : onTap,
        child: Container(
          height: 46,
          decoration: BoxDecoration(
            gradient: grad,
            color: grad == null ? pal.pill : null,
            borderRadius: BorderRadius.circular(16),
            border: grad != null ? null : Border.all(color: danger ? const Color(0x66EF6A5A) : pal.g1.withAlpha(0x33)),
          ),
          child: Center(
            child: loading
                ? SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.2, color: fg))
                : Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (icon != null) ...[Icon(icon, color: fg, size: 18), const SizedBox(width: 7)],
                        Flexible(
                          child: ltr
                              ? _NumText(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: fg, fontSize: 14, fontWeight: FontWeight.w600))
                              : Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: fg, fontSize: 14, fontWeight: FontWeight.w600)),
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

class _AlertBanner extends StatelessWidget {
  final String text;
  final bool ok;
  final Widget? trailing;
  const _AlertBanner({required this.text, required this.ok, this.trailing});

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final col = ok ? pal.ok : pal.err;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
      decoration: BoxDecoration(color: col.withAlpha(28), borderRadius: BorderRadius.circular(15)),
      child: Row(
        children: [
          Icon(ok ? Icons.check_circle_outline_rounded : Icons.warning_amber_rounded, color: col, size: 19),
          const SizedBox(width: 9),
          Expanded(child: Text(text, style: TextStyle(color: col, fontSize: 12.5, fontWeight: FontWeight.w500))),
          if (trailing != null) ...[const SizedBox(width: 8), trailing!],
        ],
      ),
    );
  }
}

/// 1. QUICK SAVED-ROUTER SWITCHER (Tap Header Name or Model Card!)
class _QuickRouterSwitcherSheet extends StatefulWidget {
  final String currentId;
  final ValueChanged<RouterProfile> onSwitched;
  final VoidCallback onAddNew;

  const _QuickRouterSwitcherSheet({
    required this.currentId,
    required this.onSwitched,
    required this.onAddNew,
  });

  @override
  State<_QuickRouterSwitcherSheet> createState() => _QuickRouterSwitcherSheetState();
}

class _QuickRouterSwitcherSheetState extends State<_QuickRouterSwitcherSheet> {
  bool _loading = true;
  bool _busy = false;
  List<RouterProfile> _routers = [];

  @override
  void initState() {
    super.initState();
    RouterStore.loadAll().then((all) {
      if (mounted) setState(() { _routers = all; _loading = false; });
    });
  }

  Future<void> _switchTo(RouterProfile r) async {
    if (_busy || r.id == widget.currentId) return;
    setState(() => _busy = true);
    final res = await MikroTikClient.instance.connect(
      host: r.host,
      port: r.port,
      username: r.username,
      password: r.password,
    );
    if (!mounted) return;
    if (!res.ok) {
      setState(() => _busy = false);
      showNovaToast(context, res.error, error: true);
      return;
    }
    await RouterStore.upsert(r, makeDefault: true);
    if (!mounted) return;
    Navigator.of(context).pop();
    widget.onSwitched(r);
  }

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    return _SheetShell(
      title: 'تبديل الراوتر الفوري',
      subtitle: 'انتقل بين راوتراتك المحفوظة بلمسة واحدة دون تسجيل خروج',
      child: _loading
          ? Padding(padding: EdgeInsets.symmetric(vertical: 26), child: Center(child: CircularProgressIndicator(color: pal.g1)))
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ..._routers.map((r) {
                  final cur = r.id == widget.currentId;
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 9),
                    child: _HairlineCard(
                      goldTint: cur,
                      accentStripe: cur ? pal.ok : null,
                      padding: const EdgeInsets.all(12),
                      onTap: _busy ? null : () => _switchTo(r),
                      child: Row(
                        children: [
                          const _IconPod(icon: Icons.router_rounded, size: 42, iconSize: 21),
                          const SizedBox(width: 11),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(r.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 14.5, fontWeight: FontWeight.w600)),
                                _NumText('${r.host}:${r.port} • ${r.username}', style: TextStyle(color: pal.muted, fontSize: 11.5)),
                              ],
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                            decoration: BoxDecoration(color: cur ? pal.okBg : pal.g1.withAlpha(0x1A), borderRadius: BorderRadius.circular(99)),
                            child: Text(cur ? 'الحالي' : 'اتصال', style: TextStyle(color: cur ? pal.ok : pal.g1, fontSize: 11.5, fontWeight: FontWeight.w600)),
                          ),
                        ],
                      ),
                    ),
                  );
                }),
                const SizedBox(height: 6),
                _LuxBtn(
                  label: 'إدارة أو إضافة راوتر جديد',
                  icon: Icons.add_rounded,
                  loading: _busy,
                  onTap: () {
                    Navigator.of(context).pop();
                    widget.onAddNew();
                  },
                ),
              ],
            ),
    );
  }
}

/// 2. MULTI-TARGET LATENCY MATRIX (Tap Emerald Volt/Ping Card!)
class _PingMatrixSheet extends StatefulWidget {
  const _PingMatrixSheet();
  @override
  State<_PingMatrixSheet> createState() => _PingMatrixSheetState();
}

class _PingMatrixSheetState extends State<_PingMatrixSheet> {
  static const _targets = [
    ('Google DNS', '8.8.8.8'),
    ('Cloudflare DNS', '1.1.1.1'),
    ('الألعاب (EU/PUBG)', '185.151.204.1'),
    ('اختبار DNS (Google)', 'google.com'),
  ];

  bool _running = true;
  final Map<String, _PingResult> _results = {};

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    setState(() {
      _running = true;
      _results.clear();
    });
    for (final t in _targets) {
      final r = await _pingHost(t.$2, count: 3, interval: '250ms');
      if (!mounted) return;
      setState(() => _results[t.$2] = r);
    }
    if (mounted) setState(() => _running = false);
  }

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    return _SheetShell(
      title: 'مصفوفة البنج والاستجابة',
      subtitle: 'فحص مباشر من راوترك إلى خوادم الإنترنت والألعاب والـ DNS',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ..._targets.map((t) {
            final res = _results[t.$2];
            final loss = res == null ? 0 : (((res.sent - res.recv) / res.sent) * 100).round().clamp(0, 100);
            final ms = res?.avgMs.round() ?? 0;
            final col = res == null
                ? pal.muted
                : (res.recv == 0 || loss >= 50)
                    ? pal.err
                    : (ms <= 55 ? pal.ok : (ms <= 105 ? pal.warn : pal.err));
            final badge = res == null
                ? 'جارٍ…'
                : (res.recv == 0 ? 'منقطع' : (ms <= 55 ? 'ممتاز' : (ms <= 105 ? 'جيد' : 'مرتفع')));
            return Padding(
              padding: const EdgeInsets.only(bottom: 9),
              child: _HairlineCard(
                accentStripe: col,
                padding: const EdgeInsets.all(12),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(t.$1, style: TextStyle(color: pal.text, fontSize: 14, fontWeight: FontWeight.w600)),
                          _NumText(
                            res == null ? t.$2 : '${t.$2} • استلم ${res.recv}/${res.sent} (فقدان $loss%)',
                            style: TextStyle(color: pal.muted, fontSize: 11.5),
                          ),
                        ],
                      ),
                    ),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        _NumText(
                          res == null ? '…' : (res.recv > 0 ? '${ms}ms' : '—'),
                          style: TextStyle(color: col, fontSize: 17, fontWeight: FontWeight.w600),
                        ),
                        Text(badge, style: TextStyle(color: col, fontSize: 10.5, fontWeight: FontWeight.w600)),
                      ],
                    ),
                  ],
                ),
              ),
            );
          }),
          const SizedBox(height: 8),
          _LuxBtn(label: 'إعادة الفحص', icon: Icons.refresh_rounded, primary: true, loading: _running, onTap: _run),
        ],
      ),
    );
  }
}

/// 3. SUPER SCANNER SHEET (Health Check + 4-Table Ghost Hunter + Auto-Fix!)
class _SuperScannerSheet extends StatefulWidget {
  const _SuperScannerSheet();
  @override
  State<_SuperScannerSheet> createState() => _SuperScannerSheetState();
}

class _ScanFinding {
  final bool ok;
  final String title;
  final String? activeId;
  final String? secretId;
  final String? arpId;
  final bool expiredOnline;
  final bool speedLeak;
  const _ScanFinding(
    this.ok,
    this.title, {
    this.activeId,
    this.secretId,
    this.arpId,
    this.expiredOnline = false,
    this.speedLeak = false,
  });
}

class _SuperScannerSheetState extends State<_SuperScannerSheet> {
  bool _running = true;
  bool _fixing = false;
  final List<_ScanFinding> _items = [];

  @override
  void initState() {
    super.initState();
    _scan();
  }

  Future<void> _scan() async {
    setState(() {
      _running = true;
      _items.clear();
    });
    final api = MikroTikClient.instance;
    try {
      final res = await api.command('/system/resource/print');
      if (res.ok && res.rows.isNotEmpty) {
        final r = res.rows.first;
        final cpu = parseIntVal(r['cpu-load']);
        final tm = math.max(1.0, parseNum(r['total-memory']));
        final mem = (((tm - parseNum(r['free-memory'])) / tm) * 100).round();
        final th = math.max(1.0, parseNum(r['total-hdd-space']));
        final dk = (((th - parseNum(r['free-hdd-space'])) / th) * 100).round();
        _items.add(_ScanFinding(cpu <= 80, cpu > 80 ? 'المعالج مرتفع $cpu%' : 'المعالج طبيعي $cpu%'));
        _items.add(_ScanFinding(mem <= 90, mem > 90 ? 'الذاكرة شبه ممتلئة $mem%' : 'الذاكرة $mem%'));
        _items.add(_ScanFinding(dk <= 90, dk > 90 ? 'التخزين ممتلئ $dk%' : 'التخزين $dk%'));
      }

      final hl = await api.command('/system/health/print');
      for (final h in hl.rows) {
        final n = (h['name'] ?? '').toLowerCase();
        final v = h['value'] ?? h['temperature'] ?? '';
        if ((n.contains('temp') || (h['temperature'] ?? '').isNotEmpty) && v.isNotEmpty) {
          final tv = parseIntVal(v);
          _items.add(_ScanFinding(tv <= 70, tv > 70 ? 'الحرارة مرتفعة $tv°' : 'الحرارة طبيعية $tv°'));
          break;
        }
      }

      final ifs = await api.command('/interface/print', {'.proplist': 'name,type,running,disabled'});
      if (ifs.ok) {
        final dn = ifs.rows
            .where((i) => i['type'] == 'ether' && !isRouterTrue(i['running']) && !isRouterTrue(i['disabled']))
            .map((i) => i['name'] ?? '')
            .where((n) => n.isNotEmpty)
            .toList();
        _items.add(_ScanFinding(dn.isEmpty, dn.isEmpty ? 'كل المنافذ المفعّلة تعمل' : 'منافذ متوقفة: ${dn.join('، ')}'));
      }

      final rt = await api.command('/ip/route/print', {'?dst-address': '0.0.0.0/0', '?active': 'true'});
      _items.add(_ScanFinding(
        rt.ok && rt.rows.isNotEmpty,
        rt.ok && rt.rows.isNotEmpty ? 'مسار الإنترنت الافتراضي نشط (${rt.rows.length})' : 'لا يوجد مسار افتراضي نشط',
      ));

      final p = await _pingHost('8.8.8.8', count: 4, interval: '250ms');
      _items.add(_ScanFinding(
        p.recv == p.sent,
        p.recv == p.sent ? 'الإنترنت سليم (${p.recv}/${p.sent} • ${p.avgMs.round()}ms)' : (p.recv > 0 ? 'فقد حزم: وصل ${p.recv} من ${p.sent}' : 'لا اتصال بالإنترنت'),
      ));

      final dnsP = await _pingHost('google.com', count: 1, interval: '250ms');
      _items.add(_ScanFinding(dnsP.recv > 0, dnsP.recv > 0 ? 'تحليل الأسماء DNS يعمل' : 'DNS لا يستجيب'));

      // 4-Table Ghost Hunter Cross-Audit
      final sec = await api.command('/ppp/secret/print', {'.proplist': '.id,name,comment'});
      final act = await api.command('/ppp/active/print', {'.proplist': '.id,name,address'});
      final qRes = await api.command('/queue/simple/print', {'.proplist': 'name,target,disabled'});
      final arp = await api.command('/ip/arp/print', {'.proplist': '.id,address,mac-address,dynamic'});
      final logRes = await api.command('/log/print', {'.proplist': 'message'});
      final meta = await NovaDb.instance.getAllMeta();

      final actMap = {for (final a in act.rows) (a['name'] ?? '').trim(): a};

      // A. Speed Leaks (Active PPPoE without Queue)
      if (act.ok && qRes.ok && qRes.rows.isNotEmpty) {
        final qTargets = <String>{};
        final qNames = <String>{};
        for (final q in qRes.rows) {
          if (isRouterTrue(q['disabled'])) continue;
          if ((q['target'] ?? '').isNotEmpty) qTargets.add(q['target']!.trim());
          if ((q['name'] ?? '').isNotEmpty) qNames.add(q['name']!.trim());
        }
        int leaks = 0;
        for (final a in act.rows) {
          final u = (a['name'] ?? '').trim();
          final ip = (a['address'] ?? '').trim();
          if (u.isEmpty || ip.isEmpty) continue;
          final hasQ = qNames.contains('<pppoe-$u>') || qTargets.any((t) => t == ip || t == '$ip/32' || t.startsWith('$ip/'));
          if (!hasQ) {
            leaks++;
            _items.add(_ScanFinding(false, 'تسريب سرعة مفتوحة (بدون Queue): $u ($ip)', activeId: a['.id'], speedLeak: true));
            if (leaks >= 6) break;
          }
        }
        if (leaks == 0) _items.add(const _ScanFinding(true, 'تحديد السرعات (Queues): لا يوجد تسريب سرعة مفتوحة'));
      }

      // B. Expired Still Online
      int expOnline = 0;
      for (final s in sec.rows) {
        final u = (s['name'] ?? '').trim();
        if (u.isEmpty || !actMap.containsKey(u)) continue;
        final info = parseRouterComment(s['comment'], storedMeta: meta[u]);
        if (computeExpiryInfo(info.expiry).kind == ExpiryKind.expired) {
          expOnline++;
          _items.add(_ScanFinding(
            false,
            'منتهي وما زال شغّالاً: $u (انتهى ${info.expiry})',
            activeId: actMap[u]?['.id'],
            secretId: s['.id'],
            expiredOnline: true,
          ));
        }
      }
      if (expOnline == 0) {
        _items.add(const _ScanFinding(true, 'لا يوجد مشتركون منتهون متصلون حالياً'));
      }

      // C. ARP Duplicate MAC
      if (arp.ok) {
        final macIps = <String, List<Map<String, String>>>{};
        for (final r in arp.rows) {
          final m = (r['mac-address'] ?? '').trim().toUpperCase();
          final ip = (r['address'] ?? '').trim();
          if (m.isNotEmpty && ip.isNotEmpty) macIps.putIfAbsent(m, () => []).add(r);
        }
        final dups = macIps.entries.where((e) => e.value.map((x) => x['address']).toSet().length >= 2).toList();
        if (dups.isEmpty) {
          _items.add(const _ScanFinding(true, 'درع الطبقة الثانية (ARP): لا توجد عناوين MAC متضاربة'));
        } else {
          for (final d in dups.take(4)) {
            final firstDyn = d.value.firstWhere((r) => isRouterTrue(r['dynamic']), orElse: () => const {});
            _items.add(_ScanFinding(
              false,
              'تضارب MAC (${d.value.length} IPs): ${d.key} • ${vendorOfMac(d.key)}',
              arpId: firstDyn['.id'],
            ));
          }
        }
      }

      // D. Worst Flapping Lines from last 200 log rows
      if (logRes.ok && logRes.rows.isNotEmpty) {
        final flaps = <String, int>{};
        final re = RegExp(r'<pppoe-([^>]+)>', caseSensitive: false);
        final start = math.max(0, logRes.rows.length - 200);
        for (int i = start; i < logRes.rows.length; i++) {
          final msg = logRes.rows[i]['message'] ?? '';
          final low = msg.toLowerCase();
          if (low.contains('disconnected') || low.contains('terminating')) {
            final m = re.firstMatch(msg);
            if (m != null) {
              final u = m.group(1)!.trim();
              flaps[u] = (flaps[u] ?? 0) + 1;
            }
          }
        }
        final worst = flaps.entries.where((e) => e.value >= 4).toList()..sort((a, b) => b.value.compareTo(a.value));
        for (final w in worst.take(3)) {
          _items.add(_ScanFinding(false, 'تقطّع متكرر: ${w.key} (فصل ${w.value} مرات مؤخراً)', activeId: actMap[w.key]?['.id']));
        }
      }
    } catch (e) {
      _items.add(_ScanFinding(false, 'تعذر إكمال الفحص: $e'));
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  Future<void> _purgeExpiredOnline() async {
    final targets = _items.where((x) => x.expiredOnline && x.secretId != null).toList();
    if (targets.isEmpty || _fixing) return;
    setState(() => _fixing = true);
    final api = MikroTikClient.instance;
    int done = 0;
    try {
      for (final t in targets) {
        final r = await api.command('/ppp/secret/set', {'.id': t.secretId!, 'disabled': 'yes'});
        if (t.activeId != null && t.activeId!.isNotEmpty) {
          await api.command('/ppp/active/remove', {'.id': t.activeId!});
        }
        if (r.ok) done++;
      }
    } finally {
      if (mounted) {
        setState(() => _fixing = false);
        showNovaToast(context, 'تم تعطيل وفصل $done حساب منتهٍ ✓');
        _scan();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final bad = _items.where((e) => !e.ok).length;
    final expCnt = _items.where((e) => e.expiredOnline).length;
    return _SheetShell(
      title: _running ? 'جارٍ الفحص الشامل…' : (bad > 0 ? '$bad مشكلة تحتاج انتباهك' : 'الشبكة سليمة 100% ✓'),
      subtitle: 'تشخيص النظام + DNS + تسريب السرعات + المنتهين + تضارب ARP + التقطّع',
      child: _running
          ? Padding(padding: EdgeInsets.symmetric(vertical: 28), child: Center(child: CircularProgressIndicator(color: pal.g1)))
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (expCnt > 0) ...[
                  _LuxBtn(
                    label: 'فصل وتعطيل المنتهين المتصلين ($expCnt)',
                    icon: Icons.block_rounded,
                    danger: true,
                    loading: _fixing,
                    onTap: _purgeExpiredOnline,
                  ),
                  const SizedBox(height: 10),
                ],
                ..._items.map((e) => _AlertBanner(
                      text: e.title,
                      ok: e.ok,
                      trailing: (!e.ok && e.activeId != null && e.activeId!.isNotEmpty)
                          ? InkWell(
                              onTap: () async {
                                final r = await MikroTikClient.instance.command('/ppp/active/remove', {'.id': e.activeId!});
                                if (mounted) {
                                  showNovaToast(context, r.ok ? 'تم فصل الجلسة ✓' : r.error, error: !r.ok);
                                  if (r.ok) _scan();
                                }
                              },
                              borderRadius: BorderRadius.circular(99),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                                decoration: BoxDecoration(color: const Color(0x28FFFFFF), borderRadius: BorderRadius.circular(99)),
                                child: const Text('فصل', style: TextStyle(color: Colors.white, fontSize: 10.5, fontWeight: FontWeight.w700)),
                              ),
                            )
                          : (!e.ok && e.arpId != null && e.arpId!.isNotEmpty)
                              ? InkWell(
                                  onTap: () async {
                                    final r = await MikroTikClient.instance.command('/ip/arp/make-static', {'.id': e.arpId!});
                                    if (mounted) {
                                      showNovaToast(context, r.ok ? 'تم تثبيت ARP Static ✓' : r.error, error: !r.ok);
                                      if (r.ok) _scan();
                                    }
                                  },
                                  borderRadius: BorderRadius.circular(99),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                                    decoration: BoxDecoration(color: const Color(0x28FFFFFF), borderRadius: BorderRadius.circular(99)),
                                    child: const Text('تثبيت', style: TextStyle(color: Colors.white, fontSize: 10.5, fontWeight: FontWeight.w700)),
                                  ),
                                )
                              : null,
                    )),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(child: _LuxBtn(label: 'إعادة الفحص', icon: Icons.refresh_rounded, primary: true, onTap: _scan)),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _LuxBtn(
                        label: 'نسخ التقرير',
                        icon: Icons.copy_rounded,
                        onTap: () async {
                          final txt = '🛡 تقرير فحص الشبكة:\n${_items.map((x) => '${x.ok ? '✅' : '⚠️'} ${x.title}').join('\n')}';
                          await copyToClipboard(txt);
                          if (context.mounted) showNovaToast(context, 'تم نسخ تقرير التشخيص ✓');
                        },
                      ),
                    ),
                  ],
                ),
              ],
            ),
    );
  }
}

/// 4. LIVE TRAFFIC + MULTI-WAN SPLIT + TOP-5 HOGS + 1-TAP THROTTLE/KICK
class _TrafficAndHogsSheet extends StatefulWidget {
  final String ifaceName;
  final List<double> dlSamples;
  final List<double> ulSamples;
  final List<_WanShare> wanShares;
  final List<(String, double)> topIfaces;
  final List<_LiveHog> topHogs;

  const _TrafficAndHogsSheet({
    required this.ifaceName,
    required this.dlSamples,
    required this.ulSamples,
    required this.wanShares,
    required this.topIfaces,
    required this.topHogs,
  });

  @override
  State<_TrafficAndHogsSheet> createState() => _TrafficAndHogsSheetState();
}

class _TrafficAndHogsSheetState extends State<_TrafficAndHogsSheet> {
  bool _busy = false;

  Future<void> _capOrKick(_LiveHog h, {String? limit, bool kick = false}) async {
    if (_busy) return;
    setState(() => _busy = true);
    final api = MikroTikClient.instance;
    try {
      final act = await api.command('/ppp/active/print', {'?name': h.username, '.proplist': '.id,address'});
      final actId = act.ok && act.rows.isNotEmpty ? (act.rows.first['.id'] ?? '') : '';
      final ip = act.ok && act.rows.isNotEmpty ? (act.rows.first['address'] ?? '') : '';

      if (kick) {
        if (actId.isEmpty) throw Exception('الجلسة غير متصلة');
        final r = await api.command('/ppp/active/remove', {'.id': actId});
        if (!r.ok) throw Exception(r.error);
        if (mounted) showNovaToast(context, 'تم فصل جلسة ${h.username} ✓');
        return;
      }

      if (ip.isEmpty) throw Exception('تعذر تحديد IP المشترك');
      final qs = await api.command('/queue/simple/print', {'.proplist': '.id,comment,dynamic'});
      String firstStatic = '';
      if (qs.ok) {
        for (final r in qs.rows) {
          if ((r['comment'] ?? '').trim() == '$_kCapTag${h.username}') {
            await api.command('/queue/simple/remove', {'.id': r['.id'] ?? ''});
          }
          if (firstStatic.isEmpty && !isRouterTrue(r['dynamic']) && (r['.id'] ?? '').isNotEmpty) {
            firstStatic = r['.id']!;
          }
        }
      }
      if (limit != null && limit.isNotEmpty) {
        final params = <String, String>{
          'name': 'NOVA_CAP_${h.username}',
          'target': '$ip/32',
          'max-limit': limit,
          'comment': '$_kCapTag${h.username}',
          if (firstStatic.isNotEmpty) 'place-before': firstStatic,
        };
        var r = await api.command('/queue/simple/add', params);
        if (!r.ok && params.containsKey('place-before')) {
          params.remove('place-before');
          r = await api.command('/queue/simple/add', params);
        }
        if (!r.ok) throw Exception(r.error);
        if (mounted) {
          _hapticHeavy();
          showNovaToast(context, 'تم تقييد ${h.username} مؤقتاً على $limit ✓');
        }
      }
    } catch (e) {
      if (mounted) showNovaToast(context, e.toString().replaceFirst('Exception: ', ''), error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final curDl = widget.dlSamples.isNotEmpty ? widget.dlSamples.last : 0.0;
    final curUl = widget.ulSamples.isNotEmpty ? widget.ulSamples.last : 0.0;
    final peak = widget.dlSamples.isEmpty ? 0.0 : widget.dlSamples.reduce(math.max);
    final avg = widget.dlSamples.isEmpty ? 0.0 : widget.dlSamples.reduce((a, b) => a + b) / widget.dlSamples.length;
    final wanSum = widget.wanShares.fold<double>(0, (s, w) => s + w.dlMbps);
    final palette = [pal.g1, pal.sky, pal.ok, pal.violet];

    return _SheetShell(
      title: 'حركة الإنترنت وأعلى الساحبين',
      subtitle: '${widget.ifaceName} — القراءات الحية المباشرة',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 138,
            child: CustomPaint(painter: _DualWavePainter(widget.dlSamples, widget.ulSamples, pal), size: const Size(double.infinity, 138)),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: _HairlineCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('تنزيل الآن', style: TextStyle(color: pal.g2, fontSize: 12.5, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 4),
                      _NumText('${curDl.toStringAsFixed(1)} Mbps', style: TextStyle(color: pal.g1, fontSize: 22, fontWeight: FontWeight.w300)),
                      const SizedBox(height: 3),
                      Text('الذروة ${peak.toStringAsFixed(1)} • المتوسط ${avg.toStringAsFixed(1)}', style: TextStyle(color: pal.muted, fontSize: 11), maxLines: 1, overflow: TextOverflow.ellipsis),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _HairlineCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('رفع الآن', style: TextStyle(color: pal.g2, fontSize: 12.5, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 4),
                      _NumText('${curUl.toStringAsFixed(1)} Mbps', style: TextStyle(color: pal.sky, fontSize: 22, fontWeight: FontWeight.w300)),
                      const SizedBox(height: 3),
                      Text('مباشر من الراوتر', style: TextStyle(color: pal.muted, fontSize: 11)),
                    ],
                  ),
                ),
              ),
            ],
          ),

          // Multi-WAN Live Load-Split Bar inside the Traffic Sheet!
          if (widget.wanShares.length >= 2 && wanSum > 0.2) ...[
            const SizedBox(height: 14),
            Text('توزيع الحمل الحي بين خطوط الـ WAN', style: TextStyle(color: pal.g2, fontSize: 13.5, fontWeight: FontWeight.w600)),
            const SizedBox(height: 7),
            ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: SizedBox(
                height: 8,
                child: Row(
                  children: List.generate(widget.wanShares.length, (i) {
                    final f = math.max(1, ((widget.wanShares[i].dlMbps / wanSum) * 100).round());
                    return Expanded(
                      flex: f,
                      child: Container(
                        margin: EdgeInsets.only(left: i == widget.wanShares.length - 1 ? 0 : 2),
                        color: palette[i % palette.length],
                      ),
                    );
                  }),
                ),
              ),
            ),
            const SizedBox(height: 7),
            Wrap(
              spacing: 10,
              runSpacing: 4,
              children: List.generate(widget.wanShares.length, (i) {
                final w = widget.wanShares[i];
                final pct = ((w.dlMbps / wanSum) * 100).round();
                return Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(width: 7, height: 7, decoration: BoxDecoration(color: palette[i % palette.length], shape: BoxShape.circle)),
                    const SizedBox(width: 4),
                    _NumText('${w.name} ${w.dlMbps.toStringAsFixed(1)}M ($pct%)', style: TextStyle(color: pal.sub, fontSize: 11.5)),
                  ],
                );
              }),
            ),
          ],

          if (widget.topHogs.isNotEmpty) ...[
            const SizedBox(height: 16),
            Text('أعلى المشتركين سحباً الآن (تحكّم فوري)', style: TextStyle(color: pal.g2, fontSize: 14, fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            ...widget.topHogs.map((h) => Padding(
                  padding: const EdgeInsets.only(bottom: 7),
                  child: _HairlineCard(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _NumText(h.username, style: TextStyle(color: pal.text, fontSize: 13.5, fontWeight: FontWeight.w600)),
                              _NumText('↓ ${h.dlMbps.toStringAsFixed(1)}M  •  ↑ ${h.ulMbps.toStringAsFixed(1)}M', style: TextStyle(color: pal.g1, fontSize: 11.5)),
                            ],
                          ),
                        ),
                        InkWell(
                          onTap: _busy ? null : () => _capOrKick(h, limit: '2M/2M'),
                          borderRadius: BorderRadius.circular(99),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                            decoration: BoxDecoration(color: pal.warnBg, borderRadius: BorderRadius.circular(99)),
                            child: Text('فرملة 2M', style: TextStyle(color: pal.warn, fontSize: 11, fontWeight: FontWeight.w700)),
                          ),
                        ),
                        const SizedBox(width: 6),
                        InkWell(
                          onTap: _busy ? null : () => _capOrKick(h, kick: true),
                          borderRadius: BorderRadius.circular(99),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                            decoration: BoxDecoration(color: pal.errBg, borderRadius: BorderRadius.circular(99)),
                            child: Text('فصل', style: TextStyle(color: pal.err, fontSize: 11, fontWeight: FontWeight.w700)),
                          ),
                        ),
                      ],
                    ),
                  ),
                )),
          ],
          if (widget.topIfaces.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text('أنشط الواجهات', style: TextStyle(color: pal.g2, fontSize: 14, fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            ...widget.topIfaces.map((it) => Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      Expanded(child: _NumText(it.$1, style: TextStyle(color: pal.text, fontSize: 13))),
                      _NumText(fmtMbps(it.$2), style: TextStyle(color: pal.muted, fontSize: 12.5)),
                    ],
                  ),
                )),
          ],
        ],
      ),
    );
  }
}

class _DualWavePainter extends CustomPainter {
  final List<double> dl;
  final List<double> ul;
  final NovaPalette pal;
  _DualWavePainter(this.dl, this.ul, this.pal);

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
    mx *= 1.15;

    Path build(List<double> pts) {
      final p = Path();
      final dx = size.width / (pts.length - 1);
      for (int i = 0; i < pts.length; i++) {
        final x = i * dx;
        final y = size.height - 6 - (pts[i] / mx).clamp(0.0, 1.0) * (size.height - 14);
        if (i == 0) {
          p.moveTo(x, y);
        } else {
          final px = (i - 1) * dx;
          final py = size.height - 6 - (pts[i - 1] / mx).clamp(0.0, 1.0) * (size.height - 14);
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
          colors: [pal.g1.withAlpha(0x59), pal.g1.withAlpha(0)],
        ).createShader(Rect.fromLTWH(0, 0, size.width, size.height)),
    );
    canvas.drawPath(dlP, Paint()..color = pal.g1..strokeWidth = 2.1..style = PaintingStyle.stroke..strokeCap = StrokeCap.round);
    if (ul.length >= 2) {
      canvas.drawPath(build(ul), Paint()..color = pal.blue..strokeWidth = 1.8..style = PaintingStyle.stroke..strokeCap = StrokeCap.round);
    }
  }

  @override
  bool shouldRepaint(covariant _DualWavePainter oldDelegate) => true;
}

/// 5. INSTANT ACTIVE SESSIONS SHEET (PPPoE + Hotspot tabs, Search, Kick, Open Router)
class _ActiveSessionsSheet extends StatefulWidget {
  final VoidCallback onOpenFullPppoe;
  const _ActiveSessionsSheet({required this.onOpenFullPppoe});

  @override
  State<_ActiveSessionsSheet> createState() => _ActiveSessionsSheetState();
}

class _ActiveSessionsSheetState extends State<_ActiveSessionsSheet> {
  final _qCtrl = TextEditingController();
  int _tab = 0; // 0: PPPoE, 1: Hotspot
  bool _loading = true;
  List<Map<String, String>> _ppp = [];
  List<Map<String, String>> _hs = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _qCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final api = MikroTikClient.instance;
    final p = await api.command('/ppp/active/print', {'.proplist': '.id,name,address,caller-id,uptime'});
    final h = await api.command('/ip/hotspot/active/print', {'.proplist': '.id,user,address,mac-address,uptime,bytes-out'});
    if (!mounted) return;
    setState(() {
      _ppp = p.ok ? p.rows : [];
      _hs = h.ok ? h.rows : [];
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final q = _qCtrl.text.trim().toLowerCase();
    final list = (_tab == 0 ? _ppp : _hs).where((row) {
      if (q.isEmpty) return true;
      return row.values.join(' ').toLowerCase().contains(q);
    }).toList();

    return _SheetShell(
      title: 'الأكتف (${_ppp.length + _hs.length} جلسة نشطة)',
      subtitle: 'إدارة الجلسات الحية الآن — فصل أو فتح راوتر المشترك بلمسة',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(color: pal.input, borderRadius: BorderRadius.circular(14), border: Border.all(color: pal.g1.withAlpha(0x28))),
            child: Row(
              children: [
                _seg(0, 'PPPoE (${_ppp.length})'),
                _seg(1, 'هوتسبوت (${_hs.length})'),
              ],
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _qCtrl,
            onChanged: (_) => setState(() {}),
            style: TextStyle(color: pal.text, fontSize: 14),
            decoration: InputDecoration(hintText: 'بحث بالاسم أو IP أو MAC…', prefixIcon: Icon(Icons.search_rounded, color: pal.g2)),
          ),
          const SizedBox(height: 10),
          if (_loading)
            Padding(padding: EdgeInsets.symmetric(vertical: 26), child: Center(child: CircularProgressIndicator(color: pal.g1)))
          else if (list.isEmpty)
            Padding(padding: EdgeInsets.symmetric(vertical: 22), child: Center(child: Text('لا جلسات مطابقة حالياً', style: TextStyle(color: pal.muted))))
          else
            ...list.take(60).map((row) {
              final name = (_tab == 0 ? row['name'] : row['user']) ?? '—';
              final ip = (row['address'] ?? '').trim();
              final mac = (_tab == 0 ? row['caller-id'] : row['mac-address']) ?? '';
              final up = _fmtUptimeAr(row['uptime']);
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: _HairlineCard(
                  accentStripe: pal.ok,
                  padding: const EdgeInsets.all(11),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _NumText(name, style: TextStyle(color: pal.text, fontSize: 14, fontWeight: FontWeight.w600)),
                            const SizedBox(height: 2),
                            _NumText('${ip.isNotEmpty ? ip : '—'}${mac.isNotEmpty ? ' • $mac' : ''}', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.muted, fontSize: 11)),
                            const SizedBox(height: 3),
                            Text('متصل منذ $up', style: TextStyle(color: pal.ok, fontSize: 11)),
                          ],
                        ),
                      ),
                      if (ip.isNotEmpty)
                        IconButton(
                          icon: Icon(Icons.open_in_browser_rounded, color: pal.g2, size: 20),
                          onPressed: () => openExternalUrl('http://$ip'),
                        ),
                      InkWell(
                        onTap: () async {
                          final path = _tab == 0 ? '/ppp/active/remove' : '/ip/hotspot/active/remove';
                          final r = await MikroTikClient.instance.command(path, {'.id': row['.id'] ?? ''});
                          if (mounted) {
                            showNovaToast(context, r.ok ? 'تم فصل $name ✓' : r.error, error: !r.ok);
                            if (r.ok) _load();
                          }
                        },
                        borderRadius: BorderRadius.circular(99),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(color: pal.errBg, borderRadius: BorderRadius.circular(99)),
                          child: Text('فصل', style: TextStyle(color: pal.err, fontSize: 11.5, fontWeight: FontWeight.w700)),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }),
          const SizedBox(height: 8),
          _LuxBtn(label: 'فتح إدارة البرودباند الكاملة', icon: Icons.router_rounded, primary: true, onTap: widget.onOpenFullPppoe),
        ],
      ),
    );
  }

  Widget _seg(int i, String lbl) {
    final pal = NovaThemeScope.of(context);
    final on = _tab == i;
    return Expanded(
      child: InkWell(
        onTap: () => setState(() => _tab = i),
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(gradient: on ? pal.gold : null, borderRadius: BorderRadius.circular(10)),
          child: Center(child: Text(lbl, style: TextStyle(color: on ? pal.gDark : pal.muted, fontSize: 12, fontWeight: FontWeight.w700))),
        ),
      ),
    );
  }
}

/// 6. PROFILES & USER MANAGER SHEET
class _ProfilesAndUmSheet extends StatefulWidget {
  const _ProfilesAndUmSheet();
  @override
  State<_ProfilesAndUmSheet> createState() => _ProfilesAndUmSheetState();
}

class _ProfilesAndUmSheetState extends State<_ProfilesAndUmSheet> {
  int _tab = 0;
  bool _loading = true;
  List<Map<String, String>> _profiles = [];
  List<Map<String, String>> _umUsers = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final api = MikroTikClient.instance;
    final p = await api.command('/ppp/profile/print', {'.proplist': 'name,rate-limit,local-address,remote-address'});
    final u = await api.command('/user-manager/user/print');
    if (!mounted) return;
    setState(() {
      _profiles = p.ok ? p.rows : [];
      _umUsers = u.ok ? u.rows : [];
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    return _SheetShell(
      title: 'الباقات ويوزر منجر',
      subtitle: 'باقات البرودباند وسرعاتها + مستخدمو User Manager',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(color: pal.input, borderRadius: BorderRadius.circular(14), border: Border.all(color: pal.g1.withAlpha(0x28))),
            child: Row(
              children: [
                _seg(0, 'الباقات (${_profiles.length})'),
                _seg(1, 'User Manager (${_umUsers.length})'),
              ],
            ),
          ),
          const SizedBox(height: 12),
          if (_loading)
            Padding(padding: EdgeInsets.symmetric(vertical: 26), child: Center(child: CircularProgressIndicator(color: pal.g1)))
          else if (_tab == 0)
            ..._profiles.map((p) => Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _HairlineCard(
                    padding: const EdgeInsets.all(11),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _NumText(p['name'] ?? '—', style: TextStyle(color: pal.text, fontSize: 14, fontWeight: FontWeight.w600)),
                              if ((p['remote-address'] ?? '').isNotEmpty)
                                _NumText('Pool: ${p['remote-address']}', style: TextStyle(color: pal.muted, fontSize: 11)),
                            ],
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(color: pal.g1.withAlpha(0x1A), borderRadius: BorderRadius.circular(99)),
                          child: _NumText(
                            (p['rate-limit'] ?? '').isNotEmpty ? p['rate-limit']! : 'مفتوح',
                            style: TextStyle(color: pal.g1, fontSize: 11.5, fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ),
                  ),
                ))
          else if (_umUsers.isEmpty)
            Center(child: Padding(padding: EdgeInsets.all(20), child: Text('User Manager غير مثبّت أو لا يوجد مستخدمون', style: TextStyle(color: pal.muted))))
          else
            ..._umUsers.take(60).map((u) => Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _HairlineCard(
                    accentStripe: isRouterTrue(u['disabled']) ? pal.warn : pal.ok,
                    padding: const EdgeInsets.all(11),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _NumText(u['name'] ?? '—', style: TextStyle(color: pal.text, fontSize: 14, fontWeight: FontWeight.w600)),
                        if ((u['group'] ?? u['comment'] ?? '').isNotEmpty)
                          _NumText('${u['group'] ?? ''} ${u['comment'] ?? ''}'.trim(), style: TextStyle(color: pal.muted, fontSize: 11.5)),
                      ],
                    ),
                  ),
                )),
        ],
      ),
    );
  }

  Widget _seg(int i, String lbl) {
    final pal = NovaThemeScope.of(context);
    final on = _tab == i;
    return Expanded(
      child: InkWell(
        onTap: () => setState(() => _tab = i),
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(gradient: on ? pal.gold : null, borderRadius: BorderRadius.circular(10)),
          child: Center(child: Text(lbl, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: on ? pal.gDark : pal.muted, fontSize: 12, fontWeight: FontWeight.w700))),
        ),
      ),
    );
  }
}

/// 7. ALERTS & FILTERABLE LIVE ROUTER LOGS SHEET
class _AlertsAndLogsSheet extends StatefulWidget {
  final List<String> alerts;
  const _AlertsAndLogsSheet({required this.alerts});

  @override
  State<_AlertsAndLogsSheet> createState() => _AlertsAndLogsSheetState();
}

class _AlertsAndLogsSheetState extends State<_AlertsAndLogsSheet> {
  final _qCtrl = TextEditingController();
  bool _loading = true;
  String _topic = 'all'; // all | error | ppp | system
  List<Map<String, String>> _logs = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _qCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final r = await MikroTikClient.instance.command('/log/print', {'.proplist': 'time,topics,message'});
    if (!mounted) return;
    setState(() {
      _logs = r.ok ? r.rows.reversed.take(120).toList() : [];
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final q = _qCtrl.text.trim().toLowerCase();
    final visible = _logs.where((l) {
      final top = (l['topics'] ?? '').toLowerCase();
      final msg = (l['message'] ?? '').toLowerCase();
      if (_topic == 'error' && !(top.contains('error') || top.contains('critical') || top.contains('warning') || msg.contains('down') || msg.contains('failed'))) return false;
      if (_topic == 'ppp' && !(top.contains('ppp') || msg.contains('pppoe'))) return false;
      if (_topic == 'system' && !top.contains('system')) return false;
      if (q.isNotEmpty && !'$top $msg ${l['time']}'.contains(q)) return false;
      return true;
    }).toList();

    return _SheetShell(
      title: 'الاشعارات وسجل الراوتر الحي',
      subtitle: 'تنبيهات الشبكة الفورية مع فلترة وبحث داخل سجلات RouterOS',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.alerts.isEmpty)
            const _AlertBanner(text: 'كل شيء سليم — لا تنبيهات حالية', ok: true)
          else
            ...widget.alerts.map((a) => _AlertBanner(text: a, ok: false)),
          const SizedBox(height: 10),
          SizedBox(
            height: 32,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                _pill('الكل', 'all'),
                _pill('أخطاء وتحذيرات', 'error'),
                _pill('PPPoE', 'ppp'),
                _pill('النظام', 'system'),
              ],
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _qCtrl,
            onChanged: (_) => setState(() {}),
            style: TextStyle(color: pal.text, fontSize: 13.5),
            decoration: InputDecoration(hintText: 'ابحث في السجلات…', prefixIcon: Icon(Icons.search_rounded, color: pal.g2)),
          ),
          const SizedBox(height: 10),
          if (_loading)
            Padding(padding: EdgeInsets.symmetric(vertical: 24), child: Center(child: CircularProgressIndicator(color: pal.g1)))
          else if (visible.isEmpty)
            Padding(padding: EdgeInsets.all(18), child: Center(child: Text('لا توجد سجلات مطابقة', style: TextStyle(color: pal.muted))))
          else
            ...visible.take(55).map((l) {
              final top = (l['topics'] ?? '').toLowerCase();
              final isErr = top.contains('error') || top.contains('critical') || top.contains('warning');
              return Padding(
                padding: const EdgeInsets.only(bottom: 7),
                child: _HairlineCard(
                  accentStripe: isErr ? pal.err : pal.g2,
                  padding: const EdgeInsets.all(10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _NumText('${l['time'] ?? ''} • ${l['topics'] ?? ''}', style: TextStyle(color: isErr ? pal.err : pal.g2, fontSize: 10.5, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 3),
                      _NumText(l['message'] ?? '', style: TextStyle(color: pal.text, fontSize: 12)),
                    ],
                  ),
                ),
              );
            }),
        ],
      ),
    );
  }

  Widget _pill(String label, String key) {
    final pal = NovaThemeScope.of(context);
    final on = _topic == key;
    return Padding(
      padding: const EdgeInsets.only(left: 7),
      child: InkWell(
        onTap: () => setState(() => _topic = key),
        borderRadius: BorderRadius.circular(99),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            gradient: on ? pal.gold : null,
            color: on ? null : pal.pill,
            borderRadius: BorderRadius.circular(99),
            border: on ? null : Border.all(color: pal.g1.withAlpha(0x28)),
          ),
          child: Center(child: Text(label, style: TextStyle(color: on ? pal.gDark : pal.muted, fontSize: 11.5, fontWeight: FontWeight.w600))),
        ),
      ),
    );
  }
}

/// 8. GLOBAL COMMAND SEARCH (PPPoE + Hotspot + CPEs)
class _GlobalSearchSheet extends StatefulWidget {
  const _GlobalSearchSheet();
  @override
  State<_GlobalSearchSheet> createState() => _GlobalSearchSheetState();
}

class _SearchHit {
  final String kind;
  final String title;
  final String subtitle;
  final String copyVal;
  final String? openUrl;
  final Color color;
  const _SearchHit(this.kind, this.title, this.subtitle, this.copyVal, this.color, {this.openUrl});
}

class _GlobalSearchSheetState extends State<_GlobalSearchSheet> {
  final _qCtrl = TextEditingController();
  bool _loading = true;
  final List<_SearchHit> _all = [];

  @override
  void initState() {
    super.initState();
    _loadIndex();
  }

  @override
  void dispose() {
    _qCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadIndex() async {
    final pal = NovaThemeController.instance.palette;
    final api = MikroTikClient.instance;
    final meta = await NovaDb.instance.getAllMeta();
    final secRes = await api.command('/ppp/secret/print', {'.proplist': 'name,profile,disabled,comment'});
    final actRes = await api.command('/ppp/active/print', {'.proplist': 'name,address'});
    final hsRes = await api.command('/ip/hotspot/user/print', {'.proplist': 'name,password,profile,dynamic'});
    final nbrRes = await api.command('/ip/neighbor/print', {'.proplist': 'identity,address,board,interface'});

    final actMap = {for (final a in actRes.rows) (a['name'] ?? '').trim(): a['address'] ?? ''};
    final hits = <_SearchHit>[];

    if (secRes.ok) {
      for (final s in secRes.rows) {
        final u = (s['name'] ?? '').trim();
        if (u.isEmpty) continue;
        final info = parseRouterComment(s['comment'], storedMeta: meta[u]);
        final ip = actMap[u] ?? '';
        hits.add(_SearchHit(
          'PPPoE',
          info.fullName.isNotEmpty ? '$u • ${info.fullName}' : u,
          '${s['profile'] ?? ''}${ip.isNotEmpty ? ' • $ip' : ''}${info.tower.isNotEmpty ? ' • ${info.tower}' : ''}',
          ip.isNotEmpty ? ip : u,
          isRouterTrue(s['disabled']) ? pal.muted : (ip.isNotEmpty ? pal.ok : pal.err),
          openUrl: ip.isNotEmpty ? 'http://$ip' : null,
        ));
      }
    }
    if (hsRes.ok) {
      for (final h in hsRes.rows.take(150)) {
        if (isRouterTrue(h['dynamic'])) continue;
        final n = (h['name'] ?? '').trim();
        if (n.isEmpty) continue;
        hits.add(_SearchHit('Hotspot', n, 'باقة ${h['profile'] ?? ''}', n, pal.g1));
      }
    }
    if (nbrRes.ok) {
      for (final nb in nbrRes.rows) {
        final ip = (nb['address'] ?? '').split(',').first.trim();
        final id = (nb['identity'] ?? ip).trim();
        if (id.isEmpty) continue;
        hits.add(_SearchHit(
          'CPE',
          id,
          '${ip.isNotEmpty ? '$ip • ' : ''}${nb['board'] ?? ''} (${nb['interface'] ?? ''})',
          ip.isNotEmpty ? ip : id,
          pal.sky,
          openUrl: ip.isNotEmpty ? 'http://$ip' : null,
        ));
      }
    }

    if (!mounted) return;
    setState(() {
      _all
        ..clear()
        ..addAll(hits);
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final q = _qCtrl.text.trim().toLowerCase();
    final filtered = q.isEmpty
        ? _all.take(16).toList()
        : _all.where((e) => '${e.title} ${e.subtitle} ${e.kind}'.toLowerCase().contains(q)).take(40).toList();

    return _SheetShell(
      title: 'البحث الشامل الفوري',
      subtitle: 'ابحث في المشتركين، كروت الهوتسبوت، وقطع البث معاً',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _qCtrl,
            autofocus: true,
            onChanged: (_) => setState(() {}),
            style: TextStyle(color: pal.text, fontSize: 14.5),
            decoration: InputDecoration(
              hintText: 'اكتب اسماً، يوزر، كود، IP، أو قطعة بث…',
              prefixIcon: Icon(Icons.search_rounded, color: pal.g2),
            ),
          ),
          const SizedBox(height: 12),
          if (_loading)
            Padding(padding: EdgeInsets.symmetric(vertical: 26), child: Center(child: CircularProgressIndicator(color: pal.g1)))
          else if (filtered.isEmpty)
            Padding(padding: EdgeInsets.symmetric(vertical: 24), child: Center(child: Text('لا نتائج مطابقة', style: TextStyle(color: pal.muted))))
          else
            ...filtered.map((h) => Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _HairlineCard(
                    accentStripe: h.color,
                    padding: const EdgeInsets.all(11),
                    onTap: () async {
                      await copyToClipboard(h.copyVal);
                      if (context.mounted) showNovaToast(context, 'تم نسخ ${h.copyVal} ✓');
                    },
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(h.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 14, fontWeight: FontWeight.w600)),
                              const SizedBox(height: 2),
                              Text(h.subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.muted, fontSize: 11.5)),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(color: h.color.withAlpha(32), borderRadius: BorderRadius.circular(99)),
                          child: _NumText(h.kind, style: TextStyle(color: h.color, fontSize: 10.5, fontWeight: FontWeight.w700)),
                        ),
                        if (h.openUrl != null) ...[
                          const SizedBox(width: 6),
                          IconButton(
                            icon: Icon(Icons.open_in_browser_rounded, color: pal.g2, size: 19),
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                            onPressed: () => openExternalUrl(h.openUrl!),
                          ),
                        ],
                      ],
                    ),
                  ),
                )),
        ],
      ),
    );
  }
}

/// 9. SHAMCASH TRANSFER PARSER -> AUTO RENEW + VIP PNG RECEIPT
class _ShamCashSheet extends StatefulWidget {
  const _ShamCashSheet();
  @override
  State<_ShamCashSheet> createState() => _ShamCashSheetState();
}

class _ShamCashSheetState extends State<_ShamCashSheet> {
  final _smsCtrl = TextEditingController();
  final _amtCtrl = TextEditingController();
  final _daysCtrl = TextEditingController(text: '30');
  final _searchCtrl = TextEditingController();

  List<Map<String, String>> _secrets = [];
  Map<String, Map<String, dynamic>> _meta = {};
  Map<String, String>? _selectedSecret;
  bool _loading = true;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _smsCtrl.dispose();
    _amtCtrl.dispose();
    _daysCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final res = await MikroTikClient.instance.command('/ppp/secret/print', {'.proplist': '.id,name,profile,disabled,comment'});
    final meta = await NovaDb.instance.getAllMeta();
    if (!mounted) return;
    setState(() {
      _secrets = res.ok ? res.rows : [];
      _meta = meta;
      _loading = false;
    });
  }

  void _parseSms(String txt) {
    final usdM = RegExp(r'(\d+(?:\.\d+)?)\s*(?:\$|USD|دولار)', caseSensitive: false).firstMatch(txt);
    final amtM = usdM ?? RegExp(r'(?:مبلغ|قيمة|حوالة|استلام)\D{0,10}(\d+(?:[.,]\d+)?)').firstMatch(txt);
    if (amtM != null) _amtCtrl.text = (amtM.group(1) ?? '').replaceAll(',', '.');

    final low = txt.toLowerCase();
    for (final s in _secrets) {
      final u = (s['name'] ?? '').trim();
      final info = parseRouterComment(s['comment'], storedMeta: _meta[u]);
      if (u.length >= 3 && low.contains(u.toLowerCase())) {
        _selectedSecret = s;
        _searchCtrl.text = u;
        break;
      }
      if (info.fullName.length >= 4 && low.contains(info.fullName.toLowerCase())) {
        _selectedSecret = s;
        _searchCtrl.text = info.fullName;
        break;
      }
    }
    setState(() {});
  }

  Future<void> _apply() async {
    final sec = _selectedSecret;
    final amt = double.tryParse(_amtCtrl.text.trim().replaceAll(',', '.')) ?? 0;
    final days = int.tryParse(_daysCtrl.text.trim()) ?? 0;
    if (sec == null || amt <= 0) {
      showNovaToast(context, 'اختر المشترك وتأكد من المبلغ أولاً', error: true);
      return;
    }

    setState(() => _saving = true);
    final uname = sec['name'] ?? '';
    final id = sec['.id'] ?? '';
    final info = parseRouterComment(sec['comment'], storedMeta: _meta[uname]);
    final newExp = days > 0 ? addDaysIso(info.expiry, days) : info.expiry;

    try {
      if (days > 0 && id.isNotEmpty) {
        final cmt = composeRouterComment(
          fullName: info.fullName,
          price: amt % 1 == 0 ? amt.toInt().toString() : amt.toString(),
          tower: info.tower,
          expiry: newExp,
          scriptTail: info.scriptTail,
          gps: info.gps,
        );
        final r = await MikroTikClient.instance.command('/ppp/secret/set', {'.id': id, 'disabled': 'no', 'comment': cmt});
        if (!r.ok) throw Exception(r.error);
        await NovaDb.instance.upsertMeta(uname, {'expiry': newExp});
      }
      final now = DateTime.now();
      final stamp = '${fmtDateIso(now)} ${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
      await NovaDb.instance.addPayment(PaymentRecord(
        username: uname,
        fullName: info.fullName.isNotEmpty ? info.fullName : uname,
        amount: amt,
        days: days,
        newExpiry: newExp,
        kind: days > 0 ? 'renew' : 'pay_only',
        createdAt: stamp,
      ));

      if (!mounted) return;
      _hapticHeavy();
      Navigator.of(context).pop();
      showNovaToast(context, 'تم تسجيل حوالة شام كاش لـ $uname ✓');
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (_) => VipReceiptSheet(
          username: uname,
          fullName: info.fullName,
          profile: sec['profile'] ?? '',
          amount: amt,
          days: days,
          newExpiry: newExp,
        ),
      );
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        showNovaToast(context, e.toString().replaceFirst('Exception: ', ''), error: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final q = _searchCtrl.text.trim().toLowerCase();
    final matches = q.isEmpty
        ? _secrets.take(6).toList()
        : _secrets.where((s) {
            final u = (s['name'] ?? '').trim();
            final info = parseRouterComment(s['comment'], storedMeta: _meta[u]);
            return '$u ${info.fullName}'.toLowerCase().contains(q);
          }).take(8).toList();

    return _SheetShell(
      title: 'محلّل حوالات شام كاش',
      subtitle: 'الصق رسالة الحوالة لاستخراج المبلغ وتجديد الاشتراك + وصل VIP فوراً',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _smsCtrl,
            maxLines: 3,
            onChanged: _parseSms,
            style: TextStyle(color: pal.text, fontSize: 13.5),
            decoration: const InputDecoration(
              labelText: 'رسالة حوالة شام كاش',
              hintText: 'مثال: تم استلام حوالة بمبلغ 10\$ من أحمد محمد…',
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _amtCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  style: TextStyle(color: pal.text),
                  decoration: const InputDecoration(labelText: 'المبلغ (\$)'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: _daysCtrl,
                  keyboardType: TextInputType.number,
                  style: TextStyle(color: pal.text),
                  decoration: const InputDecoration(labelText: 'أيام التمديد (0=دفع)'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _searchCtrl,
            onChanged: (_) => setState(() {}),
            style: TextStyle(color: pal.text),
            decoration: InputDecoration(
              labelText: 'المشترك المطابق',
              prefixIcon: Icon(Icons.search_rounded, color: pal.g2),
            ),
          ),
          const SizedBox(height: 8),
          if (_loading)
            Center(child: Padding(padding: EdgeInsets.all(14), child: CircularProgressIndicator(color: pal.g1)))
          else
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: matches.map((s) {
                final u = s['name'] ?? '';
                final info = parseRouterComment(s['comment'], storedMeta: _meta[u]);
                final sel = _selectedSecret?['name'] == u;
                return InkWell(
                  onTap: () {
                    _hapticLight();
                    setState(() => _selectedSecret = s);
                  },
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                    decoration: BoxDecoration(
                      gradient: sel ? pal.gold : null,
                      color: sel ? null : pal.pill,
                      borderRadius: BorderRadius.circular(12),
                      border: sel ? null : Border.all(color: pal.g1.withAlpha(0x28)),
                    ),
                    child: Text(
                      info.fullName.isNotEmpty ? '$u • ${info.fullName}' : u,
                      style: TextStyle(color: sel ? pal.gDark : pal.text, fontSize: 12, fontWeight: FontWeight.w600),
                    ),
                  ),
                );
              }).toList(),
            ),
          const SizedBox(height: 14),
          _LuxBtn(
            label: 'تجديد فوري + إصدار وصل VIP كصورة PNG',
            icon: Icons.verified_outlined,
            gradient: pal.okGrad,
            textColor: Colors.white,
            loading: _saving,
            onTap: _apply,
          ),
        ],
      ),
    );
  }
}

/// 10. INTERFACES + MULTI-WAN FAILOVER + PCC MANGLE + WIREGUARD VPN
class _MultiWanPccSheet extends StatefulWidget {
  const _MultiWanPccSheet();
  @override
  State<_MultiWanPccSheet> createState() => _MultiWanPccSheetState();
}

class _MultiWanPccSheetState extends State<_MultiWanPccSheet> {
  int _tab = 0; // 0: Interfaces, 1: Failover Routes, 2: PCC/Mangle, 3: WireGuard
  bool _loading = true;
  List<Map<String, String>> _ifaces = [];
  List<Map<String, String>> _routes = [];
  List<Map<String, String>> _mangles = [];
  List<Map<String, String>> _wgPeers = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final api = MikroTikClient.instance;
    final ifRes = await api.command('/interface/print', {'.proplist': '.id,name,type,running,disabled,rx-byte,tx-byte'});
    final rtRes = await api.command('/ip/route/print', {'?dst-address': '0.0.0.0/0'});
    final mRes = await api.command('/ip/firewall/mangle/print', {'.proplist': '.id,chain,action,new-routing-mark,new-connection-mark,bytes,disabled,comment'});
    final wgRes = await api.command('/interface/wireguard/peers/print', {'.proplist': '.id,name,allowed-address,last-handshake,rx,tx,disabled,comment'});
    if (!mounted) return;
    setState(() {
      _ifaces = ifRes.ok ? ifRes.rows.where((x) => !(x['name'] ?? '').startsWith('<pppoe-')).toList() : [];
      _routes = rtRes.ok ? rtRes.rows : [];
      _mangles = mRes.ok ? mRes.rows : [];
      _wgPeers = wgRes.ok ? wgRes.rows : [];
      _loading = false;
    });
  }

  Future<void> _toggleItem(String setPath, Map<String, String> row) async {
    final id = row['.id'] ?? '';
    if (id.isEmpty) return;
    final dis = isRouterTrue(row['disabled']);
    final r = await MikroTikClient.instance.command(setPath, {'.id': id, 'disabled': dis ? 'no' : 'yes'});
    if (mounted) {
      _hapticMedium();
      showNovaToast(context, r.ok ? (dis ? 'تم التفعيل ✓' : 'تم التعطيل ✓') : r.error, error: !r.ok);
      if (r.ok) _load();
    }
  }

  Future<void> _setDistance(Map<String, String> rt, int dist) async {
    final id = rt['.id'] ?? '';
    if (id.isEmpty) return;
    final r = await MikroTikClient.instance.command('/ip/route/set', {'.id': id, 'distance': '$dist'});
    if (mounted) {
      _hapticHeavy();
      showNovaToast(context, r.ok ? 'تم تعديل المسار إلى Distance=$dist ✓' : r.error, error: !r.ok);
      if (r.ok) _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    return _SheetShell(
      title: 'الواجهات و Multi-WAN / Failover',
      subtitle: 'المنافذ الفيزيائية، طوارئ المسارات، قواعد PCC Mangle، و WireGuard',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: pal.input,
              borderRadius: BorderRadius.circular(15),
              border: Border.all(color: pal.g1.withAlpha(0x28)),
            ),
            child: Row(
              children: [
                _seg(0, 'المنافذ'),
                _seg(1, 'المسارات'),
                _seg(2, 'PCC'),
                _seg(3, 'VPN'),
              ],
            ),
          ),
          const SizedBox(height: 12),
          if (_loading)
            Padding(padding: EdgeInsets.symmetric(vertical: 28), child: Center(child: CircularProgressIndicator(color: pal.g1)))
          else if (_tab == 0)
            _buildIfaces()
          else if (_tab == 1)
            _buildRoutes()
          else if (_tab == 2)
            _buildMangles()
          else
            _buildWg(),
        ],
      ),
    );
  }

  Widget _seg(int i, String lbl) {
    final pal = NovaThemeScope.of(context);
    final on = _tab == i;
    return Expanded(
      child: InkWell(
        onTap: () {
          _hapticLight();
          setState(() => _tab = i);
        },
        borderRadius: BorderRadius.circular(11),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(gradient: on ? pal.gold : null, borderRadius: BorderRadius.circular(11)),
          child: Center(
            child: Text(lbl, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: on ? pal.gDark : pal.muted, fontSize: 11.5, fontWeight: FontWeight.w700)),
          ),
        ),
      ),
    );
  }

  Widget _buildIfaces() {
    final pal = NovaThemeScope.of(context);
    double maxB = 1;
    for (final r in _ifaces) {
      final sum = parseNum(r['rx-byte']) + parseNum(r['tx-byte']);
      if (sum > maxB) maxB = sum;
    }
    return Column(
      children: _ifaces.map((r) {
        final run = isRouterTrue(r['running']);
        final dis = isRouterTrue(r['disabled']);
        final col = dis ? pal.warn : (run ? pal.ok : pal.err);
        final rx = parseNum(r['rx-byte']);
        final tx = parseNum(r['tx-byte']);
        final pct = ((rx + tx) / maxB).clamp(0.04, 1.0);
        return Padding(
          padding: const EdgeInsets.only(bottom: 9),
          child: _HairlineCard(
            accentStripe: col,
            padding: const EdgeInsets.all(11),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _NumText(r['name'] ?? '—', style: TextStyle(color: pal.text, fontSize: 14, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 2),
                      _NumText('${r['type'] ?? ''} • ↓ ${fmtBytes(rx)}  ↑ ${fmtBytes(tx)}', style: TextStyle(color: pal.muted, fontSize: 11)),
                      const SizedBox(height: 6),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: Container(
                          height: 5,
                          color: const Color(0x14FFFFFF),
                          alignment: AlignmentDirectional.centerStart,
                          child: FractionallySizedBox(
                            widthFactor: pct,
                            child: Container(decoration: BoxDecoration(gradient: LinearGradient(colors: [pal.g3, pal.g1]))),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                InkWell(
                  onTap: () => _toggleItem('/interface/set', r),
                  borderRadius: BorderRadius.circular(99),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                    decoration: BoxDecoration(color: dis ? pal.okBg : pal.g1.withAlpha(0x1A), borderRadius: BorderRadius.circular(99)),
                    child: Text(dis ? 'تفعيل' : 'تعطيل', style: TextStyle(color: dis ? pal.ok : pal.g1, fontSize: 11.5, fontWeight: FontWeight.w600)),
                  ),
                ),
              ],
            ),
          ),
        );
      }).toList(),
    );
  }

  Widget _buildRoutes() {
    final pal = NovaThemeScope.of(context);
    if (_routes.isEmpty) {
      return Center(child: Padding(padding: EdgeInsets.all(20), child: Text('لا توجد مسارات 0.0.0.0/0 حالياً', style: TextStyle(color: pal.muted))));
    }
    return Column(
      children: _routes.map((rt) {
        final active = isRouterTrue(rt['active']);
        final dis = isRouterTrue(rt['disabled']);
        final dist = parseIntVal(rt['distance']);
        final gw = (rt['gateway'] ?? '—').trim();
        final table = (rt['routing-table'] ?? 'main').trim();
        final cmt = (rt['comment'] ?? '').trim();
        return Padding(
          padding: const EdgeInsets.only(bottom: 9),
          child: _HairlineCard(
            accentStripe: dis ? pal.muted : (active ? pal.ok : pal.warn),
            padding: const EdgeInsets.all(11),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: _NumText(cmt.isNotEmpty ? '$cmt ($gw)' : gw, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 13.5, fontWeight: FontWeight.w600)),
                    ),
                    const SizedBox(width: 6),
                    _NumText('D:$dist • $table', style: TextStyle(color: pal.g1, fontSize: 11, fontWeight: FontWeight.w700)),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        onTap: () => _setDistance(rt, dist <= 1 ? 20 : 1),
                        borderRadius: BorderRadius.circular(10),
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 7),
                          decoration: BoxDecoration(color: pal.g1.withAlpha(0x1A), borderRadius: BorderRadius.circular(10)),
                          child: Center(
                            child: Text(dist <= 1 ? 'احتياط (D:20)' : 'رئيسي (D:1)', style: TextStyle(color: pal.g1, fontSize: 11.5, fontWeight: FontWeight.w600)),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: InkWell(
                        onTap: () => _toggleItem('/ip/route/set', rt),
                        borderRadius: BorderRadius.circular(10),
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 7),
                          decoration: BoxDecoration(color: dis ? pal.okBg : pal.errBg, borderRadius: BorderRadius.circular(10)),
                          child: Center(
                            child: Text(dis ? 'تفعيل' : 'تعطيل مؤقت', style: TextStyle(color: dis ? pal.ok : pal.err, fontSize: 11.5, fontWeight: FontWeight.w600)),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      }).toList(),
    );
  }

  Widget _buildMangles() {
    final pal = NovaThemeScope.of(context);
    if (_mangles.isEmpty) {
      return Center(child: Padding(padding: EdgeInsets.all(20), child: Text('لا توجد قواعد Mangle حالياً', style: TextStyle(color: pal.muted))));
    }
    return Column(
      children: _mangles.take(50).map((m) {
        final dis = isRouterTrue(m['disabled']);
        final mark = (m['new-routing-mark'] ?? m['new-connection-mark'] ?? m['action'] ?? '').trim();
        final cmt = (m['comment'] ?? '').trim();
        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: _HairlineCard(
            accentStripe: dis ? pal.muted : pal.g2,
            padding: const EdgeInsets.all(11),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _NumText(cmt.isNotEmpty ? cmt : mark, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 13.5, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 2),
                      _NumText('${m['chain'] ?? ''} • $mark • ${fmtBytes(parseNum(m['bytes']))}', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.muted, fontSize: 11)),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                InkWell(
                  onTap: () => _toggleItem('/ip/firewall/mangle/set', m),
                  borderRadius: BorderRadius.circular(99),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(color: dis ? pal.okBg : pal.warnBg, borderRadius: BorderRadius.circular(99)),
                    child: Text(dis ? 'تشغيل' : 'إيقاف', style: TextStyle(color: dis ? pal.ok : pal.warn, fontSize: 11, fontWeight: FontWeight.w600)),
                  ),
                ),
              ],
            ),
          ),
        );
      }).toList(),
    );
  }

  Widget _buildWg() {
    final pal = NovaThemeScope.of(context);
    if (_wgPeers.isEmpty) {
      return Center(child: Padding(padding: EdgeInsets.all(20), child: Text('لا توجد أقران WireGuard مسجّلة على الراوتر', style: TextStyle(color: pal.muted))));
    }
    return Column(
      children: _wgPeers.map((p) {
        final dis = isRouterTrue(p['disabled']);
        final hs = (p['last-handshake'] ?? '').trim();
        final label = (p['name'] ?? p['comment'] ?? p['allowed-address'] ?? 'Peer').trim();
        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: _HairlineCard(
            accentStripe: dis ? pal.muted : (hs.isNotEmpty ? pal.ok : pal.warn),
            padding: const EdgeInsets.all(11),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _NumText(label, style: TextStyle(color: pal.text, fontSize: 14, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 2),
                      _NumText('${p['allowed-address'] ?? ''} • ↓ ${fmtBytes(parseNum(p['rx']))}  ↑ ${fmtBytes(parseNum(p['tx']))}', style: TextStyle(color: pal.muted, fontSize: 11)),
                      if (hs.isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Text('آخر مصافحة: ${_fmtUptimeAr(hs)}', style: TextStyle(color: pal.ok, fontSize: 11)),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                InkWell(
                  onTap: () => _toggleItem('/interface/wireguard/peers/set', p),
                  borderRadius: BorderRadius.circular(99),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(color: dis ? pal.okBg : pal.g1.withAlpha(0x1A), borderRadius: BorderRadius.circular(99)),
                    child: Text(dis ? 'تفعيل' : 'تعطيل', style: TextStyle(color: dis ? pal.ok : pal.g1, fontSize: 11, fontWeight: FontWeight.w600)),
                  ),
                ),
              ],
            ),
          ),
        );
      }).toList(),
    );
  }
}

/// 11. SPEED TEST, BROADCAST CPEs (with Interface Filter Pills), CLI + CAP CLEANER, BACKUP, WHATSAPP (with Template)
class _SpeedMeasureSheet extends StatefulWidget {
  final String ifaceName;
  const _SpeedMeasureSheet({required this.ifaceName});

  @override
  State<_SpeedMeasureSheet> createState() => _SpeedMeasureSheetState();
}

class _SpeedMeasureSheetState extends State<_SpeedMeasureSheet> {
  bool _running = true;
  double _dl = 0;
  double _ul = 0;
  String _ping = '—';
  String _err = '';

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    setState(() {
      _running = true;
      _err = '';
    });
    final api = MikroTikClient.instance;
    try {
      Future<(double, double, DateTime)> snap() async {
        final r = await api.command('/interface/print', {'.proplist': 'name,rx-byte,tx-byte'});
        if (!r.ok) throw Exception(r.error);
        final row = r.rows.firstWhere((e) => e['name'] == widget.ifaceName, orElse: () => const {});
        return (parseNum(row['rx-byte']), parseNum(row['tx-byte']), DateTime.now());
      }

      final a = await snap();
      await Future<void>.delayed(const Duration(seconds: 3));
      final b = await snap();
      final dt = (b.$3.difference(a.$3).inMilliseconds / 1000.0).clamp(0.5, 10.0);
      final dl = ((b.$1 - a.$1).clamp(0.0, double.infinity) * 8.0) / dt / 1e6;
      final ul = ((b.$2 - a.$2).clamp(0.0, double.infinity) * 8.0) / dt / 1e6;
      final p = await _pingHost('8.8.8.8', count: 3, interval: '300ms');

      if (!mounted) return;
      setState(() {
        _dl = dl;
        _ul = ul;
        _ping = p.recv > 0 ? '${p.avgMs.round()} ms' : 'فشل';
        _running = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _err = e.toString().replaceFirst('Exception: ', '');
          _running = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    return _SheetShell(
      title: 'نتيجة القياس',
      subtitle: '${widget.ifaceName} — متوسط 3 ثوانٍ للحمل الفعلي الجاري على الخط',
      child: _running
          ? Padding(
              padding: EdgeInsets.symmetric(vertical: 28),
              child: Column(
                children: [
                  CircularProgressIndicator(color: pal.g1),
                  SizedBox(height: 12),
                  Text('جارٍ القياس…', style: TextStyle(color: pal.g1, fontWeight: FontWeight.w600)),
                ],
              ),
            )
          : _err.isNotEmpty
              ? _AlertBanner(text: _err, ok: false)
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: _HairlineCard(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('تنزيل', style: TextStyle(color: pal.g2, fontSize: 13, fontWeight: FontWeight.w600)),
                                const SizedBox(height: 6),
                                _NumText('${_dl.toStringAsFixed(1)} Mbps', style: TextStyle(color: pal.g1, fontSize: 22, fontWeight: FontWeight.w300)),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: _HairlineCard(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('رفع', style: TextStyle(color: pal.g2, fontSize: 13, fontWeight: FontWeight.w600)),
                                const SizedBox(height: 6),
                                _NumText('${_ul.toStringAsFixed(1)} Mbps', style: TextStyle(color: pal.sky, fontSize: 22, fontWeight: FontWeight.w300)),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    _HairlineCard(
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text('زمن الاستجابة 8.8.8.8', style: TextStyle(color: pal.g2, fontSize: 13.5, fontWeight: FontWeight.w600)),
                          _NumText(_ping, style: TextStyle(color: pal.g1, fontSize: 22, fontWeight: FontWeight.w300)),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    _LuxBtn(label: 'إعادة القياس', icon: Icons.refresh_rounded, primary: true, onTap: _run),
                  ],
                ),
    );
  }
}

class _NeighborsSheet extends StatefulWidget {
  const _NeighborsSheet();
  @override
  State<_NeighborsSheet> createState() => _NeighborsSheetState();
}

class _NeighborsSheetState extends State<_NeighborsSheet> {
  final _qCtrl = TextEditingController();
  bool _loading = true;
  String _ifFilter = 'all';
  List<Map<String, String>> _rows = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _qCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final r = await MikroTikClient.instance.command('/ip/neighbor/print');
    if (!mounted) return;
    setState(() {
      _rows = r.ok ? r.rows : [];
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final counts = <String, int>{};
    for (final x in _rows) {
      final iface = (x['interface'] ?? '').trim();
      if (iface.isNotEmpty) counts[iface] = (counts[iface] ?? 0) + 1;
    }
    final q = _qCtrl.text.trim().toLowerCase();
    final filtered = _rows.where((x) {
      if (_ifFilter != 'all' && (x['interface'] ?? '').trim() != _ifFilter) return false;
      if (q.isNotEmpty && !'${x['identity']} ${x['address']} ${x['mac-address']} ${x['board']} ${x['interface']}'.toLowerCase().contains(q)) {
        return false;
      }
      return true;
    }).toList();

    return _SheetShell(
      title: 'قطع البث (${_rows.length})',
      subtitle: 'فلترة حسب المنفذ — اضغط على أي قطعة لفتحها بالمتصفح',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (counts.isNotEmpty) ...[
            SizedBox(
              height: 32,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  _ifPill('الكل (${_rows.length})', 'all'),
                  ...counts.entries.map((e) => _ifPill('${e.key} (${e.value})', e.key)),
                ],
              ),
            ),
            const SizedBox(height: 8),
          ],
          TextField(
            controller: _qCtrl,
            onChanged: (_) => setState(() {}),
            style: TextStyle(color: pal.text, fontSize: 13.5),
            decoration: InputDecoration(hintText: 'بحث بالاسم أو IP أو MAC…', prefixIcon: Icon(Icons.search_rounded, color: pal.g2)),
          ),
          const SizedBox(height: 10),
          if (_loading)
            Padding(padding: EdgeInsets.symmetric(vertical: 28), child: Center(child: CircularProgressIndicator(color: pal.g1)))
          else if (filtered.isEmpty)
            Center(child: Padding(padding: EdgeInsets.all(20), child: Text('لا توجد أجهزة مطابقة', style: TextStyle(color: pal.muted))))
          else
            ...filtered.take(80).map((x) {
              final ip = (x['address'] ?? '').split(',').first.trim();
              final mac = (x['mac-address'] ?? '').trim();
              return Padding(
                padding: const EdgeInsets.only(bottom: 9),
                child: _HairlineCard(
                  padding: const EdgeInsets.all(12),
                  onTap: ip.isEmpty ? null : () => openExternalUrl('http://$ip'),
                  child: Row(
                    children: [
                      const _IconPod(icon: Icons.sensors_rounded, size: 44, iconSize: 22),
                      const SizedBox(width: 11),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _NumText(x['identity'] ?? mac, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 14, fontWeight: FontWeight.w600)),
                            const SizedBox(height: 2),
                            _NumText('${ip.isEmpty ? '—' : ip} • ${x['board'] ?? vendorOfMac(mac)}', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.muted, fontSize: 11.5)),
                          ],
                        ),
                      ),
                      if ((x['interface'] ?? '').isNotEmpty)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                          decoration: BoxDecoration(color: pal.warnBg, borderRadius: BorderRadius.circular(99)),
                          child: _NumText(x['interface']!, style: TextStyle(color: pal.warn, fontSize: 11, fontWeight: FontWeight.w600)),
                        ),
                    ],
                  ),
                ),
              );
            }),
        ],
      ),
    );
  }

  Widget _ifPill(String label, String key) {
    final pal = NovaThemeScope.of(context);
    final on = _ifFilter == key;
    return Padding(
      padding: const EdgeInsets.only(left: 7),
      child: InkWell(
        onTap: () => setState(() => _ifFilter = key),
        borderRadius: BorderRadius.circular(99),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            gradient: on ? pal.gold : null,
            color: on ? null : pal.pill,
            borderRadius: BorderRadius.circular(99),
            border: on ? null : Border.all(color: pal.g1.withAlpha(0x28)),
          ),
          child: Center(child: Text(label, style: TextStyle(color: on ? pal.gDark : pal.muted, fontSize: 11.5, fontWeight: FontWeight.w600))),
        ),
      ),
    );
  }
}

class _ToolsCliSheet extends StatefulWidget {
  const _ToolsCliSheet();
  @override
  State<_ToolsCliSheet> createState() => _ToolsCliSheetState();
}

class _ToolsCliSheetState extends State<_ToolsCliSheet> {
  final _pingCtrl = TextEditingController(text: '8.8.8.8');
  final _cmdCtrl = TextEditingController(text: '/ip/route/print');
  bool _busy = false;
  String _out = '';

  static const _presets = [
    '/ip/route/print',
    '/system/health/print',
    '/ip/firewall/mangle/print',
    '/interface/wireguard/peers/print',
    '/system/scheduler/print',
  ];

  @override
  void dispose() {
    _pingCtrl.dispose();
    _cmdCtrl.dispose();
    super.dispose();
  }

  Future<void> _doPing() async {
    setState(() {
      _busy = true;
      _out = 'جارٍ فحص Ping…';
    });
    final p = await _pingHost(_pingCtrl.text.trim().isEmpty ? '8.8.8.8' : _pingCtrl.text.trim(), count: 4, interval: '300ms');
    if (!mounted) return;
    setState(() {
      _busy = false;
      _out = p.recv > 0 ? 'Ping OK: ${p.recv}/${p.sent} • avg ${p.avgMs.toStringAsFixed(1)} ms' : 'Timeout — لا يوجد رد';
    });
  }

  Future<void> _doCmd([String? preset]) async {
    final raw = (preset ?? _cmdCtrl.text).trim();
    if (raw.isEmpty) return;
    if (preset != null) _cmdCtrl.text = preset;
    setState(() {
      _busy = true;
      _out = 'جارٍ التنفيذ…';
    });
    final parts = raw.split(RegExp(r'\s+')).where((e) => e.isNotEmpty).toList();
    final params = <String, String>{};
    for (int i = 1; i < parts.length; i++) {
      final eq = parts[i].indexOf('=');
      if (eq > 0) params[parts[i].substring(0, eq)] = parts[i].substring(eq + 1);
    }
    final r = await MikroTikClient.instance.command(parts.first, params.isEmpty ? null : params, const Duration(seconds: 15));
    if (!mounted) return;
    if (!r.ok) {
      setState(() {
        _busy = false;
        _out = 'ERROR: ${r.error}';
      });
      return;
    }
    final buf = StringBuffer('OK — ${r.rows.length} rows\n');
    for (int i = 0; i < r.rows.length && i < 35; i++) {
      buf.writeln('#${i + 1}: ${r.rows[i].entries.take(5).map((e) => '${e.key}=${e.value}').join('  ')}');
    }
    setState(() {
      _busy = false;
      _out = buf.toString();
    });
  }

  Future<void> _cleanTempCaps() async {
    setState(() => _busy = true);
    final api = MikroTikClient.instance;
    int removed = 0;
    try {
      final qs = await api.command('/queue/simple/print', {'.proplist': '.id,comment'});
      if (qs.ok) {
        for (final r in qs.rows) {
          if ((r['comment'] ?? '').startsWith(_kCapTag)) {
            final del = await api.command('/queue/simple/remove', {'.id': r['.id'] ?? ''});
            if (del.ok) removed++;
          }
        }
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        showNovaToast(context, removed > 0 ? 'تم إزالة $removed تقييد مؤقت (NOVA_CAP) ✓' : 'لا توجد تقييدات مؤقتة نشطة');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    return _SheetShell(
      title: 'الإضافات و CLI',
      subtitle: 'فحص Ping، أوامر API مباشرة، وتنظيف تقييدات السرعة المؤقتة',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Directionality(
            textDirection: TextDirection.ltr,
            child: TextField(controller: _pingCtrl, decoration: const InputDecoration(labelText: 'Ping Address')),
          ),
          const SizedBox(height: 8),
          _LuxBtn(label: 'ابدأ فحص Ping', icon: Icons.monitor_heart_outlined, primary: true, loading: _busy, onTap: _doPing),
          const SizedBox(height: 14),
          SizedBox(
            height: 30,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: _presets.length,
              separatorBuilder: (_, __) => const SizedBox(width: 6),
              itemBuilder: (_, i) => InkWell(
                onTap: () => _doCmd(_presets[i]),
                borderRadius: BorderRadius.circular(99),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(color: pal.g1.withAlpha(0x1A), borderRadius: BorderRadius.circular(99)),
                  child: Center(child: _NumText(_presets[i], style: TextStyle(color: pal.g1, fontSize: 11, fontWeight: FontWeight.w600))),
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Directionality(
            textDirection: TextDirection.ltr,
            child: TextField(controller: _cmdCtrl, decoration: const InputDecoration(labelText: 'MikroTik API Command')),
          ),
          const SizedBox(height: 8),
          _LuxBtn(label: 'تنفيذ الأمر', icon: Icons.terminal_rounded, loading: _busy, onTap: () => _doCmd()),
          if (_out.isNotEmpty) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: pal.bg, borderRadius: BorderRadius.circular(14), border: Border.all(color: pal.g1.withAlpha(0x28))),
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: SelectableText(_out, style: TextStyle(color: pal.g1, fontSize: 11.5, fontFamily: 'monospace')),
              ),
            ),
          ],
          const SizedBox(height: 12),
          _LuxBtn(label: 'إزالة كل تقييدات الفرملة المؤقتة (NOVA_CAP)', icon: Icons.cleaning_services_outlined, loading: _busy, onTap: _cleanTempCaps),
          const SizedBox(height: 8),
          _LuxBtn(
            label: 'إعادة تشغيل الراوتر',
            icon: Icons.power_settings_new_rounded,
            danger: true,
            onTap: () {
              showDialog<void>(
                context: context,
                builder: (ctx) => AlertDialog(
                  backgroundColor: pal.cardTop,
                  title: Text('إعادة تشغيل الراوتر', style: TextStyle(color: pal.err)),
                  content: const Text('ستنقطع الخدمة عدة دقائق. هل أنت متأكد؟'),
                  actions: [
                    TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('إلغاء')),
                    ElevatedButton(
                      style: ElevatedButton.styleFrom(backgroundColor: pal.err, foregroundColor: Colors.white),
                      onPressed: () async {
                        Navigator.of(ctx).pop();
                        final r = await MikroTikClient.instance.command('/system/reboot');
                        if (context.mounted) showNovaToast(context, r.ok ? 'تم إرسال أمر إعادة التشغيل' : r.error, error: !r.ok);
                      },
                      child: const Text('تأكيد'),
                    ),
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

class _BackupSheet extends StatefulWidget {
  const _BackupSheet();
  @override
  State<_BackupSheet> createState() => _BackupSheetState();
}

class _BackupSheetState extends State<_BackupSheet> {
  bool _loading = true;
  List<Map<String, String>> _files = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final r = await MikroTikClient.instance.command('/file/print');
    if (!mounted) return;
    setState(() {
      _files = r.ok ? r.rows.where((f) => RegExp(r'\.(backup|rsc)$').hasMatch(f['name'] ?? '')).toList() : [];
      _loading = false;
    });
  }

  Future<void> _exportDbJson() async {
    try {
      final str = const JsonEncoder.withIndent('  ').convert({
        'exported_at': DateTime.now().toIso8601String(),
        'towers': await NovaDb.instance.getCustomTowers(),
        'subscribers': await NovaDb.instance.getAllMeta(),
        'payments': (await NovaDb.instance.getPayments(limit: 2000)).map((e) => e.toMap()).toList(),
      });
      final dir = await getTemporaryDirectory();
      final f = File('${dir.path}/nova_db_${fmtDateIso(DateTime.now())}.json');
      await f.writeAsString(str);
      await Share.shareXFiles([XFile(f.path)], text: 'نسخة احتياطية لقاعدة بيانات Nova');
    } catch (e) {
      if (mounted) showNovaToast(context, 'تعذر التصدير: $e', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    return _SheetShell(
      title: 'نسخة / استعادة ومزامنة DB',
      subtitle: 'نسخ الراوتر (.backup / .rsc) + الاستعادة + تصدير الصندوق JSON',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: _LuxBtn(
                  label: 'إنشاء Backup',
                  icon: Icons.save_rounded,
                  primary: true,
                  onTap: () async {
                    final now = DateTime.now();
                    final n = 'nova_${fmtDateIso(now)}_${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}';
                    final r = await MikroTikClient.instance.command('/system/backup/save', {'name': n});
                    if (mounted) {
                      showNovaToast(context, r.ok ? 'تم حفظ $n.backup ✓' : r.error, error: !r.ok);
                      if (r.ok) _load();
                    }
                  },
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _LuxBtn(
                  label: 'تصدير RSC',
                  icon: Icons.description_outlined,
                  onTap: () async {
                    final n = 'nova_${fmtDateIso(DateTime.now())}';
                    final r = await MikroTikClient.instance.command('/export', {'file': n});
                    if (mounted) {
                      showNovaToast(context, r.ok ? 'تم تصدير $n.rsc ✓' : r.error, error: !r.ok);
                      if (r.ok) _load();
                    }
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          _LuxBtn(label: 'مشاركة نسخة قاعدة بيانات الصندوق (JSON)', icon: Icons.ios_share_rounded, onTap: _exportDbJson),
          const SizedBox(height: 12),
          if (_loading)
            Padding(padding: EdgeInsets.symmetric(vertical: 22), child: Center(child: CircularProgressIndicator(color: pal.g1)))
          else if (_files.isEmpty)
            Center(child: Padding(padding: EdgeInsets.all(18), child: Text('لا توجد نسخ محفوظة بعد', style: TextStyle(color: pal.muted))))
          else
            ..._files.map((f) {
              final name = f['name'] ?? '';
              final isBk = name.endsWith('.backup');
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: _HairlineCard(
                  padding: const EdgeInsets.all(11),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _NumText(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 13.5, fontWeight: FontWeight.w600)),
                            const SizedBox(height: 2),
                            _NumText('${fmtBytes(parseNum(f['size']))} • ${f['creation-time'] ?? ''}', style: TextStyle(color: pal.muted, fontSize: 11)),
                          ],
                        ),
                      ),
                      if (isBk)
                        InkWell(
                          onTap: () {
                            showDialog<void>(
                              context: context,
                              builder: (ctx) => AlertDialog(
                                backgroundColor: pal.cardTop,
                                title: Text('استعادة النسخة', style: TextStyle(color: pal.warn)),
                                content: Text('ستُستعاد النسخة $name ويُعاد تشغيل الراوتر فوراً. متأكد؟'),
                                actions: [
                                  TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('إلغاء')),
                                  ElevatedButton(
                                    style: ElevatedButton.styleFrom(backgroundColor: pal.warn, foregroundColor: pal.gDark),
                                    onPressed: () async {
                                      Navigator.of(ctx).pop();
                                      final r = await MikroTikClient.instance.command('/system/backup/load', {'name': name});
                                      if (mounted) showNovaToast(context, r.ok ? 'بدأت الاستعادة…' : r.error, error: !r.ok);
                                    },
                                    child: const Text('استعادة'),
                                  ),
                                ],
                              ),
                            );
                          },
                          borderRadius: BorderRadius.circular(99),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                            decoration: BoxDecoration(color: pal.warnBg, borderRadius: BorderRadius.circular(99)),
                            child: Text('استعادة', style: TextStyle(color: pal.warn, fontSize: 11, fontWeight: FontWeight.w600)),
                          ),
                        ),
                      IconButton(
                        icon: Icon(Icons.delete_outline_rounded, color: pal.err, size: 20),
                        onPressed: () async {
                          final r = await MikroTikClient.instance.command('/file/remove', {'.id': f['.id'] ?? ''});
                          if (mounted) {
                            showNovaToast(context, r.ok ? 'تم حذف الملف ✓' : r.error, error: !r.ok);
                            if (r.ok) _load();
                          }
                        },
                      ),
                    ],
                  ),
                ),
              );
            }),
        ],
      ),
    );
  }
}

class _WhatsAppQuickSheet extends StatefulWidget {
  const _WhatsAppQuickSheet();
  @override
  State<_WhatsAppQuickSheet> createState() => _WhatsAppQuickSheetState();
}

class _WhatsAppQuickSheetState extends State<_WhatsAppQuickSheet> {
  final _tplCtrl = TextEditingController(text: _kDefaultWaTpl);
  bool _loading = true;
  bool _editingTpl = false;
  List<(String user, String name, String exp, String phone, bool expired)> _due = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _tplCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final saved = sp.getString(_kWaTplKey);
      if (saved != null && saved.trim().isNotEmpty) _tplCtrl.text = saved;
    } catch (_) {}

    final res = await MikroTikClient.instance.command('/ppp/secret/print', {'.proplist': 'name,disabled,comment'});
    final meta = await NovaDb.instance.getAllMeta();
    final list = <(String, String, String, String, bool)>[];
    if (res.ok) {
      for (final s in res.rows) {
        final u = (s['name'] ?? '').trim();
        if (u.isEmpty || isRouterTrue(s['disabled'])) continue;
        final info = parseRouterComment(s['comment'], storedMeta: meta[u]);
        final ei = computeExpiryInfo(info.expiry);
        if (ei.kind == ExpiryKind.expired || ei.kind == ExpiryKind.soon) {
          final ph = (meta[u]?['phone'] ?? '').toString().trim();
          list.add((u, info.fullName.isNotEmpty ? info.fullName : u, info.expiry, ph, ei.kind == ExpiryKind.expired));
        }
      }
    }
    if (!mounted) return;
    setState(() {
      _due = list;
      _loading = false;
    });
  }

  Future<void> _send(String user, String name, String exp, String phone) async {
    final msg = _tplCtrl.text
        .replaceAll('{name}', name)
        .replaceAll('{user}', user)
        .replaceAll('{date}', exp);
    var digits = phone.replaceAll(RegExp(r'\D'), '');
    if (digits.startsWith('0')) digits = '963${digits.substring(1)}';
    if (digits.length >= 9) {
      final ok = await openExternalUrl('https://wa.me/$digits?text=${Uri.encodeComponent(msg)}');
      if (ok) return;
    }
    await copyToClipboard(msg);
    if (mounted) showNovaToast(context, 'تم نسخ رسالة التذكير للواتساب ✓');
  }

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    return _SheetShell(
      title: 'تكامل واتساب وتذكير المنتهين',
      subtitle: 'تذكير المشتركين المنتهين أو قريبي الانتهاء بقالبك الخاص',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_editingTpl) ...[
            TextField(
              controller: _tplCtrl,
              maxLines: 3,
              style: TextStyle(color: pal.text, fontSize: 13),
              decoration: const InputDecoration(
                labelText: 'قالب الرسالة (استخدم {name} و {user} و {date})',
              ),
            ),
            const SizedBox(height: 8),
            _LuxBtn(
              label: 'حفظ قالب الرسالة',
              icon: Icons.check_rounded,
              primary: true,
              onTap: () async {
                final sp = await SharedPreferences.getInstance();
                await sp.setString(_kWaTplKey, _tplCtrl.text.trim());
                if (mounted) {
                  setState(() => _editingTpl = false);
                  showNovaToast(context, 'تم حفظ قالب واتساب ✓');
                }
              },
            ),
            const SizedBox(height: 12),
          ],
          if (_loading)
            Padding(padding: EdgeInsets.symmetric(vertical: 28), child: Center(child: CircularProgressIndicator(color: pal.g1)))
          else if (_due.isEmpty)
            const _AlertBanner(text: 'لا يوجد مشتركون منتهون أو قريبو الانتهاء حالياً', ok: true)
          else
            ..._due.take(50).map((it) {
              return Padding(
                padding: const EdgeInsets.only(bottom: 9),
                child: _HairlineCard(
                  accentStripe: it.$5 ? pal.err : pal.warn,
                  padding: const EdgeInsets.all(11),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(it.$2, style: TextStyle(color: pal.text, fontSize: 14, fontWeight: FontWeight.w600)),
                            Text('${it.$5 ? 'انتهى' : 'ينتهي'} ${it.$3}${it.$4.isNotEmpty ? ' • ${it.$4}' : ''}', style: TextStyle(color: pal.muted, fontSize: 11.5)),
                          ],
                        ),
                      ),
                      InkWell(
                        onTap: () => _send(it.$1, it.$2, it.$3, it.$4),
                        borderRadius: BorderRadius.circular(99),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                          decoration: BoxDecoration(color: pal.okBg, borderRadius: BorderRadius.circular(99)),
                          child: Text(it.$4.isNotEmpty ? 'إرسال' : 'نسخ', style: TextStyle(color: pal.ok, fontSize: 12, fontWeight: FontWeight.w600)),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }),
          const SizedBox(height: 6),
          _LuxBtn(
            label: _editingTpl ? 'إغلاق تعديل القالب' : 'تعديل نص رسالة واتساب',
            icon: Icons.edit_outlined,
            onTap: () => setState(() => _editingTpl = !_editingTpl),
          ),
        ],
      ),
    );
  }
}
