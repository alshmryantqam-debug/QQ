import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import '../../core/mikrotik/mikrotik_client.dart';
import '../../core/storage/nova_db.dart';
import '../../core/storage/router_store.dart';
import '../../core/theme/nova_theme.dart';
import '../../core/theme/nova_theme_pro.dart';
import '../../core/utils/router_parsers.dart';

/// ============================================================================
/// NOVA HOTSPOT COMMAND STUDIO PRO — TURBO 60/120FPS EDITION · V2 DEPTH
/// File: lib/features/hotspot/hotspot_screen.dart
///
/// Zero-lag architecture for hundreds/thousands of MikroTik Hotspot vouchers:
///  • Pre-compiled RegExp constants + 100% pre-computed card telemetry & search keys
///  • Cached KPI counts, batch counts & filtered list + 120ms debounced search
///  • Single active-tab rendering (only builds the visible tab on every frame)
///  • Tight RouterOS `.proplist` + two-stage lazy loading (instant screen open)
///  • 2.5s live polling active ONLY on the Live Active tab (zero background jank)
///  • Zero-overdraw RepaintBoundary ticket cards & blur-free sleek obsidian header
/// ============================================================================

enum _CardState { active, fresh, inUse, spent, disabled }

final RegExp _reDurW = RegExp(r'(\d+)w');
final RegExp _reDurD = RegExp(r'(\d+)d');
final RegExp _reDurH = RegExp(r'(\d+)h');
final RegExp _reDurM = RegExp(r'(\d+)m(?!s)');
final RegExp _reDurS = RegExp(r'(\d+)s');
final RegExp _reDurColon = RegExp(r'^(\d+):(\d+):(\d+)$');
final RegExp _reBatchTag = RegExp(r'NOVA_B:([^|]+)');
final RegExp _rePriceTag = RegExp(r'P:(\d+(?:\.\d+)?)');

class _HsUser {
  final String id;
  final String name;
  final String password;
  final String profile;
  final String mac;
  final String limitUptime;
  final double limitBytes;
  final bool disabled;
  final String batchTag;
  final double cardPrice;

  // Pre-computed zero-lag fields (computed ONCE at load, never in build/scroll)
  final double? dataRatio;
  final double? timeRatio;
  final _CardState state;
  final String searchKey;
  final String subtitleText;
  final String dataBarLabel;
  final String timeBarLabel;
  final String usageFallbackLabel;

  _HsUser._({
    required this.id,
    required this.name,
    required this.password,
    required this.profile,
    required this.mac,
    required this.limitUptime,
    required this.limitBytes,
    required this.disabled,
    required this.batchTag,
    required this.cardPrice,
    required this.dataRatio,
    required this.timeRatio,
    required this.state,
    required this.searchKey,
    required this.subtitleText,
    required this.dataBarLabel,
    required this.timeBarLabel,
    required this.usageFallbackLabel,
  });

  factory _HsUser({
    required String id,
    required String name,
    required String password,
    required String profile,
    required String comment,
    required String mac,
    required String uptime,
    required String limitUptime,
    required double bytesIn,
    required double bytesOut,
    required double limitBytes,
    required bool disabled,
    required bool online,
    required String activeIp,
    required String batchTag,
    required double cardPrice,
  }) {
    final used = bytesIn + bytesOut;
    final upSec = _parseRouterDurationSec(uptime);
    final limSec = _parseRouterDurationSec(limitUptime);
    final dRatio = limitBytes > 0 ? (used / limitBytes).clamp(0.0, 1.0) : null;
    final tRatio = limSec > 0 ? (upSec / limSec).clamp(0.0, 1.0) : null;

    final spent = (limitBytes > 0 && used >= limitBytes * 0.995) || (limSec > 0 && upSec >= limSec);
    final fresh = !online && !disabled && !spent && upSec == 0 && used < 1024;

    final _CardState st;
    if (disabled) {
      st = _CardState.disabled;
    } else if (online) {
      st = _CardState.active;
    } else if (spent) {
      st = _CardState.spent;
    } else if (fresh) {
      st = _CardState.fresh;
    } else {
      st = _CardState.inUse;
    }

    final priceStr = cardPrice > 0 ? ' • ${cardPrice % 1 == 0 ? cardPrice.toInt() : cardPrice}\$' : '';
    final sub = '$profile${batchTag.isNotEmpty ? ' • $batchTag' : ''}$priceStr';
    final usedStr = fmtBytes(used);
    final upStr = _fmtDurAr(upSec);

    return _HsUser._(
      id: id,
      name: name,
      password: password,
      profile: profile,
      mac: mac,
      limitUptime: limitUptime,
      limitBytes: limitBytes,
      disabled: disabled,
      batchTag: batchTag,
      cardPrice: cardPrice,
      dataRatio: dRatio,
      timeRatio: tRatio,
      state: st,
      searchKey: '$name $password $profile $comment $mac $activeIp'.toLowerCase(),
      subtitleText: sub,
      dataBarLabel: dRatio != null ? '$usedStr / ${fmtBytes(limitBytes)}' : '',
      timeBarLabel: tRatio != null ? '$upStr / ${_fmtDurAr(limSec)}' : '',
      usageFallbackLabel: (used > 0 || upSec > 0)
          ? 'مستهلك: $usedStr • مدة: $upStr${online && activeIp.isNotEmpty ? ' • $activeIp' : ''}'
          : '',
    );
  }
}

class _HsActive {
  final String id;
  final String user;
  final String address;
  final String mac;
  final String vendor;
  final String uptimeLabel;
  final String timeLeft;
  final double dlMbps;
  final double ulMbps;
  final String totalBytesLabel;

  _HsActive({
    required this.id,
    required this.user,
    required this.address,
    required this.mac,
    required String uptime,
    required this.timeLeft,
    required double bytesIn,
    required double bytesOut,
    required this.dlMbps,
    required this.ulMbps,
  })  : vendor = vendorOfMac(mac),
        uptimeLabel = _fmtDurAr(_parseRouterDurationSec(uptime)),
        totalBytesLabel = fmtBytes(bytesIn + bytesOut);
}

class _HsProfile {
  final String id;
  final String name;
  final String rateLimit;
  final String sharedUsers;
  final String sessionTimeout;
  final String addressPool;
  final bool addMacCookie;

  const _HsProfile({
    required this.id,
    required this.name,
    required this.rateLimit,
    required this.sharedUsers,
    required this.sessionTimeout,
    required this.addressPool,
    required this.addMacCookie,
  });
}

class _HsHost {
  final String mac;
  final String address;
  final String toAddress;
  final String vendor;
  final String bytesLabel;
  final String searchKey;
  final bool authorized;
  final bool bypassed;

  _HsHost({
    required this.mac,
    required this.address,
    required this.toAddress,
    required double bytesIn,
    required double bytesOut,
    required this.authorized,
    required this.bypassed,
  })  : vendor = vendorOfMac(mac),
        bytesLabel = fmtBytes(bytesIn + bytesOut),
        searchKey = '$mac $address $toAddress ${vendorOfMac(mac)}'.toLowerCase();
}

class _HsBinding {
  final String id;
  final String mac;
  final String address;
  final String type; // bypassed | blocked | regular
  final String comment;
  final String searchKey;
  final bool disabled;

  _HsBinding({
    required this.id,
    required this.mac,
    required this.address,
    required this.type,
    required this.comment,
    required this.disabled,
  }) : searchKey = '$mac $address $type $comment ${vendorOfMac(mac)}'.toLowerCase();
}

class _GeneratedCard {
  final String code;
  final String password;
  final String profile;
  final String quotaLabel;
  final String timeLabel;
  final String batchTag;
  final double price;

  const _GeneratedCard({
    required this.code,
    required this.password,
    required this.profile,
    required this.quotaLabel,
    required this.timeLabel,
    required this.batchTag,
    required this.price,
  });
}

int _parseRouterDurationSec(String raw) {
  final s = raw.trim();
  if (s.isEmpty || s == '0s' || s == 'none') return 0;
  final w = int.tryParse(_reDurW.firstMatch(s)?.group(1) ?? '') ?? 0;
  final d = int.tryParse(_reDurD.firstMatch(s)?.group(1) ?? '') ?? 0;
  final h = int.tryParse(_reDurH.firstMatch(s)?.group(1) ?? '') ?? 0;
  final m = int.tryParse(_reDurM.firstMatch(s)?.group(1) ?? '') ?? 0;
  final sec = int.tryParse(_reDurS.firstMatch(s)?.group(1) ?? '') ?? 0;
  final total = w * 604800 + d * 86400 + h * 3600 + m * 60 + sec;
  if (total > 0) return total;
  final colon = _reDurColon.firstMatch(s);
  if (colon != null) {
    return (int.tryParse(colon.group(1)!) ?? 0) * 3600 +
        (int.tryParse(colon.group(2)!) ?? 0) * 60 +
        (int.tryParse(colon.group(3)!) ?? 0);
  }
  return 0;
}

String _fmtDurAr(int sec) {
  if (sec <= 0) return '0د';
  final d = sec ~/ 86400;
  final h = (sec % 86400) ~/ 3600;
  final m = (sec % 3600) ~/ 60;
  if (d > 0) return '$dي $hس';
  if (h > 0) return '$hس $mد';
  if (m > 0) return '$mد';
  return '$secث';
}

(String batch, double price) _parseBatchComment(String cmt) {
  final s = cmt.trim();
  if (s.isEmpty) return ('', 0);
  final bm = _reBatchTag.firstMatch(s);
  final pm = _rePriceTag.firstMatch(s);
  if (bm != null) {
    return (bm.group(1)!.trim(), double.tryParse(pm?.group(1) ?? '') ?? 0);
  }
  return (s.length <= 24 ? s : s.substring(0, 24), 0);
}

void _hTap() {
  try {
    HapticFeedback.selectionClick();
  } catch (_) {}
}

void _hMed() {
  try {
    HapticFeedback.lightImpact();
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
    .replaceAll('"', '&quot;');

Future<void> _exportPrintableA4Html({
  required BuildContext context,
  required List<_GeneratedCard> cards,
  required String networkName,
  required String titleTag,
}) async {
  if (cards.isEmpty) return;
  try {
    final buf = StringBuffer();
    buf.writeln('<!DOCTYPE html><html lang="ar" dir="rtl"><head><meta charset="utf-8">');
    buf.writeln('<title>${_escHtml(networkName)} - ${_escHtml(titleTag)}</title>');
    buf.writeln('''<style>
@page { size: A4; margin: 8mm; }
body { font-family: system-ui, -apple-system, sans-serif; background: #f6f6f6; margin: 0; padding: 10px; color: #111; }
.hdr { display: flex; justify-content: space-between; align-items: center; padding: 8px 14px; background: #0d0f15; color: #f6e4b0; border-radius: 10px; margin-bottom: 10px; }
.grid { display: grid; grid-template-columns: repeat(3, 1fr); gap: 8px; }
.card { background: #fff; border: 1.5px dashed #b58d3d; border-radius: 10px; padding: 9px 10px; break-inside: avoid; position: relative; box-shadow: 0 1px 3px rgba(0,0,0,0.06); }
.top { display: flex; justify-content: space-between; align-items: center; border-bottom: 1px solid #eee; padding-bottom: 5px; margin-bottom: 6px; }
.net { font-weight: 800; font-size: 12px; color: #8c6419; }
.price { background: #0d0f15; color: #f6e4b0; font-weight: 800; font-size: 11px; padding: 2px 7px; border-radius: 99px; }
.code { direction: ltr; text-align: center; font-family: ui-monospace, monospace; font-size: 17px; font-weight: 900; letter-spacing: 2px; background: #faf6ec; border: 1px solid #ead8ad; border-radius: 7px; padding: 5px 4px; margin: 4px 0; color: #1a1204; }
.pass { direction: ltr; text-align: center; font-family: ui-monospace, monospace; font-size: 11px; color: #555; margin-bottom: 4px; }
.meta { display: flex; justify-content: space-between; font-size: 10px; color: #555; border-top: 1px solid #f0f0f0; padding-top: 5px; margin-top: 4px; }
@media print { body { background: #fff; padding: 0; } .hdr { -webkit-print-color-adjust: exact; print-color-adjust: exact; } .price { -webkit-print-color-adjust: exact; print-color-adjust: exact; } }
</style></head><body>''');
    buf.writeln('<div class="hdr"><div><strong>${_escHtml(networkName)}</strong> • ${_escHtml(titleTag)}</div><div>العدد: ${cards.length} كرت • ${fmtDateIso(DateTime.now())}</div></div>');
    buf.writeln('<div class="grid">');
    for (final c in cards) {
      final samePass = c.password.isEmpty || c.password == c.code;
      final priceStr = c.price > 0 ? '${c.price % 1 == 0 ? c.price.toInt() : c.price.toStringAsFixed(1)}\$' : c.profile;
      buf.writeln('<div class="card">');
      buf.writeln('<div class="top"><span class="net">${_escHtml(networkName)}</span><span class="price">${_escHtml(priceStr)}</span></div>');
      buf.writeln('<div class="code">${_escHtml(c.code)}</div>');
      if (!samePass) {
        buf.writeln('<div class="pass">PASS: ${_escHtml(c.password)}</div>');
      }
      buf.writeln('<div class="meta"><span>الباقة: ${_escHtml(c.profile)}</span><span>${_escHtml(c.quotaLabel)} • ${_escHtml(c.timeLabel)}</span></div>');
      buf.writeln('</div>');
    }
    buf.writeln('</div></body></html>');

    final dir = await getTemporaryDirectory();
    final safeTag = titleTag.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    final f = File('${dir.path}/nova_vouchers_${safeTag}_${fmtDateIso(DateTime.now())}.html');
    await f.writeAsString(buf.toString());
    await Share.shareXFiles(
      [XFile(f.path)],
      text: 'ورقة طباعة كروت $networkName (${cards.length} كرت) — افتحها بأي متصفح للطباعة A4 أو حفظ PDF',
    );
  } catch (e) {
    if (context.mounted) showNovaToast(context, 'تعذر إنشاء ورقة الطباعة: $e', error: true);
  }
}

class HotspotScreen extends StatefulWidget {
  final bool autoLoad;
  const HotspotScreen({super.key, this.autoLoad = true});

  @override
  State<HotspotScreen> createState() => _HotspotScreenState();
}

class _HotspotScreenState extends State<HotspotScreen> {
  // 0: Vouchers, 1: Active Live, 2: Profiles, 3: Hosts & Binding, 4: Factory
  int _tab = 0;

  bool _loading = true;
  bool _loadingShield = false;
  bool _shieldLoaded = false;
  bool _busyAction = false;
  String _error = '';
  String _networkName = 'SAIF.NET';

  // Data sets
  List<_HsUser> _users = [];
  List<_HsUser> _cachedFiltered = [];
  List<_HsActive> _actives = [];
  List<_HsProfile> _profiles = [];
  List<_HsHost> _hosts = [];
  List<_HsBinding> _bindings = [];

  // Cached aggregates (zero loops inside build!)
  int _freshCnt = 0;
  int _inUseCnt = 0;
  int _spentCnt = 0;
  Map<String, int> _batchCounts = const {};
  Map<String, int> _profileCounts = const {};

  // Live speed delta tracker (ONLY runs while on Tab 1!)
  Timer? _activeTimer;
  bool _activeTickBusy = false;
  Map<String, (double rx, double tx)> _prevActBytes = {};
  DateTime? _prevActAt;
  double _totalLiveMbps = 0;

  // Filters & Selection (Tab 0: Vouchers)
  final _searchCtrl = TextEditingController();
  Timer? _searchDebounce;
  String _searchQuery = '';
  String _stateFilter = 'all'; // all | fresh | inUse | active | spent | disabled
  String _batchFilter = 'all';
  bool _selectMode = false;
  bool _showSalesSummary = false;
  final Set<String> _selectedIds = {};

  // Tab 3 sub-tab: 0 Hosts, 1 IP-Bindings
  int _shieldSubTab = 0;
  final _hostSearchCtrl = TextEditingController();
  Timer? _hostSearchDebounce;
  String _hostQuery = '';

  // Tab 4 Factory state
  final _quickCodeCtrl = TextEditingController();
  final _quickPassCtrl = TextEditingController();
  String _quickProfile = '';
  bool _quickCreating = false;
  final _facCountCtrl = TextEditingController(text: '25');
  final _facPrefixCtrl = TextEditingController(text: '');
  final _facPriceCtrl = TextEditingController(text: '1');
  final _facBatchCtrl = TextEditingController(text: '');
  final _facQuotaCtrl = TextEditingController(text: '');
  String _facQuotaUnit = 'G'; // M | G
  String _facTimeLimit = ''; // '', '1h', '3h', '12h', '1d', '3d', '7d', '30d'
  String _facProfile = '';
  int _facLen = 6;
  int _facStyle = 0; // 0: digits only, 1: clean alnum, 2: digits+separate pass
  bool _facGenerating = false;
  int _facDone = 0;
  int _facTotal = 0;
  List<_GeneratedCard> _lastGenerated = [];

  @override
  void initState() {
    super.initState();
    _loading = widget.autoLoad;
    if (widget.autoLoad) {
      // Let the route paint its first frame before starting RouterOS I/O.
      // This keeps navigation responsive even when the router responds slowly.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _init();
      });
    }
  }

  @override
  void dispose() {
    _stopActivePoll();
    _searchDebounce?.cancel();
    _hostSearchDebounce?.cancel();
    _searchCtrl.dispose();
    _hostSearchCtrl.dispose();
    _quickCodeCtrl.dispose();
    _quickPassCtrl.dispose();
    _facCountCtrl.dispose();
    _facPrefixCtrl.dispose();
    _facPriceCtrl.dispose();
    _facBatchCtrl.dispose();
    _facQuotaCtrl.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    try {
      final n = await RouterStore.getNetworkName();
      if (mounted && n.trim().isNotEmpty) {
        setState(() => _networkName = n.trim());
      }
    } catch (_) {}
    await _loadAll();
  }

  void _syncActiveTimer() {
    if (_tab == 1 && !_loading && mounted) {
      if (_activeTimer == null) {
        _activeTimer = Timer.periodic(const Duration(milliseconds: 2500), (_) {
          if (_tab == 1 && !_loading && !_activeTickBusy && mounted) {
            _pollActiveOnly();
          }
        });
      }
    } else {
      _stopActivePoll();
    }
  }

  void _stopActivePoll() {
    _activeTimer?.cancel();
    _activeTimer = null;
  }

  void _switchTab(int idx) {
    if (_tab == idx) return;
    _hTap();
    setState(() => _tab = idx);
    _syncActiveTimer();
    if (idx == 1) _pollActiveOnly();
    if (idx == 3 && !_shieldLoaded && !_loadingShield) _loadShieldData();
  }

  void _recomputeFiltered() {
    final q = _searchQuery;
    final st = _stateFilter;
    final bt = _batchFilter;
    if (q.isEmpty && st == 'all' && bt == 'all') {
      _cachedFiltered = _users;
      return;
    }
    final out = <_HsUser>[];
    for (final u in _users) {
      if (st == 'fresh' && u.state != _CardState.fresh) continue;
      if (st == 'inUse' && u.state != _CardState.inUse) continue;
      if (st == 'active' && u.state != _CardState.active) continue;
      if (st == 'spent' && u.state != _CardState.spent) continue;
      if (st == 'disabled' && u.state != _CardState.disabled) continue;
      if (bt != 'all' && u.batchTag != bt) continue;
      if (q.isNotEmpty && !u.searchKey.contains(q)) continue;
      out.add(u);
    }
    _cachedFiltered = out;
  }

  Future<void> _loadAll() async {
    _stopActivePoll();
    setState(() {
      _loading = true;
      _error = '';
    });
    final api = MikroTikClient.instance;
    try {
      // Stage 1: Tight .proplist on core tables ONLY -> super fast first paint!
      final usrRes = await api.command('/ip/hotspot/user/print', {
        '.proplist': '.id,name,password,profile,comment,mac-address,uptime,limit-uptime,bytes-in,bytes-out,limit-bytes-total,disabled,default,dynamic',
      });
      if (!usrRes.ok) {
        if (mounted) {
          setState(() {
            _error = usrRes.error;
            _loading = false;
          });
        }
        return;
      }
      final actRes = await api.command('/ip/hotspot/active/print', {
        '.proplist': '.id,user,address,mac-address,uptime,session-time-left,bytes-in,bytes-out',
      });
      final profRes = await api.command('/ip/hotspot/user/profile/print', {
        '.proplist': '.id,name,rate-limit,shared-users,session-timeout,address-pool,add-mac-cookie',
      });

      if (!mounted) return;

      final now = DateTime.now();
      final nextSnap = <String, (double, double)>{};
      final activeByUser = <String, Map<String, String>>{};
      final actList = <_HsActive>[];

      if (actRes.ok) {
        for (final a in actRes.rows) {
          final u = (a['user'] ?? '').trim();
          final id = a['.id'] ?? u;
          final bi = parseNum(a['bytes-in']);
          final bo = parseNum(a['bytes-out']);
          nextSnap[id] = (bi, bo);
          if (u.isNotEmpty) activeByUser[u] = a;
          actList.add(_HsActive(
            id: id,
            user: u.isNotEmpty ? u : (a['address'] ?? '—'),
            address: (a['address'] ?? '').trim(),
            mac: (a['mac-address'] ?? '').trim().toUpperCase(),
            uptime: (a['uptime'] ?? '').trim(),
            timeLeft: (a['session-time-left'] ?? '').trim(),
            bytesIn: bi,
            bytesOut: bo,
            dlMbps: 0,
            ulMbps: 0,
          ));
        }
      }
      _prevActBytes = nextSnap;
      _prevActAt = now;

      final uList = <_HsUser>[];
      int freshCnt = 0;
      int inUseCnt = 0;
      int spentCnt = 0;
      final batchCounts = <String, int>{};
      final profCounts = <String, int>{};

      for (final r in usrRes.rows) {
        if (isRouterTrue(r['default']) || isRouterTrue(r['dynamic'])) continue;
        final name = (r['name'] ?? '').trim();
        if (name.isEmpty) continue;
        final cmt = (r['comment'] ?? '').trim();
        final parsed = _parseBatchComment(cmt);
        final actRow = activeByUser[name];
        final prof = (r['profile'] ?? 'default').trim();
        final u = _HsUser(
          id: r['.id'] ?? '',
          name: name,
          password: (r['password'] ?? '').trim(),
          profile: prof,
          comment: cmt,
          mac: (r['mac-address'] ?? '').trim().toUpperCase(),
          uptime: (r['uptime'] ?? '').trim(),
          limitUptime: (r['limit-uptime'] ?? '').trim(),
          bytesIn: parseNum(r['bytes-in']),
          bytesOut: parseNum(r['bytes-out']),
          limitBytes: parseNum(r['limit-bytes-total']),
          disabled: isRouterTrue(r['disabled']),
          online: actRow != null,
          activeIp: (actRow?['address'] ?? '').trim(),
          batchTag: parsed.$1,
          cardPrice: parsed.$2,
        );
        uList.add(u);
        if (u.state == _CardState.fresh) freshCnt++;
        if (u.state == _CardState.inUse) inUseCnt++;
        if (u.state == _CardState.spent) spentCnt++;
        if (u.batchTag.isNotEmpty) batchCounts[u.batchTag] = (batchCounts[u.batchTag] ?? 0) + 1;
        profCounts[prof] = (profCounts[prof] ?? 0) + 1;
      }

      // Fast sort using pre-computed state enum index
      uList.sort((a, b) {
        final c = a.state.index.compareTo(b.state.index);
        if (c != 0) return c;
        return a.name.compareTo(b.name);
      });

      final pList = <_HsProfile>[];
      if (profRes.ok) {
        for (final p in profRes.rows) {
          final n = (p['name'] ?? '').trim();
          if (n.isEmpty) continue;
          pList.add(_HsProfile(
            id: p['.id'] ?? '',
            name: n,
            rateLimit: (p['rate-limit'] ?? '').trim(),
            sharedUsers: (p['shared-users'] ?? '1').trim(),
            sessionTimeout: (p['session-timeout'] ?? '').trim(),
            addressPool: (p['address-pool'] ?? 'none').trim(),
            addMacCookie: isRouterTrue(p['add-mac-cookie']),
          ));
        }
      }

      setState(() {
        _users = uList;
        _actives = actList;
        _profiles = pList;
        _freshCnt = freshCnt;
        _inUseCnt = inUseCnt;
        _spentCnt = spentCnt;
        _batchCounts = batchCounts;
        _profileCounts = profCounts;
        if (pList.isNotEmpty && (_facProfile.isEmpty || !pList.any((x) => x.name == _facProfile))) {
          _facProfile = pList.first.name;
        }
        final validIds = uList.map((u) => u.id).toSet();
        _selectedIds.removeWhere((id) => !validIds.contains(id));
        if (_selectedIds.isEmpty) _selectMode = false;
        _recomputeFiltered();
        _loading = false;
      });

      _syncActiveTimer();

      // Stage 2: Load Hosts & IP-Bindings lazily in background without blocking UI!
      if (_tab == 3 || _shieldLoaded) {
        _loadShieldData();
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _loading = false;
        });
      }
    }
  }

  Future<void> _loadShieldData() async {
    if (_loadingShield) return;
    setState(() => _loadingShield = true);
    final api = MikroTikClient.instance;
    try {
      final hostRes = await api.command('/ip/hotspot/host/print', {
        '.proplist': 'mac-address,address,to-address,bytes-in,bytes-out,authorized,bypassed',
      });
      final bindRes = await api.command('/ip/hotspot/ip-binding/print', {
        '.proplist': '.id,mac-address,address,type,comment,disabled',
      });
      if (!mounted) return;
      final hList = <_HsHost>[];
      if (hostRes.ok) {
        for (final h in hostRes.rows) {
          hList.add(_HsHost(
            mac: (h['mac-address'] ?? '').trim().toUpperCase(),
            address: (h['address'] ?? '').trim(),
            toAddress: (h['to-address'] ?? '').trim(),
            bytesIn: parseNum(h['bytes-in']),
            bytesOut: parseNum(h['bytes-out']),
            authorized: isRouterTrue(h['authorized']),
            bypassed: isRouterTrue(h['bypassed']),
          ));
        }
      }
      final bList = <_HsBinding>[];
      if (bindRes.ok) {
        for (final b in bindRes.rows) {
          bList.add(_HsBinding(
            id: b['.id'] ?? '',
            mac: (b['mac-address'] ?? '').trim().toUpperCase(),
            address: (b['address'] ?? '').trim(),
            type: (b['type'] ?? 'regular').trim().toLowerCase(),
            comment: (b['comment'] ?? '').trim(),
            disabled: isRouterTrue(b['disabled']),
          ));
        }
      }
      setState(() {
        _hosts = hList;
        _bindings = bList;
        _shieldLoaded = true;
        _loadingShield = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadingShield = false);
    }
  }

  Future<void> _pollActiveOnly() async {
    _activeTickBusy = true;
    try {
      final actRes = await MikroTikClient.instance.command(
        '/ip/hotspot/active/print',
        {'.proplist': '.id,user,address,mac-address,uptime,session-time-left,bytes-in,bytes-out'},
        const Duration(seconds: 6),
      );
      if (!mounted || !actRes.ok) return;
      final now = DateTime.now();
      final dt = _prevActAt != null
          ? (now.difference(_prevActAt!).inMilliseconds / 1000.0).clamp(0.5, 12.0)
          : 2.5;
      final nextSnap = <String, (double, double)>{};
      final list = <_HsActive>[];
      double sumMbps = 0;

      for (final a in actRes.rows) {
        final u = (a['user'] ?? '').trim();
        final id = a['.id'] ?? u;
        final bi = parseNum(a['bytes-in']);
        final bo = parseNum(a['bytes-out']);
        nextSnap[id] = (bi, bo);
        final prev = _prevActBytes[id];
        double dl = 0;
        double ul = 0;
        if (prev != null) {
          dl = (((bo >= prev.$2 ? bo - prev.$2 : 0.0) * 8.0) / dt) / 1e6;
          ul = (((bi >= prev.$1 ? bi - prev.$1 : 0.0) * 8.0) / dt) / 1e6;
        }
        sumMbps += dl;
        list.add(_HsActive(
          id: id,
          user: u.isNotEmpty ? u : (a['address'] ?? '—'),
          address: (a['address'] ?? '').trim(),
          mac: (a['mac-address'] ?? '').trim().toUpperCase(),
          uptime: (a['uptime'] ?? '').trim(),
          timeLeft: (a['session-time-left'] ?? '').trim(),
          bytesIn: bi,
          bytesOut: bo,
          dlMbps: dl,
          ulMbps: ul,
        ));
      }
      list.sort((a, b) => b.dlMbps.compareTo(a.dlMbps));
      _prevActBytes = nextSnap;
      _prevActAt = now;
      if (mounted) {
        setState(() {
          _actives = list;
          _totalLiveMbps = sumMbps;
        });
      }
    } catch (_) {
      // ignore transient tick errors
    } finally {
      _activeTickBusy = false;
    }
  }

  // ---------------------------------------------------------------------------
  // ACTIONS: PURGE SPENT, BULK OPERATIONS, KICK, IP-BINDING, FACTORY
  // ---------------------------------------------------------------------------

  Future<void> _purgeSpentCards() async {
    final spent = _users.where((u) => u.state == _CardState.spent && u.id.isNotEmpty).toList();
    if (spent.isEmpty) {
      showNovaToast(context, 'ممتاز! لا توجد كروت منتهية للتنظيف ✓');
      return;
    }
    final pal = NovaThemeScope.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: pal.cardTop,
        title: Text('تنظيف الكروت المنتهية (${spent.length})', style: TextStyle(color: pal.warn, fontWeight: FontWeight.w700)),
        content: Text('سيتم حذف ${spent.length} كرت مستهلك بالكامل من الراوتر لتخفيف الذاكرة وتنظيم القائمة. هل توافق؟'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('إلغاء')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: pal.err, foregroundColor: Colors.white),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('حذف الكل'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    _hHeavy();
    setState(() => _busyAction = true);
    int removed = 0;
    try {
      for (final u in spent) {
        final r = await MikroTikClient.instance.command('/ip/hotspot/user/remove', {'.id': u.id});
        if (r.ok) removed++;
      }
    } finally {
      if (mounted) {
        setState(() => _busyAction = false);
        showNovaToast(context, 'تم تنظيف $removed كرت منتهٍ بنجاح 🧹');
        _loadAll();
      }
    }
  }

  Future<void> _bulkToggleDisable(bool disable) async {
    final targets = _users.where((u) => _selectedIds.contains(u.id)).toList();
    if (targets.isEmpty) return;
    setState(() => _busyAction = true);
    int done = 0;
    try {
      for (final u in targets) {
        final r = await MikroTikClient.instance.command('/ip/hotspot/user/set', {'.id': u.id, 'disabled': disable ? 'yes' : 'no'});
        if (r.ok) done++;
      }
    } finally {
      if (mounted) {
        setState(() {
          _busyAction = false;
          _selectedIds.clear();
          _selectMode = false;
        });
        showNovaToast(context, disable ? 'تم تعطيل $done كرت ✓' : 'تم تفعيل $done كرت ✓');
        _loadAll();
      }
    }
  }

  Future<void> _bulkDeleteSelected() async {
    final targets = _users.where((u) => _selectedIds.contains(u.id)).toList();
    if (targets.isEmpty) return;
    final pal = NovaThemeScope.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: pal.cardTop,
        title: Text('حذف ${targets.length} كرت محدد', style: TextStyle(color: pal.err)),
        content: const Text('سيتم حذف الكروت المحددة نهائياً من الراوتر. متأكد؟'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('إلغاء')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: pal.err, foregroundColor: Colors.white),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('تأكيد الحذف'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busyAction = true);
    int done = 0;
    try {
      for (final u in targets) {
        final r = await MikroTikClient.instance.command('/ip/hotspot/user/remove', {'.id': u.id});
        if (r.ok) done++;
      }
    } finally {
      if (mounted) {
        setState(() {
          _busyAction = false;
          _selectedIds.clear();
          _selectMode = false;
        });
        showNovaToast(context, 'تم حذف $done كرت ✓');
        _loadAll();
      }
    }
  }

  List<_GeneratedCard> _toPrintable(List<_HsUser> list) => list
      .map((u) => _GeneratedCard(
            code: u.name,
            password: u.password,
            profile: u.profile,
            quotaLabel: u.limitBytes > 0 ? fmtBytes(u.limitBytes) : 'مفتوح',
            timeLabel: u.limitUptime.isNotEmpty ? u.limitUptime : 'مفتوح',
            batchTag: u.batchTag,
            price: u.cardPrice,
          ))
      .toList();

  Future<void> _addQuickBinding({
    required String mac,
    String address = '',
    required String type,
    String comment = '',
  }) async {
    if (mac.isEmpty && address.isEmpty) return;
    _hMed();
    final params = <String, String>{
      'type': type,
      if (mac.isNotEmpty) 'mac-address': mac,
      if (address.isNotEmpty) 'address': address,
      if (comment.isNotEmpty) 'comment': comment,
    };
    final r = await MikroTikClient.instance.command('/ip/hotspot/ip-binding/add', params);
    if (!mounted) return;
    showNovaToast(
      context,
      r.ok ? (type == 'bypassed' ? 'تم منح الجهاز تجاوز VIP (Bypass) ✓' : 'تم حظر الجهاز ($mac) ✓') : r.error,
      error: !r.ok,
    );
    if (r.ok) _loadShieldData();
  }

  Future<void> _kickActive(_HsActive a) async {
    _hMed();
    final r = await MikroTikClient.instance.command('/ip/hotspot/active/remove', {'.id': a.id});
    if (!mounted) return;
    showNovaToast(context, r.ok ? 'تم فصل الجلسة ${a.user} ✓' : r.error, error: !r.ok);
    if (r.ok) _pollActiveOnly();
  }

  Future<void> _openVipVoucherCard(_HsUser u) async {
    _hTap();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _VipVoucherCardSheet(
        networkName: _networkName,
        code: u.name,
        password: u.password,
        profile: u.profile,
        quotaLabel: u.limitBytes > 0 ? fmtBytes(u.limitBytes) : 'بيانات مفتوحة',
        timeLabel: u.limitUptime.isNotEmpty ? u.limitUptime : 'وقت مفتوح',
        price: u.cardPrice,
        onNetworkNameSaved: (v) {
          if (mounted) setState(() => _networkName = v);
        },
      ),
    );
  }

  Future<void> _openUserActions(_HsUser u) async {
    _hTap();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _VoucherActionSheet(
        user: u,
        onShowVipCard: () {
          Navigator.of(context).pop();
          _openVipVoucherCard(u);
        },
        onChanged: _loadAll,
      ),
    );
  }

  Future<void> _openProfileEditor([_HsProfile? existing]) async {
    _hTap();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _ProfileEditorSheet(
        existing: existing,
        onSaved: _loadAll,
      ),
    );
  }

  Future<void> _openAddBindingDialog() async {
    final pal = NovaThemeScope.of(context);
    final macCtrl = TextEditingController();
    final ipCtrl = TextEditingController();
    final cmtCtrl = TextEditingController();
    String bindType = 'bypassed';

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
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(child: Container(width: 42, height: 4, decoration: BoxDecoration(color: const Color(0x26FFFFFF), borderRadius: BorderRadius.circular(4)))),
              const SizedBox(height: 14),
              Text('إضافة استثناء / حظر (IP-Binding)', style: TextStyle(color: pal.g1, fontSize: 17.5, fontWeight: FontWeight.w700)),
              const SizedBox(height: 12),
              Row(
                children: [
                  _segOption('تجاوز VIP (Bypass)', bindType == 'bypassed', pal.ok, () => setS(() => bindType = 'bypassed'), pal),
                  const SizedBox(width: 8),
                  _segOption('حظر (Blocked)', bindType == 'blocked', pal.err, () => setS(() => bindType = 'blocked'), pal),
                ],
              ),
              const SizedBox(height: 10),
              Directionality(
                textDirection: TextDirection.ltr,
                child: TextField(controller: macCtrl, decoration: const InputDecoration(labelText: 'MAC Address (AA:BB:CC:DD:EE:FF)')),
              ),
              const SizedBox(height: 8),
              Directionality(
                textDirection: TextDirection.ltr,
                child: TextField(controller: ipCtrl, decoration: const InputDecoration(labelText: 'IP Address (اختياري)')),
              ),
              const SizedBox(height: 8),
              TextField(controller: cmtCtrl, style: TextStyle(color: pal.text), decoration: const InputDecoration(labelText: 'ملاحظة / اسم صاحب الجهاز')),
              const SizedBox(height: 12),
              _HsBtn(
                label: 'حفظ القاعدة على الراوتر',
                icon: Icons.shield_outlined,
                primary: true,
                onTap: () async {
                  final mac = macCtrl.text.trim().toUpperCase();
                  final ip = ipCtrl.text.trim();
                  if (mac.isEmpty && ip.isEmpty) {
                    showNovaToast(ctx, 'أدخل MAC أو IP على الأقل', error: true);
                    return;
                  }
                  Navigator.of(ctx).pop();
                  await _addQuickBinding(mac: mac, address: ip, type: bindType, comment: cmtCtrl.text.trim());
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openGeneratedVipCard(_GeneratedCard card) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _VipVoucherCardSheet(
        networkName: _networkName,
        code: card.code,
        password: card.password,
        profile: card.profile,
        quotaLabel: card.quotaLabel,
        timeLabel: card.timeLabel,
        price: card.price,
        onNetworkNameSaved: (v) {
          if (mounted) setState(() => _networkName = v);
        },
      ),
    );
  }

  Future<void> _runQuickCreate() async {
    if (_quickCreating || _facGenerating) return;
    final code = _quickCodeCtrl.text.trim();
    final profile = _profiles.any((p) => p.name == _quickProfile)
        ? _quickProfile
        : (_profiles.isNotEmpty ? _profiles.first.name : '');
    final password = _quickPassCtrl.text.trim().isEmpty
        ? code
        : _quickPassCtrl.text.trim();

    if (code.isEmpty) {
      showNovaToast(context, 'اكتب رمز الكرت أولاً', error: true);
      return;
    }
    if (profile.isEmpty) {
      showNovaToast(context, 'لا توجد باقة جاهزة. أنشئ باقة أولاً', error: true);
      return;
    }
    if (_users.any((u) => u.name.toLowerCase() == code.toLowerCase())) {
      showNovaToast(context, 'هذا الرمز موجود مسبقاً على الراوتر', error: true);
      return;
    }

    final now = DateTime.now();
    final batch = 'QUICK_${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}_${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}';
    final card = _GeneratedCard(
      code: code,
      password: password,
      profile: profile,
      quotaLabel: 'مفتوح',
      timeLabel: 'مفتوح',
      batchTag: batch,
      price: 0,
    );

    _hHeavy();
    setState(() => _quickCreating = true);
    try {
      final result = await MikroTikClient.instance.command('/ip/hotspot/user/add', {
        'name': code,
        'password': password,
        'profile': profile,
        'comment': 'NOVA_B:$batch',
      });
      if (!mounted) return;
      if (!result.ok) {
        showNovaToast(context, result.error, error: true);
        return;
      }
      setState(() {
        _lastGenerated = [card];
        _quickCodeCtrl.clear();
        _quickPassCtrl.clear();
      });
      showNovaToast(context, 'تم إنشاء الكرت على الراوتر بنجاح ✓');
      await _loadAll();
      if (mounted) await _openGeneratedVipCard(card);
    } finally {
      if (mounted) setState(() => _quickCreating = false);
    }
  }

  Future<void> _runFactoryGenerate() async {
    if (_facGenerating || _quickCreating) return;
    final parsedCount = int.tryParse(_facCountCtrl.text.trim());
    if (parsedCount == null || parsedCount < 1 || parsedCount > 250) {
      showNovaToast(context, 'عدد الكروت يجب أن يكون بين 1 و250', error: true);
      return;
    }
    final count = parsedCount;
    if (_facProfile.isEmpty) {
      showNovaToast(context, 'اختر الباقة أولاً (أو أنشئ باقة من تبويب الباقات)', error: true);
      return;
    }

    final prefix = _facPrefixCtrl.text.trim();
    final price = double.tryParse(_facPriceCtrl.text.trim().replaceAll(',', '.')) ?? 0;
    final now = DateTime.now();
    final defaultBatch = 'B${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}_${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}';
    final batchName = _facBatchCtrl.text.trim().isNotEmpty ? _facBatchCtrl.text.trim() : defaultBatch;
    final cmt = 'NOVA_B:$batchName${price > 0 ? '|P:${price % 1 == 0 ? price.toInt() : price}' : ''}';

    final qNum = double.tryParse(_facQuotaCtrl.text.trim().replaceAll(',', '.')) ?? 0;
    final limitBytes = qNum > 0
        ? (qNum * (_facQuotaUnit == 'G' ? 1073741824.0 : 1048576.0)).round().toString()
        : '';
    final quotaLbl = qNum > 0 ? '${qNum % 1 == 0 ? qNum.toInt() : qNum} ${_facQuotaUnit}B' : 'مفتوح';
    final timeLbl = _facTimeLimit.isNotEmpty ? _facTimeLimit : 'مفتوح';

    final existingNames = _users.map((e) => e.name.toLowerCase()).toSet();
    final rng = math.Random.secure();
    const digits = '0123456789';
    const cleanAlphaNum = '23456789ABCDEFGHJKLMNPQRSTUVWXYZ';

    String makeToken(int len, String pool) {
      final sb = StringBuffer();
      for (int i = 0; i < len; i++) {
        sb.write(pool[rng.nextInt(pool.length)]);
      }
      return sb.toString();
    }

    _hHeavy();
    setState(() {
      _facGenerating = true;
      _facDone = 0;
      _facTotal = count;
      _lastGenerated = [];
    });

    final created = <_GeneratedCard>[];
    var failed = 0;
    final api = MikroTikClient.instance;

    try {
      for (int i = 0; i < count; i++) {
        if (!mounted) break;
        String code = '';
        for (int tries = 0; tries < 25; tries++) {
          final body = makeToken(_facLen, _facStyle == 1 ? cleanAlphaNum : digits);
          final candidate = '$prefix$body';
          if (!existingNames.contains(candidate.toLowerCase())) {
            code = candidate;
            existingNames.add(candidate.toLowerCase());
            break;
          }
        }
        if (code.isEmpty) {
          failed++;
          continue;
        }
        final pass = _facStyle == 2 ? makeToken(math.max(4, _facLen - 1), digits) : code;

        final params = <String, String>{
          'name': code,
          'password': pass,
          'profile': _facProfile,
          'comment': cmt,
          if (limitBytes.isNotEmpty) 'limit-bytes-total': limitBytes,
          if (_facTimeLimit.isNotEmpty) 'limit-uptime': _facTimeLimit,
        };
        final r = await api.command('/ip/hotspot/user/add', params);
        if (r.ok) {
          created.add(_GeneratedCard(
            code: code,
            password: pass,
            profile: _facProfile,
            quotaLabel: quotaLbl,
            timeLabel: timeLbl,
            batchTag: batchName,
            price: price,
          ));
        } else {
          failed++;
        }
        if (mounted && (i % 2 == 0 || i == count - 1)) {
          setState(() => _facDone = i + 1);
        }
      }
    } finally {
      if (mounted) {
        setState(() {
          _facGenerating = false;
          _lastGenerated = created;
        });
        if (created.isEmpty) {
          showNovaToast(context, 'لم يتم إنشاء أي كرت. راجع صلاحيات الراوتر أو إعدادات الباقة', error: true);
        } else if (failed > 0) {
          showNovaToast(context, 'تم إنشاء ${created.length} من $count كرت؛ فشل $failed. يمكنك إرسال الناجح فقط', error: true);
        } else {
          showNovaToast(context, 'اكتمل إنشاء ${created.length} كرت بنجاح ✓');
        }
        _loadAll();
      }
    }
  }

  Future<void> _recordBatchToBilling() async {
    if (_lastGenerated.isEmpty) return;
    final price = _lastGenerated.first.price;
    final total = price * _lastGenerated.length;
    if (total <= 0) {
      showNovaToast(context, 'حدد سعر الكرت أولاً لتسجيل القيمة بالصندوق', error: true);
      return;
    }
    final batch = _lastGenerated.first.batchTag;
    final now = DateTime.now();
    final stamp = '${fmtDateIso(now)} ${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
    await NovaDb.instance.addPayment(PaymentRecord(
      username: 'HS_$batch',
      fullName: 'دفعة كروت هوتسبوت ($batch • ${_lastGenerated.length} كرت)',
      amount: total,
      days: 0,
      newExpiry: '',
      kind: 'hotspot_batch',
      createdAt: stamp,
    ));
    if (mounted) {
      _hHeavy();
      showNovaToast(context, 'تم قيد ${total.toStringAsFixed(1)}\$ في سجل المبيعات ✓');
    }
  }

  // ---------------------------------------------------------------------------
  // BUILD UI (ZERO BACKDROP BLUR ON SCROLL + SINGLE ACTIVE TAB BUILD!)
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);

    return Scaffold(
      backgroundColor: pal.bg,
      body: NovaBackdrop(
        child: SafeArea(
          child: Column(
            children: [
              // 1. SLEEK ZERO-BLUR TOP COMMAND HEADER (Silky 60/120FPS!)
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
                          Text(
                            'إدارة الهوتسبوت',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: pal.text, fontSize: 17, fontWeight: FontWeight.w700),
                          ),
                          Text(
                            '$_networkName • ${_actives.length} متصل • ${_users.length} كرت • ${_profiles.length} باقة',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: pal.muted, fontSize: 11),
                          ),
                        ],
                      ),
                    ),
                    if (_spentCnt > 0) ...[
                      _TopBtn(
                        icon: Icons.cleaning_services_rounded,
                        warn: true,
                        badge: '$_spentCnt',
                        onTap: _busyAction ? null : _purgeSpentCards,
                      ),
                      const SizedBox(width: 6),
                    ],
                    _TopBtn(
                      icon: Icons.auto_awesome_rounded,
                      gold: true,
                      onTap: () => _switchTab(4),
                    ),
                    const SizedBox(width: 6),
                    _TopBtn(
                      icon: Icons.refresh_rounded,
                      onTap: _loading ? null : _loadAll,
                    ),
                  ],
                ),
              ),

              // 2. Clear, tappable overview cards. Tap a metric to open its list.
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 9, 12, 10),
                child: Row(
                  children: [
                    _kpi('متصل الآن', '${_actives.length}', _totalLiveMbps > 0.05 ? '${_totalLiveMbps.toStringAsFixed(1)} Mbps مباشر' : 'جلسات مباشرة', Icons.wifi_tethering_rounded, pal.ok, _tab == 1, () => _switchTab(1), pal),
                    const SizedBox(width: 9),
                    _kpi('جاهز للبيع', '$_freshCnt', 'كروت جديدة', Icons.confirmation_number_outlined, pal.g1, _tab == 0 && _stateFilter == 'fresh', () {
                      setState(() { _tab = 0; _stateFilter = _stateFilter == 'fresh' ? 'all' : 'fresh'; _recomputeFiltered(); });
                      _syncActiveTimer();
                    }, pal),
                    const SizedBox(width: 9),
                    _kpi('قيد الاستخدام', '$_inUseCnt', 'استهلاك جزئي', Icons.timelapse_rounded, pal.sky, _tab == 0 && _stateFilter == 'inUse', () {
                      setState(() { _tab = 0; _stateFilter = _stateFilter == 'inUse' ? 'all' : 'inUse'; _recomputeFiltered(); });
                      _syncActiveTimer();
                    }, pal),
                  ],
                ),
              ),

              // 3. Five clear destinations with larger touch targets and readable labels.
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 9),
                child: Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: pal.input,
                    borderRadius: BorderRadius.circular(17),
                    border: Border.all(color: pal.g1.withAlpha(0x20)),
                  ),
                  child: Row(
                    children: [
                      _tabChip(0, 'الكروت', Icons.confirmation_number_outlined, pal),
                      _tabChip(1, 'النشط', Icons.bolt_rounded, pal),
                      _tabChip(2, 'الباقات', Icons.speed_rounded, pal),
                      _tabChip(3, 'الأجهزة', Icons.shield_outlined, pal),
                      _tabChip(4, 'توليد', Icons.auto_awesome_rounded, pal),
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
                        TextButton(onPressed: _loadAll, child: Text('إعادة', style: TextStyle(color: pal.g1, fontWeight: FontWeight.w700))),
                      ],
                    ),
                  ),
                ),

              // 4. SINGLE ACTIVE TAB VIEWPORT (Zero hidden-tab rebuild overhead!)
              Expanded(
                child: _loading
                    ? Center(child: CircularProgressIndicator(color: pal.g1))
                    : _buildCurrentTab(pal),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCurrentTab(NovaPalette pal) {
    switch (_tab) {
      case 0:
        return _buildVouchersTab(pal);
      case 1:
        return _buildActiveTab(pal);
      case 2:
        return _buildProfilesTab(pal);
      case 3:
        return _buildShieldTab(pal);
      default:
        return _buildFactoryTab(pal);
    }
  }

  // ---------------------------------------------------------------------------
  // TAB 0: VOUCHERS (ZERO-LAG VIRTUALIZED TICKET STUBS)
  // ---------------------------------------------------------------------------

  Widget _buildVouchersTab(NovaPalette pal) {
    final filtered = _cachedFiltered;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
          child: InkWell(
            onTap: () => setState(() => _showSalesSummary = !_showSalesSummary),
            borderRadius: BorderRadius.circular(13),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: pal.cardTop.withAlpha(0xCC),
                borderRadius: BorderRadius.circular(13),
                border: Border.all(color: pal.g1.withAlpha(0x25)),
              ),
              child: Row(
                children: [
                  Icon(Icons.insights_rounded, color: pal.g1, size: 17),
                  const SizedBox(width: 8),
                  Expanded(child: Text('ملخص المبيعات والمخزون', style: TextStyle(color: pal.text, fontSize: 12, fontWeight: FontWeight.w700))),
                  Text(_showSalesSummary ? 'إخفاء' : 'عرض', style: TextStyle(color: pal.g1, fontSize: 11, fontWeight: FontWeight.w700)),
                  const SizedBox(width: 4),
                  Icon(_showSalesSummary ? Icons.keyboard_arrow_up_rounded : Icons.keyboard_arrow_down_rounded, color: pal.g1, size: 18),
                ],
              ),
            ),
          ),
        ),
        if (_showSalesSummary) _ValueStrip(users: _users, pal: pal),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _searchCtrl,
                      onChanged: (v) {
                        _searchDebounce?.cancel();
                        _searchDebounce = Timer(const Duration(milliseconds: 120), () {
                          if (!mounted) return;
                          final next = v.trim().toLowerCase();
                          if (next != _searchQuery) {
                            setState(() {
                              _searchQuery = next;
                              _recomputeFiltered();
                            });
                          }
                        });
                      },
                      style: TextStyle(color: pal.text, fontSize: 13.5),
                      decoration: InputDecoration(
                        hintText: 'ابحث بكود الكرت، الباقة، المندوب، أو IP…',
                        prefixIcon: Icon(Icons.search_rounded, color: pal.g2),
                        suffixIcon: _searchCtrl.text.isNotEmpty
                            ? IconButton(
                                icon: Icon(Icons.close_rounded, color: pal.muted, size: 18),
                                onPressed: () {
                                  _searchCtrl.clear();
                                  setState(() {
                                    _searchQuery = '';
                                    _recomputeFiltered();
                                  });
                                },
                              )
                            : null,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  PopupMenuButton<String>(
                    tooltip: 'تصفية حسب الدفعة',
                    color: pal.cardTop,
                    onSelected: (value) => setState(() { _batchFilter = value; _recomputeFiltered(); }),
                    itemBuilder: (_) => <PopupMenuEntry<String>>[
                      const PopupMenuItem<String>(value: 'all', child: Text('كل الدفعات')),
                      ..._batchCounts.entries.take(15).map((e) => PopupMenuItem<String>(value: e.key, child: Text('${e.key}  (${e.value})'))),
                    ],
                    child: Container(
                      width: 37,
                      height: 37,
                      decoration: BoxDecoration(
                        color: _batchFilter == 'all' ? pal.cardTop : pal.g1.withAlpha(0x22),
                        borderRadius: BorderRadius.circular(13),
                        border: Border.all(color: _batchFilter == 'all' ? pal.g1.withAlpha(0x32) : pal.g1),
                      ),
                      child: Icon(Icons.filter_list_rounded, size: 19, color: pal.g1),
                    ),
                  ),
                  const SizedBox(width: 6),
                  _TopBtn(
                    icon: _selectMode ? Icons.checklist_rtl_rounded : Icons.select_all_rounded,
                    gold: _selectMode,
                    onTap: () {
                      _hTap();
                      setState(() {
                        _selectMode = !_selectMode;
                        if (!_selectMode) _selectedIds.clear();
                      });
                    },
                  ),
                ],
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: 30,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    _pill('الكل (${_users.length})', _stateFilter == 'all', () => setState(() { _stateFilter = 'all'; _recomputeFiltered(); }), pal),
                    _pill('متصل الآن', _stateFilter == 'active', () => setState(() { _stateFilter = 'active'; _recomputeFiltered(); }), pal),
                    _pill('جديد للبيع', _stateFilter == 'fresh', () => setState(() { _stateFilter = 'fresh'; _recomputeFiltered(); }), pal),
                    _pill('قيد الاستخدام', _stateFilter == 'inUse', () => setState(() { _stateFilter = 'inUse'; _recomputeFiltered(); }), pal),
                    _pill('منتهي', _stateFilter == 'spent', () => setState(() { _stateFilter = 'spent'; _recomputeFiltered(); }), pal),
                    _pill('معطّل', _stateFilter == 'disabled', () => setState(() { _stateFilter = 'disabled'; _recomputeFiltered(); }), pal),
                  ],
                ),
              ),
            ],
          ),
        ),

        // Contextual bulk actions appear only while selecting cards.
        if (_selectMode)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
            child: _FastCard(
              radius: 16,
              goldTint: true,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Text('${_selectedIds.length} كرت محدد', style: TextStyle(color: pal.g1, fontSize: 12, fontWeight: FontWeight.w700)),
                      const Spacer(),
                      _miniAction('تحديد الكل', Icons.done_all_rounded, () {
                        setState(() {
                          if (_selectedIds.length == filtered.length) {
                            _selectedIds.clear();
                          } else {
                            _selectedIds
                              ..clear()
                              ..addAll(filtered.map((e) => e.id).where((id) => id.isNotEmpty));
                          }
                        });
                      }, pal),
                    ],
                  ),
                  const SizedBox(height: 8),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        _miniAction('طباعة A4', Icons.print_rounded, () {
                          final sel = _users.where((u) => _selectedIds.contains(u.id)).toList();
                          if (sel.isEmpty) return;
                          _exportPrintableA4Html(context: context, cards: _toPrintable(sel), networkName: _networkName, titleTag: 'دفعة_محددة');
                        }, pal),
                        const SizedBox(width: 6),
                        _miniAction('نسخ', Icons.copy_rounded, () async {
                          final sel = _users.where((u) => _selectedIds.contains(u.id)).toList();
                          if (sel.isEmpty) return;
                          final txt = sel.map((u) => u.password.isEmpty || u.password == u.name ? u.name : '${u.name} / ${u.password}').join('\n');
                          await copyToClipboard(txt);
                          if (mounted) showNovaToast(context, 'تم نسخ ${sel.length} كرت للحافظة ✓');
                        }, pal),
                        const SizedBox(width: 6),
                        _miniAction('تعطيل', Icons.pause_circle_outline_rounded, () => _bulkToggleDisable(true), pal),
                        const SizedBox(width: 6),
                        _miniAction('حذف', Icons.delete_outline_rounded, _bulkDeleteSelected, pal, danger: true),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),

        Expanded(
          child: RefreshIndicator(
            color: pal.g1,
            backgroundColor: pal.cardTop,
            onRefresh: _loadAll,
            child: filtered.isEmpty
                ? ListView(
                    children: [
                      const SizedBox(height: 54),
                      Icon(Icons.confirmation_number_outlined, color: pal.muted, size: 46),
                      const SizedBox(height: 10),
                      Center(child: Text('لا توجد كروت مطابقة حالياً', style: TextStyle(color: pal.muted, fontSize: 13.5))),
                      const SizedBox(height: 14),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 48),
                        child: _HsBtn(
                          label: 'توليد دفعة كروت جديدة الآن',
                          icon: Icons.auto_awesome_rounded,
                          primary: true,
                          onTap: () => _switchTab(4),
                        ),
                      ),
                    ],
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(14, 2, 14, 34),
                    itemCount: filtered.length,
                    addAutomaticKeepAlives: false,
                    cacheExtent: 450,
                    itemBuilder: (context, index) {
                      final u = filtered[index];
                      final checked = _selectMode && _selectedIds.contains(u.id);
                      return _VoucherTicketCard(
                        user: u,
                        selectMode: _selectMode,
                        checked: checked,
                        onTap: () {
                          if (_selectMode) {
                            _hTap();
                            setState(() {
                              if (checked) {
                                _selectedIds.remove(u.id);
                              } else {
                                _selectedIds.add(u.id);
                              }
                            });
                          } else {
                            _openUserActions(u);
                          }
                        },
                        onLongPress: () {
                          _hMed();
                          setState(() {
                            _selectMode = true;
                            _selectedIds.add(u.id);
                          });
                        },
                        onVipPng: () => _openVipVoucherCard(u),
                        onCopy: () async {
                          final txt = u.password.isEmpty || u.password == u.name
                              ? 'كود الإنترنت ($_networkName): ${u.name}'
                              : 'بيانات الدخول ($_networkName)\nالكود: ${u.name}\nكلمة السر: ${u.password}';
                          await copyToClipboard(txt);
                          if (mounted) showNovaToast(context, 'تم نسخ كود ${u.name} ✓');
                        },
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // TAB 1: LIVE ACTIVE SESSIONS (REAL-TIME SPEED + VENDOR + KICK/BYPASS/BLOCK)
  // ---------------------------------------------------------------------------

  Widget _buildActiveTab(NovaPalette pal) {
    return RefreshIndicator(
      color: pal.g1,
      backgroundColor: pal.cardTop,
      onRefresh: _pollActiveOnly,
      child: _actives.isEmpty
          ? ListView(
              children: [
                const SizedBox(height: 60),
                Icon(Icons.bolt_rounded, color: pal.muted, size: 46),
                const SizedBox(height: 10),
                Center(child: Text('لا توجد جلسات هوتسبوت نشطة الآن', style: TextStyle(color: pal.muted, fontSize: 13.5))),
              ],
            )
          : ListView.builder(
              padding: const EdgeInsets.fromLTRB(14, 2, 14, 34),
              itemCount: _actives.length,
              addAutomaticKeepAlives: false,
              cacheExtent: 400,
              itemBuilder: (context, i) {
                final a = _actives[i];
                return RepaintBoundary(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: _FastCard(
                      radius: 22,
                      accentStripe: pal.ok,
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Container(
                                width: 40,
                                height: 40,
                                decoration: BoxDecoration(
                                  color: pal.okBg,
                                  borderRadius: BorderRadius.circular(13),
                                  border: Border.all(color: pal.ok.withAlpha(0x55)),
                                ),
                                child: Icon(Icons.wifi_tethering_rounded, color: pal.ok, size: 21),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    _Ltr(a.user, style: TextStyle(color: pal.text, fontSize: 15, fontWeight: FontWeight.w700)),
                                    _Ltr(
                                      '${a.address}${a.vendor.isNotEmpty ? ' • ${a.vendor}' : ''}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(color: pal.muted, fontSize: 11.5),
                                    ),
                                  ],
                                ),
                              ),
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  _Ltr(
                                    '↓ ${a.dlMbps.toStringAsFixed(1)}M',
                                    style: TextStyle(color: a.dlMbps > 2 ? pal.g1 : pal.ok, fontSize: 13.5, fontWeight: FontWeight.w800),
                                  ),
                                  _Ltr(
                                    '↑ ${a.ulMbps.toStringAsFixed(1)}M',
                                    style: TextStyle(color: pal.sky, fontSize: 11, fontWeight: FontWeight.w600),
                                  ),
                                ],
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 4,
                            children: [
                              _tag('سحب: ${a.totalBytesLabel}', pal.g1, pal),
                              _tag('مدة: ${a.uptimeLabel}', pal.text, pal),
                              if (a.timeLeft.isNotEmpty) _tag('متبقي: ${a.timeLeft}', pal.warn, pal),
                              if (a.mac.isNotEmpty) _tag(a.mac, pal.muted, pal, ltr: true),
                            ],
                          ),
                          const SizedBox(height: 9),
                          Row(
                            children: [
                              Expanded(
                                child: _smallPillBtn('فصل الجلسة', Icons.link_off_rounded, pal.err, () => _kickActive(a)),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: _smallPillBtn('تجاوز VIP', Icons.verified_user_outlined, pal.ok, () => _addQuickBinding(mac: a.mac, type: 'bypassed', comment: 'VIP_${a.user}')),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: _smallPillBtn('حظر MAC', Icons.block_rounded, pal.warn, () => _addQuickBinding(mac: a.mac, type: 'blocked', comment: 'BLOCK_${a.user}')),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
    );
  }

  // ---------------------------------------------------------------------------
  // TAB 2: PROFILES MANAGER (CREATE / EDIT / DELETE)
  // ---------------------------------------------------------------------------

  Widget _buildProfilesTab(NovaPalette pal) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
          child: _HsBtn(
            label: 'إنشاء باقة هوتسبوت جديدة',
            icon: Icons.add_circle_outline_rounded,
            primary: true,
            onTap: () => _openProfileEditor(),
          ),
        ),
        Expanded(
          child: RefreshIndicator(
            color: pal.g1,
            backgroundColor: pal.cardTop,
            onRefresh: _loadAll,
            child: ListView.builder(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 34),
              itemCount: _profiles.length,
              addAutomaticKeepAlives: false,
              itemBuilder: (context, i) {
                final p = _profiles[i];
                final cnt = _profileCounts[p.name] ?? 0;
                return RepaintBoundary(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: _FastCard(
                      radius: 22,
                      goldTint: cnt > 0,
                      accentStripe: p.rateLimit.isNotEmpty ? pal.g1 : pal.sky,
                      padding: const EdgeInsets.all(13),
                      onTap: () => _openProfileEditor(p),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    _Ltr(p.name, style: TextStyle(color: pal.text, fontSize: 15.5, fontWeight: FontWeight.w700)),
                                    const SizedBox(height: 2),
                                    Text('$cnt كرت مربوط بهذه الباقة', style: TextStyle(color: pal.muted, fontSize: 11.5)),
                                  ],
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                                decoration: BoxDecoration(
                                  gradient: pal.gold,
                                  borderRadius: BorderRadius.circular(99),
                                ),
                                child: _Ltr(
                                  p.rateLimit.isNotEmpty ? p.rateLimit : 'سرعة مفتوحة',
                                  style: TextStyle(color: pal.gDark, fontSize: 11.5, fontWeight: FontWeight.w800),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 9),
                          Wrap(
                            spacing: 7,
                            runSpacing: 5,
                            children: [
                              _tag('مستخدمون: ${p.sharedUsers}', pal.sky, pal),
                              if (p.sessionTimeout.isNotEmpty) _tag('جلسة: ${p.sessionTimeout}', pal.warn, pal),
                              if (p.addMacCookie) _tag('MAC Cookie ✓', pal.ok, pal),
                              if (p.addressPool.isNotEmpty && p.addressPool != 'none') _tag('Pool: ${p.addressPool}', pal.muted, pal, ltr: true),
                            ],
                          ),
                        ],
                      ),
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
  // TAB 3: HOSTS & IP-BINDING SHIELD (LAZY-LOADED!)
  // ---------------------------------------------------------------------------

  Widget _buildShieldTab(NovaPalette pal) {
    final q = _hostQuery;
    final fHosts = q.isEmpty ? _hosts : _hosts.where((h) => h.searchKey.contains(q)).toList();
    final fBinds = q.isEmpty ? _bindings : _bindings.where((b) => b.searchKey.contains(q)).toList();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
          child: Column(
            children: [
              Row(
                children: [
                  _segOption('الأجهزة المتصلة (${_hosts.length})', _shieldSubTab == 0, pal.g1, () => setState(() => _shieldSubTab = 0), pal),
                  const SizedBox(width: 8),
                  _segOption('استثناء وحظر (${_bindings.length})', _shieldSubTab == 1, pal.ok, () => setState(() => _shieldSubTab = 1), pal),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _hostSearchCtrl,
                      onChanged: (v) {
                        _hostSearchDebounce?.cancel();
                        _hostSearchDebounce = Timer(const Duration(milliseconds: 120), () {
                          if (!mounted) return;
                          final next = v.trim().toLowerCase();
                          if (next != _hostQuery) setState(() => _hostQuery = next);
                        });
                      },
                      style: TextStyle(color: pal.text, fontSize: 13.5),
                      decoration: InputDecoration(
                        hintText: 'بحث بـ MAC أو IP أو نوع الهاتف…',
                        prefixIcon: Icon(Icons.search_rounded, color: pal.g2),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  _TopBtn(icon: Icons.add_rounded, gold: true, onTap: _openAddBindingDialog),
                ],
              ),
            ],
          ),
        ),
        Expanded(
          child: _loadingShield && !_shieldLoaded
              ? Center(child: CircularProgressIndicator(color: pal.g1))
              : RefreshIndicator(
                  color: pal.g1,
                  backgroundColor: pal.cardTop,
                  onRefresh: _loadShieldData,
                  child: _shieldSubTab == 0
                      ? ListView.builder(
                          padding: const EdgeInsets.fromLTRB(14, 2, 14, 34),
                          itemCount: fHosts.length,
                          addAutomaticKeepAlives: false,
                          cacheExtent: 400,
                          itemBuilder: (context, i) {
                            final h = fHosts[i];
                            final col = h.bypassed ? pal.g1 : (h.authorized ? pal.ok : pal.muted);
                            final badge = h.bypassed ? 'VIP Bypass' : (h.authorized ? 'مسجّل دخول' : 'بانتظار الدخول');
                            return RepaintBoundary(
                              child: Padding(
                                padding: const EdgeInsets.only(bottom: 9),
                                child: _FastCard(
                                  radius: 20,
                                  accentStripe: col,
                                  padding: const EdgeInsets.all(11),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.stretch,
                                    children: [
                                      Row(
                                        children: [
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                _Ltr('${h.address.isNotEmpty ? h.address : h.toAddress}${h.vendor.isNotEmpty ? ' • ${h.vendor}' : ''}', style: TextStyle(color: pal.text, fontSize: 13.5, fontWeight: FontWeight.w700)),
                                                _Ltr('${h.mac} • سحب ${h.bytesLabel}', style: TextStyle(color: pal.muted, fontSize: 11)),
                                              ],
                                            ),
                                          ),
                                          Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                            decoration: BoxDecoration(color: col.withAlpha(0x24), borderRadius: BorderRadius.circular(99)),
                                            child: Text(badge, style: TextStyle(color: col, fontSize: 10.5, fontWeight: FontWeight.w700)),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 8),
                                      Row(
                                        children: [
                                          Expanded(
                                            child: _smallPillBtn('تجاوز VIP', Icons.verified_outlined, pal.ok, () => _addQuickBinding(mac: h.mac, type: 'bypassed', comment: 'VIP_${h.vendor}')),
                                          ),
                                          const SizedBox(width: 7),
                                          Expanded(
                                            child: _smallPillBtn('حظر فوري', Icons.block_rounded, pal.err, () => _addQuickBinding(mac: h.mac, type: 'blocked', comment: 'BLOCK_${h.vendor}')),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          },
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.fromLTRB(14, 2, 14, 34),
                          itemCount: fBinds.length,
                          addAutomaticKeepAlives: false,
                          cacheExtent: 400,
                          itemBuilder: (context, i) {
                            final b = fBinds[i];
                            final isBy = b.type == 'bypassed';
                            final isBlk = b.type == 'blocked';
                            final col = b.disabled ? pal.muted : (isBy ? pal.ok : (isBlk ? pal.err : pal.sky));
                            return RepaintBoundary(
                              child: Padding(
                                padding: const EdgeInsets.only(bottom: 9),
                                child: _FastCard(
                                  radius: 20,
                                  accentStripe: col,
                                  padding: const EdgeInsets.all(11),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            _Ltr(b.mac.isNotEmpty ? b.mac : b.address, style: TextStyle(color: pal.text, fontSize: 13.5, fontWeight: FontWeight.w700)),
                                            Text(
                                              '${isBy ? 'تجاوز VIP' : (isBlk ? 'محظور' : b.type)}${b.comment.isNotEmpty ? ' • ${b.comment}' : ''}',
                                              style: TextStyle(color: col, fontSize: 11.5, fontWeight: FontWeight.w600),
                                            ),
                                          ],
                                        ),
                                      ),
                                      IconButton(
                                        icon: Icon(b.disabled ? Icons.play_arrow_rounded : Icons.pause_rounded, color: pal.g1, size: 20),
                                        onPressed: () async {
                                          final r = await MikroTikClient.instance.command('/ip/hotspot/ip-binding/set', {'.id': b.id, 'disabled': b.disabled ? 'no' : 'yes'});
                                          if (mounted) {
                                            showNovaToast(context, r.ok ? 'تم تحديث القاعدة ✓' : r.error, error: !r.ok);
                                            if (r.ok) _loadShieldData();
                                          }
                                        },
                                      ),
                                      IconButton(
                                        icon: Icon(Icons.delete_outline_rounded, color: pal.err, size: 20),
                                        onPressed: () async {
                                          final r = await MikroTikClient.instance.command('/ip/hotspot/ip-binding/remove', {'.id': b.id});
                                          if (mounted) {
                                            showNovaToast(context, r.ok ? 'تم حذف القاعدة ✓' : r.error, error: !r.ok);
                                            if (r.ok) _loadShieldData();
                                          }
                                        },
                                      ),
                                    ],
                                  ),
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
  // TAB 4: PRO VOUCHER FACTORY & A4 PRINT STUDIO
  // ---------------------------------------------------------------------------

  Widget _buildFactoryTab(NovaPalette pal) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(14, 2, 14, 38),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _FastCard(
            radius: 22,
            accentStripe: pal.ok,
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(gradient: pal.okGrad, borderRadius: BorderRadius.circular(14)),
                      child: const Icon(Icons.flash_on_rounded, color: Colors.white, size: 23),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('كرت سريع واحد', style: TextStyle(color: pal.ok, fontSize: 16, fontWeight: FontWeight.w800)),
                          Text('أنشئه على الراوتر ثم شاركه كصورة جاهزة', style: TextStyle(color: pal.muted, fontSize: 11)),
                        ],
                      ),
                    ),
                    _tag('فوري', pal.ok, pal),
                  ],
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  value: _profiles.any((p) => p.name == _quickProfile)
                      ? _quickProfile
                      : (_profiles.isNotEmpty ? _profiles.first.name : null),
                  isExpanded: true,
                  dropdownColor: pal.cardTop,
                  decoration: const InputDecoration(labelText: 'اختر الباقة'),
                  items: _profiles.map((p) => DropdownMenuItem<String>(
                    value: p.name,
                    child: Text(p.name, overflow: TextOverflow.ellipsis),
                  )).toList(),
                  onChanged: _quickCreating || _profiles.isEmpty
                      ? null
                      : (v) => setState(() => _quickProfile = v ?? ''),
                ),
                const SizedBox(height: 9),
                Directionality(
                  textDirection: TextDirection.ltr,
                  child: TextField(
                    controller: _quickCodeCtrl,
                    enabled: !_quickCreating,
                    textCapitalization: TextCapitalization.characters,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: const InputDecoration(
                      labelText: 'اسم المستخدم / رمز الكرت',
                      hintText: 'مثال: 583921',
                      prefixIcon: Icon(Icons.confirmation_number_outlined),
                    ),
                  ),
                ),
                const SizedBox(height: 9),
                Directionality(
                  textDirection: TextDirection.ltr,
                  child: TextField(
                    controller: _quickPassCtrl,
                    enabled: !_quickCreating,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: const InputDecoration(
                      labelText: 'كلمة المرور (اختياري)',
                      hintText: 'اتركها فارغة لاستخدام الرمز نفسه',
                      prefixIcon: Icon(Icons.key_rounded),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                _HsBtn(
                  label: _quickCreating ? 'جارٍ إنشاء الكرت…' : 'إنشاء ومشاركة البطاقة',
                  icon: Icons.send_rounded,
                  primary: true,
                  gradient: pal.okGrad,
                  textColor: Colors.white,
                  loading: _quickCreating,
                  onTap: _runQuickCreate,
                ),
                if (_profiles.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text('أنشئ باقة واحدة على الأقل قبل إصدار الكرت.', style: TextStyle(color: pal.warn, fontSize: 11)),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          _FastCard(
            radius: 26,
            goldTint: true,
            padding: const EdgeInsets.all(15),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(gradient: pal.gold, borderRadius: BorderRadius.circular(14)),
                      child: Icon(Icons.precision_manufacturing_rounded, color: pal.gDark, size: 24),
                    ),
                    const SizedBox(width: 11),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('مصنع الكروت الاحترافي', style: TextStyle(color: pal.g1, fontSize: 16.5, fontWeight: FontWeight.w700)),
                          Text('توليد دفعات + طباعة A4 فاخرة + قيد محاسبي', style: TextStyle(color: pal.muted, fontSize: 11.5)),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),

                // 1. Profile Picker Chips
                Text('الباقة المستهدفة', style: TextStyle(color: pal.g2, fontSize: 12, fontWeight: FontWeight.w600)),
                const SizedBox(height: 6),
                if (_profiles.isEmpty)
                  Text('لا توجد باقات — أنشئ باقة من تبويب الباقات أولاً', style: TextStyle(color: pal.err, fontSize: 12))
                else
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: _profiles.map((p) {
                      final on = _facProfile == p.name;
                      return InkWell(
                        onTap: () {
                          _hTap();
                          setState(() => _facProfile = p.name);
                        },
                        borderRadius: BorderRadius.circular(11),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                          decoration: BoxDecoration(
                            gradient: on ? pal.gold : null,
                            color: on ? null : pal.pill,
                            borderRadius: BorderRadius.circular(11),
                            border: on ? null : Border.all(color: pal.g1.withAlpha(0x28)),
                          ),
                          child: _Ltr(
                            '${p.name}${p.rateLimit.isNotEmpty ? ' (${p.rateLimit})' : ''}',
                            style: TextStyle(color: on ? pal.gDark : pal.text, fontSize: 11.5, fontWeight: FontWeight.w700),
                          ),
                        ),
                      );
                    }).toList(),
                  ),

                const SizedBox(height: 12),

                // 2. Count Presets + Custom Count
                Text('عدد الكروت', style: TextStyle(color: pal.g2, fontSize: 12, fontWeight: FontWeight.w600)),
                const SizedBox(height: 6),
                Row(
                  children: [
                    for (final c in const [10, 25, 50, 100]) ...[
                      Expanded(
                        child: _choiceBtn('$c', _facCountCtrl.text.trim() == '$c', () => setState(() => _facCountCtrl.text = '$c'), pal),
                      ),
                      const SizedBox(width: 5),
                    ],
                    SizedBox(
                      width: 66,
                      height: 36,
                      child: Directionality(
                        textDirection: TextDirection.ltr,
                        child: TextField(
                          controller: _facCountCtrl,
                          keyboardType: TextInputType.number,
                          textAlign: TextAlign.center,
                          onChanged: (_) => setState(() {}),
                          style: TextStyle(color: pal.text, fontSize: 13, fontWeight: FontWeight.w700),
                          decoration: const InputDecoration(contentPadding: EdgeInsets.symmetric(horizontal: 6, vertical: 6)),
                        ),
                      ),
                    ),
                  ],
                ),

                const SizedBox(height: 12),

                // 3. Code Style & Length
                Text('نمط وطول الكود', style: TextStyle(color: pal.g2, fontSize: 12, fontWeight: FontWeight.w600)),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(child: _choiceBtn('أرقام موحّدة', _facStyle == 0, () => setState(() => _facStyle = 0), pal)),
                    const SizedBox(width: 6),
                    Expanded(child: _choiceBtn('حروف+أرقام', _facStyle == 1, () => setState(() => _facStyle = 1), pal)),
                    const SizedBox(width: 6),
                    Expanded(child: _choiceBtn('اسم+كلمة سر', _facStyle == 2, () => setState(() => _facStyle = 2), pal)),
                  ],
                ),
                const SizedBox(height: 7),
                Row(
                  children: [
                    for (final l in const [5, 6, 7, 8]) ...[
                      Expanded(child: _choiceBtn('$l خانات', _facLen == l, () => setState(() => _facLen = l), pal)),
                      if (l != 8) const SizedBox(width: 6),
                    ],
                  ],
                ),

                const SizedBox(height: 12),

                // 4. Quota (MB/GB) & Time Limit
                Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: Directionality(
                        textDirection: TextDirection.ltr,
                        child: TextField(
                          controller: _facQuotaCtrl,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          style: TextStyle(color: pal.text, fontSize: 13.5),
                          decoration: const InputDecoration(labelText: 'حجم البيانات (فارغ=مفتوح)'),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    _choiceBtn('MB', _facQuotaUnit == 'M', () => setState(() => _facQuotaUnit = 'M'), pal, width: 46),
                    const SizedBox(width: 5),
                    _choiceBtn('GB', _facQuotaUnit == 'G', () => setState(() => _facQuotaUnit = 'G'), pal, width: 46),
                  ],
                ),
                const SizedBox(height: 8),
                SizedBox(
                  height: 30,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    children: [
                      for (final t in const [('', 'وقت مفتوح'), ('1h', '1 ساعة'), ('3h', '3 ساعات'), ('12h', '12 ساعة'), ('1d', '1 يوم'), ('3d', '3 أيام'), ('7d', 'أسبوع'), ('30d', 'شهر')])
                        _pill(t.$2, _facTimeLimit == t.$1, () => setState(() => _facTimeLimit = t.$1), pal),
                    ],
                  ),
                ),

                const SizedBox(height: 12),

                // 5. Prefix + Price + Batch/Seller Tag
                Row(
                  children: [
                    Expanded(
                      child: Directionality(
                        textDirection: TextDirection.ltr,
                        child: TextField(controller: _facPrefixCtrl, style: TextStyle(color: pal.text, fontSize: 13), decoration: const InputDecoration(labelText: 'بادئة (مثال SF-)')),
                      ),
                    ),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Directionality(
                        textDirection: TextDirection.ltr,
                        child: TextField(
                          controller: _facPriceCtrl,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          style: TextStyle(color: pal.text, fontSize: 13),
                          decoration: const InputDecoration(labelText: 'سعر الكرت (\$)'),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _facBatchCtrl,
                  style: TextStyle(color: pal.text, fontSize: 13),
                  decoration: const InputDecoration(labelText: 'اسم الدفعة / المندوب (اختياري)'),
                ),

                const SizedBox(height: 14),

                if (_facGenerating) ...[
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('جارٍ توليد وحفظ الكروت على الراوتر…', style: TextStyle(color: pal.g1, fontSize: 12, fontWeight: FontWeight.w600)),
                      _Ltr('$_facDone / $_facTotal', style: TextStyle(color: pal.text, fontSize: 12, fontWeight: FontWeight.w700)),
                    ],
                  ),
                  const SizedBox(height: 6),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(99),
                    child: LinearProgressIndicator(
                      value: _facTotal > 0 ? (_facDone / _facTotal).clamp(0.0, 1.0) : null,
                      minHeight: 6,
                      backgroundColor: const Color(0x1AFFFFFF),
                      color: pal.g1,
                    ),
                  ),
                  const SizedBox(height: 10),
                ],

                _HsBtn(
                  label: _facGenerating ? 'جارٍ التوليد…' : 'توليد الدفعة الآن',
                  icon: Icons.auto_awesome_rounded,
                  primary: true,
                  loading: _facGenerating,
                  onTap: _runFactoryGenerate,
                ),
              ],
            ),
          ),

          // Post-Generation Instant Studio
          if (_lastGenerated.isNotEmpty) ...[
            const SizedBox(height: 14),
            _FastCard(
              radius: 24,
              accentStripe: pal.ok,
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'الدفعة الجاهزة (${_lastGenerated.length} كرت • ${_lastGenerated.first.batchTag})',
                    style: TextStyle(color: pal.ok, fontSize: 14.5, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 10),
                  _HsBtn(
                    label: 'تصدير ورقة طباعة A4 جاهزة (30 كرت/صفحة)',
                    icon: Icons.print_rounded,
                    primary: true,
                    onTap: () => _exportPrintableA4Html(
                      context: context,
                      cards: _lastGenerated,
                      networkName: _networkName,
                      titleTag: _lastGenerated.first.batchTag,
                    ),
                  ),
                  const SizedBox(height: 8),
                  _HsBtn(
                    label: 'مشاركة الدفعة (واتساب وغيره)',
                    icon: Icons.share_rounded,
                    gradient: pal.okGrad,
                    textColor: Colors.white,
                    onTap: () async {
                      final txt = '🎟 كروت إنترنت $_networkName\n'
                          'الدفعة: ${_lastGenerated.first.batchTag}\n'
                          'العدد: ${_lastGenerated.length}\n\n'
                          '${_lastGenerated.map((c) => c.password == c.code ? c.code : '${c.code} | ${c.password}').join('\n')}';
                      await Share.share(txt, subject: 'كروت $_networkName');
                    },
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: _HsBtn(
                          label: 'نسخ للواتساب',
                          icon: Icons.copy_rounded,
                          onTap: () async {
                            final txt = '🎟 دفعة كروت $_networkName (${_lastGenerated.first.batchTag}):\n'
                                '${_lastGenerated.map((c) => c.password == c.code ? c.code : '${c.code} | ${c.password}').join('\n')}';
                            await copyToClipboard(txt);
                            if (mounted) showNovaToast(context, 'تم نسخ ${_lastGenerated.length} كرت للواتساب ✓');
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _HsBtn(
                          label: 'تصدير CSV',
                          icon: Icons.table_chart_outlined,
                          onTap: () async {
                            final csv = StringBuffer('Code,Password,Profile,Quota,Time,Batch,Price\n');
                            for (final c in _lastGenerated) {
                              csv.writeln('${c.code},${c.password},${c.profile},${c.quotaLabel},${c.timeLabel},${c.batchTag},${c.price}');
                            }
                            final dir = await getTemporaryDirectory();
                            final f = File('${dir.path}/nova_${_lastGenerated.first.batchTag}.csv');
                            await f.writeAsString(csv.toString());
                            await Share.shareXFiles([XFile(f.path)], text: 'ملف CSV كروت $_networkName');
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  _HsBtn(
                    label: 'قيد قيمة الدفعة بالصندوق (${(_lastGenerated.first.price * _lastGenerated.length).toStringAsFixed(1)}\$)',
                    icon: Icons.account_balance_wallet_outlined,
                    gradient: pal.okGrad,
                    textColor: Colors.white,
                    onTap: _recordBatchToBilling,
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // HELPER MICRO-WIDGETS
  // ---------------------------------------------------------------------------

  Widget _kpi(String label, String val, String sub, IconData icon, Color col, bool active, VoidCallback onTap, NovaPalette pal) {
    return Expanded(
      child: _FastCard(
        radius: 17,
        goldTint: active,
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 10),
        onTap: onTap,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 14, color: active ? pal.gDark : col),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: active ? pal.gDark : pal.text, fontSize: 10.5, fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 5),
            _Ltr(val, style: TextStyle(color: active ? pal.gDark : col, fontSize: 21, fontWeight: FontWeight.w900, height: 1.0)),
            const SizedBox(height: 3),
            Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: active ? pal.gDark.withAlpha(0xCC) : pal.muted, fontSize: 9.5, fontWeight: FontWeight.w500)),
          ],
        ),
      ),
    );
  }

  Widget _tabChip(int idx, String label, IconData icon, NovaPalette pal) {
    final on = _tab == idx;
    return Expanded(
      child: InkWell(
        onTap: () => _switchTab(idx),
        borderRadius: BorderRadius.circular(13),
        child: Container(
          height: 48,
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 8),
          decoration: BoxDecoration(
            gradient: on ? pal.gold : null,
            borderRadius: BorderRadius.circular(13),
            border: on ? null : Border.all(color: Colors.transparent),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 17, color: on ? pal.gDark : pal.muted),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: on ? pal.gDark : pal.text, fontSize: 10.5, fontWeight: FontWeight.w800),
                ),
              ),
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
          child: Center(
            child: Text(label, style: TextStyle(color: on ? pal.gDark : pal.muted, fontSize: subtle ? 10.5 : 11, fontWeight: FontWeight.w600)),
          ),
        ),
      ),
    );
  }

  Widget _segOption(String label, bool on, Color col, VoidCallback onTap, NovaPalette pal) {
    return Expanded(
      child: InkWell(
        onTap: () {
          _hTap();
          onTap();
        },
        borderRadius: BorderRadius.circular(13),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 9),
          decoration: BoxDecoration(
            color: on ? col.withAlpha(0x2A) : pal.pill,
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: on ? col : pal.g1.withAlpha(0x20)),
          ),
          child: Center(
            child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: on ? col : pal.muted, fontSize: 11.5, fontWeight: FontWeight.w700)),
          ),
        ),
      ),
    );
  }

  Widget _choiceBtn(String label, bool on, VoidCallback onTap, NovaPalette pal, {double? width}) {
    return InkWell(
      onTap: () {
        _hTap();
        onTap();
      },
      borderRadius: BorderRadius.circular(11),
      child: Container(
        width: width,
        height: 36,
        decoration: BoxDecoration(
          gradient: on ? pal.gold : null,
          color: on ? null : pal.pill,
          borderRadius: BorderRadius.circular(11),
          border: on ? null : Border.all(color: pal.g1.withAlpha(0x24)),
        ),
        child: Center(
          child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: on ? pal.gDark : pal.muted, fontSize: 11.5, fontWeight: FontWeight.w700)),
        ),
      ),
    );
  }

  Widget _tag(String txt, Color col, NovaPalette pal, {bool ltr = false}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: pal.pill, borderRadius: BorderRadius.circular(8), border: Border.all(color: col.withAlpha(0x35))),
      child: ltr
          ? _Ltr(txt, style: TextStyle(color: col, fontSize: 10.5, fontWeight: FontWeight.w600))
          : Text(txt, style: TextStyle(color: col, fontSize: 10.5, fontWeight: FontWeight.w600)),
    );
  }

  Widget _smallPillBtn(String label, IconData icon, Color col, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(11),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 6),
        decoration: BoxDecoration(color: col.withAlpha(0x20), borderRadius: BorderRadius.circular(11), border: Border.all(color: col.withAlpha(0x45))),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, color: col, size: 14),
            const SizedBox(width: 4),
            Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: col, fontSize: 11, fontWeight: FontWeight.w700))),
          ],
        ),
      ),
    );
  }

  Widget _miniAction(String label, IconData icon, VoidCallback onTap, NovaPalette pal, {bool danger = false}) {
    final col = danger ? pal.err : pal.g1;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
        decoration: BoxDecoration(color: col.withAlpha(0x22), borderRadius: BorderRadius.circular(10)),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: col, size: 13.5),
            const SizedBox(width: 3),
            Text(label, style: TextStyle(color: col, fontSize: 10.5, fontWeight: FontWeight.w700)),
          ],
        ),
      ),
    );
  }
}

/* ============================================================================
 * ZERO-OVERDRAW LUXURY CARD (Same metallic aesthetic, 0 ClipRRect / 0 double blur)
 * ==========================================================================*/

class _FastCard extends StatelessWidget {
  final Widget child;
  final double radius;
  final EdgeInsetsGeometry padding;
  final bool goldTint;
  final Color? accentStripe;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  const _FastCard({
    required this.child,
    this.radius = 22,
    this.padding = const EdgeInsets.all(14),
    this.goldTint = false,
    this.accentStripe,
    this.onTap,
    this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    final p = NovaThemeScope.of(context);
    final stripe = accentStripe;

    final Widget inner = stripe == null
        ? Padding(padding: padding, child: child)
        : Stack(
            fit: StackFit.passthrough,
            children: [
              Padding(padding: padding.add(const EdgeInsets.only(right: 6)), child: child),
              Positioned(
                top: 12,
                bottom: 12,
                right: 2,
                width: 3.5,
                child: DecoratedBox(
                  decoration: BoxDecoration(color: stripe, borderRadius: BorderRadius.circular(4)),
                ),
              ),
            ],
          );

    final box = DecoratedBox(
      decoration: BoxDecoration(
        gradient: goldTint ? p.cardGoldBg : p.cardBg,
        borderRadius: BorderRadius.circular(radius),
        boxShadow: novaDepth(p),
        border: Border.all(
          color: goldTint ? p.g1.withAlpha(0x52) : p.g1.withAlpha(0x28),
          width: 1,
        ),
      ),
      child: inner,
    );

    if (onTap == null && onLongPress == null) return box;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        borderRadius: BorderRadius.circular(radius),
        child: box,
      ),
    );
  }
}

/* ============================================================================
 * ZERO-LAG PERFORATED VOUCHER TICKET CARD (100% Pre-computed Fields!)
 * ==========================================================================*/

class _VoucherTicketCard extends StatelessWidget {
  final _HsUser user;
  final bool selectMode;
  final bool checked;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final VoidCallback onVipPng;
  final VoidCallback onCopy;

  const _VoucherTicketCard({
    required this.user,
    required this.selectMode,
    required this.checked,
    required this.onTap,
    required this.onLongPress,
    required this.onVipPng,
    required this.onCopy,
  });

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    late final Color col;
    late final String statusLbl;
    switch (user.state) {
      case _CardState.active:
        col = pal.ok;
        statusLbl = 'متصل الآن';
      case _CardState.fresh:
        col = pal.g1;
        statusLbl = 'جديد جاهز';
      case _CardState.inUse:
        col = pal.sky;
        statusLbl = 'قيد الاستهلاك';
      case _CardState.spent:
        col = pal.err;
        statusLbl = 'منتهي';
      case _CardState.disabled:
        col = pal.muted;
        statusLbl = 'معطّل';
    }

    final hasDataBar = user.dataRatio != null;
    final hasTimeBar = user.timeRatio != null;
    final samePass = user.password.isEmpty || user.password == user.name;

    return RepaintBoundary(
      child: Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: _FastCard(
          radius: 22,
          goldTint: checked || user.state == _CardState.fresh,
          accentStripe: col,
          padding: const EdgeInsets.fromLTRB(12, 11, 12, 11),
          onTap: onTap,
          onLongPress: onLongPress,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  if (selectMode) ...[
                    Icon(checked ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded, color: checked ? pal.g1 : pal.muted, size: 22),
                    const SizedBox(width: 8),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: _Ltr(
                                user.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: pal.text, fontSize: 16.5, fontWeight: FontWeight.w800, letterSpacing: 1.1),
                              ),
                            ),
                            if (!samePass) ...[
                              const SizedBox(width: 6),
                              _Ltr('• ${user.password}', style: TextStyle(color: pal.muted, fontSize: 12)),
                            ],
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          user.subtitleText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: pal.muted, fontSize: 11.5),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
                    decoration: BoxDecoration(color: col.withAlpha(0x24), borderRadius: BorderRadius.circular(99)),
                    child: Text(statusLbl, style: TextStyle(color: col, fontSize: 10.5, fontWeight: FontWeight.w700)),
                  ),
                ],
              ),

              if (hasDataBar || hasTimeBar) ...[
                const SizedBox(height: 9),
                Row(
                  children: [
                    if (hasDataBar)
                      Expanded(
                        child: _miniBar(
                          user.dataBarLabel,
                          user.dataRatio!,
                          user.dataRatio! >= 0.9 ? pal.err : pal.g1,
                          pal,
                        ),
                      ),
                    if (hasDataBar && hasTimeBar) const SizedBox(width: 10),
                    if (hasTimeBar)
                      Expanded(
                        child: _miniBar(
                          user.timeBarLabel,
                          user.timeRatio!,
                          user.timeRatio! >= 0.9 ? pal.err : pal.sky,
                          pal,
                        ),
                      ),
                  ],
                ),
              ] else if (user.usageFallbackLabel.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(user.usageFallbackLabel, style: TextStyle(color: pal.sub, fontSize: 11)),
              ],

              const SizedBox(height: 9),
              Row(
                children: [
                  Expanded(
                    child: InkWell(
                      onTap: onVipPng,
                      borderRadius: BorderRadius.circular(11),
                      child: Container(
                        padding: const EdgeInsets.symmetric(vertical: 6.5),
                        decoration: BoxDecoration(gradient: pal.gold, borderRadius: BorderRadius.circular(11)),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.qr_code_2_rounded, color: pal.gDark, size: 15),
                            const SizedBox(width: 5),
                            Text('بطاقة VIP صورة', style: TextStyle(color: pal.gDark, fontSize: 11.5, fontWeight: FontWeight.w800)),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 7),
                  InkWell(
                    onTap: onCopy,
                    borderRadius: BorderRadius.circular(11),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6.5),
                      decoration: BoxDecoration(color: pal.pill, borderRadius: BorderRadius.circular(11), border: Border.all(color: pal.g1.withAlpha(0x2A))),
                      child: Row(
                        children: [
                          Icon(Icons.copy_rounded, color: pal.g1, size: 14),
                          const SizedBox(width: 4),
                          Text('نسخ', style: TextStyle(color: pal.text, fontSize: 11.5, fontWeight: FontWeight.w600)),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _miniBar(String label, double ratio, Color col, NovaPalette pal) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Ltr(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.muted, fontSize: 10)),
        const SizedBox(height: 4),
        Container(
          height: 5,
          decoration: BoxDecoration(color: const Color(0x18FFFFFF), borderRadius: BorderRadius.circular(99)),
          alignment: AlignmentDirectional.centerStart,
          child: FractionallySizedBox(
            widthFactor: ratio.clamp(0.03, 1.0),
            child: DecoratedBox(
              decoration: BoxDecoration(color: col, borderRadius: BorderRadius.circular(99)),
            ),
          ),
        ),
      ],
    );
  }
}

/* ============================================================================
 * VOUCHER ACTIONS BOTTOM SHEET (Reset Counters, Kick, Enable/Disable, Delete)
 * ==========================================================================*/

class _VoucherActionSheet extends StatefulWidget {
  final _HsUser user;
  final VoidCallback onShowVipCard;
  final VoidCallback onChanged;

  const _VoucherActionSheet({
    required this.user,
    required this.onShowVipCard,
    required this.onChanged,
  });

  @override
  State<_VoucherActionSheet> createState() => _VoucherActionSheetState();
}

class _VoucherActionSheetState extends State<_VoucherActionSheet> {
  bool _busy = false;

  Future<void> _exec(String path, Map<String, String> params, String okMsg) async {
    if (_busy) return;
    setState(() => _busy = true);
    final r = await MikroTikClient.instance.command(path, params);
    if (!mounted) return;
    setState(() => _busy = false);
    showNovaToast(context, r.ok ? okMsg : r.error, error: !r.ok);
    if (r.ok) {
      Navigator.of(context).pop();
      widget.onChanged();
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final u = widget.user;
    return Container(
      padding: EdgeInsets.fromLTRB(18, 12, 18, 22 + MediaQuery.paddingOf(context).bottom),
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
          _Ltr(u.name, style: TextStyle(color: pal.g1, fontSize: 20, fontWeight: FontWeight.w800, letterSpacing: 1.2)),
          Text(
            'الباقة: ${u.profile}${u.mac.isNotEmpty ? ' • MAC: ${u.mac}' : ''}',
            style: TextStyle(color: pal.muted, fontSize: 12),
          ),
          const SizedBox(height: 14),
          _HsBtn(label: 'إصدار بطاقة VIP كصورة PNG للواتساب', icon: Icons.qr_code_2_rounded, primary: true, onTap: widget.onShowVipCard),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: _HsBtn(
                  label: 'تصفير العدادات',
                  icon: Icons.restart_alt_rounded,
                  loading: _busy,
                  onTap: () => _exec('/ip/hotspot/user/reset-counters', {'.id': u.id}, 'تم تصفير استهلاك الكرت ✓'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _HsBtn(
                  label: u.disabled ? 'تفعيل الكرت' : 'تعطيل الكرت',
                  icon: u.disabled ? Icons.play_arrow_rounded : Icons.pause_rounded,
                  loading: _busy,
                  onTap: () => _exec('/ip/hotspot/user/set', {'.id': u.id, 'disabled': u.disabled ? 'no' : 'yes'}, u.disabled ? 'تم تفعيل الكرت ✓' : 'تم تعطيل الكرت ✓'),
                ),
              ),
            ],
          ),
          if (u.mac.isNotEmpty) ...[
            const SizedBox(height: 8),
            _HsBtn(
              label: 'فك ارتباط MAC (${u.mac})',
              icon: Icons.phonelink_erase_rounded,
              loading: _busy,
              onTap: () => _exec('/ip/hotspot/user/set', {'.id': u.id, 'mac-address': '00:00:00:00:00:00'}, 'تم فك ارتباط الـ MAC ✓'),
            ),
          ],
          const SizedBox(height: 8),
          _HsBtn(
            label: 'حذف الكرت نهائياً',
            icon: Icons.delete_outline_rounded,
            danger: true,
            loading: _busy,
            onTap: () => _exec('/ip/hotspot/user/remove', {'.id': u.id}, 'تم حذف الكرت ${u.name} ✓'),
          ),
        ],
      ),
    );
  }
}

/* ============================================================================
 * PROFILE BUILDER SHEET (CREATE / EDIT / DELETE HOTSPOT USER PROFILE)
 * ==========================================================================*/

class _ProfileEditorSheet extends StatefulWidget {
  final _HsProfile? existing;
  final VoidCallback onSaved;

  const _ProfileEditorSheet({this.existing, required this.onSaved});

  @override
  State<_ProfileEditorSheet> createState() => _ProfileEditorSheetState();
}

class _ProfileEditorSheetState extends State<_ProfileEditorSheet> {
  late final TextEditingController _nameCtrl;
  late final TextEditingController _rateCtrl;
  late final TextEditingController _sharedCtrl;
  late final TextEditingController _sessCtrl;
  late bool _macCookie;
  bool _busy = false;

  static const _ratePresets = ['1M/1M', '2M/2M', '4M/4M', '6M/6M', '8M/8M', '12M/12M', '20M/20M'];

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _nameCtrl = TextEditingController(text: e?.name ?? '');
    _rateCtrl = TextEditingController(text: e?.rateLimit ?? '4M/4M');
    _sharedCtrl = TextEditingController(text: e?.sharedUsers ?? '1');
    _sessCtrl = TextEditingController(text: e?.sessionTimeout ?? '');
    _macCookie = e?.addMacCookie ?? true;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _rateCtrl.dispose();
    _sharedCtrl.dispose();
    _sessCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _nameCtrl.text.trim();
    if (name.isEmpty) {
      showNovaToast(context, 'أدخل اسم الباقة أولاً', error: true);
      return;
    }
    setState(() => _busy = true);
    final params = <String, String>{
      'name': name,
      'rate-limit': _rateCtrl.text.trim(),
      'shared-users': _sharedCtrl.text.trim().isNotEmpty ? _sharedCtrl.text.trim() : '1',
      'add-mac-cookie': _macCookie ? 'yes' : 'no',
      if (_sessCtrl.text.trim().isNotEmpty) 'session-timeout': _sessCtrl.text.trim(),
    };
    final existing = widget.existing;
    final res = existing == null
        ? await MikroTikClient.instance.command('/ip/hotspot/user/profile/add', params)
        : await MikroTikClient.instance.command('/ip/hotspot/user/profile/set', {'.id': existing.id, ...params});
    if (!mounted) return;
    setState(() => _busy = false);
    showNovaToast(context, res.ok ? 'تم حفظ الباقة $name ✓' : res.error, error: !res.ok);
    if (res.ok) {
      Navigator.of(context).pop();
      widget.onSaved();
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final isEdit = widget.existing != null;
    return Container(
      padding: EdgeInsets.fromLTRB(18, 12, 18, 22 + MediaQuery.of(context).viewInsets.bottom + MediaQuery.paddingOf(context).bottom),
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
            const SizedBox(height: 14),
            Text(isEdit ? 'تعديل الباقة (${widget.existing!.name})' : 'إنشاء باقة هوتسبوت جديدة', style: TextStyle(color: pal.g1, fontSize: 17.5, fontWeight: FontWeight.w700)),
            const SizedBox(height: 12),
            TextField(controller: _nameCtrl, style: TextStyle(color: pal.text), decoration: const InputDecoration(labelText: 'اسم الباقة (مثال: 4M-VIP)')),
            const SizedBox(height: 10),
            Directionality(
              textDirection: TextDirection.ltr,
              child: TextField(controller: _rateCtrl, style: TextStyle(color: pal.text), decoration: const InputDecoration(labelText: 'Rate Limit (rx/tx)')),
            ),
            const SizedBox(height: 7),
            SizedBox(
              height: 30,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: _ratePresets.map((rp) {
                  final on = _rateCtrl.text.trim() == rp;
                  return Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: InkWell(
                      onTap: () => setState(() => _rateCtrl.text = rp),
                      borderRadius: BorderRadius.circular(99),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        decoration: BoxDecoration(
                          gradient: on ? pal.gold : null,
                          color: on ? null : pal.pill,
                          borderRadius: BorderRadius.circular(99),
                          border: on ? null : Border.all(color: pal.g1.withAlpha(0x28)),
                        ),
                        child: Center(child: _Ltr(rp, style: TextStyle(color: on ? pal.gDark : pal.g1, fontSize: 11, fontWeight: FontWeight.w700))),
                      ),
                    ),
                  );
                }).toList(),
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: Directionality(
                    textDirection: TextDirection.ltr,
                    child: TextField(controller: _sharedCtrl, keyboardType: TextInputType.number, style: TextStyle(color: pal.text), decoration: const InputDecoration(labelText: 'Shared Users')),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Directionality(
                    textDirection: TextDirection.ltr,
                    child: TextField(controller: _sessCtrl, style: TextStyle(color: pal.text), decoration: const InputDecoration(labelText: 'Session Timeout (1d)')),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              activeTrackColor: pal.g2,
              title: Text('تفعيل MAC Cookie (دخول تلقائي مريح)', style: TextStyle(color: pal.text, fontSize: 13)),
              value: _macCookie,
              onChanged: (v) => setState(() => _macCookie = v),
            ),
            const SizedBox(height: 8),
            _HsBtn(label: isEdit ? 'حفظ التعديلات' : 'إنشاء الباقة على الراوتر', icon: Icons.check_rounded, primary: true, loading: _busy, onTap: _save),
            if (isEdit && widget.existing!.name != 'default') ...[
              const SizedBox(height: 8),
              _HsBtn(
                label: 'حذف هذه الباقة',
                icon: Icons.delete_outline_rounded,
                danger: true,
                loading: _busy,
                onTap: () async {
                  setState(() => _busy = true);
                  final r = await MikroTikClient.instance.command('/ip/hotspot/user/profile/remove', {'.id': widget.existing!.id});
                  if (!mounted) return;
                  setState(() => _busy = false);
                  showNovaToast(context, r.ok ? 'تم حذف الباقة ✓' : r.error, error: !r.ok);
                  if (r.ok) {
                    Navigator.of(context).pop();
                    widget.onSaved();
                  }
                },
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/* ============================================================================
 * EXECUTIVE 3.0x PNG VIP VOUCHER CARD DESIGNER (READY FOR WHATSAPP!)
 * ==========================================================================*/

class _VipVoucherCardSheet extends StatefulWidget {
  final String networkName;
  final String code;
  final String password;
  final String profile;
  final String quotaLabel;
  final String timeLabel;
  final double price;
  final ValueChanged<String> onNetworkNameSaved;

  const _VipVoucherCardSheet({
    required this.networkName,
    required this.code,
    required this.password,
    required this.profile,
    required this.quotaLabel,
    required this.timeLabel,
    required this.price,
    required this.onNetworkNameSaved,
  });

  @override
  State<_VipVoucherCardSheet> createState() => _VipVoucherCardSheetState();
}

class _VipVoucherCardSheetState extends State<_VipVoucherCardSheet> {
  final GlobalKey _cardKey = GlobalKey();
  late final TextEditingController _netCtrl;
  bool _sharing = false;

  @override
  void initState() {
    super.initState();
    _netCtrl = TextEditingController(text: widget.networkName);
  }

  @override
  void dispose() {
    _netCtrl.dispose();
    super.dispose();
  }

  Future<void> _sharePng() async {
    if (_sharing) return;
    setState(() => _sharing = true);
    try {
      final net = _netCtrl.text.trim().isNotEmpty ? _netCtrl.text.trim() : widget.networkName;
      await RouterStore.setNetworkName(net);
      widget.onNetworkNameSaved(net);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      final boundary = _cardKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) return;
      final img = await boundary.toImage(pixelRatio: 3.0);
      final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
      if (bytes == null) return;
      final png = bytes.buffer.asUint8List();
      final caption = '🎟 بطاقة إنترنت $net\nالكود: ${widget.code}${widget.password != widget.code && widget.password.isNotEmpty ? '\nكلمة السر: ${widget.password}' : ''}\nالباقة: ${widget.profile}';
      final ok = await sharePngBytes(png, 'voucher_${widget.code}.png', caption: caption);
      if (!ok && mounted) {
        await copyToClipboard(caption);
        showNovaToast(context, 'تم نسخ بيانات البطاقة نصياً ✓');
      }
    } catch (_) {
      if (mounted) showNovaToast(context, 'تعذر تصدير الصورة — تم النسخ', error: true);
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final samePass = widget.password.isEmpty || widget.password == widget.code;
    final netLabel = _netCtrl.text.trim().isNotEmpty ? _netCtrl.text.trim() : widget.networkName;

    return Container(
      padding: EdgeInsets.fromLTRB(18, 12, 18, 22 + MediaQuery.of(context).viewInsets.bottom + MediaQuery.paddingOf(context).bottom),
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
            const SizedBox(height: 14),
            Text('بطاقة هوتسبوت VIP (PNG 3x)', style: TextStyle(color: pal.g1, fontSize: 17.5, fontWeight: FontWeight.w700)),
            const SizedBox(height: 10),
            TextField(
              controller: _netCtrl,
              onChanged: (_) => setState(() {}),
              style: TextStyle(color: pal.text, fontSize: 13.5),
              decoration: const InputDecoration(labelText: 'اسم الشبكة الظاهر على البطاقة'),
            ),
            const SizedBox(height: 14),

            // High-Res Exportable Luxury Metallic Voucher Card
            RepaintBoundary(
              key: _cardKey,
              child: Container(
                padding: const EdgeInsets.all(1.5),
                decoration: BoxDecoration(
                  gradient: pal.gold,
                  borderRadius: BorderRadius.circular(24),
                ),
                child: Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    gradient: pal.cardGoldBg,
                    borderRadius: BorderRadius.circular(22.5),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 42,
                            height: 42,
                            decoration: BoxDecoration(gradient: pal.gold, borderRadius: BorderRadius.circular(13)),
                            child: Icon(Icons.wifi_rounded, color: pal.gDark, size: 23),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                _Ltr(netLabel, style: TextStyle(color: pal.g1, fontSize: 18, fontWeight: FontWeight.w800)),
                                Text('بطاقة دخول إنترنت فائق السرعة', style: TextStyle(color: pal.muted, fontSize: 11)),
                              ],
                            ),
                          ),
                          if (widget.price > 0)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                              decoration: BoxDecoration(gradient: pal.gold, borderRadius: BorderRadius.circular(99)),
                              child: _Ltr(
                                '${widget.price % 1 == 0 ? widget.price.toInt() : widget.price.toStringAsFixed(1)}\$',
                                style: TextStyle(color: pal.gDark, fontSize: 13.5, fontWeight: FontWeight.w900),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 16),

                      // Code Box + Deterministic Visual Matrix Art
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: pal.bg.withAlpha(0xD5),
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(color: pal.g1.withAlpha(0x45)),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text('رمز الدخول (CODE)', style: TextStyle(color: pal.muted, fontSize: 10.5, fontWeight: FontWeight.w600)),
                                  const SizedBox(height: 4),
                                  FittedBox(
                                    fit: BoxFit.scaleDown,
                                    alignment: AlignmentDirectional.centerStart,
                                    child: _Ltr(
                                      widget.code,
                                      style: TextStyle(color: pal.g0, fontSize: 28, fontWeight: FontWeight.w900, letterSpacing: 3.2),
                                    ),
                                  ),
                                  if (!samePass) ...[
                                    const SizedBox(height: 6),
                                    _Ltr('PASS: ${widget.password}', style: TextStyle(color: pal.g2, fontSize: 13, fontWeight: FontWeight.w700, letterSpacing: 1.5)),
                                  ],
                                ],
                              ),
                            ),
                            const SizedBox(width: 12),
                            Container(
                              width: 66,
                              height: 66,
                              padding: const EdgeInsets.all(5),
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: CustomPaint(painter: _VoucherMatrixPainter(widget.code)),
                            ),
                          ],
                        ),
                      ),

                      const SizedBox(height: 12),
                      Row(
                        children: [
                          _cardStat('الباقة', widget.profile, pal),
                          const SizedBox(width: 8),
                          _cardStat('البيانات', widget.quotaLabel, pal),
                          const SizedBox(width: 8),
                          _cardStat('الصلاحية', widget.timeLabel, pal),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),

            const SizedBox(height: 14),
            _HsBtn(
              label: 'مشاركة البطاقة كصورة VIP على واتساب',
              icon: Icons.share_rounded,
              gradient: pal.okGrad,
              textColor: Colors.white,
              loading: _sharing,
              onTap: _sharePng,
            ),
          ],
        ),
      ),
    );
  }

  Widget _cardStat(String k, String v, NovaPalette pal) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
        decoration: BoxDecoration(color: pal.pill, borderRadius: BorderRadius.circular(12), border: Border.all(color: pal.g1.withAlpha(0x22))),
        child: Column(
          children: [
            Text(k, style: TextStyle(color: pal.muted, fontSize: 9.5)),
            const SizedBox(height: 2),
            Text(v, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 11.5, fontWeight: FontWeight.w700)),
          ],
        ),
      ),
    );
  }
}

class _VoucherMatrixPainter extends CustomPainter {
  final String seed;
  _VoucherMatrixPainter(this.seed);

  @override
  void paint(Canvas canvas, Size size) {
    const n = 9;
    final cell = size.width / n;
    final dark = Paint()..color = const Color(0xFF1B1438);
    int h = 2166136261;
    for (final c in seed.codeUnits) {
      h = ((h ^ c) * 16777619) & 0x7FFFFFFF;
    }

    bool isFinder(int r, int c) {
      final tl = r < 3 && c < 3;
      final tr = r < 3 && c >= n - 3;
      final bl = r >= n - 3 && c < 3;
      return tl || tr || bl;
    }

    for (int r = 0; r < n; r++) {
      for (int c = 0; c < n; c++) {
        bool on;
        if (isFinder(r, c)) {
          final lr = r >= n - 3 ? r - (n - 3) : r;
          final lc = c >= n - 3 ? c - (n - 3) : c;
          on = lr == 0 || lr == 2 || lc == 0 || lc == 2 || (lr == 1 && lc == 1);
        } else {
          h = ((h * 1103515245) + 12345) & 0x7FFFFFFF;
          on = (h >> 16) % 2 == 0;
        }
        if (on) {
          canvas.drawRRect(
            RRect.fromRectAndRadius(Rect.fromLTWH(c * cell + 0.5, r * cell + 0.5, cell - 1, cell - 1), const Radius.circular(1.2)),
            dark,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _VoucherMatrixPainter old) => old.seed != seed;
}

/* ============================================================================
 * COMPACT LUXURY MICRO-CONTROLS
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
  final bool gold;
  final bool warn;
  final String? badge;
  final VoidCallback? onTap;
  const _TopBtn({required this.icon, this.gold = false, this.warn = false, this.badge, this.onTap});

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
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Container(
            width: 37,
            height: 37,
            decoration: BoxDecoration(
              gradient: gold ? pal.gold : (warn ? null : pal.cardBg),
              color: warn ? pal.warnBg : null,
              borderRadius: BorderRadius.circular(13),
              border: gold ? null : Border.all(color: warn ? pal.warn.withAlpha(0x88) : pal.g1.withAlpha(0x32)),
              boxShadow: gold ? novaDepth(pal, lift: .5) : null,
            ),
            child: Icon(icon, size: 18.5, color: gold ? pal.gDark : (warn ? pal.warn : pal.g1)),
          ),
          if (badge != null && badge!.isNotEmpty)
            Positioned(
              top: -4,
              left: -4,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(color: pal.err, borderRadius: BorderRadius.circular(99)),
                child: _Ltr(badge!, style: const TextStyle(color: Colors.white, fontSize: 9, fontWeight: FontWeight.w800)),
              ),
            ),
        ],
      ),
    );
  }
}

class _HsBtn extends StatelessWidget {
  final String label;
  final IconData? icon;
  final bool primary;
  final bool danger;
  final bool loading;
  final Gradient? gradient;
  final Color? textColor;
  final VoidCallback? onTap;

  const _HsBtn({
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
        borderRadius: BorderRadius.circular(16),
        child: Container(
          height: 45,
          decoration: BoxDecoration(
            gradient: grad,
            color: grad == null ? pal.pill : null,
            borderRadius: BorderRadius.circular(16),
            border: grad != null ? null : Border.all(color: danger ? pal.err.withAlpha(0x66) : pal.g1.withAlpha(0x30)),
            boxShadow: grad != null ? novaDepth(pal, lift: .6) : null,
          ),
          child: Center(
            child: loading
                ? SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.2, color: fg))
                : Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (icon != null) ...[Icon(icon, color: fg, size: 18), const SizedBox(width: 7)],
                        Flexible(
                          child: Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: fg, fontSize: 13.5, fontWeight: FontWeight.w700),
                          ),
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
 * V2 VALUE STRIP: المُباع والمخزون ونسبة البيع، محسوبة مباشرة من الكروت
 * ==========================================================================*/

class _ValueStrip extends StatelessWidget {
  final List<_HsUser> users;
  final NovaPalette pal;

  const _ValueStrip({required this.users, required this.pal});

  static String _money(double v) => v % 1 == 0 ? '${v.toInt()}\$' : '${v.toStringAsFixed(1)}\$';

  @override
  Widget build(BuildContext context) {
    double sold = 0;
    double stock = 0;
    int soldCount = 0;
    int total = 0;
    for (final u in users) {
      if (u.state == _CardState.disabled) continue;
      total++;
      if (u.state == _CardState.fresh) {
        stock += u.cardPrice;
      } else {
        soldCount++;
        sold += u.cardPrice;
      }
    }
    if (total == 0) return const SizedBox.shrink();
    final pct = (soldCount * 100 / total).round();
    final freshCount = total - soldCount;

    return Container(
      margin: const EdgeInsets.fromLTRB(14, 0, 14, 10),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 12),
      decoration: BoxDecoration(
        gradient: pal.cardGoldBg,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: pal.g1.withAlpha(0x33)),
        boxShadow: novaDepth(pal, lift: .7),
      ),
      child: Row(
        children: [
          _stat('المُباع', _money(sold), '$soldCount بطاقة', pal.ok),
          _sep(),
          _stat('المخزون', _money(stock), '$freshCount جاهزة', pal.g1),
          _sep(),
          _stat('نسبة البيع', '$pct%', 'من $total بطاقة', pal.sky),
        ],
      ),
    );
  }

  Widget _sep() => Container(width: 1, height: 34, color: pal.g1.withAlpha(0x26));

  Widget _stat(String label, String value, String sub, Color col) => Expanded(
        child: Column(
          children: [
            Text(label, style: TextStyle(color: pal.muted, fontSize: 10.5, fontWeight: FontWeight.w600)),
            const SizedBox(height: 3),
            _Ltr(value, style: TextStyle(color: col, fontSize: 16, fontWeight: FontWeight.w800)),
            const SizedBox(height: 1),
            Text(sub, style: TextStyle(color: pal.muted, fontSize: 10)),
          ],
        ),
      );
}
