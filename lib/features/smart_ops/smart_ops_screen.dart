import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/mikrotik/mikrotik_client.dart';
import '../../core/theme/nova_theme.dart';
import '../../core/theme/nova_theme_pro.dart';
import '../../core/utils/router_parsers.dart';

/// ============================================================================
/// NOVA SMART NETWORK OPS & INSTANT REPAIR CENTER
/// File: lib/features/smart_ops/smart_ops_screen.dart
///
/// 100% Live MikroTik RouterOS 7.24.5 Operational Command Suite (Zero Mock Data):
///  • Top Bar Instant Timestamped Backup (`nova_ops_YYYYMMDD_HHMM.backup`)
///  • 1) Smart Turk Failover Watchdog + Telegram Alerts (Smart Backoff 2m/10m/30m)
///  • 2) Dual-WAN PCC Ratio Switcher (4:1 / 3:1 / 7:1), WA/Voice/Push Toggle,
///       ChatGPT 13-Domain + 4 Static DNS FWD Pinner, & Line-3 ARP/Gateway Revive
///  • 3) PPPoE Speed Guard (PUBG FastTrack Off, Legacy Queue Purge, WAN_UL_GUARD,
///       Untouched Night-Open `cybertik_queues` with Separate Toggle, Live Violator Radar)
///  • 4) Rogue DHCP Guard (Alerts <-> Bridge Host ON-INTERFACE Matcher + Drop Rule)
///  • 5) Emergency Stealth Mode (Mandatory `FULL_ORIG.backup` Save Gate + Double Confirm)
/// ============================================================================

const String _kTgTokenKey = 'nova_ops_tg_token_v1';
const String _kTgChatKey = 'nova_ops_tg_chat_v1';

const List<String> _kChatGptDomains = [
  'chatgpt.com',
  'openai.com',
  'api.openai.com',
  'auth.openai.com',
  'auth0.openai.com',
  'cdn.oaistatic.com',
  'oaistatic.com',
  'oaiusercontent.com',
  'files.oaiusercontent.com',
  'ab.chatgpt.com',
  'ws.chatgpt.com',
  'ios.chat.openai.com',
  'android.chat.openai.com',
];

const List<String> _kChatGptStaticFwd = [
  'chatgpt.com',
  'openai.com',
  'oaistatic.com',
  'oaiusercontent.com',
];

const Set<String> _kStealthProtectedUsers = {
  'saif1',
  'seef',
  'ahle',
  'admin72',
};

class _PingProbe {
  final int sent;
  final int recv;
  final double avgMs;
  const _PingProbe(this.sent, this.recv, this.avgMs);
  bool get ok => recv > 0;
}

class _SpeedViolator {
  final String activeId;
  final String username;
  final String ip;
  final String profile;
  final String reason;
  final double liveDlMbps;
  final double limitMbps;

  const _SpeedViolator({
    required this.activeId,
    required this.username,
    required this.ip,
    required this.profile,
    required this.reason,
    required this.liveDlMbps,
    required this.limitMbps,
  });
}

class _RogueDhcpHit {
  final String mac;
  final String vendor;
  final String alertIface;
  final String bridgePort;
  final String bridgeName;
  final String sourceNote;

  const _RogueDhcpHit({
    required this.mac,
    required this.vendor,
    required this.alertIface,
    required this.bridgePort,
    required this.bridgeName,
    required this.sourceNote,
  });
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

String _sanitizeRouterAscii(String raw) {
  return raw.replaceAll(RegExp(r'[^\x20-\x7E]'), '').replaceAll('"', '').replaceAll('\$', '').trim();
}

double _parseRateLimitDownloadMbps(String raw) {
  final s = raw.trim();
  if (s.isEmpty) return 0;
  // RouterOS format: rx/tx (in Simple Queue: target-upload/target-download; in Profile: rx/tx)
  final parts = s.split(RegExp(r'[\s/]+')).where((e) => e.isNotEmpty).toList();
  double parsePart(String p) {
    final m = RegExp(r'^(\d+(?:\.\d+)?)([kKmMgG]?)$').firstMatch(p.trim());
    if (m == null) return 0;
    final val = double.tryParse(m.group(1)!) ?? 0;
    final unit = (m.group(2) ?? '').toLowerCase();
    if (unit == 'g') return val * 1000.0;
    if (unit == 'm') return val;
    if (unit == 'k') return val / 1000.0;
    return val / 1e6;
  }

  if (parts.length >= 2) {
    final a = parsePart(parts[0]);
    final b = parsePart(parts[1]);
    return b > 0 ? b : a;
  }
  return parts.isNotEmpty ? parsePart(parts.first) : 0;
}

class SmartOpsScreen extends StatefulWidget {
  final bool autoLoad;
  const SmartOpsScreen({super.key, this.autoLoad = true});

  @override
  State<SmartOpsScreen> createState() => _SmartOpsScreenState();
}

class _SmartOpsScreenState extends State<SmartOpsScreen> {
  Timer? _bannerTimer;
  bool _loading = true;
  bool _busyGlobal = false;
  String _error = '';
  String _lastOpResult = '';
  bool _lastOpOk = true;

  // Section 1: Watchdog + Telegram
  bool _schExists = false;
  bool _schEnabled = false;
  String _schRunCount = '0';
  String _schInterval = '—';
  bool _scriptExists = false;
  bool _turkRouteActive = false;
  bool _turkRouteFound = false;
  _PingProbe? _gwPing;
  _PingProbe? _extPing;
  final _tgTokenCtrl = TextEditingController();
  final _tgChatCtrl = TextEditingController();
  bool _watchdogBusy = false;
  bool _tgTestBusy = false;

  // Section 2: Dual-WAN PCC & Routing
  String _currentPccRatio = '—';
  double _e2DlMbps = 0;
  double _e2UlMbps = 0;
  double _e3DlMbps = 0;
  double _e3UlMbps = 0;
  String _waTargetMark = 'ether3';
  int _waRuleCount = 0;
  int _chatGptDomainCount = 0;
  bool _pccBusy = false;
  bool _waBusy = false;
  bool _chatGptBusy = false;
  bool _reviveBusy = false;
  String _reviveReport = '';

  // Section 3: PPPoE Speed Guard
  bool _pubgFastTrackActive = false;
  int _legacyQueueCount = 0;
  bool _ulGuardActive = false;
  bool _nightSchExists = false;
  bool _nightSchEnabled = false;
  String _nightSchId = '';
  bool _speedFixBusy = false;
  bool _violatorsBusy = false;
  List<_SpeedViolator> _violators = [];

  // Section 4: Rogue DHCP Guard
  List<_RogueDhcpHit> _rogueHits = [];
  bool _bridgeDropActive = false;
  bool _dhcpBusy = false;

  // Section 5: Stealth Mode state
  bool _stealthBusy = false;

  @override
  void initState() {
    super.initState();
    _loading = widget.autoLoad;
    if (widget.autoLoad) {
      _initAndRefresh();
    }
  }

  @override
  void dispose() {
    _bannerTimer?.cancel();
    _tgTokenCtrl.dispose();
    _tgChatCtrl.dispose();
    super.dispose();
  }

  Future<void> _initAndRefresh() async {
    await _loadTelegramPrefs();
    await _refreshAll();
  }

  Future<void> _loadTelegramPrefs() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final tok = (sp.getString(_kTgTokenKey) ?? '').trim();
      final chat = (sp.getString(_kTgChatKey) ?? '').trim();
      if (mounted) {
        _tgTokenCtrl.text = tok;
        _tgChatCtrl.text = chat;
      }
    } catch (_) {}
  }

  Future<void> _saveTelegramPrefs() async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_kTgTokenKey, _tgTokenCtrl.text.trim());
      await sp.setString(_kTgChatKey, _tgChatCtrl.text.trim());
    } catch (_) {
      if (mounted) showNovaToast(context, 'تعذّر حفظ إعدادات تلغرام على الجهاز', error: true);
    }
  }

  void _reportOp(String msg, {bool ok = true}) {
    if (!mounted) return;
    setState(() {
      _lastOpResult = msg;
      _lastOpOk = ok;
    });
    showNovaToast(context, msg, error: !ok);
    _bannerTimer?.cancel();
    _bannerTimer = Timer(const Duration(seconds: 9), () {
      if (mounted && _lastOpResult == msg) setState(() => _lastOpResult = '');
    });
  }

  /// Executes a one-shot RouterOS script directly inside the CCR2116 for fast,
  /// atomic operations (connection flushing, bulk route toggles, stealth cleanup).
  Future<({bool ok, String error})> _runOneShotScript(String name, String source) async {
    final api = MikroTikClient.instance;
    try {
      final prev = await api.command('/system/script/print', {'?name': name, '.proplist': '.id'});
      if (prev.ok) {
        for (final row in prev.rows) {
          final id = row['.id'] ?? '';
          if (id.isNotEmpty) await api.command('/system/script/remove', {'.id': id});
        }
      }
      final add = await api.command('/system/script/add', {
        'name': name,
        'policy': 'read,write,policy,test,reboot,sensitive',
        'source': source,
        'comment': 'NOVA_TMP_OP',
      });
      if (!add.ok) return (ok: false, error: add.error);

      final run = await api.command('/system/script/run', {'number': name}, const Duration(seconds: 25));
      // Clean up temporary script immediately
      final after = await api.command('/system/script/print', {'?name': name, '.proplist': '.id'});
      if (after.ok) {
        for (final row in after.rows) {
          final id = row['.id'] ?? '';
          if (id.isNotEmpty) await api.command('/system/script/remove', {'.id': id});
        }
      }
      return (ok: run.ok, error: run.error);
    } catch (e) {
      return (ok: false, error: e.toString());
    }
  }

  Future<_PingProbe> _pingTarget(String address, {int count = 3, String? routingTable}) async {
    final api = MikroTikClient.instance;
    try {
      final params = <String, String>{
        'address': address,
        'count': '$count',
        'interval': '250ms',
        if (routingTable != null && routingTable.isNotEmpty) 'routing-table': routingTable,
      };
      var r = await api.command('/ping', params, const Duration(seconds: 8));
      if (!r.ok && params.containsKey('routing-table')) {
        params.remove('routing-table');
        r = await api.command('/ping', params, const Duration(seconds: 8));
      }
      if (!r.ok && params.containsKey('interval')) {
        params.remove('interval');
        r = await api.command('/ping', params, const Duration(seconds: 8));
      }
      int sent = count;
      int recv = 0;
      final times = <double>[];
      if (r.ok) {
        for (final row in r.rows) {
          if (row['sent'] != null) sent = parseIntVal(row['sent']);
          if (row['received'] != null) recv = parseIntVal(row['received']);
          if ((row['status'] ?? '').trim().isEmpty && row['time'] != null) {
            final ms = parsePingMs(row['time']);
            if (ms != null) times.add(ms);
          }
        }
        if (recv == 0 && times.isNotEmpty) recv = times.length;
      }
      final avg = times.isEmpty ? 0.0 : times.reduce((a, b) => a + b) / times.length;
      return _PingProbe(sent > 0 ? sent : count, recv, avg);
    } catch (_) {
      return _PingProbe(count, 0, 0);
    }
  }

  Future<void> _measureDualWanSpeed() async {
    final api = MikroTikClient.instance;
    try {
      Future<Map<String, (double rx, double tx)>> snap() async {
        final r = await api.command('/interface/print', {'.proplist': 'name,rx-byte,tx-byte'}, const Duration(seconds: 6));
        final out = <String, (double, double)>{};
        if (r.ok) {
          for (final row in r.rows) {
            final n = (row['name'] ?? '').trim();
            if (n == 'ether2' || n == 'ether3') {
              out[n] = (parseNum(row['rx-byte']), parseNum(row['tx-byte']));
            }
          }
        }
        return out;
      }

      final t0 = DateTime.now();
      final a = await snap();
      await Future<void>.delayed(const Duration(milliseconds: 1400));
      final b = await snap();
      final dt = (DateTime.now().difference(t0).inMilliseconds / 1000.0).clamp(0.6, 8.0);

      double dlOf(String n) {
        final p0 = a[n];
        final p1 = b[n];
        if (p0 == null || p1 == null) return 0;
        return (((p1.$1 >= p0.$1 ? p1.$1 - p0.$1 : 0.0) * 8.0) / dt) / 1e6;
      }

      double ulOf(String n) {
        final p0 = a[n];
        final p1 = b[n];
        if (p0 == null || p1 == null) return 0;
        return (((p1.$2 >= p0.$2 ? p1.$2 - p0.$2 : 0.0) * 8.0) / dt) / 1e6;
      }

      if (mounted) {
        setState(() {
          _e2DlMbps = dlOf('ether2');
          _e2UlMbps = ulOf('ether2');
          _e3DlMbps = dlOf('ether3');
          _e3UlMbps = ulOf('ether3');
        });
      }
    } catch (_) {}
  }

  // ---------------------------------------------------------------------------
  // FULL LIVE ROUTER TELEMETRY REFRESH (ZERO MOCK DATA)
  // ---------------------------------------------------------------------------

  Future<void> _refreshAll() async {
    setState(() {
      _loading = true;
      _error = '';
    });
    final api = MikroTikClient.instance;
    try {
      final schRes = await api.command('/system/scheduler/print', {'.proplist': '.id,name,disabled,run-count,interval'});
      if (!schRes.ok) {
        if (mounted) {
          setState(() {
            _error = 'تعذر الاتصال بالراوتر: ${schRes.error}';
            _loading = false;
          });
        }
        return;
      }
      final scrRes = await api.command('/system/script/print', {'.proplist': '.id,name'});
      final rtRes = await api.command('/ip/route/print', {'.proplist': '.id,dst-address,gateway,routing-table,comment,disabled,active'});
      final mngRes = await api.command('/ip/firewall/mangle/print', {'.proplist': '.id,chain,new-connection-mark,per-connection-classifier,comment,disabled'});
      final fltRes = await api.command('/ip/firewall/filter/print', {'.proplist': '.id,action,comment,disabled'});
      final qRes = await api.command('/queue/simple/print', {'.proplist': '.id,name,comment,disabled'});
      final qtRes = await api.command('/queue/tree/print', {'.proplist': '.id,name,comment,disabled'});
      final alRes = await api.command('/ip/firewall/address-list/print', {'?list': 'CHATGPT_L3', '.proplist': '.id,address'});
      final dhcpAlRes = await api.command('/ip/dhcp-server/alert/print', {'.proplist': '.id,interface,unknown-server,disabled'});
      final brHostRes = await api.command('/interface/bridge/host/print', {'.proplist': 'mac-address,on-interface,bridge'});
      final brFltRes = await api.command('/interface/bridge/filter/print', {'.proplist': '.id,chain,mac-protocol,ip-protocol,src-port,dst-port,action,disabled'});

      // Live pings for Gateway (10.24.0.1) & External Internet (9.9.9.9)
      final gwP = await _pingTarget('10.24.0.1', count: 2);
      final extP = await _pingTarget('9.9.9.9', count: 2);

      if (!mounted) return;

      // 1. Parse Watchdog & Night Scheduler
      bool schEx = false;
      bool schEn = false;
      String schRuns = '0';
      String schInt = '—';
      bool nightEx = false;
      bool nightEn = false;
      String nightId = '';

      for (final row in schRes.rows) {
        final n = (row['name'] ?? '').trim();
        if (n == 'TURK_WATCH_SCH') {
          schEx = true;
          schEn = !isRouterTrue(row['disabled']);
          schRuns = (row['run-count'] ?? '0').trim();
          schInt = (row['interval'] ?? '—').trim();
        } else if (n == 'cybertik_queues') {
          nightEx = true;
          nightEn = !isRouterTrue(row['disabled']);
          nightId = (row['.id'] ?? '').trim();
        }
      }

      final scrEx = scrRes.ok && scrRes.rows.any((r) => (r['name'] ?? '').trim() == 'TURK_FAILOVER_WATCH');

      bool turkFound = false;
      bool turkActive = false;
      if (rtRes.ok) {
        for (final r in rtRes.rows) {
          final cmt = (r['comment'] ?? '').trim();
          final tbl = (r['routing-table'] ?? '').trim();
          if (cmt == 'Table_ether3' || (tbl == 'ether3' && (r['dst-address'] ?? '') == '0.0.0.0/0')) {
            turkFound = true;
            if (!isRouterTrue(r['disabled']) && (isRouterTrue(r['active']) || !isRouterTrue(r['disabled']))) {
              turkActive = !isRouterTrue(r['disabled']);
            }
          }
        }
      }

      // 2. Parse PCC ratio & WhatsApp target
      int pccE2 = 0;
      int pccE3 = 0;
      int waRules = 0;
      String waMark = 'ether3';
      if (mngRes.ok) {
        for (final m in mngRes.rows) {
          if (isRouterTrue(m['disabled'])) continue;
          final ch = (m['chain'] ?? '').trim();
          final cmt = (m['comment'] ?? '').trim();
          final mark = (m['new-connection-mark'] ?? '').trim();
          final pcc = (m['per-connection-classifier'] ?? '').trim();
          if (ch == 'PCC_NEW' && (cmt.startsWith('PCC ether') || pcc.isNotEmpty)) {
            if (mark.contains('ether2')) {
              pccE2++;
            } else if (mark.contains('ether3')) {
              pccE3++;
            }
          }
          if (cmt.startsWith('WA_ONLY_L3:') ||
              cmt == 'SENSITIVE_L3: Push Notifications' ||
              cmt == 'SENSITIVE_L3: Voice Calls UDP') {
            waRules++;
            if (mark.isNotEmpty) waMark = mark;
          }
        }
      }
      final ratioStr = (pccE2 > 0 || pccE3 > 0) ? '$pccE2:$pccE3' : 'غير مضبوط';

      // 3. Parse Speed Guard status
      bool pubgFt = false;
      if (fltRes.ok) {
        for (final f in fltRes.rows) {
          if (!isRouterTrue(f['disabled']) &&
              (f['action'] ?? '') == 'fasttrack-connection' &&
              (f['comment'] ?? '').toLowerCase().contains('pubg')) {
            pubgFt = true;
            break;
          }
        }
      }

      int legacyQ = 0;
      bool ulGuard = false;
      for (final rows in [qRes.ok ? qRes.rows : const <Map<String, String>>[], qtRes.ok ? qtRes.rows : const <Map<String, String>>[]]) {
        for (final q in rows) {
          final n = (q['name'] ?? '').trim();
          final c = (q['comment'] ?? '').trim();
          if (n == 'bypass_HAGZ_KAZ' || n == 'gerd-speed-user') legacyQ++;
          if ((n == 'UL_Starlink_ether2' || n == 'UL_Turk_ether3' || c.contains('WAN_UL_GUARD')) &&
              !isRouterTrue(q['disabled'])) {
            ulGuard = true;
          }
        }
      }

      // 4. Parse Rogue DHCP alerts + Bridge Host matching
      final brHostMap = <String, (String port, String bridge)>{};
      if (brHostRes.ok) {
        for (final h in brHostRes.rows) {
          final mac = (h['mac-address'] ?? '').trim().toUpperCase();
          if (mac.isNotEmpty) {
            brHostMap[mac] = ((h['on-interface'] ?? '').trim(), (h['bridge'] ?? '').trim());
          }
        }
      }

      final rogueList = <_RogueDhcpHit>[];
      final seenMacs = <String>{};
      if (dhcpAlRes.ok) {
        for (final a in dhcpAlRes.rows) {
          final rawUnk = (a['unknown-server'] ?? '').trim();
          final iface = (a['interface'] ?? '').trim();
          if (rawUnk.isEmpty) continue;
          for (final part in rawUnk.split(',')) {
            final mac = part.trim().toUpperCase();
            if (mac.isEmpty || seenMacs.contains(mac)) continue;
            seenMacs.add(mac);
            final host = brHostMap[mac];
            rogueList.add(_RogueDhcpHit(
              mac: mac,
              vendor: vendorOfMac(mac),
              alertIface: iface,
              bridgePort: host?.$1 ?? 'غير متواجد حالياً بالبريدج',
              bridgeName: host?.$2 ?? '',
              sourceNote: 'DHCP Alert',
            ));
          }
        }
      }

      bool brDrop = false;
      if (brFltRes.ok) {
        for (final f in brFltRes.rows) {
          if (!isRouterTrue(f['disabled']) &&
              (f['chain'] ?? '') == 'forward' &&
              (f['action'] ?? '') == 'drop' &&
              (f['ip-protocol'] ?? '') == 'udp' &&
              (f['src-port'] ?? '') == '67' &&
              (f['dst-port'] ?? '') == '68') {
            brDrop = true;
            break;
          }
        }
      }

      setState(() {
        _schExists = schEx;
        _schEnabled = schEn;
        _schRunCount = schRuns;
        _schInterval = schInt;
        _scriptExists = scrEx;
        _turkRouteFound = turkFound;
        _turkRouteActive = turkActive;
        _gwPing = gwP;
        _extPing = extP;

        _currentPccRatio = ratioStr;
        _waRuleCount = waRules;
        _waTargetMark = waMark;
        _chatGptDomainCount = alRes.ok ? alRes.rows.length : 0;

        _pubgFastTrackActive = pubgFt;
        _legacyQueueCount = legacyQ;
        _ulGuardActive = ulGuard;
        _nightSchExists = nightEx;
        _nightSchEnabled = nightEn;
        _nightSchId = nightId;

        _rogueHits = rogueList;
        _bridgeDropActive = brDrop;
        _loading = false;
      });

      // Kick off live Dual-WAN bandwidth readout without blocking initial paint
      _measureDualWanSpeed();
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = 'حدث خطأ أثناء قراءة حالة الراوتر: $e';
          _loading = false;
        });
      }
    }
  }

  // ---------------------------------------------------------------------------
  // GLOBAL ACTION: INSTANT TIMESTAMPED BACKUP
  // ---------------------------------------------------------------------------

  Future<void> _instantBackup() async {
    if (_busyGlobal) return;
    _hHeavy();
    setState(() => _busyGlobal = true);
    final api = MikroTikClient.instance;
    try {
      final now = DateTime.now();
      final stamp =
          '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}_${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}';
      final name = 'nova_ops_$stamp';
      var r = await api.command('/system/backup/save', {'name': name, 'dont-encrypt': 'yes'}, const Duration(seconds: 25));
      if (!r.ok) {
        r = await api.command('/system/backup/save', {'name': name}, const Duration(seconds: 25));
      }
      if (!r.ok) throw Exception(r.error);

      // Verify file presence on router
      final fCheck = await api.command('/file/print', {'?name': '$name.backup', '.proplist': 'name,size'});
      final sz = fCheck.ok && fCheck.rows.isNotEmpty ? fmtBytes(parseNum(fCheck.rows.first['size'])) : '';
      _reportOp('تم حفظ النسخة الاحتياطية $name.backup بنجاح${sz.isNotEmpty ? ' ($sz)' : ''} ✓');
    } catch (e) {
      _reportOp('فشل حفظ النسخة الاحتياطية: ${e.toString().replaceFirst('Exception: ', '')}', ok: false);
    } finally {
      if (mounted) setState(() => _busyGlobal = false);
    }
  }

  // ---------------------------------------------------------------------------
  // SECTION 1 ACTIONS: SMART WATCHDOG + TELEGRAM
  // ---------------------------------------------------------------------------

  Future<void> _testTelegram() async {
    final tok = _sanitizeRouterAscii(_tgTokenCtrl.text);
    final chat = _sanitizeRouterAscii(_tgChatCtrl.text);
    if (tok.isEmpty || chat.isEmpty) {
      _reportOp('أدخل Bot Token و Chat ID أولاً قبل الاختبار', ok: false);
      return;
    }
    _hTap();
    setState(() => _tgTestBusy = true);
    await _saveTelegramPrefs();
    try {
      final url = 'https://api.telegram.org/bot$tok/sendMessage?chat_id=$chat&text=NOVA_SmartOps_Telegram_Test_OK';
      final r = await MikroTikClient.instance.command(
        '/tool/fetch',
        {'mode': 'https', 'url': url, 'keep-result': 'no'},
        const Duration(seconds: 12),
      );
      if (r.ok) {
        _reportOp('تم إرسال إشعار تلغرام التجريبي بنجاح من الراوتر ✓');
      } else {
        _reportOp('فشل إرسال إشعار تلغرام: ${r.error}', ok: false);
      }
    } catch (e) {
      _reportOp('خطأ أثناء اختبار تلغرام: $e', ok: false);
    } finally {
      if (mounted) setState(() => _tgTestBusy = false);
    }
  }

  Future<void> _installOrUpdateWatchdog() async {
    if (_watchdogBusy) return;
    _hHeavy();
    setState(() => _watchdogBusy = true);
    await _saveTelegramPrefs();

    final api = MikroTikClient.instance;
    final tok = _sanitizeRouterAscii(_tgTokenCtrl.text);
    final chat = _sanitizeRouterAscii(_tgChatCtrl.text);
    final hasTg = tok.isNotEmpty && chat.isNotEmpty;

    try {
      // 1. Clean old PROBE_L3_* routes & install Quad9 + OpenDNS external probes + blackhole 250
      final rtRes = await api.command('/ip/route/print', {'.proplist': '.id,comment'});
      if (rtRes.ok) {
        for (final row in rtRes.rows) {
          if ((row['comment'] ?? '').startsWith('PROBE_L3_')) {
            final id = row['.id'] ?? '';
            if (id.isNotEmpty) await api.command('/ip/route/remove', {'.id': id});
          }
        }
      }

      final probeRoutes = <Map<String, String>>[
        {'dst-address': '9.9.9.9/32', 'gateway': '10.24.0.1', 'distance': '1', 'scope': '10', 'comment': 'PROBE_L3_QUAD9'},
        {'dst-address': '9.9.9.9/32', 'blackhole': 'yes', 'distance': '250', 'comment': 'PROBE_L3_QUAD9_BH'},
        {'dst-address': '208.67.222.222/32', 'gateway': '10.24.0.1', 'distance': '1', 'scope': '10', 'comment': 'PROBE_L3_OPENDNS'},
        {'dst-address': '208.67.222.222/32', 'blackhole': 'yes', 'distance': '250', 'comment': 'PROBE_L3_OPENDNS_BH'},
      ];
      for (final pr in probeRoutes) {
        final addR = await api.command('/ip/route/add', pr);
        if (!addR.ok) throw Exception('فشل إضافة مسار الفحص ${pr['comment']}: ${addR.error}');
      }

      // 2. Compose pure-ASCII RouterOS 7.24.5 Smart Backoff Watchdog script
      final tgDownCmd = hasTg
          ? ':do { /tool fetch mode=https keep-result=no url=("https://api.telegram.org/bot$tok/sendMessage?chat_id=$chat&text=TURK_FAILOVER_DOWN_Flap_" . \$turkFlaps . "_Wait_" . \$waitMin . "m_On_Starlink") } on-error={};\n'
          : '';
      final tgUpCmd = hasTg
          ? ':do { /tool fetch mode=https keep-result=no url=("https://api.telegram.org/bot$tok/sendMessage?chat_id=$chat&text=TURK_LINE_RESTORED_OK_After_Flap_" . \$turkFlaps) } on-error={};\n'
          : '';

      final scriptSrc = '''
:global turkDown;
:global turkFlaps;
:global turkOkCount;
:global turkCleanTicks;
:if ([:typeof \$turkDown] != "bool") do={ :set turkDown false; }
:if ([:typeof \$turkFlaps] != "num") do={ :set turkFlaps 0; }
:if ([:typeof \$turkOkCount] != "num") do={ :set turkOkCount 0; }
:if ([:typeof \$turkCleanTicks] != "num") do={ :set turkCleanTicks 0; }

:local p1 [/ping 9.9.9.9 count=2 interval=300ms];
:local p2 0;
:if (\$p1 = 0) do={ :set p2 [/ping 208.67.222.222 count=2 interval=300ms]; }
:local extOk (\$p1 > 0 || \$p2 > 0);

:if (!\$extOk) do={
  :set turkOkCount 0;
  :set turkCleanTicks 0;
  :if (!\$turkDown) do={
    :set turkDown true;
    :set turkFlaps (\$turkFlaps + 1);
    :local waitMin 2;
    :if (\$turkFlaps = 2) do={ :set waitMin 10; }
    :if (\$turkFlaps >= 3) do={ :set waitMin 30; }
    /ip route disable [find where comment~"^(Table_ether3|Main_Turk|Table_ether2_Backup|CyberTik_Via_Turk|DNS_1111_Via_Turk)\$"];
    /ip firewall connection remove [find where connection-mark="ether3"];
    :log warning ("TURK_WATCH: DOWN flap#" . \$turkFlaps . " failover->Starlink wait=" . \$waitMin . "m");
    $tgDownCmd  }
} else={
  :if (\$turkDown) do={
    :set turkOkCount (\$turkOkCount + 1);
    :local need 24;
    :if (\$turkFlaps = 2) do={ :set need 120; }
    :if (\$turkFlaps >= 3) do={ :set need 360; }
    :if (\$turkOkCount >= \$need) do={
      /ip route enable [find where comment~"^(Table_ether3|Main_Turk|Table_ether2_Backup|CyberTik_Via_Turk|DNS_1111_Via_Turk)\$"];
      :set turkDown false;
      :set turkOkCount 0;
      :set turkCleanTicks 0;
      :log warning ("TURK_WATCH: RESTORED after flap#" . \$turkFlaps);
      $tgUpCmd    }
  } else={
    :if (\$turkFlaps > 0) do={
      :set turkCleanTicks (\$turkCleanTicks + 1);
      :if (\$turkCleanTicks >= 360) do={
        :set turkFlaps 0;
        :set turkCleanTicks 0;
        :log info "TURK_WATCH: 30m clean -> flap counter reset";
      }
    }
  }
}
'''.trim();

      // Upsert script TURK_FAILOVER_WATCH
      final exScr = await api.command('/system/script/print', {'?name': 'TURK_FAILOVER_WATCH', '.proplist': '.id'});
      if (exScr.ok && exScr.rows.isNotEmpty) {
        final r = await api.command('/system/script/set', {
          '.id': exScr.rows.first['.id'] ?? '',
          'source': scriptSrc,
          'policy': 'read,write,policy,test,sensitive',
          'comment': 'NOVA_SMART_BACKOFF_WATCHDOG',
        });
        if (!r.ok) throw Exception('فشل تحديث السكريبت: ${r.error}');
      } else {
        final r = await api.command('/system/script/add', {
          'name': 'TURK_FAILOVER_WATCH',
          'source': scriptSrc,
          'policy': 'read,write,policy,test,sensitive',
          'comment': 'NOVA_SMART_BACKOFF_WATCHDOG',
        });
        if (!r.ok) throw Exception('فشل إنشاء السكريبت: ${r.error}');
      }

      // Upsert scheduler TURK_WATCH_SCH (every 5s)
      final exSch = await api.command('/system/scheduler/print', {'?name': 'TURK_WATCH_SCH', '.proplist': '.id'});
      if (exSch.ok && exSch.rows.isNotEmpty) {
        final r = await api.command('/system/scheduler/set', {
          '.id': exSch.rows.first['.id'] ?? '',
          'interval': '00:00:05',
          'on-event': 'TURK_FAILOVER_WATCH',
          'disabled': 'no',
          'comment': 'NOVA_TURK_WATCH_5S',
        });
        if (!r.ok) throw Exception('فشل تحديث الجدولة: ${r.error}');
      } else {
        final r = await api.command('/system/scheduler/add', {
          'name': 'TURK_WATCH_SCH',
          'interval': '00:00:05',
          'on-event': 'TURK_FAILOVER_WATCH',
          'disabled': 'no',
          'comment': 'NOVA_TURK_WATCH_5S',
        });
        if (!r.ok) throw Exception('فشل إنشاء الجدولة: ${r.error}');
      }

      _reportOp('تم تفعيل الحارس الذكي بالتهدئة التصاعدية (2د/10د/30د)${hasTg ? ' + إشعارات تلغرام' : ''} ✓');
      await _refreshAll();
    } catch (e) {
      _reportOp(e.toString().replaceFirst('Exception: ', ''), ok: false);
    } finally {
      if (mounted) setState(() => _watchdogBusy = false);
    }
  }

  Future<void> _toggleWatchdogScheduler() async {
    if (_watchdogBusy || !_schExists) return;
    _hTap();
    setState(() => _watchdogBusy = true);
    try {
      final ex = await MikroTikClient.instance.command('/system/scheduler/print', {'?name': 'TURK_WATCH_SCH', '.proplist': '.id'});
      if (!ex.ok || ex.rows.isEmpty) throw Exception('الجدولة غير موجودة');
      final nextDis = _schEnabled ? 'yes' : 'no';
      final r = await MikroTikClient.instance.command('/system/scheduler/set', {'.id': ex.rows.first['.id'] ?? '', 'disabled': nextDis});
      if (!r.ok) throw Exception(r.error);
      _reportOp(_schEnabled ? 'تم إيقاف جدولة الحارس مؤقتاً ✓' : 'تم تشغيل جدولة الحارس ✓');
      await _refreshAll();
    } catch (e) {
      _reportOp('تعذر تبديل الحارس: ${e.toString().replaceFirst('Exception: ', '')}', ok: false);
    } finally {
      if (mounted) setState(() => _watchdogBusy = false);
    }
  }

  // ---------------------------------------------------------------------------
  // SECTION 2 ACTIONS: PCC RATIO, WA/SENSITIVE TOGGLE, CHATGPT L3, LINE-3 REVIVE
  // ---------------------------------------------------------------------------

  Future<void> _applyPccRatio(int e2Parts, int e3Parts) async {
    if (_pccBusy) return;
    _hHeavy();
    setState(() => _pccBusy = true);
    final api = MikroTikClient.instance;
    final total = e2Parts + e3Parts;
    try {
      // 1. Remove existing PCC ether rules inside chain PCC_NEW
      final mRes = await api.command('/ip/firewall/mangle/print', {'?chain': 'PCC_NEW', '.proplist': '.id,comment,per-connection-classifier'});
      if (!mRes.ok) throw Exception(mRes.error);
      for (final row in mRes.rows) {
        final cmt = (row['comment'] ?? '').trim();
        final pcc = (row['per-connection-classifier'] ?? '').trim();
        if (cmt.startsWith('PCC ether') || pcc.isNotEmpty) {
          final id = row['.id'] ?? '';
          if (id.isNotEmpty) await api.command('/ip/firewall/mangle/remove', {'.id': id});
        }
      }

      // 2. Rebuild exact both-addresses rules
      for (int i = 0; i < total; i++) {
        final isE2 = i < e2Parts;
        final mark = isE2 ? 'ether2' : 'ether3';
        final r = await api.command('/ip/firewall/mangle/add', {
          'chain': 'PCC_NEW',
          'action': 'mark-connection',
          'new-connection-mark': mark,
          'passthrough': 'yes',
          'per-connection-classifier': 'both-addresses:$total/$i',
          'comment': 'PCC $mark ${i + 1}/$total',
        });
        if (!r.ok) throw Exception('فشل إنشاء قاعدة PCC #${i + 1}: ${r.error}');
      }

      // 3. Flush TCP (safe: exclude WinBox/API/SSH) and UDP:443 via atomic RouterOS script
      final flushRes = await _runOneShotScript(
        'NOVA_FLUSH_PCC_TMP',
        '/ip firewall connection remove [find where (protocol="tcp" and !(dst-address~":(8291|8728|8729|22)\$")) or (protocol="udp" and dst-address~":443\$")];',
      );
      if (!flushRes.ok) {
        _reportOp('تم ضبط النسبة $e2Parts:$e3Parts لكن تعذر تصفية الجلسات: ${flushRes.error}', ok: false);
      } else {
        _reportOp('تم تطبيق دمج $e2Parts:$e3Parts (ستارلينك:تركي) وتصفية الجلسات بنجاح ✓');
      }

      await _refreshAll();
    } catch (e) {
      _reportOp('فشل تعديل نسبة الدمج: ${e.toString().replaceFirst('Exception: ', '')}', ok: false);
    } finally {
      if (mounted) setState(() => _pccBusy = false);
    }
  }

  Future<void> _toggleWhatsAppAndSensitive() async {
    if (_waBusy) return;
    _hHeavy();
    setState(() => _waBusy = true);
    final api = MikroTikClient.instance;
    final nextMark = _waTargetMark == 'ether3' ? 'ether2' : 'ether3';
    try {
      final mRes = await api.command('/ip/firewall/mangle/print', {'.proplist': '.id,comment,new-connection-mark'});
      if (!mRes.ok) throw Exception(mRes.error);

      int updated = 0;
      for (final row in mRes.rows) {
        final cmt = (row['comment'] ?? '').trim();
        if (cmt.startsWith('WA_ONLY_L3:') ||
            cmt == 'SENSITIVE_L3: Push Notifications' ||
            cmt == 'SENSITIVE_L3: Voice Calls UDP') {
          final id = row['.id'] ?? '';
          if (id.isEmpty) continue;
          final r = await api.command('/ip/firewall/mangle/set', {'.id': id, 'new-connection-mark': nextMark});
          if (r.ok) updated++;
        }
      }
      if (updated == 0) {
        throw Exception('لم يتم العثور على قواعد WA_ONLY_L3 أو SENSITIVE_L3 في Mangle');
      }

      // Flush WhatsApp / Push / Voice UDP & TCP ports immediately
      await _runOneShotScript(
        'NOVA_FLUSH_WA_TMP',
        '/ip firewall connection remove [find where dst-address~":(3478|3479|4244|5222|5223|5228|5242|45395|50318|59234)\$" or src-address~":(3478|3479|5222|5228)\$"];',
      );

      _reportOp('تم تحويل الواتساب والمكالمات والإشعارات ($updated قاعدة) إلى $nextMark ✓');
      await _refreshAll();
    } catch (e) {
      _reportOp(e.toString().replaceFirst('Exception: ', ''), ok: false);
    } finally {
      if (mounted) setState(() => _waBusy = false);
    }
  }

  Future<void> _pinChatGptToLine3() async {
    if (_chatGptBusy) return;
    _hHeavy();
    setState(() => _chatGptBusy = true);
    final api = MikroTikClient.instance;
    try {
      // 1. Ensure all 13 domains exist in address-list CHATGPT_L3
      final exList = await api.command('/ip/firewall/address-list/print', {'?list': 'CHATGPT_L3', '.proplist': 'address'});
      final haveDom = <String>{
        if (exList.ok) ...exList.rows.map((r) => (r['address'] ?? '').trim().toLowerCase()),
      };
      int addedDom = 0;
      for (final d in _kChatGptDomains) {
        if (!haveDom.contains(d)) {
          final r = await api.command('/ip/firewall/address-list/add', {
            'list': 'CHATGPT_L3',
            'address': d,
            'comment': 'CHATGPT_L3_DOMAIN',
          });
          if (r.ok) addedDom++;
        }
      }

      // 2. Ensure 4 Static DNS FWD rules (match-subdomain=yes)
      final exDns = await api.command('/ip/dns/static/print', {'.proplist': '.id,name,type,address-list'});
      final haveFwd = <String>{
        if (exDns.ok)
          ...exDns.rows
              .where((r) => (r['type'] ?? '').toUpperCase() == 'FWD' && (r['address-list'] ?? '') == 'CHATGPT_L3')
              .map((r) => (r['name'] ?? '').trim().toLowerCase()),
      };
      int addedDns = 0;
      for (final dom in _kChatGptStaticFwd) {
        if (!haveFwd.contains(dom)) {
          var r = await api.command('/ip/dns/static/add', {
            'name': dom,
            'type': 'FWD',
            'forward-to': '1.1.1.1',
            'match-subdomain': 'yes',
            'address-list': 'CHATGPT_L3',
            'comment': 'CHATGPT_L3_DNS_FWD',
          });
          if (!r.ok) {
            r = await api.command('/ip/dns/static/add', {
              'name': dom,
              'type': 'FWD',
              'forward-to': '8.8.8.8',
              'match-subdomain': 'yes',
              'address-list': 'CHATGPT_L3',
              'comment': 'CHATGPT_L3_DNS_FWD',
            });
          }
          if (r.ok) addedDns++;
        }
      }

      // 3. Place CHATGPT_L3 -> ether3 right above first PCC rule in PCC_NEW
      final mRes = await api.command('/ip/firewall/mangle/print', {'?chain': 'PCC_NEW', '.proplist': '.id,comment,dst-address-list,per-connection-classifier'});
      String firstPccId = '';
      if (mRes.ok) {
        for (final row in mRes.rows) {
          final id = row['.id'] ?? '';
          final cmt = (row['comment'] ?? '').trim();
          final dstL = (row['dst-address-list'] ?? '').trim();
          final pcc = (row['per-connection-classifier'] ?? '').trim();
          if (dstL == 'CHATGPT_L3' || cmt == 'CHATGPT_L3_TO_E3') {
            if (id.isNotEmpty) await api.command('/ip/firewall/mangle/remove', {'.id': id});
          } else if (firstPccId.isEmpty && (cmt.startsWith('PCC ether') || pcc.isNotEmpty)) {
            firstPccId = id;
          }
        }
      }
      final addMngParams = <String, String>{
        'chain': 'PCC_NEW',
        'dst-address-list': 'CHATGPT_L3',
        'action': 'mark-connection',
        'new-connection-mark': 'ether3',
        'passthrough': 'no',
        'comment': 'CHATGPT_L3_TO_E3',
        if (firstPccId.isNotEmpty) 'place-before': firstPccId,
      };
      var mAdd = await api.command('/ip/firewall/mangle/add', addMngParams);
      if (!mAdd.ok && addMngParams.containsKey('place-before')) {
        addMngParams.remove('place-before');
        mAdd = await api.command('/ip/firewall/mangle/add', addMngParams);
      }
      if (!mAdd.ok) throw Exception('فشل إضافة قاعدة Mangle لـ ChatGPT: ${mAdd.error}');

      // 4. Flush DNS cache & refresh active connections to CHATGPT_L3
      await api.command('/ip/dns/cache/flush');
      await _runOneShotScript(
        'NOVA_FLUSH_CGPT_TMP',
        ':foreach i in=[/ip firewall address-list find where list="CHATGPT_L3"] do={ :local ip [/ip firewall address-list get \$i address]; :do { /ip firewall connection remove [find where dst-address~\$ip]; } on-error={}; }',
      );

      _reportOp('تم تثبيت ChatGPT على ether3 (+$addedDom نطاق • +$addedDns DNS FWD • تفريغ الكاش) ✓');
      await _refreshAll();
    } catch (e) {
      _reportOp('فشل تثبيت ChatGPT: ${e.toString().replaceFirst('Exception: ', '')}', ok: false);
    } finally {
      if (mounted) setState(() => _chatGptBusy = false);
    }
  }

  Future<void> _reviveLine3() async {
    if (_reviveBusy) return;
    _hHeavy();
    setState(() {
      _reviveBusy = true;
      _reviveReport = 'جارٍ تنظيف ARP على ether3 وفحص البوابة والإنترنت…';
    });
    final api = MikroTikClient.instance;
    try {
      // 1. Clean ARP on ether3
      final arpRes = await api.command('/ip/arp/print', {'?interface': 'ether3', '.proplist': '.id,dynamic'});
      int arpRemoved = 0;
      if (arpRes.ok) {
        for (final row in arpRes.rows) {
          final id = row['.id'] ?? '';
          if (id.isNotEmpty) {
            final d = await api.command('/ip/arp/remove', {'.id': id});
            if (d.ok) arpRemoved++;
          }
        }
      }

      // 2. Check check-gateway setting on Turk routes
      final rtRes = await api.command('/ip/route/print', {'.proplist': 'comment,check-gateway,routing-table,gateway,disabled'});
      bool hasCheckGwPing = false;
      if (rtRes.ok) {
        for (final r in rtRes.rows) {
          final cmt = (r['comment'] ?? '').trim();
          final tbl = (r['routing-table'] ?? '').trim();
          if ((cmt == 'Table_ether3' || cmt == 'Main_Turk' || tbl == 'ether3') &&
              (r['check-gateway'] ?? '').toLowerCase() == 'ping') {
            hasCheckGwPing = true;
          }
        }
      }

      // 3. Ping 10.24.0.1 and 1.1.1.1 via routing-table ether3
      final pGw = await _pingTarget('10.24.0.1', count: 3, routingTable: 'ether3');
      final pCf = await _pingTarget('1.1.1.1', count: 3, routingTable: 'ether3');

      final String diag;
      if (!pGw.ok && pCf.ok) {
        diag = '⚠️ تم تنظيف $arpRemoved سجل ARP • البوابة 10.24.0.1 لا ترد على البنغ (المزوّد أغلق ICMP على البوابة!) لكن 1.1.1.1 شغّال (${pCf.avgMs.toStringAsFixed(0)}ms)${hasCheckGwPing ? ' — انتبه: Check-Gateway=ping مفعّل وقد يُسقط الخط خطأً، اعتمد على الحارس الذكي!' : '.'}';
      } else if (pGw.ok && pCf.ok) {
        diag = '✅ تم تنظيف $arpRemoved سجل ARP • البوابة 10.24.0.1 (${pGw.avgMs.toStringAsFixed(1)}ms) والإنترنت 1.1.1.1 (${pCf.avgMs.toStringAsFixed(1)}ms) يعملان بامتياز عبر جدول ether3.';
      } else if (pGw.ok && !pCf.ok) {
        diag = '🟠 تم تنظيف $arpRemoved سجل ARP • البوابة 10.24.0.1 تستجيب (${pGw.avgMs.toStringAsFixed(1)}ms) لكن 1.1.1.1 منقطع — العطل من المصدر التركي وليس من الصحن.';
      } else {
        diag = '🔴 تم تنظيف $arpRemoved سجل ARP • لا رد من البوابة 10.24.0.1 ولا من 1.1.1.1 — افحص كابل ومنفذ ether3 والصحن فوراً.';
      }

      if (mounted) setState(() => _reviveReport = diag);
      _reportOp('اكتمل إنعاش وفحص الخط الثالث ✓', ok: pCf.ok);
    } catch (e) {
      if (mounted) setState(() => _reviveReport = 'فشل فحص الخط الثالث: $e');
      _reportOp('فشل إنعاش الخط الثالث', ok: false);
    } finally {
      if (mounted) setState(() => _reviveBusy = false);
    }
  }

  // ---------------------------------------------------------------------------
  // SECTION 3 ACTIONS: PPPOE SPEED GUARD & LIVE VIOLATORS
  // ---------------------------------------------------------------------------

  Future<void> _fixSpeedLeaksAndUploadGuard() async {
    if (_speedFixBusy) return;
    _hHeavy();
    setState(() => _speedFixBusy = true);
    final api = MikroTikClient.instance;
    try {
      int ftDisabled = 0;
      int qRemoved = 0;
      int ulEnabled = 0;
      int dnsEnabled = 0;

      // 1. Disable PUBG fasttrack-connection rules
      final fltRes = await api.command('/ip/firewall/filter/print', {'.proplist': '.id,action,comment,disabled'});
      if (fltRes.ok) {
        for (final f in fltRes.rows) {
          if ((f['action'] ?? '') == 'fasttrack-connection' &&
              (f['comment'] ?? '').toLowerCase().contains('pubg') &&
              !isRouterTrue(f['disabled'])) {
            final r = await api.command('/ip/firewall/filter/set', {'.id': f['.id'] ?? '', 'disabled': 'yes'});
            if (r.ok) ftDisabled++;
          }
        }
      }

      // 2. Delete broken/leftover static queues (bypass_HAGZ_KAZ & gerd-speed-user) + enable WAN_UL_GUARD
      final qRes = await api.command('/queue/simple/print', {'.proplist': '.id,name,comment,disabled'});
      if (qRes.ok) {
        for (final q in qRes.rows) {
          final id = q['.id'] ?? '';
          final n = (q['name'] ?? '').trim();
          final c = (q['comment'] ?? '').trim();
          if (n == 'bypass_HAGZ_KAZ' || n == 'gerd-speed-user') {
            final r = await api.command('/queue/simple/remove', {'.id': id});
            if (r.ok) qRemoved++;
          } else if ((n == 'UL_Starlink_ether2' || n == 'UL_Turk_ether3' || c.contains('WAN_UL_GUARD')) &&
              isRouterTrue(q['disabled'])) {
            final r = await api.command('/queue/simple/set', {'.id': id, 'disabled': 'no'});
            if (r.ok) ulEnabled++;
          }
        }
      }
      final qtRes = await api.command('/queue/tree/print', {'.proplist': '.id,name,comment,disabled'});
      if (qtRes.ok) {
        for (final q in qtRes.rows) {
          final id = q['.id'] ?? '';
          final n = (q['name'] ?? '').trim();
          final c = (q['comment'] ?? '').trim();
          if ((n == 'UL_Starlink_ether2' || n == 'UL_Turk_ether3' || c.contains('WAN_UL_GUARD')) &&
              isRouterTrue(q['disabled'])) {
            final r = await api.command('/queue/tree/set', {'.id': id, 'disabled': 'no'});
            if (r.ok) ulEnabled++;
          }
        }
      }

      // 3. Enable DNS_1111_Via_Turk route (strictly never touches cybertik_queues!)
      final rtRes = await api.command('/ip/route/print', {'.proplist': '.id,comment,disabled'});
      if (rtRes.ok) {
        for (final rt in rtRes.rows) {
          if ((rt['comment'] ?? '').trim() == 'DNS_1111_Via_Turk' && isRouterTrue(rt['disabled'])) {
            final r = await api.command('/ip/route/set', {'.id': rt['.id'] ?? '', 'disabled': 'no'});
            if (r.ok) dnsEnabled++;
          }
        }
      }

      _reportOp(
        'تم الإصلاح (تعطيل $ftDisabled FastTrack • حذف $qRemoved طابور تالف • تفعيل $ulEnabled حماية رفع • $dnsEnabled مسار DNS) مع إبقاء الفتح الليلي سليماً ✓',
      );
      await _refreshAll();
    } catch (e) {
      _reportOp('فشل إصلاح تسريب السرعة: $e', ok: false);
    } finally {
      if (mounted) setState(() => _speedFixBusy = false);
    }
  }

  Future<void> _toggleNightOpenScheduler(bool enable) async {
    if (!_nightSchExists || _nightSchId.isEmpty) return;
    _hTap();
    try {
      final r = await MikroTikClient.instance.command('/system/scheduler/set', {
        '.id': _nightSchId,
        'disabled': enable ? 'no' : 'yes',
      });
      if (!r.ok) throw Exception(r.error);
      setState(() => _nightSchEnabled = enable);
      _reportOp(enable ? 'تم تفعيل جدولة الفتح الليلي cybertik_queues ✓' : 'تم تعطيل جدولة الفتح الليلي cybertik_queues ✓');
    } catch (e) {
      _reportOp('تعذر تعديل جدولة الفتح الليلي: ${e.toString().replaceFirst('Exception: ', '')}', ok: false);
    }
  }

  Future<void> _scanSpeedViolators() async {
    if (_violatorsBusy) return;
    _hHeavy();
    setState(() {
      _violatorsBusy = true;
      _violators = [];
    });
    final api = MikroTikClient.instance;
    try {
      final actRes = await api.command('/ppp/active/print', {'.proplist': '.id,name,address'});
      if (!actRes.ok) throw Exception(actRes.error);
      final secRes = await api.command('/ppp/secret/print', {'.proplist': 'name,profile'});
      final profRes = await api.command('/ppp/profile/print', {'.proplist': 'name,rate-limit'});
      final qRes = await api.command('/queue/simple/print', {'.proplist': 'name,target,max-limit,disabled'});

      // 1.3s live throughput snapshot for <pppoe-*> interfaces
      final if0 = await api.command('/interface/print', {'.proplist': 'name,tx-byte'});
      final t0 = DateTime.now();
      await Future<void>.delayed(const Duration(milliseconds: 1300));
      final if1 = await api.command('/interface/print', {'.proplist': 'name,tx-byte'});
      final dt = (DateTime.now().difference(t0).inMilliseconds / 1000.0).clamp(0.5, 6.0);

      final tx0 = <String, double>{};
      if (if0.ok) {
        for (final r in if0.rows) {
          final n = (r['name'] ?? '').trim();
          if (n.startsWith('<pppoe-') && n.endsWith('>')) {
            tx0[n.substring(7, n.length - 1)] = parseNum(r['tx-byte']);
          }
        }
      }
      final liveDl = <String, double>{};
      if (if1.ok) {
        for (final r in if1.rows) {
          final n = (r['name'] ?? '').trim();
          if (n.startsWith('<pppoe-') && n.endsWith('>')) {
            final u = n.substring(7, n.length - 1);
            final prev = tx0[u];
            final cur = parseNum(r['tx-byte']);
            if (prev != null) {
              liveDl[u] = (((cur >= prev ? cur - prev : 0.0) * 8.0) / dt) / 1e6;
            }
          }
        }
      }

      final profByUser = {for (final s in secRes.rows) (s['name'] ?? '').trim(): (s['profile'] ?? '').trim()};
      final limitByProf = {for (final p in profRes.rows) (p['name'] ?? '').trim(): (p['rate-limit'] ?? '').trim()};

      final activeQueues = <Map<String, String>>[
        if (qRes.ok) ...qRes.rows.where((q) => !isRouterTrue(q['disabled'])),
      ];

      final found = <_SpeedViolator>[];
      for (final a in actRes.rows) {
        final aid = (a['.id'] ?? '').trim();
        final u = (a['name'] ?? '').trim();
        final ip = (a['address'] ?? '').trim();
        if (u.isEmpty) continue;
        final prof = profByUser[u] ?? '';
        final profRateStr = limitByProf[prof] ?? '';
        final profDlMbps = _parseRateLimitDownloadMbps(profRateStr);
        final dlNow = liveDl[u] ?? 0.0;

        // Find matching Simple Queue
        Map<String, String>? matchedQ;
        for (final q in activeQueues) {
          final qn = (q['name'] ?? '').trim();
          final qt = (q['target'] ?? '').trim();
          if (qn == '<pppoe-$u>' || (ip.isNotEmpty && (qt == ip || qt == '$ip/32' || qt.startsWith('$ip/')))) {
            matchedQ = q;
            break;
          }
        }

        final qMaxStr = (matchedQ?['max-limit'] ?? '').trim();
        final qDlMbps = _parseRateLimitDownloadMbps(qMaxStr);

        String? reason;
        if (prof.toUpperCase() == 'PPP' || profRateStr.isEmpty || profRateStr == '0/0' || profDlMbps >= 1000) {
          reason = 'بروفايل مفتوح (${prof.isEmpty ? 'بدون اسم' : prof})';
        } else if (matchedQ == null) {
          reason = 'بدون Simple Queue نشط!';
        } else if (qMaxStr.isEmpty || qMaxStr == '0/0' || qDlMbps == 0 || qDlMbps >= 1000) {
          reason = 'طابور مفتوح ($qMaxStr)';
        } else if (profDlMbps > 0 && dlNow > profDlMbps * 1.25 && dlNow > 1.5) {
          reason = 'تجاوز فعلي: يسحب ${dlNow.toStringAsFixed(1)}M فوق حده (${profDlMbps.toStringAsFixed(0)}M)';
        }

        if (reason != null) {
          found.add(_SpeedViolator(
            activeId: aid,
            username: u,
            ip: ip,
            profile: prof,
            reason: reason,
            liveDlMbps: dlNow,
            limitMbps: profDlMbps,
          ));
        }
      }

      found.sort((a, b) => b.liveDlMbps.compareTo(a.liveDlMbps));
      if (mounted) {
        setState(() => _violators = found);
      }
      _reportOp(
        found.isEmpty ? 'ممتاز! كل الجلسات النشطة ملتزمة بحدود السرعة ✓' : 'تم رصد ${found.length} حساب مفتوح أو متجاوز للسرعة!',
        ok: found.isEmpty,
      );
    } catch (e) {
      _reportOp('فشل كشف المتجاوزين: ${e.toString().replaceFirst('Exception: ', '')}', ok: false);
    } finally {
      if (mounted) setState(() => _violatorsBusy = false);
    }
  }

  Future<void> _reconnectViolator(_SpeedViolator v) async {
    _hHeavy();
    try {
      final r = await MikroTikClient.instance.command('/ppp/active/remove', {'.id': v.activeId});
      if (!r.ok) throw Exception(r.error);
      if (mounted) {
        setState(() => _violators.removeWhere((x) => x.activeId == v.activeId));
      }
      _reportOp('تمت إعادة توصيل ${v.username} لتطبيق حد السرعة فوراً ✓');
    } catch (e) {
      _reportOp('فشل فصل ${v.username}: ${e.toString().replaceFirst('Exception: ', '')}', ok: false);
    }
  }

  // ---------------------------------------------------------------------------
  // SECTION 4 ACTIONS: ROGUE DHCP GUARD
  // ---------------------------------------------------------------------------

  Future<void> _enableRogueDhcpBlock() async {
    if (_dhcpBusy) return;
    _hHeavy();
    setState(() => _dhcpBusy = true);
    final api = MikroTikClient.instance;
    try {
      final existing = await api.command('/interface/bridge/filter/print', {
        '.proplist': '.id,chain,mac-protocol,ip-protocol,src-port,dst-port,action,disabled',
      });
      String? matchId;
      if (existing.ok) {
        for (final f in existing.rows) {
          if ((f['chain'] ?? '') == 'forward' &&
              (f['action'] ?? '') == 'drop' &&
              (f['ip-protocol'] ?? '') == 'udp' &&
              (f['src-port'] ?? '') == '67' &&
              (f['dst-port'] ?? '') == '68') {
            matchId = f['.id'];
            break;
          }
        }
      }
      if (matchId != null && matchId.isNotEmpty) {
        final r = await api.command('/interface/bridge/filter/set', {'.id': matchId, 'disabled': 'no'});
        if (!r.ok) throw Exception(r.error);
      } else {
        final r = await api.command('/interface/bridge/filter/add', {
          'chain': 'forward',
          'mac-protocol': 'ip',
          'ip-protocol': 'udp',
          'src-port': '67',
          'dst-port': '68',
          'action': 'drop',
          'comment': 'NOVA_DROP_ROGUE_DHCP',
        });
        if (!r.ok) throw Exception(r.error);
      }
      _reportOp('تم تفعيل قاعدة Bridge Filter لحظر الراوترات المقلوبة (UDP 67->68) ✓');
      await _refreshAll();
    } catch (e) {
      _reportOp('فشل تفعيل حظر DHCP الوهمي: ${e.toString().replaceFirst('Exception: ', '')}', ok: false);
    } finally {
      if (mounted) setState(() => _dhcpBusy = false);
    }
  }

  // ---------------------------------------------------------------------------
  // SECTION 5 ACTIONS: EMERGENCY STEALTH MODE (MANDATORY BACKUP + DOUBLE CONFIRM)
  // ---------------------------------------------------------------------------

  Future<void> _openStealthModeDialog() async {
    _hHeavy();
    final pal = NovaThemeScope.of(context);
    int trimPercent = 50;
    bool backupCreatedOnRouter = false;
    bool backupConfirmedSaved = false;
    bool backupBusy = false;
    String backupStatus = '';
    final confirmCtrl = TextEditingController();

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) {
          final canExecute = backupCreatedOnRouter &&
              backupConfirmedSaved &&
              confirmCtrl.text.trim().toUpperCase() == 'STEALTH' &&
              !_stealthBusy;

          return Container(
            constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.90),
            padding: EdgeInsets.fromLTRB(18, 12, 18, 22 + MediaQuery.of(ctx).viewInsets.bottom + MediaQuery.paddingOf(ctx).bottom),
            decoration: BoxDecoration(
              gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [pal.cardTop, pal.cardBot]),
              borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
              border: Border(top: BorderSide(color: pal.err.withAlpha(0xAA), width: 1.5)),
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(child: Container(width: 42, height: 4, decoration: BoxDecoration(color: const Color(0x26FFFFFF), borderRadius: BorderRadius.circular(4)))),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Icon(Icons.shield_rounded, color: pal.err, size: 24),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text('وضع الإخفاء الكامل للطوارئ (Stealth Mode)', style: TextStyle(color: pal.err, fontSize: 16.5, fontWeight: FontWeight.w800)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'ينفّذ تنظيفاً فورياً بدون إعادة تشغيل الراوتر: إيقاف CyberTik/RADIUS، مسح آثار الدمج وستارلينك وCHATGPT_L3/SPEED_L3 وتمويه DHCP، تعطيل ether1/ether2 وإعادة MAC الأصلي، تقليص المشتركين (مع حماية SAIF1, SEEF, AHLE, admin72, saif1)، ومسح ملفات .backup واللوغ والكاش.',
                    style: TextStyle(color: pal.sub, fontSize: 11.5, height: 1.45),
                  ),
                  const SizedBox(height: 12),

                  // Step 1: Mandatory FULL_ORIG.backup + local save gate
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: pal.warnBg,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: pal.warn.withAlpha(0x88)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text('الخطوة 1 (إلزامية): حفظ FULL_ORIG.backup قبل أي إجراء', style: TextStyle(color: pal.warn, fontSize: 12.5, fontWeight: FontWeight.w800)),
                        const SizedBox(height: 8),
                        _OpsBtn(
                          label: backupCreatedOnRouter ? 'تم إنشاء FULL_ORIG.backup وتصدير السكريبت ✓' : 'إنشاء FULL_ORIG.backup + حفظ نسخة للهاتف',
                          icon: Icons.backup_rounded,
                          primary: !backupCreatedOnRouter,
                          loading: backupBusy,
                          onTap: () async {
                            setS(() {
                              backupBusy = true;
                              backupStatus = 'جارٍ إنشاء FULL_ORIG.backup وتصدير نسخة استعادة للهاتف…';
                            });
                            final api = MikroTikClient.instance;
                            try {
                              var br = await api.command('/system/backup/save', {'name': 'FULL_ORIG', 'dont-encrypt': 'yes'}, const Duration(seconds: 25));
                              if (!br.ok) {
                                br = await api.command('/system/backup/save', {'name': 'FULL_ORIG'}, const Duration(seconds: 25));
                              }
                              if (!br.ok) throw Exception(br.error);

                              // Export readable recovery script & share to phone storage
                              var er = await api.command('/export', {'file': 'FULL_ORIG_RSC', 'show-sensitive': 'yes'}, const Duration(seconds: 30));
                              if (!er.ok) {
                                await api.command('/export', {'file': 'FULL_ORIG_RSC'}, const Duration(seconds: 30));
                              }
                              final fRead = await api.command('/file/print', {'?name': 'FULL_ORIG_RSC.rsc', '.proplist': 'name,contents'});
                              if (fRead.ok && fRead.rows.isNotEmpty && (fRead.rows.first['contents'] ?? '').isNotEmpty) {
                                final dir = await getTemporaryDirectory();
                                final localFile = File('${dir.path}/FULL_ORIG_${fmtDateIso(DateTime.now())}.rsc');
                                await localFile.writeAsString(fRead.rows.first['contents']!);
                                await Share.shareXFiles([XFile(localFile.path)], text: 'نسخة استعادة طوارئ FULL_ORIG');
                              }
                              setS(() {
                                backupCreatedOnRouter = true;
                                backupBusy = false;
                                backupStatus = 'تم إنشاء FULL_ORIG.backup على الراوتر — اسحب ملف FULL_ORIG.backup من Files/WinBox أو احفظ ملف .rsc على هاتفك ثم فعّل علامة التأكيد أدناه.';
                              });
                            } catch (e) {
                              setS(() {
                                backupBusy = false;
                                backupStatus = 'فشل أخذ النسخة: ${e.toString().replaceFirst('Exception: ', '')}';
                              });
                            }
                          },
                        ),
                        if (backupStatus.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Text(backupStatus, style: TextStyle(color: pal.text, fontSize: 11)),
                        ],
                        CheckboxListTile(
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          activeColor: pal.ok,
                          value: backupConfirmedSaved,
                          onChanged: backupCreatedOnRouter ? (v) => setS(() => backupConfirmedSaved = v ?? false) : null,
                          title: Text('أؤكد أنني حفظت نسخة FULL_ORIG على هاتفي/خارج الراوتر', style: TextStyle(color: backupCreatedOnRouter ? pal.text : pal.muted, fontSize: 12, fontWeight: FontWeight.w700)),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 12),

                  // Trim Ratio Selector
                  Text('نسبة تقليص المشتركين (مع استثناء الحسابات المحمية): $trimPercent%', style: TextStyle(color: pal.g2, fontSize: 12, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      for (final pct in const [30, 50, 70]) ...[
                        Expanded(
                          child: InkWell(
                            onTap: () => setS(() => trimPercent = pct),
                            borderRadius: BorderRadius.circular(10),
                            child: Container(
                              height: 36,
                              decoration: BoxDecoration(
                                gradient: trimPercent == pct ? pal.gold : null,
                                color: trimPercent == pct ? null : pal.pill,
                                borderRadius: BorderRadius.circular(10),
                                border: trimPercent == pct ? null : Border.all(color: pal.g1.withAlpha(0x28)),
                              ),
                              child: Center(
                                child: _Ltr('$pct%', style: TextStyle(color: trimPercent == pct ? pal.gDark : pal.text, fontSize: 12.5, fontWeight: FontWeight.w800)),
                              ),
                            ),
                          ),
                        ),
                        if (pct != 70) const SizedBox(width: 7),
                      ],
                    ],
                  ),

                  const SizedBox(height: 12),

                  // Step 2: Double confirmation text
                  Directionality(
                    textDirection: TextDirection.ltr,
                    child: TextField(
                      controller: confirmCtrl,
                      onChanged: (_) => setS(() {}),
                      style: TextStyle(color: pal.err, fontWeight: FontWeight.w800, letterSpacing: 2),
                      decoration: const InputDecoration(
                        labelText: 'اكتب STEALTH للتأكيد النهائي',
                        hintText: 'STEALTH',
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  _OpsBtn(
                    label: 'تنفيذ وضع الإخفاء الكامل الآن (بدون إعادة تشغيل)',
                    icon: Icons.warning_amber_rounded,
                    danger: true,
                    loading: _stealthBusy,
                    onTap: canExecute
                        ? () async {
                            Navigator.of(ctx).pop();
                            await _executeStealthMode(trimPercent);
                          }
                        : null,
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _executeStealthMode(int trimPercent) async {
    if (_stealthBusy) return;
    _hHeavy();
    setState(() => _stealthBusy = true);
    final api = MikroTikClient.instance;
    try {
      // 1. Trim PPPoE secrets safely from Dart so protected accounts are 100% excluded
      final secRes = await api.command('/ppp/secret/print', {'.proplist': '.id,name'});
      final actRes = await api.command('/ppp/active/print', {'.proplist': '.id,name'});
      final actByUser = <String, String>{
        if (actRes.ok) ...{for (final a in actRes.rows) (a['name'] ?? '').trim().toLowerCase(): (a['.id'] ?? '').trim()},
      };

      int trimmed = 0;
      if (secRes.ok) {
        final candidates = secRes.rows.where((s) {
          final n = (s['name'] ?? '').trim().toLowerCase();
          return n.isNotEmpty && !_kStealthProtectedUsers.contains(n);
        }).toList();
        final targetCount = ((candidates.length * trimPercent) / 100.0).round().clamp(0, candidates.length);
        for (int i = 0; i < targetCount; i++) {
          final row = candidates[i];
          final id = (row['.id'] ?? '').trim();
          final low = (row['name'] ?? '').trim().toLowerCase();
          if (id.isNotEmpty) {
            final del = await api.command('/ppp/secret/remove', {'.id': id});
            if (del.ok) trimmed++;
          }
          final aid = actByUser[low];
          if (aid != null && aid.isNotEmpty) {
            await api.command('/ppp/active/remove', {'.id': aid});
          }
        }
      }

      // 2. Run atomic cleanup script on RouterOS (no reboot, pure ASCII)
      const stealthScript = r'''
:do { /system logging disable [find where topics~"error|warning|critical|radius"]; } on-error={};
:do { /radius disable [find]; } on-error={};
:do { /system scheduler disable [find where name~"cyber|Cyber|TURK_WATCH|NOVA"]; } on-error={};
:do { /system script remove [find where name~"TURK_FAILOVER_WATCH"]; } on-error={};
:do { /ip firewall mangle remove [find where chain="PCC_NEW" or comment~"(PCC|CHATGPT_L3|SPEED_L3|WA_ONLY_L3|SENSITIVE_L3|Starlink)"]; } on-error={};
:do { /ip firewall address-list remove [find where list~"(CHATGPT_L3|SPEED_L3|WA_ONLY_L3|SENSITIVE_L3)"]; } on-error={};
:do { /ip dns static remove [find where address-list="CHATGPT_L3" or comment~"CHATGPT_L3"]; } on-error={};
:do { /ip route remove [find where comment~"(PROBE_L3_|Starlink|Table_ether2|Table_ether3|Main_Turk|CyberTik_Via_Turk|DNS_1111_Via_Turk)"]; } on-error={};
:do { /ip dhcp-client option remove [find]; } on-error={};
:do { /ip dhcp-server option remove [find]; } on-error={};
:do { /interface disable [find where name="ether1" or name="ether2"]; } on-error={};
:do { /interface ethernet reset-mac-address [find where name="ether1" or name="ether2"]; } on-error={};
:do { /file remove [find where name~"\\.backup\$" or name~"FULL_ORIG"]; } on-error={};
:do { /interface reset-counters [find]; } on-error={};
:do { /queue simple reset-counters-all; } on-error={};
:do { /ip hotspot user reset-counters [find]; } on-error={};
:do { /ip dns cache flush; } on-error={};
:do { /system logging action set memory memory-lines=1; /system logging action set memory memory-lines=1000; } on-error={};
''';

      final res = await _runOneShotScript('NOVA_STEALTH_RUN', stealthScript.trim());
      if (!res.ok) throw Exception(res.error);

      _reportOp('تم تنفيذ وضع الإخفاء الكامل بنجاح (تقليص $trimmed مشترك • مسح الآثار والنسخ والكاش بدون إعادة تشغيل) ✓');
      await _refreshAll();
    } catch (e) {
      _reportOp('تعذر إكمال وضع الإخفاء: ${e.toString().replaceFirst('Exception: ', '')}', ok: false);
    } finally {
      if (mounted) setState(() => _stealthBusy = false);
    }
  }

  // ---------------------------------------------------------------------------
  // BUILD UI
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final gwOk = _gwPing?.ok ?? false;
    final extOk = _extPing?.ok ?? false;

    final String lineDiag;
    final Color lineDiagCol;
    if (_gwPing == null || _extPing == null) {
      lineDiag = 'اضغط تحديث لفحص البوابة والإنترنت الخارجي';
      lineDiagCol = pal.muted;
    } else if (gwOk && extOk) {
      lineDiag = 'البوابة 10.24.0.1 (${_gwPing!.recv}/${_gwPing!.sent} • ${_gwPing!.avgMs.toStringAsFixed(1)}ms) والخارجي 9.9.9.9 (${_extPing!.recv}/${_extPing!.sent} • ${_extPing!.avgMs.toStringAsFixed(0)}ms) سليمان ✓';
      lineDiagCol = pal.ok;
    } else if (gwOk && !extOk) {
      lineDiag = 'الصحن واصل للبوابة (${_gwPing!.avgMs.toStringAsFixed(1)}ms) لكن الإنترنت الخارجي مقطوع من المصدر!';
      lineDiagCol = pal.warn;
    } else if (!gwOk && extOk) {
      lineDiag = 'الإنترنت الخارجي يعمل (${_extPing!.avgMs.toStringAsFixed(0)}ms) — المزوّد يغلق ردّ البنغ على 10.24.0.1 فقط.';
      lineDiagCol = pal.sky;
    } else {
      lineDiag = 'انقطاع كامل عن البوابة 10.24.0.1 والخارجي 9.9.9.9 — العطل من الصحن أو الكابل!';
      lineDiagCol = pal.err;
    }

    return Scaffold(
      backgroundColor: pal.bg,
      body: NovaBackdrop(
        child: SafeArea(
          child: Column(
            children: [
              // 1. SLEEK HEADER WITH INSTANT TIMESTAMPED BACKUP BUTTON
              Container(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                decoration: BoxDecoration(
                  color: pal.bg.withAlpha(0xEA),
                  border: Border(bottom: BorderSide(color: pal.g2.withAlpha(0x2E), width: 1)),
                ),
                child: Row(
                  children: [
                    _TopIconBtn(icon: Icons.arrow_back_ios_new_rounded, onTap: () => Navigator.of(context).pop()),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'مركز التحكم الذكي والإصلاح',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: pal.text, fontSize: 16.5, fontWeight: FontWeight.w800),
                          ),
                          Text(
                            'Smart Network Ops • أوامر حية على RouterOS 7',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: pal.muted, fontSize: 11),
                          ),
                        ],
                      ),
                    ),
                    _TopIconBtn(
                      icon: Icons.backup_rounded,
                      gold: true,
                      loading: _busyGlobal,
                      tooltip: 'حفظ نسخة احتياطية فورية',
                      onTap: _busyGlobal ? null : _instantBackup,
                    ),
                    const SizedBox(width: 6),
                    _TopIconBtn(
                      icon: Icons.refresh_rounded,
                      onTap: _loading ? null : _refreshAll,
                    ),
                  ],
                ),
              ),

              // 2. MAIN SCROLLABLE COMMAND BODY
              Expanded(
                child: _loading
                    ? Center(child: CircularProgressIndicator(color: pal.g1))
                    : RefreshIndicator(
                        color: pal.g1,
                        backgroundColor: pal.cardTop,
                        onRefresh: _refreshAll,
                        child: SingleChildScrollView(
                          physics: const AlwaysScrollableScrollPhysics(),
                          padding: const EdgeInsets.fromLTRB(14, 12, 14, 42),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              // Quick Instant Backup Full Pill
                              _OpsBtn(
                                label: 'حفظ نسخة احتياطية فورية بالتاريخ والوقت',
                                icon: Icons.save_rounded,
                                primary: true,
                                loading: _busyGlobal,
                                onTap: _instantBackup,
                              ),
                              const SizedBox(height: 10),

                              if (_error.isNotEmpty)
                                _statusBanner(_error, pal.err),
                              if (_lastOpResult.isNotEmpty)
                                _statusBanner(_lastOpResult, _lastOpOk ? pal.ok : pal.err),
                              _SmartStatusStrip(pal: pal, chips: [
                                _SmartChip('الحارس', !_schExists ? 'غير مثبت' : (_schEnabled ? 'مفعّل' : 'متوقف'), !_schExists ? pal.err : (_schEnabled ? pal.ok : pal.warn)),
                                _SmartChip('الخط التركي', _turkRouteActive ? 'نشط' : 'متوقف', _turkRouteActive ? pal.ok : pal.warn),
                                _SmartChip('الدمج', _currentPccRatio, _currentPccRatio == '—' ? pal.muted : pal.sky),
                                _SmartChip('DHCP', _rogueHits.isEmpty ? 'نظيف' : '${_rogueHits.length} دخيل', _rogueHits.isEmpty ? pal.ok : pal.err),
                              ]),

                              // =================================================
                              // SECTION 1: SMART TURK FAILOVER WATCHDOG + TELEGRAM
                              // =================================================
                              _sectionHeader('1. الحارس الذكي للخط التركي + تلغرام', Icons.security_rounded, pal),
                              NovaProCard(
                                radius: 22,
                                goldTint: true,
                                accentStripe: _turkRouteActive ? pal.ok : pal.warn,
                                padding: const EdgeInsets.all(13),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: [
                                    Row(
                                      children: [
                                        _miniKpi(
                                          'TURK_WATCH_SCH',
                                          _schExists ? (_schEnabled ? 'يعمل ($_schInterval)' : 'متوقف') : 'غير مثبّت',
                                          'تشغيلات: $_schRunCount',
                                          _schEnabled ? pal.ok : pal.warn,
                                          pal,
                                        ),
                                        const SizedBox(width: 8),
                                        _miniKpi(
                                          'مسار Table_ether3',
                                          !_turkRouteFound ? 'غير موجود' : (_turkRouteActive ? 'على التركي' : 'محوّل ستارلينك'),
                                          _scriptExists ? 'السكريبت جاهز' : 'بدون سكريبت',
                                          _turkRouteActive ? pal.ok : pal.warn,
                                          pal,
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 9),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                      decoration: BoxDecoration(
                                        color: lineDiagCol.withAlpha(0x20),
                                        borderRadius: BorderRadius.circular(12),
                                        border: Border.all(color: lineDiagCol.withAlpha(0x55)),
                                      ),
                                      child: Text(lineDiag, style: TextStyle(color: lineDiagCol, fontSize: 11.5, fontWeight: FontWeight.w700)),
                                    ),
                                    const SizedBox(height: 11),
                                    Text('إعدادات إشعارات تلغرام المدمجة بالحارس:', style: TextStyle(color: pal.g2, fontSize: 12, fontWeight: FontWeight.w700)),
                                    const SizedBox(height: 7),
                                    Directionality(
                                      textDirection: TextDirection.ltr,
                                      child: TextField(
                                        controller: _tgTokenCtrl,
                                        style: TextStyle(color: pal.text, fontSize: 12.5),
                                        decoration: const InputDecoration(labelText: 'Telegram Bot Token', prefixIcon: Icon(Icons.key_rounded, size: 18)),
                                      ),
                                    ),
                                    const SizedBox(height: 7),
                                    Directionality(
                                      textDirection: TextDirection.ltr,
                                      child: TextField(
                                        controller: _tgChatCtrl,
                                        keyboardType: TextInputType.number,
                                        style: TextStyle(color: pal.text, fontSize: 12.5),
                                        decoration: const InputDecoration(labelText: 'Telegram Chat ID', prefixIcon: Icon(Icons.send_rounded, size: 18)),
                                      ),
                                    ),
                                    const SizedBox(height: 9),
                                    Row(
                                      children: [
                                        Expanded(
                                          child: _OpsBtn(
                                            label: 'اختبار إشعار تلغرام',
                                            icon: Icons.mark_chat_read_outlined,
                                            loading: _tgTestBusy,
                                            onTap: _testTelegram,
                                          ),
                                        ),
                                        if (_schExists) ...[
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: _OpsBtn(
                                              label: _schEnabled ? 'إيقاف الحارس' : 'تشغيل الحارس',
                                              icon: _schEnabled ? Icons.pause_rounded : Icons.play_arrow_rounded,
                                              loading: _watchdogBusy,
                                              onTap: _toggleWatchdogScheduler,
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                    const SizedBox(height: 8),
                                    _OpsBtn(
                                      label: 'تفعيل / تحديث الحارس الذكي (تهدئة تصاعدية 2د/10د/30د)',
                                      icon: Icons.auto_fix_high_rounded,
                                      primary: true,
                                      loading: _watchdogBusy,
                                      onTap: _installOrUpdateWatchdog,
                                    ),
                                  ],
                                ),
                              ),

                              const SizedBox(height: 16),

                              // =================================================
                              // SECTION 2: DUAL-WAN PCC & ROUTING
                              // =================================================
                              _sectionHeader('2. توزيع الدمج والتوجيه بضغطة زر', Icons.alt_route_rounded, pal),
                              NovaProCard(
                                radius: 22,
                                accentStripe: pal.sky,
                                padding: const EdgeInsets.all(13),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: [
                                    Row(
                                      children: [
                                        _miniKpi(
                                          'ستارلينك (ether2)',
                                          '↓ ${_e2DlMbps.toStringAsFixed(1)}M',
                                          '↑ ${_e2UlMbps.toStringAsFixed(1)}M',
                                          pal.g1,
                                          pal,
                                        ),
                                        const SizedBox(width: 8),
                                        _miniKpi(
                                          'التركي (ether3)',
                                          '↓ ${_e3DlMbps.toStringAsFixed(1)}M',
                                          '↑ ${_e3UlMbps.toStringAsFixed(1)}M',
                                          pal.sky,
                                          pal,
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 10),
                                    Text('نسبة الدمج الحالية في PCC_NEW: $_currentPccRatio (ستارلينك : تركي)', style: TextStyle(color: pal.g2, fontSize: 12, fontWeight: FontWeight.w700)),
                                    const SizedBox(height: 7),
                                    Row(
                                      children: [
                                        Expanded(child: _ratioBtn('4:1', _currentPccRatio == '4:1', _pccBusy, () => _applyPccRatio(4, 1), pal)),
                                        const SizedBox(width: 7),
                                        Expanded(child: _ratioBtn('3:1', _currentPccRatio == '3:1', _pccBusy, () => _applyPccRatio(3, 1), pal)),
                                        const SizedBox(width: 7),
                                        Expanded(child: _ratioBtn('7:1', _currentPccRatio == '7:1', _pccBusy, () => _applyPccRatio(7, 1), pal)),
                                      ],
                                    ),
                                    const SizedBox(height: 11),
                                    _OpsBtn(
                                      label: 'الواتساب والمكالمات والإشعارات: حالياً $_waTargetMark ← بدّل إلى ${_waTargetMark == 'ether3' ? 'ether2' : 'ether3'}',
                                      icon: Icons.swap_horiz_rounded,
                                      loading: _waBusy,
                                      onTap: _toggleWhatsAppAndSensitive,
                                    ),
                                    if (_waRuleCount > 0)
                                      Padding(
                                        padding: const EdgeInsets.only(top: 4),
                                        child: Text('تم رصد $_waRuleCount قاعدة فعّالة (WA_ONLY_L3 + Push + Voice UDP)', style: TextStyle(color: pal.muted, fontSize: 10.5)),
                                      ),
                                    const SizedBox(height: 9),
                                    _OpsBtn(
                                      label: 'تثبيت ChatGPT على الخط الثالث ether3 (13 نطاق + 4 DNS FWD)',
                                      icon: Icons.smart_toy_outlined,
                                      primary: true,
                                      loading: _chatGptBusy,
                                      onTap: _pinChatGptToLine3,
                                    ),
                                    if (_chatGptDomainCount > 0)
                                      Padding(
                                        padding: const EdgeInsets.only(top: 4),
                                        child: Text('قائمة CHATGPT_L3 تحتوي حالياً على $_chatGptDomainCount مدخل', style: TextStyle(color: pal.ok, fontSize: 10.5, fontWeight: FontWeight.w600)),
                                      ),
                                    const SizedBox(height: 9),
                                    _OpsBtn(
                                      label: 'إنعاش الخط الثالث (تنظيف ARP وفحص Check-Gateway)',
                                      icon: Icons.monitor_heart_outlined,
                                      loading: _reviveBusy,
                                      onTap: _reviveLine3,
                                    ),
                                    if (_reviveReport.isNotEmpty) ...[
                                      const SizedBox(height: 8),
                                      Container(
                                        padding: const EdgeInsets.all(10),
                                        decoration: BoxDecoration(color: pal.pill, borderRadius: BorderRadius.circular(12), border: Border.all(color: pal.g1.withAlpha(0x32))),
                                        child: Text(_reviveReport, style: TextStyle(color: pal.text, fontSize: 11.5, height: 1.4)),
                                      ),
                                    ],
                                  ],
                                ),
                              ),

                              const SizedBox(height: 16),

                              // =================================================
                              // SECTION 3: PPPOE SPEED GUARD
                              // =================================================
                              _sectionHeader('3. ضبط سرعات البرودباند ومنع التجاوزات', Icons.speed_rounded, pal),
                              NovaProCard(
                                radius: 22,
                                accentStripe: (_pubgFastTrackActive || _legacyQueueCount > 0) ? pal.warn : pal.ok,
                                padding: const EdgeInsets.all(13),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: [
                                    Wrap(
                                      spacing: 6,
                                      runSpacing: 6,
                                      children: [
                                        _chip(_pubgFastTrackActive ? '⚠️ PUBG FastTrack شغّال' : 'PUBG FastTrack معطّل ✓', _pubgFastTrackActive ? pal.err : pal.ok, pal),
                                        _chip(_legacyQueueCount > 0 ? '⚠️ $_legacyQueueCount طابور تالف' : 'لا طوابير تالفة ✓', _legacyQueueCount > 0 ? pal.warn : pal.ok, pal),
                                        _chip(_ulGuardActive ? 'حماية الرفع WAN_UL_GUARD ✓' : 'حماية الرفع متوقفة', _ulGuardActive ? pal.ok : pal.warn, pal),
                                      ],
                                    ),
                                    const SizedBox(height: 10),
                                    _OpsBtn(
                                      label: 'إصلاح تسريب السرعة وحماية الرفع بضغطة زر',
                                      icon: Icons.build_circle_outlined,
                                      primary: true,
                                      loading: _speedFixBusy,
                                      onTap: _fixSpeedLeaksAndUploadGuard,
                                    ),
                                    if (_nightSchExists) ...[
                                      const SizedBox(height: 8),
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                        decoration: BoxDecoration(color: pal.pill, borderRadius: BorderRadius.circular(13), border: Border.all(color: pal.g1.withAlpha(0x28))),
                                        child: SwitchListTile.adaptive(
                                          contentPadding: EdgeInsets.zero,
                                          dense: true,
                                          activeTrackColor: pal.g2,
                                          title: Text('جدولة الفتح الليلي (cybertik_queues • 12ص-9ص)', style: TextStyle(color: pal.text, fontSize: 12, fontWeight: FontWeight.w700)),
                                          subtitle: Text('لا تُلمس تلقائياً أثناء الإصلاح — تحكّم يدوي منفصل فقط', style: TextStyle(color: pal.muted, fontSize: 10.5)),
                                          value: _nightSchEnabled,
                                          onChanged: _toggleNightOpenScheduler,
                                        ),
                                      ),
                                    ],
                                    const SizedBox(height: 9),
                                    _OpsBtn(
                                      label: 'كشف المتجاوزين والحسابات المفتوحة الآن',
                                      icon: Icons.person_search_rounded,
                                      loading: _violatorsBusy,
                                      onTap: _scanSpeedViolators,
                                    ),
                                    if (_violators.isNotEmpty) ...[
                                      const SizedBox(height: 10),
                                      ..._violators.map((v) => Padding(
                                            padding: const EdgeInsets.only(bottom: 7),
                                            child: Container(
                                              padding: const EdgeInsets.all(10),
                                              decoration: BoxDecoration(
                                                color: pal.errBg,
                                                borderRadius: BorderRadius.circular(14),
                                                border: Border.all(color: pal.err.withAlpha(0x55)),
                                              ),
                                              child: Row(
                                                children: [
                                                  Expanded(
                                                    child: Column(
                                                      crossAxisAlignment: CrossAxisAlignment.start,
                                                      children: [
                                                        _Ltr('${v.username} (${v.ip}) • ↓ ${v.liveDlMbps.toStringAsFixed(1)}M${v.limitMbps > 0 ? '/${v.limitMbps.toStringAsFixed(0)}M' : ''}', style: TextStyle(color: pal.text, fontSize: 12.5, fontWeight: FontWeight.w800)),
                                                        Text('${v.reason}${v.profile.isNotEmpty ? ' • باقة ${v.profile}' : ''}', style: TextStyle(color: pal.err, fontSize: 11, fontWeight: FontWeight.w600)),
                                                      ],
                                                    ),
                                                  ),
                                                  const SizedBox(width: 6),
                                                  InkWell(
                                                    onTap: () => _reconnectViolator(v),
                                                    borderRadius: BorderRadius.circular(10),
                                                    child: Container(
                                                      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                                                      decoration: BoxDecoration(gradient: pal.gold, borderRadius: BorderRadius.circular(10)),
                                                      child: Text('إعادة توصيل', style: TextStyle(color: pal.gDark, fontSize: 10.5, fontWeight: FontWeight.w800)),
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

                              const SizedBox(height: 16),

                              // =================================================
                              // SECTION 4: ROGUE DHCP GUARD
                              // =================================================
                              _sectionHeader('4. كاشف وحظر الراوترات المقلوبة', Icons.router_outlined, pal),
                              NovaProCard(
                                radius: 22,
                                accentStripe: _rogueHits.isNotEmpty ? pal.err : (_bridgeDropActive ? pal.ok : pal.warn),
                                padding: const EdgeInsets.all(13),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            _rogueHits.isEmpty
                                                ? 'لا توجد تنبيهات لراوترات مقلوبة حالياً ✓'
                                                : 'تم رصد ${_rogueHits.length} راوتر مقلوب يبث DHCP!',
                                            style: TextStyle(color: _rogueHits.isEmpty ? pal.ok : pal.err, fontSize: 12.5, fontWeight: FontWeight.w800),
                                          ),
                                        ),
                                        _chip(_bridgeDropActive ? 'حظر Bridge مفعّل ✓' : 'الحظر غير مفعّل', _bridgeDropActive ? pal.ok : pal.warn, pal),
                                      ],
                                    ),
                                    if (_rogueHits.isNotEmpty) ...[
                                      const SizedBox(height: 9),
                                      ..._rogueHits.map((h) => Padding(
                                            padding: const EdgeInsets.only(bottom: 7),
                                            child: Container(
                                              padding: const EdgeInsets.all(10),
                                              decoration: BoxDecoration(color: pal.errBg, borderRadius: BorderRadius.circular(13)),
                                              child: Row(
                                                children: [
                                                  Expanded(
                                                    child: Column(
                                                      crossAxisAlignment: CrossAxisAlignment.start,
                                                      children: [
                                                        _Ltr('${h.mac}${h.vendor.isNotEmpty ? ' • ${h.vendor}' : ''}', style: TextStyle(color: pal.text, fontSize: 12.5, fontWeight: FontWeight.w800)),
                                                        Text('البريدج: ${h.bridgeName.isNotEmpty ? h.bridgeName : h.alertIface} (${h.sourceNote})', style: TextStyle(color: pal.muted, fontSize: 11)),
                                                      ],
                                                    ),
                                                  ),
                                                  Container(
                                                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                                                    decoration: BoxDecoration(color: pal.err, borderRadius: BorderRadius.circular(99)),
                                                    child: _Ltr('ON: ${h.bridgePort}', style: const TextStyle(color: Colors.white, fontSize: 10.5, fontWeight: FontWeight.w800)),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          )),
                                    ],
                                    const SizedBox(height: 10),
                                    _OpsBtn(
                                      label: _bridgeDropActive ? 'التحقق من قاعدة حظر DHCP الوهمي (مفعّلة ✓)' : 'تفعيل حظر DHCP الوهمي (Bridge Filter 67->68)',
                                      icon: Icons.gpp_good_outlined,
                                      primary: !_bridgeDropActive,
                                      loading: _dhcpBusy,
                                      onTap: _enableRogueDhcpBlock,
                                    ),
                                  ],
                                ),
                              ),

                              const SizedBox(height: 20),

                              // =================================================
                              // SECTION 5: EMERGENCY STEALTH MODE (CRIMSON ZONE)
                              // =================================================
                              Container(
                                padding: const EdgeInsets.all(14),
                                decoration: BoxDecoration(
                                  color: pal.errBg,
                                  borderRadius: BorderRadius.circular(22),
                                  border: Border.all(color: pal.err.withAlpha(0x88), width: 1.2),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: [
                                    Row(
                                      children: [
                                        Icon(Icons.emergency_rounded, color: pal.err, size: 22),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text('5. وضع الإخفاء الكامل للطوارئ (Stealth Mode)', style: TextStyle(color: pal.err, fontSize: 14.5, fontWeight: FontWeight.w800)),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 5),
                                    Text(
                                      'محمي بوابة نسخة احتياطية إلزامية FULL_ORIG.backup + تأكيد كتابي مزدوج قبل أي تعديل.',
                                      style: TextStyle(color: pal.sub, fontSize: 11.5),
                                    ),
                                    const SizedBox(height: 11),
                                    _OpsBtn(
                                      label: 'فتح لوحة وضع الإخفاء الكامل للطوارئ',
                                      icon: Icons.shield_outlined,
                                      danger: true,
                                      loading: _stealthBusy,
                                      onTap: _openStealthModeDialog,
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // MICRO WIDGETS
  // ---------------------------------------------------------------------------

  Widget _sectionHeader(String title, IconData icon, NovaPalette pal) => Padding(
        padding: const EdgeInsets.only(bottom: 8, right: 2),
        child: Row(
          children: [
            Icon(icon, color: pal.g1, size: 18),
            const SizedBox(width: 7),
            Expanded(child: Text(title, style: TextStyle(color: pal.g1, fontSize: 14, fontWeight: FontWeight.w800))),
          ],
        ),
      );

  Widget _statusBanner(String text, Color col) => Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(color: col.withAlpha(0x22), borderRadius: BorderRadius.circular(14), border: Border.all(color: col.withAlpha(0x55))),
        child: Text(text, style: TextStyle(color: col, fontSize: 12, fontWeight: FontWeight.w700)),
      );

  Widget _miniKpi(String title, String val, String sub, Color col, NovaPalette pal) => Expanded(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(color: pal.pill, borderRadius: BorderRadius.circular(14), border: Border.all(color: col.withAlpha(0x45))),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.muted, fontSize: 10)),
              const SizedBox(height: 2),
              _Ltr(val, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: col, fontSize: 14, fontWeight: FontWeight.w800)),
              Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.sub, fontSize: 10)),
            ],
          ),
        ),
      );

  Widget _ratioBtn(String label, bool active, bool busy, VoidCallback onTap, NovaPalette pal) => InkWell(
        onTap: busy ? null : onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          height: 40,
          decoration: BoxDecoration(
            gradient: active ? pal.gold : null,
            color: active ? null : pal.pill,
            borderRadius: BorderRadius.circular(12),
            border: active ? null : Border.all(color: pal.g1.withAlpha(0x32)),
          ),
          child: Center(
            child: _Ltr(label, style: TextStyle(color: active ? pal.gDark : pal.g1, fontSize: 14, fontWeight: FontWeight.w800)),
          ),
        ),
      );

  Widget _chip(String txt, Color col, NovaPalette pal) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
        decoration: BoxDecoration(color: col.withAlpha(0x20), borderRadius: BorderRadius.circular(9), border: Border.all(color: col.withAlpha(0x48))),
        child: Text(txt, style: TextStyle(color: col, fontSize: 10.5, fontWeight: FontWeight.w700)),
      );
}

/* ============================================================================
 * REUSABLE CONTROLS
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
        style: (style ?? const TextStyle()).copyWith(fontFeatures: const [ui.FontFeature.tabularFigures()]),
      ),
    );
  }
}

class _TopIconBtn extends StatelessWidget {
  final IconData icon;
  final bool gold;
  final bool loading;
  final String? tooltip;
  final VoidCallback? onTap;

  const _TopIconBtn({
    required this.icon,
    this.gold = false,
    this.loading = false,
    this.tooltip,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final btn = InkWell(
      onTap: loading || onTap == null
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
          boxShadow: gold ? novaDepth(pal, lift: .5) : null,
        ),
        child: Center(
          child: loading
              ? SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: gold ? pal.gDark : pal.g1))
              : Icon(icon, size: 19, color: gold ? pal.gDark : pal.g1),
        ),
      ),
    );
    return tooltip != null ? Tooltip(message: tooltip!, child: btn) : btn;
  }
}

class _OpsBtn extends StatelessWidget {
  final String label;
  final IconData? icon;
  final bool primary;
  final bool danger;
  final bool loading;
  final VoidCallback? onTap;

  const _OpsBtn({
    required this.label,
    this.icon,
    this.primary = false,
    this.danger = false,
    this.loading = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final grad = primary ? pal.gold : null;
    final fg = primary ? pal.gDark : (danger ? pal.err : pal.g1);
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
            border: grad != null ? null : Border.all(color: danger ? pal.err.withAlpha(0x88) : pal.g1.withAlpha(0x32)),
            boxShadow: grad != null ? novaDepth(pal, lift: .6) : null,
          ),
          child: Center(
            child: loading
                ? SizedBox(width: 19, height: 19, child: CircularProgressIndicator(strokeWidth: 2.2, color: fg))
                : Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 11),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (icon != null) ...[Icon(icon, color: fg, size: 17.5), const SizedBox(width: 6)],
                        Flexible(
                          child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: fg, fontSize: 12.2, fontWeight: FontWeight.w800)),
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

/* ============================================================================
 * V2 STATUS STRIP: حالة الأنظمة الأربعة بنظرة واحدة قبل التفاصيل
 * ==========================================================================*/

class _SmartChip {
  final String label;
  final String value;
  final Color color;

  const _SmartChip(this.label, this.value, this.color);
}

class _SmartStatusStrip extends StatelessWidget {
  final NovaPalette pal;
  final List<_SmartChip> chips;

  const _SmartStatusStrip({required this.pal, required this.chips});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
      decoration: BoxDecoration(
        gradient: pal.cardGoldBg,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: pal.g1.withAlpha(0x2E)),
        boxShadow: novaDepth(pal, lift: .7),
      ),
      child: Row(
        children: [
          for (final c in chips)
            Expanded(
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          color: c.color,
                          shape: BoxShape.circle,
                          boxShadow: [BoxShadow(color: c.color.withAlpha(0x88), blurRadius: 6)],
                        ),
                      ),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(
                          c.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: pal.muted, fontSize: 10.5, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    c.value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: c.color, fontSize: 12, fontWeight: FontWeight.w800),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
