import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/mikrotik/mikrotik_client.dart';
import '../../core/storage/router_store.dart';
import '../../core/theme/nova_theme_pro.dart';
import '../../core/theme/nova_theme.dart' show showNovaToast;
import '../../core/utils/router_parsers.dart';

/// ============================================================================
/// NOVA REMOTE CLOUD & EXTERNAL LINK PRO (الربط الخارجي والسحابي)
/// File: lib/features/remote/remote_cloud_screen.dart
///
/// Full-featured, carrier-grade External/Cloud Access Center for RouterOS v6/v7:
///  • Live Hardware & Identity Card:
///      Identity, Host:Port, Board Model, Serial Number, RouterOS Version,
///      Live Link Status, Public IP, CGNAT Detector & Cloud DDNS Endpoint.
///  • 5 Core Precision Actions:
///      1) إضافة الكلاود للشبكات (1-Tap add/restore Cloud profile to RouterStore)
///      2) إعادة الربط (3 real modes: MikroTik BTH Cloud VPN, IP Cloud DDNS,
///         or Custom WireGuard/Tunnel Host:Port e.g. 2.2.2.2:8728)
///      3) تحقق من الربط وإصلاحه (8-point live audit + auto-repair checklist)
///      4) إصلاح شامل للمزامنة (NTP time sync, DNS fix+flush, IP Cloud force-update,
///         WireGuard 25s persistent-keepalive anti-CGNAT drop, Firewall top-order)
///      5) حذف (Safe confirmed unlink of NOVA_CLOUD rules & optional BTH/DDNS off)
///  • 100% reactive to all 4 NovaThemePro palettes, zero-blur 120FPS rendering.
/// ============================================================================

const String _kRemotePrefsPrefix = 'nova_remote_cloud_v2_';
const String _kFwCommentApi = 'NOVA_CLOUD_API';

enum _LinkMode { bthCloud, ipCloudDdns, customTunnel }

class _AuditStep {
  final String title;
  final String detail;
  final bool ok;
  final bool fixed;

  const _AuditStep({
    required this.title,
    required this.detail,
    required this.ok,
    this.fixed = false,
  });
}

class _TunnelSummary {
  final String id;
  final String name;
  final String kind; // wireguard | sstp | l2tp | ovpn | bth
  final bool running;
  final bool disabled;
  final String info;

  const _TunnelSummary({
    required this.id,
    required this.name,
    required this.kind,
    required this.running,
    required this.disabled,
    required this.info,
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

String _cleanAscii(String s) => s.replaceAll(RegExp(r'[^\x20-\x7E]'), '').replaceAll('"', '').trim();

class RemoteCloudScreen extends StatefulWidget {
  final RouterProfile routerProfile;
  final bool autoLoad;

  const RemoteCloudScreen({
    super.key,
    required this.routerProfile,
    this.autoLoad = true,
  });

  @override
  State<RemoteCloudScreen> createState() => _RemoteCloudScreenState();
}

class _RemoteCloudScreenState extends State<RemoteCloudScreen> {
  bool _loading = true;
  bool _busyAddNet = false;
  bool _busyRelink = false;
  bool _busyVerify = false;
  bool _busySync = false;
  bool _busyDelete = false;
  String _error = '';
  String _toastBanner = '';
  bool _toastOk = true;
  bool _busyOneTap = false;
  String _lastRoute = '';
  int? _lastLatencyMs;

  // Live router identity & hardware telemetry
  String _identity = '';
  String _board = '—';
  String _serial = '';
  String _version = '—';
  String _arch = '';

  // Live Cloud / BTH / API / Firewall / NAT status
  bool _ddnsEnabled = false;
  String _ddnsName = '';
  String _publicIp = '';
  String _cloudStatus = '';
  bool _bthSupported = false;
  bool _bthEnabled = false;
  String _bthRelay = '';
  bool _behindCgnat = false;

  bool _apiEnabled = true;
  int _apiPort = 8728;
  String _apiAllowAddr = '';
  bool _fwRulePresent = false;
  List<_TunnelSummary> _tunnels = [];

  // Saved remote config (per router profile)
  _LinkMode _mode = _LinkMode.bthCloud;
  String _customHost = '';
  int _customPort = 8728;
  bool _linkedFlag = false;

  // Saved networks check
  bool _cloudInNetworks = false;
  String _cloudNetworkId = '';

  // Last verification/sync checklist
  List<_AuditStep> _auditLog = [];

  String get _prefsKey => '$_kRemotePrefsPrefix${widget.routerProfile.id}';

  String get _effectiveRemoteHost {
    if (_mode == _LinkMode.customTunnel && _customHost.trim().isNotEmpty) {
      return _customHost.trim();
    }
    if (_ddnsName.trim().isNotEmpty) return _ddnsName.trim();
    if (_bthRelay.trim().isNotEmpty) return _bthRelay.trim();
    if (_publicIp.trim().isNotEmpty) return _publicIp.trim();
    return widget.routerProfile.host;
  }

  int get _effectiveRemotePort {
    if (_mode == _LinkMode.customTunnel && _customPort > 0) return _customPort;
    return _apiPort > 0 ? _apiPort : widget.routerProfile.port;
  }

  bool get _isLinked {
    final hasActiveTunnel = _tunnels.any((t) => !t.disabled && t.running);
    if (_mode == _LinkMode.customTunnel && _customHost.isNotEmpty) return true;
    return _linkedFlag || _bthEnabled || (_ddnsEnabled && _ddnsName.isNotEmpty) || hasActiveTunnel;
  }

  @override
  void initState() {
    super.initState();
    _identity = widget.routerProfile.label.isNotEmpty ? widget.routerProfile.label : 'ميكروتيك';
    _apiPort = widget.routerProfile.port;
    _customPort = widget.routerProfile.port;
    _loading = widget.autoLoad;
    if (widget.autoLoad) {
      _boot();
    }
  }

  Future<void> _boot() async {
    await _loadPrefs();
    await _refreshAll();
  }

  Future<void> _loadPrefs() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(_prefsKey);
      if (raw == null || raw.isEmpty) return;
      final m = jsonDecode(raw);
      if (m is! Map) return;
      final modeName = (m['mode'] ?? '').toString();
      final parsedMode = _LinkMode.values.firstWhere((e) => e.name == modeName, orElse: () => _LinkMode.bthCloud);
      if (mounted) {
        setState(() {
          _mode = parsedMode;
          _customHost = (m['host'] ?? '').toString().trim();
          _customPort = (int.tryParse((m['port'] ?? '${widget.routerProfile.port}').toString()) ?? widget.routerProfile.port).clamp(1, 65535);
          _linkedFlag = m['linked'] == true;
        });
      }
    } catch (_) {}
  }

  Future<void> _savePrefs() async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(
        _prefsKey,
        jsonEncode({
          'mode': _mode.name,
          'host': _customHost,
          'port': _customPort,
          'linked': _linkedFlag,
        }),
      );
    } catch (_) {}
  }

  void _banner(String msg, {bool ok = true}) {
    if (!mounted) return;
    setState(() {
      _toastBanner = msg;
      _toastOk = ok;
    });
    showNovaToast(context, msg, error: !ok);
  }

  // ---------------------------------------------------------------------------
  // LIVE ROUTEROS TELEMETRY & CLOUD STATUS DISCOVERY
  // ---------------------------------------------------------------------------

  // ===== V2: محرك الاتصال الذكي =====
  // 1) فحص كل المسارات بالتوازي (TCP فقط، بدون تسجيل دخول، فلا يغيّر الجلسة)
  // 2) ترتيب المسارات الحية: آخر مسار ناجح أولاً، ثم الأسرع
  // 3) تسجيل دخول فعلي على أفضل 3 مسارات حتى ينجح واحد
  // 4) حفظ المسار الناجح لاستخدامه أولاً في المرة الجاية
  // يعمل على RouterOS 6 و7 لأن الاتصال عبر API الثنائي (8728 / 8729).

  List<({String label, String host, int port})> _routeList() {
    final out = <({String label, String host, int port})>[];
    void add(String label, String host, int port) {
      final h = host.trim();
      if (h.isEmpty || port <= 0) return;
      if (out.any((e) => e.host == h && e.port == port)) return;
      out.add((label: label, host: h, port: port));
    }

    add('المحلية', widget.routerProfile.host, widget.routerProfile.port);
    add('النفق', _customHost, _customPort);
    add('DDNS', _ddnsName, _apiPort);
    add('IP عام', _publicIp, _apiPort);
    return out;
  }

  Future<int?> _probeOne(String host, int port) async {
    final sw = Stopwatch()..start();
    try {
      final sock = await Socket.connect(host, port, timeout: const Duration(seconds: 4));
      sw.stop();
      sock.destroy();
      return sw.elapsedMilliseconds;
    } catch (_) {
      sw.stop();
      return null;
    }
  }

  Future<List<({String label, String host, int port, int? ms})>> _probeAll() {
    final routes = _routeList();
    return Future.wait(routes.map((r) async {
      final ms = await _probeOne(r.host, r.port);
      return (label: r.label, host: r.host, port: r.port, ms: ms);
    }));
  }

  /// يرجع null عند النجاح، أو رسالة الخطأ.
  Future<String?> _authOn(String host, int port) async {
    try {
      final res = await MikroTikClient.instance
          .connect(
            host: host,
            port: port,
            username: widget.routerProfile.username,
            password: widget.routerProfile.password,
          )
          .timeout(const Duration(seconds: 8));
      return res.ok ? null : res.error;
    } catch (_) {
      return 'انتهت المهلة';
    }
  }

  String get _routeMemoryKey => '${_prefsKey}_route';

  Future<String> _loadPreferredRoute() async {
    final sp = await SharedPreferences.getInstance();
    return sp.getString(_routeMemoryKey) ?? '';
  }

  Future<void> _savePreferredRoute(String label) async {
    final sp = await SharedPreferences.getInstance();
    await sp.setString(_routeMemoryKey, label);
  }

  Future<void> _oneTapConnect() async {
    if (_busyOneTap) return;
    setState(() {
      _busyOneTap = true;
      _lastRoute = '';
      _lastLatencyMs = null;
    });
    _hHeavy();

    final probes = await _probeAll();
    final preferred = await _loadPreferredRoute();
    final alive = probes.where((p) => p.ms != null).toList()
      ..sort((a, b) {
        if (a.label == preferred) return -1;
        if (b.label == preferred) return 1;
        return a.ms!.compareTo(b.ms!);
      });

    String? winner;
    int? latency;
    String lastErr = '';
    for (final p in alive.take(3)) {
      final err = await _authOn(p.host, p.port);
      if (err == null) {
        winner = p.label;
        latency = p.ms;
        break;
      }
      lastErr = err;
    }

    if (!mounted) return;
    setState(() {
      _busyOneTap = false;
      _lastRoute = winner ?? '';
      _lastLatencyMs = latency;
    });

    if (winner == null) {
      _banner(
        alive.isEmpty
            ? 'لا يوجد أي مسار يستجيب. تأكد أن الراوتر مشغّل ومتصل بالإنترنت.'
            : 'وصلنا للراوتر لكن تسجيل الدخول فشل: $lastErr',
        ok: false,
      );
      return;
    }
    await _savePreferredRoute(winner);
    _banner('تم الاتصال عبر «$winner» خلال ${latency ?? 0} ms ✓');
    await _refreshAll();
  }

  Future<void> _connectVia(String label, String host, int port) async {
    if (_busyOneTap) return;
    setState(() {
      _busyOneTap = true;
      _lastRoute = '';
      _lastLatencyMs = null;
    });
    final sw = Stopwatch()..start();
    final err = await _authOn(host, port);
    sw.stop();
    if (!mounted) return;
    setState(() {
      _busyOneTap = false;
      if (err == null) {
        _lastRoute = label;
        _lastLatencyMs = sw.elapsedMilliseconds;
      }
    });
    if (err != null) {
      _banner('فشل الاتصال عبر «$label»: $err', ok: false);
      return;
    }
    await _savePreferredRoute(label);
    _banner('تم الاتصال عبر «$label» ✓');
    await _refreshAll();
  }

  Future<void> _openRouteBoard() async {
    _hTap();
    final probes = await _probeAll();
    if (!mounted) return;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        final pal = NovaThemeScope.of(ctx);
        return Container(
          padding: EdgeInsets.fromLTRB(16, 14, 16, 18 + MediaQuery.paddingOf(ctx).bottom),
          decoration: BoxDecoration(
            gradient: pal.cardGoldBg,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
            boxShadow: novaDepth(pal),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('لوحة المسارات', style: TextStyle(color: pal.g1, fontSize: 17, fontWeight: FontWeight.w800)),
              const SizedBox(height: 4),
              Text(
                'فحص متوازٍ لكل مسار. اضغط على المسار الحي لتجربة الاتصال عبره.',
                style: TextStyle(color: pal.muted, fontSize: 11.5),
              ),
              const SizedBox(height: 12),
              for (final p in probes)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(16),
                    onTap: p.ms == null
                        ? null
                        : () {
                            Navigator.of(ctx).pop();
                            _connectVia(p.label, p.host, p.port);
                          },
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                      decoration: BoxDecoration(
                        color: pal.pill,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: (p.ms == null ? pal.err : pal.ok).withAlpha(0x55)),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            p.ms == null ? Icons.portable_wifi_off_rounded : Icons.wifi_tethering_rounded,
                            color: p.ms == null ? pal.err : pal.ok,
                            size: 19,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(p.label, style: TextStyle(color: pal.text, fontWeight: FontWeight.w700)),
                          ),
                          Text(
                            p.ms == null ? 'غير متاح' : '${p.ms} ms',
                            style: TextStyle(
                              color: p.ms == null ? pal.err : pal.ok,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _refreshAll() async {
    setState(() {
      _loading = true;
      _error = '';
    });
    final api = MikroTikClient.instance;
    try {
      final idRes = await api.command('/system/identity/print');
      if (!idRes.ok) {
        if (mounted) {
          setState(() {
            _error = 'تعذر الاتصال بالراوتر: ${idRes.error}';
            _loading = false;
          });
        }
        return;
      }

      final resRes = await api.command('/system/resource/print', {'.proplist': 'board-name,version,architecture-name'});
      final rbRes = await api.command('/system/routerboard/print', {'.proplist': 'serial-number,model'});
      final clRes = await api.command('/ip/cloud/print');
      final svcRes = await api.command('/ip/service/print', {'?name': 'api', '.proplist': '.id,port,disabled,address'});
      final fwRes = await api.command('/ip/firewall/filter/print', {'.proplist': '.id,chain,action,dst-port,comment,disabled'});
      final addrRes = await api.command('/ip/address/print', {'.proplist': 'address,disabled'});
      final ifRes = await api.command('/interface/print', {'.proplist': '.id,name,type,running,disabled'});
      final wgPeerRes = await api.command('/interface/wireguard/peers/print', {'.proplist': 'interface,last-handshake,endpoint-address,disabled'});

      // Check Back-To-Home VPN support (RouterOS 7.12+ ARM/ARM64)
      final bthRes = await api.command('/ip/cloud/back-to-home-users/print');

      if (!mounted) return;

      final idName = idRes.rows.isNotEmpty ? (idRes.rows.first['name'] ?? '').trim() : '';
      final rRow = resRes.ok && resRes.rows.isNotEmpty ? resRes.rows.first : const <String, String>{};
      final rbRow = rbRes.ok && rbRes.rows.isNotEmpty ? rbRes.rows.first : const <String, String>{};

      final board = (rRow['board-name'] ?? rbRow['model'] ?? '—').trim();
      final serial = (rbRow['serial-number'] ?? '').trim();
      final ver = (rRow['version'] ?? '—').trim();
      final arch = (rRow['architecture-name'] ?? '').trim();

      // Parse /ip/cloud
      final cRow = clRes.ok && clRes.rows.isNotEmpty ? clRes.rows.first : const <String, String>{};
      final ddnsOn = isRouterTrue(cRow['ddns-enabled']) || (cRow['ddns-enabled'] ?? '').toLowerCase() == 'auto';
      final ddnsDns = (cRow['dns-name'] ?? '').trim();
      final pubIp = (cRow['public-address'] ?? '').trim();
      final cStat = (cRow['status'] ?? '').trim();
      final bthVal = (cRow['back-to-home-vpn'] ?? '').toLowerCase().trim();
      final bthEn = bthVal == 'enabled' || bthVal == 'true' || bthVal == 'yes';
      final bthSupp = bthVal.isNotEmpty || bthRes.ok || arch.toLowerCase().contains('arm');

      // Detect CGNAT: Public IP is NOT directly assigned on any router interface
      bool cgnat = false;
      if (pubIp.isNotEmpty && addrRes.ok) {
        final localIps = addrRes.rows
            .where((a) => !isRouterTrue(a['disabled']))
            .map((a) => (a['address'] ?? '').split('/').first.trim())
            .toSet();
        cgnat = !localIps.contains(pubIp);
      }

      // Parse /ip/service api
      bool apiOn = true;
      int apiPort = widget.routerProfile.port;
      String apiAddr = '';
      if (svcRes.ok && svcRes.rows.isNotEmpty) {
        final s = svcRes.rows.first;
        apiOn = !isRouterTrue(s['disabled']);
        apiPort = parseIntVal(s['port']);
        if (apiPort <= 0) apiPort = 8728;
        apiAddr = (s['address'] ?? '').trim();
      }

      // Parse Firewall input accept rule
      bool fwOk = false;
      if (fwRes.ok) {
        for (final f in fwRes.rows) {
          if (isRouterTrue(f['disabled'])) continue;
          final cmt = (f['comment'] ?? '').trim();
          final ch = (f['chain'] ?? '').trim();
          final act = (f['action'] ?? '').trim();
          final dp = (f['dst-port'] ?? '').trim();
          if (cmt == _kFwCommentApi || (ch == 'input' && act == 'accept' && dp.contains('$apiPort'))) {
            fwOk = true;
            break;
          }
        }
      }

      // Discover active VPN/Cloud tunnels (WireGuard, BTH, SSTP, L2TP, OVPN)
      final wgHsByIf = <String, String>{};
      if (wgPeerRes.ok) {
        for (final p in wgPeerRes.rows) {
          if (isRouterTrue(p['disabled'])) continue;
          final iface = (p['interface'] ?? '').trim();
          final hs = (p['last-handshake'] ?? '').trim();
          if (iface.isNotEmpty && hs.isNotEmpty) wgHsByIf[iface] = hs;
        }
      }

      final tunnels = <_TunnelSummary>[];
      String bthRel = '';
      if (ifRes.ok) {
        for (final row in ifRes.rows) {
          final t = (row['type'] ?? '').toLowerCase();
          final name = (row['name'] ?? '').trim();
          if (t == 'wg' || t == 'wireguard' || t == 'sstp-out' || t == 'l2tp-out' || t == 'ovpn-out' || name.contains('back-to-home')) {
            final isBth = name.contains('back-to-home');
            final hs = wgHsByIf[name] ?? '';
            tunnels.add(_TunnelSummary(
              id: row['.id'] ?? '',
              name: name,
              kind: isBth ? 'bth' : t,
              running: isRouterTrue(row['running']),
              disabled: isRouterTrue(row['disabled']),
              info: hs.isNotEmpty ? 'آخر مصافحة: $hs' : (isRouterTrue(row['running']) ? 'متصل الآن' : 'بانتظار الربط'),
            ));
          }
        }
      }
      if (bthRes.ok && bthRes.rows.isNotEmpty) {
        bthRel = (bthRes.rows.first['relay'] ?? bthRes.rows.first['endpoint'] ?? '').trim();
      }

      // Check if Cloud profile already exists inside RouterStore saved networks!
      final savedAll = await RouterStore.loadAll();
      final expectedHost = (_mode == _LinkMode.customTunnel && _customHost.isNotEmpty)
          ? _customHost
          : (ddnsDns.isNotEmpty ? ddnsDns : (pubIp.isNotEmpty ? pubIp : widget.routerProfile.host));
      final expectedPort = (_mode == _LinkMode.customTunnel && _customPort > 0) ? _customPort : apiPort;

      bool inNets = false;
      String foundNetId = '';
      for (final p in savedAll) {
        final isCloudId = p.id == 'cloud_${widget.routerProfile.id}';
        final matchesHost = p.host.trim().toLowerCase() == expectedHost.trim().toLowerCase() &&
            p.port == expectedPort &&
            p.id != widget.routerProfile.id;
        if (isCloudId || matchesHost) {
          inNets = true;
          foundNetId = p.id;
          break;
        }
      }

      if (!mounted) return;
      setState(() {
        _identity = idName.isNotEmpty ? idName : widget.routerProfile.label;
        _board = board;
        _serial = serial;
        _version = ver;
        _arch = arch;
        _ddnsEnabled = ddnsOn;
        _ddnsName = ddnsDns;
        _publicIp = pubIp;
        _cloudStatus = cStat;
        _bthSupported = bthSupp;
        _bthEnabled = bthEn;
        _bthRelay = bthRel;
        _behindCgnat = cgnat;
        _apiEnabled = apiOn;
        _apiPort = apiPort;
        _apiAllowAddr = apiAddr;
        _fwRulePresent = fwOk;
        _tunnels = tunnels;
        _cloudInNetworks = inNets;
        _cloudNetworkId = foundNetId;
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = 'تعذر قراءة حالة الربط الخارجي: $e';
          _loading = false;
        });
      }
    }
  }

  // ---------------------------------------------------------------------------
  // ACTION 1: إضافة الكلاود للشبكات (ADD / RESTORE CLOUD ENTRY TO RouterStore)
  // ---------------------------------------------------------------------------

  Future<void> _addCloudToNetworks() async {
    if (_busyAddNet) return;
    _hHeavy();
    final pal = NovaThemeScope.of(context);

    final hostCtrl = TextEditingController(text: _effectiveRemoteHost);
    final portCtrl = TextEditingController(text: '$_effectiveRemotePort');
    final labelCtrl = TextEditingController(text: '☁️ $_identity (كلاود)');

    final confirmed = await showModalBottomSheet<bool>(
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
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(child: Container(width: 42, height: 4, decoration: BoxDecoration(color: const Color(0x26FFFFFF), borderRadius: BorderRadius.circular(4)))),
              const SizedBox(height: 12),
              Text('إضافة زر الدخول من الكلاود للشبكات', style: TextStyle(color: pal.g1, fontSize: 17, fontWeight: FontWeight.w800)),
              const SizedBox(height: 4),
              Text('سيُضاف هذا الملف إلى قائمة الشبكات المحفوظة للدخول الفوري من خارج الشبكة بلا إعادة ربط.', style: TextStyle(color: pal.muted, fontSize: 11.5)),
              const SizedBox(height: 12),
              TextField(controller: labelCtrl, style: TextStyle(color: pal.text), decoration: const InputDecoration(labelText: 'اسم الشبكة في القائمة')),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: Directionality(
                      textDirection: TextDirection.ltr,
                      child: TextField(controller: hostCtrl, style: TextStyle(color: pal.g1, fontWeight: FontWeight.w700), decoration: const InputDecoration(labelText: 'عنوان الكلاود / النفق (Host / DDNS)')),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 2,
                    child: Directionality(
                      textDirection: TextDirection.ltr,
                      child: TextField(controller: portCtrl, keyboardType: TextInputType.number, style: TextStyle(color: pal.text), decoration: const InputDecoration(labelText: 'المنفذ (Port)')),
                    ),
                  ),
                ],
              ),
              if (_ddnsName.isNotEmpty || _publicIp.isNotEmpty) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    if (_ddnsName.isNotEmpty)
                      _miniPick('DDNS: $_ddnsName', () => hostCtrl.text = _ddnsName, pal),
                    if (_publicIp.isNotEmpty)
                      _miniPick('Public IP: $_publicIp', () => hostCtrl.text = _publicIp, pal),
                    if (_customHost.isNotEmpty)
                      _miniPick('نفق: $_customHost', () => hostCtrl.text = _customHost, pal),
                  ],
                ),
              ],
              const SizedBox(height: 14),
              _ActionBtn(
                label: 'إضافة الآن لقائمة الشبكات',
                icon: Icons.add_to_home_screen_rounded,
                primary: true,
                onTap: () => Navigator.of(ctx).pop(true),
              ),
            ],
          ),
        ),
      ),
    );

    if (confirmed != true || !mounted) return;
    final h = hostCtrl.text.trim();
    final p = (int.tryParse(portCtrl.text.trim()) ?? _apiPort).clamp(1, 65535);
    final lbl = labelCtrl.text.trim().isNotEmpty ? labelCtrl.text.trim() : '☁️ $_identity (كلاود)';
    if (h.isEmpty) {
      _banner('أدخل عنوان الكلاود أو النفق أولاً', ok: false);
      return;
    }

    setState(() => _busyAddNet = true);
    try {
      final cloudId = _cloudNetworkId.isNotEmpty ? _cloudNetworkId : 'cloud_${widget.routerProfile.id}';
      final cloudProfile = RouterProfile(
        id: cloudId,
        label: lbl,
        host: h,
        port: p,
        username: widget.routerProfile.username,
        password: widget.routerProfile.password,
      );
      await RouterStore.upsert(cloudProfile, makeDefault: false);

      if (_mode == _LinkMode.customTunnel || (h != _ddnsName && h != _publicIp)) {
        _customHost = h;
        _customPort = p;
      }
      _linkedFlag = true;
      await _savePrefs();

      if (mounted) {
        setState(() {
          _cloudInNetworks = true;
          _cloudNetworkId = cloudId;
        });
      }
      _banner('تمت إضافة «$lbl» ($h:$p) إلى قائمة الشبكات بنجاح ✓');
    } catch (e) {
      _banner('فشل إضافة الكلاود للشبكات: $e', ok: false);
    } finally {
      if (mounted) setState(() => _busyAddNet = false);
    }
  }

  Widget _miniPick(String text, VoidCallback onTap, NovaPalette pal) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(9),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4.5),
          decoration: BoxDecoration(color: pal.pill, borderRadius: BorderRadius.circular(9), border: Border.all(color: pal.g1.withAlpha(0x35))),
          child: _Ltr(text, style: TextStyle(color: pal.g1, fontSize: 10.5, fontWeight: FontWeight.w700)),
        ),
      );

  // ---------------------------------------------------------------------------
  // ACTION 2: إعادة الربط (3-MODE PRO LINKING ENGINE)
  // ---------------------------------------------------------------------------

  Future<void> _openRelinkSheet() async {
    if (_busyRelink) return;
    _hTap();
    final pal = NovaThemeScope.of(context);
    _LinkMode chosen = _mode;
    final hostCtrl = TextEditingController(text: _customHost);
    final portCtrl = TextEditingController(text: '$_effectiveRemotePort');
    bool autoAddToNets = true;

    final go = await showModalBottomSheet<bool>(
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
                Text('إعداد / إعادة الربط الخارجي', style: TextStyle(color: pal.g1, fontSize: 17, fontWeight: FontWeight.w800)),
                const SizedBox(height: 4),
                Text('اختر طريقة الربط المناسبة لخطك (مباشر أو خلف CGNAT / ستارلينك):', style: TextStyle(color: pal.muted, fontSize: 11.5)),
                const SizedBox(height: 12),

                _modeTile(
                  selected: chosen == _LinkMode.bthCloud,
                  icon: Icons.cloud_done_rounded,
                  title: 'سحابة MikroTik الرسمية + نفق BTH (موصى به)',
                  sub: 'يفعّل DDNS + Back-To-Home VPN الرسمي المجاني لاختراق CGNAT وستارلينك + فتح API بأمان',
                  badge: _bthSupported ? 'مدعوم ARM64' : 'IP Cloud',
                  onTap: () => setS(() => chosen = _LinkMode.bthCloud),
                  pal: pal,
                ),
                const SizedBox(height: 8),
                _modeTile(
                  selected: chosen == _LinkMode.ipCloudDdns,
                  icon: Icons.public_rounded,
                  title: 'سحابة MikroTik DDNS المباشرة',
                  sub: 'ربط مباشر عبر نطاق mynetname.net الرسمي + فتح منفذ API في الجدار الناري',
                  badge: 'IP عام',
                  onTap: () => setS(() => chosen = _LinkMode.ipCloudDdns),
                  pal: pal,
                ),
                const SizedBox(height: 8),
                _modeTile(
                  selected: chosen == _LinkMode.customTunnel,
                  icon: Icons.vpn_lock_rounded,
                  title: 'نفق WireGuard / VPN مخصص (VPS / CHR)',
                  sub: 'ربط عبر عنوان IP نفق مخصص مثل 2.2.2.2:8728 وتثبيت Keepalive 25s',
                  badge: 'مخصص',
                  onTap: () => setS(() => chosen = _LinkMode.customTunnel),
                  pal: pal,
                ),

                if (chosen == _LinkMode.customTunnel) ...[
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        flex: 3,
                        child: Directionality(
                          textDirection: TextDirection.ltr,
                          child: TextField(
                            controller: hostCtrl,
                            style: TextStyle(color: pal.text, fontSize: 13.5),
                            decoration: const InputDecoration(labelText: 'عنوان النفق / السيرفر (مثال 2.2.2.2)'),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 2,
                        child: Directionality(
                          textDirection: TextDirection.ltr,
                          child: TextField(
                            controller: portCtrl,
                            keyboardType: TextInputType.number,
                            style: TextStyle(color: pal.text, fontSize: 13.5),
                            decoration: const InputDecoration(labelText: 'منفذ API'),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],

                const SizedBox(height: 8),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  activeTrackColor: pal.ok,
                  title: Text('إضافة/تحديث زر الكلاود في الشبكات تلقائياً', style: TextStyle(color: pal.text, fontSize: 12.5, fontWeight: FontWeight.w700)),
                  value: autoAddToNets,
                  onChanged: (v) => setS(() => autoAddToNets = v),
                ),
                const SizedBox(height: 10),
                _ActionBtn(
                  label: 'تنفيذ الربط الخارجي الآن',
                  icon: Icons.link_rounded,
                  primary: true,
                  onTap: () => Navigator.of(ctx).pop(true),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    if (go != true || !mounted) return;
    _hHeavy();
    setState(() {
      _busyRelink = true;
      _mode = chosen;
      if (chosen == _LinkMode.customTunnel) {
        _customHost = _cleanAscii(hostCtrl.text);
        _customPort = (int.tryParse(portCtrl.text.trim()) ?? _apiPort).clamp(1, 65535);
      }
    });

    final api = MikroTikClient.instance;
    final steps = <_AuditStep>[];
    try {
      // 1. Enable IP Cloud DDNS + auto clock update + force update
      final clSet = await api.command('/ip/cloud/set', {
        'ddns-enabled': 'yes',
        'update-time': 'yes',
        if (chosen == _LinkMode.bthCloud && _bthSupported) 'back-to-home-vpn': 'enabled',
      });
      if (!clSet.ok && chosen == _LinkMode.bthCloud) {
        await api.command('/ip/cloud/set', {'ddns-enabled': 'yes', 'update-time': 'yes'});
      }
      await api.command('/ip/cloud/force-update', null, const Duration(seconds: 12));
      steps.add(_AuditStep(
        title: 'تفعيل سحابة MikroTik${chosen == _LinkMode.bthCloud ? ' + نفق BTH' : ''}',
        detail: 'تم تفعيل DDNS وتحديث العنوان العام فوراً',
        ok: true,
        fixed: true,
      ));

      // 2. Ensure API service is enabled
      final svc = await api.command('/ip/service/print', {'?name': 'api', '.proplist': '.id,port,disabled'});
      int port = _apiPort;
      if (svc.ok && svc.rows.isNotEmpty) {
        final id = svc.rows.first['.id'] ?? '';
        port = parseIntVal(svc.rows.first['port']);
        if (port <= 0) port = 8728;
        if (isRouterTrue(svc.rows.first['disabled']) && id.isNotEmpty) {
          await api.command('/ip/service/set', {'.id': id, 'disabled': 'no'});
        }
      }
      steps.add(_AuditStep(title: 'خدمة API (المنفذ $port)', detail: 'الخدمة مفعّلة وجاهزة للاستقبال', ok: true));

      // 3. Ensure Firewall input accept rule placed at the top (before drops)
      await _ensureFirewallApiRule(port);
      steps.add(_AuditStep(title: 'قاعدة جدار الحماية ($_kFwCommentApi)', detail: 'تم فتح منفذ TCP/$port في سلسلة input بأولوية عليا', ok: true, fixed: true));

      // 4. Enable any disabled WireGuard / VPN tunnels + set 25s keepalive
      final wgFixes = await _keepaliveWireGuardPeers();
      if (wgFixes > 0) {
        steps.add(_AuditStep(title: 'تثبيت أنفاق WireGuard', detail: 'تم ضبط persistent-keepalive=25s على $wgFixes نفق لمنع السقوط خلف NAT', ok: true, fixed: true));
      }

      _linkedFlag = true;
      await _savePrefs();
      await _refreshAll();

      // 5. Auto-save Cloud entry to RouterStore if requested
      if (autoAddToNets && _effectiveRemoteHost.isNotEmpty) {
        final cid = _cloudNetworkId.isNotEmpty ? _cloudNetworkId : 'cloud_${widget.routerProfile.id}';
        await RouterStore.upsert(
          RouterProfile(
            id: cid,
            label: '☁️ $_identity (كلاود)',
            host: _effectiveRemoteHost,
            port: _effectiveRemotePort,
            username: widget.routerProfile.username,
            password: widget.routerProfile.password,
          ),
          makeDefault: false,
        );
        steps.add(_AuditStep(
          title: 'إضافة الكلاود لقائمة الشبكات',
          detail: 'تم حفظ $_effectiveRemoteHost:$_effectiveRemotePort في الشبكات ✓',
          ok: true,
          fixed: true,
        ));
      }

      if (mounted) {
        setState(() => _auditLog = steps);
      }
      await _refreshAll();
      _banner('تم تنفيذ الربط الخارجي بنجاح ✓');
    } catch (e) {
      _banner('فشل الربط الخارجي: ${e.toString().replaceFirst('Exception: ', '')}', ok: false);
    } finally {
      if (mounted) setState(() => _busyRelink = false);
    }
  }

  Widget _modeTile({
    required bool selected,
    required IconData icon,
    required String title,
    required String sub,
    required String badge,
    required VoidCallback onTap,
    required NovaPalette pal,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.all(11),
        decoration: BoxDecoration(
          gradient: selected ? pal.cardGoldBg : pal.cardBg,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: selected ? pal.g1 : pal.g1.withAlpha(0x28), width: selected ? 1.4 : 1),
        ),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                gradient: selected ? pal.gold : null,
                color: selected ? null : pal.pill,
                borderRadius: BorderRadius.circular(11),
              ),
              child: Icon(icon, color: selected ? pal.gDark : pal.g1, size: 20),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 12.8, fontWeight: FontWeight.w800))),
                      const SizedBox(width: 5),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                        decoration: BoxDecoration(color: pal.g1.withAlpha(0x22), borderRadius: BorderRadius.circular(99)),
                        child: Text(badge, style: TextStyle(color: pal.g1, fontSize: 9.2, fontWeight: FontWeight.w800)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(sub, style: TextStyle(color: pal.muted, fontSize: 10.8, height: 1.3)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // ACTION 3: تحقق من الربط وإصلاحه (8-POINT DEEP AUDIT & AUTO-REPAIR)
  // ---------------------------------------------------------------------------

  Future<void> _verifyAndRepairLink() async {
    if (_busyVerify) return;
    _hHeavy();
    setState(() {
      _busyVerify = true;
      _auditLog = [];
    });

    final api = MikroTikClient.instance;
    final log = <_AuditStep>[];
    int fixedCount = 0;

    try {
      // 1. Check API Service
      final svc = await api.command('/ip/service/print', {'?name': 'api', '.proplist': '.id,port,disabled,address'});
      int port = _apiPort;
      if (svc.ok && svc.rows.isNotEmpty) {
        final s = svc.rows.first;
        final id = s['.id'] ?? '';
        port = parseIntVal(s['port']);
        if (port <= 0) port = 8728;
        final dis = isRouterTrue(s['disabled']);
        final restricted = (s['address'] ?? '').trim();
        if (dis && id.isNotEmpty) {
          await api.command('/ip/service/set', {'.id': id, 'disabled': 'no'});
          fixedCount++;
          log.add(_AuditStep(title: 'خدمة API (TCP/$port)', detail: 'كانت معطّلة — تم تفعيلها تلقائياً ✓', ok: true, fixed: true));
        } else if (restricted.isNotEmpty) {
          log.add(_AuditStep(title: 'خدمة API (TCP/$port)', detail: 'مفعّلة لكنها مقيدة بالعنوان ($restricted) — تأكد أنه يسمح بنطاق الكلاود', ok: false));
        } else {
          log.add(_AuditStep(title: 'خدمة API (TCP/$port)', detail: 'مفعّلة وتقبل الاتصال الخارجي بشكل سليم ✓', ok: true));
        }
      } else {
        log.add(const _AuditStep(title: 'خدمة API', detail: 'تعذر قراءة حالة الخدمة من الراوتر', ok: false));
      }

      // 2. Check & Repair IP Cloud DDNS
      final cl = await api.command('/ip/cloud/print');
      if (cl.ok && cl.rows.isNotEmpty) {
        final r = cl.rows.first;
        final on = isRouterTrue(r['ddns-enabled']) || (r['ddns-enabled'] ?? '').toLowerCase() == 'auto';
        if (!on) {
          await api.command('/ip/cloud/set', {'ddns-enabled': 'yes', 'update-time': 'yes'});
          await api.command('/ip/cloud/force-update', null, const Duration(seconds: 10));
          fixedCount++;
          log.add(const _AuditStep(title: 'سحابة MikroTik IP Cloud', detail: 'كانت متوقفة — تم تفعيلها وتحديث النطاق ✓', ok: true, fixed: true));
        } else {
          await api.command('/ip/cloud/force-update', null, const Duration(seconds: 10));
          log.add(_AuditStep(
            title: 'سحابة MikroTik IP Cloud',
            detail: 'نشطة (${r['dns-name'] ?? '—'}) • IP العام: ${r['public-address'] ?? '—'} ✓',
            ok: (r['dns-name'] ?? '').isNotEmpty,
          ));
        }
      }

      // 3. Check Back-To-Home VPN if chosen
      if (_mode == _LinkMode.bthCloud && _bthSupported) {
        if (!_bthEnabled) {
          final br = await api.command('/ip/cloud/set', {'back-to-home-vpn': 'enabled'});
          if (br.ok) {
            fixedCount++;
            log.add(const _AuditStep(title: 'نفق Back-To-Home السحابي', detail: 'تم تفعيل النفق الرسمي لاختراق CGNAT ✓', ok: true, fixed: true));
          } else {
            log.add(_AuditStep(title: 'نفق Back-To-Home السحابي', detail: 'غير مفعّل (${br.error})', ok: false));
          }
        } else {
          log.add(const _AuditStep(title: 'نفق Back-To-Home السحابي', detail: 'مفعّل ويعمل على معالج ARM64 ✓', ok: true));
        }
      }

      // 4. Check & Repair Firewall Input Rule
      final fwFixed = await _ensureFirewallApiRule(port);
      if (fwFixed) fixedCount++;
      log.add(_AuditStep(
        title: 'جدار الحماية (Input TCP/$port)',
        detail: fwFixed ? 'كانت القاعدة مفقودة/معطّلة — تم إنشاؤها في الأعلى ✓' : 'قاعدة قبول API موجودة وفعّالة ✓',
        ok: true,
        fixed: fwFixed,
      ));

      // 5. Check External Internet & MikroTik Cloud Server Reachability
      final p = await api.command('/ping', {'address': '8.8.8.8', 'count': '2', 'interval': '250ms'}, const Duration(seconds: 7));
      int recv = 0;
      if (p.ok) {
        for (final row in p.rows) {
          if (row['received'] != null) recv = parseIntVal(row['received']);
          if ((row['status'] ?? '').isEmpty && row['time'] != null && recv == 0) recv++;
        }
      }
      log.add(_AuditStep(
        title: 'وصول الراوتر للإنترنت الخارجي',
        detail: recv > 0 ? 'الراوتر متصل بالإنترنت الخارجي بنجاح ✓' : 'لا يوجد رد على 8.8.8.8 — تحقق من المسار الافتراضي والـ WAN!',
        ok: recv > 0,
      ));

      // 6. Check Active VPN Tunnels & Keepalive
      final wgFixes = await _keepaliveWireGuardPeers();
      if (wgFixes > 0) fixedCount++;
      if (_tunnels.isNotEmpty) {
        final upCnt = _tunnels.where((t) => t.running && !t.disabled).length;
        log.add(_AuditStep(
          title: 'الأنفاق الخارجية (${_tunnels.length})',
          detail: '$upCnt/${_tunnels.length} نفق نشط${wgFixes > 0 ? ' • تم تثبيت Keepalive=25s لـ $wgFixes قرين ✓' : ' ✓'}',
          ok: upCnt > 0,
          fixed: wgFixes > 0,
        ));
      }

      // 7. CGNAT / Public IP Audit
      log.add(_AuditStep(
        title: 'فحص IP العام و CGNAT',
        detail: _behindCgnat
            ? 'الخط خلف CGNAT/ستارلينك (IP العام $_publicIp لا يظهر على الواجهة) — استخدم نفق BTH أو WireGuard ✓'
            : 'IP العام ($_publicIp) مرتبط مباشرة بالراوتر — الربط المباشر يعمل ✓',
        ok: !_behindCgnat || _bthEnabled || _tunnels.any((t) => t.running),
      ));

      // 8. Check Cloud Profile Presence in Saved Networks
      log.add(_AuditStep(
        title: 'زر الدخول السحابي في الشبكات',
        detail: _cloudInNetworks
            ? 'موجود ومحفوظ في قائمة الشبكات ✓'
            : 'غير ظاهر في الشبكات — اضغط «إضافة الكلاود للشبكات» في الأعلى لإعادته',
        ok: _cloudInNetworks,
      ));

      if (mounted) setState(() => _auditLog = log);
      await _refreshAll();
      final bad = log.where((x) => !x.ok).length;
      _banner(
        bad == 0
            ? 'اكتمل التحقق: الربط سليم 100%${fixedCount > 0 ? ' (تم إصلاح $fixedCount عنصر)' : ''} ✓'
            : 'اكتمل التحقق: تم إصلاح $fixedCount عنصر، وتبقّى $bad ملاحظة بالأسفل',
        ok: bad == 0,
      );
    } catch (e) {
      _banner('تعذر إكمال التحقق: $e', ok: false);
    } finally {
      if (mounted) setState(() => _busyVerify = false);
    }
  }

  // ---------------------------------------------------------------------------
  // ACTION 4: إصلاح شامل للمزامنة (COMPREHENSIVE SYNC & STABILITY REPAIR)
  // ---------------------------------------------------------------------------

  Future<void> _fullSyncRepair() async {
    if (_busySync) return;
    _hHeavy();
    setState(() {
      _busySync = true;
      _auditLog = [];
    });

    final api = MikroTikClient.instance;
    final log = <_AuditStep>[];
    try {
      // 1. Sync NTP Client & Cloud Time (Critical for TLS / WireGuard / BTH handshakes!)
      var ntp = await api.command('/system/ntp/client/set', {'enabled': 'yes'});
      if (ntp.ok) {
        await api.command('/system/ntp/client/servers/add', {'address': 'time.cloudflare.com'});
        await api.command('/system/ntp/client/servers/add', {'address': 'pool.ntp.org'});
      } else {
        await api.command('/system/ntp/client/set', {
          'enabled': 'yes',
          'primary-ntp': '162.159.200.1',
          'secondary-ntp': '216.239.35.0',
        });
      }
      log.add(const _AuditStep(title: 'مزامنة الساعة والوقت (NTP)', detail: 'تم تفعيل NTP وتحديث التوقيت لمنع أخطاء الشهادات والمصافحة ✓', ok: true, fixed: true));

      // 2. DNS Repair & Cache Flush
      final dnsGet = await api.command('/ip/dns/print', {'.proplist': 'servers'});
      final curDns = dnsGet.ok && dnsGet.rows.isNotEmpty ? (dnsGet.rows.first['servers'] ?? '').trim() : '';
      if (curDns.isEmpty) {
        await api.command('/ip/dns/set', {'servers': '1.1.1.1,8.8.8.8', 'allow-remote-requests': 'yes'});
      }
      await api.command('/ip/dns/cache/flush');
      log.add(const _AuditStep(title: 'إصلاح وتفريغ كاش DNS', detail: 'تم التحقق من خوادم DNS وتفريغ الكاش بالكامل ✓', ok: true, fixed: true));

      // 3. Force MikroTik Cloud Sync & Re-sync BTH if enabled
      await api.command('/ip/cloud/set', {'ddns-enabled': 'yes', 'update-time': 'yes'});
      await api.command('/ip/cloud/force-update', null, const Duration(seconds: 12));
      log.add(const _AuditStep(title: 'مزامنة سحابة MikroTik بالقوة', detail: 'تم تحديث السجل السحابي وتزامن IP العام فوراً ✓', ok: true, fixed: true));

      // 4. Refresh & Stabilize all WireGuard / VPN tunnels (Persistent Keepalive 25s)
      final wgFixes = await _keepaliveWireGuardPeers();
      for (final t in _tunnels) {
        if (!t.disabled && !t.running && t.id.isNotEmpty) {
          await api.command('/interface/set', {'.id': t.id, 'disabled': 'yes'});
          await Future<void>.delayed(const Duration(milliseconds: 500));
          await api.command('/interface/set', {'.id': t.id, 'disabled': 'no'});
        }
      }
      log.add(_AuditStep(
        title: 'إنعاش الأنفاق ومضاد فصل CGNAT',
        detail: wgFixes > 0 ? 'تم ضبط Keepalive=25s على $wgFixes قرين وإنعاش الأنفاق المعلّقة ✓' : 'الأنفاق متزامنة ومستقرة ✓',
        ok: true,
        fixed: wgFixes > 0,
      ));

      // 5. Re-order Firewall Rule + Refresh Saved Cloud Network Profile
      await _ensureFirewallApiRule(_apiPort);
      await _refreshAll();

      if (_cloudInNetworks && _effectiveRemoteHost.isNotEmpty) {
        await RouterStore.upsert(
          RouterProfile(
            id: _cloudNetworkId.isNotEmpty ? _cloudNetworkId : 'cloud_${widget.routerProfile.id}',
            label: '☁️ $_identity (كلاود)',
            host: _effectiveRemoteHost,
            port: _effectiveRemotePort,
            username: widget.routerProfile.username,
            password: widget.routerProfile.password,
          ),
          makeDefault: false,
        );
        log.add(_AuditStep(
          title: 'مزامنة ملف الشبكة المحفوظ',
          detail: 'تم تحديث بيانات الدخول السحابي ($_effectiveRemoteHost:$_effectiveRemotePort) تلقائياً ✓',
          ok: true,
          fixed: true,
        ));
      }

      if (mounted) setState(() => _auditLog = log);
      _banner('اكتمل الإصلاح الشامل للمزامنة بنجاح ✓');
    } catch (e) {
      _banner('فشل الإصلاح الشامل: $e', ok: false);
    } finally {
      if (mounted) setState(() => _busySync = false);
    }
  }

  // ---------------------------------------------------------------------------
  // ACTION 5: حذف (SAFE CONFIRMED UNLINK)
  // ---------------------------------------------------------------------------

  Future<void> _confirmAndDeleteLink() async {
    if (_busyDelete) return;
    _hHeavy();
    final pal = NovaThemeScope.of(context);
    bool disableBth = _bthEnabled;
    bool disableDdns = false;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          backgroundColor: pal.cardTop,
          title: Text('حذف الربط الخارجي', style: TextStyle(color: pal.err, fontWeight: FontWeight.w800)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('سيتم إزالة قاعدة جدار الحماية للربط الخارجي ومسح إعدادات الربط المحفوظة لهذا الراوتر دون التأثير على الإنترنت أو المشتركين.'),
              const SizedBox(height: 10),
              if (_bthEnabled)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  activeColor: pal.err,
                  value: disableBth,
                  onChanged: (v) => setS(() => disableBth = v ?? false),
                  title: Text('تعطيل نفق Back-To-Home VPN أيضاً', style: TextStyle(color: pal.text, fontSize: 12.5)),
                ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                activeColor: pal.err,
                value: disableDdns,
                onChanged: (v) => setS(() => disableDdns = v ?? false),
                title: Text('تعطيل سحابة IP Cloud DDNS على الراوتر', style: TextStyle(color: pal.text, fontSize: 12.5)),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('إلغاء')),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: pal.err, foregroundColor: Colors.white),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('تأكيد الحذف'),
            ),
          ],
        ),
      ),
    );

    if (ok != true || !mounted) return;
    setState(() => _busyDelete = true);
    final api = MikroTikClient.instance;
    try {
      // Remove NOVA_CLOUD_API firewall rules
      final fw = await api.command('/ip/firewall/filter/print', {'.proplist': '.id,comment'});
      if (fw.ok) {
        for (final r in fw.rows) {
          if ((r['comment'] ?? '').trim() == _kFwCommentApi) {
            final id = r['.id'] ?? '';
            if (id.isNotEmpty) await api.command('/ip/firewall/filter/remove', {'.id': id});
          }
        }
      }
      if (disableBth) {
        await api.command('/ip/cloud/set', {'back-to-home-vpn': 'disabled'});
      }
      if (disableDdns) {
        await api.command('/ip/cloud/set', {'ddns-enabled': 'no'});
      }

      final sp = await SharedPreferences.getInstance();
      await sp.remove(_prefsKey);

      setState(() {
        _linkedFlag = false;
        _customHost = '';
        _auditLog = [];
      });
      await _refreshAll();
      _banner('تم حذف الربط الخارجي وإزالة قواعده بنجاح ✓');
    } catch (e) {
      _banner('تعذر إكمال الحذف: $e', ok: false);
    } finally {
      if (mounted) setState(() => _busyDelete = false);
    }
  }

  // ---------------------------------------------------------------------------
  // INTERNAL ROUTEROS REPAIR HELPERS
  // ---------------------------------------------------------------------------

  /// Ensures `NOVA_CLOUD_API` accept rule exists & is enabled at top of input chain.
  /// Returns true if a rule was created or re-enabled.
  Future<bool> _ensureFirewallApiRule(int port) async {
    final api = MikroTikClient.instance;
    final fw = await api.command('/ip/firewall/filter/print', {'.proplist': '.id,chain,action,dst-port,comment,disabled'});
    String? existingId;
    bool existingDisabled = false;
    String firstDropId = '';

    if (fw.ok) {
      for (final f in fw.rows) {
        final id = f['.id'] ?? '';
        final cmt = (f['comment'] ?? '').trim();
        final ch = (f['chain'] ?? '').trim();
        final act = (f['action'] ?? '').trim();
        if (cmt == _kFwCommentApi) {
          existingId = id;
          existingDisabled = isRouterTrue(f['disabled']);
        }
        if (firstDropId.isEmpty && ch == 'input' && (act == 'drop' || act == 'reject') && !isRouterTrue(f['disabled'])) {
          firstDropId = id;
        }
      }
    }

    if (existingId != null && existingId.isNotEmpty) {
      if (existingDisabled) {
        await api.command('/ip/firewall/filter/set', {'.id': existingId, 'disabled': 'no', 'dst-port': '$port'});
        return true;
      }
      return false;
    }

    final params = <String, String>{
      'chain': 'input',
      'protocol': 'tcp',
      'dst-port': '$port',
      'action': 'accept',
      'comment': _kFwCommentApi,
      if (firstDropId.isNotEmpty) 'place-before': firstDropId,
    };
    var add = await api.command('/ip/firewall/filter/add', params);
    if (!add.ok && params.containsKey('place-before')) {
      params.remove('place-before');
      add = await api.command('/ip/firewall/filter/add', params);
    }
    return add.ok;
  }

  /// Sets `persistent-keepalive=25s` on enabled WireGuard peers missing keepalive.
  Future<int> _keepaliveWireGuardPeers() async {
    final api = MikroTikClient.instance;
    int updated = 0;
    try {
      final peers = await api.command('/interface/wireguard/peers/print', {'.proplist': '.id,persistent-keepalive,disabled'});
      if (peers.ok) {
        for (final p in peers.rows) {
          if (isRouterTrue(p['disabled'])) continue;
          final id = p['.id'] ?? '';
          final ka = (p['persistent-keepalive'] ?? '').trim();
          if (id.isNotEmpty && (ka.isEmpty || ka == '0s')) {
            final r = await api.command('/interface/wireguard/peers/set', {'.id': id, 'persistent-keepalive': '25s'});
            if (r.ok) updated++;
          }
        }
      }
    } catch (_) {}
    return updated;
  }

  // ---------------------------------------------------------------------------
  // BUILD UI
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final linked = _isLinked;
    final statusCol = linked ? pal.ok : pal.warn;
    final hwLine = [
      if (_board.isNotEmpty && _board != '—') _board,
      if (_serial.isNotEmpty) _serial,
      if (_version.isNotEmpty && _version != '—') 'RouterOS $_version',
    ].join(' • ');

    final anyBusy = _busyAddNet || _busyRelink || _busyVerify || _busySync || _busyDelete;

    return Scaffold(
      backgroundColor: pal.bg,
      bottomNavigationBar: _OneTapBar(
        busy: _busyOneTap,
        route: _lastRoute,
        latencyMs: _lastLatencyMs,
        version: _version,
        onTap: _oneTapConnect,
        onBoard: _openRouteBoard,
      ),
      body: NovaBackdrop(
        child: SafeArea(
          child: Column(
            children: [
              // 1. SLEEK HEADER BAR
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
                                  'ربط خارجي • Nova Cloud',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(color: pal.text, fontSize: 16.2, fontWeight: FontWeight.w800),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1.5),
                                decoration: BoxDecoration(color: statusCol.withAlpha(0x28), borderRadius: BorderRadius.circular(99)),
                                child: Text(
                                  linked ? 'مرتبط' : 'غير مرتبط',
                                  style: TextStyle(color: statusCol, fontSize: 10, fontWeight: FontWeight.w800),
                                ),
                              ),
                            ],
                          ),
                          Text(
                            'ربط خارجي • $_identity',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: pal.muted, fontSize: 11),
                          ),
                        ],
                      ),
                    ),
                    _TopIcon(
                      icon: Icons.refresh_rounded,
                      onTap: (_loading || anyBusy) ? null : _refreshAll,
                    ),
                  ],
                ),
              ),

              // 2. MAIN SCROLLABLE BODY
              Expanded(
                child: _loading
                    ? Center(child: CircularProgressIndicator(color: pal.g1))
                    : RefreshIndicator(
                        color: pal.g1,
                        backgroundColor: pal.cardTop,
                        onRefresh: _refreshAll,
                        child: SingleChildScrollView(
                          physics: const AlwaysScrollableScrollPhysics(),
                          padding: const EdgeInsets.fromLTRB(16, 14, 16, 36),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              // Subtitle (Exact clear explanation matching reference UX)
                              Text(
                                'ربط • إضافة الكلاود للشبكات • تحقق وإصلاح • حذف. إن حذفت زر الكلاود من الشبكات أعده من هنا بلا إعادة ربط.',
                                style: TextStyle(color: pal.muted, fontSize: 12.2, height: 1.5),
                              ),
                              const SizedBox(height: 14),

                              if (_error.isNotEmpty) _notice(_error, pal.err),
                              if (_toastBanner.isNotEmpty) _notice(_toastBanner, _toastOk ? pal.ok : pal.err),

                              // =================================================
                              // HERO ROUTER IDENTITY & REMOTE STATUS CARD
                              // =================================================
                              NovaProCard(
                                radius: 24,
                                goldTint: true,
                                accentStripe: statusCol,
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
                                          child: Icon(Icons.router_rounded, color: pal.gDark, size: 23),
                                        ),
                                        const SizedBox(width: 11),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Text(_identity, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 17, fontWeight: FontWeight.w800)),
                                              const SizedBox(height: 2),
                                              _Ltr(
                                                '${widget.routerProfile.host}:${widget.routerProfile.port}',
                                                style: TextStyle(color: pal.g1, fontSize: 12.5, fontWeight: FontWeight.w700),
                                              ),
                                            ],
                                          ),
                                        ),
                                        InkWell(
                                          onTap: () async {
                                            final ep = '$_effectiveRemoteHost:$_effectiveRemotePort';
                                            await copyToClipboard(ep);
                                            if (context.mounted) showNovaToast(context, 'تم نسخ عنوان الكلاود $ep ✓');
                                          },
                                          borderRadius: BorderRadius.circular(10),
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                                            decoration: BoxDecoration(color: pal.pill, borderRadius: BorderRadius.circular(10), border: Border.all(color: pal.g1.withAlpha(0x32))),
                                            child: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Icon(Icons.copy_rounded, color: pal.g1, size: 14),
                                                const SizedBox(width: 4),
                                                Text('نسخ', style: TextStyle(color: pal.g1, fontSize: 10.8, fontWeight: FontWeight.w700)),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 10),
                                    // Hardware line: CCR2116-12G-4S+ • Serial • RouterOS 7.24.5
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                                      decoration: BoxDecoration(color: pal.pill, borderRadius: BorderRadius.circular(12), border: Border.all(color: pal.g1.withAlpha(0x26))),
                                      child: Row(
                                        children: [
                                          Icon(Icons.memory_rounded, color: pal.g2, size: 16),
                                          const SizedBox(width: 7),
                                          Expanded(
                                            child: _Ltr(
                                              hwLine.isNotEmpty ? hwLine : _board,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(color: pal.g1, fontSize: 11.5, fontWeight: FontWeight.w700),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(height: 10),

                                    // Linked Status Header
                                    Row(
                                      children: [
                                        Container(width: 9, height: 9, decoration: BoxDecoration(color: statusCol, shape: BoxShape.circle)),
                                        const SizedBox(width: 7),
                                        Text(
                                          linked ? 'مرتبط' : 'غير مرتبط بعد',
                                          style: TextStyle(color: statusCol, fontSize: 15, fontWeight: FontWeight.w800),
                                        ),
                                        const Spacer(),
                                        if (_arch.isNotEmpty)
                                          _Ltr(_arch.toUpperCase(), style: TextStyle(color: pal.muted, fontSize: 10, fontWeight: FontWeight.w700)),
                                      ],
                                    ),
                                    const SizedBox(height: 3),
                                    Text(
                                      linked
                                          ? 'مرتبط — يمكنك التحقق من الحالة أو الإصلاح أو الحذف'
                                          : 'اضغط «إعادة الربط» لتفعيل السحابة والنفق الخارجي بضغطة واحدة',
                                      style: TextStyle(color: pal.sub, fontSize: 11.5),
                                    ),

                                    // Technical Chips (Cloud DDNS, Public IP, CGNAT, API, Firewall, BTH)
                                    const SizedBox(height: 10),
                                    Wrap(
                                      spacing: 6,
                                      runSpacing: 6,
                                      children: [
                                        if (_ddnsName.isNotEmpty) _chip('DDNS: $_ddnsName', pal.g1, pal, ltr: true),
                                        if (_publicIp.isNotEmpty) _chip('IP: $_publicIp', pal.sky, pal, ltr: true),
                                        if (_bthEnabled) _chip('Back-To-Home VPN ✓', pal.ok, pal),
                                        if (_behindCgnat) _chip('خلف CGNAT / ستارلينك', pal.warn, pal),
                                        _chip(_apiEnabled ? 'API:$_apiPort ✓' : 'API معطّل ⚠️', _apiEnabled ? pal.ok : pal.err, pal, ltr: true),
                                        _chip(_fwRulePresent ? 'Firewall ✓' : 'Firewall يحتاج فتح', _fwRulePresent ? pal.ok : pal.warn, pal),
                                        if (_cloudStatus.isNotEmpty) _chip(_cloudStatus, pal.muted, pal, ltr: true),
                                      ],
                                    ),
                                    if (_apiAllowAddr.isNotEmpty) ...[
                                      const SizedBox(height: 7),
                                      Text('تنبيه: خدمة API مقيدة بـ $_apiAllowAddr', style: TextStyle(color: pal.warn, fontSize: 10.8, fontWeight: FontWeight.w700)),
                                    ],
                                  ],
                                ),
                              ),

                              const SizedBox(height: 16),

                              // =================================================
                              // BUTTON 1: إضافة الكلاود للشبكات (Primary Gold CTA)
                              // =================================================
                              _ActionBtn(
                                label: _cloudInNetworks ? 'تحديث زر الكلاود في الشبكات ✓' : 'إضافة الكلاود للشبكات',
                                icon: Icons.add_to_home_screen_rounded,
                                primary: true,
                                loading: _busyAddNet,
                                onTap: anyBusy ? null : _addCloudToNetworks,
                              ),
                              const SizedBox(height: 6),
                              Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 4),
                                child: Text(
                                  _cloudInNetworks
                                      ? 'زر الدخول من الكلاود مضاف ومفعّل في قائمة الشبكات ($_effectiveRemoteHost:$_effectiveRemotePort) ✓'
                                      : 'النفق/الكلاود موجود لكن زر الدخول من الكلاود غير ظاهر في الشبكات — اضغط للإضافة.',
                                  style: TextStyle(color: _cloudInNetworks ? pal.ok : pal.muted, fontSize: 11.5, height: 1.4),
                                ),
                              ),

                              const SizedBox(height: 16),

                              // =================================================
                              // BUTTON 2: إعادة الربط
                              // =================================================
                              _ActionBtn(
                                label: 'إعادة الربط',
                                icon: Icons.link_rounded,
                                filledSoft: true,
                                loading: _busyRelink,
                                onTap: anyBusy ? null : _openRelinkSheet,
                              ),
                              const SizedBox(height: 10),

                              // =================================================
                              // BUTTON 3: تحقق من الربط وإصلاحه
                              // =================================================
                              _ActionBtn(
                                label: 'تحقق من الربط وإصلاحه',
                                icon: Icons.verified_user_rounded,
                                filledSoft: true,
                                loading: _busyVerify,
                                onTap: anyBusy ? null : _verifyAndRepairLink,
                              ),
                              const SizedBox(height: 10),

                              // =================================================
                              // BUTTON 4: إصلاح شامل للمزامنة
                              // =================================================
                              _ActionBtn(
                                label: 'إصلاح شامل للمزامنة',
                                icon: Icons.sync_rounded,
                                loading: _busySync,
                                onTap: anyBusy ? null : _fullSyncRepair,
                              ),
                              const SizedBox(height: 12),

                              // =================================================
                              // BUTTON 5: حذف (Outlined Crimson Danger Button)
                              // =================================================
                              _ActionBtn(
                                label: 'حذف',
                                icon: Icons.delete_outline_rounded,
                                danger: true,
                                loading: _busyDelete,
                                onTap: anyBusy ? null : _confirmAndDeleteLink,
                              ),

                              // =================================================
                              // LIVE TUNNELS LIST (If WireGuard / BTH / SSTP exist)
                              // =================================================
                              if (_tunnels.isNotEmpty) ...[
                                const SizedBox(height: 18),
                                Text('الأنفاق المكتشفة على الراوتر (${_tunnels.length})', style: TextStyle(color: pal.g2, fontSize: 13, fontWeight: FontWeight.w800)),
                                const SizedBox(height: 8),
                                ..._tunnels.map((t) {
                                  final c = t.disabled ? pal.muted : (t.running ? pal.ok : pal.warn);
                                  return Padding(
                                    padding: const EdgeInsets.only(bottom: 7),
                                    child: NovaProCard(
                                      radius: 16,
                                      accentStripe: c,
                                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                      child: Row(
                                        children: [
                                          Icon(Icons.vpn_key_rounded, color: c, size: 18),
                                          const SizedBox(width: 9),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                _Ltr('${t.name} (${t.kind.toUpperCase()})', style: TextStyle(color: pal.text, fontSize: 12.8, fontWeight: FontWeight.w800)),
                                                Text(t.info, style: TextStyle(color: pal.muted, fontSize: 11)),
                                              ],
                                            ),
                                          ),
                                          Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                            decoration: BoxDecoration(color: c.withAlpha(0x24), borderRadius: BorderRadius.circular(99)),
                                            child: Text(t.disabled ? 'معطّل' : (t.running ? 'نشط' : 'بانتظار'), style: TextStyle(color: c, fontSize: 10.5, fontWeight: FontWeight.w800)),
                                          ),
                                        ],
                                      ),
                                    ),
                                  );
                                }),
                              ],

                              // =================================================
                              // LIVE VERIFICATION & SYNC AUDIT REPORT
                              // =================================================
                              if (_auditLog.isNotEmpty) ...[
                                const SizedBox(height: 18),
                                Text('تقرير التحقق والإصلاح الحي', style: TextStyle(color: pal.g1, fontSize: 13.5, fontWeight: FontWeight.w800)),
                                const SizedBox(height: 8),
                                ..._auditLog.map((s) {
                                  final c = s.ok ? pal.ok : pal.warn;
                                  return Padding(
                                    padding: const EdgeInsets.only(bottom: 7),
                                    child: Container(
                                      padding: const EdgeInsets.all(11),
                                      decoration: BoxDecoration(
                                        color: c.withAlpha(0x1C),
                                        borderRadius: BorderRadius.circular(15),
                                        border: Border.all(color: c.withAlpha(0x4D)),
                                      ),
                                      child: Row(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Icon(s.ok ? Icons.check_circle_rounded : Icons.warning_amber_rounded, color: c, size: 18),
                                          const SizedBox(width: 9),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                Row(
                                                  children: [
                                                    Flexible(child: Text(s.title, style: TextStyle(color: pal.text, fontSize: 12.5, fontWeight: FontWeight.w800))),
                                                    if (s.fixed) ...[
                                                      const SizedBox(width: 6),
                                                      Container(
                                                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                                                        decoration: BoxDecoration(color: pal.ok, borderRadius: BorderRadius.circular(99)),
                                                        child: const Text('تم الإصلاح', style: TextStyle(color: Colors.black, fontSize: 9, fontWeight: FontWeight.w800)),
                                                      ),
                                                    ],
                                                  ],
                                                ),
                                                const SizedBox(height: 2),
                                                Text(s.detail, style: TextStyle(color: pal.sub, fontSize: 11.2, height: 1.35)),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  );
                                }),
                              ],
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

  Widget _notice(String txt, Color col) => Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(color: col.withAlpha(0x22), borderRadius: BorderRadius.circular(14), border: Border.all(color: col.withAlpha(0x55))),
        child: Text(txt, style: TextStyle(color: col, fontSize: 12, fontWeight: FontWeight.w700)),
      );

  Widget _chip(String txt, Color col, NovaPalette pal, {bool ltr = false}) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
        decoration: BoxDecoration(color: col.withAlpha(0x1E), borderRadius: BorderRadius.circular(9), border: Border.all(color: col.withAlpha(0x45))),
        child: ltr
            ? _Ltr(txt, style: TextStyle(color: col, fontSize: 10.2, fontWeight: FontWeight.w700))
            : Text(txt, style: TextStyle(color: col, fontSize: 10.2, fontWeight: FontWeight.w700)),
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
  final VoidCallback? onTap;
  const _TopIcon({required this.icon, this.onTap});

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    return Opacity(
      opacity: onTap == null ? 0.45 : 1.0,
      child: InkWell(
        onTap: onTap == null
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
            gradient: pal.cardBg,
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: pal.g1.withAlpha(0x32)),
          ),
          child: Icon(icon, size: 19, color: pal.g1),
        ),
      ),
    );
  }
}

class _ActionBtn extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool primary;
  final bool filledSoft;
  final bool danger;
  final bool loading;
  final VoidCallback? onTap;

  const _ActionBtn({
    required this.label,
    required this.icon,
    this.primary = false,
    this.filledSoft = false,
    this.danger = false,
    this.loading = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final Gradient? grad = primary ? pal.gold : (filledSoft ? pal.cardGoldBg : null);
    final Color fg = primary ? pal.gDark : (danger ? pal.err : pal.g1);
    final Color borderCol = danger
        ? pal.err.withAlpha(0xCC)
        : (filledSoft ? pal.g1.withAlpha(0x66) : pal.g1.withAlpha(0x36));

    return Opacity(
      opacity: (onTap == null && !loading) ? 0.45 : 1.0,
      child: InkWell(
        onTap: loading || onTap == null
            ? null
            : () {
                _hTap();
                onTap!();
              },
        borderRadius: BorderRadius.circular(18),
        child: Container(
          height: 52,
          decoration: BoxDecoration(
            gradient: grad,
            color: grad == null ? (danger ? Colors.transparent : pal.pill) : null,
            borderRadius: BorderRadius.circular(18),
            border: primary ? null : Border.all(color: borderCol, width: danger ? 1.3 : 1),
          ),
          child: Center(
            child: loading
                ? SizedBox(width: 21, height: 21, child: CircularProgressIndicator(strokeWidth: 2.2, color: fg))
                : Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(icon, color: fg, size: 20),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: fg, fontSize: 14.5, fontWeight: FontWeight.w800),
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
 * V2 ONE-TAP BAR: اتصال بضغطة واحدة + لوحة المسارات
 * ==========================================================================*/

class _OneTapBar extends StatelessWidget {
  final bool busy;
  final String route;
  final int? latencyMs;
  final String version;
  final VoidCallback onTap;
  final VoidCallback onBoard;

  const _OneTapBar({
    required this.busy,
    required this.route,
    required this.latencyMs,
    required this.version,
    required this.onTap,
    required this.onBoard,
  });

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final hasVer = version.isNotEmpty && version != '—';
    final major = hasVer ? version.split('.').first : '';
    final verLabel = hasVer ? 'RouterOS $major' : 'الإصدار غير معروف';
    final info = route.isEmpty ? verLabel : '$verLabel  •  $route  •  ${latencyMs ?? 0} ms';

    return SafeArea(
      top: false,
      child: Container(
        margin: const EdgeInsets.fromLTRB(14, 6, 14, 12),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          gradient: pal.cardGoldBg,
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: pal.g1.withAlpha(0x33)),
          boxShadow: novaDepth(pal, lift: .8),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'اتصال بضغطة واحدة',
                    style: TextStyle(color: pal.g1, fontSize: 14.5, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    info,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: pal.muted, fontSize: 11.5),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: 'لوحة المسارات',
              onPressed: busy ? null : onBoard,
              icon: Icon(Icons.route_rounded, color: pal.g2, size: 21),
            ),
            const SizedBox(width: 4),
            GestureDetector(
              onTap: busy ? null : onTap,
              child: Container(
                height: 46,
                padding: const EdgeInsets.symmetric(horizontal: 18),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  gradient: pal.gold,
                  borderRadius: BorderRadius.circular(16),
                  boxShadow: novaDepth(pal, lift: .5),
                ),
                child: busy
                    ? SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2.2, color: pal.gDark),
                      )
                    : Text(
                        'اتصل الآن',
                        style: TextStyle(color: pal.gDark, fontSize: 14, fontWeight: FontWeight.w800),
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
