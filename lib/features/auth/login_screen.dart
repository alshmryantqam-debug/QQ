import 'dart:async';
import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';

import '../../core/mikrotik/mikrotik_client.dart';
import '../../core/storage/router_store.dart';
import '../../core/theme/nova_theme.dart';
import '../../core/theme/nova_theme_pro.dart';
import '../dashboard/home_screen.dart' hide showNovaToast;

/// ============================================================================
/// NOVA — شاشة تسجيل الدخول والراوترات المحفوظة (الإصدار الاحترافي)
/// - تحقق فوري من المدخلات (IP / نطاق، المنفذ، اسم المستخدم)
/// - رسائل أخطاء عربية مفهومة بدل النصوص التقنية الخام
/// - اختبار الاتصال مع قياس زمن الاستجابة ومعلومات الراوتر
/// - دخول فوري بزر Enter من حقل كلمة المرور
/// - مؤثرات: شاشة افتتاحية متنفسة، ظهور متدرج للبطاقات، لمعة متحركة على الشعار
/// ============================================================================

class _L {
  static const bg = Color(0xFF07080C);
  static const cardTop = Color(0xFF14161D);
  static const cardBot = Color(0xFF0A0B10);
  static const input = Color(0xFF101116);
  static const pill = Color(0xFF1B1D25);
  static const Color text = Color(0xFFF4EFE4);
  static const Color sub = Color(0xFFCFC8B8);
  static const Color muted = Color(0xFF8E8A7E);
  static const Color g1 = Color(0xFFF6E4B0);
  static const Color g2 = Color(0xFFD4AF6A);
  static const Color g3 = Color(0xFF9A7428);
  static const Color gDark = Color(0xFF2A1D0A);
  static const Color ok = Color(0xFF3FBF8A);
  static const Color okBg = Color(0x243FBF8A);
  static const Color err = Color(0xFFEF6A5A);
  static const Color errBg = Color(0x24EF6A5A);
  static const LinearGradient gold = LinearGradient(
    begin: Alignment.topRight, end: Alignment.bottomLeft,
    colors: [g1, g2, g3], stops: [0, .55, 1],
  );
  static const LinearGradient hairline = LinearGradient(
    begin: Alignment.topRight, end: Alignment.bottomLeft,
    colors: [Color(0x99D4AF6A), Color(0x0DFFFFFF), Color(0x525B8CFF)],
    stops: [0, .38, 1],
  );
  static const LinearGradient cardBg = LinearGradient(
    begin: Alignment.topRight, end: Alignment.bottomLeft,
    colors: [cardTop, cardBot],
  );
  static const LinearGradient cardActive = LinearGradient(
    begin: Alignment.topRight, end: Alignment.bottomLeft,
    colors: [Color(0xFF211B10), cardBot],
  );
}
/// ظل بطبقتين: عميق واسع + وهج ذهبي قريب
const List<BoxShadow> _kDepth = [
  BoxShadow(color: Color(0x99000000), blurRadius: 40, spreadRadius: -12, offset: Offset(0, 22)),
  BoxShadow(color: Color(0x1FD4AF6A), blurRadius: 14, spreadRadius: -6, offset: Offset(0, 4)),
];

final RegExp _kHostRe = RegExp(
  r'^(?:(?:\d{1,3}\.){3}\d{1,3}|[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?(?:\.[a-zA-Z0-9-]{1,63})*)$',
);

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

  late final AnimationController _breathe = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
  );
  late final AnimationController _bar = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1050),
  );
  late final AnimationController _sheen = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 3600),
  )..repeat();

  List<RouterProfile> _saved = [];
  String? _editingId;
  bool _hidePass = true;
  bool _connecting = false;
  bool _testing = false;
  bool _showSplash = false;
  double _splashOpacity = 1;
  String _error = '';
  Timer? _splashTimer;

  bool get _busy => _connecting || _testing;

  @override
  void initState() {
    super.initState();
    if (widget.autoConnect) {
      _showSplash = true;
      _breathe.repeat(reverse: true);
      _bar.forward();
      _splashTimer = Timer(const Duration(milliseconds: 1100), _finishSplash);
    }
    _loadSaved();
  }

  @override
  void dispose() {
    _splashTimer?.cancel();
    _breathe.dispose();
    _bar.dispose();
    _sheen.dispose();
    _labelCtrl.dispose();
    _hostCtrl.dispose();
    _portCtrl.dispose();
    _userCtrl.dispose();
    _passCtrl.dispose();
    super.dispose();
  }

  void _finishSplash() {
    if (!mounted) return;
    setState(() => _splashOpacity = 0);
    _splashTimer = Timer(const Duration(milliseconds: 550), () {
      if (mounted) setState(() => _showSplash = false);
    });
  }

  Future<void> _loadSaved() async {
    final all = await RouterStore.loadAll();
    if (!mounted) return;
    setState(() => _saved = all);
    if (all.isEmpty) return;
    final def = all.firstWhere((e) => e.isDefault, orElse: () => all.first);
    _fillFrom(def);
    if (widget.autoConnect && def.host.isNotEmpty) {
      _connect(def);
    }
  }

  void _fillFrom(RouterProfile r) {
    setState(() {
      _editingId = r.id;
      _labelCtrl.text = r.label;
      _hostCtrl.text = r.host;
      _portCtrl.text = r.port.toString();
      _userCtrl.text = r.username;
      _passCtrl.text = r.password;
      _error = '';
    });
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

  int _parsePort() => int.tryParse(_portCtrl.text.trim()) ?? 8728;

  /// تحقق من المدخلات ويعيد رسالة عربية عند الخطأ، أو null عند الصحة.
  String? _validate() {
    final host = _hostCtrl.text.trim();
    final port = int.tryParse(_portCtrl.text.trim());
    if (host.isEmpty) return 'أدخل عنوان الراوتر (IP أو اسم نطاق).';
    if (!_kHostRe.hasMatch(host)) return 'صيغة العنوان غير صحيحة. مثال: 192.168.88.1';
    if (port == null || port < 1 || port > 65535) return 'المنفذ يجب أن يكون رقماً بين 1 و 65535.';
    if (_userCtrl.text.trim().isEmpty) return 'أدخل اسم المستخدم.';
    return null;
  }

  /// يحوّل أخطاء الاتصال التقنية إلى رسالة عربية واضحة مع إرشاد للحل.
  String _arError(String raw) {
    final s = raw.toLowerCase();
    if (s.contains('timeout') || s.contains('timed out')) {
      return 'انتهت مهلة الاتصال. تحقق من العنوان والمنفذ، وأن الجهاز متصل بالشبكة.';
    }
    if (s.contains('refused')) {
      return 'الاتصال مرفوض. تأكد أن خدمة API مفعّلة على هذا المنفذ.';
    }
    if (s.contains('unreachable') || s.contains('no route') || s.contains('resolve') || s.contains('lookup')) {
      return 'تعذّر الوصول إلى الراوتر. تحقق من العنوان وإعدادات شبكتك.';
    }
    if (s.contains('password') || s.contains('invalid') || s.contains('login') || s.contains('auth') || s.contains('denied')) {
      return 'اسم المستخدم أو كلمة المرور غير صحيحة.';
    }
    if (s.contains('ssl') || s.contains('tls') || s.contains('certificate')) {
      return 'فشل تأمين الاتصال (SSL/TLS). جرّب المنفذ الآمن أو راجع الشهادة.';
    }
    return raw.trim().isEmpty ? 'حدث خطأ غير متوقع أثناء الاتصال.' : raw;
  }

  void _setError(String msg) => setState(() => _error = msg);

  Future<void> _testConnection() async {
    if (_busy) return;
    final v = _validate();
    if (v != null) {
      _setError(v);
      return;
    }

    setState(() {
      _testing = true;
      _error = '';
    });

    final host = _hostCtrl.text.trim();
    final api = MikroTikClient.instance;
    final sw = Stopwatch()..start();
    final res = await api.connect(
      host: host,
      port: _parsePort(),
      username: _userCtrl.text.trim(),
      password: _passCtrl.text,
    );
    sw.stop();
    if (!mounted) return;

    if (!res.ok) {
      setState(() {
        _testing = false;
        _error = _arError(res.error);
      });
      return;
    }

    final idRes = await api.command('/system/identity/print', null, const Duration(seconds: 8));
    final resRes = await api.command('/system/resource/print', null, const Duration(seconds: 8));
    if (!mounted) return;

    final identity = idRes.ok && idRes.rows.isNotEmpty ? (idRes.rows.first['name'] ?? host) : host;
    final r = resRes.ok && resRes.rows.isNotEmpty ? resRes.rows.first : const <String, String>{};
    final board = r['board-name'] ?? 'غير معروف';
    final ver = r['version'] ?? '';

    setState(() => _testing = false);
    _showResultSheet(identity: identity, board: board, version: ver, latencyMs: sw.elapsedMilliseconds);
  }

  void _showResultSheet({
    required String identity,
    required String board,
    required String version,
    required int latencyMs,
  }) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [_L.cardTop, _L.cardBot],
          ),
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
          border: Border(top: BorderSide(color: Color(0x4DF6E4B0), width: 1.2)),
        ),
        padding: EdgeInsets.fromLTRB(20, 12, 20, 22 + MediaQuery.of(ctx).padding.bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 42,
                height: 4,
                decoration: BoxDecoration(color: const Color(0x26FFFFFF), borderRadius: BorderRadius.circular(4)),
              ),
            ),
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
                  child: Text(
                    'تم الاتصال بالراوتر بنجاح',
                    style: TextStyle(color: _L.g1, fontSize: 18, fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            _LCard(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _kv('اسم الجهاز', identity),
                  const SizedBox(height: 8),
                  _kv('الموديل', board),
                  if (version.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    _kv('إصدار RouterOS', version),
                  ],
                  const SizedBox(height: 8),
                  _kv('زمن الاستجابة', '$latencyMs ms'),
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

  Widget _kv(String k, String v) => Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(k, style: const TextStyle(color: _L.muted, fontSize: 12.5)),
          const SizedBox(width: 8),
          Flexible(
            child: _LNum(
              v,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: _L.text, fontSize: 13.5, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      );

  Future<void> _connect([RouterProfile? quick]) async {
    if (_busy) return;

    // Cloud shortcuts intentionally omit saved router passwords.
    // Selecting one should fill the form and ask for the password, not try
    // an impossible empty-password login.
    if (quick != null && quick.id.startsWith('cloud_') && quick.password.isEmpty) {
      _fillFrom(quick);
      if (mounted) {
        setState(() => _error = 'اتصال VPN محفوظ بدون كلمة مرور. أدخل كلمة مرور الراوتر ثم اضغط «حفظ والاتصال».');
      }
      return;
    }

    if (quick == null) {
      final v = _validate();
      if (v != null) {
      _setError(v);
      return;
    }
    }

    final host = (quick?.host ?? _hostCtrl.text).trim();
    final port = quick?.port ?? _parsePort();
    final user = (quick?.username ?? _userCtrl.text).trim();
    final pass = quick?.password ?? _passCtrl.text;
    final label = (quick?.label ?? _labelCtrl.text).trim();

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
        _error = _arError(res.error);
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

  Future<void> _confirmDelete(RouterProfile r) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _L.cardTop,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: const BorderSide(color: _L.err),
        ),
        title: const Text('حذف الراوتر', style: TextStyle(color: _L.err, fontWeight: FontWeight.w700)),
        content: Text(
          'هل تريد حذف "${r.label}" (${r.host}) من القائمة المحفوظة؟',
          style: const TextStyle(color: _L.sub, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('إلغاء', style: TextStyle(color: _L.muted)),
          ),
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
    showNovaToast(context, 'تم حذف الراوتر');
  }

  InputDecoration _dec(String label, {String? hint, IconData? icon, Widget? suffix}) => InputDecoration(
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
          borderSide: const BorderSide(color: Color(0x298B5CF6)),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(15),
          borderSide: const BorderSide(color: _L.g2, width: 1.4),
        ),
      );

  Widget _field(
    TextEditingController c,
    String label, {
    String? hint,
    IconData? icon,
    bool ltr = false,
    TextInputType? keyboard,
    bool obscure = false,
    Widget? suffix,
    TextInputAction? action,
    ValueChanged<String>? onSubmitted,
  }) {
    final tf = TextField(
      controller: c,
      obscureText: obscure,
      keyboardType: keyboard,
      textInputAction: action,
      onSubmitted: onSubmitted,
      style: const TextStyle(color: _L.text, fontSize: 14.5),
      decoration: _dec(label, hint: hint, icon: icon, suffix: suffix),
    );
    return ltr ? Directionality(textDirection: TextDirection.ltr, child: tf) : tf;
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
                    _brand(),
                    const SizedBox(height: 24),

                    if (_saved.isNotEmpty) ...[
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            'الراوترات المحفوظة (${_saved.length})',
                            style: const TextStyle(color: _L.g2, fontSize: 13.5, fontWeight: FontWeight.w700),
                          ),
                          if (_editingId != null)
                            GestureDetector(
                              onTap: _clearForm,
                              child: const Text(
                                '+ راوتر جديد',
                                style: TextStyle(color: _L.g1, fontSize: 12.5, fontWeight: FontWeight.w700),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      for (var i = 0; i < _saved.length; i++)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: _Enter(
                            delay: Duration(milliseconds: 80 + i * 70),
                            child: _savedCard(_saved[i]),
                          ),
                        ),
                      const SizedBox(height: 12),
                    ],

                    _LCard(
                      radius: 24,
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            _editingId == null ? 'إضافة راوتر جديد' : 'تعديل بيانات الراوتر',
                            style: const TextStyle(color: _L.g2, fontSize: 14, fontWeight: FontWeight.w700),
                          ),
                          const SizedBox(height: 14),
                          _field(_labelCtrl, 'الاسم (للعرض)',
                              hint: 'مثال: CCR2116 الرئيسي', icon: Icons.label_outline_rounded),
                          const SizedBox(height: 11),
                          Row(
                            children: [
                              Expanded(
                                flex: 7,
                                child: _field(_hostCtrl, 'عنوان IP أو النطاق',
                                    hint: '192.168.88.1',
                                    icon: Icons.dns_outlined,
                                    ltr: true,
                                    keyboard: TextInputType.url),
                              ),
                              const SizedBox(width: 9),
                              Expanded(
                                flex: 4,
                                child: _field(_portCtrl, 'المنفذ',
                                    hint: '8728', ltr: true, keyboard: TextInputType.number),
                              ),
                            ],
                          ),
                          const SizedBox(height: 11),
                          _field(_userCtrl, 'اسم المستخدم',
                              hint: 'admin', icon: Icons.person_outline_rounded, ltr: true),
                          const SizedBox(height: 11),
                          _field(
                            _passCtrl,
                            'كلمة المرور',
                            icon: Icons.lock_outline_rounded,
                            ltr: true,
                            obscure: _hidePass,
                            action: TextInputAction.go,
                            onSubmitted: (_) => _connect(),
                            suffix: IconButton(
                              tooltip: _hidePass ? 'إظهار' : 'إخفاء',
                              icon: Icon(
                                _hidePass ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                                color: _L.muted,
                                size: 19,
                              ),
                              onPressed: () => setState(() => _hidePass = !_hidePass),
                            ),
                          ),

                          if (_error.isNotEmpty) ...[
                            const SizedBox(height: 12),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
                              decoration: BoxDecoration(color: _L.errBg, borderRadius: BorderRadius.circular(15)),
                              child: Row(
                                children: [
                                  const Icon(Icons.warning_amber_rounded, color: _L.err, size: 19),
                                  const SizedBox(width: 9),
                                  Expanded(
                                    child: Text(
                                      _error,
                                      style: const TextStyle(color: _L.err, fontSize: 12.5, height: 1.45, fontWeight: FontWeight.w600),
                                    ),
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
                            onTap: _busy ? null : _testConnection,
                          ),
                          const SizedBox(height: 9),
                          _LBtn(
                            label: 'حفظ والاتصال',
                            icon: Icons.bolt_rounded,
                            primary: true,
                            loading: _connecting,
                            onTap: _busy ? null : () => _connect(),
                          ),
                          const SizedBox(height: 12),
                          const Text(
                            'على الراوتر: فعّل خدمة API من IP ← Services (المنفذ الافتراضي 8728)، واستخدم حساباً بصلاحيات كاملة.',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: _L.muted, fontSize: 11.5, height: 1.5),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),

          if (_showSplash) _splash(),
        ],
      ),
    );
  }

  Widget _brand() {
    return Column(
      children: [
        Center(
          child: Container(
            width: 78,
            height: 78,
            decoration: BoxDecoration(
              gradient: _L.gold,
              borderRadius: BorderRadius.circular(25),
              boxShadow: const [BoxShadow(color: Color(0x78D946EF), blurRadius: 42, spreadRadius: -6, offset: Offset(0, 10))],
            ),
            child: const Icon(Icons.grid_view_rounded, color: _L.gDark, size: 40),
          ),
        ),
        const SizedBox(height: 14),
        AnimatedBuilder(
          animation: _sheen,
          builder: (_, __) {
            final v = _sheen.value * 2 - 1;
            return ShaderMask(
              blendMode: BlendMode.srcIn,
              shaderCallback: (b) => LinearGradient(
                begin: Alignment(-1 + v, 0),
                end: Alignment(1 + v, 0),
                colors: const [_L.g3, _L.g1, _L.g3],
                stops: const [0, .5, 1],
              ).createShader(b),
              child: const _LNum(
                'Nova',
                style: TextStyle(color: Colors.white, fontSize: 28, fontWeight: FontWeight.w600, letterSpacing: 1.2),
              ),
            );
          },
        ),
        const SizedBox(height: 4),
        const Text(
          'إدارة راوترات MikroTik مباشرة عبر API',
          textAlign: TextAlign.center,
          style: TextStyle(color: _L.muted, fontSize: 13),
        ),
      ],
    );
  }

  Widget _savedCard(RouterProfile r) {
    return _LCard(
      active: r.isDefault,
      accentStripe: r.isDefault ? _L.ok : null,
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
      onTap: _busy ? null : () => _connect(r),
      child: Row(
        children: [
          _LAvatar(name: r.label),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  r.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: _L.text, fontSize: 15, fontWeight: FontWeight.w700),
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
            tooltip: 'تعديل',
            icon: const Icon(Icons.edit_outlined, color: _L.g2, size: 19),
            onPressed: _busy ? null : () => _fillFrom(r),
          ),
          IconButton(
            tooltip: 'حذف',
            icon: const Icon(Icons.delete_outline_rounded, color: _L.err, size: 19),
            onPressed: _busy ? null : () => _confirmDelete(r),
          ),
        ],
      ),
    );
  }

  Widget _splash() {
    return IgnorePointer(
      ignoring: _splashOpacity == 0,
      child: AnimatedOpacity(
        opacity: _splashOpacity,
        duration: const Duration(milliseconds: 500),
        child: Container(
          color: _L.bg,
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                AnimatedBuilder(
                  animation: _breathe,
                  builder: (_, child) => Transform.scale(scale: 1 + _breathe.value * .06, child: child),
                  child: Container(
                    width: 88,
                    height: 88,
                    decoration: BoxDecoration(
                      gradient: _L.gold,
                      borderRadius: BorderRadius.circular(28),
                      boxShadow: const [BoxShadow(color: Color(0x78D946EF), blurRadius: 56)],
                    ),
                    child: const Icon(Icons.grid_view_rounded, color: _L.gDark, size: 44),
                  ),
                ),
                const SizedBox(height: 18),
                const _LNum('Nova', style: TextStyle(color: _L.text, fontSize: 23, fontWeight: FontWeight.w600)),
                const SizedBox(height: 16),
                Container(
                  width: 120,
                  height: 2.5,
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(color: const Color(0x1AFFFFFF), borderRadius: BorderRadius.circular(2)),
                  alignment: AlignmentDirectional.centerStart,
                  child: AnimatedBuilder(
                    animation: _bar,
                    builder: (_, __) => FractionallySizedBox(
                      widthFactor: Curves.easeOut.transform(_bar.value),
                      child: const DecoratedBox(
                        decoration: BoxDecoration(gradient: LinearGradient(colors: [_L.g3, _L.g1])),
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
}

/* ============================================================================
 * المكوّنات المساعدة
 * ==========================================================================*/

/// ظهور متدرج: تلاشٍ وانزلاق خفيف عند فتح الشاشة.
class _Enter extends StatefulWidget {
  final Widget child;
  final Duration delay;
  const _Enter({required this.child, required this.delay});

  @override
  State<_Enter> createState() => _EnterState();
}

class _EnterState extends State<_Enter> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 520),
  );
  late final Animation<double> _a = CurvedAnimation(parent: _c, curve: Curves.easeOutCubic);
  Timer? _startTimer;

  @override
  void initState() {
    super.initState();
    _startTimer = Timer(widget.delay, () {
      if (mounted) _c.forward();
    });
  }

  @override
  void dispose() {
    _startTimer?.cancel();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _a,
      child: SlideTransition(
        position: Tween<Offset>(begin: const Offset(0, .1), end: Offset.zero).animate(_a),
        child: widget.child,
      ),
    );
  }
}

class _LBackdrop extends StatelessWidget {
  final Widget child;
  const _LBackdrop({required this.child});

  @override
  Widget build(BuildContext context) {
    return NovaBackdrop(child: child);
  }
}

class _LAmbientPainter extends CustomPainter {
  const _LAmbientPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final topRect = Rect.fromLTWH(0, 0, size.width, size.height * .55);
    canvas.drawRect(
      topRect,
      Paint()
        ..shader = const RadialGradient(
          center: Alignment(0, -1.05),
          radius: .95,
          colors: [Color(0x3AD4AF6A), Color(0x00D4AF6A)],
        ).createShader(topRect),
    );
    final botRect = Rect.fromLTWH(0, size.height * .45, size.width, size.height * .55);
    canvas.drawRect(
      botRect,
      Paint()
        ..shader = const RadialGradient(
          center: Alignment(1, .6),
          radius: .85,
          colors: [Color(0x1A5B8CFF), Color(0x005B8CFF)],
        ).createShader(botRect),
    );
  }

  @override
  bool shouldRepaint(covariant _LAmbientPainter old) => false;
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
    this.radius = 18,
    this.active = false,
    this.accentStripe,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final stripe = accentStripe;
    final body = stripe == null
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
                child: DecoratedBox(
                  decoration: BoxDecoration(color: stripe, borderRadius: BorderRadius.circular(4)),
                ),
              ),
            ],
          );

    final box = DecoratedBox(
      decoration: BoxDecoration(
        gradient: active ? _L.gold : _L.hairline,
        borderRadius: BorderRadius.circular(radius),
        boxShadow: _kDepth,
      ),
      child: Padding(
        padding: const EdgeInsets.all(1),
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: active ? _L.cardActive : _L.cardBg,
            borderRadius: BorderRadius.circular(radius - 1),
          ),
          child: ClipRRect(borderRadius: BorderRadius.circular(radius - 1), child: body),
        ),
      ),
    );

    if (onTap == null) return box;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(radius),
        child: box,
      ),
    );
  }
}

class _LAvatar extends StatelessWidget {
  final String name;
  const _LAvatar({required this.name});

  Color _hue(double lightness, int shift) {
    var h = 0;
    for (final c in name.runes) {
      h = (h * 31 + c) % 360;
    }
    return HSLColor.fromAHSL(1, ((h + shift) % 360).toDouble(), .55, lightness).toColor();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
          colors: [_hue(.42, 0), _hue(.24, 40)],
        ),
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
    final enabled = onTap != null && !loading;
    return AnimatedOpacity(
      duration: const Duration(milliseconds: 200),
      opacity: (onTap == null && !loading) ? .55 : 1,
      child: Container(
        height: 48,
        decoration: BoxDecoration(
          gradient: primary ? _L.gold : null,
          color: primary ? null : _L.pill,
          borderRadius: BorderRadius.circular(16),
          border: primary ? null : Border.all(color: const Color(0x33F6E4B0)),
          boxShadow: primary ? const [BoxShadow(color: Color(0x45D4AF6A), blurRadius: 18, offset: Offset(0, 7))] : null,
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: enabled ? onTap : null,
            borderRadius: BorderRadius.circular(16),
            child: Center(
              child: loading
                  ? SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2.2, color: fg),
                    )
                  : Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (icon != null) ...[
                            Icon(icon, color: fg, size: 19),
                            const SizedBox(width: 7),
                          ],
                          Flexible(
                            child: Text(
                              label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: fg, fontSize: 14.5, fontWeight: FontWeight.w700),
                            ),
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
