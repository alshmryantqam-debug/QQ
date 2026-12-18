import 'dart:async';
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
import '../broadcast/broadcast_devices_screen.dart';
import '../doctor/network_doctor_screen.dart';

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

class _HomeScreenState extends State<HomeScreen> {
  String _identity = '';
  String _version = '';
  String _board = '';
  String _uptime = '';
  int _cpu = 0;
  int _ramPct = 0;
  String _voltage = '';
  String _temp = '';
  String _pingText = '—';
  String _pingState = 'جار القياس';
  double _ramUsedMb = 0;
  double _ramTotalMb = 0;
  int _pingTick = 0;

  int _pppActive = 0;
  int _pppTotal = 0;
  int _hsActive = 0;
  int _runningPorts = 0;
  int _towersCount = 0;
  double _monthIncome = 0;

  double _dlBps = 0;
  double _ulBps = 0;
  final List<double> _waveSamples = List<double>.filled(24, 0.0, growable: true);

  Map<String, (double rx, double tx)> _prevIfBytes = {};
  DateTime? _prevSnapAt;

  bool _loading = false;
  bool _paused = false;
  bool _tickBusy = false;
  String _error = '';
  Timer? _liveTimer;
  DateTime? _lastBackAt;

  @override
  void initState() {
    super.initState();
    _identity = widget.routerProfile.label;
    if (widget.enableLivePolling) {
      _refreshAll();
    }
  }

  @override
  void dispose() {
    _stopLive();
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
      final healthRes = await api.command('/system/health/print');
      final pppActRes = await api.command('/ppp/active/print', {'.proplist': '.id'});
      final pppSecRes = await api.command('/ppp/secret/print', {'.proplist': '.id,service'});
      final hsActRes = await api.command('/ip/hotspot/active/print', {'.proplist': '.id'});
      final ifRes = await api.command('/interface/print', {'.proplist': 'name,type,running,rx-byte,tx-byte'});

      // Local billing & towers summary
      final ym = fmtDateIso(DateTime.now()).substring(0, 7);
      final pays = await NovaDb.instance.getPayments(limit: 400);
      final mSum = pays
          .where((p) => p.createdAt.startsWith(ym))
          .fold<double>(0, (s, p) => s + p.amount);
      final customTowers = await NovaDb.instance.getCustomTowers();

      if (!mounted) return;

      final idName = idRes.rows.isNotEmpty ? (idRes.rows.first['name'] ?? '') : '';
      final resRow = resRes.rows.isNotEmpty ? resRes.rows.first : const <String, String>{};
      final totMem = parseNum(resRow['total-memory']);
      final freeMem = parseNum(resRow['free-memory']);
      final ramPct = totMem > 0 ? (((totMem - freeMem) / totMem) * 100).round().clamp(0, 100) : 0;

      String volt = '';
      String temp = '';
      for (final h in healthRes.rows) {
        final n = (h['name'] ?? '').toLowerCase();
        final v = h['value'] ?? '';
        if (n.contains('voltage') && v.isNotEmpty) volt = '${v}V';
        if (n.contains('temperature') && v.isNotEmpty && temp.isEmpty) temp = '$v°C';
        if (h['voltage'] != null && h['voltage']!.isNotEmpty) volt = '${h['voltage']}V';
        if (h['temperature'] != null && h['temperature']!.isNotEmpty) temp = '${h['temperature']}°C';
      }

      // Count physical running ports ONLY (exclude dynamic <pppoe-*> interfaces!)
      int physRunning = 0;
      final snap = <String, (double, double)>{};
      for (final r in ifRes.rows) {
        final name = r['name'] ?? '';
        final type = (r['type'] ?? '').toLowerCase();
        final running = isRouterTrue(r['running']);
        if (running && (type == 'ether' || type == 'sfp' || type == 'sfp-sfpplus' || type == 'combo' || type == 'vlan')) {
          physRunning++;
        }
        if (name.startsWith('<pppoe-') && name.endsWith('>')) {
          snap[name] = (parseNum(r['rx-byte']), parseNum(r['tx-byte']));
        }
      }
      _prevIfBytes = snap;
      _prevSnapAt = DateTime.now();

      final pppSecCount = pppSecRes.rows.where((r) {
        final svc = (r['service'] ?? 'any').toLowerCase();
        return svc.isEmpty || svc == 'any' || svc == 'pppoe';
      }).length;

      setState(() {
        _identity = idName.isNotEmpty ? idName : widget.routerProfile.label;
        _version = resRow['version'] ?? '';
        _board = resRow['board-name'] ?? '';
        _uptime = fmtUptimeAr(resRow['uptime']);
        _cpu = parseIntVal(resRow['cpu-load']).clamp(0, 100);
        _ramPct = ramPct;
        _ramTotalMb = totMem / 1048576.0;
        _ramUsedMb = (totMem - freeMem) / 1048576.0;
        _voltage = volt;
        _temp = temp;
        _pppActive = pppActRes.ok ? pppActRes.rows.length : _pppActive;
        _pppTotal = pppSecRes.ok ? pppSecCount : _pppTotal;
        _hsActive = hsActRes.ok ? hsActRes.rows.length : _hsActive;
        _runningPorts = physRunning;
        _monthIncome = mSum;
        _towersCount = customTowers.length;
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
      final ifRes = await api.command(
        '/interface/print',
        {'.proplist': 'name,rx-byte,tx-byte'},
        const Duration(seconds: 6),
      );
      final resRes = await api.command(
        '/system/resource/print',
        {'.proplist': 'cpu-load,uptime,total-memory,free-memory'},
        const Duration(seconds: 6),
      );

      if (!mounted || _paused) return;

      _pingTick++;
      if (_pingTick % 5 == 0) {
        try {
          final ping = await api.command(
            '/ping',
            {'address': '8.8.8.8', 'count': '1'},
            const Duration(seconds: 5),
          );
          if (mounted && ping.ok && ping.rows.isNotEmpty) {
            final row = ping.rows.first;
            final match = RegExp(r'([0-9.]+)\s*(ms|us|s)?').firstMatch(row['time'] ?? '');
            if (match != null && (row['status'] ?? '').isEmpty) {
              var value = double.tryParse(match.group(1)!) ?? 0;
              if (match.group(2) == 'us') value /= 1000;
              if (match.group(2) == 's') value *= 1000;
              setState(() {
                _pingText = value.toStringAsFixed(0);
                _pingState = value < 60 ? 'ممتاز' : 'متصل';
              });
            } else {
              setState(() {
                _pingText = '—';
                _pingState = 'لا يوجد رد';
              });
            }
          }
        } catch (_) {
          // Keep the dashboard polling loop alive if ping is unsupported.
        }
      }
      if (ifRes.ok) {
        final now = DateTime.now();
        final dt = _prevSnapAt != null
            ? (now.difference(_prevSnapAt!).inMilliseconds / 1000.0).clamp(0.4, 10.0)
            : 1.0;

        double sumDl = 0;
        double sumUl = 0;
        final nextSnap = <String, (double, double)>{};
        int activeIfCount = 0;

        for (final r in ifRes.rows) {
          final name = r['name'] ?? '';
          if (!name.startsWith('<pppoe-') || !name.endsWith('>')) continue;
          activeIfCount++;
          final rx = parseNum(r['rx-byte']);
          final tx = parseNum(r['tx-byte']);
          nextSnap[name] = (rx, tx);
          final prev = _prevIfBytes[name];
          if (prev != null) {
            final dTx = tx >= prev.$2 ? (tx - prev.$2) : 0.0;
            final dRx = rx >= prev.$1 ? (rx - prev.$1) : 0.0;
            sumDl += (dTx * 8.0) / dt;
            sumUl += (dRx * 8.0) / dt;
          }
        }

        _prevIfBytes = nextSnap;
        _prevSnapAt = now;

        final resRow = resRes.ok && resRes.rows.isNotEmpty ? resRes.rows.first : null;
        setState(() {
          _dlBps = sumDl;
          _ulBps = sumUl;
          if (activeIfCount > 0) _pppActive = activeIfCount;
          _waveSamples.add(sumDl / 1000000.0);
          if (_waveSamples.length > 24) _waveSamples.removeAt(0);
          if (resRow != null) {
            _cpu = parseIntVal(resRow['cpu-load']).clamp(0, 100);
            _uptime = fmtUptimeAr(resRow['uptime']);
            final tm = parseNum(resRow['total-memory']);
            final fm = parseNum(resRow['free-memory']);
            if (tm > 0) { _ramPct = (((tm - fm) / tm) * 100).round().clamp(0, 100); _ramTotalMb = tm / 1048576.0; _ramUsedMb = (tm - fm) / 1048576.0; }
          }
        });
      }
    } catch (_) {
      // Keep live loop resilient without crashing UI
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

  void _switchRouter() {
    _stopLive();
    MikroTikClient.instance.disconnect();
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => const LoginScreen(autoConnect: false)),
    );
  }

  void _showQuickMenu(){showModalBottomSheet<void>(context:context,backgroundColor:NovaColors.surface2,
    builder:(ctx)=>SafeArea(child:Padding(padding:const EdgeInsets.all(16),child:Wrap(spacing:8,runSpacing:8,children:[
      _quick(ctx,'البرودباند',Icons.people_alt_rounded,const PppoeScreen()),_quick(ctx,'الهوتسبوت',Icons.wifi_tethering_rounded,const HotspotScreen()),
      _quick(ctx,'الأبراج',Icons.cell_tower_rounded,const TowersScreen()),_quick(ctx,'الصحون',Icons.settings_input_antenna_rounded,const BroadcastDevicesScreen()),
      _quick(ctx,'طبيب الشبكة',Icons.health_and_safety_rounded,const NetworkDoctorScreen()),_quick(ctx,'التحصيل',Icons.account_balance_wallet_rounded,const BillingScreen()),
    ]))));}
  Widget _quick(BuildContext c,String t,IconData i,Widget p)=>SizedBox(width:(MediaQuery.of(c).size.width-50)/2,
    child:OutlinedButton.icon(onPressed:(){Navigator.pop(c);_openRoute(p);},icon:Icon(i,color:NovaColors.goldLight),
      label:Text(t,style:const TextStyle(color:NovaColors.text))));
  void _showAlerts(){showModalBottomSheet<void>(context:context,backgroundColor:NovaColors.surface2,
    builder:(c)=>SafeArea(child:Padding(padding:const EdgeInsets.all(18),child:Text(_error.isEmpty?'لا توجد تنبيهات حالياً':_error,
      style:const TextStyle(color:NovaColors.text)))));}
  @override
  Widget build(BuildContext context) {
    final dl = fmtSpeedParts(_dlBps);
    final ul = fmtSpeedParts(_ulBps);
    final w = MediaQuery.of(context).size.width;
    final compact = w < 380;
    final gap = compact ? 9.0 : 12.0;
    final half = (w - 42 - gap) / 2;
    final mem = _ramTotalMb > 0 ? _ramUsedMb.toStringAsFixed(0) + ' / ' + _ramTotalMb.toStringAsFixed(0) + ' MB' : '—';

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        final now = DateTime.now();
        if (_lastBackAt == null || now.difference(_lastBackAt!).inSeconds > 2) {
          _lastBackAt = now;
          showNovaToast(context, 'اضغط رجوع مرة ثانية للخروج من التطبيق');
        } else {
          Navigator.of(context).maybePop();
        }
      },
      child: Scaffold(
        backgroundColor: NovaColors.bg,
        body: NovaScaffoldBg(
          child: SafeArea(
            child: RefreshIndicator(
              color: NovaColors.goldLight,
              backgroundColor: NovaColors.surface2,
              onRefresh: _refreshAll,
              child: SingleChildScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: EdgeInsets.fromLTRB(compact ? 13 : 17, 12, compact ? 13 : 17, 32),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Row(children: [
                    Container(width: 53, height: 53,
                      decoration: BoxDecoration(gradient: NovaColors.goldGradient, borderRadius: BorderRadius.circular(18),
                        boxShadow: [BoxShadow(color: NovaColors.gold.withAlpha(55), blurRadius: 22, offset: const Offset(0, 7))]),
                      child: const Icon(Icons.hub_rounded, color: Color(0xFF171106), size: 29)),
                    const SizedBox(width: 11),
                    Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      const Text('NOVA CONTROL', style: TextStyle(color: NovaColors.goldLight, fontSize: 9, letterSpacing: 2, fontWeight: FontWeight.w900)),
                      const SizedBox(height: 3),
                      Text(_identity.isEmpty ? 'مركز إدارة الشبكة' : _identity, maxLines: 1, overflow: TextOverflow.ellipsis,
                        textDirection: TextDirection.ltr, style: const TextStyle(color: NovaColors.text, fontSize: 18, fontWeight: FontWeight.w900)),
                      const SizedBox(height: 2),
                      Text(_board.isEmpty ? 'MikroTik • RouterOS' : _board + ' • ' + (_version.isEmpty ? 'RouterOS' : _version),
                        maxLines: 1, overflow: TextOverflow.ellipsis, textDirection: TextDirection.ltr,
                        style: const TextStyle(color: NovaColors.muted, fontSize: 10, fontWeight: FontWeight.w600)),
                    ])),
                    _topAction(Icons.refresh_rounded, 'تحديث', _refreshAll),
                    const SizedBox(width: 6),
                    _topAction(Icons.notifications_none_rounded, 'التنبيهات', _showAlerts),
                    const SizedBox(width: 6),
                    _topAction(Icons.swap_horiz_rounded, 'تبديل الراوتر', _switchRouter),
                  ]),
                  const SizedBox(height: 14),
                  Container(padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
                    decoration: BoxDecoration(color: const Color(0xFF0C1718), borderRadius: BorderRadius.circular(15), border: Border.all(color: const Color(0x5534D399))),
                    child: Row(children: [
                      Container(width: 8, height: 8, decoration: const BoxDecoration(color: Color(0xFF34D399), shape: BoxShape.circle,
                        boxShadow: [BoxShadow(color: Color(0xAA34D399), blurRadius: 9)])),
                      const SizedBox(width: 9),
                      const Expanded(child: Text('مركز التحكم المباشر', style: TextStyle(color: Color(0xFFD1FAE5), fontSize: 12, fontWeight: FontWeight.w800))),
                      Text(_loading ? 'مزامنة...' : 'LIVE', style: const TextStyle(color: Color(0xFF6EE7B7), fontSize: 10, letterSpacing: 1.3, fontWeight: FontWeight.w900)),
                      const SizedBox(width: 8),
                      const Icon(Icons.wifi_tethering_rounded, color: Color(0xFF34D399), size: 17),
                    ])),
                  if (_error.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Container(padding: const EdgeInsets.all(11), decoration: BoxDecoration(color: NovaColors.offlineBg, borderRadius: BorderRadius.circular(12)),
                      child: Text(_error, style: const TextStyle(color: Color(0xFFFCA5A5), fontSize: 11))),
                  ],
                  const SizedBox(height: 16),

                  // Main live bandwidth hero
                  Container(height: compact ? 184 : 202, padding: const EdgeInsets.fromLTRB(17, 14, 17, 12),
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(begin: Alignment.topRight, end: Alignment.bottomLeft, colors: [Color(0xFF123B4A), Color(0xFF0B2635), Color(0xFF09131F)]),
                      borderRadius: BorderRadius.circular(26), border: Border.all(color: const Color(0x6649B9D2)),
                      boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 25, offset: Offset(0, 11)), BoxShadow(color: Color(0x2227B7D5), blurRadius: 22, spreadRadius: -5)]),
                    child: Stack(children: [
                      Positioned(left: -24, top: -40, child: Container(width: 135, height: 135,
                        decoration: const BoxDecoration(shape: BoxShape.circle, color: Color(0x1827B7D5), boxShadow: [BoxShadow(color: Color(0x3327B7D5), blurRadius: 50, spreadRadius: 16)]))),
                      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        Row(children: [
                          const Icon(Icons.bolt_rounded, color: Color(0xFF7DE8F4), size: 19), const SizedBox(width: 6),
                          const Expanded(child: Text('حركة الإنترنت المباشرة', style: TextStyle(color: Color(0xFFD7F7FF), fontSize: 12, fontWeight: FontWeight.w900))),
                          Container(padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                            decoration: BoxDecoration(color: const Color(0x2238D8C8), borderRadius: BorderRadius.circular(20), border: Border.all(color: const Color(0x5538D8C8))),
                            child: const Text('REAL-TIME', style: TextStyle(color: Color(0xFF8CF5E7), fontSize: 8, letterSpacing: 1, fontWeight: FontWeight.w900))),
                        ]),
                        const Spacer(),
                        Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            const Text('تنزيل', style: TextStyle(color: Color(0xFF9CCBD8), fontSize: 11, fontWeight: FontWeight.w700)),
                            const SizedBox(height: 3),
                            Row(crossAxisAlignment: CrossAxisAlignment.baseline, textBaseline: TextBaseline.alphabetic, children: [
                              Flexible(child: Text(dl.value, maxLines: 1, overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: Colors.white, fontSize: compact ? 39 : 45, height: 1, fontWeight: FontWeight.w300, letterSpacing: -1.4))),
                              const SizedBox(width: 5), Text(dl.unit, style: const TextStyle(color: Color(0xFF9CCBD8), fontSize: 11, fontWeight: FontWeight.w800)),
                            ]),
                          ])),
                          Container(width: 1, height: 47, color: const Color(0x447BC6D6)), const SizedBox(width: 14),
                          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            const Text('رفع', style: TextStyle(color: Color(0xFF9CCBD8), fontSize: 11, fontWeight: FontWeight.w700)),
                            const SizedBox(height: 7),
                            Row(crossAxisAlignment: CrossAxisAlignment.baseline, textBaseline: TextBaseline.alphabetic, children: [
                              Flexible(child: Text(ul.value, maxLines: 1, overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: Color(0xFF8CF5E7), fontSize: 27, height: 1, fontWeight: FontWeight.w700))),
                              const SizedBox(width: 4), Text(ul.unit, style: const TextStyle(color: Color(0xFF9CCBD8), fontSize: 10, fontWeight: FontWeight.w800)),
                            ]),
                          ])),
                        ]),
                        const SizedBox(height: 10),
                        SizedBox(height: 35, child: CustomPaint(painter: _LiveWavePainter(_waveSamples), size: const Size(double.infinity, 35))),
                      ]),
                    ]),
                  ),
                  const SizedBox(height: 19),
                  _sectionTitle('مؤشرات الشبكة', 'NETWORK OVERVIEW'),
                  const SizedBox(height: 10),
                  Wrap(spacing: gap, runSpacing: gap, children: [
                    _overviewMetric(width: half, icon: Icons.people_alt_rounded, label: 'مشتركو PPPoE', value: '$_pppActive / $_pppTotal', detail: 'متصل / إجمالي', color: NovaColors.online),
                    _overviewMetric(width: half, icon: Icons.wifi_tethering_rounded, label: 'الهوتسبوت', value: '$_hsActive', detail: 'جلسة نشطة', color: NovaColors.sky),
                    _overviewMetric(width: half, icon: Icons.lan_rounded, label: 'المنافذ العاملة', value: '$_runningPorts', detail: 'واجهة فعّالة', color: NovaColors.goldLight),
                    _overviewMetric(width: half, icon: Icons.cell_tower_rounded, label: 'الأبراج المسجلة', value: '$_towersCount', detail: 'برج محفوظ', color: const Color(0xFFB9A0FF)),
                  ]),
                  const SizedBox(height: 20),
                  _sectionTitle('صحة جهاز MikroTik', 'HARDWARE HEALTH'),
                  const SizedBox(height: 10),
                  Row(children: [
                    Expanded(child: _healthCard(icon: Icons.memory_rounded, title: 'المعالج', value: '$_cpu%', subtitle: _board.isEmpty ? 'CPU LOAD' : _board,
                      color: _cpu >= 85 ? NovaColors.offline : NovaColors.goldLight, progress: _cpu / 100)),
                    const SizedBox(width: 10),
                    Expanded(child: _healthCard(icon: Icons.storage_rounded, title: 'الذاكرة', value: '$_ramPct%', subtitle: mem,
                      color: _ramPct >= 90 ? NovaColors.offline : NovaColors.sky, progress: _ramPct / 100)),
                  ]),
                  const SizedBox(height: 10),
                  Row(children: [
                    Expanded(child: _compactInfo(icon: Icons.timer_rounded, title: 'مدة التشغيل', value: _uptime.isEmpty ? '—' : _uptime, color: const Color(0xFFB9A0FF))),
                    const SizedBox(width: 10),
                    Expanded(child: _compactInfo(icon: Icons.speed_rounded, title: 'زمن الاستجابة', value: _pingText == '—' ? '—' : '$_pingText ms', color: const Color(0xFF67E8C1), footer: _pingState)),
                  ]),
                  if (_temp.isNotEmpty || _voltage.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Row(children: [
                      if (_temp.isNotEmpty) Expanded(child: _compactInfo(icon: Icons.thermostat_rounded, title: 'حرارة الجهاز', value: _temp, color: const Color(0xFFFFB18B))),
                      if (_temp.isNotEmpty && _voltage.isNotEmpty) const SizedBox(width: 10),
                      if (_voltage.isNotEmpty) Expanded(child: _compactInfo(icon: Icons.electrical_services_rounded, title: 'الفولتية', value: _voltage, color: NovaColors.goldLight)),
                    ]),
                  ],
                  const SizedBox(height: 20),
                  InkWell(onTap: () => _openRoute(const NetworkDoctorScreen()), borderRadius: BorderRadius.circular(24),
                    child: Container(padding: const EdgeInsets.all(17),
                      decoration: BoxDecoration(gradient: const LinearGradient(begin: Alignment.topRight, end: Alignment.bottomLeft,
                        colors: [Color(0xFF252039), Color(0xFF171326), Color(0xFF0D101A)]),
                        borderRadius: BorderRadius.circular(24), border: Border.all(color: const Color(0x887C69D7), width: 1.1),
                        boxShadow: const [BoxShadow(color: Color(0x332D1C79), blurRadius: 25, offset: Offset(0, 9))]),
                      child: Row(children: [
                        Container(width: 58, height: 58, decoration: BoxDecoration(gradient: const LinearGradient(colors: [Color(0xFF9B8AF5), Color(0xFF5543A6)]),
                          borderRadius: BorderRadius.circular(18), boxShadow: const [BoxShadow(color: Color(0x557C69D7), blurRadius: 17)]),
                          child: const Icon(Icons.radar_rounded, color: Colors.white, size: 30)),
                        const SizedBox(width: 13),
                        const Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('طبيب الشبكة الذكي', style: TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w900)),
                          SizedBox(height: 5),
                          Text('افحص الاتصال والواجهات واكتشف الأعطال', maxLines: 2, style: TextStyle(color: Color(0xFFC7BFF0), fontSize: 10.5, height: 1.4, fontWeight: FontWeight.w600)),
                        ])),
                        const Icon(Icons.arrow_forward_ios_rounded, color: Color(0xFFD7CCFF), size: 17),
                      ]))),
                  const SizedBox(height: 10),
                  InkWell(onTap: () => showNovaToast(context, 'درع الطبقة الثانية غير مفعّل في إصدار QQ الحالي'), borderRadius: BorderRadius.circular(17),
                    child: Container(padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
                      decoration: BoxDecoration(color: const Color(0xFF17140D), borderRadius: BorderRadius.circular(17), border: Border.all(color: NovaColors.gold.withAlpha(100))),
                      child: const Row(children: [
                        Icon(Icons.shield_moon_rounded, color: NovaColors.goldLight, size: 21), SizedBox(width: 9),
                        Expanded(child: Text('درع الطبقة الثانية', style: TextStyle(color: NovaColors.goldLight, fontSize: 12, fontWeight: FontWeight.w900))),
                        Text('قريباً', style: TextStyle(color: NovaColors.muted, fontSize: 10, fontWeight: FontWeight.w700)),
                        SizedBox(width: 5), Icon(Icons.lock_outline_rounded, color: NovaColors.muted, size: 16),
                      ]))),
                  const SizedBox(height: 22),
                  _sectionTitle('خدمات Nova الرئيسية', '14 MODULES'),
                  const SizedBox(height: 5),
                  const Text('الخدمات المرتبطة تعمل مباشرة، وغير المرتبطة تبقى واضحة دون بيانات وهمية.',
                    style: TextStyle(color: NovaColors.muted, fontSize: 10.5, height: 1.5, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 12),
                  Wrap(spacing: 10, runSpacing: 10, children: [
                    _novaServiceTile('الأكتف', 'الجلسات النشطة', Icons.people_alt_rounded, 'act', NovaColors.online),
                    _novaServiceTile('البرودباند', 'إدارة مشتركي PPPoE', Icons.router_rounded, 'ppp', NovaColors.goldLight),
                    _novaServiceTile('يوزر منجر', 'إدارة User Manager', Icons.manage_accounts_rounded, 'um', NovaColors.sky),
                    _novaServiceTile('هوتسبوت', 'الكروت والبطاقات', Icons.wifi_tethering_rounded, 'hot', NovaColors.online),
                    _novaServiceTile('الإضافات و CLI', 'أدوات وأوامر الراوتر', Icons.terminal_rounded, 'tools', NovaColors.goldLight),
                    _novaServiceTile('نسخة ومزامنة DB', 'النسخ الاحتياطي والمزامنة', Icons.storage_rounded, 'bk', NovaColors.sky),
                    _novaServiceTile('المبيعات والمعتمدين', 'المبيعات وحسابات المعتمدين', Icons.query_stats_rounded, 'sales', NovaColors.online),
                    _novaServiceTile('الإشعارات والأمان', 'التنبيهات والحماية', Icons.notifications_active_rounded, 'notif', NovaColors.goldLight),
                    _novaServiceTile('الأبراج SNMP', 'مراقبة الأبراج', Icons.cell_tower_rounded, 'nb', NovaColors.sky),
                    _novaServiceTile('واتساب وشام كاش', 'التواصل والتحصيل', Icons.chat_rounded, 'wa', NovaColors.online),
                    _novaServiceTile('رادار الأعطال', 'تشخيص الشبكة', Icons.radar_rounded, 'radar', NovaColors.offline),
                    _novaServiceTile('المحرك الذاتي 24/7', 'المراقبة والأتمتة', Icons.memory_rounded, 'auto', NovaColors.goldLight),
                    _novaServiceTile('محلّل حوالات شام كاش', 'تحليل رسالة الحوالة', Icons.receipt_long_rounded, 'payParse', NovaColors.online),
                    _novaServiceTile('الواجهات و Multi-WAN / PCC', 'إدارة WAN وتوزيع الأحمال', Icons.account_tree_rounded, 'wan', NovaColors.sky),
                  ]),
                  const SizedBox(height: 20),
                  Center(child: Text('NOVA • ' + DateTime.now().toString().substring(0, 16),
                    style: const TextStyle(color: Color(0xFF526078), fontSize: 9, letterSpacing: 1.2, fontWeight: FontWeight.w700))),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _sectionTitle(String title, String eyebrow) => Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
    Expanded(child: Text(title, style: const TextStyle(color: NovaColors.text, fontSize: 16, fontWeight: FontWeight.w900))),
    Text(eyebrow, style: const TextStyle(color: NovaColors.goldLight, fontSize: 8, letterSpacing: 1.1, fontWeight: FontWeight.w900)),
  ]);

  Widget _overviewMetric({required double width, required IconData icon, required String label, required String value, required String detail, required Color color}) {
    return SizedBox(width: width, child: NovaCard(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 13), radius: 19, borderColor: color.withAlpha(75),
      gradient: const LinearGradient(begin: Alignment.topRight, end: Alignment.bottomLeft, colors: [Color(0xFF171D2A), Color(0xFF0C111B)]),
      child: Row(children: [
        Container(width: 40, height: 40, decoration: BoxDecoration(color: color.withAlpha(25), borderRadius: BorderRadius.circular(13), border: Border.all(color: color.withAlpha(80))),
          child: Icon(icon, color: color, size: 21)),
        const SizedBox(width: 9),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: NovaColors.muted, fontSize: 9.5, fontWeight: FontWeight.w700)),
          const SizedBox(height: 3),
          Text(value, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: color, fontSize: 19, fontWeight: FontWeight.w900)),
          Text(detail, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Color(0xFF64748B), fontSize: 8.5, fontWeight: FontWeight.w600)),
        ])),
      ]),
    ));
  }

  Widget _healthCard({required IconData icon, required String title, required String value, required String subtitle, required Color color, required double progress}) {
    return NovaCard(padding: const EdgeInsets.all(13), radius: 19, borderColor: color.withAlpha(80),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [Icon(icon, color: color, size: 18), const SizedBox(width: 7), Text(title, style: const TextStyle(color: NovaColors.textSub, fontSize: 11, fontWeight: FontWeight.w800))]),
        const SizedBox(height: 10),
        Text(value, style: TextStyle(color: color, fontSize: 29, fontWeight: FontWeight.w300, height: 1)),
        const SizedBox(height: 7),
        ClipRRect(borderRadius: BorderRadius.circular(99), child: LinearProgressIndicator(value: progress.clamp(0.0, 1.0), minHeight: 5,
          backgroundColor: const Color(0x22FFFFFF), valueColor: AlwaysStoppedAnimation<Color>(color))),
        const SizedBox(height: 7),
        Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: NovaColors.muted, fontSize: 9, fontWeight: FontWeight.w600)),
      ]));
  }

  Widget _compactInfo({required IconData icon, required String title, required String value, required Color color, String? footer}) {
    return NovaCard(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12), radius: 17, borderColor: color.withAlpha(65),
      child: Row(children: [
        Icon(icon, color: color, size: 20), const SizedBox(width: 9),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: NovaColors.muted, fontSize: 9, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          Text(value, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: color, fontSize: 13, fontWeight: FontWeight.w900)),
          if (footer != null) Text(footer, style: const TextStyle(color: NovaColors.dim, fontSize: 8.5)),
        ])),
      ]));
  }

  void _openNovaService(String key) {
    switch (key) {
      case 'act':
      case 'ppp':
        _openRoute(const PppoeScreen());
        break;
      case 'hot':
        _openRoute(const HotspotScreen());
        break;
      case 'sales':
        _openRoute(const BillingScreen());
        break;
      case 'nb':
        _openRoute(const TowersScreen());
        break;
      case 'radar':
        _openRoute(const NetworkDoctorScreen());
        break;
      case 'notif':
        _showAlerts();
        break;
      default:
        showNovaToast(context, 'هذه الوحدة ظاهرة وجاهزة للربط — سنفعّلها في المرحلة التالية');
    }
  }

  Widget _novaServiceTile(String title, String subtitle, IconData icon, String key, Color accent) {
    final width = (MediaQuery.of(context).size.width - 42) / 2;
    return SizedBox(
      width: width,
      child: NovaCard(
        onTap: () => _openNovaService(key),
        padding: const EdgeInsets.all(13),
        radius: 21,
        borderColor: accent.withAlpha(95),
        gradient: const LinearGradient(
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
          colors: [Color(0xFF1A2230), Color(0xFF111722), Color(0xFF090D15)],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 46,
                  height: 46,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [accent.withAlpha(65), accent.withAlpha(12)],
                    ),
                    borderRadius: BorderRadius.circular(15),
                    border: Border.all(color: accent.withAlpha(175), width: 1.1),
                    boxShadow: [BoxShadow(color: accent.withAlpha(30), blurRadius: 15, spreadRadius: -2)],
                  ),
                  child: Icon(icon, color: accent, size: 24),
                ),
                const Spacer(),
                Icon(Icons.north_west_rounded, color: accent.withAlpha(190), size: 16),
              ],
            ),
            const SizedBox(height: 13),
            Text(title, maxLines: 2, overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Color(0xFFFFF8E8), fontSize: 12.5, height: 1.25, fontWeight: FontWeight.w900)),
            const SizedBox(height: 5),
            Text(subtitle, maxLines: 2, overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Color(0xFFAAAFAF), fontSize: 9.5, height: 1.25, fontWeight: FontWeight.w600)),
          ],
        ),
      ),
    );
  }

  Widget _topAction(IconData i,String tip,VoidCallback f)=>Tooltip(message:tip,child:InkWell(onTap:f,borderRadius:BorderRadius.circular(15),
    child:Container(width:42,height:42,decoration:BoxDecoration(color:const Color(0xFF0D111B),borderRadius:BorderRadius.circular(15),border:Border.all(color:NovaColors.borderGold)),
      child:Icon(i,color:NovaColors.goldLight,size:20))));
  Widget _dashTile(Gradient grad,{required Widget child})=>Container(
    width:double.infinity,
    decoration:BoxDecoration(
      gradient:grad,
      borderRadius:BorderRadius.circular(23),
      border:Border.all(color:Colors.white.withAlpha(42),width:0.9),
      boxShadow:[
        BoxShadow(color:Colors.black.withAlpha(105),blurRadius:20,offset:const Offset(0,9)),
        BoxShadow(color:NovaColors.gold.withAlpha(10),blurRadius:18,spreadRadius:-4),
      ],
    ),
    clipBehavior:Clip.antiAlias,
    child:Stack(children:[
      Positioned.fill(child:IgnorePointer(child:DecoratedBox(decoration:BoxDecoration(
        gradient:LinearGradient(begin:Alignment.topLeft,end:Alignment.bottomCenter,
          colors:[Colors.white.withAlpha(34),Colors.white.withAlpha(5),Colors.transparent],
          stops:const [0,0.24,0.72]),
      )))),
      Padding(padding:const EdgeInsets.all(10),
        child:DefaultTextStyle(style:const TextStyle(color:Colors.white),child:child)),
    ]),
  );
  Widget _dashButton(IconData i,String t,VoidCallback f)=>InkWell(onTap:f,borderRadius:BorderRadius.circular(22),
    child:Container(decoration:BoxDecoration(gradient:const LinearGradient(colors:[Color(0xFF101722),Color(0xFF080D15)]),borderRadius:BorderRadius.circular(22),border:Border.all(color:NovaColors.borderGold)),
      child:Column(mainAxisAlignment:MainAxisAlignment.center,children:[Icon(i,color:NovaColors.goldLight,size:25),const SizedBox(height:7),Text(t,style:const TextStyle(color:NovaColors.text,fontSize:11,fontWeight:FontWeight.w900))])));
}

class _MiniMetric extends StatelessWidget {
  final String label;
  final String value;
  final double progress;
  final Color color;

  const _MiniMetric({
    required this.label,
    required this.value,
    required this.progress,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xFF0A0E17),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: NovaColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: const TextStyle(color: NovaColors.dim, fontSize: 10, fontWeight: FontWeight.w700), maxLines: 1, overflow: TextOverflow.ellipsis),
          const SizedBox(height: 3),
          LtrText(value, style: TextStyle(color: color, fontSize: 12.5, fontWeight: FontWeight.w900), maxLines: 1, overflow: TextOverflow.ellipsis),
          const SizedBox(height: 5),
          ClipRRect(
            borderRadius: BorderRadius.circular(99),
            child: LinearProgressIndicator(
              value: progress.clamp(0.05, 1.0),
              minHeight: 3.5,
              backgroundColor: const Color(0x18FFFFFF),
              valueColor: AlwaysStoppedAnimation<Color>(color),
            ),
          ),
        ],
      ),
    );
  }
}

class _StatTile extends StatelessWidget {
  final String value;
  final String label;
  final Color accent;

  const _StatTile({required this.value, required this.label, required this.accent});

  @override
  Widget build(BuildContext context) {
    return NovaCard(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
      radius: 16,
      child: Column(
        children: [
          LtrText(
            value,
            style: TextStyle(color: accent, fontSize: 24, fontWeight: FontWeight.w900),
          ),
          const SizedBox(height: 4),
          Text(
            label,
            style: const TextStyle(color: NovaColors.textSub, fontSize: 12, fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }
}

class _NavTile extends StatelessWidget {
  final String title;
  final String subtitle;
  final String badge;
  final Color badgeColor;
  final IconData icon;
  final VoidCallback onTap;

  const _NavTile({
    required this.title,
    required this.subtitle,
    required this.badge,
    required this.badgeColor,
    required this.icon,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return NovaCard(
      onTap: onTap,
      padding: const EdgeInsets.all(14),
      borderColor: NovaColors.borderStrong,
      radius: 18,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    begin: Alignment.topRight,
                    end: Alignment.bottomLeft,
                    colors: [Color(0x36F5DA82), Color(0x12A67F1B)],
                  ),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: NovaColors.borderGold, width: 1),
                ),
                child: Icon(icon, color: NovaColors.goldLight, size: 23),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: NovaTag(
                    text: badge,
                    color: badgeColor,
                    bgColor: badgeColor.withAlpha(32),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Text(
            title,
            style: const TextStyle(color: NovaColors.text, fontSize: 16, fontWeight: FontWeight.w900),
          ),
          const SizedBox(height: 3),
          Text(
            subtitle,
            style: const TextStyle(color: NovaColors.muted, fontSize: 11.5, fontWeight: FontWeight.w600),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}

class _LiveWavePainter extends CustomPainter {
  final List<double> samples;
  _LiveWavePainter(this.samples);

  @override
  void paint(Canvas canvas, Size size) {
    if (samples.length < 2) return;
    double maxV = 1.0;
    for (final v in samples) {
      if (v > maxV) maxV = v;
    }
    maxV *= 1.18;

    final path = Path();
    final fillPath = Path();
    final dx = size.width / (samples.length - 1);

    for (int i = 0; i < samples.length; i++) {
      final x = i * dx;
      final norm = (samples[i] / maxV).clamp(0.0, 1.0);
      final y = size.height - (norm * (size.height - 8)) - 4;
      if (i == 0) {
        path.moveTo(x, y);
        fillPath.moveTo(x, size.height);
        fillPath.lineTo(x, y);
      } else {
        final prevX = (i - 1) * dx;
        final prevNorm = (samples[i - 1] / maxV).clamp(0.0, 1.0);
        final prevY = size.height - (prevNorm * (size.height - 8)) - 4;
        final cx = (prevX + x) / 2;
        path.cubicTo(cx, prevY, cx, y, x, y);
        fillPath.cubicTo(cx, prevY, cx, y, x, y);
      }
    }

    fillPath.lineTo(size.width, size.height);
    fillPath.close();

    final fillPaint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0x55D4AF37), Color(0x00D4AF37)],
      ).createShader(Rect.fromLTWH(0, 0, size.width, size.height));
    canvas.drawPath(fillPath, fillPaint);

    final linePaint = Paint()
      ..color = NovaColors.goldLight
      ..strokeWidth = 2.2
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    canvas.drawPath(path, linePaint);
  }

  @override
  bool shouldRepaint(covariant _LiveWavePainter oldDelegate) => true;
}
