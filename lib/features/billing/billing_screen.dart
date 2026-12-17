import 'package:flutter/material.dart';
import '../../core/mikrotik/mikrotik_client.dart';
import '../../core/storage/nova_db.dart';
import '../../core/theme/nova_theme.dart';
import '../../core/utils/router_parsers.dart';

class BillingScreen extends StatefulWidget {
  final bool autoLoad;
  const BillingScreen({super.key, this.autoLoad = true});

  @override
  State<BillingScreen> createState() => _BillingScreenState();
}

class _BillingScreenState extends State<BillingScreen> {
  bool _loading = false;
  List<PaymentRecord> _allPayments = [];
  List<String> _overdueLines = [];

  @override
  void initState() {
    super.initState();
    if (widget.autoLoad) _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final pays = await NovaDb.instance.getPayments(limit: 400);
      final meta = await NovaDb.instance.getAllMeta();

      final overdue = <String>[];
      if (MikroTikClient.instance.isConnected) {
        final secRes = await MikroTikClient.instance.command('/ppp/secret/print', {'.proplist': 'name,comment,disabled'});
        if (secRes.ok) {
          for (final s in secRes.rows) {
            final u = (s['name'] ?? '').trim();
            if (u.isEmpty || isRouterTrue(s['disabled'])) continue;
            final info = parseRouterComment(s['comment'], storedMeta: meta[u]);
            final exp = computeExpiryInfo(info.expiry);
            if (exp.kind == ExpiryKind.expired) {
              overdue.add('${info.fullName.isNotEmpty ? info.fullName : u} ($u)${info.tower.isNotEmpty ? ' • برج ${info.tower}' : ''}${info.price.isNotEmpty ? ' • ${info.price}\$' : ''} • انتهى ${info.expiry}');
            }
          }
        }
      }

      if (!mounted) return;
      setState(() {
        _allPayments = pays;
        _overdueLines = overdue;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ym = fmtDateIso(DateTime.now()).substring(0, 7);
    final monthPays = _allPayments.where((p) => p.createdAt.startsWith(ym)).toList();
    final monthTotal = monthPays.fold<double>(0, (s, p) => s + p.amount);
    final amtTxt = monthTotal % 1 == 0 ? monthTotal.toInt().toString() : monthTotal.toStringAsFixed(1);

    return Scaffold(
      backgroundColor: NovaColors.bg,
      body: NovaScaffoldBg(
        child: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                child: Row(
                  children: [
                    NovaIconButton(icon: Icons.arrow_back_rounded, onTap: () => Navigator.of(context).pop()),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('صندوق التحصيل', style: TextStyle(color: NovaColors.goldLight, fontSize: 18.5, fontWeight: FontWeight.w900)),
                          Text('شهر $ym • قاعدة بيانات SQLite آمنة', style: const TextStyle(color: NovaColors.muted, fontSize: 11.5)),
                        ],
                      ),
                    ),
                    NovaIconButton(icon: Icons.refresh_rounded, onTap: _loading ? null : _load),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  children: [
                    Expanded(
                      child: NovaCard(
                        padding: const EdgeInsets.all(12),
                        borderColor: NovaColors.borderGold,
                        child: Column(
                          children: [
                            LtrText('$amtTxt \$', style: const TextStyle(color: NovaColors.online, fontSize: 22, fontWeight: FontWeight.w900)),
                            const SizedBox(height: 3),
                            const Text('محصّل الشهر', style: TextStyle(color: NovaColors.textSub, fontSize: 11.5, fontWeight: FontWeight.w700)),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: NovaCard(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          children: [
                            LtrText('${monthPays.length}', style: const TextStyle(color: NovaColors.goldLight, fontSize: 22, fontWeight: FontWeight.w900)),
                            const SizedBox(height: 3),
                            const Text('عدد الدفعات', style: TextStyle(color: NovaColors.textSub, fontSize: 11.5, fontWeight: FontWeight.w700)),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: NovaCard(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          children: [
                            LtrText('${_overdueLines.length}', style: const TextStyle(color: NovaColors.offline, fontSize: 22, fontWeight: FontWeight.w900)),
                            const SizedBox(height: 3),
                            const Text('متأخر', style: TextStyle(color: NovaColors.textSub, fontSize: 11.5, fontWeight: FontWeight.w700)),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: NovaGoldButton(
                  label: 'نسخ كشف المتأخرين للواتساب (${_overdueLines.length})',
                  icon: Icons.copy_rounded,
                  onPressed: _overdueLines.isEmpty
                      ? null
                      : () async {
                          final header = '📋 *كشف المشتركين المنتهية اشتراكاتهم (${_overdueLines.length})*';
                          final body = List.generate(_overdueLines.length, (i) => '${i + 1}. ${_overdueLines[i]}').join('\n');
                          await copyToClipboard('$header\n$body');
                          if (context.mounted) showNovaToast(context, 'تم نسخ كشف المتأخرين ✓');
                        },
                ),
              ),
              const SizedBox(height: 10),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                child: Align(
                  alignment: Alignment.centerRight,
                  child: Text('سجل الدفعات المسجلة', style: TextStyle(color: NovaColors.goldLight, fontSize: 13.5, fontWeight: FontWeight.w900)),
                ),
              ),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator(color: NovaColors.goldLight))
                    : _allPayments.isEmpty
                        ? const Center(child: Text('لم تُسجل دفعات بعد', style: TextStyle(color: NovaColors.muted, fontSize: 14)))
                        : ListView.builder(
                            padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
                            itemCount: _allPayments.length,
                            itemBuilder: (_, i) {
                              final p = _allPayments[i];
                              final aStr = p.amount % 1 == 0 ? p.amount.toInt().toString() : p.amount.toString();
                              return Padding(
                                padding: const EdgeInsets.only(bottom: 8),
                                child: NovaCard(
                                  accentStripe: p.kind == 'renew' ? NovaColors.online : NovaColors.gold,
                                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(p.fullName, style: const TextStyle(color: Colors.white, fontSize: 14.5, fontWeight: FontWeight.w800)),
                                            const SizedBox(height: 3),
                                            LtrText(
                                              '${p.username}  •  ${p.createdAt}',
                                              style: const TextStyle(color: NovaColors.muted, fontSize: 11.5),
                                            ),
                                            const SizedBox(height: 4),
                                            NovaTag(
                                              text: p.days > 0 ? 'تمديد ${p.days} ي ← ${p.newExpiry}' : 'تسجيل دفع فقط',
                                              color: p.days > 0 ? NovaColors.online : NovaColors.goldLight,
                                              bgColor: p.days > 0 ? NovaColors.onlineBg : NovaColors.goldBg,
                                            ),
                                          ],
                                        ),
                                      ),
                                      LtrText(
                                        '$aStr \$',
                                        style: const TextStyle(color: NovaColors.online, fontSize: 18, fontWeight: FontWeight.w900),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
