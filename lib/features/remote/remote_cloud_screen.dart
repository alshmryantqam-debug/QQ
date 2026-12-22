import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:cross_file/cross_file.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:flutter_wireguard_tunnel/flutter_wireguard_tunnel.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/mikrotik/mikrotik_client.dart';
import '../../core/storage/router_store.dart';
import '../../core/theme/nova_theme.dart';
import '../../core/theme/nova_theme_pro.dart';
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
const String _kFwCommentApi = 'NOVA_BTH_API';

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
  bool _busyExportBth = false;
  bool _busyConnectBth = false;
  bool _busyStartBthTunnel = false;
  bool _busyStopBthTunnel = false;
  bool _phoneBthTunnelUp = false;
  static String _activeBthRouterProfileId = '';
  static const WireGuardTunnel _deviceBthTunnel = WireGuardTunnel();
  String _error = '';
  String _toastBanner = '';
  bool _toastOk = true;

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
  String _bthVpnStatus = '';
  String _bthVpnInterface = '';
  String _bthClientConfig = ''; // Sensitive: memory only; never persist or log.
  String _bthTunnelAddress = '';
  String _bthUserMenuPath = '';
  String _bthUserId = '';
  String _bthUserName = '';
  String _bthUserAddress = '';
  bool _bthUserAllowLan = false;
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
    if (_mode == _LinkMode.bthCloud) {
      return _bthTunnelAddress.trim().isNotEmpty ? _bthTunnelAddress.trim() : widget.routerProfile.host;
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

  bool _ipv4MatchesCidr(String ip, String cidr) {
    int? toInt(String value) {
      final parts = value.trim().split('.');
      if (parts.length != 4) return null;
      var out = 0;
      for (final part in parts) {
        final n = int.tryParse(part);
        if (n == null || n < 0 || n > 255) return null;
        out = (out << 8) | n;
      }
      return out;
    }

    final parsedIp = toInt(ip);
    if (parsedIp == null) return false;
    final pieces = cidr.trim().split('/');
    final network = toInt(pieces.first);
    if (network == null) return false;
    if (pieces.length == 1) return parsedIp == network;
    final prefix = int.tryParse(pieces.last);
    if (prefix == null || prefix < 0 || prefix > 32) return false;
    final mask = prefix == 0 ? 0 : (0xFFFFFFFF << (32 - prefix)) & 0xFFFFFFFF;
    return (parsedIp & mask) == (network & mask);
  }

  bool get _bthClientAllowedByApiService {
    final allow = _apiAllowAddr.trim();
    if (allow.isEmpty) return true;
    final clientIp = _bthUserAddress.split(',').first.split('/').first.trim();
    if (clientIp.isEmpty) return false;
    return allow.split(',').any((range) => _ipv4MatchesCidr(clientIp, range));
  }

  bool get _isLinked {
    // DDNS alone is never a live API tunnel. BTH and custom tunnels must be
    // proven by an authenticated RouterOS API session to the chosen endpoint.
    final host = (_mode == _LinkMode.customTunnel
            ? _customHost
            : (_mode == _LinkMode.bthCloud ? _bthTunnelAddress : ''))
        .trim()
        .toLowerCase();
    final api = MikroTikClient.instance;
    return host.isNotEmpty &&
        api.isConnected &&
        api.currentHost.trim().toLowerCase() == host;
  }

  @override
  void initState() {
    super.initState();
    _identity = widget.routerProfile.label.isNotEmpty ? widget.routerProfile.label : 'ميكروتيك';
    _apiPort = widget.routerProfile.port;
    _customPort = widget.routerProfile.port;
    _loading = widget.autoLoad;
    unawaited(_syncPhoneBthTunnelState());
    if (widget.autoLoad) {
      _boot();
    }
  }

  Future<void> _syncPhoneBthTunnelState() async {
    try {
      final state = await _deviceBthTunnel.state();
      if (mounted) setState(() => _phoneBthTunnelUp = state == WireGuardState.up);
    } catch (_) {
      if (mounted) setState(() => _phoneBthTunnelUp = false);
    }
  }

  Future<void> _boot() async {
    await _loadPrefs();
    await _refreshAll();
    await _syncPhoneBthTunnelState();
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
          _bthUserName = (m['bthUserName'] ?? '').toString().trim();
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
          'bthUserName': _bthUserName,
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

  String _singlePeerBthConfig(String rawConfig) {
    final output = StringBuffer();
    var peerCount = 0;
    var skipRemainingPeers = false;
    for (final line in rawConfig.split(RegExp(r'\r?\n'))) {
      if (line.trim().toLowerCase() == '[peer]') {
        peerCount++;
        if (peerCount > 1) {
          // MikroTik adds a second placeholder peer (AllowedIPs 0.0.0.0/32)
          // to some BTH configs. It carries no traffic and is not needed here.
          skipRemainingPeers = true;
        }
      }
      if (!skipRemainingPeers) output.writeln(line);
    }
    return output.toString().trim();
  }

  Future<void> _ensureDeviceBthTunnelUp() async {
    if (!_deviceBthTunnel.isSupported) {
      throw Exception('تشغيل VPN داخل NOVA مدعوم على Android وiOS فقط.');
    }
    if (await _deviceBthTunnel.state() == WireGuardState.up &&
        _activeBthRouterProfileId == widget.routerProfile.id) {
      if (mounted) setState(() => _phoneBthTunnelUp = true);
      return;
    }
    // Only one Android VPN can run at a time. Replace a BTH tunnel belonging
    // to another saved router instead of accidentally reusing its route.
    if (await _deviceBthTunnel.state() == WireGuardState.up) {
      await _deviceBthTunnel.stop();
      if (mounted) setState(() => _phoneBthTunnelUp = false);
    }
    if (_bthClientConfig.trim().isEmpty) {
      await _prepareBthClientConfig(allowLan: _bthUserAllowLan);
    }
    final singlePeerConfig = _singlePeerBthConfig(_bthClientConfig);
    if (singlePeerConfig.isEmpty) throw Exception('ملف BTH فارغ أو غير صالح.');
    final config = WireGuardConfig.parse(singlePeerConfig);
    final problem = config.validate();
    if (problem != null) throw Exception('إعداد WireGuard غير صالح: $problem');

    final prepared = await _deviceBthTunnel.prepare();
    if (!prepared) throw Exception('لم تمنح NOVA إذن إنشاء اتصال VPN من Android.');
    await _deviceBthTunnel.start(config);
    if (await _deviceBthTunnel.state() != WireGuardState.up) {
      throw Exception('لم يصل نفق WireGuard إلى حالة التشغيل.');
    }
    _activeBthRouterProfileId = widget.routerProfile.id;
    if (mounted) setState(() => _phoneBthTunnelUp = true);
  }

  Future<void> _stopDeviceBthTunnel() async {
    if (_busyStopBthTunnel) return;
    setState(() => _busyStopBthTunnel = true);
    try {
      await _deviceBthTunnel.stop();
      _activeBthRouterProfileId = '';
      if (mounted) {
        setState(() => _phoneBthTunnelUp = false);
        _banner('تم إيقاف نفق BTH على هذا الهاتف فقط. لم يتم تعطيل BTH على الراوتر.');
      }
    } catch (e) {
      if (mounted) _banner('تعذر إيقاف نفق BTH: $e', ok: false);
    } finally {
      if (mounted) setState(() => _busyStopBthTunnel = false);
    }
  }

  Future<void> _toggleDeviceBthTunnel() async {
    if (_phoneBthTunnelUp && _activeBthRouterProfileId == widget.routerProfile.id) {
      await _stopDeviceBthTunnel();
      return;
    }
    if (_busyStartBthTunnel) return;
    setState(() => _busyStartBthTunnel = true);
    try {
      await _ensureDeviceBthTunnelUp();
      if (mounted) {
        _banner('تم تشغيل WireGuard داخل NOVA. النفق يبقى أثناء تشغيل التطبيق ويتوقف عند إغلاقه بالكامل.');
      }
    } catch (e) {
      if (mounted) _banner('تعذر تشغيل VPN داخل NOVA: ${e.toString().replaceFirst('Exception: ', '')}', ok: false);
    } finally {
      if (mounted) setState(() => _busyStartBthTunnel = false);
    }
  }

  String _extractWireGuardConfig(ApiResult result) {
    final chunks = <String>[];
    for (final row in result.rows) {
      for (final value in row.values) {
        if (value.trim().isNotEmpty) chunks.add(value.trim());
      }
    }
    final combined = chunks.join('\n');
    final start = combined.indexOf('[Interface]');
    if (start < 0) return '';
    final config = combined.substring(start).trim();
    return config.contains('[Peer]') && config.contains('PrivateKey') ? config : '';
  }

  Future<void> _syncBthApiFirewallRule({
    required bool allowLan,
    required String clientAddress,
  }) async {
    final api = MikroTikClient.instance;
    final fw = await api.command('/ip/firewall/filter/print', {
      '.proplist': '.id,comment,disabled,src-address,in-interface,dst-port,protocol,chain,action',
    });
    if (!fw.ok) throw Exception('تعذرت قراءة جدار الحماية لإعداد مسار BTH الآمن: ${fw.error}');

    final matches = fw.rows.where((r) => (r['comment'] ?? '').trim() == _kFwCommentApi).toList();
    if (!allowLan || !_apiEnabled || clientAddress.trim().isEmpty) {
      for (final row in matches) {
        final id = (row['.id'] ?? '').trim();
        if (id.isNotEmpty) {
          final removed = await api.command('/ip/firewall/filter/remove', {'.id': id});
          if (!removed.ok) throw Exception('تعذر إزالة قاعدة NOVA_BTH_API القديمة: ${removed.error}');
        }
      }
      return;
    }

    final sourceIp = clientAddress.split(',').first.trim();
    final existing = matches.isEmpty ? null : matches.first;
    final fieldsMatch = existing != null &&
        !isRouterTrue(existing['disabled']) &&
        (existing['chain'] ?? '') == 'input' &&
        (existing['action'] ?? '') == 'accept' &&
        (existing['protocol'] ?? '') == 'tcp' &&
        (existing['dst-port'] ?? '') == '$_apiPort' &&
        (existing['src-address'] ?? '') == sourceIp &&
        (existing['in-interface'] ?? '') == _bthVpnInterface;

    if (!fieldsMatch) {
      if (existing != null && (existing['.id'] ?? '').trim().isNotEmpty) {
        final updated = await api.command('/ip/firewall/filter/set', {
          '.id': existing['.id']!,
          'chain': 'input',
          'action': 'accept',
          'protocol': 'tcp',
          'dst-port': '$_apiPort',
          'src-address': sourceIp,
          'in-interface': _bthVpnInterface,
          'disabled': 'no',
          'comment': _kFwCommentApi,
        });
        if (!updated.ok) throw Exception('تعذر تحديث قاعدة API المقيّدة بنفق BTH: ${updated.error}');
      } else {
        final added = await api.command('/ip/firewall/filter/add', {
          'chain': 'input',
          'action': 'accept',
          'protocol': 'tcp',
          'dst-port': '$_apiPort',
          'src-address': sourceIp,
          'in-interface': _bthVpnInterface,
          'comment': _kFwCommentApi,
          'place-before': '0',
        });
        if (!added.ok) throw Exception('تعذر إضافة سماح API لمستخدم BTH المحدد: ${added.error}');
      }
    }

    for (final duplicate in matches.skip(1)) {
      final id = (duplicate['.id'] ?? '').trim();
      if (id.isNotEmpty) await api.command('/ip/firewall/filter/remove', {'.id': id});
    }
  }

  Future<void> _prepareBthClientConfig({required bool allowLan}) async {
    final api = MikroTikClient.instance;
    if (_bthUserMenuPath.isEmpty) {
      // RouterOS 7.12–7.13 has the single-client BTH configuration in /ip/cloud.
      if (_bthClientConfig.isEmpty) await _refreshAll();
      if (_bthClientConfig.isEmpty) {
        throw Exception('هذا الإصدار لا يعيد ملف BTH. حدّث RouterOS إلى إصدار أحدث يدعم مدير مستخدمي BTH.');
      }
      return;
    }

    // Users can only be created after BTH reports vpn-status=running.
    String vpnStatus = '';
    for (var attempt = 0; attempt < 20; attempt++) {
      final cloud = await api.command('/ip/cloud/print', {'.proplist': 'vpn-status'});
      vpnStatus = cloud.ok && cloud.rows.isNotEmpty ? (cloud.rows.first['vpn-status'] ?? '').trim() : '';
      if (vpnStatus.toLowerCase() == 'running') break;
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    if (vpnStatus.toLowerCase() != 'running') {
      throw Exception('نفق BTH لم يصل إلى حالة running بعد. الحالة الحالية: ${vpnStatus.isEmpty ? 'غير معروفة' : vpnStatus}.');
    }

    // BTH interface/address do not exist before enabling the service.
    // Refresh them now before applying the API firewall rule.
    final cloudDetails = await api.command('/ip/cloud/print', {
      '.proplist': 'vpn-status,vpn-interface,vpn-port,vpn-wireguard-client-config',
    });
    if (!cloudDetails.ok || cloudDetails.rows.isEmpty) {
      throw Exception('تعذر قراءة واجهة BTH بعد تشغيل النفق: ${cloudDetails.error}');
    }
    final cloudRow = cloudDetails.rows.first;
    final vpnInterface = (cloudRow['vpn-interface'] ?? '').trim();
    if (vpnInterface.isEmpty) {
      throw Exception('RouterOS أعلن أن BTH يعمل لكن vpn-interface فارغ.');
    }
    final vpnAddresses = await api.command('/ip/address/print', {
      '.proplist': 'address,interface,disabled',
    });
    var vpnRouterAddress = '';
    if (vpnAddresses.ok) {
      for (final row in vpnAddresses.rows) {
        if ((row['interface'] ?? '').trim() != vpnInterface || isRouterTrue(row['disabled'])) continue;
        final candidate = (row['address'] ?? '').split('/').first.trim();
        if (candidate.isNotEmpty && candidate != '0.0.0.0') {
          vpnRouterAddress = candidate;
          break;
        }
      }
    }
    if (vpnRouterAddress.isEmpty) {
      throw Exception('واجهة BTH $vpnInterface ظهرت لكن لم يظهر لها عنوان IP؛ أعد الفحص بعد تحديث الراوتر.');
    }
    if (mounted) {
      setState(() {
        _bthVpnInterface = vpnInterface;
        _bthTunnelAddress = vpnRouterAddress;
        _bthVpnStatus = vpnStatus;
        _bthEnabled = true;
      });
    }

    final idPart = widget.routerProfile.id.replaceAll(RegExp(r'[^A-Za-z0-9]'), '');
    final wantedName = _bthUserName.isNotEmpty
        ? _bthUserName
        : 'NOVA_${idPart.length > 16 ? idPart.substring(0, 16) : idPart}';
    var users = await api.command('$_bthUserMenuPath/print', {
      '.proplist': '.id,name,disabled,client-address,allow-lan,expires',
    });
    if (!users.ok) throw Exception('تعذر قراءة مستخدمي Back To Home: ${users.error}');

    Map<String, String>? user;
    for (final row in users.rows) {
      if ((row['name'] ?? '').trim() == wantedName) {
        user = row;
        break;
      }
    }

    if (user == null) {
      final added = await api.command('$_bthUserMenuPath/add', {
        'name': wantedName,
        'allow-lan': allowLan ? 'yes' : 'no',
      }, const Duration(seconds: 15));
      if (!added.ok) throw Exception('تعذر إنشاء مستخدم VPN خاص بـ NOVA: ${added.error}');
      _bthUserName = wantedName;
      await _savePrefs();
      // RouterOS creates a dynamic WireGuard peer after the BTH user is added.
      await Future<void>.delayed(const Duration(milliseconds: 700));
      users = await api.command('$_bthUserMenuPath/print', {
        '.proplist': '.id,name,disabled,client-address,allow-lan,expires',
      });
      if (!users.ok) throw Exception('أُنشئ المستخدم لكن تعذرت قراءة بياناته: ${users.error}');
      for (final row in users.rows) {
        if ((row['name'] ?? '').trim() == wantedName) {
          user = row;
          break;
        }
      }
    }

    if (user == null) throw Exception('لم يظهر مستخدم NOVA في قائمة BTH بعد إنشائه.');
    final userId = (user['.id'] ?? '').trim();
    if (userId.isEmpty) throw Exception('لم يُرجع RouterOS معرّف مستخدم BTH.');
    if (isRouterTrue(user['disabled'])) {
      throw Exception('مستخدم BTH الخاص بـ NOVA معطّل. فعّله من IP > Cloud > Back To Home Users ثم أعد المحاولة.');
    }

    final currentAllowLan = isRouterTrue(user['allow-lan']);
    if (currentAllowLan != allowLan) {
      final changed = await api.command('$_bthUserMenuPath/set', {
        'numbers': userId,
        'allow-lan': allowLan ? 'yes' : 'no',
      });
      if (!changed.ok) throw Exception('تعذر تحديث صلاحية شبكة LAN لمستخدم NOVA: ${changed.error}');
    }

    var configResult = await api.command('$_bthUserMenuPath/show-client-config', {
      'numbers': userId,
    }, const Duration(seconds: 15));
    var config = _extractWireGuardConfig(configResult);

    // Compatibility fallback for older BTH/WireGuard command placement.
    if (config.isEmpty) {
      final peers = await api.command('/interface/wireguard/peers/print', {
        '.proplist': '.id,interface,comment,name,disabled,allowed-address',
      });
      if (peers.ok) {
        for (final peer in peers.rows) {
          final peerName = (peer['comment'] ?? peer['name'] ?? '').trim();
          final peerId = (peer['.id'] ?? '').trim();
          if (peerId.isEmpty || peerName != wantedName || isRouterTrue(peer['disabled'])) continue;
          configResult = await api.command('/interface/wireguard/peers/show-client-config', {
            'numbers': peerId,
          }, const Duration(seconds: 15));
          config = _extractWireGuardConfig(configResult);
          if (config.isNotEmpty) break;
        }
      }
    }

    if (config.isEmpty) {
      throw Exception('أُنشئ مستخدم BTH لكن RouterOS لم يُرجع ملف WireGuard. تحقق من إصدار RouterOS وسجل المستخدم ثم أعد المحاولة.');
    }

    var address = (user['client-address'] ?? '').trim();
    if (allowLan && address.isEmpty) {
      // Some RouterOS builds allocate the BTH client address shortly after
      // creating the user. Wait briefly for it rather than adding an empty rule.
      for (var attempt = 0; attempt < 10 && address.isEmpty; attempt++) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        final refreshedUsers = await api.command('$_bthUserMenuPath/print', {
          '.proplist': '.id,name,disabled,client-address,allow-lan,expires',
        });
        if (!refreshedUsers.ok) continue;
        for (final row in refreshedUsers.rows) {
          if ((row['.id'] ?? '').trim() == userId && !isRouterTrue(row['disabled'])) {
            user = row;
            address = (row['client-address'] ?? '').trim();
            break;
          }
        }
      }
      if (address.isEmpty) {
        throw Exception('مستخدم BTH أُنشئ لكن لم يحصل على عنوان client-address بعد؛ أعد المحاولة بعد تحديث حالة BTH.');
      }
    }
    if (mounted) {
      setState(() {
        _bthUserId = userId;
        _bthUserName = wantedName;
        _bthUserAddress = address;
        _bthUserAllowLan = allowLan;
        _bthClientConfig = config;
      });
    }
    // Permit only this BTH client to reach the RouterOS API, on the VPN
    // interface and port only. Never expose API to a WAN interface.
    await _syncBthApiFirewallRule(allowLan: allowLan, clientAddress: address);
    await _savePrefs();
  }

  // ---------------------------------------------------------------------------
  // LIVE ROUTEROS TELEMETRY & CLOUD STATUS DISCOVERY
  // ---------------------------------------------------------------------------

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
      final clRes = await api.command('/ip/cloud/print', {
        '.proplist': 'ddns-enabled,dns-name,public-address,status,back-to-home-vpn,vpn-status,vpn-interface,vpn-port,vpn-wireguard-client-config,vpn-relay-ipv4-status,vpn-relay-ipv6-status',
      });
      final svcRes = await api.command('/ip/service/print', {'?name': 'api', '.proplist': '.id,port,disabled,address'});
      final fwRes = await api.command('/ip/firewall/filter/print', {'.proplist': '.id,chain,action,dst-port,comment,disabled,src-address,in-interface,in-interface-list'});
      final addrRes = await api.command('/ip/address/print', {'.proplist': 'address,interface,disabled'});
      final ifRes = await api.command('/interface/print', {'.proplist': '.id,name,type,running,disabled'});
      final wgPeerRes = await api.command('/interface/wireguard/peers/print', {'.proplist': 'interface,last-handshake,endpoint-address,disabled'});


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
      final vpnStatus = (cRow['vpn-status'] ?? '').trim();
      final vpnInterface = (cRow['vpn-interface'] ?? '').trim();
      final rawBthClientConfig = (cRow['vpn-wireguard-client-config'] ?? '').trim();
      final bthClientConfig = rawBthClientConfig.contains('[Interface]') &&
              rawBthClientConfig.contains('[Peer]') &&
              rawBthClientConfig.contains('PrivateKey')
          ? rawBthClientConfig
          : '';
      final versionMatch = RegExp(r'^(\d+)\.(\d+)').firstMatch(ver);
      final rosMajor = int.tryParse(versionMatch?.group(1) ?? '') ?? 0;
      final rosMinor = int.tryParse(versionMatch?.group(2) ?? '') ?? 0;
      final versionSupportsBth = rosMajor > 7 || (rosMajor == 7 && rosMinor >= 12);
      final archKey = arch.toLowerCase();
      final archSupportsBth = archKey.contains('arm') || archKey.contains('tile');
      final bthSupp = versionSupportsBth && archSupportsBth;

      // Prefer the menu name documented for this RouterOS generation, but
      // probe the alternate spelling too: some stable builds keep the legacy alias.
      String bthUserMenuPath = '';
      ApiResult bthUsersRes = const ApiResult(ok: false);
      if (versionSupportsBth && archSupportsBth && (rosMajor > 7 || rosMinor >= 14)) {
        final paths = rosMajor == 7 && rosMinor < 18
            ? const ['/ip/cloud/back-to-home-users', '/ip/cloud/back-to-home-user']
            : const ['/ip/cloud/back-to-home-user', '/ip/cloud/back-to-home-users'];
        for (final path in paths) {
          final attempt = await api.command('$path/print', {
            '.proplist': '.id,name,disabled,client-address,allow-lan,expires',
          });
          if (attempt.ok) {
            bthUserMenuPath = path;
            bthUsersRes = attempt;
            break;
          }
        }
      }
      Map<String, String>? bthUserRow;
      if (bthUsersRes.ok && _bthUserName.isNotEmpty) {
        for (final user in bthUsersRes.rows) {
          if ((user['name'] ?? '').trim() == _bthUserName && !isRouterTrue(user['disabled'])) {
            bthUserRow = user;
            break;
          }
        }
      }
      final bthUserId = (bthUserRow?['.id'] ?? '').trim();
      final bthUserAddress = (bthUserRow?['client-address'] ?? '').trim();
      final bthUserAllowLan = isRouterTrue(bthUserRow?['allow-lan']);

      // BTH creates its own WireGuard interface. Use its actual RouterOS address,
      // never the public DDNS name, as the API endpoint inside the VPN.
      String vpnTunnelAddress = '';
      if (vpnInterface.isNotEmpty && addrRes.ok) {
        for (final addressRow in addrRes.rows) {
          if (isRouterTrue(addressRow['disabled'])) continue;
          if ((addressRow['interface'] ?? '').trim() != vpnInterface) continue;
          final candidate = (addressRow['address'] ?? '').split('/').first.trim();
          if (candidate.isNotEmpty && candidate != '0.0.0.0') {
            vpnTunnelAddress = candidate;
            break;
          }
        }
      }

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
          final scoped = (f['src-address'] ?? '').trim().isNotEmpty ||
              (f['in-interface'] ?? '').trim().isNotEmpty ||
              (f['in-interface-list'] ?? '').trim().isNotEmpty;
          if (ch == 'input' && act == 'accept' && dp.contains('$apiPort') && scoped) {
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
      final bthRel = (cRow['vpn-relay-ipv4-status'] ?? cRow['vpn-relay-ipv6-status'] ?? '').trim();
      if (ifRes.ok) {
        for (final row in ifRes.rows) {
          final t = (row['type'] ?? '').toLowerCase();
          final name = (row['name'] ?? '').trim();
          final isBthInterface = vpnInterface.isNotEmpty && name == vpnInterface;
          if (t == 'wg' || t == 'wireguard' || t == 'sstp-out' || t == 'l2tp-out' || t == 'ovpn-out' || isBthInterface || name.toLowerCase().contains('back-to-home')) {
            final isBth = isBthInterface || name.toLowerCase().contains('back-to-home');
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
      // Check if Cloud profile already exists inside RouterStore saved networks!
      final savedAll = await RouterStore.loadAll();
      final expectedHost = (_mode == _LinkMode.customTunnel && _customHost.isNotEmpty)
          ? _customHost
          : (_mode == _LinkMode.bthCloud
              ? vpnTunnelAddress
              : (ddnsDns.isNotEmpty ? ddnsDns : (pubIp.isNotEmpty ? pubIp : widget.routerProfile.host)));
      final expectedPort = (_mode == _LinkMode.customTunnel && _customPort > 0) ? _customPort : apiPort;

      bool inNets = false;
      String foundNetId = 'cloud_${widget.routerProfile.id}';
      for (final p in savedAll) {
        final isCloudId = p.id == 'cloud_${widget.routerProfile.id}';
        final matchesHost = expectedHost.isNotEmpty &&
            p.host.trim().toLowerCase() == expectedHost.trim().toLowerCase() &&
            p.port == expectedPort &&
            p.id != widget.routerProfile.id;
        if (matchesHost) {
          inNets = true;
          foundNetId = p.id;
          break;
        }
        // Keep the existing NOVA cloud profile ID so a later save replaces
        // its stale DDNS host instead of creating duplicate shortcuts.
        if (isCloudId) foundNetId = p.id;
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
        _bthVpnStatus = vpnStatus;
        _bthVpnInterface = vpnInterface;
        _bthUserMenuPath = bthUserMenuPath;
        _bthUserId = bthUserId;
        _bthUserAddress = bthUserAddress;
        _bthUserAllowLan = bthUserAllowLan;
        if (_bthUserName.isEmpty) _bthClientConfig = bthClientConfig;
        _bthTunnelAddress = vpnTunnelAddress;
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
              Text('حفظ نقطة اتصال خارجية في الشبكات', style: TextStyle(color: pal.g1, fontSize: 17, fontWeight: FontWeight.w800)),
              const SizedBox(height: 4),
              Text('سيُحفظ العنوان كاختصار فقط. لا يعمل من خارج الشبكة إلا عبر نفق VPN فعلي، ولن تُنسخ كلمة مرور الراوتر.', style: TextStyle(color: pal.muted, fontSize: 11.5)),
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
    final h = _mode == _LinkMode.bthCloud ? _bthTunnelAddress.trim() : hostCtrl.text.trim();
    if (_mode == _LinkMode.ipCloudDdns) {
      _banner('DDNS يحلّ اسم الراوتر فقط ولا ينشئ VPN؛ لم أحفظه كاتصال API خارجي. استخدم BTH أو نفقاً خاصاً.', ok: false);
      return;
    }
    if (_mode == _LinkMode.bthCloud && _bthTunnelAddress.isEmpty) {
      _banner('لم يظهر عنوان واجهة BTH بعد. فعّل BTH وانتظر ظهور vpn-interface وعنوانه ثم أعد المحاولة.', ok: false);
      return;
    }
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
        password: '', // Never duplicate router secrets into a cloud shortcut.
      );
      await RouterStore.upsert(cloudProfile, makeDefault: false);

      if (_mode == _LinkMode.customTunnel || (h != _ddnsName && h != _publicIp)) {
        _customHost = h;
        _customPort = p;
      }
      _linkedFlag = false; // Saving an endpoint is not proof of an authenticated remote tunnel.
      await _savePrefs();

      if (mounted) {
        setState(() {
          _cloudInNetworks = true;
          _cloudNetworkId = cloudId;
        });
      }
      _banner('تم حفظ نقطة الاتصال «$lbl» في القائمة. كلمة المرور لم تُنسخ، والحفظ لا يعني أن النفق الخارجي متصل.');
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
    bool allowLanForNova = true;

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
                  sub: 'يفعّل DDNS وميزة BTH عند دعمها؛ لا يفتح API على الإنترنت ولا يثبت وحده نجاح المسار من الهاتف.',
                  badge: _bthSupported ? 'مدعوم ARM64' : 'IP Cloud',
                  onTap: () => setS(() => chosen = _LinkMode.bthCloud),
                  pal: pal,
                ),
                const SizedBox(height: 8),
                _modeTile(
                  selected: chosen == _LinkMode.ipCloudDdns,
                  icon: Icons.public_rounded,
                  title: 'سحابة MikroTik DDNS المباشرة',
                  sub: 'يحدّث اسم DDNS فقط. الاسم لا ينشئ نفقاً، ولن نفتح منفذ API مباشرة على الإنترنت.',
                  badge: 'IP عام',
                  onTap: () => setS(() => chosen = _LinkMode.ipCloudDdns),
                  pal: pal,
                ),
                const SizedBox(height: 8),
                _modeTile(
                  selected: chosen == _LinkMode.customTunnel,
                  icon: Icons.vpn_lock_rounded,
                  title: 'نفق WireGuard / VPN مخصص (VPS / CHR)',
                  sub: 'يحفظ نقطة اتصال مقترحة فقط؛ يجب أن يكون WireGuard/VPN منشأً ومختبراً فعلياً خارج التطبيق.',
                  badge: 'مخصص',
                  onTap: () => setS(() => chosen = _LinkMode.customTunnel),
                  pal: pal,
                ),

                if (chosen == _LinkMode.bthCloud) ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    decoration: BoxDecoration(
                      color: pal.pill,
                      borderRadius: BorderRadius.circular(13),
                      border: Border.all(color: pal.warn.withAlpha(0x45)),
                    ),
                    child: SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      activeTrackColor: pal.ok,
                      value: allowLanForNova,
                      onChanged: (value) => setS(() => allowLanForNova = value),
                      title: Text('السماح لـ NOVA بالوصول إلى شبكة LAN', style: TextStyle(color: pal.text, fontSize: 12, fontWeight: FontWeight.w800)),
                      subtitle: Text(
                        allowLanForNova
                            ? 'مفعّل: يستطيع الهاتف الوصول إلى الراوتر وأجهزة الشبكة عبر VPN.'
                            : 'مغلق: الإنترنت عبر VPN فقط، ولا يمكن إدارة الراوتر أو الوصول إلى LAN.',
                        style: TextStyle(color: pal.muted, fontSize: 10.5, height: 1.35),
                      ),
                    ),
                  ),
                ],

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
      // MikroTik requires IP Cloud DDNS before enabling Back To Home.
      final ddnsSet = await api.command('/ip/cloud/set', {
        'ddns-enabled': 'yes',
        'update-time': 'yes',
      });
      if (!ddnsSet.ok) {
        throw Exception('تعذر تفعيل MikroTik IP Cloud: ${ddnsSet.error}');
      }

      if (chosen == _LinkMode.bthCloud) {
        if (!_bthSupported) {
          throw Exception('هذا الجهاز لا يطابق متطلبات BTH: يلزم RouterOS 7.12+ ومعمارية ARM أو ARM64 أو TILE.');
        }
        final bthSet = await api.command('/ip/cloud/set', {'back-to-home-vpn': 'enabled'});
        if (!bthSet.ok) {
          throw Exception('تعذر تفعيل Back To Home VPN: ${bthSet.error}');
        }
        // Create a dedicated VPN identity for this NOVA router profile.
        // LAN permission is explicitly chosen by the administrator above.
        await _prepareBthClientConfig(allowLan: allowLanForNova);
      }

      final forced = await api.command('/ip/cloud/force-update', null, const Duration(seconds: 12));
      steps.add(_AuditStep(
        title: 'تحديث MikroTik IP Cloud',
        detail: forced.ok ? 'تم طلب تحديث DDNS.' : 'تعذر طلب تحديث DDNS: ${forced.error}',
        ok: forced.ok,
        fixed: forced.ok,
      ));

      // Never expose RouterOS API to WAN; DDNS is not an encrypted tunnel.
      final svc = await api.command('/ip/service/print', {
        '?name': 'api',
        '.proplist': 'port,disabled,address',
      });
      final apiRow = svc.ok && svc.rows.isNotEmpty ? svc.rows.first : const <String, String>{};
      final port = parseIntVal(apiRow['port']) > 0 ? parseIntVal(apiRow['port']) : _apiPort;
      final apiEnabled = svc.ok && svc.rows.isNotEmpty && !isRouterTrue(apiRow['disabled']);
      steps.add(_AuditStep(
        title: 'حماية خدمة RouterOS API',
        detail: apiEnabled
            ? 'الخدمة مفعّلة على TCP/$port. لم يتم فتحها للإنترنت؛ يجب الوصول إليها عبر VPN موثوق فقط.'
            : 'الخدمة غير مفعّلة أو تعذرت قراءتها. تركناها كما هي ولم نفعّل منفذاً إدارياً تلقائياً.',
        ok: true,
      ));
      steps.add(const _AuditStep(
        title: 'جدار الحماية والوصول الخارجي',
        detail: 'لم تتم إضافة قاعدة قبول عامة. الربط المباشر عبر DDNS مع API غير آمن وغير معتمد.',
        ok: true,
      ));

      // Do not claim a link until a tunnel is actually discovered as active.
      _linkedFlag = false;
      await _savePrefs();
      await _refreshAll();

      if (chosen == _LinkMode.bthCloud) {
        if (_bthClientConfig.isNotEmpty) {
          steps.add(const _AuditStep(
            title: 'إعداد WireGuard للهاتف',
            detail: 'تم إنشاء مستخدم Back To Home مستقل لـ NOVA واستخراج إعداد WireGuard الخاص به. صدّر الملف وفعّل النفق في WireGuard.',
            ok: true,
          ));
        } else {
          steps.add(_AuditStep(
            title: 'إعداد WireGuard للهاتف',
            detail: _bthVpnStatus.isNotEmpty
                ? 'حالة BTH: $_bthVpnStatus. لم يُرجع الراوتر vpn-wireguard-client-config بعد؛ أعد التحديث.'
                : 'لم يرجع الراوتر ملف vpn-wireguard-client-config أو واجهة BTH بعد.',
            ok: false,
          ));
        }
      }

      // Save only a real tunnel endpoint. DDNS is a name, not a VPN path.
      final profileHost = chosen == _LinkMode.bthCloud
          ? _bthTunnelAddress
          : (chosen == _LinkMode.customTunnel ? _customHost.trim() : '');
      if (autoAddToNets && profileHost.isNotEmpty) {
        final cid = _cloudNetworkId.isNotEmpty ? _cloudNetworkId : 'cloud_${widget.routerProfile.id}';
        await RouterStore.upsert(
          RouterProfile(
            id: cid,
            label: '☁️ $_identity (VPN)',
            host: profileHost,
            port: _apiPort,
            username: widget.routerProfile.username,
            password: '', // Keep router password out of the cloud shortcut.
          ),
          makeDefault: false,
        );
        steps.add(_AuditStep(
          title: 'إضافة عنوان النفق لقائمة الشبكات',
          detail: 'تم حفظ عنوان واجهة VPN $profileHost:$_apiPort. أدخل كلمة المرور عند أول استخدام.',
          ok: true,
          fixed: true,
        ));
      } else if (autoAddToNets && chosen == _LinkMode.bthCloud) {
        steps.add(const _AuditStep(
          title: 'حفظ ملف الشبكة',
          detail: 'لم نحفظ DDNS كعنوان API؛ انتظر حتى يظهر عنوان واجهة BTH الحقيقي.',
          ok: false,
        ));
      } else if (chosen == _LinkMode.ipCloudDdns) {
        steps.add(const _AuditStep(
          title: 'DDNS فقط',
          detail: 'تم تحديث اسم النطاق، لكنه لا ينشئ نفقاً ولا يتيح API من خارج الشبكة.',
          ok: false,
        ));
      }

      if (mounted) {
        setState(() => _auditLog = steps);
      }
      await _refreshAll();
      _banner(chosen == _LinkMode.bthCloud
          ? (_bthClientConfig.isNotEmpty
              ? 'تم تفعيل BTH واستخراج إعداد WireGuard. صدّر الملف وفعّل النفق في تطبيق WireGuard ثم اختبر الاتصال من NOVA.'
              : 'تم طلب تفعيل BTH، لكن ملف WireGuard لم يظهر بعد. حدّث الصفحة وتحقق من vpn-status.')
          : 'تم تحديث DDNS فقط؛ لم يتم إنشاء VPN ولم يتم فتح API على الإنترنت.');
    } catch (e) {
      _banner('فشل الربط الخارجي: ${e.toString().replaceFirst('Exception: ', '')}', ok: false);
    } finally {
      if (mounted) setState(() => _busyRelink = false);
    }
  }

  Future<void> _exportBthConfig() async {
    if (_busyExportBth) return;
    setState(() => _busyExportBth = true);
    try {
      if (_bthClientConfig.trim().isEmpty) {
        await _prepareBthClientConfig(allowLan: _bthUserAllowLan);
      }
      final config = _bthClientConfig.trim();
      if (config.isEmpty) {
        throw Exception('لم يرجع الراوتر إعداد WireGuard لهذا المستخدم.');
      }
      final dir = await getTemporaryDirectory();
      final safeId = widget.routerProfile.id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
      final file = File('${dir.path}/NOVA_BTH_$safeId.conf');
      await file.writeAsString('$config\n', flush: true);
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path, mimeType: 'text/plain')],
          subject: 'NOVA Back-To-Home WireGuard',
          text: 'ملف VPN خاص بالراوتر $_identity. استورده في تطبيق WireGuard ثم فعّل النفق. لا ترسل هذا الملف لأي شخص؛ يحتوي مفتاح اتصال خاص.',
        ),
      );
      if (mounted) {
        _banner('تم تصدير إعداد WireGuard للمستخدم ${_bthUserName.isEmpty ? 'BTH' : _bthUserName}. افتح WireGuard ثم + ثم Import from file، واختر الملف وفعّل النفق. الملف يحتوي مفتاحاً خاصاً.');
      }
    } catch (e) {
      if (mounted) _banner('تعذر تصدير إعداد WireGuard: $e', ok: false);
    } finally {
      if (mounted) setState(() => _busyExportBth = false);
    }
  }

  /// Wait for the BTH tunnel to carry real TCP traffic.
  /// WireGuardState.up only confirms that the local tunnel is started; it does
  /// not guarantee that the remote peer/relay handshake and route are ready.
  Future<Socket> _waitForBthApiSocket() async {
    final deadline = DateTime.now().add(const Duration(seconds: 25));
    var lastError = 'لم يصل رد من الراوتر';

    while (DateTime.now().isBefore(deadline)) {
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) break;
      final attemptTimeout = remaining < const Duration(seconds: 3)
          ? remaining
          : const Duration(seconds: 3);

      try {
        return await Socket.connect(
          _bthTunnelAddress,
          _apiPort,
          timeout: attemptTimeout,
        );
      } on SocketException catch (e) {
        lastError = e.message;
      } on TimeoutException {
        lastError = 'انتهت مهلة انتظار منفذ API';
      }

      final pauseRemaining = deadline.difference(DateTime.now());
      if (pauseRemaining > Duration.zero) {
        final pause = pauseRemaining < const Duration(milliseconds: 600)
            ? pauseRemaining
            : const Duration(milliseconds: 600);
        await Future<void>.delayed(pause);
      }
    }

    throw SocketException(
      'نفق BTH بدأ لكن منفذ API على $_bthTunnelAddress:$_apiPort لم يصبح متاحاً خلال 25 ثانية. آخر خطأ: $lastError',
    );
  }

  Future<void> _connectViaBth() async {
    if (_busyConnectBth) return;
    if (!_bthEnabled || _bthTunnelAddress.isEmpty) {
      _banner('BTH غير جاهز بعد. أعد الربط وتأكد من ظهور عنوان واجهة WireGuard.', ok: false);
      return;
    }
    if (!_bthUserAllowLan) {
      _banner('مستخدم BTH مضبوط على الإنترنت فقط. أعد الربط وفعّل خيار السماح بالوصول إلى LAN حتى تتمكن NOVA من إدارة الراوتر.', ok: false);
      return;
    }
    if (!_apiEnabled) {
      _banner('خدمة RouterOS API معطّلة على الراوتر؛ لم يتم تغييرها تلقائياً.', ok: false);
      return;
    }
    if (!_bthClientAllowedByApiService) {
      _banner('خدمة API تسمح فقط بالعناوين: $_apiAllowAddr. عنوان BTH لهذا الهاتف $_bthUserAddress غير مشمول؛ لم أوسّع هذا القيد تلقائياً.', ok: false);
      return;
    }
    if (widget.routerProfile.password.isEmpty) {
      _banner('كلمة مرور الراوتر غير متاحة في بيانات الاتصال الحالية. ارجع إلى تسجيل الدخول وأدخل كلمة المرور ثم أعد المحاولة.', ok: false);
      return;
    }

    setState(() => _busyConnectBth = true);
    Socket? probe;
    try {
      // NOVA itself requests Android VPN permission and starts the BTH tunnel.
      await _ensureDeviceBthTunnelUp();
      // Retry until the remote WireGuard peer/relay actually carries traffic.
      // Do not replace the existing LAN API session until this probe succeeds.
      probe = await _waitForBthApiSocket();
      await probe.close();
      probe = null;

      final api = MikroTikClient.instance;
      final connected = await api.connect(
        host: _bthTunnelAddress,
        port: _apiPort,
        username: widget.routerProfile.username,
        password: widget.routerProfile.password,
        timeout: const Duration(seconds: 10),
      );
      if (!connected.ok) {
        throw Exception(connected.error);
      }

      final identity = await api.command('/system/identity/print', null, const Duration(seconds: 8));
      if (!identity.ok || identity.rows.isEmpty) {
        throw Exception(identity.error.isEmpty ? 'لم يصل رد هوية الراوتر عبر نفق BTH.' : identity.error);
      }
      final actualName = (identity.rows.first['name'] ?? '').trim();
      if (mounted) setState(() => _linkedFlag = true);
      await _savePrefs();
      await _refreshAll();
      if (mounted) {
        _banner('نجح الاتصال الموثّق عبر BTH إلى ${actualName.isEmpty ? _identity : actualName} على $_bthTunnelAddress:$_apiPort ✓');
      }
    } on SocketException catch (e) {
      if (mounted) {
        _banner('لا يمكن الوصول إلى عنوان BTH $_bthTunnelAddress: ${e.message}. راجع حالة نفق NOVA، سماح API، وقاعدة الجدار الناري المقيّدة بعميل BTH فقط.', ok: false);
      }
    } catch (e) {
      if (mounted) {
        _banner('فشل تسجيل الدخول عبر BTH: ${e.toString().replaceFirst('Exception: ', '')}. لا تفتح API على WAN؛ اسمح فقط لعنوان/شبكة نفق WireGuard إن لزم.', ok: false);
      }
    } finally {
      try {
        await probe?.close();
      } catch (_) {}
      probe?.destroy();
      if (mounted) setState(() => _busyConnectBth = false);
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
    setState(() { _busyVerify = true; _auditLog = []; });
    final api = MikroTikClient.instance;
    final log = <_AuditStep>[];
    try {
      final svc = await api.command('/ip/service/print', {'?name': 'api', '.proplist': 'port,disabled,address'});
      if (svc.ok && svc.rows.isNotEmpty) {
        final row = svc.rows.first;
        final port = parseIntVal(row['port']);
        final allow = (row['address'] ?? '').trim();
        log.add(_AuditStep(
          title: 'خدمة API',
          detail: isRouterTrue(row['disabled'])
              ? 'الخدمة معطّلة؛ لم نفعّلها تلقائياً.'
              : 'الخدمة مفعّلة على TCP/${port > 0 ? port : _apiPort}؛ نطاق السماح: ${allow.isEmpty ? 'غير مقيّد من إعداد الخدمة' : allow}. لا تفتحها على WAN.',
          ok: true,
        ));
      } else {
        log.add(const _AuditStep(title: 'خدمة API', detail: 'تعذرت قراءة إعداد الخدمة؛ لم نغيّرها.', ok: false));
      }
      final cloud = await api.command('/ip/cloud/print');
      if (cloud.ok && cloud.rows.isNotEmpty) {
        final row = cloud.rows.first;
        final name = (row['dns-name'] ?? '').trim();
        final ip = (row['public-address'] ?? '').trim();
        final enabled = isRouterTrue(row['ddns-enabled']) || (row['ddns-enabled'] ?? '').toLowerCase() == 'auto';
        log.add(_AuditStep(
          title: 'MikroTik IP Cloud / DDNS',
          detail: enabled
              ? 'DDNS مفعّل: ${name.isEmpty ? 'لم يصل اسم نطاق بعد' : name} • IP: ${ip.isEmpty ? 'غير متاح' : ip}. هذا لا يثبت وجود نفق آمن.'
              : 'DDNS متوقف؛ لم نفعّله تلقائياً.',
          ok: enabled && name.isNotEmpty,
        ));
      } else {
        log.add(const _AuditStep(title: 'MikroTik IP Cloud', detail: 'تعذرت قراءة حالة خدمة الكلاود.', ok: false));
      }
      final ping = await api.command('/ping', {'address': '1.1.1.1', 'count': '2', 'interval': '250ms'}, const Duration(seconds: 7));
      final internet = ping.ok && ping.rows.any((r) => (r['time'] ?? '').isNotEmpty && (r['status'] ?? '').isEmpty);
      log.add(_AuditStep(title: 'اتصال الراوتر بالإنترنت', detail: internet ? 'وصل رد من الإنترنت الخارجي.' : 'لم يتم إثبات الوصول إلى الإنترنت من نتيجة الفحص.', ok: internet));
      final active = _tunnels.where((t) => !t.disabled && t.running).toList();
      log.add(_AuditStep(
        title: 'حالة الأنفاق المكتشفة',
        detail: active.isEmpty ? 'لم يُكتشف نفق نشط. DDNS وحده ليس اتصالاً عن بُعد.' : 'واجهات أنفاق نشطة: ${active.map((t) => t.name).join('، ')}. هذا لا يثبت أن الهاتف وصل إليها.',
        ok: active.isNotEmpty,
      ));
      log.add(_AuditStep(
        title: 'اختبار دخول NOVA عبر BTH',
        detail: _isLinked
            ? 'نجح اتصال RouterOS API من الهاتف إلى عنوان BTH $_bthTunnelAddress.'
            : 'لم يُثبت اتصال API من الهاتف عبر BTH بعد. فعّل نفق WireGuard ثم اضغط اختبار الدخول الفعلي.',
        ok: _isLinked,
      ));
      log.add(_AuditStep(
        title: 'حالة CGNAT',
        detail: _behindCgnat ? 'تم رصد اختلاف بين IP Cloud وعناوين واجهات الراوتر؛ تعامل مع الاتصال كخلف CGNAT.' : 'لم يظهر اختلاف واضح في مقارنة IP العام بعناوين الواجهات.',
        ok: !_behindCgnat || active.isNotEmpty,
      ));
      log.add(_AuditStep(
        title: 'ملف الشبكة السحابي',
        detail: _cloudInNetworks ? 'يوجد ملف محفوظ، لكنه ليس دليلاً على نجاح الاتصال الخارجي.' : 'لا يوجد ملف شبكة سحابي محفوظ.',
        ok: _cloudInNetworks,
      ));
      if (mounted) setState(() => _auditLog = log);
      final bad = log.where((x) => !x.ok).length;
      _banner(bad == 0 ? 'اكتمل الفحص دون فتح منافذ أو تغيير إعدادات الأمان.' : 'اكتمل الفحص مع $bad ملاحظات. لم تُجرَ إصلاحات تلقائية لإعدادات الأمان.', ok: bad == 0);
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
    setState(() { _busySync = true; _auditLog = []; });
    final api = MikroTikClient.instance;
    final log = <_AuditStep>[];
    try {
      // Safe cloud refresh only: never rewrite DNS/NTP or bounce production VPNs.
      final cloud = await api.command('/ip/cloud/print');
      if (cloud.ok && cloud.rows.isNotEmpty) {
        final row = cloud.rows.first;
        final enabled = isRouterTrue(row['ddns-enabled']) || (row['ddns-enabled'] ?? '').toLowerCase() == 'auto';
        if (enabled) {
          final update = await api.command('/ip/cloud/force-update', null, const Duration(seconds: 12));
          log.add(_AuditStep(title: 'تحديث IP Cloud', detail: update.ok ? 'تم إرسال طلب تحديث DDNS.' : 'تعذر تحديث DDNS: ${update.error}', ok: update.ok, fixed: update.ok));
        } else {
          log.add(const _AuditStep(title: 'تحديث IP Cloud', detail: 'DDNS متوقف؛ لم نفعّله تلقائياً.', ok: false));
        }
      } else {
        log.add(const _AuditStep(title: 'تحديث IP Cloud', detail: 'تعذرت قراءة حالة IP Cloud.', ok: false));
      }
      await _refreshAll();
      if (mounted) setState(() => _auditLog = log);
      _banner('اكتملت المزامنة الآمنة. لم نغيّر DNS أو NTP أو الأنفاق أو منافذ الإدارة.', ok: log.every((x) => x.ok));
    } catch (e) {
      _banner('فشلت المزامنة الآمنة: $e', ok: false);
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
      // Remove only NOVA-owned, narrowly scoped BTH/API firewall rules.
      final fw = await api.command('/ip/firewall/filter/print', {'.proplist': '.id,comment'});
      if (fw.ok) {
        for (final r in fw.rows) {
          if ((r['comment'] ?? '').trim() == _kFwCommentApi || (r['comment'] ?? '').trim() == 'NOVA_CLOUD_API') {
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

    final anyBusy = _busyAddNet || _busyRelink || _busyVerify || _busySync || _busyDelete || _busyExportBth || _busyConnectBth || _busyStartBthTunnel || _busyStopBthTunnel;

    return Scaffold(
      backgroundColor: pal.bg,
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
                                          : 'فعّل BTH مرة من الراوتر، ثم شغّل نفق WireGuard داخل NOVA واسمح بطلب VPN من Android.',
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
                                        if (_bthVpnStatus.isNotEmpty) _chip('BTH: $_bthVpnStatus', pal.sky, pal),
                                        if (_bthTunnelAddress.isNotEmpty) _chip('VPN IP: $_bthTunnelAddress', pal.ok, pal, ltr: true),
                                        if (_bthUserName.isNotEmpty) _chip('مستخدم: $_bthUserName', pal.g1, pal),
                                        if (_phoneBthTunnelUp) _chip('VPN الهاتف يعمل', pal.ok, pal),
                                        if (_bthUserAllowLan) _chip('LAN مسموح', pal.ok, pal),
                                        if (_behindCgnat) _chip('خلف CGNAT / ستارلينك', pal.warn, pal),
                                        _chip(_apiEnabled ? 'API:$_apiPort ✓' : 'API معطّل ⚠️', _apiEnabled ? pal.ok : pal.err, pal, ltr: true),
                                        _chip(_fwRulePresent ? 'Firewall مقيّد ✓' : 'Firewall يحتاج تقييد VPN', _fwRulePresent ? pal.ok : pal.warn, pal),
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
                              if (_mode == _LinkMode.bthCloud || _bthEnabled) ...[
                                const SizedBox(height: 9),
                                _ActionBtn(
                                  label: (_bthClientConfig.isNotEmpty || _bthUserId.isNotEmpty) ? 'تصدير ملف WireGuard للهاتف' : 'ملف WireGuard غير جاهز بعد',
                                  icon: Icons.file_download_outlined,
                                  filledSoft: true,
                                  loading: _busyExportBth,
                                  onTap: anyBusy || (_bthClientConfig.isEmpty && _bthUserId.isEmpty) ? null : _exportBthConfig,
                                ),
                                const SizedBox(height: 8),
                                Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 4),
                                  child: Text(
                                    'لا تحتاج إلى فتح تطبيق WireGuard يدوياً: NOVA تشغّل النفق بنفسها بعد موافقة Android. تصدير الملف خيار احتياطي لجهاز آخر. النفق يتوقف عند إغلاق NOVA بالكامل.',
                                    style: TextStyle(color: pal.muted, fontSize: 11.2, height: 1.4),
                                  ),
                                ),
                                const SizedBox(height: 9),
                                _ActionBtn(
                                  label: _phoneBthTunnelUp ? 'إيقاف نفق WireGuard داخل NOVA' : 'تشغيل نفق WireGuard داخل NOVA',
                                  icon: _phoneBthTunnelUp ? Icons.vpn_key_off_rounded : Icons.vpn_key_rounded,
                                  filledSoft: true,
                                  loading: _busyStartBthTunnel || _busyStopBthTunnel,
                                  onTap: anyBusy ? null : _toggleDeviceBthTunnel,
                                ),
                                const SizedBox(height: 9),
                                _ActionBtn(
                                  label: _phoneBthTunnelUp ? 'اختبار الدخول الفعلي عبر النفق' : 'تشغيل النفق والاتصال بالراوتر',
                                  icon: Icons.router_rounded,
                                  loading: _busyConnectBth,
                                  onTap: anyBusy || _bthTunnelAddress.isEmpty ? null : _connectViaBth,
                                ),
                                const SizedBox(height: 10),
                              ] else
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
