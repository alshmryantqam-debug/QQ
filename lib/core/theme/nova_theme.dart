import 'dart:ui' show FontFeature;
import 'package:flutter/material.dart';

class NovaColors {
  static const Color bg = Color(0xFF05070C);
  static const Color bgDeep = Color(0xFF030509);
  static const Color surface = Color(0xFF0D111B);
  static const Color surface2 = Color(0xFF121826);
  static const Color surfaceInput = Color(0xFF080C15);
  static const Color border = Color(0x12FFFFFF);
  static const Color borderStrong = Color(0x33FFFFFF);
  static const Color borderGold = Color(0x66D4AF37);

  static const Color text = Color(0xFFF8FAFC);
  static const Color textSub = Color(0xFFCBD5E1);
  static const Color muted = Color(0xFF94A3B8);
  static const Color dim = Color(0xFF64748B);

  static const Color goldLight = Color(0xFFF3D677);
  static const Color gold = Color(0xFFD4AF37);
  static const Color goldDark = Color(0xFFA67F1B);
  static const Color goldBg = Color(0x24D4AF37);

  // Four core subscriber colors
  static const Color online = Color(0xFF22C55E);
  static const Color onlineBg = Color(0x2422C55E);
  static const Color offline = Color(0xFFEF4444);
  static const Color offlineBg = Color(0x26EF4444);
  static const Color fresh = Color(0xFFFACC15);
  static const Color freshBg = Color(0x24FACC15);
  static const Color disabled = Color(0xFF64748B);
  static const Color disabledBg = Color(0x2664748B);

  static const Color sky = Color(0xFF38BDF8);
  static const Color skyBg = Color(0x2438BDF8);
  static const Color warn = Color(0xFFF59E0B);
  static const Color warnBg = Color(0x24F59E0B);

  static const LinearGradient goldGradient = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [goldLight, gold, goldDark],
  );

  static const LinearGradient okGradient = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [Color(0xFF34D399), Color(0xFF16A34A)],
  );

  static const LinearGradient dangerGradient = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [Color(0xFFEF4444), Color(0xFFB91C1C)],
  );

  static const LinearGradient cardGradient = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [Color(0xFF121826), Color(0xFF0D111B)],
  );

  static const LinearGradient heroGradient = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [Color(0xFF1A2233), Color(0xFF0D111B), Color(0xFF14110B)],
  );
}

class NovaTheme {
  static ThemeData build() {
    const scheme = ColorScheme.dark(
      primary: NovaColors.gold,
      onPrimary: Color(0xFF090C12),
      secondary: NovaColors.sky,
      onSecondary: Color(0xFF05131E),
      surface: NovaColors.surface,
      onSurface: NovaColors.text,
      error: NovaColors.offline,
      onError: Colors.white,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: scheme,
      scaffoldBackgroundColor: NovaColors.bg,
      splashColor: Color(0x22D4AF37),
      highlightColor: Color(0x14D4AF37),
      dividerColor: NovaColors.border,
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.transparent,
        foregroundColor: NovaColors.text,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
          color: NovaColors.text,
          fontSize: 18,
          fontWeight: FontWeight.w900,
        ),
      ),
      bottomNavigationBarTheme: const BottomNavigationBarThemeData(
        backgroundColor: Color(0xF205070C),
        selectedItemColor: NovaColors.goldLight,
        unselectedItemColor: NovaColors.muted,
        selectedLabelStyle: TextStyle(fontSize: 11, fontWeight: FontWeight.w900),
        unselectedLabelStyle: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700),
        type: BottomNavigationBarType.fixed,
        elevation: 0,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: const Color(0xF205070C),
        indicatorColor: NovaColors.goldBg,
        elevation: 0,
        height: 66,
        labelTextStyle: WidgetStateProperty.resolveWith((states) => TextStyle(
          color: states.contains(WidgetState.selected) ? NovaColors.goldLight : NovaColors.muted,
          fontSize: 11,
          fontWeight: FontWeight.w800,
        )),
        iconTheme: WidgetStateProperty.resolveWith((states) => IconThemeData(
          color: states.contains(WidgetState.selected) ? NovaColors.goldLight : NovaColors.muted,
        )),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: NovaColors.surface,
        modalBackgroundColor: NovaColors.surface,
        surfaceTintColor: Colors.transparent,
        showDragHandle: true,
        dragHandleColor: NovaColors.dim,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: NovaColors.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        titleTextStyle: const TextStyle(color: NovaColors.text, fontSize: 18, fontWeight: FontWeight.w900),
        contentTextStyle: const TextStyle(color: NovaColors.textSub, fontSize: 14),
      ),
      progressIndicatorTheme: const ProgressIndicatorThemeData(
        color: NovaColors.goldLight,
        linearTrackColor: Color(0x24D4AF37),
        circularTrackColor: Color(0x24D4AF37),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: NovaColors.surfaceInput,
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        hintStyle: const TextStyle(color: Color(0xFF526078), fontSize: 13.5),
        labelStyle: const TextStyle(color: NovaColors.textSub, fontSize: 13, fontWeight: FontWeight.w700),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: Color(0x26FFFFFF), width: 1),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: NovaColors.gold, width: 1.6),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: NovaColors.offline, width: 1.4),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: NovaColors.surface2,
        contentTextStyle: const TextStyle(color: NovaColors.text, fontWeight: FontWeight.w700, fontSize: 13),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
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
      decoration: const BoxDecoration(
        color: NovaColors.bg,
        gradient: RadialGradient(
          center: Alignment(0, -1.1),
          radius: 1.05,
          colors: [
            Color(0x1AD4AF37),
            Color(0x0A1E293B),
            NovaColors.bg,
          ],
          stops: [0.0, 0.35, 0.85],
        ),
      ),
      child: child,
    );
  }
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
    this.radius = 18,
  });

  @override
  Widget build(BuildContext context) {
    final inner = Container(
      decoration: BoxDecoration(
        gradient: gradient ?? NovaColors.cardGradient,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: borderColor ?? NovaColors.border, width: 1),
        boxShadow: const [
          BoxShadow(
            color: Color(0x66000000),
            blurRadius: 20,
            offset: Offset(0, 8),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          if (accentStripe != null)
            Positioned(
              top: 0,
              bottom: 0,
              right: 0,
              width: 4,
              child: Container(color: accentStripe),
            ),
          Padding(
            padding: accentStripe != null
                ? padding.add(const EdgeInsets.only(right: 6))
                : padding,
            child: child,
          ),
        ],
      ),
    );

    if (onTap == null) return inner;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(radius),
        child: inner,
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
    this.textColor = const Color(0xFF090C12),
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
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Color(0x55FFFFFF), width: 0.8),
          boxShadow: const [
            BoxShadow(
              color: Color(0x38D4AF37),
              blurRadius: 16,
              offset: Offset(0, 6),
            ),
          ],
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: disabled ? null : onPressed,
            borderRadius: BorderRadius.circular(14),
            child: Center(
              child: loading
                  ? SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.4,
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
                              fontWeight: FontWeight.w900,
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
    final fg = color ?? NovaColors.text;
    return Container(
      height: height,
      decoration: BoxDecoration(
        color: Color(0xFF141B2B),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: borderColor ?? NovaColors.borderStrong, width: 1),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(14),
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
                      fontWeight: FontWeight.w800,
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
    final box = Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        gradient: gold ? NovaColors.goldGradient : null,
        color: gold ? null : Color(0xFF141B2B),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: gold ? NovaColors.goldLight : NovaColors.borderStrong,
          width: 1,
        ),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(12),
          child: Icon(
            icon,
            size: 20,
            color: gold ? const Color(0xFF090C12) : (color ?? NovaColors.text),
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
    this.color = NovaColors.textSub,
    this.bgColor = const Color(0x14FFFFFF),
    this.icon,
    this.ltr = false,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withAlpha(80), width: 0.9),
      ),
      child: LayoutBuilder(
        builder: (_, constraints) {
          final Widget txt = ltr
              ? LtrText(
                  text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: color, fontSize: 11.5, fontWeight: FontWeight.w800),
                )
              : Text(
                  text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: color, fontSize: 11.5, fontWeight: FontWeight.w800),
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
            error ? Icons.error_outline_rounded : Icons.check_circle_outline_rounded,
            color: error ? Color(0xFFFCA5A5) : Color(0xFF86EFAC),
            size: 20,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              msg,
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 13),
            ),
          ),
        ],
      ),
      backgroundColor: error ? const Color(0xFF7F1D1D) : const Color(0xFF14532D),
      duration: const Duration(milliseconds: 2600),
    ),
  );
}
