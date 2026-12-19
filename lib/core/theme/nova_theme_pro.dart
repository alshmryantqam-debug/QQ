import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// ============================================================================
/// NOVA THEME PRO ENGINE (lib/core/theme/nova_theme_pro.dart)
/// 4 switchable luxury palettes with derived gradients, 2-layer depth shadows,
/// offline Outfit + IBMPlexSansArabic typography preservation, and live picker.
/// Uses `NovaProCard` to avoid any symbol collision with legacy `NovaCard`.
/// ============================================================================

enum NovaThemeId { obsidianGold, auroraEmerald, crimsonNoir, cobaltIce }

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

  final Color bg, cardTop, cardBot, input, pill, text, sub, muted;
  final Color g0, g1, g2, g3, gDark, depthGlow;
  final Color ok, okBg, err, errBg, warn, warnBg, blue, sky, violet;
  final Color glowTop, glowLeft, glowRight;

  final LinearGradient gold, okGrad, hairline, cardBg, cardGoldBg, cpuGrad, iconBox;
  final LinearGradient uptimeGrad, voltGrad, tempGrad, speedGrad, waGrad;

  NovaPalette({
    required this.id,
    required this.name,
    required this.tagline,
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
        g0 = Color.lerp(g1, Colors.white, .45)!,
        sub = Color.lerp(text, muted, .32)!,
        violet = Color.lerp(uptime.$2, Colors.white, .22)!,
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
  // 1) ذهب العقيق: الهوية الأصلية لـ Nova، بذهب ناري على أسود عميق.
  static final obsidianGold = NovaPalette(
    id: NovaThemeId.obsidianGold,
    name: 'ذهب العقيق',
    tagline: 'ذهب ناري على أسود بلا قاع',
    bg: const Color(0xFF07080C),
    cardTop: const Color(0xFF14161D),
    cardBot: const Color(0xFF0A0B10),
    text: const Color(0xFFF4EFE4),
    muted: const Color(0xFF8E8A7E),
    g1: const Color(0xFFF6E4B0),
    g2: const Color(0xFFD4AF6A),
    g3: const Color(0xFF9A7428),
    ok: const Color(0xFF3FBF8A),
    err: const Color(0xFFEF6A5A),
    warn: const Color(0xFFE8A64B),
    blue: const Color(0xFF5B8CFF),
    sky: const Color(0xFF7AA2FF),
    glowTop: const Color(0x3AD4AF6A),
    glowLeft: const Color(0x1F9A7428),
    glowRight: const Color(0x1A5B8CFF),
    uptime: (const Color(0xFF2B1F55), const Color(0xFF5A3AA8)),
    volt: (const Color(0xFF0A3A2B), const Color(0xFF17A574)),
    temp: (const Color(0xFF4A210D), const Color(0xFFD0662A)),
    speed: (const Color(0xFF0A2466), const Color(0xFF2A74FF)),
    wa: (const Color(0xFF0F4A31), const Color(0xFF1FA971)),
  );

  // 2) زمرد الشفق: أخضر مائي عميق مع لمعة سماوية، كأنه شفق فوق القطب.
  static final auroraEmerald = NovaPalette(
    id: NovaThemeId.auroraEmerald,
    name: 'زمرد الشفق',
    tagline: 'أخضر مائي تحت سماء القطب',
    bg: const Color(0xFF030908),
    cardTop: const Color(0xFF0C1A16),
    cardBot: const Color(0xFF060E0C),
    text: const Color(0xFFECFFF6),
    muted: const Color(0xFF7FA596),
    g1: const Color(0xFFC9FFE8),
    g2: const Color(0xFF4BE0AE),
    g3: const Color(0xFF0E8A63),
    ok: const Color(0xFF6BE3A0),
    err: const Color(0xFFFF6F7D),
    warn: const Color(0xFFF2B84B),
    blue: const Color(0xFF4FC3F7),
    sky: const Color(0xFF8FDCFF),
    glowTop: const Color(0x3A4BE0AE),
    glowLeft: const Color(0x200E8A63),
    glowRight: const Color(0x1A4FC3F7),
    uptime: (const Color(0xFF0D2B3A), const Color(0xFF1B7F9E)),
    volt: (const Color(0xFF1F4D3A), const Color(0xFF4BE0AE)),
    temp: (const Color(0xFF3A2A0A), const Color(0xFFE0A23A)),
    speed: (const Color(0xFF0B2A3F), const Color(0xFF3FA9F5)),
    wa: (const Color(0xFF0F4A31), const Color(0xFF25D366)),
  );

  // 3) قرمزي الليل: عمق أحمر داكن مع لمسة بنفسجية، فخامة مظلمة وجريئة.
  static final crimsonNoir = NovaPalette(
    id: NovaThemeId.crimsonNoir,
    name: 'قرمزي الليل',
    tagline: 'قرمزي متوهج في ليل بلا قمر',
    bg: const Color(0xFF0B0406),
    cardTop: const Color(0xFF1B0C11),
    cardBot: const Color(0xFF0C0508),
    text: const Color(0xFFFBEFF0),
    muted: const Color(0xFFA08387),
    g1: const Color(0xFFFFD6D0),
    g2: const Color(0xFFF0646E),
    g3: const Color(0xFF9E1F33),
    ok: const Color(0xFF4ED6A0),
    err: const Color(0xFFFF5A6E),
    warn: const Color(0xFFF5B25B),
    blue: const Color(0xFF8AA4FF),
    sky: const Color(0xFFB3C4FF),
    glowTop: const Color(0x3AF0646E),
    glowLeft: const Color(0x209E1F33),
    glowRight: const Color(0x1A8E2A6A),
    uptime: (const Color(0xFF3A0F24), const Color(0xFF8E2A6A)),
    volt: (const Color(0xFF0B3327), const Color(0xFF2FB88A)),
    temp: (const Color(0xFF4A1A0A), const Color(0xFFFF7A3D)),
    speed: (const Color(0xFF1A1F4A), const Color(0xFF5B6CFF)),
    wa: (const Color(0xFF0F4A31), const Color(0xFF25D366)),
  );

  // 4) كوبالت الجليد: أزرق بارد وزجاجي، أنيق وهادئ مع لمعة باردة.
  static final cobaltIce = NovaPalette(
    id: NovaThemeId.cobaltIce,
    name: 'كوبالت الجليد',
    tagline: 'كوبالت بارد كالزجاج المصقول',
    bg: const Color(0xFF03050B),
    cardTop: const Color(0xFF0B1628),
    cardBot: const Color(0xFF050A14),
    text: const Color(0xFFEEF6FF),
    muted: const Color(0xFF7E93B3),
    g1: const Color(0xFFF2FAFF),
    g2: const Color(0xFF8CC8FF),
    g3: const Color(0xFF2F5FD0),
    ok: const Color(0xFF3FD0B0),
    err: const Color(0xFFFF6B8A),
    warn: const Color(0xFFF2C14E),
    blue: const Color(0xFF4D8BFF),
    sky: const Color(0xFFA6D8FF),
    glowTop: const Color(0x3A8CC8FF),
    glowLeft: const Color(0x1F2F5FD0),
    glowRight: const Color(0x1A4D8BFF),
    uptime: (const Color(0xFF14245A), const Color(0xFF3D6BE0)),
    volt: (const Color(0xFF0B3A3A), const Color(0xFF2FC7C0)),
    temp: (const Color(0xFF3A2320), const Color(0xFFE07A5F)),
    speed: (const Color(0xFF0E2F6E), const Color(0xFF7CC4FF)),
    wa: (const Color(0xFF0F4A31), const Color(0xFF1FA971)),
  );

  static final List<NovaPalette> all = [obsidianGold, auroraEmerald, crimsonNoir, cobaltIce];

  static NovaPalette byId(NovaThemeId id) => all.firstWhere((p) => p.id == id);
}

/// عمق بطبقتين حقيقيتين: ظل داكن عميق واسع، ووهج قريب بلون الثيم يعطي إحساس الارتفاع.
List<BoxShadow> novaDepth(NovaPalette p, {double lift = 1}) => [
      BoxShadow(
        color: const Color(0xB8000000),
        blurRadius: 34 * lift,
        spreadRadius: -12,
        offset: Offset(0, 18 * lift),
      ),
      BoxShadow(
        color: p.depthGlow.withAlpha(0x2E),
        blurRadius: 14 * lift,
        spreadRadius: -6,
        offset: Offset(0, 4 * lift),
      ),
    ];

/// وحدة التحكم في الثيم، تحفظ الاختيار في SharedPreferences وتنسّق شريط أندرويد.
class NovaThemeController extends ChangeNotifier {
  static final NovaThemeController instance = NovaThemeController._();
  NovaThemeController._();
  factory NovaThemeController() => instance;

  static const _key = 'nova_theme_id_v1';
  NovaThemeId _id = NovaThemeId.obsidianGold;

  NovaThemeId get id => _id;
  NovaPalette get palette => NovaPalettes.byId(_id);

  void _syncSystemBars() {
    try {
      SystemChrome.setSystemUIOverlayStyle(
        SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness: Brightness.light,
          systemNavigationBarColor: palette.bg,
          systemNavigationBarDividerColor: Colors.transparent,
          systemNavigationBarIconBrightness: Brightness.light,
        ),
      );
    } catch (_) {}
  }

  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      final next = NovaThemeId.values.firstWhere(
        (e) => e.name == raw,
        orElse: () => NovaThemeId.obsidianGold,
      );
      if (next != _id) {
        _id = next;
        _syncSystemBars();
        notifyListeners();
      }
    } catch (_) {}
  }

  Future<void> select(NovaThemeId id) async {
    _id = id;
    _syncSystemBars();
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_key, id.name);
    } catch (_) {}
  }
}

/// يوزّع اللوحة الحالية على كل الشجرة، ويعيد البناء تلقائياً عند تغيير الثيم.
class NovaThemeScope extends InheritedNotifier<NovaThemeController> {
  const NovaThemeScope({
    super.key,
    required NovaThemeController controller,
    required super.child,
  }) : super(notifier: controller);

  static NovaPalette of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<NovaThemeScope>()?.notifier?.palette ??
      NovaThemeController.instance.palette;

  static NovaThemeController controllerOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<NovaThemeScope>()?.notifier ??
      NovaThemeController.instance;
}

/// ThemeData كاملة تحافظ على خطوط Outfit و IBMPlexSansArabic وتنسيق الحقول والتنبيهات.
ThemeData novaThemeData(NovaPalette p) => ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      fontFamily: 'Outfit',
      fontFamilyFallback: const ['IBMPlexSansArabic'],
      scaffoldBackgroundColor: p.bg,
      splashColor: p.g1.withAlpha(0x26),
      highlightColor: p.g1.withAlpha(0x14),
      dividerColor: p.muted.withAlpha(0x33),
      colorScheme: ColorScheme.dark(
        primary: p.g2,
        onPrimary: p.gDark,
        secondary: p.sky,
        onSecondary: Colors.white,
        surface: p.cardTop,
        onSurface: p.text,
        error: p.err,
        onError: Colors.white,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: p.input,
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
        hintStyle: TextStyle(color: p.muted, fontSize: 13.5),
        labelStyle: TextStyle(color: p.muted, fontSize: 13, fontWeight: FontWeight.w500),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(15),
          borderSide: BorderSide(color: p.g1.withAlpha(0x29), width: 1),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(15),
          borderSide: BorderSide(color: p.g2, width: 1.4),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(15),
          borderSide: BorderSide(color: p.err, width: 1.4),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: p.cardTop,
        contentTextStyle: TextStyle(
          color: p.g1,
          fontWeight: FontWeight.w600,
          fontSize: 13,
          fontFamily: 'Outfit',
          fontFamilyFallback: const ['IBMPlexSansArabic'],
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(30),
          side: BorderSide(color: p.g2.withAlpha(0x55)),
        ),
        behavior: SnackBarBehavior.floating,
      ),
    );

/// بطاقة الهيكل الجديد: حد دقيق بلون الثيم، سطح متدرج، وعمق بطبقتين.
/// سُمّيت NovaProCard لتفادي أي تعارض مع NovaCard في nova_theme.dart.
class NovaProCard extends StatelessWidget {
  final Widget child;
  final double radius;
  final EdgeInsetsGeometry padding;
  final bool goldTint;
  final Color? accentStripe;
  final VoidCallback? onTap;

  const NovaProCard({
    super.key,
    required this.child,
    this.radius = 22,
    this.padding = const EdgeInsets.all(14),
    this.goldTint = false,
    this.accentStripe,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = NovaThemeScope.of(context);
    final innerRadius = BorderRadius.circular((radius - 1).clamp(4.0, 40.0));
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

    final card = DecoratedBox(
      decoration: BoxDecoration(
        gradient: p.hairline,
        borderRadius: BorderRadius.circular(radius),
        boxShadow: novaDepth(p),
      ),
      child: Padding(
        padding: const EdgeInsets.all(1),
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: goldTint ? p.cardGoldBg : p.cardBg,
            borderRadius: innerRadius,
          ),
          child: ClipRRect(borderRadius: innerRadius, child: body),
        ),
      ),
    );

    final tap = onTap;
    return tap == null ? card : _NovaProPress(onTap: tap, child: card);
  }
}

class _NovaProPress extends StatefulWidget {
  final Widget child;
  final VoidCallback onTap;

  const _NovaProPress({required this.child, required this.onTap});

  @override
  State<_NovaProPress> createState() => _NovaProPressState();
}

class _NovaProPressState extends State<_NovaProPress> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => setState(() => _down = true),
      onTapCancel: () => setState(() => _down = false),
      onTapUp: (_) => setState(() => _down = false),
      onTap: () {
        try {
          HapticFeedback.selectionClick();
        } catch (_) {}
        widget.onTap();
      },
      child: AnimatedScale(
        scale: _down ? .968 : 1,
        duration: const Duration(milliseconds: 115),
        curve: Curves.easeOutCubic,
        child: widget.child,
      ),
    );
  }
}

/// خلفية الشاشة: لون الثيم مع ثلاث هالات ضوئية متفاعلة مع الثيم المختار.
class NovaBackdrop extends StatelessWidget {
  final Widget child;

  const NovaBackdrop({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final p = NovaThemeScope.of(context);
    return ColoredBox(
      color: p.bg,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            child: IgnorePointer(child: CustomPaint(painter: _AmbientPainter(p))),
          ),
          child,
        ],
      ),
    );
  }
}

class _AmbientPainter extends CustomPainter {
  final NovaPalette p;

  _AmbientPainter(this.p);

  @override
  void paint(Canvas canvas, Size size) {
    final h = size.height;
    void blob(Alignment center, double radius, Color color, Rect rect) {
      final paint = Paint()
        ..shader = RadialGradient(
          center: center,
          radius: radius,
          colors: [color, color.withAlpha(0)],
        ).createShader(rect);
      canvas.drawRect(rect, paint);
    }

    blob(const Alignment(0, -1.05), .95, p.glowTop, Rect.fromLTWH(0, 0, size.width, h * .55));
    blob(const Alignment(-1, 0), .78, p.glowLeft, Rect.fromLTWH(0, h * .15, size.width, h * .55));
    blob(const Alignment(1, .5), .8, p.glowRight, Rect.fromLTWH(0, h * .45, size.width, h * .55));
  }

  @override
  bool shouldRepaint(covariant _AmbientPainter old) => old.p.id != p.id;
}

/// شيت اختيار الثيم الحي. يقرأ controller.palette مباشرة لضمان التحديث الفوري فوق Navigator.
Future<void> showNovaThemePicker(BuildContext context, [NovaThemeController? controller]) {
  final ctrl = controller ?? NovaThemeScope.controllerOf(context);
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetCtx) => ListenableBuilder(
      listenable: ctrl,
      builder: (_, __) {
        final p = ctrl.palette;
        return Container(
          padding: EdgeInsets.fromLTRB(18, 12, 18, 20 + MediaQuery.paddingOf(sheetCtx).bottom),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [p.cardTop, p.cardBot],
            ),
            borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
            border: Border(top: BorderSide(color: p.g1.withAlpha(0x4D), width: 1.2)),
            boxShadow: novaDepth(p),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 42,
                  height: 4,
                  decoration: BoxDecoration(
                    color: const Color(0x26FFFFFF),
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Text(
                'الثيمات الفاخرة',
                style: TextStyle(color: p.g1, fontSize: 18.5, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              Text(
                'اختر الهوية اللونية المناسبة — تُطبّق فوراً وتُحفظ تلقائياً',
                style: TextStyle(color: p.muted, fontSize: 12),
              ),
              const SizedBox(height: 14),
              for (final t in NovaPalettes.all)
                _ThemeTile(
                  palette: t,
                  activePalette: p,
                  selected: t.id == ctrl.id,
                  onTap: () {
                    ctrl.select(t.id);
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
  final NovaPalette activePalette;
  final bool selected;
  final VoidCallback onTap;

  const _ThemeTile({
    required this.palette,
    required this.activePalette,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: NovaProCard(
        onTap: onTap,
        goldTint: selected,
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Container(
              width: 50,
              height: 50,
              decoration: BoxDecoration(
                gradient: palette.gold,
                borderRadius: BorderRadius.circular(15),
                border: Border.all(color: palette.g0.withAlpha(0x55), width: 1),
                boxShadow: novaDepth(palette, lift: .5),
              ),
              child: Icon(Icons.auto_awesome_rounded, color: palette.gDark, size: 22),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    palette.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: activePalette.text, fontSize: 15, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    palette.tagline,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: activePalette.muted, fontSize: 12),
                  ),
                ],
              ),
            ),
            if (selected)
              Icon(Icons.check_circle_rounded, color: activePalette.g1, size: 22)
            else
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _dot(palette.bg),
                  const SizedBox(width: 4),
                  _dot(palette.g2),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _dot(Color c) => Container(
        width: 12,
        height: 12,
        decoration: BoxDecoration(
          color: c,
          shape: BoxShape.circle,
          border: Border.all(color: const Color(0x40FFFFFF), width: 1),
        ),
      );
}
