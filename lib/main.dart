import 'package:flutter/material.dart';
import 'core/storage/nova_db.dart';
import 'core/theme/nova_theme.dart';
import 'features/auth/login_screen.dart';
Future<void> main() async { WidgetsFlutterBinding.ensureInitialized(); await NovaDb.instance.database; runApp(const NovaApp()); }
class NovaApp extends StatelessWidget { const NovaApp({super.key}); @override Widget build(BuildContext context) => MaterialApp(debugShowCheckedModeBanner:false,title:'NOVA ISP',theme:NovaTheme.dark,home:const Directionality(textDirection:TextDirection.rtl,child:LoginScreen())); }
