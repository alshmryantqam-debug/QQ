import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import '../../core/mikrotik/mikrotik_client.dart';
import '../../core/storage/router_store.dart';
import '../../core/theme/nova_theme.dart';
import '../../core/utils/router_parsers.dart';
import 'pppoe_models.dart';

class _PingStats {
  final int sent;
  final int recv;
  final int lossPct;
  final double avgMs;
  final double jitterMs;
  final List<double> samples;

  const _PingStats({
    required this.sent,
    required this.recv,
    required this.lossPct,
    required this.avgMs,
    required this.jitterMs,
    required this.samples,
  });
}

Future<_PingStats> runRouterPing(String ip, {int count = 4, String interval = '500ms'}) async {
  final api = MikroTikClient.instance;
  var res = await api.command(
    '/ping',
    {'address': ip, 'count': '$count', 'interval': interval},
    const Duration(seconds: 10),
  );
  if (!res.ok) {
    res = await api.command('/ping', {'address': ip, 'count': '$count'}, const Duration(seconds: 10));
  }
  final times = <double>[];
  int sent = count;
  int recv = 0;

  if (res.ok) {
    for (final row in res.rows) {
      if (row['sent'] != null) sent = parseIntVal(row['sent']);
      if (row['received'] != null) recv = parseIntVal(row['received']);
      final status = (row['status'] ?? '').trim();
      if (status.isEmpty && row['time'] != null) {
        final ms = parsePingMs(row['time']);
        if (ms != null) times.add(ms);
      }
    }
    if (recv == 0 && times.isNotEmpty) recv = times.length;
  }

  final safeSent = sent > 0 ? sent : count;
  final loss = (((safeSent - recv) / safeSent) * 100).round().clamp(0, 100);
  final avg = times.isEmpty ? 0.0 : times.reduce((a, b) => a + b) / times.length;
  double jit = 0;
  for (int i = 1; i < times.length; i++) {
    jit += (times[i] - times[i - 1]).abs();
  }
  final jitter = times.length > 1 ? jit / (times.length - 1) : 0.0;
  return _PingStats(
    sent: safeSent,
    recv: recv,
    lossPct: loss,
    avgMs: avg,
    jitterMs: jitter,
    samples: times,
  );
}

class ProofCardSheet extends StatefulWidget {
  final PppoeSubscriber subscriber;
  final LiveSpeed liveSpeed;
  final List<PppoeSubscriber> allSubscribers;

  const ProofCardSheet({
    super.key,
    required this.subscriber,
    required this.liveSpeed,
    required this.allSubscribers,
  });

  @override
  State<ProofCardSheet> createState() => _ProofCardSheetState();
}

class _ProofCardSheetState extends State<ProofCardSheet> {
  final GlobalKey _repaintKey = GlobalKey();
  final _netNameCtrl = TextEditingController(text: 'SAIF.NET');

  bool _running = true;
  String _stepText = 'فحص خط المشترك...';
  String _error = '';

  _PingStats? _userPing;
  _PingStats? _wanPing;
  double? _neighborsAvgMs;
  int _neighborsChecked = 0;
  int _cpuLoad = 0;
  DateTime _checkedAt = DateTime.now();

  @override
  void initState() {
    super.initState();
    _initAndRun();
  }

  @override
  void dispose() {
    _netNameCtrl.dispose();
    super.dispose();
  }

  Future<void> _initAndRun() async {
    final savedNet = await RouterStore.getNetworkName();
    if (mounted) _netNameCtrl.text = savedNet;
    await _runFullCheck();
  }

  Future<void> _runFullCheck() async {
    if (!mounted) return;
    setState(() {
      _running = true;
      _error = '';
      _stepText = '1/4 فحص استجابة راوتر المشترك...';
    });

    try {
      final sub = widget.subscriber;
      _PingStats? uPing;
      if (sub.ip.isNotEmpty) {
        uPing = await runRouterPing(sub.ip, count: 4, interval: '500ms');
      }

      if (!mounted) return;
      setState(() => _stepText = '2/4 فحص سلامة الإنترنت الرئيسي (8.8.8.8)...');
      final wPing = await runRouterPing('8.8.8.8', count: 3, interval: '400ms');

      if (!mounted) return;
      setState(() => _stepText = '3/4 فحص جيران نفس البرج للمقارنة...');

      // Neighbor Alibi: pick up to 3 online subscribers on the same tower (or general online)
      final candidates = widget.allSubscribers.where((x) {
        if (!x.online || x.ip.isEmpty || x.username == sub.username) return false;
        if (sub.tower.isNotEmpty) return x.tower == sub.tower;
        return true;
      }).toList();
      candidates.shuffle(Random());
      final picks = candidates.take(3).toList();
      final nAvgs = <double>[];
      for (final n in picks) {
        final np = await runRouterPing(n.ip, count: 2, interval: '300ms');
        if (np.recv > 0 && np.avgMs > 0) nAvgs.add(np.avgMs);
      }

      if (!mounted) return;
      setState(() => _stepText = '4/4 قراءة حالة السيرفر الرئيسي...');
      final resRes = await MikroTikClient.instance.command('/system/resource/print', {'.proplist': 'cpu-load'});
      final cpu = resRes.ok && resRes.rows.isNotEmpty ? parseIntVal(resRes.rows.first['cpu-load']) : 0;

      if (!mounted) return;
      setState(() {
        _userPing = uPing;
        _wanPing = wPing;
        _neighborsChecked = nAvgs.length;
        _neighborsAvgMs = nAvgs.isEmpty ? null : nAvgs.reduce((a, b) => a + b) / nAvgs.length;
        _cpuLoad = cpu;
        _checkedAt = DateTime.now();
        _running = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _running = false;
        });
      }
    }
  }

  String _fmtMs(double v) => v < 10 ? v.toStringAsFixed(1) : v.round().toString();

  (String title, String advice, Color color) _verdict() {
    final up = _userPing;
    final wp = _wanPing;
    final sub = widget.subscriber;
    final dlMbps = widget.liveSpeed.dlBps / 1000000.0;

    final wanOk = wp != null && wp.lossPct == 0 && wp.recv > 0;
    if (!wanOk) {
      return (
        'يوجد ضغط مؤقت على خط المصدر الرئيسي',
        'الفريق الفني يتابع خط المصدر حالياً لاستعادة الاستقرار الكامل.',
        NovaColors.warn,
      );
    }

    if (up != null && up.recv == 0 && sub.online) {
      return (
        'الاتصال واصل وشغّال — راوترك يحجب فحص البنق',
        'الإنترنت الرئيسي سليم 100% والجلسة نشطة، لكن راوترك المنزلي (مثل TP-Link) مفعّل فيه حجب ICMP.',
        NovaColors.online,
      );
    }

    if (up != null && up.lossPct == 0 && up.avgMs <= 45) {
      if (dlMbps >= 3.2) {
        return (
          'السرعة واصلة كاملة الآن — استهلاك عالٍ داخل المنزل',
          'الخط سليم 100% وهناك سحب مرتفع حالياً من أحد الأجهزة المتصلة على الواي فاي في منزلك.',
          NovaColors.goldLight,
        );
      }
      return (
        'خط الشبكة والإنترنت الرئيسي سليمان 100%',
        'الإشارة واصلة لراوترك بجودة ممتازة؛ يُرجى إعادة تشغيل راوتر المنزل أو التحقق من تغطية الواي فاي.',
        NovaColors.online,
      );
    }

    if (_neighborsAvgMs != null && _neighborsAvgMs! <= 25) {
      return (
        'البرج سليم تماماً — تذبذب في خطك فقط',
        'متوسط جيرانك على نفس البرج ${_fmtMs(_neighborsAvgMs!)}ms بينما خطك متذبذب؛ يُنصح بفحص الكيبل أو توجيه الصحن.',
        NovaColors.warn,
      );
    }

    return (
      'يوجد تذبذب على الخط الواصل لراوترك',
      'الإنترنت الرئيسي سليم، وسيتم فحص الإشارة والكيبل الواصل لراوترك.',
      NovaColors.warn,
    );
  }

  String _plainSummary() {
    final v = _verdict();
    final net = _netNameCtrl.text.trim().isEmpty ? 'SAIF.NET' : _netNameCtrl.text.trim();
    final sub = widget.subscriber;
    final dl = fmtSpeedParts(widget.liveSpeed.dlBps);
    final upTxt = _userPing == null
        ? '—'
        : (_userPing!.recv == 0 ? 'متصل (يحجب ICMP)' : '${_fmtMs(_userPing!.avgMs)}ms (فقدان ${_userPing!.lossPct}%)');
    final wpTxt = _wanPing == null ? '—' : '${_fmtMs(_wanPing!.avgMs)}ms (فقدان ${_wanPing!.lossPct}%)';
    return [
      '🛡 *$net* — شهادة فحص جودة الاتصال',
      'المشترك: ${sub.displayTitle} (${sub.username}) • الباقة: ${sub.profile}',
      '🌐 الإنترنت الرئيسي: $wpTxt',
      '📡 الخط لراوترك: $upTxt',
      if (_neighborsAvgMs != null) '🏘 متوسط جيران البرج ($_neighborsChecked): ${_fmtMs(_neighborsAvgMs!)}ms',
      '⚡ السحب الحي الآن: ${dl.value} ${dl.unit}',
      '✅ النتيجة: ${v.$1}',
      v.$2,
    ].join('\n');
  }

  Future<void> _shareCardPng() async {
    try {
      await RouterStore.setNetworkName(_netNameCtrl.text);
      final boundary = _repaintKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) return;
      final image = await boundary.toImage(pixelRatio: 2.5);
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      if (byteData == null) return;
      final Uint8List png = byteData.buffer.asUint8List();
      final ok = await sharePngBytes(
        png,
        'proof_${widget.subscriber.username}.png',
        caption: _plainSummary(),
      );
      if (!ok && mounted) {
        await copyToClipboard(_plainSummary());
        showNovaToast(context, 'تعذر فتح المشاركة — تم نسخ التقرير نصياً');
      }
    } catch (_) {
      if (mounted) {
        await copyToClipboard(_plainSummary());
        showNovaToast(context, 'تم نسخ التقرير نصياً للحافظة');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final sub = widget.subscriber;
    final dl = fmtSpeedParts(widget.liveSpeed.dlBps);
    final ul = fmtSpeedParts(widget.liveSpeed.ulBps);
    final v = _verdict();
    final timeStr = '${fmtDateIso(_checkedAt)}  ${_checkedAt.hour.toString().padLeft(2, '0')}:${_checkedAt.minute.toString().padLeft(2, '0')}';

    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF15102A), Color(0xFF09061A)],
        ),
        borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
        border: Border(top: BorderSide(color: NovaColors.gold, width: 2)),
      ),
      padding: EdgeInsets.fromLTRB(16, 12, 16, 20 + bottomInset),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 44,
                height: 4,
                decoration: BoxDecoration(
                  color: NovaColors.borderGold,
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                const Icon(Icons.verified_user_rounded, color: NovaColors.goldLight, size: 22),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'بطاقة إثبات البراءة + مقارنة الجيران',
                    style: TextStyle(color: NovaColors.text, fontSize: 16, fontWeight: FontWeight.w900),
                  ),
                ),
                NovaIconButton(icon: Icons.close_rounded, onTap: () => Navigator.of(context).pop()),
              ],
            ),
            const SizedBox(height: 12),

            if (_running) ...[
              NovaCard(
                padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 16),
                child: Column(
                  children: [
                    const CircularProgressIndicator(color: NovaColors.goldLight),
                    const SizedBox(height: 14),
                    Text(_stepText, style: const TextStyle(color: NovaColors.goldLight, fontWeight: FontWeight.w800, fontSize: 13.5)),
                    const SizedBox(height: 4),
                    const Text('يتم الفحص الفعلي من راوترك بدون أي أرقام وهمية', style: TextStyle(color: NovaColors.muted, fontSize: 11.5)),
                  ],
                ),
              ),
            ] else if (_error.isNotEmpty) ...[
              NovaCard(
                borderColor: NovaColors.offline,
                child: Column(
                  children: [
                    Text(_error, style: const TextStyle(color: Color(0xFFFCA5A5), fontSize: 13)),
                    const SizedBox(height: 12),
                    NovaGoldButton(label: 'إعادة الفحص', icon: Icons.refresh_rounded, onPressed: _runFullCheck),
                  ],
                ),
              ),
            ] else ...[
              // Quick network name customizer
              TextField(
                controller: _netNameCtrl,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                  labelText: 'اسم الشبكة الظاهر على البطاقة',
                  prefixIcon: Icon(Icons.badge_outlined, color: NovaColors.gold),
                ),
              ),
              const SizedBox(height: 12),

              // Printable / Shareable High-Res Proof Card
              RepaintBoundary(
                key: _repaintKey,
                child: Container(
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      begin: Alignment.topRight,
                      end: Alignment.bottomLeft,
                      colors: [Color(0xFF1B1438), Color(0xFF09061A), Color(0xFF2B1454)],
                    ),
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(color: NovaColors.gold, width: 2),
                  ),
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Header
                      Row(
                        children: [
                          Container(
                            width: 42,
                            height: 42,
                            decoration: BoxDecoration(
                              gradient: NovaColors.goldGradient,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: const Icon(Icons.verified_rounded, color: Color(0xFF32105C), size: 24),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _netNameCtrl.text.trim().isEmpty ? 'SAIF.NET' : _netNameCtrl.text.trim(),
                                  style: const TextStyle(color: NovaColors.goldLight, fontSize: 18, fontWeight: FontWeight.w900),
                                ),
                                const Text(
                                  'شهادة فحص جودة الاتصال المباشر',
                                  style: TextStyle(color: NovaColors.muted, fontSize: 11.5, fontWeight: FontWeight.w700),
                                ),
                              ],
                            ),
                          ),
                          LtrText(timeStr, style: const TextStyle(color: NovaColors.dim, fontSize: 10.5, fontWeight: FontWeight.w700)),
                        ],
                      ),
                      const SizedBox(height: 12),

                      // Subscriber Banner
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        decoration: BoxDecoration(
                          color: const Color(0x18D4AF37),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: NovaColors.borderGold),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    sub.displayTitle,
                                    style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w900),
                                  ),
                                  const SizedBox(height: 2),
                                  LtrText(
                                    '${sub.username}  •  ${sub.profile}  •  ${vendorOfMac(sub.mac)}',
                                    style: const TextStyle(color: NovaColors.textSub, fontSize: 11.5),
                                  ),
                                ],
                              ),
                            ),
                            if (sub.uptimeShort.isNotEmpty)
                              NovaTag(text: '⏱ ${sub.uptimeShort}', color: NovaColors.goldLight, bgColor: NovaColors.goldBg),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),

                      // 2x2 Metrics Grid
                      Row(
                        children: [
                          Expanded(
                            child: _ProofMetric(
                              title: 'الإنترنت الرئيسي',
                              main: _wanPing != null && _wanPing!.recv > 0 ? '${_fmtMs(_wanPing!.avgMs)} ms' : 'فشل',
                              sub: 'فقدان ${_wanPing?.lossPct ?? 100}%',
                              color: (_wanPing?.lossPct ?? 100) == 0 ? NovaColors.online : NovaColors.offline,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _ProofMetric(
                              title: 'الخط لراوترك',
                              main: _userPing == null
                                  ? '—'
                                  : (_userPing!.recv == 0
                                      ? 'يحجب ICMP'
                                      : '${_fmtMs(_userPing!.avgMs)} ms'),
                              sub: _userPing != null && _userPing!.recv > 0
                                  ? 'فقدان ${_userPing!.lossPct}% • اهتزاز ${_fmtMs(_userPing!.jitterMs)}ms'
                                  : 'الجلسة نشطة الآن',
                              color: (_userPing != null && (_userPing!.recv == 0 || (_userPing!.lossPct == 0 && _userPing!.avgMs <= 45)))
                                  ? NovaColors.online
                                  : NovaColors.warn,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: _ProofMetric(
                              title: 'السحب الحي الآن',
                              main: '↓ ${dl.value} ${dl.unit}',
                              sub: '↑ ${ul.value} ${ul.unit}',
                              color: NovaColors.goldLight,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: _ProofMetric(
                              title: _neighborsAvgMs != null ? 'مقارنة جيران البرج' : 'استقرار السيرفر',
                              main: _neighborsAvgMs != null ? '${_fmtMs(_neighborsAvgMs!)} ms' : 'CPU $_cpuLoad%',
                              sub: _neighborsAvgMs != null
                                  ? 'متوسط $_neighborsChecked جيران • CPU $_cpuLoad%'
                                  : 'انقطاعات مؤخراً: ${sub.flaps}',
                              color: NovaColors.sky,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),

                      // Verdict Banner
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: v.$3.withAlpha(32),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: v.$3, width: 1.3),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(v.$1, style: TextStyle(color: v.$3, fontSize: 13.5, fontWeight: FontWeight.w900)),
                            const SizedBox(height: 4),
                            Text(v.$2, style: const TextStyle(color: NovaColors.text, fontSize: 12, height: 1.4)),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 14),

              // Actions
              NovaGoldButton(
                label: 'إرسال البطاقة للواتساب كصورة',
                icon: Icons.share_rounded,
                gradient: NovaColors.okGradient,
                textColor: const Color(0xFF031B0D),
                onPressed: _shareCardPng,
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: NovaGhostButton(
                      label: 'نسخ التقرير كنص',
                      icon: Icons.copy_rounded,
                      onPressed: () async {
                        await copyToClipboard(_plainSummary());
                        if (context.mounted) showNovaToast(context, 'تم نسخ التقرير للواتساب ✓');
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: NovaGhostButton(
                      label: 'إعادة الفحص',
                      icon: Icons.refresh_rounded,
                      color: NovaColors.goldLight,
                      borderColor: NovaColors.borderGold,
                      onPressed: _runFullCheck,
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ProofMetric extends StatelessWidget {
  final String title;
  final String main;
  final String sub;
  final Color color;

  const _ProofMetric({
    required this.title,
    required this.main,
    required this.sub,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFF0B101C),
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: NovaColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: const TextStyle(color: NovaColors.muted, fontSize: 10.5, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          LtrText(main, style: TextStyle(color: color, fontSize: 15.5, fontWeight: FontWeight.w900)),
          const SizedBox(height: 2),
          Text(sub, style: const TextStyle(color: NovaColors.textSub, fontSize: 10), maxLines: 1, overflow: TextOverflow.ellipsis),
        ],
      ),
    );
  }
}

/// VIP Payment Receipt PNG Card Sheet
class VipReceiptSheet extends StatefulWidget {
  final String username;
  final String fullName;
  final String profile;
  final double amount;
  final int days;
  final String newExpiry;

  const VipReceiptSheet({
    super.key,
    required this.username,
    required this.fullName,
    required this.profile,
    required this.amount,
    required this.days,
    required this.newExpiry,
  });

  @override
  State<VipReceiptSheet> createState() => _VipReceiptSheetState();
}

class _VipReceiptSheetState extends State<VipReceiptSheet> {
  final GlobalKey _key = GlobalKey();
  String _netName = 'SAIF.NET';

  @override
  void initState() {
    super.initState();
    RouterStore.getNetworkName().then((n) {
      if (mounted) setState(() => _netName = n);
    });
  }

  String _textReceipt() {
    final amtStr = widget.amount % 1 == 0 ? widget.amount.toInt().toString() : widget.amount.toString();
    return [
      '✅ *$_netName* — إيصال استلام دفعة',
      'المشترك: ${widget.fullName.isNotEmpty ? widget.fullName : widget.username} (${widget.username})',
      'الباقة: ${widget.profile}',
      'المبلغ المستلم: $amtStr\$',
      if (widget.days > 0) 'التمديد: ${widget.days} يوماً (حتى ${widget.newExpiry})' else 'نوع العملية: تسجيل دفع',
      'شكراً لثقتكم بنا 🌟',
    ].join('\n');
  }

  Future<void> _share() async {
    try {
      final b = _key.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (b == null) return;
      final img = await b.toImage(pixelRatio: 2.5);
      final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
      if (bytes == null) return;
      await sharePngBytes(bytes.buffer.asUint8List(), 'receipt_${widget.username}.png', caption: _textReceipt());
    } catch (_) {
      await copyToClipboard(_textReceipt());
      if (mounted) showNovaToast(context, 'تم نسخ الإيصال نصياً');
    }
  }

  @override
  Widget build(BuildContext context) {
    final amtStr = widget.amount % 1 == 0 ? widget.amount.toInt().toString() : widget.amount.toString();
    final now = DateTime.now();
    final dtStr = '${fmtDateIso(now)} ${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';

    return Container(
      decoration: const BoxDecoration(
        color: Color(0xFF0C101B),
        borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
        border: Border(top: BorderSide(color: NovaColors.gold, width: 2)),
      ),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text('إيصال الدفع VIP', style: TextStyle(color: NovaColors.goldLight, fontSize: 16, fontWeight: FontWeight.w900)),
                ),
                NovaIconButton(icon: Icons.close_rounded, onTap: () => Navigator.of(context).pop()),
              ],
            ),
            const SizedBox(height: 12),
            RepaintBoundary(
              key: _key,
              child: Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  gradient: NovaColors.heroGradient,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: NovaColors.gold, width: 2),
                ),
                child: Column(
                  children: [
                    Text(_netName, style: const TextStyle(color: NovaColors.goldLight, fontSize: 22, fontWeight: FontWeight.w900)),
                    const SizedBox(height: 2),
                    const Text('إيصال دفع وتجديد اشتراك إنترنت', style: TextStyle(color: NovaColors.muted, fontSize: 12)),
                    const SizedBox(height: 14),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
                      decoration: BoxDecoration(
                        color: NovaColors.onlineBg,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: NovaColors.online),
                      ),
                      child: Column(
                        children: [
                          const Text('تم استلام المبلغ بنجاح', style: TextStyle(color: NovaColors.online, fontSize: 12, fontWeight: FontWeight.w800)),
                          const SizedBox(height: 4),
                          LtrText('$amtStr \$', style: const TextStyle(color: Colors.white, fontSize: 30, fontWeight: FontWeight.w900)),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    _kv('المشترك', widget.fullName.isNotEmpty ? widget.fullName : widget.username),
                    _kv('الحساب', widget.username, ltr: true),
                    _kv('الباقة', widget.profile, ltr: true),
                    if (widget.days > 0) ...[
                      _kv('مدة التمديد', '${widget.days} يوماً'),
                      _kv('صالح لغاية', widget.newExpiry, ltr: true),
                    ] else
                      _kv('العملية', 'تسجيل دفع فقط'),
                    _kv('التاريخ', dtStr, ltr: true),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 14),
            NovaGoldButton(
              label: 'مشاركة الإيصال كصورة للواتساب',
              icon: Icons.share_rounded,
              gradient: NovaColors.okGradient,
              textColor: const Color(0xFF031B0D),
              onPressed: _share,
            ),
            const SizedBox(height: 8),
            NovaGhostButton(
              label: 'نسخ الإيصال نصياً',
              icon: Icons.copy_rounded,
              onPressed: () async {
                await copyToClipboard(_textReceipt());
                if (context.mounted) showNovaToast(context, 'تم نسخ الإيصال ✓');
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _kv(String k, String v, {bool ltr = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(k, style: const TextStyle(color: NovaColors.muted, fontSize: 12.5)),
          ltr
              ? LtrText(v, style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w800))
              : Text(v, style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w800)),
        ],
      ),
    );
  }
}
