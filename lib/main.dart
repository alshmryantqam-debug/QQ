import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'core/theme/nova_theme.dart';
import 'features/auth/login_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();

  // Luxury Arabic fallback instead of Flutter's blank gray ErrorWidget in release builds
  ErrorWidget.builder = (FlutterErrorDetails details) {
    return Container(
      margin: const EdgeInsets.all(16),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFF14161D),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: NovaColors.offline, width: 1.4),
      ),
      child: Directionality(
        textDirection: TextDirection.rtl,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'تنبيه تقني في الواجهة',
                style: TextStyle(color: NovaColors.offline, fontSize: 15, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              Directionality(
                textDirection: TextDirection.ltr,
                child: Text(
                  details.exceptionAsString(),
                  style: const TextStyle(color: NovaColors.textSub, fontSize: 12),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  };

  SystemChrome.setPreferredOrientations(const [
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ]);

  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      systemNavigationBarColor: NovaColors.bg,
      systemNavigationBarDividerColor: Colors.transparent,
      systemNavigationBarIconBrightness: Brightness.light,
    ),
  );

  runApp(const NovaIspApp());
}

class _NovaScrollBehavior extends MaterialScrollBehavior {
  const _NovaScrollBehavior();

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) {
    return const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics());
  }
}

class NovaIspApp extends StatelessWidget {
  const NovaIspApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Nova',
      debugShowCheckedModeBanner: false,
      theme: NovaTheme.build(),
      scrollBehavior: const _NovaScrollBehavior(),
      builder: (context, child) {
        return Directionality(
          textDirection: TextDirection.rtl,
          child: child ?? const SizedBox.shrink(),
        );
      },
      home: const LoginScreen(),
    );
  }
}
