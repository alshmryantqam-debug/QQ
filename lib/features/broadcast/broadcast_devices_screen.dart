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
/// NOVA WISP RF & DISH NOC COMMAND PRO
/// File: lib/features/broadcast/broadcast_devices_screen.dart
///
/// Carrier-grade WISP Radio, Dish & Backhaul Operations Center (UISP-grade):
///  • Zero toys / zero cartoon canvases — pure industrial NOC telemetry & control
///  • 5-Source Live Fusion Engine:
///      1) Pinned Custom Backhauls & Sectors (SharedPreferences)
///      2) /ip/neighbor/print (MNDP / LLDP / CDP discovery)
///      3) /ip/arp/print + deep WISP OUI detector (catches hidden Mimosa,
///         Ubiquiti LiteBeam/PowerBeam/Rocket, MikroTik, Cambium, Starlink)
///      4) /interface/print + /interface/ethernet/print (Port Speed, Cable
///         downgrade to 100Mbps detection, Link-Down flaps, RX/TX errors)
///      5) On-demand /interface/ethernet/monitor, cable-test & PoE Power-Cycle
///  • 3 Focused NOC Command Tabs:
///      0) Fleet Radar (أسطول الصحون): SLA Health HUD, 1-Tap Batch Sweep,
///         Smart Filters, Pin/Edit Radios, Instant Web UI & 1472B RF Stress
///      1) Ports & Cables (المنافذ والكوابل): Physical port matrix with link
///         speed audit, cable-test, SFP diagnostics, PoE reboot & port bounce
///      2) Hidden Dish Hunter (صائد المخفي): ARP WISP OUI detector + live
///         Router-side IP Subnet Sweeper to uncover unadvertised dishes
///  • Live NOC X-Ray Oscilloscope Sheet (tap any dish):
///      - Continuous 1s Ping & Jitter Bézier Oscilloscope
///      - Toggle Standard (56B) vs Heavy RF Frame Stress Test (1472B)
///      - Real-time Min / Avg / Max / Jitter / Packet Loss % + Smart Verdict
///  • 100% reactive to all 4 NovaThemePro palettes, zero-blur 120FPS rendering.
/// ============================================================================

const String _kPinnedDishesKey = 'nova_pinned_dishes_v3';

enum _RadioRole { mimosa, sector, liteBeam, powerBeam, mikrotik, starlink, other }

enum _DiscoverySrc { pinned, neighbor, arp }

const Map<String, String> _kWispOui = {
  // Mimosa Networks
  '20:B5:C6': 'Mimosa',
  '00:26:75': 'Mimosa',
  'F4:8E:09': 'Mimosa',
  // Ubiquiti / AirMAX / LiteBeam / PowerBeam / Rocket
  '00:15:6D': 'Ubiquiti',
  '00:27:22': 'Ubiquiti',
  '04:18:D6': 'Ubiquiti',
  '18:E8:29': 'Ubiquiti',
  '24:5A:4C': 'Ubiquiti',
  '24:A4:3C': 'Ubiquiti',
  '44:D9:E7': 'Ubiquiti',
  '68:72:51': 'Ubiquiti',
  '70:A7:41': 'Ubiquiti',
  '74:83:C2': 'Ubiquiti',
  '78:8A:20': 'Ubiquiti',
  '80:2A:A8': 'Ubiquiti',
  'AC:8B:A9': 'Ubiquiti',
  'B4:FB:E4': 'Ubiquiti',
  'DC:9F:DB': 'Ubiquiti',
  'E0:63:DA': 'Ubiquiti',
  'F0:9F:C2': 'Ubiquiti',
  'FC:EC:DA': 'Ubiquiti',
  // MikroTik
  '00:0C:42': 'MikroTik',
  '08:55:31': 'MikroTik',
  '18:FD:74': 'MikroTik',
  '2C:C8:1B': 'MikroTik',
  '48:8F:5A': 'MikroTik',
  '4C:5E:0C': 'MikroTik',
  '64:D1:54': 'MikroTik',
  '6C:3B:6B': 'MikroTik',
  '74:4D:28': 'MikroTik',
  'B8:69:F4': 'MikroTik',
  'C4:AD:34': 'MikroTik',
  'CC:2D:E0': 'MikroTik',
  'D4:01:C3': 'MikroTik',
  'D4:CA:6D': 'MikroTik',
  'DC:2C:6E': 'MikroTik',
  'E4:8D:8C': 'MikroTik',
  // Cambium Networks
  '00:04:56': 'Cambium',
  '58:C1:7A': 'Cambium',
  'BC:E6:7C': 'Cambium',
  // Starlink
  '74:24:9F': 'Starlink',
  '2C:E8:71': 'Starlink',
};

String _wispVendorOf(String mac, String platform, String board) {
  final clean = mac.trim().toUpperCase();
  if (clean.length >= 8) {
    final pfx = clean.substring(0, 8);
    final hit = _kWispOui[pfx];
    if (hit != null) return hit;
  }
  final all = '$platform $board'.toLowerCase();
  if (all.contains('mimosa') || all.contains('c5c') || all.contains('b5c') || all.contains('b11')) return 'Mimosa';
  if (all.contains('ubnt') || all.contains('ubiquiti') || all.contains('litebeam') || all.contains('powerbeam') || all.contains('rocket') || all.contains('airmax') || all.contains('nanobeam') || all.contains('nanostation')) return 'Ubiquiti';
  if (all.contains('mikrotik') || all.contains('routeros') || all.contains('lhg') || all.contains('sxt') || all.contains('mantbox')) return 'MikroTik';
  if (all.contains('cambium') || all.contains('epmp')) return 'Cambium';
  if (all.contains('starlink')) return 'Starlink';
  return vendorOfMac(clean);
}

bool _isWispVendorName(String v) {
  final l = v.toLowerCase();
  return l.contains('mimosa') ||
      l.contains('ubiquiti') ||
      l.contains('ubnt') ||
      l.contains('mikrotik') ||
      l.contains('cambium') ||
      l.contains('starlink');
}

_RadioRole _classifyRole(String identity, String board, String platform, String vendor) {
  final all = '$identity $board $platform $vendor'.toLowerCase();
  if (all.contains('mimosa') || all.contains('c5c') || all.contains('b5c') || all.contains('b11') || all.contains('a5c')) {
    return _RadioRole.mimosa;
  }
  if (all.contains('starlink') || all.contains('dishy')) {
    return _RadioRole.starlink;
  }
  if (all.contains('sector') || all.contains('rocket') || all.contains('prism') || all.contains('lap-') || all.contains('mantbox') || all.contains('omni') || all.contains('ap ')) {
    return _RadioRole.sector;
  }
  if (all.contains('litebeam') || all.contains('lbe') || all.contains('lhg') || all.contains('grid') || all.contains('m5') || all.contains('sxt')) {
    return _RadioRole.liteBeam;
  }
  if (all.contains('powerbeam') || all.contains('pbe') || all.contains('nanobeam') || all.contains('dish') || all.contains('airfiber') || all.contains('cambium')) {
    return _RadioRole.powerBeam;
  }
  if (all.contains('mikrotik') || all.contains('ccr') || all.contains('rb') || all.contains('crs')) {
    return _RadioRole.mikrotik;
  }
  return _RadioRole.other;
}

String _roleLabelAr(_RadioRole r) {
  switch (r) {
    case _RadioRole.mimosa:
      return 'سحب Mimosa';
    case _RadioRole.sector:
      return 'سكتور برج';
    case _RadioRole.liteBeam:
      return 'LiteBeam / شبكي';
    case _RadioRole.powerBeam:
      return 'PowerBeam / طبق';
    case _RadioRole.mikrotik:
      return 'MikroTik';
    case _RadioRole.starlink:
      return 'Starlink';
    case _RadioRole.other:
      return 'جهاز بث / CPE';
  }
}

IconData _roleIcon(_RadioRole r) {
  switch (r) {
    case _RadioRole.mimosa:
      return Icons.settings_input_antenna_rounded;
    case _RadioRole.sector:
      return Icons.cell_tower_rounded;
    case _RadioRole.liteBeam:
      return Icons.wifi_tethering_rounded;
    case _RadioRole.powerBeam:
      return Icons.radar_rounded;
    case _RadioRole.mikrotik:
      return Icons.router_rounded;
    case _RadioRole.starlink:
      return Icons.satellite_alt_rounded;
    case _RadioRole.other:
      return Icons.sensors_rounded;
  }
}

class _PinnedRadio {
  final String name;
  final String ip;
  final String iface;
  final String note;
  final _RadioRole role;
  final bool preferHttps;

  const _PinnedRadio({
    required this.name,
    required this.ip,
    required this.iface,
    required this.note,
    required this.role,
    required this.preferHttps,
  });

  Map<String, dynamic> toMap() => {
        'n': name,
        'ip': ip,
        'if': iface,
        'nt': note,
        'r': role.name,
        'hs': preferHttps,
      };

  factory _PinnedRadio.fromMap(Map<String, dynamic> m) {
    final rn = (m['r'] ?? '').toString();
    final role = _RadioRole.values.firstWhere((e) => e.name == rn, orElse: () => _RadioRole.mimosa);
    return _PinnedRadio(
      name: (m['n'] ?? '').toString(),
      ip: (m['ip'] ?? '').toString(),
      iface: (m['if'] ?? '').toString(),
      note: (m['nt'] ?? '').toString(),
      role: role,
      preferHttps: m['hs'] == true,
    );
  }
}

class _RadioNode {
  final String key;
  final String identity;
  final String ip;
  final String mac;
  final String iface;
  final String board;
  final String version;
  final String uptime;
  final String vendor;
  final String note;
  final _RadioRole role;
  final _DiscoverySrc source;
  final bool pinned;
  final bool preferHttps;
  final String searchKey;

  // Live probe telemetry
  double? avgMs;
  double? jitterMs;
  int? lossPct;
  bool lastHeavy;
  bool probing;
  final List<double> latencyHistory;

  _RadioNode({
    required this.key,
    required this.identity,
    required this.ip,
    required this.mac,
    required this.iface,
    required this.board,
    required this.version,
    required this.uptime,
    required this.vendor,
    required this.note,
    required this.role,
    required this.source,
    required this.pinned,
    required this.preferHttps,
    this.avgMs,
    this.jitterMs,
    this.lossPct,
    this.lastHeavy = false,
    this.probing = false,
    List<double>? history,
  })  : latencyHistory = history ?? <double>[],
        searchKey = '$identity $ip $mac $iface $board $vendor $note ${_roleLabelAr(role)}'.toLowerCase();

  String get displayName => identity.isNotEmpty ? identity : (ip.isNotEmpty ? ip : mac);

  bool get isOffline => lossPct != null && lossPct! >= 100;
  bool get isDegraded =>
      (lossPct != null && lossPct! > 0 && lossPct! < 100) ||
      (avgMs != null && avgMs! >= 25.0) ||
      (jitterMs != null && jitterMs! >= 10.0);
  bool get isHealthy => lossPct != null && lossPct == 0 && !isDegraded;
}

class _PortInfo {
  final String id;
  final String name;
  final String type;
  final bool running;
  final bool disabled;
  final String speed;
  final int linkDowns;
  final double rxBytes;
  final double txBytes;
  final int rxErrors;
  final int txErrors;

  const _PortInfo({
    required this.id,
    required this.name,
    required this.type,
    required this.running,
    required this.disabled,
    required this.speed,
    required this.linkDowns,
    required this.rxBytes,
    required this.txBytes,
    required this.rxErrors,
    required this.txErrors,
  });

  bool get isDowngraded100M => running && (speed.contains('100M') || speed.contains('10M')) && !speed.contains('1000') && !speed.contains('1G') && !speed.contains('10G');
  bool get hasErrors => rxErrors > 0 || txErrors > 0;
}

class _ProbeStat {
  final int sent;
  final int recv;
  final double avgMs;
  final double jitterMs;
  final int lossPct;
  final String error;

  const _ProbeStat({
    required this.sent,
    required this.recv,
    required this.avgMs,
    required this.jitterMs,
    required this.lossPct,
    this.error = '',
  });
}

Future<_ProbeStat> _probeRadio(String ip, {int count = 4, int size = 56, String interval = '220ms'}) async {
  final api = MikroTikClient.instance;
  final params = <String, String>{
    'address': ip,
    'count': '$count',
    'interval': interval,
    if (size > 64) 'size': '$size',
  };
  var r = await api.command('/ping', params, const Duration(seconds: 10));
  if (!r.ok && params.containsKey('interval')) {
    params.remove('interval');
    r = await api.command('/ping', params, const Duration(seconds: 10));
  }
  if (!r.ok) {
    return _ProbeStat(
      sent: count,
      recv: 0,
      avgMs: 0,
      jitterMs: 0,
      lossPct: 0,
      error: r.error.isNotEmpty ? r.error : 'تعذّر تنفيذ أمر Ping بالحجم المطلوب',
    );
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
  if (sent <= 0) sent = count;
  final loss = (((sent - recv) / sent) * 100).round().clamp(0, 100);
  if (times.isEmpty) {
    return _ProbeStat(sent: sent, recv: recv, avgMs: 0, jitterMs: 0, lossPct: loss);
  }
  double sum = 0;
  double jitterSum = 0;
  for (int i = 0; i < times.length; i++) {
    sum += times[i];
    if (i > 0) jitterSum += (times[i] - times[i - 1]).abs();
  }
  final avg = sum / times.length;
  final jit = times.length > 1 ? jitterSum / (times.length - 1) : 0.0;
  return _ProbeStat(sent: sent, recv: recv, avgMs: avg, jitterMs: jit, lossPct: loss);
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

class BroadcastDevicesScreen extends StatefulWidget {
  final bool autoLoad;
  const BroadcastDevicesScreen({super.key, this.autoLoad = true});

  @override
  State<BroadcastDevicesScreen> createState() => _BroadcastDevicesScreenState();
}

class _BroadcastDevicesScreenState extends State<BroadcastDevicesScreen> {
  // 0: Fleet Radar, 1: Ports & Cables, 2: Hidden Dish Hunter
  int _tab = 0;

  bool _loading = true;
  bool _sweepingAll = false;
  int _sweepDone = 0;
  int _sweepTotal = 0;
  String _error = '';

  List<_PinnedRadio> _pinned = [];
  List<_RadioNode> _nodes = [];
  List<_RadioNode> _hiddenArpOnly = [];
  List<_PortInfo> _ports = [];
  Map<String, _PortInfo> _portByName = {};

  // Tab 0 filters
  final _searchCtrl = TextEditingController();
  Timer? _searchDebounce;
  String _query = '';
  String _filter = 'all'; // all | pinned | mimosa | ubnt | mikrotik | arp | bad

  // Tab 2 Subnet Sweeper state
  final _subnetPrefixCtrl = TextEditingController(text: '192.168.1.');
  final _subnetStartCtrl = TextEditingController(text: '1');
  final _subnetEndCtrl = TextEditingController(text: '30');
  bool _subnetScanning = false;
  int _subnetDone = 0;
  int _subnetTotal = 0;
  List<_RadioNode> _subnetHits = [];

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
    _searchDebounce?.cancel();
    _searchCtrl.dispose();
    _subnetPrefixCtrl.dispose();
    _subnetStartCtrl.dispose();
    _subnetEndCtrl.dispose();
    super.dispose();
  }

  Future<void> _initAndLoad() async {
    await _loadPinned();
    if (!mounted) return;
    await _loadFleet();
  }

  Future<void> _loadPinned() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(_kPinnedDishesKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        final list = <_PinnedRadio>[];
        for (final item in decoded) {
          if (item is Map) {
            list.add(_PinnedRadio.fromMap(Map<String, dynamic>.from(item)));
          }
        }
        if (mounted) setState(() => _pinned = list);
      }
    } catch (_) {}
  }

  Future<bool> _savePinned() async {
    try {
      final sp = await SharedPreferences.getInstance();
      return await sp.setString(_kPinnedDishesKey, jsonEncode(_pinned.map((e) => e.toMap()).toList()));
    } catch (_) {
      return false;
    }
  }

  Future<void> _loadFleet() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = '';
    });
    final api = MikroTikClient.instance;
    try {
      // 1. Physical Interfaces & Ethernet Speed/Errors
      final ifRes = await api.command('/interface/print', {
        '.proplist': '.id,name,type,running,disabled,link-downs,rx-byte,tx-byte,rx-error,tx-error',
      });
      if (!ifRes.ok) {
        if (mounted) {
          setState(() {
            _error = ifRes.error;
            _loading = false;
          });
        }
        return;
      }
      final ethRes = await api.command('/interface/ethernet/print', {'.proplist': 'name,speed'});
      final nbrRes = await api.command('/ip/neighbor/print', {
        '.proplist': 'identity,address,address4,mac-address,interface,board,platform,version,uptime',
      });
      final arpRes = await api.command('/ip/arp/print', {
        '.proplist': 'address,mac-address,interface,complete',
      });

      final readWarnings = <String>[];
      if (!ethRes.ok) readWarnings.add('تعذرت قراءة سرعات المنافذ');
      if (!nbrRes.ok) readWarnings.add('تعذر اكتشاف الجيران عبر Neighbor');
      if (!arpRes.ok) readWarnings.add('تعذر قراءة جدول ARP');

      if (!mounted) return;

      final speedByPort = <String, String>{};
      if (ethRes.ok) {
        for (final e in ethRes.rows) {
          final n = (e['name'] ?? '').trim();
          if (n.isNotEmpty) speedByPort[n] = (e['speed'] ?? '').trim();
        }
      }

      final ports = <_PortInfo>[];
      final portMap = <String, _PortInfo>{};
      for (final row in ifRes.rows) {
        final name = (row['name'] ?? '').trim();
        final type = (row['type'] ?? '').toLowerCase();
        if (name.isEmpty) continue;
        if (type == 'ether' || type == 'sfp' || type == 'sfp-sfpplus' || type == 'bridge' || type == 'vlan') {
          final info = _PortInfo(
            id: row['.id'] ?? '',
            name: name,
            type: type,
            running: isRouterTrue(row['running']),
            disabled: isRouterTrue(row['disabled']),
            speed: speedByPort[name] ?? '',
            linkDowns: parseIntVal(row['link-downs']),
            rxBytes: parseNum(row['rx-byte']),
            txBytes: parseNum(row['tx-byte']),
            rxErrors: parseIntVal(row['rx-error']),
            txErrors: parseIntVal(row['tx-error']),
          );
          if (type == 'ether' || type == 'sfp' || type == 'sfp-sfpplus') {
            ports.add(info);
          }
          portMap[name] = info;
        }
      }

      // Preserve previous ping stats across refresh
      final prevByKey = {for (final n in _nodes) n.key: n};

      // Build unified nodes map (keyed by IP if present, else MAC)
      final merged = <String, _RadioNode>{};
      final neighborMacs = <String>{};
      final neighborIps = <String>{};

      // A. Pinned Custom Radios ALWAYS first!
      for (final p in _pinned) {
        final k = p.ip.isNotEmpty ? p.ip : p.name;
        final prev = prevByKey[k];
        merged[k] = _RadioNode(
          key: k,
          identity: p.name,
          ip: p.ip,
          mac: prev?.mac ?? '',
          iface: p.iface,
          board: '',
          version: '',
          uptime: '',
          vendor: p.role == _RadioRole.mimosa
              ? 'Mimosa'
              : (p.role == _RadioRole.liteBeam || p.role == _RadioRole.powerBeam || p.role == _RadioRole.sector ? 'Ubiquiti' : _roleLabelAr(p.role)),
          note: p.note,
          role: p.role,
          source: _DiscoverySrc.pinned,
          pinned: true,
          preferHttps: p.preferHttps,
          avgMs: prev?.avgMs,
          jitterMs: prev?.jitterMs,
          lossPct: prev?.lossPct,
          lastHeavy: prev?.lastHeavy ?? false,
          history: prev?.latencyHistory,
        );
      }

      // B. RouterOS /ip/neighbor/print (MNDP/LLDP/CDP)
      if (nbrRes.ok) {
        for (final r in nbrRes.rows) {
          final ip = (r['address4'] ?? r['address'] ?? '').split(',').first.trim();
          final mac = (r['mac-address'] ?? '').trim().toUpperCase();
          final id = (r['identity'] ?? '').trim();
          final iface = (r['interface'] ?? '').split(',').first.trim();
          final board = (r['board'] ?? '').trim();
          final plat = (r['platform'] ?? '').trim();
          final ver = (r['version'] ?? '').trim();
          final up = (r['uptime'] ?? '').trim();
          if (ip.isEmpty && mac.isEmpty) continue;
          if (ip.isNotEmpty) neighborIps.add(ip);
          if (mac.isNotEmpty) neighborMacs.add(mac);

          final k = ip.isNotEmpty ? ip : mac;
          final existing = merged[k];
          final vendor = _wispVendorOf(mac, plat, board);
          final role = existing?.pinned == true ? existing!.role : _classifyRole(id, board, plat, vendor);
          final prev = prevByKey[k];

          merged[k] = _RadioNode(
            key: k,
            identity: existing?.pinned == true ? existing!.identity : (id.isNotEmpty ? id : (board.isNotEmpty ? board : ip)),
            ip: ip,
            mac: mac,
            iface: existing != null && existing.iface.isNotEmpty ? existing.iface : iface,
            board: board.isNotEmpty ? board : plat,
            version: ver,
            uptime: up,
            vendor: vendor,
            note: existing?.note ?? '',
            role: role,
            source: existing?.pinned == true ? _DiscoverySrc.pinned : _DiscoverySrc.neighbor,
            pinned: existing?.pinned ?? false,
            preferHttps: existing?.preferHttps ?? (role == _RadioRole.mimosa || role == _RadioRole.powerBeam || role == _RadioRole.sector),
            avgMs: prev?.avgMs,
            jitterMs: prev?.jitterMs,
            lossPct: prev?.lossPct,
            lastHeavy: prev?.lastHeavy ?? false,
            history: prev?.latencyHistory,
          );
        }
      }

      // C. Hidden WISP Radios caught via /ip/arp/print (OUI match when MNDP is disabled!)
      final hiddenArp = <_RadioNode>[];
      if (arpRes.ok) {
        for (final r in arpRes.rows) {
          final ip = (r['address'] ?? '').trim();
          final mac = (r['mac-address'] ?? '').trim().toUpperCase();
          final iface = (r['interface'] ?? '').trim();
          if (ip.isEmpty || mac.isEmpty) continue;

          if (merged.containsKey(ip) && merged[ip]!.mac.isEmpty) {
            final cur = merged[ip]!;
            merged[ip] = _RadioNode(
              key: cur.key,
              identity: cur.identity,
              ip: cur.ip,
              mac: mac,
              iface: cur.iface.isNotEmpty ? cur.iface : iface,
              board: cur.board,
              version: cur.version,
              uptime: cur.uptime,
              vendor: _wispVendorOf(mac, '', cur.board),
              note: cur.note,
              role: cur.role,
              source: cur.source,
              pinned: cur.pinned,
              preferHttps: cur.preferHttps,
              avgMs: cur.avgMs,
              jitterMs: cur.jitterMs,
              lossPct: cur.lossPct,
              lastHeavy: cur.lastHeavy,
              history: cur.latencyHistory,
            );
            continue;
          }

          if (neighborIps.contains(ip) || neighborMacs.contains(mac) || merged.containsKey(ip)) {
            continue;
          }
          final vendor = _wispVendorOf(mac, '', '');
          if (!_isWispVendorName(vendor)) continue;

          final role = _classifyRole('', '', '', vendor);
          final prev = prevByKey[ip];
          final node = _RadioNode(
            key: ip,
            identity: '$vendor ($ip)',
            ip: ip,
            mac: mac,
            iface: iface,
            board: 'مكتشف عبر ARP (الاكتشاف معطّل)',
            version: '',
            uptime: '',
            vendor: vendor,
            note: '',
            role: role,
            source: _DiscoverySrc.arp,
            pinned: false,
            preferHttps: role == _RadioRole.mimosa,
            avgMs: prev?.avgMs,
            jitterMs: prev?.jitterMs,
            lossPct: prev?.lossPct,
            lastHeavy: prev?.lastHeavy ?? false,
            history: prev?.latencyHistory,
          );
          merged[ip] = node;
          hiddenArp.add(node);
        }
      }

      final allNodes = merged.values.toList();
      int rank(_RadioNode n) {
        if (n.pinned) return 0;
        if (n.role == _RadioRole.mimosa) return 1;
        if (n.role == _RadioRole.sector) return 2;
        if (n.source == _DiscoverySrc.neighbor) return 3;
        return 4;
      }

      allNodes.sort((a, b) {
        final c = rank(a).compareTo(rank(b));
        if (c != 0) return c;
        return a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase());
      });

      // Smart subnet prefix suggestion for Tab 2
      String firstIp = '';
      for (final n in allNodes) {
        if (n.ip.contains('.')) {
          firstIp = n.ip;
          break;
        }
      }
      if (firstIp.isNotEmpty && _subnetPrefixCtrl.text == '192.168.1.') {
        final parts = firstIp.split('.');
        if (parts.length == 4) {
          _subnetPrefixCtrl.text = '${parts[0]}.${parts[1]}.${parts[2]}.';
        }
      }

      setState(() {
        _nodes = allNodes;
        _hiddenArpOnly = hiddenArp;
        _ports = ports;
        _portByName = portMap;
        _error = readWarnings.join(' • ');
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

  List<_RadioNode> _visibleNodes() {
    final q = _query;
    return _nodes.where((n) {
      if (_filter == 'pinned' && !n.pinned) return false;
      if (_filter == 'mimosa' && n.role != _RadioRole.mimosa && !n.vendor.toLowerCase().contains('mimosa')) return false;
      if (_filter == 'ubnt' && !n.vendor.toLowerCase().contains('ubiquiti') && n.role != _RadioRole.liteBeam && n.role != _RadioRole.powerBeam && n.role != _RadioRole.sector) return false;
      if (_filter == 'mikrotik' && !n.vendor.toLowerCase().contains('mikrotik') && n.role != _RadioRole.mikrotik) return false;
      if (_filter == 'arp' && n.source != _DiscoverySrc.arp) return false;
      if (_filter == 'bad' && !(n.isOffline || n.isDegraded)) return false;
      if (q.isNotEmpty && !n.searchKey.contains(q)) return false;
      return true;
    }).toList();
  }

  // ---------------------------------------------------------------------------
  // PROBING & OPERATIONS
  // ---------------------------------------------------------------------------

  Future<void> _probeSingle(_RadioNode n, {bool heavy = false}) async {
    if (n.ip.isEmpty || n.probing || !mounted) return;
    _hTap();
    setState(() => n.probing = true);
    try {
      final stat = await _probeRadio(n.ip, count: heavy ? 4 : 3, size: heavy ? 1472 : 56);
      if (!mounted) return;
      if (stat.error.isNotEmpty) {
        setState(() => n.probing = false);
        showNovaToast(context, 'تعذّر تنفيذ الفحص: ${stat.error}', error: true);
        return;
      }
      setState(() {
        n.probing = false;
        n.avgMs = stat.recv > 0 ? stat.avgMs : null;
        n.jitterMs = stat.recv > 0 ? stat.jitterMs : null;
        n.lossPct = stat.lossPct;
        n.lastHeavy = heavy;
        if (stat.recv > 0) {
          n.latencyHistory.add(stat.avgMs);
          if (n.latencyHistory.length > 14) n.latencyHistory.removeAt(0);
        }
      });
      if (heavy) {
        showNovaToast(
          context,
          stat.lossPct == 0
              ? 'اختبار 1472B فعلي على ${n.displayName}: ${stat.avgMs.toStringAsFixed(1)}ms • Jitter ${stat.jitterMs.toStringAsFixed(1)}ms ✓'
              : 'اختبار 1472B: فقدان ${stat.lossPct}% على ${n.displayName}',
          error: stat.lossPct > 0,
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => n.probing = false);
      showNovaToast(context, 'تعذّر إكمال فحص ${n.displayName}: $e', error: true);
    }
  }

  Future<void> _sweepAllVisible() async {
    if (_sweepingAll || !mounted) return;
    final targets = _visibleNodes().where((n) => n.ip.isNotEmpty).take(35).toList();
    if (targets.isEmpty) {
      showNovaToast(context, 'لا توجد أجهزة بعناوين IP قابلة للفحص');
      return;
    }
    _hHeavy();
    setState(() {
      _sweepingAll = true;
      _sweepDone = 0;
      _sweepTotal = targets.length;
    });

    var failed = 0;
    try {
      for (int i = 0; i < targets.length; i++) {
        if (!mounted || !_sweepingAll) break;
        final n = targets[i];
        setState(() => n.probing = true);
        try {
          final stat = await _probeRadio(n.ip, count: 2, interval: '200ms');
          if (!mounted) break;
          if (stat.error.isNotEmpty) {
            failed++;
            setState(() {
              n.probing = false;
              _sweepDone = i + 1;
            });
            continue;
          }
          setState(() {
            n.probing = false;
            n.avgMs = stat.recv > 0 ? stat.avgMs : null;
            n.jitterMs = stat.recv > 0 ? stat.jitterMs : null;
            n.lossPct = stat.lossPct;
            n.lastHeavy = false;
            if (stat.recv > 0) {
              n.latencyHistory.add(stat.avgMs);
              if (n.latencyHistory.length > 14) n.latencyHistory.removeAt(0);
            }
            _sweepDone = i + 1;
          });
        } catch (_) {
          failed++;
          if (!mounted) break;
          setState(() {
            n.probing = false;
            _sweepDone = i + 1;
          });
        }
      }
    } finally {
      if (mounted) {
        final stoppedEarly = !_sweepingAll && _sweepDone < targets.length;
        final completed = _sweepDone;
        setState(() => _sweepingAll = false);
        if (stoppedEarly) {
          showNovaToast(context, 'تم إيقاف الفحص بعد $completed من ${targets.length} جهاز');
        } else if (failed > 0) {
          showNovaToast(context, 'اكتمل جزئياً: ${completed - failed} ناجح • $failed تعذّر فحصه', error: true);
        } else {
          showNovaToast(context, 'اكتمل فحص $completed جهاز بنجاح ✓');
        }
      }
    }
  }

  Future<void> _runSubnetSweep() async {
    if (_subnetScanning) {
      setState(() => _subnetScanning = false);
      return;
    }
    final pfx = _subnetPrefixCtrl.text.trim();
    final parts = pfx.endsWith('.') ? pfx.substring(0, pfx.length - 1).split('.') : <String>[];
    final validPrefix = parts.length == 3 &&
        parts.every((part) {
          final value = int.tryParse(part);
          return value != null && value >= 0 && value <= 255;
        });
    final start = int.tryParse(_subnetStartCtrl.text.trim());
    final requestedEnd = int.tryParse(_subnetEndCtrl.text.trim());
    if (!validPrefix || start == null || requestedEnd == null ||
        start < 1 || start > 254 || requestedEnd < start || requestedEnd > 254) {
      showNovaToast(context, 'تحقق من الشبكة ونطاق العناوين؛ مثال 192.168.1. من 1 إلى 30', error: true);
      return;
    }
    final s = start;
    final e = math.min(requestedEnd, s + 79).toInt();
    final total = e - s + 1;
    if (e < requestedEnd) {
      showNovaToast(context, 'حُدّد الفحص بأول 80 عنواناً لحماية الراوتر');
    }
    _hHeavy();
    setState(() {
      _subnetScanning = true;
      _subnetDone = 0;
      _subnetTotal = total;
      _subnetHits = [];
    });

    final found = <_RadioNode>[];
    final api = MikroTikClient.instance;
    String scanError = '';
    try {
      for (int i = 0; i < total; i++) {
        if (!mounted || !_subnetScanning) break;
        final ip = '$pfx${s + i}';
        final stat = await _probeRadio(ip, count: 1, interval: '180ms');
        if (!mounted || !_subnetScanning) break;
        if (stat.error.isNotEmpty) {
          scanError = stat.error;
          break;
        }
        if (stat.recv > 0) {
          final arp = await api.command('/ip/arp/print', {'?address': ip, '.proplist': 'mac-address,interface'});
          final mac = arp.ok && arp.rows.isNotEmpty ? (arp.rows.first['mac-address'] ?? '').trim().toUpperCase() : '';
          final iface = arp.ok && arp.rows.isNotEmpty ? (arp.rows.first['interface'] ?? '').trim() : '';
          final vendor = _wispVendorOf(mac, '', '');
          final role = _classifyRole('', '', '', vendor);
          found.add(_RadioNode(
            key: ip,
            identity: vendor.isNotEmpty ? '$vendor • $ip' : ip,
            ip: ip,
            mac: mac,
            iface: iface,
            board: 'مسح مباشر للشبكة',
            version: '',
            uptime: '',
            vendor: vendor.isNotEmpty ? vendor : 'جهاز شبكي',
            note: '',
            role: role,
            source: _DiscoverySrc.arp,
            pinned: _pinned.any((x) => x.ip == ip),
            preferHttps: role == _RadioRole.mimosa,
            avgMs: stat.avgMs,
            jitterMs: 0,
            lossPct: 0,
          ));
        }
        if (mounted) {
          setState(() {
            _subnetDone = i + 1;
            _subnetHits = List<_RadioNode>.from(found);
          });
        }
      }
    } catch (e) {
      scanError = e.toString();
    } finally {
      if (mounted) {
        final completed = _subnetDone >= total;
        setState(() => _subnetScanning = false);
        if (scanError.isNotEmpty) {
          showNovaToast(context, 'توقف مسح النطاق: $scanError', error: true);
        } else if (completed) {
          showNovaToast(context, 'اكتمل المسح: ${found.length} جهاز مستجيب من $total عنوان ✓');
        } else {
          showNovaToast(context, 'تم إيقاف المسح بعد ${_subnetDone} من $total عنوان');
        }
      }
    }
  }

  Future<void> _openPinDialog({_RadioNode? fromNode}) async {
    _hTap();
    final pal = NovaThemeScope.of(context);
    final existing = fromNode != null ? _pinned.cast<_PinnedRadio?>().firstWhere((p) => p?.ip == fromNode.ip, orElse: () => null) : null;

    final nameCtrl = TextEditingController(text: existing?.name ?? fromNode?.displayName ?? '');
    final ipCtrl = TextEditingController(text: existing?.ip ?? fromNode?.ip ?? '');
    final ifCtrl = TextEditingController(text: existing?.iface ?? fromNode?.iface ?? '');
    final noteCtrl = TextEditingController(text: existing?.note ?? fromNode?.note ?? '');
    _RadioRole role = existing?.role ?? fromNode?.role ?? _RadioRole.mimosa;
    bool preferHttps = existing?.preferHttps ?? fromNode?.preferHttps ?? true;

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
                const SizedBox(height: 14),
                Text(existing != null ? 'تعديل الصحن المثبّت' : 'تثبيت صحن / سكتور في غرفة العمليات', style: TextStyle(color: pal.g1, fontSize: 17.5, fontWeight: FontWeight.w700)),
                const SizedBox(height: 12),
                TextField(controller: nameCtrl, style: TextStyle(color: pal.text), decoration: const InputDecoration(labelText: 'الاسم (مثال: Mimosa سحب رئيسي / سكتور شمالي)')),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: Directionality(
                        textDirection: TextDirection.ltr,
                        child: TextField(controller: ipCtrl, keyboardType: TextInputType.number, style: TextStyle(color: pal.text), decoration: const InputDecoration(labelText: 'IP الصحن (مثال 192.168.1.20)')),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 2,
                      child: Directionality(
                        textDirection: TextDirection.ltr,
                        child: TextField(controller: ifCtrl, style: TextStyle(color: pal.text), decoration: const InputDecoration(labelText: 'المنفذ (ether2)')),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text('نوع الصحن / الوظيفة', style: TextStyle(color: pal.g2, fontSize: 12, fontWeight: FontWeight.w600)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: _RadioRole.values.map((r) {
                    final on = role == r;
                    return InkWell(
                      onTap: () => setS(() => role = r),
                      borderRadius: BorderRadius.circular(10),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          gradient: on ? pal.gold : null,
                          color: on ? null : pal.pill,
                          borderRadius: BorderRadius.circular(10),
                          border: on ? null : Border.all(color: pal.g1.withAlpha(0x28)),
                        ),
                        child: Text(_roleLabelAr(r), style: TextStyle(color: on ? pal.gDark : pal.text, fontSize: 11.5, fontWeight: FontWeight.w700)),
                      ),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 10),
                TextField(controller: noteCtrl, style: TextStyle(color: pal.text), decoration: const InputDecoration(labelText: 'ملاحظة فنية (التردد، التوجيه، أو تلميح الدخول)')),
                const SizedBox(height: 6),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  activeTrackColor: pal.g2,
                  title: Text('فتح اللوحة عبر HTTPS افتراضياً', style: TextStyle(color: pal.text, fontSize: 13)),
                  value: preferHttps,
                  onChanged: (v) => setS(() => preferHttps = v),
                ),
                const SizedBox(height: 8),
                _NocBtn(
                  label: 'حفظ وتثبيت الصحن',
                  icon: Icons.push_pin_rounded,
                  primary: true,
                  onTap: () async {
                    final ip = ipCtrl.text.trim();
                    final name = nameCtrl.text.trim();
                    if (ip.isEmpty) {
                      showNovaToast(ctx, 'أدخل عنوان IP للصحن', error: true);
                      return;
                    }
                    final item = _PinnedRadio(
                      name: name.isNotEmpty ? name : ip,
                      ip: ip,
                      iface: ifCtrl.text.trim(),
                      note: noteCtrl.text.trim(),
                      role: role,
                      preferHttps: preferHttps,
                    );
                    final previousPinned = List<_PinnedRadio>.from(_pinned);
                    _pinned.removeWhere((x) => x.ip == ip);
                    _pinned.insert(0, item);
                    final saved = await _savePinned();
                    if (!saved) {
                      _pinned = previousPinned;
                      if (ctx.mounted) showNovaToast(ctx, 'تعذّر حفظ التثبيت على هذا الجهاز', error: true);
                      return;
                    }
                    if (ctx.mounted) Navigator.of(ctx).pop();
                    if (mounted) {
                      showNovaToast(context, 'تم تثبيت ${item.name} في أعلى القائمة ✓');
                      _loadFleet();
                    }
                  },
                ),
                if (existing != null) ...[
                  const SizedBox(height: 8),
                  _NocBtn(
                    label: 'إلغاء تثبيت هذا الصحن',
                    icon: Icons.delete_outline_rounded,
                    danger: true,
                    onTap: () async {
                      final previousPinned = List<_PinnedRadio>.from(_pinned);
                      _pinned.removeWhere((x) => x.ip == existing.ip);
                      final saved = await _savePinned();
                      if (!saved) {
                        _pinned = previousPinned;
                        if (ctx.mounted) showNovaToast(ctx, 'تعذّر حفظ إزالة التثبيت', error: true);
                        return;
                      }
                      if (ctx.mounted) Navigator.of(ctx).pop();
                      if (mounted) {
                        showNovaToast(context, 'تم إلغاء التثبيت ✓');
                        _loadFleet();
                      }
                    },
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    ).whenComplete(() {
      nameCtrl.dispose();
      ipCtrl.dispose();
      ifCtrl.dispose();
      noteCtrl.dispose();
    });
  }

  Future<void> _openRadioXRay(_RadioNode node) async {
    _hTap();
    final port = _portByName[node.iface];
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _RadioNocXRaySheet(
        node: node,
        portInfo: port,
        onPinOrEdit: () {
          Navigator.of(context).pop();
          _openPinDialog(fromNode: node);
        },
        onInspectPort: port == null
            ? null
            : () {
                Navigator.of(context).pop();
                _openPortDiagnosticSheet(port);
              },
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> _openPortDiagnosticSheet(_PortInfo port) async {
    _hTap();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _PortCableDiagnosticSheet(
        port: port,
        attachedNodes: _nodes.where((n) => n.iface == port.name).toList(),
        onPortChanged: _loadFleet,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // BUILD
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final probed = _nodes.where((n) => n.lossPct != null).toList();
    final healthyCnt = probed.where((n) => n.isHealthy).length;
    final degradedCnt = probed.where((n) => n.isDegraded).length;
    final offlineCnt = probed.where((n) => n.isOffline).length;
    final cableWarnCnt = _ports.where((p) => p.isDowngraded100M || p.hasErrors).length;
    final slaPct = probed.isEmpty ? 100 : ((healthyCnt / probed.length) * 100).round();

    return Scaffold(
      backgroundColor: pal.bg,
      body: NovaBackdrop(
        child: SafeArea(
          child: Column(
            children: [
              // 1. SLEEK ZERO-BLUR INDUSTRIAL NOC HEADER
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
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  'الصحون وقطع البث',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(color: pal.text, fontSize: 16.5, fontWeight: FontWeight.w800),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 1.5),
                                decoration: BoxDecoration(
                                  color: (cableWarnCnt > 0 || offlineCnt > 0 ? pal.err : pal.ok).withAlpha(0x26),
                                  borderRadius: BorderRadius.circular(99),
                                ),
                                child: _Ltr(
                                  probed.isEmpty ? '${_nodes.length} جهاز' : 'استقرار $slaPct%',
                                  style: TextStyle(color: cableWarnCnt > 0 || offlineCnt > 0 ? pal.err : pal.ok, fontSize: 9.5, fontWeight: FontWeight.w800),
                                ),
                              ),
                            ],
                          ),
                          Text(
                            '${_nodes.length} صحن/جهاز • ${_ports.where((p) => p.running).length}/${_ports.length} منفذ نشط${cableWarnCnt > 0 ? ' • ⚠️ $cableWarnCnt تنبيه كابل' : ''}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: cableWarnCnt > 0 ? pal.warn : pal.muted, fontSize: 11),
                          ),
                        ],
                      ),
                    ),
                    _TopBtn(
                      icon: Icons.add_rounded,
                      gold: true,
                      onTap: () => _openPinDialog(),
                    ),
                    const SizedBox(width: 6),
                    _TopBtn(
                      icon: Icons.refresh_rounded,
                      onTap: _loading ? null : _loadFleet,
                    ),
                  ],
                ),
              ),

              // 2. 4-KPI TELEMETRY RADAR BAR
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
                child: Row(
                  children: [
                    _kpi('الأجهزة', '${_nodes.length}', '${_pinned.length} مثبت', pal.g1, _tab == 0 && _filter == 'all', () => setState(() { _tab = 0; _filter = 'all'; }), pal),
                    const SizedBox(width: 8),
                    _kpi('سليم', probed.isEmpty ? '—' : '$healthyCnt', probed.isEmpty ? 'لم يُفحص' : 'نتيجة الفحص', pal.ok, _tab == 0 && _filter == 'all', () => _sweepAllVisible(), pal),
                    const SizedBox(width: 8),
                    _kpi('تنبيه', '${degradedCnt + offlineCnt}', probed.isEmpty ? 'لم يُفحص' : (offlineCnt > 0 ? '$offlineCnt منقطع' : 'تذبذب'), (degradedCnt + offlineCnt) > 0 ? pal.err : pal.warn, _tab == 0 && _filter == 'bad', () => setState(() { _tab = 0; _filter = 'bad'; }), pal),
                  ],
                ),
              ),

              // 3. 3-TAB NOC COMMAND DOCK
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
                      _tabChip(0, 'الأجهزة', Icons.radar_rounded, pal),
                      _tabChip(1, 'المنافذ', Icons.cable_rounded, pal),
                      _tabChip(2, 'اكتشاف متقدم', Icons.travel_explore_rounded, pal),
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
                        TextButton(onPressed: _loadFleet, child: Text('إعادة', style: TextStyle(color: pal.g1, fontWeight: FontWeight.w700))),
                      ],
                    ),
                  ),
                ),

              // 4. ACTIVE TAB CONTENT (Single-Tab Build for 120FPS!)
              Expanded(
                child: _loading
                    ? Center(child: CircularProgressIndicator(color: pal.g1))
                    : (_tab == 0
                        ? _buildFleetTab(pal)
                        : (_tab == 1 ? _buildPortsTab(pal) : _buildHunterTab(pal))),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // TAB 0: FLEET RADAR (DISH CARDS + BATCH SWEEP + FILTERS)
  // ---------------------------------------------------------------------------

  Widget _buildFleetTab(NovaPalette pal) {
    final visible = _visibleNodes();
    return Column(
      children: [
        _FleetHealthCore(nodes: _nodes, pal: pal),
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
                        _searchDebounce = Timer(const Duration(milliseconds: 110), () {
                          if (!mounted) return;
                          final next = v.trim().toLowerCase();
                          if (next != _query) setState(() => _query = next);
                        });
                      },
                      style: TextStyle(color: pal.text, fontSize: 13),
                      decoration: InputDecoration(
                        hintText: 'بحث باسم الصحن، IP، MAC، المنفذ، أو الموديل…',
                        prefixIcon: Icon(Icons.search_rounded, color: pal.g2),
                        suffixIcon: _searchCtrl.text.isNotEmpty
                            ? IconButton(
                                icon: Icon(Icons.close_rounded, color: pal.muted, size: 18),
                                onPressed: () {
                                  _searchCtrl.clear();
                                  setState(() => _query = '');
                                },
                              )
                            : null,
                      ),
                    ),
                  ),
                  const SizedBox(width: 7),
                  InkWell(
                    onTap: _sweepingAll ? () => setState(() => _sweepingAll = false) : _sweepAllVisible,
                    borderRadius: BorderRadius.circular(13),
                    child: Container(
                      height: 46,
                      padding: const EdgeInsets.symmetric(horizontal: 11),
                      decoration: BoxDecoration(
                        gradient: _sweepingAll ? null : pal.gold,
                        color: _sweepingAll ? pal.errBg : null,
                        borderRadius: BorderRadius.circular(13),
                        border: _sweepingAll ? Border.all(color: pal.err) : null,
                      ),
                      child: Row(
                        children: [
                          Icon(_sweepingAll ? Icons.stop_rounded : Icons.network_ping_rounded, size: 17, color: _sweepingAll ? pal.err : pal.gDark),
                          const SizedBox(width: 4),
                          Text(
                            _sweepingAll ? '$_sweepDone/$_sweepTotal' : 'فحص الكل',
                            style: TextStyle(color: _sweepingAll ? pal.err : pal.gDark, fontSize: 11.5, fontWeight: FontWeight.w800),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: 38,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    _pill('الكل (${_nodes.length})', _filter == 'all', () => setState(() => _filter = 'all'), pal),
                    if (_pinned.isNotEmpty) _pill('مثبّتة (${_pinned.length})', _filter == 'pinned', () => setState(() => _filter = 'pinned'), pal),
                    _pill('Mimosa', _filter == 'mimosa', () => setState(() => _filter = 'mimosa'), pal),
                    _pill('Ubiquiti / LiteBeam', _filter == 'ubnt', () => setState(() => _filter = 'ubnt'), pal),
                    _pill('MikroTik', _filter == 'mikrotik', () => setState(() => _filter = 'mikrotik'), pal),
                    if (_hiddenArpOnly.isNotEmpty) _pill('مخفي ARP (${_hiddenArpOnly.length})', _filter == 'arp', () => setState(() => _filter = 'arp'), pal),
                    _pill('مشاكل/بطيء', _filter == 'bad', () => setState(() => _filter = 'bad'), pal),
                  ],
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: RefreshIndicator(
            color: pal.g1,
            backgroundColor: pal.cardTop,
            onRefresh: _loadFleet,
            child: visible.isEmpty
                ? ListView(
                    children: [
                      const SizedBox(height: 42),
                      Icon(Icons.satellite_alt_rounded, color: pal.g1, size: 52),
                      const SizedBox(height: 12),
                      Center(
                        child: Text(
                          _nodes.isEmpty ? 'لم يُكتشف أي جهاز بعد' : 'لا توجد أجهزة مطابقة',
                          style: TextStyle(color: pal.text, fontSize: 15, fontWeight: FontWeight.w700),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 28),
                        child: Text(
                          _nodes.isEmpty
                              ? 'حدّث القائمة لاكتشاف أجهزة البث، أو أضف صحنك يدوياً بعنوان IP.'
                              : 'غيّر فلتر البحث أو امسح عبارة البحث لعرض بقية الأجهزة.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: pal.muted, fontSize: 12, height: 1.5),
                        ),
                      ),
                      const SizedBox(height: 14),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 46),
                        child: _NocBtn(
                          label: 'تثبيت صحن يدوياً (Mimosa / Sector)',
                          icon: Icons.add_rounded,
                          primary: true,
                          onTap: () => _openPinDialog(),
                        ),
                      ),
                    ],
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(14, 2, 14, 34),
                    itemCount: visible.length,
                    addAutomaticKeepAlives: false,
                    keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                    itemBuilder: (context, idx) {
                      final n = visible[idx];
                      final portInfo = _portByName[n.iface];
                      return _DishNocCard(
                        node: n,
                        portInfo: portInfo,
                        onOpenXRay: () => _openRadioXRay(n),
                        onHeavyStress: () => _probeSingle(n, heavy: true),
                        onOpenWeb: () {
                          if (n.ip.isEmpty) return;
                          openExternalUrl('${n.preferHttps ? 'https' : 'http'}://${n.ip}');
                        },
                        onPinEdit: () => _openPinDialog(fromNode: n),
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // TAB 1: PHYSICAL PORTS & CABLE WATCHDOG MATRIX
  // ---------------------------------------------------------------------------

  Widget _buildPortsTab(NovaPalette pal) {
    return RefreshIndicator(
      color: pal.g1,
      backgroundColor: pal.cardTop,
      onRefresh: _loadFleet,
      child: _ports.isEmpty
          ? ListView(
              children: [
                const SizedBox(height: 60),
                Center(child: Text('لا توجد منافذ فيزيائية مقروءة', style: TextStyle(color: pal.muted))),
              ],
            )
          : ListView.builder(
              padding: const EdgeInsets.fromLTRB(14, 2, 14, 34),
              itemCount: _ports.length,
              addAutomaticKeepAlives: false,
              itemBuilder: (context, i) {
                final p = _ports[i];
                final attached = _nodes.where((n) => n.iface == p.name).toList();
                final col = p.disabled
                    ? pal.muted
                    : (!p.running ? pal.err : (p.isDowngraded100M || p.hasErrors ? pal.warn : pal.ok));
                final spdText = !p.running ? (p.disabled ? 'معطّل' : 'مفصول') : (p.speed.isNotEmpty ? p.speed : 'متصل');

                return RepaintBoundary(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: _FastCard(
                      radius: 22,
                      goldTint: p.isDowngraded100M || p.hasErrors,
                      accentStripe: col,
                      padding: const EdgeInsets.all(13),
                      onTap: () => _openPortDiagnosticSheet(p),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Container(
                                width: 42,
                                height: 42,
                                decoration: BoxDecoration(
                                  color: col.withAlpha(0x22),
                                  borderRadius: BorderRadius.circular(13),
                                  border: Border.all(color: col.withAlpha(0x66)),
                                ),
                                child: Icon(p.type.contains('sfp') ? Icons.settings_input_hdmi_rounded : Icons.cable_rounded, color: col, size: 21),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        _Ltr(p.name, style: TextStyle(color: pal.text, fontSize: 15, fontWeight: FontWeight.w800)),
                                        const SizedBox(width: 7),
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                          decoration: BoxDecoration(color: col.withAlpha(0x26), borderRadius: BorderRadius.circular(99)),
                                          child: _Ltr(spdText, style: TextStyle(color: col, fontSize: 10, fontWeight: FontWeight.w800)),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 2),
                                    _Ltr(
                                      '↓ ${fmtBytes(p.rxBytes)} • ↑ ${fmtBytes(p.txBytes)} • Flaps: ${p.linkDowns}',
                                      style: TextStyle(color: pal.muted, fontSize: 11),
                                    ),
                                  ],
                                ),
                              ),
                              Icon(Icons.chevron_left_rounded, color: pal.g2, size: 22),
                            ],
                          ),
                          if (p.isDowngraded100M) ...[
                            const SizedBox(height: 7),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                              decoration: BoxDecoration(color: pal.warnBg, borderRadius: BorderRadius.circular(10)),
                              child: Text(
                                '⚠️ تحذير كابل: المنفذ هبط إلى $spdText — افحص فيش RJ45 أو محول PoE!',
                                style: TextStyle(color: pal.warn, fontSize: 11, fontWeight: FontWeight.w700),
                              ),
                            ),
                          ],
                          if (p.hasErrors) ...[
                            const SizedBox(height: 5),
                            Text('أخطاء حزم: RX ${p.rxErrors} / TX ${p.txErrors}', style: TextStyle(color: pal.err, fontSize: 11, fontWeight: FontWeight.w700)),
                          ],
                          if (attached.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            Wrap(
                              spacing: 6,
                              runSpacing: 5,
                              children: attached
                                  .map((d) => Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
                                        decoration: BoxDecoration(color: pal.pill, borderRadius: BorderRadius.circular(9), border: Border.all(color: pal.g1.withAlpha(0x28))),
                                        child: Text('${d.displayName} (${d.ip})', style: TextStyle(color: pal.g1, fontSize: 10.5, fontWeight: FontWeight.w600)),
                                      ))
                                  .toList(),
                            ),
                          ],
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
  // TAB 2: HIDDEN DISH HUNTER (ARP WISP OUI + ROUTER SUBNET SWEEPER)
  // ---------------------------------------------------------------------------

  Widget _buildHunterTab(NovaPalette pal) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(14, 2, 14, 36),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _FastCard(
            radius: 24,
            goldTint: true,
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('مسح نطاق IP مباشر من الراوتر (Subnet Hunter)', style: TextStyle(color: pal.g1, fontSize: 14.5, fontWeight: FontWeight.w800)),
                const SizedBox(height: 3),
                Text('يفحص عناوين الشبكة من داخل الراوتر لاكتشاف الأجهزة التي لا تعلن عن نفسها.', style: TextStyle(color: pal.muted, fontSize: 11.5, height: 1.4)),
                const SizedBox(height: 7),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  decoration: BoxDecoration(color: pal.warnBg, borderRadius: BorderRadius.circular(12)),
                  child: Text(
                    'الفحص محدود بـ 80 عنواناً في كل مرة. استخدم نطاق شبكة تملكه أو تديره فقط.',
                    style: TextStyle(color: pal.warn, fontSize: 11, height: 1.4, fontWeight: FontWeight.w600),
                  ),
                ),
                const SizedBox(height: 11),
                Row(
                  children: [
                    Expanded(
                      flex: 4,
                      child: Directionality(
                        textDirection: TextDirection.ltr,
                        child: TextField(controller: _subnetPrefixCtrl, style: TextStyle(color: pal.text, fontSize: 13.5), decoration: const InputDecoration(labelText: 'الشبكة (192.168.1.)')),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      flex: 2,
                      child: Directionality(
                        textDirection: TextDirection.ltr,
                        child: TextField(controller: _subnetStartCtrl, keyboardType: TextInputType.number, style: TextStyle(color: pal.text, fontSize: 13.5), decoration: const InputDecoration(labelText: 'من')),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      flex: 2,
                      child: Directionality(
                        textDirection: TextDirection.ltr,
                        child: TextField(controller: _subnetEndCtrl, keyboardType: TextInputType.number, style: TextStyle(color: pal.text, fontSize: 13.5), decoration: const InputDecoration(labelText: 'إلى')),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 11),
                if (_subnetScanning) ...[
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('جارٍ مسح النطاق من الراوتر…', style: TextStyle(color: pal.g1, fontSize: 11.5, fontWeight: FontWeight.w600)),
                      _Ltr('$_subnetDone / $_subnetTotal', style: TextStyle(color: pal.text, fontSize: 11.5, fontWeight: FontWeight.w700)),
                    ],
                  ),
                  const SizedBox(height: 5),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(99),
                    child: LinearProgressIndicator(
                      value: _subnetTotal > 0 ? (_subnetDone / _subnetTotal).clamp(0.0, 1.0) : null,
                      minHeight: 6,
                      backgroundColor: const Color(0x1AFFFFFF),
                      color: pal.g1,
                    ),
                  ),
                  const SizedBox(height: 10),
                ],
                _NocBtn(
                  label: _subnetScanning ? 'إيقاف المسح' : 'ابدأ المسح السريع واكتشف الصحون',
                  icon: _subnetScanning ? Icons.stop_rounded : Icons.track_changes_rounded,
                  primary: !_subnetScanning,
                  danger: _subnetScanning,
                  onTap: _runSubnetSweep,
                ),
              ],
            ),
          ),

          if (_subnetHits.isNotEmpty) ...[
            const SizedBox(height: 14),
            Text('نتائج المسح الحي (${_subnetHits.length} جهاز)', style: TextStyle(color: pal.ok, fontSize: 13.5, fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            ..._subnetHits.map((n) => _hunterHitTile(n, pal)),
          ],

          const SizedBox(height: 14),
          Text('صحون مكتشفة تلقائياً عبر ARP OUI (${_hiddenArpOnly.length})', style: TextStyle(color: pal.g2, fontSize: 13.5, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          if (_hiddenArpOnly.isEmpty)
            _FastCard(
              radius: 18,
              padding: const EdgeInsets.all(14),
              child: Text('كل الصحون الموجودة في ARP ظاهرة بالفعل في قائمة الأسطول أو استخدم المسح اليدوي أعلاه.', style: TextStyle(color: pal.muted, fontSize: 12)),
            )
          else
            ..._hiddenArpOnly.map((n) => _hunterHitTile(n, pal)),
        ],
      ),
    );
  }

  Widget _hunterHitTile(_RadioNode n, NovaPalette pal) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: _FastCard(
        radius: 18,
        accentStripe: _isWispVendorName(n.vendor) ? pal.g1 : pal.sky,
        padding: const EdgeInsets.all(11),
        onTap: () => _openRadioXRay(n),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _Ltr(n.displayName, style: TextStyle(color: pal.text, fontSize: 13.5, fontWeight: FontWeight.w700)),
                  _Ltr(
                    '${n.vendor}${n.mac.isNotEmpty ? ' • ${n.mac}' : ''}${n.iface.isNotEmpty ? ' • ${n.iface}' : ''}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: pal.muted, fontSize: 11),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            InkWell(
              onTap: () => openExternalUrl('http://${n.ip}'),
              borderRadius: BorderRadius.circular(10),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                decoration: BoxDecoration(color: pal.pill, borderRadius: BorderRadius.circular(10), border: Border.all(color: pal.g1.withAlpha(0x30))),
                child: Icon(Icons.open_in_browser_rounded, color: pal.g1, size: 17),
              ),
            ),
            const SizedBox(width: 6),
            InkWell(
              onTap: () => _openPinDialog(fromNode: n),
              borderRadius: BorderRadius.circular(10),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(gradient: pal.gold, borderRadius: BorderRadius.circular(10)),
                child: Text('تثبيت', style: TextStyle(color: pal.gDark, fontSize: 11, fontWeight: FontWeight.w800)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // MICRO HELPERS
  // ---------------------------------------------------------------------------

  Widget _kpi(String label, String val, String sub, Color col, bool active, VoidCallback onTap, NovaPalette pal) {
    return Expanded(
      child: _FastCard(
        radius: 18,
        goldTint: active,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 9),
        onTap: onTap,
        child: Column(
          children: [
            _Ltr(val, style: TextStyle(color: col, fontSize: 18, fontWeight: FontWeight.w800, height: 1.05)),
            const SizedBox(height: 2),
            Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 9.8, fontWeight: FontWeight.w600)),
            const SizedBox(height: 1),
            Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.muted, fontSize: 9.2)),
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
        child: Container(
          height: 44,
          padding: const EdgeInsets.symmetric(vertical: 7.5),
          decoration: BoxDecoration(gradient: on ? pal.gold : null, borderRadius: BorderRadius.circular(12)),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 15.5, color: on ? pal.gDark : pal.muted),
              const SizedBox(width: 5),
              Flexible(
                child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: on ? pal.gDark : pal.muted, fontSize: 11, fontWeight: FontWeight.w800)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _pill(String label, bool on, VoidCallback onTap, NovaPalette pal) {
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
            color: on ? null : pal.pill,
            borderRadius: BorderRadius.circular(99),
            border: on ? null : Border.all(color: pal.g1.withAlpha(0x28)),
          ),
          child: Center(child: Text(label, style: TextStyle(color: on ? pal.gDark : pal.muted, fontSize: 11, fontWeight: FontWeight.w600))),
        ),
      ),
    );
  }
}

/* ============================================================================
 * CARRIER-GRADE DISH TELEMETRY CARD (ZERO CARTOONS, LIVE SPARKLINE, NOC HUD)
 * ==========================================================================*/

class _DishNocCard extends StatelessWidget {
  final _RadioNode node;
  final _PortInfo? portInfo;
  final VoidCallback onOpenXRay;
  final VoidCallback onHeavyStress;
  final VoidCallback onOpenWeb;
  final VoidCallback onPinEdit;

  const _DishNocCard({
    required this.node,
    required this.portInfo,
    required this.onOpenXRay,
    required this.onHeavyStress,
    required this.onOpenWeb,
    required this.onPinEdit,
  });

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final n = node;
    final pWarn = portInfo?.isDowngraded100M == true;

    final Color col = n.isOffline
        ? pal.err
        : (n.isDegraded || pWarn ? pal.warn : (n.isHealthy ? pal.ok : (n.pinned ? pal.g1 : pal.sky)));

    final String statusText;
    if (n.probing) {
      statusText = 'يفحص…';
    } else if (n.isOffline) {
      statusText = 'فاصل 100%';
    } else if (n.lossPct != null && n.lossPct! > 0) {
      statusText = 'فقد ${n.lossPct}%';
    } else if (n.avgMs != null) {
      statusText = '${n.avgMs!.toStringAsFixed(n.avgMs! < 10 ? 1 : 0)} ms';
    } else {
      statusText = n.source == _DiscoverySrc.arp ? 'ARP' : 'جاهز';
    }

    return RepaintBoundary(
      child: Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: _FastCard(
          radius: 22,
          goldTint: n.pinned || n.role == _RadioRole.mimosa,
          accentStripe: col,
          padding: const EdgeInsets.fromLTRB(12, 11, 12, 10),
          onTap: onOpenXRay,
          onLongPress: onPinEdit,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Row 1: Hardware Emblem + Name/Model + Live Latency Pill & Sparkline
              Row(
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      gradient: n.pinned ? pal.gold : null,
                      color: n.pinned ? null : col.withAlpha(0x22),
                      borderRadius: BorderRadius.circular(13),
                      border: n.pinned ? null : Border.all(color: col.withAlpha(0x55)),
                    ),
                    child: Icon(_roleIcon(n.role), color: n.pinned ? pal.gDark : col, size: 21),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            if (n.pinned) ...[
                              Icon(Icons.push_pin_rounded, color: pal.g1, size: 13),
                              const SizedBox(width: 4),
                            ],
                            Flexible(
                              child: Text(
                                n.displayName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: pal.text, fontSize: 14.5, fontWeight: FontWeight.w800),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        _Ltr(
                          '${n.ip.isNotEmpty ? n.ip : n.mac}${n.board.isNotEmpty ? ' • ${n.board}' : ' • ${_roleLabelAr(n.role)}'}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: pal.muted, fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3.5),
                        decoration: BoxDecoration(color: col.withAlpha(0x28), borderRadius: BorderRadius.circular(99), border: Border.all(color: col.withAlpha(0x66))),
                        child: _Ltr(statusText, style: TextStyle(color: col, fontSize: 11, fontWeight: FontWeight.w800)),
                      ),
                      if (n.latencyHistory.length >= 2 && !n.isOffline) ...[
                        const SizedBox(height: 4),
                        SizedBox(
                          width: 52,
                          height: 14,
                          child: CustomPaint(painter: _MiniLatSparkPainter(n.latencyHistory, col)),
                        ),
                      ] else if (n.jitterMs != null && !n.isOffline) ...[
                        const SizedBox(height: 3),
                        _Ltr('Jit ${n.jitterMs!.toStringAsFixed(1)}ms', style: TextStyle(color: pal.muted, fontSize: 9.8)),
                      ],
                    ],
                  ),
                ],
              ),

              const SizedBox(height: 8),

              // Row 2: Technical Specs & Uplink Port Telemetry Chips
              Wrap(
                spacing: 6,
                runSpacing: 5,
                children: [
                  _chip(_roleLabelAr(n.role), pal.g1, pal),
                  if (n.iface.isNotEmpty)
                    _chip(
                      portInfo != null && portInfo!.speed.isNotEmpty ? '${n.iface} • ${portInfo!.speed}' : n.iface,
                      pWarn ? pal.warn : pal.sky,
                      pal,
                      ltr: true,
                    ),
                  if (pWarn) _chip('⚠️ كابل 100M', pal.warn, pal),
                  if (n.source == _DiscoverySrc.arp && !n.pinned) _chip('مخفي ARP', pal.warn, pal),
                  if (n.lastHeavy && n.lossPct != null) _chip('مفحوص 1472B', pal.g1, pal),
                  if (n.version.isNotEmpty) _chip('v${n.version}', pal.muted, pal, ltr: true),
                  if (n.note.isNotEmpty) _chip(n.note, pal.sub, pal),
                ],
              ),

              const SizedBox(height: 9),

              // Row 3: Fast Engineer Action Dock
              Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: _dockBtn('التفاصيل', Icons.insights_rounded, pal.g1, onOpenXRay),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    flex: 3,
                    child: _dockBtn('فحص 1472B', Icons.bolt_rounded, pal.warn, n.ip.isEmpty ? null : onHeavyStress),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    flex: 3,
                    child: _dockBtn('فتح الجهاز', Icons.open_in_browser_rounded, pal.ok, n.ip.isEmpty ? null : onOpenWeb),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _chip(String text, Color col, NovaPalette pal, {bool ltr = false}) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 7.5, vertical: 2.5),
        decoration: BoxDecoration(color: pal.pill, borderRadius: BorderRadius.circular(8), border: Border.all(color: col.withAlpha(0x32))),
        child: ltr
            ? _Ltr(text, style: TextStyle(color: col, fontSize: 10, fontWeight: FontWeight.w700))
            : Text(text, style: TextStyle(color: col, fontSize: 10, fontWeight: FontWeight.w700)),
      );

  Widget _dockBtn(String label, IconData icon, Color col, VoidCallback? onTap) => Opacity(
        opacity: onTap == null ? 0.35 : 1.0,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(11),
          child: Container(
            height: 44,
            padding: const EdgeInsets.symmetric(vertical: 6.5, horizontal: 5),
            decoration: BoxDecoration(color: col.withAlpha(0x1E), borderRadius: BorderRadius.circular(11), border: Border.all(color: col.withAlpha(0x45))),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, color: col, size: 13.5),
                const SizedBox(width: 4),
                Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: col, fontSize: 10.5, fontWeight: FontWeight.w800))),
              ],
            ),
          ),
        ),
      );
}

/* ============================================================================
 * LIVE RADIO NOC X-RAY SHEET (1-SECOND PING & JITTER OSCILLOSCOPE + 1472B STRESS)
 * ==========================================================================*/

class _RadioNocXRaySheet extends StatefulWidget {
  final _RadioNode node;
  final _PortInfo? portInfo;
  final VoidCallback onPinOrEdit;
  final VoidCallback? onInspectPort;

  const _RadioNocXRaySheet({
    required this.node,
    required this.portInfo,
    required this.onPinOrEdit,
    required this.onInspectPort,
  });

  @override
  State<_RadioNocXRaySheet> createState() => _RadioNocXRaySheetState();
}

class _RadioNocXRaySheetState extends State<_RadioNocXRaySheet> {
  Timer? _timer;
  bool _running = true;
  bool _tickBusy = false;
  bool _heavy1472 = false;
  String _probeError = '';

  int _sent = 0;
  int _recv = 0;
  double _lastMs = 0;
  double _minMs = 0;
  double _maxMs = 0;
  double _avgMs = 0;
  double _jitterMs = 0;
  double _sumMs = 0;
  double _jitterSum = 0;
  int _jitterSamples = 0;
  double? _prevOkMs;

  // negative value = packet dropped!
  final List<double> _samples = List<double>.filled(32, 0.0, growable: true);

  @override
  void initState() {
    super.initState();
    if (widget.node.ip.isNotEmpty) {
      _startLoop();
    } else {
      _running = false;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _resetStats() {
    _sent = 0;
    _recv = 0;
    _lastMs = 0;
    _minMs = 0;
    _maxMs = 0;
    _avgMs = 0;
    _jitterMs = 0;
    _sumMs = 0;
    _jitterSum = 0;
    _jitterSamples = 0;
    _prevOkMs = null;
    _probeError = '';
    _samples.fillRange(0, _samples.length, 0.0);
  }

  void _startLoop() {
    _timer?.cancel();
    _tick();
    _timer = Timer.periodic(const Duration(milliseconds: 1100), (_) {
      if (_running && !_tickBusy && mounted) _tick();
    });
  }

  Future<void> _tick() async {
    if (!mounted || _tickBusy || widget.node.ip.isEmpty) return;
    _tickBusy = true;
    try {
      final stat = await _probeRadio(widget.node.ip, count: 1, size: _heavy1472 ? 1472 : 56, interval: '250ms');
      if (!mounted) return;
      if (stat.error.isNotEmpty) {
        setState(() => _probeError = stat.error);
        return;
      }
      setState(() {
        _probeError = '';
        _sent++;
        if (stat.recv > 0) {
          _recv++;
          final ms = stat.avgMs;
          _lastMs = ms;
          if (_recv == 1 || ms < _minMs) _minMs = ms;
          if (ms > _maxMs) _maxMs = ms;
          _sumMs += ms;
          _avgMs = _sumMs / _recv;
          if (_prevOkMs != null) {
            _jitterSum += (ms - _prevOkMs!).abs();
            _jitterSamples++;
            _jitterMs = _jitterSum / _jitterSamples;
          }
          _prevOkMs = ms;
          _samples.add(ms);
        } else {
          _samples.add(-1.0);
        }
        if (_samples.length > 32) _samples.removeAt(0);

        widget.node.avgMs = _recv > 0 ? _avgMs : null;
        widget.node.jitterMs = _recv > 0 ? _jitterMs : null;
        widget.node.lossPct = _sent > 0 ? (((_sent - _recv) / _sent) * 100).round().clamp(0, 100) : null;
        widget.node.lastHeavy = _heavy1472;
        if (stat.recv > 0) {
          widget.node.latencyHistory.add(stat.avgMs);
          if (widget.node.latencyHistory.length > 14) widget.node.latencyHistory.removeAt(0);
        }
      });
    } catch (e) {
      if (mounted) setState(() => _probeError = e.toString());
    } finally {
      _tickBusy = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final n = widget.node;
    final lossPct = _sent > 0 ? (((_sent - _recv) / _sent) * 100).round().clamp(0, 100) : 0;

    final String verdict;
    final Color vCol;
    if (_probeError.isNotEmpty) {
      verdict = 'تعذّر تنفيذ الفحص من الراوتر: $_probeError';
      vCol = pal.warn;
    } else if (_sent == 0) {
      verdict = 'جارٍ قياس استقرار رابط الصحن…';
      vCol = pal.g1;
    } else if (lossPct >= 100) {
      verdict = 'الصحن لا يستجيب (فاصل أو Ping محجوب)';
      vCol = pal.err;
    } else if (lossPct > 0) {
      verdict = _heavy1472
          ? 'فقدان حزم $lossPct% بالحجم الثقيل 1472B — مؤشر قوي على ضعف توجيه، تداخل RF، أو عطل كابل!'
          : 'فقدان حزم $lossPct% — افحص الإشارة والفيش والتغذية الكهربائية';
      vCol = pal.err;
    } else if (_jitterMs >= 10.0 || _avgMs >= 30.0) {
      verdict = 'تذبذب عالٍ (Jitter ${_jitterMs.toStringAsFixed(1)}ms) — راجع التردد والضجيج (Noise Floor)';
      vCol = pal.warn;
    } else {
      verdict = _heavy1472
          ? 'رابط ممتاز تحت الضغط الثقيل 1472B (0% فقدان • Jitter ${_jitterMs.toStringAsFixed(1)}ms) ✓'
          : 'الرابط نقي ومستقر — جرّب «ضغط ثقيل 1472B» لاختبار التوجيه الحقيقي ✓';
      vCol = pal.ok;
    }

    return Container(
      constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.90),
      padding: EdgeInsets.fromLTRB(18, 12, 18, 20 + MediaQuery.paddingOf(context).bottom),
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
          const SizedBox(height: 12),
          Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(gradient: pal.gold, borderRadius: BorderRadius.circular(13)),
                child: Icon(_roleIcon(n.role), color: pal.gDark, size: 22),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(n.displayName, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.g1, fontSize: 17.5, fontWeight: FontWeight.w800)),
                    _Ltr('${n.ip}${n.mac.isNotEmpty ? ' • ${n.mac}' : ''}', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.muted, fontSize: 11)),
                  ],
                ),
              ),
              IconButton(
                icon: Icon(_running ? Icons.pause_circle_outline_rounded : Icons.play_circle_outline_rounded, color: _running ? pal.ok : pal.g1, size: 26),
                onPressed: () {
                  _hTap();
                  setState(() => _running = !_running);
                  if (_running) {
                    _startLoop();
                  } else {
                    _timer?.cancel();
                  }
                },
              ),
            ],
          ),
          const SizedBox(height: 10),
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    padding: const EdgeInsets.all(4),
                    decoration: BoxDecoration(color: pal.input, borderRadius: BorderRadius.circular(14), border: Border.all(color: pal.g1.withAlpha(0x24))),
                    child: Row(
                      children: [
                        _modeChip('بنج قياسي (56B)', !_heavy1472, () {
                          setState(() {
                            _heavy1472 = false;
                            _resetStats();
                          });
                        }, pal),
                        _modeChip('اختبار ضغط RF ثقيل (1472B)', _heavy1472, () {
                          setState(() {
                            _heavy1472 = true;
                            _resetStats();
                          });
                        }, pal),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),

                  _FastCard(
                    radius: 20,
                    goldTint: true,
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            _Ltr(
                              _recv > 0 ? '${_lastMs.toStringAsFixed(1)} ms' : (_sent > 0 ? 'TIMEOUT' : '…'),
                              style: TextStyle(color: lossPct > 0 ? pal.err : pal.g1, fontSize: 24, fontWeight: FontWeight.w800),
                            ),
                            _Ltr('$_recv / $_sent  •  ${_heavy1472 ? '1472B' : '56B'}', style: TextStyle(color: pal.muted, fontSize: 11.5, fontWeight: FontWeight.w700)),
                          ],
                        ),
                        const SizedBox(height: 8),
                        SizedBox(
                          height: 78,
                          child: RepaintBoundary(
                            child: CustomPaint(painter: _LatencyWavePainter(_samples, pal)),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            _statBox('أدنى/متوسط', _recv > 0 ? '${_minMs.toStringAsFixed(0)}/${_avgMs.toStringAsFixed(1)}' : '—', pal.g1, pal),
                            const SizedBox(width: 6),
                            _statBox('Jitter', _recv > 1 ? '${_jitterMs.toStringAsFixed(1)}ms' : '—', _jitterMs >= 10 ? pal.warn : pal.sky, pal),
                            const SizedBox(width: 6),
                            _statBox('الأعلى', _recv > 0 ? '${_maxMs.toStringAsFixed(1)}ms' : '—', pal.text, pal),
                            const SizedBox(width: 6),
                            _statBox('الفقدان', '$lossPct%', lossPct > 0 ? pal.err : pal.ok, pal),
                          ],
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 9),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                    decoration: BoxDecoration(color: vCol.withAlpha(0x22), borderRadius: BorderRadius.circular(14), border: Border.all(color: vCol.withAlpha(0x55))),
                    child: Text(verdict, style: TextStyle(color: vCol, fontSize: 12, fontWeight: FontWeight.w700)),
                  ),

                  const SizedBox(height: 10),
                  _FastCard(
                    radius: 18,
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      children: [
                        _kv('الشركة / النوع', '${n.vendor} • ${_roleLabelAr(n.role)}', pal),
                        if (n.board.isNotEmpty) _kv('الموديل', n.board, pal, ltr: true),
                        if (n.iface.isNotEmpty)
                          _kv('المنفذ على الراوتر', '${n.iface}${widget.portInfo?.speed.isNotEmpty == true ? ' (${widget.portInfo!.speed})' : ''}', pal, ltr: true),
                        if (n.version.isNotEmpty) _kv('الإصدار', n.version, pal, ltr: true),
                        if (n.uptime.isNotEmpty) _kv('مدة التشغيل', n.uptime, pal, ltr: true),
                        if (n.note.isNotEmpty) _kv('ملاحظة', n.note, pal),
                      ],
                    ),
                  ),

                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: _NocBtn(
                          label: 'فتح HTTP',
                          icon: Icons.public_rounded,
                          primary: !n.preferHttps,
                          onTap: n.ip.isEmpty ? null : () => openExternalUrl('http://${n.ip}'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _NocBtn(
                          label: 'فتح HTTPS',
                          icon: Icons.lock_outline_rounded,
                          primary: n.preferHttps,
                          onTap: n.ip.isEmpty ? null : () => openExternalUrl('https://${n.ip}'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: _NocBtn(
                          label: n.pinned ? 'تعديل التثبيت' : 'تثبيت الصحن',
                          icon: Icons.push_pin_rounded,
                          onTap: widget.onPinOrEdit,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _NocBtn(
                          label: 'نسخ IP',
                          icon: Icons.copy_rounded,
                          onTap: n.ip.isEmpty
                              ? null
                              : () async {
                                  await copyToClipboard(n.ip);
                                  if (context.mounted) showNovaToast(context, 'تم نسخ ${n.ip} ✓');
                                },
                        ),
                      ),
                    ],
                  ),
                  if (widget.onInspectPort != null) ...[
                    const SizedBox(height: 8),
                    _NocBtn(
                      label: 'فحص كابل ومنفذ ${n.iface} (Cable-Test / PoE)',
                      icon: Icons.cable_rounded,
                      onTap: widget.onInspectPort,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _modeChip(String label, bool on, VoidCallback onTap, NovaPalette pal) => Expanded(
        child: InkWell(
          onTap: () {
            _hTap();
            onTap();
          },
          borderRadius: BorderRadius.circular(10),
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 8),
            decoration: BoxDecoration(gradient: on ? pal.gold : null, borderRadius: BorderRadius.circular(10)),
            child: Center(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: on ? pal.gDark : pal.muted, fontSize: 11, fontWeight: FontWeight.w800))),
          ),
        ),
      );

  Widget _statBox(String k, String v, Color col, NovaPalette pal) => Expanded(
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
          decoration: BoxDecoration(color: pal.pill, borderRadius: BorderRadius.circular(10), border: Border.all(color: col.withAlpha(0x35))),
          child: Column(
            children: [
              _Ltr(v, style: TextStyle(color: col, fontSize: 12, fontWeight: FontWeight.w800)),
              Text(k, style: TextStyle(color: pal.muted, fontSize: 9.2)),
            ],
          ),
        ),
      );

  Widget _kv(String k, String v, NovaPalette pal, {bool ltr = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            Text(k, style: TextStyle(color: pal.muted, fontSize: 11.5)),
            const SizedBox(width: 8),
            Expanded(
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                child: ltr
                    ? _Ltr(v, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 12, fontWeight: FontWeight.w700))
                    : Text(v, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 12, fontWeight: FontWeight.w700)),
              ),
            ),
          ],
        ),
      );
}

/* ============================================================================
 * PHYSICAL PORT & CABLE DIAGNOSTIC SHEET (Monitor + Cable-Test + PoE/Bounce)
 * ==========================================================================*/

class _PortCableDiagnosticSheet extends StatefulWidget {
  final _PortInfo port;
  final List<_RadioNode> attachedNodes;
  final VoidCallback onPortChanged;

  const _PortCableDiagnosticSheet({
    required this.port,
    required this.attachedNodes,
    required this.onPortChanged,
  });

  @override
  State<_PortCableDiagnosticSheet> createState() => _PortCableDiagnosticSheetState();
}

class _PortCableDiagnosticSheetState extends State<_PortCableDiagnosticSheet> {
  bool _loading = true;
  bool _busy = false;
  Map<String, String> _monitorRow = {};
  Map<String, String> _cableRow = {};
  String _cableNote = '';

  @override
  void initState() {
    super.initState();
    _runMonitor();
  }

  Future<void> _runMonitor() async {
    if (!mounted) return;
    setState(() => _loading = true);
    try {
      final r = await MikroTikClient.instance.command(
        '/interface/ethernet/monitor',
        {'numbers': widget.port.name, 'once': ''},
        const Duration(seconds: 7),
      );
      if (!mounted) return;
      setState(() {
        _monitorRow = r.ok && r.rows.isNotEmpty ? r.rows.first : {};
        _loading = false;
      });
      if (!r.ok) showNovaToast(context, 'تعذر قراءة حالة المنفذ: ${r.error}', error: true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      showNovaToast(context, 'تعذر قراءة حالة المنفذ: $e', error: true);
    }
  }

  Future<void> _runCableTest() async {
    if (_busy || !mounted) return;
    _hHeavy();
    setState(() {
      _busy = true;
      _cableNote = 'جارٍ فحص أزواج الكابل (TDR)…';
    });
    try {
      final r = await MikroTikClient.instance.command(
        '/interface/ethernet/cable-test',
        {'numbers': widget.port.name, 'once': ''},
        const Duration(seconds: 10),
      );
      if (!mounted) return;
      setState(() {
        if (r.ok && r.rows.isNotEmpty) {
          _cableRow = r.rows.first;
          _cableNote = '';
        } else {
          _cableNote = 'هذا المنفذ أو موديل الراوتر لا يدعم TDR Cable-Test (${r.error})';
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _cableNote = 'تعذّر إكمال فحص الكابل: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _poeCycleOrBounce({required bool poe}) async {
    final pal = NovaThemeScope.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: pal.cardTop,
        title: Text(poe ? 'إعادة تشغيل PoE للمنفذ ${widget.port.name}' : 'إعادة تشغيل المنفذ ${widget.port.name}', style: TextStyle(color: pal.warn, fontWeight: FontWeight.w700)),
        content: Text(
          poe
              ? 'سيتم قطع تغذية PoE عن الجهاز المتصل لمدة 5 ثوانٍ. قد ينقطع اتصال هذا الجهاز مؤقتاً.'
              : 'سيُعطّل المنفذ 3 ثوانٍ ثم سيُعاد تفعيله. تحذير: إذا كان هذا منفذ الإدارة أو الرفع فقد ينقطع اتصالك بالراوتر والتطبيق.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('إلغاء')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: pal.warn, foregroundColor: Colors.black),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('أفهم المخاطر، نفّذ'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    final api = MikroTikClient.instance;
    var disableSucceeded = false;
    var reenabled = false;
    var restoreAttempted = false;
    var restoreSucceeded = false;
    try {
      if (poe) {
        final r = await api.command('/interface/ethernet/poe/power-cycle', {'numbers': widget.port.name, 'duration': '5s'});
        if (!mounted) return;
        showNovaToast(context, r.ok ? 'أُرسل أمر إعادة تشغيل PoE بنجاح ✓' : 'تعذر تنفيذ PoE على هذا المنفذ: ${r.error}', error: !r.ok);
        if (!r.ok) return;
      } else {
        if (widget.port.id.isEmpty) throw StateError('معرّف المنفذ غير متاح؛ أُلغيت العملية لحمايته');
        final r1 = await api.command('/interface/set', {'.id': widget.port.id, 'disabled': 'yes'});
        if (!r1.ok) throw Exception(r1.error);
        disableSucceeded = true;
        try {
          await Future<void>.delayed(const Duration(seconds: 3));
          final r2 = await api.command('/interface/set', {'.id': widget.port.id, 'disabled': 'no'});
          if (!r2.ok) throw Exception(r2.error);
          reenabled = true;
        } finally {
          if (disableSucceeded && !reenabled) {
            restoreAttempted = true;
            final restore = await api.command(
              '/interface/set',
              {'.id': widget.port.id, 'disabled': 'no'},
              const Duration(seconds: 8),
            );
            restoreSucceeded = restore.ok;
            if (!restore.ok) {
              throw StateError('تعذر إعادة تفعيل ${widget.port.name}. قد يبقى المنفذ معطّلاً: ${restore.error}');
            }
          }
        }
        if (mounted) showNovaToast(context, 'تمت إعادة تفعيل المنفذ ${widget.port.name} ✓');
      }
      widget.onPortChanged();
      await Future<void>.delayed(const Duration(seconds: 2));
      if (mounted) _runMonitor();
    } catch (e) {
      if (mounted) {
        final message = !poe && restoreAttempted && restoreSucceeded
            ? 'تعذرت إعادة التفاوض، لكن تمت إعادة تفعيل المنفذ احتياطياً. السبب: $e'
            : e.toString().replaceFirst('Exception: ', '');
        showNovaToast(context, message, error: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final p = widget.port;
    final rate = (_monitorRow['rate'] ?? p.speed).trim();
    final status = (_monitorRow['status'] ?? (p.running ? 'link-ok' : 'no-link')).trim();
    final duplex = _monitorRow['full-duplex'] == 'true' ? 'Full Duplex' : (_monitorRow['full-duplex'] == 'false' ? 'Half Duplex ⚠️' : '');
    final sfpTemp = (_monitorRow['sfp-temperature'] ?? '').trim();
    final sfpRx = (_monitorRow['sfp-rx-power'] ?? '').trim();

    return Container(
      constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.88),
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
          Text('تشخيص منفذ وكابل ${p.name}', style: TextStyle(color: pal.g1, fontSize: 17.5, fontWeight: FontWeight.w800)),
          const SizedBox(height: 12),
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_loading)
                    Padding(padding: const EdgeInsets.symmetric(vertical: 20), child: Center(child: CircularProgressIndicator(color: pal.g1)))
                  else
                    _FastCard(
                      radius: 18,
                      goldTint: true,
                      padding: const EdgeInsets.all(13),
                      child: Column(
                        children: [
                          _row('حالة الرابط', status, pal, ltr: true),
                          _row('السرعة المتفاوض عليها', rate.isNotEmpty ? rate : '—', pal, ltr: true),
                          if (duplex.isNotEmpty) _row('Duplex', duplex, pal, ltr: true),
                          _row('عدد مرات الفصل (Flaps)', '${p.linkDowns}', pal, ltr: true),
                          _row('أخطاء RX / TX', '${p.rxErrors} / ${p.txErrors}', pal, ltr: true),
                          if (sfpTemp.isNotEmpty) _row('حرارة SFP', '$sfpTemp°C', pal, ltr: true),
                          if (sfpRx.isNotEmpty) _row('إشارة SFP الضوئية RX', '$sfpRx dBm', pal, ltr: true),
                        ],
                      ),
                    ),

                  if (_cableRow.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    _FastCard(
                      radius: 18,
                      accentStripe: pal.ok,
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('نتيجة فحص أزواج الكابل (TDR Cable-Test):', style: TextStyle(color: pal.ok, fontSize: 12, fontWeight: FontWeight.w700)),
                          const SizedBox(height: 6),
                          ..._cableRow.entries.where((e) => e.value.isNotEmpty).map((e) => _row(e.key, e.value, pal, ltr: true)),
                        ],
                      ),
                    ),
                  ],

                  if (_cableNote.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(color: pal.warnBg, borderRadius: BorderRadius.circular(12)),
                      child: Text(_cableNote, style: TextStyle(color: pal.warn, fontSize: 11.5)),
                    ),
                  ],

                  if (widget.attachedNodes.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text('الصحون الموصولة بهذا المنفذ (${widget.attachedNodes.length}):', style: TextStyle(color: pal.g2, fontSize: 12, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      runSpacing: 5,
                      children: widget.attachedNodes
                          .map((d) => Container(
                                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                                decoration: BoxDecoration(color: pal.pill, borderRadius: BorderRadius.circular(9)),
                                child: Text('${d.displayName} (${d.ip})', style: TextStyle(color: pal.text, fontSize: 11)),
                              ))
                          .toList(),
                    ),
                  ],

                  const SizedBox(height: 14),
                  _NocBtn(
                    label: 'فحص أزواج الكابل (TDR Cable-Test)',
                    icon: Icons.electrical_services_rounded,
                    primary: true,
                    loading: _busy,
                    onTap: _runCableTest,
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: _NocBtn(
                          label: 'إعادة إقلاع PoE',
                          icon: Icons.bolt_rounded,
                          loading: _busy,
                          onTap: () => _poeCycleOrBounce(poe: true),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _NocBtn(
                          label: 'رسترة المنفذ (3ث)',
                          icon: Icons.restart_alt_rounded,
                          danger: true,
                          loading: _busy,
                          onTap: () => _poeCycleOrBounce(poe: false),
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
    );
  }

  Widget _row(String k, String v, NovaPalette pal, {bool ltr = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            Text(k, style: TextStyle(color: pal.muted, fontSize: 12)),
            const SizedBox(width: 8),
            Expanded(
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                child: ltr
                    ? _Ltr(v, style: TextStyle(color: pal.text, fontSize: 12.5, fontWeight: FontWeight.w700))
                    : Text(v, style: TextStyle(color: pal.text, fontSize: 12.5, fontWeight: FontWeight.w700)),
              ),
            ),
          ],
        ),
      );
}

/* ============================================================================
 * SMOOTH CUBIC BÉZIER LATENCY & DROP OSCILLOSCOPE + MINI SPARK PAINTERS
 * ==========================================================================*/

class _LatencyWavePainter extends CustomPainter {
  final List<double> samples;
  final NovaPalette pal;

  _LatencyWavePainter(this.samples, this.pal);

  @override
  void paint(Canvas canvas, Size size) {
    if (samples.length < 2) return;
    double mx = 10.0;
    for (final v in samples) {
      if (v > mx) mx = v;
    }
    mx *= 1.2;

    final grid = Paint()
      ..color = const Color(0x14FFFFFF)
      ..strokeWidth = 0.8;
    for (int g = 1; g <= 2; g++) {
      final y = size.height * (g / 3);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }

    final dx = size.width / (samples.length - 1);
    final line = Path();
    bool started = false;
    final dropPaint = Paint()
      ..color = pal.err
      ..strokeWidth = 2.0;

    for (int i = 0; i < samples.length; i++) {
      final v = samples[i];
      final x = i * dx;
      if (v < 0) {
        canvas.drawLine(Offset(x, 4), Offset(x, size.height - 4), dropPaint);
        continue;
      }
      final y = size.height - 5 - (v / mx).clamp(0.0, 1.0) * (size.height - 12);
      if (!started) {
        line.moveTo(x, y);
        started = true;
      } else {
        final prevVal = samples[i - 1] >= 0 ? samples[i - 1] : v;
        final px = (i - 1) * dx;
        final py = size.height - 5 - (prevVal / mx).clamp(0.0, 1.0) * (size.height - 12);
        final cx = (px + x) * 0.5;
        line.cubicTo(cx, py, cx, y, x, y);
      }
    }

    if (started) {
      final fill = Path.from(line)
        ..lineTo(size.width, size.height)
        ..lineTo(0, size.height)
        ..close();
      canvas.drawPath(
        fill,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [pal.g1.withAlpha(0x52), pal.g1.withAlpha(0)],
          ).createShader(Rect.fromLTWH(0, 0, size.width, size.height)),
      );
      canvas.drawPath(
        line,
        Paint()
          ..color = pal.g1
          ..strokeWidth = 2.0
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _LatencyWavePainter old) => true;
}

class _MiniLatSparkPainter extends CustomPainter {
  final List<double> data;
  final Color color;
  _MiniLatSparkPainter(this.data, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    if (data.length < 2) return;
    double mx = 5.0;
    for (final v in data) {
      if (v > mx) mx = v;
    }
    final p = Path();
    final dx = size.width / (data.length - 1);
    for (int i = 0; i < data.length; i++) {
      final x = i * dx;
      final y = size.height - 1.5 - (data[i] / mx).clamp(0.0, 1.0) * (size.height - 3);
      if (i == 0) {
        p.moveTo(x, y);
      } else {
        final px = (i - 1) * dx;
        final py = size.height - 1.5 - (data[i - 1] / mx).clamp(0.0, 1.0) * (size.height - 3);
        final cx = (px + x) * 0.5;
        p.cubicTo(cx, py, cx, y, x, y);
      }
    }
    canvas.drawPath(
      p,
      Paint()
        ..color = color
        ..strokeWidth = 1.5
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant _MiniLatSparkPainter old) => true;
}

/* ============================================================================
 * ZERO-OVERDRAW FAST CARD & MICRO CONTROLS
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
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          gradient: gold ? pal.gold : pal.cardBg,
          borderRadius: BorderRadius.circular(13),
          border: gold ? null : Border.all(color: pal.g1.withAlpha(0x32)),
          boxShadow: gold ? novaDepth(pal, lift: .5) : null,
        ),
        child: Icon(icon, size: 18.5, color: gold ? pal.gDark : pal.g1),
      ),
    );
  }
}

class _NocBtn extends StatelessWidget {
  final String label;
  final IconData? icon;
  final bool primary;
  final bool danger;
  final bool loading;
  final VoidCallback? onTap;

  const _NocBtn({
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
            color: grad == null ? pal.pill : null,
            borderRadius: BorderRadius.circular(15),
            border: grad != null ? null : Border.all(color: danger ? pal.err.withAlpha(0x66) : pal.g1.withAlpha(0x30)),
            boxShadow: grad != null ? novaDepth(pal, lift: .6) : null,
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

/* ============================================================================
 * V2 FLEET HEALTH CORE: حلقة صحة الأسطول، محسوبة من قياسات الفحص الحية
 * ==========================================================================*/

class _HealthRingPainter extends CustomPainter {
  final double progress;
  final Color a;
  final Color b;
  final Color track;

  _HealthRingPainter({required this.progress, required this.a, required this.b, required this.track});

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.shortestSide / 2 - 6;
    final rect = Rect.fromCircle(center: c, radius: r);

    canvas.drawCircle(
      c,
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 7
        ..color = track,
    );

    final p = progress.clamp(0.0, 1.0);
    if (p <= 0) return;

    canvas.drawArc(
      rect,
      -math.pi / 2,
      2 * math.pi * p,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 7
        ..strokeCap = StrokeCap.round
        ..shader = SweepGradient(
          startAngle: -math.pi / 2,
          endAngle: 3 * math.pi / 2,
          colors: [a, b, a],
        ).createShader(rect),
    );

    final ang = -math.pi / 2 + 2 * math.pi * p;
    final tip = c + Offset(math.cos(ang), math.sin(ang)) * r;
    canvas.drawCircle(
      tip,
      4.5,
      Paint()
        ..color = b
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, 3),
    );
  }

  @override
  bool shouldRepaint(covariant _HealthRingPainter old) =>
      old.progress != progress || old.a != a || old.b != b || old.track != track;
}

class _FleetHealthCore extends StatelessWidget {
  final List<_RadioNode> nodes;
  final NovaPalette pal;

  const _FleetHealthCore({required this.nodes, required this.pal});

  @override
  Widget build(BuildContext context) {
    if (nodes.isEmpty) return const SizedBox.shrink();

    final probed = nodes.where((n) => n.lossPct != null).toList();
    final healthy = probed.where((n) => n.isHealthy).length;
    final offline = probed.where((n) => n.isOffline).length;
    final degraded = probed.where((n) => n.isDegraded && !n.isOffline).length;
    final sla = probed.isEmpty ? null : healthy / probed.length;

    final lats = probed.map((n) => n.avgMs).whereType<double>().toList();
    final jits = probed.map((n) => n.jitterMs).whereType<double>().toList();
    final avgLat = lats.isEmpty ? null : lats.reduce((x, y) => x + y) / lats.length;
    final avgJit = jits.isEmpty ? null : jits.reduce((x, y) => x + y) / jits.length;

    final Color a;
    final Color b;
    final String verdict;
    if (sla == null) {
      a = pal.muted;
      b = pal.g1;
      verdict = 'لم يُفحص بعد';
    } else if (sla >= 0.9) {
      a = pal.ok;
      b = pal.g1;
      verdict = 'الأسطول مستقر';
    } else if (sla >= 0.7) {
      a = pal.warn;
      b = pal.g1;
      verdict = 'تحت المراقبة';
    } else {
      a = pal.err;
      b = pal.warn;
      verdict = 'حالة حرجة';
    }

    final pct = sla == null ? '—' : '${(sla * 100).round()}%';

    return Container(
      margin: const EdgeInsets.fromLTRB(14, 0, 14, 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        gradient: pal.cardGoldBg,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: a.withAlpha(0x55)),
        boxShadow: novaDepth(pal, lift: .8),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 66,
            height: 66,
            child: Stack(
              alignment: Alignment.center,
              children: [
                CustomPaint(
                  size: const Size(66, 66),
                  painter: _HealthRingPainter(progress: sla ?? 0, a: a, b: b, track: pal.g1.withAlpha(0x1A)),
                ),
                _Ltr(pct, style: TextStyle(color: pal.text, fontSize: 15, fontWeight: FontWeight.w800)),
              ],
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(verdict, style: TextStyle(color: a, fontSize: 15, fontWeight: FontWeight.w800)),
                const SizedBox(height: 4),
                Text(
                  '${probed.length} مفحوص • $healthy سليم • $degraded تذبذب • $offline فاصل',
                  style: TextStyle(color: pal.muted, fontSize: 11.5),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    _metric('الكمون', avgLat == null ? '—' : '${avgLat.toStringAsFixed(1)}ms', pal.sky),
                    const SizedBox(width: 8),
                    _metric(
                      'Jitter',
                      avgJit == null ? '—' : '${avgJit.toStringAsFixed(1)}ms',
                      avgJit != null && avgJit >= 10 ? pal.warn : pal.g1,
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

  Widget _metric(String k, String v, Color col) => Expanded(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          decoration: BoxDecoration(
            color: pal.pill,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: col.withAlpha(0x33)),
          ),
          child: Column(
            children: [
              Text(k, style: TextStyle(color: pal.muted, fontSize: 9.5)),
              const SizedBox(height: 2),
              _Ltr(v, style: TextStyle(color: col, fontSize: 12, fontWeight: FontWeight.w800)),
            ],
          ),
        ),
      );
}
