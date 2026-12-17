import 'package:flutter/material.dart';
import 'dart:async';
import 'package:flutter/services.dart';
import 'core/theme/nova_theme.dart';
import 'features/auth/login_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();

  // Never show Flutter's blank gray ErrorWidget in release mode!
  ErrorWidget.builder = (FlutterErrorDetails details) {
    return Container(
      margin: const EdgeInsets.all(16),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFF1A0D10),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: NovaColors.offline, width: 1.5),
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
                style: TextStyle(color: Color(0xFFFCA5A5), fontSize: 15, fontWeight: FontWeight.w900),
              ),
              const SizedBox(height: 8),
              Directionality(
                textDirection: TextDirection.ltr,
                child: Text(
                  details.exceptionAsString(),
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  };

  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      systemNavigationBarColor: NovaColors.bg,
      systemNavigationBarIconBrightness: Brightness.light,
    ),
  );

  runApp(const NovaIspApp());
  unawaited(MethodChannel('nova/display').invokeMethod<double>('requestHighRefreshRate').catchError((_) => 0.0));
}

class NovaIspApp extends StatelessWidget {
  const NovaIspApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'NOVA ISP',
      debugShowCheckedModeBanner: false,
      theme: NovaTheme.build(),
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
