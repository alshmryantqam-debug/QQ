import 'package:flutter/material.dart';
import '../../core/mikrotik/mikrotik_client.dart';
import '../../core/storage/router_store.dart';
import '../../core/theme/nova_theme.dart';
import '../dashboard/home_screen.dart';

class LoginScreen extends StatefulWidget {
  final bool autoConnect;
  const LoginScreen({super.key, this.autoConnect = true});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _labelCtrl = TextEditingController(text: 'CCR2116 الرئيسي');
  final _hostCtrl = TextEditingController();
  final _portCtrl = TextEditingController(text: '8728');
  final _userCtrl = TextEditingController(text: 'admin');
  final _passCtrl = TextEditingController();

  List<RouterProfile> _saved = [];
  String? _editingId;
  bool _hidePass = true;
  bool _connecting = false;
  String _error = '';

  @override
  void initState() {
    super.initState();
    _loadSaved();
  }

  @override
  void dispose() {
    _labelCtrl.dispose();
    _hostCtrl.dispose();
    _portCtrl.dispose();
    _userCtrl.dispose();
    _passCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadSaved() async {
    final all = await RouterStore.loadAll();
    if (!mounted) return;
    setState(() => _saved = all);
    if (all.isNotEmpty) {
      final def = all.firstWhere((e) => e.isDefault, orElse: () => all.first);
      _fillFrom(def);
      if (widget.autoConnect && def.host.isNotEmpty) {
        _connect(def);
      }
    }
  }

  void _fillFrom(RouterProfile r) {
    _editingId = r.id;
    _labelCtrl.text = r.label;
    _hostCtrl.text = r.host;
    _portCtrl.text = r.port.toString();
    _userCtrl.text = r.username;
    _passCtrl.text = r.password;
  }

  Future<void> _connect([RouterProfile? quick]) async {
    if (_connecting) return;
    final host = (quick?.host ?? _hostCtrl.text).trim();
    final port = quick?.port ?? (int.tryParse(_portCtrl.text.trim()) ?? 8728);
    final user = (quick?.username ?? _userCtrl.text).trim();
    final pass = quick?.password ?? _passCtrl.text;
    final label = (quick?.label ?? _labelCtrl.text).trim();

    if (host.isEmpty || user.isEmpty) {
      setState(() => _error = 'يرجى إدخال عنوان IP الراوتر واسم المستخدم');
      return;
    }

    setState(() {
      _connecting = true;
      _error = '';
    });

    final res = await MikroTikClient.instance.connect(
      host: host,
      port: port,
      username: user,
      password: pass,
    );

    if (!mounted) return;
    if (!res.ok) {
      setState(() {
        _connecting = false;
        _error = res.error;
      });
      return;
    }

    final profile = RouterProfile(
      id: quick?.id ?? _editingId ?? DateTime.now().millisecondsSinceEpoch.toString(),
      label: label.isEmpty ? host : label,
      host: host,
      port: port,
      username: user,
      password: pass,
      isDefault: true,
    );
    await RouterStore.upsert(profile, makeDefault: true);

    if (!mounted) return;
    setState(() => _connecting = false);
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => HomeScreen(routerProfile: profile)),
    );
  }

  Future<void> _deleteRouter(RouterProfile r) async {
    await RouterStore.remove(r.id);
    final all = await RouterStore.loadAll();
    if (!mounted) return;
    setState(() {
      _saved = all;
      if (_editingId == r.id) _editingId = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: NovaColors.bg,
      body: NovaScaffoldBg(
        child: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(18, 22, 18, 32),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Brand Emblem
                Center(
                  child: Container(
                    width: 74,
                    height: 74,
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        begin: Alignment.topRight,
                        end: Alignment.bottomLeft,
                        colors: [Color(0x3DF5DA82), Color(0x14A67F1B)],
                      ),
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(color: NovaColors.borderGold, width: 1.5),
                      boxShadow: const [
                        BoxShadow(color: Color(0x38D4AF37), blurRadius: 26, offset: Offset(0, 8)),
                      ],
                    ),
                    child: const Icon(Icons.hub_rounded, color: NovaColors.goldLight, size: 38),
                  ),
                ),
                const SizedBox(height: 14),
                const Center(
                  child: LtrText(
                    'NOVA ISP',
                    style: TextStyle(
                      color: NovaColors.goldLight,
                      fontSize: 26,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 1.6,
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                const Center(
                  child: Text(
                    'لوحة التحكم الاحترافية لراوترات MikroTik',
                    style: TextStyle(color: NovaColors.muted, fontSize: 13),
                  ),
                ),
                const SizedBox(height: 22),

                // Saved Routers Quick Switcher
                if (_saved.isNotEmpty) ...[
                  const Padding(
                    padding: EdgeInsets.only(right: 4, bottom: 8),
                    child: Text(
                      'الراوترات المحفوظة',
                      style: TextStyle(color: NovaColors.goldLight, fontSize: 13, fontWeight: FontWeight.w800),
                    ),
                  ),
                  ..._saved.map((r) => Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: NovaCard(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                          borderColor: r.isDefault ? NovaColors.borderGold : NovaColors.border,
                          onTap: _connecting ? null : () => _connect(r),
                          child: Row(
                            children: [
                              Container(
                                width: 40,
                                height: 40,
                                decoration: BoxDecoration(
                                  color: NovaColors.goldBg,
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(color: NovaColors.borderGold, width: 0.9),
                                ),
                                child: const Icon(Icons.router_rounded, color: NovaColors.goldLight, size: 21),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      r.label,
                                      style: const TextStyle(color: NovaColors.text, fontSize: 14.5, fontWeight: FontWeight.w800),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    const SizedBox(height: 2),
                                    LtrText(
                                      '${r.host}:${r.port}  •  ${r.username}',
                                      style: const TextStyle(color: NovaColors.muted, fontSize: 12),
                                    ),
                                  ],
                                ),
                              ),
                              IconButton(
                                icon: const Icon(Icons.edit_outlined, color: NovaColors.textSub, size: 19),
                                onPressed: () => setState(() => _fillFrom(r)),
                                tooltip: 'تعديل',
                              ),
                              IconButton(
                                icon: const Icon(Icons.delete_outline_rounded, color: NovaColors.offline, size: 19),
                                onPressed: () => _deleteRouter(r),
                                tooltip: 'حذف',
                              ),
                            ],
                          ),
                        ),
                      )),
                  const SizedBox(height: 12),
                ],

                // Login Form Card
                NovaCard(
                  padding: const EdgeInsets.all(16),
                  borderColor: NovaColors.borderGold,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text(
                        'بيانات الاتصال بالراوتر (API)',
                        style: TextStyle(color: NovaColors.goldLight, fontSize: 14.5, fontWeight: FontWeight.w900),
                      ),
                      const SizedBox(height: 14),
                      TextField(
                        controller: _labelCtrl,
                        decoration: const InputDecoration(
                          labelText: 'اسم الراوتر (للعرض)',
                          hintText: 'مثال: CCR2116 الرئيسي',
                          prefixIcon: Icon(Icons.label_outline_rounded, color: NovaColors.gold),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            flex: 7,
                            child: Directionality(
                              textDirection: TextDirection.ltr,
                              child: TextField(
                                controller: _hostCtrl,
                                keyboardType: TextInputType.url,
                                decoration: const InputDecoration(
                                  labelText: 'IP / Host',
                                  hintText: '192.168.88.1',
                                  prefixIcon: Icon(Icons.dns_rounded, color: NovaColors.gold),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            flex: 4,
                            child: Directionality(
                              textDirection: TextDirection.ltr,
                              child: TextField(
                                controller: _portCtrl,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(
                                  labelText: 'Port',
                                  hintText: '8728',
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Directionality(
                        textDirection: TextDirection.ltr,
                        child: TextField(
                          controller: _userCtrl,
                          decoration: const InputDecoration(
                            labelText: 'Username',
                            hintText: 'admin',
                            prefixIcon: Icon(Icons.person_outline_rounded, color: NovaColors.gold),
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Directionality(
                        textDirection: TextDirection.ltr,
                        child: TextField(
                          controller: _passCtrl,
                          obscureText: _hidePass,
                          decoration: InputDecoration(
                            labelText: 'Password',
                            prefixIcon: const Icon(Icons.lock_outline_rounded, color: NovaColors.gold),
                            suffixIcon: IconButton(
                              icon: Icon(
                                _hidePass ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                                color: NovaColors.muted,
                              ),
                              onPressed: () => setState(() => _hidePass = !_hidePass),
                            ),
                          ),
                        ),
                      ),
                      if (_error.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.all(11),
                          decoration: BoxDecoration(
                            color: NovaColors.offlineBg,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: NovaColors.offline, width: 1),
                          ),
                          child: Row(
                            children: [
                              const Icon(Icons.error_outline_rounded, color: Color(0xFFFCA5A5), size: 20),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  _error,
                                  style: const TextStyle(color: Color(0xFFFCA5A5), fontSize: 12.5, fontWeight: FontWeight.w700),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      const SizedBox(height: 16),
                      NovaGoldButton(
                        label: 'اتصال وحفظ الراوتر',
                        icon: Icons.bolt_rounded,
                        loading: _connecting,
                        onPressed: () => _connect(),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
