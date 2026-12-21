// lib/core/theme/nova_theme_pro.dart  (V2)
// أربع هويات بصرية حقيقية: هندسة بطاقة، زجاج، حافة، ظل، وخلفية متحركة لكل ثيم.
// نفس واجهة V1 (NovaPalette, NovaThemeScope, NovaCard, NovaBackdrop, novaDepth) لتكون بديلاً مباشراً.
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum NovaThemeId { obsidianGold, auroraEmerald, crimsonNoir, cobaltIce }

/// حركة الخلفية. لكل ثيم حركة مختلفة تماماً.
enum NovaPattern { halo, aurora, embers, grid }

/// الهوية الهندسية: ما يجعل الثيم مختلفاً فعلياً وليس مجرد ألوان.
class NovaStyle {
  final double radius; // نصف قطر البطاقات
  final double glassSigma; // 0 = سطح صلب، أكبر من 0 = زجاج مصنفر
  final double deepBlur; // طبقة الظل العميق
  final double deepAlpha;
  final double deepOffset;
  final bool doubleRule; // حافة مزدوجة داخلية
  final bool topSheen; // لمعة علوية على الحافة
  final NovaPattern pattern;

  const NovaStyle({
    required this.radius,
    this.glassSigma = 0,
    required this.deepBlur,
    required this.deepAlpha,
    required this.deepOffset,
    this.doubleRule = false,
    this.topSheen = false,
    required this.pattern,
  });
}

LinearGradient _diag(List<Color> colors, [List<double>? stops]) => LinearGradient(
      begin: Alignment.topRight,
      end: Alignment.bottomLeft,
      colors: colors,
      stops: stops,
    );

LinearGradient _pair((Color, Color) c) => _diag([c.$1, c.$2]);

class NovaPalette {
  final NovaThemeId id;
  final String name;
  final String tagline;
  final NovaStyle style;

  final Color bg, cardTop, cardBot, input, pill, text, muted;
  final Color g1, g2, g3, gDark, depthGlow;
  // Compatibility aliases used by existing feature screens.
  Color get sub => muted;
  Color get g0 => g1;
  Color get violet => const Color(0xFF9B7CFF);
  final Color ok, okBg, err, errBg, warn, warnBg, blue, sky;
  final Color glowTop, glowLeft, glowRight;

  final LinearGradient gold, okGrad, hairline, cardBg, cardGoldBg, cpuGrad, iconBox;
  final LinearGradient uptimeGrad, voltGrad, tempGrad, speedGrad, waGrad;

  NovaPalette({
    required this.id,
    required this.name,
    required this.tagline,
    required this.style,
    required this.bg,
    required this.cardTop,
    required this.cardBot,
    required this.text,
    required this.muted,
    required this.g1,
    required this.g2,
    required this.g3,
    required this.ok,
    required this.err,
    required this.warn,
    required this.blue,
    required this.sky,
    required this.glowTop,
    required this.glowLeft,
    required this.glowRight,
    required (Color, Color) uptime,
    required (Color, Color) volt,
    required (Color, Color) temp,
    required (Color, Color) speed,
    required (Color, Color) wa,
  })  : depthGlow = g2,
        gDark = Color.lerp(g3, Colors.black, .75)!,
        input = Color.lerp(bg, cardTop, .35)!,
        pill = Color.lerp(bg, cardTop, .6)!,
        okBg = ok.withAlpha(0x24),
        errBg = err.withAlpha(0x24),
        warnBg = warn.withAlpha(0x24),
        gold = _diag([g1, g2, g3], const [0, .55, 1]),
        okGrad = _diag([ok, Color.lerp(ok, Colors.black, .45)!]),
        hairline = _diag(
          [g1.withAlpha(0xA6), Colors.white.withAlpha(0x0D), g2.withAlpha(0x5C)],
          const [0, .38, 1],
        ),
        cardBg = _diag([cardTop, cardBot]),
        cardGoldBg = _diag(
          [Color.lerp(cardTop, g3, .22)!, Color.lerp(cardTop, cardBot, .5)!, cardBot],
          const [0, .45, 1],
        ),
        cpuGrad = _diag([Color.lerp(g1, Colors.white, .25)!, g2, g3], const [0, .55, 1]),
        iconBox = _diag([
          Color.lerp(cardTop, Colors.white, .08)!,
          Color.lerp(cardBot, Colors.black, .2)!,
        ]),
        uptimeGrad = _pair(uptime),
        voltGrad = _pair(volt),
        tempGrad = _pair(temp),
        speedGrad = _pair(speed),
        waGrad = _pair(wa);
}

abstract final class NovaPalettes {
  // ذهب العقيق: فخامة كلاسيكية بهالات دائرية ولمعة ذهبية، وظل عميق مريح.
  static final obsidianGold = NovaPalette(
    id: NovaThemeId.obsidianGold,
    name: 'ذهب العقيق',
    tagline: 'بطاقات مرفوعة بذهب ناري وهالات دائرية',
    style: NovaStyle(radius: 24, deepBlur: 42, deepAlpha: .72, deepOffset: 22, topSheen: true, pattern: NovaPattern.halo),
    bg: Color(0xFF07080C),
    cardTop: Color(0xFF14161D),
    cardBot: Color(0xFF0A0B10),
    text: Color(0xFFF4EFE4),
    muted: Color(0xFF8E8A7E),
    g1: Color(0xFFF6E4B0),
    g2: Color(0xFFD4AF6A),
    g3: Color(0xFF9A7428),
    ok: Color(0xFF3FBF8A),
    err: Color(0xFFEF6A5A),
    warn: Color(0xFFE8A64B),
    blue: Color(0xFF5B8CFF),
    sky: Color(0xFF7AA2FF),
    glowTop: Color(0x3AD4AF6A),
    glowLeft: Color(0x1F9A7428),
    glowRight: Color(0x1A5B8CFF),
    uptime: (Color(0xFF2B1F55), Color(0xFF5A3AA8)),
    volt: (Color(0xFF0A3A2B), Color(0xFF17A574)),
    temp: (Color(0xFF4A210D), Color(0xFFD0662A)),
    speed: (Color(0xFF0A2466), Color(0xFF2A74FF)),
    wa: (Color(0xFF0F4A31), Color(0xFF1FA971)),
  );

  // زمرد الشفق: زجاج مصنفر حقيقي فوق خلفية أورورا متموجة تتحرك ببطء.
  static final auroraEmerald = NovaPalette(
    id: NovaThemeId.auroraEmerald,
    name: 'زمرد الشفق',
    tagline: 'زجاج مصنفر فوق أمواج شفق حيّة',
    style: NovaStyle(radius: 30, glassSigma: 16, deepBlur: 56, deepAlpha: .55, deepOffset: 26, topSheen: true, pattern: NovaPattern.aurora),
    bg: Color(0xFF030908),
    cardTop: Color(0xCC0C1A16),
    cardBot: Color(0xCC060E0C),
    text: Color(0xFFECFFF6),
    muted: Color(0xFF7FA596),
    g1: Color(0xFFC9FFE8),
    g2: Color(0xFF4BE0AE),
    g3: Color(0xFF0E8A63),
    ok: Color(0xFF6BE3A0),
    err: Color(0xFFFF6F7D),
    warn: Color(0xFFF2B84B),
    blue: Color(0xFF4FC3F7),
    sky: Color(0xFF8FDCFF),
    glowTop: Color(0x404BE0AE),
    glowLeft: Color(0x280E8A63),
    glowRight: Color(0x204FC3F7),
    uptime: (Color(0xFF0D2B3A), Color(0xFF1B7F9E)),
    volt: (Color(0xFF1F4D3A), Color(0xFF4BE0AE)),
    temp: (Color(0xFF3A2A0A), Color(0xFFE0A23A)),
    speed: (Color(0xFF0B2A3F), Color(0xFF3FA9F5)),
    wa: (Color(0xFF0F4A31), Color(0xFF25D366)),
  );

  // قرمزي الليل: زوايا حادة، حافة مزدوجة كالمجوهرات، وشرر يتصاعد من الأسفل.
  static final crimsonNoir = NovaPalette(
    id: NovaThemeId.crimsonNoir,
    name: 'قرمزي الليل',
    tagline: 'حافة مزدوجة وشرر يتصاعد في الظلام',
    style: NovaStyle(radius: 6, deepBlur: 20, deepAlpha: .9, deepOffset: 10, doubleRule: true, pattern: NovaPattern.embers),
    bg: Color(0xFF0B0406),
    cardTop: Color(0xFF1B0C11),
    cardBot: Color(0xFF0C0508),
    text: Color(0xFFFBEFF0),
    muted: Color(0xFFA08387),
    g1: Color(0xFFFFD6D0),
    g2: Color(0xFFF0646E),
    g3: Color(0xFF9E1F33),
    ok: Color(0xFF4ED6A0),
    err: Color(0xFFFF5A6E),
    warn: Color(0xFFF5B25B),
    blue: Color(0xFF8AA4FF),
    sky: Color(0xFFB3C4FF),
    glowTop: Color(0x3AF0646E),
    glowLeft: Color(0x209E1F33),
    glowRight: Color(0x1A8E2A6A),
    uptime: (Color(0xFF3A0F24), Color(0xFF8E2A6A)),
    volt: (Color(0xFF0B3327), Color(0xFF2FB88A)),
    temp: (Color(0xFF4A1A0A), Color(0xFFFF7A3D)),
    speed: (Color(0xFF1A1F4A), Color(0xFF5B6CFF)),
    wa: (Color(0xFF0F4A31), Color(0xFF25D366)),
  );

  // كوبالت الجليد: زجاج بارد فوق شبكة مخططات تتخللها لمعة تمسح الشاشة.
  static final cobaltIce = NovaPalette(
    id: NovaThemeId.cobaltIce,
    name: 'كوبالت الجليد',
    tagline: 'زجاج بارد فوق شبكة مخططات ولمعة تمسح',
    style: NovaStyle(radius: 16, glassSigma: 10, deepBlur: 36, deepAlpha: .6, deepOffset: 18, topSheen: true, pattern: NovaPattern.grid),
    bg: Color(0xFF03050B),
    cardTop: Color(0xCC0B1628),
    cardBot: Color(0xCC050A14),
    text: Color(0xFFEEF6FF),
    muted: Color(0xFF7E93B3),
    g1: Color(0xFFF2FAFF),
    g2: Color(0xFF8CC8FF),
    g3: Color(0xFF2F5FD0),
    ok: Color(0xFF3FD0B0),
    err: Color(0xFFFF6B8A),
    warn: Color(0xFFF2C14E),
    blue: Color(0xFF4D8BFF),
    sky: Color(0xFFA6D8FF),
    glowTop: Color(0x3A8CC8FF),
    glowLeft: Color(0x1F2F5FD0),
    glowRight: Color(0x1A4D8BFF),
    uptime: (Color(0xFF14245A), Color(0xFF3D6BE0)),
    volt: (Color(0xFF0B3A3A), Color(0xFF2FC7C0)),
    temp: (Color(0xFF3A2320), Color(0xFFE07A5F)),
    speed: (Color(0xFF0E2F6E), Color(0xFF7CC4FF)),
    wa: (Color(0xFF0F4A31), Color(0xFF1FA971)),
  );

  static final List<NovaPalette> all = [obsidianGold, auroraEmerald, crimsonNoir, cobaltIce];

  static NovaPalette byId(NovaThemeId id) => all.firstWhere((p) => p.id == id);
}

/// ظل بطبقتين: عميق يتغير حسب الثيم، ووهج قريب بلون الثيم.
List<BoxShadow> novaDepth(NovaPalette p, {double lift = 1}) {
  final s = p.style;
  return [
    BoxShadow(
      color: Color.fromRGBO(0, 0, 0, s.deepAlpha),
      blurRadius: s.deepBlur * lift,
      spreadRadius: -12,
      offset: Offset(0, s.deepOffset * lift),
    ),
    BoxShadow(
      color: p.depthGlow.withAlpha(0x2E),
      blurRadius: 14 * lift,
      spreadRadius: -6,
      offset: Offset(0, 4 * lift),
    ),
  ];
}

class NovaThemeController extends ChangeNotifier {
  static final NovaThemeController instance = NovaThemeController._();
  NovaThemeController._();
  static const _key = 'nova_theme_id_v1';
  NovaThemeId _id = NovaThemeId.obsidianGold;

  NovaThemeId get id => _id;
  NovaPalette get palette => NovaPalettes.byId(_id);

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    _id = NovaThemeId.values.firstWhere((e) => e.name == raw, orElse: () => NovaThemeId.obsidianGold);
    notifyListeners();
  }

  Future<void> select(NovaThemeId id) async {
    _id = id;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, id.name);
  }
}

class NovaThemeScope extends InheritedNotifier<NovaThemeController> {
  NovaThemeScope({super.key, required NovaThemeController controller, required super.child})
      : super(notifier: controller);

  static NovaPalette of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<NovaThemeScope>()?.notifier?.palette ??
      NovaPalettes.obsidianGold;
}

ThemeData novaThemeData(NovaPalette p) => ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      scaffoldBackgroundColor: p.bg,
      colorScheme: ColorScheme.dark(
        primary: p.g1,
        secondary: p.g2,
        surface: p.cardTop,
        error: p.err,
      ),
      dividerColor: p.muted.withAlpha(0x33),
    );

/// بطاقة تتشكل حسب هوية الثيم: نصف القطر، الزجاج، الحافة المزدوجة، واللمعة العلوية.
class NovaCard extends StatelessWidget {
  final Widget child;
  final double? radius;
  final EdgeInsetsGeometry padding;
  final bool goldTint;
  final Color? accentStripe;
  final VoidCallback? onTap;

  const NovaCard({
    super.key,
    required this.child,
    this.radius,
    this.padding = const EdgeInsets.all(14),
    this.goldTint = false,
    this.accentStripe,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = NovaThemeScope.of(context);
    final s = p.style;
    final r = radius ?? s.radius;
    final inner = BorderRadius.circular(r - 1);
    final stripe = accentStripe;

    final content = stripe == null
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

    final surface = DecoratedBox(
      decoration: BoxDecoration(gradient: goldTint ? p.cardGoldBg : p.cardBg),
      child: content,
    );
    final glass = s.glassSigma > 0
        ? BackdropFilter(
            filter: ui.ImageFilter.blur(sigmaX: s.glassSigma, sigmaY: s.glassSigma),
            child: surface,
          )
        : surface;

    final layers = <Widget>[ClipRRect(borderRadius: inner, child: glass)];

    if (s.doubleRule) {
      layers.add(Positioned.fill(
        child: IgnorePointer(
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border.all(color: p.g2.withAlpha(0x4D), width: .8),
                borderRadius: BorderRadius.circular(math.max(r - 5, 2.0)),
              ),
            ),
          ),
        ),
      ));
    }

    if (s.topSheen) {
      layers.add(Positioned(
        top: 0,
        left: r,
        right: r,
        height: 1,
        child: IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [Colors.transparent, Colors.white.withAlpha(0x66), Colors.transparent],
              ),
            ),
          ),
        ),
      ));
    }

    final card = DecoratedBox(
      decoration: BoxDecoration(
        gradient: p.hairline,
        borderRadius: BorderRadius.circular(r),
        boxShadow: novaDepth(p),
      ),
      child: Padding(
        padding: const EdgeInsets.all(1),
        child: Stack(children: layers),
      ),
    );

    final tap = onTap;
    return tap == null ? card : _Press(onTap: tap, child: card);
  }
}

class _Press extends StatefulWidget {
  final Widget child;
  final VoidCallback onTap;

  const _Press({required this.child, required this.onTap});

  @override
  State<_Press> createState() => _PressState();
}

class _PressState extends State<_Press> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => setState(() => _down = true),
      onTapCancel: () => setState(() => _down = false),
      onTapUp: (_) {
        setState(() => _down = false);
        HapticFeedback.selectionClick();
        widget.onTap();
      },
      child: AnimatedScale(
        scale: _down ? .975 : 1,
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
        child: widget.child,
      ),
    );
  }
}

/// Backward-compatible card API used by existing Nova feature screens.
class NovaProCard extends StatelessWidget {
  final Widget child;
  final double? radius;
  final EdgeInsetsGeometry padding;
  final bool goldTint;
  final Color? accentStripe;
  final VoidCallback? onTap;

  const NovaProCard({
    super.key,
    required this.child,
    this.radius,
    this.padding = const EdgeInsets.all(14),
    this.goldTint = false,
    this.accentStripe,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) => NovaCard(
        radius: radius,
        padding: padding,
        goldTint: goldTint,
        accentStripe: accentStripe,
        onTap: onTap,
        child: child,
      );
}

/// خلفية حيّة: كل ثيم له حركة مختلفة (هالات، أمواج، شرر، شبكة مع لمعة).
class NovaBackdrop extends StatefulWidget {
  final Widget child;

  const NovaBackdrop({super.key, required this.child});

  @override
  State<NovaBackdrop> createState() => _NovaBackdropState();
}

class _NovaBackdropState extends State<NovaBackdrop> with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 16),
  )..repeat();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = NovaThemeScope.of(context);
    return ColoredBox(
      color: p.bg,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(child: IgnorePointer(child: CustomPaint(painter: _FxPainter(p, _ctrl)))),
          widget.child,
        ],
      ),
    );
  }
}

class _FxPainter extends CustomPainter {
  final NovaPalette p;
  final Animation<double> anim;

  _FxPainter(this.p, this.anim) : super(repaint: anim);

  @override
  void paint(Canvas canvas, Size size) {
    final t = anim.value;
    final w = size.width;
    final h = size.height;

    _glow(canvas, const Alignment(0, -1.05), .95, p.glowTop, Rect.fromLTWH(0, 0, w, h * .55));
    _glow(canvas, const Alignment(-1, 0), .78, p.glowLeft, Rect.fromLTWH(0, h * .15, w, h * .55));
    _glow(canvas, const Alignment(1, .5), .8, p.glowRight, Rect.fromLTWH(0, h * .45, w, h * .55));

    switch (p.style.pattern) {
      case NovaPattern.halo:
        _halo(canvas, size);
      case NovaPattern.aurora:
        _aurora(canvas, size, t);
      case NovaPattern.embers:
        _embers(canvas, size, t);
      case NovaPattern.grid:
        _grid(canvas, size, t);
    }
  }

  void _glow(Canvas c, Alignment center, double radius, Color col, Rect rect) {
    c.drawRect(
      rect,
      Paint()..shader = RadialGradient(center: center, radius: radius, colors: [col, col.withAlpha(0)]).createShader(rect),
    );
  }

  void _halo(Canvas c, Size s) {
    final center = Offset(s.width / 2, s.height * .18);
    final ring = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = .8
      ..color = p.g1.withAlpha(0x1C);
    for (var i = 1; i <= 4; i++) {
      c.drawCircle(center, 70.0 * i, ring);
    }
  }

  void _aurora(Canvas c, Size s, double t) {
    for (var k = 0; k < 3; k++) {
      final path = Path();
      final base = s.height * (.22 + .13 * k);
      for (var x = 0.0; x <= s.width; x += 12) {
        final y = base +
            math.sin(x / 74 + t * math.pi * 2 + k * 1.7) * 26 +
            math.cos(x / 131 - t * math.pi * 2) * 14;
        if (x == 0) {
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
      }
      c.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 34
          ..strokeCap = StrokeCap.round
          ..color = (k == 1 ? p.glowRight : p.glowTop).withAlpha(0x40)
          ..maskFilter = ui.MaskFilter.blur(ui.BlurStyle.normal, 22),
      );
    }
  }

  void _embers(Canvas c, Size s, double t) {
    for (var i = 0; i < 28; i++) {
      final phase = (t + i * .0371) % 1.0;
      final x = ((i * .6180339) % 1.0) * s.width + math.sin(t * math.pi * 2 + i) * 10;
      final y = s.height * (1 - phase);
      final fade = phase < .1 ? phase / .1 : 1.0;
      final alpha = ((1 - phase) * fade * 170).round().clamp(0, 255);
      c.drawCircle(
        Offset(x, y),
        1.2 + (i % 3) * .7,
        Paint()
          ..color = (i.isEven ? p.g1 : p.g2).withAlpha(alpha)
          ..maskFilter = ui.MaskFilter.blur(ui.BlurStyle.normal, 2),
      );
    }
  }

  void _grid(Canvas c, Size s, double t) {
    final line = Paint()
      ..strokeWidth = .6
      ..color = p.g1.withAlpha(0x14);
    for (double x = 0; x <= s.width; x += 36) {
      c.drawLine(Offset(x, 0), Offset(x, s.height), line);
    }
    for (double y = 0; y <= s.height; y += 36) {
      c.drawLine(Offset(0, y), Offset(s.width, y), line);
    }
    final sweepY = (t * 1.3 - .15) * s.height;
    final band = Rect.fromLTWH(0, sweepY - 90, s.width, 180);
    c.drawRect(
      band,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.transparent, p.g1.withAlpha(0x22), Colors.transparent],
        ).createShader(band),
    );
  }

  @override
  bool shouldRepaint(covariant _FxPainter old) => old.p != p;
}

/// شيت اختيار الثيم: كل ثيم يُعاينَ بهندسته الحقيقية.
Future<void> showNovaThemePicker(BuildContext context, [NovaThemeController? controller]) {
  final themeController = controller ?? NovaThemeController.instance;
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    builder: (sheetCtx) => ListenableBuilder(
      listenable: themeController,
      builder: (_, __) {
        final p = NovaThemeScope.of(sheetCtx);
        return Container(
          padding: EdgeInsets.fromLTRB(16, 14, 16, 18 + MediaQuery.paddingOf(sheetCtx).bottom),
          decoration: BoxDecoration(
            gradient: p.cardGoldBg,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
            boxShadow: novaDepth(p),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('الثيمات', style: TextStyle(color: p.text, fontSize: 18, fontWeight: FontWeight.w800)),
              const SizedBox(height: 14),
              for (final t in NovaPalettes.all)
                _ThemeTile(
                  palette: t,
                  selected: t.id == themeController.id,
                  onTap: () {
                    themeController.select(t.id);
                    Navigator.pop(sheetCtx);
                  },
                ),
            ],
          ),
        );
      },
    ),
  );
}

class _ThemeTile extends StatelessWidget {
  final NovaPalette palette;
  final bool selected;
  final VoidCallback onTap;

  const _ThemeTile({required this.palette, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = NovaThemeScope.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: NovaCard(
        onTap: onTap,
        goldTint: selected,
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                gradient: palette.gold,
                borderRadius: BorderRadius.circular(palette.style.radius * .6),
                boxShadow: novaDepth(palette, lift: .5),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(palette.name, style: TextStyle(color: p.text, fontSize: 15, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 2),
                  Text(palette.tagline, style: TextStyle(color: p.muted, fontSize: 11.5)),
                ],
              ),
            ),
            if (selected) Icon(Icons.check_circle_rounded, color: p.g1),
          ],
        ),
      ),
    );
  }
}
