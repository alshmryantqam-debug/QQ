import 'package:flutter/material.dart';
import '../../core/mikrotik/mikrotik_client.dart';
import '../../core/storage/router_store.dart';
import '../../core/theme/nova_theme.dart';
import '../dashboard/home_screen.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});
  @override
  State<LoginScreen> createState() => _LoginState();
}

class _LoginState extends State<LoginScreen> {
  final store = RouterStore();
  final host = TextEditingController();
  final user = TextEditingController(text: 'admin');
  final pass = TextEditingController();
  final label = TextEditingController(text: 'الراوتر الرئيسي');
  final port = TextEditingController(text: '8728');
  List<RouterProfile> routers = [];
  bool busy = false;
  String? error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final saved = await store.all();
    if (!mounted) return;
    setState(() => routers = saved);
    if (saved.isNotEmpty) {
      final selected = saved.firstWhere((r) => r.isDefault, orElse: () => saved.first);
      host.text = selected.host;
      user.text = selected.username;
      pass.text = selected.password;
      label.text = selected.label;
      port.text = selected.port.toString();
    }
  }

  Future<void> _connect([RouterProfile? saved]) async {
    if (busy) return;
    final profile = saved ?? RouterProfile(
      label: label.text.trim(), host: host.text.trim(), username: user.text.trim(),
      password: pass.text, port: int.tryParse(port.text) ?? 8728, isDefault: true,
    );
    if (profile.host.isEmpty || profile.username.isEmpty || profile.port < 1 || profile.port > 65535) {
      setState(() => error = 'أدخل عنوان الراوتر واسم المستخدم والمنفذ بشكل صحيح');
      return;
    }
    setState(() { busy = true; error = null; });
    final client = MikrotikClient(host: profile.host, username: profile.username, password: profile.password, port: profile.port);
    try {
      await client.connect();
      if (!mounted) { await client.close(); return; }
      Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => HomeScreen(client: client, router: profile)));
    } catch (e) {
      await client.close();
      if (mounted) setState(() => error = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _save() async {
    final profile = RouterProfile(
      label: label.text.trim().isEmpty ? 'راوتر' : label.text.trim(),
      host: host.text.trim(), username: user.text.trim(), password: pass.text,
      port: int.tryParse(port.text) ?? 8728, isDefault: true,
    );
    final updated = [profile, ...routers.where((r) => r.host != profile.host).map((r) => RouterProfile(
      label: r.label, host: r.host, username: r.username, password: r.password,
      port: r.port, isDefault: false, networkName: r.networkName,
    ))];
    await store.save(updated);
    if (mounted) setState(() => routers = updated);
  }

  @override
  void dispose() {
    host.dispose(); user.dispose(); pass.dispose(); label.dispose(); port.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Container(
      decoration: const BoxDecoration(gradient: RadialGradient(
        center: Alignment.topCenter, radius: 1.2, colors: [Color(0x332D2411), NovaTheme.bg],
      )),
      child: SafeArea(child: Center(child: SingleChildScrollView(
        padding: const EdgeInsets.all(22),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const SizedBox(height: 30),
            const Icon(Icons.hub, color: NovaTheme.light, size: 58),
            const SizedBox(height: 8),
            const Text('NOVA ISP', textAlign: TextAlign.center, style: TextStyle(fontSize: 30, fontWeight: FontWeight.w900, color: NovaTheme.light)),
            const SizedBox(height: 30),
            TextField(controller: label, decoration: const InputDecoration(labelText: 'اسم الراوتر')),
            const SizedBox(height: 12),
            TextField(controller: host, decoration: const InputDecoration(labelText: 'عنوان IP أو DNS')),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(child: TextField(controller: port, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'المنفذ'))),
              const SizedBox(width: 8),
              Expanded(child: TextField(controller: user, decoration: const InputDecoration(labelText: 'المستخدم'))),
            ]),
            const SizedBox(height: 12),
            TextField(controller: pass, obscureText: true, decoration: const InputDecoration(labelText: 'كلمة المرور')),
            if (error != null) Padding(padding: const EdgeInsets.all(8), child: Text(error!, style: const TextStyle(color: NovaTheme.offline))),
            const SizedBox(height: 16),
            ElevatedButton(onPressed: busy ? null : () async { await _save(); await _connect(); },
              child: Text(busy ? 'جارٍ الاتصال...' : 'اتصال بالراوتر')),
            if (routers.isNotEmpty) ...[
              const SizedBox(height: 20),
              const Text('الراوترات المحفوظة'),
              ...routers.map((router) => ListTile(
                title: Text(router.label),
                subtitle: Text(router.host, textDirection: TextDirection.ltr),
                onTap: () => _connect(router),
                trailing: IconButton(
                  icon: const Icon(Icons.delete_outline, color: NovaTheme.offline),
                  onPressed: () async {
                    final updated = routers.where((r) => r.host != router.host).toList();
                    await store.save(updated);
                    if (mounted) setState(() => routers = updated);
                  },
                ),
              )),
            ],
          ]),
        ),
      )))),
    ),
  );
}
