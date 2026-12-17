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
            if (tm > 0) _ramPct = (((tm - fm) / tm) * 100).round().clamp(0, 100);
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

  @override
  Widget build(BuildContext context) {
    final dlParts = fmtSpeedParts(_dlBps);
    final ulParts = fmtSpeedParts(_ulBps);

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
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 28),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // 1. Luxury Top Bar
                    Row(
                      children: [
                        Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            gradient: const LinearGradient(
                              begin: Alignment.topRight,
                              end: Alignment.bottomLeft,
                              colors: [Color(0x40F5DA82), Color(0x14A67F1B)],
                            ),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: NovaColors.borderGold, width: 1.3),
                          ),
                          child: const Center(
                            child: LtrText(
                              'N',
                              style: TextStyle(
                                color: NovaColors.goldLight,
                                fontSize: 21,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 11),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              LtrText(
                                _identity,
                                style: const TextStyle(
                                  color: NovaColors.text,
                                  fontSize: 18,
                                  fontWeight: FontWeight.w900,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              const SizedBox(height: 3),
                              Row(
                                children: [
                                  Container(
                                    width: 8,
                                    height: 8,
                                    decoration: BoxDecoration(
                                      color: _error.isEmpty ? NovaColors.online : NovaColors.offline,
                                      shape: BoxShape.circle,
                                      boxShadow: [
                                        BoxShadow(
                                          color: (_error.isEmpty ? NovaColors.online : NovaColors.offline).withAlpha(160),
                                          blurRadius: 8,
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Flexible(
                                    child: Text(
                                      _error.isEmpty
                                          ? 'متصل${_version.isNotEmpty ? ' • v$_version' : ''}${_board.isNotEmpty ? ' • $_board' : ''}'
                                          : 'خطأ في الاتصال',
                                      style: const TextStyle(color: NovaColors.muted, fontSize: 11.5, fontWeight: FontWeight.w700),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        NovaIconButton(
                          icon: Icons.refresh_rounded,
                          onTap: _loading ? null : _refreshAll,
                          tooltip: 'تحديث',
                        ),
                        const SizedBox(width: 8),
                        NovaIconButton(
                          icon: Icons.router_rounded,
                          onTap: _switchRouter,
                          color: NovaColors.goldLight,
                          tooltip: 'تبديل الراوتر',
                        ),
                      ],
                    ),

                    if (_error.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      NovaCard(
                        borderColor: NovaColors.offline,
                        padding: const EdgeInsets.all(12),
                        child: Row(
                          children: [
                            const Icon(Icons.warning_amber_rounded, color: NovaColors.offline),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(_error, style: const TextStyle(color: Color(0xFFFCA5A5), fontSize: 12.5)),
                            ),
                            TextButton(
                              onPressed: _refreshAll,
                              child: const Text('إعادة', style: TextStyle(color: NovaColors.goldLight, fontWeight: FontWeight.w800)),
                            ),
                          ],
                        ),
                      ),
                    ],

                    const SizedBox(height: 14),

                    // 2. Hero Live Traffic & Server Pulse Card (1000ms)
                    NovaCard(
                      gradient: NovaColors.heroGradient,
                      borderColor: NovaColors.borderGold,
                      padding: const EdgeInsets.all(16),
                      radius: 22,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              const Icon(Icons.bolt_rounded, color: NovaColors.goldLight, size: 19),
                              const SizedBox(width: 6),
                              const Expanded(
                                child: Text(
                                  'السحب الحي ونبض السيرفر',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(color: NovaColors.goldLight, fontSize: 13.5, fontWeight: FontWeight.w900),
                                ),
                              ),
                              const SizedBox(width: 8),
                              NovaTag(
                                text: 'حي كل 1ث',
                                color: NovaColors.online,
                                bgColor: NovaColors.onlineBg,
                              ),
                            ],
                          ),
                          const SizedBox(height: 14),
                          Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text('التنزيل الحي (DL)', style: TextStyle(color: NovaColors.muted, fontSize: 11.5)),
                                    const SizedBox(height: 2),
                                    Row(
                                      crossAxisAlignment: CrossAxisAlignment.baseline,
                                      textBaseline: TextBaseline.alphabetic,
                                      children: [
                                        LtrText(
                                          dlParts.value,
                                          style: const TextStyle(
                                            color: NovaColors.goldLight,
                                            fontSize: 30,
                                            fontWeight: FontWeight.w900,
                                          ),
                                        ),
                                        const SizedBox(width: 5),
                                        LtrText(
                                          dlParts.unit,
                                          style: const TextStyle(
                                            color: NovaColors.gold,
                                            fontSize: 13,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                              Container(width: 1, height: 42, color: NovaColors.border),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text('الرفع الحي (UL)', style: TextStyle(color: NovaColors.muted, fontSize: 11.5)),
                                    const SizedBox(height: 2),
                                    Row(
                                      crossAxisAlignment: CrossAxisAlignment.baseline,
                                      textBaseline: TextBaseline.alphabetic,
                                      children: [
                                        LtrText(
                                          ulParts.value,
                                          style: const TextStyle(
                                            color: NovaColors.sky,
                                            fontSize: 26,
                                            fontWeight: FontWeight.w900,
                                          ),
                                        ),
                                        const SizedBox(width: 5),
                                        LtrText(
                                          ulParts.unit,
                                          style: const TextStyle(
                                            color: NovaColors.sky,
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          SizedBox(
                            height: 54,
                            child: CustomPaint(
                              painter: _LiveWavePainter(_waveSamples),
                              size: const Size(double.infinity, 54),
                            ),
                          ),
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              Expanded(child: _MiniMetric(label: 'المعالج CPU', value: '$_cpu%', progress: _cpu / 100.0, color: _cpu > 75 ? NovaColors.offline : NovaColors.online)),
                              const SizedBox(width: 8),
                              Expanded(child: _MiniMetric(label: 'الذاكرة RAM', value: '$_ramPct%', progress: _ramPct / 100.0, color: NovaColors.sky)),
                              const SizedBox(width: 8),
                              Expanded(
                                child: _MiniMetric(
                                  label: _voltage.isNotEmpty ? 'الفولت / حرارة' : 'التشغيل',
                                  value: _voltage.isNotEmpty ? '$_voltage $_temp'.trim() : (_uptime.isEmpty ? '—' : _uptime),
                                  progress: 1.0,
                                  color: NovaColors.gold,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),

                    const SizedBox(height: 14),

                    // 3. Four Live Stat Tiles (Compact 2x2)
                    Row(
                      children: [
                        Expanded(child: _StatTile(value: '$_pppActive', label: 'متصل البرودباند', accent: NovaColors.online)),
                        const SizedBox(width: 10),
                        Expanded(child: _StatTile(value: '$_hsActive', label: 'متصل الهوتسبوت', accent: NovaColors.sky)),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(child: _StatTile(value: '$_pppTotal', label: 'إجمالي الحسابات', accent: NovaColors.goldLight)),
                        const SizedBox(width: 10),
                        Expanded(child: _StatTile(value: '$_runningPorts', label: 'المنافذ الفيزيائية', accent: NovaColors.text)),
                      ],
                    ),

                    const SizedBox(height: 18),
                    const Padding(
                      padding: EdgeInsets.only(right: 4, bottom: 10),
                      child: Text(
                        'أقسام التحكم الرئيسية',
                        style: TextStyle(color: NovaColors.goldLight, fontSize: 14, fontWeight: FontWeight.w900),
                      ),
                    ),

                    // 4. Flagship 2x2 Navigation Grid (All 4 Modules LIVE!)
                    Row(
                      children: [
                        Expanded(
                          child: _NavTile(
                            title: 'البرودباند',
                            subtitle: 'PPPoE والتحصيل',
                            badge: '$_pppActive متصل',
                            badgeColor: NovaColors.online,
                            icon: Icons.people_alt_rounded,
                            onTap: () => _openRoute(const PppoeScreen()),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: _NavTile(
                            title: 'الهوتسبوت',
                            subtitle: 'الكروت والبطاقات',
                            badge: '$_hsActive نشط',
                            badgeColor: NovaColors.sky,
                            icon: Icons.wifi_tethering_rounded,
                            onTap: () => _openRoute(const HotspotScreen()),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: _NavTile(
                            title: 'غرفة الأبراج',
                            subtitle: 'الأبراج والربط الجماعي',
                            badge: _towersCount > 0 ? '$_towersCount برج' : 'إدارة',
                            badgeColor: NovaColors.goldLight,
                            icon: Icons.cell_tower_rounded,
                            onTap: () => _openRoute(const TowersScreen()),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: _NavTile(
                            title: 'صندوق التحصيل',
                            subtitle: 'إيرادات الشهر',
                            badge: '${_monthIncome.toStringAsFixed(_monthIncome % 1 == 0 ? 0 : 1)}\$',
                            badgeColor: NovaColors.online,
                            icon: Icons.account_balance_wallet_rounded,
                            onTap: () => _openRoute(const BillingScreen()),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(child: _NavTile(
                          title: 'أجهزة البث والصحون',
                          subtitle: 'اكتشاف • موديلات • مفضلة',
                          badge: 'اكتشاف حي',
                          badgeColor: NovaColors.sky,
                          icon: Icons.settings_input_antenna_rounded,
                          onTap: () => _openRoute(const BroadcastDevicesScreen()),
                        )),
                        const SizedBox(width: 10),
                        Expanded(child: _NavTile(
                          title: 'طبيب الشبكة',
                          subtitle: '7 مراحل تشخيص آمن',
                          badge: 'تشخيص ذكي',
                          badgeColor: NovaColors.online,
                          icon: Icons.health_and_safety_rounded,
                          onTap: () => _openRoute(const NetworkDoctorScreen()),
                        )),
                      ],

                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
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
