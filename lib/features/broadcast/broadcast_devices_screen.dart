import 'dart:math' as math;
import 'dart:ui' show FontFeature, ImageFilter;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/mikrotik/mikrotik_client.dart';
import '../../core/theme/nova_theme.dart';
import '../../core/theme/nova_theme_pro.dart';
import '../../core/utils/router_parsers.dart';

/// ============================================================================
/// NOVA 3D BROADCAST DISHES & CPE STUDIO (Export v2)
/// File: lib/features/broadcast/broadcast_devices_screen.dart
///
/// True real-time 3D interactive parabolic dish engine (pure Flutter Canvas):
///  • 4 real 3D hardware models with full 360° touch orbit (yaw + pitch):
///      1) LiteBeam Grid Dish (curved 3D slatted reflector + boom arm + LNB)
///      2) PowerBeam Parabolic Dish (deep 3D concave specular bowl + 3-strut tripod)
///      3) Mimosa Backhaul Shroud Dish (extruded 3D RF shield collar + rear mount)
///      4) Tower Sector Panel (3D beveled phased-array box + tilt clamps + fan waves)
///  • Painter's Algorithm depth-sorting + Phong normal shading (front concave bowl
///    AND rear convex titanium housing with mast & U-bolt clamp when rotated 180°!)
///  • Live 3D expanding RF wave rings reacting to live MikroTik /ping latency
///  • Full RouterOS /ip/neighbor/print discovery, auto vendor/model classification,
///    interface & brand filtering, instant Web UI launch (HTTP/HTTPS), and batch ping.
/// ============================================================================

enum _DishKind { liteBeam, powerBeam, mimosa, sector }

class _DishDevice {
  final String id;
  final String identity;
  final String ip;
  final String mac;
  final String iface;
  final String board;
  final String platform;
  final String version;
  final String uptime;
  final String vendor;
  final _DishKind kind;

  int? pingMs;
  int? pingLoss;
  bool pinging;

  _DishDevice({
    required this.id,
    required this.identity,
    required this.ip,
    required this.mac,
    required this.iface,
    required this.board,
    required this.platform,
    required this.version,
    required this.uptime,
    required this.vendor,
    required this.kind,
    this.pingMs,
    this.pingLoss,
    this.pinging = false,
  });

  String get displayName => identity.isNotEmpty ? identity : (ip.isNotEmpty ? ip : mac);

  String get kindLabelAr {
    switch (kind) {
      case _DishKind.mimosa:
        return 'Mimosa سحب';
      case _DishKind.liteBeam:
        return 'LiteBeam شبكي';
      case _DishKind.sector:
        return 'سكتور برج';
      case _DishKind.powerBeam:
        return 'صحن بارابوليك';
    }
  }
}

_DishKind _classifyDish({
  required String identity,
  required String board,
  required String platform,
  required String vendor,
}) {
  final all = '$identity $board $platform $vendor'.toLowerCase();
  if (all.contains('mimosa') || all.contains('c5c') || all.contains('b5c') || all.contains('b11') || all.contains('a5c')) {
    return _DishKind.mimosa;
  }
  if (all.contains('sector') || all.contains('rocket') || all.contains('prism') || all.contains('lap-') || all.contains('omni') || all.contains('mantbox') || all.contains('ap ')) {
    return _DishKind.sector;
  }
  if (all.contains('litebeam') || all.contains('lbe') || all.contains('lhg') || all.contains('grid') || all.contains('airgrid') || all.contains('m5')) {
    return _DishKind.liteBeam;
  }
  return _DishKind.powerBeam;
}

void _hapticTap() {
  try {
    HapticFeedback.selectionClick();
  } catch (_) {}
}

void _hapticImpact() {
  try {
    HapticFeedback.lightImpact();
  } catch (_) {}
}

class BroadcastDevicesScreen extends StatefulWidget {
  const BroadcastDevicesScreen({super.key});

  @override
  State<BroadcastDevicesScreen> createState() => _BroadcastDevicesScreenState();
}

class _BroadcastDevicesScreenState extends State<BroadcastDevicesScreen> with TickerProviderStateMixin {
  late final AnimationController _waveCtrl;
  late final AnimationController _idleCtrl;

  final _searchCtrl = TextEditingController();

  // Interactive 3D camera orbit angles (radians)
  double _yaw = -0.46;
  double _pitch = 0.24;
  bool _userDragging = false;
  bool _autoOrbit = true;
  _DishKind _previewKind = _DishKind.powerBeam;

  bool _loading = true;
  bool _batchPinging = false;
  int _batchDone = 0;
  int _batchTotal = 0;
  String _error = '';

  String _brandFilter = 'all'; // all | ubnt | mimosa | mikrotik | other
  String _ifaceFilter = 'all';

  List<_DishDevice> _devices = [];
  _DishDevice? _selected;

  @override
  void initState() {
    super.initState();
    _waveCtrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 2400))..repeat();
    _idleCtrl = AnimationController(vsync: this, duration: const Duration(seconds: 18))..repeat();
    _loadDevices();
  }

  @override
  void dispose() {
    _waveCtrl.dispose();
    _idleCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadDevices() async {
    setState(() {
      _loading = true;
      _error = '';
    });
    final api = MikroTikClient.instance;
    try {
      final res = await api.command('/ip/neighbor/print');
      if (!mounted) return;
      if (!res.ok) {
        setState(() {
          _error = res.error;
          _loading = false;
        });
        return;
      }

      final seen = <String>{};
      final list = <_DishDevice>[];
      int idx = 0;
      for (final row in res.rows) {
        final ip = (row['address'] ?? row['address4'] ?? '').split(',').first.trim();
        final mac = (row['mac-address'] ?? '').trim().toUpperCase();
        final idStr = (row['identity'] ?? '').trim();
        final key = '${mac}_${ip}_$idStr';
        if (key == '__' || seen.contains(key)) continue;
        seen.add(key);

        final board = (row['board'] ?? '').trim();
        final platform = (row['platform'] ?? '').trim();
        final iface = (row['interface'] ?? '').trim();
        final version = (row['version'] ?? '').trim();
        final uptime = (row['uptime'] ?? '').trim();
        final vendor = vendorOfMac(mac);
        final kind = _classifyDish(identity: idStr, board: board, platform: platform, vendor: vendor);

        list.add(_DishDevice(
          id: row['.id'] ?? 'd_${idx++}',
          identity: idStr,
          ip: ip,
          mac: mac,
          iface: iface,
          board: board,
          platform: platform,
          version: version,
          uptime: uptime,
          vendor: vendor,
          kind: kind,
        ));
      }

      // Sort: Mimosa & Sectors first, then LiteBeam/PowerBeam alphabetically
      list.sort((a, b) {
        final pA = a.kind == _DishKind.mimosa ? 0 : (a.kind == _DishKind.sector ? 1 : 2);
        final pB = b.kind == _DishKind.mimosa ? 0 : (b.kind == _DishKind.sector ? 1 : 2);
        if (pA != pB) return pA.compareTo(pB);
        return a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase());
      });

      setState(() {
        _devices = list;
        if (list.isNotEmpty) {
          final prevKey = _selected?.mac;
          _selected = prevKey != null
              ? list.firstWhere((d) => d.mac == prevKey, orElse: () => list.first)
              : list.first;
          _previewKind = _selected!.kind;
        } else {
          _selected = null;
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

  Future<void> _pingDevice(_DishDevice dev, {bool toast = false}) async {
    if (dev.ip.isEmpty || dev.pinging) return;
    setState(() => dev.pinging = true);
    final api = MikroTikClient.instance;
    try {
      var r = await api.command(
        '/ping',
        {'address': dev.ip, 'count': '4', 'interval': '220ms'},
        const Duration(seconds: 9),
      );
      if (!r.ok) {
        r = await api.command('/ping', {'address': dev.ip, 'count': '4'}, const Duration(seconds: 9));
      }
      int sent = 4;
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
      final avg = times.isEmpty ? 0 : (times.reduce((a, b) => a + b) / times.length).round();
      final loss = sent > 0 ? (((sent - recv) / sent) * 100).round().clamp(0, 100) : 100;

      if (!mounted) return;
      setState(() {
        dev.pingMs = recv > 0 ? avg : null;
        dev.pingLoss = loss;
        dev.pinging = false;
      });
      if (toast && mounted) {
        showNovaToast(
          context,
          recv > 0 ? '${dev.displayName}: ${avg}ms (فقدان $loss%)' : '${dev.displayName}: لا استجابة (Timeout)',
          error: recv == 0,
        );
      }
    } catch (_) {
      if (mounted) setState(() => dev.pinging = false);
    }
  }

  Future<void> _batchPingVisible(List<_DishDevice> visible) async {
    if (_batchPinging) {
      setState(() => _batchPinging = false);
      return;
    }
    final targets = visible.where((d) => d.ip.isNotEmpty).take(25).toList();
    if (targets.isEmpty) {
      showNovaToast(context, 'لا توجد قطع بعناوين IP لفحصها', error: true);
      return;
    }
    _hapticImpact();
    setState(() {
      _batchPinging = true;
      _batchDone = 0;
      _batchTotal = targets.length;
    });
    for (final d in targets) {
      if (!mounted || !_batchPinging) break;
      await _pingDevice(d);
      if (mounted) setState(() => _batchDone++);
    }
    if (mounted) {
      setState(() => _batchPinging = false);
      showNovaToast(context, 'اكتمل فحص $_batchDone قطعة بث ✓');
    }
  }

  bool _matchesBrand(_DishDevice d, String brand) {
    if (brand == 'all') return true;
    final all = '${d.vendor} ${d.platform} ${d.board} ${d.identity}'.toLowerCase();
    if (brand == 'ubnt') return all.contains('ubnt') || all.contains('ubiquiti') || all.contains('litebeam') || all.contains('powerbeam') || all.contains('rocket') || all.contains('lbe') || all.contains('m5');
    if (brand == 'mimosa') return all.contains('mimosa') || all.contains('c5c') || all.contains('b5c') || all.contains('a5');
    if (brand == 'mikrotik') return all.contains('mikrotik') || all.contains('routeros') || all.contains('lhg') || all.contains('sxt');
    return !_matchesBrand(d, 'ubnt') && !_matchesBrand(d, 'mimosa') && !_matchesBrand(d, 'mikrotik');
  }

  List<_DishDevice> _filteredDevices() {
    final q = _searchCtrl.text.trim().toLowerCase();
    return _devices.where((d) {
      if (!_matchesBrand(d, _brandFilter)) return false;
      if (_ifaceFilter != 'all' && d.iface != _ifaceFilter) return false;
      if (q.isNotEmpty) {
        final hay = '${d.identity} ${d.ip} ${d.mac} ${d.board} ${d.platform} ${d.vendor} ${d.iface}'.toLowerCase();
        if (!hay.contains(q)) return false;
      }
      return true;
    }).toList();
  }

  void _selectDevice(_DishDevice dev) {
    _hapticTap();
    setState(() {
      _selected = dev;
      _previewKind = dev.kind;
    });
  }

  void _openDeviceCommandSheet(_DishDevice dev) {
    _selectDevice(dev);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _DishCommandSheet(
        device: dev,
        onPing: () => _pingDevice(dev, toast: true),
      ),
    );
  }

  void _reset3DCamera() {
    _hapticTap();
    setState(() {
      _yaw = -0.46;
      _pitch = 0.24;
      _autoOrbit = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final filtered = _filteredDevices();

    // Counts for KPIs & interface filter pills
    int ubntCount = 0;
    int mimosaCount = 0;
    final ifaceCounts = <String, int>{};
    for (final d in _devices) {
      if (_matchesBrand(d, 'ubnt')) ubntCount++;
      if (_matchesBrand(d, 'mimosa')) mimosaCount++;
      if (d.iface.isNotEmpty) ifaceCounts[d.iface] = (ifaceCounts[d.iface] ?? 0) + 1;
    }

    final activeDev = _selected;
    final Color beamColor = activeDev == null
        ? pal.g1
        : (activeDev.pingLoss == 100
            ? pal.err
            : (activeDev.pingMs != null
                ? (activeDev.pingMs! <= 18 ? pal.ok : (activeDev.pingMs! <= 60 ? pal.g1 : pal.warn))
                : pal.g1));

    return Scaffold(
      backgroundColor: pal.bg,
      body: NovaBackdrop(
        child: SafeArea(
          child: Column(
            children: [
              // ===============================================================
              // 1. FROSTED GLASS HEADER
              // ===============================================================
              ClipRect(
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                    decoration: BoxDecoration(
                      color: pal.bg.withAlpha(0xB8),
                      border: Border(bottom: BorderSide(color: pal.g2.withAlpha(0x2E), width: 1)),
                    ),
                    child: Row(
                      children: [
                        _MiniIconBtn(
                          icon: Icons.arrow_back_ios_new_rounded,
                          onTap: () => Navigator.of(context).pop(),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'استوديو الصحون 3D',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: pal.text, fontSize: 17, fontWeight: FontWeight.w700),
                              ),
                              Text(
                                '${_devices.length} قطعة بث مكتشفة • اسحب الصحن للتدوير 360°',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: pal.muted, fontSize: 11),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 6),
                        _MiniIconBtn(
                          icon: _batchPinging ? Icons.stop_rounded : Icons.radar_rounded,
                          accent: _batchPinging,
                          onTap: () => _batchPingVisible(filtered),
                        ),
                        const SizedBox(width: 6),
                        _MiniIconBtn(
                          icon: Icons.refresh_rounded,
                          gold: true,
                          onTap: _loading ? null : _loadDevices,
                        ),
                      ],
                    ),
                  ),
                ),
              ),

              // ===============================================================
              // 2. MAIN SCROLLABLE CONTENT (3D STAGE + FILTERS + VIRTUALIZED LIST)
              // ===============================================================
              Expanded(
                child: RefreshIndicator(
                  color: pal.g1,
                  backgroundColor: pal.cardTop,
                  onRefresh: _loadDevices,
                  child: CustomScrollView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    slivers: [
                      // Error Banner
                      if (_error.isNotEmpty)
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                              decoration: BoxDecoration(color: pal.errBg, borderRadius: BorderRadius.circular(16)),
                              child: Row(
                                children: [
                                  Icon(Icons.warning_amber_rounded, color: pal.err, size: 19),
                                  const SizedBox(width: 8),
                                  Expanded(child: Text(_error, style: TextStyle(color: pal.err, fontSize: 12.5))),
                                  TextButton(
                                    onPressed: _loadDevices,
                                    child: Text('إعادة', style: TextStyle(color: pal.g1, fontWeight: FontWeight.w700)),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),

                      // =======================================================
                      // A. INTERACTIVE 3D PARABOLIC DISH SHOWROOM STAGE
                      // =======================================================
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                          child: NovaProCard(
                            radius: 28,
                            goldTint: true,
                            padding: EdgeInsets.zero,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                // 3D Viewport with full 360° drag orbit
                                SizedBox(
                                  height: 274,
                                  child: Stack(
                                    fit: StackFit.expand,
                                    children: [
                                      // Deep studio spotlight behind the 3D dish
                                      DecoratedBox(
                                        decoration: BoxDecoration(
                                          gradient: RadialGradient(
                                            center: const Alignment(0, -0.15),
                                            radius: 0.92,
                                            colors: [
                                              pal.g2.withAlpha(0x2E),
                                              pal.cardTop.withAlpha(0xAA),
                                              pal.bg,
                                            ],
                                            stops: const [0.0, 0.55, 1.0],
                                          ),
                                        ),
                                      ),

                                      // Interactive 3D Canvas (isolated inside RepaintBoundary for 60fps)
                                      GestureDetector(
                                        behavior: HitTestBehavior.opaque,
                                        onPanStart: (_) {
                                          setState(() {
                                            _userDragging = true;
                                            _autoOrbit = false;
                                          });
                                        },
                                        onPanUpdate: (d) {
                                          setState(() {
                                            _yaw = (_yaw + d.delta.dx * 0.013) % (math.pi * 2);
                                            _pitch = (_pitch - d.delta.dy * 0.010).clamp(-0.95, 0.95);
                                          });
                                        },
                                        onPanEnd: (_) {
                                          setState(() => _userDragging = false);
                                        },
                                        onDoubleTap: _reset3DCamera,
                                        child: RepaintBoundary(
                                          child: AnimatedBuilder(
                                            animation: Listenable.merge([_waveCtrl, _idleCtrl]),
                                            builder: (_, __) {
                                              final liveYaw = _autoOrbit && !_userDragging
                                                  ? _yaw + math.sin(_idleCtrl.value * math.pi * 2) * 0.52
                                                  : _yaw;
                                              final livePitch = _autoOrbit && !_userDragging
                                                  ? _pitch + math.cos(_idleCtrl.value * math.pi * 2) * 0.09
                                                  : _pitch;
                                              return CustomPaint(
                                                painter: _Dish3DPainter(
                                                  kind: _previewKind,
                                                  yaw: liveYaw,
                                                  pitch: livePitch,
                                                  wavePhase: _waveCtrl.value,
                                                  pal: pal,
                                                  beamColor: beamColor,
                                                ),
                                              );
                                            },
                                          ),
                                        ),
                                      ),

                                      // Top-Right Badge: Active Dish Identity & Ping
                                      Positioned(
                                        top: 12,
                                        right: 12,
                                        child: Container(
                                          constraints: const BoxConstraints(maxWidth: 215),
                                          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                                          decoration: BoxDecoration(
                                            color: pal.bg.withAlpha(0xBA),
                                            borderRadius: BorderRadius.circular(14),
                                            border: Border.all(color: pal.g1.withAlpha(0x36), width: 1),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Container(
                                                width: 7.5,
                                                height: 7.5,
                                                decoration: BoxDecoration(
                                                  color: beamColor,
                                                  shape: BoxShape.circle,
                                                  boxShadow: [BoxShadow(color: beamColor.withAlpha(0xAA), blurRadius: 8)],
                                                ),
                                              ),
                                              const SizedBox(width: 7),
                                              Flexible(
                                                child: _LtrNum(
                                                  activeDev?.displayName ?? 'معاينة 3D تفاعلية',
                                                  maxLines: 1,
                                                  overflow: TextOverflow.ellipsis,
                                                  style: TextStyle(color: pal.text, fontSize: 12.5, fontWeight: FontWeight.w700),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),

                                      // Top-Left Controls: Auto-Orbit Toggle & Reset 3D Angle
                                      Positioned(
                                        top: 12,
                                        left: 12,
                                        child: Row(
                                          children: [
                                            _StageChipBtn(
                                              icon: _autoOrbit ? Icons.threesixty_rounded : Icons.pause_rounded,
                                              active: _autoOrbit,
                                              onTap: () {
                                                _hapticTap();
                                                setState(() => _autoOrbit = !_autoOrbit);
                                              },
                                            ),
                                            const SizedBox(width: 6),
                                            _StageChipBtn(
                                              icon: Icons.center_focus_strong_rounded,
                                              active: false,
                                              onTap: _reset3DCamera,
                                            ),
                                          ],
                                        ),
                                      ),

                                      // Bottom-Left Live 3D Angle Telemetry + Hint
                                      Positioned(
                                        bottom: 10,
                                        left: 12,
                                        child: IgnorePointer(
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                                            decoration: BoxDecoration(
                                              color: pal.bg.withAlpha(0xB0),
                                              borderRadius: BorderRadius.circular(99),
                                              border: Border.all(color: pal.g2.withAlpha(0x2A)),
                                            ),
                                            child: _LtrNum(
                                              '3D • ${((_yaw * 180 / math.pi) % 360).round()}° / ${(_pitch * 180 / math.pi).round()}°',
                                              style: TextStyle(color: pal.g1, fontSize: 10, fontWeight: FontWeight.w600),
                                            ),
                                          ),
                                        ),
                                      ),

                                      // Bottom-Right Live Ping / IP pill for selected dish
                                      if (activeDev != null)
                                        Positioned(
                                          bottom: 10,
                                          right: 12,
                                          child: GestureDetector(
                                            onTap: () => _openDeviceCommandSheet(activeDev),
                                            child: Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4.5),
                                              decoration: BoxDecoration(
                                                color: pal.bg.withAlpha(0xC4),
                                                borderRadius: BorderRadius.circular(99),
                                                border: Border.all(color: beamColor.withAlpha(0x66)),
                                              ),
                                              child: Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  _LtrNum(
                                                    activeDev.ip.isNotEmpty ? activeDev.ip : activeDev.mac,
                                                    style: TextStyle(color: pal.text, fontSize: 10.5, fontWeight: FontWeight.w600),
                                                  ),
                                                  if (activeDev.pingMs != null || activeDev.pingLoss == 100) ...[
                                                    const SizedBox(width: 6),
                                                    _LtrNum(
                                                      activeDev.pingLoss == 100 ? 'OFF' : '${activeDev.pingMs}ms',
                                                      style: TextStyle(color: beamColor, fontSize: 10.5, fontWeight: FontWeight.w800),
                                                    ),
                                                  ],
                                                ],
                                              ),
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),

                                // 3D Model Selector Strip + Quick Action Bar for Selected Dish
                                Container(
                                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
                                  decoration: BoxDecoration(
                                    color: pal.cardBot.withAlpha(0xCC),
                                    border: Border(top: BorderSide(color: pal.g1.withAlpha(0x22))),
                                  ),
                                  child: Column(
                                    children: [
                                      // Switch 3D hardware model right on stage
                                      Row(
                                        children: [
                                          _modelPill('لايت بيم', _DishKind.liteBeam, pal),
                                          const SizedBox(width: 6),
                                          _modelPill('بارابوليك', _DishKind.powerBeam, pal),
                                          const SizedBox(width: 6),
                                          _modelPill('ميموزا', _DishKind.mimosa, pal),
                                          const SizedBox(width: 6),
                                          _modelPill('سكتور', _DishKind.sector, pal),
                                        ],
                                      ),
                                      if (activeDev != null) ...[
                                        const SizedBox(height: 10),
                                        Row(
                                          children: [
                                            Expanded(
                                              child: _ActionPill(
                                                label: activeDev.pinging ? 'جارٍ…' : 'فحص بنج',
                                                icon: Icons.network_ping_rounded,
                                                primary: true,
                                                onTap: activeDev.ip.isEmpty ? null : () => _pingDevice(activeDev, toast: true),
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Expanded(
                                              child: _ActionPill(
                                                label: 'فتح الصحن',
                                                icon: Icons.open_in_browser_rounded,
                                                onTap: activeDev.ip.isEmpty ? null : () => openExternalUrl('http://${activeDev.ip}'),
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Expanded(
                                              child: _ActionPill(
                                                label: 'التفاصيل',
                                                icon: Icons.tune_rounded,
                                                onTap: () => _openDeviceCommandSheet(activeDev),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),

                      // =======================================================
                      // B. COMPACT KPI TELEMETRY STRIP
                      // =======================================================
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                          child: Row(
                            children: [
                              _kpiTile('الكل', '${_devices.length}', pal.g1, pal),
                              const SizedBox(width: 8),
                              _kpiTile('Ubiquiti', '$ubntCount', pal.sky, pal),
                              const SizedBox(width: 8),
                              _kpiTile('Mimosa', '$mimosaCount', pal.ok, pal),
                              const SizedBox(width: 8),
                              _kpiTile('المنافذ', '${ifaceCounts.length}', pal.warn, pal),
                            ],
                          ),
                        ),
                      ),

                      // Batch ping progress bar when running
                      if (_batchPinging)
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                            child: NovaProCard(
                              radius: 16,
                              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Row(
                                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                    children: [
                                      Text('جارٍ فحص استجابة الصحون…', style: TextStyle(color: pal.g1, fontSize: 12, fontWeight: FontWeight.w600)),
                                      _LtrNum('$_batchDone / $_batchTotal', style: TextStyle(color: pal.text, fontSize: 12, fontWeight: FontWeight.w700)),
                                    ],
                                  ),
                                  const SizedBox(height: 6),
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(99),
                                    child: LinearProgressIndicator(
                                      value: _batchTotal > 0 ? (_batchDone / _batchTotal).clamp(0.0, 1.0) : null,
                                      minHeight: 5,
                                      backgroundColor: const Color(0x18FFFFFF),
                                      color: pal.g1,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),

                      // =======================================================
                      // C. SEARCH + BRAND & INTERFACE FILTER CHIPS
                      // =======================================================
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              TextField(
                                controller: _searchCtrl,
                                onChanged: (_) => setState(() {}),
                                style: TextStyle(color: pal.text, fontSize: 13.5),
                                decoration: InputDecoration(
                                  hintText: 'ابحث باسم الصحن، IP، MAC، أو الموديل…',
                                  prefixIcon: Icon(Icons.search_rounded, color: pal.g2),
                                  suffixIcon: _searchCtrl.text.isNotEmpty
                                      ? IconButton(
                                          icon: Icon(Icons.close_rounded, color: pal.muted, size: 18),
                                          onPressed: () {
                                            _searchCtrl.clear();
                                            setState(() {});
                                          },
                                        )
                                      : null,
                                ),
                              ),
                              const SizedBox(height: 9),
                              SizedBox(
                                height: 32,
                                child: ListView(
                                  scrollDirection: Axis.horizontal,
                                  children: [
                                    _filterChip('الكل', _brandFilter == 'all', () => setState(() => _brandFilter = 'all'), pal),
                                    _filterChip('Ubiquiti / لايت بيم', _brandFilter == 'ubnt', () => setState(() => _brandFilter = 'ubnt'), pal),
                                    _filterChip('Mimosa', _brandFilter == 'mimosa', () => setState(() => _brandFilter = 'mimosa'), pal),
                                    _filterChip('MikroTik', _brandFilter == 'mikrotik', () => setState(() => _brandFilter = 'mikrotik'), pal),
                                    _filterChip('أخرى', _brandFilter == 'other', () => setState(() => _brandFilter = 'other'), pal),
                                  ],
                                ),
                              ),
                              if (ifaceCounts.length > 1) ...[
                                const SizedBox(height: 7),
                                SizedBox(
                                  height: 30,
                                  child: ListView(
                                    scrollDirection: Axis.horizontal,
                                    children: [
                                      _filterChip('كل المنافذ', _ifaceFilter == 'all', () => setState(() => _ifaceFilter = 'all'), pal, subtle: true),
                                      ...ifaceCounts.entries.map(
                                        (e) => _filterChip('${e.key} (${e.value})', _ifaceFilter == e.key, () => setState(() => _ifaceFilter = e.key), pal, subtle: true),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),

                      // =======================================================
                      // D. VIRTUALIZED 3D DISH CARDS LIST
                      // =======================================================
                      if (_loading)
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 42),
                            child: Center(child: CircularProgressIndicator(color: pal.g1)),
                          ),
                        )
                      else if (filtered.isEmpty)
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 38, horizontal: 20),
                            child: Center(
                              child: Text(
                                _devices.isEmpty
                                    ? 'لم يكتشف الراوتر قطع بث عبر Neighbor حالياً\nجرّب تدوير الصحن 3D بالأعلى للمعاينة'
                                    : 'لا توجد قطع مطابقة لخيارات البحث الحالية',
                                textAlign: TextAlign.center,
                                style: TextStyle(color: pal.muted, fontSize: 13, height: 1.5),
                              ),
                            ),
                          ),
                        )
                      else
                        SliverPadding(
                          padding: const EdgeInsets.fromLTRB(16, 2, 16, 36),
                          sliver: SliverList.builder(
                            itemCount: filtered.length,
                            itemBuilder: (context, index) {
                              final dev = filtered[index];
                              final isSel = _selected?.id == dev.id && _selected?.mac == dev.mac;
                              return _DishCardItem(
                                device: dev,
                                selected: isSel,
                                onSelect: () => _selectDevice(dev),
                                onOpenSheet: () => _openDeviceCommandSheet(dev),
                                onPing: () => _pingDevice(dev, toast: true),
                              );
                            },
                          ),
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

  Widget _modelPill(String label, _DishKind kind, NovaPalette pal) {
    final on = _previewKind == kind;
    return Expanded(
      child: InkWell(
        onTap: () {
          _hapticTap();
          setState(() => _previewKind = kind);
        },
        borderRadius: BorderRadius.circular(11),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(vertical: 7),
          decoration: BoxDecoration(
            gradient: on ? pal.gold : null,
            color: on ? null : pal.pill,
            borderRadius: BorderRadius.circular(11),
            border: on ? null : Border.all(color: pal.g1.withAlpha(0x24)),
          ),
          child: Center(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: on ? pal.gDark : pal.muted, fontSize: 11, fontWeight: FontWeight.w700),
            ),
          ),
        ),
      ),
    );
  }

  Widget _kpiTile(String label, String val, Color col, NovaPalette pal) {
    return Expanded(
      child: NovaProCard(
        radius: 18,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
        child: Column(
          children: [
            _LtrNum(val, style: TextStyle(color: col, fontSize: 17.5, fontWeight: FontWeight.w700, height: 1.1)),
            const SizedBox(height: 3),
            Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.muted, fontSize: 10.5, fontWeight: FontWeight.w500)),
          ],
        ),
      ),
    );
  }

  Widget _filterChip(String label, bool active, VoidCallback onTap, NovaPalette pal, {bool subtle = false}) {
    return Padding(
      padding: const EdgeInsets.only(left: 7),
      child: InkWell(
        onTap: () {
          _hapticTap();
          onTap();
        },
        borderRadius: BorderRadius.circular(99),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            gradient: active ? pal.gold : null,
            color: active ? null : (subtle ? pal.input : pal.pill),
            borderRadius: BorderRadius.circular(99),
            border: active ? null : Border.all(color: pal.g1.withAlpha(subtle ? 0x1E : 0x2A)),
          ),
          child: Center(
            child: Text(
              label,
              style: TextStyle(
                color: active ? pal.gDark : pal.muted,
                fontSize: subtle ? 11 : 11.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/* ============================================================================
 * 3D PARABOLIC DISH ENGINE — TRUE 3D PROJECTION, NORMAL SHADING & PAINTER'S SORT
 * ==========================================================================*/

class _V3 {
  final double x, y, z;
  const _V3(this.x, this.y, this.z);

  _V3 operator +(_V3 o) => _V3(x + o.x, y + o.y, z + o.z);
  _V3 operator -(_V3 o) => _V3(x - o.x, y - o.y, z - o.z);
  _V3 operator *(double s) => _V3(x * s, y * s, z * s);

  double dot(_V3 o) => x * o.x + y * o.y + z * o.z;

  _V3 cross(_V3 o) => _V3(
        y * o.z - z * o.y,
        z * o.x - x * o.z,
        x * o.y - y * o.x,
      );

  _V3 norm() {
    final len = math.sqrt(x * x + y * y + z * z);
    if (len < 1e-9) return const _V3(0, 0, 1);
    return _V3(x / len, y / len, z / len);
  }

  /// Rotate around Y (yaw) then X (pitch)
  _V3 rot(double yaw, double pitch) {
    final cy = math.cos(yaw);
    final sy = math.sin(yaw);
    final x1 = x * cy + z * sy;
    final z1 = -x * sy + z * cy;
    final cx = math.cos(pitch);
    final sx = math.sin(pitch);
    final y2 = y * cx - z1 * sx;
    final z2 = y * sx + z1 * cx;
    return _V3(x1, y2, z2);
  }
}

class _DrawCmd {
  final double depth;
  final void Function(Canvas canvas) draw;
  const _DrawCmd(this.depth, this.draw);
}

class _Dish3DPainter extends CustomPainter {
  final _DishKind kind;
  final double yaw;
  final double pitch;
  final double wavePhase;
  final NovaPalette pal;
  final Color beamColor;
  final bool mini;

  _Dish3DPainter({
    required this.kind,
    required this.yaw,
    required this.pitch,
    required this.wavePhase,
    required this.pal,
    required this.beamColor,
    this.mini = false,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width * 0.5;
    final cy = size.height * (mini ? 0.50 : 0.49);
    final scale = math.min(size.width, size.height) * (mini ? 0.38 : 0.34);
    const camZ = 4.6;

    Offset proj(_V3 p) {
      final f = camZ / (camZ - p.z).clamp(1.2, 12.0);
      return Offset(cx + p.x * scale * f, cy - p.y * scale * f);
    }

    double perspScale(_V3 p) => camZ / (camZ - p.z).clamp(1.2, 12.0);

    // Directional studio key light & rim light (in camera space)
    final keyLight = const _V3(-0.55, 0.72, 0.85).norm();
    final rimLight = const _V3(0.75, -0.25, 0.45).norm();

    // 1. Holographic 3D Radar Pedestal & Soft Cast Shadow beneath the dish (full stage only)
    if (!mini) {
      _paintPedestal(canvas, size, cx, cy, scale, proj);
    }

    final cmds = <_DrawCmd>[];

    void addQuad(
      _V3 p0,
      _V3 p1,
      _V3 p2,
      _V3 p3, {
      required Color frontBase,
      required Color backBase,
      Color? strokeCol,
      double strokeWidth = 0.45,
      bool doubleSided = true,
      double specStrength = 0.55,
    }) {
      final v0 = p0.rot(yaw, pitch);
      final v1 = p1.rot(yaw, pitch);
      final v2 = p2.rot(yaw, pitch);
      final v3 = p3.rot(yaw, pitch);

      final n = (v1 - v0).cross(v2 - v0).norm();
      final facingFront = n.z >= 0;
      if (!doubleSided && !facingFront) return;

      final sn = facingFront ? n : _V3(-n.x, -n.y, -n.z);
      final base = facingFront ? frontBase : backBase;

      final diff = sn.dot(keyLight).clamp(0.0, 1.0);
      final rim = sn.dot(rimLight).clamp(0.0, 1.0);
      // Blinn-Phong half-vector specular highlight
      final halfV = (keyLight + const _V3(0, 0, 1)).norm();
      final spec = math.pow(sn.dot(halfV).clamp(0.0, 1.0), 18.0).toDouble() * specStrength;

      // Ambient + diffuse + subtle theme rim + crisp white specular
      Color col = Color.lerp(Colors.black, base, (0.28 + diff * 0.72).clamp(0.0, 1.0))!;
      col = Color.lerp(col, pal.g1, (rim * (facingFront ? 0.28 : 0.16)).clamp(0.0, 0.4))!;
      if (facingFront && spec > 0.02) {
        col = Color.lerp(col, Colors.white, spec.clamp(0.0, 0.75))!;
      }

      final avgZ = (v0.z + v1.z + v2.z + v3.z) * 0.25;
      final o0 = proj(v0);
      final o1 = proj(v1);
      final o2 = proj(v2);
      final o3 = proj(v3);

      cmds.add(_DrawCmd(avgZ, (c) {
        final path = Path()
          ..moveTo(o0.dx, o0.dy)
          ..lineTo(o1.dx, o1.dy)
          ..lineTo(o2.dx, o2.dy)
          ..lineTo(o3.dx, o3.dy)
          ..close();
        c.drawPath(path, Paint()..color = col..style = PaintingStyle.fill);
        if (strokeCol != null) {
          c.drawPath(
            path,
            Paint()
              ..color = strokeCol
              ..style = PaintingStyle.stroke
              ..strokeWidth = strokeWidth,
          );
        }
      }));
    }

    void addTube(_V3 a, _V3 b, double radiusPx, Color col, {Color? highlight}) {
      final va = a.rot(yaw, pitch);
      final vb = b.rot(yaw, pitch);
      final avgZ = (va.z + vb.z) * 0.5;
      final oa = proj(va);
      final ob = proj(vb);
      final w = radiusPx * perspScale(_V3(0, 0, avgZ));
      cmds.add(_DrawCmd(avgZ, (c) {
        c.drawLine(
          oa,
          ob,
          Paint()
            ..color = col
            ..strokeWidth = w
            ..strokeCap = StrokeCap.round,
        );
        if (highlight != null && w >= 2.2) {
          c.drawLine(
            oa,
            ob,
            Paint()
              ..color = highlight
              ..strokeWidth = w * 0.34
              ..strokeCap = StrokeCap.round,
          );
        }
      }));
    }

    void addSphere(_V3 center, double radiusPx, Color col, {Color? glow}) {
      final v = center.rot(yaw, pitch);
      final o = proj(v);
      final r = radiusPx * perspScale(v);
      cmds.add(_DrawCmd(v.z, (c) {
        if (glow != null) {
          c.drawCircle(
            o,
            r * 2.2,
            Paint()
              ..shader = RadialGradient(colors: [glow, glow.withAlpha(0)]).createShader(Rect.fromCircle(center: o, radius: r * 2.2)),
          );
        }
        c.drawCircle(
          o,
          r,
          Paint()
            ..shader = RadialGradient(
              center: const Alignment(-0.35, -0.35),
              colors: [Color.lerp(col, Colors.white, 0.55)!, col, Color.lerp(col, Colors.black, 0.55)!],
            ).createShader(Rect.fromCircle(center: o, radius: r)),
        );
      }));
    }

    // -------------------------------------------------------------------------
    // BUILD 3D HARDWARE GEOMETRY ACCORDING TO MODEL KIND
    // -------------------------------------------------------------------------
    final dishFrontSilver = Color.lerp(const Color(0xFFE7EEF6), pal.g1, 0.20)!;
    final dishBackDark = Color.lerp(const Color(0xFF202532), pal.cardTop, 0.45)!;
    final titanium = const Color(0xFF4A5366);
    final mastMetal = const Color(0xFF394152);

    if (kind == _DishKind.sector) {
      // === 3D TOWER SECTOR ANTENNA ===
      // Cylindrical tower mast behind the sector
      addTube(const _V3(0, -1.32, -0.52), const _V3(0, 1.25, -0.52), mini ? 4.2 : 11.5, mastMetal, highlight: const Color(0x66FFFFFF));
      // Top & bottom tilt mounting brackets
      addTube(const _V3(0, 0.62, -0.52), const _V3(0, 0.62, -0.14), mini ? 2.4 : 6.0, titanium, highlight: pal.g2.withAlpha(0x88));
      addTube(const _V3(0, -0.58, -0.52), const _V3(0, -0.58, -0.14), mini ? 2.4 : 6.0, titanium, highlight: pal.g2.withAlpha(0x88));
      // Radio unit box mounted on back
      _addBox(addQuad, const _V3(0, -0.05, -0.26), 0.24, 0.34, 0.14, pal.g3, dishBackDark);

      // Tall beveled 3D Sector radome panel
      const hw = 0.34;
      const hh = 1.02;
      const hd = 0.12;
      _addBox(addQuad, const _V3(0, 0, 0), hw, hh, hd, dishFrontSilver, dishBackDark, accent: pal.g2);

      // Glowing phased-array LED status strip on front face
      addTube(const _V3(0, -0.70, hd + 0.02), const _V3(0, 0.70, hd + 0.02), mini ? 2.0 : 4.2, beamColor.withAlpha(0xCC), highlight: Colors.white);

      // Expanding 3D horizontal sector RF wave arcs
      if (!mini) {
        _addSectorWaves(cmds, proj, perspScale, beamColor);
      }
    } else {
      // === 3D PARABOLIC DISHES (PowerBeam / Mimosa / LiteBeam) ===
      final isGrid = kind == _DishKind.liteBeam;
      final isMimosa = kind == _DishKind.mimosa;

      // Rear mounting mast + bracket hub (automatically hidden behind dish when viewed from front!)
      addTube(const _V3(0, -1.28, -0.68), const _V3(0, 0.75, -0.68), mini ? 3.8 : 10.5, mastMetal, highlight: const Color(0x55FFFFFF));
      addTube(const _V3(0, 0, -0.68), const _V3(0, 0, -0.24), mini ? 3.5 : 11.0, titanium, highlight: pal.g2.withAlpha(0x70));
      // Rear hub housing cylinder/box
      _addBox(addQuad, const _V3(0, 0, -0.28), 0.24, 0.24, 0.14, dishBackDark, dishBackDark, accent: pal.g3);

      // Paraboloid surface parameters: z(r) = depth * (r/R)^2 - offsetZ
      final radX = isGrid ? 1.18 : 1.04;
      final radY = isGrid ? 0.86 : 1.04;
      final bowlDepth = isMimosa ? 0.46 : (isGrid ? 0.34 : 0.40);
      const zShift = -0.18;

      _V3 dishPt(double u, double angle) {
        final x = u * radX * math.cos(angle);
        final y = u * radY * math.sin(angle);
        final z = bowlDepth * u * u + zShift;
        return _V3(x, y, z);
      }

      if (isGrid) {
        // --- LITEBEAM M5 3D CURVED SLATTED GRID REFLECTOR ---
        final cols = mini ? 10 : 18;
        final rings = mini ? 4 : 7;

        // Translucent parabolic backing sheen so depth is immediately readable
        for (int ri = 0; ri < rings; ri++) {
          final u0 = ri / rings;
          final u1 = (ri + 1) / rings;
          for (int si = 0; si < cols; si++) {
            final a0 = (si / cols) * math.pi * 2;
            final a1 = ((si + 1) / cols) * math.pi * 2;
            // Ribbed openings: alternate solid titanium slats & airy gaps
            if ((si % 2 == 0) || ri == 0 || ri == rings - 1) {
              addQuad(
                dishPt(u0, a0),
                dishPt(u1, a0),
                dishPt(u1, a1),
                dishPt(u0, a1),
                frontBase: ri == rings - 1 ? pal.g2 : dishFrontSilver,
                backBase: dishBackDark,
                strokeCol: pal.g1.withAlpha(0x40),
                strokeWidth: mini ? 0.5 : 0.8,
                specStrength: 0.72,
              );
            }
          }
        }
        // Horizontal parabolic grid ribs across the curved face
        final hCount = mini ? 4 : 7;
        for (int h = -hCount; h <= hCount; h++) {
          final yf = h / (hCount + 0.5);
          final maxX = math.sqrt((1.0 - yf * yf).clamp(0.0, 1.0));
          if (maxX < 0.15) continue;
          const segs = 8;
          for (int s = 0; s < segs; s++) {
            final xf0 = -maxX + (2 * maxX * s / segs);
            final xf1 = -maxX + (2 * maxX * (s + 1) / segs);
            final u0Sq = xf0 * xf0 + yf * yf;
            final u1Sq = xf1 * xf1 + yf * yf;
            addTube(
              _V3(xf0 * radX, yf * radY, bowlDepth * u0Sq + zShift),
              _V3(xf1 * radX, yf * radY, bowlDepth * u1Sq + zShift),
              mini ? 1.0 : 1.7,
              dishFrontSilver.withAlpha(0xD5),
            );
          }
        }
        // Single iconic LiteBeam central boom arm + glowing LNB horn
        final hornPos = const _V3(0, 0, 0.82);
        addTube(const _V3(0, 0, zShift), hornPos, mini ? 2.6 : 6.2, const Color(0xFFD6DFEB), highlight: Colors.white);
        _addFeedHorn(addTube, addSphere, hornPos, pal, beamColor, mini);
      } else {
        // --- POWERBEAM / MIMOSA SOLID 3D PARABOLIC BOWL ---
        final rings = mini ? 4 : 8;
        final sectors = mini ? 14 : 28;

        for (int ri = 0; ri < rings; ri++) {
          final u0 = ri / rings;
          final u1 = (ri + 1) / rings;
          for (int si = 0; si < sectors; si++) {
            final a0 = (si / sectors) * math.pi * 2;
            final a1 = ((si + 1) / sectors) * math.pi * 2;
            // Inner center bullseye accent + outer metallic gold/theme rim ring
            final isCenter = ri == 0;
            final isRim = ri == rings - 1;
            final fBase = isCenter
                ? pal.g2
                : (isRim ? Color.lerp(dishFrontSilver, pal.g1, 0.55)! : dishFrontSilver);
            addQuad(
              dishPt(u0, a0),
              dishPt(u1, a0),
              dishPt(u1, a1),
              dishPt(u0, a1),
              frontBase: fBase,
              backBase: dishBackDark,
              strokeCol: mini ? null : (isRim ? pal.g1.withAlpha(0x55) : Colors.white.withAlpha(0x0D)),
              strokeWidth: 0.45,
              specStrength: 0.78,
            );
          }
        }

        // Mimosa C5c signature 3D extruded cylindrical RF-shield shroud collar!
        if (isMimosa) {
          final shroudZ0 = bowlDepth + zShift;
          final shroudZ1 = shroudZ0 + 0.24;
          for (int si = 0; si < sectors; si++) {
            final a0 = (si / sectors) * math.pi * 2;
            final a1 = ((si + 1) / sectors) * math.pi * 2;
            final x0 = radX * math.cos(a0);
            final y0 = radY * math.sin(a0);
            final x1 = radX * math.cos(a1);
            final y1 = radY * math.sin(a1);
            addQuad(
              _V3(x0, y0, shroudZ0),
              _V3(x0, y0, shroudZ1),
              _V3(x1, y1, shroudZ1),
              _V3(x1, y1, shroudZ0),
              frontBase: pal.g2,
              backBase: Color.lerp(pal.cardTop, pal.g3, 0.35)!,
              strokeCol: pal.g1.withAlpha(0x50),
              strokeWidth: 0.5,
              specStrength: 0.65,
            );
          }
        }

        // 3D Tripod feed-horn struts anchored to dish at 120° intervals
        final hornPos = _V3(0, 0, isMimosa ? 0.90 : 0.84);
        for (int k = 0; k < 3; k++) {
          final ang = (k * 2 * math.pi / 3) + math.pi / 6;
          final anchor = dishPt(0.76, ang);
          addTube(anchor, hornPos, mini ? 1.4 : 3.2, titanium, highlight: pal.g1.withAlpha(0x88));
        }
        // Central waveguide shaft + glowing RF LNB head
        addTube(const _V3(0, 0, zShift), hornPos, mini ? 2.2 : 5.2, const Color(0xFF6B7487), highlight: pal.g1.withAlpha(0x99));
        _addFeedHorn(addTube, addSphere, hornPos, pal, beamColor, mini);
      }

      // 3D Expanding RF Beam Rings radiating along the dish normal (+Z)
      if (!mini) {
        _addParabolicWaves(cmds, proj, perspScale, beamColor, isMimosa ? 0.94 : 0.88);
      }
    }

    // -------------------------------------------------------------------------
    // PAINTER'S ALGORITHM: Sort back-to-front by Z depth and paint!
    // -------------------------------------------------------------------------
    cmds.sort((a, b) => a.depth.compareTo(b.depth));
    for (final cmd in cmds) {
      cmd.draw(canvas);
    }
  }

  void _addBox(
    void Function(_V3, _V3, _V3, _V3, {required Color frontBase, required Color backBase, Color? strokeCol, double strokeWidth, bool doubleSided, double specStrength}) addQuad,
    _V3 c,
    double hw,
    double hh,
    double hd,
    Color frontCol,
    Color sideCol, {
    Color? accent,
  }) {
    final f0 = _V3(c.x - hw, c.y - hh, c.z + hd);
    final f1 = _V3(c.x + hw, c.y - hh, c.z + hd);
    final f2 = _V3(c.x + hw, c.y + hh, c.z + hd);
    final f3 = _V3(c.x - hw, c.y + hh, c.z + hd);

    final b0 = _V3(c.x - hw, c.y - hh, c.z - hd);
    final b1 = _V3(c.x + hw, c.y - hh, c.z - hd);
    final b2 = _V3(c.x + hw, c.y + hh, c.z - hd);
    final b3 = _V3(c.x - hw, c.y + hh, c.z - hd);

    final st = accent?.withAlpha(0x55);
    // Front & Back
    addQuad(f0, f1, f2, f3, frontBase: frontCol, backBase: frontCol, strokeCol: st, doubleSided: false, specStrength: 0.72);
    addQuad(b1, b0, b3, b2, frontBase: sideCol, backBase: sideCol, strokeCol: st, doubleSided: false, specStrength: 0.35);
    // Right & Left
    addQuad(f1, b1, b2, f2, frontBase: sideCol, backBase: sideCol, strokeCol: st, doubleSided: false, specStrength: 0.45);
    addQuad(b0, f0, f3, b3, frontBase: sideCol, backBase: sideCol, strokeCol: st, doubleSided: false, specStrength: 0.45);
    // Top & Bottom
    addQuad(f3, f2, b2, b3, frontBase: accent ?? sideCol, backBase: sideCol, strokeCol: st, doubleSided: false, specStrength: 0.55);
    addQuad(b0, b1, f1, f0, frontBase: sideCol, backBase: sideCol, strokeCol: st, doubleSided: false, specStrength: 0.30);
  }

  void _addFeedHorn(
    void Function(_V3, _V3, double, Color, {Color? highlight}) addTube,
    void Function(_V3, double, Color, {Color? glow}) addSphere,
    _V3 hornPos,
    NovaPalette pal,
    Color beamColor,
    bool mini,
  ) {
    final tip = _V3(hornPos.x, hornPos.y, hornPos.z + 0.14);
    addTube(_V3(hornPos.x, hornPos.y, hornPos.z - 0.10), tip, mini ? 4.2 : 11.0, pal.g2, highlight: pal.g0);
    addSphere(tip, mini ? 2.6 : 6.2, beamColor, glow: beamColor.withAlpha(0x88));
  }

  void _addParabolicWaves(
    List<_DrawCmd> cmds,
    Offset Function(_V3) proj,
    double Function(_V3) perspScale,
    Color beamColor,
    double startZ,
  ) {
    const ringCount = 3;
    for (int i = 0; i < ringCount; i++) {
      final t = (wavePhase + i / ringCount) % 1.0;
      final z = startZ + t * 1.15;
      final rad = 0.10 + t * 0.58;
      final alpha = ((1.0 - t) * (1.0 - t) * 210).round().clamp(0, 255);
      final pts = <Offset>[];
      double sumZ = 0;
      const segs = 24;
      for (int s = 0; s <= segs; s++) {
        final a = (s / segs) * math.pi * 2;
        final v = _V3(rad * math.cos(a), rad * math.sin(a), z).rot(yaw, pitch);
        sumZ += v.z;
        pts.add(proj(v));
      }
      final avgZ = sumZ / (segs + 1);
      final sw = (2.4 - t * 1.4) * perspScale(_V3(0, 0, avgZ));
      cmds.add(_DrawCmd(avgZ, (c) {
        final path = Path()..moveTo(pts.first.dx, pts.first.dy);
        for (int s = 1; s < pts.length; s++) {
          path.lineTo(pts[s].dx, pts[s].dy);
        }
        c.drawPath(
          path,
          Paint()
            ..color = beamColor.withAlpha(alpha)
            ..style = PaintingStyle.stroke
            ..strokeWidth = sw.clamp(0.7, 3.2),
        );
      }));
    }
  }

  void _addSectorWaves(
    List<_DrawCmd> cmds,
    Offset Function(_V3) proj,
    double Function(_V3) perspScale,
    Color beamColor,
  ) {
    const waveCount = 3;
    for (int i = 0; i < waveCount; i++) {
      final t = (wavePhase + i / waveCount) % 1.0;
      final dist = 0.25 + t * 1.15;
      final alpha = ((1.0 - t) * (1.0 - t) * 210).round().clamp(0, 255);
      for (final yOff in const [-0.45, 0.0, 0.45]) {
        final pts = <Offset>[];
        double sumZ = 0;
        const segs = 14;
        for (int s = 0; s <= segs; s++) {
          final a = -0.68 + (1.36 * s / segs);
          final v = _V3(dist * math.sin(a), yOff, dist * math.cos(a)).rot(yaw, pitch);
          sumZ += v.z;
          pts.add(proj(v));
        }
        final avgZ = sumZ / (segs + 1);
        final sw = (2.2 - t * 1.2) * perspScale(_V3(0, 0, avgZ));
        cmds.add(_DrawCmd(avgZ, (c) {
          final path = Path()..moveTo(pts.first.dx, pts.first.dy);
          for (int s = 1; s < pts.length; s++) {
            path.lineTo(pts[s].dx, pts[s].dy);
          }
          c.drawPath(
            path,
            Paint()
              ..color = beamColor.withAlpha(alpha)
              ..style = PaintingStyle.stroke
              ..strokeWidth = sw.clamp(0.7, 3.0)
              ..strokeCap = StrokeCap.round,
          );
        }));
      }
    }
  }

  void _paintPedestal(
    Canvas canvas,
    Size size,
    double cx,
    double cy,
    double scale,
    Offset Function(_V3) proj,
  ) {
    const groundY = -1.30;
    // Soft ambient shadow ellipse on the pedestal
    final centerPt = _V3(0, groundY, -0.15).rot(yaw, pitch);
    final shadowCenter = proj(centerPt);
    final shadowRect = Rect.fromCenter(
      center: Offset(cx, shadowCenter.dy.clamp(size.height * 0.70, size.height * 0.90)),
      width: scale * 2.15,
      height: scale * 0.44,
    );
    canvas.drawOval(
      shadowRect,
      Paint()
        ..shader = RadialGradient(
          colors: [const Color(0x99000000), const Color(0x00000000)],
        ).createShader(shadowRect),
    );

    // 3D perspective radar rings with compass ticks rotating with yaw!
    for (final r in const [0.75, 1.25]) {
      final path = Path();
      const segs = 36;
      for (int s = 0; s <= segs; s++) {
        final a = (s / segs) * math.pi * 2;
        final o = proj(_V3(r * math.cos(a), groundY, r * math.sin(a)).rot(yaw, pitch.clamp(0.18, 0.7)));
        if (s == 0) {
          path.moveTo(o.dx, o.dy);
        } else {
          path.lineTo(o.dx, o.dy);
        }
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = pal.g2.withAlpha(r > 1.0 ? 0x38 : 0x24)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.0,
      );
    }

    // 12 radial degree ticks on the outer 3D turntable ring
    final tickPaint = Paint()
      ..color = pal.g1.withAlpha(0x45)
      ..strokeWidth = 1.0;
    for (int t = 0; t < 12; t++) {
      final a = (t / 12) * math.pi * 2;
      final p0 = proj(_V3(1.16 * math.cos(a), groundY, 1.16 * math.sin(a)).rot(yaw, pitch.clamp(0.18, 0.7)));
      final p1 = proj(_V3(1.30 * math.cos(a), groundY, 1.30 * math.sin(a)).rot(yaw, pitch.clamp(0.18, 0.7)));
      canvas.drawLine(p0, p1, tickPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _Dish3DPainter old) {
    return old.kind != kind ||
        old.yaw != yaw ||
        old.pitch != pitch ||
        old.wavePhase != wavePhase ||
        old.pal.id != pal.id ||
        old.beamColor != beamColor ||
        old.mini != mini;
  }
}

/* ============================================================================
 * 3D DEVICE LIST CARD & DEEP COMMAND SHEET
 * ==========================================================================*/

class _DishCardItem extends StatelessWidget {
  final _DishDevice device;
  final bool selected;
  final VoidCallback onSelect;
  final VoidCallback onOpenSheet;
  final VoidCallback onPing;

  const _DishCardItem({
    required this.device,
    required this.selected,
    required this.onSelect,
    required this.onOpenSheet,
    required this.onPing,
  });

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final Color statusCol = device.pingLoss == 100
        ? pal.err
        : (device.pingMs != null
            ? (device.pingMs! <= 18 ? pal.ok : (device.pingMs! <= 60 ? pal.g1 : pal.warn))
            : (device.kind == _DishKind.mimosa ? pal.ok : (device.kind == _DishKind.sector ? pal.sky : pal.g2)));

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: NovaProCard(
        radius: 22,
        goldTint: selected,
        accentStripe: statusCol,
        padding: const EdgeInsets.fromLTRB(11, 11, 12, 11),
        onTap: onSelect,
        child: Row(
          children: [
            // Mini 3D Rendered Dish Badge matching this device's exact hardware!
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  colors: [statusCol.withAlpha(0x28), pal.bg],
                ),
                borderRadius: BorderRadius.circular(17),
                border: Border.all(color: selected ? pal.g1.withAlpha(0x88) : pal.g1.withAlpha(0x24)),
              ),
              child: CustomPaint(
                painter: _Dish3DPainter(
                  kind: device.kind,
                  yaw: -0.52,
                  pitch: 0.28,
                  wavePhase: 0.2,
                  pal: pal,
                  beamColor: statusCol,
                  mini: true,
                ),
              ),
            ),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: _LtrNum(
                          device.displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: pal.text, fontSize: 14, fontWeight: FontWeight.w700),
                        ),
                      ),
                      if (device.iface.isNotEmpty) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(color: pal.warnBg, borderRadius: BorderRadius.circular(99)),
                          child: _LtrNum(device.iface, style: TextStyle(color: pal.warn, fontSize: 10, fontWeight: FontWeight.w700)),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 3),
                  _LtrNum(
                    '${device.ip.isNotEmpty ? device.ip : '—'} • ${device.board.isNotEmpty ? device.board : device.vendor}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: pal.muted, fontSize: 11.5),
                  ),
                  const SizedBox(height: 5),
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(color: statusCol.withAlpha(0x24), borderRadius: BorderRadius.circular(99)),
                        child: Text(
                          device.kindLabelAr,
                          style: TextStyle(color: statusCol, fontSize: 10, fontWeight: FontWeight.w700),
                        ),
                      ),
                      const SizedBox(width: 6),
                      GestureDetector(
                        onTap: device.ip.isEmpty ? null : onPing,
                        child: device.pinging
                            ? SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 1.8, color: pal.g1))
                            : device.pingLoss == 100
                                ? Text('لا رد • أعد', style: TextStyle(color: pal.err, fontSize: 10.5, fontWeight: FontWeight.w700))
                                : device.pingMs != null
                                    ? _LtrNum('${device.pingMs}ms', style: TextStyle(color: statusCol, fontSize: 11, fontWeight: FontWeight.w800))
                                    : Text('فحص بنج', style: TextStyle(color: pal.muted, fontSize: 10, fontWeight: FontWeight.w600)),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (device.ip.isNotEmpty)
                  _CircleTool(
                    icon: Icons.open_in_browser_rounded,
                    color: pal.g1,
                    onTap: () => openExternalUrl('http://${device.ip}'),
                  ),
                const SizedBox(height: 6),
                _CircleTool(
                  icon: Icons.more_horiz_rounded,
                  color: pal.muted,
                  onTap: onOpenSheet,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _DishCommandSheet extends StatelessWidget {
  final _DishDevice device;
  final VoidCallback onPing;

  const _DishCommandSheet({required this.device, required this.onPing});

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final infoSummary = [
      'الاسم: ${device.displayName}',
      if (device.ip.isNotEmpty) 'IP: ${device.ip}',
      if (device.mac.isNotEmpty) 'MAC: ${device.mac}',
      if (device.board.isNotEmpty) 'الموديل: ${device.board}',
      if (device.iface.isNotEmpty) 'المنفذ: ${device.iface}',
      if (device.version.isNotEmpty) 'النظام: ${device.version}',
    ].join('\n');

    return Container(
      padding: EdgeInsets.fromLTRB(18, 12, 18, 22 + MediaQuery.paddingOf(context).bottom),
      decoration: BoxDecoration(
        gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [pal.cardTop, pal.cardBot]),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        border: Border(top: BorderSide(color: pal.g1.withAlpha(0x4D), width: 1.2)),
        boxShadow: novaDepth(pal),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(child: Container(width: 42, height: 4, decoration: BoxDecoration(color: const Color(0x26FFFFFF), borderRadius: BorderRadius.circular(4)))),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _LtrNum(device.displayName, style: TextStyle(color: pal.g1, fontSize: 18, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 2),
                    Text('${device.kindLabelAr} • ${device.vendor}', style: TextStyle(color: pal.muted, fontSize: 12)),
                  ],
                ),
              ),
              if (device.iface.isNotEmpty)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(color: pal.warnBg, borderRadius: BorderRadius.circular(99)),
                  child: _LtrNum(device.iface, style: TextStyle(color: pal.warn, fontSize: 11.5, fontWeight: FontWeight.w700)),
                ),
            ],
          ),
          const SizedBox(height: 14),
          NovaProCard(
            radius: 18,
            padding: const EdgeInsets.all(13),
            child: Column(
              children: [
                _row('عنوان IP', device.ip.isNotEmpty ? device.ip : '—', pal),
                _row('عنوان MAC', device.mac.isNotEmpty ? device.mac : '—', pal),
                _row('اللوحة / الموديل', device.board.isNotEmpty ? device.board : '—', pal),
                _row('المنصة', device.platform.isNotEmpty ? device.platform : device.vendor, pal),
                if (device.version.isNotEmpty) _row('الإصدار', device.version, pal),
                if (device.uptime.isNotEmpty) _row('التشغيل', device.uptime, pal),
                if (device.pingMs != null || device.pingLoss == 100)
                  _row('آخر فحص Ping', device.pingLoss == 100 ? 'منقطع (100% Loss)' : '${device.pingMs} ms (Loss ${device.pingLoss ?? 0}%)', pal),
              ],
            ),
          ),
          const SizedBox(height: 12),
          if (device.ip.isNotEmpty) ...[
            Row(
              children: [
                Expanded(
                  child: _ActionPill(
                    label: 'فتح HTTP',
                    icon: Icons.open_in_browser_rounded,
                    primary: true,
                    onTap: () => openExternalUrl('http://${device.ip}'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _ActionPill(
                    label: 'فتح HTTPS',
                    icon: Icons.https_rounded,
                    onTap: () => openExternalUrl('https://${device.ip}'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
          ],
          Row(
            children: [
              Expanded(
                child: _ActionPill(
                  label: 'فحص Ping',
                  icon: Icons.network_ping_rounded,
                  onTap: device.ip.isEmpty
                      ? null
                      : () {
                          Navigator.of(context).pop();
                          onPing();
                        },
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _ActionPill(
                  label: 'نسخ البيانات',
                  icon: Icons.copy_rounded,
                  onTap: () async {
                    await copyToClipboard(infoSummary);
                    if (context.mounted) {
                      Navigator.of(context).pop();
                      showNovaToast(context, 'تم نسخ بيانات القطعة ✓');
                    }
                  },
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _row(String k, String v, NovaPalette pal) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4.5),
      child: Row(
        children: [
          Text(k, style: TextStyle(color: pal.muted, fontSize: 12)),
          const SizedBox(width: 10),
          Expanded(
            child: Align(
              alignment: AlignmentDirectional.centerEnd,
              child: _LtrNum(v, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 12.5, fontWeight: FontWeight.w600)),
            ),
          ),
        ],
      ),
    );
  }
}

/* ============================================================================
 * COMPACT LUXURY MICRO-CONTROLS
 * ==========================================================================*/

class _LtrNum extends StatelessWidget {
  final String text;
  final TextStyle? style;
  final int? maxLines;
  final TextOverflow? overflow;

  const _LtrNum(this.text, {this.style, this.maxLines, this.overflow});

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

class _MiniIconBtn extends StatelessWidget {
  final IconData icon;
  final bool gold;
  final bool accent;
  final VoidCallback? onTap;

  const _MiniIconBtn({required this.icon, this.gold = false, this.accent = false, this.onTap});

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    return InkWell(
      onTap: onTap == null
          ? null
          : () {
              _hapticTap();
              onTap!();
            },
      borderRadius: BorderRadius.circular(13),
      child: Container(
        width: 38,
        height: 38,
        decoration: BoxDecoration(
          gradient: gold ? pal.gold : (accent ? null : pal.cardBg),
          color: accent ? pal.errBg : null,
          borderRadius: BorderRadius.circular(13),
          border: gold ? null : Border.all(color: accent ? pal.err.withAlpha(0x88) : pal.g1.withAlpha(0x32)),
        ),
        child: Icon(icon, size: 19, color: gold ? pal.gDark : (accent ? pal.err : pal.g1)),
      ),
    );
  }
}

class _StageChipBtn extends StatelessWidget {
  final IconData icon;
  final bool active;
  final VoidCallback onTap;

  const _StageChipBtn({required this.icon, required this.active, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(11),
      child: Container(
        width: 33,
        height: 33,
        decoration: BoxDecoration(
          color: active ? pal.g2.withAlpha(0x38) : pal.bg.withAlpha(0xB8),
          borderRadius: BorderRadius.circular(11),
          border: Border.all(color: active ? pal.g1 : pal.g1.withAlpha(0x2E)),
        ),
        child: Icon(icon, size: 17, color: active ? pal.g1 : pal.muted),
      ),
    );
  }
}

class _ActionPill extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool primary;
  final VoidCallback? onTap;

  const _ActionPill({required this.label, required this.icon, this.primary = false, this.onTap});

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    return Opacity(
      opacity: onTap == null ? 0.42 : 1.0,
      child: InkWell(
        onTap: onTap == null
            ? null
            : () {
                _hapticTap();
                onTap!();
              },
        borderRadius: BorderRadius.circular(14),
        child: Container(
          height: 40,
          decoration: BoxDecoration(
            gradient: primary ? pal.gold : null,
            color: primary ? null : pal.pill,
            borderRadius: BorderRadius.circular(14),
            border: primary ? null : Border.all(color: pal.g1.withAlpha(0x2E)),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 16, color: primary ? pal.gDark : pal.g1),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: primary ? pal.gDark : pal.text, fontSize: 12, fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CircleTool extends StatelessWidget {
  final IconData icon;
  final Color color;
  final VoidCallback onTap;

  const _CircleTool({required this.icon, required this.color, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    return InkWell(
      onTap: () {
        _hapticTap();
        onTap();
      },
      borderRadius: BorderRadius.circular(10),
      child: Container(
        width: 30,
        height: 30,
        decoration: BoxDecoration(
          color: pal.pill,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: pal.g1.withAlpha(0x22)),
        ),
        child: Icon(icon, size: 16, color: color),
      ),
    );
  }
}
