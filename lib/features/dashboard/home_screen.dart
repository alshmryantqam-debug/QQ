import 'dart:async';
import 'package:flutter/material.dart';
import '../../core/mikrotik/mikrotik_client.dart';
import '../../core/storage/router_store.dart';
import '../../core/theme/nova_theme.dart';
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
  Timer? timer;
  bool busy = false;
  String identity = '—', version = '—', uptime = '—';
  int cpu = 0, ppp = 0, hot = 0, total = 0, wan = 0;

  @override
  void initState() {
    super.initState();
    _refresh();
    timer = Timer.periodic(const Duration(seconds: 5), (_) => _refresh());
  }

  Future<void> _refresh() async {
    if (busy) return;
    busy = true;
    try {
      final identityResult = await widget.client.command('/system/identity/print');
      final resource = await widget.client.command('/system/resource/print');
      final activePpp = await widget.client.command('/ppp/active/print');
      final activeHotspot = await widget.client.command('/ip/hotspot/active/print');
      final secrets = await widget.client.command('/ppp/secret/print');
      final interfaces = await widget.client.command('/interface/print');
      if (!mounted) return;
      setState(() {
        if (identityResult.rows.isNotEmpty) identity = identityResult.rows.first['name'] ?? identity;
        if (resource.rows.isNotEmpty) {
          version = resource.rows.first['version'] ?? version;
          uptime = resource.rows.first['uptime'] ?? uptime;
          cpu = int.tryParse(resource.rows.first['cpu-load'] ?? '0') ?? 0;
        }
        ppp = activePpp.rows.length;
        hot = activeHotspot.rows.length;
        total = secrets.rows.length;
        wan = interfaces.rows.where((row) => row['running'] == 'true').length;
      });
    } finally { busy = false; }
  }

  @override
  void dispose() {
    timer?.cancel();
    widget.client.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(identity),
        Text(version, style: const TextStyle(fontSize: 11, color: Colors.white54)),
      ]),
      actions: [IconButton(onPressed: _refresh, icon: const Icon(Icons.refresh))],
    ),
    body: ListView(padding: const EdgeInsets.all(14), children: [
      Card(child: Padding(padding: const EdgeInsets.all(20), child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('نبض الراوتر', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: NovaTheme.light)),
          const SizedBox(height: 14),
          Text('CPU  $cpu%', textDirection: TextDirection.ltr, style: const TextStyle(fontSize: 22)),
          Text('Uptime  $uptime', textDirection: TextDirection.ltr),
        ],
      ))),
      GridView.count(
        crossAxisCount: 2, shrinkWrap: true, physics: const NeverScrollableScrollPhysics(),
        childAspectRatio: 1.7,
        children: [
          _counter('PPPoE متصل', ppp), _counter('Hotspot متصل', hot),
          _counter('حسابات PPPoE', total), _counter('المنافذ العاملة', wan),
        ],
      ),
      _tile('البرودباند (PPPoE)', 'المشتركون والحالات', Icons.people,
        () => Navigator.push(context, MaterialPageRoute(builder: (_) => PppoeScreen(client: widget.client)))),
      _tile('غرفة الأبراج', 'إدارة الأبراج', Icons.cell_tower,
        () => Navigator.push(context, MaterialPageRoute(builder: (_) => TowersScreen(client: widget.client)))),
      _tile('صندوق التحصيل', 'سجل الدفعات', Icons.account_balance_wallet,
        () => Navigator.push(context, MaterialPageRoute(builder: (_) => const PaymentsScreen()))),
      _tile('الهوتسبوت (Hotspot)', 'تُفعّل في الدفعة الثانية', Icons.wifi_tethering,
        () => ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('ميزة الهوتسبوت قادمة في الدفعة الثانية')))),
    ]),
  );

  Widget _counter(String title, int value) => Card(child: Padding(
    padding: const EdgeInsets.all(12),
    child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
      Text('$value', textDirection: TextDirection.ltr, style: const TextStyle(fontSize: 25, color: NovaTheme.light, fontWeight: FontWeight.bold)),
      Text(title, textAlign: TextAlign.center),
    ]),
  ));

  Widget _tile(String title, String subtitle, IconData icon, VoidCallback onTap) => Card(
    child: ListTile(
      leading: Icon(icon, color: NovaTheme.light, size: 30),
      title: Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
      subtitle: Text(subtitle),
      trailing: const Icon(Icons.chevron_left, color: NovaTheme.gold),
      onTap: onTap,
    ),
  );
}
