import 'package:flutter/material.dart';

class NovaTheme {
  static const bg = Color(0xFF05070C);
  static const panel = Color(0xFF111827);
  static const gold = Color(0xFFD4AF37);
  static const light = Color(0xFFF5DA82);
  static const darkGold = Color(0xFFA67F1B);
  static const online = Color(0xFF22C55E);
  static const offline = Color(0xFFEF4444);
  static const fresh = Color(0xFFFACC15);
  static const disabled = Color(0xFF64748B);
  static const cyan = Color(0xFF38BDF8);
  static const goldGradient = LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
    colors: [Color(0xFFFFE9A3), gold, Color(0xFF8B6818)]);
  static const panelGradient = LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
    colors: [Color(0xFF19243A), Color(0xFF0A0E18)]);

  static ThemeData get dark => ThemeData(
    brightness: Brightness.dark,
    scaffoldBackgroundColor: bg,
    colorScheme: const ColorScheme.dark(primary: gold, secondary: light, surface: panel, error: offline),
    useMaterial3: true,
    appBarTheme: const AppBarTheme(backgroundColor: bg, foregroundColor: light, elevation: 0),
    cardTheme: CardThemeData(color: panel, elevation: 0,
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20),
        side: const BorderSide(color: Color(0x2ED4AF37)))),
    inputDecorationTheme: InputDecorationTheme(
      filled: true, fillColor: const Color(0xFF0B0F19),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(16),
        borderSide: const BorderSide(color: Color(0x44D4AF37))),
      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(16),
        borderSide: const BorderSide(color: Color(0x334D5A70))),
      focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(16),
        borderSide: const BorderSide(color: gold, width: 1.4))),
    elevatedButtonTheme: ElevatedButtonThemeData(style: ElevatedButton.styleFrom(
      backgroundColor: gold, foregroundColor: const Color(0xFF090C12),
      textStyle: const TextStyle(fontWeight: FontWeight.w800), padding: const EdgeInsets.all(16),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)))),
    chipTheme: ChipThemeData(backgroundColor: panel, selectedColor: const Color(0x553D3217),
      side: const BorderSide(color: Color(0x334D5A70)),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      labelStyle: const TextStyle(color: Colors.white70)),
    dividerColor: const Color(0x223D4A60),
  );
}
