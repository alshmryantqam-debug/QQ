import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/mikrotik/mikrotik_client.dart';
import '../../core/theme/nova_theme.dart';
import '../../core/theme/nova_theme_pro.dart';
import '../../core/utils/router_parsers.dart';

/// ============================================================================
/// NOVA SMART MULTI-WAN PCC & APP-ROUTING ENGINE (المجنون المنطقي)
/// File: lib/features/smart_ops/smart_ops_screen.dart
///
/// Zero-Downtime, Bandwidth-Proportional Multi-WAN Engine for RouterOS v7:
///  • Dynamic N-WAN Merger: Add ANY number of WAN lines from live router ports
///    with per-line Mbps capacity (e.g. 85M + 250M), auto gateway detection,
///    Active vs Backup Failover role, and live Mbps utilization gauge.
///  • Optimal Proportional PCC Math: Compresses arbitrary Mbps weights into
///    ultra-clean interleaved PCC buckets (e.g. 85M + 250M -> 1:3 @ 99.6%!)
///    with selectable precision (10 / 16 / 24 buckets) & classifier mode.
///  • Smart App-to-WAN Router: Pin WhatsApp, Gaming (PUBG/CoD), Telegram (DC IPs),
///    ChatGPT/AI, ShamCash & Banking (sticky), YouTube/TikTok, Heavy Downloads,
///    Social, VoIP/Push, or ANY Custom Domain/Port app to any WAN line!
///  • Zero-Downtime Anti-Blackhole Architecture:
///      - Dedicated `NOVA_WAN_LIST` + `NOVA_LOCAL_NETS` bypass (never locks WinBox/PPPoE/Dishes)
///      - RouterOS v7 `/routing/table` with `fib` + in-table failover backup routes (distance 10+)
///      - Auto NAT Masquerade verification + Soft Apply (0% disconnect) + 1-Tap Safe Rollback
///      - Auto-Architect: pings each line & auto-assigns apps to fastest/lowest-ping WAN!
/// ============================================================================

const String _kMwanCfgKey = 'nova_smart_mwan_cfg_v4';
const String _kTagPrefix = 'NOVA_MWAN_';

const List<Color> _kLineColors = [
  Color(0xFFD6B66C), // Champagne
  Color(0xFF8FA6B8), // Steel
  Color(0xFF70A99B), // Muted teal
  Color(0xFF7895B8), // Slate blue
  Color(0xFFB39A78), // Bronze
  Color(0xFF9A9EAA), // Graphite
  Color(0xFF7D9B8A), // Sage
  Color(0xFFB8A7C9), // Muted lilac
];

class _WanLine {
  String iface;
  String alias;
  String gateway;
  int mbps;
  bool backupOnly;

  // Live telemetry (not persisted)
  bool running;
  double liveDlMbps;
  double liveUlMbps;
  double? pingMs;
  bool probing;

  _WanLine({
    required this.iface,
    required this.alias,
    required this.gateway,
    required this.mbps,
    this.backupOnly = false,
    this.running = true,
    this.liveDlMbps = 0,
    this.liveUlMbps = 0,
    this.pingMs,
    this.probing = false,
  });

  String get safeId => iface.replaceAll(RegExp(r'[^A-Za-z0-9_]'), '_');
  String get routeTable => 'NOVA_RT_$safeId';
  String get connMark => 'NOVA_CM_$safeId';
  String get displayLabel => alias.trim().isNotEmpty ? '$alias ($iface)' : iface;

  Map<String, dynamic> toMap() => {
        'if': iface,
        'al': alias,
        'gw': gateway,
        'mb': mbps,
        'bk': backupOnly,
      };

  factory _WanLine.fromMap(Map<String, dynamic> m) => _WanLine(
        iface: (m['if'] ?? '').toString().trim(),
        alias: (m['al'] ?? '').toString().trim(),
        gateway: (m['gw'] ?? '').toString().trim(),
        mbps: (int.tryParse((m['mb'] ?? '100').toString()) ?? 100).clamp(1, 10000),
        backupOnly: m['bk'] == true,
      );
}

class _AppRule {
  final String id;
  final String titleAr;
  final String subtitleAr;
  final IconData icon;
  final List<String> domains;
  final List<String> dnsRootFwd;
  final List<String> cidrs;
  final String udpPorts;
  final String tcpPorts;
  final bool stickySrc;
  final bool custom;
  String targetIface; // '' = auto PCC, else exact WAN iface name

  _AppRule({
    required this.id,
    required this.titleAr,
    required this.subtitleAr,
    required this.icon,
    this.domains = const [],
    this.dnsRootFwd = const [],
    this.cidrs = const [],
    this.udpPorts = '',
    this.tcpPorts = '',
    this.stickySrc = false,
    this.custom = false,
    this.targetIface = '',
  });

  String get addrList => 'NOVA_APP_${id.toUpperCase()}';

  Map<String, dynamic> toCustomMap() => {
        'id': id,
        't': titleAr,
        'd': domains,
        'u': udpPorts,
        'tc': tcpPorts,
        'tg': targetIface,
      };

  factory _AppRule.fromCustomMap(Map<String, dynamic> m) {
    final doms = (m['d'] is List)
        ? (m['d'] as List).map((e) => e.toString().trim().toLowerCase()).where((e) => e.isNotEmpty).toList()
        : <String>[];
    return _AppRule(
      id: (m['id'] ?? 'custom_${DateTime.now().millisecondsSinceEpoch}').toString(),
      titleAr: (m['t'] ?? 'تطبيق مخصص').toString(),
      subtitleAr: doms.isNotEmpty ? doms.take(3).join(' • ') : 'توجيه مخصص بالبورتات',
      icon: Icons.extension_rounded,
      domains: doms,
      dnsRootFwd: doms.take(6).toList(),
      udpPorts: (m['u'] ?? '').toString().trim(),
      tcpPorts: (m['tc'] ?? '').toString().trim(),
      custom: true,
      targetIface: (m['tg'] ?? '').toString().trim(),
    );
  }
}

List<_AppRule> _buildDefaultApps() => [
      _AppRule(
        id: 'whatsapp',
        titleAr: 'واتساب والمكالمات',
        subtitleAr: 'الرسائل + مكالمات الصوت والفيديو + بورتات WA',
        icon: Icons.chat_rounded,
        domains: const ['whatsapp.net', 'whatsapp.com', 'wa.me'],
        dnsRootFwd: const ['whatsapp.net', 'whatsapp.com'],
        udpPorts: '3478,3479,5242,45395,50318,59234',
        tcpPorts: '4244,5222,5223,5228',
      ),
      _AppRule(
        id: 'gaming',
        titleAr: 'الألعاب (ببجي • كود • فري فاير)',
        subtitleAr: 'بورتات الألعاب الحية لأقل بنج وثبات بدون تقطّع',
        icon: Icons.sports_esports_rounded,
        domains: const ['pubgmobile.com', 'igamecj.com', 'proximabeta.com', 'gcloudsdk.com', 'garena.com', 'activision.com'],
        dnsRootFwd: const ['pubgmobile.com', 'igamecj.com', 'proximabeta.com'],
        udpPorts: '7000-8500,10000-20000,17500,3074,3478-3480',
        tcpPorts: '17500,20000-20020',
      ),
      _AppRule(
        id: 'telegram',
        titleAr: 'تلغرام (Telegram)',
        subtitleAr: 'نطاقات + رينجات سيرفرات Telegram DC الرسمية مباشرة',
        icon: Icons.send_rounded,
        domains: const ['telegram.org', 't.me', 'telegra.ph', 'telesco.pe'],
        dnsRootFwd: const ['telegram.org', 't.me'],
        cidrs: const ['149.154.160.0/20', '91.108.4.0/22', '91.108.8.0/22', '91.108.56.0/22', '91.108.12.0/22'],
      ),
      _AppRule(
        id: 'chatgpt',
        titleAr: 'شات جي بي تي والذكاء الاصطناعي',
        subtitleAr: 'ChatGPT • OpenAI • Claude • Gemini (تجاوز الحظر الجغرافي)',
        icon: Icons.smart_toy_rounded,
        domains: const [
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
          'claude.ai',
          'anthropic.com',
          'gemini.google.com',
        ],
        dnsRootFwd: const ['chatgpt.com', 'openai.com', 'oaistatic.com', 'oaiusercontent.com', 'claude.ai', 'anthropic.com'],
      ),
      _AppRule(
        id: 'shamcash',
        titleAr: 'شام كاش والبنوك والحوالات',
        subtitleAr: 'تثبيت المسار + Sticky IP لمنع فصل جلسة التحويل',
        icon: Icons.account_balance_wallet_rounded,
        domains: const ['shamcash.com', 'api.shamcash.com', 'app.shamcash.com', 'shamcash.sy', 'paypal.com', 'binance.com'],
        dnsRootFwd: const ['shamcash.com', 'shamcash.sy', 'binance.com'],
        stickySrc: true,
      ),
      _AppRule(
        id: 'youtube',
        titleAr: 'يوتيوب وتيك توك والبث',
        subtitleAr: 'رمي ضغط الفيديو الثقيل على الخط الأضخم بالميغا',
        icon: Icons.play_circle_filled_rounded,
        domains: const ['youtube.com', 'googlevideo.com', 'ytimg.com', 'youtu.be', 'tiktok.com', 'tiktokcdn.com', 'tiktokv.com'],
        dnsRootFwd: const ['youtube.com', 'googlevideo.com', 'tiktok.com', 'tiktokcdn.com'],
      ),
      _AppRule(
        id: 'downloads',
        titleAr: 'التحميل الثقيل وتحديثات المتاجر',
        subtitleAr: 'Google Play • App Store • Windows • Steam • Drive • Mega',
        icon: Icons.cloud_download_rounded,
        domains: const [
          'gvt1.com',
          'dl.google.com',
          'play.googleapis.com',
          'appldnld.apple.com',
          'updates.cdn-apple.com',
          'windowsupdate.com',
          'steamcontent.com',
          'mediafire.com',
          'mega.nz',
          'drive.usercontent.google.com',
        ],
        dnsRootFwd: const ['gvt1.com', 'steamcontent.com', 'windowsupdate.com', 'appldnld.apple.com', 'mega.nz'],
      ),
      _AppRule(
        id: 'social',
        titleAr: 'فيسبوك وإنستغرام وسناب',
        subtitleAr: 'توجيه منصات التواصل ومحتواها على خط محدد',
        icon: Icons.public_rounded,
        domains: const ['facebook.com', 'fbcdn.net', 'instagram.com', 'cdninstagram.com', 'snapchat.com', 'sc-cdn.net'],
        dnsRootFwd: const ['facebook.com', 'fbcdn.net', 'instagram.com', 'snapchat.com'],
      ),
      _AppRule(
        id: 'voip',
        titleAr: 'الإشعارات ومكالمات VoIP',
        subtitleAr: 'FCM Push • Apple Push • Zoom • Google Meet',
        icon: Icons.notifications_active_rounded,
        udpPorts: '3478-3481,8801-8810,19302-19309',
        tcpPorts: '5228,5223',
      ),
    ];

class _PccPlan {
  final List<_WanLine> activeLines;
  final List<int> buckets;
  final List<_WanLine> interleavedSequence;
  final double accuracyPct;

  const _PccPlan({
    required this.activeLines,
    required this.buckets,
    required this.interleavedSequence,
    required this.accuracyPct,
  });

  int get totalBuckets => interleavedSequence.length;
}

_PccPlan _computeSmartPccPlan(List<_WanLine> allLines, int maxBuckets) {
  final active = allLines.where((w) => !w.backupOnly && w.mbps > 0).toList();
  if (active.isEmpty) {
    return const _PccPlan(activeLines: [], buckets: [], interleavedSequence: [], accuracyPct: 100);
  }
  final k = active.length;
  if (k == 1) {
    return _PccPlan(activeLines: active, buckets: const [1], interleavedSequence: [active.first], accuracyPct: 100);
  }

  final totalW = active.fold<double>(0, (s, w) => s + w.mbps);
  final targets = active.map((w) => w.mbps / totalW).toList();

  List<int> bestB = List<int>.filled(k, 1);
  double bestScore = 1e9;
  double bestMaxErr = 1.0;

  final upperN = math.max(k, maxBuckets);
  for (int n = k; n <= upperN; n++) {
    final exact = targets.map((t) => t * n).toList();
    final b = exact.map((x) => math.max(1, x.floor())).toList();
    int sumB = b.fold<int>(0, (s, x) => s + x);

    while (sumB > n) {
      int idx = -1;
      double maxExcess = -1e9;
      for (int i = 0; i < k; i++) {
        if (b[i] > 1 && (b[i] - exact[i]) > maxExcess) {
          maxExcess = b[i] - exact[i];
          idx = i;
        }
      }
      if (idx < 0) break;
      b[idx]--;
      sumB--;
    }
    while (sumB < n) {
      int idx = 0;
      double maxDeficit = -1e9;
      for (int i = 0; i < k; i++) {
        if ((exact[i] - b[i]) > maxDeficit) {
          maxDeficit = exact[i] - b[i];
          idx = i;
        }
      }
      b[idx]++;
      sumB++;
    }

    double maxErr = 0;
    for (int i = 0; i < k; i++) {
      final err = ((b[i] / n) - targets[i]).abs();
      if (err > maxErr) maxErr = err;
    }
    final score = maxErr + (n * 0.0005);
    if (score < bestScore) {
      bestScore = score;
      bestMaxErr = maxErr;
      bestB = List<int>.from(b);
    }
  }

  // Smooth weighted interleaving (Bresenham deficit distributor)
  final total = bestB.fold<int>(0, (s, x) => s + x);
  final rem = List<int>.from(bestB);
  final acc = List<double>.filled(k, 0.0);
  final seq = <_WanLine>[];
  for (int step = 0; step < total; step++) {
    int pick = 0;
    double topVal = -1e9;
    for (int i = 0; i < k; i++) {
      if (rem[i] > 0) {
        acc[i] += bestB[i] / total;
        if (acc[i] > topVal) {
          topVal = acc[i];
          pick = i;
        }
      }
    }
    seq.add(active[pick]);
    rem[pick]--;
    acc[pick] -= 1.0;
  }

  return _PccPlan(
    activeLines: active,
    buckets: bestB,
    interleavedSequence: seq,
    accuracyPct: ((1.0 - bestMaxErr) * 100.0).clamp(0.0, 100.0),
  );
}

class _DiscoveredPort {
  final String name;
  final String type;
  final bool running;
  final String detectedGw;
  final String localIp;
  const _DiscoveredPort({
    required this.name,
    required this.type,
    required this.running,
    required this.detectedGw,
    required this.localIp,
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

String _cleanAscii(String s) => s.replaceAll(RegExp(r'[^\x20-\x7E]'), '').replaceAll('"', '').replaceAll('\$', '').trim();

class SmartOpsScreen extends StatefulWidget {
  final bool autoLoad;
  const SmartOpsScreen({super.key, this.autoLoad = true});

  @override
  State<SmartOpsScreen> createState() => _SmartOpsScreenState();
}

class _SmartOpsScreenState extends State<SmartOpsScreen> {
  // 0: Bandwidth PCC Merger, 1: Smart App Router, 2: Auto-Pilot & Safety Lab
  int _tab = 0;

  bool _loading = true;
  bool _applying = false;
  bool _rollingBack = false;
  bool _backupBusy = false;
  bool _autoPiloting = false;
  String _error = '';
  String _statusMsg = '';
  bool _statusOk = true;

  // Live router discovery
  List<_DiscoveredPort> _routerPorts = [];
  bool _hasFastTrack = false;
  bool _novaActiveOnRouter = false;
  int _novaMangleCount = 0;

  // User-configured WAN lines & App routing
  List<_WanLine> _lines = [];
  List<_AppRule> _apps = _buildDefaultApps();

  // Advanced PCC & Safety Options
  String _classifier = 'both-addresses'; // both-addresses | both-addresses-and-ports | src-address
  int _maxBuckets = 12; // 10 | 16 | 24
  String _checkGateway = 'arp'; // arp | ping | none
  bool _autoBackupBeforeApply = true;
  bool _disableOldPcc = true;
  bool _fixFastTrackCompat = true;
  bool _softApplyNoFlush = true; // DEFAULT TRUE = ZERO DISCONNECTS!

  // Live 1.8s traffic poll timer
  Timer? _trafficTimer;
  bool _trafficBusy = false;
  Map<String, (double rx, double tx)> _prevBytes = {};
  DateTime? _prevAt;

  @override
  void initState() {
    super.initState();
    _loading = widget.autoLoad;
    if (widget.autoLoad) {
      _boot();
    }
  }

  @override
  void dispose() {
    _trafficTimer?.cancel();
    super.dispose();
  }

  Future<void> _boot() async {
    await _loadSavedConfig();
    await _discoverRouter();
    _startTrafficLoop();
  }

  void _startTrafficLoop() {
    _trafficTimer?.cancel();
    if (!widget.autoLoad || !mounted) return;
    _trafficTimer = Timer.periodic(const Duration(milliseconds: 1800), (_) {
      if (!_loading && !_applying && !_trafficBusy && mounted) {
        _pollLineTraffic();
      }
    });
  }

  void _notify(String msg, {bool ok = true}) {
    if (!mounted) return;
    setState(() {
      _statusMsg = msg;
      _statusOk = ok;
    });
    showNovaToast(context, msg, error: !ok);
  }

  // ---------------------------------------------------------------------------
  // PERSISTENCE (SharedPreferences)
  // ---------------------------------------------------------------------------

  Future<void> _loadSavedConfig() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(_kMwanCfgKey);
      if (raw == null || raw.isEmpty) return;
      final map = jsonDecode(raw);
      if (map is! Map) return;

      final loadedLines = <_WanLine>[];
      if (map['lines'] is List) {
        for (final item in (map['lines'] as List)) {
          if (item is Map) {
            final l = _WanLine.fromMap(Map<String, dynamic>.from(item));
            if (l.iface.isNotEmpty) loadedLines.add(l);
          }
        }
      }

      final baseApps = _buildDefaultApps();
      if (map['appTargets'] is Map) {
        final tg = Map<String, dynamic>.from(map['appTargets'] as Map);
        for (final a in baseApps) {
          if (tg[a.id] != null) a.targetIface = tg[a.id].toString();
        }
      }
      if (map['customApps'] is List) {
        for (final item in (map['customApps'] as List)) {
          if (item is Map) {
            baseApps.add(_AppRule.fromCustomMap(Map<String, dynamic>.from(item)));
          }
        }
      }

      if (mounted) {
        setState(() {
          if (loadedLines.isNotEmpty) _lines = loadedLines;
          _apps = baseApps;
          if (map['cls'] is String) _classifier = map['cls'] as String;
          if (map['maxB'] is int) _maxBuckets = (map['maxB'] as int).clamp(6, 24);
          if (map['chkGw'] is String) _checkGateway = map['chkGw'] as String;
          if (map['autoBk'] is bool) _autoBackupBeforeApply = map['autoBk'] as bool;
          if (map['disOld'] is bool) _disableOldPcc = map['disOld'] as bool;
          if (map['fixFt'] is bool) _fixFastTrackCompat = map['fixFt'] as bool;
          if (map['soft'] is bool) _softApplyNoFlush = map['soft'] as bool;
        });
      }
    } catch (_) {}
  }

  Future<void> _saveConfig() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final payload = {
        'lines': _lines.map((l) => l.toMap()).toList(),
        'appTargets': {for (final a in _apps.where((x) => !x.custom)) a.id: a.targetIface},
        'customApps': _apps.where((x) => x.custom).map((x) => x.toCustomMap()).toList(),
        'cls': _classifier,
        'maxB': _maxBuckets,
        'chkGw': _checkGateway,
        'autoBk': _autoBackupBeforeApply,
        'disOld': _disableOldPcc,
        'fixFt': _fixFastTrackCompat,
        'soft': _softApplyNoFlush,
      };
      await sp.setString(_kMwanCfgKey, jsonEncode(payload));
    } catch (_) {}
  }

  // ---------------------------------------------------------------------------
  // LIVE ROUTER DISCOVERY (INTERFACES, GATEWAYS, CURRENT NOVA RULES, FASTTRACK)
  // ---------------------------------------------------------------------------

  Future<void> _discoverRouter() async {
    setState(() {
      _loading = true;
      _error = '';
    });
    final api = MikroTikClient.instance;
    try {
      final ifRes = await api.command('/interface/print', {'.proplist': 'name,type,running,disabled,rx-byte,tx-byte'});
      if (!ifRes.ok) {
        if (mounted) {
          setState(() {
            _error = 'تعذر الاتصال بالراوتر: ${ifRes.error}';
            _loading = false;
          });
        }
        return;
      }
      final addrRes = await api.command('/ip/address/print', {'.proplist': 'address,interface,disabled'});
      final rtRes = await api.command('/ip/route/print', {'.proplist': 'dst-address,gateway,immediate-gw,disabled'});
      final dhcpCRes = await api.command('/ip/dhcp-client/print', {'.proplist': 'interface,gateway,disabled'});
      final mngRes = await api.command('/ip/firewall/mangle/print', {'.proplist': '.id,comment,disabled'});
      final fltRes = await api.command('/ip/firewall/filter/print', {'.proplist': '.id,action,connection-mark,disabled'});

      if (!mounted) return;

      final ipByIf = <String, String>{};
      if (addrRes.ok) {
        for (final a in addrRes.rows) {
          if (isRouterTrue(a['disabled'])) continue;
          final iface = (a['interface'] ?? '').trim();
          final addr = (a['address'] ?? '').trim();
          if (iface.isNotEmpty && addr.isNotEmpty && !ipByIf.containsKey(iface)) {
            ipByIf[iface] = addr;
          }
        }
      }

      final gwByIf = <String, String>{};
      if (dhcpCRes.ok) {
        for (final d in dhcpCRes.rows) {
          if (isRouterTrue(d['disabled'])) continue;
          final iface = (d['interface'] ?? '').trim();
          final gw = (d['gateway'] ?? '').trim();
          if (iface.isNotEmpty && gw.isNotEmpty) gwByIf[iface] = gw;
        }
      }
      if (rtRes.ok) {
        for (final r in rtRes.rows) {
          if (isRouterTrue(r['disabled'])) continue;
          if ((r['dst-address'] ?? '').trim() != '0.0.0.0/0') continue;
          final gw = (r['gateway'] ?? '').trim();
          final imm = (r['immediate-gw'] ?? '').trim();
          if (imm.contains('%')) {
            final pts = imm.split('%');
            final ipPart = pts.first.trim();
            final ifPart = pts.last.trim();
            if (ifPart.isNotEmpty && ipPart.isNotEmpty && !gwByIf.containsKey(ifPart)) {
              gwByIf[ifPart] = ipPart;
            }
          } else if (gw.contains('%')) {
            final pts = gw.split('%');
            if (pts.last.trim().isNotEmpty && pts.first.trim().isNotEmpty) {
              gwByIf[pts.last.trim()] = pts.first.trim();
            }
          }
        }
      }

      final ports = <_DiscoveredPort>[];
      final runMap = <String, bool>{};
      final snap = <String, (double, double)>{};
      for (final row in ifRes.rows) {
        final name = (row['name'] ?? '').trim();
        final type = (row['type'] ?? '').toLowerCase();
        if (name.isEmpty || name.startsWith('<pppoe-')) continue;
        final isRun = isRouterTrue(row['running']) && !isRouterTrue(row['disabled']);
        runMap[name] = isRun;
        snap[name] = (parseNum(row['rx-byte']), parseNum(row['tx-byte']));
        if (type == 'ether' || type == 'sfp' || type == 'sfp-sfpplus' || type == 'vlan' || type == 'pppoe-out' || type == 'lte') {
          ports.add(_DiscoveredPort(
            name: name,
            type: type,
            running: isRun,
            detectedGw: gwByIf[name] ?? '',
            localIp: ipByIf[name] ?? '',
          ));
        }
      }
      _prevBytes = snap;
      _prevAt = DateTime.now();

      if (_lines.isEmpty) {
        final candidates = ports.where((p) => p.detectedGw.isNotEmpty).toList();
        for (int i = 0; i < candidates.length && i < 4; i++) {
          final p = candidates[i];
          _lines.add(_WanLine(
            iface: p.name,
            alias: 'خط ${i + 1}',
            gateway: p.detectedGw,
            mbps: 100,
            running: p.running,
          ));
        }
      } else {
        for (final l in _lines) {
          l.running = runMap[l.iface] ?? true;
          if (l.gateway.isEmpty && (gwByIf[l.iface] ?? '').isNotEmpty) {
            l.gateway = gwByIf[l.iface]!;
          }
        }
      }

      int novaMng = 0;
      if (mngRes.ok) {
        for (final m in mngRes.rows) {
          if (!isRouterTrue(m['disabled']) && (m['comment'] ?? '').startsWith(_kTagPrefix)) {
            novaMng++;
          }
        }
      }

      bool ftConflict = false;
      if (fltRes.ok) {
        for (final f in fltRes.rows) {
          if (!isRouterTrue(f['disabled']) &&
              (f['action'] ?? '') == 'fasttrack-connection' &&
              (f['connection-mark'] ?? '').trim() != 'no-mark') {
            ftConflict = true;
            break;
          }
        }
      }

      setState(() {
        _routerPorts = ports;
        _novaMangleCount = novaMng;
        _novaActiveOnRouter = novaMng > 0;
        _hasFastTrack = ftConflict;
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = 'حدث خطأ أثناء قراءة منافذ الراوتر: $e';
          _loading = false;
        });
      }
    }
  }

  Future<void> _pollLineTraffic() async {
    if (_lines.isEmpty) return;
    _trafficBusy = true;
    try {
      final r = await MikroTikClient.instance.command(
        '/interface/print',
        {'.proplist': 'name,running,rx-byte,tx-byte'},
        const Duration(seconds: 5),
      );
      if (!mounted || !r.ok) return;
      final now = DateTime.now();
      final dt = _prevAt != null ? (now.difference(_prevAt!).inMilliseconds / 1000.0).clamp(0.5, 10.0) : 1.8;
      final next = <String, (double, double)>{};
      final runMap = <String, bool>{};
      for (final row in r.rows) {
        final n = (row['name'] ?? '').trim();
        if (n.isEmpty || n.startsWith('<pppoe-')) continue;
        next[n] = (parseNum(row['rx-byte']), parseNum(row['tx-byte']));
        runMap[n] = isRouterTrue(row['running']);
      }
      setState(() {
        for (final l in _lines) {
          final p0 = _prevBytes[l.iface];
          final p1 = next[l.iface];
          l.running = runMap[l.iface] ?? l.running;
          if (p0 != null && p1 != null) {
            l.liveDlMbps = (((p1.$1 >= p0.$1 ? p1.$1 - p0.$1 : 0.0) * 8.0) / dt) / 1e6;
            l.liveUlMbps = (((p1.$2 >= p0.$2 ? p1.$2 - p0.$2 : 0.0) * 8.0) / dt) / 1e6;
          }
        }
      });
      _prevBytes = next;
      _prevAt = now;
    } catch (_) {
    } finally {
      _trafficBusy = false;
    }
  }

  // ---------------------------------------------------------------------------
  // ATOMIC ROUTEROS SCRIPT RUNNER & SCRIPT GENERATOR (100% PURE ASCII!)
  // ---------------------------------------------------------------------------

  Future<({bool ok, String error})> _runAtomicScript(String name, String source) async {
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
        'policy': 'read,write,policy,test,sensitive',
        'source': source,
        'comment': '${_kTagPrefix}TMP',
      });
      if (!add.ok) return (ok: false, error: add.error);

      final run = await api.command('/system/script/run', {'number': name}, const Duration(seconds: 30));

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

  String _buildRouterOsScript() {
    final plan = _computeSmartPccPlan(_lines, _maxBuckets);
    final sb = StringBuffer();
    sb.writeln('# NOVA SMART MULTI-WAN PCC & APP ROUTING (RouterOS v7)');
    sb.writeln('# Zero-Downtime Anti-Blackhole Engine');
    sb.writeln();

    // 1. Clean ONLY previous NOVA_MWAN_ objects (leaves all user rules untouched!)
    sb.writeln(':do { /ip firewall mangle remove [find where comment~"^$_kTagPrefix"]; } on-error={};');
    sb.writeln(':do { /ip route remove [find where comment~"^$_kTagPrefix"]; } on-error={};');
    sb.writeln(':do { /ip dns static remove [find where comment~"^$_kTagPrefix"]; } on-error={};');
    sb.writeln(':do { /ip firewall address-list remove [find where comment~"^$_kTagPrefix"]; } on-error={};');
    sb.writeln(':do { /interface list member remove [find where list="NOVA_WAN_LIST"]; } on-error={};');
    sb.writeln(':do { /interface list add name="NOVA_WAN_LIST" comment="${_kTagPrefix}LIST"; } on-error={};');
    sb.writeln();

    // 2. Register selected WAN interfaces in NOVA_WAN_LIST + NAT Masquerade check
    for (final w in _lines) {
      final iface = _cleanAscii(w.iface);
      sb.writeln(':do { /interface list member add list="NOVA_WAN_LIST" interface="$iface" comment="${_kTagPrefix}MEM"; } on-error={};');
      sb.writeln(':if ([:len [/ip firewall nat find where chain="srcnat" action="masquerade" out-interface="$iface" disabled=no]] = 0) do={ /ip firewall nat add chain="srcnat" out-interface="$iface" action="masquerade" comment="${_kTagPrefix}NAT_$iface"; };');
    }
    sb.writeln();

    // 3. Local & Private Subnets Anti-Lockout Bypass (WinBox / PPPoE / Dishes stay 100% reachable!)
    for (final cidr in const ['10.0.0.0/8', '172.16.0.0/12', '192.168.0.0/16', '100.64.0.0/10']) {
      sb.writeln(':do { /ip firewall address-list add list="NOVA_LOCAL_NETS" address=$cidr comment="${_kTagPrefix}LOCAL"; } on-error={};');
    }
    sb.writeln();

    // 4. RouterOS v7 Routing Tables (fib) + Primary & In-Table Failover Routes (ZERO BLACKHOLE!)
    final chkArg = _checkGateway == 'none' ? '' : ' check-gateway=$_checkGateway';
    for (int i = 0; i < _lines.length; i++) {
      final w = _lines[i];
      final iface = _cleanAscii(w.iface);
      final gw = _cleanAscii(w.gateway).isNotEmpty ? _cleanAscii(w.gateway) : iface;
      final tbl = w.routeTable;
      sb.writeln(':do { /routing table add name="$tbl" fib comment="${_kTagPrefix}TBL"; } on-error={};');
      sb.writeln('/ip route add dst-address=0.0.0.0/0 gateway="$gw" routing-table="$tbl" distance=1$chkArg comment="${_kTagPrefix}RT_${w.safeId}_PRI";');
      int fbDist = 10;
      for (int j = 0; j < _lines.length; j++) {
        if (i == j) continue;
        final other = _lines[j];
        final oGw = _cleanAscii(other.gateway).isNotEmpty ? _cleanAscii(other.gateway) : _cleanAscii(other.iface);
        sb.writeln('/ip route add dst-address=0.0.0.0/0 gateway="$oGw" routing-table="$tbl" distance=$fbDist$chkArg comment="${_kTagPrefix}RT_${w.safeId}_FB_$j";');
        fbDist++;
      }
      final mainDist = w.backupOnly ? (20 + i) : (2 + i);
      sb.writeln('/ip route add dst-address=0.0.0.0/0 gateway="$gw" routing-table="main" distance=$mainDist$chkArg comment="${_kTagPrefix}MAIN_${w.safeId}";');
    }
    sb.writeln();

    // 5. Optional: Disable conflicting old PCC mangle rules (reversible on rollback!)
    if (_disableOldPcc) {
      sb.writeln(':do { /ip firewall mangle disable [find where !(comment~"^$_kTagPrefix") and (per-connection-classifier!="" or chain="PCC_NEW")]; } on-error={};');
    }

    // 6. Optional: FastTrack compatibility
    if (_fixFastTrackCompat) {
      sb.writeln(':do { /ip firewall filter set [find where action="fasttrack-connection" disabled=no] connection-mark="no-mark"; } on-error={};');
    }
    sb.writeln();

    // 7. Mangle Pipeline: Local Bypass + Input/Output Sticky + Jump to NOVA_MWAN_PCC
    sb.writeln('/ip firewall mangle add chain="prerouting" dst-address-list="NOVA_LOCAL_NETS" action="accept" comment="${_kTagPrefix}LOCAL_OK";');
    for (final w in _lines) {
      final iface = _cleanAscii(w.iface);
      sb.writeln('/ip firewall mangle add chain="input" in-interface="$iface" connection-mark="no-mark" action="mark-connection" new-connection-mark="${w.connMark}" passthrough=yes comment="${_kTagPrefix}IN_${w.safeId}";');
      sb.writeln('/ip firewall mangle add chain="output" connection-mark="${w.connMark}" action="mark-routing" new-routing-mark="${w.routeTable}" passthrough=no comment="${_kTagPrefix}OUT_${w.safeId}";');
    }

    sb.writeln('/ip firewall mangle add chain="prerouting" in-interface-list="!NOVA_WAN_LIST" connection-mark="no-mark" dst-address-type="!local" dst-address-list="!NOVA_LOCAL_NETS" action="jump" jump-target="NOVA_MWAN_PCC" comment="${_kTagPrefix}JUMP_PCC";');
    sb.writeln();

    // 8. Pinned App-to-WAN Rules (placed ABOVE PCC inside NOVA_MWAN_PCC!)
    final lineByIface = {for (final w in _lines) w.iface: w};
    for (final app in _apps) {
      if (app.targetIface.isEmpty) continue;
      final target = lineByIface[app.targetIface];
      if (target == null) continue;

      final listName = _cleanAscii(app.addrList);
      final cm = target.connMark;
      final idTag = _cleanAscii(app.id).toUpperCase();

      for (final c in app.cidrs) {
        sb.writeln(':do { /ip firewall address-list add list="$listName" address="$c" comment="${_kTagPrefix}APP_$idTag"; } on-error={};');
      }
      for (final d in app.domains) {
        final cd = _cleanAscii(d);
        if (cd.isEmpty) continue;
        sb.writeln(':do { /ip firewall address-list add list="$listName" address="$cd" comment="${_kTagPrefix}APP_$idTag"; } on-error={};');
      }
      for (final fwd in app.dnsRootFwd) {
        final cf = _cleanAscii(fwd);
        if (cf.isEmpty) continue;
        sb.writeln(':do { /ip dns static add name="$cf" type=FWD forward-to=1.1.1.1 match-subdomain=yes address-list="$listName" comment="${_kTagPrefix}DNS_$idTag"; } on-error={};');
      }
      if (app.domains.isNotEmpty || app.cidrs.isNotEmpty) {
        sb.writeln('/ip firewall mangle add chain="NOVA_MWAN_PCC" dst-address-list="$listName" action="mark-connection" new-connection-mark="$cm" passthrough=no comment="${_kTagPrefix}PIN_${idTag}_LIST";');
      }
      if (app.udpPorts.trim().isNotEmpty) {
        final up = _cleanAscii(app.udpPorts);
        sb.writeln('/ip firewall mangle add chain="NOVA_MWAN_PCC" protocol="udp" dst-port="$up" action="mark-connection" new-connection-mark="$cm" passthrough=no comment="${_kTagPrefix}PIN_${idTag}_UDP";');
      }
      if (app.tcpPorts.trim().isNotEmpty) {
        final tp = _cleanAscii(app.tcpPorts);
        sb.writeln('/ip firewall mangle add chain="NOVA_MWAN_PCC" protocol="tcp" dst-port="$tp" action="mark-connection" new-connection-mark="$cm" passthrough=no comment="${_kTagPrefix}PIN_${idTag}_TCP";');
      }
    }
    sb.writeln();

    // 9. Proportional Interleaved PCC Rules (Calculated from Exact Mbps!)
    final totalN = plan.totalBuckets;
    for (int i = 0; i < totalN; i++) {
      final w = plan.interleavedSequence[i];
      sb.writeln('/ip firewall mangle add chain="NOVA_MWAN_PCC" per-connection-classifier="$_classifier:$totalN/$i" action="mark-connection" new-connection-mark="${w.connMark}" passthrough=no comment="${_kTagPrefix}PCC_${i + 1}of${totalN}_${w.safeId}";');
    }
    sb.writeln();

    // 10. Mark-Routing in prerouting for LAN/PPPoE/Hotspot traffic ONLY!
    for (final w in _lines) {
      sb.writeln('/ip firewall mangle add chain="prerouting" in-interface-list="!NOVA_WAN_LIST" connection-mark="${w.connMark}" dst-address-type="!local" dst-address-list="!NOVA_LOCAL_NETS" action="mark-routing" new-routing-mark="${w.routeTable}" passthrough=no comment="${_kTagPrefix}MR_${w.safeId}";');
    }

    // 11. Flush DNS cache so newly pinned app domains resolve immediately into Address-Lists
    sb.writeln(':do { /ip dns cache flush; } on-error={};');

    // 12. Only flush non-critical UDP:443 if user explicitly opted out of Soft Apply
    if (!_softApplyNoFlush) {
      sb.writeln(':do { /ip firewall connection remove [find where protocol="udp" and dst-address~":443\$"]; } on-error={};');
    }

    return sb.toString();
  }

  // ---------------------------------------------------------------------------
  // APPLY, PREVIEW, ROLLBACK, INSTANT BACKUP & GENIUS AUTO-ARCHITECT
  // ---------------------------------------------------------------------------

  Future<void> _instantBackup({String prefix = 'nova_mwan'}) async {
    if (_backupBusy) return;
    _hHeavy();
    setState(() => _backupBusy = true);
    try {
      final now = DateTime.now();
      final stamp =
          '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}_${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}';
      final name = '${prefix}_$stamp';
      var r = await MikroTikClient.instance.command('/system/backup/save', {'name': name, 'dont-encrypt': 'yes'}, const Duration(seconds: 25));
      if (!r.ok) {
        r = await MikroTikClient.instance.command('/system/backup/save', {'name': name}, const Duration(seconds: 25));
      }
      if (!r.ok) throw Exception(r.error);
      _notify('تم حفظ النسخة الاحتياطية $name.backup على الراوتر ✓');
    } catch (e) {
      _notify('فشل حفظ النسخة الاحتياطية: ${e.toString().replaceFirst('Exception: ', '')}', ok: false);
    } finally {
      if (mounted) setState(() => _backupBusy = false);
    }
  }

  Future<void> _applySmartMerge() async {
    if (_applying) return;
    final active = _lines.where((l) => !l.backupOnly && l.mbps > 0).toList();
    if (active.isEmpty) {
      _notify('أضف خطاً نشطاً واحداً على الأقل مع سرعة بالميغا قبل التطبيق', ok: false);
      return;
    }
    _hHeavy();
    await _saveConfig();
    setState(() => _applying = true);

    try {
      if (_autoBackupBeforeApply) {
        final now = DateTime.now();
        final stamp =
            '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}_${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}';
        final backup = await MikroTikClient.instance.command(
          '/system/backup/save',
          {'name': 'nova_pre_mwan_$stamp', 'dont-encrypt': 'yes'},
          const Duration(seconds: 20),
        );
        if (!backup.ok) {
          throw Exception('تعذر إنشاء النسخة الاحتياطية؛ أوقفنا التطبيق لحماية الإعدادات الحالية: ${backup.error}');
        }
      }

      final script = _buildRouterOsScript();
      final res = await _runAtomicScript('NOVA_MWAN_APPLY_TMP', script);
      if (!res.ok) throw Exception(res.error);

      final plan = _computeSmartPccPlan(_lines, _maxBuckets);
      final pinnedCnt = _apps.where((a) => a.targetIface.isNotEmpty && _lines.any((l) => l.iface == a.targetIface)).length;
      final verify = await MikroTikClient.instance.command(
        '/ip/firewall/mangle/print',
        {'.proplist': 'comment,disabled'},
        const Duration(seconds: 12),
      );
      final verifiedRules = verify.ok
          ? verify.rows.where((row) =>
              (row['comment'] ?? '').startsWith(_kTagPrefix) &&
              !isRouterTrue(row['disabled'])).length
          : 0;
      if (!verify.ok || verifiedRules == 0) {
        throw Exception('لم نستطع إثبات وجود قواعد دمج NOVA مفعّلة بعد التنفيذ؛ افحص الراوتر قبل إعادة المحاولة.');
      }
      _notify('تم التحقق من وجود $verifiedRules قاعدة NOVA مفعّلة على الراوتر.');
      await _discoverRouter();
    } catch (e) {
      _notify('فشل التطبيق: ${e.toString().replaceFirst('Exception: ', '')}', ok: false);
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  Future<void> _rollbackNovaMwan() async {
    if (_rollingBack) return;
    final pal = NovaThemeScope.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: pal.cardTop,
        title: Text('إزالة إعدادات NOVA للدمج', style: TextStyle(color: pal.warn, fontWeight: FontWeight.w800)),
        content: const Text('سيتم حذف القواعد التي تحمل تعليق NOVA_MWAN_ فقط وإعادة تفعيل قواعد PCC السابقة إن وُجدت، دون فصل الإنترنت أو المساس ببقية إعداداتك. متأكد؟'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('إلغاء')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: pal.warn, foregroundColor: Colors.black),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('تنفيذ التراجع'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    _hHeavy();
    setState(() => _rollingBack = true);
    try {
      const rollbackSrc = '''
:do { /ip firewall mangle remove [find where comment~"^$_kTagPrefix"]; } on-error={};
:do { /ip route remove [find where comment~"^$_kTagPrefix"]; } on-error={};
:do { /ip dns static remove [find where comment~"^$_kTagPrefix"]; } on-error={};
:do { /ip firewall address-list remove [find where comment~"^$_kTagPrefix"]; } on-error={};
:do { /ip firewall nat remove [find where comment~"^$_kTagPrefix"]; } on-error={};
:do { /routing table remove [find where comment~"^$_kTagPrefix"]; } on-error={};
:do { /interface list member remove [find where list="NOVA_WAN_LIST"]; } on-error={};
:do { /ip firewall mangle enable [find where per-connection-classifier!="" or chain="PCC_NEW"]; } on-error={};
:do { /ip dns cache flush; } on-error={};
''';
      final res = await _runAtomicScript('NOVA_MWAN_ROLLBACK_TMP', rollbackSrc.trim());
      if (!res.ok) throw Exception(res.error);
      _notify('تم التراجع وإزالة قواعد NOVA_MWAN_ وإعادة التوجيه السابق بأمان ✓');
      await _discoverRouter();
    } catch (e) {
      _notify('فشل التراجع: ${e.toString().replaceFirst('Exception: ', '')}', ok: false);
    } finally {
      if (mounted) setState(() => _rollingBack = false);
    }
  }

  Future<void> _probeAllLinesPing() async {
    if (_lines.isEmpty) return;
    _hTap();
    final api = MikroTikClient.instance;
    for (final l in _lines) {
      if (!mounted) break;
      setState(() => l.probing = true);
      try {
        final target = l.gateway.isNotEmpty ? '1.1.1.1' : '8.8.8.8';
        var r = await api.command(
          '/ping',
          {'address': target, 'count': '2', 'interval': '250ms', 'routing-table': l.routeTable},
          const Duration(seconds: 7),
        );
        if (!r.ok && l.gateway.isNotEmpty) {
          r = await api.command('/ping', {'address': l.gateway, 'count': '2', 'interval': '250ms'}, const Duration(seconds: 7));
        }
        final times = <double>[];
        if (r.ok) {
          for (final row in r.rows) {
            if ((row['status'] ?? '').trim().isEmpty && row['time'] != null) {
              final ms = parsePingMs(row['time']);
              if (ms != null) times.add(ms);
            }
          }
        }
        if (mounted) {
          setState(() {
            l.pingMs = times.isEmpty ? null : (times.reduce((a, b) => a + b) / times.length);
            l.probing = false;
          });
        }
      } catch (_) {
        if (mounted) setState(() => l.probing = false);
      }
    }
  }

  Future<void> _runGeniusAutoArchitect() async {
    final active = _lines.where((w) => !w.backupOnly && w.mbps > 0).toList();
    if (active.length < 2) {
      _notify('أضف خطين نشطين على الأقل لتشغيل المهندس التلقائي العبقري', ok: false);
      return;
    }
    _hHeavy();
    setState(() => _autoPiloting = true);
    try {
      await _probeAllLinesPing();
      if (!mounted) return;

      final bySpeed = List<_WanLine>.from(active)..sort((a, b) => b.mbps.compareTo(a.mbps));
      final giantLine = bySpeed.first;

      final others = bySpeed.skip(1).toList();
      others.sort((a, b) => (a.pingMs ?? 999).compareTo(b.pingMs ?? 999));
      final precisionLine = others.first;

      setState(() {
        for (final app in _apps) {
          switch (app.id) {
            case 'youtube':
            case 'downloads':
            case 'social':
              app.targetIface = giantLine.iface;
            case 'whatsapp':
            case 'gaming':
            case 'telegram':
            case 'chatgpt':
            case 'shamcash':
            case 'voip':
              app.targetIface = precisionLine.iface;
          }
        }
      });
      await _saveConfig();
      _notify(
        'المهندس العبقري وزّع التطبيقات: الفيديو والتحميل -> ${giantLine.displayLabel} | الألعاب والواتس وChatGPT وشام كاش -> ${precisionLine.displayLabel} ✓ (اضغط تطبيق للحفظ على الراوتر)',
      );
      setState(() => _tab = 1);
    } finally {
      if (mounted) setState(() => _autoPiloting = false);
    }
  }

  void _openScriptPreview() {
    _hTap();
    final pal = NovaThemeScope.of(context);
    final script = _buildRouterOsScript();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.85),
        padding: EdgeInsets.fromLTRB(16, 12, 16, 20 + MediaQuery.paddingOf(ctx).bottom),
        decoration: BoxDecoration(
          gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [pal.cardTop, pal.cardBot]),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
          border: Border(top: BorderSide(color: pal.g1.withAlpha(0x4D), width: 1.2)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(child: Container(width: 42, height: 4, decoration: BoxDecoration(color: const Color(0x26FFFFFF), borderRadius: BorderRadius.circular(4)))),
            const SizedBox(height: 12),
            Text('معاينة أوامر RouterOS 7 قبل التنفيذ', style: TextStyle(color: pal.g1, fontSize: 16.5, fontWeight: FontWeight.w800)),
            const SizedBox(height: 8),
            Expanded(
              child: Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(color: pal.bg, borderRadius: BorderRadius.circular(14), border: Border.all(color: pal.g1.withAlpha(0x28))),
                child: SingleChildScrollView(
                  child: Directionality(
                    textDirection: TextDirection.ltr,
                    child: SelectableText(script, style: TextStyle(color: pal.g1, fontSize: 10.8, fontFamily: 'monospace', height: 1.45)),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: _Btn(
                    label: 'نسخ السكريبت',
                    icon: Icons.copy_rounded,
                    onTap: () async {
                      await copyToClipboard(script);
                      if (ctx.mounted) showNovaToast(ctx, 'تم نسخ أوامر الدمج كاملة ✓');
                    },
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _Btn(
                    label: 'تطبيق الآن بأمان',
                    icon: Icons.rocket_launch_rounded,
                    primary: true,
                    onTap: () {
                      Navigator.of(ctx).pop();
                      _applySmartMerge();
                    },
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // DIALOGS: ADD / EDIT WAN LINE + ADD CUSTOM APP
  // ---------------------------------------------------------------------------

  Future<void> _openAddOrEditLineDialog({_WanLine? editing}) async {
    _hTap();
    final pal = NovaThemeScope.of(context);
    final usedIfs = _lines.map((e) => e.iface).toSet();
    final availPorts = _routerPorts.where((p) => editing != null ? true : !usedIfs.contains(p.name)).toList();

    String chosenIf = editing?.iface ?? (availPorts.isNotEmpty ? availPorts.first.name : 'ether1');
    final aliasCtrl = TextEditingController(text: editing?.alias ?? '');
    final mbpsCtrl = TextEditingController(text: '${editing?.mbps ?? 100}');
    final gwCtrl = TextEditingController(
      text: editing?.gateway ??
          (availPorts.isNotEmpty
              ? availPorts.firstWhere((p) => p.name == chosenIf, orElse: () => availPorts.first).detectedGw
              : ''),
    );
    bool backupOnly = editing?.backupOnly ?? false;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => Container(
          padding: EdgeInsets.fromLTRB(18, 12, 18, 22 + MediaQuery.of(ctx).viewInsets.bottom + MediaQuery.paddingOf(ctx).bottom),
          decoration: BoxDecoration(
            gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [pal.cardTop, pal.cardBot]),
            borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
            border: Border(top: BorderSide(color: pal.g1.withAlpha(0x4D), width: 1.2)),
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(child: Container(width: 42, height: 4, decoration: BoxDecoration(color: const Color(0x26FFFFFF), borderRadius: BorderRadius.circular(4)))),
                const SizedBox(height: 12),
                Text(editing != null ? 'تعديل خط الدمج (${editing.iface})' : 'إضافة خط جديد للدمج', style: TextStyle(color: pal.g1, fontSize: 17, fontWeight: FontWeight.w800)),
                const SizedBox(height: 10),

                if (editing == null && availPorts.isNotEmpty) ...[
                  Text('اختر المنفذ من الراوتر:', style: TextStyle(color: pal.g2, fontSize: 12, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: availPorts.take(16).map((p) {
                      final on = chosenIf == p.name;
                      final meta = p.localIp.isNotEmpty ? ' (${p.localIp.split('/').first})' : ' [${p.type}]';
                      return InkWell(
                        onTap: () => setS(() {
                          chosenIf = p.name;
                          if (p.detectedGw.isNotEmpty) gwCtrl.text = p.detectedGw;
                        }),
                        borderRadius: BorderRadius.circular(10),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          decoration: BoxDecoration(
                            gradient: on ? pal.gold : null,
                            color: on ? null : pal.pill,
                            borderRadius: BorderRadius.circular(10),
                            border: on ? null : Border.all(color: p.running ? pal.ok.withAlpha(0x66) : pal.g1.withAlpha(0x26)),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(width: 7, height: 7, decoration: BoxDecoration(color: p.running ? pal.ok : pal.muted, shape: BoxShape.circle)),
                              const SizedBox(width: 5),
                              _Ltr('${p.name}$meta', style: TextStyle(color: on ? pal.gDark : pal.text, fontSize: 11.2, fontWeight: FontWeight.w800)),
                            ],
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 10),
                ],

                Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: TextField(
                        controller: aliasCtrl,
                        style: TextStyle(color: pal.text, fontSize: 13.5),
                        decoration: const InputDecoration(labelText: 'اسم الخط (مثال: ستارلينك / تركي)'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 2,
                      child: Directionality(
                        textDirection: TextDirection.ltr,
                        child: TextField(
                          controller: mbpsCtrl,
                          keyboardType: TextInputType.number,
                          style: TextStyle(color: pal.g1, fontSize: 16, fontWeight: FontWeight.w800),
                          decoration: const InputDecoration(labelText: 'السرعة (Mbps)'),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [50, 85, 100, 150, 200, 250, 300, 500].map((m) {
                    return InkWell(
                      onTap: () => setS(() => mbpsCtrl.text = '$m'),
                      borderRadius: BorderRadius.circular(9),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                        decoration: BoxDecoration(color: pal.pill, borderRadius: BorderRadius.circular(9), border: Border.all(color: pal.g1.withAlpha(0x30))),
                        child: _Ltr('${m}M', style: TextStyle(color: pal.g1, fontSize: 11, fontWeight: FontWeight.w700)),
                      ),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 10),
                Directionality(
                  textDirection: TextDirection.ltr,
                  child: TextField(
                    controller: gwCtrl,
                    style: TextStyle(color: pal.text, fontSize: 13.5),
                    decoration: const InputDecoration(
                      labelText: 'البوابة Gateway IP (مثال: 10.24.0.1 — فارغ لـ PPPoE-out)',
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  activeTrackColor: pal.warn,
                  title: Text('خط احتياطي للطوارئ فقط (Failover Backup)', style: TextStyle(color: pal.text, fontSize: 12.5, fontWeight: FontWeight.w700)),
                  subtitle: Text('لا يدخل بالدمج العادي ويعمل تلقائياً عند سقوط الخطوط الرئيسية', style: TextStyle(color: pal.muted, fontSize: 10.5)),
                  value: backupOnly,
                  onChanged: (v) => setS(() => backupOnly = v),
                ),
                const SizedBox(height: 10),
                _Btn(
                  label: editing != null ? 'حفظ تعديل الخط' : 'إضافة الخط للدمج',
                  icon: Icons.check_rounded,
                  primary: true,
                  onTap: () async {
                    final mb = (int.tryParse(mbpsCtrl.text.trim()) ?? 0).clamp(1, 10000);
                    final gw = gwCtrl.text.trim();
                    final al = aliasCtrl.text.trim();
                    setState(() {
                      if (editing != null) {
                        editing.alias = al;
                        editing.mbps = mb;
                        editing.gateway = gw;
                        editing.backupOnly = backupOnly;
                      } else {
                        _lines.removeWhere((x) => x.iface == chosenIf);
                        final matchPort = _routerPorts.where((p) => p.name == chosenIf).toList();
                        _lines.add(_WanLine(
                          iface: chosenIf,
                          alias: al.isNotEmpty ? al : chosenIf,
                          gateway: gw,
                          mbps: mb,
                          backupOnly: backupOnly,
                          running: matchPort.isNotEmpty ? matchPort.first.running : true,
                        ));
                      }
                    });
                    await _saveConfig();
                    if (ctx.mounted) Navigator.of(ctx).pop();
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openAddCustomAppDialog() async {
    _hTap();
    final pal = NovaThemeScope.of(context);
    final nameCtrl = TextEditingController();
    final domCtrl = TextEditingController();
    final udpCtrl = TextEditingController();
    final tcpCtrl = TextEditingController();
    String target = _lines.isNotEmpty ? _lines.first.iface : '';

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => Container(
          padding: EdgeInsets.fromLTRB(18, 12, 18, 22 + MediaQuery.of(ctx).viewInsets.bottom + MediaQuery.paddingOf(ctx).bottom),
          decoration: BoxDecoration(
            gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [pal.cardTop, pal.cardBot]),
            borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
            border: Border(top: BorderSide(color: pal.g1.withAlpha(0x4D), width: 1.2)),
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(child: Container(width: 42, height: 4, decoration: BoxDecoration(color: const Color(0x26FFFFFF), borderRadius: BorderRadius.circular(4)))),
                const SizedBox(height: 12),
                Text('إضافة تطبيق / موقع / لعبة مخصصة', style: TextStyle(color: pal.g1, fontSize: 17, fontWeight: FontWeight.w800)),
                const SizedBox(height: 10),
                TextField(controller: nameCtrl, style: TextStyle(color: pal.text), decoration: const InputDecoration(labelText: 'الاسم (مثال: شاهد / نتفلكس / لعبة خاصة)')),
                const SizedBox(height: 8),
                Directionality(
                  textDirection: TextDirection.ltr,
                  child: TextField(
                    controller: domCtrl,
                    style: TextStyle(color: pal.text, fontSize: 13),
                    decoration: const InputDecoration(labelText: 'النطاقات مفصولة بفاصلة (netflix.com, nflxvideo.net)'),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: Directionality(
                        textDirection: TextDirection.ltr,
                        child: TextField(controller: udpCtrl, style: TextStyle(color: pal.text, fontSize: 12.5), decoration: const InputDecoration(labelText: 'UDP Ports (اختياري)')),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Directionality(
                        textDirection: TextDirection.ltr,
                        child: TextField(controller: tcpCtrl, style: TextStyle(color: pal.text, fontSize: 12.5), decoration: const InputDecoration(labelText: 'TCP Ports (اختياري)')),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text('توجيه على الخط:', style: TextStyle(color: pal.g2, fontSize: 12, fontWeight: FontWeight.w700)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    _wanMiniChoice('دمج تلقائي', target.isEmpty, () => setS(() => target = ''), pal),
                    ..._lines.map((l) => _wanMiniChoice(l.displayLabel, target == l.iface, () => setS(() => target = l.iface), pal)),
                  ],
                ),
                const SizedBox(height: 12),
                _Btn(
                  label: 'إضافة التطبيق لقائمة التوجيه',
                  icon: Icons.add_circle_outline_rounded,
                  primary: true,
                  onTap: () async {
                    final nm = nameCtrl.text.trim();
                    final doms = domCtrl.text
                        .split(RegExp(r'[,\s]+'))
                        .map((e) => e.trim().toLowerCase())
                        .where((e) => e.isNotEmpty)
                        .toList();
                    final up = udpCtrl.text.trim();
                    final tp = tcpCtrl.text.trim();
                    if (nm.isEmpty || (doms.isEmpty && up.isEmpty && tp.isEmpty)) {
                      showNovaToast(ctx, 'أدخل الاسم ونطاقاً أو بورتاً واحداً على الأقل', error: true);
                      return;
                    }
                    setState(() {
                      _apps.add(_AppRule(
                        id: 'c_${DateTime.now().millisecondsSinceEpoch % 100000}',
                        titleAr: nm,
                        subtitleAr: doms.isNotEmpty ? doms.take(3).join(' • ') : 'UDP:$up TCP:$tp',
                        icon: Icons.extension_rounded,
                        domains: doms,
                        dnsRootFwd: doms.take(5).toList(),
                        udpPorts: up,
                        tcpPorts: tp,
                        custom: true,
                        targetIface: target,
                      ));
                    });
                    await _saveConfig();
                    if (ctx.mounted) Navigator.of(ctx).pop();
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _wanMiniChoice(String label, bool on, VoidCallback onTap, NovaPalette pal) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            gradient: on ? pal.gold : null,
            color: on ? null : pal.pill,
            borderRadius: BorderRadius.circular(10),
            border: on ? null : Border.all(color: pal.g1.withAlpha(0x28)),
          ),
          child: Text(label, style: TextStyle(color: on ? pal.gDark : pal.text, fontSize: 11, fontWeight: FontWeight.w700)),
        ),
      );

  // ---------------------------------------------------------------------------
  // BUILD MAIN UI
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final plan = _computeSmartPccPlan(_lines, _maxBuckets);
    final totalMbps = plan.activeLines.fold<int>(0, (s, w) => s + w.mbps);
    final totalLiveDl = _lines.fold<double>(0, (s, w) => s + w.liveDlMbps);
    final pinnedAppsCount = _apps.where((a) => a.targetIface.isNotEmpty && _lines.any((l) => l.iface == a.targetIface)).length;

    return Scaffold(
      backgroundColor: pal.bg,
      body: NovaBackdrop(
        child: SafeArea(
          child: Column(
            children: [
              // 1. SLEEK ZERO-BLUR TOP BAR
              Container(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                decoration: BoxDecoration(
                  color: pal.bg.withAlpha(0xEA),
                  border: Border(bottom: BorderSide(color: pal.g2.withAlpha(0x2E), width: 1)),
                ),
                child: Row(
                  children: [
                    _TopIcon(icon: Icons.arrow_back_ios_new_rounded, onTap: () => Navigator.of(context).pop()),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  'إدارة دمج الإنترنت',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(color: pal.text, fontSize: 15.8, fontWeight: FontWeight.w800),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 1.5),
                                decoration: BoxDecoration(
                                  color: (_novaActiveOnRouter ? pal.ok : pal.g1).withAlpha(0x24),
                                  borderRadius: BorderRadius.circular(99),
                                ),
                                child: Text(
                                  _novaActiveOnRouter ? 'مفعّل' : 'غير مطبّق',
                                  style: TextStyle(color: _novaActiveOnRouter ? pal.ok : pal.g1, fontSize: 9.5, fontWeight: FontWeight.w800),
                                ),
                              ),
                            ],
                          ),
                          Text(
                            '${plan.activeLines.length} خط نشط ($totalMbps Mbps) • سحب حي ${totalLiveDl.toStringAsFixed(1)}M • $pinnedAppsCount تطبيق موجّه',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: pal.muted, fontSize: 10.8),
                          ),
                        ],
                      ),
                    ),
                    _TopIcon(
                      icon: Icons.backup_rounded,
                      gold: true,
                      loading: _backupBusy,
                      onTap: _backupBusy ? null : () => _instantBackup(),
                    ),
                    const SizedBox(width: 6),
                    _TopIcon(
                      icon: Icons.refresh_rounded,
                      onTap: _loading ? null : _discoverRouter,
                    ),
                  ],
                ),
              ),

              // 2. 3-TAB COMMAND DOCK
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
                child: Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: pal.input,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: pal.g1.withAlpha(0x24)),
                  ),
                  child: Row(
                    children: [
                      _tabChip(0, 'دمج الخطوط', Icons.call_merge_rounded, pal),
                      _tabChip(1, 'التطبيقات ($pinnedAppsCount)', Icons.apps_rounded, pal),
                      _tabChip(2, 'المراقبة والحماية', Icons.auto_awesome_rounded, pal),
                    ],
                  ),
                ),
              ),

              if (_error.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
                  child: _banner(_error, pal.err),
                ),
              if (_statusMsg.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
                  child: _banner(_statusMsg, _statusOk ? pal.ok : pal.err),
                ),

              // 3. ACTIVE TAB VIEW
              Expanded(
                child: _loading
                    ? Center(child: CircularProgressIndicator(color: pal.g1))
                    : (_tab == 0
                        ? _buildMergerTab(pal, plan, totalMbps)
                        : (_tab == 1 ? _buildAppsTab(pal) : _buildGeniusSafetyTab(pal, plan))),
              ),

              // 4. STICKY ZERO-DOWNTIME APPLY BAR
              Container(
                padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
                decoration: BoxDecoration(
                  color: pal.bg.withAlpha(0xF2),
                  border: Border(top: BorderSide(color: pal.g1.withAlpha(0x26), width: 1)),
                ),
                child: Row(
                  children: [
                    _TopIcon(
                      icon: Icons.code_rounded,
                      onTap: _lines.isEmpty ? null : _openScriptPreview,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _Btn(
                        label: _applying
                            ? 'جارٍ تطبيق الإعدادات…'
                            : 'تطبيق الإعدادات على الراوتر',
                        icon: Icons.rocket_launch_rounded,
                        primary: true,
                        loading: _applying,
                        onTap: _lines.isEmpty ? null : _applySmartMerge,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // TAB 0: SMART BANDWIDTH-PROPORTIONAL PCC MERGER
  // ---------------------------------------------------------------------------

  Widget _buildMergerTab(NovaPalette pal, _PccPlan plan, int totalMbps) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(14, 2, 14, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Live Proportional Split HUD
          NovaProCard(
            radius: 22,
            goldTint: true,
            padding: const EdgeInsets.all(13),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'خريطة التقسيم الرياضي التلقائي',
                        style: TextStyle(color: pal.g1, fontSize: 14, fontWeight: FontWeight.w800),
                      ),
                    ),
                    if (plan.activeLines.length >= 2)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(color: pal.okBg, borderRadius: BorderRadius.circular(99)),
                        child: _Ltr(
                          'دقة ${plan.accuracyPct.toStringAsFixed(1)}% • ${plan.totalBuckets} قواعد',
                          style: TextStyle(color: pal.ok, fontSize: 10.5, fontWeight: FontWeight.w800),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                if (plan.activeLines.isEmpty)
                  Text('اضغط «+ إضافة خط للدمج» وحدد سرعة كل خط بالميغا ليقوم المحرك بتقسيمها تلقائياً.', style: TextStyle(color: pal.muted, fontSize: 12))
                else ...[
                  ClipRRect(
                    borderRadius: BorderRadius.circular(99),
                    child: SizedBox(
                      height: 12,
                      child: Row(
                        children: List.generate(plan.activeLines.length, (i) {
                          final col = _kLineColors[i % _kLineColors.length];
                          final b = plan.buckets[i];
                          return Expanded(
                            flex: math.max(1, b),
                            child: Container(
                              margin: EdgeInsets.only(left: i == plan.activeLines.length - 1 ? 0 : 2),
                              color: col,
                            ),
                          );
                        }),
                      ),
                    ),
                  ),
                  const SizedBox(height: 9),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: List.generate(plan.activeLines.length, (i) {
                      final w = plan.activeLines[i];
                      final b = plan.buckets[i];
                      final pct = plan.totalBuckets > 0 ? ((b / plan.totalBuckets) * 100).round() : 100;
                      final col = _kLineColors[i % _kLineColors.length];
                      return Container(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                        decoration: BoxDecoration(color: pal.pill, borderRadius: BorderRadius.circular(10), border: Border.all(color: col.withAlpha(0x66))),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(width: 8, height: 8, decoration: BoxDecoration(color: col, shape: BoxShape.circle)),
                            const SizedBox(width: 5),
                            Text(
                              '${w.displayLabel}: ${w.mbps}M ⬅ $b/${plan.totalBuckets} ($pct%)',
                              style: TextStyle(color: pal.text, fontSize: 11, fontWeight: FontWeight.w700),
                            ),
                          ],
                        ),
                      );
                    }),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'إجمالي سعة الدمج: $totalMbps Mbps • الترتيب المتداخل: ${plan.interleavedSequence.map((e) => e.iface).join(' ← ')}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: pal.muted, fontSize: 10.5),
                  ),
                ],
              ],
            ),
          ),

          const SizedBox(height: 12),

          Row(
            children: [
              Expanded(
                flex: 3,
                child: _Btn(
                  label: '+ إضافة خط للدمج',
                  icon: Icons.add_link_rounded,
                  primary: true,
                  onTap: () => _openAddOrEditLineDialog(),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 2,
                child: _Btn(
                  label: 'اختبار اتصال الخطوط',
                  icon: Icons.network_ping_rounded,
                  onTap: _lines.isEmpty ? null : _probeAllLinesPing,
                ),
              ),
            ],
          ),

          const SizedBox(height: 12),

          ...List.generate(_lines.length, (i) {
            final l = _lines[i];
            final col = l.backupOnly ? pal.warn : _kLineColors[i % _kLineColors.length];
            final util = l.mbps > 0 ? (l.liveDlMbps / l.mbps).clamp(0.0, 1.0) : 0.0;
            final activeIdx = plan.activeLines.indexOf(l);
            final shareStr = l.backupOnly
                ? 'احتياط Failover'
                : (activeIdx >= 0 ? 'حصة ${plan.buckets[activeIdx]}/${plan.totalBuckets}' : 'نشط');

            return Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: NovaProCard(
                radius: 20,
                accentStripe: col,
                padding: const EdgeInsets.all(12),
                onTap: () => _openAddOrEditLineDialog(editing: l),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 38,
                          height: 38,
                          decoration: BoxDecoration(color: col.withAlpha(0x22), borderRadius: BorderRadius.circular(12), border: Border.all(color: col.withAlpha(0x66))),
                          child: Icon(l.backupOnly ? Icons.shield_outlined : Icons.settings_input_hdmi_rounded, color: col, size: 20),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Container(width: 7, height: 7, decoration: BoxDecoration(color: l.running ? pal.ok : pal.err, shape: BoxShape.circle)),
                                  const SizedBox(width: 5),
                                  Flexible(
                                    child: Text(l.displayLabel, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 14, fontWeight: FontWeight.w800)),
                                  ),
                                ],
                              ),
                              _Ltr(
                                'GW: ${l.gateway.isNotEmpty ? l.gateway : 'Auto/PPPoE'} • $shareStr${l.pingMs != null ? ' • ${l.pingMs!.toStringAsFixed(0)}ms' : ''}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: pal.muted, fontSize: 11),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          icon: Icon(Icons.delete_outline_rounded, color: pal.err, size: 20),
                          onPressed: () async {
                            _hTap();
                            setState(() {
                              _lines.removeAt(i);
                              for (final a in _apps) {
                                if (a.targetIface == l.iface) a.targetIface = '';
                              }
                            });
                            await _saveConfig();
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 9),

                    Row(
                      children: [
                        _stepBtn('-10', () async {
                          _hTap();
                          setState(() => l.mbps = (l.mbps - 10).clamp(5, 10000));
                          await _saveConfig();
                        }, pal),
                        const SizedBox(width: 6),
                        InkWell(
                          onTap: () => _openAddOrEditLineDialog(editing: l),
                          borderRadius: BorderRadius.circular(10),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                            decoration: BoxDecoration(color: col.withAlpha(0x22), borderRadius: BorderRadius.circular(10), border: Border.all(color: col.withAlpha(0x66))),
                            child: _Ltr('${l.mbps} Mbps', style: TextStyle(color: col, fontSize: 13.5, fontWeight: FontWeight.w900)),
                          ),
                        ),
                        const SizedBox(width: 6),
                        _stepBtn('+10', () async {
                          _hTap();
                          setState(() => l.mbps = (l.mbps + 10).clamp(5, 10000));
                          await _saveConfig();
                        }, pal),
                        const Spacer(),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            _Ltr('↓ ${l.liveDlMbps.toStringAsFixed(1)}M  ↑ ${l.liveUlMbps.toStringAsFixed(1)}M', style: TextStyle(color: pal.text, fontSize: 11.5, fontWeight: FontWeight.w700)),
                            Text('تشبّع ${(util * 100).round()}%', style: TextStyle(color: util > 0.85 ? pal.err : pal.muted, fontSize: 10)),
                          ],
                        ),
                      ],
                    ),
                    const SizedBox(height: 7),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(99),
                      child: LinearProgressIndicator(
                        value: util,
                        minHeight: 5,
                        backgroundColor: const Color(0x18FFFFFF),
                        color: util > 0.85 ? pal.err : col,
                      ),
                    ),
                  ],
                ),
              ),
            );
          }),

          const SizedBox(height: 6),

          NovaProCard(
            radius: 20,
            padding: const EdgeInsets.all(13),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('خيارات الدمج المتقدمة', style: TextStyle(color: pal.g1, fontSize: 13.5, fontWeight: FontWeight.w800)),
                const SizedBox(height: 9),
                Text('مصنّف PCC (التوازن مقابل أقصى سرعة):', style: TextStyle(color: pal.muted, fontSize: 11.5)),
                const SizedBox(height: 6),
                Row(
                  children: [
                    _optChip('متوازن (موصى به)', _classifier == 'both-addresses', () {
                      setState(() => _classifier = 'both-addresses');
                      _saveConfig();
                    }, pal),
                    const SizedBox(width: 6),
                    _optChip('أقصى سحب', _classifier == 'both-addresses-and-ports', () {
                      setState(() => _classifier = 'both-addresses-and-ports');
                      _saveConfig();
                    }, pal),
                    const SizedBox(width: 6),
                    _optChip('ثبات IP', _classifier == 'src-address', () {
                      setState(() => _classifier = 'src-address');
                      _saveConfig();
                    }, pal),
                  ],
                ),
                const SizedBox(height: 10),
                Text('دقة تقسيم النسب (عدد قواعد PCC الأقصى):', style: TextStyle(color: pal.muted, fontSize: 11.5)),
                const SizedBox(height: 6),
                Row(
                  children: [
                    _optChip('خفيف (10)', _maxBuckets == 10, () {
                      setState(() => _maxBuckets = 10);
                      _saveConfig();
                    }, pal),
                    const SizedBox(width: 6),
                    _optChip('متوازن (16)', _maxBuckets == 16, () {
                      setState(() => _maxBuckets = 16);
                      _saveConfig();
                    }, pal),
                    const SizedBox(width: 6),
                    _optChip('دقيق (24)', _maxBuckets == 24, () {
                      setState(() => _maxBuckets = 24);
                      _saveConfig();
                    }, pal),
                  ],
                ),
                const SizedBox(height: 10),
                Text('طريقة فحص سقوط الخط (Check-Gateway):', style: TextStyle(color: pal.muted, fontSize: 11.5)),
                const SizedBox(height: 6),
                Row(
                  children: [
                    _optChip('ARP (آمن للتركي)', _checkGateway == 'arp', () {
                      setState(() => _checkGateway = 'arp');
                      _saveConfig();
                    }, pal),
                    const SizedBox(width: 6),
                    _optChip('Ping', _checkGateway == 'ping', () {
                      setState(() => _checkGateway = 'ping');
                      _saveConfig();
                    }, pal),
                    const SizedBox(width: 6),
                    _optChip('بدون فحص', _checkGateway == 'none', () {
                      setState(() => _checkGateway = 'none');
                      _saveConfig();
                    }, pal),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // TAB 1: SMART APP-TO-WAN ROUTER
  // ---------------------------------------------------------------------------

  Widget _buildAppsTab(NovaPalette pal) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(14, 2, 14, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                flex: 3,
                child: _Btn(
                  label: 'اقتراح توزيع التطبيقات',
                  icon: Icons.auto_awesome_rounded,
                  primary: true,
                  loading: _autoPiloting,
                  onTap: _lines.length < 2 ? null : _runGeniusAutoArchitect,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 2,
                child: _Btn(
                  label: '+ تطبيق مخصص',
                  icon: Icons.add_rounded,
                  onTap: _openAddCustomAppDialog,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (_lines.isEmpty)
            NovaProCard(
              radius: 18,
              padding: const EdgeInsets.all(14),
              child: Text('أضف خطوطك أولاً من تبويب «دمج الخطوط» ثم اختر هنا أي تطبيق يذهب على أي خط.', style: TextStyle(color: pal.muted, fontSize: 12.5)),
            ),
          ..._apps.map((app) {
            final assignedIdx = _lines.indexWhere((l) => l.iface == app.targetIface);
            final isPinned = assignedIdx >= 0;
            final col = isPinned ? _kLineColors[assignedIdx % _kLineColors.length] : pal.muted;

            return Padding(
              padding: const EdgeInsets.only(bottom: 9),
              child: NovaProCard(
                radius: 20,
                goldTint: isPinned,
                accentStripe: isPinned ? col : null,
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 38,
                          height: 38,
                          decoration: BoxDecoration(color: col.withAlpha(0x22), borderRadius: BorderRadius.circular(12), border: Border.all(color: col.withAlpha(0x55))),
                          child: Icon(app.icon, color: isPinned ? col : pal.g1, size: 20),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Flexible(
                                    child: Text(app.titleAr, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 13.8, fontWeight: FontWeight.w800)),
                                  ),
                                  if (app.stickySrc) ...[
                                    const SizedBox(width: 6),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                                      decoration: BoxDecoration(color: pal.okBg, borderRadius: BorderRadius.circular(99)),
                                      child: Text('Sticky', style: TextStyle(color: pal.ok, fontSize: 9.5, fontWeight: FontWeight.w800)),
                                    ),
                                  ],
                                ],
                              ),
                              const SizedBox(height: 2),
                              Text(app.subtitleAr, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.muted, fontSize: 11)),
                            ],
                          ),
                        ),
                        if (app.custom)
                          IconButton(
                            icon: Icon(Icons.delete_outline_rounded, color: pal.err, size: 19),
                            onPressed: () async {
                              setState(() => _apps.remove(app));
                              await _saveConfig();
                            },
                          ),
                      ],
                    ),
                    const SizedBox(height: 9),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          _appTargetPill('تلقائي (دمج)', !isPinned, pal.muted, () async {
                            _hTap();
                            setState(() => app.targetIface = '');
                            await _saveConfig();
                          }, pal),
                          ...List.generate(_lines.length, (idx) {
                            final l = _lines[idx];
                            final on = app.targetIface == l.iface;
                            final c = _kLineColors[idx % _kLineColors.length];
                            return _appTargetPill(
                              '${l.displayLabel} (${l.mbps}M)',
                              on,
                              c,
                              () async {
                                _hTap();
                                setState(() => app.targetIface = l.iface);
                                await _saveConfig();
                              },
                              pal,
                            );
                          }),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          }),
        ],
      ),
    );
  }

  Widget _appTargetPill(String label, bool on, Color col, VoidCallback onTap, NovaPalette pal) => Padding(
        padding: const EdgeInsets.only(left: 6),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(99),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5.5),
            decoration: BoxDecoration(
              color: on ? col.withAlpha(0x32) : pal.pill,
              borderRadius: BorderRadius.circular(99),
              border: Border.all(color: on ? col : pal.g1.withAlpha(0x24), width: on ? 1.3 : 1),
            ),
            child: Text(label, style: TextStyle(color: on ? col : pal.muted, fontSize: 11, fontWeight: on ? FontWeight.w800 : FontWeight.w600)),
          ),
        ),
      );

  // ---------------------------------------------------------------------------
  // TAB 2: GENIUS AUTO-PILOT & ZERO-DOWNTIME SAFETY LAB
  // ---------------------------------------------------------------------------

  Widget _buildGeniusSafetyTab(NovaPalette pal, _PccPlan plan) {
    final totalLive = _lines.fold<double>(0, (s, w) => s + w.liveDlMbps);
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(14, 2, 14, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          NovaProCard(
            radius: 22,
            goldTint: true,
            padding: const EdgeInsets.all(13),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('مقارنة توزيع السعة مع الاستخدام الفعلي', style: TextStyle(color: pal.g1, fontSize: 14, fontWeight: FontWeight.w800)),
                const SizedBox(height: 8),
                if (plan.activeLines.isEmpty)
                  Text('لا توجد خطوط نشطة للقياس.', style: TextStyle(color: pal.muted, fontSize: 12))
                else
                  ...List.generate(plan.activeLines.length, (i) {
                    final w = plan.activeLines[i];
                    final col = _kLineColors[i % _kLineColors.length];
                    final targetPct = plan.totalBuckets > 0 ? ((plan.buckets[i] / plan.totalBuckets) * 100).round() : 100;
                    final actualPct = totalLive > 0.2 ? ((w.liveDlMbps / totalLive) * 100).round() : 0;
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Row(
                        children: [
                          Container(width: 9, height: 9, decoration: BoxDecoration(color: col, shape: BoxShape.circle)),
                          const SizedBox(width: 7),
                          Expanded(child: Text(w.displayLabel, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 12.5, fontWeight: FontWeight.w700))),
                          _Ltr('مطلوب $targetPct%  |  فعلي $actualPct% (${w.liveDlMbps.toStringAsFixed(1)}M)', style: TextStyle(color: col, fontSize: 11, fontWeight: FontWeight.w800)),
                        ],
                      ),
                    );
                  }),
                const SizedBox(height: 6),
                _Btn(
                  label: 'اقتراح توزيع التطبيقات حسب السعة والبنغ',
                  icon: Icons.psychology_rounded,
                  primary: true,
                  loading: _autoPiloting,
                  onTap: _lines.length < 2 ? null : _runGeniusAutoArchitect,
                ),
              ],
            ),
          ),

          const SizedBox(height: 12),

          NovaProCard(
            radius: 22,
            accentStripe: pal.ok,
            padding: const EdgeInsets.all(13),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('درع الأمان ومنع انقطاع الإنترنت', style: TextStyle(color: pal.ok, fontSize: 14, fontWeight: FontWeight.w800)),
                const SizedBox(height: 6),
                if (_hasFastTrack)
                  Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.all(9),
                    decoration: BoxDecoration(color: pal.warnBg, borderRadius: BorderRadius.circular(12)),
                    child: Text('تم رصد قاعدة FastTrack قد تتجاوز الدمج — خيار التوافق أدناه يحلها تلقائياً دون تعطيل تسريع التصفح.', style: TextStyle(color: pal.warn, fontSize: 11, fontWeight: FontWeight.w700)),
                  ),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  activeTrackColor: pal.ok,
                  title: Text('تطبيق تدريجي دون مسح جلسات TCP', style: TextStyle(color: pal.text, fontSize: 12.5, fontWeight: FontWeight.w700)),
                  subtitle: Text('لا ينفّذ مسحاً متعمداً لجلسات TCP؛ قد تتأثر الاتصالات بحسب القواعد الحالية ومساراتها.', style: TextStyle(color: pal.muted, fontSize: 10.5)),
                  value: _softApplyNoFlush,
                  onChanged: (v) {
                    setState(() => _softApplyNoFlush = v);
                    _saveConfig();
                  },
                ),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  activeTrackColor: pal.g2,
                  title: Text('نسخة احتياطية تلقائية قبل كل تطبيق', style: TextStyle(color: pal.text, fontSize: 12.5, fontWeight: FontWeight.w700)),
                  subtitle: Text('يحفظ ملف nova_pre_mwan_*.backup تلقائياً قبل لمس الراوتر', style: TextStyle(color: pal.muted, fontSize: 10.5)),
                  value: _autoBackupBeforeApply,
                  onChanged: (v) {
                    setState(() => _autoBackupBeforeApply = v);
                    _saveConfig();
                  },
                ),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  activeTrackColor: pal.g2,
                  title: Text('تعطيل قواعد PCC القديمة تلقائياً (دون حذفها)', style: TextStyle(color: pal.text, fontSize: 12.5, fontWeight: FontWeight.w700)),
                  subtitle: Text('يمنع تضارب الدمج ويمكن إعادتها بضغطة تراجع', style: TextStyle(color: pal.muted, fontSize: 10.5)),
                  value: _disableOldPcc,
                  onChanged: (v) {
                    setState(() => _disableOldPcc = v);
                    _saveConfig();
                  },
                ),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  activeTrackColor: pal.g2,
                  title: Text('توافق FastTrack مع الدمج (connection-mark=no-mark)', style: TextStyle(color: pal.text, fontSize: 12.5, fontWeight: FontWeight.w700)),
                  subtitle: Text('يضمن عدم هروب الترافيك المدمج من قواعد PCC والتطبيقات', style: TextStyle(color: pal.muted, fontSize: 10.5)),
                  value: _fixFastTrackCompat,
                  onChanged: (v) {
                    setState(() => _fixFastTrackCompat = v);
                    _saveConfig();
                  },
                ),
              ],
            ),
          ),

          const SizedBox(height: 12),

          NovaProCard(
            radius: 22,
            accentStripe: pal.warn,
            padding: const EdgeInsets.all(13),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  _novaActiveOnRouter ? 'قواعد Nova النشطة على الراوتر: $_novaMangleCount قاعدة Mangle' : 'لا توجد قواعد NOVA_MWAN_ مفعّلة حالياً على الراوتر',
                  style: TextStyle(color: pal.text, fontSize: 12.5, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: _Btn(
                        label: 'معاينة الأوامر',
                        icon: Icons.code_rounded,
                        onTap: _lines.isEmpty ? null : _openScriptPreview,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _Btn(
                        label: 'إزالة إعدادات NOVA',
                        icon: Icons.undo_rounded,
                        danger: true,
                        loading: _rollingBack,
                        onTap: _rollbackNovaMwan,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // MICRO HELPERS
  // ---------------------------------------------------------------------------

  Widget _tabChip(int idx, String label, IconData icon, NovaPalette pal) {
    final on = _tab == idx;
    return Expanded(
      child: InkWell(
        onTap: () {
          _hTap();
          setState(() => _tab = idx);
        },
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 7.5),
          decoration: BoxDecoration(gradient: on ? pal.gold : null, borderRadius: BorderRadius.circular(12)),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 15, color: on ? pal.gDark : pal.muted),
              const SizedBox(width: 4),
              Flexible(
                child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: on ? pal.gDark : pal.muted, fontSize: 11, fontWeight: FontWeight.w800)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _stepBtn(String label, VoidCallback onTap, NovaPalette pal) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(9),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
          decoration: BoxDecoration(color: pal.pill, borderRadius: BorderRadius.circular(9), border: Border.all(color: pal.g1.withAlpha(0x30))),
          child: _Ltr(label, style: TextStyle(color: pal.text, fontSize: 11.5, fontWeight: FontWeight.w800)),
        ),
      );

  Widget _optChip(String label, bool on, VoidCallback onTap, NovaPalette pal) => Expanded(
        child: InkWell(
          onTap: () {
            _hTap();
            onTap();
          },
          borderRadius: BorderRadius.circular(10),
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 4),
            decoration: BoxDecoration(
              gradient: on ? pal.gold : null,
              color: on ? null : pal.pill,
              borderRadius: BorderRadius.circular(10),
              border: on ? null : Border.all(color: pal.g1.withAlpha(0x28)),
            ),
            child: Center(
              child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: on ? pal.gDark : pal.muted, fontSize: 10.8, fontWeight: FontWeight.w800)),
            ),
          ),
        ),
      );

  Widget _banner(String txt, Color col) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
        decoration: BoxDecoration(color: col.withAlpha(0x22), borderRadius: BorderRadius.circular(13), border: Border.all(color: col.withAlpha(0x55))),
        child: Text(txt, style: TextStyle(color: col, fontSize: 11.5, fontWeight: FontWeight.w700)),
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

class _TopIcon extends StatelessWidget {
  final IconData icon;
  final bool gold;
  final bool loading;
  final VoidCallback? onTap;
  const _TopIcon({required this.icon, this.gold = false, this.loading = false, this.onTap});

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    return Opacity(
      opacity: (onTap == null && !loading) ? 0.45 : 1.0,
      child: InkWell(
        onTap: loading || onTap == null
            ? null
            : () {
                _hTap();
                onTap!();
              },
        borderRadius: BorderRadius.circular(13),
        child: Container(
          width: 39,
          height: 39,
          decoration: BoxDecoration(
            gradient: gold ? pal.gold : pal.cardBg,
            borderRadius: BorderRadius.circular(13),
            border: gold ? null : Border.all(color: pal.g1.withAlpha(0x32)),
          ),
          child: Center(
            child: loading
                ? SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: gold ? pal.gDark : pal.g1))
                : Icon(icon, size: 19, color: gold ? pal.gDark : pal.g1),
          ),
        ),
      ),
    );
  }
}

class _Btn extends StatelessWidget {
  final String label;
  final IconData? icon;
  final bool primary;
  final bool danger;
  final bool loading;
  final VoidCallback? onTap;

  const _Btn({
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
