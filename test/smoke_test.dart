import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nova_isp/core/storage/router_store.dart';
import 'package:nova_isp/core/theme/nova_theme.dart';
import 'package:nova_isp/core/theme/nova_theme_pro.dart';
import 'package:nova_isp/core/utils/router_parsers.dart';
import 'package:nova_isp/features/auth/login_screen.dart';
import 'package:nova_isp/features/billing/billing_screen.dart';
import 'package:nova_isp/features/broadcast/broadcast_devices_screen.dart';
import 'package:nova_isp/features/dashboard/home_screen.dart';
import 'package:nova_isp/features/hotspot/hotspot_screen.dart';
import 'package:nova_isp/features/pppoe/pppoe_screen.dart';
import 'package:nova_isp/features/towers/towers_screen.dart';

Widget _wrap(Widget home) => MaterialApp(
      theme: NovaTheme.build(),
      builder: (_, child) => Directionality(textDirection: TextDirection.rtl, child: child!),
      home: home,
    );

void _setPhoneViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(1080, 2340);
  tester.view.devicePixelRatio = 2.5;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

double _contrastRatio(Color foreground, Color background) {
  final foregroundLuminance = foreground.computeLuminance();
  final backgroundLuminance = background.computeLuminance();
  final lighter = foregroundLuminance > backgroundLuminance ? foregroundLuminance : backgroundLuminance;
  final darker = foregroundLuminance > backgroundLuminance ? backgroundLuminance : foregroundLuminance;
  return (lighter + 0.05) / (darker + 0.05);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('Router parsers handle MikroTik script tails and v7 ping units', () {
    final c = parseRouterComment('زهير 10\$ 2026-06-15;0;19:34:01 #tower=موحسن');
    expect(c.fullName, 'زهير');
    expect(c.price, '10');
    expect(c.expiry, '2026-06-15');
    expect(c.scriptTail, ';0;19:34:01');
    expect(c.tower, 'موحسن');

    final c2 = parseRouterComment(';03:33:10 \$');
    expect(c2.fullName, '');

    expect(parsePingMs('850us')!, closeTo(0.85, 0.01));
    expect(parsePingMs('1ms250us')!, closeTo(1.25, 0.01));
    expect(parsePingMs('14ms')!, closeTo(14.0, 0.01));
  });

  test('all Nova theme accent controls meet WCAG AA contrast', () {
    for (final palette in NovaPalettes.all) {
      final theme = novaThemeData(palette);
      expect(
        _contrastRatio(theme.colorScheme.onPrimary, palette.g1),
        greaterThanOrEqualTo(4.5),
        reason: '${palette.name}: primary text contrast',
      );
      expect(
        _contrastRatio(theme.colorScheme.onSecondary, palette.g2),
        greaterThanOrEqualTo(4.5),
        reason: '${palette.name}: secondary text contrast',
      );
      expect(
        _contrastRatio(theme.colorScheme.onTertiary, palette.blue),
        greaterThanOrEqualTo(4.5),
        reason: '${palette.name}: tertiary text contrast',
      );

      final buttonForeground = theme.filledButtonTheme.style!.foregroundColor!.resolve({});
      expect(
        _contrastRatio(buttonForeground!, palette.g2),
        greaterThanOrEqualTo(4.5),
        reason: '${palette.name}: filled button text contrast',
      );
      expect(
        _contrastRatio(theme.floatingActionButtonTheme.foregroundColor!, palette.g2),
        greaterThanOrEqualTo(4.5),
        reason: '${palette.name}: floating action button text contrast',
      );
    }
  });

  testWidgets('Obsidian Gold backdrop settles without a perpetual animation', (tester) async {
    final controller = NovaThemeController();
    await controller.load();

    await tester.pumpWidget(
      NovaThemeScope(
        controller: controller,
        child: const Directionality(
          textDirection: TextDirection.rtl,
          child: NovaBackdrop(child: SizedBox.expand()),
        ),
      ),
    );
    await tester.pumpAndSettle(
      const Duration(milliseconds: 16),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 1),
    );

    expect(tester.takeException(), isNull);
  });

  test('fresh install defaults to Obsidian Gold', () async {
    final controller = NovaThemeController();
    await controller.load();
    expect(controller.id, NovaThemeId.obsidianGold);
  });

  testWidgets('HomeScreen exposes the essential network tools in one service grid', (tester) async {
    _setPhoneViewport(tester);
    await tester.pumpWidget(_wrap(const HomeScreen(
      routerProfile: RouterProfile(id: '1', label: 'CCR2116', host: '10.0.0.1', username: 'admin', password: ''),
      enableLivePolling: false,
    )));
    await tester.pump();

    expect(find.text('طبيب الشبكة'), findsOneWidget);
    expect(find.text('الصحون وقطع البث'), findsOneWidget);
    expect(find.text('الأبراج'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('LoginScreen renders cleanly', (tester) async {
    _setPhoneViewport(tester);
    await tester.pumpWidget(_wrap(const LoginScreen(autoConnect: false)));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('HomeScreen renders cleanly', (tester) async {
    _setPhoneViewport(tester);
    await tester.pumpWidget(_wrap(const HomeScreen(
      routerProfile: RouterProfile(id: '1', label: 'CCR2116', host: '10.0.0.1', username: 'admin', password: ''),
      enableLivePolling: false,
    )));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('PppoeScreen renders cleanly', (tester) async {
    _setPhoneViewport(tester);
    await tester.pumpWidget(_wrap(const PppoeScreen(enableLivePolling: false)));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('BroadcastDevicesScreen renders its three simple work areas', (tester) async {
    _setPhoneViewport(tester);
    await tester.pumpWidget(_wrap(const BroadcastDevicesScreen(autoLoad: false)));
    await tester.pump();

    expect(find.text('الصحون وقطع البث'), findsOneWidget);
    expect(find.text('لم يُكتشف أي جهاز بعد'), findsOneWidget);

    await tester.tap(find.text('المنافذ'));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('لا توجد منافذ فيزيائية مقروءة'), findsOneWidget);

    await tester.tap(find.text('اكتشاف أجهزة'));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('مسح نطاق IP مباشر من الراوتر (Subnet Hunter)'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('TowersScreen renders cleanly', (tester) async {
    _setPhoneViewport(tester);
    await tester.pumpWidget(_wrap(const TowersScreen(autoLoad: false)));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('BillingScreen renders cleanly', (tester) async {
    _setPhoneViewport(tester);
    await tester.pumpWidget(_wrap(const BillingScreen(autoLoad: false)));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('HotspotScreen renders cleanly', (tester) async {
    _setPhoneViewport(tester);
    await tester.pumpWidget(_wrap(const HotspotScreen(autoLoad: false)));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}
