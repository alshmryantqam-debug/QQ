import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show FontFeature, ImageFilter;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/mikrotik/mikrotik_client.dart';
import '../../core/storage/nova_db.dart';
import '../../core/storage/router_store.dart';
import '../../core/theme/nova_theme.dart';
import '../../core/theme/nova_theme_pro.dart';
import '../../core/utils/router_parsers.dart';
import '../active/active_sessions_screen.dart';
import '../auth/login_screen.dart';
import '../backup/backup_restore_screen.dart';
import '../billing/billing_screen.dart';
import '../doctor/network_doctor_screen.dart';
import '../broadcast/broadcast_devices_screen.dart';
import '../hotspot/hotspot_screen.dart';
import '../pppoe/pppoe_screen.dart';
import '../remote/remote_cloud_screen.dart';
import '../smart_ops/smart_ops_screen.dart';
import '../towers/towers_screen.dart';
import '../whatsapp/whatsapp_hub_screen.dart';

/// ============================================================================
/// NOVA PLATINUM CHRONO — FLAGSHIP HOME SCREEN (lib/features/dashboard/home_screen.dart)
/// Deep-Navy & Brushed-Metallic luxury cockpit engineered for RouterOS v7:
///  • Executive top bar (Metallic N emblem, Router Switcher, Search, Alerts, Theme)
///  • Hero Swiss 50-tick Speed Dial (clean top row, glowing arc, UL capsule, WAN + SpeedTest)
///  • 4-Column Hardware Vitals Bar (CPU, RAM, Temp/Volt, Ping) + Uptime & Network Clock
///  • Spinning Radar Problem Scanner + Health Score + 3-Column Live Subscribers Summary
///  • Unified 12-Tile Platinum Embossed Service Grid (all essential network tools)
///  • Emerald ShamCash/Billing Banner + 4 Full-Width Pro Network Cards
///  • Floating Pill Bottom Nav Bar with raised Metallic Center Scan Orb
///  • 100% Real RouterOS v7 API integration, 4 Nova themes, PIN Vault & overflow-safe layout
/// ============================================================================

const String _kPinKey = 'nova_vault_pin_v1';
const String _kWanKey = 'nova_selected_wan_v1';
const String _kCapTag = 'NOVA_CAP:';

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
  late final AnimationController _radarCtrl;
  final ScrollController _scrollCtrl = ScrollController();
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
    _radarCtrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 2800));
    _pulseCtrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 1800));
    _introCtrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 780));

    if (widget.enableLivePolling) {
      _introCtrl.forward();
      _radarCtrl.repeat();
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
    _radarCtrl.dispose();
    _scrollCtrl.dispose();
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
          _dlHistory.add(dlM);
          if (_dlHistory.length > 54) _dlHistory.removeAt(0);
          _ulHistory.add(ulM);
          if (_ulHistory.length > 54) _ulHistory.removeAt(0);
          if (r != null) {
            final c = parseIntVal(r['cpu-load']).clamp(0, 100);
            _cpu = c;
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
    await _openSheet(const _SuperScannerSheet());
    if (!mounted) return;
    setState(() => _scanning = false);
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

  double _dialMaxMbps() {
    if (_dlMbps > 450) return 1000.0;
    if (_dlMbps > 260) return 500.0;
    if (_dlMbps > 135) return 300.0;
    return 150.0;
  }

  String _cpuStatusAr() {
    if (_cpu >= 80) return 'مرتفع';
    if (_cpu >= 45) return 'متوسط';
    return 'هادئ';
  }

  String _tempStatusAr() {
    if (!_hasTemp) return _voltStr.isNotEmpty ? 'طاقة' : '—';
    if (_tempC >= 70) return 'مرتفعة';
    if (_tempC >= 58) return 'دافئة';
    return 'طبيعية';
  }

  String _pingStatusAr() {
    if (!_hasWanPing) return '—';
    if (_wanLossPct >= 100) return 'فشل';
    if (_wanPingMs <= 55) return 'ممتاز';
    if (_wanPingMs <= 105) return 'جيد';
    return 'مرتفع';
  }

  Color _pingColor(NovaPalette pal) {
    if (!_hasWanPing) return pal.muted;
    if (_wanLossPct >= 100 || _wanPingMs > 110) return pal.err;
    if (_wanPingMs <= 60) return pal.ok;
    return pal.warn;
  }

  void _scrollToTopAndRefresh() {
    _hapticLight();
    if (_scrollCtrl.hasClients && _scrollCtrl.offset > 24) {
      _scrollCtrl.animateTo(0, duration: const Duration(milliseconds: 380), curve: Curves.easeOutCubic);
    } else {
      _refreshAll();
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final wanLabel = _selectedIface.isNotEmpty ? _selectedIface : 'WAN';
    final healthScore = _computeHealthScore();
    final healthCol = healthScore >= 85 ? pal.ok : (healthScore >= 65 ? pal.warn : pal.err);
    final salesSub = _monthIncome > 0
        ? '${_monthIncome % 1 == 0 ? _monthIncome.toInt() : _monthIncome.toStringAsFixed(1)}\$'
        : '';
    final activeTotal = _pppActive + _hsActive;
    final accentPrimary = pal.id == NovaThemeId.obsidianGold ? pal.g1 : pal.sky;
    final accentDeep = pal.id == NovaThemeId.obsidianGold ? pal.g3 : pal.blue;
    final dialMax = _dialMaxMbps();
    final pingCol = _pingColor(pal);
    final animDur = widget.enableLivePolling ? const Duration(milliseconds: 700) : Duration.zero;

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
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(0, -1.08),
                    radius: 1.05,
                    colors: [
                      accentDeep.withAlpha(0x46),
                      Colors.transparent,
                    ],
                  ),
                ),
                child: SafeArea(
                  bottom: false,
                  child: Column(
                    children: [
                      // =========================================================
                      // 1. LUXURY EXECUTIVE TOP BAR (Brushed Metallic Emblem)
                      // =========================================================
                      Padding(
                        padding: const EdgeInsets.fromLTRB(15, 10, 15, 8),
                        child: Row(
                          children: [
                            Expanded(
                              child: _TactileWrap(
                                onTap: _openQuickRouterSwitcher,
                                child: Row(
                                  children: [
                                    Container(
                                      width: 42,
                                      height: 42,
                                      decoration: BoxDecoration(
                                        gradient: _metallicGrad(pal),
                                        borderRadius: BorderRadius.circular(14),
                                        border: Border.all(color: Colors.white.withAlpha(0x66), width: 0.8),
                                        boxShadow: [
                                          BoxShadow(color: accentPrimary.withAlpha(0x36), blurRadius: 16, offset: const Offset(0, 6)),
                                        ],
                                      ),
                                      child: Center(
                                        child: Text(
                                          'N',
                                          style: TextStyle(
                                            color: pal.gDark,
                                            fontSize: 21,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Row(
                                            children: [
                                              Flexible(
                                                child: _NumText(
                                                  _identity,
                                                  maxLines: 1,
                                                  overflow: TextOverflow.ellipsis,
                                                  style: TextStyle(
                                                    color: pal.text,
                                                    fontSize: 16.5,
                                                    fontWeight: FontWeight.w700,
                                                    height: 1.15,
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(width: 3),
                                              Icon(Icons.keyboard_arrow_down_rounded, color: accentPrimary, size: 17),
                                            ],
                                          ),
                                          const SizedBox(height: 2),
                                          Row(
                                            children: [
                                              AnimatedBuilder(
                                                animation: _pulseCtrl,
                                                builder: (_, __) {
                                                  final p = _pulseCtrl.value;
                                                  final dotCol = _error.isNotEmpty ? pal.err : pal.ok;
                                                  return Container(
                                                    width: 7,
                                                    height: 7,
                                                    decoration: BoxDecoration(
                                                      color: dotCol,
                                                      shape: BoxShape.circle,
                                                      boxShadow: [
                                                        BoxShadow(
                                                          color: dotCol.withAlpha(((1.0 - p) * 190).round()),
                                                          blurRadius: 2 + (p * 6),
                                                          spreadRadius: p * 2.5,
                                                        ),
                                                      ],
                                                    ),
                                                  );
                                                },
                                              ),
                                              const SizedBox(width: 5),
                                              Flexible(
                                                child: Text(
                                                  '${_error.isNotEmpty ? 'غير متصل' : 'متصل'} • ${widget.routerProfile.host}',
                                                  maxLines: 1,
                                                  overflow: TextOverflow.ellipsis,
                                                  style: TextStyle(
                                                    color: _error.isNotEmpty ? pal.err : pal.muted,
                                                    fontSize: 11,
                                                    fontWeight: FontWeight.w500,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            _GlassIconBtn(
                              icon: Icons.search_rounded,
                              onTap: () => _openSheet(const _GlobalSearchSheet()),
                            ),
                            const SizedBox(width: 6),
                            _GlassIconBtn(
                              icon: Icons.notifications_none_rounded,
                              badgeCount: _alerts.length,
                              onTap: _openAlertsAndLogs,
                            ),
                            const SizedBox(width: 6),
                            _GlassIconBtn(
                              icon: Icons.palette_outlined,
                              onTap: _openThemePicker,
                            ),
                          ],
                        ),
                      ),

                      // =========================================================
                      // 2. SCROLLABLE FLAGSHIP COCKPIT BODY
                      // =========================================================
                      Expanded(
                        child: RefreshIndicator(
                          color: accentPrimary,
                          backgroundColor: pal.cardTop,
                          onRefresh: _refreshAll,
                          child: SingleChildScrollView(
                            controller: _scrollCtrl,
                            physics: const AlwaysScrollableScrollPhysics(),
                            padding: EdgeInsets.fromLTRB(15, 6, 15, 118 + MediaQuery.of(context).padding.bottom),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (_error.isNotEmpty) ...[
                                  Container(
                                    margin: const EdgeInsets.only(bottom: 12),
                                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                                    decoration: BoxDecoration(
                                      color: pal.errBg,
                                      borderRadius: BorderRadius.circular(18),
                                      border: Border.all(color: pal.err.withAlpha(0x55)),
                                    ),
                                    child: Row(
                                      children: [
                                        Icon(Icons.warning_amber_rounded, color: pal.err, size: 19),
                                        const SizedBox(width: 8),
                                        Expanded(child: Text(_error, style: TextStyle(color: pal.err, fontSize: 12))),
                                        TextButton(
                                          onPressed: _refreshAll,
                                          child: Text('إعادة', style: TextStyle(color: pal.g1, fontWeight: FontWeight.w700)),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],

                                // -----------------------------------------------
                                // A. HERO SWISS SPEED DIAL CARD (Specular Rim)
                                // -----------------------------------------------
                                _stagger(
                                  0.0,
                                  Container(
                                    padding: const EdgeInsets.all(1.2),
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(30),
                                      gradient: LinearGradient(
                                        begin: Alignment.topRight,
                                        end: Alignment.bottomLeft,
                                        colors: [
                                          Colors.white.withAlpha(0x55),
                                          Colors.white.withAlpha(0x0D),
                                          Colors.white.withAlpha(0x0A),
                                          accentPrimary.withAlpha(0x8A),
                                        ],
                                        stops: const [0.0, 0.34, 0.66, 1.0],
                                      ),
                                      boxShadow: [
                                        BoxShadow(color: Colors.black.withAlpha(0x88), blurRadius: 34, offset: const Offset(0, 18)),
                                        BoxShadow(color: accentDeep.withAlpha(0x3C), blurRadius: 36, spreadRadius: -6),
                                      ],
                                    ),
                                    child: Container(
                                      padding: const EdgeInsets.fromLTRB(16, 15, 16, 14),
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(29),
                                        gradient: LinearGradient(
                                          begin: Alignment.topRight,
                                          end: Alignment.bottomLeft,
                                          colors: [
                                            Color.alphaBlend(accentDeep.withAlpha(0x26), pal.cardTop),
                                            pal.cardBot,
                                          ],
                                        ),
                                      ),
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.stretch,
                                        children: [
                                          // Clean Top Row: Board + Version ONLY
                                          Row(
                                            children: [
                                              Expanded(
                                                child: GestureDetector(
                                                  onTap: _openSystemInspector,
                                                  child: _NumText(
                                                    _board,
                                                    maxLines: 1,
                                                    overflow: TextOverflow.ellipsis,
                                                    style: TextStyle(color: pal.text, fontSize: 13.5, fontWeight: FontWeight.w700),
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(width: 8),
                                              Flexible(
                                                child: _NumText(
                                                  _version,
                                                  maxLines: 1,
                                                  overflow: TextOverflow.ellipsis,
                                                  style: TextStyle(color: pal.muted, fontSize: 11.5, fontWeight: FontWeight.w500),
                                                ),
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 6),

                                          // Swiss Precision Speed Dial (Overflow-proof FittedBox)
                                          Center(
                                            child: _TactileWrap(
                                              onTap: () => _openSheet(_TrafficAndHogsSheet(
                                                ifaceName: wanLabel,
                                                dlSamples: List<double>.from(_dlHistory),
                                                ulSamples: List<double>.from(_ulHistory),
                                                wanShares: _wanShares,
                                                topIfaces: _topIfaces,
                                                topHogs: _topHogs,
                                              )),
                                              child: FittedBox(
                                                fit: BoxFit.scaleDown,
                                                child: SizedBox(
                                                  width: 284,
                                                  height: 218,
                                                  child: TweenAnimationBuilder<double>(
                                                    tween: Tween<double>(end: (_dlMbps / dialMax).clamp(0.0, 1.0)),
                                                    duration: animDur,
                                                    curve: Curves.easeOutCubic,
                                                    builder: (_, frac, child) => CustomPaint(
                                                      painter: _SwissDialPainter(
                                                        fraction: frac,
                                                        startColor: accentDeep,
                                                        endColor: accentPrimary,
                                                        tickLit: pal.text,
                                                      ),
                                                      child: child,
                                                    ),
                                                    child: Padding(
                                                      padding: const EdgeInsets.fromLTRB(28, 48, 28, 12),
                                                      child: FittedBox(
                                                        fit: BoxFit.scaleDown,
                                                        child: Column(
                                                          mainAxisSize: MainAxisSize.min,
                                                          children: [
                                                            Text(
                                                              'سرعة النت',
                                                              style: TextStyle(color: pal.muted, fontSize: 11.5, fontWeight: FontWeight.w500),
                                                            ),
                                                            const SizedBox(height: 1),
                                                            _NumText(
                                                              _dlMbps.toStringAsFixed(1),
                                                              style: TextStyle(
                                                                color: pal.text,
                                                                fontSize: 48,
                                                                fontWeight: FontWeight.w300,
                                                                height: 1.05,
                                                                letterSpacing: -1.5,
                                                              ),
                                                            ),
                                                            _NumText(
                                                              'Mbps',
                                                              style: TextStyle(
                                                                color: accentPrimary,
                                                                fontSize: 13,
                                                                fontWeight: FontWeight.w700,
                                                                letterSpacing: 0.4,
                                                              ),
                                                            ),
                                                            const SizedBox(height: 7),
                                                            Container(
                                                              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 3.5),
                                                              decoration: BoxDecoration(
                                                                color: Colors.white.withAlpha(0x0C),
                                                                borderRadius: BorderRadius.circular(99),
                                                                border: Border.all(color: Colors.white.withAlpha(0x16)),
                                                              ),
                                                              child: Row(
                                                                mainAxisSize: MainAxisSize.min,
                                                                children: [
                                                                  Icon(Icons.arrow_upward_rounded, color: accentPrimary, size: 13),
                                                                  const SizedBox(width: 4),
                                                                  _NumText(
                                                                    _ulMbps.toStringAsFixed(2),
                                                                    style: TextStyle(color: pal.text, fontSize: 12, fontWeight: FontWeight.w600),
                                                                  ),
                                                                  const SizedBox(width: 4),
                                                                  Text('رفع', style: TextStyle(color: pal.muted, fontSize: 10.5)),
                                                                ],
                                                              ),
                                                            ),
                                                          ],
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),

                                          // Discreet WAN Port & Speed Test Chips (Wrap = 0 overflow)
                                          Padding(
                                            padding: const EdgeInsets.only(bottom: 11),
                                            child: Wrap(
                                              alignment: WrapAlignment.center,
                                              spacing: 8,
                                              runSpacing: 6,
                                              children: [
                                                _DialMicroChip(
                                                  icon: Icons.tune_rounded,
                                                  label: wanLabel,
                                                  accent: accentPrimary,
                                                  ltr: true,
                                                  onTap: _openWanPicker,
                                                ),
                                                _DialMicroChip(
                                                  icon: Icons.speed_rounded,
                                                  label: 'قياس السرعة',
                                                  accent: pal.text,
                                                  onTap: () => _openSheet(_SpeedMeasureSheet(ifaceName: wanLabel)),
                                                ),
                                              ],
                                            ),
                                          ),

                                          // 4-Column Hardware Vitals Bar (CPU, RAM, Temp/Volt, Ping)
                                          Container(
                                            padding: const EdgeInsets.only(top: 12),
                                            decoration: BoxDecoration(
                                              border: Border(top: BorderSide(color: Colors.white.withAlpha(0x14))),
                                            ),
                                            child: Row(
                                              children: [
                                                _VitalColumn(
                                                  label: 'المعالج',
                                                  value: '$_cpu%',
                                                  ratio: (_cpu / 100.0).clamp(0.03, 1.0),
                                                  barColor: _cpu > 80 ? pal.err : accentPrimary,
                                                  foot: _cpuStatusAr(),
                                                  onTap: _openSystemInspector,
                                                ),
                                                _vitalSep(),
                                                _VitalColumn(
                                                  label: 'الذاكرة',
                                                  value: '$_ramPct%',
                                                  ratio: (_ramPct / 100.0).clamp(0.04, 1.0),
                                                  barColor: accentPrimary,
                                                  foot: _memUsedBytes > 0 ? fmtBytes(_memUsedBytes) : '—',
                                                  footLtr: true,
                                                  onTap: _openSystemInspector,
                                                ),
                                                _vitalSep(),
                                                _VitalColumn(
                                                  label: _hasTemp ? 'الحرارة' : 'الفولت',
                                                  value: _hasTemp ? '$_tempC°' : (_voltStr.isNotEmpty ? _voltStr : '—'),
                                                  ratio: _hasTemp ? (_tempC / 90.0).clamp(0.05, 1.0) : 0.6,
                                                  barColor: (_hasTemp && _tempC > 68) ? pal.err : accentPrimary,
                                                  foot: _tempStatusAr(),
                                                  onTap: _openSystemInspector,
                                                ),
                                                _vitalSep(),
                                                _VitalColumn(
                                                  label: 'البنج',
                                                  value: _hasWanPing ? (_wanLossPct >= 100 ? '—' : '$_wanPingMs') : '—',
                                                  ratio: _hasWanPing ? (1.0 - (_wanPingMs / 200.0)).clamp(0.12, 1.0) : 0.2,
                                                  barColor: pingCol,
                                                  foot: _pingStatusAr(),
                                                  footColor: pingCol,
                                                  onTap: () => _openSheet(const _PingMatrixSheet()),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),

                                // Subtle Uptime & Network Clock Strip
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(6, 10, 6, 0),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          'مدة التشغيل: $_uptime',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(color: pal.muted, fontSize: 11),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Flexible(
                                        child: Text(
                                          'وقت الشبكة: $_clockDisplay',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          textAlign: TextAlign.end,
                                          style: TextStyle(color: pal.sub, fontSize: 11, fontWeight: FontWeight.w500),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),

                                const SizedBox(height: 12),

                                // -----------------------------------------------
                                // B. LIVE SPINNING RADAR PROBLEM SCANNER CARD
                                // -----------------------------------------------
                                _stagger(
                                  0.12,
                                  _PlatinumPanel(
                                    radius: 22,
                                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
                                    onTap: _runOrbScan,
                                    child: Row(
                                      children: [
                                        _RadarOrb(
                                          controller: _radarCtrl,
                                          accent: accentPrimary,
                                          scanning: _scanning,
                                        ),
                                        const SizedBox(width: 12),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                _scanning ? 'جارٍ فحص الشبكة…' : 'البحث عن المشاكل',
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(color: pal.text, fontSize: 14, fontWeight: FontWeight.w700),
                                              ),
                                              const SizedBox(height: 2),
                                              Text(
                                                _scanning
                                                    ? 'المنافذ، DNS، تسريب السرعات ودرع ARP'
                                                    : 'فحص الشبكة واكتشاف الأعطال بضغطة واحدة',
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(color: pal.muted, fontSize: 11.2),
                                              ),
                                              const SizedBox(height: 6),
                                              ClipRRect(
                                                borderRadius: BorderRadius.circular(99),
                                                child: Container(
                                                  height: 3,
                                                  color: Colors.white.withAlpha(0x16),
                                                  alignment: AlignmentDirectional.centerStart,
                                                  child: AnimatedFractionallySizedBox(
                                                    duration: animDur,
                                                    curve: Curves.easeOutCubic,
                                                    widthFactor: _hasLoadedOnce ? (healthScore / 100.0).clamp(0.1, 1.0) : 0.25,
                                                    child: Container(
                                                      decoration: BoxDecoration(
                                                        gradient: LinearGradient(colors: [accentDeep, healthCol]),
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        if (_hasLoadedOnce) ...[
                                          const SizedBox(width: 8),
                                          Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                                            decoration: BoxDecoration(
                                              color: healthCol.withAlpha(0x20),
                                              borderRadius: BorderRadius.circular(11),
                                              border: Border.all(color: healthCol.withAlpha(0x55)),
                                            ),
                                            child: _NumText(
                                              '$healthScore%',
                                              style: TextStyle(color: healthCol, fontSize: 12, fontWeight: FontWeight.w800),
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                ),

                                const SizedBox(height: 18),

                                // -----------------------------------------------
                                // C. 3-COLUMN LIVE SUBSCRIBERS SUMMARY BAR
                                // -----------------------------------------------
                                _stagger(
                                  0.20,
                                  _PlatinumPanel(
                                    radius: 22,
                                    padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
                                    child: Row(
                                      children: [
                                        _SubscriberCounterCell(
                                          value: '$activeTotal',
                                          label: 'متصل الآن',
                                          accent: pal.ok,
                                          onTap: () => _openRoute(const ActiveSessionsScreen()),
                                        ),
                                        _counterSep(),
                                        _SubscriberCounterCell(
                                          value: '$_pppActive/$_pppTotal',
                                          label: 'مشتركو PPPoE',
                                          accent: accentPrimary,
                                          onTap: () => _openRoute(const PppoeScreen()),
                                        ),
                                        _counterSep(),
                                        _SubscriberCounterCell(
                                          value: '$_hsCardsTotal',
                                          label: 'كروت الواي فاي',
                                          accent: pal.g1,
                                          onTap: () => _openRoute(const HotspotScreen()),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),

                                const SizedBox(height: 20),

                                // -----------------------------------------------
                                // D. UNIFIED 12-TILE PLATINUM SERVICE GRID
                                //    (Preserves all 12 essential network tool titles)
                                // -----------------------------------------------
                                _stagger(
                                  0.30,
                                  Column(
                                    crossAxisAlignment: CrossAxisAlignment.stretch,
                                    children: [
                                      Padding(
                                        padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
                                        child: Row(
                                          children: [
                                            Expanded(
                                              child: Text(
                                                'الخدمات',
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(color: pal.text, fontSize: 14.5, fontWeight: FontWeight.w700),
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Text('12 أداة', style: TextStyle(color: pal.muted, fontSize: 11, fontWeight: FontWeight.w600)),
                                          ],
                                        ),
                                      ),
                                      GridView.count(
                                        crossAxisCount: 3,
                                        mainAxisSpacing: 10,
                                        crossAxisSpacing: 10,
                                        mainAxisExtent: 122,
                                        shrinkWrap: true,
                                        physics: const NeverScrollableScrollPhysics(),
                                        children: [
                                          _PlatinumTile(
                                            title: 'البرودباند',
                                            subtitle: 'مشتركو PPPoE',
                                            count: '$_pppActive/$_pppTotal',
                                            icon: Icons.router_rounded,
                                            accent: accentPrimary,
                                            deep: accentDeep,
                                            onTap: () => _openRoute(const PppoeScreen()),
                                          ),
                                          _PlatinumTile(
                                            title: 'الأكتف',
                                            subtitle: 'الجلسات المتصلة',
                                            count: '$activeTotal',
                                            icon: Icons.people_alt_rounded,
                                            accent: pal.ok,
                                            deep: accentDeep,
                                            onTap: () => _openRoute(const ActiveSessionsScreen()),
                                          ),
                                          _PlatinumTile(
                                            title: 'يوزر منجر',
                                            subtitle: 'الباقات والحسابات',
                                            icon: Icons.groups_rounded,
                                            accent: accentPrimary,
                                            deep: accentDeep,
                                            onTap: () => _openSheet(const _ProfilesAndUmSheet(initialTab: 1)),
                                          ),
                                          _PlatinumTile(
                                            title: 'هوتسبوت',
                                            subtitle: 'كروت الواي فاي',
                                            count: '$_hsCardsTotal',
                                            icon: Icons.wifi_rounded,
                                            accent: accentPrimary,
                                            deep: accentDeep,
                                            onTap: () => _openRoute(const HotspotScreen()),
                                          ),
                                          _PlatinumTile(
                                            title: 'نسخ/استعادة',
                                            subtitle: 'تخزين $_hddPct%',
                                            icon: Icons.inventory_2_rounded,
                                            accent: accentPrimary,
                                            deep: accentDeep,
                                            onTap: () => _openRoute(const BackupRestoreScreen()),
                                          ),
                                          _PlatinumTile(
                                            title: 'الإضافات',
                                            subtitle: 'أدوات و CLI',
                                            icon: Icons.terminal_rounded,
                                            accent: accentPrimary,
                                            deep: accentDeep,
                                            onTap: () => _openSheet(const _ToolsCliSheet()),
                                          ),
                                          _PlatinumTile(
                                            title: 'الإشعارات',
                                            subtitle: _alerts.isEmpty ? 'السجل والأحداث' : '${_alerts.length} تنبيه',
                                            count: _alerts.isEmpty ? '' : '${_alerts.length}',
                                            badgeAlert: _alerts.isNotEmpty,
                                            icon: Icons.notifications_active_rounded,
                                            accent: _alerts.isNotEmpty ? pal.err : accentPrimary,
                                            deep: _alerts.isNotEmpty ? pal.err : accentDeep,
                                            onTap: _openAlertsAndLogs,
                                          ),
                                          _PlatinumTile(
                                            title: 'المبيعات',
                                            subtitle: 'الفواتير والإيرادات',
                                            count: salesSub,
                                            icon: Icons.query_stats_rounded,
                                            accent: pal.g1,
                                            deep: accentDeep,
                                            onTap: () => _openRoute(const BillingScreen()),
                                          ),
                                          _PlatinumTile(
                                            title: 'واتساب',
                                            subtitle: 'مركز الرسائل',
                                            icon: Icons.chat_rounded,
                                            accent: const Color(0xFF3DDC97),
                                            deep: accentDeep,
                                            onTap: () => _openRoute(const WhatsappHubScreen()),
                                          ),
                                          _PlatinumTile(
                                            title: 'الأبراج',
                                            subtitle: 'أجهزة البث والربط',
                                            count: '$_towersCount',
                                            icon: Icons.cell_tower_rounded,
                                            accent: accentPrimary,
                                            deep: accentDeep,
                                            onTap: () => _openRoute(const TowersScreen()),
                                          ),
                                          _PlatinumTile(
                                            title: 'الصحون وقطع البث',
                                            subtitle: 'الأجهزة والروابط',
                                            count: '$_neighborsCount',
                                            icon: Icons.satellite_alt_rounded,
                                            accent: accentPrimary,
                                            deep: accentDeep,
                                            onTap: () => _openRoute(const BroadcastDevicesScreen()),
                                          ),
                                          _PlatinumTile(
                                            title: 'طبيب الشبكة',
                                            subtitle: 'تشخيص الأعطال',
                                            icon: Icons.health_and_safety_rounded,
                                            accent: pal.ok,
                                            deep: accentDeep,
                                            onTap: () => _openRoute(const NetworkDoctorScreen()),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),

                                const SizedBox(height: 16),

                                // -----------------------------------------------
                                // E. EMERALD LUXURY SHAMCASH & BILLING BANNER
                                // -----------------------------------------------
                                _stagger(
                                  0.40,
                                  _TactileWrap(
                                    onTap: () => _openRoute(const BillingScreen()),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(22),
                                        gradient: const LinearGradient(
                                          begin: Alignment.topRight,
                                          end: Alignment.bottomLeft,
                                          colors: [Color(0xFF0F7A55), Color(0xFF0A3D3A), Color(0xFF0A1A2C)],
                                          stops: [0.0, 0.58, 1.0],
                                        ),
                                        border: Border.all(color: const Color(0x456FFFC4), width: 1),
                                        boxShadow: const [
                                          BoxShadow(color: Color(0x450F7A55), blurRadius: 24, offset: Offset(0, 10)),
                                        ],
                                      ),
                                      child: Row(
                                        children: [
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                Row(
                                                  children: [
                                                    const Flexible(
                                                      child: Text(
                                                        'محلّل حوالات شام كاش',
                                                        maxLines: 1,
                                                        overflow: TextOverflow.ellipsis,
                                                        style: TextStyle(color: Colors.white, fontSize: 14.5, fontWeight: FontWeight.w700),
                                                      ),
                                                    ),
                                                    if (salesSub.isNotEmpty) ...[
                                                      const SizedBox(width: 8),
                                                      Container(
                                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                                        decoration: BoxDecoration(
                                                          color: const Color(0x306FFFC4),
                                                          borderRadius: BorderRadius.circular(99),
                                                        ),
                                                        child: _NumText(
                                                          salesSub,
                                                          style: const TextStyle(color: Color(0xFFBFE9D8), fontSize: 11, fontWeight: FontWeight.w800),
                                                        ),
                                                      ),
                                                    ],
                                                  ],
                                                ),
                                                const SizedBox(height: 3),
                                                const Text(
                                                  'تحصيل الفواتير والتجديد الفوري + وصل VIP',
                                                  maxLines: 1,
                                                  overflow: TextOverflow.ellipsis,
                                                  style: TextStyle(color: Color(0xFFBFE9D8), fontSize: 11.3),
                                                ),
                                              ],
                                            ),
                                          ),
                                          const SizedBox(width: 12),
                                          Container(
                                            width: 44,
                                            height: 44,
                                            decoration: BoxDecoration(
                                              gradient: _metallicGrad(pal),
                                              borderRadius: BorderRadius.circular(14),
                                              boxShadow: const [BoxShadow(color: Color(0x50000000), blurRadius: 12, offset: Offset(0, 4))],
                                            ),
                                            child: Icon(Icons.bolt_rounded, color: pal.gDark, size: 24),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),

                                const SizedBox(height: 12),

                                // -----------------------------------------------
                                // F. PRO NETWORK ENGINE CARDS (Full-Width Platinum)
                                // -----------------------------------------------
                                _stagger(
                                  0.48,
                                  Column(
                                    crossAxisAlignment: CrossAxisAlignment.stretch,
                                    children: [
                                      _ProActionCard(
                                        icon: Icons.auto_fix_high_rounded,
                                        accent: pal.g1,
                                        deep: accentDeep,
                                        title: 'مهندس الدمج الذكي وتوجيه التطبيقات',
                                        subtitle: 'دمج حسب الميغا (Multi-WAN) • توجيه واتساب، ألعاب، ChatGPT، شام كاش، يوتيوب والتحميل',
                                        onTap: () => _openRoute(const SmartOpsScreen()),
                                      ),
                                      const SizedBox(height: 10),
                                      _ProActionCard(
                                        icon: Icons.alt_route_rounded,
                                        accent: accentPrimary,
                                        deep: accentDeep,
                                        title: 'الواجهات و Multi-WAN / Failover / VPN',
                                        subtitle: '$_etherUp من $_etherTotal منفذ يعمل${_wgPeersCount > 0 ? ' • $_wgPeersCount WireGuard' : ''}',
                                        onTap: () => _openSheet(const _MultiWanPccSheet()),
                                      ),
                                      const SizedBox(height: 10),
                                      _ProActionCard(
                                        icon: Icons.network_check_rounded,
                                        accent: pal.ok,
                                        deep: accentDeep,
                                        title: 'فاحص جودة خطوط الإنترنت',
                                        subtitle: 'اختبر كل منفذ WAN يدوياً • زمن الاستجابة وفقدان الحزم',
                                        onTap: () => _openSheet(const _WanProbeSheet()),
                                      ),
                                      const SizedBox(height: 10),
                                      _ProActionCard(
                                        icon: Icons.cloud_sync_rounded,
                                        accent: accentPrimary,
                                        deep: accentDeep,
                                        title: 'الربط الخارجي والسحابي (Cloud)',
                                        subtitle: 'ربط • إضافة الكلاود للشبكات • تحقق وإصلاح • إصلاح شامل للمزامنة',
                                        onTap: () => _openRoute(RemoteCloudScreen(routerProfile: widget.routerProfile)),
                                      ),
                                    ],
                                  ),
                                ),

                                const SizedBox(height: 24),

                                // -----------------------------------------------
                                // G. METALLIC FOOTER
                                // -----------------------------------------------
                                Column(
                                  children: [
                                    ShaderMask(
                                      blendMode: BlendMode.srcIn,
                                      shaderCallback: (b) => _metallicGrad(pal).createShader(b),
                                      child: const _NumText(
                                        'Nova',
                                        style: TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w700, letterSpacing: 0.6),
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      'متصل مباشرة بالراوتر عبر API (${widget.routerProfile.host})',
                                      textAlign: TextAlign.center,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(color: pal.muted, fontSize: 11.2),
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
            ),

            // =================================================================
            // 3. FLOATING PILL BOTTOM NAV BAR + METALLIC CENTER SCAN ORB
            // =================================================================
            Positioned(
              left: 14,
              right: 14,
              bottom: 10 + MediaQuery.of(context).padding.bottom,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: Stack(
                    clipBehavior: Clip.none,
                    alignment: Alignment.bottomCenter,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(26),
                        child: BackdropFilter(
                          filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                          child: Container(
                            height: 64,
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            decoration: BoxDecoration(
                              color: pal.cardBot.withAlpha(0xE8),
                              borderRadius: BorderRadius.circular(26),
                              border: Border.all(color: Colors.white.withAlpha(0x1C)),
                              boxShadow: const [
                                BoxShadow(color: Color(0xAA000000), blurRadius: 28, offset: Offset(0, 12)),
                              ],
                            ),
                            child: Row(
                              children: [
                                _NavItem(
                                  icon: Icons.home_rounded,
                                  label: 'الرئيسية',
                                  active: true,
                                  accent: accentPrimary,
                                  onTap: _scrollToTopAndRefresh,
                                ),
                                _NavItem(
                                  icon: Icons.people_alt_outlined,
                                  label: 'المشتركون',
                                  accent: accentPrimary,
                                  onTap: () => _openRoute(const PppoeScreen()),
                                ),
                                Expanded(
                                  child: GestureDetector(
                                    onTap: _runOrbScan,
                                    behavior: HitTestBehavior.opaque,
                                    child: Align(
                                      alignment: Alignment.bottomCenter,
                                      child: Padding(
                                        padding: const EdgeInsets.only(bottom: 7),
                                        child: Text(
                                          'فحص',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(color: pal.muted, fontSize: 10.2, fontWeight: FontWeight.w600),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                _NavItem(
                                  icon: Icons.hub_outlined,
                                  label: 'الدمج',
                                  accent: accentPrimary,
                                  onTap: () => _openRoute(const SmartOpsScreen()),
                                ),
                                _NavItem(
                                  icon: Icons.menu_rounded,
                                  label: 'المزيد',
                                  accent: accentPrimary,
                                  onTap: () => _openQuickMenu(pal),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        top: -24,
                        child: _TactileWrap(
                          onTap: _runOrbScan,
                          child: Container(
                            width: 58,
                            height: 58,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              gradient: _metallicGrad(pal),
                              border: Border.all(color: pal.bg, width: 4),
                              boxShadow: [
                                BoxShadow(color: accentPrimary.withAlpha(0x55), blurRadius: 22, offset: const Offset(0, 6)),
                              ],
                            ),
                            child: Center(
                              child: _scanning
                                  ? SizedBox(
                                      width: 22,
                                      height: 22,
                                      child: CircularProgressIndicator(strokeWidth: 2.3, color: pal.gDark),
                                    )
                                  : Icon(Icons.radar_rounded, color: pal.gDark, size: 25),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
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

  Widget _vitalSep() => Container(width: 1, height: 34, color: Colors.white.withAlpha(0x14), margin: const EdgeInsets.symmetric(horizontal: 4));

  Widget _counterSep() => Container(width: 1, height: 36, color: Colors.white.withAlpha(0x14));

  void _openQuickMenu(NovaPalette pal) {
    _openSheet(_SheetShell(
      title: 'خيارات التحكم السريع',
      subtitle: 'إدارة الجلسة، قفل الخزنة، خط السحب، وتبديل الراوتر',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _LuxBtn(
            label: 'تحديث كل البيانات الآن',
            icon: Icons.refresh_rounded,
            primary: true,
            onTap: () {
              Navigator.of(context).pop();
              _refreshAll();
            },
          ),
          const SizedBox(height: 9),
          _LuxBtn(
            label: 'تغيير خط السحب (WAN: ${_selectedIface.isNotEmpty ? _selectedIface : 'تلقائي'})',
            icon: Icons.tune_rounded,
            onTap: () {
              Navigator.of(context).pop();
              _openWanPicker();
            },
          ),
          const SizedBox(height: 9),
          _LuxBtn(
            label: _savedPin.length == 4 ? 'إعدادات قفل الخزنة PIN (مفعّل 🔒)' : 'تفعيل قفل الخزنة برمز PIN',
            icon: _savedPin.length == 4 ? Icons.lock_rounded : Icons.lock_open_rounded,
            onTap: () {
              Navigator.of(context).pop();
              _openPinSettings();
            },
          ),
          const SizedBox(height: 9),
          _LuxBtn(
            label: 'تبديل الراوتر المحفوظ',
            icon: Icons.swap_horiz_rounded,
            onTap: () {
              Navigator.of(context).pop();
              _openQuickRouterSwitcher();
            },
          ),
          const SizedBox(height: 9),
          _LuxBtn(
            label: 'تسجيل الخروج من الراوتر',
            icon: Icons.logout_rounded,
            danger: true,
            onTap: () {
              Navigator.of(context).pop();
              _switchRouter();
            },
          ),
        ],
      ),
    ));
  }
}

/* ============================================================================
 * PLATINUM CHRONO PRIMITIVES & SWISS DIAL PAINTER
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

class _PlatinumPanel extends StatelessWidget {
  final Widget child;
  final double radius;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;

  const _PlatinumPanel({
    required this.child,
    this.radius = 20,
    this.padding = const EdgeInsets.all(14),
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final box = Container(
      padding: padding,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
          colors: [pal.cardTop, pal.cardBot],
        ),
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: Colors.white.withAlpha(0x16), width: 1),
        boxShadow: const [
          BoxShadow(color: Color(0x6E000000), blurRadius: 22, offset: Offset(0, 12)),
        ],
      ),
      child: child,
    );
    return onTap != null ? _TactileWrap(onTap: onTap, child: box) : box;
  }
}

class _GlassIconBtn extends StatelessWidget {
  final IconData icon;
  final int badgeCount;
  final VoidCallback? onTap;

  const _GlassIconBtn({required this.icon, this.badgeCount = 0, this.onTap});

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    return _TactileWrap(
      onTap: onTap,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topRight,
                end: Alignment.bottomLeft,
                colors: [pal.cardTop, pal.cardBot],
              ),
              borderRadius: BorderRadius.circular(13),
              border: Border.all(color: Colors.white.withAlpha(0x18), width: 1),
              boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 14, offset: Offset(0, 6))],
            ),
            child: Icon(icon, size: 19, color: pal.text),
          ),
          if (badgeCount > 0)
            Positioned(
              top: -4,
              left: -4,
              child: Container(
                constraints: const BoxConstraints(minWidth: 18, minHeight: 18),
                padding: const EdgeInsets.symmetric(horizontal: 5),
                decoration: BoxDecoration(
                  color: pal.err,
                  borderRadius: BorderRadius.circular(99),
                  border: Border.all(color: pal.bg, width: 2),
                ),
                child: Center(
                  child: _NumText(
                    badgeCount > 99 ? '99+' : '$badgeCount',
                    style: const TextStyle(color: Colors.white, fontSize: 9.2, fontWeight: FontWeight.w800, height: 1.1),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _DialMicroChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color accent;
  final bool ltr;
  final VoidCallback onTap;

  const _DialMicroChip({
    required this.icon,
    required this.label,
    required this.accent,
    this.ltr = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return _TactileWrap(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
        decoration: BoxDecoration(
          color: Colors.white.withAlpha(0x0B),
          borderRadius: BorderRadius.circular(99),
          border: Border.all(color: Colors.white.withAlpha(0x18)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13.5, color: accent),
            const SizedBox(width: 5),
            ltr
                ? _NumText(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: accent, fontSize: 11, fontWeight: FontWeight.w700))
                : Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: accent, fontSize: 11, fontWeight: FontWeight.w700)),
          ],
        ),
      ),
    );
  }
}

class _VitalColumn extends StatelessWidget {
  final String label;
  final String value;
  final double ratio;
  final Color barColor;
  final String foot;
  final Color? footColor;
  final bool footLtr;
  final VoidCallback onTap;

  const _VitalColumn({
    required this.label,
    required this.value,
    required this.ratio,
    required this.barColor,
    required this.foot,
    this.footColor,
    this.footLtr = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    return Expanded(
      child: _TactileWrap(
        onTap: onTap,
        child: Column(
          children: [
            Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.muted, fontSize: 10.5)),
            const SizedBox(height: 2),
            _NumText(value, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 17.5, fontWeight: FontWeight.w600, height: 1.15)),
            const SizedBox(height: 5),
            ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: Container(
                height: 3.2,
                color: Colors.white.withAlpha(0x16),
                alignment: AlignmentDirectional.centerStart,
                child: FractionallySizedBox(
                  widthFactor: ratio.clamp(0.04, 1.0),
                  child: Container(
                    decoration: BoxDecoration(
                      color: barColor,
                      boxShadow: [BoxShadow(color: barColor.withAlpha(0x88), blurRadius: 6)],
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 4),
            footLtr
                ? _NumText(foot, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: footColor ?? pal.muted, fontSize: 10))
                : Text(foot, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: footColor ?? pal.muted, fontSize: 10, fontWeight: footColor != null ? FontWeight.w600 : FontWeight.w400)),
          ],
        ),
      ),
    );
  }
}

class _RadarOrb extends StatelessWidget {
  final AnimationController controller;
  final Color accent;
  final bool scanning;

  const _RadarOrb({required this.controller, required this.accent, required this.scanning});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: accent.withAlpha(0x12),
        border: Border.all(color: accent.withAlpha(0xBB), width: 1.2),
        boxShadow: [BoxShadow(color: accent.withAlpha(0x38), blurRadius: 14)],
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Container(
            width: 24,
            height: 24,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: accent.withAlpha(0x45), width: 0.8),
            ),
          ),
          RotationTransition(
            turns: controller,
            child: DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: SweepGradient(
                  colors: [
                    accent.withAlpha(0xC8),
                    accent.withAlpha(0x28),
                    Colors.transparent,
                    Colors.transparent,
                  ],
                  stops: const [0.0, 0.22, 0.34, 1.0],
                ),
              ),
              child: const SizedBox.expand(),
            ),
          ),
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: scanning ? Colors.white : accent,
            ),
          ),
        ],
      ),
    );
  }
}

class _SubscriberCounterCell extends StatelessWidget {
  final String value;
  final String label;
  final Color accent;
  final VoidCallback onTap;

  const _SubscriberCounterCell({
    required this.value,
    required this.label,
    required this.accent,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    return Expanded(
      child: _TactileWrap(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 4),
          child: Column(
            children: [
              _NumText(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: pal.text, fontSize: 22, fontWeight: FontWeight.w300, height: 1.15),
              ),
              const SizedBox(height: 3),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(color: pal.muted, fontSize: 10.5),
              ),
              const SizedBox(height: 5),
              Container(
                width: 18,
                height: 2.5,
                decoration: BoxDecoration(
                  color: accent.withAlpha(0xA5),
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PlatinumTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final String count;
  final bool badgeAlert;
  final Color accent;
  final Color deep;
  final VoidCallback onTap;

  const _PlatinumTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.count = '',
    this.badgeAlert = false,
    required this.accent,
    required this.deep,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    return Semantics(
      button: true,
      label: '$title${count.isNotEmpty ? ', $count' : ''}',
      child: _TactileWrap(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.fromLTRB(6, 10, 6, 8),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topRight,
              end: Alignment.bottomLeft,
              colors: [pal.cardTop, pal.cardBot],
            ),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: Colors.white.withAlpha(0x16), width: 1),
            boxShadow: const [
              BoxShadow(color: Color(0x66000000), blurRadius: 18, offset: Offset(0, 10)),
            ],
          ),
          child: Stack(
            children: [
              Center(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: Colors.white.withAlpha(0x22), width: 1),
                        gradient: RadialGradient(
                          center: const Alignment(-0.35, -0.9),
                          radius: 1.25,
                          colors: [accent.withAlpha(0x48), pal.bg.withAlpha(0xEE)],
                        ),
                        boxShadow: [
                          BoxShadow(color: deep.withAlpha(0x44), blurRadius: 14, offset: const Offset(0, 6)),
                        ],
                      ),
                      child: Icon(icon, color: accent, size: 21),
                    ),
                    const SizedBox(height: 7),
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: TextStyle(color: pal.text, fontSize: 11.6, fontWeight: FontWeight.w700, height: 1.15),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: TextStyle(color: pal.muted, fontSize: 9.8, height: 1.15),
                    ),
                  ],
                ),
              ),
              if (count.isNotEmpty)
                Positioned(
                  top: 0,
                  left: 0,
                  child: Container(
                    constraints: const BoxConstraints(maxWidth: 56),
                    padding: const EdgeInsets.symmetric(horizontal: 5.5, vertical: 2),
                    decoration: BoxDecoration(
                      color: badgeAlert ? pal.err : pal.bg.withAlpha(0xCC),
                      borderRadius: BorderRadius.circular(99),
                      border: Border.all(color: (badgeAlert ? pal.err : accent).withAlpha(0x75), width: 0.8),
                    ),
                    child: _NumText(
                      count,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: badgeAlert ? Colors.white : accent,
                        fontSize: 9,
                        fontWeight: FontWeight.w800,
                        height: 1.1,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ProActionCard extends StatelessWidget {
  final IconData icon;
  final Color accent;
  final Color deep;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  const _ProActionCard({
    required this.icon,
    required this.accent,
    required this.deep,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    return _PlatinumPanel(
      radius: 22,
      padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 14),
      onTap: onTap,
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Colors.white.withAlpha(0x22), width: 1),
              gradient: RadialGradient(
                center: const Alignment(-0.35, -0.9),
                radius: 1.25,
                colors: [accent.withAlpha(0x45), pal.bg.withAlpha(0xEE)],
              ),
              boxShadow: [BoxShadow(color: deep.withAlpha(0x3D), blurRadius: 12, offset: const Offset(0, 5))],
            ),
            child: Icon(icon, color: accent, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: pal.text, fontSize: 13.8, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 3),
                Text(
                  subtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: pal.muted, fontSize: 11.2, height: 1.3),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          Icon(Icons.chevron_left_rounded, color: pal.muted, size: 20),
        ],
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool active;
  final Color accent;
  final VoidCallback onTap;

  const _NavItem({
    required this.icon,
    required this.label,
    this.active = false,
    required this.accent,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final col = active ? accent : pal.muted;
    return Expanded(
      child: _TactileWrap(
        onTap: onTap,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, color: col, size: 21),
            const SizedBox(height: 3),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: col, fontSize: 10, fontWeight: active ? FontWeight.w700 : FontWeight.w500),
            ),
          ],
        ),
      ),
    );
  }
}

class _SwissDialPainter extends CustomPainter {
  final double fraction;
  final Color startColor;
  final Color endColor;
  final Color tickLit;

  const _SwissDialPainter({
    required this.fraction,
    required this.startColor,
    required this.endColor,
    required this.tickLit,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2;
    final cy = size.height * 0.59;
    final r = math.min(size.width * 0.42, size.height * 0.52);
    final rect = Rect.fromCircle(center: Offset(cx, cy), radius: r);

    const startDeg = 135.0;
    const sweepDeg = 270.0;
    const startRad = startDeg * math.pi / 180.0;
    const totalRad = sweepDeg * math.pi / 180.0;

    final trackPaint = Paint()
      ..color = Colors.white.withAlpha(0x14)
      ..strokeWidth = 11
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(rect, startRad, totalRad, false, trackPaint);

    const tickCount = 50;
    for (int i = 0; i <= tickCount; i++) {
      final t = i / tickCount;
      final a = (startDeg + t * sweepDeg) * math.pi / 180.0;
      final major = i % 5 == 0;
      final rIn = r - (major ? 22.0 : 17.5);
      final rOut = r - 12.0;
      final p1 = Offset(cx + rIn * math.cos(a), cy + rIn * math.sin(a));
      final p2 = Offset(cx + rOut * math.cos(a), cy + rOut * math.sin(a));
      canvas.drawLine(
        p1,
        p2,
        Paint()
          ..color = t <= fraction ? tickLit.withAlpha(major ? 0xDD : 0x88) : Colors.white.withAlpha(major ? 0x35 : 0x1D)
          ..strokeWidth = major ? 1.8 : 1.0
          ..strokeCap = StrokeCap.round,
      );
    }

    final activeRad = math.max(0.02, fraction * totalRad);
    final grad = SweepGradient(
      startAngle: startRad,
      endAngle: startRad + totalRad,
      colors: [startColor, endColor, Colors.white],
      stops: const [0.0, 0.72, 1.0],
    );

    canvas.drawArc(
      rect,
      startRad,
      activeRad,
      false,
      Paint()
        ..shader = grad.createShader(rect)
        ..strokeWidth = 16
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 9),
    );

    canvas.drawArc(
      rect,
      startRad,
      activeRad,
      false,
      Paint()
        ..shader = grad.createShader(rect)
        ..strokeWidth = 11
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round,
    );

    final knobRad = startRad + activeRad;
    final knobCenter = Offset(cx + r * math.cos(knobRad), cy + r * math.sin(knobRad));
    canvas.drawCircle(
      knobCenter,
      11,
      Paint()
        ..color = endColor.withAlpha(0x75)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 7),
    );
    canvas.drawCircle(knobCenter, 7.5, Paint()..color = Colors.white);
    canvas.drawCircle(
      knobCenter,
      7.5,
      Paint()
        ..color = startColor
        ..strokeWidth = 2.6
        ..style = PaintingStyle.stroke,
    );
  }

  @override
  bool shouldRepaint(covariant _SwissDialPainter old) =>
      old.fraction != fraction || old.startColor != startColor || old.endColor != endColor;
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

class _IconPod extends StatelessWidget {
  final IconData icon;
  final double size;
  final double iconSize;

  const _IconPod({
    required this.icon,
    this.size = 42,
    this.iconSize = 21,
  });

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: pal.g1.withAlpha(0x1E),
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: pal.g1.withAlpha(0x36)),
      ),
      child: Icon(icon, size: iconSize, color: pal.g1),
    );
  }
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
        border: Border(top: BorderSide(color: pal.g2.withAlpha(0x75), width: 1.2)),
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
    final fg = textColor ?? (primary ? Colors.white : (danger ? pal.err : pal.g1));
    return Opacity(
      opacity: (onTap == null && !loading) ? 0.45 : 1.0,
      child: _TactileWrap(
        onTap: loading ? null : onTap,
        child: Container(
          height: 48,
          decoration: BoxDecoration(
            gradient: grad,
            color: grad == null ? pal.pill : null,
            borderRadius: BorderRadius.circular(16),
            border: grad != null ? null : Border.all(color: danger ? pal.err.withAlpha(0x88) : pal.g1.withAlpha(0x55)),
            boxShadow: grad == null
                ? null
                : [BoxShadow(color: pal.g2.withAlpha(0x48), blurRadius: 16, offset: const Offset(0, 7))],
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

/// 6. PROFILES & USER MANAGER SHEET
class _ProfilesAndUmSheet extends StatefulWidget {
  final int initialTab;

  const _ProfilesAndUmSheet({this.initialTab = 0});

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
    _tab = widget.initialTab.clamp(0, 1).toInt();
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

/// 7. ROUTER EVENTS & ALERT CENTER
class _AlertsAndLogsSheet extends StatefulWidget {
  final List<String> alerts;
  const _AlertsAndLogsSheet({required this.alerts});

  @override
  State<_AlertsAndLogsSheet> createState() => _AlertsAndLogsSheetState();
}

class _AlertsAndLogsSheetState extends State<_AlertsAndLogsSheet> {
  final _qCtrl = TextEditingController();
  bool _loading = true;
  bool _loadFailed = false;
  String _loadError = '';
  String _topic = 'all';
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
    if (_loading && _logs.isNotEmpty) return;
    setState(() {
      _loading = true;
      _loadFailed = false;
      _loadError = '';
    });
    try {
      final r = await MikroTikClient.instance.command(
        '/log/print',
        {'.proplist': 'time,topics,message'},
      );
      if (!mounted) return;
      setState(() {
        _loadFailed = !r.ok;
        _loadError = r.ok ? '' : (r.error.isNotEmpty ? r.error : 'تعذر قراءة سجل الراوتر');
        _logs = r.ok ? r.rows.reversed.take(160).toList() : [];
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadFailed = true;
        _loadError = 'تعذر تحميل السجل: $e';
        _loading = false;
        _logs = [];
      });
    }
  }

  bool _isCritical(String topics, String message) {
    final t = topics.toLowerCase();
    final m = message.toLowerCase();
    return t.contains('critical') || t.contains('error') ||
        m.contains('critical') || m.contains('failed') ||
        m.contains('failure');
  }

  bool _isWarning(String topics, String message) {
    final t = topics.toLowerCase();
    final m = message.toLowerCase();
    return _isCritical(topics, message) || t.contains('warning') ||
        m.contains('down') || m.contains('timeout') ||
        m.contains('unreachable');
  }

  bool _matchesTopic(Map<String, String> log) {
    final top = (log['topics'] ?? '').toLowerCase();
    final msg = (log['message'] ?? '').toLowerCase();
    switch (_topic) {
      case 'issues':
        return _isWarning(top, msg);
      case 'ppp':
        return top.contains('ppp') || msg.contains('pppoe') || msg.contains('ppp');
      case 'network':
        return top.contains('interface') || top.contains('firewall') ||
            top.contains('dhcp') || top.contains('wireless') ||
            msg.contains('ether') || msg.contains('link');
      case 'system':
        return top.contains('system') || top.contains('script') ||
            top.contains('account');
      default:
        return true;
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final q = _qCtrl.text.trim().toLowerCase();
    final visible = _logs.where((l) {
      if (!_matchesTopic(l)) return false;
      final top = (l['topics'] ?? '').toLowerCase();
      final msg = (l['message'] ?? '').toLowerCase();
      return q.isEmpty || '$top $msg ${l['time']}'.toLowerCase().contains(q);
    }).toList();
    final criticalCount = _logs.where((l) => _isCritical(l['topics'] ?? '', l['message'] ?? '')).length;
    final warningCount = _logs.where((l) => _isWarning(l['topics'] ?? '', l['message'] ?? '') && !_isCritical(l['topics'] ?? '', l['message'] ?? '')).length;

    return _SheetShell(
      title: 'مركز الإشعارات',
      subtitle: 'حالة الشبكة وسجل أحداث الراوتر في مكان واحد',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: pal.cardTop,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: pal.g1.withAlpha(0x35)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.notifications_active_outlined, color: pal.g1, size: 19),
                    const SizedBox(width: 8),
                    Expanded(child: Text('ملخص التنبيهات الحالية', style: TextStyle(color: pal.text, fontSize: 14, fontWeight: FontWeight.w700))),
                    Text(_loading ? 'جارٍ التحديث' : (_loadFailed ? 'تعذر التحديث' : 'آخر قراءة'), style: TextStyle(color: _loadFailed ? pal.err : pal.muted, fontSize: 10.5)),
                  ],
                ),
                const SizedBox(height: 12),
                if (widget.alerts.isEmpty)
                  Row(
                    children: [
                      Icon(Icons.check_circle_outline_rounded, color: pal.ok, size: 20),
                      const SizedBox(width: 8),
                      Expanded(child: Text('لا توجد تنبيهات نشطة من فحوصات لوحة التحكم.', style: TextStyle(color: pal.ok, fontSize: 12.5, height: 1.4))),
                    ],
                  )
                else
                  ...widget.alerts.map((a) => Padding(
                    padding: const EdgeInsets.only(bottom: 7),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.warning_amber_rounded, color: pal.warn, size: 17),
                        const SizedBox(width: 8),
                        Expanded(child: Text(a, style: TextStyle(color: pal.text, fontSize: 12.5, height: 1.4))),
                      ],
                    ),
                  )),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(child: _metric('أخطاء', '$criticalCount', pal.err)),
                    const SizedBox(width: 8),
                    Expanded(child: _metric('تحذيرات', '$warningCount', pal.warn)),
                    const SizedBox(width: 8),
                    Expanded(child: _metric('الأحداث', '${_logs.length}', pal.g1)),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(child: Text('سجل الراوتر', style: TextStyle(color: pal.text, fontSize: 15, fontWeight: FontWeight.w700))),
              TextButton.icon(
                onPressed: _loading ? null : _load,
                icon: Icon(Icons.refresh_rounded, size: 17, color: pal.g1),
                label: Text('تحديث', style: TextStyle(color: pal.g1, fontWeight: FontWeight.w700)),
              ),
            ],
          ),
          SizedBox(
            height: 38,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                _pill('الكل', 'all'),
                _pill('المشكلات', 'issues'),
                _pill('PPPoE', 'ppp'),
                _pill('الشبكة والواجهات', 'network'),
                _pill('النظام', 'system'),
              ],
            ),
          ),
          const SizedBox(height: 9),
          TextField(
            controller: _qCtrl,
            onChanged: (_) => setState(() {}),
            style: TextStyle(color: pal.text, fontSize: 13.5),
            decoration: InputDecoration(
              hintText: 'ابحث في وصف الحدث أو نوعه أو وقته…',
              prefixIcon: Icon(Icons.search_rounded, color: pal.g2),
              suffixIcon: _qCtrl.text.isEmpty ? null : IconButton(
                onPressed: () { _qCtrl.clear(); setState(() {}); },
                icon: Icon(Icons.close_rounded, color: pal.muted, size: 18),
              ),
            ),
          ),
          const SizedBox(height: 12),
          if (_loading && _logs.isEmpty)
            Padding(padding: const EdgeInsets.symmetric(vertical: 28), child: Center(child: CircularProgressIndicator(color: pal.g1)))
          else if (_loadFailed)
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(color: pal.errBg, borderRadius: BorderRadius.circular(14)),
              child: Column(
                children: [
                  Icon(Icons.cloud_off_rounded, color: pal.err, size: 25),
                  const SizedBox(height: 7),
                  Text('سجل الراوتر غير متاح', style: TextStyle(color: pal.err, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 4),
                  Text(_loadError, textAlign: TextAlign.center, style: TextStyle(color: pal.muted, fontSize: 11.5)),
                  const SizedBox(height: 8),
                  _LuxBtn(label: 'إعادة المحاولة', icon: Icons.refresh_rounded, onTap: _load),
                ],
              ),
            )
          else if (visible.isEmpty)
            Padding(
              padding: const EdgeInsets.all(22),
              child: Center(child: Text(q.isEmpty ? 'لا توجد أحداث ضمن هذا التصنيف.' : 'لا توجد نتائج تطابق البحث.', style: TextStyle(color: pal.muted, fontSize: 12.5))),
            )
          else
            ...visible.take(65).map((l) {
              final topics = l['topics'] ?? 'عام';
              final message = l['message'] ?? '—';
              final critical = _isCritical(topics, message);
              final warning = _isWarning(topics, message);
              final color = critical ? pal.err : (warning ? pal.warn : pal.g1);
              final icon = critical ? Icons.error_outline_rounded : (warning ? Icons.warning_amber_rounded : Icons.receipt_long_rounded);
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: _HairlineCard(
                  accentStripe: color,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(color: color.withAlpha(0x18), borderRadius: BorderRadius.circular(10)),
                        child: Icon(icon, color: color, size: 17),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(message, style: TextStyle(color: pal.text, fontSize: 12.5, height: 1.4, fontWeight: warning ? FontWeight.w600 : FontWeight.w500)),
                            const SizedBox(height: 6),
                            Wrap(
                              spacing: 8,
                              runSpacing: 4,
                              children: [
                                _NumText(topics, style: TextStyle(color: color, fontSize: 10.5, fontWeight: FontWeight.w700)),
                                if ((l['time'] ?? '').isNotEmpty)
                                  _NumText(l['time']!, style: TextStyle(color: pal.muted, fontSize: 10.5)),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }),
          if (!_loading && !_loadFailed && _logs.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 5, bottom: 4),
              child: Text('يعرض أحدث ${visible.length > 65 ? 65 : visible.length} حدث من أصل ${_logs.length} حدث مقروء.', textAlign: TextAlign.center, style: TextStyle(color: pal.muted, fontSize: 10.5)),
            ),
        ],
      ),
    );
  }

  Widget _metric(String label, String value, Color color) {
    final pal = NovaThemeScope.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 9),
      decoration: BoxDecoration(color: color.withAlpha(0x12), borderRadius: BorderRadius.circular(12)),
      child: Column(
        children: [
          Text(value, style: TextStyle(color: color, fontSize: 17, fontWeight: FontWeight.w800, fontFeatures: const [FontFeature.tabularFigures()])),
          const SizedBox(height: 2),
          Text(label, style: TextStyle(color: pal.muted, fontSize: 10.5, fontWeight: FontWeight.w600)),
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
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 13),
          decoration: BoxDecoration(
            gradient: on ? pal.gold : null,
            color: on ? null : pal.pill,
            borderRadius: BorderRadius.circular(12),
            border: on ? null : Border.all(color: pal.g1.withAlpha(0x22)),
          ),
          child: Center(child: Text(label, style: TextStyle(color: on ? pal.gDark : pal.muted, fontSize: 11.5, fontWeight: FontWeight.w700))),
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

/// 9. READ-ONLY WAN LINK QUALITY TEST
class _WanProbeSheet extends StatefulWidget {
  const _WanProbeSheet();

  @override
  State<_WanProbeSheet> createState() => _WanProbeSheetState();
}

class _WanProbeSheetState extends State<_WanProbeSheet> {
  List<Map<String, String>> _interfaces = [];
  String? _selectedInterface;
  bool _loading = true;
  bool _testing = false;
  String _error = '';
  int? _received;
  int? _sent;
  double? _averageMs;
  String _testedAt = '';

  @override
  void initState() {
    super.initState();
    _loadInterfaces();
  }

  Future<void> _loadInterfaces() async {
    setState(() { _loading = true; _error = ''; });
    final r = await MikroTikClient.instance.command(
      '/interface/print',
      {'.proplist': 'name,type,running,disabled'},
    );
    if (!mounted) return;
    if (!r.ok) {
      setState(() { _loading = false; _error = r.error.isNotEmpty ? r.error : 'تعذر قراءة منافذ الراوتر'; });
      return;
    }
    final rows = r.rows.where((row) {
      final type = (row['type'] ?? '').toLowerCase();
      final name = row['name'] ?? '';
      return name.isNotEmpty &&
          (type == 'ether' || type == 'sfp' || type == 'sfp-sfpplus') &&
          !isRouterTrue(row['disabled']);
    }).toList();
    setState(() {
      _interfaces = rows;
      _selectedInterface = rows.any((x) => x['name'] == _selectedInterface)
          ? _selectedInterface
          : (rows.where((x) => isRouterTrue(x['running'])).isNotEmpty
              ? rows.firstWhere((x) => isRouterTrue(x['running']))['name']
              : (rows.isNotEmpty ? rows.first['name'] : null));
      _loading = false;
      if (rows.isEmpty) _error = 'لم يتم العثور على منافذ Ethernet أو SFP قابلة للاختبار.';
    });
  }

  Future<void> _runProbe() async {
    final iface = _selectedInterface;
    if (iface == null || iface.isEmpty || _testing) return;
    setState(() {
      _testing = true;
      _error = '';
      _received = null;
      _sent = null;
      _averageMs = null;
      _testedAt = '';
    });
    try {
      final r = await MikroTikClient.instance.command(
        '/ping',
        {'address': '1.1.1.1', 'interface': iface, 'count': '5', 'interval': '300ms'},
        const Duration(seconds: 12),
      );
      if (!mounted) return;
      if (!r.ok) {
        setState(() {
          _testing = false;
          _error = r.error.isNotEmpty ? r.error : 'تعذر تنفيذ اختبار الاتصال عبر $iface';
        });
        return;
      }
      var sent = 5;
      var received = 0;
      final times = <double>[];
      for (final row in r.rows) {
        if (row['sent'] != null) sent = parseIntVal(row['sent']);
        if (row['received'] != null) received = parseIntVal(row['received']);
        final raw = row['time'] ?? row['avg-rtt'] ?? row['avg-time'];
        if (raw != null && (row['status'] ?? '').trim().isEmpty) {
          final ms = parsePingMs(raw);
          if (ms != null) times.add(ms);
        }
      }
      final avg = times.isEmpty ? null : times.reduce((a, b) => a + b) / times.length;
      setState(() {
        _sent = sent;
        _received = received;
        _averageMs = avg;
        _testedAt = DateTime.now().toString().substring(11, 16);
        _testing = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() { _testing = false; _error = 'فشل الاختبار: $e'; });
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    Map<String, String>? selected;
    for (final row in _interfaces) {
      if (row['name'] == _selectedInterface) {
        selected = row;
        break;
      }
    }
    final running = selected != null && isRouterTrue(selected['running']);
    final hasResult = _sent != null && _received != null;
    final loss = hasResult && _sent! > 0 ? ((_sent! - _received!) * 100 / _sent!) : 0.0;
    final resultColor = !hasResult ? pal.muted : (_received == 0 ? pal.err : (loss > 0 ? pal.warn : pal.ok));

    return _SheetShell(
      title: 'فاحص جودة خطوط الإنترنت',
      subtitle: 'اختبار قراءة فقط عبر المنفذ المحدد دون تغيير إعدادات الراوتر',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: pal.cardTop,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: pal.g1.withAlpha(0x32)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('اختر منفذ الخط', style: TextStyle(color: pal.text, fontSize: 13, fontWeight: FontWeight.w700)),
                const SizedBox(height: 8),
                if (_loading)
                  Center(child: Padding(padding: const EdgeInsets.all(12), child: CircularProgressIndicator(color: pal.g1)))
                else if (_interfaces.isNotEmpty)
                  DropdownButtonFormField<String>(
                    value: _selectedInterface,
                    isExpanded: true,
                    dropdownColor: pal.cardTop,
                    style: TextStyle(color: pal.text, fontSize: 13),
                    decoration: const InputDecoration(contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10)),
                    items: _interfaces.map((row) {
                      final name = row['name'] ?? '';
                      final up = isRouterTrue(row['running']);
                      return DropdownMenuItem<String>(
                        value: name,
                        child: Row(
                          children: [
                            Icon(Icons.circle, size: 8, color: up ? pal.ok : pal.err),
                            const SizedBox(width: 8),
                            Expanded(child: Text(name, overflow: TextOverflow.ellipsis)),
                            Text(up ? 'متصل على مستوى المنفذ' : 'المنفذ متوقف', style: TextStyle(color: up ? pal.ok : pal.err, fontSize: 10)),
                          ],
                        ),
                      );
                    }).toList(),
                    onChanged: _testing ? null : (value) => setState(() {
                      _selectedInterface = value;
                      _sent = null;
                      _received = null;
                      _averageMs = null;
                    }),
                  )
                else
                  Text(_error.isEmpty ? 'لا توجد منافذ متاحة.' : _error, style: TextStyle(color: pal.err, fontSize: 12)),
                if (selected != null) ...[
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Icon(Icons.info_outline_rounded, size: 15, color: pal.muted),
                      const SizedBox(width: 6),
                      Expanded(child: Text(
                        running
                            ? 'المنفذ نشط؛ هذا لا يثبت وحده توفر الإنترنت.'
                            : 'المنفذ غير نشط؛ نتيجة الاختبار قد تكون فشلاً متوقعاً.',
                        style: TextStyle(color: pal.muted, fontSize: 10.5),
                      )),
                    ],
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 12),
          _LuxBtn(
            label: 'اختبار الاتصال عبر المنفذ المحدد',
            icon: Icons.play_arrow_rounded,
            gradient: pal.gold,
            textColor: pal.gDark,
            loading: _testing,
            onTap: _selectedInterface == null || _loading ? null : _runProbe,
          ),
          if (_error.isNotEmpty && _interfaces.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(_error, style: TextStyle(color: pal.err, fontSize: 11.5)),
          ],
          if (_testing) ...[
            const SizedBox(height: 14),
            Center(child: Text('جارٍ إرسال 5 طلبات إلى 1.1.1.1 عبر $_selectedInterface…', style: TextStyle(color: pal.muted, fontSize: 11.5))),
          ],
          if (hasResult) ...[
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.all(15),
              decoration: BoxDecoration(
                color: pal.cardTop,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: resultColor.withAlpha(0x55)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Icon(_received == 0 ? Icons.signal_wifi_connected_no_internet_4_rounded : Icons.network_check_rounded, color: resultColor, size: 20),
                      const SizedBox(width: 8),
                      Expanded(child: Text(_received == 0 ? 'لم يصل رد من الوجهة' : (loss > 0 ? 'الاتصال متذبذب' : 'استجابة كاملة في هذا الاختبار'), style: TextStyle(color: resultColor, fontSize: 13, fontWeight: FontWeight.w800))),
                      Text(_testedAt, style: TextStyle(color: pal.muted, fontSize: 10.5)),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(child: _resultMetric('متوسط الاستجابة', _averageMs == null ? '—' : '${_averageMs!.toStringAsFixed(1)} ms', pal.g1)),
                      const SizedBox(width: 8),
                      Expanded(child: _resultMetric('الحزم المستلمة', '$_received / $_sent', pal.ok)),
                      const SizedBox(width: 8),
                      Expanded(child: _resultMetric('الفقد', '${loss.toStringAsFixed(0)}%', loss > 0 ? pal.warn : pal.ok)),
                    ],
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 10),
          Text('ملاحظة: الاختبار يرسل ICMP إلى 1.1.1.1 باستخدام واجهة RouterOS المحددة. قد تمنع الوجهة أو سياسات الشبكة الرد؛ لذلك النتيجة ليست قياساً لسرعة الخط ولا ضماناً لتوفر جميع الخدمات.', style: TextStyle(color: pal.muted, fontSize: 10.5, height: 1.45)),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _loading || _testing ? null : _loadInterfaces,
              icon: Icon(Icons.refresh_rounded, size: 16, color: pal.g1),
              label: Text('تحديث قائمة المنافذ', style: TextStyle(color: pal.g1, fontSize: 11)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _resultMetric(String label, String value, Color color) {
    final pal = NovaThemeScope.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 10),
      decoration: BoxDecoration(color: color.withAlpha(0x12), borderRadius: BorderRadius.circular(12)),
      child: Column(
        children: [
          Text(value, textAlign: TextAlign.center, style: TextStyle(color: color, fontSize: 13, fontWeight: FontWeight.w800, fontFeatures: const [FontFeature.tabularFigures()])),
          const SizedBox(height: 4),
          Text(label, textAlign: TextAlign.center, style: TextStyle(color: pal.muted, fontSize: 9.5)),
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
