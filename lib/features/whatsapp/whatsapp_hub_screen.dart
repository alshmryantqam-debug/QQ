import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/mikrotik/mikrotik_client.dart';
import '../../core/storage/nova_db.dart';
import '../../core/storage/router_store.dart';
import '../../core/theme/nova_theme.dart';
import '../../core/theme/nova_theme_pro.dart';
import '../../core/utils/router_parsers.dart';

/// ============================================================================
/// NOVA WHATSAPP COMMAND STUDIO — "المجنون المنطقي"
/// File: lib/features/whatsapp/whatsapp_hub_screen.dart
///
/// Realistic, zero-ban, ultra-fast WhatsApp operations engine for MikroTik ISPs:
///  • 100% reactive to all 4 NovaThemePro palettes + NovaBackdrop + novaDepth
///  • 4 Pro Command Tabs:
///      1) Turbo Campaign Queue (طابور الإرسال السريع):
///         - Auto-prioritizes Expired, Expiring Soon (<=3d), Offline Now,
///           Whole Tower Outage Broadcast, or All Subscribers
///         - Big "Next Subscriber" Focus Launcher Card: tap Send -> opens wa.me
///           with personalized text -> automatically stamps Sent Today & advances
///           to the next subscriber when you return!
///         - Inline "+ رقم" quick phone entry directly on cards missing a phone
///         - 1-Tap 3.0x VIP PNG Card (Statement / Renewal Reminder / Welcome)
///      2) Smart Templates & Live Chat Bubble Preview (القوالب الذكية):
///         - 6 editable saved templates (Reminder, Urgent Warning, Tower Outage,
///           Service Restored, Welcome Credentials, General Promo)
///         - 1-Tap variable insertion chips ({name}, {user}, {pass}, {profile},
///           {price}, {date}, {days}, {tower}, {net}, {pay})
///         - Authentic live WhatsApp dark-mode chat bubble preview rendered with
///           a real subscriber's live RouterOS data!
///         - Configurable Country Code (default 963) + Payment / ShamCash note
///      3) VIP Statement & Reminder PNG Studio (بطاقات VIP):
///         - Generates 3.0x high-res metallic PNG cards ready for WhatsApp:
///           Renewal Reminder, Account Statement (with last NovaDb payment),
///           and Welcome Credentials Card!
///      4) Phonebook Radar & Auto-Harvester (فاحص الأرقام):
///         - Scans MikroTik comments for embedded phone numbers and imports them
///           into NovaDb in 1 tap!
///         - Missing-phone radar with inline fast editor + Sent-Today audit log
/// ============================================================================

const String _kWaTemplatesKey = 'nova_wa_templates_v2';
const String _kWaSentLogKey = 'nova_wa_sent_log_v2';
const String _kWaCountryKey = 'nova_wa_country_v2';
const String _kWaPayNoteKey = 'nova_wa_pay_note_v2';
const String _kWaAutoCfgKey = 'nova_wa_automation_v1';

enum _TplId { reminder, urgent, outage, restored, welcome, broadcast }

const Map<_TplId, String> _kTplTitles = {
  _TplId.reminder: 'تذكير تجديد',
  _TplId.urgent: 'إنذار قبل الفصل',
  _TplId.outage: 'صيانة / انقطاع برج',
  _TplId.restored: 'عودة الخدمة',
  _TplId.welcome: 'ترحيب وبيانات دخول',
  _TplId.broadcast: 'عرض / إعلان عام',
};

const Map<_TplId, String> _kDefaultTemplates = {
  _TplId.reminder:
      'السلام عليكم {name} 🌿\nنودّ تذكيرك بأن اشتراك الإنترنت في شبكة *{net}* للحساب (`{user}` - باقة {profile}) ينتهي بتاريخ *{date}* ({days}).\nقيمة التجديد: *{price}*\n{pay}\nشكراً لثقتك بنا 💛',
  _TplId.urgent:
      'تنبيه هام للأخ {name} ⚠️\nاشتراكك في شبكة *{net}* (`{user}`) منتهي الصلاحية منذ *{date}*.\nيرجى تسديد الاشتراك ({price}) اليوم لتجنّب توقّف الخدمة تلقائياً.\n{pay}',
  _TplId.outage:
      'إشعار صيانة — شبكة *{net}* 🔧\nالأخ {name}، نعتذر عن توقّف مؤقت في قطاع *{tower}* بسبب أعمال صيانة وتطوير لرفع جودة الإشارة.\nسيتم إعادة الخدمة بأسرع وقت ممكن. نشكر تفهّمك 🙏',
  _TplId.restored:
      'الأخ {name} ✅\nتمت إعادة الخدمة على قطاع *{tower}* بنجاح في شبكة *{net}*.\nفي حال لم يعد الإنترنت لديك يرجى إعادة تشغيل الراوتر المنزلي لمدة دقيقة. نتمنى لك تصفحاً ممتعاً 💛',
  _TplId.welcome:
      'أهلاً بك {name} في عائلة *{net}* 🎉\nتم تفعيل اشتراكك بنجاح:\n• اسم المستخدم: `{user}`\n• كلمة السر: `{pass}`\n• الباقة: {profile}\n• تاريخ الانتهاء: {date}\nنحن بخدمتك دائماً ✨',
  _TplId.broadcast:
      'تحية طيبة {name} ✨\nإعلان خاص من إدارة *{net}*:\nيتوفر لدينا الآن ترقية فورية لباقات السرعة العالية مع استقرار ممتاز للألعاب والبث.\nتواصل معنا هنا للتفعيل الفوري 🚀',
};

class _WaSub {
  final String id;
  final String username;
  final String password;
  final String fullName;
  final String profile;
  final String price;
  final String tower;
  final String expiry;
  final String rawComment;
  final bool disabled;
  final bool online;
  final String activeIp;
  final ExpiryKind expiryKind;
  final int? daysDelta; // negative = expired X days ago, 0 = today, positive = X days left

  String phone;
  final String harvestedPhone; // found inside MikroTik comment but not yet saved in NovaDb

  _WaSub({
    required this.id,
    required this.username,
    required this.password,
    required this.fullName,
    required this.profile,
    required this.price,
    required this.tower,
    required this.expiry,
    required this.rawComment,
    required this.disabled,
    required this.online,
    required this.activeIp,
    required this.expiryKind,
    required this.daysDelta,
    required this.phone,
    required this.harvestedPhone,
  });

  String get displayName => fullName.isNotEmpty ? fullName : username;
  bool get hasPhone => phone.replaceAll(RegExp(r'\D'), '').length >= 8;

  String get daysLabelAr {
    final d = daysDelta;
    if (d == null) return 'غير محدد';
    if (d < 0) return 'منتهي منذ ${-d} يوم';
    if (d == 0) return 'ينتهي اليوم';
    if (d == 1) return 'متبقي يوم واحد';
    return 'متبقي $d أيام';
  }
}

class _SentLogEntry {
  final String username;
  final String displayName;
  final String templateTitle;
  final String dateIso;
  final String timeHm;

  const _SentLogEntry({
    required this.username,
    required this.displayName,
    required this.templateTitle,
    required this.dateIso,
    required this.timeHm,
  });

  Map<String, dynamic> toMap() => {
        'u': username,
        'n': displayName,
        't': templateTitle,
        'd': dateIso,
        'h': timeHm,
      };

  factory _SentLogEntry.fromMap(Map<String, dynamic> m) => _SentLogEntry(
        username: (m['u'] ?? '').toString(),
        displayName: (m['n'] ?? '').toString(),
        templateTitle: (m['t'] ?? '').toString(),
        dateIso: (m['d'] ?? '').toString(),
        timeHm: (m['h'] ?? '').toString(),
      );
}

int? _calcDaysDelta(String expiryIso) {
  final s = expiryIso.trim();
  if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(s)) return null;
  final dt = DateTime.tryParse(s);
  if (dt == null) return null;
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final target = DateTime(dt.year, dt.month, dt.day);
  return target.difference(today).inDays;
}

String _extractPhoneFromText(String raw) {
  final m = RegExp(r'(?:\+?963|00963|0)?[\s-]?9\d{2}[\s-]?\d{3}[\s-]?\d{3}').firstMatch(raw);
  if (m != null) {
    final digits = m.group(0)!.replaceAll(RegExp(r'\D'), '');
    if (digits.length >= 9) return digits;
  }
  final generic = RegExp(r'\b0?\d{9,12}\b').firstMatch(raw);
  if (generic != null) {
    final v = generic.group(0)!;
    // avoid matching dates or IP-like numbers
    if (!v.startsWith('202')) return v;
  }
  return '';
}

String _normalizeWaPhone(String raw, String countryCode) {
  var d = raw.replaceAll(RegExp(r'\D'), '');
  if (d.isEmpty) return '';
  if (d.startsWith('00')) d = d.substring(2);
  final cc = countryCode.replaceAll(RegExp(r'\D'), '');
  if (cc.isNotEmpty) {
    if (d.startsWith('0') && !d.startsWith(cc)) {
      d = '$cc${d.substring(1)}';
    } else if (!d.startsWith(cc) && d.length == 9 && d.startsWith('9')) {
      d = '$cc$d';
    }
  }
  return d;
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

class WhatsappHubScreen extends StatefulWidget {
  final bool autoLoad;
  const WhatsappHubScreen({super.key, this.autoLoad = true});

  @override
  State<WhatsappHubScreen> createState() => _WhatsappHubScreenState();
}

class _WhatsappHubScreenState extends State<WhatsappHubScreen> {
  // 0: Linking & Automation (#1), 1: Turbo Queue, 2: Templates & Preview, 3: VIP PNG Cards, 4: Phonebook & Log
  int _tab = 0;

  // Section #1: WhatsApp Linking & Automation state
  final _gwUrlCtrl = TextEditingController();
  final _gwKeyCtrl = TextEditingController();
  final _gwInstCtrl = TextEditingController(text: 'saif_net');
  final _pairPhoneCtrl = TextEditingController();
  final _testPhoneCtrl = TextEditingController();
  final _beforeDaysCtrl = TextEditingController(text: '3');

  bool _waGatewayConnected = false;
  String _waGatewayStatusText = 'وضع الإرسال المباشر (wa.me)';
  Uint8List? _qrPngBytes;
  String _pairingCode = '';
  bool _showGatewayConfig = false;
  bool _linkBusy = false;
  bool _testSendBusy = false;
  bool _batchRunning = false;
  int _batchDone = 0;
  int _batchTotal = 0;

  bool _autoEnabled = false;
  bool _autoOnExpire = true;
  bool _autoOnPayment = true;
  bool _autoOnRenew = true;
  bool _autoBeforeExpiry = true;
  int _autoBeforeDays = 3;

  bool _loading = true;
  bool _busy = false;
  String _error = '';

  String _networkName = 'SAIF.NET';
  String _countryCode = '963';
  String _payNote = 'الدفع عبر شام كاش أو نقداً لدى الإدارة.';

  List<_WaSub> _subs = [];
  List<String> _towers = [];
  List<PaymentRecord> _payments = [];

  // Campaign Queue filters
  String _segment = 'due'; // due | expired | soon | offline | tower | all
  String _selectedTower = '';
  bool _hideSentToday = true;
  final _searchCtrl = TextEditingController();

  // Templates state
  _TplId _activeTpl = _TplId.reminder;
  final Map<_TplId, String> _templates = Map<_TplId, String>.from(_kDefaultTemplates);
  final _tplEditorCtrl = TextEditingController();
  final _countryCtrl = TextEditingController(text: '963');
  final _payNoteCtrl = TextEditingController();

  // Sent-Today log
  List<_SentLogEntry> _sentLog = [];

  // VIP PNG Studio state
  _WaSub? _cardTarget;
  int _cardMode = 0; // 0: Renewal Reminder, 1: Account Statement, 2: Welcome Credentials
  final GlobalKey _vipCardKey = GlobalKey();
  bool _sharingCard = false;

  // Phonebook Radar search
  final _phoneSearchCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _loading = widget.autoLoad;
    if (widget.autoLoad) {
      _initAndLoad();
    }
  }

  @override
  void dispose() {
    _gwUrlCtrl.dispose();
    _gwKeyCtrl.dispose();
    _gwInstCtrl.dispose();
    _pairPhoneCtrl.dispose();
    _testPhoneCtrl.dispose();
    _beforeDaysCtrl.dispose();
    _searchCtrl.dispose();
    _tplEditorCtrl.dispose();
    _countryCtrl.dispose();
    _payNoteCtrl.dispose();
    _phoneSearchCtrl.dispose();
    super.dispose();
  }

  Future<void> _initAndLoad() async {
    await _loadPrefs();
    await _loadRouterData();
  }

  Future<void> _loadPrefs() async {
    try {
      final net = await RouterStore.getNetworkName();
      final sp = await SharedPreferences.getInstance();
      final cc = (sp.getString(_kWaCountryKey) ?? '963').trim();
      final pay = sp.getString(_kWaPayNoteKey) ?? _payNote;

      final rawTpls = sp.getString(_kWaTemplatesKey);
      if (rawTpls != null && rawTpls.isNotEmpty) {
        final decoded = jsonDecode(rawTpls);
        if (decoded is Map) {
          for (final id in _TplId.values) {
            final v = decoded[id.name]?.toString();
            if (v != null && v.trim().isNotEmpty) _templates[id] = v;
          }
        }
      }

      final rawLog = sp.getString(_kWaSentLogKey);
      final parsedLog = <_SentLogEntry>[];
      if (rawLog != null && rawLog.isNotEmpty) {
        final decoded = jsonDecode(rawLog);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is Map) {
              parsedLog.add(_SentLogEntry.fromMap(Map<String, dynamic>.from(item)));
            }
          }
        }
      }

      if (mounted) {
        setState(() {
          if (net.trim().isNotEmpty) _networkName = net.trim();
          _countryCode = cc.isNotEmpty ? cc : '963';
          _payNote = pay;
          _countryCtrl.text = _countryCode;
          _payNoteCtrl.text = _payNote;
          _tplEditorCtrl.text = _templates[_activeTpl] ?? '';
          _sentLog = parsedLog;
        });
      }

      final rawAuto = sp.getString(_kWaAutoCfgKey);
      if (rawAuto != null && rawAuto.isNotEmpty) {
        final am = jsonDecode(rawAuto);
        if (am is Map && mounted) {
          setState(() {
            _gwUrlCtrl.text = (am['gwUrl'] ?? '').toString().trim();
            _gwKeyCtrl.text = (am['gwKey'] ?? '').toString().trim();
            final inst = (am['gwInst'] ?? '').toString().trim();
            if (inst.isNotEmpty) _gwInstCtrl.text = inst;
            _pairPhoneCtrl.text = (am['pairPhone'] ?? '').toString().trim();
            _autoEnabled = am['autoOn'] == true;
            _autoOnExpire = am['onExpire'] != false;
            _autoOnPayment = am['onPay'] != false;
            _autoOnRenew = am['onRenew'] != false;
            _autoBeforeExpiry = am['beforeExp'] != false;
            _autoBeforeDays = (int.tryParse((am['days'] ?? '3').toString()) ?? 3).clamp(1, 30);
            _beforeDaysCtrl.text = '$_autoBeforeDays';
            if (_gwUrlCtrl.text.isNotEmpty) {
              _waGatewayStatusText = 'بوابة محفوظة — اضغط فحص أو ربط';
            }
          });
        }
      }
    } catch (_) {
      _tplEditorCtrl.text = _templates[_activeTpl] ?? '';
    }
  }

  Future<void> _saveTemplatesAndPrefs() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final map = {for (final e in _templates.entries) e.key.name: e.value};
      await sp.setString(_kWaTemplatesKey, jsonEncode(map));
      await sp.setString(_kWaCountryKey, _countryCode);
      await sp.setString(_kWaPayNoteKey, _payNote);
    } catch (_) {}
  }

  Future<void> _saveSentLog() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final keep = _sentLog.take(250).map((e) => e.toMap()).toList();
      await sp.setString(_kWaSentLogKey, jsonEncode(keep));
    } catch (_) {}
  }

  Future<void> _loadRouterData() async {
    setState(() {
      _loading = true;
      _error = '';
    });
    final api = MikroTikClient.instance;
    try {
      final secRes = await api.command('/ppp/secret/print', {'.proplist': '.id,name,password,profile,disabled,comment'});
      if (!secRes.ok) {
        if (mounted) {
          setState(() {
            _error = secRes.error;
            _loading = false;
          });
        }
        return;
      }
      final actRes = await api.command('/ppp/active/print', {'.proplist': 'name,address'});
      final meta = await NovaDb.instance.getAllMeta();
      final customTowers = await NovaDb.instance.getCustomTowers();
      final pays = await NovaDb.instance.getPayments(limit: 800);

      if (!mounted) return;

      final actMap = {for (final a in actRes.rows) (a['name'] ?? '').trim(): (a['address'] ?? '').trim()};
      final towerSet = <String>{...customTowers};
      final list = <_WaSub>[];

      for (final r in secRes.rows) {
        final u = (r['name'] ?? '').trim();
        if (u.isEmpty) continue;
        final cmt = (r['comment'] ?? '').trim();
        final info = parseRouterComment(cmt, storedMeta: meta[u]);
        final ei = computeExpiryInfo(info.expiry);
        final delta = _calcDaysDelta(info.expiry);
        final savedPhone = (meta[u]?['phone'] ?? '').toString().trim();
        final harvested = savedPhone.isEmpty ? _extractPhoneFromText(cmt) : '';
        if (info.tower.isNotEmpty) towerSet.add(info.tower);

        list.add(_WaSub(
          id: r['.id'] ?? '',
          username: u,
          password: (r['password'] ?? '').trim(),
          fullName: info.fullName,
          profile: (r['profile'] ?? '').trim(),
          price: info.price.trim(),
          tower: info.tower.trim(),
          expiry: info.expiry.trim(),
          rawComment: cmt,
          disabled: isRouterTrue(r['disabled']),
          online: actMap.containsKey(u),
          activeIp: actMap[u] ?? '',
          expiryKind: ei.kind,
          daysDelta: delta,
          phone: savedPhone,
          harvestedPhone: harvested,
        ));
      }

      // Priority sort: Expired first -> Soon -> Offline -> Active
      int prio(_WaSub s) {
        if (s.disabled) return 5;
        if (s.expiryKind == ExpiryKind.expired) return 0;
        if (s.expiryKind == ExpiryKind.soon) return 1;
        if (!s.online) return 2;
        return 3;
      }

      list.sort((a, b) {
        final c = prio(a).compareTo(prio(b));
        if (c != 0) return c;
        return (a.daysDelta ?? 999).compareTo(b.daysDelta ?? 999);
      });

      final sortedTowers = towerSet.where((t) => t.isNotEmpty).toList()..sort();

      setState(() {
        _subs = list;
        _towers = sortedTowers;
        _payments = pays;
        if (_selectedTower.isEmpty && sortedTowers.isNotEmpty) {
          _selectedTower = sortedTowers.first;
        }
        if (_cardTarget == null && list.isNotEmpty) {
          _cardTarget = list.first;
        } else if (_cardTarget != null && list.isNotEmpty) {
          _cardTarget = list.firstWhere((e) => e.username == _cardTarget!.username, orElse: () => list.first);
        }
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _loading = false;
        });
      }
    }
  }

  String _todayIso() => fmtDateIso(DateTime.now());

  // Normalize phone numbers using the configured country code.
  String _normalizePhone(String raw) => _normalizeWaPhone(raw, _countryCode);

  Set<String> _sentTodaySet() {
    final today = _todayIso();
    return _sentLog.where((e) => e.dateIso == today).map((e) => e.username).toSet();
  }

  String _renderMessage(_WaSub s, [_TplId? tplOverride]) {
    final id = tplOverride ?? _activeTpl;
    final raw = _templates[id] ?? _kDefaultTemplates[id] ?? '';
    final priceTxt = s.price.isNotEmpty ? '${s.price}\$' : 'حسب الباقة';
    return raw
        .replaceAll('{name}', s.displayName)
        .replaceAll('{user}', s.username)
        .replaceAll('{pass}', s.password.isNotEmpty ? s.password : '—')
        .replaceAll('{profile}', s.profile.isNotEmpty ? s.profile : '—')
        .replaceAll('{price}', priceTxt)
        .replaceAll('{date}', s.expiry.isNotEmpty ? s.expiry : '—')
        .replaceAll('{days}', s.daysLabelAr)
        .replaceAll('{tower}', s.tower.isNotEmpty ? s.tower : 'الشبكة')
        .replaceAll('{net}', _networkName)
        .replaceAll('{pay}', _payNote);
  }

  Future<void> _sendToSub(_WaSub s, {_TplId? tplOverride}) async {
    _hHeavy();
    final tplId = tplOverride ?? _activeTpl;
    final msg = _renderMessage(s, tplId);
    final normPhone = _normalizeWaPhone(s.phone.isNotEmpty ? s.phone : s.harvestedPhone, _countryCode);

    bool launched = false;
    if (normPhone.length >= 9) {
      launched = await openExternalUrl('https://wa.me/$normPhone?text=${Uri.encodeComponent(msg)}');
    }

    if (!launched) {
      await copyToClipboard(msg);
      if (mounted) {
        showNovaToast(
          context,
          normPhone.isEmpty ? 'لا يوجد رقم لـ ${s.displayName} — نُسخت الرسالة' : 'تعذر فتح واتساب؛ نُسخت رسالة ${s.displayName}',
        );
      }
    } else if (mounted) {
      showNovaToast(context, 'فُتحت محادثة ${s.displayName}. أرسل الرسالة من واتساب؛ لم تُسجّل كمرسلة بعد.');
    }

    // Manual wa.me hand-off cannot confirm that the operator pressed Send.
    // Sent-Today is reserved for messages accepted by the configured gateway.
  }

  Future<void> _editSubPhone(_WaSub s) async {
    _hTap();
    final pal = NovaThemeScope.of(context);
    final ctrl = TextEditingController(text: s.phone.isNotEmpty ? s.phone : s.harvestedPhone);
    final saved = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        padding: EdgeInsets.fromLTRB(18, 12, 18, 22 + MediaQuery.of(ctx).viewInsets.bottom + MediaQuery.paddingOf(ctx).bottom),
        decoration: BoxDecoration(
          gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [pal.cardTop, pal.cardBot]),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
          border: Border(top: BorderSide(color: pal.g1.withAlpha(0x4D), width: 1.2)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(child: Container(width: 42, height: 4, decoration: BoxDecoration(color: const Color(0x26FFFFFF), borderRadius: BorderRadius.circular(4)))),
            const SizedBox(height: 14),
            Text('رقم واتساب المشترك', style: TextStyle(color: pal.g1, fontSize: 17.5, fontWeight: FontWeight.w700)),
            Text('${s.displayName} (${s.username})', style: TextStyle(color: pal.muted, fontSize: 12)),
            const SizedBox(height: 12),
            Directionality(
              textDirection: TextDirection.ltr,
              child: TextField(
                controller: ctrl,
                autofocus: true,
                keyboardType: TextInputType.phone,
                style: TextStyle(color: pal.text, fontSize: 16, letterSpacing: 1.2),
                decoration: const InputDecoration(
                  labelText: 'رقم الهاتف (مثال 0960663450)',
                  prefixIcon: Icon(Icons.phone_outlined),
                ),
              ),
            ),
            const SizedBox(height: 12),
            _WaBtn(
              label: 'حفظ الرقم في قاعدة بيانات Nova',
              icon: Icons.check_rounded,
              primary: true,
              onTap: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            ),
          ],
        ),
      ),
    );
    if (saved == null || !mounted) return;
    await NovaDb.instance.upsertMeta(s.username, {'phone': saved});
    setState(() => s.phone = saved);
    showNovaToast(context, 'تم حفظ رقم ${s.displayName} بنجاح ✓');
  }

  Future<void> _autoHarvestAllPhones() async {
    final harvestable = _subs.where((s) => !s.hasPhone && s.harvestedPhone.isNotEmpty).toList();
    if (harvestable.isEmpty) {
      showNovaToast(context, 'لا توجد أرقام إضافية داخل تعليقات الراوتر');
      return;
    }
    _hHeavy();
    setState(() => _busy = true);
    int count = 0;
    try {
      for (final s in harvestable) {
        await NovaDb.instance.upsertMeta(s.username, {'phone': s.harvestedPhone});
        s.phone = s.harvestedPhone;
        count++;
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        showNovaToast(context, 'تم استخراج وحفظ $count رقم هاتف تلقائياً من تعليقات الراوتر ⚡');
      }
    }
  }

  List<_WaSub> _queueList() {
    final sentToday = _sentTodaySet();
    final q = _searchCtrl.text.trim().toLowerCase();
    return _subs.where((s) {
      if (_segment == 'due') {
        if (s.disabled) return false;
        if (s.expiryKind != ExpiryKind.expired && s.expiryKind != ExpiryKind.soon) return false;
      } else if (_segment == 'expired') {
        if (s.disabled || s.expiryKind != ExpiryKind.expired) return false;
      } else if (_segment == 'soon') {
        if (s.disabled || s.expiryKind != ExpiryKind.soon) return false;
      } else if (_segment == 'offline') {
        if (s.disabled || s.online) return false;
      } else if (_segment == 'tower') {
        if (s.disabled || (_selectedTower.isNotEmpty && s.tower != _selectedTower)) return false;
      }
      if (_hideSentToday && sentToday.contains(s.username)) return false;
      if (q.isNotEmpty) {
        final hay = '${s.username} ${s.fullName} ${s.phone} ${s.tower} ${s.profile}'.toLowerCase();
        if (!hay.contains(q)) return false;
      }
      return true;
    }).toList();
  }

  Future<void> _shareVipCardPng(_WaSub s) async {
    if (_sharingCard) return;
    _hHeavy();
    setState(() => _sharingCard = true);
    try {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final boundary = _vipCardKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) return;
      final img = await boundary.toImage(pixelRatio: 3.0);
      final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
      if (bytes == null) return;
      final png = bytes.buffer.asUint8List();
      final caption = _renderMessage(
        s,
        _cardMode == 2 ? _TplId.welcome : (s.expiryKind == ExpiryKind.expired ? _TplId.urgent : _TplId.reminder),
      );
      final ok = await sharePngBytes(png, 'nova_wa_${s.username}.png', caption: caption);
      if (!ok && mounted) {
        await copyToClipboard(caption);
        showNovaToast(context, 'تم نسخ نص البطاقة للواتساب ✓');
      }
    } catch (_) {
      if (mounted) showNovaToast(context, 'تعذر تصدير الصورة', error: true);
    } finally {
      if (mounted) setState(() => _sharingCard = false);
    }
  }

  // ---------------------------------------------------------------------------
  // BUILD
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final sentToday = _sentTodaySet();
    final expCnt = _subs.where((s) => !s.disabled && s.expiryKind == ExpiryKind.expired).length;
    final soonCnt = _subs.where((s) => !s.disabled && s.expiryKind == ExpiryKind.soon).length;
    final withPhoneCnt = _subs.where((s) => s.hasPhone).length;

    return Scaffold(
      backgroundColor: pal.bg,
      body: NovaBackdrop(
        child: SafeArea(
          child: Column(
            children: [
              // ===============================================================
              // 1. SLEEK ZERO-BLUR HEADER (120FPS)
              // ===============================================================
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
                          Text('تكامل وأتمتة واتساب PRO', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 16.5, fontWeight: FontWeight.w800)),
                          Text(
                            'أُرسل اليوم ${sentToday.length} • $withPhoneCnt رقم جاهز • ${_waGatewayConnected ? 'البوابة متصلة ✓' : 'wa.me مباشر'}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: pal.muted, fontSize: 10.8),
                          ),
                        ],
                      ),
                    ),
                    _TopBtn(
                      icon: Icons.qr_code_2_rounded,
                      wa: true,
                      onTap: () {
                        _hTap();
                        setState(() => _tab = 0);
                      },
                    ),
                    const SizedBox(width: 6),
                    _TopBtn(icon: Icons.refresh_rounded, onTap: _loading ? null : _loadRouterData),
                  ],
                ),
              ),

              // ===============================================================
              // 2. 4-KPI INTERACTIVE WHATSAPP RADAR STRIP
              // ===============================================================
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
                child: Row(
                  children: [
                    _kpi('منتهي', '$expCnt', 'عاجل', pal.err, _tab == 1 && _segment == 'expired', () {
                      setState(() { _tab = 1; _segment = 'expired'; _activeTpl = _TplId.urgent; });
                    }, pal),
                    const SizedBox(width: 7),
                    _kpi('قريب الانتهاء', '$soonCnt', 'تذكير', pal.warn, _tab == 1 && _segment == 'soon', () {
                      setState(() { _tab = 1; _segment = 'soon'; _activeTpl = _TplId.reminder; });
                    }, pal),
                    const SizedBox(width: 7),
                    _kpi('أُرسل اليوم', '${sentToday.length}', 'مكتمل', pal.ok, _tab == 4, () {
                      setState(() => _tab = 4);
                    }, pal),
                    const SizedBox(width: 7),
                    _kpi('أرقام جاهزة', '$withPhoneCnt', 'من ${_subs.length}', pal.g1, _tab == 4, () {
                      setState(() => _tab = 4);
                    }, pal),
                  ],
                ),
              ),

              // ===============================================================
              // 3. 5-TAB COMMAND DOCK (Includes #1 Linking & Automation!)
              // ===============================================================
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
                child: Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: pal.input,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: pal.g1.withAlpha(0x24)),
                  ),
                  child: Row(
                    children: [
                      _tabChip(0, 'الربط', Icons.link_rounded, pal),
                      _tabChip(1, 'الطابور', Icons.bolt_rounded, pal),
                      _tabChip(2, 'القوالب', Icons.chat_bubble_outline_rounded, pal),
                      _tabChip(3, 'VIP', Icons.badge_outlined, pal),
                      _tabChip(4, 'الأرقام', Icons.contact_phone_outlined, pal),
                    ],
                  ),
                ),
              ),

              if (_error.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                    decoration: BoxDecoration(color: pal.errBg, borderRadius: BorderRadius.circular(14)),
                    child: Row(
                      children: [
                        Icon(Icons.warning_amber_rounded, color: pal.err, size: 18),
                        const SizedBox(width: 8),
                        Expanded(child: Text(_error, style: TextStyle(color: pal.err, fontSize: 12))),
                        TextButton(onPressed: _loadRouterData, child: Text('إعادة', style: TextStyle(color: pal.g1, fontWeight: FontWeight.w700))),
                      ],
                    ),
                  ),
                ),

              // ===============================================================
              // 4. ACTIVE TAB CONTENT
              // ===============================================================
              Expanded(
                child: _loading
                    ? Center(child: CircularProgressIndicator(color: pal.g1))
                    : _buildActiveTab(pal, sentToday),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildActiveTab(NovaPalette pal, Set<String> sentToday) {
    switch (_tab) {
      case 0:
        return _buildAutomationTab(pal, sentToday);
      case 1:
        return _buildQueueTab(pal, sentToday);
      case 2:
        return _buildTemplatesTab(pal);
      case 3:
        return _buildVipCardStudioTab(pal);
      default:
        return _buildPhonebookTab(pal, sentToday);
    }
  }

  // ---------------------------------------------------------------------------
  // SECTION #1: WHATSAPP LINKING, PAIRING CODE, TEST SEND & ANTI-BAN AUTOMATION
  // ---------------------------------------------------------------------------

  Future<void> _saveAutoPrefs() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final days = (int.tryParse(_beforeDaysCtrl.text.trim()) ?? _autoBeforeDays).clamp(1, 30);
      _autoBeforeDays = days;
      await sp.setString(
        _kWaAutoCfgKey,
        jsonEncode({
          'gwUrl': _gwUrlCtrl.text.trim(),
          'gwKey': _gwKeyCtrl.text.trim(),
          'gwInst': _gwInstCtrl.text.trim(),
          'pairPhone': _pairPhoneCtrl.text.trim(),
          'autoOn': _autoEnabled,
          'onExpire': _autoOnExpire,
          'onPay': _autoOnPayment,
          'onRenew': _autoOnRenew,
          'beforeExp': _autoBeforeExpiry,
          'days': days,
        }),
      );
    } catch (_) {}
  }

  Future<({bool ok, int status, dynamic data, String raw, String error})> _gwHttp(
    String method,
    String path, {
    Map<String, dynamic>? body,
  }) async {
    final base = _gwUrlCtrl.text.trim().replaceAll(RegExp(r'/+
      req.headers.set('Accept', 'application/json');
      req.headers.set('Content-Type', 'application/json');
      final key = _gwKeyCtrl.text.trim();
      if (key.isNotEmpty) {
        req.headers.set('apikey', key);
        req.headers.set('X-Api-Key', key);
        req.headers.set('Authorization', 'Bearer $key');
      }
      if (body != null) {
        req.add(utf8.encode(jsonEncode(body)));
      }
      final resp = await req.close().timeout(const Duration(seconds: 14));
      final raw = await utf8.decodeStream(resp);
      dynamic parsed;
      try {
        parsed = jsonDecode(raw);
      } catch (_) {}
      final ok = resp.statusCode >= 200 && resp.statusCode < 300;
      return (ok: ok, status: resp.statusCode, data: parsed, raw: raw, error: ok ? '' : 'HTTP ${resp.statusCode}');
    } catch (e) {
      return (ok: false, status: 0, data: null, raw: '', error: e.toString());
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _requestQrLink() async {
    if (_linkBusy) return;
    _hHeavy();
    await _saveAutoPrefs();
    final base = _gwUrlCtrl.text.trim();
    if (base.isEmpty) {
      setState(() => _showGatewayConfig = true);
      showNovaToast(context, 'أدخل رابط بوابة الواتساب (Evolution / WAHA) أولاً لطلب QR الحقيقي، أو استخدم الإرسال المباشر wa.me', error: true);
      return;
    }
    final inst = _gwInstCtrl.text.trim().isNotEmpty ? _gwInstCtrl.text.trim() : 'saif_net';
    setState(() {
      _linkBusy = true;
      _pairingCode = '';
      _qrPngBytes = null;
    });
    try {
      var r = await _gwHttp('GET', '/instance/connect/$inst');
      if (!r.ok) {
        r = await _gwHttp('GET', '/api/sessions/$inst/auth/qr');
      }
      if (!mounted) return;
      if (!r.ok) {
        setState(() {
          _waGatewayConnected = false;
          _waGatewayStatusText = 'تعذر الاتصال بالبوابة (${r.error})';
        });
        showNovaToast(context, 'تعذر جلب QR من البوابة: ${r.error}', error: true);
        return;
      }

      String b64 = '';
      bool alreadyOpen = false;
      if (r.data is Map) {
        final m = Map<String, dynamic>.from(r.data as Map);
        b64 = (m['base64'] ?? m['qrcode'] ?? m['qr'] ?? '').toString();
        final st = (m['state'] ?? m['status'] ?? (m['instance'] is Map ? (m['instance'] as Map)['state'] : '') ?? '').toString().toLowerCase();
        alreadyOpen = st == 'open' || st == 'connected' || st == 'working';
      }
      if (b64.contains(',')) b64 = b64.split(',').last;

      Uint8List? bytes;
      if (b64.isNotEmpty) {
        try {
          bytes = base64Decode(b64.trim());
        } catch (_) {}
      }

      setState(() {
        _qrPngBytes = bytes;
        _waGatewayConnected = alreadyOpen;
        _waGatewayStatusText = alreadyOpen
            ? 'متصل • نشط ($inst)'
            : (bytes != null ? 'امسح كود QR من واتساب هاتفك الآن' : 'تم الاتصال بالبوابة — تحقق من حالة الجلسة');
      });
      if (alreadyOpen) {
        showNovaToast(context, 'رقم واتساب الشبكة متصل ونشط بالفعل ✓');
      } else if (bytes != null) {
        showNovaToast(context, 'تم توليد كود QR الحي — امسحه من الأجهزة المرتبطة ✓');
      }
    } finally {
      if (mounted) setState(() => _linkBusy = false);
    }
  }

  Future<void> _requestPairingCode() async {
    if (_linkBusy) return;
    _hHeavy();
    await _saveAutoPrefs();
    final norm = _normalizePhone(_pairPhoneCtrl.text);
    if (norm.length < 9) {
      showNovaToast(context, 'أدخل رقم هاتف الشبكة بشكل صحيح (مثال: 0994xxxxxx)', error: true);
      return;
    }
    if (_gwUrlCtrl.text.trim().isEmpty) {
      setState(() => _showGatewayConfig = true);
      showNovaToast(context, 'أدخل رابط بوابة الواتساب (Bridge URL) أولاً لتوليد كود الربط الحقيقي', error: true);
      return;
    }
    final inst = _gwInstCtrl.text.trim().isNotEmpty ? _gwInstCtrl.text.trim() : 'saif_net';
    setState(() {
      _linkBusy = true;
      _qrPngBytes = null;
      _pairingCode = '';
    });
    try {
      var r = await _gwHttp('GET', '/instance/connect/$inst?number=$norm');
      if (!r.ok) {
        r = await _gwHttp('POST', '/api/sessions/$inst/auth/request-code', body: {'phoneNumber': norm});
      }
      if (!mounted) return;
      String code = '';
      if (r.data is Map) {
        final m = Map<String, dynamic>.from(r.data as Map);
        code = (m['pairingCode'] ?? m['code'] ?? '').toString().trim();
      }
      if (r.ok && code.isNotEmpty) {
        setState(() {
          _pairingCode = code;
          _waGatewayStatusText = 'أدخل كود الربط في واتساب (الأجهزة المرتبطة ← الربط برقم الهاتف)';
        });
        showNovaToast(context, 'تم إصدار كود الربط: $code ✓');
      } else {
        showNovaToast(context, 'تعذر استخراج كود الربط من البوابة (${r.error.isNotEmpty ? r.error : 'تأكد من دعم Pairing Code'})', error: true);
      }
    } finally {
      if (mounted) setState(() => _linkBusy = false);
    }
  }

  Future<void> _disconnectGateway() async {
    if (_linkBusy) return;
    _hHeavy();
    setState(() => _linkBusy = true);
    try {
      final inst = _gwInstCtrl.text.trim().isNotEmpty ? _gwInstCtrl.text.trim() : 'saif_net';
      if (_gwUrlCtrl.text.trim().isNotEmpty) {
        await _gwHttp('DELETE', '/instance/logout/$inst');
      }
      if (!mounted) return;
      setState(() {
        _waGatewayConnected = false;
        _qrPngBytes = null;
        _pairingCode = '';
        _waGatewayStatusText = 'تم فصل الرقم — وضع الإرسال المباشر (wa.me)';
      });
      showNovaToast(context, 'تم فصل رقم واتساب الشبكة ✓');
    } finally {
      if (mounted) setState(() => _linkBusy = false);
    }
  }

  Future<bool> _sendViaBridgeOrDirect(String rawPhone, String text) async {
    final norm = _normalizePhone(rawPhone);
    if (norm.isEmpty) return false;
    if (_gwUrlCtrl.text.trim().isNotEmpty && _waGatewayConnected) {
      final inst = _gwInstCtrl.text.trim().isNotEmpty ? _gwInstCtrl.text.trim() : 'saif_net';
      var r = await _gwHttp('POST', '/message/sendText/$inst', body: {'number': norm, 'text': text});
      if (!r.ok) {
        r = await _gwHttp('POST', '/api/sendText', body: {'session': inst, 'chatId': '$norm@c.us', 'text': text});
      }
      if (r.ok) return true;
    }
    final uri = Uri.parse('https://wa.me/$norm?text=${Uri.encodeComponent(text)}');
    await openExternalUrl(uri.toString());
    // Opening a WhatsApp chat is only a hand-off; it is not proof of delivery.
    return false;
  }

  Future<void> _sendInstantTest() async {
    if (_testSendBusy) return;
    final norm = _normalizePhone(_testPhoneCtrl.text);
    if (norm.length < 9) {
      showNovaToast(context, 'أدخل رقم موبايل صالح للتجربة أولاً', error: true);
      return;
    }
    _hHeavy();
    setState(() => _testSendBusy = true);
    try {
      final msg = 'تجربة إرسال فوري من إدارة شبكة *$_networkName* ✅\nالربط يعمل بنجاح ونحن بخدمتك دائماً ✨';
      final ok = await _sendViaBridgeOrDirect(norm, msg);
      if (mounted) {
        showNovaToast(
          context,
          ok ? 'قبلت بوابة واتساب رسالة التجربة ✓' : 'فُتحت محادثة واتساب أو نُسخت الرسالة؛ لم يتم إثبات الإرسال عبر البوابة',
          error: !ok,
        );
      }
    } finally {
      if (mounted) setState(() => _testSendBusy = false);
    }
  }

  Future<void> _runAutoDueBatch(Set<String> sentToday) async {
    if (_batchRunning) {
      setState(() => _batchRunning = false);
      return;
    }
    await _saveAutoPrefs();
    final due = _subs.where((s) {
      if (s.phone.isEmpty || sentToday.contains(s.username)) return false;
      final isExp = s.expiryKind == ExpiryKind.expired;
      final isSoon = s.expiryKind == ExpiryKind.soon && (s.daysDelta ?? 999) <= _autoBeforeDays;
      return (_autoOnExpire && isExp) || (_autoBeforeExpiry && isSoon);
    }).toList();

    if (due.isEmpty) {
      showNovaToast(context, 'لا يوجد مشتركون مستحقون للإشعار حالياً ✓');
      return;
    }

    if (!_waGatewayConnected || _gwUrlCtrl.text.trim().isEmpty) {
      setState(() {
        _segment = 'due';
        _tab = 1;
      });
      showNovaToast(context, 'يوجد ${due.length} مشترك مستحق — جاهز للإرسال السريع في الطابور ⚡');
      return;
    }

    _hHeavy();
    setState(() {
      _batchRunning = true;
      _batchDone = 0;
      _batchTotal = due.length;
    });
    final rng = math.Random();
    int sentOk = 0;
    try {
      for (int i = 0; i < due.length; i++) {
        if (!mounted || !_batchRunning) break;
        final s = due[i];
        final tpl = s.expiryKind == ExpiryKind.expired ? _TplId.urgent : _TplId.reminder;
        final msg = _renderMessage(s, tpl);
        final ok = await _sendViaBridgeOrDirect(s.phone, msg);
        if (ok) {
          sentOk++;
          final now = DateTime.now();
          _sentLog.insert(
            0,
            _SentLogEntry(
              username: s.username,
              displayName: s.displayName,
              templateTitle: _kTplTitles[tpl] ?? 'تلقائي',
              dateIso: fmtDateIso(now),
              timeHm: '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}',
            ),
          );
          await _saveSentLog();
        }
        if (mounted) setState(() => _batchDone = i + 1);
        if (i < due.length - 1 && _batchRunning) {
          final delaySec = 8 + rng.nextInt(7);
          await Future<void>.delayed(Duration(seconds: delaySec));
        }
      }
    } finally {
      if (mounted) {
        setState(() => _batchRunning = false);
        showNovaToast(context, 'انتهت الحملة: قبلت البوابة $sentOk من $_batchTotal رسالة. القبول لا يثبت وصولها أو قراءتها.');
      }
    }
  }

  Widget _buildAutomationTab(NovaPalette pal, Set<String> sentToday) {
    final dueNowCount = _subs.where((s) {
      if (s.phone.isEmpty || sentToday.contains(s.username)) return false;
      final isExp = s.expiryKind == ExpiryKind.expired;
      final isSoon = s.expiryKind == ExpiryKind.soon && (s.daysDelta ?? 999) <= _autoBeforeDays;
      return (_autoOnExpire && isExp) || (_autoBeforeExpiry && isSoon);
    }).length;

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(14, 2, 14, 38),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 1. LINK NETWORK WHATSAPP CARD (#1)
          NovaProCard(
            radius: 24,
            goldTint: true,
            accentStripe: _waGatewayConnected ? pal.ok : pal.g1,
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(gradient: pal.waGrad, borderRadius: BorderRadius.circular(13)),
                      child: const Icon(Icons.chat_rounded, color: Colors.white, size: 22),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('1. ربط رقم واتساب الشبكة', style: TextStyle(color: pal.text, fontSize: 15, fontWeight: FontWeight.w800)),
                          const SizedBox(height: 2),
                          Row(
                            children: [
                              Container(width: 7, height: 7, decoration: BoxDecoration(color: _waGatewayConnected ? pal.ok : pal.g1, shape: BoxShape.circle)),
                              const SizedBox(width: 5),
                              Flexible(
                                child: Text(
                                  _waGatewayStatusText,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(color: _waGatewayConnected ? pal.ok : pal.muted, fontSize: 11, fontWeight: FontWeight.w600),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    InkWell(
                      onTap: () {
                        _hTap();
                        setState(() => _showGatewayConfig = !_showGatewayConfig);
                      },
                      borderRadius: BorderRadius.circular(10),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                        decoration: BoxDecoration(color: pal.pill, borderRadius: BorderRadius.circular(10), border: Border.all(color: pal.g1.withAlpha(0x32))),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.settings_ethernet_rounded, color: pal.g1, size: 15),
                            const SizedBox(width: 4),
                            Text('البوابة', style: TextStyle(color: pal.g1, fontSize: 11, fontWeight: FontWeight.w700)),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),

                if (_showGatewayConfig) ...[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(11),
                    decoration: BoxDecoration(color: pal.bg.withAlpha(0xB0), borderRadius: BorderRadius.circular(15), border: Border.all(color: pal.g1.withAlpha(0x28))),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text('إعدادات بوابة الأتمتة (Evolution API / WAHA — اختياري)', style: TextStyle(color: pal.g2, fontSize: 11.5, fontWeight: FontWeight.w700)),
                        const SizedBox(height: 8),
                        Directionality(
                          textDirection: TextDirection.ltr,
                          child: TextField(
                            controller: _gwUrlCtrl,
                            onChanged: (_) => _saveAutoPrefs(),
                            style: TextStyle(color: pal.text, fontSize: 12.5),
                            decoration: const InputDecoration(labelText: 'Gateway URL (https://wa.yourserver.com)'),
                          ),
                        ),
                        const SizedBox(height: 7),
                        Row(
                          children: [
                            Expanded(
                              flex: 3,
                              child: Directionality(
                                textDirection: TextDirection.ltr,
                                child: TextField(
                                  controller: _gwKeyCtrl,
                                  onChanged: (_) => _saveAutoPrefs(),
                                  style: TextStyle(color: pal.text, fontSize: 12),
                                  decoration: const InputDecoration(labelText: 'API Key'),
                                ),
                              ),
                            ),
                            const SizedBox(width: 7),
                            Expanded(
                              flex: 2,
                              child: Directionality(
                                textDirection: TextDirection.ltr,
                                child: TextField(
                                  controller: _gwInstCtrl,
                                  onChanged: (_) => _saveAutoPrefs(),
                                  style: TextStyle(color: pal.text, fontSize: 12),
                                  decoration: const InputDecoration(labelText: 'Instance'),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],

                const SizedBox(height: 12),

                Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: _WaBtn(
                        label: 'ربط عبر QR Code',
                        icon: Icons.qr_code_2_rounded,
                        gradient: pal.waGrad,
                        textColor: Colors.white,
                        loading: _linkBusy,
                        onTap: _requestQrLink,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 2,
                      child: _WaBtn(
                        label: 'فصل الرقم',
                        icon: Icons.power_settings_new_rounded,
                        danger: true,
                        loading: _linkBusy,
                        onTap: _disconnectGateway,
                      ),
                    ),
                  ],
                ),

                const SizedBox(height: 12),

                Text('أو الربط برقم الهاتف (ممتاز للموبايل بدون كاميرا):', style: TextStyle(color: pal.muted, fontSize: 11.5, fontWeight: FontWeight.w600)),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: Directionality(
                        textDirection: TextDirection.ltr,
                        child: TextField(
                          controller: _pairPhoneCtrl,
                          keyboardType: TextInputType.phone,
                          onChanged: (_) => _saveAutoPrefs(),
                          style: TextStyle(color: pal.text, fontSize: 13.5),
                          decoration: const InputDecoration(hintText: '963994xxxxxx أو 0994xxxxxx'),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 2,
                      child: _WaBtn(
                        label: 'طلب كود الربط',
                        icon: Icons.pin_outlined,
                        primary: true,
                        loading: _linkBusy,
                        onTap: _requestPairingCode,
                      ),
                    ),
                  ],
                ),

                if (_qrPngBytes != null) ...[
                  const SizedBox(height: 12),
                  Center(
                    child: Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16)),
                      child: Image.memory(_qrPngBytes!, width: 196, height: 196, fit: BoxFit.contain),
                    ),
                  ),
                ] else if (_pairingCode.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  InkWell(
                    onTap: () async {
                      await copyToClipboard(_pairingCode);
                      if (mounted) showNovaToast(context, 'تم نسخ كود الربط $_pairingCode ✓');
                    },
                    borderRadius: BorderRadius.circular(14),
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 14),
                      decoration: BoxDecoration(color: pal.okBg, borderRadius: BorderRadius.circular(14), border: Border.all(color: pal.ok)),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          _Ltr(_pairingCode, style: TextStyle(color: pal.ok, fontSize: 22, fontWeight: FontWeight.w900, letterSpacing: 4)),
                          const SizedBox(width: 10),
                          Icon(Icons.copy_rounded, color: pal.ok, size: 18),
                        ],
                      ),
                    ),
                  ),
                ] else ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(color: pal.pill, borderRadius: BorderRadius.circular(13), border: Border.all(color: pal.g1.withAlpha(0x22))),
                    child: Text(
                      'اضغط «ربط عبر QR Code» أو اطلب كود الربط برقم الهاتف (أو أرسل مباشرة عبر wa.me بدون سيرفر)',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: pal.muted, fontSize: 11.2),
                    ),
                  ),
                ],

                const SizedBox(height: 14),

                Text('تجربة الإرسال الفوري:', style: TextStyle(color: pal.g2, fontSize: 12, fontWeight: FontWeight.w700)),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: Directionality(
                        textDirection: TextDirection.ltr,
                        child: TextField(
                          controller: _testPhoneCtrl,
                          keyboardType: TextInputType.phone,
                          style: TextStyle(color: pal.text, fontSize: 13.5),
                          decoration: const InputDecoration(hintText: 'أدخل رقم موبايل للتجربة'),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 2,
                      child: _WaBtn(
                        label: 'إرسال تجربة',
                        icon: Icons.send_rounded,
                        gradient: pal.waGrad,
                        textColor: Colors.white,
                        loading: _testSendBusy,
                        onTap: _sendInstantTest,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),

          const SizedBox(height: 14),

          // 2. AUTO-SEND RULES + ANTI-BAN SHIELD CARD
          NovaProCard(
            radius: 24,
            accentStripe: _autoEnabled ? pal.ok : pal.g2,
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('تفعيل الإرسال التلقائي', style: TextStyle(color: pal.text, fontSize: 15, fontWeight: FontWeight.w800)),
                          const SizedBox(height: 2),
                          Row(
                            children: [
                              Icon(Icons.verified_user_rounded, color: pal.ok, size: 14),
                              const SizedBox(width: 4),
                              Text('فاصل إرسال قابل للتعديل — لا يضمن منع الحظر', style: TextStyle(color: pal.ok, fontSize: 10.8, fontWeight: FontWeight.w700)),
                            ],
                          ),
                        ],
                      ),
                    ),
                    Switch.adaptive(
                      activeTrackColor: pal.ok,
                      value: _autoEnabled,
                      onChanged: (v) {
                        _hTap();
                        setState(() => _autoEnabled = v);
                        _saveAutoPrefs();
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                _autoRuleRow('عند الانتهاء والإيقاف / التقييد', Icons.block_rounded, pal.err, _autoOnExpire, (v) {
                  setState(() => _autoOnExpire = v);
                  _saveAutoPrefs();
                }, pal),
                const SizedBox(height: 7),
                _autoRuleRow('عند الدفع وإصدار وصل بالمبلغ', Icons.payments_outlined, pal.g1, _autoOnPayment, (v) {
                  setState(() => _autoOnPayment = v);
                  _saveAutoPrefs();
                }, pal),
                const SizedBox(height: 7),
                _autoRuleRow('عند التجديد أو التفعيل', Icons.autorenew_rounded, pal.ok, _autoOnRenew, (v) {
                  setState(() => _autoOnRenew = v);
                  _saveAutoPrefs();
                }, pal),
                const SizedBox(height: 7),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
                  decoration: BoxDecoration(
                    color: pal.pill,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: _autoBeforeExpiry ? pal.warn.withAlpha(0x77) : pal.g1.withAlpha(0x22)),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.hourglass_bottom_rounded, color: pal.warn, size: 18),
                      const SizedBox(width: 8),
                      Text('تنبيه قبل الانتهاء بـ', style: TextStyle(color: pal.text, fontSize: 12.5, fontWeight: FontWeight.w700)),
                      const SizedBox(width: 8),
                      SizedBox(
                        width: 52,
                        height: 34,
                        child: Directionality(
                          textDirection: TextDirection.ltr,
                          child: TextField(
                            controller: _beforeDaysCtrl,
                            keyboardType: TextInputType.number,
                            textAlign: TextAlign.center,
                            onChanged: (_) => _saveAutoPrefs(),
                            style: TextStyle(color: pal.g1, fontSize: 13.5, fontWeight: FontWeight.w800),
                            decoration: const InputDecoration(contentPadding: EdgeInsets.symmetric(horizontal: 4, vertical: 4)),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text('أيام', style: TextStyle(color: pal.muted, fontSize: 12)),
                      const Spacer(),
                      Switch.adaptive(
                        activeTrackColor: pal.warn,
                        value: _autoBeforeExpiry,
                        onChanged: (v) {
                          setState(() => _autoBeforeExpiry = v);
                          _saveAutoPrefs();
                        },
                      ),
                    ],
                  ),
                ),

                if (_batchRunning) ...[
                  const SizedBox(height: 10),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('جارٍ إرسال الحملة عبر البوابة…', style: TextStyle(color: pal.ok, fontSize: 11.5, fontWeight: FontWeight.w700)),
                      _Ltr('$_batchDone / $_batchTotal', style: TextStyle(color: pal.text, fontSize: 11.5, fontWeight: FontWeight.w800)),
                    ],
                  ),
                  const SizedBox(height: 5),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(99),
                    child: LinearProgressIndicator(
                      value: _batchTotal > 0 ? (_batchDone / _batchTotal).clamp(0.0, 1.0) : null,
                      minHeight: 6,
                      backgroundColor: const Color(0x18FFFFFF),
                      color: pal.ok,
                    ),
                  ),
                ],

                const SizedBox(height: 12),
                _WaBtn(
                  label: _batchRunning
                      ? 'إيقاف الإرسال التلقائي'
                      : 'إرسال حملة المستحقين عبر البوابة ($dueNowCount مشترك)',
                  icon: _batchRunning ? Icons.stop_rounded : Icons.rocket_launch_rounded,
                  primary: !_batchRunning,
                  danger: _batchRunning,
                  onTap: () => _runAutoDueBatch(sentToday),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _autoRuleRow(String title, IconData icon, Color col, bool val, ValueChanged<bool> onChanged, NovaPalette pal) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
        decoration: BoxDecoration(
          color: pal.pill,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: val ? col.withAlpha(0x55) : pal.g1.withAlpha(0x20)),
        ),
        child: Row(
          children: [
            Icon(icon, color: col, size: 18),
            const SizedBox(width: 8),
            Expanded(child: Text(title, style: TextStyle(color: pal.text, fontSize: 12.5, fontWeight: FontWeight.w700))),
            Switch.adaptive(
              activeTrackColor: col,
              value: val,
              onChanged: (v) {
                _hTap();
                onChanged(v);
              },
            ),
          ],
        ),
      );

  // ---------------------------------------------------------------------------
  // TAB 1: TURBO SEQUENTIAL CAMPAIGN RUNNER
  // ---------------------------------------------------------------------------

  Widget _buildQueueTab(NovaPalette pal, Set<String> sentToday) {
    final queue = _queueList();
    final nextSub = queue.isNotEmpty ? queue.first : null;
    final totalSegmentCount = _subs.where((s) {
      if (_segment == 'due') return !s.disabled && (s.expiryKind == ExpiryKind.expired || s.expiryKind == ExpiryKind.soon);
      if (_segment == 'expired') return !s.disabled && s.expiryKind == ExpiryKind.expired;
      if (_segment == 'soon') return !s.disabled && s.expiryKind == ExpiryKind.soon;
      if (_segment == 'offline') return !s.disabled && !s.online;
      if (_segment == 'tower') return !s.disabled && (_selectedTower.isNotEmpty && s.tower == _selectedTower);
      return true;
    }).length;
    final doneInSegment = (totalSegmentCount - queue.length).clamp(0, totalSegmentCount);

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
          child: Column(
            children: [
              // Audience Segment Pills
              SizedBox(
                height: 31,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    _pill('المستحقون للتجديد', _segment == 'due', () => setState(() { _segment = 'due'; _activeTpl = _TplId.reminder; }), pal),
                    _pill('منتهون فقط', _segment == 'expired', () => setState(() { _segment = 'expired'; _activeTpl = _TplId.urgent; }), pal),
                    _pill('قريبو الانتهاء', _segment == 'soon', () => setState(() { _segment = 'soon'; _activeTpl = _TplId.reminder; }), pal),
                    _pill('منقطعون الآن', _segment == 'offline', () => setState(() => _segment = 'offline'), pal),
                    _pill('بث لبرج كامل', _segment == 'tower', () => setState(() { _segment = 'tower'; _activeTpl = _TplId.outage; }), pal),
                    _pill('كل المشتركين', _segment == 'all', () => setState(() { _segment = 'all'; _activeTpl = _TplId.broadcast; }), pal),
                  ],
                ),
              ),

              if (_segment == 'tower' && _towers.isNotEmpty) ...[
                const SizedBox(height: 6),
                SizedBox(
                  height: 29,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    children: _towers
                        .map((t) => _pill('برج: $t', _selectedTower == t, () => setState(() => _selectedTower = t), pal, subtle: true))
                        .toList(),
                  ),
                ),
              ],

              const SizedBox(height: 7),
              // Active Template Selector Strip right inside the Queue!
              SizedBox(
                height: 29,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: _TplId.values.map((id) {
                    return _pill(
                      'قالب: ${_kTplTitles[id]}',
                      _activeTpl == id,
                      () => setState(() {
                        _activeTpl = id;
                        _tplEditorCtrl.text = _templates[id] ?? '';
                      }),
                      pal,
                      subtle: true,
                    );
                  }).toList(),
                ),
              ),

              const SizedBox(height: 7),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _searchCtrl,
                      onChanged: (_) => setState(() {}),
                      style: TextStyle(color: pal.text, fontSize: 13),
                      decoration: InputDecoration(
                        hintText: 'بحث بالاسم، اليوزر، الرقم، أو البرج…',
                        prefixIcon: Icon(Icons.search_rounded, color: pal.g2),
                      ),
                    ),
                  ),
                  const SizedBox(width: 7),
                  InkWell(
                    onTap: () {
                      _hTap();
                      setState(() => _hideSentToday = !_hideSentToday);
                    },
                    borderRadius: BorderRadius.circular(13),
                    child: Container(
                      height: 46,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      decoration: BoxDecoration(
                        color: _hideSentToday ? pal.okBg : pal.pill,
                        borderRadius: BorderRadius.circular(13),
                        border: Border.all(color: _hideSentToday ? pal.ok : pal.g1.withAlpha(0x28)),
                      ),
                      child: Center(
                        child: Text(
                          _hideSentToday ? 'إخفاء المرسل' : 'عرض الكل',
                          style: TextStyle(color: _hideSentToday ? pal.ok : pal.muted, fontSize: 11, fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),

        // TURBO "NEXT TARGET" LAUNCHER CARD
        if (nextSub != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 9),
            child: NovaProCard(
              radius: 24,
              goldTint: true,
              accentStripe: pal.ok,
              padding: const EdgeInsets.all(13),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                        decoration: BoxDecoration(gradient: pal.waGrad, borderRadius: BorderRadius.circular(99)),
                        child: Text(
                          'التالي في الطابور (${queue.length} متبقّي)',
                          style: const TextStyle(color: Colors.white, fontSize: 10.5, fontWeight: FontWeight.w800),
                        ),
                      ),
                      const Spacer(),
                      if (totalSegmentCount > 0)
                        _Ltr('$doneInSegment / $totalSegmentCount', style: TextStyle(color: pal.g1, fontSize: 11.5, fontWeight: FontWeight.w700)),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(nextSub.displayName, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 16, fontWeight: FontWeight.w800)),
                            const SizedBox(height: 2),
                            Text(
                              '${nextSub.username} • ${nextSub.daysLabelAr}${nextSub.tower.isNotEmpty ? ' • ${nextSub.tower}' : ''}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: pal.muted, fontSize: 11.5),
                            ),
                          ],
                        ),
                      ),
                      if (!nextSub.hasPhone)
                        InkWell(
                          onTap: () => _editSubPhone(nextSub),
                          borderRadius: BorderRadius.circular(11),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                            decoration: BoxDecoration(color: pal.warnBg, borderRadius: BorderRadius.circular(11)),
                            child: Text('+ رقم', style: TextStyle(color: pal.warn, fontSize: 11.5, fontWeight: FontWeight.w800)),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        flex: 3,
                        child: _WaBtn(
                          label: nextSub.hasPhone ? 'إرسال واتساب الآن ← التالي' : 'نسخ الرسالة ← التالي',
                          icon: Icons.send_rounded,
                          gradient: pal.waGrad,
                          textColor: Colors.white,
                          onTap: () => _sendToSub(nextSub),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 2,
                        child: _WaBtn(
                          label: 'بطاقة VIP',
                          icon: Icons.badge_outlined,
                          primary: true,
                          onTap: () {
                            setState(() {
                              _cardTarget = nextSub;
                              _tab = 3;
                            });
                          },
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),

        // REMAINING QUEUE LIST
        Expanded(
          child: RefreshIndicator(
            color: pal.g1,
            backgroundColor: pal.cardTop,
            onRefresh: _loadRouterData,
            child: queue.isEmpty
                ? ListView(
                    children: [
                      const SizedBox(height: 46),
                      Icon(Icons.check_circle_outline_rounded, color: pal.ok, size: 50),
                      const SizedBox(height: 10),
                      Center(
                        child: Text(
                          'اكتمل الطابور! لا يوجد مشتركون متبقّون في هذا الفلتر ✓',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: pal.ok, fontSize: 13.5, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(14, 0, 14, 34),
                    itemCount: queue.length,
                    itemBuilder: (context, idx) {
                      final s = queue[idx];
                      final wasSent = sentToday.contains(s.username);
                      final col = s.expiryKind == ExpiryKind.expired
                          ? pal.err
                          : (s.expiryKind == ExpiryKind.soon ? pal.warn : (s.online ? pal.ok : pal.sky));
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 9),
                        child: NovaProCard(
                          radius: 20,
                          accentStripe: col,
                          padding: const EdgeInsets.all(11),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            s.displayName,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(color: pal.text, fontSize: 14, fontWeight: FontWeight.w700),
                                          ),
                                        ),
                                        if (wasSent)
                                          Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                            decoration: BoxDecoration(color: pal.okBg, borderRadius: BorderRadius.circular(99)),
                                            child: Text('أُرسل ✓', style: TextStyle(color: pal.ok, fontSize: 9.5, fontWeight: FontWeight.w800)),
                                          ),
                                      ],
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      '${s.username} • ${s.daysLabelAr}${s.price.isNotEmpty ? ' • ${s.price}\$' : ''}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(color: col, fontSize: 11, fontWeight: FontWeight.w600),
                                    ),
                                    const SizedBox(height: 2),
                                    GestureDetector(
                                      onTap: () => _editSubPhone(s),
                                      child: _Ltr(
                                        s.hasPhone
                                            ? s.phone
                                            : (s.harvestedPhone.isNotEmpty ? 'مكتشف: ${s.harvestedPhone} (اضغط للحفظ)' : '+ إضافة رقم واتساب'),
                                        style: TextStyle(color: s.hasPhone ? pal.muted : pal.warn, fontSize: 11),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              InkWell(
                                onTap: () {
                                  _hTap();
                                  setState(() {
                                    _cardTarget = s;
                                    _tab = 3;
                                  });
                                },
                                borderRadius: BorderRadius.circular(11),
                                child: Container(
                                  width: 36,
                                  height: 36,
                                  decoration: BoxDecoration(color: pal.pill, borderRadius: BorderRadius.circular(11), border: Border.all(color: pal.g1.withAlpha(0x32))),
                                  child: Icon(Icons.badge_outlined, color: pal.g1, size: 18),
                                ),
                              ),
                              const SizedBox(width: 6),
                              InkWell(
                                onTap: () => _sendToSub(s),
                                borderRadius: BorderRadius.circular(11),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
                                  decoration: BoxDecoration(gradient: pal.waGrad, borderRadius: BorderRadius.circular(11)),
                                  child: Text(
                                    s.hasPhone ? 'إرسال' : 'نسخ',
                                    style: const TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.w800),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // TAB 1: SMART TEMPLATES + LIVE WHATSAPP CHAT BUBBLE PREVIEW
  // ---------------------------------------------------------------------------

  Widget _buildTemplatesTab(NovaPalette pal) {
    final sampleSub = _subs.isNotEmpty
        ? _subs.first
        : _WaSub(
            id: '',
            username: 'ahmed_net',
            password: '****',
            fullName: 'أحمد العلي',
            profile: '4M-VIP',
            price: '10',
            tower: 'البرج الشمالي',
            expiry: fmtDateIso(DateTime.now().add(const Duration(days: 2))),
            rawComment: '',
            disabled: false,
            online: true,
            activeIp: '10.0.0.12',
            expiryKind: ExpiryKind.soon,
            daysDelta: 2,
            phone: '0960663450',
            harvestedPhone: '',
          );

    final livePreview = _renderMessage(sampleSub, _activeTpl);

    const vars = [
      ('{name}', 'الاسم'),
      ('{user}', 'اليوزر'),
      ('{pass}', 'كلمة السر'),
      ('{profile}', 'الباقة'),
      ('{price}', 'السعر'),
      ('{date}', 'الانتهاء'),
      ('{days}', 'المتبقي'),
      ('{tower}', 'البرج'),
      ('{net}', 'الشبكة'),
      ('{pay}', 'الدفع'),
    ];

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(14, 2, 14, 34),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 6-Template Selector Pills
          SizedBox(
            height: 32,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: _TplId.values.map((id) {
                return _pill(
                  _kTplTitles[id]!,
                  _activeTpl == id,
                  () => setState(() {
                    _activeTpl = id;
                    _tplEditorCtrl.text = _templates[id] ?? '';
                  }),
                  pal,
                );
              }).toList(),
            ),
          ),
          const SizedBox(height: 10),

          // Authentic Live WhatsApp Chat Bubble Preview!
          Container(
            padding: const EdgeInsets.all(13),
            decoration: BoxDecoration(
              color: const Color(0xFF0B141A),
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: pal.ok.withAlpha(0x45)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(Icons.visibility_outlined, color: pal.ok, size: 15),
                    const SizedBox(width: 6),
                    Text('معاينة فورية داخل واتساب (${sampleSub.displayName})', style: TextStyle(color: pal.ok, fontSize: 11, fontWeight: FontWeight.w700)),
                  ],
                ),
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
                  decoration: const BoxDecoration(
                    color: Color(0xFF005C4B),
                    borderRadius: BorderRadius.only(
                      topLeft: Radius.circular(16),
                      topRight: Radius.circular(4),
                      bottomLeft: Radius.circular(16),
                      bottomRight: Radius.circular(16),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        livePreview,
                        style: const TextStyle(color: Color(0xFFE9EDEF), fontSize: 12.8, height: 1.48),
                      ),
                      const SizedBox(height: 4),
                      const Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          Text('الآن', style: TextStyle(color: Color(0xAAFFFFFF), fontSize: 10)),
                          SizedBox(width: 4),
                          Icon(Icons.done_all_rounded, color: Color(0xFF53BDEB), size: 14),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 12),

          // Editor + One-Tap Variable Chips
          NovaProCard(
            radius: 22,
            padding: const EdgeInsets.all(13),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('نص القالب (${_kTplTitles[_activeTpl]})', style: TextStyle(color: pal.g1, fontSize: 13.5, fontWeight: FontWeight.w700)),
                const SizedBox(height: 8),
                TextField(
                  controller: _tplEditorCtrl,
                  maxLines: 5,
                  onChanged: (v) => setState(() => _templates[_activeTpl] = v),
                  style: TextStyle(color: pal.text, fontSize: 13, height: 1.4),
                  decoration: const InputDecoration(hintText: 'اكتب نص الرسالة هنا…'),
                ),
                const SizedBox(height: 9),
                Text('إدراج متغير ذكي بلمسة:', style: TextStyle(color: pal.muted, fontSize: 11)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: vars.map((v) {
                    return InkWell(
                      onTap: () {
                        _hTap();
                        final cur = _tplEditorCtrl.text;
                        final sel = _tplEditorCtrl.selection;
                        final idx = sel.isValid && sel.start >= 0 ? sel.start : cur.length;
                        final next = '${cur.substring(0, idx)}${v.$1}${cur.substring(idx)}';
                        _tplEditorCtrl.text = next;
                        _tplEditorCtrl.selection = TextSelection.collapsed(offset: idx + v.$1.length);
                        setState(() => _templates[_activeTpl] = next);
                      },
                      borderRadius: BorderRadius.circular(10),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                        decoration: BoxDecoration(color: pal.pill, borderRadius: BorderRadius.circular(10), border: Border.all(color: pal.g1.withAlpha(0x2E))),
                        child: Text('${v.$2} ${v.$1}', style: TextStyle(color: pal.g1, fontSize: 11, fontWeight: FontWeight.w600)),
                      ),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: _WaBtn(
                        label: 'حفظ القالب',
                        icon: Icons.save_rounded,
                        primary: true,
                        onTap: () async {
                          await _saveTemplatesAndPrefs();
                          if (mounted) showNovaToast(context, 'تم حفظ القالب بنجاح ✓');
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    _WaBtn(
                      label: 'استعادة الافتراضي',
                      onTap: () {
                        final def = _kDefaultTemplates[_activeTpl] ?? '';
                        setState(() {
                          _templates[_activeTpl] = def;
                          _tplEditorCtrl.text = def;
                        });
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),

          const SizedBox(height: 12),

          // Global WhatsApp Settings (Country Code + ShamCash / Payment Note)
          NovaProCard(
            radius: 22,
            padding: const EdgeInsets.all(13),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('إعدادات الإرسال والدفع ({pay})', style: TextStyle(color: pal.g2, fontSize: 13.5, fontWeight: FontWeight.w700)),
                const SizedBox(height: 10),
                Row(
                  children: [
                    SizedBox(
                      width: 96,
                      child: Directionality(
                        textDirection: TextDirection.ltr,
                        child: TextField(
                          controller: _countryCtrl,
                          keyboardType: TextInputType.number,
                          onChanged: (v) => _countryCode = v.trim(),
                          style: TextStyle(color: pal.text, fontSize: 14, fontWeight: FontWeight.w700),
                          decoration: const InputDecoration(labelText: 'رمز الدولة'),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: _payNoteCtrl,
                        onChanged: (v) => setState(() => _payNote = v),
                        style: TextStyle(color: pal.text, fontSize: 13),
                        decoration: const InputDecoration(labelText: 'ملاحظة الدفع / شام كاش ({pay})'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                _WaBtn(
                  label: 'حفظ إعدادات الواتساب',
                  icon: Icons.check_circle_outline_rounded,
                  onTap: () async {
                    await _saveTemplatesAndPrefs();
                    if (mounted) showNovaToast(context, 'تم حفظ رمز الدولة وملاحظة الدفع ✓');
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // TAB 2: EXECUTIVE 3.0x PNG STATEMENT & REMINDER CARD STUDIO
  // ---------------------------------------------------------------------------

  Widget _buildVipCardStudioTab(NovaPalette pal) {
    final s = _cardTarget;
    if (s == null) {
      return Center(child: Text('لا يوجد مشتركون للعرض حالياً', style: TextStyle(color: pal.muted)));
    }

    final userPays = _payments.where((p) => p.username == s.username).toList();
    final lastPay = userPays.isNotEmpty ? userPays.first : null;
    final totalPaid = userPays.fold<double>(0, (sum, p) => sum + p.amount);

    final modeTitle = _cardMode == 0
        ? 'تذكير تجديد الاشتراك'
        : (_cardMode == 1 ? 'كشف حساب مشترك' : 'بطاقة بيانات الدخول');
    final accentCol = _cardMode == 0
        ? (s.expiryKind == ExpiryKind.expired ? pal.err : pal.g1)
        : (_cardMode == 1 ? pal.ok : pal.sky);

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(14, 2, 14, 34),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Subscriber Quick Switcher
          SizedBox(
            height: 32,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: _subs.take(25).map((sub) {
                return _pill(
                  sub.displayName,
                  sub.username == s.username,
                  () => setState(() => _cardTarget = sub),
                  pal,
                );
              }).toList(),
            ),
          ),
          const SizedBox(height: 8),

          // 3 Card Mode Tabs
          Row(
            children: [
              Expanded(child: _choice('تذكير تجديد', _cardMode == 0, () => setState(() => _cardMode = 0), pal)),
              const SizedBox(width: 6),
              Expanded(child: _choice('كشف حساب', _cardMode == 1, () => setState(() => _cardMode = 1), pal)),
              const SizedBox(width: 6),
              Expanded(child: _choice('بيانات دخول', _cardMode == 2, () => setState(() => _cardMode = 2), pal)),
            ],
          ),
          const SizedBox(height: 12),

          // EXPORTABLE 3.0x LUXURY PNG CARD
          RepaintBoundary(
            key: _vipCardKey,
            child: Container(
              padding: const EdgeInsets.all(1.5),
              decoration: BoxDecoration(gradient: pal.gold, borderRadius: BorderRadius.circular(26)),
              child: Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(gradient: pal.cardGoldBg, borderRadius: BorderRadius.circular(24.5)),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(gradient: pal.gold, borderRadius: BorderRadius.circular(14)),
                          child: Icon(Icons.wifi_tethering_rounded, color: pal.gDark, size: 24),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _Ltr(_networkName, style: TextStyle(color: pal.g1, fontSize: 18, fontWeight: FontWeight.w800)),
                              Text(modeTitle, style: TextStyle(color: pal.muted, fontSize: 11.5)),
                            ],
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(color: accentCol.withAlpha(0x28), borderRadius: BorderRadius.circular(99)),
                          child: Text(
                            _cardMode == 2 ? 'حساب مفعّل' : s.daysLabelAr,
                            style: TextStyle(color: accentCol, fontSize: 10.5, fontWeight: FontWeight.w800),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 15),

                    // Subscriber Highlight Box
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: pal.bg.withAlpha(0xD5),
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(color: pal.g1.withAlpha(0x3D)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(s.displayName, style: TextStyle(color: pal.text, fontSize: 18, fontWeight: FontWeight.w800)),
                          const SizedBox(height: 4),
                          _Ltr(
                            'USER: ${s.username}${_cardMode == 2 && s.password.isNotEmpty ? '   •   PASS: ${s.password}' : ''}',
                            style: TextStyle(color: pal.g1, fontSize: 13, fontWeight: FontWeight.w700, letterSpacing: 0.6),
                          ),
                          const SizedBox(height: 10),
                          _cardLine('الباقة', s.profile.isNotEmpty ? s.profile : '—', pal),
                          if (s.tower.isNotEmpty) _cardLine('القطاع / البرج', s.tower, pal),
                          _cardLine('تاريخ الانتهاء', s.expiry.isNotEmpty ? s.expiry : '—', pal, ltr: true),
                          if (s.price.isNotEmpty) _cardLine('قيمة الاشتراك', '${s.price}\$', pal, ltr: true),
                          if (_cardMode == 1) ...[
                            _cardLine('إجمالي المدفوعات المسجّلة', '${totalPaid.toStringAsFixed(1)}\$ (${userPays.length} دفعة)', pal, ltr: true),
                            if (lastPay != null)
                              _cardLine('آخر دفعة', '${lastPay.amount}\$ في ${lastPay.createdAt.split(' ').first}', pal, ltr: true),
                          ],
                        ],
                      ),
                    ),

                    if (_payNote.trim().isNotEmpty) ...[
                      const SizedBox(height: 11),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        decoration: BoxDecoration(color: pal.pill, borderRadius: BorderRadius.circular(12)),
                        child: Text(_payNote, textAlign: TextAlign.center, style: TextStyle(color: pal.sub, fontSize: 11.5)),
                      ),
                    ],
                    const SizedBox(height: 9),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text('صادر عبر نظام Nova ISP', style: TextStyle(color: pal.muted, fontSize: 10)),
                        _Ltr(_todayIso(), style: TextStyle(color: pal.muted, fontSize: 10)),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),

          const SizedBox(height: 14),
          _WaBtn(
            label: 'إرسال البطاقة كصورة PNG 3x عبر واتساب',
            icon: Icons.share_rounded,
            gradient: pal.waGrad,
            textColor: Colors.white,
            loading: _sharingCard,
            onTap: () => _shareVipCardPng(s),
          ),
          const SizedBox(height: 8),
          _WaBtn(
            label: 'إرسال نصي مباشر في محادثة واتساب',
            icon: Icons.chat_rounded,
            onTap: () => _sendToSub(
              s,
              tplOverride: _cardMode == 2 ? _TplId.welcome : (s.expiryKind == ExpiryKind.expired ? _TplId.urgent : _TplId.reminder),
            ),
          ),
        ],
      ),
    );
  }

  Widget _cardLine(String k, String v, NovaPalette pal, {bool ltr = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3.5),
      child: Row(
        children: [
          Text(k, style: TextStyle(color: pal.muted, fontSize: 12)),
          const SizedBox(width: 8),
          Expanded(
            child: Align(
              alignment: AlignmentDirectional.centerEnd,
              child: ltr
                  ? _Ltr(v, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 12.5, fontWeight: FontWeight.w700))
                  : Text(v, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 12.5, fontWeight: FontWeight.w700)),
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // TAB 3: PHONEBOOK HEALTH RADAR, AUTO-HARVESTER & SENT LOG
  // ---------------------------------------------------------------------------

  Widget _buildPhonebookTab(NovaPalette pal, Set<String> sentToday) {
    final harvestable = _subs.where((s) => !s.hasPhone && s.harvestedPhone.isNotEmpty).toList();
    final missing = _subs.where((s) => !s.hasPhone).toList();
    final q = _phoneSearchCtrl.text.trim().toLowerCase();
    final filteredMissing = missing.where((s) {
      if (q.isEmpty) return true;
      return '${s.username} ${s.fullName} ${s.tower}'.toLowerCase().contains(q);
    }).toList();

    final todayLogs = _sentLog.where((e) => e.dateIso == _todayIso()).toList();
    final pct = _subs.isEmpty ? 0 : (((_subs.length - missing.length) / _subs.length) * 100).round();

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(14, 2, 14, 34),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Phonebook Coverage Card
          NovaProCard(
            radius: 22,
            goldTint: true,
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('جاهزية دليل أرقام الواتساب', style: TextStyle(color: pal.g1, fontSize: 15, fontWeight: FontWeight.w700)),
                          Text('يوجد ${_subs.length - missing.length} رقم محفوظ • ينقص ${missing.length} مشترك', style: TextStyle(color: pal.muted, fontSize: 11.5)),
                        ],
                      ),
                    ),
                    _Ltr('$pct%', style: TextStyle(color: pal.g1, fontSize: 22, fontWeight: FontWeight.w800)),
                  ],
                ),
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(99),
                  child: LinearProgressIndicator(
                    value: (pct / 100.0).clamp(0.03, 1.0),
                    minHeight: 7,
                    backgroundColor: const Color(0x18FFFFFF),
                    color: pct >= 70 ? pal.ok : pal.g1,
                  ),
                ),
                if (harvestable.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  _WaBtn(
                    label: 'استخراج وحفظ ${harvestable.length} رقم تلقائياً من تعليقات الراوتر ⚡',
                    icon: Icons.auto_fix_high_rounded,
                    primary: true,
                    loading: _busy,
                    onTap: _autoHarvestAllPhones,
                  ),
                ],
              ],
            ),
          ),

          // Sent-Today Log Section
          if (todayLogs.isNotEmpty) ...[
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(child: Text('سجل إرسال اليوم (${todayLogs.length})', style: TextStyle(color: pal.ok, fontSize: 13.5, fontWeight: FontWeight.w700))),
                TextButton(
                  onPressed: () async {
                    setState(() => _sentLog.removeWhere((e) => e.dateIso == _todayIso()));
                    await _saveSentLog();
                    if (mounted) showNovaToast(context, 'تم تصفير سجل اليوم — كل المشتركين عادوا للطابور ✓');
                  },
                  child: Text('تصفير اليوم', style: TextStyle(color: pal.err, fontSize: 11.5, fontWeight: FontWeight.w700)),
                ),
              ],
            ),
            ...todayLogs.take(12).map((e) => Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: NovaProCard(
                    radius: 16,
                    accentStripe: pal.ok,
                    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text('${e.displayName} (${e.templateTitle})', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 12.5, fontWeight: FontWeight.w600)),
                        ),
                        _Ltr(e.timeHm, style: TextStyle(color: pal.muted, fontSize: 11)),
                      ],
                    ),
                  ),
                )),
          ],

          // Missing Phones Inline Quick-Fill List
          const SizedBox(height: 14),
          Text('مشتركون بدون رقم واتساب (${missing.length})', style: TextStyle(color: pal.warn, fontSize: 13.5, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          TextField(
            controller: _phoneSearchCtrl,
            onChanged: (_) => setState(() {}),
            style: TextStyle(color: pal.text, fontSize: 13),
            decoration: InputDecoration(
              hintText: 'ابحث لإضافة رقم مشترك بسرعة…',
              prefixIcon: Icon(Icons.search_rounded, color: pal.g2),
            ),
          ),
          const SizedBox(height: 8),
          if (filteredMissing.isEmpty)
            NovaProCard(
              radius: 18,
              padding: const EdgeInsets.all(16),
              child: Center(child: Text('رائع! كل المشتركين لديهم أرقام مسجّلة ✓', style: TextStyle(color: pal.ok, fontWeight: FontWeight.w600))),
            )
          else
            ...filteredMissing.take(40).map((s) => Padding(
                  padding: const EdgeInsets.only(bottom: 7),
                  child: NovaProCard(
                    radius: 18,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                    onTap: () => _editSubPhone(s),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(s.displayName, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 13.5, fontWeight: FontWeight.w700)),
                              Text(
                                '${s.username}${s.tower.isNotEmpty ? ' • ${s.tower}' : ''}${s.harvestedPhone.isNotEmpty ? ' • مكتشف: ${s.harvestedPhone}' : ''}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: pal.muted, fontSize: 11),
                              ),
                            ],
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(color: pal.g1.withAlpha(0x22), borderRadius: BorderRadius.circular(10)),
                          child: Text('+ رقم', style: TextStyle(color: pal.g1, fontSize: 11.5, fontWeight: FontWeight.w700)),
                        ),
                      ],
                    ),
                  ),
                )),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // MICRO HELPERS
  // ---------------------------------------------------------------------------

  Widget _kpi(String label, String val, String sub, Color col, bool active, VoidCallback onTap, NovaPalette pal) {
    return Expanded(
      child: NovaProCard(
        radius: 18,
        goldTint: active,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 9),
        onTap: onTap,
        child: Column(
          children: [
            _Ltr(val, style: TextStyle(color: col, fontSize: 18, fontWeight: FontWeight.w700, height: 1.05)),
            const SizedBox(height: 2),
            Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 9.8, fontWeight: FontWeight.w600)),
            const SizedBox(height: 1),
            Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.muted, fontSize: 9.3)),
          ],
        ),
      ),
    );
  }

  Widget _tabChip(int idx, String label, IconData icon, NovaPalette pal) {
    final on = _tab == idx;
    return Expanded(
      child: InkWell(
        onTap: () {
          _hTap();
          setState(() => _tab = idx);
        },
        borderRadius: BorderRadius.circular(12),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 170),
          padding: const EdgeInsets.symmetric(vertical: 7),
          decoration: BoxDecoration(gradient: on ? pal.gold : null, borderRadius: BorderRadius.circular(12)),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16, color: on ? pal.gDark : pal.muted),
              const SizedBox(height: 2),
              Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: on ? pal.gDark : pal.muted, fontSize: 10.5, fontWeight: FontWeight.w700)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _pill(String label, bool on, VoidCallback onTap, NovaPalette pal, {bool subtle = false}) {
    return Padding(
      padding: const EdgeInsets.only(left: 6),
      child: InkWell(
        onTap: () {
          _hTap();
          onTap();
        },
        borderRadius: BorderRadius.circular(99),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11),
          decoration: BoxDecoration(
            gradient: on ? pal.gold : null,
            color: on ? null : (subtle ? pal.input : pal.pill),
            borderRadius: BorderRadius.circular(99),
            border: on ? null : Border.all(color: pal.g1.withAlpha(subtle ? 0x1A : 0x28)),
          ),
          child: Center(child: Text(label, style: TextStyle(color: on ? pal.gDark : pal.muted, fontSize: subtle ? 10.5 : 11, fontWeight: FontWeight.w600))),
        ),
      ),
    );
  }

  Widget _choice(String label, bool on, VoidCallback onTap, NovaPalette pal) {
    return InkWell(
      onTap: () {
        _hTap();
        onTap();
      },
      borderRadius: BorderRadius.circular(11),
      child: Container(
        height: 36,
        decoration: BoxDecoration(
          gradient: on ? pal.gold : null,
          color: on ? null : pal.pill,
          borderRadius: BorderRadius.circular(11),
          border: on ? null : Border.all(color: pal.g1.withAlpha(0x24)),
        ),
        child: Center(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: on ? pal.gDark : pal.muted, fontSize: 11.5, fontWeight: FontWeight.w700))),
      ),
    );
  }
}

/* ============================================================================
 * MICRO CONTROLS
 * ==========================================================================*/

class _Ltr extends StatelessWidget {
  final String text;
  final TextStyle? style;
  final int? maxLines;
  final TextOverflow? overflow;
  const _Ltr(this.text, {this.style, this.maxLines, this.overflow});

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

class _TopBtn extends StatelessWidget {
  final IconData icon;
  final bool wa;
  final VoidCallback? onTap;
  const _TopBtn({required this.icon, this.wa = false, this.onTap});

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
        width: 37,
        height: 37,
        decoration: BoxDecoration(
          gradient: wa ? pal.waGrad : pal.cardBg,
          borderRadius: BorderRadius.circular(13),
          border: wa ? null : Border.all(color: pal.g1.withAlpha(0x32)),
        ),
        child: Icon(icon, size: 18.5, color: wa ? Colors.white : pal.g1),
      ),
    );
  }
}

class _WaBtn extends StatelessWidget {
  final String label;
  final IconData? icon;
  final bool primary;
  final bool danger;
  final bool loading;
  final Gradient? gradient;
  final Color? textColor;
  final VoidCallback? onTap;

  const _WaBtn({
    required this.label,
    this.icon,
    this.primary = false,
    this.danger = false,
    this.loading = false,
    this.gradient,
    this.textColor,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final grad = gradient ?? (primary ? pal.gold : null);
    final fg = textColor ?? (primary ? pal.gDark : (danger ? pal.err : pal.g1));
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
          height: 44,
          decoration: BoxDecoration(
            gradient: grad,
            color: grad == null ? (danger ? pal.errBg : pal.pill) : null,
            borderRadius: BorderRadius.circular(15),
            border: grad != null ? null : Border.all(color: danger ? pal.err.withAlpha(0x88) : pal.g1.withAlpha(0x30)),
          ),
          child: Center(
            child: loading
                ? SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.2, color: fg))
                : Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 11),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (icon != null) ...[Icon(icon, color: fg, size: 17.5), const SizedBox(width: 6)],
                        Flexible(
                          child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: fg, fontSize: 12.5, fontWeight: FontWeight.w700)),
                        ),
                      ],
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}
), '');
    if (base.isEmpty) {
      return (ok: false, status: 0, data: null, raw: '', error: 'لم يتم إدخال رابط بوابة الواتساب (Bridge URL)');
    }
    final baseUri = Uri.tryParse(base);
    if (baseUri == null || !baseUri.hasAuthority ||
        (baseUri.scheme != 'https' && baseUri.scheme != 'http') ||
        baseUri.userInfo.isNotEmpty || baseUri.query.isNotEmpty || baseUri.fragment.isNotEmpty) {
      return (ok: false, status: 0, data: null, raw: '', error: 'رابط البوابة غير صالح. استخدم عنوان HTTP(S) واضحاً دون بيانات دخول داخل الرابط.');
    }
    if (baseUri.scheme != 'https' && !const {'localhost', '127.0.0.1'}.contains(baseUri.host)) {
      return (ok: false, status: 0, data: null, raw: '', error: 'اتصال HTTP غير مشفّر مرفوض. استخدم HTTPS لحماية مفتاح API.');
    }
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10)
      ..idleTimeout = const Duration(seconds: 12);
    try {
      final uri = baseUri.replace(path: baseUri.path.replaceAll(RegExp(r'/+
      req.headers.set('Accept', 'application/json');
      req.headers.set('Content-Type', 'application/json');
      final key = _gwKeyCtrl.text.trim();
      if (key.isNotEmpty) {
        req.headers.set('apikey', key);
        req.headers.set('X-Api-Key', key);
        req.headers.set('Authorization', 'Bearer $key');
      }
      if (body != null) {
        req.add(utf8.encode(jsonEncode(body)));
      }
      final resp = await req.close().timeout(const Duration(seconds: 14));
      final raw = await utf8.decodeStream(resp);
      dynamic parsed;
      try {
        parsed = jsonDecode(raw);
      } catch (_) {}
      final ok = resp.statusCode >= 200 && resp.statusCode < 300;
      return (ok: ok, status: resp.statusCode, data: parsed, raw: raw, error: ok ? '' : 'HTTP ${resp.statusCode}');
    } catch (e) {
      return (ok: false, status: 0, data: null, raw: '', error: e.toString());
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _requestQrLink() async {
    if (_linkBusy) return;
    _hHeavy();
    await _saveAutoPrefs();
    final base = _gwUrlCtrl.text.trim();
    if (base.isEmpty) {
      setState(() => _showGatewayConfig = true);
      showNovaToast(context, 'أدخل رابط بوابة الواتساب (Evolution / WAHA) أولاً لطلب QR الحقيقي، أو استخدم الإرسال المباشر wa.me', error: true);
      return;
    }
    final inst = _gwInstCtrl.text.trim().isNotEmpty ? _gwInstCtrl.text.trim() : 'saif_net';
    setState(() {
      _linkBusy = true;
      _pairingCode = '';
      _qrPngBytes = null;
    });
    try {
      var r = await _gwHttp('GET', '/instance/connect/$inst');
      if (!r.ok) {
        r = await _gwHttp('GET', '/api/sessions/$inst/auth/qr');
      }
      if (!mounted) return;
      if (!r.ok) {
        setState(() {
          _waGatewayConnected = false;
          _waGatewayStatusText = 'تعذر الاتصال بالبوابة (${r.error})';
        });
        showNovaToast(context, 'تعذر جلب QR من البوابة: ${r.error}', error: true);
        return;
      }

      String b64 = '';
      bool alreadyOpen = false;
      if (r.data is Map) {
        final m = Map<String, dynamic>.from(r.data as Map);
        b64 = (m['base64'] ?? m['qrcode'] ?? m['qr'] ?? '').toString();
        final st = (m['state'] ?? m['status'] ?? (m['instance'] is Map ? (m['instance'] as Map)['state'] : '') ?? '').toString().toLowerCase();
        alreadyOpen = st == 'open' || st == 'connected' || st == 'working';
      }
      if (b64.contains(',')) b64 = b64.split(',').last;

      Uint8List? bytes;
      if (b64.isNotEmpty) {
        try {
          bytes = base64Decode(b64.trim());
        } catch (_) {}
      }

      setState(() {
        _qrPngBytes = bytes;
        _waGatewayConnected = alreadyOpen;
        _waGatewayStatusText = alreadyOpen
            ? 'متصل • نشط ($inst)'
            : (bytes != null ? 'امسح كود QR من واتساب هاتفك الآن' : 'تم الاتصال بالبوابة — تحقق من حالة الجلسة');
      });
      if (alreadyOpen) {
        showNovaToast(context, 'رقم واتساب الشبكة متصل ونشط بالفعل ✓');
      } else if (bytes != null) {
        showNovaToast(context, 'تم توليد كود QR الحي — امسحه من الأجهزة المرتبطة ✓');
      }
    } finally {
      if (mounted) setState(() => _linkBusy = false);
    }
  }

  Future<void> _requestPairingCode() async {
    if (_linkBusy) return;
    _hHeavy();
    await _saveAutoPrefs();
    final norm = _normalizePhone(_pairPhoneCtrl.text);
    if (norm.length < 9) {
      showNovaToast(context, 'أدخل رقم هاتف الشبكة بشكل صحيح (مثال: 0994xxxxxx)', error: true);
      return;
    }
    if (_gwUrlCtrl.text.trim().isEmpty) {
      setState(() => _showGatewayConfig = true);
      showNovaToast(context, 'أدخل رابط بوابة الواتساب (Bridge URL) أولاً لتوليد كود الربط الحقيقي', error: true);
      return;
    }
    final inst = _gwInstCtrl.text.trim().isNotEmpty ? _gwInstCtrl.text.trim() : 'saif_net';
    setState(() {
      _linkBusy = true;
      _qrPngBytes = null;
      _pairingCode = '';
    });
    try {
      var r = await _gwHttp('GET', '/instance/connect/$inst?number=$norm');
      if (!r.ok) {
        r = await _gwHttp('POST', '/api/sessions/$inst/auth/request-code', body: {'phoneNumber': norm});
      }
      if (!mounted) return;
      String code = '';
      if (r.data is Map) {
        final m = Map<String, dynamic>.from(r.data as Map);
        code = (m['pairingCode'] ?? m['code'] ?? '').toString().trim();
      }
      if (r.ok && code.isNotEmpty) {
        setState(() {
          _pairingCode = code;
          _waGatewayStatusText = 'أدخل كود الربط في واتساب (الأجهزة المرتبطة ← الربط برقم الهاتف)';
        });
        showNovaToast(context, 'تم إصدار كود الربط: $code ✓');
      } else {
        showNovaToast(context, 'تعذر استخراج كود الربط من البوابة (${r.error.isNotEmpty ? r.error : 'تأكد من دعم Pairing Code'})', error: true);
      }
    } finally {
      if (mounted) setState(() => _linkBusy = false);
    }
  }

  Future<void> _disconnectGateway() async {
    if (_linkBusy) return;
    _hHeavy();
    setState(() => _linkBusy = true);
    try {
      final inst = _gwInstCtrl.text.trim().isNotEmpty ? _gwInstCtrl.text.trim() : 'saif_net';
      if (_gwUrlCtrl.text.trim().isNotEmpty) {
        await _gwHttp('DELETE', '/instance/logout/$inst');
      }
      if (!mounted) return;
      setState(() {
        _waGatewayConnected = false;
        _qrPngBytes = null;
        _pairingCode = '';
        _waGatewayStatusText = 'تم فصل الرقم — وضع الإرسال المباشر (wa.me)';
      });
      showNovaToast(context, 'تم فصل رقم واتساب الشبكة ✓');
    } finally {
      if (mounted) setState(() => _linkBusy = false);
    }
  }

  Future<bool> _sendViaBridgeOrDirect(String rawPhone, String text) async {
    final norm = _normalizePhone(rawPhone);
    if (norm.isEmpty) return false;
    if (_gwUrlCtrl.text.trim().isNotEmpty && _waGatewayConnected) {
      final inst = _gwInstCtrl.text.trim().isNotEmpty ? _gwInstCtrl.text.trim() : 'saif_net';
      var r = await _gwHttp('POST', '/message/sendText/$inst', body: {'number': norm, 'text': text});
      if (!r.ok) {
        r = await _gwHttp('POST', '/api/sendText', body: {'session': inst, 'chatId': '$norm@c.us', 'text': text});
      }
      if (r.ok) return true;
    }
    final uri = Uri.parse('https://wa.me/$norm?text=${Uri.encodeComponent(text)}');
    await openExternalUrl(uri.toString());
    return true;
  }

  Future<void> _sendInstantTest() async {
    if (_testSendBusy) return;
    final norm = _normalizePhone(_testPhoneCtrl.text);
    if (norm.length < 9) {
      showNovaToast(context, 'أدخل رقم موبايل صالح للتجربة أولاً', error: true);
      return;
    }
    _hHeavy();
    setState(() => _testSendBusy = true);
    try {
      final msg = 'تجربة إرسال فوري من إدارة شبكة *$_networkName* ✅\nالربط يعمل بنجاح ونحن بخدمتك دائماً ✨';
      final ok = await _sendViaBridgeOrDirect(norm, msg);
      if (mounted) {
        showNovaToast(
          context,
          ok ? 'تم إرسال رسالة التجربة إلى +$norm بنجاح ✓' : 'تعذر الإرسال — تأكد من الرقم أو البوابة',
          error: !ok,
        );
      }
    } finally {
      if (mounted) setState(() => _testSendBusy = false);
    }
  }

  Future<void> _runAutoDueBatch(Set<String> sentToday) async {
    if (_batchRunning) {
      setState(() => _batchRunning = false);
      return;
    }
    await _saveAutoPrefs();
    final due = _subs.where((s) {
      if (s.phone.isEmpty || sentToday.contains(s.username)) return false;
      final isExp = s.expiryKind == ExpiryKind.expired;
      final isSoon = s.expiryKind == ExpiryKind.soon && (s.daysDelta ?? 999) <= _autoBeforeDays;
      return (_autoOnExpire && isExp) || (_autoBeforeExpiry && isSoon);
    }).toList();

    if (due.isEmpty) {
      showNovaToast(context, 'لا يوجد مشتركون مستحقون للإشعار حالياً ✓');
      return;
    }

    if (!_waGatewayConnected || _gwUrlCtrl.text.trim().isEmpty) {
      setState(() {
        _segment = 'due';
        _tab = 1;
      });
      showNovaToast(context, 'يوجد ${due.length} مشترك مستحق — جاهز للإرسال السريع في الطابور ⚡');
      return;
    }

    _hHeavy();
    setState(() {
      _batchRunning = true;
      _batchDone = 0;
      _batchTotal = due.length;
    });
    final rng = math.Random();
    int sentOk = 0;
    try {
      for (int i = 0; i < due.length; i++) {
        if (!mounted || !_batchRunning) break;
        final s = due[i];
        final tpl = s.expiryKind == ExpiryKind.expired ? _TplId.urgent : _TplId.reminder;
        final msg = _renderMessage(s, tpl);
        final ok = await _sendViaBridgeOrDirect(s.phone, msg);
        if (ok) {
          sentOk++;
          final now = DateTime.now();
          _sentLog.insert(
            0,
            _SentLogEntry(
              username: s.username,
              displayName: s.displayName,
              templateTitle: _kTplTitles[tpl] ?? 'تلقائي',
              dateIso: fmtDateIso(now),
              timeHm: '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}',
            ),
          );
          await _saveSentLog();
        }
        if (mounted) setState(() => _batchDone = i + 1);
        if (i < due.length - 1 && _batchRunning) {
          final delaySec = 8 + rng.nextInt(7);
          await Future<void>.delayed(Duration(seconds: delaySec));
        }
      }
    } finally {
      if (mounted) {
        setState(() => _batchRunning = false);
        showNovaToast(context, 'اكتملت دفعة الأتمتة: تم إرسال $sentOk من $_batchTotal رسالة (بحماية ضد الحظر) ✓');
      }
    }
  }

  Widget _buildAutomationTab(NovaPalette pal, Set<String> sentToday) {
    final dueNowCount = _subs.where((s) {
      if (s.phone.isEmpty || sentToday.contains(s.username)) return false;
      final isExp = s.expiryKind == ExpiryKind.expired;
      final isSoon = s.expiryKind == ExpiryKind.soon && (s.daysDelta ?? 999) <= _autoBeforeDays;
      return (_autoOnExpire && isExp) || (_autoBeforeExpiry && isSoon);
    }).length;

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(14, 2, 14, 38),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 1. LINK NETWORK WHATSAPP CARD (#1)
          NovaProCard(
            radius: 24,
            goldTint: true,
            accentStripe: _waGatewayConnected ? pal.ok : pal.g1,
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(gradient: pal.waGrad, borderRadius: BorderRadius.circular(13)),
                      child: const Icon(Icons.chat_rounded, color: Colors.white, size: 22),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('1. ربط رقم واتساب الشبكة', style: TextStyle(color: pal.text, fontSize: 15, fontWeight: FontWeight.w800)),
                          const SizedBox(height: 2),
                          Row(
                            children: [
                              Container(width: 7, height: 7, decoration: BoxDecoration(color: _waGatewayConnected ? pal.ok : pal.g1, shape: BoxShape.circle)),
                              const SizedBox(width: 5),
                              Flexible(
                                child: Text(
                                  _waGatewayStatusText,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(color: _waGatewayConnected ? pal.ok : pal.muted, fontSize: 11, fontWeight: FontWeight.w600),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    InkWell(
                      onTap: () {
                        _hTap();
                        setState(() => _showGatewayConfig = !_showGatewayConfig);
                      },
                      borderRadius: BorderRadius.circular(10),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                        decoration: BoxDecoration(color: pal.pill, borderRadius: BorderRadius.circular(10), border: Border.all(color: pal.g1.withAlpha(0x32))),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.settings_ethernet_rounded, color: pal.g1, size: 15),
                            const SizedBox(width: 4),
                            Text('البوابة', style: TextStyle(color: pal.g1, fontSize: 11, fontWeight: FontWeight.w700)),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),

                if (_showGatewayConfig) ...[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(11),
                    decoration: BoxDecoration(color: pal.bg.withAlpha(0xB0), borderRadius: BorderRadius.circular(15), border: Border.all(color: pal.g1.withAlpha(0x28))),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text('إعدادات بوابة الأتمتة (Evolution API / WAHA — اختياري)', style: TextStyle(color: pal.g2, fontSize: 11.5, fontWeight: FontWeight.w700)),
                        const SizedBox(height: 8),
                        Directionality(
                          textDirection: TextDirection.ltr,
                          child: TextField(
                            controller: _gwUrlCtrl,
                            onChanged: (_) => _saveAutoPrefs(),
                            style: TextStyle(color: pal.text, fontSize: 12.5),
                            decoration: const InputDecoration(labelText: 'Gateway URL (https://wa.yourserver.com)'),
                          ),
                        ),
                        const SizedBox(height: 7),
                        Row(
                          children: [
                            Expanded(
                              flex: 3,
                              child: Directionality(
                                textDirection: TextDirection.ltr,
                                child: TextField(
                                  controller: _gwKeyCtrl,
                                  onChanged: (_) => _saveAutoPrefs(),
                                  style: TextStyle(color: pal.text, fontSize: 12),
                                  decoration: const InputDecoration(labelText: 'API Key'),
                                ),
                              ),
                            ),
                            const SizedBox(width: 7),
                            Expanded(
                              flex: 2,
                              child: Directionality(
                                textDirection: TextDirection.ltr,
                                child: TextField(
                                  controller: _gwInstCtrl,
                                  onChanged: (_) => _saveAutoPrefs(),
                                  style: TextStyle(color: pal.text, fontSize: 12),
                                  decoration: const InputDecoration(labelText: 'Instance'),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],

                const SizedBox(height: 12),

                Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: _WaBtn(
                        label: 'ربط عبر QR Code',
                        icon: Icons.qr_code_2_rounded,
                        gradient: pal.waGrad,
                        textColor: Colors.white,
                        loading: _linkBusy,
                        onTap: _requestQrLink,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 2,
                      child: _WaBtn(
                        label: 'فصل الرقم',
                        icon: Icons.power_settings_new_rounded,
                        danger: true,
                        loading: _linkBusy,
                        onTap: _disconnectGateway,
                      ),
                    ),
                  ],
                ),

                const SizedBox(height: 12),

                Text('أو الربط برقم الهاتف (ممتاز للموبايل بدون كاميرا):', style: TextStyle(color: pal.muted, fontSize: 11.5, fontWeight: FontWeight.w600)),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: Directionality(
                        textDirection: TextDirection.ltr,
                        child: TextField(
                          controller: _pairPhoneCtrl,
                          keyboardType: TextInputType.phone,
                          onChanged: (_) => _saveAutoPrefs(),
                          style: TextStyle(color: pal.text, fontSize: 13.5),
                          decoration: const InputDecoration(hintText: '963994xxxxxx أو 0994xxxxxx'),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 2,
                      child: _WaBtn(
                        label: 'طلب كود الربط',
                        icon: Icons.pin_outlined,
                        primary: true,
                        loading: _linkBusy,
                        onTap: _requestPairingCode,
                      ),
                    ),
                  ],
                ),

                if (_qrPngBytes != null) ...[
                  const SizedBox(height: 12),
                  Center(
                    child: Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16)),
                      child: Image.memory(_qrPngBytes!, width: 196, height: 196, fit: BoxFit.contain),
                    ),
                  ),
                ] else if (_pairingCode.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  InkWell(
                    onTap: () async {
                      await copyToClipboard(_pairingCode);
                      if (mounted) showNovaToast(context, 'تم نسخ كود الربط $_pairingCode ✓');
                    },
                    borderRadius: BorderRadius.circular(14),
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 14),
                      decoration: BoxDecoration(color: pal.okBg, borderRadius: BorderRadius.circular(14), border: Border.all(color: pal.ok)),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          _Ltr(_pairingCode, style: TextStyle(color: pal.ok, fontSize: 22, fontWeight: FontWeight.w900, letterSpacing: 4)),
                          const SizedBox(width: 10),
                          Icon(Icons.copy_rounded, color: pal.ok, size: 18),
                        ],
                      ),
                    ),
                  ),
                ] else ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(color: pal.pill, borderRadius: BorderRadius.circular(13), border: Border.all(color: pal.g1.withAlpha(0x22))),
                    child: Text(
                      'اضغط «ربط عبر QR Code» أو اطلب كود الربط برقم الهاتف (أو أرسل مباشرة عبر wa.me بدون سيرفر)',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: pal.muted, fontSize: 11.2),
                    ),
                  ),
                ],

                const SizedBox(height: 14),

                Text('تجربة الإرسال الفوري:', style: TextStyle(color: pal.g2, fontSize: 12, fontWeight: FontWeight.w700)),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: Directionality(
                        textDirection: TextDirection.ltr,
                        child: TextField(
                          controller: _testPhoneCtrl,
                          keyboardType: TextInputType.phone,
                          style: TextStyle(color: pal.text, fontSize: 13.5),
                          decoration: const InputDecoration(hintText: 'أدخل رقم موبايل للتجربة'),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 2,
                      child: _WaBtn(
                        label: 'إرسال تجربة',
                        icon: Icons.send_rounded,
                        gradient: pal.waGrad,
                        textColor: Colors.white,
                        loading: _testSendBusy,
                        onTap: _sendInstantTest,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),

          const SizedBox(height: 14),

          // 2. AUTO-SEND RULES + ANTI-BAN SHIELD CARD
          NovaProCard(
            radius: 24,
            accentStripe: _autoEnabled ? pal.ok : pal.g2,
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('تفعيل الإرسال التلقائي', style: TextStyle(color: pal.text, fontSize: 15, fontWeight: FontWeight.w800)),
                          const SizedBox(height: 2),
                          Row(
                            children: [
                              Icon(Icons.verified_user_rounded, color: pal.ok, size: 14),
                              const SizedBox(width: 4),
                              Text('حماية ضد الحظر مفعّلة (تأخير عشوائي 8–14ث)', style: TextStyle(color: pal.ok, fontSize: 10.8, fontWeight: FontWeight.w700)),
                            ],
                          ),
                        ],
                      ),
                    ),
                    Switch.adaptive(
                      activeTrackColor: pal.ok,
                      value: _autoEnabled,
                      onChanged: (v) {
                        _hTap();
                        setState(() => _autoEnabled = v);
                        _saveAutoPrefs();
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                _autoRuleRow('عند الانتهاء والإيقاف / التقييد', Icons.block_rounded, pal.err, _autoOnExpire, (v) {
                  setState(() => _autoOnExpire = v);
                  _saveAutoPrefs();
                }, pal),
                const SizedBox(height: 7),
                _autoRuleRow('عند الدفع وإصدار وصل بالمبلغ', Icons.payments_outlined, pal.g1, _autoOnPayment, (v) {
                  setState(() => _autoOnPayment = v);
                  _saveAutoPrefs();
                }, pal),
                const SizedBox(height: 7),
                _autoRuleRow('عند التجديد أو التفعيل', Icons.autorenew_rounded, pal.ok, _autoOnRenew, (v) {
                  setState(() => _autoOnRenew = v);
                  _saveAutoPrefs();
                }, pal),
                const SizedBox(height: 7),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
                  decoration: BoxDecoration(
                    color: pal.pill,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: _autoBeforeExpiry ? pal.warn.withAlpha(0x77) : pal.g1.withAlpha(0x22)),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.hourglass_bottom_rounded, color: pal.warn, size: 18),
                      const SizedBox(width: 8),
                      Text('تنبيه قبل الانتهاء بـ', style: TextStyle(color: pal.text, fontSize: 12.5, fontWeight: FontWeight.w700)),
                      const SizedBox(width: 8),
                      SizedBox(
                        width: 52,
                        height: 34,
                        child: Directionality(
                          textDirection: TextDirection.ltr,
                          child: TextField(
                            controller: _beforeDaysCtrl,
                            keyboardType: TextInputType.number,
                            textAlign: TextAlign.center,
                            onChanged: (_) => _saveAutoPrefs(),
                            style: TextStyle(color: pal.g1, fontSize: 13.5, fontWeight: FontWeight.w800),
                            decoration: const InputDecoration(contentPadding: EdgeInsets.symmetric(horizontal: 4, vertical: 4)),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text('أيام', style: TextStyle(color: pal.muted, fontSize: 12)),
                      const Spacer(),
                      Switch.adaptive(
                        activeTrackColor: pal.warn,
                        value: _autoBeforeExpiry,
                        onChanged: (v) {
                          setState(() => _autoBeforeExpiry = v);
                          _saveAutoPrefs();
                        },
                      ),
                    ],
                  ),
                ),

                if (_batchRunning) ...[
                  const SizedBox(height: 10),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('جارٍ الإرسال التلقائي بحماية ضد الحظر…', style: TextStyle(color: pal.ok, fontSize: 11.5, fontWeight: FontWeight.w700)),
                      _Ltr('$_batchDone / $_batchTotal', style: TextStyle(color: pal.text, fontSize: 11.5, fontWeight: FontWeight.w800)),
                    ],
                  ),
                  const SizedBox(height: 5),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(99),
                    child: LinearProgressIndicator(
                      value: _batchTotal > 0 ? (_batchDone / _batchTotal).clamp(0.0, 1.0) : null,
                      minHeight: 6,
                      backgroundColor: const Color(0x18FFFFFF),
                      color: pal.ok,
                    ),
                  ),
                ],

                const SizedBox(height: 12),
                _WaBtn(
                  label: _batchRunning
                      ? 'إيقاف الإرسال التلقائي'
                      : 'تنفيذ الإشعارات المستحقة الآن ($dueNowCount مشترك)',
                  icon: _batchRunning ? Icons.stop_rounded : Icons.rocket_launch_rounded,
                  primary: !_batchRunning,
                  danger: _batchRunning,
                  onTap: () => _runAutoDueBatch(sentToday),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _autoRuleRow(String title, IconData icon, Color col, bool val, ValueChanged<bool> onChanged, NovaPalette pal) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
        decoration: BoxDecoration(
          color: pal.pill,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: val ? col.withAlpha(0x55) : pal.g1.withAlpha(0x20)),
        ),
        child: Row(
          children: [
            Icon(icon, color: col, size: 18),
            const SizedBox(width: 8),
            Expanded(child: Text(title, style: TextStyle(color: pal.text, fontSize: 12.5, fontWeight: FontWeight.w700))),
            Switch.adaptive(
              activeTrackColor: col,
              value: val,
              onChanged: (v) {
                _hTap();
                onChanged(v);
              },
            ),
          ],
        ),
      );

  // ---------------------------------------------------------------------------
  // TAB 1: TURBO SEQUENTIAL CAMPAIGN RUNNER
  // ---------------------------------------------------------------------------

  Widget _buildQueueTab(NovaPalette pal, Set<String> sentToday) {
    final queue = _queueList();
    final nextSub = queue.isNotEmpty ? queue.first : null;
    final totalSegmentCount = _subs.where((s) {
      if (_segment == 'due') return !s.disabled && (s.expiryKind == ExpiryKind.expired || s.expiryKind == ExpiryKind.soon);
      if (_segment == 'expired') return !s.disabled && s.expiryKind == ExpiryKind.expired;
      if (_segment == 'soon') return !s.disabled && s.expiryKind == ExpiryKind.soon;
      if (_segment == 'offline') return !s.disabled && !s.online;
      if (_segment == 'tower') return !s.disabled && (_selectedTower.isNotEmpty && s.tower == _selectedTower);
      return true;
    }).length;
    final doneInSegment = (totalSegmentCount - queue.length).clamp(0, totalSegmentCount);

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
          child: Column(
            children: [
              // Audience Segment Pills
              SizedBox(
                height: 31,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    _pill('المستحقون للتجديد', _segment == 'due', () => setState(() { _segment = 'due'; _activeTpl = _TplId.reminder; }), pal),
                    _pill('منتهون فقط', _segment == 'expired', () => setState(() { _segment = 'expired'; _activeTpl = _TplId.urgent; }), pal),
                    _pill('قريبو الانتهاء', _segment == 'soon', () => setState(() { _segment = 'soon'; _activeTpl = _TplId.reminder; }), pal),
                    _pill('منقطعون الآن', _segment == 'offline', () => setState(() => _segment = 'offline'), pal),
                    _pill('بث لبرج كامل', _segment == 'tower', () => setState(() { _segment = 'tower'; _activeTpl = _TplId.outage; }), pal),
                    _pill('كل المشتركين', _segment == 'all', () => setState(() { _segment = 'all'; _activeTpl = _TplId.broadcast; }), pal),
                  ],
                ),
              ),

              if (_segment == 'tower' && _towers.isNotEmpty) ...[
                const SizedBox(height: 6),
                SizedBox(
                  height: 29,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    children: _towers
                        .map((t) => _pill('برج: $t', _selectedTower == t, () => setState(() => _selectedTower = t), pal, subtle: true))
                        .toList(),
                  ),
                ),
              ],

              const SizedBox(height: 7),
              // Active Template Selector Strip right inside the Queue!
              SizedBox(
                height: 29,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: _TplId.values.map((id) {
                    return _pill(
                      'قالب: ${_kTplTitles[id]}',
                      _activeTpl == id,
                      () => setState(() {
                        _activeTpl = id;
                        _tplEditorCtrl.text = _templates[id] ?? '';
                      }),
                      pal,
                      subtle: true,
                    );
                  }).toList(),
                ),
              ),

              const SizedBox(height: 7),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _searchCtrl,
                      onChanged: (_) => setState(() {}),
                      style: TextStyle(color: pal.text, fontSize: 13),
                      decoration: InputDecoration(
                        hintText: 'بحث بالاسم، اليوزر، الرقم، أو البرج…',
                        prefixIcon: Icon(Icons.search_rounded, color: pal.g2),
                      ),
                    ),
                  ),
                  const SizedBox(width: 7),
                  InkWell(
                    onTap: () {
                      _hTap();
                      setState(() => _hideSentToday = !_hideSentToday);
                    },
                    borderRadius: BorderRadius.circular(13),
                    child: Container(
                      height: 46,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      decoration: BoxDecoration(
                        color: _hideSentToday ? pal.okBg : pal.pill,
                        borderRadius: BorderRadius.circular(13),
                        border: Border.all(color: _hideSentToday ? pal.ok : pal.g1.withAlpha(0x28)),
                      ),
                      child: Center(
                        child: Text(
                          _hideSentToday ? 'إخفاء المرسل' : 'عرض الكل',
                          style: TextStyle(color: _hideSentToday ? pal.ok : pal.muted, fontSize: 11, fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),

        // TURBO "NEXT TARGET" LAUNCHER CARD
        if (nextSub != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 9),
            child: NovaProCard(
              radius: 24,
              goldTint: true,
              accentStripe: pal.ok,
              padding: const EdgeInsets.all(13),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                        decoration: BoxDecoration(gradient: pal.waGrad, borderRadius: BorderRadius.circular(99)),
                        child: Text(
                          'التالي في الطابور (${queue.length} متبقّي)',
                          style: const TextStyle(color: Colors.white, fontSize: 10.5, fontWeight: FontWeight.w800),
                        ),
                      ),
                      const Spacer(),
                      if (totalSegmentCount > 0)
                        _Ltr('$doneInSegment / $totalSegmentCount', style: TextStyle(color: pal.g1, fontSize: 11.5, fontWeight: FontWeight.w700)),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(nextSub.displayName, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 16, fontWeight: FontWeight.w800)),
                            const SizedBox(height: 2),
                            Text(
                              '${nextSub.username} • ${nextSub.daysLabelAr}${nextSub.tower.isNotEmpty ? ' • ${nextSub.tower}' : ''}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: pal.muted, fontSize: 11.5),
                            ),
                          ],
                        ),
                      ),
                      if (!nextSub.hasPhone)
                        InkWell(
                          onTap: () => _editSubPhone(nextSub),
                          borderRadius: BorderRadius.circular(11),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                            decoration: BoxDecoration(color: pal.warnBg, borderRadius: BorderRadius.circular(11)),
                            child: Text('+ رقم', style: TextStyle(color: pal.warn, fontSize: 11.5, fontWeight: FontWeight.w800)),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        flex: 3,
                        child: _WaBtn(
                          label: nextSub.hasPhone ? 'إرسال واتساب الآن ← التالي' : 'نسخ الرسالة ← التالي',
                          icon: Icons.send_rounded,
                          gradient: pal.waGrad,
                          textColor: Colors.white,
                          onTap: () => _sendToSub(nextSub),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 2,
                        child: _WaBtn(
                          label: 'بطاقة VIP',
                          icon: Icons.badge_outlined,
                          primary: true,
                          onTap: () {
                            setState(() {
                              _cardTarget = nextSub;
                              _tab = 3;
                            });
                          },
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),

        // REMAINING QUEUE LIST
        Expanded(
          child: RefreshIndicator(
            color: pal.g1,
            backgroundColor: pal.cardTop,
            onRefresh: _loadRouterData,
            child: queue.isEmpty
                ? ListView(
                    children: [
                      const SizedBox(height: 46),
                      Icon(Icons.check_circle_outline_rounded, color: pal.ok, size: 50),
                      const SizedBox(height: 10),
                      Center(
                        child: Text(
                          'اكتمل الطابور! لا يوجد مشتركون متبقّون في هذا الفلتر ✓',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: pal.ok, fontSize: 13.5, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(14, 0, 14, 34),
                    itemCount: queue.length,
                    itemBuilder: (context, idx) {
                      final s = queue[idx];
                      final wasSent = sentToday.contains(s.username);
                      final col = s.expiryKind == ExpiryKind.expired
                          ? pal.err
                          : (s.expiryKind == ExpiryKind.soon ? pal.warn : (s.online ? pal.ok : pal.sky));
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 9),
                        child: NovaProCard(
                          radius: 20,
                          accentStripe: col,
                          padding: const EdgeInsets.all(11),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            s.displayName,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(color: pal.text, fontSize: 14, fontWeight: FontWeight.w700),
                                          ),
                                        ),
                                        if (wasSent)
                                          Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                            decoration: BoxDecoration(color: pal.okBg, borderRadius: BorderRadius.circular(99)),
                                            child: Text('أُرسل ✓', style: TextStyle(color: pal.ok, fontSize: 9.5, fontWeight: FontWeight.w800)),
                                          ),
                                      ],
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      '${s.username} • ${s.daysLabelAr}${s.price.isNotEmpty ? ' • ${s.price}\$' : ''}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(color: col, fontSize: 11, fontWeight: FontWeight.w600),
                                    ),
                                    const SizedBox(height: 2),
                                    GestureDetector(
                                      onTap: () => _editSubPhone(s),
                                      child: _Ltr(
                                        s.hasPhone
                                            ? s.phone
                                            : (s.harvestedPhone.isNotEmpty ? 'مكتشف: ${s.harvestedPhone} (اضغط للحفظ)' : '+ إضافة رقم واتساب'),
                                        style: TextStyle(color: s.hasPhone ? pal.muted : pal.warn, fontSize: 11),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              InkWell(
                                onTap: () {
                                  _hTap();
                                  setState(() {
                                    _cardTarget = s;
                                    _tab = 3;
                                  });
                                },
                                borderRadius: BorderRadius.circular(11),
                                child: Container(
                                  width: 36,
                                  height: 36,
                                  decoration: BoxDecoration(color: pal.pill, borderRadius: BorderRadius.circular(11), border: Border.all(color: pal.g1.withAlpha(0x32))),
                                  child: Icon(Icons.badge_outlined, color: pal.g1, size: 18),
                                ),
                              ),
                              const SizedBox(width: 6),
                              InkWell(
                                onTap: () => _sendToSub(s),
                                borderRadius: BorderRadius.circular(11),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
                                  decoration: BoxDecoration(gradient: pal.waGrad, borderRadius: BorderRadius.circular(11)),
                                  child: Text(
                                    s.hasPhone ? 'إرسال' : 'نسخ',
                                    style: const TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.w800),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // TAB 1: SMART TEMPLATES + LIVE WHATSAPP CHAT BUBBLE PREVIEW
  // ---------------------------------------------------------------------------

  Widget _buildTemplatesTab(NovaPalette pal) {
    final sampleSub = _subs.isNotEmpty
        ? _subs.first
        : _WaSub(
            id: '',
            username: 'ahmed_net',
            password: '****',
            fullName: 'أحمد العلي',
            profile: '4M-VIP',
            price: '10',
            tower: 'البرج الشمالي',
            expiry: fmtDateIso(DateTime.now().add(const Duration(days: 2))),
            rawComment: '',
            disabled: false,
            online: true,
            activeIp: '10.0.0.12',
            expiryKind: ExpiryKind.soon,
            daysDelta: 2,
            phone: '0960663450',
            harvestedPhone: '',
          );

    final livePreview = _renderMessage(sampleSub, _activeTpl);

    const vars = [
      ('{name}', 'الاسم'),
      ('{user}', 'اليوزر'),
      ('{pass}', 'كلمة السر'),
      ('{profile}', 'الباقة'),
      ('{price}', 'السعر'),
      ('{date}', 'الانتهاء'),
      ('{days}', 'المتبقي'),
      ('{tower}', 'البرج'),
      ('{net}', 'الشبكة'),
      ('{pay}', 'الدفع'),
    ];

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(14, 2, 14, 34),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 6-Template Selector Pills
          SizedBox(
            height: 32,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: _TplId.values.map((id) {
                return _pill(
                  _kTplTitles[id]!,
                  _activeTpl == id,
                  () => setState(() {
                    _activeTpl = id;
                    _tplEditorCtrl.text = _templates[id] ?? '';
                  }),
                  pal,
                );
              }).toList(),
            ),
          ),
          const SizedBox(height: 10),

          // Authentic Live WhatsApp Chat Bubble Preview!
          Container(
            padding: const EdgeInsets.all(13),
            decoration: BoxDecoration(
              color: const Color(0xFF0B141A),
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: pal.ok.withAlpha(0x45)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(Icons.visibility_outlined, color: pal.ok, size: 15),
                    const SizedBox(width: 6),
                    Text('معاينة فورية داخل واتساب (${sampleSub.displayName})', style: TextStyle(color: pal.ok, fontSize: 11, fontWeight: FontWeight.w700)),
                  ],
                ),
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
                  decoration: const BoxDecoration(
                    color: Color(0xFF005C4B),
                    borderRadius: BorderRadius.only(
                      topLeft: Radius.circular(16),
                      topRight: Radius.circular(4),
                      bottomLeft: Radius.circular(16),
                      bottomRight: Radius.circular(16),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        livePreview,
                        style: const TextStyle(color: Color(0xFFE9EDEF), fontSize: 12.8, height: 1.48),
                      ),
                      const SizedBox(height: 4),
                      const Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          Text('الآن', style: TextStyle(color: Color(0xAAFFFFFF), fontSize: 10)),
                          SizedBox(width: 4),
                          Icon(Icons.done_all_rounded, color: Color(0xFF53BDEB), size: 14),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 12),

          // Editor + One-Tap Variable Chips
          NovaProCard(
            radius: 22,
            padding: const EdgeInsets.all(13),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('نص القالب (${_kTplTitles[_activeTpl]})', style: TextStyle(color: pal.g1, fontSize: 13.5, fontWeight: FontWeight.w700)),
                const SizedBox(height: 8),
                TextField(
                  controller: _tplEditorCtrl,
                  maxLines: 5,
                  onChanged: (v) => setState(() => _templates[_activeTpl] = v),
                  style: TextStyle(color: pal.text, fontSize: 13, height: 1.4),
                  decoration: const InputDecoration(hintText: 'اكتب نص الرسالة هنا…'),
                ),
                const SizedBox(height: 9),
                Text('إدراج متغير ذكي بلمسة:', style: TextStyle(color: pal.muted, fontSize: 11)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: vars.map((v) {
                    return InkWell(
                      onTap: () {
                        _hTap();
                        final cur = _tplEditorCtrl.text;
                        final sel = _tplEditorCtrl.selection;
                        final idx = sel.isValid && sel.start >= 0 ? sel.start : cur.length;
                        final next = '${cur.substring(0, idx)}${v.$1}${cur.substring(idx)}';
                        _tplEditorCtrl.text = next;
                        _tplEditorCtrl.selection = TextSelection.collapsed(offset: idx + v.$1.length);
                        setState(() => _templates[_activeTpl] = next);
                      },
                      borderRadius: BorderRadius.circular(10),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                        decoration: BoxDecoration(color: pal.pill, borderRadius: BorderRadius.circular(10), border: Border.all(color: pal.g1.withAlpha(0x2E))),
                        child: Text('${v.$2} ${v.$1}', style: TextStyle(color: pal.g1, fontSize: 11, fontWeight: FontWeight.w600)),
                      ),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: _WaBtn(
                        label: 'حفظ القالب',
                        icon: Icons.save_rounded,
                        primary: true,
                        onTap: () async {
                          await _saveTemplatesAndPrefs();
                          if (mounted) showNovaToast(context, 'تم حفظ القالب بنجاح ✓');
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    _WaBtn(
                      label: 'استعادة الافتراضي',
                      onTap: () {
                        final def = _kDefaultTemplates[_activeTpl] ?? '';
                        setState(() {
                          _templates[_activeTpl] = def;
                          _tplEditorCtrl.text = def;
                        });
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),

          const SizedBox(height: 12),

          // Global WhatsApp Settings (Country Code + ShamCash / Payment Note)
          NovaProCard(
            radius: 22,
            padding: const EdgeInsets.all(13),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('إعدادات الإرسال والدفع ({pay})', style: TextStyle(color: pal.g2, fontSize: 13.5, fontWeight: FontWeight.w700)),
                const SizedBox(height: 10),
                Row(
                  children: [
                    SizedBox(
                      width: 96,
                      child: Directionality(
                        textDirection: TextDirection.ltr,
                        child: TextField(
                          controller: _countryCtrl,
                          keyboardType: TextInputType.number,
                          onChanged: (v) => _countryCode = v.trim(),
                          style: TextStyle(color: pal.text, fontSize: 14, fontWeight: FontWeight.w700),
                          decoration: const InputDecoration(labelText: 'رمز الدولة'),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: _payNoteCtrl,
                        onChanged: (v) => setState(() => _payNote = v),
                        style: TextStyle(color: pal.text, fontSize: 13),
                        decoration: const InputDecoration(labelText: 'ملاحظة الدفع / شام كاش ({pay})'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                _WaBtn(
                  label: 'حفظ إعدادات الواتساب',
                  icon: Icons.check_circle_outline_rounded,
                  onTap: () async {
                    await _saveTemplatesAndPrefs();
                    if (mounted) showNovaToast(context, 'تم حفظ رمز الدولة وملاحظة الدفع ✓');
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // TAB 2: EXECUTIVE 3.0x PNG STATEMENT & REMINDER CARD STUDIO
  // ---------------------------------------------------------------------------

  Widget _buildVipCardStudioTab(NovaPalette pal) {
    final s = _cardTarget;
    if (s == null) {
      return Center(child: Text('لا يوجد مشتركون للعرض حالياً', style: TextStyle(color: pal.muted)));
    }

    final userPays = _payments.where((p) => p.username == s.username).toList();
    final lastPay = userPays.isNotEmpty ? userPays.first : null;
    final totalPaid = userPays.fold<double>(0, (sum, p) => sum + p.amount);

    final modeTitle = _cardMode == 0
        ? 'تذكير تجديد الاشتراك'
        : (_cardMode == 1 ? 'كشف حساب مشترك' : 'بطاقة بيانات الدخول');
    final accentCol = _cardMode == 0
        ? (s.expiryKind == ExpiryKind.expired ? pal.err : pal.g1)
        : (_cardMode == 1 ? pal.ok : pal.sky);

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(14, 2, 14, 34),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Subscriber Quick Switcher
          SizedBox(
            height: 32,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: _subs.take(25).map((sub) {
                return _pill(
                  sub.displayName,
                  sub.username == s.username,
                  () => setState(() => _cardTarget = sub),
                  pal,
                );
              }).toList(),
            ),
          ),
          const SizedBox(height: 8),

          // 3 Card Mode Tabs
          Row(
            children: [
              Expanded(child: _choice('تذكير تجديد', _cardMode == 0, () => setState(() => _cardMode = 0), pal)),
              const SizedBox(width: 6),
              Expanded(child: _choice('كشف حساب', _cardMode == 1, () => setState(() => _cardMode = 1), pal)),
              const SizedBox(width: 6),
              Expanded(child: _choice('بيانات دخول', _cardMode == 2, () => setState(() => _cardMode = 2), pal)),
            ],
          ),
          const SizedBox(height: 12),

          // EXPORTABLE 3.0x LUXURY PNG CARD
          RepaintBoundary(
            key: _vipCardKey,
            child: Container(
              padding: const EdgeInsets.all(1.5),
              decoration: BoxDecoration(gradient: pal.gold, borderRadius: BorderRadius.circular(26)),
              child: Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(gradient: pal.cardGoldBg, borderRadius: BorderRadius.circular(24.5)),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(gradient: pal.gold, borderRadius: BorderRadius.circular(14)),
                          child: Icon(Icons.wifi_tethering_rounded, color: pal.gDark, size: 24),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _Ltr(_networkName, style: TextStyle(color: pal.g1, fontSize: 18, fontWeight: FontWeight.w800)),
                              Text(modeTitle, style: TextStyle(color: pal.muted, fontSize: 11.5)),
                            ],
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(color: accentCol.withAlpha(0x28), borderRadius: BorderRadius.circular(99)),
                          child: Text(
                            _cardMode == 2 ? 'حساب مفعّل' : s.daysLabelAr,
                            style: TextStyle(color: accentCol, fontSize: 10.5, fontWeight: FontWeight.w800),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 15),

                    // Subscriber Highlight Box
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: pal.bg.withAlpha(0xD5),
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(color: pal.g1.withAlpha(0x3D)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(s.displayName, style: TextStyle(color: pal.text, fontSize: 18, fontWeight: FontWeight.w800)),
                          const SizedBox(height: 4),
                          _Ltr(
                            'USER: ${s.username}${_cardMode == 2 && s.password.isNotEmpty ? '   •   PASS: ${s.password}' : ''}',
                            style: TextStyle(color: pal.g1, fontSize: 13, fontWeight: FontWeight.w700, letterSpacing: 0.6),
                          ),
                          const SizedBox(height: 10),
                          _cardLine('الباقة', s.profile.isNotEmpty ? s.profile : '—', pal),
                          if (s.tower.isNotEmpty) _cardLine('القطاع / البرج', s.tower, pal),
                          _cardLine('تاريخ الانتهاء', s.expiry.isNotEmpty ? s.expiry : '—', pal, ltr: true),
                          if (s.price.isNotEmpty) _cardLine('قيمة الاشتراك', '${s.price}\$', pal, ltr: true),
                          if (_cardMode == 1) ...[
                            _cardLine('إجمالي المدفوعات المسجّلة', '${totalPaid.toStringAsFixed(1)}\$ (${userPays.length} دفعة)', pal, ltr: true),
                            if (lastPay != null)
                              _cardLine('آخر دفعة', '${lastPay.amount}\$ في ${lastPay.createdAt.split(' ').first}', pal, ltr: true),
                          ],
                        ],
                      ),
                    ),

                    if (_payNote.trim().isNotEmpty) ...[
                      const SizedBox(height: 11),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        decoration: BoxDecoration(color: pal.pill, borderRadius: BorderRadius.circular(12)),
                        child: Text(_payNote, textAlign: TextAlign.center, style: TextStyle(color: pal.sub, fontSize: 11.5)),
                      ),
                    ],
                    const SizedBox(height: 9),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text('صادر عبر نظام Nova ISP', style: TextStyle(color: pal.muted, fontSize: 10)),
                        _Ltr(_todayIso(), style: TextStyle(color: pal.muted, fontSize: 10)),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),

          const SizedBox(height: 14),
          _WaBtn(
            label: 'إرسال البطاقة كصورة PNG 3x عبر واتساب',
            icon: Icons.share_rounded,
            gradient: pal.waGrad,
            textColor: Colors.white,
            loading: _sharingCard,
            onTap: () => _shareVipCardPng(s),
          ),
          const SizedBox(height: 8),
          _WaBtn(
            label: 'إرسال نصي مباشر في محادثة واتساب',
            icon: Icons.chat_rounded,
            onTap: () => _sendToSub(
              s,
              tplOverride: _cardMode == 2 ? _TplId.welcome : (s.expiryKind == ExpiryKind.expired ? _TplId.urgent : _TplId.reminder),
            ),
          ),
        ],
      ),
    );
  }

  Widget _cardLine(String k, String v, NovaPalette pal, {bool ltr = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3.5),
      child: Row(
        children: [
          Text(k, style: TextStyle(color: pal.muted, fontSize: 12)),
          const SizedBox(width: 8),
          Expanded(
            child: Align(
              alignment: AlignmentDirectional.centerEnd,
              child: ltr
                  ? _Ltr(v, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 12.5, fontWeight: FontWeight.w700))
                  : Text(v, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 12.5, fontWeight: FontWeight.w700)),
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // TAB 3: PHONEBOOK HEALTH RADAR, AUTO-HARVESTER & SENT LOG
  // ---------------------------------------------------------------------------

  Widget _buildPhonebookTab(NovaPalette pal, Set<String> sentToday) {
    final harvestable = _subs.where((s) => !s.hasPhone && s.harvestedPhone.isNotEmpty).toList();
    final missing = _subs.where((s) => !s.hasPhone).toList();
    final q = _phoneSearchCtrl.text.trim().toLowerCase();
    final filteredMissing = missing.where((s) {
      if (q.isEmpty) return true;
      return '${s.username} ${s.fullName} ${s.tower}'.toLowerCase().contains(q);
    }).toList();

    final todayLogs = _sentLog.where((e) => e.dateIso == _todayIso()).toList();
    final pct = _subs.isEmpty ? 0 : (((_subs.length - missing.length) / _subs.length) * 100).round();

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(14, 2, 14, 34),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Phonebook Coverage Card
          NovaProCard(
            radius: 22,
            goldTint: true,
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('جاهزية دليل أرقام الواتساب', style: TextStyle(color: pal.g1, fontSize: 15, fontWeight: FontWeight.w700)),
                          Text('يوجد ${_subs.length - missing.length} رقم محفوظ • ينقص ${missing.length} مشترك', style: TextStyle(color: pal.muted, fontSize: 11.5)),
                        ],
                      ),
                    ),
                    _Ltr('$pct%', style: TextStyle(color: pal.g1, fontSize: 22, fontWeight: FontWeight.w800)),
                  ],
                ),
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(99),
                  child: LinearProgressIndicator(
                    value: (pct / 100.0).clamp(0.03, 1.0),
                    minHeight: 7,
                    backgroundColor: const Color(0x18FFFFFF),
                    color: pct >= 70 ? pal.ok : pal.g1,
                  ),
                ),
                if (harvestable.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  _WaBtn(
                    label: 'استخراج وحفظ ${harvestable.length} رقم تلقائياً من تعليقات الراوتر ⚡',
                    icon: Icons.auto_fix_high_rounded,
                    primary: true,
                    loading: _busy,
                    onTap: _autoHarvestAllPhones,
                  ),
                ],
              ],
            ),
          ),

          // Sent-Today Log Section
          if (todayLogs.isNotEmpty) ...[
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(child: Text('سجل إرسال اليوم (${todayLogs.length})', style: TextStyle(color: pal.ok, fontSize: 13.5, fontWeight: FontWeight.w700))),
                TextButton(
                  onPressed: () async {
                    setState(() => _sentLog.removeWhere((e) => e.dateIso == _todayIso()));
                    await _saveSentLog();
                    if (mounted) showNovaToast(context, 'تم تصفير سجل اليوم — كل المشتركين عادوا للطابور ✓');
                  },
                  child: Text('تصفير اليوم', style: TextStyle(color: pal.err, fontSize: 11.5, fontWeight: FontWeight.w700)),
                ),
              ],
            ),
            ...todayLogs.take(12).map((e) => Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: NovaProCard(
                    radius: 16,
                    accentStripe: pal.ok,
                    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text('${e.displayName} (${e.templateTitle})', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 12.5, fontWeight: FontWeight.w600)),
                        ),
                        _Ltr(e.timeHm, style: TextStyle(color: pal.muted, fontSize: 11)),
                      ],
                    ),
                  ),
                )),
          ],

          // Missing Phones Inline Quick-Fill List
          const SizedBox(height: 14),
          Text('مشتركون بدون رقم واتساب (${missing.length})', style: TextStyle(color: pal.warn, fontSize: 13.5, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          TextField(
            controller: _phoneSearchCtrl,
            onChanged: (_) => setState(() {}),
            style: TextStyle(color: pal.text, fontSize: 13),
            decoration: InputDecoration(
              hintText: 'ابحث لإضافة رقم مشترك بسرعة…',
              prefixIcon: Icon(Icons.search_rounded, color: pal.g2),
            ),
          ),
          const SizedBox(height: 8),
          if (filteredMissing.isEmpty)
            NovaProCard(
              radius: 18,
              padding: const EdgeInsets.all(16),
              child: Center(child: Text('رائع! كل المشتركين لديهم أرقام مسجّلة ✓', style: TextStyle(color: pal.ok, fontWeight: FontWeight.w600))),
            )
          else
            ...filteredMissing.take(40).map((s) => Padding(
                  padding: const EdgeInsets.only(bottom: 7),
                  child: NovaProCard(
                    radius: 18,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                    onTap: () => _editSubPhone(s),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(s.displayName, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 13.5, fontWeight: FontWeight.w700)),
                              Text(
                                '${s.username}${s.tower.isNotEmpty ? ' • ${s.tower}' : ''}${s.harvestedPhone.isNotEmpty ? ' • مكتشف: ${s.harvestedPhone}' : ''}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: pal.muted, fontSize: 11),
                              ),
                            ],
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(color: pal.g1.withAlpha(0x22), borderRadius: BorderRadius.circular(10)),
                          child: Text('+ رقم', style: TextStyle(color: pal.g1, fontSize: 11.5, fontWeight: FontWeight.w700)),
                        ),
                      ],
                    ),
                  ),
                )),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // MICRO HELPERS
  // ---------------------------------------------------------------------------

  Widget _kpi(String label, String val, String sub, Color col, bool active, VoidCallback onTap, NovaPalette pal) {
    return Expanded(
      child: NovaProCard(
        radius: 18,
        goldTint: active,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 9),
        onTap: onTap,
        child: Column(
          children: [
            _Ltr(val, style: TextStyle(color: col, fontSize: 18, fontWeight: FontWeight.w700, height: 1.05)),
            const SizedBox(height: 2),
            Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 9.8, fontWeight: FontWeight.w600)),
            const SizedBox(height: 1),
            Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.muted, fontSize: 9.3)),
          ],
        ),
      ),
    );
  }

  Widget _tabChip(int idx, String label, IconData icon, NovaPalette pal) {
    final on = _tab == idx;
    return Expanded(
      child: InkWell(
        onTap: () {
          _hTap();
          setState(() => _tab = idx);
        },
        borderRadius: BorderRadius.circular(12),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 170),
          padding: const EdgeInsets.symmetric(vertical: 7),
          decoration: BoxDecoration(gradient: on ? pal.gold : null, borderRadius: BorderRadius.circular(12)),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16, color: on ? pal.gDark : pal.muted),
              const SizedBox(height: 2),
              Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: on ? pal.gDark : pal.muted, fontSize: 10.5, fontWeight: FontWeight.w700)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _pill(String label, bool on, VoidCallback onTap, NovaPalette pal, {bool subtle = false}) {
    return Padding(
      padding: const EdgeInsets.only(left: 6),
      child: InkWell(
        onTap: () {
          _hTap();
          onTap();
        },
        borderRadius: BorderRadius.circular(99),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11),
          decoration: BoxDecoration(
            gradient: on ? pal.gold : null,
            color: on ? null : (subtle ? pal.input : pal.pill),
            borderRadius: BorderRadius.circular(99),
            border: on ? null : Border.all(color: pal.g1.withAlpha(subtle ? 0x1A : 0x28)),
          ),
          child: Center(child: Text(label, style: TextStyle(color: on ? pal.gDark : pal.muted, fontSize: subtle ? 10.5 : 11, fontWeight: FontWeight.w600))),
        ),
      ),
    );
  }

  Widget _choice(String label, bool on, VoidCallback onTap, NovaPalette pal) {
    return InkWell(
      onTap: () {
        _hTap();
        onTap();
      },
      borderRadius: BorderRadius.circular(11),
      child: Container(
        height: 36,
        decoration: BoxDecoration(
          gradient: on ? pal.gold : null,
          color: on ? null : pal.pill,
          borderRadius: BorderRadius.circular(11),
          border: on ? null : Border.all(color: pal.g1.withAlpha(0x24)),
        ),
        child: Center(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: on ? pal.gDark : pal.muted, fontSize: 11.5, fontWeight: FontWeight.w700))),
      ),
    );
  }
}

/* ============================================================================
 * MICRO CONTROLS
 * ==========================================================================*/

class _Ltr extends StatelessWidget {
  final String text;
  final TextStyle? style;
  final int? maxLines;
  final TextOverflow? overflow;
  const _Ltr(this.text, {this.style, this.maxLines, this.overflow});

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

class _TopBtn extends StatelessWidget {
  final IconData icon;
  final bool wa;
  final VoidCallback? onTap;
  const _TopBtn({required this.icon, this.wa = false, this.onTap});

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
        width: 37,
        height: 37,
        decoration: BoxDecoration(
          gradient: wa ? pal.waGrad : pal.cardBg,
          borderRadius: BorderRadius.circular(13),
          border: wa ? null : Border.all(color: pal.g1.withAlpha(0x32)),
        ),
        child: Icon(icon, size: 18.5, color: wa ? Colors.white : pal.g1),
      ),
    );
  }
}

class _WaBtn extends StatelessWidget {
  final String label;
  final IconData? icon;
  final bool primary;
  final bool danger;
  final bool loading;
  final Gradient? gradient;
  final Color? textColor;
  final VoidCallback? onTap;

  const _WaBtn({
    required this.label,
    this.icon,
    this.primary = false,
    this.danger = false,
    this.loading = false,
    this.gradient,
    this.textColor,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final grad = gradient ?? (primary ? pal.gold : null);
    final fg = textColor ?? (primary ? pal.gDark : (danger ? pal.err : pal.g1));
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
          height: 44,
          decoration: BoxDecoration(
            gradient: grad,
            color: grad == null ? (danger ? pal.errBg : pal.pill) : null,
            borderRadius: BorderRadius.circular(15),
            border: grad != null ? null : Border.all(color: danger ? pal.err.withAlpha(0x88) : pal.g1.withAlpha(0x30)),
          ),
          child: Center(
            child: loading
                ? SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.2, color: fg))
                : Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 11),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (icon != null) ...[Icon(icon, color: fg, size: 17.5), const SizedBox(width: 6)],
                        Flexible(
                          child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: fg, fontSize: 12.5, fontWeight: FontWeight.w700)),
                        ),
                      ],
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}
), '') + path, query: null, fragment: null);
      final req = await client.openUrl(method, uri).timeout(const Duration(seconds: 12));
      req.headers.set('Accept', 'application/json');
      req.headers.set('Content-Type', 'application/json');
      final key = _gwKeyCtrl.text.trim();
      if (key.isNotEmpty) {
        req.headers.set('apikey', key);
        req.headers.set('X-Api-Key', key);
        req.headers.set('Authorization', 'Bearer $key');
      }
      if (body != null) {
        req.add(utf8.encode(jsonEncode(body)));
      }
      final resp = await req.close().timeout(const Duration(seconds: 14));
      final raw = await utf8.decodeStream(resp);
      dynamic parsed;
      try {
        parsed = jsonDecode(raw);
      } catch (_) {}
      final ok = resp.statusCode >= 200 && resp.statusCode < 300;
      return (ok: ok, status: resp.statusCode, data: parsed, raw: raw, error: ok ? '' : 'HTTP ${resp.statusCode}');
    } catch (e) {
      return (ok: false, status: 0, data: null, raw: '', error: e.toString());
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _requestQrLink() async {
    if (_linkBusy) return;
    _hHeavy();
    await _saveAutoPrefs();
    final base = _gwUrlCtrl.text.trim();
    if (base.isEmpty) {
      setState(() => _showGatewayConfig = true);
      showNovaToast(context, 'أدخل رابط بوابة الواتساب (Evolution / WAHA) أولاً لطلب QR الحقيقي، أو استخدم الإرسال المباشر wa.me', error: true);
      return;
    }
    final inst = _gwInstCtrl.text.trim().isNotEmpty ? _gwInstCtrl.text.trim() : 'saif_net';
    setState(() {
      _linkBusy = true;
      _pairingCode = '';
      _qrPngBytes = null;
    });
    try {
      var r = await _gwHttp('GET', '/instance/connect/$inst');
      if (!r.ok) {
        r = await _gwHttp('GET', '/api/sessions/$inst/auth/qr');
      }
      if (!mounted) return;
      if (!r.ok) {
        setState(() {
          _waGatewayConnected = false;
          _waGatewayStatusText = 'تعذر الاتصال بالبوابة (${r.error})';
        });
        showNovaToast(context, 'تعذر جلب QR من البوابة: ${r.error}', error: true);
        return;
      }

      String b64 = '';
      bool alreadyOpen = false;
      if (r.data is Map) {
        final m = Map<String, dynamic>.from(r.data as Map);
        b64 = (m['base64'] ?? m['qrcode'] ?? m['qr'] ?? '').toString();
        final st = (m['state'] ?? m['status'] ?? (m['instance'] is Map ? (m['instance'] as Map)['state'] : '') ?? '').toString().toLowerCase();
        alreadyOpen = st == 'open' || st == 'connected' || st == 'working';
      }
      if (b64.contains(',')) b64 = b64.split(',').last;

      Uint8List? bytes;
      if (b64.isNotEmpty) {
        try {
          bytes = base64Decode(b64.trim());
        } catch (_) {}
      }

      setState(() {
        _qrPngBytes = bytes;
        _waGatewayConnected = alreadyOpen;
        _waGatewayStatusText = alreadyOpen
            ? 'متصل • نشط ($inst)'
            : (bytes != null ? 'امسح كود QR من واتساب هاتفك الآن' : 'تم الاتصال بالبوابة — تحقق من حالة الجلسة');
      });
      if (alreadyOpen) {
        showNovaToast(context, 'رقم واتساب الشبكة متصل ونشط بالفعل ✓');
      } else if (bytes != null) {
        showNovaToast(context, 'تم توليد كود QR الحي — امسحه من الأجهزة المرتبطة ✓');
      }
    } finally {
      if (mounted) setState(() => _linkBusy = false);
    }
  }

  Future<void> _requestPairingCode() async {
    if (_linkBusy) return;
    _hHeavy();
    await _saveAutoPrefs();
    final norm = _normalizePhone(_pairPhoneCtrl.text);
    if (norm.length < 9) {
      showNovaToast(context, 'أدخل رقم هاتف الشبكة بشكل صحيح (مثال: 0994xxxxxx)', error: true);
      return;
    }
    if (_gwUrlCtrl.text.trim().isEmpty) {
      setState(() => _showGatewayConfig = true);
      showNovaToast(context, 'أدخل رابط بوابة الواتساب (Bridge URL) أولاً لتوليد كود الربط الحقيقي', error: true);
      return;
    }
    final inst = _gwInstCtrl.text.trim().isNotEmpty ? _gwInstCtrl.text.trim() : 'saif_net';
    setState(() {
      _linkBusy = true;
      _qrPngBytes = null;
      _pairingCode = '';
    });
    try {
      var r = await _gwHttp('GET', '/instance/connect/$inst?number=$norm');
      if (!r.ok) {
        r = await _gwHttp('POST', '/api/sessions/$inst/auth/request-code', body: {'phoneNumber': norm});
      }
      if (!mounted) return;
      String code = '';
      if (r.data is Map) {
        final m = Map<String, dynamic>.from(r.data as Map);
        code = (m['pairingCode'] ?? m['code'] ?? '').toString().trim();
      }
      if (r.ok && code.isNotEmpty) {
        setState(() {
          _pairingCode = code;
          _waGatewayStatusText = 'أدخل كود الربط في واتساب (الأجهزة المرتبطة ← الربط برقم الهاتف)';
        });
        showNovaToast(context, 'تم إصدار كود الربط: $code ✓');
      } else {
        showNovaToast(context, 'تعذر استخراج كود الربط من البوابة (${r.error.isNotEmpty ? r.error : 'تأكد من دعم Pairing Code'})', error: true);
      }
    } finally {
      if (mounted) setState(() => _linkBusy = false);
    }
  }

  Future<void> _disconnectGateway() async {
    if (_linkBusy) return;
    _hHeavy();
    setState(() => _linkBusy = true);
    try {
      final inst = _gwInstCtrl.text.trim().isNotEmpty ? _gwInstCtrl.text.trim() : 'saif_net';
      if (_gwUrlCtrl.text.trim().isNotEmpty) {
        await _gwHttp('DELETE', '/instance/logout/$inst');
      }
      if (!mounted) return;
      setState(() {
        _waGatewayConnected = false;
        _qrPngBytes = null;
        _pairingCode = '';
        _waGatewayStatusText = 'تم فصل الرقم — وضع الإرسال المباشر (wa.me)';
      });
      showNovaToast(context, 'تم فصل رقم واتساب الشبكة ✓');
    } finally {
      if (mounted) setState(() => _linkBusy = false);
    }
  }

  Future<bool> _sendViaBridgeOrDirect(String rawPhone, String text) async {
    final norm = _normalizePhone(rawPhone);
    if (norm.isEmpty) return false;
    if (_gwUrlCtrl.text.trim().isNotEmpty && _waGatewayConnected) {
      final inst = _gwInstCtrl.text.trim().isNotEmpty ? _gwInstCtrl.text.trim() : 'saif_net';
      var r = await _gwHttp('POST', '/message/sendText/$inst', body: {'number': norm, 'text': text});
      if (!r.ok) {
        r = await _gwHttp('POST', '/api/sendText', body: {'session': inst, 'chatId': '$norm@c.us', 'text': text});
      }
      if (r.ok) return true;
    }
    final uri = Uri.parse('https://wa.me/$norm?text=${Uri.encodeComponent(text)}');
    await openExternalUrl(uri.toString());
    return true;
  }

  Future<void> _sendInstantTest() async {
    if (_testSendBusy) return;
    final norm = _normalizePhone(_testPhoneCtrl.text);
    if (norm.length < 9) {
      showNovaToast(context, 'أدخل رقم موبايل صالح للتجربة أولاً', error: true);
      return;
    }
    _hHeavy();
    setState(() => _testSendBusy = true);
    try {
      final msg = 'تجربة إرسال فوري من إدارة شبكة *$_networkName* ✅\nالربط يعمل بنجاح ونحن بخدمتك دائماً ✨';
      final ok = await _sendViaBridgeOrDirect(norm, msg);
      if (mounted) {
        showNovaToast(
          context,
          ok ? 'تم إرسال رسالة التجربة إلى +$norm بنجاح ✓' : 'تعذر الإرسال — تأكد من الرقم أو البوابة',
          error: !ok,
        );
      }
    } finally {
      if (mounted) setState(() => _testSendBusy = false);
    }
  }

  Future<void> _runAutoDueBatch(Set<String> sentToday) async {
    if (_batchRunning) {
      setState(() => _batchRunning = false);
      return;
    }
    await _saveAutoPrefs();
    final due = _subs.where((s) {
      if (s.phone.isEmpty || sentToday.contains(s.username)) return false;
      final isExp = s.expiryKind == ExpiryKind.expired;
      final isSoon = s.expiryKind == ExpiryKind.soon && (s.daysDelta ?? 999) <= _autoBeforeDays;
      return (_autoOnExpire && isExp) || (_autoBeforeExpiry && isSoon);
    }).toList();

    if (due.isEmpty) {
      showNovaToast(context, 'لا يوجد مشتركون مستحقون للإشعار حالياً ✓');
      return;
    }

    if (!_waGatewayConnected || _gwUrlCtrl.text.trim().isEmpty) {
      setState(() {
        _segment = 'due';
        _tab = 1;
      });
      showNovaToast(context, 'يوجد ${due.length} مشترك مستحق — جاهز للإرسال السريع في الطابور ⚡');
      return;
    }

    _hHeavy();
    setState(() {
      _batchRunning = true;
      _batchDone = 0;
      _batchTotal = due.length;
    });
    final rng = math.Random();
    int sentOk = 0;
    try {
      for (int i = 0; i < due.length; i++) {
        if (!mounted || !_batchRunning) break;
        final s = due[i];
        final tpl = s.expiryKind == ExpiryKind.expired ? _TplId.urgent : _TplId.reminder;
        final msg = _renderMessage(s, tpl);
        final ok = await _sendViaBridgeOrDirect(s.phone, msg);
        if (ok) {
          sentOk++;
          final now = DateTime.now();
          _sentLog.insert(
            0,
            _SentLogEntry(
              username: s.username,
              displayName: s.displayName,
              templateTitle: _kTplTitles[tpl] ?? 'تلقائي',
              dateIso: fmtDateIso(now),
              timeHm: '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}',
            ),
          );
          await _saveSentLog();
        }
        if (mounted) setState(() => _batchDone = i + 1);
        if (i < due.length - 1 && _batchRunning) {
          final delaySec = 8 + rng.nextInt(7);
          await Future<void>.delayed(Duration(seconds: delaySec));
        }
      }
    } finally {
      if (mounted) {
        setState(() => _batchRunning = false);
        showNovaToast(context, 'اكتملت دفعة الأتمتة: تم إرسال $sentOk من $_batchTotal رسالة (بحماية ضد الحظر) ✓');
      }
    }
  }

  Widget _buildAutomationTab(NovaPalette pal, Set<String> sentToday) {
    final dueNowCount = _subs.where((s) {
      if (s.phone.isEmpty || sentToday.contains(s.username)) return false;
      final isExp = s.expiryKind == ExpiryKind.expired;
      final isSoon = s.expiryKind == ExpiryKind.soon && (s.daysDelta ?? 999) <= _autoBeforeDays;
      return (_autoOnExpire && isExp) || (_autoBeforeExpiry && isSoon);
    }).length;

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(14, 2, 14, 38),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 1. LINK NETWORK WHATSAPP CARD (#1)
          NovaProCard(
            radius: 24,
            goldTint: true,
            accentStripe: _waGatewayConnected ? pal.ok : pal.g1,
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(gradient: pal.waGrad, borderRadius: BorderRadius.circular(13)),
                      child: const Icon(Icons.chat_rounded, color: Colors.white, size: 22),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('1. ربط رقم واتساب الشبكة', style: TextStyle(color: pal.text, fontSize: 15, fontWeight: FontWeight.w800)),
                          const SizedBox(height: 2),
                          Row(
                            children: [
                              Container(width: 7, height: 7, decoration: BoxDecoration(color: _waGatewayConnected ? pal.ok : pal.g1, shape: BoxShape.circle)),
                              const SizedBox(width: 5),
                              Flexible(
                                child: Text(
                                  _waGatewayStatusText,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(color: _waGatewayConnected ? pal.ok : pal.muted, fontSize: 11, fontWeight: FontWeight.w600),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    InkWell(
                      onTap: () {
                        _hTap();
                        setState(() => _showGatewayConfig = !_showGatewayConfig);
                      },
                      borderRadius: BorderRadius.circular(10),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                        decoration: BoxDecoration(color: pal.pill, borderRadius: BorderRadius.circular(10), border: Border.all(color: pal.g1.withAlpha(0x32))),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.settings_ethernet_rounded, color: pal.g1, size: 15),
                            const SizedBox(width: 4),
                            Text('البوابة', style: TextStyle(color: pal.g1, fontSize: 11, fontWeight: FontWeight.w700)),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),

                if (_showGatewayConfig) ...[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(11),
                    decoration: BoxDecoration(color: pal.bg.withAlpha(0xB0), borderRadius: BorderRadius.circular(15), border: Border.all(color: pal.g1.withAlpha(0x28))),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text('إعدادات بوابة الأتمتة (Evolution API / WAHA — اختياري)', style: TextStyle(color: pal.g2, fontSize: 11.5, fontWeight: FontWeight.w700)),
                        const SizedBox(height: 8),
                        Directionality(
                          textDirection: TextDirection.ltr,
                          child: TextField(
                            controller: _gwUrlCtrl,
                            onChanged: (_) => _saveAutoPrefs(),
                            style: TextStyle(color: pal.text, fontSize: 12.5),
                            decoration: const InputDecoration(labelText: 'Gateway URL (https://wa.yourserver.com)'),
                          ),
                        ),
                        const SizedBox(height: 7),
                        Row(
                          children: [
                            Expanded(
                              flex: 3,
                              child: Directionality(
                                textDirection: TextDirection.ltr,
                                child: TextField(
                                  controller: _gwKeyCtrl,
                                  onChanged: (_) => _saveAutoPrefs(),
                                  style: TextStyle(color: pal.text, fontSize: 12),
                                  decoration: const InputDecoration(labelText: 'API Key'),
                                ),
                              ),
                            ),
                            const SizedBox(width: 7),
                            Expanded(
                              flex: 2,
                              child: Directionality(
                                textDirection: TextDirection.ltr,
                                child: TextField(
                                  controller: _gwInstCtrl,
                                  onChanged: (_) => _saveAutoPrefs(),
                                  style: TextStyle(color: pal.text, fontSize: 12),
                                  decoration: const InputDecoration(labelText: 'Instance'),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],

                const SizedBox(height: 12),

                Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: _WaBtn(
                        label: 'ربط عبر QR Code',
                        icon: Icons.qr_code_2_rounded,
                        gradient: pal.waGrad,
                        textColor: Colors.white,
                        loading: _linkBusy,
                        onTap: _requestQrLink,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 2,
                      child: _WaBtn(
                        label: 'فصل الرقم',
                        icon: Icons.power_settings_new_rounded,
                        danger: true,
                        loading: _linkBusy,
                        onTap: _disconnectGateway,
                      ),
                    ),
                  ],
                ),

                const SizedBox(height: 12),

                Text('أو الربط برقم الهاتف (ممتاز للموبايل بدون كاميرا):', style: TextStyle(color: pal.muted, fontSize: 11.5, fontWeight: FontWeight.w600)),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: Directionality(
                        textDirection: TextDirection.ltr,
                        child: TextField(
                          controller: _pairPhoneCtrl,
                          keyboardType: TextInputType.phone,
                          onChanged: (_) => _saveAutoPrefs(),
                          style: TextStyle(color: pal.text, fontSize: 13.5),
                          decoration: const InputDecoration(hintText: '963994xxxxxx أو 0994xxxxxx'),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 2,
                      child: _WaBtn(
                        label: 'طلب كود الربط',
                        icon: Icons.pin_outlined,
                        primary: true,
                        loading: _linkBusy,
                        onTap: _requestPairingCode,
                      ),
                    ),
                  ],
                ),

                if (_qrPngBytes != null) ...[
                  const SizedBox(height: 12),
                  Center(
                    child: Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(16)),
                      child: Image.memory(_qrPngBytes!, width: 196, height: 196, fit: BoxFit.contain),
                    ),
                  ),
                ] else if (_pairingCode.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  InkWell(
                    onTap: () async {
                      await copyToClipboard(_pairingCode);
                      if (mounted) showNovaToast(context, 'تم نسخ كود الربط $_pairingCode ✓');
                    },
                    borderRadius: BorderRadius.circular(14),
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 14),
                      decoration: BoxDecoration(color: pal.okBg, borderRadius: BorderRadius.circular(14), border: Border.all(color: pal.ok)),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          _Ltr(_pairingCode, style: TextStyle(color: pal.ok, fontSize: 22, fontWeight: FontWeight.w900, letterSpacing: 4)),
                          const SizedBox(width: 10),
                          Icon(Icons.copy_rounded, color: pal.ok, size: 18),
                        ],
                      ),
                    ),
                  ),
                ] else ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(color: pal.pill, borderRadius: BorderRadius.circular(13), border: Border.all(color: pal.g1.withAlpha(0x22))),
                    child: Text(
                      'اضغط «ربط عبر QR Code» أو اطلب كود الربط برقم الهاتف (أو أرسل مباشرة عبر wa.me بدون سيرفر)',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: pal.muted, fontSize: 11.2),
                    ),
                  ),
                ],

                const SizedBox(height: 14),

                Text('تجربة الإرسال الفوري:', style: TextStyle(color: pal.g2, fontSize: 12, fontWeight: FontWeight.w700)),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: Directionality(
                        textDirection: TextDirection.ltr,
                        child: TextField(
                          controller: _testPhoneCtrl,
                          keyboardType: TextInputType.phone,
                          style: TextStyle(color: pal.text, fontSize: 13.5),
                          decoration: const InputDecoration(hintText: 'أدخل رقم موبايل للتجربة'),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 2,
                      child: _WaBtn(
                        label: 'إرسال تجربة',
                        icon: Icons.send_rounded,
                        gradient: pal.waGrad,
                        textColor: Colors.white,
                        loading: _testSendBusy,
                        onTap: _sendInstantTest,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),

          const SizedBox(height: 14),

          // 2. AUTO-SEND RULES + ANTI-BAN SHIELD CARD
          NovaProCard(
            radius: 24,
            accentStripe: _autoEnabled ? pal.ok : pal.g2,
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('تفعيل الإرسال التلقائي', style: TextStyle(color: pal.text, fontSize: 15, fontWeight: FontWeight.w800)),
                          const SizedBox(height: 2),
                          Row(
                            children: [
                              Icon(Icons.verified_user_rounded, color: pal.ok, size: 14),
                              const SizedBox(width: 4),
                              Text('حماية ضد الحظر مفعّلة (تأخير عشوائي 8–14ث)', style: TextStyle(color: pal.ok, fontSize: 10.8, fontWeight: FontWeight.w700)),
                            ],
                          ),
                        ],
                      ),
                    ),
                    Switch.adaptive(
                      activeTrackColor: pal.ok,
                      value: _autoEnabled,
                      onChanged: (v) {
                        _hTap();
                        setState(() => _autoEnabled = v);
                        _saveAutoPrefs();
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                _autoRuleRow('عند الانتهاء والإيقاف / التقييد', Icons.block_rounded, pal.err, _autoOnExpire, (v) {
                  setState(() => _autoOnExpire = v);
                  _saveAutoPrefs();
                }, pal),
                const SizedBox(height: 7),
                _autoRuleRow('عند الدفع وإصدار وصل بالمبلغ', Icons.payments_outlined, pal.g1, _autoOnPayment, (v) {
                  setState(() => _autoOnPayment = v);
                  _saveAutoPrefs();
                }, pal),
                const SizedBox(height: 7),
                _autoRuleRow('عند التجديد أو التفعيل', Icons.autorenew_rounded, pal.ok, _autoOnRenew, (v) {
                  setState(() => _autoOnRenew = v);
                  _saveAutoPrefs();
                }, pal),
                const SizedBox(height: 7),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
                  decoration: BoxDecoration(
                    color: pal.pill,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: _autoBeforeExpiry ? pal.warn.withAlpha(0x77) : pal.g1.withAlpha(0x22)),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.hourglass_bottom_rounded, color: pal.warn, size: 18),
                      const SizedBox(width: 8),
                      Text('تنبيه قبل الانتهاء بـ', style: TextStyle(color: pal.text, fontSize: 12.5, fontWeight: FontWeight.w700)),
                      const SizedBox(width: 8),
                      SizedBox(
                        width: 52,
                        height: 34,
                        child: Directionality(
                          textDirection: TextDirection.ltr,
                          child: TextField(
                            controller: _beforeDaysCtrl,
                            keyboardType: TextInputType.number,
                            textAlign: TextAlign.center,
                            onChanged: (_) => _saveAutoPrefs(),
                            style: TextStyle(color: pal.g1, fontSize: 13.5, fontWeight: FontWeight.w800),
                            decoration: const InputDecoration(contentPadding: EdgeInsets.symmetric(horizontal: 4, vertical: 4)),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text('أيام', style: TextStyle(color: pal.muted, fontSize: 12)),
                      const Spacer(),
                      Switch.adaptive(
                        activeTrackColor: pal.warn,
                        value: _autoBeforeExpiry,
                        onChanged: (v) {
                          setState(() => _autoBeforeExpiry = v);
                          _saveAutoPrefs();
                        },
                      ),
                    ],
                  ),
                ),

                if (_batchRunning) ...[
                  const SizedBox(height: 10),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('جارٍ الإرسال التلقائي بحماية ضد الحظر…', style: TextStyle(color: pal.ok, fontSize: 11.5, fontWeight: FontWeight.w700)),
                      _Ltr('$_batchDone / $_batchTotal', style: TextStyle(color: pal.text, fontSize: 11.5, fontWeight: FontWeight.w800)),
                    ],
                  ),
                  const SizedBox(height: 5),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(99),
                    child: LinearProgressIndicator(
                      value: _batchTotal > 0 ? (_batchDone / _batchTotal).clamp(0.0, 1.0) : null,
                      minHeight: 6,
                      backgroundColor: const Color(0x18FFFFFF),
                      color: pal.ok,
                    ),
                  ),
                ],

                const SizedBox(height: 12),
                _WaBtn(
                  label: _batchRunning
                      ? 'إيقاف الإرسال التلقائي'
                      : 'تنفيذ الإشعارات المستحقة الآن ($dueNowCount مشترك)',
                  icon: _batchRunning ? Icons.stop_rounded : Icons.rocket_launch_rounded,
                  primary: !_batchRunning,
                  danger: _batchRunning,
                  onTap: () => _runAutoDueBatch(sentToday),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _autoRuleRow(String title, IconData icon, Color col, bool val, ValueChanged<bool> onChanged, NovaPalette pal) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
        decoration: BoxDecoration(
          color: pal.pill,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: val ? col.withAlpha(0x55) : pal.g1.withAlpha(0x20)),
        ),
        child: Row(
          children: [
            Icon(icon, color: col, size: 18),
            const SizedBox(width: 8),
            Expanded(child: Text(title, style: TextStyle(color: pal.text, fontSize: 12.5, fontWeight: FontWeight.w700))),
            Switch.adaptive(
              activeTrackColor: col,
              value: val,
              onChanged: (v) {
                _hTap();
                onChanged(v);
              },
            ),
          ],
        ),
      );

  // ---------------------------------------------------------------------------
  // TAB 1: TURBO SEQUENTIAL CAMPAIGN RUNNER
  // ---------------------------------------------------------------------------

  Widget _buildQueueTab(NovaPalette pal, Set<String> sentToday) {
    final queue = _queueList();
    final nextSub = queue.isNotEmpty ? queue.first : null;
    final totalSegmentCount = _subs.where((s) {
      if (_segment == 'due') return !s.disabled && (s.expiryKind == ExpiryKind.expired || s.expiryKind == ExpiryKind.soon);
      if (_segment == 'expired') return !s.disabled && s.expiryKind == ExpiryKind.expired;
      if (_segment == 'soon') return !s.disabled && s.expiryKind == ExpiryKind.soon;
      if (_segment == 'offline') return !s.disabled && !s.online;
      if (_segment == 'tower') return !s.disabled && (_selectedTower.isNotEmpty && s.tower == _selectedTower);
      return true;
    }).length;
    final doneInSegment = (totalSegmentCount - queue.length).clamp(0, totalSegmentCount);

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
          child: Column(
            children: [
              // Audience Segment Pills
              SizedBox(
                height: 31,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    _pill('المستحقون للتجديد', _segment == 'due', () => setState(() { _segment = 'due'; _activeTpl = _TplId.reminder; }), pal),
                    _pill('منتهون فقط', _segment == 'expired', () => setState(() { _segment = 'expired'; _activeTpl = _TplId.urgent; }), pal),
                    _pill('قريبو الانتهاء', _segment == 'soon', () => setState(() { _segment = 'soon'; _activeTpl = _TplId.reminder; }), pal),
                    _pill('منقطعون الآن', _segment == 'offline', () => setState(() => _segment = 'offline'), pal),
                    _pill('بث لبرج كامل', _segment == 'tower', () => setState(() { _segment = 'tower'; _activeTpl = _TplId.outage; }), pal),
                    _pill('كل المشتركين', _segment == 'all', () => setState(() { _segment = 'all'; _activeTpl = _TplId.broadcast; }), pal),
                  ],
                ),
              ),

              if (_segment == 'tower' && _towers.isNotEmpty) ...[
                const SizedBox(height: 6),
                SizedBox(
                  height: 29,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    children: _towers
                        .map((t) => _pill('برج: $t', _selectedTower == t, () => setState(() => _selectedTower = t), pal, subtle: true))
                        .toList(),
                  ),
                ),
              ],

              const SizedBox(height: 7),
              // Active Template Selector Strip right inside the Queue!
              SizedBox(
                height: 29,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: _TplId.values.map((id) {
                    return _pill(
                      'قالب: ${_kTplTitles[id]}',
                      _activeTpl == id,
                      () => setState(() {
                        _activeTpl = id;
                        _tplEditorCtrl.text = _templates[id] ?? '';
                      }),
                      pal,
                      subtle: true,
                    );
                  }).toList(),
                ),
              ),

              const SizedBox(height: 7),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _searchCtrl,
                      onChanged: (_) => setState(() {}),
                      style: TextStyle(color: pal.text, fontSize: 13),
                      decoration: InputDecoration(
                        hintText: 'بحث بالاسم، اليوزر، الرقم، أو البرج…',
                        prefixIcon: Icon(Icons.search_rounded, color: pal.g2),
                      ),
                    ),
                  ),
                  const SizedBox(width: 7),
                  InkWell(
                    onTap: () {
                      _hTap();
                      setState(() => _hideSentToday = !_hideSentToday);
                    },
                    borderRadius: BorderRadius.circular(13),
                    child: Container(
                      height: 46,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      decoration: BoxDecoration(
                        color: _hideSentToday ? pal.okBg : pal.pill,
                        borderRadius: BorderRadius.circular(13),
                        border: Border.all(color: _hideSentToday ? pal.ok : pal.g1.withAlpha(0x28)),
                      ),
                      child: Center(
                        child: Text(
                          _hideSentToday ? 'إخفاء المرسل' : 'عرض الكل',
                          style: TextStyle(color: _hideSentToday ? pal.ok : pal.muted, fontSize: 11, fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),

        // TURBO "NEXT TARGET" LAUNCHER CARD
        if (nextSub != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 9),
            child: NovaProCard(
              radius: 24,
              goldTint: true,
              accentStripe: pal.ok,
              padding: const EdgeInsets.all(13),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                        decoration: BoxDecoration(gradient: pal.waGrad, borderRadius: BorderRadius.circular(99)),
                        child: Text(
                          'التالي في الطابور (${queue.length} متبقّي)',
                          style: const TextStyle(color: Colors.white, fontSize: 10.5, fontWeight: FontWeight.w800),
                        ),
                      ),
                      const Spacer(),
                      if (totalSegmentCount > 0)
                        _Ltr('$doneInSegment / $totalSegmentCount', style: TextStyle(color: pal.g1, fontSize: 11.5, fontWeight: FontWeight.w700)),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(nextSub.displayName, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 16, fontWeight: FontWeight.w800)),
                            const SizedBox(height: 2),
                            Text(
                              '${nextSub.username} • ${nextSub.daysLabelAr}${nextSub.tower.isNotEmpty ? ' • ${nextSub.tower}' : ''}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: pal.muted, fontSize: 11.5),
                            ),
                          ],
                        ),
                      ),
                      if (!nextSub.hasPhone)
                        InkWell(
                          onTap: () => _editSubPhone(nextSub),
                          borderRadius: BorderRadius.circular(11),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                            decoration: BoxDecoration(color: pal.warnBg, borderRadius: BorderRadius.circular(11)),
                            child: Text('+ رقم', style: TextStyle(color: pal.warn, fontSize: 11.5, fontWeight: FontWeight.w800)),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        flex: 3,
                        child: _WaBtn(
                          label: nextSub.hasPhone ? 'إرسال واتساب الآن ← التالي' : 'نسخ الرسالة ← التالي',
                          icon: Icons.send_rounded,
                          gradient: pal.waGrad,
                          textColor: Colors.white,
                          onTap: () => _sendToSub(nextSub),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 2,
                        child: _WaBtn(
                          label: 'بطاقة VIP',
                          icon: Icons.badge_outlined,
                          primary: true,
                          onTap: () {
                            setState(() {
                              _cardTarget = nextSub;
                              _tab = 3;
                            });
                          },
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),

        // REMAINING QUEUE LIST
        Expanded(
          child: RefreshIndicator(
            color: pal.g1,
            backgroundColor: pal.cardTop,
            onRefresh: _loadRouterData,
            child: queue.isEmpty
                ? ListView(
                    children: [
                      const SizedBox(height: 46),
                      Icon(Icons.check_circle_outline_rounded, color: pal.ok, size: 50),
                      const SizedBox(height: 10),
                      Center(
                        child: Text(
                          'اكتمل الطابور! لا يوجد مشتركون متبقّون في هذا الفلتر ✓',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: pal.ok, fontSize: 13.5, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(14, 0, 14, 34),
                    itemCount: queue.length,
                    itemBuilder: (context, idx) {
                      final s = queue[idx];
                      final wasSent = sentToday.contains(s.username);
                      final col = s.expiryKind == ExpiryKind.expired
                          ? pal.err
                          : (s.expiryKind == ExpiryKind.soon ? pal.warn : (s.online ? pal.ok : pal.sky));
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 9),
                        child: NovaProCard(
                          radius: 20,
                          accentStripe: col,
                          padding: const EdgeInsets.all(11),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            s.displayName,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(color: pal.text, fontSize: 14, fontWeight: FontWeight.w700),
                                          ),
                                        ),
                                        if (wasSent)
                                          Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                            decoration: BoxDecoration(color: pal.okBg, borderRadius: BorderRadius.circular(99)),
                                            child: Text('أُرسل ✓', style: TextStyle(color: pal.ok, fontSize: 9.5, fontWeight: FontWeight.w800)),
                                          ),
                                      ],
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      '${s.username} • ${s.daysLabelAr}${s.price.isNotEmpty ? ' • ${s.price}\$' : ''}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(color: col, fontSize: 11, fontWeight: FontWeight.w600),
                                    ),
                                    const SizedBox(height: 2),
                                    GestureDetector(
                                      onTap: () => _editSubPhone(s),
                                      child: _Ltr(
                                        s.hasPhone
                                            ? s.phone
                                            : (s.harvestedPhone.isNotEmpty ? 'مكتشف: ${s.harvestedPhone} (اضغط للحفظ)' : '+ إضافة رقم واتساب'),
                                        style: TextStyle(color: s.hasPhone ? pal.muted : pal.warn, fontSize: 11),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              InkWell(
                                onTap: () {
                                  _hTap();
                                  setState(() {
                                    _cardTarget = s;
                                    _tab = 3;
                                  });
                                },
                                borderRadius: BorderRadius.circular(11),
                                child: Container(
                                  width: 36,
                                  height: 36,
                                  decoration: BoxDecoration(color: pal.pill, borderRadius: BorderRadius.circular(11), border: Border.all(color: pal.g1.withAlpha(0x32))),
                                  child: Icon(Icons.badge_outlined, color: pal.g1, size: 18),
                                ),
                              ),
                              const SizedBox(width: 6),
                              InkWell(
                                onTap: () => _sendToSub(s),
                                borderRadius: BorderRadius.circular(11),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
                                  decoration: BoxDecoration(gradient: pal.waGrad, borderRadius: BorderRadius.circular(11)),
                                  child: Text(
                                    s.hasPhone ? 'إرسال' : 'نسخ',
                                    style: const TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.w800),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // TAB 1: SMART TEMPLATES + LIVE WHATSAPP CHAT BUBBLE PREVIEW
  // ---------------------------------------------------------------------------

  Widget _buildTemplatesTab(NovaPalette pal) {
    final sampleSub = _subs.isNotEmpty
        ? _subs.first
        : _WaSub(
            id: '',
            username: 'ahmed_net',
            password: '****',
            fullName: 'أحمد العلي',
            profile: '4M-VIP',
            price: '10',
            tower: 'البرج الشمالي',
            expiry: fmtDateIso(DateTime.now().add(const Duration(days: 2))),
            rawComment: '',
            disabled: false,
            online: true,
            activeIp: '10.0.0.12',
            expiryKind: ExpiryKind.soon,
            daysDelta: 2,
            phone: '0960663450',
            harvestedPhone: '',
          );

    final livePreview = _renderMessage(sampleSub, _activeTpl);

    const vars = [
      ('{name}', 'الاسم'),
      ('{user}', 'اليوزر'),
      ('{pass}', 'كلمة السر'),
      ('{profile}', 'الباقة'),
      ('{price}', 'السعر'),
      ('{date}', 'الانتهاء'),
      ('{days}', 'المتبقي'),
      ('{tower}', 'البرج'),
      ('{net}', 'الشبكة'),
      ('{pay}', 'الدفع'),
    ];

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(14, 2, 14, 34),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 6-Template Selector Pills
          SizedBox(
            height: 32,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: _TplId.values.map((id) {
                return _pill(
                  _kTplTitles[id]!,
                  _activeTpl == id,
                  () => setState(() {
                    _activeTpl = id;
                    _tplEditorCtrl.text = _templates[id] ?? '';
                  }),
                  pal,
                );
              }).toList(),
            ),
          ),
          const SizedBox(height: 10),

          // Authentic Live WhatsApp Chat Bubble Preview!
          Container(
            padding: const EdgeInsets.all(13),
            decoration: BoxDecoration(
              color: const Color(0xFF0B141A),
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: pal.ok.withAlpha(0x45)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(Icons.visibility_outlined, color: pal.ok, size: 15),
                    const SizedBox(width: 6),
                    Text('معاينة فورية داخل واتساب (${sampleSub.displayName})', style: TextStyle(color: pal.ok, fontSize: 11, fontWeight: FontWeight.w700)),
                  ],
                ),
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
                  decoration: const BoxDecoration(
                    color: Color(0xFF005C4B),
                    borderRadius: BorderRadius.only(
                      topLeft: Radius.circular(16),
                      topRight: Radius.circular(4),
                      bottomLeft: Radius.circular(16),
                      bottomRight: Radius.circular(16),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        livePreview,
                        style: const TextStyle(color: Color(0xFFE9EDEF), fontSize: 12.8, height: 1.48),
                      ),
                      const SizedBox(height: 4),
                      const Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          Text('الآن', style: TextStyle(color: Color(0xAAFFFFFF), fontSize: 10)),
                          SizedBox(width: 4),
                          Icon(Icons.done_all_rounded, color: Color(0xFF53BDEB), size: 14),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 12),

          // Editor + One-Tap Variable Chips
          NovaProCard(
            radius: 22,
            padding: const EdgeInsets.all(13),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('نص القالب (${_kTplTitles[_activeTpl]})', style: TextStyle(color: pal.g1, fontSize: 13.5, fontWeight: FontWeight.w700)),
                const SizedBox(height: 8),
                TextField(
                  controller: _tplEditorCtrl,
                  maxLines: 5,
                  onChanged: (v) => setState(() => _templates[_activeTpl] = v),
                  style: TextStyle(color: pal.text, fontSize: 13, height: 1.4),
                  decoration: const InputDecoration(hintText: 'اكتب نص الرسالة هنا…'),
                ),
                const SizedBox(height: 9),
                Text('إدراج متغير ذكي بلمسة:', style: TextStyle(color: pal.muted, fontSize: 11)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: vars.map((v) {
                    return InkWell(
                      onTap: () {
                        _hTap();
                        final cur = _tplEditorCtrl.text;
                        final sel = _tplEditorCtrl.selection;
                        final idx = sel.isValid && sel.start >= 0 ? sel.start : cur.length;
                        final next = '${cur.substring(0, idx)}${v.$1}${cur.substring(idx)}';
                        _tplEditorCtrl.text = next;
                        _tplEditorCtrl.selection = TextSelection.collapsed(offset: idx + v.$1.length);
                        setState(() => _templates[_activeTpl] = next);
                      },
                      borderRadius: BorderRadius.circular(10),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                        decoration: BoxDecoration(color: pal.pill, borderRadius: BorderRadius.circular(10), border: Border.all(color: pal.g1.withAlpha(0x2E))),
                        child: Text('${v.$2} ${v.$1}', style: TextStyle(color: pal.g1, fontSize: 11, fontWeight: FontWeight.w600)),
                      ),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: _WaBtn(
                        label: 'حفظ القالب',
                        icon: Icons.save_rounded,
                        primary: true,
                        onTap: () async {
                          await _saveTemplatesAndPrefs();
                          if (mounted) showNovaToast(context, 'تم حفظ القالب بنجاح ✓');
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    _WaBtn(
                      label: 'استعادة الافتراضي',
                      onTap: () {
                        final def = _kDefaultTemplates[_activeTpl] ?? '';
                        setState(() {
                          _templates[_activeTpl] = def;
                          _tplEditorCtrl.text = def;
                        });
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),

          const SizedBox(height: 12),

          // Global WhatsApp Settings (Country Code + ShamCash / Payment Note)
          NovaProCard(
            radius: 22,
            padding: const EdgeInsets.all(13),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('إعدادات الإرسال والدفع ({pay})', style: TextStyle(color: pal.g2, fontSize: 13.5, fontWeight: FontWeight.w700)),
                const SizedBox(height: 10),
                Row(
                  children: [
                    SizedBox(
                      width: 96,
                      child: Directionality(
                        textDirection: TextDirection.ltr,
                        child: TextField(
                          controller: _countryCtrl,
                          keyboardType: TextInputType.number,
                          onChanged: (v) => _countryCode = v.trim(),
                          style: TextStyle(color: pal.text, fontSize: 14, fontWeight: FontWeight.w700),
                          decoration: const InputDecoration(labelText: 'رمز الدولة'),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: _payNoteCtrl,
                        onChanged: (v) => setState(() => _payNote = v),
                        style: TextStyle(color: pal.text, fontSize: 13),
                        decoration: const InputDecoration(labelText: 'ملاحظة الدفع / شام كاش ({pay})'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                _WaBtn(
                  label: 'حفظ إعدادات الواتساب',
                  icon: Icons.check_circle_outline_rounded,
                  onTap: () async {
                    await _saveTemplatesAndPrefs();
                    if (mounted) showNovaToast(context, 'تم حفظ رمز الدولة وملاحظة الدفع ✓');
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // TAB 2: EXECUTIVE 3.0x PNG STATEMENT & REMINDER CARD STUDIO
  // ---------------------------------------------------------------------------

  Widget _buildVipCardStudioTab(NovaPalette pal) {
    final s = _cardTarget;
    if (s == null) {
      return Center(child: Text('لا يوجد مشتركون للعرض حالياً', style: TextStyle(color: pal.muted)));
    }

    final userPays = _payments.where((p) => p.username == s.username).toList();
    final lastPay = userPays.isNotEmpty ? userPays.first : null;
    final totalPaid = userPays.fold<double>(0, (sum, p) => sum + p.amount);

    final modeTitle = _cardMode == 0
        ? 'تذكير تجديد الاشتراك'
        : (_cardMode == 1 ? 'كشف حساب مشترك' : 'بطاقة بيانات الدخول');
    final accentCol = _cardMode == 0
        ? (s.expiryKind == ExpiryKind.expired ? pal.err : pal.g1)
        : (_cardMode == 1 ? pal.ok : pal.sky);

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(14, 2, 14, 34),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Subscriber Quick Switcher
          SizedBox(
            height: 32,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: _subs.take(25).map((sub) {
                return _pill(
                  sub.displayName,
                  sub.username == s.username,
                  () => setState(() => _cardTarget = sub),
                  pal,
                );
              }).toList(),
            ),
          ),
          const SizedBox(height: 8),

          // 3 Card Mode Tabs
          Row(
            children: [
              Expanded(child: _choice('تذكير تجديد', _cardMode == 0, () => setState(() => _cardMode = 0), pal)),
              const SizedBox(width: 6),
              Expanded(child: _choice('كشف حساب', _cardMode == 1, () => setState(() => _cardMode = 1), pal)),
              const SizedBox(width: 6),
              Expanded(child: _choice('بيانات دخول', _cardMode == 2, () => setState(() => _cardMode = 2), pal)),
            ],
          ),
          const SizedBox(height: 12),

          // EXPORTABLE 3.0x LUXURY PNG CARD
          RepaintBoundary(
            key: _vipCardKey,
            child: Container(
              padding: const EdgeInsets.all(1.5),
              decoration: BoxDecoration(gradient: pal.gold, borderRadius: BorderRadius.circular(26)),
              child: Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(gradient: pal.cardGoldBg, borderRadius: BorderRadius.circular(24.5)),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(gradient: pal.gold, borderRadius: BorderRadius.circular(14)),
                          child: Icon(Icons.wifi_tethering_rounded, color: pal.gDark, size: 24),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _Ltr(_networkName, style: TextStyle(color: pal.g1, fontSize: 18, fontWeight: FontWeight.w800)),
                              Text(modeTitle, style: TextStyle(color: pal.muted, fontSize: 11.5)),
                            ],
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(color: accentCol.withAlpha(0x28), borderRadius: BorderRadius.circular(99)),
                          child: Text(
                            _cardMode == 2 ? 'حساب مفعّل' : s.daysLabelAr,
                            style: TextStyle(color: accentCol, fontSize: 10.5, fontWeight: FontWeight.w800),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 15),

                    // Subscriber Highlight Box
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: pal.bg.withAlpha(0xD5),
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(color: pal.g1.withAlpha(0x3D)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(s.displayName, style: TextStyle(color: pal.text, fontSize: 18, fontWeight: FontWeight.w800)),
                          const SizedBox(height: 4),
                          _Ltr(
                            'USER: ${s.username}${_cardMode == 2 && s.password.isNotEmpty ? '   •   PASS: ${s.password}' : ''}',
                            style: TextStyle(color: pal.g1, fontSize: 13, fontWeight: FontWeight.w700, letterSpacing: 0.6),
                          ),
                          const SizedBox(height: 10),
                          _cardLine('الباقة', s.profile.isNotEmpty ? s.profile : '—', pal),
                          if (s.tower.isNotEmpty) _cardLine('القطاع / البرج', s.tower, pal),
                          _cardLine('تاريخ الانتهاء', s.expiry.isNotEmpty ? s.expiry : '—', pal, ltr: true),
                          if (s.price.isNotEmpty) _cardLine('قيمة الاشتراك', '${s.price}\$', pal, ltr: true),
                          if (_cardMode == 1) ...[
                            _cardLine('إجمالي المدفوعات المسجّلة', '${totalPaid.toStringAsFixed(1)}\$ (${userPays.length} دفعة)', pal, ltr: true),
                            if (lastPay != null)
                              _cardLine('آخر دفعة', '${lastPay.amount}\$ في ${lastPay.createdAt.split(' ').first}', pal, ltr: true),
                          ],
                        ],
                      ),
                    ),

                    if (_payNote.trim().isNotEmpty) ...[
                      const SizedBox(height: 11),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        decoration: BoxDecoration(color: pal.pill, borderRadius: BorderRadius.circular(12)),
                        child: Text(_payNote, textAlign: TextAlign.center, style: TextStyle(color: pal.sub, fontSize: 11.5)),
                      ),
                    ],
                    const SizedBox(height: 9),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text('صادر عبر نظام Nova ISP', style: TextStyle(color: pal.muted, fontSize: 10)),
                        _Ltr(_todayIso(), style: TextStyle(color: pal.muted, fontSize: 10)),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),

          const SizedBox(height: 14),
          _WaBtn(
            label: 'إرسال البطاقة كصورة PNG 3x عبر واتساب',
            icon: Icons.share_rounded,
            gradient: pal.waGrad,
            textColor: Colors.white,
            loading: _sharingCard,
            onTap: () => _shareVipCardPng(s),
          ),
          const SizedBox(height: 8),
          _WaBtn(
            label: 'إرسال نصي مباشر في محادثة واتساب',
            icon: Icons.chat_rounded,
            onTap: () => _sendToSub(
              s,
              tplOverride: _cardMode == 2 ? _TplId.welcome : (s.expiryKind == ExpiryKind.expired ? _TplId.urgent : _TplId.reminder),
            ),
          ),
        ],
      ),
    );
  }

  Widget _cardLine(String k, String v, NovaPalette pal, {bool ltr = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3.5),
      child: Row(
        children: [
          Text(k, style: TextStyle(color: pal.muted, fontSize: 12)),
          const SizedBox(width: 8),
          Expanded(
            child: Align(
              alignment: AlignmentDirectional.centerEnd,
              child: ltr
                  ? _Ltr(v, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 12.5, fontWeight: FontWeight.w700))
                  : Text(v, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 12.5, fontWeight: FontWeight.w700)),
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // TAB 3: PHONEBOOK HEALTH RADAR, AUTO-HARVESTER & SENT LOG
  // ---------------------------------------------------------------------------

  Widget _buildPhonebookTab(NovaPalette pal, Set<String> sentToday) {
    final harvestable = _subs.where((s) => !s.hasPhone && s.harvestedPhone.isNotEmpty).toList();
    final missing = _subs.where((s) => !s.hasPhone).toList();
    final q = _phoneSearchCtrl.text.trim().toLowerCase();
    final filteredMissing = missing.where((s) {
      if (q.isEmpty) return true;
      return '${s.username} ${s.fullName} ${s.tower}'.toLowerCase().contains(q);
    }).toList();

    final todayLogs = _sentLog.where((e) => e.dateIso == _todayIso()).toList();
    final pct = _subs.isEmpty ? 0 : (((_subs.length - missing.length) / _subs.length) * 100).round();

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(14, 2, 14, 34),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Phonebook Coverage Card
          NovaProCard(
            radius: 22,
            goldTint: true,
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('جاهزية دليل أرقام الواتساب', style: TextStyle(color: pal.g1, fontSize: 15, fontWeight: FontWeight.w700)),
                          Text('يوجد ${_subs.length - missing.length} رقم محفوظ • ينقص ${missing.length} مشترك', style: TextStyle(color: pal.muted, fontSize: 11.5)),
                        ],
                      ),
                    ),
                    _Ltr('$pct%', style: TextStyle(color: pal.g1, fontSize: 22, fontWeight: FontWeight.w800)),
                  ],
                ),
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(99),
                  child: LinearProgressIndicator(
                    value: (pct / 100.0).clamp(0.03, 1.0),
                    minHeight: 7,
                    backgroundColor: const Color(0x18FFFFFF),
                    color: pct >= 70 ? pal.ok : pal.g1,
                  ),
                ),
                if (harvestable.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  _WaBtn(
                    label: 'استخراج وحفظ ${harvestable.length} رقم تلقائياً من تعليقات الراوتر ⚡',
                    icon: Icons.auto_fix_high_rounded,
                    primary: true,
                    loading: _busy,
                    onTap: _autoHarvestAllPhones,
                  ),
                ],
              ],
            ),
          ),

          // Sent-Today Log Section
          if (todayLogs.isNotEmpty) ...[
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(child: Text('سجل إرسال اليوم (${todayLogs.length})', style: TextStyle(color: pal.ok, fontSize: 13.5, fontWeight: FontWeight.w700))),
                TextButton(
                  onPressed: () async {
                    setState(() => _sentLog.removeWhere((e) => e.dateIso == _todayIso()));
                    await _saveSentLog();
                    if (mounted) showNovaToast(context, 'تم تصفير سجل اليوم — كل المشتركين عادوا للطابور ✓');
                  },
                  child: Text('تصفير اليوم', style: TextStyle(color: pal.err, fontSize: 11.5, fontWeight: FontWeight.w700)),
                ),
              ],
            ),
            ...todayLogs.take(12).map((e) => Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: NovaProCard(
                    radius: 16,
                    accentStripe: pal.ok,
                    padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text('${e.displayName} (${e.templateTitle})', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 12.5, fontWeight: FontWeight.w600)),
                        ),
                        _Ltr(e.timeHm, style: TextStyle(color: pal.muted, fontSize: 11)),
                      ],
                    ),
                  ),
                )),
          ],

          // Missing Phones Inline Quick-Fill List
          const SizedBox(height: 14),
          Text('مشتركون بدون رقم واتساب (${missing.length})', style: TextStyle(color: pal.warn, fontSize: 13.5, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          TextField(
            controller: _phoneSearchCtrl,
            onChanged: (_) => setState(() {}),
            style: TextStyle(color: pal.text, fontSize: 13),
            decoration: InputDecoration(
              hintText: 'ابحث لإضافة رقم مشترك بسرعة…',
              prefixIcon: Icon(Icons.search_rounded, color: pal.g2),
            ),
          ),
          const SizedBox(height: 8),
          if (filteredMissing.isEmpty)
            NovaProCard(
              radius: 18,
              padding: const EdgeInsets.all(16),
              child: Center(child: Text('رائع! كل المشتركين لديهم أرقام مسجّلة ✓', style: TextStyle(color: pal.ok, fontWeight: FontWeight.w600))),
            )
          else
            ...filteredMissing.take(40).map((s) => Padding(
                  padding: const EdgeInsets.only(bottom: 7),
                  child: NovaProCard(
                    radius: 18,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                    onTap: () => _editSubPhone(s),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(s.displayName, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 13.5, fontWeight: FontWeight.w700)),
                              Text(
                                '${s.username}${s.tower.isNotEmpty ? ' • ${s.tower}' : ''}${s.harvestedPhone.isNotEmpty ? ' • مكتشف: ${s.harvestedPhone}' : ''}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: pal.muted, fontSize: 11),
                              ),
                            ],
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(color: pal.g1.withAlpha(0x22), borderRadius: BorderRadius.circular(10)),
                          child: Text('+ رقم', style: TextStyle(color: pal.g1, fontSize: 11.5, fontWeight: FontWeight.w700)),
                        ),
                      ],
                    ),
                  ),
                )),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // MICRO HELPERS
  // ---------------------------------------------------------------------------

  Widget _kpi(String label, String val, String sub, Color col, bool active, VoidCallback onTap, NovaPalette pal) {
    return Expanded(
      child: NovaProCard(
        radius: 18,
        goldTint: active,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 9),
        onTap: onTap,
        child: Column(
          children: [
            _Ltr(val, style: TextStyle(color: col, fontSize: 18, fontWeight: FontWeight.w700, height: 1.05)),
            const SizedBox(height: 2),
            Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 9.8, fontWeight: FontWeight.w600)),
            const SizedBox(height: 1),
            Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.muted, fontSize: 9.3)),
          ],
        ),
      ),
    );
  }

  Widget _tabChip(int idx, String label, IconData icon, NovaPalette pal) {
    final on = _tab == idx;
    return Expanded(
      child: InkWell(
        onTap: () {
          _hTap();
          setState(() => _tab = idx);
        },
        borderRadius: BorderRadius.circular(12),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 170),
          padding: const EdgeInsets.symmetric(vertical: 7),
          decoration: BoxDecoration(gradient: on ? pal.gold : null, borderRadius: BorderRadius.circular(12)),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16, color: on ? pal.gDark : pal.muted),
              const SizedBox(height: 2),
              Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: on ? pal.gDark : pal.muted, fontSize: 10.5, fontWeight: FontWeight.w700)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _pill(String label, bool on, VoidCallback onTap, NovaPalette pal, {bool subtle = false}) {
    return Padding(
      padding: const EdgeInsets.only(left: 6),
      child: InkWell(
        onTap: () {
          _hTap();
          onTap();
        },
        borderRadius: BorderRadius.circular(99),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11),
          decoration: BoxDecoration(
            gradient: on ? pal.gold : null,
            color: on ? null : (subtle ? pal.input : pal.pill),
            borderRadius: BorderRadius.circular(99),
            border: on ? null : Border.all(color: pal.g1.withAlpha(subtle ? 0x1A : 0x28)),
          ),
          child: Center(child: Text(label, style: TextStyle(color: on ? pal.gDark : pal.muted, fontSize: subtle ? 10.5 : 11, fontWeight: FontWeight.w600))),
        ),
      ),
    );
  }

  Widget _choice(String label, bool on, VoidCallback onTap, NovaPalette pal) {
    return InkWell(
      onTap: () {
        _hTap();
        onTap();
      },
      borderRadius: BorderRadius.circular(11),
      child: Container(
        height: 36,
        decoration: BoxDecoration(
          gradient: on ? pal.gold : null,
          color: on ? null : pal.pill,
          borderRadius: BorderRadius.circular(11),
          border: on ? null : Border.all(color: pal.g1.withAlpha(0x24)),
        ),
        child: Center(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: on ? pal.gDark : pal.muted, fontSize: 11.5, fontWeight: FontWeight.w700))),
      ),
    );
  }
}

/* ============================================================================
 * MICRO CONTROLS
 * ==========================================================================*/

class _Ltr extends StatelessWidget {
  final String text;
  final TextStyle? style;
  final int? maxLines;
  final TextOverflow? overflow;
  const _Ltr(this.text, {this.style, this.maxLines, this.overflow});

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

class _TopBtn extends StatelessWidget {
  final IconData icon;
  final bool wa;
  final VoidCallback? onTap;
  const _TopBtn({required this.icon, this.wa = false, this.onTap});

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
        width: 37,
        height: 37,
        decoration: BoxDecoration(
          gradient: wa ? pal.waGrad : pal.cardBg,
          borderRadius: BorderRadius.circular(13),
          border: wa ? null : Border.all(color: pal.g1.withAlpha(0x32)),
        ),
        child: Icon(icon, size: 18.5, color: wa ? Colors.white : pal.g1),
      ),
    );
  }
}

class _WaBtn extends StatelessWidget {
  final String label;
  final IconData? icon;
  final bool primary;
  final bool danger;
  final bool loading;
  final Gradient? gradient;
  final Color? textColor;
  final VoidCallback? onTap;

  const _WaBtn({
    required this.label,
    this.icon,
    this.primary = false,
    this.danger = false,
    this.loading = false,
    this.gradient,
    this.textColor,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final grad = gradient ?? (primary ? pal.gold : null);
    final fg = textColor ?? (primary ? pal.gDark : (danger ? pal.err : pal.g1));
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
          height: 44,
          decoration: BoxDecoration(
            gradient: grad,
            color: grad == null ? (danger ? pal.errBg : pal.pill) : null,
            borderRadius: BorderRadius.circular(15),
            border: grad != null ? null : Border.all(color: danger ? pal.err.withAlpha(0x88) : pal.g1.withAlpha(0x30)),
          ),
          child: Center(
            child: loading
                ? SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.2, color: fg))
                : Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 11),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (icon != null) ...[Icon(icon, color: fg, size: 17.5), const SizedBox(width: 6)],
                        Flexible(
                          child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: fg, fontSize: 12.5, fontWeight: FontWeight.w700)),
                        ),
                      ],
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}
