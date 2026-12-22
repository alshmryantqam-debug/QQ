// Nova V2 theme module: retained as the active visual system for feature screens.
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
  final Color ok, okBg, err, errBg, warn, warnBg, blue, sky;
  final Color glowTop, glowLeft, glowRight;

  final LinearGradient gold, okGrad, hairline, cardBg, cardGoldBg, cpuGrad, iconBox;
  final LinearGradient uptimeGrad, voltGrad, tempGrad, speedGrad, waGrad;

  /// ألوان مشتقة تستخدمها الشاشات (نص ثانوي، ذهب فاتح، بنفسجي)
  Color get sub => Color.lerp(text, muted, .25)!;
  Color get g0 => Color.lerp(g1, Colors.white, .35)!;
  Color get violet => Color.lerp(blue, const Color(0xFF9B7BFF), .5)!;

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
          [g3.withAlpha(0xA6), Colors.white.withAlpha(0x0D), blue.withAlpha(0x5C)],
          const [0, .38, 1],
        ),
        cardBg = _diag([cardTop.withAlpha(0xF2), cardBot.withAlpha(0xE8)]),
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
    uptime: (Color(0xFF2B1D4F), Color(0xFF7A5CC9)),
    volt: (Color(0xFF0F3D30), Color(0xFF3CC79A)),
    temp: (Color(0xFF4D2A1A), Color(0xFFE58F5E)),
    speed: (Color(0xFF10305E), Color(0xFF5B9BFF)),
    wa: (Color(0xFF13473A), Color(0xFF2FBF8A)),
  );

  // أورورا بنفسجي: بنفسجي عميق وفوشيا ووردي مع ومضات سماوية.
  // نحافظ على id القديم auroraEmerald حتى تبقى تفضيلات الأجهزة المحفوظة متوافقة.
  static final auroraEmerald = NovaPalette(
    id: NovaThemeId.auroraEmerald,
    name: 'أورورا بنفسجي',
    tagline: 'بنفسجي ليلي وفوشيا متوهج ولمسات سماوية دقيقة',
    style: NovaStyle(radius: 18, glassSigma: 12, deepBlur: 34, deepAlpha: .74, deepOffset: 16, topSheen: true, pattern: NovaPattern.aurora),
    bg: Color(0xFF09061A),
    cardTop: Color(0xFF15102A),
    cardBot: Color(0xFF1B1438),
    text: Color(0xFFF5F1FF),
    muted: Color(0xFF8D84BD),
    g1: Color(0xFF8B5CF6),
    g2: Color(0xFFD946EF),
    g3: Color(0xFFF472B6),
    ok: Color(0xFF34D399),
    err: Color(0xFFFB7185),
    warn: Color(0xFFFBBF24),
    blue: Color(0xFF22D3EE),
    sky: Color(0xFF67E8F9),
    glowTop: Color(0x38EC4899),
    glowLeft: Color(0x287C3AED),
    glowRight: Color(0x2022D3EE),
    uptime: (Color(0xFF3B0F7A), Color(0xFFC026D3)),
    volt: (Color(0xFF064E3B), Color(0xFF34D399)),
    temp: (Color(0xFF78350F), Color(0xFFFBBF24)),
    speed: (Color(0xFF3B0F7A), Color(0xFF8B5CF6)),
    wa: (Color(0xFF064E3B), Color(0xFF34D399)),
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
    uptime: (Color(0xFF3D1030), Color(0xFFA3457F)),
    volt: (Color(0xFF0E3A2C), Color(0xFF34C28F)),
    temp: (Color(0xFF4D1B12), Color(0xFFFF8A5B)),
    speed: (Color(0xFF1E2050), Color(0xFF7383FF)),
    wa: (Color(0xFF13463A), Color(0xFF2FD08F)),
  );

  // NOVA Clean: واجهة فاتحة ببطاقات بيضاء وظلال ناعمة وتدرج بنفسجي-فوشيا.
  // نحافظ على id cobaltIce حتى تبقى اختيارات الأجهزة المحفوظة متوافقة.
  static final cobaltIce = NovaPalette(
    id: NovaThemeId.cobaltIce,
    name: 'NOVA Clean',
    tagline: 'لافندر ناعم وبطاقات بيضاء ولمسات بنفسجية وفوشيا',
    style: NovaStyle(radius: 22, deepBlur: 28, deepAlpha: .09, deepOffset: 10, topSheen: true, pattern: NovaPattern.grid),
    bg: Color(0xFFF2F0FF),
    cardTop: Color(0xFFFFFFFF),
    cardBot: Color(0xFFFFFEFF),
    text: Color(0xFF16122E),
    muted: Color(0xFF8380AE),
    g1: Color(0xFF7C3AED),
    g2: Color(0xFFC026D3),
    g3: Color(0xFFEC4899),
    ok: Color(0xFF10B981),
    err: Color(0xFFF43F5E),
    warn: Color(0xFFF59E0B),
    blue: Color(0xFF22D3EE),
    sky: Color(0xFF67E8F9),
    glowTop: Color(0x267C3AED),
    glowLeft: Color(0x18C026D3),
    glowRight: Color(0x1222D3EE),
    uptime: (Color(0xFF7C3AED), Color(0xFFC026D3)),
    volt: (Color(0xFF059669), Color(0xFF34D399)),
    temp: (Color(0xFFD97706), Color(0xFFFBBF24)),
    speed: (Color(0xFF7C3AED), Color(0xFFEC4899)),
    wa: (Color(0xFF059669), Color(0xFF10B981)),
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
  static const _key = 'nova_theme_id_v1';
  static final NovaThemeController instance = NovaThemeController();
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

Color _contrastForeground(Color background) {
  final whiteContrast = _contrastRatio(Colors.white, background);
  final blackContrast = _contrastRatio(Colors.black, background);
  return whiteContrast >= blackContrast ? Colors.white : Colors.black;
}

double _contrastRatio(Color foreground, Color background) {
  final foregroundLuminance = foreground.computeLuminance();
  final backgroundLuminance = background.computeLuminance();
  final lighter = foregroundLuminance > backgroundLuminance ? foregroundLuminance : backgroundLuminance;
  final darker = foregroundLuminance > backgroundLuminance ? backgroundLuminance : foregroundLuminance;
  return (lighter + 0.05) / (darker + 0.05);
}

ThemeData novaThemeData(NovaPalette p) => ThemeData(
      useMaterial3: true,
      brightness: p.id == NovaThemeId.cobaltIce ? Brightness.light : Brightness.dark,
      scaffoldBackgroundColor: p.bg,
      splashColor: p.g2.withAlpha(0x26),
      highlightColor: p.g2.withAlpha(0x12),
      colorScheme: p.id == NovaThemeId.cobaltIce
          ? ColorScheme.light(
              primary: p.g1,
              onPrimary: _contrastForeground(p.g1),
              secondary: p.g2,
              onSecondary: _contrastForeground(p.g2),
              tertiary: p.blue,
              onTertiary: _contrastForeground(p.blue),
              surface: p.cardTop,
              onSurface: p.text,
              error: p.err,
              onError: Colors.white,
            )
          : ColorScheme.dark(
              primary: p.g1,
              onPrimary: _contrastForeground(p.g1),
              secondary: p.g2,
              onSecondary: _contrastForeground(p.g2),
              tertiary: p.blue,
              onTertiary: _contrastForeground(p.blue),
              surface: p.cardTop,
              onSurface: p.text,
              error: p.err,
              onError: Colors.white,
            ),
      appBarTheme: AppBarTheme(
        backgroundColor: p.bg,
        foregroundColor: p.text,
        elevation: 0,
        centerTitle: false,
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: p.g2,
          foregroundColor: _contrastForeground(p.g2),
          disabledBackgroundColor: p.muted.withAlpha(0x28),
          disabledForegroundColor: p.muted,
          minimumSize: const Size(48, 48),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
          elevation: 0,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: p.g2,
          foregroundColor: _contrastForeground(p.g2),
          disabledBackgroundColor: p.muted.withAlpha(0x28),
          disabledForegroundColor: p.muted,
          minimumSize: const Size(48, 48),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: p.g1,
          disabledForegroundColor: p.muted,
          minimumSize: const Size(48, 48),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          side: BorderSide(color: p.g2.withAlpha(0x80)),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          textStyle: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: p.g1,
          disabledForegroundColor: p.muted,
          minimumSize: const Size(44, 44),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          foregroundColor: p.g1,
          minimumSize: const Size(44, 44),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: p.input,
        labelStyle: TextStyle(color: p.muted),
        hintStyle: TextStyle(color: p.muted.withAlpha(0xCC)),
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: p.g2.withAlpha(0x55)),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: p.muted.withAlpha(0x45)),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: p.g2, width: 1.5),
        ),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: p.g2,
        foregroundColor: _contrastForeground(p.g2),
        elevation: 5,
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: p.g2,
        linearTrackColor: p.g2.withAlpha(0x24),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: p.cardTop,
        contentTextStyle: TextStyle(color: p.text, fontSize: 13),
        behavior: SnackBarBehavior.floating,
      ),
      checkboxTheme: CheckboxThemeData(
        fillColor: MaterialStateProperty.resolveWith(
          (states) => states.contains(MaterialState.selected) ? p.g2 : null,
        ),
        checkColor: MaterialStatePropertyAll(_contrastForeground(p.g2)),
        side: BorderSide(color: p.muted),
      ),
      radioTheme: RadioThemeData(
        fillColor: MaterialStateProperty.resolveWith(
          (states) => states.contains(MaterialState.selected) ? p.g2 : p.muted,
        ),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: MaterialStateProperty.resolveWith(
          (states) => states.contains(MaterialState.selected) ? _contrastForeground(p.g2) : p.muted,
        ),
        trackColor: MaterialStateProperty.resolveWith(
          (states) => states.contains(MaterialState.selected) ? p.g2 : p.muted.withAlpha(0x50),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: p.pill,
        selectedColor: p.g2.withAlpha(0x30),
        disabledColor: p.muted.withAlpha(0x20),
        labelStyle: TextStyle(color: p.text, fontSize: 11.5, fontWeight: FontWeight.w600),
        side: BorderSide(color: p.g2.withAlpha(0x35)),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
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

    // Keep the card surface deterministic on Android GPUs. BackdropFilter on
    // semi-transparent card gradients can produce uneven/half-blurred regions
    // on some devices; the palette gradient already provides the glass-like
    // depth without sampling and blurring the live backdrop.
    final surface = DecoratedBox(
      decoration: BoxDecoration(gradient: goldTint ? p.cardGoldBg : p.cardBg),
      child: content,
    );

    final layers = <Widget>[ClipRRect(borderRadius: inner, child: surface)];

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
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        splashColor: Colors.white.withAlpha(0x28),
        highlightColor: Colors.white.withAlpha(0x0C),
        onTapDown: (_) => setState(() => _down = true),
        onTapCancel: () => setState(() => _down = false),
        onTap: () {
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
      ),
    );
  }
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
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // The default halo is static; only animated palettes need a live ticker.
    final shouldAnimate = NovaThemeScope.of(context).style.pattern != NovaPattern.halo;
    if (shouldAnimate && !_ctrl.isAnimating) {
      _ctrl.repeat();
    } else if (!shouldAnimate && _ctrl.isAnimating) {
      _ctrl
        ..stop()
        ..value = 0;
    }
  }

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
    // Fine, deterministic grain: texture only, never synthetic telemetry.
    final grain = Paint()
      ..color = p.text.withAlpha(5)
      ..strokeWidth = .7;
    final points = <Offset>[
      for (var i = 0; i < 96; i++)
        Offset(((i * 73.37) % 997) / 997 * w, ((i * 137.91) % 991) / 991 * h),
    ];
    canvas.drawPoints(ui.PointMode.points, points, grain);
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
    // Three independently drifting, heavily diffused light fields matching NOVA Final v2.
    final blobs = <(Color, Offset, double)>[
      (const Color(0xFF7C3AED), Offset(.82 + math.sin(t * math.pi * 2) * .08, .08), .34),
      (const Color(0xFFEC4899), Offset(.10, .48 + math.cos(t * math.pi * 2) * .07), .29),
      (const Color(0xFF22D3EE), Offset(.72, .91 + math.sin(t * math.pi * 2 + 1) * .035), .25),
    ];
    for (final blob in blobs) {
      final center = Offset(s.width * blob.$2.dx, s.height * blob.$2.dy);
      final radius = s.width * blob.$3;
      final rect = Rect.fromCircle(center: center, radius: radius);
      c.drawCircle(
        center,
        radius,
        Paint()
          ..shader = RadialGradient(
            colors: [blob.$1.withAlpha(0x55), blob.$1.withAlpha(0x20), blob.$1.withAlpha(0)],
            stops: const [0, .48, 1],
          ).createShader(rect)
          ..maskFilter = const ui.MaskFilter.blur(ui.BlurStyle.normal, 34),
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
Future<void> showNovaThemePicker(BuildContext context, [NovaThemeController? picked]) {
  final controller = picked ?? NovaThemeController.instance;
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    builder: (sheetCtx) => ListenableBuilder(
      listenable: controller,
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
                  selected: t.id == controller.id,
                  onTap: () {
                    controller.select(t.id);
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

/// توافق مع الشاشات التي ما زالت تستدعي NovaProCard: تعيد NovaCard الجديدة.
Widget NovaProCard({
  Key? key,
  required Widget child,
  double? radius,
  EdgeInsetsGeometry padding = const EdgeInsets.all(14),
  bool goldTint = false,
  Color? accentStripe,
  VoidCallback? onTap,
}) =>
    NovaCard(
      key: key,
      radius: radius,
      padding: padding,
      goldTint: goldTint,
      accentStripe: accentStripe,
      onTap: onTap,
      child: child,
    );
