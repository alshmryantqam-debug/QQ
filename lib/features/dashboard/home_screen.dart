import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show FontFeature;
import 'package:flutter/material.dart';
import '../../core/mikrotik/mikrotik_client.dart';
import '../../core/storage/nova_db.dart';
import '../../core/storage/router_store.dart';
import '../../core/theme/nova_theme.dart';
import '../../core/utils/router_parsers.dart';
import '../auth/login_screen.dart';
import '../billing/billing_screen.dart';
import '../hotspot/hotspot_screen.dart';
import '../pppoe/pppoe_screen.dart';
import '../towers/towers_screen.dart';

/// ============================================================================
/// NOVA LUXURY DASHBOARD (Self-Contained Drop-in UI — lib/features/dashboard/home_screen.dart)
/// Matches "نوڨا — معاينة التطبيق" obsidian & liquid-gold design language with
/// real MikroTik RouterOS v7 API telemetry, 1s live speed/clock, and inline tools.
/// ============================================================================

class _Lux {
  static const Color bg = Color(0xFF07080C);
  static const Color cardTop = Color(0xFF14161D);
  static const Color cardBot = Color(0xFF0A0B10);
  static const Color input = Color(0xFF0D0F15);

  static const Color text = Color(0xFFF4EFE4);
  static const Color muted = Color(0xFF8E8A7E);

  static const Color g1 = Color(0xFFF6E4B0);
  static const Color g2 = Color(0xFFD4AF6A);
  static const Color g3 = Color(0xFF9A7428);
  static const Color gDark = Color(0xFF241A06);

  static const Color ok = Color(0xFF3FBF8A);
  static const Color err = Color(0xFFEF6A5A);
  static const Color warn = Color(0xFFE8A64B);
  static const Color blue = Color(0xFF5B8CFF);

  static const LinearGradient gold = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [g1, g2, g3],
    stops: [0.0, 0.55, 1.0],
  );

  static const LinearGradient hairline = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [Color(0x99F6E4B0), Color(0x0DFFFFFF), Color(0x52D4AF6A)],
    stops: [0.0, 0.38, 1.0],
  );

  static const LinearGradient cardBg = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [cardTop, cardBot],
  );

  static const LinearGradient cardGoldBg = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [Color(0xFF242017), Color(0xFF121319), cardBot],
    stops: [0.0, 0.45, 1.0],
  );

  static const LinearGradient cpuGrad = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [Color(0xFFF8E8B8), Color(0xFFD4AF6A), Color(0xFFA67C2E)],
    stops: [0.0, 0.55, 1.0],
  );

  static const LinearGradient uptimeGrad = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [Color(0xFF2B1F55), Color(0xFF5A3AA8)],
  );

  static const LinearGradient voltGrad = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [Color(0xFF0A3A2B), Color(0xFF17A574)],
  );

  static const LinearGradient tempGrad = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [Color(0xFF4A210D), Color(0xFFD0662A)],
  );

  static const LinearGradient speedGrad = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [Color(0xFF0A2466), Color(0xFF2A74FF)],
  );

  static const LinearGradient waGrad = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [Color(0xFF0F4A31), Color(0xFF1FA971)],
  );

  static const LinearGradient iconBox = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [Color(0xFF232530), Color(0xFF0D0E14)],
  );
}

class _PingResult {
  final int sent;
  final int recv;
  final double avgMs;
  const _PingResult(this.sent, this.recv, this.avgMs);
}

Future<_PingResult> _pingHost(String address, {int count = 3, String interval = '300ms'}) async {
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

  String _identity = 'Nova';
  String _board = '—';
  String _version = '—';
  String _uptime = '—';

  int _cpu = 0;
  int _tempC = 0;
  bool _hasTemp = false;
  String _voltStr = '';
  int _wanPingMs = 0;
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
  final List<String> _alerts = [];

  List<String> _selectableIfaces = [];
  String _selectedIface = '';

  double _dlMbps = 0;
  double _ulMbps = 0;
  final List<double> _cpuSpark = List<double>.filled(24, 0.0, growable: true);
  final List<double> _dlSpark = List<double>.filled(24, 0.0, growable: true);
  final List<double> _dlHistory = List<double>.filled(50, 0.0, growable: true);
  final List<double> _ulHistory = List<double>.filled(50, 0.0, growable: true);
  List<(String, double)> _topIfaces = [];

  int? _clkBaseSec;
  DateTime? _clkSyncedAt;
  String _clkDateStr = '';
  String _clockDisplay = '—';
  Timer? _clockTimer;

  Map<String, (double rx, double tx)> _prevIfBytes = {};
  DateTime? _prevSnapAt;

  bool _loading = false;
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
    _shimmerCtrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 4800));
    _pulseCtrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 1800));

    if (widget.enableLivePolling) {
      _orbCtrl.repeat();
      _shimmerCtrl.repeat();
      _pulseCtrl.repeat();
      _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) => _tickClock());
      _refreshAll();
    }
  }

  @override
  void dispose() {
    _stopLive();
    _clockTimer?.cancel();
    _orbCtrl.dispose();
    _shimmerCtrl.dispose();
    _pulseCtrl.dispose();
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
      final customTowers = await NovaDb.instance.getCustomTowers();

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

      int pingMs = 0;
      bool hasPing = false;
      if (volt.isEmpty) {
        final p = await _pingHost('8.8.8.8', count: 2, interval: '250ms');
        if (p.recv > 0) {
          pingMs = p.avgMs.round();
          hasPing = true;
        }
      }

      if (!mounted) return;

      final idName = idRes.rows.isNotEmpty ? (idRes.rows.first['name'] ?? '') : '';
      final r = resRes.rows.isNotEmpty ? resRes.rows.first : const <String, String>{};
      final totHdd = parseNum(r['total-hdd-space']);
      final freeHdd = parseNum(r['free-hdd-space']);
      final hddTotMb = (totHdd / 1048576.0).round();
      final hddUsedMb = ((totHdd - freeHdd) / 1048576.0).round().clamp(0, hddTotMb > 0 ? hddTotMb : 99999);
      final hddPct = totHdd > 0 ? (((totHdd - freeHdd) / totHdd) * 100).round().clamp(0, 100) : 0;

      if (clkRes.ok && clkRes.rows.isNotEmpty) {
        final tStr = (clkRes.rows.first['time'] ?? '').trim();
        var dStr = (clkRes.rows.first['date'] ?? '').trim();
        if (RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(dStr)) {
          final p = dStr.split('-');
          dStr = '${p[2]}-${p[1]}-${p[0]}';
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
        if (type == 'ether') {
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
        _uptime = _fmtUptimeAr(r['uptime']);
        _cpu = cpuVal;
        _tempC = tempVal;
        _hasTemp = foundTemp;
        _voltStr = volt;
        _wanPingMs = pingMs;
        _hasWanPing = hasPing;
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
        _selectableIfaces = ifaceNames;
        _selectedIface = chosen;
        _alerts
          ..clear()
          ..addAll(newAlerts);
        _cpuSpark.add(cpuVal.toDouble());
        if (_cpuSpark.length > 24) _cpuSpark.removeAt(0);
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
    if (!mounted || _paused || _tickBusy || _loading) return;
    _tickBusy = true;
    try {
      final api = MikroTikClient.instance;
      final ifRes = await api.command('/interface/print', {'.proplist': 'name,rx-byte,tx-byte'}, const Duration(seconds: 6));
      final resRes = await api.command('/system/resource/print', {'.proplist': 'cpu-load,uptime'}, const Duration(seconds: 6));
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

        for (final row in ifRes.rows) {
          final name = row['name'] ?? '';
          if (name.isEmpty) continue;
          final rx = parseNum(row['rx-byte']);
          final tx = parseNum(row['tx-byte']);
          nextSnap[name] = (rx, tx);
          final prev = _prevIfBytes[name];

          if (name.startsWith('<pppoe-')) {
            activePpp++;
            if (prev != null) {
              pppDl += ((tx >= prev.$2 ? tx - prev.$2 : 0.0) * 8.0) / dt;
              pppUl += ((rx >= prev.$1 ? rx - prev.$1 : 0.0) * 8.0) / dt;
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
        _prevIfBytes = nextSnap;
        _prevSnapAt = now;

        final dlM = dlBps / 1000000.0;
        final ulM = ulBps / 1000000.0;
        final r = resRes.ok && resRes.rows.isNotEmpty ? resRes.rows.first : null;

        setState(() {
          _dlMbps = dlM;
          _ulMbps = ulM;
          _topIfaces = speeds.take(5).toList();
          if (activePpp > 0) _pppActive = activePpp;
          _dlSpark.add(dlM);
          if (_dlSpark.length > 24) _dlSpark.removeAt(0);
          _dlHistory.add(dlM);
          if (_dlHistory.length > 50) _dlHistory.removeAt(0);
          _ulHistory.add(ulM);
          if (_ulHistory.length > 50) _ulHistory.removeAt(0);
          if (r != null) {
            final c = parseIntVal(r['cpu-load']).clamp(0, 100);
            _cpu = c;
            _cpuSpark.add(c.toDouble());
            if (_cpuSpark.length > 24) _cpuSpark.removeAt(0);
            _uptime = _fmtUptimeAr(r['uptime']);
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
    _paused = true;
    _stopLive();
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => screen));
    if (!mounted) return;
    _paused = false;
    _refreshAll();
  }

  Future<void> _openSheet(Widget sheet) async {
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

  Future<void> _runScan() async {
    if (_scanning) return;
    setState(() => _scanning = true);
    if (widget.enableLivePolling) {
      _orbCtrl.duration = const Duration(milliseconds: 1000);
      _orbCtrl.repeat();
    }
    await _openSheet(const _ScannerSheet());
    if (!mounted) return;
    setState(() => _scanning = false);
    if (widget.enableLivePolling) {
      _orbCtrl.duration = const Duration(seconds: 9);
      _orbCtrl.repeat();
    }
  }

  void _openWanPicker() {
    if (_selectableIfaces.isEmpty) {
      showNovaToast(context, 'اضغط تحديث لتحميل قائمة الواجهات');
      return;
    }
    _openSheet(_SheetShell(
      title: 'اختر خط السحب (WAN)',
      subtitle: 'الواجهة المعروضة في بطاقة سرعة النت والمخطط الحي',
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
              onTap: () {
                setState(() {
                  _selectedIface = name;
                  _dlSpark.fillRange(0, _dlSpark.length, 0.0);
                });
                Navigator.of(context).pop();
              },
            ),
          );
        }).toList(),
      ),
    ));
  }

  void _openAlertsSheet() {
    _openSheet(_SheetShell(
      title: 'التنبيهات',
      subtitle: 'حالة المعالج والحرارة ومنافذ الراوتر',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_alerts.isEmpty)
            const _AlertBanner(text: 'كل شيء سليم — لا تنبيهات حالية', ok: true)
          else
            ..._alerts.map((a) => _AlertBanner(text: a, ok: false)),
          const SizedBox(height: 8),
          _LuxBtn(
            label: 'عرض آخر سجلات الراوتر',
            icon: Icons.receipt_long_rounded,
            onTap: () {
              Navigator.of(context).pop();
              _openSheet(const _RouterListSheet(
                title: 'آخر سجلات الراوتر',
                path: '/log/print',
                titleKey: 'message',
                subKey: 'time',
                reverse: true,
              ));
            },
          ),
        ],
      ),
    ));
  }

  void _switchRouter() {
    _stopLive();
    MikroTikClient.instance.disconnect();
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => const LoginScreen(autoConnect: false)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final wanLabel = _selectedIface.isNotEmpty ? _selectedIface : 'WAN';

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
        backgroundColor: _Lux.bg,
        body: _LuxBackdrop(
          child: SafeArea(
            child: Column(
              children: [
                // ===========================================================
                // 1. STICKY GLASS TOP BAR (Exact HTML .top-bar)
                // ===========================================================
                Container(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                  decoration: const BoxDecoration(
                    color: Color(0xB807080C),
                    border: Border(bottom: BorderSide(color: Color(0x2ED4AF6A), width: 1)),
                  ),
                  child: Row(
                    children: [
                      _TopBadgeBtn(
                        icon: Icons.grid_view_rounded,
                        gold: true,
                        onTap: _loading ? null : _refreshAll,
                      ),
                      const SizedBox(width: 11),
                      Expanded(
                        child: _NumText(
                          _identity,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: _Lux.text,
                            fontSize: 19,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      _TopBadgeBtn(
                        icon: Icons.notifications_none_rounded,
                        dot: _alerts.isNotEmpty,
                        onTap: _openAlertsSheet,
                      ),
                      const SizedBox(width: 8),
                      _TopBadgeBtn(
                        icon: Icons.logout_rounded,
                        onTap: _switchRouter,
                      ),
                    ],
                  ),
                ),

                // ===========================================================
                // 2. MAIN SCROLLABLE BODY
                // ===========================================================
                Expanded(
                  child: RefreshIndicator(
                    color: _Lux.g1,
                    backgroundColor: _Lux.cardTop,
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
                                color: const Color(0x1FEF6A5A),
                                borderRadius: BorderRadius.circular(16),
                              ),
                              child: Row(
                                children: [
                                  const Icon(Icons.warning_amber_rounded, color: _Lux.err, size: 19),
                                  const SizedBox(width: 8),
                                  Expanded(child: Text(_error, style: const TextStyle(color: _Lux.err, fontSize: 12.5))),
                                  TextButton(
                                    onPressed: _refreshAll,
                                    child: const Text('إعادة', style: TextStyle(color: _Lux.g1, fontWeight: FontWeight.w700)),
                                  ),
                                ],
                              ),
                            ),
                          ],

                          // -------------------------------------------------
                          // EXACT 2-COLUMN BENTO GRID (height 368px)
                          // -------------------------------------------------
                          SizedBox(
                            height: 368,
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                // RIGHT COLUMN (RTL col 1): CPU (12) + Uptime (6) + Model (6) + Storage (7)
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.stretch,
                                    children: [
                                      // CPU Gold Card with subtle animated shimmer + sparkline
                                      Expanded(
                                        flex: 12,
                                        child: _GlassBento(
                                          gradient: _Lux.cpuGrad,
                                          borderColor: const Color(0x66FFFFFF),
                                          glowColor: const Color(0x4AD4AF6A),
                                          child: Stack(
                                            fit: StackFit.expand,
                                            children: [
                                              AnimatedBuilder(
                                                animation: _shimmerCtrl,
                                                builder: (_, __) {
                                                  final t = _shimmerCtrl.value;
                                                  final x = 2.4 - (t * 4.8);
                                                  return IgnorePointer(
                                                    child: DecoratedBox(
                                                      decoration: BoxDecoration(
                                                        gradient: LinearGradient(
                                                          begin: Alignment(x - 0.6, -1),
                                                          end: Alignment(x + 0.6, 1),
                                                          colors: const [
                                                            Color(0x00FFFFFF),
                                                            Color(0x55FFFFFF),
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
                                                  painter: _SparkPainter(_cpuSpark, const Color(0xFF3A2A0A), 10),
                                                ),
                                              ),
                                              Center(
                                                child: Column(
                                                  mainAxisSize: MainAxisSize.min,
                                                  children: [
                                                    const Text(
                                                      'المعالج',
                                                      style: TextStyle(color: Color(0xFF21180A), fontSize: 13, fontWeight: FontWeight.w600),
                                                    ),
                                                    _NumText(
                                                      '$_cpu%',
                                                      style: const TextStyle(
                                                        color: Color(0xFF21180A),
                                                        fontSize: 52,
                                                        fontWeight: FontWeight.w200,
                                                        height: 1.04,
                                                        letterSpacing: -2,
                                                      ),
                                                    ),
                                                    const SizedBox(height: 8),
                                                  ],
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 10),

                                      // Uptime Royal Purple Card
                                      Expanded(
                                        flex: 6,
                                        child: _GlassBento(
                                          gradient: _Lux.uptimeGrad,
                                          glowColor: const Color(0x455A3AA8),
                                          child: Padding(
                                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                            child: Column(
                                              mainAxisAlignment: MainAxisAlignment.center,
                                              children: [
                                                const Text('مدة التشغيل', style: TextStyle(color: Color(0xFFD9CCFF), fontSize: 11, fontWeight: FontWeight.w500)),
                                                const SizedBox(height: 3),
                                                Text(
                                                  _uptime,
                                                  maxLines: 1,
                                                  overflow: TextOverflow.ellipsis,
                                                  textAlign: TextAlign.center,
                                                  style: const TextStyle(color: Colors.white, fontSize: 13.5, fontWeight: FontWeight.w600),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 10),

                                      // Model & Version Hairline Card
                                      Expanded(
                                        flex: 6,
                                        child: _HairlineCard(
                                          radius: 24,
                                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                                          child: Column(
                                            mainAxisAlignment: MainAxisAlignment.center,
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              _NumText(
                                                _board,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(color: _Lux.text, fontSize: 12.5, fontWeight: FontWeight.w600),
                                              ),
                                              const SizedBox(height: 2),
                                              _NumText(
                                                _version,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(color: _Lux.g2, fontSize: 11, fontWeight: FontWeight.w500),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 10),

                                      // Storage Hairline Card with Golden Fill Bar
                                      Expanded(
                                        flex: 7,
                                        child: _HairlineCard(
                                          radius: 24,
                                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                          child: Column(
                                            mainAxisAlignment: MainAxisAlignment.center,
                                            crossAxisAlignment: CrossAxisAlignment.stretch,
                                            children: [
                                              Text(
                                                _hddTotalMb > 0 ? 'التخزين المستخدم $_hddUsedMb من $_hddTotalMb م' : 'التخزين',
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(color: _Lux.muted, fontSize: 10, fontWeight: FontWeight.w500),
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
                                                          decoration: const BoxDecoration(
                                                            gradient: LinearGradient(colors: [_Lux.g3, _Lux.g1]),
                                                            borderRadius: BorderRadius.all(Radius.circular(10)),
                                                            boxShadow: [BoxShadow(color: Color(0x88D4AF6A), blurRadius: 12)],
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                    _NumText(
                                                      '$_hddPct%',
                                                      style: const TextStyle(color: _Lux.gDark, fontSize: 10.5, fontWeight: FontWeight.w700),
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

                                // LEFT COLUMN (RTL col 2): [Volt+Temp] (6) + Speed (12) + [WAN+SpeedTest] (6)
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.stretch,
                                    children: [
                                      // Volt (Emerald) + Temp (Copper)
                                      Expanded(
                                        flex: 6,
                                        child: Row(
                                          crossAxisAlignment: CrossAxisAlignment.stretch,
                                          children: [
                                            Expanded(
                                              child: _GlassBento(
                                                gradient: _Lux.voltGrad,
                                                glowColor: const Color(0x4517A574),
                                                child: Column(
                                                  mainAxisAlignment: MainAxisAlignment.center,
                                                  children: [
                                                    Text(
                                                      _voltStr.isNotEmpty ? 'الفولت' : 'بنج',
                                                      style: const TextStyle(color: Color(0xFFC6F5E2), fontSize: 11, fontWeight: FontWeight.w500),
                                                    ),
                                                    const SizedBox(height: 2),
                                                    _NumText(
                                                      _voltStr.isNotEmpty
                                                          ? _voltStr
                                                          : (_hasWanPing ? '${_wanPingMs}ms' : '—'),
                                                      maxLines: 1,
                                                      overflow: TextOverflow.ellipsis,
                                                      style: const TextStyle(color: Colors.white, fontSize: 14.5, fontWeight: FontWeight.w600),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 10),
                                            Expanded(
                                              child: _GlassBento(
                                                gradient: _Lux.tempGrad,
                                                glowColor: const Color(0x45D0662A),
                                                child: Column(
                                                  mainAxisAlignment: MainAxisAlignment.center,
                                                  children: [
                                                    _NumText(
                                                      _hasTemp ? '$_tempC' : '—',
                                                      style: const TextStyle(color: Colors.white, fontSize: 28, fontWeight: FontWeight.w300, height: 1.05),
                                                    ),
                                                    const Text('مئوية', style: TextStyle(color: Color(0xFFFFE0CB), fontSize: 10, fontWeight: FontWeight.w500)),
                                                  ],
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(height: 10),

                                      // Blue Live Speed Card (tap opens 3-min dual chart!)
                                      Expanded(
                                        flex: 12,
                                        child: GestureDetector(
                                          onTap: () => _openSheet(_TrafficSheet(
                                            ifaceName: wanLabel,
                                            dlSamples: List<double>.from(_dlHistory),
                                            ulSamples: List<double>.from(_ulHistory),
                                            topIfaces: _topIfaces,
                                          )),
                                          child: _GlassBento(
                                            gradient: _Lux.speedGrad,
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
                                                    painter: _SparkPainter(_dlSpark, const Color(0xFFCFE0FF), 1.0),
                                                  ),
                                                ),
                                                Center(
                                                  child: Padding(
                                                    padding: const EdgeInsets.symmetric(horizontal: 8),
                                                    child: Column(
                                                      mainAxisSize: MainAxisSize.min,
                                                      children: [
                                                        const Text('سرعة النت', style: TextStyle(color: Color(0xFFCFE0FF), fontSize: 12, fontWeight: FontWeight.w500)),
                                                        const SizedBox(height: 2),
                                                        Directionality(
                                                          textDirection: TextDirection.ltr,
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
                                                        const SizedBox(height: 4),
                                                        Directionality(
                                                          textDirection: TextDirection.ltr,
                                                          child: Row(
                                                            mainAxisSize: MainAxisSize.min,
                                                            children: [
                                                              const Icon(Icons.arrow_upward_rounded, color: _Lux.g1, size: 14),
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

                                      // Bottom Row: WAN Selector + Real 3s Speed Test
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
                                                    const SizedBox(height: 5),
                                                    _NumText(
                                                      wanLabel,
                                                      maxLines: 1,
                                                      overflow: TextOverflow.ellipsis,
                                                      style: const TextStyle(color: _Lux.text, fontSize: 10.5, fontWeight: FontWeight.w600),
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
                                                child: const Column(
                                                  mainAxisAlignment: MainAxisAlignment.center,
                                                  children: [
                                                    _GoldIcon(Icons.speed_rounded, size: 22),
                                                    SizedBox(height: 5),
                                                    Text(
                                                      'قياس السرعة',
                                                      maxLines: 1,
                                                      overflow: TextOverflow.ellipsis,
                                                      style: TextStyle(color: _Lux.text, fontSize: 10, fontWeight: FontWeight.w600),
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

                          const SizedBox(height: 12),

                          // -------------------------------------------------
                          // NETWORK TIME BAR WITH PULSING GOLD DOT
                          // -------------------------------------------------
                          _HairlineCard(
                            radius: 18,
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                AnimatedBuilder(
                                  animation: _pulseCtrl,
                                  builder: (_, __) {
                                    final p = _pulseCtrl.value;
                                    return Container(
                                      width: 8,
                                      height: 8,
                                      decoration: BoxDecoration(
                                        color: _Lux.g2,
                                        shape: BoxShape.circle,
                                        boxShadow: [
                                          BoxShadow(
                                            color: _Lux.g2.withAlpha(((1.0 - p) * 190).round()),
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
                                    style: const TextStyle(color: _Lux.muted, fontSize: 12, fontWeight: FontWeight.w500, letterSpacing: 0.4),
                                  ),
                                ),
                              ],
                            ),
                          ),

                          const SizedBox(height: 30),

                          // -------------------------------------------------
                          // CENTERPIECE SPINNING CONIC GOLD ORB
                          // -------------------------------------------------
                          Center(
                            child: GestureDetector(
                              onTap: _runScan,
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
                                      child: CustomPaint(size: const Size(198, 198), painter: _DashedHaloPainter()),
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
                                        decoration: const BoxDecoration(
                                          shape: BoxShape.circle,
                                          gradient: SweepGradient(
                                            colors: [_Lux.g3, _Lux.g1, Color(0xFFFFF6DC), _Lux.g2, _Lux.g3],
                                          ),
                                          boxShadow: [
                                            BoxShadow(color: Color(0x8CD4AF6A), blurRadius: 48, spreadRadius: -6),
                                          ],
                                        ),
                                      ),
                                    ),
                                    Container(
                                      width: 164,
                                      height: 164,
                                      decoration: const BoxDecoration(
                                        shape: BoxShape.circle,
                                        gradient: RadialGradient(
                                          center: Alignment(0, -0.45),
                                          radius: 0.9,
                                          colors: [Color(0xFF241D10), _Lux.bg],
                                        ),
                                      ),
                                      child: Center(
                                        child: SizedBox(
                                          width: 118,
                                          child: ShaderMask(
                                            blendMode: BlendMode.srcIn,
                                            shaderCallback: (b) => const LinearGradient(
                                              begin: Alignment.topCenter,
                                              end: Alignment.bottomCenter,
                                              colors: [Colors.white, _Lux.g1],
                                            ).createShader(b),
                                            child: Text(
                                              _scanning ? 'جارٍ الفحص…' : 'البحث عن المشاكل',
                                              textAlign: TextAlign.center,
                                              style: const TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w600, height: 1.35),
                                            ),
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
                                          gradient: _Lux.gold,
                                          borderRadius: BorderRadius.circular(19),
                                          border: Border.all(color: _Lux.bg, width: 3),
                                          boxShadow: const [
                                            BoxShadow(color: Color(0x99D4AF6A), blurRadius: 22, spreadRadius: -4, offset: Offset(0, 8)),
                                          ],
                                        ),
                                        child: const Icon(Icons.search_rounded, color: _Lux.gDark, size: 27),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),

                          const SizedBox(height: 34),

                          // -------------------------------------------------
                          // EXACT SERVICES 2x2 GRID (HTML .services-grid)
                          // -------------------------------------------------
                          _gridPair(
                            _ServiceCard(
                              title: 'الأكتف',
                              sub: '${_pppActive + _hsActive}',
                              icon: Icons.smartphone_rounded,
                              goldTint: true,
                              onTap: () => _openRoute(const PppoeScreen()),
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
                              onTap: () => _openSheet(const _RouterListSheet(
                                title: 'يوزر منجر / الباقات',
                                path: '/ppp/profile/print',
                                titleKey: 'name',
                                subKey: 'rate-limit',
                              )),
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
                              title: 'الإضافات',
                              icon: Icons.bar_chart_rounded,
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
                              icon: Icons.show_chart_rounded,
                              outlineBox: true,
                              onTap: () => _openRoute(const BillingScreen()),
                            ),
                            _ServiceCard(
                              title: 'الاشعارات',
                              sub: _alerts.isNotEmpty ? '${_alerts.length} تنبيه' : '',
                              icon: Icons.send_rounded,
                              goldTint: true,
                              onTap: _openAlertsSheet,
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

                          const SizedBox(height: 12),

                          // Full-width row: Towers Command Room (.s-full)
                          _HairlineCard(
                            radius: 26,
                            goldTint: true,
                            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
                            onTap: () => _openRoute(const TowersScreen()),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      const Text('غرفة الأبراج والعملاء', style: TextStyle(color: _Lux.text, fontSize: 15, fontWeight: FontWeight.w600)),
                                      const SizedBox(height: 4),
                                      Text(
                                        _towersCount > 0 ? '$_towersCount برج مسجّل • إدارة القطاعات والربط الجماعي' : 'إدارة الأبراج والربط الجماعي للمشتركين',
                                        style: const TextStyle(color: _Lux.muted, fontSize: 12),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 12),
                                const _IconPod(icon: Icons.cell_tower_rounded),
                              ],
                            ),
                          ),

                          const SizedBox(height: 12),

                          // Full-width centered card: Interfaces (.s-full-col)
                          _HairlineCard(
                            radius: 26,
                            goldTint: true,
                            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 20),
                            onTap: () => _openSheet(const _InterfacesSheet()),
                            child: Column(
                              children: [
                                const Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    _IconPod(icon: Icons.cable_rounded, size: 54, iconSize: 26),
                                    SizedBox(width: 12),
                                    _IconPod(icon: Icons.settings_ethernet_rounded, size: 54, iconSize: 26),
                                  ],
                                ),
                                const SizedBox(height: 12),
                                const Text('الواجهات', style: TextStyle(color: _Lux.text, fontSize: 16, fontWeight: FontWeight.w600)),
                                const SizedBox(height: 4),
                                Text(
                                  '$_etherUp من $_etherTotal تعمل',
                                  style: const TextStyle(color: _Lux.g2, fontSize: 15, fontWeight: FontWeight.w500),
                                ),
                              ],
                            ),
                          ),

                          const SizedBox(height: 36),

                          // -------------------------------------------------
                          // METALLIC GOLD FOOTER (.cloud-footer)
                          // -------------------------------------------------
                          Column(
                            children: [
                              ShaderMask(
                                blendMode: BlendMode.srcIn,
                                shaderCallback: (b) => const LinearGradient(colors: [_Lux.g3, _Lux.g1, _Lux.g3]).createShader(b),
                                child: const _NumText(
                                  'Nova',
                                  style: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w600),
                                ),
                              ),
                              const SizedBox(height: 5),
                              Text(
                                'متصل مباشرة بالراوتر عبر API (${widget.routerProfile.host})',
                                textAlign: TextAlign.center,
                                style: const TextStyle(color: _Lux.muted, fontSize: 12),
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
    );
  }

  Widget _gridPair(Widget right, Widget left) {
    return SizedBox(
      height: 158,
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
 * VISUAL PRIMITIVES (Exact CSS Translations)
 * ==========================================================================*/

class _LuxBackdrop extends StatelessWidget {
  final Widget child;
  const _LuxBackdrop({required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      color: _Lux.bg,
      child: Stack(
        fit: StackFit.expand,
        children: [
          const Positioned.fill(child: IgnorePointer(child: CustomPaint(painter: _AmbientPainter()))),
          child,
        ],
      ),
    );
  }
}

class _AmbientPainter extends CustomPainter {
  const _AmbientPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final top = Paint()
      ..shader = const RadialGradient(
        center: Alignment(0, -1.05),
        radius: 0.95,
        colors: [Color(0x38D4AF6A), Color(0x00D4AF6A)],
      ).createShader(Rect.fromLTWH(0, 0, size.width, size.height * 0.55));
    canvas.drawRect(Rect.fromLTWH(0, 0, size.width, size.height * 0.55), top);

    final left = Paint()
      ..shader = const RadialGradient(
        center: Alignment(-1.0, 0.0),
        radius: 0.78,
        colors: [Color(0x1F9A7428), Color(0x009A7428)],
      ).createShader(Rect.fromLTWH(0, size.height * 0.15, size.width, size.height * 0.55));
    canvas.drawRect(Rect.fromLTWH(0, size.height * 0.15, size.width, size.height * 0.55), left);

    final right = Paint()
      ..shader = const RadialGradient(
        center: Alignment(1.0, 0.5),
        radius: 0.8,
        colors: [Color(0x1A5B8CFF), Color(0x005B8CFF)],
      ).createShader(Rect.fromLTWH(0, size.height * 0.45, size.width, size.height * 0.55));
    canvas.drawRect(Rect.fromLTWH(0, size.height * 0.45, size.width, size.height * 0.55), right);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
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
    return ShaderMask(
      blendMode: BlendMode.srcIn,
      shaderCallback: (b) => const LinearGradient(
        begin: Alignment.topRight,
        end: Alignment.bottomLeft,
        colors: [_Lux.g1, _Lux.g3],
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
  final VoidCallback? onTap;

  const _HairlineCard({
    required this.child,
    this.radius = 22,
    this.padding = const EdgeInsets.all(14),
    this.goldTint = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final inner = Container(
      decoration: BoxDecoration(
        gradient: _Lux.hairline,
        borderRadius: BorderRadius.circular(radius),
        boxShadow: const [
          BoxShadow(color: Color(0x99000000), blurRadius: 24, spreadRadius: -10, offset: Offset(0, 14)),
        ],
      ),
      padding: const EdgeInsets.all(1.0),
      child: Container(
        decoration: BoxDecoration(
          gradient: goldTint ? _Lux.cardGoldBg : _Lux.cardBg,
          borderRadius: BorderRadius.circular(radius - 1),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(padding: padding, child: child),
      ),
    );
    if (onTap == null) return inner;
    return Material(
      color: Colors.transparent,
      child: InkWell(onTap: onTap, borderRadius: BorderRadius.circular(radius), child: inner),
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
    final Widget box = gold
        ? Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              gradient: _Lux.gold,
              borderRadius: BorderRadius.circular(14),
              boxShadow: const [BoxShadow(color: Color(0x75D4AF6A), blurRadius: 18, spreadRadius: -4, offset: Offset(0, 6))],
            ),
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: onTap,
                borderRadius: BorderRadius.circular(14),
                child: Icon(icon, size: 22, color: _Lux.gDark),
              ),
            ),
          )
        : Container(
            width: 42,
            height: 42,
            padding: const EdgeInsets.all(1),
            decoration: BoxDecoration(gradient: _Lux.hairline, borderRadius: BorderRadius.circular(14)),
            child: Container(
              decoration: BoxDecoration(gradient: _Lux.cardBg, borderRadius: BorderRadius.circular(13)),
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: onTap,
                  borderRadius: BorderRadius.circular(13),
                  child: Icon(icon, size: 20, color: _Lux.g2),
                ),
              ),
            ),
          );

    return Stack(
      clipBehavior: Clip.none,
      children: [
        box,
        if (dot)
          Positioned(
            top: 7,
            left: 8,
            child: Container(
              width: 9,
              height: 9,
              decoration: BoxDecoration(
                color: _Lux.err,
                shape: BoxShape.circle,
                border: Border.all(color: const Color(0xFF0D0E14), width: 1.8),
              ),
            ),
          ),
      ],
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
    this.size = 62,
    this.iconSize = 29,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: waStyle ? _Lux.waGrad : (outlineBox ? null : _Lux.iconBox),
        color: outlineBox ? Colors.transparent : null,
        borderRadius: BorderRadius.circular(size * 0.34),
        border: Border.all(
          color: outlineBox ? _Lux.g2 : (waStyle ? const Color(0x40FFFFFF) : const Color(0x4DF6E4B0)),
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
    return _HairlineCard(
      radius: 26,
      goldTint: goldTint,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 14),
      onTap: onTap,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          _IconPod(icon: icon, outlineBox: outlineBox, waStyle: waStyle),
          const SizedBox(height: 11),
          Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: const TextStyle(color: _Lux.text, fontSize: 15, fontWeight: FontWeight.w600),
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
                    style: const TextStyle(color: _Lux.g2, fontSize: 14, fontWeight: FontWeight.w500),
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }
}

class _SparkPainter extends CustomPainter {
  final List<double> data;
  final Color color;
  final double minMax;
  _SparkPainter(this.data, this.color, this.minMax);

  @override
  void paint(Canvas canvas, Size size) {
    if (data.length < 2) return;
    double mx = minMax;
    for (final v in data) {
      if (v > mx) mx = v;
    }
    final line = Path();
    final fill = Path();
    final dx = size.width / (data.length - 1);
    for (int i = 0; i < data.length; i++) {
      final x = i * dx;
      final y = size.height - 2 - (data[i] / mx).clamp(0.0, 1.0) * (size.height - 6);
      if (i == 0) {
        line.moveTo(x, y);
        fill.moveTo(x, size.height);
        fill.lineTo(x, y);
      } else {
        line.lineTo(x, y);
        fill.lineTo(x, y);
      }
    }
    fill.lineTo(size.width, size.height);
    fill.close();
    canvas.drawPath(fill, Paint()..color = color.withAlpha(46));
    canvas.drawPath(
      line,
      Paint()
        ..color = color
        ..strokeWidth = 1.5
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(covariant _SparkPainter oldDelegate) => true;
}

class _DashedHaloPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    final r = (size.width / 2) - 1;
    final p = Paint()
      ..color = const Color(0x59D4AF6A)
      ..strokeWidth = 1.1
      ..style = PaintingStyle.stroke;
    const n = 48;
    const step = (2 * math.pi) / n;
    for (int i = 0; i < n; i++) {
      canvas.drawArc(Rect.fromCircle(center: c, radius: r), i * step, step * 0.5, false, p);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/* ============================================================================
 * SELF-CONTAINED LUXURY SHEETS (Traffic, SpeedTest, Scanner, Interfaces,
 * Neighbors, Tools/CLI, Backup, WhatsApp)
 * ==========================================================================*/

class _SheetShell extends StatelessWidget {
  final String title;
  final String? subtitle;
  final Widget child;
  final double? maxHeightFraction;

  const _SheetShell({required this.title, this.subtitle, required this.child, this.maxHeightFraction});

  @override
  Widget build(BuildContext context) {
    final maxH = MediaQuery.of(context).size.height * (maxHeightFraction ?? 0.86);
    return Container(
      constraints: BoxConstraints(maxHeight: maxH),
      decoration: const BoxDecoration(
        gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [_Lux.cardTop, _Lux.cardBot]),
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
          Text(title, style: const TextStyle(color: _Lux.g1, fontSize: 19, fontWeight: FontWeight.w600)),
          if (subtitle != null && subtitle!.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(subtitle!, style: const TextStyle(color: _Lux.muted, fontSize: 12.5)),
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
  final VoidCallback? onTap;

  const _LuxBtn({
    required this.label,
    this.icon,
    this.primary = false,
    this.danger = false,
    this.ltr = false,
    this.loading = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final fg = primary ? _Lux.gDark : (danger ? _Lux.err : _Lux.g1);
    return Container(
      height: 46,
      decoration: BoxDecoration(
        gradient: primary ? _Lux.gold : null,
        color: primary ? null : const Color(0xFF12141B),
        borderRadius: BorderRadius.circular(16),
        border: primary ? null : Border.all(color: danger ? const Color(0x66EF6A5A) : const Color(0x33F6E4B0)),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: loading ? null : onTap,
          borderRadius: BorderRadius.circular(16),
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
  const _AlertBanner({required this.text, required this.ok});

  @override
  Widget build(BuildContext context) {
    final col = ok ? _Lux.ok : _Lux.err;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
      decoration: BoxDecoration(color: col.withAlpha(30), borderRadius: BorderRadius.circular(15)),
      child: Row(
        children: [
          Icon(ok ? Icons.check_circle_outline_rounded : Icons.warning_amber_rounded, color: col, size: 19),
          const SizedBox(width: 9),
          Expanded(child: Text(text, style: TextStyle(color: col, fontSize: 13, fontWeight: FontWeight.w500))),
        ],
      ),
    );
  }
}

class _TrafficSheet extends StatelessWidget {
  final String ifaceName;
  final List<double> dlSamples;
  final List<double> ulSamples;
  final List<(String, double)> topIfaces;

  const _TrafficSheet({
    required this.ifaceName,
    required this.dlSamples,
    required this.ulSamples,
    required this.topIfaces,
  });

  @override
  Widget build(BuildContext context) {
    final curDl = dlSamples.isNotEmpty ? dlSamples.last : 0.0;
    final curUl = ulSamples.isNotEmpty ? ulSamples.last : 0.0;
    final peak = dlSamples.isEmpty ? 0.0 : dlSamples.reduce(math.max);
    final avg = dlSamples.isEmpty ? 0.0 : dlSamples.reduce((a, b) => a + b) / dlSamples.length;

    return _SheetShell(
      title: 'حركة الإنترنت المباشرة',
      subtitle: '$ifaceName — القراءات الحية المسجلة',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 140,
            child: CustomPaint(painter: _DualWavePainter(dlSamples, ulSamples), size: const Size(double.infinity, 140)),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: _HairlineCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('تنزيل الآن', style: TextStyle(color: _Lux.g2, fontSize: 12.5, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 4),
                      _NumText('${curDl.toStringAsFixed(1)} Mbps', style: const TextStyle(color: _Lux.g1, fontSize: 22, fontWeight: FontWeight.w300)),
                      const SizedBox(height: 3),
                      Text('الذروة ${peak.toStringAsFixed(1)} • المتوسط ${avg.toStringAsFixed(1)}', style: const TextStyle(color: _Lux.muted, fontSize: 11), maxLines: 1, overflow: TextOverflow.ellipsis),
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
                      const Text('رفع الآن', style: TextStyle(color: _Lux.g2, fontSize: 12.5, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 4),
                      _NumText('${curUl.toStringAsFixed(1)} Mbps', style: const TextStyle(color: Color(0xFF7AA2FF), fontSize: 22, fontWeight: FontWeight.w300)),
                      const SizedBox(height: 3),
                      const Text('مباشر من الراوتر', style: TextStyle(color: _Lux.muted, fontSize: 11)),
                    ],
                  ),
                ),
              ),
            ],
          ),
          if (topIfaces.isNotEmpty) ...[
            const SizedBox(height: 16),
            const Text('أنشط الواجهات', style: TextStyle(color: _Lux.g2, fontSize: 14, fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            ...topIfaces.map((it) => Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Row(
                    children: [
                      Expanded(child: _NumText(it.$1, style: const TextStyle(color: _Lux.text, fontSize: 13.5))),
                      _NumText(fmtMbps(it.$2), style: const TextStyle(color: _Lux.muted, fontSize: 13)),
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
  _DualWavePainter(this.dl, this.ul);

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
          p.lineTo(x, y);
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
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x59F6E4B0), Color(0x00F6E4B0)],
        ).createShader(Rect.fromLTWH(0, 0, size.width, size.height)),
    );
    canvas.drawPath(dlP, Paint()..color = _Lux.g1..strokeWidth = 2.0..style = PaintingStyle.stroke..strokeJoin = StrokeJoin.round);
    if (ul.length >= 2) {
      canvas.drawPath(build(ul), Paint()..color = _Lux.blue..strokeWidth = 1.8..style = PaintingStyle.stroke..strokeJoin = StrokeJoin.round);
    }
  }

  @override
  bool shouldRepaint(covariant _DualWavePainter oldDelegate) => true;
}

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
    return _SheetShell(
      title: 'نتيجة القياس',
      subtitle: '${widget.ifaceName} — متوسط 3 ثوانٍ للحمل الفعلي الجاري على الخط',
      child: _running
          ? const Padding(
              padding: EdgeInsets.symmetric(vertical: 28),
              child: Column(
                children: [
                  CircularProgressIndicator(color: _Lux.g1),
                  SizedBox(height: 12),
                  Text('جارٍ القياس…', style: TextStyle(color: _Lux.g1, fontWeight: FontWeight.w600)),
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
                                const Text('تنزيل', style: TextStyle(color: _Lux.g2, fontSize: 13, fontWeight: FontWeight.w600)),
                                const SizedBox(height: 6),
                                _NumText('${_dl.toStringAsFixed(1)} Mbps', style: const TextStyle(color: _Lux.g1, fontSize: 22, fontWeight: FontWeight.w300)),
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
                                const Text('رفع', style: TextStyle(color: _Lux.g2, fontSize: 13, fontWeight: FontWeight.w600)),
                                const SizedBox(height: 6),
                                _NumText('${_ul.toStringAsFixed(1)} Mbps', style: const TextStyle(color: Color(0xFF7AA2FF), fontSize: 22, fontWeight: FontWeight.w300)),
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
                          const Text('زمن الاستجابة 8.8.8.8', style: TextStyle(color: _Lux.g2, fontSize: 13.5, fontWeight: FontWeight.w600)),
                          _NumText(_ping, style: const TextStyle(color: _Lux.g1, fontSize: 22, fontWeight: FontWeight.w300)),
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

class _ScannerSheet extends StatefulWidget {
  const _ScannerSheet();
  @override
  State<_ScannerSheet> createState() => _ScannerSheetState();
}

class _ScannerSheetState extends State<_ScannerSheet> {
  bool _running = true;
  final List<(bool, String)> _items = [];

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
        _items.add((cpu <= 80, cpu > 80 ? 'المعالج مرتفع $cpu%' : 'المعالج طبيعي $cpu%'));
        _items.add((mem <= 90, mem > 90 ? 'الذاكرة شبه ممتلئة $mem%' : 'الذاكرة $mem%'));
        _items.add((dk <= 90, dk > 90 ? 'التخزين ممتلئ $dk%' : 'التخزين $dk%'));
      }
      final hl = await api.command('/system/health/print');
      for (final h in hl.rows) {
        final n = (h['name'] ?? '').toLowerCase();
        final v = h['value'] ?? h['temperature'] ?? '';
        if ((n.contains('temp') || (h['temperature'] ?? '').isNotEmpty) && v.isNotEmpty) {
          final tv = parseIntVal(v);
          _items.add((tv <= 70, tv > 70 ? 'الحرارة مرتفعة $tv°' : 'الحرارة $tv°'));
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
        _items.add((dn.isEmpty, dn.isEmpty ? 'كل المنافذ المفعّلة تعمل' : 'منافذ متوقفة: ${dn.join('، ')}'));
      }
      final rt = await api.command('/ip/route/print', {'?dst-address': '0.0.0.0/0', '?active': 'true'});
      _items.add((rt.ok && rt.rows.isNotEmpty, rt.ok && rt.rows.isNotEmpty ? 'مسار الإنترنت الافتراضي نشط' : 'لا يوجد مسار افتراضي نشط'));

      final p = await _pingHost('8.8.8.8', count: 4, interval: '250ms');
      _items.add((p.recv == p.sent, p.recv == p.sent ? 'الإنترنت سليم (${p.recv}/${p.sent} • ${p.avgMs.round()}ms)' : (p.recv > 0 ? 'فقد حزم: وصل ${p.recv} من ${p.sent}' : 'لا اتصال بالإنترنت')));
    } catch (e) {
      _items.add((false, 'تعذر إكمال الفحص: $e'));
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bad = _items.where((e) => !e.$1).length;
    return _SheetShell(
      title: _running ? 'جارٍ فحص الشبكة…' : (bad > 0 ? '$bad مشكلة تحتاج انتباهك' : 'الشبكة سليمة ✓'),
      child: _running
          ? const Padding(padding: EdgeInsets.symmetric(vertical: 28), child: Center(child: CircularProgressIndicator(color: _Lux.g1)))
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ..._items.map((e) => _AlertBanner(text: e.$2, ok: e.$1)),
                const SizedBox(height: 8),
                _LuxBtn(label: 'إعادة الفحص', icon: Icons.refresh_rounded, primary: true, onTap: _scan),
              ],
            ),
    );
  }
}

class _InterfacesSheet extends StatefulWidget {
  const _InterfacesSheet();
  @override
  State<_InterfacesSheet> createState() => _InterfacesSheetState();
}

class _InterfacesSheetState extends State<_InterfacesSheet> {
  bool _loading = true;
  List<Map<String, String>> _rows = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final r = await MikroTikClient.instance.command('/interface/print', {'.proplist': '.id,name,type,running,disabled,rx-byte,tx-byte'});
    if (!mounted) return;
    setState(() {
      _rows = r.ok ? r.rows.where((x) => !(x['name'] ?? '').startsWith('<pppoe-')).toList() : [];
      _loading = false;
    });
  }

  Future<void> _toggle(Map<String, String> row) async {
    final id = row['.id'] ?? '';
    if (id.isEmpty) return;
    final dis = isRouterTrue(row['disabled']);
    final r = await MikroTikClient.instance.command('/interface/set', {'.id': id, 'disabled': dis ? 'no' : 'yes'});
    if (mounted) {
      showNovaToast(context, r.ok ? (dis ? 'تم التفعيل ✓' : 'تم التعطيل ✓') : r.error, error: !r.ok);
      if (r.ok) _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    double maxB = 1;
    for (final r in _rows) {
      final sum = parseNum(r['rx-byte']) + parseNum(r['tx-byte']);
      if (sum > maxB) maxB = sum;
    }
    return _SheetShell(
      title: 'الواجهات (${_rows.length})',
      subtitle: 'اضغط على الزر لتفعيل أو تعطيل أي واجهة',
      child: _loading
          ? const Padding(padding: EdgeInsets.symmetric(vertical: 28), child: Center(child: CircularProgressIndicator(color: _Lux.g1)))
          : Column(
              children: _rows.map((r) {
                final run = isRouterTrue(r['running']);
                final dis = isRouterTrue(r['disabled']);
                final col = dis ? _Lux.warn : (run ? _Lux.ok : _Lux.err);
                final rx = parseNum(r['rx-byte']);
                final tx = parseNum(r['tx-byte']);
                final pct = ((rx + tx) / maxB).clamp(0.04, 1.0);
                return Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: _HairlineCard(
                    padding: const EdgeInsets.all(12),
                    child: Row(
                      children: [
                        Container(width: 4, height: 42, decoration: BoxDecoration(color: col, borderRadius: BorderRadius.circular(4))),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _NumText(r['name'] ?? '—', style: const TextStyle(color: _Lux.text, fontSize: 14.5, fontWeight: FontWeight.w600)),
                              const SizedBox(height: 2),
                              _NumText('${r['type'] ?? ''} • ${fmtBytes(rx)} / ${fmtBytes(tx)}', style: const TextStyle(color: _Lux.muted, fontSize: 11.5)),
                              const SizedBox(height: 6),
                              ClipRRect(
                                borderRadius: BorderRadius.circular(6),
                                child: Container(
                                  height: 5,
                                  color: const Color(0x14FFFFFF),
                                  alignment: AlignmentDirectional.centerStart,
                                  child: FractionallySizedBox(
                                    widthFactor: pct,
                                    child: Container(decoration: const BoxDecoration(gradient: LinearGradient(colors: [_Lux.g3, _Lux.g1]))),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 10),
                        InkWell(
                          onTap: () => _toggle(r),
                          borderRadius: BorderRadius.circular(99),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                            decoration: BoxDecoration(
                              color: dis ? const Color(0x223FBF8A) : const Color(0x1AF6E4B0),
                              borderRadius: BorderRadius.circular(99),
                            ),
                            child: Text(dis ? 'تفعيل' : 'تعطيل', style: TextStyle(color: dis ? _Lux.ok : _Lux.g1, fontSize: 11.5, fontWeight: FontWeight.w600)),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }).toList(),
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
    _load();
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
    return _SheetShell(
      title: 'قطع البث (${_rows.length})',
      subtitle: 'اضغط على أي قطعة لفتح صفحتها بالمتصفح',
      child: _loading
          ? const Padding(padding: EdgeInsets.symmetric(vertical: 28), child: Center(child: CircularProgressIndicator(color: _Lux.g1)))
          : _rows.isEmpty
              ? const Center(child: Padding(padding: EdgeInsets.all(20), child: Text('لا توجد أجهزة مجاورة حالياً', style: TextStyle(color: _Lux.muted))))
              : Column(
                  children: _rows.take(80).map((x) {
                    final ip = (x['address'] ?? '').split(',').first.trim();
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
                                  _NumText(x['identity'] ?? x['mac-address'] ?? '—', style: const TextStyle(color: _Lux.text, fontSize: 14.5, fontWeight: FontWeight.w600)),
                                  const SizedBox(height: 2),
                                  _NumText('${ip.isEmpty ? '—' : ip} • ${x['board'] ?? ''}', style: const TextStyle(color: _Lux.muted, fontSize: 11.5)),
                                ],
                              ),
                            ),
                            if ((x['interface'] ?? '').isNotEmpty)
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                                decoration: BoxDecoration(color: const Color(0x22E8A64B), borderRadius: BorderRadius.circular(99)),
                                child: _NumText(x['interface']!, style: const TextStyle(color: _Lux.warn, fontSize: 11, fontWeight: FontWeight.w600)),
                              ),
                          ],
                        ),
                      ),
                    );
                  }).toList(),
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

  Future<void> _doCmd() async {
    final raw = _cmdCtrl.text.trim();
    if (raw.isEmpty) return;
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
    for (int i = 0; i < r.rows.length && i < 30; i++) {
      buf.writeln('#${i + 1}: ${r.rows[i].entries.take(5).map((e) => '${e.key}=${e.value}').join('  ')}');
    }
    setState(() {
      _busy = false;
      _out = buf.toString();
    });
  }

  @override
  Widget build(BuildContext context) {
    return _SheetShell(
      title: 'الإضافات و CLI',
      subtitle: 'فحص Ping وأوامر API مباشرة على الراوتر',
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
          Directionality(
            textDirection: TextDirection.ltr,
            child: TextField(controller: _cmdCtrl, decoration: const InputDecoration(labelText: 'MikroTik API Command')),
          ),
          const SizedBox(height: 8),
          _LuxBtn(label: 'تنفيذ الأمر', icon: Icons.terminal_rounded, loading: _busy, onTap: _doCmd),
          if (_out.isNotEmpty) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: _Lux.bg, borderRadius: BorderRadius.circular(14), border: Border.all(color: const Color(0x28F6E4B0))),
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: SelectableText(_out, style: const TextStyle(color: _Lux.g1, fontSize: 11.5, fontFamily: 'monospace')),
              ),
            ),
          ],
          const SizedBox(height: 14),
          _LuxBtn(
            label: 'إعادة تشغيل الراوتر',
            icon: Icons.power_settings_new_rounded,
            danger: true,
            onTap: () {
              showDialog<void>(
                context: context,
                builder: (ctx) => AlertDialog(
                  backgroundColor: _Lux.cardTop,
                  title: const Text('إعادة تشغيل الراوتر', style: TextStyle(color: _Lux.err)),
                  content: const Text('ستنقطع الخدمة عدة دقائق. هل أنت متأكد؟'),
                  actions: [
                    TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('إلغاء')),
                    ElevatedButton(
                      style: ElevatedButton.styleFrom(backgroundColor: _Lux.err, foregroundColor: Colors.white),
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

  @override
  Widget build(BuildContext context) {
    return _SheetShell(
      title: 'نسخة / استعادة',
      subtitle: 'ملفات النسخ الاحتياطي داخل الراوتر',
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
                    final n = 'nova-${fmtDateIso(DateTime.now())}';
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
                    final n = 'nova-${fmtDateIso(DateTime.now())}';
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
          const SizedBox(height: 12),
          if (_loading)
            const Padding(padding: EdgeInsets.symmetric(vertical: 22), child: Center(child: CircularProgressIndicator(color: _Lux.g1)))
          else if (_files.isEmpty)
            const Center(child: Padding(padding: EdgeInsets.all(18), child: Text('لا توجد نسخ محفوظة بعد', style: TextStyle(color: _Lux.muted))))
          else
            ..._files.map((f) => Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _HairlineCard(
                    padding: const EdgeInsets.all(11),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _NumText(f['name'] ?? '', style: const TextStyle(color: _Lux.text, fontSize: 13.5, fontWeight: FontWeight.w600)),
                              const SizedBox(height: 2),
                              _NumText('${fmtBytes(parseNum(f['size']))} • ${f['creation-time'] ?? ''}', style: const TextStyle(color: _Lux.muted, fontSize: 11)),
                            ],
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.delete_outline_rounded, color: _Lux.err, size: 20),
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
                )),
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
  bool _loading = true;
  List<(String user, String name, String exp, String phone, bool expired)> _due = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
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

  Future<void> _send(String user, String name, String exp, String phone, bool expired) async {
    final msg = 'السلام عليكم $name، ${expired ? 'انتهى' : 'ينتهي'} اشتراك الإنترنت ($user) بتاريخ $exp. نرجو التجديد لضمان استمرار الخدمة. شكراً لك';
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
    return _SheetShell(
      title: 'تكامل واتساب',
      subtitle: 'تذكير المشتركين المنتهين أو قريبي الانتهاء (خلال 3 أيام)',
      child: _loading
          ? const Padding(padding: EdgeInsets.symmetric(vertical: 28), child: Center(child: CircularProgressIndicator(color: _Lux.g1)))
          : _due.isEmpty
              ? const _AlertBanner(text: 'لا يوجد مشتركون منتهون أو قريبو الانتهاء حالياً', ok: true)
              : Column(
                  children: _due.take(50).map((it) {
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 9),
                      child: _HairlineCard(
                        padding: const EdgeInsets.all(11),
                        child: Row(
                          children: [
                            Container(width: 4, height: 36, decoration: BoxDecoration(color: it.$5 ? _Lux.err : _Lux.warn, borderRadius: BorderRadius.circular(4))),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(it.$2, style: const TextStyle(color: _Lux.text, fontSize: 14, fontWeight: FontWeight.w600)),
                                  Text('${it.$5 ? 'انتهى' : 'ينتهي'} ${it.$3}${it.$4.isNotEmpty ? ' • ${it.$4}' : ''}', style: const TextStyle(color: _Lux.muted, fontSize: 11.5)),
                                ],
                              ),
                            ),
                            InkWell(
                              onTap: () => _send(it.$1, it.$2, it.$3, it.$4, it.$5),
                              borderRadius: BorderRadius.circular(99),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                decoration: BoxDecoration(color: const Color(0x243FBF8A), borderRadius: BorderRadius.circular(99)),
                                child: Text(it.$4.isNotEmpty ? 'إرسال' : 'نسخ', style: const TextStyle(color: _Lux.ok, fontSize: 12, fontWeight: FontWeight.w600)),
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  }).toList(),
                ),
    );
  }
}

class _RouterListSheet extends StatefulWidget {
  final String title;
  final String path;
  final String titleKey;
  final String subKey;
  final bool reverse;

  const _RouterListSheet({
    required this.title,
    required this.path,
    required this.titleKey,
    required this.subKey,
    this.reverse = false,
  });

  @override
  State<_RouterListSheet> createState() => _RouterListSheetState();
}

class _RouterListSheetState extends State<_RouterListSheet> {
  bool _loading = true;
  List<Map<String, String>> _rows = [];
  String _err = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final r = await MikroTikClient.instance.command(widget.path);
    if (!mounted) return;
    setState(() {
      _rows = r.ok ? (widget.reverse ? r.rows.reversed.take(45).toList() : r.rows.take(60).toList()) : [];
      _err = r.ok ? '' : r.error;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return _SheetShell(
      title: widget.title,
      child: _loading
          ? const Padding(padding: EdgeInsets.symmetric(vertical: 28), child: Center(child: CircularProgressIndicator(color: _Lux.g1)))
          : _err.isNotEmpty
              ? _AlertBanner(text: _err, ok: false)
              : _rows.isEmpty
                  ? const Center(child: Padding(padding: EdgeInsets.all(18), child: Text('لا توجد بيانات حالياً', style: TextStyle(color: _Lux.muted))))
                  : Column(
                      children: _rows.map((r) {
                        final t = r[widget.titleKey] ?? r['name'] ?? '—';
                        final s = r[widget.subKey] ?? r['comment'] ?? '';
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: _HairlineCard(
                            padding: const EdgeInsets.all(11),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                _NumText(t, style: const TextStyle(color: _Lux.text, fontSize: 13.5, fontWeight: FontWeight.w600)),
                                if (s.isNotEmpty) ...[
                                  const SizedBox(height: 3),
                                  _NumText(s, style: const TextStyle(color: _Lux.muted, fontSize: 11.5)),
                                ],
                              ],
                            ),
                          ),
                        );
                      }).toList(),
                    ),
    );
  }
}
