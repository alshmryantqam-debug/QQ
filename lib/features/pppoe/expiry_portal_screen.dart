import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/mikrotik/mikrotik_client.dart';
import '../../core/storage/router_store.dart';
import '../../core/theme/nova_theme.dart';
import '../../core/theme/nova_theme_pro.dart';
import '../../core/utils/router_parsers.dart';

/// ============================================================================
/// NOVA EXPIRED SUBSCRIBER PORTAL DESIGNER & LIVE PREVIEW (#3)
/// File: lib/features/pppoe/expiry_portal_screen.dart
/// ============================================================================

const String kNovaExpiryPortalPrefsKey = 'nova_expiry_portal_v1';
const String kNovaProxyComment = 'NOVA_EXP_REDIRECT';

class NovaExpiryPortalData {
  final String networkName;
  final String phone;
  final String whatsapp;
  final String address;
  final String title;
  final String message;
  final String footerNote;
  final String portalUrl;
  final bool crimsonStyle;

  const NovaExpiryPortalData({
    required this.networkName,
    required this.phone,
    required this.whatsapp,
    required this.address,
    required this.title,
    required this.message,
    required this.footerNote,
    required this.portalUrl,
    this.crimsonStyle = true,
  });

  factory NovaExpiryPortalData.defaults({String networkName = 'SAIF.NET'}) => NovaExpiryPortalData(
        networkName: networkName,
        phone: '',
        whatsapp: '',
        address: 'مركز الإدارة الرئيسي',
        title: 'انتهت صلاحية اشتراك الإنترنت',
        message: 'عزيزي المشترك، نود إعلامكم بأنه تم إيقاف خدمة الإنترنت مؤقتاً لانتهاء مدة الاشتراك الشهري.\nيرجى المبادرة بالتسديد والتواصل معنا لإعادة تفعيل الخدمة فوراً.',
        footerNote: 'خدمة الإنترنت ليست معطلة — سيتم التفعيل تلقائياً فور التجديد ✅',
        portalUrl: '',
        crimsonStyle: true,
      );

  Map<String, dynamic> toMap() => {
        'net': networkName,
        'ph': phone,
        'wa': whatsapp,
        'ad': address,
        'ti': title,
        'ms': message,
        'ft': footerNote,
        'url': portalUrl,
        'cr': crimsonStyle,
      };

  factory NovaExpiryPortalData.fromMap(Map<String, dynamic> m, {String fallbackNet = 'SAIF.NET'}) {
    final d = NovaExpiryPortalData.defaults(networkName: fallbackNet);
    return NovaExpiryPortalData(
      networkName: (m['net'] ?? d.networkName).toString(),
      phone: (m['ph'] ?? d.phone).toString(),
      whatsapp: (m['wa'] ?? d.whatsapp).toString(),
      address: (m['ad'] ?? d.address).toString(),
      title: (m['ti'] ?? d.title).toString(),
      message: (m['ms'] ?? d.message).toString(),
      footerNote: (m['ft'] ?? d.footerNote).toString(),
      portalUrl: (m['url'] ?? d.portalUrl).toString(),
      crimsonStyle: m['cr'] != false,
    );
  }

  static Future<NovaExpiryPortalData> load() async {
    String net = 'SAIF.NET';
    try {
      final n = await RouterStore.getNetworkName();
      if (n.trim().isNotEmpty) net = n.trim();
    } catch (_) {}
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(kNovaExpiryPortalPrefsKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          return NovaExpiryPortalData.fromMap(Map<String, dynamic>.from(decoded), fallbackNet: net);
        }
      }
    } catch (_) {}
    return NovaExpiryPortalData.defaults(networkName: net);
  }
}

void _hTap() {
  try {
    HapticFeedback.selectionClick();
  } catch (_) {}
}

void _hHeavy() {
  try {
    HapticFeedback.mediumImpact();
  } catch (_) {}
}

String _escHtml(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll('\n', '<br>');

String _cleanPhoneDigits(String raw) {
  var d = raw.replaceAll(RegExp(r'[^0-9]'), '');
  if (d.startsWith('00')) d = d.substring(2);
  if (d.startsWith('0') && d.length == 10) d = '963${d.substring(1)}';
  return d;
}

class ExpiryPortalScreen extends StatefulWidget {
  final bool autoLoad;
  const ExpiryPortalScreen({super.key, this.autoLoad = true});

  @override
  State<ExpiryPortalScreen> createState() => _ExpiryPortalScreenState();
}

class _ExpiryPortalScreenState extends State<ExpiryPortalScreen> {
  final _netCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _waCtrl = TextEditingController();
  final _addrCtrl = TextEditingController();
  final _titleCtrl = TextEditingController();
  final _msgCtrl = TextEditingController();
  final _footerCtrl = TextEditingController();
  final _urlCtrl = TextEditingController();

  bool _crimsonPreview = true;
  bool _loading = true;
  bool _saving = false;
  bool _syncingRouter = false;
  bool _exporting = false;

  @override
  void initState() {
    super.initState();
    _loading = widget.autoLoad;
    if (widget.autoLoad) {
      _loadData();
    } else {
      _applyData(NovaExpiryPortalData.defaults());
    }
  }

  @override
  void dispose() {
    _netCtrl.dispose();
    _phoneCtrl.dispose();
    _waCtrl.dispose();
    _addrCtrl.dispose();
    _titleCtrl.dispose();
    _msgCtrl.dispose();
    _footerCtrl.dispose();
    _urlCtrl.dispose();
    super.dispose();
  }

  void _applyData(NovaExpiryPortalData d) {
    _netCtrl.text = d.networkName;
    _phoneCtrl.text = d.phone;
    _waCtrl.text = d.whatsapp;
    _addrCtrl.text = d.address;
    _titleCtrl.text = d.title;
    _msgCtrl.text = d.message;
    _footerCtrl.text = d.footerNote;
    _urlCtrl.text = d.portalUrl;
    _crimsonPreview = d.crimsonStyle;
  }

  NovaExpiryPortalData _currentData() => NovaExpiryPortalData(
        networkName: _netCtrl.text.trim().isNotEmpty ? _netCtrl.text.trim() : 'SAIF.NET',
        phone: _phoneCtrl.text.trim(),
        whatsapp: _waCtrl.text.trim(),
        address: _addrCtrl.text.trim(),
        title: _titleCtrl.text.trim().isNotEmpty ? _titleCtrl.text.trim() : 'انتهت صلاحية اشتراك الإنترنت',
        message: _msgCtrl.text.trim(),
        footerNote: _footerCtrl.text.trim(),
        portalUrl: _urlCtrl.text.trim(),
        crimsonStyle: _crimsonPreview,
      );

  Future<void> _loadData() async {
    final data = await NovaExpiryPortalData.load();
    if (!mounted) return;
    setState(() {
      _applyData(data);
      _loading = false;
    });
  }

  Future<void> _saveData() async {
    if (_saving) return;
    final d = _currentData();
    if (d.networkName.isEmpty || d.phone.isEmpty) {
      showNovaToast(context, 'أدخل اسم الشبكة ورقم الهاتف للاتصال المباشر أولاً', error: true);
      return;
    }
    _hHeavy();
    setState(() => _saving = true);
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(kNovaExpiryPortalPrefsKey, jsonEncode(d.toMap()));
      await RouterStore.setNetworkName(d.networkName);
      if (mounted) {
        showNovaToast(context, 'تم حفظ بيانات صفحة التنبيه بنجاح ✓');
      }
    } catch (e) {
      if (mounted) showNovaToast(context, 'تعذر الحفظ: $e', error: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String _buildPortalHtml(NovaExpiryPortalData d) {
    final callPhone = d.phone.trim();
    final waPhone = _cleanPhoneDigits(d.whatsapp.trim().isNotEmpty ? d.whatsapp : d.phone);
    final hdrBg = d.crimsonStyle
        ? 'linear-gradient(135deg,#dc2626,#991b1b)'
        : 'linear-gradient(135deg,#c9a252,#7a5a18)';
    final titleCol = d.crimsonStyle ? '#fbbf24' : '#f6e4b0';

    return '''<!DOCTYPE html>
<html lang="ar" dir="rtl">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>${_escHtml(d.networkName)} - ${_escHtml(d.title)}</title>
<style>
*{box-sizing:border-box;font-family:system-ui,-apple-system,"Segoe UI",Tahoma,sans-serif}
body{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;background:radial-gradient(circle at top,#141b2d,#06080f);color:#f3f4f6;padding:16px}
.card{width:100%;max-width:410px;background:#0e1424;border:1px solid rgba(255,255,255,.12);border-radius:24px;overflow:hidden;box-shadow:0 24px 60px rgba(0,0,0,.65)}
.hdr{background:$hdrBg;padding:24px 18px 18px;text-align:center}
.ico{width:56px;height:56px;margin:0 auto 10px;border-radius:16px;background:rgba(255,255,255,.18);border:1px solid rgba(255,255,255,.35);display:flex;align-items:center;justify-content:center;font-size:28px}
.net{font-size:22px;font-weight:900;color:#fff;letter-spacing:.5px}
.badge{display:inline-block;margin-top:6px;padding:4px 14px;border-radius:99px;background:rgba(0,0,0,.3);color:#fff;font-size:12px;font-weight:700}
.body{padding:18px}
h1{margin:0 0 12px;text-align:center;color:$titleCol;font-size:19px}
.box{background:#141d31;border:1px solid rgba(255,255,255,.08);border-radius:16px;padding:14px;text-align:center;line-height:1.7;font-size:14px;margin-bottom:11px}
.addr{color:#93c5fd;font-weight:700;font-size:13px;margin-bottom:4px}
.ph-row{display:flex;align-items:center;justify-content:space-between;background:#11192b;border:1px dashed rgba(255,255,255,.16);border-radius:14px;padding:10px 14px;margin-bottom:12px}
.ph-num{direction:ltr;font-weight:900;font-size:16px;color:#60a5fa;text-decoration:none}
.btn{display:block;width:100%;text-align:center;text-decoration:none;padding:13px;border-radius:14px;font-weight:800;font-size:15px;margin-bottom:9px;color:#fff}
.call{background:linear-gradient(135deg,#3b82f6,#4f46e5)}
.wa{background:linear-gradient(135deg,#16a34a,#15803d)}
.foot{border-top:1px solid rgba(255,255,255,.08);padding:12px 16px;text-align:center;font-size:12px;color:#9ca3af}
</style>
</head>
<body>
<div class="card">
  <div class="hdr">
    <div class="ico">⚠️</div>
    <div class="net">${_escHtml(d.networkName)}</div>
    <div class="badge">تنبيه من إدارة الشبكة</div>
  </div>
  <div class="body">
    <h1>${_escHtml(d.title)}</h1>
    <div class="box">${_escHtml(d.message)}</div>
    ${d.address.isNotEmpty ? '<div class="box"><div class="addr">📍 العنوان / مركز الدفع</div><div>${_escHtml(d.address)}</div></div>' : ''}
    ${callPhone.isNotEmpty ? '<div class="ph-row"><span>📞 رقم الإدارة:</span><a class="ph-num" href="tel:${_escHtml(callPhone)}">${_escHtml(callPhone)}</a></div>' : ''}
    ${callPhone.isNotEmpty ? '<a class="btn call" href="tel:${_escHtml(callPhone)}">📞 اتصال بالإدارة الآن</a>' : ''}
    ${waPhone.isNotEmpty ? '<a class="btn wa" href="https://wa.me/$waPhone?text=${Uri.encodeComponent('مرحباً إدارة ${d.networkName}، أرغب بتجديد اشتراك الإنترنت')}">💬 مراسلة عبر واتساب</a>' : ''}
  </div>
  <div class="foot">${_escHtml(d.footerNote)}</div>
</div>
</body>
</html>''';
  }

  Future<void> _exportHtmlFile() async {
    if (_exporting) return;
    _hHeavy();
    setState(() => _exporting = true);
    try {
      final d = _currentData();
      await _saveData();
      final html = _buildPortalHtml(d);
      final dir = await getTemporaryDirectory();
      final f = File('${dir.path}/nova_expired_${fmtDateIso(DateTime.now())}.html');
      await f.writeAsString(html);
      await Share.shareXFiles(
        [XFile(f.path)],
        text: 'صفحة انتهاء الاشتراك الجاهزة لشبكة ${d.networkName} (nova_expired.html)',
      );
    } catch (e) {
      if (mounted) showNovaToast(context, 'تعذر تصدير ملف HTML: $e', error: true);
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _syncRedirectUrlToRouter() async {
    if (_syncingRouter) return;
    final url = _urlCtrl.text.trim();
    if (url.isEmpty) {
      showNovaToast(context, 'أدخل رابط صفحة التنبيه (Redirect URL) أولاً لتحديث التحويل على المايكروتك', error: true);
      return;
    }
    _hHeavy();
    await _saveData();
    setState(() => _syncingRouter = true);
    final api = MikroTikClient.instance;
    try {
      final cleanUrl = url.replaceFirst(RegExp(r'^https?://'), '');
      final acc = await api.command('/ip/proxy/access/print', {'.proplist': '.id,comment'});
      if (acc.ok) {
        for (final row in acc.rows) {
          if ((row['comment'] ?? '').trim() == kNovaProxyComment) {
            final id = row['.id'] ?? '';
            if (id.isNotEmpty) await api.command('/ip/proxy/access/remove', {'.id': id});
          }
        }
      }
      final r = await api.command('/ip/proxy/access/add', {
        'action': 'deny',
        'redirect-to': cleanUrl,
        'comment': kNovaProxyComment,
      });
      if (!r.ok) throw Exception(r.error);
      if (mounted) showNovaToast(context, 'تم تحديث رابط التحويل في Web Proxy المايكروتك إلى $cleanUrl ✓');
    } catch (e) {
      if (mounted) showNovaToast(context, 'فشل التحديث على الراوتر: ${e.toString().replaceFirst('Exception: ', '')}', error: true);
    } finally {
      if (mounted) setState(() => _syncingRouter = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final d = _currentData();

    return Scaffold(
      backgroundColor: pal.bg,
      body: NovaBackdrop(
        child: SafeArea(
          child: Column(
            children: [
              Container(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                decoration: BoxDecoration(
                  color: pal.bg.withAlpha(0xEA),
                  border: Border(bottom: BorderSide(color: pal.g2.withAlpha(0x2E), width: 1)),
                ),
                child: Row(
                  children: [
                    _TopBtn(icon: Icons.arrow_back_ios_new_rounded, onTap: () => Navigator.of(context).pop()),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('صفحة تنبيه العميل (انتهاء الاشتراك)', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 15.8, fontWeight: FontWeight.w800)),
                          Text('تخصيص البيانات + معاينة حية + تصدير HTML وربط الراوتر', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.muted, fontSize: 10.8)),
                        ],
                      ),
                    ),
                    _TopBtn(
                      icon: Icons.copy_rounded,
                      gold: true,
                      onTap: () async {
                        final link = _urlCtrl.text.trim();
                        if (link.isEmpty) {
                          showNovaToast(context, 'أدخل رابط صفحة التنبيه أولاً لنسخه');
                          return;
                        }
                        await copyToClipboard(link);
                        if (context.mounted) showNovaToast(context, 'تم نسخ رابط صفحة التنبيه ✓');
                      },
                    ),
                  ],
                ),
              ),

              Expanded(
                child: _loading
                    ? Center(child: CircularProgressIndicator(color: pal.g1))
                    : SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(14, 12, 14, 38),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _secTitle('بيانات صفحة التنبيه والاتصال للعميل', Icons.edit_note_rounded, pal),
                            NovaProCard(
                              radius: 22,
                              goldTint: true,
                              padding: const EdgeInsets.all(14),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  TextField(
                                    controller: _netCtrl,
                                    onChanged: (_) => setState(() {}),
                                    style: TextStyle(color: pal.text, fontSize: 14, fontWeight: FontWeight.w700),
                                    decoration: const InputDecoration(labelText: 'اسم الشبكة الظاهر للعميل *'),
                                  ),
                                  const SizedBox(height: 9),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Directionality(
                                          textDirection: TextDirection.ltr,
                                          child: TextField(
                                            controller: _phoneCtrl,
                                            keyboardType: TextInputType.phone,
                                            onChanged: (_) => setState(() {}),
                                            style: TextStyle(color: pal.text, fontSize: 13.5),
                                            decoration: const InputDecoration(labelText: 'رقم الهاتف (للاتصال المباشر) *'),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Directionality(
                                          textDirection: TextDirection.ltr,
                                          child: TextField(
                                            controller: _waCtrl,
                                            keyboardType: TextInputType.phone,
                                            onChanged: (_) => setState(() {}),
                                            style: TextStyle(color: pal.text, fontSize: 13.5),
                                            decoration: const InputDecoration(labelText: 'رقم الواتساب (اختياري)'),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 9),
                                  TextField(
                                    controller: _addrCtrl,
                                    onChanged: (_) => setState(() {}),
                                    style: TextStyle(color: pal.text, fontSize: 13.5),
                                    decoration: const InputDecoration(labelText: 'عنوان / مركز الدفع'),
                                  ),
                                  const SizedBox(height: 9),
                                  TextField(
                                    controller: _titleCtrl,
                                    onChanged: (_) => setState(() {}),
                                    style: TextStyle(color: pal.g1, fontSize: 13.5, fontWeight: FontWeight.w700),
                                    decoration: const InputDecoration(labelText: 'عنوان التنبيه'),
                                  ),
                                  const SizedBox(height: 9),
                                  TextField(
                                    controller: _msgCtrl,
                                    maxLines: 3,
                                    onChanged: (_) => setState(() {}),
                                    style: TextStyle(color: pal.text, fontSize: 13),
                                    decoration: const InputDecoration(labelText: 'رسالة التنبيه للعميل'),
                                  ),
                                  const SizedBox(height: 9),
                                  TextField(
                                    controller: _footerCtrl,
                                    onChanged: (_) => setState(() {}),
                                    style: TextStyle(color: pal.sub, fontSize: 12.5),
                                    decoration: const InputDecoration(labelText: 'ملاحظة التذييل السفلية'),
                                  ),
                                  const SizedBox(height: 9),
                                  Directionality(
                                    textDirection: TextDirection.ltr,
                                    child: TextField(
                                      controller: _urlCtrl,
                                      onChanged: (_) => setState(() {}),
                                      style: TextStyle(color: pal.sky, fontSize: 12.5),
                                      decoration: const InputDecoration(
                                        labelText: 'رابط صفحة التنبيه للتحويل (Redirect URL)',
                                        hintText: 'alftec.net/expired أو 192.168.88.1/expired.html',
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 12),
                                  _PortalBtn(
                                    label: 'حفظ البيانات والتعديلات',
                                    icon: Icons.save_rounded,
                                    primary: true,
                                    loading: _saving,
                                    onTap: _saveData,
                                  ),
                                ],
                              ),
                            ),

                            const SizedBox(height: 18),

                            Row(
                              children: [
                                Expanded(child: _secTitle('معاينة صفحة تنبيه العميل (Live Preview)', Icons.visibility_rounded, pal)),
                                InkWell(
                                  onTap: () {
                                    _hTap();
                                    setState(() => _crimsonPreview = !_crimsonPreview);
                                  },
                                  borderRadius: BorderRadius.circular(99),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                    decoration: BoxDecoration(color: pal.pill, borderRadius: BorderRadius.circular(99), border: Border.all(color: pal.g1.withAlpha(0x36))),
                                    child: Text(_crimsonPreview ? 'نمط أحمر كلاسيكي' : 'نمط Nova ذهبي', style: TextStyle(color: pal.g1, fontSize: 10.5, fontWeight: FontWeight.w700)),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            _buildLiveClientPreview(d, pal),

                            const SizedBox(height: 14),

                            Row(
                              children: [
                                Expanded(
                                  child: _PortalBtn(
                                    label: 'تصدير HTML جاهز',
                                    icon: Icons.code_rounded,
                                    loading: _exporting,
                                    onTap: _exportHtmlFile,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: _PortalBtn(
                                    label: 'تحديث التحويل بالراوتر',
                                    icon: Icons.router_rounded,
                                    gradient: pal.okGrad,
                                    textColor: Colors.white,
                                    loading: _syncingRouter,
                                    onTap: _syncRedirectUrlToRouter,
                                  ),
                                ),
                              ],
                            ),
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

  Widget _buildLiveClientPreview(NovaExpiryPortalData d, NovaPalette pal) {
    final hdrGrad = _crimsonPreview
        ? const LinearGradient(begin: Alignment.topRight, end: Alignment.bottomLeft, colors: [Color(0xFFE02424), Color(0xFF9B1C1C)])
        : pal.gold;
    final hdrFg = _crimsonPreview ? Colors.white : pal.gDark;
    final phoneDisplay = d.phone.isNotEmpty ? d.phone : '0994xxxxxx';

    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF0E1424),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: _crimsonPreview ? const Color(0x45EF4444) : pal.g1.withAlpha(0x4D), width: 1.2),
        boxShadow: novaDepth(pal),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(16, 20, 16, 16),
            decoration: BoxDecoration(gradient: hdrGrad),
            child: Column(
              children: [
                Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    color: Colors.white.withAlpha(0x28),
                    borderRadius: BorderRadius.circular(15),
                    border: Border.all(color: Colors.white.withAlpha(0x55)),
                  ),
                  child: Icon(Icons.warning_amber_rounded, color: _crimsonPreview ? const Color(0xFFFDE047) : pal.gDark, size: 30),
                ),
                const SizedBox(height: 10),
                Text(d.networkName, style: TextStyle(color: hdrFg, fontSize: 20, fontWeight: FontWeight.w900)),
                const SizedBox(height: 5),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 3.5),
                  decoration: BoxDecoration(color: Colors.black.withAlpha(0x44), borderRadius: BorderRadius.circular(99)),
                  child: const Text('تنبيه من إدارة الشبكة', style: TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.w700)),
                ),
              ],
            ),
          ),

          Padding(
            padding: const EdgeInsets.all(15),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  d.title,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: _crimsonPreview ? const Color(0xFFFBBF24) : pal.g1, fontSize: 17, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFF141D31),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: Colors.white.withAlpha(0x16)),
                  ),
                  child: Text(
                    d.message,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Color(0xFFE5E7EB), fontSize: 12.5, height: 1.65),
                  ),
                ),
                if (d.address.isNotEmpty) ...[
                  const SizedBox(height: 9),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: const Color(0xFF141D31),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: Colors.white.withAlpha(0x14)),
                    ),
                    child: Column(
                      children: [
                        const Text('📍 العنوان / مركز الدفع', style: TextStyle(color: Color(0xFF93C5FD), fontSize: 11.5, fontWeight: FontWeight.w700)),
                        const SizedBox(height: 3),
                        Text(d.address, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600)),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 9),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: const Color(0xFF11192B),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: Colors.white.withAlpha(0x20)),
                  ),
                  child: Row(
                    children: [
                      const Text('📞 رقم الإدارة:', style: TextStyle(color: Color(0xFFCBD5E1), fontSize: 12)),
                      const Spacer(),
                      _Ltr(phoneDisplay, style: const TextStyle(color: Color(0xFF60A5FA), fontSize: 14.5, fontWeight: FontWeight.w900)),
                      const SizedBox(width: 10),
                      InkWell(
                        onTap: () async {
                          await copyToClipboard(phoneDisplay);
                          if (mounted) showNovaToast(context, 'تم نسخ الرقم $phoneDisplay ✓');
                        },
                        borderRadius: BorderRadius.circular(8),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                          decoration: BoxDecoration(color: Colors.white.withAlpha(0x18), borderRadius: BorderRadius.circular(8)),
                          child: const Text('نسخ', style: TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700)),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                InkWell(
                  onTap: d.phone.isEmpty ? null : () => openExternalUrl('tel:${d.phone}'),
                  borderRadius: BorderRadius.circular(13),
                  child: Container(
                    height: 43,
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(colors: [Color(0xFF3B82F6), Color(0xFF4F46E5)]),
                      borderRadius: BorderRadius.circular(13),
                    ),
                    child: const Center(
                      child: Text('📞 اتصال بالإدارة الآن', style: TextStyle(color: Colors.white, fontSize: 13.5, fontWeight: FontWeight.w800)),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                InkWell(
                  onTap: () {
                    final wp = _cleanPhoneDigits(d.whatsapp.isNotEmpty ? d.whatsapp : d.phone);
                    if (wp.isEmpty) return;
                    openExternalUrl('https://wa.me/$wp');
                  },
                  borderRadius: BorderRadius.circular(13),
                  child: Container(
                    height: 43,
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(colors: [Color(0xFF16A34A), Color(0xFF15803D)]),
                      borderRadius: BorderRadius.circular(13),
                    ),
                    child: const Center(
                      child: Text('💬 مراسلة عبر واتساب', style: TextStyle(color: Colors.white, fontSize: 13.5, fontWeight: FontWeight.w800)),
                    ),
                  ),
                ),
              ],
            ),
          ),

          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: Colors.black.withAlpha(0x38),
              border: Border(top: BorderSide(color: Colors.white.withAlpha(0x14))),
            ),
            child: Text(
              d.footerNote,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Color(0xFF9CA3AF), fontSize: 11.2, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  Widget _secTitle(String t, IconData ic, NovaPalette pal) => Padding(
        padding: const EdgeInsets.only(bottom: 8, right: 2),
        child: Row(
          children: [
            Icon(ic, color: pal.g1, size: 18),
            const SizedBox(width: 7),
            Flexible(child: Text(t, style: TextStyle(color: pal.g1, fontSize: 13.8, fontWeight: FontWeight.w800))),
          ],
        ),
      );
}

class _Ltr extends StatelessWidget {
  final String text;
  final TextStyle? style;
  const _Ltr(this.text, {this.style});

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Text(text, style: (style ?? const TextStyle()).copyWith(fontFeatures: const [ui.FontFeature.tabularFigures()])),
    );
  }
}

class _TopBtn extends StatelessWidget {
  final IconData icon;
  final bool gold;
  final VoidCallback? onTap;
  const _TopBtn({required this.icon, this.gold = false, this.onTap});

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    return InkWell(
      onTap: onTap == null
          ? null
          : () {
              _hTap();
              onTap!();
            },
      borderRadius: BorderRadius.circular(13),
      child: Container(
        width: 38,
        height: 38,
        decoration: BoxDecoration(
          gradient: gold ? pal.gold : pal.cardBg,
          borderRadius: BorderRadius.circular(13),
          border: gold ? null : Border.all(color: pal.g1.withAlpha(0x32)),
        ),
        child: Icon(icon, size: 18.5, color: gold ? pal.gDark : pal.g1),
      ),
    );
  }
}

class _PortalBtn extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool primary;
  final bool loading;
  final Gradient? gradient;
  final Color? textColor;
  final VoidCallback? onTap;

  const _PortalBtn({
    required this.label,
    required this.icon,
    this.primary = false,
    this.loading = false,
    this.gradient,
    this.textColor,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final grad = gradient ?? (primary ? pal.gold : null);
    final fg = textColor ?? (primary ? pal.gDark : pal.g1);
    return Opacity(
      opacity: (onTap == null && !loading) ? 0.45 : 1.0,
      child: InkWell(
        onTap: loading || onTap == null
            ? null
            : () {
                _hTap();
                onTap!();
              },
        borderRadius: BorderRadius.circular(15),
        child: Container(
          height: 45,
          decoration: BoxDecoration(
            gradient: grad,
            color: grad == null ? pal.pill : null,
            borderRadius: BorderRadius.circular(15),
            border: grad != null ? null : Border.all(color: pal.g1.withAlpha(0x32)),
          ),
          child: Center(
            child: loading
                ? SizedBox(width: 19, height: 19, child: CircularProgressIndicator(strokeWidth: 2.2, color: fg))
                : Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(icon, color: fg, size: 17.5),
                        const SizedBox(width: 6),
                        Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: fg, fontSize: 12.4, fontWeight: FontWeight.w800))),
                      ],
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}
