import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'core/theme/nova_theme.dart';
import 'core/theme/nova_theme_pro.dart';
import 'features/auth/login_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();

  // Luxury Arabic fallback instead of Flutter's blank gray ErrorWidget in release builds
  ErrorWidget.builder = (FlutterErrorDetails details) {
    return Container(
      margin: const EdgeInsets.all(16),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFF15102A),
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
      systemNavigationBarColor: const Color(0xFF09061A),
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

class NovaIspApp extends StatefulWidget {
  const NovaIspApp({super.key});

  @override
  State<NovaIspApp> createState() => _NovaIspAppState();
}

class _NovaIspAppState extends State<NovaIspApp> {
  final NovaThemeController _themeCtrl = NovaThemeController.instance;

  @override
  void initState() {
    super.initState();
    _themeCtrl.load();
  }

  @override
  Widget build(BuildContext context) {
    return NovaThemeScope(
      controller: _themeCtrl,
      child: ListenableBuilder(
        listenable: _themeCtrl,
        builder: (context, _) {
          return MaterialApp(
            title: 'Nova',
            debugShowCheckedModeBanner: false,
            theme: novaThemeData(_themeCtrl.palette),
            scrollBehavior: const _NovaScrollBehavior(),
            builder: (context, child) {
              final lightChrome = _themeCtrl.palette.id == NovaThemeId.cobaltIce;
              return AnnotatedRegion<SystemUiOverlayStyle>(
                value: SystemUiOverlayStyle(
                  statusBarColor: Colors.transparent,
                  statusBarIconBrightness: lightChrome ? Brightness.dark : Brightness.light,
                  systemNavigationBarColor: _themeCtrl.palette.bg,
                  systemNavigationBarDividerColor: Colors.transparent,
                  systemNavigationBarIconBrightness: lightChrome ? Brightness.dark : Brightness.light,
                ),
                child: Directionality(
                  textDirection: TextDirection.rtl,
                  child: child ?? const SizedBox.shrink(),
                ),
              );
            },
            home: const LoginScreen(),
          );
        },
      ),
    );
  }
}
