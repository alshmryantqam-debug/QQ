import 'dart:math' as math;
import 'dart:ui' show FontFeature;
import 'package:flutter/material.dart';
import '../../core/mikrotik/mikrotik_client.dart';
import '../../core/storage/nova_db.dart';
import '../../core/theme/nova_theme.dart';
import '../../core/theme/nova_theme_pro.dart';
import '../../core/utils/router_parsers.dart';

/// ============================================================================
/// NOVA LUXURY BILLING & SALES SCREEN (Self-Contained Drop-in — lib/features/billing/billing_screen.dart)
/// Matches "نوڨا — معاينة التطبيق" obsidian & liquid-gold design language:
/// - Ambient multi-radial obsidian backdrop (#07080C) + hairline diagonal gold cards
/// - Today / This Month / Overdue / Expiring Soon KPI cards
/// - 7-Day Gold Vertical Bar Chart (exact .bars look) with daily totals
/// - 2 sleek tabs: Payment Ledger (searchable, filterable, tap to copy receipt) & Overdue/Due List
/// - One-tap WhatsApp reminder per overdue subscriber + bulk overdue report copy
/// - Floating gold FAB (+ دفعة) to record quick manual/reseller payments into SQLite
/// ============================================================================

class _B {
  static const Color bg = Color(0xFF080A0D);
  static const Color cardTop = Color(0xFF12161B);
  static const Color cardBot = Color(0xFF171C22);
  static const Color input = Color(0xFF101419);
  static const Color pill = Color(0xFF1B2229);

  static const Color text = Color(0xFFF4F1E9);
  static const Color sub = Color(0xFFC9C2B5);
  static const Color muted = Color(0xFF96958F);

  static const Color g1 = Color(0xFFE7D2A5);
  static const Color g2 = Color(0xFFD4AF6A);
  static const Color g3 = Color(0xFF987849);
  static const Color gDark = Color(0xFF211A0E);

  static const Color ok = Color(0xFF34D399);
  static const Color okBg = Color(0x2434D399);
  static const Color err = Color(0xFFFB7185);
  static const Color errBg = Color(0x24FB7185);
  static const Color warn = Color(0xFFFBBF24);
  static const Color warnBg = Color(0x24E8A64B);
  static const Color sky = Color(0xFF22D3EE);
  static const Color skyBg = Color(0x2222D3EE);

  static const LinearGradient gold = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [g1, g2, g3],
    stops: [0.0, 0.55, 1.0],
  );

  static const LinearGradient okGrad = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [Color(0xFF34D399), Color(0xFF059669)],
  );

  static const LinearGradient hairline = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [Color(0x88D4AF6A), Color(0x0DFFFFFF), Color(0x338D7954)],
    stops: [0.0, 0.38, 1.0],
  );

  static const LinearGradient cardBg = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [cardTop, cardBot],
  );

  static const LinearGradient cardGoldBg = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [Color(0xFF252116), Color(0xFF171C22), cardBot],
    stops: [0.0, 0.45, 1.0],
  );
}

class _DueSubscriber {
  final String username;
  final String fullName;
  final String tower;
  final String price;
  final String expiry;
  final String phone;
  final bool expired;
  final String badgeLabel;

  const _DueSubscriber({
    required this.username,
    required this.fullName,
    required this.tower,
    required this.price,
    required this.expiry,
    required this.phone,
    required this.expired,
    required this.badgeLabel,
  });

  String get displayName => fullName.isNotEmpty ? fullName : username;

  String get summaryLine =>
      '$displayName ($username)${tower.isNotEmpty ? ' • برج $tower' : ''}${price.isNotEmpty ? ' • $price\$' : ''} • ${expired ? 'انتهى' : 'ينتهي'} $expiry';
}

class BillingScreen extends StatefulWidget {
  final bool autoLoad;
  const BillingScreen({super.key, this.autoLoad = true});

  @override
  State<BillingScreen> createState() => _BillingScreenState();
}

class _BillingScreenState extends State<BillingScreen> {
  final _searchCtrl = TextEditingController();

  bool _loading = false;
  int _tab = 0; // 0: payments ledger, 1: overdue & expiring soon
  String _payFilter = 'all'; // all | month | renew | pay_only
  String _search = '';

  List<PaymentRecord> _allPayments = [];
  List<_DueSubscriber> _dueList = [];
  bool _routerDueDataAvailable = false;

  @override
  void initState() {
    super.initState();
    if (widget.autoLoad) _load();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (_loading) return;
    setState(() => _loading = true);
    try {
      final pays = await NovaDb.instance.getPayments(limit: 500);
      final meta = await NovaDb.instance.getAllMeta();
      final due = <_DueSubscriber>[];

      var routerDueDataAvailable = false;
      if (MikroTikClient.instance.isConnected) {
        final secRes = await MikroTikClient.instance.command(
          '/ppp/secret/print',
          {'.proplist': 'name,comment,disabled,service'},
        );
        routerDueDataAvailable = secRes.ok;
        if (secRes.ok) {
          for (final s in secRes.rows) {
            final svc = (s['service'] ?? 'any').toLowerCase();
            if (svc.isNotEmpty && svc != 'any' && svc != 'pppoe') continue;
            final u = (s['name'] ?? '').trim();
            if (u.isEmpty || isRouterTrue(s['disabled'])) continue;
            final info = parseRouterComment(s['comment'], storedMeta: meta[u]);
            final exp = computeExpiryInfo(info.expiry);
            if (exp.kind == ExpiryKind.expired || exp.kind == ExpiryKind.soon) {
              due.add(_DueSubscriber(
                username: u,
                fullName: info.fullName,
                tower: info.tower,
                price: info.price,
                expiry: info.expiry,
                phone: (meta[u]?['phone'] ?? '').toString().trim(),
                expired: exp.kind == ExpiryKind.expired,
                badgeLabel: exp.label,
              ));
            }
          }
        }
      }

      due.sort((a, b) {
        if (a.expired != b.expired) return a.expired ? -1 : 1;
        return a.expiry.compareTo(b.expiry);
      });

      if (!mounted) return;
      setState(() {
        _allPayments = pays;
        _dueList = due;
        _routerDueDataAvailable = routerDueDataAvailable;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _fmtAmt(double v) => v % 1 == 0 ? v.toInt().toString() : v.toStringAsFixed(1);

  Future<void> _copyMonthlyReport(double todayTotal, double monthTotal, int monthCnt, int overdueCnt) async {
    final now = DateTime.now();
    final ym = fmtDateIso(now).substring(0, 7);
    final lines = [
      '📊 *تقرير صندوق التحصيل — شهر $ym*',
      '💵 تحصيل اليوم: ${_fmtAmt(todayTotal)}\$',
      '💰 إجمالي الشهر: ${_fmtAmt(monthTotal)}\$ ($monthCnt دفعة)',
      '⛔ اشتراكات منتهية حالياً: $overdueCnt',
    ];
    await copyToClipboard(lines.join('\n'));
    if (mounted) showNovaToast(context, 'تم نسخ ملخص التحصيل للواتساب ✓');
  }

  Future<void> _copyOverdueReport() async {
    final expired = _dueList.where((d) => d.expired).toList();
    final list = expired.isNotEmpty ? expired : _dueList;
    if (list.isEmpty) {
      showNovaToast(context, 'لا يوجد مشتركون متأخرون حالياً');
      return;
    }
    final header = '📋 *كشف المشتركين المنتهية اشتراكاتهم (${list.length})*';
    final body = List.generate(list.length, (i) => '${i + 1}. ${list[i].summaryLine}').join('\n');
    await copyToClipboard('$header\n$body');
    if (mounted) showNovaToast(context, 'تم نسخ كشف المتأخرين (${list.length}) للواتساب ✓');
  }

  Future<void> _sendReminder(_DueSubscriber d) async {
    final msg = [
      '👋 السلام عليكم ${d.displayName}',
      '${d.expired ? 'انتهى' : 'ينتهي قريباً'} اشتراك الإنترنت للحساب (${d.username}) بتاريخ ${d.expiry}.',
      if (d.price.isNotEmpty) 'قيمة الاشتراك: ${d.price}\$',
      'يرجى التجديد لضمان استمرار الخدمة دون انقطاع. شكراً لكم 🌟',
    ].join('\n');

    var digits = d.phone.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.startsWith('0')) digits = '963${digits.substring(1)}';
    if (digits.length >= 9) {
      final ok = await openExternalUrl('https://wa.me/$digits?text=${Uri.encodeComponent(msg)}');
      if (ok) return;
    }
    await copyToClipboard(msg);
    if (mounted) showNovaToast(context, 'تم نسخ رسالة التذكير لـ ${d.displayName} ✓');
  }

  Future<void> _copyPaymentReceipt(PaymentRecord p) async {
    final aStr = _fmtAmt(p.amount);
    final txt = [
      '✅ *إيصال استلام دفعة*',
      'المشترك: ${p.fullName} (${p.username})',
      'المبلغ: $aStr\$',
      if (p.days > 0) 'التمديد: ${p.days} يوماً (حتى ${p.newExpiry})' else 'النوع: تسجيل دفع',
      'التاريخ: ${p.createdAt}',
    ].join('\n');
    await copyToClipboard(txt);
    if (mounted) showNovaToast(context, 'تم نسخ إيصال ${p.fullName} ✓');
  }

  void _openQuickPaymentSheet() {
    final nameCtrl = TextEditingController();
    final userCtrl = TextEditingController();
    final amtCtrl = TextEditingController(text: '10');
    final noteDaysCtrl = TextEditingController(text: '0');

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [_B.cardTop, _B.cardBot]),
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
          border: Border(top: BorderSide(color: Color(0x4DF6E4B0), width: 1.2)),
        ),
        padding: EdgeInsets.fromLTRB(18, 12, 18, 22 + MediaQuery.of(ctx).viewInsets.bottom + MediaQuery.of(ctx).padding.bottom),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(child: Container(width: 42, height: 4, decoration: BoxDecoration(color: const Color(0x26FFFFFF), borderRadius: BorderRadius.circular(4)))),
              const SizedBox(height: 14),
              Row(
                children: [
                  const Expanded(child: Text('تسجيل دفعة', style: TextStyle(color: _B.g1, fontSize: 17, fontWeight: FontWeight.w600))),
                  _BIconBtn(icon: Icons.close_rounded, onTap: () => Navigator.of(ctx).pop()),
                ],
              ),
              const SizedBox(height: 4),
              const Text('تُضاف إلى سجل التحصيل المحلي فقط، ولا تغيّر اشتراك الراوتر.', style: TextStyle(color: _B.muted, fontSize: 12)),
              const SizedBox(height: 14),
              TextField(
                controller: nameCtrl,
                style: const TextStyle(color: _B.text),
                decoration: const InputDecoration(labelText: 'اسم المشترك أو المعتمد', hintText: 'مثال: معتمد موحسن'),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: Directionality(
                      textDirection: TextDirection.ltr,
                      child: TextField(
                        controller: userCtrl,
                        style: const TextStyle(color: _B.text),
                        decoration: const InputDecoration(labelText: 'الحساب (اختياري)', hintText: 'user1'),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: amtCtrl,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      style: const TextStyle(color: _B.text),
                      decoration: const InputDecoration(labelText: 'المبلغ (\$)', prefixIcon: Icon(Icons.attach_money_rounded, color: _B.ok)),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                controller: noteDaysCtrl,
                keyboardType: TextInputType.number,
                style: const TextStyle(color: _B.text),
                decoration: const InputDecoration(labelText: 'مدة التمديد بالأيام (0 = تسجيل مبلغ فقط)'),
              ),
              const SizedBox(height: 16),
              _BBtn(
                label: 'حفظ الدفعة في الصندوق',
                icon: Icons.check_circle_outline_rounded,
                gradient: _B.okGrad,
                textColor: Colors.white,
                onTap: () async {
                  final amt = double.tryParse(amtCtrl.text.trim().replaceAll(',', '.')) ?? 0;
                  final full = nameCtrl.text.trim();
                  final uname = userCtrl.text.trim().isNotEmpty ? userCtrl.text.trim() : (full.isNotEmpty ? full : 'نقدي');
                  if (amt <= 0 || full.isEmpty) {
                    showNovaToast(ctx, 'أدخل الاسم والمبلغ بشكل صحيح', error: true);
                    return;
                  }
                  final days = int.tryParse(noteDaysCtrl.text.trim()) ?? 0;
                  final now = DateTime.now();
                  final stamp = '${fmtDateIso(now)} ${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
                  await NovaDb.instance.addPayment(PaymentRecord(
                    username: uname,
                    fullName: full,
                    amount: amt,
                    days: days,
                    newExpiry: days > 0 ? addDaysIso('', days, fromToday: true) : '',
                    kind: days > 0 ? 'renew' : 'pay_only',
                    createdAt: stamp,
                  ));
                  if (ctx.mounted) Navigator.of(ctx).pop();
                  if (mounted) {
                    showNovaToast(context, 'تم تسجيل الدفعة (${_fmtAmt(amt)}\$) بنجاح ✓');
                    _load();
                  }
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final todayIso = fmtDateIso(now);
    final ym = todayIso.substring(0, 7);

    final todayPays = _allPayments.where((p) => p.createdAt.startsWith(todayIso)).toList();
    final monthPays = _allPayments.where((p) => p.createdAt.startsWith(ym)).toList();
    final todayTotal = todayPays.fold<double>(0, (s, p) => s + p.amount);
    final monthTotal = monthPays.fold<double>(0, (s, p) => s + p.amount);

    final expiredCnt = _dueList.where((d) => d.expired).length;
    final soonCnt = _dueList.where((d) => !d.expired).length;

    // 7-Day Gold Vertical Bars
    final days = List<String>.generate(7, (i) => fmtDateIso(now.subtract(Duration(days: 6 - i))));
    final vals = days
        .map((d) => _allPayments.where((p) => p.createdAt.startsWith(d)).fold<double>(0, (s, p) => s + p.amount))
        .toList();
    final maxBar = vals.fold<double>(1.0, math.max);

    final needle = _search.trim().toLowerCase();
    final filteredPays = _allPayments.where((p) {
      if (_payFilter == 'month' && !p.createdAt.startsWith(ym)) return false;
      if (_payFilter == 'renew' && p.kind != 'renew') return false;
      if (_payFilter == 'pay_only' && p.kind != 'pay_only') return false;
      if (needle.isNotEmpty && !'${p.fullName} ${p.username} ${p.createdAt}'.toLowerCase().contains(needle)) {
        return false;
      }
      return true;
    }).toList();

    final filteredDue = _dueList.where((d) {
      if (needle.isEmpty) return true;
      return '${d.fullName} ${d.username} ${d.tower} ${d.phone}'.toLowerCase().contains(needle);
    }).toList();

    return Scaffold(
      backgroundColor: _B.bg,
      floatingActionButtonLocation: FloatingActionButtonLocation.endFloat,
      floatingActionButton: GestureDetector(
        onTap: _openQuickPaymentSheet,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          decoration: BoxDecoration(
            gradient: _B.gold,
            borderRadius: BorderRadius.circular(18),
            boxShadow: const [BoxShadow(color: Color(0x99D4AF6A), blurRadius: 24, spreadRadius: -6, offset: Offset(0, 10))],
          ),
          child: const Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.add_rounded, color: _B.gDark, size: 20),
              SizedBox(width: 6),
              Text('دفعة', style: TextStyle(color: _B.gDark, fontSize: 14.5, fontWeight: FontWeight.w700)),
            ],
          ),
        ),
      ),
      body: _BBackdrop(
        child: SafeArea(
          child: Column(
            children: [
              // 1. STICKY GLASS TOP BAR
              Container(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                decoration: const BoxDecoration(
                  color: Color(0xB807080C),
                  border: Border(bottom: BorderSide(color: Color(0x2ED4AF6A))),
                ),
                child: Row(
                  children: [
                    _BIconBtn(icon: Icons.arrow_forward_rounded, gold: true, onTap: () => Navigator.of(context).pop()),
                    const SizedBox(width: 11),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('المبيعات والتحصيل', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: _B.text, fontSize: 19, fontWeight: FontWeight.w600)),
                          Text('شهر $ym • ${monthPays.length} دفعة مسجلة', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: _B.muted, fontSize: 11.5)),
                        ],
                      ),
                    ),
                    _BIconBtn(
                      icon: Icons.ios_share_rounded,
                      tooltip: 'نسخ ملخص الشهر',
                      onTap: () => _copyMonthlyReport(todayTotal, monthTotal, monthPays.length, expiredCnt),
                    ),
                    const SizedBox(width: 7),
                    _BIconBtn(
                      icon: Icons.refresh_rounded,
                      tooltip: 'تحديث',
                      onTap: _loading ? null : _load,
                    ),
                  ],
                ),
              ),

              // 2. MAIN SCROLLABLE BODY
              Expanded(
                child: _loading && _allPayments.isEmpty && _dueList.isEmpty
                    ? const Center(child: CircularProgressIndicator(color: _B.g1))
                    : RefreshIndicator(
                        color: _B.g1,
                        backgroundColor: _B.cardTop,
                        onRefresh: _load,
                        child: ListView(
                          padding: const EdgeInsets.fromLTRB(14, 12, 14, 92),
                          children: [
                            // KPI Row: Today + This Month (exact .g2 .box from HTML)
                            Row(
                              children: [
                                Expanded(
                                  child: _BCard(
                                    goldTint: true,
                                    padding: const EdgeInsets.all(14),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        const Text('اليوم', style: TextStyle(color: _B.g2, fontSize: 13, fontWeight: FontWeight.w600)),
                                        const SizedBox(height: 6),
                                        _BNum(
                                          '${_fmtAmt(todayTotal)} \$',
                                          style: const TextStyle(color: _B.g1, fontSize: 28, fontWeight: FontWeight.w300, height: 1.05),
                                        ),
                                        const SizedBox(height: 4),
                                        Text('${todayPays.length} عملية اليوم', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: _B.muted, fontSize: 11)),
                                      ],
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: _BCard(
                                    padding: const EdgeInsets.all(14),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        const Text('هذا الشهر', style: TextStyle(color: _B.g2, fontSize: 13, fontWeight: FontWeight.w600)),
                                        const SizedBox(height: 6),
                                        _BNum(
                                          '${_fmtAmt(monthTotal)} \$',
                                          style: const TextStyle(color: _B.ok, fontSize: 28, fontWeight: FontWeight.w300, height: 1.05),
                                        ),
                                        const SizedBox(height: 4),
                                        Text('${monthPays.length} دفعة بالشهر', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: _B.muted, fontSize: 11)),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 10),

                            // Compact Overdue & Soon Interactive Bar
                            Row(
                              children: [
                                Expanded(
                                  child: _BCard(
                                    radius: 18,
                                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                    onTap: () => setState(() => _tab = 1),
                                    child: Row(
                                      children: [
                                        const Expanded(
                                          child: Text(
                                            'منتهية الصلاحية',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(color: _B.muted, fontSize: 12),
                                          ),
                                        ),
                                        const SizedBox(width: 6),
                                        _BNum('$expiredCnt', style: const TextStyle(color: _B.err, fontSize: 18, fontWeight: FontWeight.w600)),
                                      ],
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: _BCard(
                                    radius: 18,
                                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                    onTap: () => setState(() => _tab = 1),
                                    child: Row(
                                      children: [
                                        const Expanded(
                                          child: Text(
                                            'تنتهي خلال 3 أيام',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(color: _B.muted, fontSize: 12),
                                          ),
                                        ),
                                        const SizedBox(width: 6),
                                        _BNum('$soonCnt', style: const TextStyle(color: _B.warn, fontSize: 18, fontWeight: FontWeight.w600)),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 12),

                            // 7-DAY GOLD VERTICAL BAR CHART (exact .bars from Nova HTML!)
                            _BCard(
                              radius: 24,
                              padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      const Expanded(
                                        child: Text(
                                          'التحصيل خلال آخر 7 أيام',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(color: _B.g2, fontSize: 13.5, fontWeight: FontWeight.w600),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Flexible(
                                        child: _BNum(
                                          'الإجمالي: ${_fmtAmt(vals.fold(0.0, (a, b) => a + b))} \$',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(color: _B.muted, fontSize: 11.5),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 14),
                                  SizedBox(
                                    height: 124,
                                    child: Row(
                                      crossAxisAlignment: CrossAxisAlignment.end,
                                      children: List.generate(7, (i) {
                                        final v = vals[i];
                                        final frac = v > 0 ? (v / maxBar).clamp(0.10, 1.0) : 0.04;
                                        final isToday = i == 6;
                                        return Expanded(
                                          child: Padding(
                                            padding: const EdgeInsets.symmetric(horizontal: 4),
                                            child: Column(
                                              mainAxisAlignment: MainAxisAlignment.end,
                                              children: [
                                                SizedBox(
                                                  height: 15,
                                                  child: v > 0
                                                      ? _BNum(
                                                          _fmtAmt(v),
                                                          maxLines: 1,
                                                          overflow: TextOverflow.ellipsis,
                                                          style: const TextStyle(color: _B.g1, fontSize: 9.5, fontWeight: FontWeight.w600),
                                                        )
                                                      : const SizedBox.shrink(),
                                                ),
                                                const SizedBox(height: 3),
                                                Expanded(
                                                  child: Align(
                                                    alignment: Alignment.bottomCenter,
                                                    child: FractionallySizedBox(
                                                      heightFactor: frac,
                                                      child: Container(
                                                        width: double.infinity,
                                                        decoration: BoxDecoration(
                                                          gradient: v > 0
                                                              ? const LinearGradient(
                                                                  begin: Alignment.topCenter,
                                                                  end: Alignment.bottomCenter,
                                                                  colors: [_B.g1, _B.g2, _B.g3],
                                                                )
                                                              : null,
                                                          color: v > 0 ? null : const Color(0x16FFFFFF),
                                                          borderRadius: const BorderRadius.vertical(top: Radius.circular(7), bottom: Radius.circular(3)),
                                                          boxShadow: v > 0 && isToday
                                                              ? const [BoxShadow(color: Color(0x55D946EF), blurRadius: 10)]
                                                              : null,
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                                const SizedBox(height: 6),
                                                _BNum(
                                                  days[i].substring(8),
                                                  style: TextStyle(
                                                    color: isToday ? _B.g1 : _B.muted,
                                                    fontSize: 10.5,
                                                    fontWeight: isToday ? FontWeight.w700 : FontWeight.w400,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        );
                                      }),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 12),

                            // Quick WhatsApp Overdue Export Button
                            _BBtn(
                              label: 'نسخ كشف المتأخرين للواتساب (${expiredCnt > 0 ? expiredCnt : _dueList.length})',
                              icon: Icons.copy_rounded,
                              primary: true,
                              onTap: _dueList.isEmpty ? null : _copyOverdueReport,
                            ),
                            const SizedBox(height: 14),

                            // 2-Tab Switcher: Ledger vs Overdue
                            Container(
                              padding: const EdgeInsets.all(4),
                              decoration: BoxDecoration(
                                color: _B.input,
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(color: const Color(0x26F6E4B0)),
                              ),
                              child: Row(
                                children: [
                                  _segTab(0, 'الدفعات (${_allPayments.length})'),
                                  _segTab(1, 'الاشتراكات المستحقة (${_dueList.length})'),
                                ],
                              ),
                            ),
                            const SizedBox(height: 10),

                            // Search Input
                            TextField(
                              controller: _searchCtrl,
                              onChanged: (v) => setState(() => _search = v),
                              style: const TextStyle(color: _B.text, fontSize: 14),
                              decoration: InputDecoration(
                                hintText: _tab == 0 ? 'بحث في الدفعات بالاسم أو التاريخ…' : 'بحث في المتأخرين بالاسم أو البرج…',
                                hintStyle: const TextStyle(color: _B.muted, fontSize: 13),
                                filled: true,
                                fillColor: _B.input,
                                contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                                prefixIcon: const Icon(Icons.search_rounded, color: _B.g2, size: 20),
                                suffixIcon: _search.isNotEmpty
                                    ? IconButton(
                                        icon: const Icon(Icons.clear_rounded, color: _B.muted, size: 18),
                                        onPressed: () {
                                          _searchCtrl.clear();
                                          setState(() => _search = '');
                                        },
                                      )
                                    : null,
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(15),
                                  borderSide: const BorderSide(color: Color(0x26F6E4B0)),
                                ),
                                focusedBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(15),
                                  borderSide: const BorderSide(color: _B.g2, width: 1.3),
                                ),
                              ),
                            ),
                            const SizedBox(height: 10),

                            // TAB 0: PAYMENTS LEDGER
                            if (_tab == 0) ...[
                              SizedBox(
                                height: 32,
                                child: ListView(
                                  scrollDirection: Axis.horizontal,
                                  children: [
                                    _filterPill('الكل', _payFilter == 'all', () => setState(() => _payFilter = 'all')),
                                    _filterPill('هذا الشهر', _payFilter == 'month', () => setState(() => _payFilter = 'month')),
                                    _filterPill('تجديد اشتراك', _payFilter == 'renew', () => setState(() => _payFilter = 'renew')),
                                    _filterPill('دفع فقط', _payFilter == 'pay_only', () => setState(() => _payFilter = 'pay_only')),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 10),
                              if (filteredPays.isEmpty)
                                const Padding(
                                  padding: EdgeInsets.symmetric(vertical: 34),
                                  child: Center(child: Text('لا توجد دفعات مسجلة مطابقة', style: TextStyle(color: _B.muted, fontSize: 14))),
                                )
                              else
                                ...filteredPays.map((p) => Padding(
                                      padding: const EdgeInsets.only(bottom: 10),
                                      child: _BCard(
                                        accentStripe: p.kind == 'renew' ? _B.ok : _B.g2,
                                        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
                                        onTap: () => _copyPaymentReceipt(p),
                                        child: Row(
                                          children: [
                                            _BAvatar(name: p.fullName, icon: Icons.account_balance_wallet_outlined, size: 44),
                                            const SizedBox(width: 11),
                                            Expanded(
                                              child: Column(
                                                crossAxisAlignment: CrossAxisAlignment.start,
                                                children: [
                                                  Text(
                                                    p.fullName,
                                                    maxLines: 1,
                                                    overflow: TextOverflow.ellipsis,
                                                    style: const TextStyle(color: _B.text, fontSize: 14.5, fontWeight: FontWeight.w600),
                                                  ),
                                                  const SizedBox(height: 2),
                                                  _BNum(
                                                    '${p.username} • ${p.createdAt}',
                                                    maxLines: 1,
                                                    overflow: TextOverflow.ellipsis,
                                                    style: const TextStyle(color: _B.muted, fontSize: 11.5),
                                                  ),
                                                  const SizedBox(height: 5),
                                                  _BChip(
                                                    text: p.days > 0 ? 'تمديد ${p.days} ي ← ${p.newExpiry}' : 'دفعة مالية',
                                                    color: p.days > 0 ? _B.ok : _B.g1,
                                                    bg: p.days > 0 ? _B.okBg : const Color(0x1AF6E4B0),
                                                  ),
                                                ],
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            _BChip(
                                              text: '${_fmtAmt(p.amount)} \$',
                                              color: _B.ok,
                                              bg: _B.okBg,
                                              ltr: true,
                                            ),
                                          ],
                                        ),
                                      ),
                                    )),
                            ]

                            // TAB 1: OVERDUE & DUE SOON LIST
                            else ...[
                              if (filteredDue.isEmpty)
                                Padding(
                                  padding: const EdgeInsets.symmetric(vertical: 34, horizontal: 12),
                                  child: Center(
                                    child: Text(
                                      _routerDueDataAvailable
                                          ? 'لا توجد اشتراكات منتهية أو قريبة الانتهاء حالياً.'
                                          : 'بيانات الاشتراكات غير متاحة. اتصل بالراوتر ثم حدّث الشاشة لقراءة الاستحقاقات.',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        color: _routerDueDataAvailable ? _B.ok : _B.warn,
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                        height: 1.5,
                                      ),
                                    ),
                                  ),
                                )
                              else
                                ...filteredDue.map((d) => Padding(
                                      padding: const EdgeInsets.only(bottom: 10),
                                      child: _BCard(
                                        accentStripe: d.expired ? _B.err : _B.warn,
                                        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
                                        child: Row(
                                          children: [
                                            _BAvatar(name: d.displayName, size: 44),
                                            const SizedBox(width: 11),
                                            Expanded(
                                              child: Column(
                                                crossAxisAlignment: CrossAxisAlignment.start,
                                                children: [
                                                  Text(
                                                    d.displayName,
                                                    maxLines: 1,
                                                    overflow: TextOverflow.ellipsis,
                                                    style: const TextStyle(color: _B.text, fontSize: 14.5, fontWeight: FontWeight.w600),
                                                  ),
                                                  const SizedBox(height: 2),
                                                  _BNum(
                                                    '${d.username}${d.tower.isNotEmpty ? ' • ${d.tower}' : ''}${d.price.isNotEmpty ? ' • ${d.price}\$' : ''}',
                                                    maxLines: 1,
                                                    overflow: TextOverflow.ellipsis,
                                                    style: const TextStyle(color: _B.muted, fontSize: 11.5),
                                                  ),
                                                  const SizedBox(height: 5),
                                                  _BChip(
                                                    text: d.badgeLabel.isNotEmpty ? d.badgeLabel : d.expiry,
                                                    color: d.expired ? _B.err : _B.warn,
                                                    bg: d.expired ? _B.errBg : _B.warnBg,
                                                  ),
                                                ],
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            InkWell(
                                              onTap: () => _sendReminder(d),
                                              borderRadius: BorderRadius.circular(99),
                                              child: _BChip(
                                                text: d.phone.isNotEmpty ? 'واتساب' : 'نسخ',
                                                color: _B.ok,
                                                bg: _B.okBg,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    )),
                            ],
                          ],
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _segTab(int idx, String label) {
    final on = _tab == idx;
    return Expanded(
      child: InkWell(
        onTap: () => setState(() => _tab = idx),
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 9),
          decoration: BoxDecoration(gradient: on ? _B.gold : null, borderRadius: BorderRadius.circular(12)),
          child: Center(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: on ? _B.gDark : _B.muted, fontSize: 12.5, fontWeight: FontWeight.w700),
            ),
          ),
        ),
      ),
    );
  }

  Widget _filterPill(String lbl, bool on, VoidCallback onTap) {
    return Padding(
      padding: const EdgeInsets.only(left: 7),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(99),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 13),
          decoration: BoxDecoration(
            gradient: on ? _B.gold : null,
            color: on ? null : _B.pill,
            borderRadius: BorderRadius.circular(99),
            border: on ? null : Border.all(color: const Color(0x26F6E4B0)),
          ),
          child: Center(
            child: Text(lbl, style: TextStyle(color: on ? _B.gDark : _B.muted, fontSize: 12, fontWeight: FontWeight.w600)),
          ),
        ),
      ),
    );
  }
}

/* ============================================================================
 * SELF-CONTAINED LUXURY PRIMITIVES
 * ==========================================================================*/

class _BBackdrop extends StatelessWidget {
  final Widget child;
  const _BBackdrop({required this.child});

  @override
  Widget build(BuildContext context) {
    return NovaBackdrop(child: child);
  }
}

class _BAmbientPainter extends CustomPainter {
  const _BAmbientPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final top = Paint()
      ..shader = const RadialGradient(
        center: Alignment(0, -1.05),
        radius: 0.95,
        colors: [Color(0x36D4AF6A), Color(0x00D4AF6A)],
      ).createShader(Rect.fromLTWH(0, 0, size.width, size.height * 0.5));
    canvas.drawRect(Rect.fromLTWH(0, 0, size.width, size.height * 0.5), top);

    final bot = Paint()
      ..shader = const RadialGradient(
        center: Alignment(1.0, 0.55),
        radius: 0.85,
        colors: [Color(0x185B8CFF), Color(0x005B8CFF)],
      ).createShader(Rect.fromLTWH(0, size.height * 0.45, size.width, size.height * 0.55));
    canvas.drawRect(Rect.fromLTWH(0, size.height * 0.45, size.width, size.height * 0.55), bot);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _BNum extends StatelessWidget {
  final String text;
  final TextStyle? style;
  final int? maxLines;
  final TextOverflow? overflow;

  const _BNum(this.text, {this.style, this.maxLines, this.overflow});

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Text(
        text,
        maxLines: maxLines,
        overflow: overflow,
        style: (style ?? const TextStyle()).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
      ),
    );
  }
}

class _BCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final bool goldTint;
  final Color? accentStripe;
  final VoidCallback? onTap;

  const _BCard({
    required this.child,
    this.padding = const EdgeInsets.all(14),
    this.radius = 18,
    this.goldTint = false,
    this.accentStripe,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final inner = accentStripe == null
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
                child: Container(decoration: BoxDecoration(color: accentStripe, borderRadius: BorderRadius.circular(4))),
              ),
            ],
          );

    final box = Container(
      decoration: BoxDecoration(
        gradient: _B.hairline,
        borderRadius: BorderRadius.circular(radius),
        boxShadow: const [BoxShadow(color: Color(0x99000000), blurRadius: 24, spreadRadius: -12, offset: Offset(0, 14))],
      ),
      padding: const EdgeInsets.all(1.0),
      child: Container(
        decoration: BoxDecoration(
          gradient: goldTint ? _B.cardGoldBg : _B.cardBg,
          borderRadius: BorderRadius.circular(radius - 1),
        ),
        clipBehavior: Clip.antiAlias,
        child: inner,
      ),
    );

    if (onTap == null) return box;
    return Material(
      color: Colors.transparent,
      child: InkWell(onTap: onTap, borderRadius: BorderRadius.circular(radius), child: box),
    );
  }
}

class _BAvatar extends StatelessWidget {
  final String name;
  final IconData? icon;
  final double size;

  const _BAvatar({required this.name, this.icon, this.size = 44});

  Color _hsl(double l) {
    int h = 0;
    for (final c in name.runes) {
      h = (h * 31 + c) % 360;
    }
    return HSLColor.fromAHSL(1.0, h.toDouble(), 0.56, l).toColor();
  }

  @override
  Widget build(BuildContext context) {
    final letter = name.trim().isNotEmpty ? String.fromCharCode(name.trim().runes.first).toUpperCase() : '?';
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: LinearGradient(begin: Alignment.topRight, end: Alignment.bottomLeft, colors: [_hsl(0.42), _hsl(0.24)]),
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: const Color(0x2EFFFFFF)),
      ),
      child: Center(
        child: icon != null
            ? Icon(icon, color: Colors.white, size: size * 0.48)
            : Text(letter, style: TextStyle(color: Colors.white, fontSize: size * 0.4, fontWeight: FontWeight.w600)),
      ),
    );
  }
}

class _BIconBtn extends StatelessWidget {
  final IconData icon;
  final bool gold;
  final String? tooltip;
  final VoidCallback? onTap;

  const _BIconBtn({required this.icon, this.gold = false, this.tooltip, this.onTap});

  @override
  Widget build(BuildContext context) {
    final Widget w = gold
        ? Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              gradient: _B.gold,
              borderRadius: BorderRadius.circular(13),
              boxShadow: const [BoxShadow(color: Color(0x66D4AF6A), blurRadius: 16, spreadRadius: -4, offset: Offset(0, 5))],
            ),
            child: Material(
              color: Colors.transparent,
              child: InkWell(onTap: onTap, borderRadius: BorderRadius.circular(13), child: Icon(icon, size: 20, color: _B.gDark)),
            ),
          )
        : Container(
            width: 40,
            height: 40,
            padding: const EdgeInsets.all(1),
            decoration: BoxDecoration(gradient: _B.hairline, borderRadius: BorderRadius.circular(13)),
            child: Container(
              decoration: BoxDecoration(gradient: _B.cardBg, borderRadius: BorderRadius.circular(12)),
              child: Material(
                color: Colors.transparent,
                child: InkWell(onTap: onTap, borderRadius: BorderRadius.circular(12), child: Icon(icon, size: 19, color: _B.g2)),
              ),
            ),
          );
    return tooltip != null ? Tooltip(message: tooltip!, child: w) : w;
  }
}

class _BChip extends StatelessWidget {
  final String text;
  final Color color;
  final Color bg;
  final bool ltr;

  const _BChip({required this.text, this.color = _B.g1, this.bg = const Color(0x1AF6E4B0), this.ltr = false});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3.5),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(99)),
      child: ltr
          ? _BNum(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: color, fontSize: 11.5, fontWeight: FontWeight.w600))
          : Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: color, fontSize: 11.5, fontWeight: FontWeight.w600)),
    );
  }
}

class _BBtn extends StatelessWidget {
  final String label;
  final IconData? icon;
  final bool primary;
  final Gradient? gradient;
  final Color? textColor;
  final VoidCallback? onTap;

  const _BBtn({
    required this.label,
    this.icon,
    this.primary = false,
    this.gradient,
    this.textColor,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final grad = gradient ?? (primary ? _B.gold : null);
    final fg = textColor ?? (primary ? _B.gDark : _B.g1);
    return Opacity(
      opacity: onTap == null ? 0.45 : 1.0,
      child: Container(
        height: 46,
        decoration: BoxDecoration(
          gradient: grad,
          color: grad == null ? _B.pill : null,
          borderRadius: BorderRadius.circular(16),
          border: grad != null ? null : Border.all(color: const Color(0x33F6E4B0)),
          boxShadow: grad != null
              ? const [BoxShadow(color: Color(0x40D4AF6A), blurRadius: 16, offset: Offset(0, 6))]
              : null,
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(16),
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (icon != null) ...[Icon(icon, color: fg, size: 18), const SizedBox(width: 7)],
                    Flexible(
                      child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: fg, fontSize: 13.5, fontWeight: FontWeight.w700)),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
