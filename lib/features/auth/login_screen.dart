import 'dart:async';
import 'dart:ui' show FontFeature;
import 'package:flutter/material.dart';
import '../../core/mikrotik/mikrotik_client.dart';
import '../../core/storage/router_store.dart';
import '../../core/theme/nova_theme.dart';
import '../dashboard/home_screen.dart';

/// ============================================================================
/// NOVA LUXURY LOGIN & ROUTERS SCREEN (Self-Contained Drop-in — lib/features/auth/login_screen.dart)
/// Matches "نوڨا — معاينة التطبيق" obsidian & liquid-gold design language:
/// - Breathing gold splash screen on cold launch (autoConnect: true)
/// - Ambient multi-radial obsidian backdrop (#07080C) + diagonal hairline gold cards
/// - Saved routers quick-switcher with colored avatars, edit, and safe delete
/// - Live "اختبار الاتصال" (Test Connection) showing Router Identity, Board & RouterOS version
/// - One-tap "حفظ واتصال" with clean Arabic diagnostics
/// ============================================================================

class _L {
  static const Color bg = Color(0xFF07080C);
  static const Color cardTop = Color(0xFF14161D);
  static const Color cardBot = Color(0xFF0A0B10);
  static const Color input = Color(0xFF0D0F15);
  static const Color pill = Color(0xFF12141B);

  static const Color text = Color(0xFFF4EFE4);
  static const Color sub = Color(0xFFD5CFC2);
  static const Color muted = Color(0xFF8E8A7E);

  static const Color g1 = Color(0xFFF6E4B0);
  static const Color g2 = Color(0xFFD4AF6A);
  static const Color g3 = Color(0xFF9A7428);
  static const Color gDark = Color(0xFF241A06);

  static const Color ok = Color(0xFF3FBF8A);
  static const Color okBg = Color(0x243FBF8A);
  static const Color err = Color(0xFFEF6A5A);
  static const Color errBg = Color(0x24EF6A5A);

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

  static const LinearGradient cardActiveBg = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [Color(0xFF242017), cardBot],
  );
}

class LoginScreen extends StatefulWidget {
  final bool autoConnect;
  const LoginScreen({super.key, this.autoConnect = true});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> with TickerProviderStateMixin {
  final _labelCtrl = TextEditingController(text: 'CCR2116 الرئيسي');
  final _hostCtrl = TextEditingController();
  final _portCtrl = TextEditingController(text: '8728');
  final _userCtrl = TextEditingController(text: 'admin');
  final _passCtrl = TextEditingController();

  AnimationController? _breatheCtrl;
  AnimationController? _barCtrl;

  List<RouterProfile> _saved = [];
  String? _editingId;
  bool _hidePass = true;
  bool _connecting = false;
  bool _testing = false;
  bool _showSplash = false;
  double _splashOpacity = 1.0;
  String _error = '';
  Timer? _splashTimer;

  @override
  void initState() {
    super.initState();
    if (widget.autoConnect) {
      _showSplash = true;
      _breatheCtrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 1800))..repeat(reverse: true);
      _barCtrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 1050))..forward();
      _splashTimer = Timer(const Duration(milliseconds: 1100), _finishSplash);
    }
    _loadSaved();
  }

  @override
  void dispose() {
    _splashTimer?.cancel();
    _breatheCtrl?.dispose();
    _barCtrl?.dispose();
    _labelCtrl.dispose();
    _hostCtrl.dispose();
    _portCtrl.dispose();
    _userCtrl.dispose();
    _passCtrl.dispose();
    super.dispose();
  }

  void _finishSplash() {
    if (!mounted) return;
    setState(() => _splashOpacity = 0.0);
    _splashTimer = Timer(const Duration(milliseconds: 550), () {
      if (mounted) setState(() => _showSplash = false);
    });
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

  void _clearForm() {
    setState(() {
      _editingId = null;
      _labelCtrl.text = '';
      _hostCtrl.text = '';
      _portCtrl.text = '8728';
      _userCtrl.text = 'admin';
      _passCtrl.text = '';
      _error = '';
    });
  }

  Future<void> _testConnection() async {
    if (_testing || _connecting) return;
    final host = _hostCtrl.text.trim();
    final port = int.tryParse(_portCtrl.text.trim()) ?? 8728;
    final user = _userCtrl.text.trim();
    final pass = _passCtrl.text;

    if (host.isEmpty || user.isEmpty) {
      setState(() => _error = 'يرجى إدخال عنوان IP الراوتر واسم المستخدم أولاً');
      return;
    }

    setState(() {
      _testing = true;
      _error = '';
    });

    final api = MikroTikClient.instance;
    final res = await api.connect(host: host, port: port, username: user, password: pass);
    if (!mounted) return;
    if (!res.ok) {
      setState(() {
        _testing = false;
        _error = res.error;
      });
      return;
    }

    final idRes = await api.command('/system/identity/print', null, const Duration(seconds: 8));
    final resRes = await api.command('/system/resource/print', null, const Duration(seconds: 8));
    if (!mounted) return;

    final identity = idRes.ok && idRes.rows.isNotEmpty ? (idRes.rows.first['name'] ?? host) : host;
    final r = resRes.ok && resRes.rows.isNotEmpty ? resRes.rows.first : const <String, String>{};
    final board = r['board-name'] ?? 'MikroTik';
    final ver = r['version'] ?? '';

    setState(() => _testing = false);

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [_L.cardTop, _L.cardBot]),
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
          border: Border(top: BorderSide(color: Color(0x4DF6E4B0), width: 1.2)),
        ),
        padding: EdgeInsets.fromLTRB(20, 12, 20, 22 + MediaQuery.of(ctx).padding.bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(child: Container(width: 42, height: 4, decoration: BoxDecoration(color: const Color(0x26FFFFFF), borderRadius: BorderRadius.circular(4)))),
            const SizedBox(height: 16),
            Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(color: _L.okBg, borderRadius: BorderRadius.circular(14)),
                  child: const Icon(Icons.check_circle_outline_rounded, color: _L.ok, size: 24),
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Text('نجح الاتصال بالراوتر ✓', style: TextStyle(color: _L.g1, fontSize: 18, fontWeight: FontWeight.w600)),
                ),
              ],
            ),
            const SizedBox(height: 14),
            _LCard(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _kv('الاسم (Identity)', identity),
                  const SizedBox(height: 6),
                  _kv('الموديل (Board)', board),
                  if (ver.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    _kv('إصدار RouterOS', ver),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 14),
            _LBtn(
              label: 'حفظ والدخول الآن',
              icon: Icons.bolt_rounded,
              primary: true,
              onTap: () {
                Navigator.of(ctx).pop();
                if (_labelCtrl.text.trim().isEmpty) _labelCtrl.text = identity;
                _connect();
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _kv(String k, String v) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(k, style: const TextStyle(color: _L.muted, fontSize: 12.5)),
        const SizedBox(width: 8),
        Flexible(child: _LNum(v, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: _L.text, fontSize: 13.5, fontWeight: FontWeight.w600))),
      ],
    );
  }

  Future<void> _connect([RouterProfile? quick]) async {
    if (_connecting || _testing) return;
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
        _showSplash = false;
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

  Future<void> _confirmDeleteRouter(RouterProfile r) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _L.cardTop,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22), side: const BorderSide(color: _L.err)),
        title: const Text('حذف الراوتر', style: TextStyle(color: _L.err, fontWeight: FontWeight.w700)),
        content: Text('هل تريد حذف الراوتر "${r.label}" (${r.host}) من القائمة المحفوظة؟', style: const TextStyle(color: _L.sub)),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('إلغاء', style: TextStyle(color: _L.muted))),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: _L.err, foregroundColor: Colors.white),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('حذف'),
          ),
        ],
      ),
    );
    if (yes != true) return;
    await RouterStore.remove(r.id);
    final all = await RouterStore.loadAll();
    if (!mounted) return;
    setState(() {
      _saved = all;
      if (_editingId == r.id) _editingId = null;
    });
    showNovaToast(context, 'تم حذف الراوتر ✓');
  }

  InputDecoration _fieldDec(String label, {String? hint, IconData? icon, Widget? suffix}) {
    return InputDecoration(
      labelText: label,
      hintText: hint,
      labelStyle: const TextStyle(color: _L.muted, fontSize: 13),
      hintStyle: const TextStyle(color: Color(0xFF5A574E), fontSize: 13),
      filled: true,
      fillColor: _L.input,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
      prefixIcon: icon != null ? Icon(icon, color: _L.g2, size: 19) : null,
      suffixIcon: suffix,
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(15),
        borderSide: const BorderSide(color: Color(0x29F6E4B0)),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(15),
        borderSide: const BorderSide(color: _L.g2, width: 1.4),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _L.bg,
      body: Stack(
        fit: StackFit.expand,
        children: [
          _LBackdrop(
            child: SafeArea(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(18, 22, 18, 36),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // 1. LUXURY METALLIC BRAND HEADER
                    Center(
                      child: Container(
                        width: 78,
                        height: 78,
                        decoration: BoxDecoration(
                          gradient: _L.gold,
                          borderRadius: BorderRadius.circular(25),
                          boxShadow: const [
                            BoxShadow(color: Color(0x78D4AF6A), blurRadius: 42, spreadRadius: -6, offset: Offset(0, 10)),
                          ],
                        ),
                        child: const Icon(Icons.grid_view_rounded, color: _L.gDark, size: 40),
                      ),
                    ),
                    const SizedBox(height: 14),
                    Center(
                      child: ShaderMask(
                        blendMode: BlendMode.srcIn,
                        shaderCallback: (b) => const LinearGradient(colors: [_L.g3, _L.g1, _L.g3]).createShader(b),
                        child: const _LNum(
                          'Nova',
                          style: TextStyle(color: Colors.white, fontSize: 28, fontWeight: FontWeight.w600, letterSpacing: 1.2),
                        ),
                      ),
                    ),
                    const SizedBox(height: 4),
                    const Center(
                      child: Text(
                        'إدارة راوترات MikroTik مباشرة عبر API',
                        style: TextStyle(color: _L.muted, fontSize: 13),
                      ),
                    ),
                    const SizedBox(height: 24),

                    // 2. SAVED ROUTERS LIST (.pc)
                    if (_saved.isNotEmpty) ...[
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text('الراوترات المحفوظة (${_saved.length})', style: const TextStyle(color: _L.g2, fontSize: 13.5, fontWeight: FontWeight.w600)),
                          if (_editingId != null)
                            GestureDetector(
                              onTap: _clearForm,
                              child: const Text('+ راوتر جديد', style: TextStyle(color: _L.g1, fontSize: 12.5, fontWeight: FontWeight.w600)),
                            ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      ..._saved.map((r) => Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: _LCard(
                              active: r.isDefault,
                              accentStripe: r.isDefault ? _L.ok : null,
                              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
                              onTap: (_connecting || _testing) ? null : () => _connect(r),
                              child: Row(
                                children: [
                                  _LAvatar(name: r.label, size: 44),
                                  const SizedBox(width: 11),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          r.label,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(color: _L.text, fontSize: 15, fontWeight: FontWeight.w600),
                                        ),
                                        const SizedBox(height: 2),
                                        _LNum(
                                          '${r.host}:${r.port}  •  ${r.username}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(color: _L.muted, fontSize: 12),
                                        ),
                                      ],
                                    ),
                                  ),
                                  IconButton(
                                    icon: const Icon(Icons.edit_outlined, color: _L.g2, size: 19),
                                    onPressed: () => setState(() => _fillFrom(r)),
                                    tooltip: 'تعديل',
                                  ),
                                  IconButton(
                                    icon: const Icon(Icons.delete_outline_rounded, color: _L.err, size: 19),
                                    onPressed: () => _confirmDeleteRouter(r),
                                    tooltip: 'حذف',
                                  ),
                                ],
                              ),
                            ),
                          )),
                      const SizedBox(height: 12),
                    ],

                    // 3. ADD / CONNECT ROUTER CARD (.box)
                    _LCard(
                      radius: 24,
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            _editingId == null ? 'إضافة راوتر' : 'تعديل والاتصال بالراوتر',
                            style: const TextStyle(color: _L.g2, fontSize: 14, fontWeight: FontWeight.w600),
                          ),
                          const SizedBox(height: 14),
                          TextField(
                            controller: _labelCtrl,
                            style: const TextStyle(color: _L.text, fontSize: 14.5),
                            decoration: _fieldDec('الاسم (للعرض)', hint: 'مثال: CCR2116 الرئيسي', icon: Icons.label_outline_rounded),
                          ),
                          const SizedBox(height: 11),
                          Row(
                            children: [
                              Expanded(
                                flex: 7,
                                child: Directionality(
                                  textDirection: TextDirection.ltr,
                                  child: TextField(
                                    controller: _hostCtrl,
                                    keyboardType: TextInputType.url,
                                    style: const TextStyle(color: _L.text, fontSize: 14.5),
                                    decoration: _fieldDec('عنوان IP / Host', hint: '192.168.88.1', icon: Icons.dns_outlined),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 9),
                              Expanded(
                                flex: 4,
                                child: Directionality(
                                  textDirection: TextDirection.ltr,
                                  child: TextField(
                                    controller: _portCtrl,
                                    keyboardType: TextInputType.number,
                                    style: const TextStyle(color: _L.text, fontSize: 14.5),
                                    decoration: _fieldDec('المنفذ', hint: '8728'),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 11),
                          Directionality(
                            textDirection: TextDirection.ltr,
                            child: TextField(
                              controller: _userCtrl,
                              style: const TextStyle(color: _L.text, fontSize: 14.5),
                              decoration: _fieldDec('اسم المستخدم', hint: 'admin', icon: Icons.person_outline_rounded),
                            ),
                          ),
                          const SizedBox(height: 11),
                          Directionality(
                            textDirection: TextDirection.ltr,
                            child: TextField(
                              controller: _passCtrl,
                              obscureText: _hidePass,
                              style: const TextStyle(color: _L.text, fontSize: 14.5),
                              decoration: _fieldDec(
                                'كلمة المرور',
                                icon: Icons.lock_outline_rounded,
                                suffix: IconButton(
                                  icon: Icon(
                                    _hidePass ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                                    color: _L.muted,
                                    size: 19,
                                  ),
                                  onPressed: () => setState(() => _hidePass = !_hidePass),
                                ),
                              ),
                            ),
                          ),

                          if (_error.isNotEmpty) ...[
                            const SizedBox(height: 12),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
                              decoration: BoxDecoration(
                                color: _L.errBg,
                                borderRadius: BorderRadius.circular(15),
                              ),
                              child: Row(
                                children: [
                                  const Icon(Icons.warning_amber_rounded, color: _L.err, size: 19),
                                  const SizedBox(width: 9),
                                  Expanded(
                                    child: Text(_error, style: const TextStyle(color: _L.err, fontSize: 12.5, fontWeight: FontWeight.w500)),
                                  ),
                                ],
                              ),
                            ),
                          ],

                          const SizedBox(height: 14),
                          _LBtn(
                            label: 'اختبار الاتصال',
                            icon: Icons.network_check_rounded,
                            loading: _testing,
                            onTap: (_connecting || _testing) ? null : _testConnection,
                          ),
                          const SizedBox(height: 9),
                          _LBtn(
                            label: 'حفظ واتصال',
                            icon: Icons.bolt_rounded,
                            primary: true,
                            loading: _connecting,
                            onTap: (_connecting || _testing) ? null : () => _connect(),
                          ),
                          const SizedBox(height: 12),
                          const Text(
                            'فعّل خدمة api من IP ← Services على الراوتر (المنفذ الافتراضي 8728) واستخدم حساباً بصلاحيات full.',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: _L.muted, fontSize: 11.5, height: 1.45),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),

          // 4. BREATHING GOLD SPLASH OVERLAY (exact .splash from Nova HTML on cold start)
          if (_showSplash)
            IgnorePointer(
              ignoring: _splashOpacity == 0.0,
              child: AnimatedOpacity(
                opacity: _splashOpacity,
                duration: const Duration(milliseconds: 500),
                child: Container(
                  color: _L.bg,
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_breatheCtrl != null)
                          AnimatedBuilder(
                            animation: _breatheCtrl!,
                            builder: (_, child) => Transform.scale(
                              scale: 1.0 + (_breatheCtrl!.value * 0.06),
                              child: child,
                            ),
                            child: Container(
                              width: 88,
                              height: 88,
                              decoration: BoxDecoration(
                                gradient: _L.gold,
                                borderRadius: BorderRadius.circular(28),
                                boxShadow: const [BoxShadow(color: Color(0x78D4AF6A), blurRadius: 56)],
                              ),
                              child: const Icon(Icons.grid_view_rounded, color: _L.gDark, size: 44),
                            ),
                          ),
                        const SizedBox(height: 18),
                        const _LNum('Nova', style: TextStyle(color: _L.text, fontSize: 23, fontWeight: FontWeight.w600)),
                        const SizedBox(height: 16),
                        if (_barCtrl != null)
                          Container(
                            width: 120,
                            height: 2.5,
                            decoration: BoxDecoration(color: const Color(0x1AFFFFFF), borderRadius: BorderRadius.circular(2)),
                            clipBehavior: Clip.antiAlias,
                            alignment: AlignmentDirectional.centerStart,
                            child: AnimatedBuilder(
                              animation: _barCtrl!,
                              builder: (_, __) => FractionallySizedBox(
                                widthFactor: Curves.easeOut.transform(_barCtrl!.value),
                                child: Container(
                                  decoration: const BoxDecoration(
                                    gradient: LinearGradient(colors: [_L.g3, _L.g1]),
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/* ============================================================================
 * SELF-CONTAINED LUXURY PRIMITIVES
 * ==========================================================================*/

class _LBackdrop extends StatelessWidget {
  final Widget child;
  const _LBackdrop({required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      color: _L.bg,
      child: Stack(
        fit: StackFit.expand,
        children: [
          const Positioned.fill(child: IgnorePointer(child: CustomPaint(painter: _LAmbientPainter()))),
          child,
        ],
      ),
    );
  }
}

class _LAmbientPainter extends CustomPainter {
  const _LAmbientPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final top = Paint()
      ..shader = const RadialGradient(
        center: Alignment(0, -1.05),
        radius: 0.95,
        colors: [Color(0x3AD4AF6A), Color(0x00D4AF6A)],
      ).createShader(Rect.fromLTWH(0, 0, size.width, size.height * 0.55));
    canvas.drawRect(Rect.fromLTWH(0, 0, size.width, size.height * 0.55), top);

    final bot = Paint()
      ..shader = const RadialGradient(
        center: Alignment(1.0, 0.6),
        radius: 0.85,
        colors: [Color(0x1A5B8CFF), Color(0x005B8CFF)],
      ).createShader(Rect.fromLTWH(0, size.height * 0.45, size.width, size.height * 0.55));
    canvas.drawRect(Rect.fromLTWH(0, size.height * 0.45, size.width, size.height * 0.55), bot);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _LNum extends StatelessWidget {
  final String text;
  final TextStyle? style;
  final int? maxLines;
  final TextOverflow? overflow;

  const _LNum(this.text, {this.style, this.maxLines, this.overflow});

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

class _LCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final bool active;
  final Color? accentStripe;
  final VoidCallback? onTap;

  const _LCard({
    required this.child,
    this.padding = const EdgeInsets.all(14),
    this.radius = 22,
    this.active = false,
    this.accentStripe,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final inner = accentStripe == null
        ? Padding(padding: padding, child: child)
        : Stack(
            fit: StackFit.passthrough,
            children: [
              Padding(padding: padding.add(const EdgeInsets.only(right: 6)), child: child),
              Positioned(
                top: 12,
                bottom: 12,
                right: 0,
                width: 4,
                child: Container(decoration: BoxDecoration(color: accentStripe, borderRadius: BorderRadius.circular(4))),
              ),
            ],
          );

    final box = Container(
      decoration: BoxDecoration(
        gradient: active ? _L.gold : _L.hairline,
        borderRadius: BorderRadius.circular(radius),
        boxShadow: const [BoxShadow(color: Color(0x99000000), blurRadius: 24, spreadRadius: -12, offset: Offset(0, 14))],
      ),
      padding: const EdgeInsets.all(1.0),
      child: Container(
        decoration: BoxDecoration(
          gradient: active ? _L.cardActiveBg : _L.cardBg,
          borderRadius: BorderRadius.circular(radius - 1),
        ),
        clipBehavior: Clip.antiAlias,
        child: inner,
      ),
    );

    if (onTap == null) return box;
    return Material(
      color: Colors.transparent,
      child: InkWell(onTap: onTap, borderRadius: BorderRadius.circular(radius), child: box),
    );
  }
}

class _LAvatar extends StatelessWidget {
  final String name;
  final double size;
  const _LAvatar({required this.name, this.size = 44});

  Color _hsl(double l) {
    int h = 0;
    for (final c in name.runes) {
      h = (h * 31 + c) % 360;
    }
    return HSLColor.fromAHSL(1.0, h.toDouble(), 0.55, l).toColor();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: LinearGradient(begin: Alignment.topRight, end: Alignment.bottomLeft, colors: [_hsl(0.42), _hsl(0.24)]),
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: const Color(0x2EFFFFFF)),
      ),
      child: const Center(child: Icon(Icons.router_rounded, color: Colors.white, size: 22)),
    );
  }
}

class _LBtn extends StatelessWidget {
  final String label;
  final IconData? icon;
  final bool primary;
  final bool loading;
  final VoidCallback? onTap;

  const _LBtn({
    required this.label,
    this.icon,
    this.primary = false,
    this.loading = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final fg = primary ? _L.gDark : _L.g1;
    return Opacity(
      opacity: (onTap == null && !loading) ? 0.55 : 1.0,
      child: Container(
        height: 48,
        decoration: BoxDecoration(
          gradient: primary ? _L.gold : null,
          color: primary ? null : _L.pill,
          borderRadius: BorderRadius.circular(16),
          border: primary ? null : Border.all(color: const Color(0x33F6E4B0)),
          boxShadow: primary
              ? const [BoxShadow(color: Color(0x45D4AF6A), blurRadius: 18, offset: Offset(0, 7))]
              : null,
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
                          if (icon != null) ...[Icon(icon, color: fg, size: 19), const SizedBox(width: 7)],
                          Flexible(
                            child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: fg, fontSize: 14.5, fontWeight: FontWeight.w700)),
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
