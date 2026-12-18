import 'dart:ui' show FontFeature;
import 'package:flutter/material.dart';

/// ============================================================================
/// NOVA LUXURY GLOBAL THEME (lib/core/theme/nova_theme.dart)
/// Matches "نوڨا — معاينة التطبيق" palette & typography:
/// - Primary font: Outfit (sleek numerals & Latin) -> Fallback: IBMPlexSansArabic
/// - Obsidian Matte (#07080C) + Liquid Champagne Gold (#F6E4B0 -> #D4AF6A -> #9A7428)
/// - 1px diagonal hairline gold borders on all NovaCard / NovaIconButton surfaces
/// - 100% backward-compatible with all screens & proof_card_sheet.dart
/// ============================================================================

class NovaColors {
  static const Color bg = Color(0xFF07080C);
  static const Color bgDeep = Color(0xFF050609);
  static const Color surface = Color(0xFF14161D);
  static const Color surface2 = Color(0xFF12141B);
  static const Color surfaceInput = Color(0xFF0D0F15);
  static const Color border = Color(0x24F6E4B0);
  static const Color borderStrong = Color(0x4DF6E4B0);
  static const Color borderGold = Color(0x78D4AF6A);

  static const Color text = Color(0xFFF4EFE4);
  static const Color textSub = Color(0xFFD5CFC2);
  static const Color muted = Color(0xFF8E8A7E);
  static const Color dim = Color(0xFF6B675E);

  static const Color goldLight = Color(0xFFF6E4B0);
  static const Color gold = Color(0xFFD4AF6A);
  static const Color goldDark = Color(0xFF9A7428);
  static const Color goldTextDark = Color(0xFF241A06);
  static const Color goldBg = Color(0x1FF6E4B0);

  // Four core subscriber colors
  static const Color online = Color(0xFF3FBF8A);
  static const Color onlineBg = Color(0x243FBF8A);
  static const Color offline = Color(0xFFEF6A5A);
  static const Color offlineBg = Color(0x24EF6A5A);
  static const Color fresh = Color(0xFFFACC15);
  static const Color freshBg = Color(0x24FACC15);
  static const Color disabled = Color(0xFF7B7A76);
  static const Color disabledBg = Color(0x267B7A76);

  static const Color sky = Color(0xFF7AA2FF);
  static const Color skyBg = Color(0x225B8CFF);
  static const Color warn = Color(0xFFE8A64B);
  static const Color warnBg = Color(0x24E8A64B);

  static const LinearGradient goldGradient = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [goldLight, gold, goldDark],
    stops: [0.0, 0.55, 1.0],
  );

  static const LinearGradient hairlineGradient = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [Color(0x99F6E4B0), Color(0x0DFFFFFF), Color(0x52D4AF6A)],
    stops: [0.0, 0.38, 1.0],
  );

  static const LinearGradient okGradient = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [Color(0xFF3FBF8A), Color(0xFF168258)],
  );

  static const LinearGradient dangerGradient = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [Color(0xFFEF6A5A), Color(0xFFB43B2E)],
  );

  static const LinearGradient cardGradient = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [Color(0xFF14161D), Color(0xFF0A0B10)],
  );

  static const LinearGradient heroGradient = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [Color(0xFF1E1B14), Color(0xFF101219), Color(0xFF07080C)],
  );
}

class NovaTheme {
  static ThemeData build() {
    const scheme = ColorScheme.dark(
      primary: NovaColors.gold,
      onPrimary: NovaColors.goldTextDark,
      secondary: NovaColors.sky,
      onSecondary: Colors.white,
      surface: NovaColors.surface,
      onSurface: NovaColors.text,
      error: NovaColors.offline,
      onError: Colors.white,
    );

    // Matches CSS: font-family: 'Outfit', 'IBM Plex Sans Arabic', system-ui, sans-serif
    // Outfit renders crisp thin Latin/digits, automatically falling back to IBMPlexSansArabic for all Arabic text.
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      fontFamily: 'Outfit',
      fontFamilyFallback: const ['IBMPlexSansArabic'],
      colorScheme: scheme,
      scaffoldBackgroundColor: NovaColors.bg,
      splashColor: const Color(0x26F6E4B0),
      highlightColor: const Color(0x14F6E4B0),
      dividerColor: const Color(0x14FFFFFF),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: NovaColors.surfaceInput,
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
        hintStyle: const TextStyle(color: NovaColors.muted, fontSize: 13.5),
        labelStyle: const TextStyle(color: NovaColors.muted, fontSize: 13, fontWeight: FontWeight.w500),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(15),
          borderSide: const BorderSide(color: Color(0x29F6E4B0), width: 1),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(15),
          borderSide: const BorderSide(color: NovaColors.gold, width: 1.4),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(15),
          borderSide: const BorderSide(color: NovaColors.offline, width: 1.4),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: const Color(0xFF171922),
        contentTextStyle: const TextStyle(
          color: NovaColors.goldLight,
          fontWeight: FontWeight.w600,
          fontSize: 13,
          fontFamily: 'Outfit',
          fontFamilyFallback: ['IBMPlexSansArabic'],
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(30),
          side: const BorderSide(color: Color(0x55D4AF6A)),
        ),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }
}

class NovaScaffoldBg extends StatelessWidget {
  final Widget child;
  const NovaScaffoldBg({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      color: NovaColors.bg,
      child: Stack(
        fit: StackFit.expand,
        children: [
          const Positioned.fill(
            child: IgnorePointer(child: CustomPaint(painter: _NovaAmbientPainter())),
          ),
          child,
        ],
      ),
    );
  }
}

class _NovaAmbientPainter extends CustomPainter {
  const _NovaAmbientPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final top = Paint()
      ..shader = const RadialGradient(
        center: Alignment(0, -1.05),
        radius: 0.95,
        colors: [Color(0x38D4AF6A), Color(0x00D4AF6A)],
      ).createShader(Rect.fromLTWH(0, 0, size.width, size.height * 0.55));
    canvas.drawRect(Rect.fromLTWH(0, 0, size.width, size.height * 0.55), top);

    final left = Paint()
      ..shader = const RadialGradient(
        center: Alignment(-1.0, 0.0),
        radius: 0.78,
        colors: [Color(0x1F9A7428), Color(0x009A7428)],
      ).createShader(Rect.fromLTWH(0, size.height * 0.15, size.width, size.height * 0.55));
    canvas.drawRect(Rect.fromLTWH(0, size.height * 0.15, size.width, size.height * 0.55), left);

    final right = Paint()
      ..shader = const RadialGradient(
        center: Alignment(1.0, 0.5),
        radius: 0.8,
        colors: [Color(0x1A5B8CFF), Color(0x005B8CFF)],
      ).createShader(Rect.fromLTWH(0, size.height * 0.45, size.width, size.height * 0.55));
    canvas.drawRect(Rect.fromLTWH(0, size.height * 0.45, size.width, size.height * 0.55), right);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class LtrText extends StatelessWidget {
  final String text;
  final TextStyle? style;
  final TextAlign? textAlign;
  final int? maxLines;
  final TextOverflow? overflow;

  const LtrText(
    this.text, {
    super.key,
    this.style,
    this.textAlign,
    this.maxLines,
    this.overflow,
  });

  @override
  Widget build(BuildContext context) {
    final base = style ?? const TextStyle();
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Text(
        text,
        textAlign: textAlign,
        maxLines: maxLines,
        overflow: overflow,
        style: base.copyWith(
          fontFamily: base.fontFamily ?? 'Outfit',
          fontFamilyFallback: const ['IBMPlexSansArabic'],
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
  }
}

class NovaCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color? borderColor;
  final Color? accentStripe;
  final Gradient? gradient;
  final VoidCallback? onTap;
  final double radius;

  const NovaCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(14),
    this.borderColor,
    this.accentStripe,
    this.gradient,
    this.onTap,
    this.radius = 22,
  });

  @override
  Widget build(BuildContext context) {
    final innerRadius = (radius - 1).clamp(4.0, 40.0);
    final body = accentStripe == null
        ? Padding(padding: padding, child: child)
        : Stack(
            fit: StackFit.passthrough,
            children: [
              Padding(
                padding: padding.add(const EdgeInsets.only(right: 6)),
                child: child,
              ),
              Positioned(
                top: 12,
                bottom: 12,
                right: 0,
                width: 4,
                child: Container(
                  decoration: BoxDecoration(
                    color: accentStripe,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
            ],
          );

    final core = Container(
      decoration: BoxDecoration(
        gradient: borderColor == null ? NovaColors.hairlineGradient : null,
        color: borderColor,
        borderRadius: BorderRadius.circular(radius),
        boxShadow: const [
          BoxShadow(
            color: Color(0x99000000),
            blurRadius: 24,
            spreadRadius: -10,
            offset: Offset(0, 14),
          ),
        ],
      ),
      padding: const EdgeInsets.all(1.0),
      child: Container(
        decoration: BoxDecoration(
          gradient: gradient ?? NovaColors.cardGradient,
          borderRadius: BorderRadius.circular(innerRadius),
        ),
        clipBehavior: Clip.antiAlias,
        child: body,
      ),
    );

    if (onTap == null) return core;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(radius),
        child: core,
      ),
    );
  }
}

class NovaGoldButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final bool loading;
  final Gradient? gradient;
  final Color textColor;
  final double height;

  const NovaGoldButton({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.loading = false,
    this.gradient,
    this.textColor = NovaColors.goldTextDark,
    this.height = 48,
  });

  @override
  Widget build(BuildContext context) {
    final disabled = onPressed == null || loading;
    return Opacity(
      opacity: disabled ? 0.5 : 1.0,
      child: Container(
        height: height,
        decoration: BoxDecoration(
          gradient: gradient ?? NovaColors.goldGradient,
          borderRadius: BorderRadius.circular(16),
          boxShadow: const [
            BoxShadow(
              color: Color(0x40D4AF6A),
              blurRadius: 18,
              offset: Offset(0, 7),
            ),
          ],
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: disabled ? null : onPressed,
            borderRadius: BorderRadius.circular(16),
            child: Center(
              child: loading
                  ? SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.3,
                        valueColor: AlwaysStoppedAnimation<Color>(textColor),
                      ),
                    )
                  : Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: LayoutBuilder(
                        builder: (_, constraints) {
                          final txt = Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: textColor,
                              fontSize: 14.5,
                              fontWeight: FontWeight.w700,
                            ),
                          );
                          return Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (icon != null) ...[
                                Icon(icon, size: 19, color: textColor),
                                const SizedBox(width: 8),
                              ],
                              if (constraints.hasBoundedWidth) Flexible(child: txt) else txt,
                            ],
                          );
                        },
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

class NovaGhostButton extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final Color? color;
  final Color? borderColor;
  final double height;

  const NovaGhostButton({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.color,
    this.borderColor,
    this.height = 46,
  });

  @override
  Widget build(BuildContext context) {
    final fg = color ?? NovaColors.goldLight;
    return Container(
      height: height,
      decoration: BoxDecoration(
        color: NovaColors.surface2,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: borderColor ?? const Color(0x33F6E4B0), width: 1),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(16),
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: LayoutBuilder(
                builder: (_, constraints) {
                  final txt = Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: fg,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                    ),
                  );
                  return Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (icon != null) ...[
                        Icon(icon, size: 18, color: fg),
                        const SizedBox(width: 7),
                      ],
                      if (constraints.hasBoundedWidth) Flexible(child: txt) else txt,
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class NovaIconButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback? onTap;
  final Color? color;
  final bool gold;
  final String? tooltip;

  const NovaIconButton({
    super.key,
    required this.icon,
    this.onTap,
    this.color,
    this.gold = false,
    this.tooltip,
  });

  @override
  Widget build(BuildContext context) {
    final Widget box = gold
        ? Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              gradient: NovaColors.goldGradient,
              borderRadius: BorderRadius.circular(13),
              boxShadow: const [
                BoxShadow(color: Color(0x66D4AF6A), blurRadius: 16, spreadRadius: -4, offset: Offset(0, 5)),
              ],
            ),
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: onTap,
                borderRadius: BorderRadius.circular(13),
                child: Icon(icon, size: 20, color: NovaColors.goldTextDark),
              ),
            ),
          )
        : Container(
            width: 40,
            height: 40,
            padding: const EdgeInsets.all(1),
            decoration: BoxDecoration(
              gradient: NovaColors.hairlineGradient,
              borderRadius: BorderRadius.circular(13),
            ),
            child: Container(
              decoration: BoxDecoration(
                gradient: NovaColors.cardGradient,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: onTap,
                  borderRadius: BorderRadius.circular(12),
                  child: Icon(icon, size: 19, color: color ?? NovaColors.gold),
                ),
              ),
            ),
          );
    if (tooltip != null) return Tooltip(message: tooltip!, child: box);
    return box;
  }
}

class NovaTag extends StatelessWidget {
  final String text;
  final Color color;
  final Color bgColor;
  final IconData? icon;
  final bool ltr;

  const NovaTag({
    super.key,
    required this.text,
    this.color = NovaColors.goldLight,
    this.bgColor = const Color(0x1AF6E4B0),
    this.icon,
    this.ltr = false,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3.5),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(99),
      ),
      child: LayoutBuilder(
        builder: (_, constraints) {
          final Widget txt = ltr
              ? LtrText(
                  text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: color, fontSize: 11.5, fontWeight: FontWeight.w600),
                )
              : Text(
                  text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: color, fontSize: 11.5, fontWeight: FontWeight.w600),
                );
          return Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 12.5, color: color),
                const SizedBox(width: 4),
              ],
              if (constraints.hasBoundedWidth) Flexible(child: txt) else txt,
            ],
          );
        },
      ),
    );
  }
}

void showNovaToast(BuildContext context, String msg, {bool error = false}) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).hideCurrentSnackBar();
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Row(
        children: [
          Icon(
            error ? Icons.warning_amber_rounded : Icons.check_circle_outline_rounded,
            color: error ? NovaColors.offline : NovaColors.goldLight,
            size: 19,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              msg,
              style: TextStyle(
                color: error ? const Color(0xFFFCA5A5) : NovaColors.goldLight,
                fontWeight: FontWeight.w600,
                fontSize: 13.5,
              ),
            ),
          ),
        ],
      ),
      backgroundColor: error ? const Color(0xFF281214) : const Color(0xFF171922),
      duration: const Duration(milliseconds: 2500),
    ),
  );
}
