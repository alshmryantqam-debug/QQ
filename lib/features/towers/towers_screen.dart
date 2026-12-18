import 'dart:ui' show FontFeature;
import 'package:flutter/material.dart';
import '../../core/mikrotik/mikrotik_client.dart';
import '../../core/storage/nova_db.dart';
import '../../core/theme/nova_theme.dart';
import '../../core/utils/router_parsers.dart';
import '../pppoe/pppoe_screen.dart';

/// ============================================================================
/// NOVA LUXURY TOWERS COMMAND ROOM (Self-Contained Drop-in — lib/features/towers/towers_screen.dart)
/// Matches "نوڨا — معاينة التطبيق" obsidian & liquid-gold design language:
/// - Ambient multi-radial obsidian backdrop (#07080C) + hairline diagonal gold cards
/// - Interactive top KPI strip (Towers, Online, Offline, Unassigned)
/// - Health-coded tower cards with live stability bar, WhatsApp status copy, and drill-down to PPPoE
/// - Luxury Bulk-Assign bottom sheet with "Unassigned Only" filter, search & live progress bar
/// - Floating gold FAB (+ برج) to add custom towers/sectors instantly
/// ============================================================================

class _T {
  static const Color bg = Color(0xFF07080C);
  static const Color cardTop = Color(0xFF14161D);
  static const Color cardBot = Color(0xFF0A0B10);
  static const Color input = Color(0xFF0D0F15);
  static const Color pill = Color(0xFF12141B);

  static const Color text = Color(0xFFF4EFE4);
  static const Color sub = Color(0xFFD5CFC2);
  static const Color muted = Color(0xFF8E8A7E);

  static const Color g1 = Color(0xFFF6E4B0);
  static const Color g2 = Color(0xFFD4AF6A);
  static const Color g3 = Color(0xFF9A7428);
  static const Color gDark = Color(0xFF241A06);

  static const Color ok = Color(0xFF3FBF8A);
  static const Color okBg = Color(0x243FBF8A);
  static const Color err = Color(0xFFEF6A5A);
  static const Color errBg = Color(0x24EF6A5A);
  static const Color warn = Color(0xFFE8A64B);
  static const Color warnBg = Color(0x24E8A64B);
  static const Color dis = Color(0xFF7B7A76);
  static const Color disBg = Color(0x267B7A76);
  static const Color sky = Color(0xFF7AA2FF);
  static const Color skyBg = Color(0x225B8CFF);

  static const LinearGradient gold = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [g1, g2, g3],
    stops: [0.0, 0.55, 1.0],
  );

  static const LinearGradient hairline = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [Color(0x99F6E4B0), Color(0x0DFFFFFF), Color(0x52D4AF6A)],
    stops: [0.0, 0.38, 1.0],
  );

  static const LinearGradient cardBg = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [cardTop, cardBot],
  );

  static const LinearGradient cardSelBg = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [Color(0xFF2B2416), cardBot],
  );
}

class _TowerRow {
  final String name;
  final int total;
  final int online;
  final int offline;
  final int disabled;

  const _TowerRow({
    required this.name,
    required this.total,
    required this.online,
    required this.offline,
    required this.disabled,
  });

  double get healthRatio {
    final activeBase = total - disabled;
    if (activeBase <= 0) return 1.0;
    return (online / activeBase).clamp(0.0, 1.0);
  }
}

class TowersScreen extends StatefulWidget {
  final bool autoLoad;
  const TowersScreen({super.key, this.autoLoad = true});

  @override
  State<TowersScreen> createState() => _TowersScreenState();
}

class _TowersScreenState extends State<TowersScreen> {
  final _searchCtrl = TextEditingController();

  bool _loading = false;
  String _error = '';
  String _search = '';
  String _filter = 'all'; // all | healthy | alert
  String _sortMode = 'count'; // count | health | name

  List<_TowerRow> _towers = [];
  List<Map<String, String>> _secrets = [];
  Map<String, Map<String, dynamic>> _meta = {};
  int _unassignedCount = 0;

  @override
  void initState() {
    super.initState();
    if (widget.autoLoad) _load();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = '';
    });

    try {
      final api = MikroTikClient.instance;
      final secRes = await api.command(
        '/ppp/secret/print',
        {'.proplist': '.id,name,disabled,comment,service'},
        const Duration(seconds: 25),
      );
      if (!secRes.ok) {
        if (mounted) {
          setState(() {
            _error = secRes.error;
            _loading = false;
          });
        }
        return;
      }

      final actRes = await api.command('/ppp/active/print', {'.proplist': 'name'}, const Duration(seconds: 15));
      final meta = await NovaDb.instance.getAllMeta();
      final custom = await NovaDb.instance.getCustomTowers();

      final activeSet = actRes.ok
          ? actRes.rows.map((e) => (e['name'] ?? '').trim()).where((e) => e.isNotEmpty).toSet()
          : <String>{};

      // [total, online, offline, disabled]
      final stats = <String, List<int>>{};
      for (final t in custom) {
        stats[t] = [0, 0, 0, 0];
      }

      final pppSecrets = <Map<String, String>>[];
      int unassigned = 0;

      for (final s in secRes.rows) {
        final svc = (s['service'] ?? 'any').toLowerCase();
        if (svc.isNotEmpty && svc != 'any' && svc != 'pppoe') continue;
        final uname = (s['name'] ?? '').trim();
        if (uname.isEmpty) continue;
        pppSecrets.add(s);

        final info = parseRouterComment(s['comment'], storedMeta: meta[uname]);
        if (info.tower.isEmpty) {
          unassigned++;
          continue;
        }
        final arr = stats.putIfAbsent(info.tower, () => [0, 0, 0, 0]);
        arr[0]++;
        final dis = isRouterTrue(s['disabled']);
        if (dis) {
          arr[3]++;
        } else if (activeSet.contains(uname)) {
          arr[1]++;
        } else {
          arr[2]++;
        }
      }

      final rows = stats.entries
          .map((e) => _TowerRow(
                name: e.key,
                total: e.value[0],
                online: e.value[1],
                offline: e.value[2],
                disabled: e.value[3],
              ))
          .toList();

      if (!mounted) return;
      setState(() {
        _towers = rows;
        _secrets = pppSecrets;
        _meta = meta;
        _unassignedCount = unassigned;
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

  List<_TowerRow> _visibleTowers() {
    final q = _search.trim().toLowerCase();
    final list = _towers.where((t) {
      if (_filter == 'healthy' && t.healthRatio < 0.75) return false;
      if (_filter == 'alert' && t.healthRatio >= 0.75) return false;
      if (q.isNotEmpty && !t.name.toLowerCase().contains(q)) return false;
      return true;
    }).toList();

    if (_sortMode == 'health') {
      list.sort((a, b) => a.healthRatio.compareTo(b.healthRatio));
    } else if (_sortMode == 'name') {
      list.sort((a, b) => a.name.compareTo(b.name));
    } else {
      list.sort((a, b) => b.total.compareTo(a.total));
    }
    return list;
  }

  void _cycleSort() {
    const order = ['count', 'health', 'name'];
    setState(() => _sortMode = order[(order.indexOf(_sortMode) + 1) % order.length]);
  }

  String _sortLabel() {
    switch (_sortMode) {
      case 'health':
        return 'الأقل استقراراً';
      case 'name':
        return 'الاسم';
      default:
        return 'الأكثر مشتركين';
    }
  }

  Future<void> _addTower() async {
    final ctrl = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _T.cardTop,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: const BorderSide(color: Color(0x55F6E4B0)),
        ),
        title: const Text('إضافة برج / قطاع جديد', style: TextStyle(color: _T.g1, fontWeight: FontWeight.w700)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          style: const TextStyle(color: _T.text),
          decoration: const InputDecoration(
            labelText: 'اسم البرج / القطاع',
            hintText: 'مثال: برج موحسن الشرقي',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('إلغاء', style: TextStyle(color: _T.muted))),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: _T.g2, foregroundColor: _T.gDark),
            onPressed: () async {
              final n = ctrl.text.trim();
              if (n.isEmpty) return;
              await NovaDb.instance.addTower(n);
              if (ctx.mounted) Navigator.of(ctx).pop();
              if (mounted) {
                showNovaToast(context, 'تمت إضافة البرج «$n» ✓');
                _load();
              }
            },
            child: const Text('إضافة', style: TextStyle(fontWeight: FontWeight.w700)),
          ),
        ],
      ),
    );
  }

  Future<void> _deleteEmptyTower(_TowerRow t) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _T.cardTop,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22), side: const BorderSide(color: _T.err)),
        title: const Text('حذف البرج', style: TextStyle(color: _T.err, fontWeight: FontWeight.w700)),
        content: Text('هل تريد إزالة البرج «${t.name}» من القائمة؟', style: const TextStyle(color: _T.sub)),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('إلغاء', style: TextStyle(color: _T.muted))),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: _T.err, foregroundColor: Colors.white),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('حذف'),
          ),
        ],
      ),
    );
    if (yes != true) return;
    await NovaDb.instance.deleteTower(t.name);
    if (mounted) {
      showNovaToast(context, 'تم حذف البرج «${t.name}» ✓');
      _load();
    }
  }

  Future<void> _copyTowerReport(_TowerRow t) async {
    final pct = (t.healthRatio * 100).round();
    final txt = [
      '📡 *تقرير حالة برج ${t.name}*',
      '• الاستقرار: $pct%',
      '• الإجمالي: ${t.total} مشترك',
      '• شغّال: ${t.online} | فاصل: ${t.offline}${t.disabled > 0 ? ' | معطّل: ${t.disabled}' : ''}',
    ].join('\n');
    await copyToClipboard(txt);
    if (mounted) showNovaToast(context, 'تم نسخ تقرير برج «${t.name}» ✓');
  }

  Future<void> _bulkAssign(String towerName, {bool unassignedOnlyDefault = false}) async {
    final selected = <String>{};
    String q = '';
    bool onlyUnassigned = unassignedOnlyDefault;
    bool running = false;
    int done = 0;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) {
          final filtered = _secrets.where((s) {
            final u = (s['name'] ?? '').trim();
            if (u.isEmpty) return false;
            final info = parseRouterComment(s['comment'], storedMeta: _meta[u]);
            if (onlyUnassigned && info.tower.isNotEmpty) return false;
            if (q.isEmpty) return true;
            return '$u ${info.fullName} ${info.tower}'.toLowerCase().contains(q.toLowerCase());
          }).toList();

          return Container(
            height: MediaQuery.of(ctx).size.height * 0.85,
            decoration: const BoxDecoration(
              gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [_T.cardTop, _T.cardBot]),
              borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
              border: Border(top: BorderSide(color: Color(0x4DF6E4B0), width: 1.2)),
            ),
            padding: EdgeInsets.fromLTRB(16, 12, 16, 18 + MediaQuery.of(ctx).padding.bottom),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(child: Container(width: 42, height: 4, decoration: BoxDecoration(color: const Color(0x26FFFFFF), borderRadius: BorderRadius.circular(4)))),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'ربط مشتركين ببرج «$towerName»',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: _T.g1, fontSize: 16.5, fontWeight: FontWeight.w600),
                          ),
                          Text('المحدد: ${selected.length} • المتاح: ${filtered.length}', style: const TextStyle(color: _T.muted, fontSize: 12)),
                        ],
                      ),
                    ),
                    _TIconBtn(icon: Icons.close_rounded, onTap: running ? null : () => Navigator.of(ctx).pop()),
                  ],
                ),
                const SizedBox(height: 10),
                TextField(
                  onChanged: (v) => setS(() => q = v),
                  style: const TextStyle(color: _T.text, fontSize: 14),
                  decoration: InputDecoration(
                    hintText: 'ابحث باسم المشترك أو الحساب…',
                    hintStyle: const TextStyle(color: _T.muted, fontSize: 13),
                    filled: true,
                    fillColor: _T.input,
                    prefixIcon: const Icon(Icons.search_rounded, color: _T.g2, size: 20),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                    enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(15), borderSide: const BorderSide(color: Color(0x26F6E4B0))),
                    focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(15), borderSide: const BorderSide(color: _T.g2)),
                  ),
                ),
                const SizedBox(height: 9),
                Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        onTap: running ? null : () => setS(() => onlyUnassigned = !onlyUnassigned),
                        borderRadius: BorderRadius.circular(99),
                        child: Container(
                          height: 32,
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          decoration: BoxDecoration(
                            gradient: onlyUnassigned ? _T.gold : null,
                            color: onlyUnassigned ? null : _T.pill,
                            borderRadius: BorderRadius.circular(99),
                            border: onlyUnassigned ? null : Border.all(color: const Color(0x26F6E4B0)),
                          ),
                          child: Center(
                            child: Text(
                              'غير مربوطين فقط',
                              style: TextStyle(color: onlyUnassigned ? _T.gDark : _T.muted, fontSize: 11.5, fontWeight: FontWeight.w600),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    InkWell(
                      onTap: running
                          ? null
                          : () => setS(() {
                                if (selected.length == filtered.length && filtered.isNotEmpty) {
                                  selected.clear();
                                } else {
                                  for (final s in filtered) {
                                    final u = (s['name'] ?? '').trim();
                                    if (u.isNotEmpty) selected.add(u);
                                  }
                                }
                              }),
                      borderRadius: BorderRadius.circular(99),
                      child: Container(
                        height: 32,
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        decoration: BoxDecoration(color: const Color(0x18F6E4B0), borderRadius: BorderRadius.circular(99)),
                        child: Center(
                          child: Text(
                            selected.length == filtered.length && filtered.isNotEmpty ? 'إلغاء الكل' : 'تحديد الظاهر',
                            style: const TextStyle(color: _T.g1, fontSize: 11.5, fontWeight: FontWeight.w600),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                if (running) ...[
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: LinearProgressIndicator(
                      value: selected.isEmpty ? 0 : done / selected.length,
                      minHeight: 7,
                      color: _T.g1,
                      backgroundColor: const Color(0x1CFFFFFF),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text('جاري التحديث على الراوتر: $done من ${selected.length}', textAlign: TextAlign.center, style: const TextStyle(color: _T.g1, fontSize: 12.5, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 8),
                ],
                Expanded(
                  child: filtered.isEmpty
                      ? const Center(child: Text('لا يوجد مشتركون مطابقون', style: TextStyle(color: _T.muted)))
                      : ListView.builder(
                          itemCount: filtered.length,
                          itemBuilder: (_, i) {
                            final s = filtered[i];
                            final u = (s['name'] ?? '').trim();
                            final info = parseRouterComment(s['comment'], storedMeta: _meta[u]);
                            final checked = selected.contains(u);
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 7),
                              child: _TCard(
                                radius: 16,
                                selected: checked,
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                onTap: running
                                    ? null
                                    : () => setS(() {
                                          if (checked) {
                                            selected.remove(u);
                                          } else {
                                            selected.add(u);
                                          }
                                        }),
                                child: Row(
                                  children: [
                                    Checkbox(
                                      value: checked,
                                      activeColor: _T.g2,
                                      checkColor: _T.gDark,
                                      onChanged: running
                                          ? null
                                          : (v) => setS(() {
                                                if (v == true) {
                                                  selected.add(u);
                                                } else {
                                                  selected.remove(u);
                                                }
                                              }),
                                    ),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            info.fullName.isNotEmpty ? '$u • ${info.fullName}' : u,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(color: _T.text, fontSize: 13.5, fontWeight: FontWeight.w600),
                                          ),
                                          if (info.tower.isNotEmpty)
                                            Text('البرج الحالي: ${info.tower}', style: const TextStyle(color: _T.sky, fontSize: 11)),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                ),
                const SizedBox(height: 10),
                _TBtn(
                  label: 'ربط المحددين بالبرج (${selected.length})',
                  icon: Icons.link_rounded,
                  primary: true,
                  loading: running,
                  onTap: selected.isEmpty || running
                      ? null
                      : () async {
                          setS(() {
                            running = true;
                            done = 0;
                          });
                          final api = MikroTikClient.instance;
                          for (final u in selected) {
                            final sec = _secrets.firstWhere((e) => e['name'] == u, orElse: () => const {});
                            final id = sec['.id'] ?? '';
                            if (id.isNotEmpty) {
                              final info = parseRouterComment(sec['comment'], storedMeta: _meta[u]);
                              final cmt = composeRouterComment(
                                fullName: info.fullName,
                                price: info.price,
                                tower: towerName,
                                expiry: info.expiry,
                                scriptTail: info.scriptTail,
                                gps: info.gps,
                              );
                              await api.command('/ppp/secret/set', {'.id': id, 'comment': cmt});
                              await NovaDb.instance.upsertMeta(u, {'tower': towerName});
                            }
                            done++;
                            if (ctx.mounted) setS(() {});
                          }
                          if (ctx.mounted) Navigator.of(ctx).pop();
                          if (mounted) {
                            showNovaToast(context, 'تم ربط $done مشترك ببرج «$towerName» ✓');
                            _load();
                          }
                        },
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  void _pickTowerForUnassigned() {
    if (_towers.isEmpty) {
      _addTower();
      return;
    }
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [_T.cardTop, _T.cardBot]),
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
          border: Border(top: BorderSide(color: Color(0x4DF6E4B0), width: 1.2)),
        ),
        padding: EdgeInsets.fromLTRB(18, 12, 18, 22 + MediaQuery.of(ctx).padding.bottom),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(child: Container(width: 42, height: 4, decoration: BoxDecoration(color: const Color(0x26FFFFFF), borderRadius: BorderRadius.circular(4)))),
              const SizedBox(height: 14),
              const Text('اختر البرج لربط غير المربوطين به', style: TextStyle(color: _T.g1, fontSize: 17, fontWeight: FontWeight.w600)),
              const SizedBox(height: 12),
              ..._towers.map((t) => Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: _TBtn(
                      label: '📡 ${t.name} (${t.total})',
                      onTap: () {
                        Navigator.of(ctx).pop();
                        _bulkAssign(t.name, unassignedOnlyDefault: true);
                      },
                    ),
                  )),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final visible = _visibleTowers();
    final totalOn = _towers.fold<int>(0, (s, t) => s + t.online);
    final totalOff = _towers.fold<int>(0, (s, t) => s + t.offline);

    return Scaffold(
      backgroundColor: _T.bg,
      floatingActionButtonLocation: FloatingActionButtonLocation.endFloat,
      floatingActionButton: GestureDetector(
        onTap: _addTower,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          decoration: BoxDecoration(
            gradient: _T.gold,
            borderRadius: BorderRadius.circular(18),
            boxShadow: const [BoxShadow(color: Color(0x99D4AF6A), blurRadius: 24, spreadRadius: -6, offset: Offset(0, 10))],
          ),
          child: const Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.add_rounded, color: _T.gDark, size: 20),
              SizedBox(width: 6),
              Text('برج', style: TextStyle(color: _T.gDark, fontSize: 14.5, fontWeight: FontWeight.w700)),
            ],
          ),
        ),
      ),
      body: _TBackdrop(
        child: SafeArea(
          child: Column(
            children: [
              // 1. STICKY GLASS TOP BAR
              Container(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                decoration: const BoxDecoration(
                  color: Color(0xB807080C),
                  border: Border(bottom: BorderSide(color: Color(0x2ED4AF6A))),
                ),
                child: Row(
                  children: [
                    _TIconBtn(icon: Icons.arrow_forward_rounded, gold: true, onTap: () => Navigator.of(context).pop()),
                    const SizedBox(width: 11),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('غرفة الأبراج', style: TextStyle(color: _T.text, fontSize: 19, fontWeight: FontWeight.w600)),
                          Text('${_towers.length} برج • $_unassignedCount غير مربوط', style: const TextStyle(color: _T.muted, fontSize: 11.5)),
                        ],
                      ),
                    ),
                    _TIconBtn(icon: Icons.add_rounded, tooltip: 'إضافة برج', onTap: _addTower),
                    const SizedBox(width: 7),
                    _TIconBtn(icon: Icons.refresh_rounded, tooltip: 'تحديث', onTap: _loading ? null : _load),
                  ],
                ),
              ),

              // 2. TOP KPI STRIP (.sts) + SEARCH + FILTER/SORT
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
                child: Column(
                  children: [
                    SizedBox(
                      height: 66,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        children: [
                          _TStatBox(value: '${_towers.length}', label: 'كل الأبراج', color: _T.g1, active: _filter == 'all', onTap: () => setState(() => _filter = 'all')),
                          _TStatBox(value: '$totalOn', label: 'متصلون', color: _T.ok, active: _filter == 'healthy', onTap: () => setState(() => _filter = 'healthy')),
                          _TStatBox(value: '$totalOff', label: 'فاصلون', color: _T.err, active: _filter == 'alert', onTap: () => setState(() => _filter = 'alert')),
                          _TStatBox(value: '$_unassignedCount', label: 'غير مربوط', color: _T.warn, active: false, onTap: _pickTowerForUnassigned),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _searchCtrl,
                      onChanged: (v) => setState(() => _search = v),
                      style: const TextStyle(color: _T.text, fontSize: 14),
                      decoration: InputDecoration(
                        hintText: 'بحث باسم البرج أو القطاع…',
                        hintStyle: const TextStyle(color: _T.muted, fontSize: 13),
                        filled: true,
                        fillColor: _T.input,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                        prefixIcon: const Icon(Icons.search_rounded, color: _T.g2, size: 20),
                        suffixIcon: _search.isNotEmpty
                            ? IconButton(
                                icon: const Icon(Icons.clear_rounded, color: _T.muted, size: 18),
                                onPressed: () {
                                  _searchCtrl.clear();
                                  setState(() => _search = '');
                                },
                              )
                            : null,
                        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(15), borderSide: const BorderSide(color: Color(0x26F6E4B0))),
                        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(15), borderSide: const BorderSide(color: _T.g2, width: 1.3)),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        InkWell(
                          onTap: _cycleSort,
                          borderRadius: BorderRadius.circular(99),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                            decoration: BoxDecoration(
                              color: const Color(0x18F6E4B0),
                              borderRadius: BorderRadius.circular(99),
                              border: Border.all(color: const Color(0x38F6E4B0)),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.swap_vert_rounded, color: _T.g1, size: 14),
                                const SizedBox(width: 4),
                                Text('ترتيب: ${_sortLabel()}', style: const TextStyle(color: _T.g1, fontSize: 11.5, fontWeight: FontWeight.w600)),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (_unassignedCount > 0)
                          Expanded(
                            child: InkWell(
                              onTap: _pickTowerForUnassigned,
                              borderRadius: BorderRadius.circular(99),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
                                decoration: BoxDecoration(
                                  color: _T.warnBg,
                                  borderRadius: BorderRadius.circular(99),
                                  border: Border.all(color: const Color(0x55E8A64B)),
                                ),
                                child: Text(
                                  'ربط $_unassignedCount غير مربوطين ←',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(color: _T.warn, fontSize: 11.5, fontWeight: FontWeight.w600),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),

              // 3. TOWERS LIST
              Expanded(
                child: _error.isNotEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(20),
                          child: _TCard(
                            borderColor: _T.err,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(_error, style: const TextStyle(color: _T.err), textAlign: TextAlign.center),
                                const SizedBox(height: 12),
                                _TBtn(label: 'إعادة المحاولة', primary: true, onTap: _load),
                              ],
                            ),
                          ),
                        ),
                      )
                    : _loading && _towers.isEmpty
                        ? const Center(child: CircularProgressIndicator(color: _T.g1))
                        : visible.isEmpty
                            ? Center(
                                child: Padding(
                                  padding: const EdgeInsets.all(26),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Container(
                                        width: 68,
                                        height: 68,
                                        decoration: BoxDecoration(
                                          gradient: _T.gold,
                                          borderRadius: BorderRadius.circular(22),
                                          boxShadow: const [BoxShadow(color: Color(0x66D4AF6A), blurRadius: 28)],
                                        ),
                                        child: const Icon(Icons.cell_tower_rounded, color: _T.gDark, size: 34),
                                      ),
                                      const SizedBox(height: 14),
                                      Text(
                                        _towers.isEmpty ? 'لم تُضف أبراج بعد' : 'لا توجد أبراج مطابقة',
                                        style: const TextStyle(color: _T.text, fontSize: 16.5, fontWeight: FontWeight.w600),
                                      ),
                                      const SizedBox(height: 6),
                                      const Text(
                                        'أضف أبراجك وقطاعاتك هنا ثم اربط المشتركين بها ليعمل رادار سقوط البرج ومقارنة الجيران بدقة.',
                                        textAlign: TextAlign.center,
                                        style: TextStyle(color: _T.muted, fontSize: 13, height: 1.5),
                                      ),
                                      const SizedBox(height: 18),
                                      _TBtn(label: '+ إضافة أول برج', primary: true, onTap: _addTower),
                                    ],
                                  ),
                                ),
                              )
                            : RefreshIndicator(
                                color: _T.g1,
                                backgroundColor: _T.cardTop,
                                onRefresh: _load,
                                child: ListView.builder(
                                  padding: const EdgeInsets.fromLTRB(14, 4, 14, 88),
                                  itemCount: visible.length,
                                  itemBuilder: (_, i) => _buildTowerCard(visible[i]),
                                ),
                              ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTowerCard(_TowerRow t) {
    final ratio = t.healthRatio;
    final pct = (ratio * 100).round();
    final hCol = ratio >= 0.75 ? _T.ok : (ratio >= 0.45 ? _T.warn : _T.err);

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: _TCard(
        radius: 24,
        accentStripe: hCol,
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                _TAvatar(name: t.name, size: 46),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        t.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: _T.text, fontSize: 16, fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 2),
                      Text('${t.total} مشترك مسجّل على هذا القطاع', style: const TextStyle(color: _T.muted, fontSize: 11.5)),
                    ],
                  ),
                ),
                _TChip(text: '$pct% شغّال', color: hCol, bg: hCol.withAlpha(32)),
              ],
            ),
            const SizedBox(height: 11),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                _TChip(text: 'الإجمالي: ${t.total}'),
                _TChip(text: 'شغّال: ${t.online}', color: _T.ok, bg: _T.okBg),
                _TChip(text: 'فاصل: ${t.offline}', color: _T.err, bg: _T.errBg),
                if (t.disabled > 0) _TChip(text: 'معطّل: ${t.disabled}', color: _T.dis, bg: _T.disBg),
              ],
            ),
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Container(
                height: 6,
                color: const Color(0x14FFFFFF),
                alignment: AlignmentDirectional.centerStart,
                child: FractionallySizedBox(
                  widthFactor: ratio.clamp(0.04, 1.0),
                  child: Container(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(colors: [hCol.withAlpha(180), hCol]),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  flex: 5,
                  child: _TBtn(
                    label: 'عرض مشتركيه',
                    height: 39,
                    primary: true,
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => PppoeScreen(initialTowerFilter: t.name)),
                    ),
                  ),
                ),
                const SizedBox(width: 7),
                Expanded(
                  flex: 5,
                  child: _TBtn(
                    label: 'ربط مشتركين',
                    height: 39,
                    textColor: _T.sky,
                    onTap: () => _bulkAssign(t.name),
                  ),
                ),
                const SizedBox(width: 7),
                _TIconBtn(
                  icon: t.total == 0 ? Icons.delete_outline_rounded : Icons.copy_rounded,
                  color: t.total == 0 ? _T.err : _T.g2,
                  tooltip: t.total == 0 ? 'حذف البرج' : 'نسخ تقرير البرج',
                  onTap: () => t.total == 0 ? _deleteEmptyTower(t) : _copyTowerReport(t),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/* ============================================================================
 * SELF-CONTAINED LUXURY PRIMITIVES
 * ==========================================================================*/

class _TBackdrop extends StatelessWidget {
  final Widget child;
  const _TBackdrop({required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      color: _T.bg,
      child: Stack(
        fit: StackFit.expand,
        children: [
          const Positioned.fill(child: IgnorePointer(child: CustomPaint(painter: _TAmbientPainter()))),
          child,
        ],
      ),
    );
  }
}

class _TAmbientPainter extends CustomPainter {
  const _TAmbientPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final top = Paint()
      ..shader = const RadialGradient(
        center: Alignment(0, -1.05),
        radius: 0.95,
        colors: [Color(0x36D4AF6A), Color(0x00D4AF6A)],
      ).createShader(Rect.fromLTWH(0, 0, size.width, size.height * 0.5));
    canvas.drawRect(Rect.fromLTWH(0, 0, size.width, size.height * 0.5), top);

    final bot = Paint()
      ..shader = const RadialGradient(
        center: Alignment(1.0, 0.55),
        radius: 0.85,
        colors: [Color(0x185B8CFF), Color(0x005B8CFF)],
      ).createShader(Rect.fromLTWH(0, size.height * 0.45, size.width, size.height * 0.55));
    canvas.drawRect(Rect.fromLTWH(0, size.height * 0.45, size.width, size.height * 0.55), bot);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _TNum extends StatelessWidget {
  final String text;
  final TextStyle? style;
  const _TNum(this.text, {this.style});

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Text(
        text,
        style: (style ?? const TextStyle()).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
      ),
    );
  }
}

class _TCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final Color? borderColor;
  final Color? accentStripe;
  final bool selected;
  final VoidCallback? onTap;

  const _TCard({
    required this.child,
    this.padding = const EdgeInsets.all(14),
    this.radius = 22,
    this.borderColor,
    this.accentStripe,
    this.selected = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final inner = accentStripe == null
        ? Padding(padding: padding, child: child)
        : Stack(
            fit: StackFit.passthrough,
            children: [
              Padding(padding: padding.add(const EdgeInsets.only(right: 6)), child: child),
              Positioned(
                top: 14,
                bottom: 14,
                right: 0,
                width: 4,
                child: Container(decoration: BoxDecoration(color: accentStripe, borderRadius: BorderRadius.circular(4))),
              ),
            ],
          );

    final box = Container(
      decoration: BoxDecoration(
        gradient: borderColor == null ? (selected ? _T.gold : _T.hairline) : null,
        color: borderColor,
        borderRadius: BorderRadius.circular(radius),
        boxShadow: const [BoxShadow(color: Color(0x99000000), blurRadius: 24, spreadRadius: -12, offset: Offset(0, 14))],
      ),
      padding: const EdgeInsets.all(1.0),
      child: Container(
        decoration: BoxDecoration(
          gradient: selected ? _T.cardSelBg : _T.cardBg,
          borderRadius: BorderRadius.circular(radius - 1),
        ),
        clipBehavior: Clip.antiAlias,
        child: inner,
      ),
    );

    if (onTap == null) return box;
    return Material(
      color: Colors.transparent,
      child: InkWell(onTap: onTap, borderRadius: BorderRadius.circular(radius), child: box),
    );
  }
}

class _TAvatar extends StatelessWidget {
  final String name;
  final double size;
  const _TAvatar({required this.name, this.size = 46});

  Color _hsl(double l) {
    int h = 0;
    for (final c in name.runes) {
      h = (h * 31 + c) % 360;
    }
    return HSLColor.fromAHSL(1.0, h.toDouble(), 0.56, l).toColor();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: LinearGradient(begin: Alignment.topRight, end: Alignment.bottomLeft, colors: [_hsl(0.42), _hsl(0.24)]),
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: const Color(0x2EFFFFFF)),
      ),
      child: const Center(child: Icon(Icons.cell_tower_rounded, color: Colors.white, size: 22)),
    );
  }
}

class _TIconBtn extends StatelessWidget {
  final IconData icon;
  final bool gold;
  final Color? color;
  final String? tooltip;
  final VoidCallback? onTap;

  const _TIconBtn({required this.icon, this.gold = false, this.color, this.tooltip, this.onTap});

  @override
  Widget build(BuildContext context) {
    final Widget w = gold
        ? Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              gradient: _T.gold,
              borderRadius: BorderRadius.circular(13),
              boxShadow: const [BoxShadow(color: Color(0x66D4AF6A), blurRadius: 16, spreadRadius: -4, offset: Offset(0, 5))],
            ),
            child: Material(
              color: Colors.transparent,
              child: InkWell(onTap: onTap, borderRadius: BorderRadius.circular(13), child: Icon(icon, size: 20, color: _T.gDark)),
            ),
          )
        : Container(
            width: 40,
            height: 40,
            padding: const EdgeInsets.all(1),
            decoration: BoxDecoration(gradient: _T.hairline, borderRadius: BorderRadius.circular(13)),
            child: Container(
              decoration: BoxDecoration(gradient: _T.cardBg, borderRadius: BorderRadius.circular(12)),
              child: Material(
                color: Colors.transparent,
                child: InkWell(onTap: onTap, borderRadius: BorderRadius.circular(12), child: Icon(icon, size: 19, color: color ?? _T.g2)),
              ),
            ),
          );
    return tooltip != null ? Tooltip(message: tooltip!, child: w) : w;
  }
}

class _TStatBox extends StatelessWidget {
  final String value;
  final String label;
  final Color color;
  final bool active;
  final VoidCallback onTap;

  const _TStatBox({
    required this.value,
    required this.label,
    required this.color,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 8),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Container(
          constraints: const BoxConstraints(minWidth: 78),
          padding: const EdgeInsets.all(1),
          decoration: BoxDecoration(gradient: active ? _T.gold : _T.hairline, borderRadius: BorderRadius.circular(18)),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
            decoration: BoxDecoration(gradient: active ? _T.cardSelBg : _T.cardBg, borderRadius: BorderRadius.circular(17)),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _TNum(value, style: TextStyle(color: color, fontSize: 20, fontWeight: FontWeight.w300, height: 1.05)),
                const SizedBox(height: 3),
                Text(label, style: const TextStyle(color: _T.muted, fontSize: 10.5, fontWeight: FontWeight.w500)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TChip extends StatelessWidget {
  final String text;
  final Color color;
  final Color bg;

  const _TChip({required this.text, this.color = _T.g1, this.bg = const Color(0x1AF6E4B0)});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3.5),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(99)),
      child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: color, fontSize: 11.5, fontWeight: FontWeight.w600)),
    );
  }
}

class _TBtn extends StatelessWidget {
  final String label;
  final IconData? icon;
  final bool primary;
  final bool loading;
  final Color? textColor;
  final double height;
  final VoidCallback? onTap;

  const _TBtn({
    required this.label,
    this.icon,
    this.primary = false,
    this.loading = false,
    this.textColor,
    this.height = 46,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final fg = textColor ?? (primary ? _T.gDark : _T.g1);
    return Opacity(
      opacity: (onTap == null && !loading) ? 0.45 : 1.0,
      child: Container(
        height: height,
        decoration: BoxDecoration(
          gradient: primary ? _T.gold : null,
          color: primary ? null : _T.pill,
          borderRadius: BorderRadius.circular(14),
          border: primary ? null : Border.all(color: const Color(0x33F6E4B0)),
        ),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: loading ? null : onTap,
            borderRadius: BorderRadius.circular(14),
            child: Center(
              child: loading
                  ? SizedBox(width: 19, height: 19, child: CircularProgressIndicator(strokeWidth: 2.2, color: fg))
                  : Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (icon != null) ...[Icon(icon, color: fg, size: 17), const SizedBox(width: 6)],
                          Flexible(
                            child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: fg, fontSize: 13, fontWeight: FontWeight.w700)),
                          ),
                        ],
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}
