import 'dart:async';
import 'package:flutter/material.dart';
import '../../core/mikrotik/mikrotik_client.dart';
import '../../core/storage/nova_db.dart';
import '../../core/storage/router_store.dart';
import '../../core/theme/nova_theme.dart';
import '../auth/login_screen.dart';
import '../pppoe/pppoe_screen.dart';
import '../towers/towers_screen.dart';
import '../payments/payments_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.client, required this.router});
  final MikrotikClient client;
  final RouterProfile router;
  @override
  State<HomeScreen> createState() => _HomeState();
}

class _HomeState extends State<HomeScreen> {
  Timer? refreshTimer, trafficTimer;
  bool busy = false, trafficBusy = false;
  String identity = '—', version = '—', uptime = '—';
  String? temperature, voltage;
  int cpu = 0, ram = 0, ppp = 0, hot = 0, total = 0, wan = 0, towers = 0;
  double monthlyCollected = 0;
  double downloadMbps = 0, uploadMbps = 0;
  final List<double> history = List<double>.filled(25, 0, growable: true);
  List<String> trafficInterfaces = [];

  @override
  void initState() {
    super.initState();
    _refresh();
    refreshTimer = Timer.periodic(const Duration(seconds: 5), (_) => _refresh());
    trafficTimer = Timer.periodic(const Duration(seconds: 1), (_) => _sampleTraffic());
  }

  static double _number(String? value) =>
      double.tryParse((value ?? '').replaceAll(RegExp(r'[^0-9.-]'), '')) ?? 0;

  Future<void> _refresh() async {
    if (busy) return;
    busy = true;
    try {
      final results = await Future.wait([
        widget.client.command('/system/identity/print'),
        widget.client.command('/system/resource/print'),
        widget.client.command('/ppp/active/print'),
        widget.client.command('/ip/hotspot/active/print'),
        widget.client.command('/ppp/secret/print'),
        widget.client.command('/interface/ethernet/print'),
        widget.client.command('/interface/list/member/print'),
        widget.client.command('/system/health/print'),
      ]);
      final resource = results[1].rows.isEmpty ? <String, String>{} : results[1].rows.first;
      final health = results[7].rows.isEmpty ? <String, String>{} : results[7].rows.first;
      final totalMemory = _number(resource['total-memory']);
      final freeMemory = _number(resource['free-memory']);
      final wanMembers = results[6].rows.where((r) => (r['list'] ?? '').toLowerCase() == 'wan')
        .map((r) => r['interface'] ?? '').where((s) => s.isNotEmpty).toList();
      final pppoeInterfaces = (await widget.client.command('/interface/print')).rows
        .map((r) => r['name'] ?? '').where((s) => s.startsWith('<pppoe-')).toList();
      final temperatures = health.entries.where((e) => e.key.toLowerCase().contains('temperature')).map((e) => e.value).toList();
      final voltages = health.entries.where((e) => e.key.toLowerCase().contains('voltage')).map((e) => e.value).toList();
      if (!mounted) return;
      setState(() {
        if (results[0].rows.isNotEmpty) identity = results[0].rows.first['name'] ?? identity;
        version = resource['version'] ?? version;
        uptime = resource['uptime'] ?? uptime;
        cpu = _number(resource['cpu-load']).round().clamp(0, 100).toInt();
        ram = totalMemory > 0 ? ((totalMemory - freeMemory) * 100 / totalMemory).round().clamp(0, 100).toInt() : 0;
        ppp = results[2].rows.length;
        hot = results[3].rows.length;
        total = results[4].rows.length;
        wan = results[5].rows.where((r) => r['running'] == 'true').length;
        trafficInterfaces = wanMembers.isNotEmpty ? wanMembers : pppoeInterfaces;
        temperature = temperatures.isEmpty ? null : temperatures.first;
        voltage = voltages.isEmpty ? null : voltages.first;
      });
      final towerRows = await NovaDb.instance.towers();
      final paymentRows = await NovaDb.instance.payments();
      final now = DateTime.now();
      final monthTotal = paymentRows.where((row) {
        final date = DateTime.tryParse(row['created_at']?.toString() ?? '');
        return date != null && date.year == now.year && date.month == now.month;
      }).fold<double>(0, (sum, row) => sum + ((row['amount'] as num?)?.toDouble() ?? 0));
      if (mounted) setState(() { towers = towerRows.length; monthlyCollected = monthTotal; });
    } catch (_) {
      // Keep last successful router snapshot if an optional command is unavailable.
    } finally {
      busy = false;
    }
  }

  Future<void> _sampleTraffic() async {
    if (trafficBusy || trafficInterfaces.isEmpty) return;
    trafficBusy = true;
    try {
      double rx = 0, tx = 0;
      for (final name in trafficInterfaces) {
        final result = await widget.client.command('/interface/monitor-traffic',
          {'interface': name, 'once': ''}, const Duration(seconds: 4));
        if (result.rows.isEmpty) continue;
        rx += _number(result.rows.first['rx-bits-per-second']);
        tx += _number(result.rows.first['tx-bits-per-second']);
      }
      if (!mounted) return;
      setState(() {
        downloadMbps = rx / 1000000;
        uploadMbps = tx / 1000000;
        history.removeAt(0);
        history.add(downloadMbps);
      });
    } catch (_) {
      // No synthetic samples: preserve the last successful reading.
    } finally {
      trafficBusy = false;
    }
  }

  @override
  void dispose() {
    refreshTimer?.cancel();
    trafficTimer?.cancel();
    widget.client.close();
    super.dispose();
  }

  Future<void> _switchRouter() async {
    await Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const LoginScreen()), (route) => false);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: NovaTheme.bg,
    body: Container(
      decoration: const BoxDecoration(gradient: RadialGradient(
        center: Alignment.topCenter, radius: 1.35,
        colors: [Color(0x24D4AF37), NovaTheme.bg], stops: [0, .78])),
      child: SafeArea(bottom: false, child: RefreshIndicator(
        color: NovaTheme.light, backgroundColor: NovaTheme.panel, onRefresh: _refresh,
        child: ListView(padding: const EdgeInsets.fromLTRB(15, 12, 15, 30), children: [
          _topBar(),
          const SizedBox(height: 18),
          _heroCard(),
          const SizedBox(height: 17),
          _sectionLabel('مؤشرات الشبكة', 'LIVE NETWORK'),
          const SizedBox(height: 9),
          GridView.count(crossAxisCount: 2, shrinkWrap: true, physics: const NeverScrollableScrollPhysics(),
            crossAxisSpacing: 10, mainAxisSpacing: 10, childAspectRatio: 1.72,
            children: [
              _metric('متصل PPPoE', ppp, NovaTheme.online, Icons.people_alt_rounded),
              _metric('متصل Hotspot', hot, NovaTheme.cyan, Icons.wifi_tethering_rounded),
              _metric('إجمالي البرودباند', total, NovaTheme.light, Icons.groups_2_rounded),
              _metric('منافذ WAN / Ethernet', wan, NovaTheme.gold, Icons.settings_ethernet_rounded),
            ]),
          const SizedBox(height: 19),
          _sectionLabel('مركز الإدارة', 'CONTROL CENTER'),
          const SizedBox(height: 9),
          GridView.count(crossAxisCount: 2, shrinkWrap: true, physics: const NeverScrollableScrollPhysics(),
            crossAxisSpacing: 11, mainAxisSpacing: 11, childAspectRatio: 1.13,
            children: [
              _actionTile('البرودباند', 'PPPoE', Icons.people_alt_rounded, '$ppp متصل', NovaTheme.online,
                () => Navigator.push(context, MaterialPageRoute(builder: (_) => PppoeScreen(client: widget.client)))),
              _actionTile('غرفة الأبراج', 'TOWERS', Icons.cell_tower_rounded, '$towers برج', NovaTheme.cyan,
                () => Navigator.push(context, MaterialPageRoute(builder: (_) => TowersScreen(client: widget.client)))),
              _actionTile('صندوق التحصيل', 'BILLING', Icons.account_balance_wallet_rounded, 'تحصيل ${monthlyCollected.toStringAsFixed(0)}', NovaTheme.light,
                () => Navigator.push(context, MaterialPageRoute(builder: (_) => const PaymentsScreen()))),
              _actionTile('الهوتسبوت', 'HOTSPOT', Icons.wifi_tethering_rounded, '$hot متصل', NovaTheme.fresh,
                () => ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('إدارة الهوتسبوت غير متاحة في هذه النسخة')))),
            ]),
          const SizedBox(height: 12),
          Center(child: Text('NOVA ISP  •  ' + widget.router.label,
            style: const TextStyle(color: Colors.white30, fontSize: 10))),
        ]),
      )),
    ),
  );

  Widget _topBar() => Row(children: [
    Container(width: 49, height: 49, decoration: BoxDecoration(
      gradient: NovaTheme.goldGradient, borderRadius: BorderRadius.circular(16),
      border: Border.all(color: const Color(0x99FFE9A3)),
      boxShadow: [BoxShadow(color: NovaTheme.gold.withValues(alpha: .22), blurRadius: 18)]),
      child: const Center(child: Text('N', style: TextStyle(color: Color(0xFF17130A), fontSize: 29, fontWeight: FontWeight.w900)))),
    const SizedBox(width: 12),
    Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(identity == '—' ? widget.router.label : identity, maxLines: 1, overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900, color: Colors.white)),
      const SizedBox(height: 4),
      Row(children: [
        Container(width: 7, height: 7, decoration: const BoxDecoration(color: NovaTheme.online, shape: BoxShape.circle,
          boxShadow: [BoxShadow(color: NovaTheme.online, blurRadius: 7)])),
        const SizedBox(width: 6),
        Text('متصل  •  $version', textDirection: TextDirection.ltr,
          style: const TextStyle(fontSize: 10, color: NovaTheme.online, fontWeight: FontWeight.w700)),
      ]),
    ])),
    _glassButton(Icons.router_rounded, 'تبديل الراوتر', _switchRouter),
    const SizedBox(width: 8),
    _glassButton(Icons.refresh_rounded, 'تحديث', _refresh),
  ]);

  Widget _glassButton(IconData icon, String tooltip, VoidCallback action) => Tooltip(
    message: tooltip, child: InkWell(onTap: action, borderRadius: BorderRadius.circular(15),
      child: Container(width: 43, height: 43,
        decoration: BoxDecoration(color: const Color(0x99151D2D), borderRadius: BorderRadius.circular(15),
          border: Border.all(color: const Color(0x665B6578))),
        child: Icon(icon, color: NovaTheme.light, size: 21))));

  Widget _heroCard() => Container(
    padding: const EdgeInsets.fromLTRB(17, 17, 17, 15),
    decoration: BoxDecoration(gradient: NovaTheme.panelGradient, borderRadius: BorderRadius.circular(25),
      border: Border.all(color: NovaTheme.gold.withValues(alpha: .45)),
      boxShadow: [BoxShadow(color: NovaTheme.gold.withValues(alpha: .09), blurRadius: 24),
        const BoxShadow(color: Colors.black45, blurRadius: 20, offset: Offset(0, 9))]),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        const Icon(Icons.bolt_rounded, color: NovaTheme.light, size: 18),
        const SizedBox(width: 6),
        const Expanded(child: Text('السحب الحي ونبض السيرفر',
          style: TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w800))),
        Container(padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
          decoration: BoxDecoration(color: const Color(0x2222C55E), borderRadius: BorderRadius.circular(20)),
          child: const Text('● LIVE', style: TextStyle(color: NovaTheme.online, fontSize: 9, fontWeight: FontWeight.w900))),
      ]),
      const SizedBox(height: 17),
      Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        Expanded(child: _speed('تنزيل', downloadMbps, NovaTheme.light, Icons.south_rounded)),
        const SizedBox(width: 10),
        Expanded(child: _speed('رفع', uploadMbps, NovaTheme.cyan, Icons.north_rounded)),
      ]),
      const SizedBox(height: 10),
      SizedBox(height: 75, width: double.infinity, child: CustomPaint(painter: _TrafficPainter(List<double>.of(history)))),
      const SizedBox(height: 13),
      Row(children: [
        Expanded(child: _health('CPU', '$cpu%', cpu / 100, NovaTheme.cyan)),
        const SizedBox(width: 12),
        Expanded(child: _health('RAM', '$ram%', ram / 100, NovaTheme.light)),
        const SizedBox(width: 12),
        Expanded(child: _health('UPTIME', uptime, 1, NovaTheme.online, compact: true)),
      ]),
      if ((temperature?.isNotEmpty ?? false) || (voltage?.isNotEmpty ?? false)) ...[
        const SizedBox(height: 9),
        Wrap(spacing: 14, children: [
          if (temperature?.isNotEmpty ?? false) _smallHealth('الحرارة', temperature!),
          if (voltage?.isNotEmpty ?? false) _smallHealth('الفولتية', voltage!),
        ]),
      ],
    ]),
  );

  Widget _speed(String label, double value, Color color, IconData icon) => Column(
    crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [Icon(icon, size: 15, color: color), const SizedBox(width: 5),
        Text(label, style: const TextStyle(color: Colors.white54, fontSize: 11))]),
      const SizedBox(height: 3),
      FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerRight,
        child: Text(value.toStringAsFixed(2), textDirection: TextDirection.ltr,
          style: TextStyle(color: color, fontSize: 34, height: 1, fontWeight: FontWeight.w900, letterSpacing: -1.3))),
      const Text('Mbps', style: TextStyle(color: Colors.white38, fontSize: 10)),
    ]);

  Widget _health(String label, String value, double progress, Color color, {bool compact = false}) => Column(
    crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(label, style: const TextStyle(color: Colors.white38, fontSize: 9, fontWeight: FontWeight.w800)),
      const SizedBox(height: 4),
      Text(value, maxLines: 1, overflow: TextOverflow.ellipsis,
        style: TextStyle(color: color, fontSize: compact ? 9 : 14, fontWeight: FontWeight.w800)),
      const SizedBox(height: 6),
      ClipRRect(borderRadius: BorderRadius.circular(8), child: LinearProgressIndicator(
        value: progress.clamp(0.0, 1.0).toDouble(), minHeight: 4, backgroundColor: Colors.white10, color: color)),
    ]);

  Widget _smallHealth(String label, String value) =>
    Text('$label  $value', style: const TextStyle(color: Colors.white54, fontSize: 10));

  Widget _sectionLabel(String title, String english) => Row(children: [
    Text(title, style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w900)),
    const Spacer(),
    Text(english, textDirection: TextDirection.ltr,
      style: const TextStyle(color: NovaTheme.darkGold, fontSize: 9, letterSpacing: 1.2, fontWeight: FontWeight.w800)),
  ]);

  Widget _metric(String title, int value, Color color, IconData icon) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    decoration: BoxDecoration(gradient: const LinearGradient(colors: [Color(0xFF151E2F), Color(0xFF0C111D)]),
      borderRadius: BorderRadius.circular(18), border: Border.all(color: color.withValues(alpha: .27))),
    child: Row(children: [
      Container(width: 35, height: 35, decoration: BoxDecoration(color: color.withValues(alpha: .12), shape: BoxShape.circle),
        child: Icon(icon, color: color, size: 18)),
      const SizedBox(width: 9),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
        Text('$value', style: TextStyle(color: color, fontSize: 21, fontWeight: FontWeight.w900)),
        Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white60, fontSize: 9)),
      ])),
    ]));

  Widget _actionTile(String title, String english, IconData icon, String? badge, Color color, VoidCallback onTap) => Material(
    color: Colors.transparent,
    child: InkWell(onTap: onTap, borderRadius: BorderRadius.circular(22),
      child: Ink(decoration: BoxDecoration(
        gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
          colors: [Color(0xFF192338), Color(0xFF0A0E18)]),
        borderRadius: BorderRadius.circular(22), border: Border.all(color: const Color(0x445D6678)),
        boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 13, offset: Offset(0, 6))]),
        child: Stack(children: [
          if (badge != null) Positioned(top: 10, right: 10, child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(color: color.withValues(alpha: .13), borderRadius: BorderRadius.circular(20)),
            child: Text(badge, style: TextStyle(color: color, fontSize: 9, fontWeight: FontWeight.w800)))),
          Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(width: 55, height: 55, decoration: BoxDecoration(shape: BoxShape.circle,
              gradient: LinearGradient(colors: [color.withValues(alpha: .28), color.withValues(alpha: .06)]),
              border: Border.all(color: color.withValues(alpha: .55)),
              boxShadow: [BoxShadow(color: color.withValues(alpha: .13), blurRadius: 16)]),
              child: Icon(icon, color: color, size: 28)),
            const SizedBox(height: 10),
            Text(title, style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w900)),
            const SizedBox(height: 3),
            Text(english, textDirection: TextDirection.ltr,
              style: const TextStyle(color: Colors.white38, fontSize: 8, letterSpacing: 1.4, fontWeight: FontWeight.w700)),
          ])),
        ]))));
}

class _TrafficPainter extends CustomPainter {
  _TrafficPainter(this.samples);
  final List<double> samples;
  @override
  void paint(Canvas canvas, Size size) {
    if (samples.isEmpty) return;
    final maxValue = samples.reduce((a, b) => a > b ? a : b).clamp(1.0, double.infinity);
    final points = <Offset>[];
    for (var i = 0; i < samples.length; i++) {
      final x = size.width * i / (samples.length - 1);
      final y = size.height - (samples[i] / maxValue) * (size.height * .82) - 4;
      points.add(Offset(x, y));
    }
    final line = Path()..moveTo(points.first.dx, points.first.dy);
    for (var i = 1; i < points.length; i++) {
      final a = points[i - 1], b = points[i], mid = (a.dx + b.dx) / 2;
      line.cubicTo(mid, a.dy, mid, b.dy, b.dx, b.dy);
    }
    final area = Path.from(line)..lineTo(size.width, size.height)..lineTo(0, size.height)..close();
    canvas.drawPath(area, Paint()..shader = const LinearGradient(
      begin: Alignment.topCenter, end: Alignment.bottomCenter,
      colors: [Color(0x66D4AF37), Color(0x00D4AF37)]).createShader(Offset.zero & size));
    canvas.drawPath(line, Paint()..color = NovaTheme.light..style = PaintingStyle.stroke..strokeWidth = 2.3..strokeCap = StrokeCap.round);
    canvas.drawCircle(points.last, 3.2, Paint()..color = NovaTheme.light);
    canvas.drawCircle(points.last, 6, Paint()..color = NovaTheme.gold.withValues(alpha: .22));
  }
  @override
  bool shouldRepaint(covariant _TrafficPainter oldDelegate) => oldDelegate.samples != samples;
}
