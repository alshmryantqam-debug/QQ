import 'package:flutter/material.dart';
import 'core/storage/nova_db.dart';
import 'core/theme/nova_theme.dart';
import 'features/auth/login_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await NovaDb.instance.database;
  runApp(const NovaApp());
}

class NovaApp extends StatelessWidget {
  const NovaApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    title: 'NOVA ISP',
    locale: const Locale('ar'),
    supportedLocales: const [Locale('ar')],
    theme: NovaTheme.dark,
    builder: (context, child) => SafeArea(
      minimum: const EdgeInsets.only(bottom: 24),
      child: Directionality(textDirection: TextDirection.rtl, child: child ?? const SizedBox.shrink()),
    ),
    home: const LoginScreen(),
  );
}
