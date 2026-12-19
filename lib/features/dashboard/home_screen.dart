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
import '../../core/utils/router_parsers.dart';
import '../auth/login_screen.dart';
import '../billing/billing_screen.dart';
import '../hotspot/hotspot_screen.dart';
import '../pppoe/pppoe_screen.dart';
import '../pppoe/proof_card_sheet.dart';
import '../towers/towers_screen.dart';

/// ============================================================================
/// NOVA APEX — HOROLOGY-GRADE OBSIDIAN COMMAND COCKPIT
/// Drop-in replacement for: lib/features/dashboard/home_screen.dart
///
/// Two Layers Deeper — Aesthetic & Real RouterOS v7 Operational Power:
///  1. Swiss Chronometer Network Health Index (0–100) + Dual-Trace Oscilloscope
///  2. Live Multi-WAN Load-Split Bar (Real-time Mbps & % share per active line)
///  3. Live Top-5 Bandwidth Hogs Radar with 1-Tap Temp Cap (4M/2M) or Kick
///  4. Ghost & Anomaly Hunter (4-table cross-audit: Speed Leaks without Queue,
///     Expired Accounts Still Online, Duplicate MAC/ARP Conflicts, Worst Flappers)
///  5. Emergency WAN Failover & PCC Switcher (1-tap Route Distance Override,
///     PCC Mangle Toggle, FastTrack Guard, WireGuard Peer Monitor)
///  6. ShamCash SMS Parser -> Auto Renew + VIP PNG Receipt, Black-Box Backup,
///     Global Instant Search, Live CLI & Frosted 4-Digit PIN Vault
/// ============================================================================

const String _kPinKey = 'nova_vault_pin_v1';
const String _kCapTag = 'NOVA_CAP:';

class _A {
  // Deep Carbon Obsidian & Liquid Champagne Gold Palette
  static const Color bg = Color(0xFF050608);
  static const Color cardTop = Color(0xFF12141B);
  static const Color cardBot = Color(0xFF08090D);
  static const Color glass = Color(0xC4090B10);
  static const Color input = Color(0xFF0B0D13);
  static const Color pill = Color(0xFF11131A);

  static const Color text = Color(0xFFF6F1E7);
  static const Color sub = Color(0xFFCFC8B8);
  static const Color muted = Color(0xFF837E72);
  static const Color dim = Color(0xFF534F47);

  static const Color g0 = Color(0xFFFFF4D2);
  static const Color g1 = Color(0xFFF3DDA0);
  static const Color g2 = Color(0xFFD1AA5A);
  static const Color g3 = Color(0xFF8F6B24);
  static const Color gDark = Color(0xFF1D1404);

  static const Color ok = Color(0xFF39C48E);
  static const Color err = Color(0xFFF06458);
  static const Color errBg = Color(0x24F06458);
  static const Color warn = Color(0xFFECA848);
  static const Color warnBg = Color(0x24ECA848);
  static const Color cyan = Color(0xFF5AA4FF);
  static const Color violet = Color(0xFF9C7BFF);

  static const LinearGradient goldGrad = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [g0, g2, g3],
    stops: [0.0, 0.52, 1.0],
  );

  static const LinearGradient okGrad = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [Color(0xFF39C48E), Color(0xFF147D55)],
  );

  static const LinearGradient errGrad = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [Color(0xFFF06458), Color(0xFFA82C23)],
  );

  static const LinearGradient hairline = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [Color(0x99F3DDA0), Color(0x0DFFFFFF), Color(0x4AD1AA5A)],
    stops: [0.0, 0.42, 1.0],
  );

  static const LinearGradient hairlineSubtle = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [Color(0x45F3DDA0), Color(0x08FFFFFF), Color(0x26D1AA5A)],
    stops: [0.0, 0.5, 1.0],
  );

  static const LinearGradient cardBg = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [cardTop, cardBot],
  );

  static const LinearGradient heroBg = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [Color(0xFF1A1710), Color(0xFF0D0F16), Color(0xFF07080C)],
    stops: [0.0, 0.46, 1.0],
  );
}

void _tapLight() {
  try {
    HapticFeedback.selectionClick();
  } catch (_) {}
}

void _tapMedium() {
  try {
    HapticFeedback.lightImpact();
  } catch (_) {}
}

void _tapHeavy() {
  try {
    HapticFeedback.mediumImpact();
  } catch (_) {}
}

class _WanLineStat {
  final String name;
  final double dlMbps;
  final double ulMbps;
  final bool running;
  const _WanLineStat(this.name, this.dlMbps, this.ulMbps, this.running);
}

class _LiveHog {
  final String username;
  final double dlMbps;
  final double ulMbps;
  const _LiveHog(this.username, this.dlMbps, this.ulMbps);
}

class _PingRes {
  final int sent;
  final int recv;
  final double avgMs;
  const _PingRes(this.sent, this.recv, this.avgMs);
}

Future<_PingRes> _pingAddr(String addr, {int count = 3, String interval = '280ms'}) async {
  final api = MikroTikClient.instance;
  var r = await api.command('/ping', {'address': addr, 'count': '$count', 'interval': interval}, const Duration(seconds: 9));
  if (!r.ok) {
    r = await api.command('/ping', {'address': addr, 'count': '$count'}, const Duration(seconds: 9));
  }
  final times = <double>[];
  int sent = count;
  int recv = 0;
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
  return _PingRes(sent > 0 ? sent : count, recv, avg);
}

String _fmtUp(String? raw) {
  final s = (raw ?? '').trim();
  if (s.isEmpty || s == '0s') return 'أقل من دقيقة';
  final w = int.tryParse(RegExp(r'(\d+)w').firstMatch(s)?.group(1) ?? '') ?? 0;
  final d = int.tryParse(RegExp(r'(\d+)d').firstMatch(s)?.group(1) ?? '') ?? 0;
  final h = int.tryParse(RegExp(r'(\d+)h').firstMatch(s)?.group(1) ?? '') ?? 0;
  final m = int.tryParse(RegExp(r'(\d+)m').firstMatch(s)?.group(1) ?? '') ?? 0;
  final days = w * 7 + d;
  if (days > 0) return '$days ي $h س';
  if (h > 0) return '$h س $m د';
  return '$m د';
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
  late final AnimationController _pulseCtrl;
  late final AnimationController _sweepCtrl;

  // Core Telemetry
  String _identity = 'Nova';
  String _board = '—';
  String _version = '—';
  String _uptime = '—';
  String _clockDisplay = '—';

  int _cpu = 0;
  int _ramPct = 0;
  int _hddPct = 0;
  int _tempC = 0;
  bool _hasTemp = false;
  int _wanPingMs = 0;
  int _wanLossPct = 0;
  bool _hasWanPing = false;

  // Subscriber & Network Counters
  int _pppActive = 0;
  int _pppTotal = 0;
  int _hsActive = 0;
  int _hsCardsTotal = 0;
  int _towersCount = 0;
  int _etherUp = 0;
  int _etherTotal = 0;
  int _neighborsCount = 0;
  int _arpConflicts = 0;
  int _fastTrackActive = 0;
  double _monthIncome = 0;

  // Live Multi-WAN & Top-5 Hogs Telemetry (1s rolling snapshot)
  double _totalDlMbps = 0;
  double _totalUlMbps = 0;
  String _pinnedWan = ''; // empty = Auto Aggregate PPPoE/WAN
  List<String> _allPhysIfaces = [];
  List<_WanLineStat> _wanLines = [];
  List<_LiveHog> _topHogs = [];
  final List<double> _dlWave = List<double>.filled(36, 0.0, growable: true);
  final List<double> _ulWave = List<double>.filled(36, 0.0, growable: true);

  Map<String, (double rx, double tx)> _prevIfBytes = {};
  DateTime? _prevSnapAt;
  int? _clkBaseSec;
  DateTime? _clkSyncedAt;
  Timer? _clockTimer;
  Timer? _liveTimer;

  // Vault PIN & UI State
  String _savedPin = '';
  bool _vaultLocked = false;
  bool _loading = false;
  bool _paused = false;
  bool _tickBusy = false;
  String _error = '';
  DateTime? _lastBackAt;

  @override
  void initState() {
    super.initState();
    _identity = widget.routerProfile.label.isNotEmpty ? widget.routerProfile.label : 'Nova';
    _pulseCtrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 2200));
    _sweepCtrl = AnimationController(vsync: this, duration: const Duration(seconds: 12));

    if (widget.enableLivePolling) {
      _pulseCtrl.repeat();
      _sweepCtrl.repeat();
      _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) => _tickClock());
      _loadPin();
      _refreshAll();
    }
  }

  @override
  void dispose() {
    _stopLive();
    _clockTimer?.cancel();
    _pulseCtrl.dispose();
    _sweepCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadPin() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final p = (sp.getString(_kPinKey) ?? '').trim();
      if (mounted && p.length == 4) {
        setState(() {
          _savedPin = p;
          _vaultLocked = true;
        });
      }
    } catch (_) {}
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
    final s = (_clkBaseSec! + DateTime.now().difference(_clkSyncedAt!).inSeconds) % 86400;
    final hh = (s ~/ 3600).toString().padLeft(2, '0');
    final mm = ((s % 3600) ~/ 60).toString().padLeft(2, '0');
    final ss = (s % 60).toString().padLeft(2, '0');
    final next = '$hh:$mm:$ss';
    if (next != _clockDisplay) setState(() => _clockDisplay = next);
  }

  int _computeHealthScore() {
    int score = 100;
    if (_cpu > 85) {
      score -= 28;
    } else if (_cpu > 65) {
      score -= 14;
    } else if (_cpu > 45) {
      score -= 5;
    }
    if (_ramPct > 85) score -= 12;
    if (_hddPct > 90) score -= 10;
    if (_hasTemp && _tempC > 72) {
      score -= 18;
    } else if (_hasTemp && _tempC > 62) {
      score -= 7;
    }
    if (_hasWanPing) {
      if (_wanLossPct >= 50) {
        score -= 32;
      } else if (_wanLossPct > 0) {
        score -= 15;
      }
      if (_wanPingMs > 120) {
        score -= 12;
      } else if (_wanPingMs > 75) {
        score -= 5;
      }
    }
    if (_arpConflicts > 0) score -= math.min(12, _arpConflicts * 4);
    return score.clamp(12, 100);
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
      final ifRes = await api.command('/interface/print', {'.proplist': 'name,type,running,disabled,rx-byte,tx-byte'});
      final nbrRes = await api.command('/ip/neighbor/print', {'.proplist': '.id'});
      final arpRes = await api.command('/ip/arp/print', {'.proplist': 'address,mac-address'});
      final fwRes = await api.command('/ip/firewall/filter/print', {'.proplist': 'action,disabled'});

      // Quick WAN ping + local billing/towers summary
      final p = await _pingAddr('8.8.8.8', count: 2, interval: '250ms');
      final ym = fmtDateIso(DateTime.now()).substring(0, 7);
      final pays = await NovaDb.instance.getPayments(limit: 400);
      final monthSum = pays.where((x) => x.createdAt.startsWith(ym)).fold<double>(0, (s, x) => s + x.amount);
      final towers = await NovaDb.instance.getCustomTowers();

      if (!mounted) return;

      final idName = idRes.rows.isNotEmpty ? (idRes.rows.first['name'] ?? '') : '';
      final r = resRes.rows.isNotEmpty ? resRes.rows.first : const <String, String>{};
      final totMem = parseNum(r['total-memory']);
      final freeMem = parseNum(r['free-memory']);
      final ramPct = totMem > 0 ? (((totMem - freeMem) / totMem) * 100).round().clamp(0, 100) : 0;
      final totHdd = parseNum(r['total-hdd-space']);
      final freeHdd = parseNum(r['free-hdd-space']);
      final hddPct = totHdd > 0 ? (((totHdd - freeHdd) / totHdd) * 100).round().clamp(0, 100) : 0;

      int tempVal = 0;
      bool foundTemp = false;
      for (final h in hlRes.rows) {
        final n = (h['name'] ?? '').toLowerCase();
        final v = (h['value'] ?? '').trim();
        if (n.contains('temp') && v.isNotEmpty && !foundTemp) {
          tempVal = parseIntVal(v);
          foundTemp = true;
        }
        if ((h['temperature'] ?? '').isNotEmpty && !foundTemp) {
          tempVal = parseIntVal(h['temperature']);
          foundTemp = true;
        }
      }

      if (clkRes.ok && clkRes.rows.isNotEmpty) {
        final tStr = (clkRes.rows.first['time'] ?? '').trim();
        final tp = tStr.split(':');
        if (tp.length == 3) {
          _clkBaseSec = (int.tryParse(tp[0]) ?? 0) * 3600 + (int.tryParse(tp[1]) ?? 0) * 60 + (int.tryParse(tp[2]) ?? 0);
          _clkSyncedAt = DateTime.now();
          _clockDisplay = tStr;
        }
      }

      int ethUp = 0;
      int ethTot = 0;
      final physNames = <String>[];
      final snap = <String, (double, double)>{};
      for (final row in ifRes.rows) {
        final name = row['name'] ?? '';
        final type = (row['type'] ?? '').toLowerCase();
        if (name.isEmpty) continue;
        snap[name] = (parseNum(row['rx-byte']), parseNum(row['tx-byte']));
        if (name.startsWith('<pppoe-')) continue;
        if (type == 'ether' || type == 'sfp' || type == 'sfp-sfpplus' || type == 'vlan') {
          physNames.add(name);
          if (type != 'vlan') {
            ethTot++;
            if (isRouterTrue(row['running'])) ethUp++;
          }
        }
      }
      _prevIfBytes = snap;
      _prevSnapAt = DateTime.now();

      int conflicts = 0;
      if (arpRes.ok) {
        final mMap = <String, Set<String>>{};
        for (final row in arpRes.rows) {
          final mac = (row['mac-address'] ?? '').trim().toUpperCase();
          final ip = (row['address'] ?? '').trim();
          if (mac.isNotEmpty && ip.isNotEmpty) mMap.putIfAbsent(mac, () => <String>{}).add(ip);
        }
        conflicts = mMap.values.where((s) => s.length >= 2).length;
      }

      final ftActive = fwRes.ok
          ? fwRes.rows.where((x) => (x['action'] ?? '') == 'fasttrack-connection' && !isRouterTrue(x['disabled'])).length
          : 0;

      final pppSecCnt = pppSecRes.ok
          ? pppSecRes.rows.where((s) {
              final svc = (s['service'] ?? 'any').toLowerCase();
              return svc.isEmpty || svc == 'any' || svc == 'pppoe';
            }).length
          : _pppTotal;
      final hsCards = hsUsrRes.ok
          ? hsUsrRes.rows.where((u) => !isRouterTrue(u['dynamic']) && !isRouterTrue(u['default'])).length
          : _hsCardsTotal;

      final lossPct = p.sent > 0 ? (((p.sent - p.recv) / p.sent) * 100).round().clamp(0, 100) : 100;

      setState(() {
        _identity = idName.isNotEmpty ? idName : widget.routerProfile.label;
        _board = (r['board-name'] ?? '').isNotEmpty ? r['board-name']! : '—';
        _version = (r['version'] ?? '').split(' ').take(2).join(' ').trim();
        _uptime = _fmtUp(r['uptime']);
        _cpu = parseIntVal(r['cpu-load']).clamp(0, 100);
        _ramPct = ramPct;
        _hddPct = hddPct;
        _tempC = tempVal;
        _hasTemp = foundTemp;
        _wanPingMs = p.recv > 0 ? p.avgMs.round() : 0;
        _wanLossPct = lossPct;
        _hasWanPing = true;
        _pppActive = pppActRes.ok ? pppActRes.rows.length : _pppActive;
        _pppTotal = pppSecCnt;
        _hsActive = hsActRes.ok ? hsActRes.rows.length : _hsActive;
        _hsCardsTotal = hsCards;
        _towersCount = towers.length;
        _etherUp = ethUp;
        _etherTotal = ethTot;
        _neighborsCount = nbrRes.ok ? nbrRes.rows.length : _neighborsCount;
        _arpConflicts = conflicts;
        _fastTrackActive = ftActive;
        _monthIncome = monthSum;
        _allPhysIfaces = physNames;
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

        double pppDlBps = 0;
        double pppUlBps = 0;
        double pinDlBps = 0;
        double pinUlBps = 0;
        bool foundPin = false;
        int activePpp = 0;

        final nextSnap = <String, (double, double)>{};
        final hogs = <_LiveHog>[];
        final physLines = <_WanLineStat>[];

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
              // On PPPoE dynamic interface: TX is subscriber download, RX is subscriber upload
              final dBps = ((tx >= prev.$2 ? tx - prev.$2 : 0.0) * 8.0) / dt;
              final uBps = ((rx >= prev.$1 ? rx - prev.$1 : 0.0) * 8.0) / dt;
              pppDlBps += dBps;
              pppUlBps += uBps;
              if (dBps > 50000) {
                hogs.add(_LiveHog(name.substring(7, name.length - 1), dBps / 1e6, uBps / 1e6));
              }
            }
            continue;
          }

          if (type == 'ether' || type == 'sfp' || type == 'sfp-sfpplus' || type == 'vlan') {
            double rBps = 0;
            double tBps = 0;
            if (prev != null) {
              rBps = ((rx >= prev.$1 ? rx - prev.$1 : 0.0) * 8.0) / dt;
              tBps = ((tx >= prev.$2 ? tx - prev.$2 : 0.0) * 8.0) / dt;
            }
            final running = isRouterTrue(row['running']);
            if (running && (rBps > 150000 || name == _pinnedWan)) {
              physLines.add(_WanLineStat(name, rBps / 1e6, tBps / 1e6, running));
            }
            if (_pinnedWan.isNotEmpty && name == _pinnedWan) {
              foundPin = true;
              pinDlBps = rBps;
              pinUlBps = tBps;
            }
          }
        }

        hogs.sort((a, b) => b.dlMbps.compareTo(a.dlMbps));
        physLines.sort((a, b) => b.dlMbps.compareTo(a.dlMbps));

        final heroDlM = (foundPin ? pinDlBps : (pppDlBps > 0 ? pppDlBps : (physLines.isNotEmpty ? physLines.first.dlMbps * 1e6 : 0.0))) / 1e6;
        final heroUlM = (foundPin ? pinUlBps : (pppUlBps > 0 ? pppUlBps : (physLines.isNotEmpty ? physLines.first.ulMbps * 1e6 : 0.0))) / 1e6;

        _prevIfBytes = nextSnap;
        _prevSnapAt = now;

        final r = resRes.ok && resRes.rows.isNotEmpty ? resRes.rows.first : null;
        setState(() {
          _totalDlMbps = heroDlM;
          _totalUlMbps = heroUlM;
          _wanLines = physLines.take(4).toList();
          _topHogs = hogs.take(5).toList();
          if (activePpp > 0) _pppActive = activePpp;
          _dlWave.add(heroDlM);
          if (_dlWave.length > 36) _dlWave.removeAt(0);
          _ulWave.add(heroUlM);
          if (_ulWave.length > 36) _ulWave.removeAt(0);
          if (r != null) {
            _cpu = parseIntVal(r['cpu-load']).clamp(0, 100);
            _uptime = _fmtUp(r['uptime']);
            final tm = parseNum(r['total-memory']);
            final fm = parseNum(r['free-memory']);
            if (tm > 0) _ramPct = (((tm - fm) / tm) * 100).round().clamp(0, 100);
          }
        });
      }
    } catch (_) {
      // keep 1s telemetry loop resilient
    } finally {
      _tickBusy = false;
      if (mounted && !_paused) {
        _liveTimer = Timer(const Duration(milliseconds: 1000), _liveTick);
      }
    }
  }

  Future<void> _openRoute(Widget screen) async {
    _tapLight();
    _paused = true;
    _stopLive();
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => screen));
    if (!mounted) return;
    _paused = false;
    _refreshAll();
  }

  Future<void> _openSheet(Widget sheet) async {
    _tapLight();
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

  void _pickHeroSource() {
    _openSheet(_Sheet(
      title: 'مصدر قراءة الرادار الرئيسي',
      subtitle: 'اختر «الكل (PPPoE)» لقياس سحب الشبكة كاملاً أو ثبّت منفذ WAN محدداً',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Btn(
            label: 'إجمالي الشبكة الحي (تلقائي)',
            primary: _pinnedWan.isEmpty,
            onTap: () {
              setState(() {
                _pinnedWan = '';
                _dlWave.fillRange(0, _dlWave.length, 0);
                _ulWave.fillRange(0, _ulWave.length, 0);
              });
              Navigator.of(context).pop();
            },
          ),
          const SizedBox(height: 8),
          ..._allPhysIfaces.take(14).map((name) => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: _Btn(
                  label: name,
                  ltr: true,
                  primary: _pinnedWan == name,
                  onTap: () {
                    setState(() {
                      _pinnedWan = name;
                      _dlWave.fillRange(0, _dlWave.length, 0);
                      _ulWave.fillRange(0, _ulWave.length, 0);
                    });
                    Navigator.of(context).pop();
                  },
                ),
              )),
        ],
      ),
    ));
  }

  void _openPinVaultConfig() {
    final ctrl = TextEditingController();
    _openSheet(_Sheet(
      title: 'خزنة القفل برمز PIN',
      subtitle: _savedPin.length == 4 ? 'القفل مفعّل لحماية الراوتر' : 'أدخل 4 أرقام لتفعيل القفل الفوري',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_savedPin.length == 4) ...[
            _Btn(
              label: 'قفل التطبيق الآن',
              icon: Icons.lock_rounded,
              primary: true,
              onTap: () {
                Navigator.of(context).pop();
                _tapHeavy();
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
              style: const TextStyle(color: _A.text, fontSize: 18, letterSpacing: 6),
              decoration: const InputDecoration(labelText: 'رمز PIN (4 أرقام)', counterText: ''),
            ),
          ),
          const SizedBox(height: 10),
          _Btn(
            label: _savedPin.length == 4 ? 'تغيير الرمز' : 'تفعيل قفل الخزنة',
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
                showNovaToast(context, 'تم تفعيل قفل الخزنة 🔒');
              }
            },
          ),
          if (_savedPin.length == 4) ...[
            const SizedBox(height: 8),
            _Btn(
              label: 'إلغاء القفل',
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
                  showNovaToast(context, 'تم إلغاء قفل الخزنة 🔓');
                }
              },
            ),
          ],
        ],
      ),
    ));
  }

  void _switchRouter() {
    _tapMedium();
    _stopLive();
    MikroTikClient.instance.disconnect();
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => const LoginScreen(autoConnect: false)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final score = _computeHealthScore();
    final scoreColor = score >= 85 ? _A.g1 : (score >= 65 ? _A.warn : _A.err);
    final scoreLabel = score >= 85 ? 'مثالي' : (score >= 65 ? 'تحت المراقبة' : 'يحتاج تدخّل');

    // Compute Multi-WAN share total
    final wanSum = _wanLines.fold<double>(0.0, (s, w) => s + w.dlMbps);
    const wanPalette = [_A.g1, _A.cyan, _A.ok, _A.violet];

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
        backgroundColor: _A.bg,
        body: Stack(
          fit: StackFit.expand,
          children: [
            _ApexBackdrop(
              child: SafeArea(
                child: Column(
                  children: [
                    // =======================================================
                    // 1. ULTRA-SLIM FROSTED EXECUTIVE HEADER
                    // =======================================================
                    ClipRect(
                      child: BackdropFilter(
                        filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                        child: Container(
                          padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                          decoration: const BoxDecoration(
                            color: _A.glass,
                            border: Border(bottom: BorderSide(color: Color(0x28D1AA5A), width: 0.9)),
                          ),
                          child: Row(
                            children: [
                              _TopBtn(
                                icon: Icons.grid_view_rounded,
                                gold: true,
                                onTap: _loading ? null : () {
                                  _tapLight();
                                  _refreshAll();
                                },
                              ),
                              const SizedBox(width: 11),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    _Num(
                                      _identity,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(color: _A.text, fontSize: 17.5, fontWeight: FontWeight.w600, height: 1.1),
                                    ),
                                    const SizedBox(height: 2),
                                    Row(
                                      children: [
                                        AnimatedBuilder(
                                          animation: _pulseCtrl,
                                          builder: (_, __) => Container(
                                            width: 6.5,
                                            height: 6.5,
                                            decoration: BoxDecoration(
                                              color: _error.isEmpty ? _A.ok : _A.err,
                                              shape: BoxShape.circle,
                                              boxShadow: [
                                                BoxShadow(
                                                  color: (_error.isEmpty ? _A.ok : _A.err).withAlpha(150),
                                                  blurRadius: 4 + (_pulseCtrl.value * 4),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 6),
                                        Expanded(
                                          child: _Num(
                                            '$_board${_version.isNotEmpty && _version != '—' ? ' • $_version' : ''}',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(color: _A.muted, fontSize: 10.5, fontWeight: FontWeight.w500),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                              _TopBtn(icon: Icons.search_rounded, onTap: () => _openSheet(const _OmniSearchSheet())),
                              const SizedBox(width: 6),
                              _TopBtn(
                                icon: _savedPin.length == 4 ? Icons.lock_rounded : Icons.lock_open_rounded,
                                onTap: _openPinVaultConfig,
                              ),
                              const SizedBox(width: 6),
                              _TopBtn(icon: Icons.logout_rounded, onTap: _switchRouter),
                            ],
                          ),
                        ),
                      ),
                    ),

                    // =======================================================
                    // 2. MAIN PRECISION COCKPIT SCROLL
                    // =======================================================
                    Expanded(
                      child: RefreshIndicator(
                        color: _A.g1,
                        backgroundColor: _A.cardTop,
                        onRefresh: _refreshAll,
                        child: SingleChildScrollView(
                          physics: const AlwaysScrollableScrollPhysics(),
                          padding: const EdgeInsets.fromLTRB(14, 12, 14, 34),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (_error.isNotEmpty) ...[
                                Container(
                                  margin: const EdgeInsets.only(bottom: 12),
                                  padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
                                  decoration: BoxDecoration(color: _A.errBg, borderRadius: BorderRadius.circular(16)),
                                  child: Row(
                                    children: [
                                      const Icon(Icons.warning_amber_rounded, color: _A.err, size: 18),
                                      const SizedBox(width: 8),
                                      Expanded(child: Text(_error, style: const TextStyle(color: _A.err, fontSize: 12))),
                                      TextButton(
                                        onPressed: _refreshAll,
                                        child: const Text('إعادة', style: TextStyle(color: _A.g1, fontWeight: FontWeight.w700)),
                                      ),
                                    ],
                                  ),
                                ),
                              ],

                              // =============================================
                              // A. HERO TELEMETRY COCKPIT (Chronometer + Dual Oscilloscope + Multi-WAN Balance)
                              // =============================================
                              _FrameCard(
                                radius: 26,
                                gradient: _A.heroBg,
                                padding: const EdgeInsets.fromLTRB(16, 15, 16, 14),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: [
                                    // Top Row: Throughput & Source Selector (Right) + Chronometer Health Dial (Left)
                                    Row(
                                      crossAxisAlignment: CrossAxisAlignment.center,
                                      children: [
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              GestureDetector(
                                                onTap: _pickHeroSource,
                                                child: Container(
                                                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
                                                  decoration: BoxDecoration(
                                                    color: const Color(0x1AF3DDA0),
                                                    borderRadius: BorderRadius.circular(99),
                                                    border: Border.all(color: const Color(0x38F3DDA0)),
                                                  ),
                                                  child: Row(
                                                    mainAxisSize: MainAxisSize.min,
                                                    children: [
                                                      const Icon(Icons.bolt_rounded, color: _A.g1, size: 13),
                                                      const SizedBox(width: 3),
                                                      Flexible(
                                                        child: Text(
                                                          _pinnedWan.isEmpty ? 'النبض الحي • الشبكة' : 'المنفذ • $_pinnedWan',
                                                          maxLines: 1,
                                                          overflow: TextOverflow.ellipsis,
                                                          style: const TextStyle(color: _A.g1, fontSize: 10.5, fontWeight: FontWeight.w600),
                                                        ),
                                                      ),
                                                      const SizedBox(width: 2),
                                                      const Icon(Icons.keyboard_arrow_down_rounded, color: _A.g2, size: 14),
                                                    ],
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(height: 8),
                                              Directionality(
                                                textDirection: TextDirection.ltr,
                                                child: FittedBox(
                                                  fit: BoxFit.scaleDown,
                                                  alignment: Alignment.centerLeft,
                                                  child: Row(
                                                    mainAxisSize: MainAxisSize.min,
                                                    crossAxisAlignment: CrossAxisAlignment.baseline,
                                                    textBaseline: TextBaseline.alphabetic,
                                                    children: [
                                                      _Num(
                                                        _totalDlMbps.toStringAsFixed(1),
                                                        style: const TextStyle(
                                                          color: _A.text,
                                                          fontSize: 42,
                                                          fontWeight: FontWeight.w200,
                                                          height: 1.0,
                                                          letterSpacing: -1.5,
                                                        ),
                                                      ),
                                                      const SizedBox(width: 5),
                                                      const _Num('Mbps', style: TextStyle(color: _A.g2, fontSize: 13, fontWeight: FontWeight.w600)),
                                                    ],
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(height: 5),
                                              Directionality(
                                                textDirection: TextDirection.ltr,
                                                child: Row(
                                                  children: [
                                                    const Icon(Icons.north_rounded, color: _A.cyan, size: 13),
                                                    const SizedBox(width: 2),
                                                    _Num('${_totalUlMbps.toStringAsFixed(1)} Mbps', style: const TextStyle(color: _A.cyan, fontSize: 12, fontWeight: FontWeight.w600)),
                                                    const SizedBox(width: 10),
                                                    Flexible(
                                                      child: _Num(_clockDisplay, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: _A.dim, fontSize: 11)),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),

                                        // Swiss Chronometer Health Dial (tap runs Ghost & Anomaly Hunter!)
                                        _Press(
                                          onTap: () => _openSheet(const _GhostHunterSheet()),
                                          child: SizedBox(
                                            width: 86,
                                            height: 86,
                                            child: Stack(
                                              alignment: Alignment.center,
                                              children: [
                                                AnimatedBuilder(
                                                  animation: _sweepCtrl,
                                                  builder: (_, __) => CustomPaint(
                                                    size: const Size(86, 86),
                                                    painter: _ChronoArcPainter(
                                                      score: score / 100.0,
                                                      color: scoreColor,
                                                      sweepPhase: _sweepCtrl.value,
                                                    ),
                                                  ),
                                                ),
                                                Column(
                                                  mainAxisSize: MainAxisSize.min,
                                                  children: [
                                                    _Num('$score', style: TextStyle(color: scoreColor, fontSize: 23, fontWeight: FontWeight.w300, height: 1.0)),
                                                    const SizedBox(height: 2),
                                                    Text(scoreLabel, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: _A.muted, fontSize: 9, fontWeight: FontWeight.w600, height: 1.2)),
                                                  ],
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),

                                    const SizedBox(height: 12),

                                    // Dual-Trace Live Oscilloscope (Gold DL + Sapphire UL)
                                    SizedBox(
                                      height: 76,
                                      child: CustomPaint(
                                        painter: _OscilloscopePainter(_dlWave, _ulWave),
                                        size: const Size(double.infinity, 76),
                                      ),
                                    ),

                                    // Live Multi-WAN Load-Split Bar (auto-appears whenever >= 1 active WAN line has traffic)
                                    if (_wanLines.isNotEmpty && wanSum > 0.1) ...[
                                      const SizedBox(height: 12),
                                      Row(
                                        children: [
                                          const Text('توزيع الخطوط الحي', style: TextStyle(color: _A.muted, fontSize: 10.5, fontWeight: FontWeight.w600)),
                                          const Spacer(),
                                          GestureDetector(
                                            onTap: () => _openSheet(const _WanFailoverSheet()),
                                            child: const Text('تحكّم الطوارئ ←', style: TextStyle(color: _A.g1, fontSize: 10.5, fontWeight: FontWeight.w600)),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 6),
                                      ClipRRect(
                                        borderRadius: BorderRadius.circular(99),
                                        child: SizedBox(
                                          height: 7,
                                          child: Row(
                                            children: List.generate(_wanLines.length, (i) {
                                              final flexVal = math.max(1, ((_wanLines[i].dlMbps / wanSum) * 100).round());
                                              return Expanded(
                                                flex: flexVal,
                                                child: Container(
                                                  margin: EdgeInsets.only(left: i == _wanLines.length - 1 ? 0 : 2),
                                                  color: wanPalette[i % wanPalette.length],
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
                                        children: List.generate(_wanLines.length, (i) {
                                          final w = _wanLines[i];
                                          final col = wanPalette[i % wanPalette.length];
                                          final pct = wanSum > 0 ? ((w.dlMbps / wanSum) * 100).round() : 0;
                                          return GestureDetector(
                                            onTap: () => setState(() => _pinnedWan = _pinnedWan == w.name ? '' : w.name),
                                            child: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Container(width: 6, height: 6, decoration: BoxDecoration(color: col, shape: BoxShape.circle)),
                                                const SizedBox(width: 4),
                                                _Num(
                                                  '${w.name} ${w.dlMbps.toStringAsFixed(1)}M ($pct%)',
                                                  style: TextStyle(
                                                    color: _pinnedWan == w.name ? _A.g0 : _A.sub,
                                                    fontSize: 10.5,
                                                    fontWeight: _pinnedWan == w.name ? FontWeight.w700 : FontWeight.w500,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          );
                                        }),
                                      ),
                                    ],

                                    const SizedBox(height: 12),
                                    const Divider(color: Color(0x16F3DDA0), height: 1),
                                    const SizedBox(height: 10),

                                    // Micro-Telemetry Ribbon (CPU | RAM | Temp | Ping | Uptime)
                                    Row(
                                      children: [
                                        Expanded(child: _MicroStat('CPU', '$_cpu%', _cpu > 75 ? _A.err : _A.g1)),
                                        _vDiv(),
                                        Expanded(child: _MicroStat('RAM', '$_ramPct%', _A.cyan)),
                                        _vDiv(),
                                        Expanded(child: _MicroStat('الحرارة', _hasTemp ? '$_tempC°' : '—', _tempC > 65 ? _A.warn : _A.text)),
                                        _vDiv(),
                                        Expanded(
                                          child: _MicroStat(
                                            '8.8.8.8',
                                            _hasWanPing ? (_wanLossPct == 100 ? 'فشل' : '${_wanPingMs}ms') : '—',
                                            _wanLossPct > 0 ? _A.err : _A.ok,
                                          ),
                                        ),
                                        _vDiv(),
                                        Expanded(child: _MicroStat('التشغيل', _uptime, _A.sub, ltr: false)),
                                      ],
                                    ),
                                  ],
                                ),
                              ),

                              const SizedBox(height: 12),

                              // =============================================
                              // B. "المجنون المنطقي" — LIVE TOP BANDWIDTH HOGS RADAR
                              // =============================================
                              _FrameCard(
                                radius: 22,
                                padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: [
                                    Row(
                                      children: [
                                        const Icon(Icons.radar_rounded, color: _A.g1, size: 17),
                                        const SizedBox(width: 7),
                                        const Expanded(
                                          child: Text(
                                            'رادار أعلى الساحبين الآن (مباشر)',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(color: _A.g1, fontSize: 13, fontWeight: FontWeight.w600),
                                          ),
                                        ),
                                        const SizedBox(width: 6),
                                        GestureDetector(
                                          onTap: () => _openSheet(const _GhostHunterSheet()),
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
                                            decoration: BoxDecoration(
                                              color: _arpConflicts > 0 || _fastTrackActive > 0 ? _A.warnBg : const Color(0x18F3DDA0),
                                              borderRadius: BorderRadius.circular(99),
                                            ),
                                            child: Text(
                                              'صائد الأشباح ←',
                                              style: TextStyle(
                                                color: _arpConflicts > 0 || _fastTrackActive > 0 ? _A.warn : _A.g1,
                                                fontSize: 10.5,
                                                fontWeight: FontWeight.w700,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 10),
                                    if (_topHogs.isEmpty)
                                      const Padding(
                                        padding: EdgeInsets.symmetric(vertical: 8),
                                        child: Text(
                                          'بانتظار قراءة السحب الحي لحسابات البرودباند…',
                                          style: TextStyle(color: _A.muted, fontSize: 12),
                                        ),
                                      )
                                    else
                                      ..._topHogs.take(3).map((h) {
                                        final maxM = math.max(4.0, _topHogs.first.dlMbps);
                                        final pct = (h.dlMbps / maxM).clamp(0.12, 1.0);
                                        return Padding(
                                          padding: const EdgeInsets.only(bottom: 7),
                                          child: GestureDetector(
                                            onTap: () => _openSheet(_QuickThrottleSheet(hog: h)),
                                            child: Row(
                                              children: [
                                                SizedBox(
                                                  width: 82,
                                                  child: _Num(
                                                    h.username,
                                                    maxLines: 1,
                                                    overflow: TextOverflow.ellipsis,
                                                    style: const TextStyle(color: _A.text, fontSize: 12.5, fontWeight: FontWeight.w600),
                                                  ),
                                                ),
                                                const SizedBox(width: 8),
                                                Expanded(
                                                  child: ClipRRect(
                                                    borderRadius: BorderRadius.circular(99),
                                                    child: Container(
                                                      height: 6,
                                                      color: const Color(0x14FFFFFF),
                                                      alignment: AlignmentDirectional.centerStart,
                                                      child: FractionallySizedBox(
                                                        widthFactor: pct,
                                                        child: Container(
                                                          decoration: BoxDecoration(
                                                            gradient: h.dlMbps >= 10
                                                                ? _A.errGrad
                                                                : const LinearGradient(colors: [_A.g3, _A.g1]),
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                                const SizedBox(width: 8),
                                                SizedBox(
                                                  width: 58,
                                                  child: _Num(
                                                    '${h.dlMbps.toStringAsFixed(1)} M',
                                                    textAlign: TextAlign.end,
                                                    style: TextStyle(
                                                      color: h.dlMbps >= 10 ? _A.err : _A.g1,
                                                      fontSize: 12,
                                                      fontWeight: FontWeight.w700,
                                                    ),
                                                  ),
                                                ),
                                                const SizedBox(width: 6),
                                                Container(
                                                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                                                  decoration: BoxDecoration(color: const Color(0x1AF3DDA0), borderRadius: BorderRadius.circular(8)),
                                                  child: const Text('فرملة', style: TextStyle(color: _A.g1, fontSize: 10, fontWeight: FontWeight.w700)),
                                                ),
                                              ],
                                            ),
                                          ),
                                        );
                                      }),
                                  ],
                                ),
                              ),

                              const SizedBox(height: 14),

                              // =============================================
                              // C. TACTICAL WEAPONS RIBBON (5 Deep-Control Engines)
                              // =============================================
                              SizedBox(
                                height: 104,
                                child: ListView(
                                  scrollDirection: Axis.horizontal,
                                  children: [
                                    _WeaponChip(
                                      icon: Icons.alt_route_rounded,
                                      title: 'طوارئ الخطوط',
                                      sub: 'Failover / PCC',
                                      accent: _A.g1,
                                      onTap: () => _openSheet(const _WanFailoverSheet()),
                                    ),
                                    _WeaponChip(
                                      icon: Icons.troubleshoot_rounded,
                                      title: 'صائد الأشباح',
                                      sub: 'تسريب / منتهي',
                                      accent: _A.err,
                                      onTap: () => _openSheet(const _GhostHunterSheet()),
                                    ),
                                    _WeaponChip(
                                      icon: Icons.bolt_rounded,
                                      title: 'شام كاش',
                                      sub: 'حوالة ← وصل',
                                      accent: _A.ok,
                                      onTap: () => _openSheet(const _ShamCashSheet()),
                                    ),
                                    _WeaponChip(
                                      icon: Icons.sensors_rounded,
                                      title: 'قطع البث',
                                      sub: '$_neighborsCount جهاز',
                                      accent: _A.cyan,
                                      onTap: () => _openSheet(const _NeighborsSheet()),
                                    ),
                                    _WeaponChip(
                                      icon: Icons.history_rounded,
                                      title: 'الصندوق الأسود',
                                      sub: 'نسخ / استعادة',
                                      accent: _A.violet,
                                      onTap: () => _openSheet(const _BlackBoxSheet()),
                                    ),
                                    _WeaponChip(
                                      icon: Icons.terminal_rounded,
                                      title: 'الطرفية CLI',
                                      sub: 'أوامر 8728',
                                      accent: _A.g2,
                                      onTap: () => _openSheet(const _CliSheet()),
                                    ),
                                  ],
                                ),
                              ),

                              const SizedBox(height: 14),

                              // =============================================
                              // D. EXECUTIVE 2x2 CORE MODULES (Clean, High-Contrast)
                              // =============================================
                              _corePair(
                                _CoreModuleTile(
                                  title: 'البرودباند',
                                  metric: '$_pppActive',
                                  caption: 'متصل من أصل $_pppTotal',
                                  icon: Icons.router_rounded,
                                  accent: _A.ok,
                                  onTap: () => _openRoute(const PppoeScreen()),
                                ),
                                _CoreModuleTile(
                                  title: 'الهوتسبوت',
                                  metric: '$_hsActive',
                                  caption: 'نشط • $_hsCardsTotal بطاقة',
                                  icon: Icons.confirmation_number_outlined,
                                  accent: _A.cyan,
                                  onTap: () => _openRoute(const HotspotScreen()),
                                ),
                              ),
                              const SizedBox(height: 11),
                              _corePair(
                                _CoreModuleTile(
                                  title: 'غرفة الأبراج',
                                  metric: '$_towersCount',
                                  caption: 'قطاعات ورادار سقوط',
                                  icon: Icons.cell_tower_rounded,
                                  accent: _A.g1,
                                  onTap: () => _openRoute(const TowersScreen()),
                                ),
                                _CoreModuleTile(
                                  title: 'المبيعات',
                                  metric: '${_monthIncome % 1 == 0 ? _monthIncome.toInt() : _monthIncome.toStringAsFixed(1)}\$',
                                  caption: 'تحصيل هذا الشهر',
                                  icon: Icons.account_balance_wallet_outlined,
                                  accent: _A.ok,
                                  onTap: () => _openRoute(const BillingScreen()),
                                ),
                              ),

                              const SizedBox(height: 12),

                              // =============================================
                              // E. SYSTEM INTEGRITY FOOTER STRIP
                              // =============================================
                              _FrameCard(
                                radius: 20,
                                subtle: true,
                                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                                onTap: () => _openSheet(const _WanFailoverSheet()),
                                child: Row(
                                  children: [
                                    const Icon(Icons.settings_ethernet_rounded, color: _A.g2, size: 19),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Text(
                                        'المنافذ الفيزيائية: $_etherUp / $_etherTotal تعمل • التخزين $_hddPct%${_fastTrackActive > 0 ? ' • FastTrack نشط' : ''}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(color: _A.sub, fontSize: 11.5, fontWeight: FontWeight.w500),
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    const Icon(Icons.chevron_left_rounded, color: _A.muted, size: 18),
                                  ],
                                ),
                              ),

                              const SizedBox(height: 22),
                              Center(
                                child: ShaderMask(
                                  blendMode: BlendMode.srcIn,
                                  shaderCallback: (b) => const LinearGradient(colors: [_A.g3, _A.g0, _A.g3]).createShader(b),
                                  child: const _Num('NOVA APEX', style: TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700, letterSpacing: 3.2)),
                                ),
                              ),
                              const SizedBox(height: 4),
                              Center(
                                child: Text(
                                  'اتصال مباشر مشفّر بالمنطق الأصلي • ${widget.routerProfile.host}',
                                  style: const TextStyle(color: _A.dim, fontSize: 10.5),
                                ),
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

            // Frosted 4-Digit PIN Vault Overlay
            if (_vaultLocked && _savedPin.length == 4)
              _PinVaultOverlay(
                expectedPin: _savedPin,
                routerLabel: _identity,
                onUnlocked: () {
                  _tapMedium();
                  setState(() => _vaultLocked = false);
                },
              ),
          ],
        ),
      ),
    );
  }

  Widget _vDiv() => Container(width: 1, height: 24, color: const Color(0x16F3DDA0));

  Widget _corePair(Widget right, Widget left) {
    return SizedBox(
      height: 140,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: right),
          const SizedBox(width: 11),
          Expanded(child: left),
        ],
      ),
    );
  }
}

/* ============================================================================
 * 1. SWISS CHRONOMETER & OSCILLOSCOPE CUSTOM PAINTERS
 * ==========================================================================*/

class _ChronoArcPainter extends CustomPainter {
  final double score;
  final Color color;
  final double sweepPhase;

  _ChronoArcPainter({required this.score, required this.color, required this.sweepPhase});

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    final r = (size.width / 2) - 5;

    // 36 precision Swiss tick marks around outer bezel
    final tickPaint = Paint()..strokeWidth = 1.0..strokeCap = StrokeCap.round;
    for (int i = 0; i < 36; i++) {
      final ang = (i / 36.0) * 2 * math.pi;
      final isMajor = i % 9 == 0;
      tickPaint.color = isMajor ? const Color(0x55F3DDA0) : const Color(0x1EFFFFFF);
      final rIn = r + (isMajor ? 1.5 : 2.5);
      final rOut = r + 4.5;
      canvas.drawLine(
        Offset(c.dx + math.cos(ang) * rIn, c.dy + math.sin(ang) * rIn),
        Offset(c.dx + math.cos(ang) * rOut, c.dy + math.sin(ang) * rOut),
        tickPaint,
      );
    }

    // Track arc
    canvas.drawCircle(
      c,
      r - 3,
      Paint()
        ..color = const Color(0x18FFFFFF)
        ..strokeWidth = 4.2
        ..style = PaintingStyle.stroke,
    );

    // Health score progress arc
    final sweep = (2 * math.pi) * score.clamp(0.05, 1.0);
    final rect = Rect.fromCircle(center: c, radius: r - 3);
    canvas.drawArc(
      rect,
      -math.pi / 2,
      sweep,
      false,
      Paint()
        ..shader = SweepGradient(
          startAngle: -math.pi / 2,
          endAngle: -math.pi / 2 + sweep,
          colors: [color.withAlpha(110), color],
        ).createShader(rect)
        ..strokeWidth = 4.2
        ..strokeCap = StrokeCap.round
        ..style = PaintingStyle.stroke,
    );

    // Subtle orbiting golden pinpoint
    final orbAng = -math.pi / 2 + sweepPhase * 2 * math.pi;
    canvas.drawCircle(
      Offset(c.dx + math.cos(orbAng) * (r - 3), c.dy + math.sin(orbAng) * (r - 3)),
      2.3,
      Paint()..color = _A.g0,
    );
  }

  @override
  bool shouldRepaint(covariant _ChronoArcPainter old) =>
      old.score != score || old.color != color || old.sweepPhase != sweepPhase;
}

class _OscilloscopePainter extends CustomPainter {
  final List<double> dl;
  final List<double> ul;
  _OscilloscopePainter(this.dl, this.ul);

  @override
  void paint(Canvas canvas, Size size) {
    // Subtle precision horizontal reference hairlines
    final gridPaint = Paint()..color = const Color(0x10F3DDA0)..strokeWidth = 0.8;
    for (int i = 1; i <= 3; i++) {
      final y = size.height * (i / 4.0);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }

    if (dl.length < 2) return;
    double mx = 4.0;
    for (final v in dl) {
      if (v > mx) mx = v;
    }
    for (final v in ul) {
      if (v > mx) mx = v;
    }
    mx *= 1.16;

    Path smoothPath(List<double> pts) {
      final p = Path();
      final dx = size.width / (pts.length - 1);
      for (int i = 0; i < pts.length; i++) {
        final x = i * dx;
        final y = size.height - 5 - (pts[i] / mx).clamp(0.0, 1.0) * (size.height - 12);
        if (i == 0) {
          p.moveTo(x, y);
        } else {
          final px = (i - 1) * dx;
          final py = size.height - 5 - (pts[i - 1] / mx).clamp(0.0, 1.0) * (size.height - 12);
          final cx = (px + x) * 0.5;
          p.cubicTo(cx, py, cx, y, x, y);
        }
      }
      return p;
    }

    // Upload sapphire trace
    if (ul.length >= 2) {
      canvas.drawPath(
        smoothPath(ul),
        Paint()
          ..color = const Color(0xAA5AA4FF)
          ..strokeWidth = 1.6
          ..style = PaintingStyle.stroke,
      );
    }

    // Download champagne gold trace + glowing underfill
    final dlPath = smoothPath(dl);
    final fill = Path.from(dlPath)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();

    canvas.drawPath(
      fill,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x4AD1AA5A), Color(0x00D1AA5A)],
        ).createShader(Rect.fromLTWH(0, 0, size.width, size.height)),
    );

    canvas.drawPath(
      dlPath,
      Paint()
        ..color = _A.g1
        ..strokeWidth = 2.2
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round,
    );

    // Live terminal dot on rightmost sample
    final lastY = size.height - 5 - (dl.last / mx).clamp(0.0, 1.0) * (size.height - 12);
    canvas.drawCircle(Offset(size.width - 1, lastY), 5.5, Paint()..color = const Color(0x45F3DDA0));
    canvas.drawCircle(Offset(size.width - 1, lastY), 2.5, Paint()..color = _A.g0);
  }

  @override
  bool shouldRepaint(covariant _OscilloscopePainter old) => true;
}

/* ============================================================================
 * 2. DEEP ENGINE SHEETS ("المجنون المنطقي")
 * ==========================================================================*/

/// A. QUICK TEMP THROTTLE / KICK FOR TOP LIVE BANDWIDTH HOGS
class _QuickThrottleSheet extends StatefulWidget {
  final _LiveHog hog;
  const _QuickThrottleSheet({required this.hog});

  @override
  State<_QuickThrottleSheet> createState() => _QuickThrottleSheetState();
}

class _QuickThrottleSheetState extends State<_QuickThrottleSheet> {
  bool _busy = false;
  String _ip = '';
  String _activeId = '';
  String _existingCapId = '';

  @override
  void initState() {
    super.initState();
    _inspect();
  }

  Future<void> _inspect() async {
    final api = MikroTikClient.instance;
    final act = await api.command('/ppp/active/print', {'?name': widget.hog.username, '.proplist': '.id,address'});
    final q = await api.command('/queue/simple/print', {'.proplist': '.id,comment'});
    String capId = '';
    if (q.ok) {
      for (final r in q.rows) {
        if ((r['comment'] ?? '').trim() == '$_kCapTag${widget.hog.username}') {
          capId = r['.id'] ?? '';
          break;
        }
      }
    }
    if (!mounted) return;
    setState(() {
      if (act.ok && act.rows.isNotEmpty) {
        _activeId = act.rows.first['.id'] ?? '';
        _ip = act.rows.first['address'] ?? '';
      }
      _existingCapId = capId;
    });
  }

  Future<void> _applyCap(String limit) async {
    if (_ip.isEmpty) {
      showNovaToast(context, 'تعذر تحديد IP المشترك حالياً', error: true);
      return;
    }
    setState(() => _busy = true);
    final api = MikroTikClient.instance;
    try {
      if (_existingCapId.isNotEmpty) {
        await api.command('/queue/simple/remove', {'.id': _existingCapId});
      }
      if (limit.isNotEmpty) {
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
          'name': 'NOVA_CAP_${widget.hog.username}',
          'target': '$_ip/32',
          'max-limit': limit,
          'comment': '$_kCapTag${widget.hog.username}',
          if (firstStatic.isNotEmpty) 'place-before': firstStatic,
        };
        var r = await api.command('/queue/simple/add', params);
        if (!r.ok && params.containsKey('place-before')) {
          params.remove('place-before');
          r = await api.command('/queue/simple/add', params);
        }
        if (!r.ok) throw Exception(r.error);
      }
      if (mounted) {
        _tapHeavy();
        Navigator.of(context).pop();
        showNovaToast(context, limit.isNotEmpty ? 'تم تقييد ${widget.hog.username} مؤقتاً على $limit ✓' : 'تم فك التقييد المؤقت ✓');
      }
    } catch (e) {
      if (mounted) {
        setState(() => _busy = false);
        showNovaToast(context, e.toString().replaceFirst('Exception: ', ''), error: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final h = widget.hog;
    return _Sheet(
      title: 'تحكّم سريع — ${h.username}',
      subtitle: 'السحب الآن: ↓ ${h.dlMbps.toStringAsFixed(1)}M  •  ↑ ${h.ulMbps.toStringAsFixed(1)}M${_ip.isNotEmpty ? '  •  $_ip' : ''}',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: _Btn(label: 'فرملة 2M/2M', primary: true, loading: _busy, onTap: () => _applyCap('2M/2M'))),
              const SizedBox(width: 8),
              Expanded(child: _Btn(label: 'فرملة 4M/4M', loading: _busy, onTap: () => _applyCap('4M/4M'))),
            ],
          ),
          if (_existingCapId.isNotEmpty) ...[
            const SizedBox(height: 8),
            _Btn(label: 'إزالة الفرملة المؤقتة', icon: Icons.lock_open_rounded, loading: _busy, onTap: () => _applyCap('')),
          ],
          if (_activeId.isNotEmpty) ...[
            const SizedBox(height: 8),
            _Btn(
              label: 'فصل الجلسة الآن (Reconnect)',
              icon: Icons.power_settings_new_rounded,
              danger: true,
              loading: _busy,
              onTap: () async {
                setState(() => _busy = true);
                final r = await MikroTikClient.instance.command('/ppp/active/remove', {'.id': _activeId});
                if (mounted) {
                  Navigator.of(context).pop();
                  showNovaToast(context, r.ok ? 'تم فصل جلسة ${h.username} ✓' : r.error, error: !r.ok);
                }
              },
            ),
          ],
        ],
      ),
    );
  }
}

/// B. GHOST & ANOMALY HUNTER (4-Table Cross-Correlation Audit)
class _GhostHunterSheet extends StatefulWidget {
  const _GhostHunterSheet();
  @override
  State<_GhostHunterSheet> createState() => _GhostHunterSheetState();
}

class _GhostFinding {
  final String category; // leak | expired | mac | flap
  final String title;
  final String detail;
  final String? secretId;
  final String? activeId;
  final Color color;
  const _GhostFinding(this.category, this.title, this.detail, this.color, {this.secretId, this.activeId});
}

class _GhostHunterSheetState extends State<_GhostHunterSheet> {
  bool _running = true;
  bool _fixing = false;
  final List<_GhostFinding> _findings = [];

  @override
  void initState() {
    super.initState();
    _hunt();
  }

  Future<void> _hunt() async {
    setState(() {
      _running = true;
      _findings.clear();
    });

    final api = MikroTikClient.instance;
    try {
      final secRes = await api.command('/ppp/secret/print', {'.proplist': '.id,name,disabled,comment,profile'});
      final actRes = await api.command('/ppp/active/print', {'.proplist': '.id,name,address,caller-id,uptime'});
      final qRes = await api.command('/queue/simple/print', {'.proplist': 'name,target,disabled'});
      final arpRes = await api.command('/ip/arp/print', {'.proplist': 'address,mac-address,interface'});
      final logRes = await api.command('/log/print', {'.proplist': 'message'});
      final meta = await NovaDb.instance.getAllMeta();

      final actMap = <String, Map<String, String>>{};
      if (actRes.ok) {
        for (final a in actRes.rows) {
          final n = (a['name'] ?? '').trim();
          if (n.isNotEmpty) actMap[n] = a;
        }
      }

      // 1. Speed Leak Hunter: Active PPPoE session with NO matching Queue (unlimited leak!)
      if (actRes.ok && qRes.ok && qRes.rows.isNotEmpty) {
        final qTargets = <String>{};
        final qNames = <String>{};
        for (final q in qRes.rows) {
          if (isRouterTrue(q['disabled'])) continue;
          final t = (q['target'] ?? '').trim();
          final n = (q['name'] ?? '').trim();
          if (t.isNotEmpty) qTargets.add(t);
          if (n.isNotEmpty) qNames.add(n);
        }
        for (final a in actRes.rows) {
          final u = (a['name'] ?? '').trim();
          final ip = (a['address'] ?? '').trim();
          if (u.isEmpty || ip.isEmpty) continue;
          final hasQ = qNames.contains('<pppoe-$u>') || qTargets.any((t) => t == ip || t == '$ip/32' || t.startsWith('$ip/'));
          if (!hasQ) {
            _findings.add(_GhostFinding(
              'leak',
              'تسريب سرعة مفتوحة: $u',
              'متصل على $ip بدون أي Queue تحديد سرعة فعّال!',
              _A.err,
              activeId: a['.id'],
            ));
          }
        }
      }

      // 2. Expired-But-Still-Online Hunter
      if (secRes.ok) {
        for (final s in secRes.rows) {
          final u = (s['name'] ?? '').trim();
          if (u.isEmpty || !actMap.containsKey(u)) continue;
          final info = parseRouterComment(s['comment'], storedMeta: meta[u]);
          if (computeExpiryInfo(info.expiry).kind == ExpiryKind.expired) {
            _findings.add(_GhostFinding(
              'expired',
              'منتهي وما زال شغّالاً: $u',
              '${info.fullName.isNotEmpty ? '${info.fullName} • ' : ''}انتهى ${info.expiry} وجلسته مفتوحة الآن',
              _A.warn,
              secretId: s['.id'],
              activeId: actMap[u]?['.id'],
            ));
          }
        }
      }

      // 3. Duplicate MAC / Rogue Router in ARP
      if (arpRes.ok) {
        final macIps = <String, Set<String>>{};
        for (final r in arpRes.rows) {
          final mac = (r['mac-address'] ?? '').trim().toUpperCase();
          final ip = (r['address'] ?? '').trim();
          if (mac.isNotEmpty && ip.isNotEmpty) macIps.putIfAbsent(mac, () => <String>{}).add(ip);
        }
        for (final e in macIps.entries) {
          if (e.value.length >= 2) {
            _findings.add(_GhostFinding(
              'mac',
              'تضارب MAC (${e.value.length} IPs): ${e.key}',
              'العناوين: ${e.value.take(3).join(' , ')} (${vendorOfMac(e.key)})',
              _A.err,
            ));
          }
        }
      }

      // 4. Worst Flapping Lines from last 200 log entries
      if (logRes.ok && logRes.rows.isNotEmpty) {
        final flaps = <String, int>{};
        final re = RegExp(r'<pppoe-([^>]+)>', caseSensitive: false);
        final start = math.max(0, logRes.rows.length - 200);
        for (int i = start; i < logRes.rows.length; i++) {
          final m = logRes.rows[i]['message'] ?? '';
          final low = m.toLowerCase();
          if (low.contains('disconnected') || low.contains('terminating')) {
            final match = re.firstMatch(m);
            if (match != null) {
              final u = match.group(1)!.trim();
              flaps[u] = (flaps[u] ?? 0) + 1;
            }
          }
        }
        final worst = flaps.entries.where((e) => e.value >= 4).toList()..sort((a, b) => b.value.compareTo(a.value));
        for (final w in worst.take(5)) {
          _findings.add(_GhostFinding(
            'flap',
            'خط متقطّع بشدة: ${w.key}',
            'فصل وتكرر اتصاله ${w.value} مرات في آخر 200 سطر سجل',
            _A.cyan,
            activeId: actMap[w.key]?['.id'],
          ));
        }
      }
    } catch (e) {
      _findings.add(_GhostFinding('err', 'تعذر إكمال الفحص', e.toString(), _A.err));
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  Future<void> _purgeExpiredOnline() async {
    final targets = _findings.where((f) => f.category == 'expired' && f.secretId != null).toList();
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
        _hunt();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final expCount = _findings.where((f) => f.category == 'expired').length;
    return _Sheet(
      title: 'صائد الأشباح والشذوذ (4-Table Audit)',
      subtitle: 'فحص متقاطع لكشف تسريب السرعة، المنتهين المتصلين، تضارب الماك، والخطوط المتقطّعة',
      child: _running
          ? const Padding(
              padding: EdgeInsets.symmetric(vertical: 30),
              child: Column(
                children: [
                  CircularProgressIndicator(color: _A.g1),
                  SizedBox(height: 12),
                  Text('جارٍ تشريح جداول PPP و Queue و ARP والسجل…', style: TextStyle(color: _A.g1, fontSize: 13)),
                ],
              ),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_findings.isEmpty)
                  const _StatusPill(text: 'شبكتك نظيفة 100% — لا تسريب سرعة ولا منتهون متصلون ولا تضارب MAC ✓', ok: true)
                else ...[
                  if (expCount > 0) ...[
                    _Btn(
                      label: 'فصل وتعطيل المنتهين المتصلين ($expCount)',
                      icon: Icons.block_rounded,
                      danger: true,
                      loading: _fixing,
                      onTap: _purgeExpiredOnline,
                    ),
                    const SizedBox(height: 10),
                  ],
                  ..._findings.take(40).map((f) => Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: _FrameCard(
                          radius: 16,
                          accentStripe: f.color,
                          padding: const EdgeInsets.all(11),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(f.title, style: const TextStyle(color: _A.text, fontSize: 13.5, fontWeight: FontWeight.w600)),
                                    const SizedBox(height: 2),
                                    Text(f.detail, style: const TextStyle(color: _A.muted, fontSize: 11.5)),
                                  ],
                                ),
                              ),
                              if (f.activeId != null && f.activeId!.isNotEmpty)
                                InkWell(
                                  onTap: () async {
                                    final r = await MikroTikClient.instance.command('/ppp/active/remove', {'.id': f.activeId!});
                                    if (mounted) {
                                      showNovaToast(context, r.ok ? 'تم فصل الجلسة لإعادة ضبطها ✓' : r.error, error: !r.ok);
                                      if (r.ok) _hunt();
                                    }
                                  },
                                  borderRadius: BorderRadius.circular(99),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                    decoration: BoxDecoration(color: _A.errBg, borderRadius: BorderRadius.circular(99)),
                                    child: const Text('فصل', style: TextStyle(color: _A.err, fontSize: 11, fontWeight: FontWeight.w600)),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      )),
                ],
                const SizedBox(height: 8),
                _Btn(label: 'إعادة الفحص العميق', icon: Icons.refresh_rounded, primary: true, onTap: _hunt),
              ],
            ),
    );
  }
}

/// C. EMERGENCY WAN FAILOVER, PCC MANGLE & WIREGUARD ROOM
class _WanFailoverSheet extends StatefulWidget {
  const _WanFailoverSheet();
  @override
  State<_WanFailoverSheet> createState() => _WanFailoverSheetState();
}

class _WanFailoverSheetState extends State<_WanFailoverSheet> {
  int _tab = 0; // 0: Default Routes Failover, 1: PCC/Mangle, 2: WireGuard
  bool _loading = true;
  List<Map<String, String>> _routes = [];
  List<Map<String, String>> _mangles = [];
  List<Map<String, String>> _wg = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final api = MikroTikClient.instance;
    final rt = await api.command('/ip/route/print', {'?dst-address': '0.0.0.0/0'});
    final mg = await api.command('/ip/firewall/mangle/print', {'.proplist': '.id,chain,action,new-routing-mark,new-connection-mark,bytes,disabled,comment'});
    final wg = await api.command('/interface/wireguard/peers/print', {'.proplist': '.id,name,allowed-address,last-handshake,rx,tx,disabled,comment'});
    if (!mounted) return;
    setState(() {
      _routes = rt.ok ? rt.rows : [];
      _mangles = mg.ok ? mg.rows : [];
      _wg = wg.ok ? wg.rows : [];
      _loading = false;
    });
  }

  Future<void> _toggle(String path, Map<String, String> row) async {
    final id = row['.id'] ?? '';
    if (id.isEmpty) return;
    final dis = isRouterTrue(row['disabled']);
    final r = await MikroTikClient.instance.command(path, {'.id': id, 'disabled': dis ? 'no' : 'yes'});
    if (mounted) {
      _tapMedium();
      showNovaToast(context, r.ok ? (dis ? 'تم التفعيل ✓' : 'تم الإيقاف ✓') : r.error, error: !r.ok);
      if (r.ok) _load();
    }
  }

  Future<void> _setDistance(Map<String, String> route, int dist) async {
    final id = route['.id'] ?? '';
    if (id.isEmpty) return;
    final r = await MikroTikClient.instance.command('/ip/route/set', {'.id': id, 'distance': '$dist'});
    if (mounted) {
      _tapHeavy();
      showNovaToast(context, r.ok ? 'تم تعديل أولوية المسار إلى Distance=$dist ✓' : r.error, error: !r.ok);
      if (r.ok) _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    return _Sheet(
      title: 'غرفة طوارئ الخطوط (Failover & PCC)',
      subtitle: 'تحويل مسارات 0.0.0.0/0 بلمسة واحدة + تحكم PCC Mangle و WireGuard',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(color: _A.input, borderRadius: BorderRadius.circular(14), border: Border.all(color: const Color(0x28F3DDA0))),
            child: Row(
              children: [
                _seg(0, 'المسارات (${_routes.length})'),
                _seg(1, 'PCC (${_mangles.length})'),
                _seg(2, 'VPN (${_wg.length})'),
              ],
            ),
          ),
          const SizedBox(height: 12),
          if (_loading)
            const Padding(padding: EdgeInsets.symmetric(vertical: 28), child: Center(child: CircularProgressIndicator(color: _A.g1)))
          else if (_tab == 0) ...[
            if (_routes.isEmpty)
              const Center(child: Padding(padding: EdgeInsets.all(18), child: Text('لا توجد مسارات افتراضية 0.0.0.0/0', style: TextStyle(color: _A.muted))))
            else
              ..._routes.map((rt) {
                final active = isRouterTrue(rt['active']);
                final dis = isRouterTrue(rt['disabled']);
                final dist = parseIntVal(rt['distance']);
                final table = (rt['routing-table'] ?? 'main').trim();
                final gw = (rt['gateway'] ?? '—').trim();
                final cmt = (rt['comment'] ?? '').trim();
                return Padding(
                  padding: const EdgeInsets.only(bottom: 9),
                  child: _FrameCard(
                    radius: 18,
                    accentStripe: dis ? _A.dim : (active ? _A.ok : _A.warn),
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: _Num(
                                cmt.isNotEmpty ? '$cmt ($gw)' : gw,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: _A.text, fontSize: 13.5, fontWeight: FontWeight.w600),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(color: const Color(0x1AF3DDA0), borderRadius: BorderRadius.circular(99)),
                              child: _Num('D:$dist • $table', style: const TextStyle(color: _A.g1, fontSize: 10.5, fontWeight: FontWeight.w700)),
                            ),
                          ],
                        ),
                        const SizedBox(height: 9),
                        Row(
                          children: [
                            Expanded(
                              child: _MiniPillBtn(
                                label: dist <= 1 ? 'خفضه كاحتياط (D:20)' : 'اجعله الرئيسي (D:1)',
                                color: _A.g1,
                                onTap: () => _setDistance(rt, dist <= 1 ? 20 : 1),
                              ),
                            ),
                            const SizedBox(width: 7),
                            Expanded(
                              child: _MiniPillBtn(
                                label: dis ? 'تفعيل المسار' : 'تعطيل مؤقت',
                                color: dis ? _A.ok : _A.err,
                                onTap: () => _toggle('/ip/route/set', rt),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                );
              }),
          ] else if (_tab == 1) ...[
            if (_mangles.isEmpty)
              const Center(child: Padding(padding: EdgeInsets.all(18), child: Text('لا توجد قواعد Mangle', style: TextStyle(color: _A.muted))))
            else
              ..._mangles.take(45).map((m) {
                final dis = isRouterTrue(m['disabled']);
                final mark = (m['new-routing-mark'] ?? m['new-connection-mark'] ?? m['action'] ?? '').trim();
                final cmt = (m['comment'] ?? '').trim();
                return Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _FrameCard(
                    radius: 16,
                    accentStripe: dis ? _A.dim : _A.g2,
                    padding: const EdgeInsets.all(11),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _Num(cmt.isNotEmpty ? cmt : mark, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: _A.text, fontSize: 13, fontWeight: FontWeight.w600)),
                              const SizedBox(height: 2),
                              _Num('${m['chain'] ?? ''} • $mark • ${fmtBytes(parseNum(m['bytes']))}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: _A.muted, fontSize: 11)),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        _MiniPillBtn(label: dis ? 'تشغيل' : 'إيقاف', color: dis ? _A.ok : _A.warn, onTap: () => _toggle('/ip/firewall/mangle/set', m)),
                      ],
                    ),
                  ),
                );
              }),
          ] else ...[
            if (_wg.isEmpty)
              const Center(child: Padding(padding: EdgeInsets.all(18), child: Text('لا توجد أقران WireGuard', style: TextStyle(color: _A.muted))))
            else
              ..._wg.map((p) {
                final dis = isRouterTrue(p['disabled']);
                final hs = (p['last-handshake'] ?? '').trim();
                final lbl = (p['name'] ?? p['comment'] ?? p['allowed-address'] ?? 'Peer').trim();
                return Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _FrameCard(
                    radius: 16,
                    accentStripe: dis ? _A.dim : (hs.isNotEmpty ? _A.ok : _A.warn),
                    padding: const EdgeInsets.all(11),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _Num(lbl, style: const TextStyle(color: _A.text, fontSize: 13.5, fontWeight: FontWeight.w600)),
                              const SizedBox(height: 2),
                              _Num('${p['allowed-address'] ?? ''} • ↓ ${fmtBytes(parseNum(p['rx']))} ↑ ${fmtBytes(parseNum(p['tx']))}', style: const TextStyle(color: _A.muted, fontSize: 11)),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        _MiniPillBtn(label: dis ? 'تفعيل' : 'تعطيل', color: dis ? _A.ok : _A.g1, onTap: () => _toggle('/interface/wireguard/peers/set', p)),
                      ],
                    ),
                  ),
                );
              }),
          ],
        ],
      ),
    );
  }

  Widget _seg(int i, String lbl) {
    final on = _tab == i;
    return Expanded(
      child: InkWell(
        onTap: () {
          _tapLight();
          setState(() => _tab = i);
        },
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(gradient: on ? _A.goldGrad : null, borderRadius: BorderRadius.circular(10)),
          child: Center(
            child: Text(lbl, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: on ? _A.gDark : _A.muted, fontSize: 11.5, fontWeight: FontWeight.w700)),
          ),
        ),
      ),
    );
  }
}

/// D. SHAMCASH SMS PARSER -> AUTO RENEW + VIP PNG RECEIPT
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
  Map<String, String>? _sel;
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

  void _parse(String txt) {
    final m = RegExp(r'(\d+(?:\.\d+)?)\s*(?:\$|USD|دولار)', caseSensitive: false).firstMatch(txt) ??
        RegExp(r'(?:مبلغ|قيمة|حوالة|استلام)\D{0,10}(\d+(?:[.,]\d+)?)').firstMatch(txt);
    if (m != null) _amtCtrl.text = (m.group(1) ?? '').replaceAll(',', '.');
    final low = txt.toLowerCase();
    for (final s in _secrets) {
      final u = (s['name'] ?? '').trim();
      final info = parseRouterComment(s['comment'], storedMeta: _meta[u]);
      if ((u.length >= 3 && low.contains(u.toLowerCase())) || (info.fullName.length >= 4 && low.contains(info.fullName.toLowerCase()))) {
        _sel = s;
        _searchCtrl.text = info.fullName.isNotEmpty ? info.fullName : u;
        break;
      }
    }
    setState(() {});
  }

  Future<void> _apply() async {
    final sec = _sel;
    final amt = double.tryParse(_amtCtrl.text.trim().replaceAll(',', '.')) ?? 0;
    final days = int.tryParse(_daysCtrl.text.trim()) ?? 0;
    if (sec == null || amt <= 0) {
      showNovaToast(context, 'اختر المشترك وتأكد من المبلغ', error: true);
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
      _tapHeavy();
      Navigator.of(context).pop();
      showNovaToast(context, 'تم تسجيل الحوالة وتجديد $uname ✓');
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
    final q = _searchCtrl.text.trim().toLowerCase();
    final matches = q.isEmpty
        ? _secrets.take(6).toList()
        : _secrets.where((s) {
            final u = (s['name'] ?? '').trim();
            final info = parseRouterComment(s['comment'], storedMeta: _meta[u]);
            return '$u ${info.fullName}'.toLowerCase().contains(q);
          }).take(8).toList();

    return _Sheet(
      title: 'محلّل حوالات شام كاش',
      subtitle: 'لصق الرسالة ← استخراج تلقائي ← تجديد + إيصال VIP كصورة PNG',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(controller: _smsCtrl, maxLines: 3, onChanged: _parse, decoration: const InputDecoration(labelText: 'رسالة حوالة شام كاش')),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(child: TextField(controller: _amtCtrl, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'المبلغ (\$)'))),
              const SizedBox(width: 8),
              Expanded(child: TextField(controller: _daysCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'الأيام (0=دفع)'))),
            ],
          ),
          const SizedBox(height: 10),
          TextField(controller: _searchCtrl, onChanged: (_) => setState(() {}), decoration: const InputDecoration(labelText: 'المشترك', prefixIcon: Icon(Icons.search_rounded, color: _A.g2))),
          const SizedBox(height: 8),
          if (_loading)
            const Center(child: Padding(padding: EdgeInsets.all(14), child: CircularProgressIndicator(color: _A.g1)))
          else
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: matches.map((s) {
                final u = s['name'] ?? '';
                final info = parseRouterComment(s['comment'], storedMeta: _meta[u]);
                final on = _sel?['name'] == u;
                return InkWell(
                  onTap: () => setState(() => _sel = s),
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                    decoration: BoxDecoration(
                      gradient: on ? _A.goldGrad : null,
                      color: on ? null : _A.pill,
                      borderRadius: BorderRadius.circular(12),
                      border: on ? null : Border.all(color: const Color(0x28F3DDA0)),
                    ),
                    child: Text(info.fullName.isNotEmpty ? '$u • ${info.fullName}' : u, style: TextStyle(color: on ? _A.gDark : _A.text, fontSize: 12, fontWeight: FontWeight.w600)),
                  ),
                );
              }).toList(),
            ),
          const SizedBox(height: 14),
          _Btn(label: 'تجديد فوري + وصل VIP كصورة PNG', icon: Icons.verified_outlined, gradient: _A.okGrad, textColor: Colors.white, loading: _saving, onTap: _apply),
        ],
      ),
    );
  }
}

/// E. BLACK-BOX SNAPSHOT & ROLLBACK + JSON DB EXPORT
class _BlackBoxSheet extends StatefulWidget {
  const _BlackBoxSheet();
  @override
  State<_BlackBoxSheet> createState() => _BlackBoxSheetState();
}

class _BlackBoxSheetState extends State<_BlackBoxSheet> {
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

  Future<void> _exportJson() async {
    try {
      final str = const JsonEncoder.withIndent('  ').convert({
        'exported_at': DateTime.now().toIso8601String(),
        'towers': await NovaDb.instance.getCustomTowers(),
        'subscribers': await NovaDb.instance.getAllMeta(),
        'payments': (await NovaDb.instance.getPayments(limit: 2000)).map((e) => e.toMap()).toList(),
      });
      final dir = await getTemporaryDirectory();
      final f = File('${dir.path}/nova_blackbox_${fmtDateIso(DateTime.now())}.json');
      await f.writeAsString(str);
      await Share.shareXFiles([XFile(f.path)], text: 'نسخة الصندوق الأسود لقاعدة بيانات Nova');
    } catch (e) {
      if (mounted) showNovaToast(context, 'تعذر التصدير: $e', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return _Sheet(
      title: 'الصندوق الأسود (Snapshots & Rollback)',
      subtitle: 'التقط لقطة أمان قبل أي تعديل، أو استرجع نسخة سابقة بلمسة',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: _Btn(
                  label: 'لقطة أمان Backup',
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
                child: _Btn(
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
          _Btn(label: 'مشاركة قاعدة بيانات الصندوق (JSON)', icon: Icons.ios_share_rounded, onTap: _exportJson),
          const SizedBox(height: 12),
          if (_loading)
            const Padding(padding: EdgeInsets.symmetric(vertical: 20), child: Center(child: CircularProgressIndicator(color: _A.g1)))
          else if (_files.isEmpty)
            const Center(child: Padding(padding: EdgeInsets.all(16), child: Text('لا توجد لقطات محفوظة بعد', style: TextStyle(color: _A.muted))))
          else
            ..._files.map((f) {
              final name = f['name'] ?? '';
              final isBk = name.endsWith('.backup');
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: _FrameCard(
                  radius: 16,
                  padding: const EdgeInsets.all(11),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _Num(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: _A.text, fontSize: 13, fontWeight: FontWeight.w600)),
                            const SizedBox(height: 2),
                            _Num('${fmtBytes(parseNum(f['size']))} • ${f['creation-time'] ?? ''}', style: const TextStyle(color: _A.muted, fontSize: 11)),
                          ],
                        ),
                      ),
                      if (isBk)
                        _MiniPillBtn(
                          label: 'استعادة',
                          color: _A.warn,
                          onTap: () {
                            showDialog<void>(
                              context: context,
                              builder: (ctx) => AlertDialog(
                                backgroundColor: _A.cardTop,
                                title: const Text('استعادة النسخة', style: TextStyle(color: _A.warn)),
                                content: Text('ستُستعاد النسخة $name ويُعاد تشغيل الراوتر فوراً. متأكد؟'),
                                actions: [
                                  TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('إلغاء')),
                                  ElevatedButton(
                                    style: ElevatedButton.styleFrom(backgroundColor: _A.warn, foregroundColor: _A.gDark),
                                    onPressed: () async {
                                      Navigator.of(ctx).pop();
                                      final r = await MikroTikClient.instance.command('/system/backup/load', {'name': name});
                                      if (mounted) showNovaToast(context, r.ok ? 'بدأت الاستعادة وإعادة التشغيل…' : r.error, error: !r.ok);
                                    },
                                    child: const Text('استعادة الآن'),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      const SizedBox(width: 6),
                      IconButton(
                        icon: const Icon(Icons.delete_outline_rounded, color: _A.err, size: 19),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                        onPressed: () async {
                          final r = await MikroTikClient.instance.command('/file/remove', {'.id': f['.id'] ?? ''});
                          if (mounted) {
                            showNovaToast(context, r.ok ? 'تم الحذف ✓' : r.error, error: !r.ok);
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

/// F. OMNI SEARCH, NEIGHBORS & CLI SHEETS
class _OmniSearchSheet extends StatefulWidget {
  const _OmniSearchSheet();
  @override
  State<_OmniSearchSheet> createState() => _OmniSearchSheetState();
}

class _OmniHit {
  final String kind;
  final String title;
  final String sub;
  final String copy;
  final String? url;
  final Color col;
  const _OmniHit(this.kind, this.title, this.sub, this.copy, this.col, {this.url});
}

class _OmniSearchSheetState extends State<_OmniSearchSheet> {
  final _q = TextEditingController();
  bool _loading = true;
  final List<_OmniHit> _all = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final api = MikroTikClient.instance;
    final meta = await NovaDb.instance.getAllMeta();
    final sec = await api.command('/ppp/secret/print', {'.proplist': 'name,profile,disabled,comment'});
    final act = await api.command('/ppp/active/print', {'.proplist': 'name,address'});
    final hs = await api.command('/ip/hotspot/user/print', {'.proplist': 'name,password,profile,dynamic'});
    final nb = await api.command('/ip/neighbor/print', {'.proplist': 'identity,address,board,interface'});
    final actMap = {for (final a in act.rows) (a['name'] ?? '').trim(): a['address'] ?? ''};

    final hits = <_OmniHit>[];
    for (final s in sec.rows) {
      final u = (s['name'] ?? '').trim();
      if (u.isEmpty) continue;
      final info = parseRouterComment(s['comment'], storedMeta: meta[u]);
      final ip = actMap[u] ?? '';
      hits.add(_OmniHit(
        'PPPoE',
        info.fullName.isNotEmpty ? '$u • ${info.fullName}' : u,
        '${s['profile'] ?? ''}${ip.isNotEmpty ? ' • $ip' : ''}${info.tower.isNotEmpty ? ' • ${info.tower}' : ''}',
        ip.isNotEmpty ? ip : u,
        isRouterTrue(s['disabled']) ? _A.dim : (ip.isNotEmpty ? _A.ok : _A.err),
        url: ip.isNotEmpty ? 'http://$ip' : null,
      ));
    }
    for (final h in hs.rows.take(120)) {
      if (isRouterTrue(h['dynamic'])) continue;
      final n = (h['name'] ?? '').trim();
      if (n.isEmpty) continue;
      hits.add(_OmniHit('Card', n, 'باقة ${h['profile'] ?? ''}', n, _A.g1));
    }
    for (final x in nb.rows) {
      final ip = (x['address'] ?? '').split(',').first.trim();
      final id = (x['identity'] ?? ip).trim();
      if (id.isEmpty) continue;
      hits.add(_OmniHit('CPE', id, '${ip.isNotEmpty ? '$ip • ' : ''}${x['board'] ?? ''}', ip.isNotEmpty ? ip : id, _A.cyan, url: ip.isNotEmpty ? 'http://$ip' : null));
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
    final needle = _q.text.trim().toLowerCase();
    final list = needle.isEmpty ? _all.take(15).toList() : _all.where((e) => '${e.title} ${e.sub} ${e.kind}'.toLowerCase().contains(needle)).take(35).toList();
    return _Sheet(
      title: 'البحث الشامل الفوري',
      subtitle: 'مشتركو البرودباند + كروت الهوتسبوت + قطع البث',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(controller: _q, autofocus: true, onChanged: (_) => setState(() {}), decoration: const InputDecoration(hintText: 'ابحث بالاسم، اليوزر، IP أو القطعة…', prefixIcon: Icon(Icons.search_rounded, color: _A.g2))),
          const SizedBox(height: 10),
          if (_loading)
            const Padding(padding: EdgeInsets.symmetric(vertical: 24), child: Center(child: CircularProgressIndicator(color: _A.g1)))
          else
            ...list.map((h) => Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _FrameCard(
                    radius: 16,
                    accentStripe: h.col,
                    padding: const EdgeInsets.all(11),
                    onTap: () async {
                      await copyToClipboard(h.copy);
                      if (context.mounted) showNovaToast(context, 'تم نسخ ${h.copy} ✓');
                    },
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(h.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: _A.text, fontSize: 13.5, fontWeight: FontWeight.w600)),
                              Text(h.sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: _A.muted, fontSize: 11.5)),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        _Num(h.kind, style: TextStyle(color: h.col, fontSize: 10.5, fontWeight: FontWeight.w700)),
                        if (h.url != null) ...[
                          const SizedBox(width: 6),
                          IconButton(
                            icon: const Icon(Icons.open_in_browser_rounded, color: _A.g2, size: 19),
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                            onPressed: () => openExternalUrl(h.url!),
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

class _NeighborsSheet extends StatefulWidget {
  const _NeighborsSheet();
  @override
  State<_NeighborsSheet> createState() => _NeighborsSheetState();
}

class _NeighborsSheetState extends State<_NeighborsSheet> {
  bool _loading = true;
  List<Map<String, String>> _rows = [];

  @override
  void initState() {
    super.initState();
    MikroTikClient.instance.command('/ip/neighbor/print').then((r) {
      if (mounted) {
        setState(() {
          _rows = r.ok ? r.rows : [];
          _loading = false;
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return _Sheet(
      title: 'قطع البث المجاورة (${_rows.length})',
      subtitle: 'اضغط على أي قطعة (Mimosa / LiteBeam / MikroTik) لفتحها بالمتصفح',
      child: _loading
          ? const Padding(padding: EdgeInsets.symmetric(vertical: 26), child: Center(child: CircularProgressIndicator(color: _A.g1)))
          : _rows.isEmpty
              ? const Center(child: Padding(padding: EdgeInsets.all(18), child: Text('لا توجد قطع مجاورة حالياً', style: TextStyle(color: _A.muted))))
              : Column(
                  children: _rows.take(80).map((x) {
                    final ip = (x['address'] ?? '').split(',').first.trim();
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: _FrameCard(
                        radius: 16,
                        padding: const EdgeInsets.all(11),
                        onTap: ip.isEmpty ? null : () => openExternalUrl('http://$ip'),
                        child: Row(
                          children: [
                            const Icon(Icons.sensors_rounded, color: _A.cyan, size: 22),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  _Num(x['identity'] ?? x['mac-address'] ?? '—', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: _A.text, fontSize: 13.5, fontWeight: FontWeight.w600)),
                                  _Num('${ip.isEmpty ? '—' : ip} • ${x['board'] ?? ''}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: _A.muted, fontSize: 11)),
                                ],
                              ),
                            ),
                            if ((x['interface'] ?? '').isNotEmpty)
                              _Num(x['interface']!, style: const TextStyle(color: _A.g2, fontSize: 11, fontWeight: FontWeight.w600)),
                          ],
                        ),
                      ),
                    );
                  }).toList(),
                ),
    );
  }
}

class _CliSheet extends StatefulWidget {
  const _CliSheet();
  @override
  State<_CliSheet> createState() => _CliSheetState();
}

class _CliSheetState extends State<_CliSheet> {
  final _cmd = TextEditingController(text: '/ip/route/print');
  bool _busy = false;
  String _out = '';
  static const _presets = ['/ip/route/print', '/system/health/print', '/ip/firewall/mangle/print', '/log/print', '/system/scheduler/print'];

  @override
  void dispose() {
    _cmd.dispose();
    super.dispose();
  }

  Future<void> _exec([String? p]) async {
    final raw = (p ?? _cmd.text).trim();
    if (raw.isEmpty) return;
    if (p != null) _cmd.text = p;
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

  @override
  Widget build(BuildContext context) {
    return _Sheet(
      title: 'الطرفية المباشرة (RouterOS CLI)',
      subtitle: 'تنفيذ أوامر فورية على بورت 8728',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 30,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: _presets.length,
              separatorBuilder: (_, __) => const SizedBox(width: 6),
              itemBuilder: (_, i) => InkWell(
                onTap: () => _exec(_presets[i]),
                borderRadius: BorderRadius.circular(99),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(color: const Color(0x1AF3DDA0), borderRadius: BorderRadius.circular(99)),
                  child: Center(child: _Num(_presets[i], style: const TextStyle(color: _A.g1, fontSize: 11, fontWeight: FontWeight.w600))),
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Directionality(textDirection: TextDirection.ltr, child: TextField(controller: _cmd, onSubmitted: (_) => _exec(), decoration: const InputDecoration(labelText: 'API Command'))),
          const SizedBox(height: 8),
          _Btn(label: 'تنفيذ الأمر', icon: Icons.terminal_rounded, primary: true, loading: _busy, onTap: () => _exec()),
          if (_out.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: _A.bg, borderRadius: BorderRadius.circular(14), border: Border.all(color: const Color(0x28F3DDA0))),
              child: Directionality(textDirection: TextDirection.ltr, child: SelectableText(_out, style: const TextStyle(color: _A.g1, fontSize: 11.5, fontFamily: 'monospace'))),
            ),
          ],
        ],
      ),
    );
  }
}

/* ============================================================================
 * 3. PIN VAULT OVERLAY & LUXURY UI ATOMS
 * ==========================================================================*/

class _PinVaultOverlay extends StatefulWidget {
  final String expectedPin;
  final String routerLabel;
  final VoidCallback onUnlocked;
  const _PinVaultOverlay({required this.expectedPin, required this.routerLabel, required this.onUnlocked});

  @override
  State<_PinVaultOverlay> createState() => _PinVaultOverlayState();
}

class _PinVaultOverlayState extends State<_PinVaultOverlay> with SingleTickerProviderStateMixin {
  String _pin = '';
  bool _wrong = false;
  late final AnimationController _shake;

  @override
  void initState() {
    super.initState();
    _shake = AnimationController(vsync: this, duration: const Duration(milliseconds: 350));
  }

  @override
  void dispose() {
    _shake.dispose();
    super.dispose();
  }

  void _tap(String d) {
    if (_pin.length >= 4) return;
    _tapLight();
    setState(() {
      _wrong = false;
      _pin += d;
    });
    if (_pin.length == 4) {
      if (_pin == widget.expectedPin) {
        widget.onUnlocked();
      } else {
        _tapHeavy();
        setState(() => _wrong = true);
        _shake.forward(from: 0).then((_) {
          if (mounted) setState(() { _pin = ''; _wrong = false; });
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return BackdropFilter(
      filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
      child: Container(
        color: const Color(0xEE050608),
        child: SafeArea(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 66,
                height: 66,
                decoration: BoxDecoration(gradient: _A.goldGrad, borderRadius: BorderRadius.circular(20), boxShadow: const [BoxShadow(color: Color(0x70D1AA5A), blurRadius: 30)]),
                child: const Icon(Icons.lock_rounded, color: _A.gDark, size: 30),
              ),
              const SizedBox(height: 14),
              const Text('خزنة Nova', style: TextStyle(color: _A.g1, fontSize: 20, fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              _Num(widget.routerLabel, style: const TextStyle(color: _A.muted, fontSize: 12.5)),
              const SizedBox(height: 24),
              AnimatedBuilder(
                animation: _shake,
                builder: (_, child) => Transform.translate(offset: Offset(math.sin(_shake.value * math.pi * 6) * 10, 0), child: child),
                child: Directionality(
                  textDirection: TextDirection.ltr,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: List.generate(4, (i) {
                      final f = i < _pin.length;
                      return AnimatedContainer(
                        duration: const Duration(milliseconds: 140),
                        margin: const EdgeInsets.symmetric(horizontal: 10),
                        width: f ? 18 : 14,
                        height: f ? 18 : 14,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: _wrong ? _A.err : (f ? _A.g1 : Colors.transparent),
                          border: Border.all(color: _wrong ? _A.err : _A.g2, width: 1.8),
                        ),
                      );
                    }),
                  ),
                ),
              ),
              const SizedBox(height: 28),
              Directionality(
                textDirection: TextDirection.ltr,
                child: SizedBox(
                  width: 256,
                  child: Column(
                    children: [
                      _row(['1', '2', '3']),
                      const SizedBox(height: 11),
                      _row(['4', '5', '6']),
                      const SizedBox(height: 11),
                      _row(['7', '8', '9']),
                      const SizedBox(height: 11),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const SizedBox(width: 72, height: 62),
                          _key('0'),
                          _Press(
                            onTap: () {
                              if (_pin.isNotEmpty) setState(() => _pin = _pin.substring(0, _pin.length - 1));
                            },
                            child: const SizedBox(width: 72, height: 62, child: Center(child: Icon(Icons.backspace_outlined, color: _A.g2, size: 23))),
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

  Widget _row(List<String> ds) => Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: ds.map(_key).toList());

  Widget _key(String d) => _Press(
        onTap: () => _tap(d),
        child: Container(
          width: 72,
          height: 62,
          padding: const EdgeInsets.all(1),
          decoration: BoxDecoration(gradient: _A.hairline, borderRadius: BorderRadius.circular(18)),
          child: Container(
            decoration: BoxDecoration(gradient: _A.cardBg, borderRadius: BorderRadius.circular(17)),
            child: Center(child: _Num(d, style: const TextStyle(color: _A.text, fontSize: 25, fontWeight: FontWeight.w300))),
          ),
        ),
      );
}

class _ApexBackdrop extends StatelessWidget {
  final Widget child;
  const _ApexBackdrop({required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      color: _A.bg,
      child: Stack(
        fit: StackFit.expand,
        children: [
          const Positioned.fill(child: IgnorePointer(child: CustomPaint(painter: _ApexBgPainter()))),
          child,
        ],
      ),
    );
  }
}

class _ApexBgPainter extends CustomPainter {
  const _ApexBgPainter();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Rect.fromLTWH(0, 0, size.width, size.height * 0.55),
      Paint()
        ..shader = const RadialGradient(
          center: Alignment(0.15, -1.05),
          radius: 0.95,
          colors: [Color(0x36D1AA5A), Color(0x00D1AA5A)],
        ).createShader(Rect.fromLTWH(0, 0, size.width, size.height * 0.55)),
    );
    canvas.drawRect(
      Rect.fromLTWH(0, size.height * 0.45, size.width, size.height * 0.55),
      Paint()
        ..shader = const RadialGradient(
          center: Alignment(-0.9, 0.7),
          radius: 0.85,
          colors: [Color(0x1A5AA4FF), Color(0x005AA4FF)],
        ).createShader(Rect.fromLTWH(0, size.height * 0.45, size.width, size.height * 0.55)),
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _Press extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  const _Press({required this.child, this.onTap});
  @override
  State<_Press> createState() => _PressState();
}

class _PressState extends State<_Press> {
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
        _tapLight();
        widget.onTap?.call();
      },
      child: AnimatedScale(scale: _down ? 0.96 : 1.0, duration: const Duration(milliseconds: 105), curve: Curves.easeOutCubic, child: widget.child),
    );
  }
}

class _FrameCard extends StatelessWidget {
  final Widget child;
  final double radius;
  final EdgeInsetsGeometry padding;
  final Gradient? gradient;
  final bool subtle;
  final Color? accentStripe;
  final VoidCallback? onTap;

  const _FrameCard({
    required this.child,
    this.radius = 22,
    this.padding = const EdgeInsets.all(14),
    this.gradient,
    this.subtle = false,
    this.accentStripe,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final body = accentStripe == null
        ? Padding(padding: padding, child: child)
        : Stack(
            fit: StackFit.passthrough,
            children: [
              Padding(padding: padding.add(const EdgeInsets.only(right: 6)), child: child),
              Positioned(
                top: 12,
                bottom: 12,
                right: 0,
                width: 3.8,
                child: Container(decoration: BoxDecoration(color: accentStripe, borderRadius: BorderRadius.circular(4))),
              ),
            ],
          );

    final core = Container(
      decoration: BoxDecoration(
        gradient: subtle ? _A.hairlineSubtle : _A.hairline,
        borderRadius: BorderRadius.circular(radius),
        boxShadow: const [BoxShadow(color: Color(0x99000000), blurRadius: 24, spreadRadius: -10, offset: Offset(0, 14))],
      ),
      padding: const EdgeInsets.all(1.0),
      child: Container(
        decoration: BoxDecoration(gradient: gradient ?? _A.cardBg, borderRadius: BorderRadius.circular(radius - 1)),
        clipBehavior: Clip.antiAlias,
        child: body,
      ),
    );
    return onTap == null ? core : _Press(onTap: onTap, child: core);
  }
}

class _TopBtn extends StatelessWidget {
  final IconData icon;
  final bool gold;
  final VoidCallback? onTap;
  const _TopBtn({required this.icon, this.gold = false, this.onTap});

  @override
  Widget build(BuildContext context) {
    return _Press(
      onTap: onTap,
      child: gold
          ? Container(
              width: 39,
              height: 39,
              decoration: BoxDecoration(
                gradient: _A.goldGrad,
                borderRadius: BorderRadius.circular(13),
                boxShadow: const [BoxShadow(color: Color(0x66D1AA5A), blurRadius: 16, spreadRadius: -4, offset: Offset(0, 5))],
              ),
              child: Icon(icon, size: 20, color: _A.gDark),
            )
          : Container(
              width: 37,
              height: 37,
              padding: const EdgeInsets.all(1),
              decoration: BoxDecoration(gradient: _A.hairlineSubtle, borderRadius: BorderRadius.circular(12)),
              child: Container(
                decoration: BoxDecoration(gradient: _A.cardBg, borderRadius: BorderRadius.circular(11)),
                child: Icon(icon, size: 18, color: _A.g2),
              ),
            ),
    );
  }
}

class _MicroStat extends StatelessWidget {
  final String label;
  final String value;
  final Color color;
  final bool ltr;
  const _MicroStat(this.label, this.value, this.color, {this.ltr = true});

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: _A.dim, fontSize: 9.5, fontWeight: FontWeight.w600)),
        const SizedBox(height: 3),
        ltr
            ? _Num(value, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w700))
            : Text(value, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: color, fontSize: 11.5, fontWeight: FontWeight.w700)),
      ],
    );
  }
}

class _WeaponChip extends StatelessWidget {
  final IconData icon;
  final String title;
  final String sub;
  final Color accent;
  final VoidCallback onTap;

  const _WeaponChip({required this.icon, required this.title, required this.sub, required this.accent, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 9),
      child: SizedBox(
        width: 128,
        child: _FrameCard(
          radius: 20,
          subtle: true,
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
          onTap: onTap,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(color: accent.withAlpha(30), borderRadius: BorderRadius.circular(10)),
                child: Icon(icon, color: accent, size: 17),
              ),
              const SizedBox(height: 6),
              Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: _A.text, fontSize: 12.5, fontWeight: FontWeight.w600, height: 1.25)),
              const SizedBox(height: 1),
              Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: _A.muted, fontSize: 10, height: 1.25)),
            ],
          ),
        ),
      ),
    );
  }
}

class _CoreModuleTile extends StatelessWidget {
  final String title;
  final String metric;
  final String caption;
  final IconData icon;
  final Color accent;
  final VoidCallback onTap;

  const _CoreModuleTile({
    required this.title,
    required this.metric,
    required this.caption,
    required this.icon,
    required this.accent,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return _FrameCard(
      radius: 24,
      padding: const EdgeInsets.all(14),
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  gradient: const LinearGradient(begin: Alignment.topRight, end: Alignment.bottomLeft, colors: [Color(0xFF232530), Color(0xFF0D0E14)]),
                  borderRadius: BorderRadius.circular(13),
                  border: Border.all(color: const Color(0x45F3DDA0)),
                ),
                child: Icon(icon, color: _A.g1, size: 20),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _Num(
                  metric,
                  textAlign: TextAlign.end,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: accent, fontSize: 25, fontWeight: FontWeight.w300, height: 1.0),
                ),
              ),
            ],
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: _A.text, fontSize: 15.5, fontWeight: FontWeight.w600, height: 1.25)),
              const SizedBox(height: 2),
              Text(caption, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: _A.muted, fontSize: 11, height: 1.25)),
            ],
          ),
        ],
      ),
    );
  }
}

class _Sheet extends StatelessWidget {
  final String title;
  final String? subtitle;
  final Widget child;
  const _Sheet({required this.title, this.subtitle, required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.88),
      decoration: const BoxDecoration(
        gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [_A.cardTop, _A.cardBot]),
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        border: Border(top: BorderSide(color: Color(0x4DF3DDA0), width: 1.2)),
      ),
      padding: EdgeInsets.fromLTRB(18, 12, 18, 20 + MediaQuery.of(context).viewInsets.bottom + MediaQuery.of(context).padding.bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(child: Container(width: 42, height: 4, decoration: BoxDecoration(color: const Color(0x26FFFFFF), borderRadius: BorderRadius.circular(4)))),
          const SizedBox(height: 14),
          Text(title, style: const TextStyle(color: _A.g1, fontSize: 18, fontWeight: FontWeight.w600)),
          if (subtitle != null && subtitle!.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(subtitle!, style: const TextStyle(color: _A.muted, fontSize: 12)),
          ],
          const SizedBox(height: 14),
          Flexible(child: SingleChildScrollView(child: child)),
        ],
      ),
    );
  }
}

class _Btn extends StatelessWidget {
  final String label;
  final IconData? icon;
  final bool primary;
  final bool danger;
  final bool ltr;
  final bool loading;
  final Gradient? gradient;
  final Color? textColor;
  final VoidCallback? onTap;

  const _Btn({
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
    final grad = gradient ?? (primary ? _A.goldGrad : null);
    final fg = textColor ?? (primary ? _A.gDark : (danger ? _A.err : _A.g1));
    return Opacity(
      opacity: (onTap == null && !loading) ? 0.45 : 1.0,
      child: _Press(
        onTap: loading ? null : onTap,
        child: Container(
          height: 46,
          decoration: BoxDecoration(
            gradient: grad,
            color: grad == null ? _A.pill : null,
            borderRadius: BorderRadius.circular(15),
            border: grad != null ? null : Border.all(color: danger ? const Color(0x66F06458) : const Color(0x33F3DDA0)),
          ),
          child: Center(
            child: loading
                ? SizedBox(width: 19, height: 19, child: CircularProgressIndicator(strokeWidth: 2.2, color: fg))
                : Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (icon != null) ...[Icon(icon, color: fg, size: 18), const SizedBox(width: 7)],
                        Flexible(
                          child: ltr
                              ? _Num(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: fg, fontSize: 13.5, fontWeight: FontWeight.w600))
                              : Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: fg, fontSize: 13.5, fontWeight: FontWeight.w600)),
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

class _MiniPillBtn extends StatelessWidget {
  final String label;
  final Color color;
  final VoidCallback onTap;
  const _MiniPillBtn({required this.label, required this.color, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(color: color.withAlpha(28), borderRadius: BorderRadius.circular(10), border: Border.all(color: color.withAlpha(80))),
        child: Center(
          child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.w700)),
        ),
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  final String text;
  final bool ok;
  const _StatusPill({required this.text, required this.ok});

  @override
  Widget build(BuildContext context) {
    final c = ok ? _A.ok : _A.err;
    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(color: c.withAlpha(28), borderRadius: BorderRadius.circular(15)),
      child: Row(
        children: [
          Icon(ok ? Icons.check_circle_outline_rounded : Icons.warning_amber_rounded, color: c, size: 19),
          const SizedBox(width: 9),
          Expanded(child: Text(text, style: TextStyle(color: c, fontSize: 12.5, fontWeight: FontWeight.w600))),
        ],
      ),
    );
  }
}

class _Num extends StatelessWidget {
  final String text;
  final TextStyle? style;
  final TextAlign? textAlign;
  final int? maxLines;
  final TextOverflow? overflow;

  const _Num(this.text, {this.style, this.textAlign, this.maxLines, this.overflow});

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Text(
        text,
        textAlign: textAlign,
        maxLines: maxLines,
        overflow: overflow,
        style: (style ?? const TextStyle()).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
      ),
    );
  }
}
