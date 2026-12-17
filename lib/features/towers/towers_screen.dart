import 'package:flutter/material.dart';
import '../../core/mikrotik/mikrotik_client.dart';
import '../../core/storage/nova_db.dart';
import '../../core/theme/nova_theme.dart';
import '../../core/utils/router_parsers.dart';
import '../pppoe/pppoe_screen.dart';

class _TowerRow {
  final String name;
  final int total;
  final int online;
  final int offline;
  const _TowerRow(this.name, this.total, this.online, this.offline);
}

class TowersScreen extends StatefulWidget {
  final bool autoLoad;
  const TowersScreen({super.key, this.autoLoad = true});

  @override
  State<TowersScreen> createState() => _TowersScreenState();
}

class _TowersScreenState extends State<TowersScreen> {
  bool _loading = false;
  List<_TowerRow> _towers = [];
  List<Map<String, String>> _secrets = [];
  Map<String, Map<String, dynamic>> _meta = {};

  @override
  void initState() {
    super.initState();
    if (widget.autoLoad) _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final api = MikroTikClient.instance;
      final secRes = await api.command('/ppp/secret/print', {'.proplist': '.id,name,disabled,comment,service'});
      final actRes = await api.command('/ppp/active/print', {'.proplist': 'name'});
      final meta = await NovaDb.instance.getAllMeta();
      final custom = await NovaDb.instance.getCustomTowers();

      final activeSet = actRes.ok
          ? actRes.rows.map((e) => (e['name'] ?? '').trim()).where((e) => e.isNotEmpty).toSet()
          : <String>{};

      final stats = <String, List<int>>{}; // [total, online, offline]
      for (final t in custom) {
        stats[t] = [0, 0, 0];
      }

      final secrets = secRes.ok ? secRes.rows : <Map<String, String>>[];
      for (final s in secrets) {
        final uname = (s['name'] ?? '').trim();
        if (uname.isEmpty) continue;
        final info = parseRouterComment(s['comment'], storedMeta: meta[uname]);
        if (info.tower.isEmpty) continue;
        final arr = stats.putIfAbsent(info.tower, () => [0, 0, 0]);
        arr[0]++;
        if (activeSet.contains(uname)) {
          arr[1]++;
        } else if (!isRouterTrue(s['disabled'])) {
          arr[2]++;
        }
      }

      final rows = stats.entries
          .map((e) => _TowerRow(e.key, e.value[0], e.value[1], e.value[2]))
          .toList()
        ..sort((a, b) => b.total.compareTo(a.total));

      if (!mounted) return;
      setState(() {
        _towers = rows;
        _secrets = secrets;
        _meta = meta;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _addTower() async {
    final ctrl = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF101624),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20), side: const BorderSide(color: NovaColors.borderGold)),
        title: const Text('إضافة برج جديد', style: TextStyle(color: NovaColors.goldLight, fontWeight: FontWeight.w900)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'اسم البرج / القطاع', hintText: 'مثال: برج موحسن'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('إلغاء', style: TextStyle(color: NovaColors.muted))),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: NovaColors.gold, foregroundColor: const Color(0xFF090C12)),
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
            child: const Text('حفظ', style: TextStyle(fontWeight: FontWeight.w900)),
          ),
        ],
      ),
    );
  }

  Future<void> _bulkAssign(String towerName) async {
    final selected = <String>{};
    String q = '';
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
            if (q.isEmpty) return true;
            final info = parseRouterComment(s['comment'], storedMeta: _meta[u]);
            return '$u ${info.fullName} ${info.tower}'.toLowerCase().contains(q.toLowerCase());
          }).toList();

          return Container(
            height: MediaQuery.of(ctx).size.height * 0.82,
            decoration: const BoxDecoration(
              color: Color(0xFF0C101B),
              borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
              border: Border(top: BorderSide(color: NovaColors.gold, width: 2)),
            ),
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'ربط مشتركين ببرج «$towerName» (${selected.length})',
                        style: const TextStyle(color: NovaColors.goldLight, fontSize: 15.5, fontWeight: FontWeight.w900),
                      ),
                    ),
                    NovaIconButton(icon: Icons.close_rounded, onTap: running ? null : () => Navigator.of(ctx).pop()),
                  ],
                ),
                const SizedBox(height: 10),
                TextField(
                  onChanged: (v) => setS(() => q = v),
                  decoration: const InputDecoration(
                    hintText: 'ابحث عن المشتركين...',
                    prefixIcon: Icon(Icons.search_rounded, color: NovaColors.gold),
                  ),
                ),
                const SizedBox(height: 10),
                if (running) ...[
                  LinearProgressIndicator(
                    value: selected.isEmpty ? 0 : done / selected.length,
                    color: NovaColors.goldLight,
                    backgroundColor: const Color(0x22FFFFFF),
                  ),
                  const SizedBox(height: 6),
                  Text('جاري الربط: $done من ${selected.length}', textAlign: TextAlign.center, style: const TextStyle(color: NovaColors.goldLight)),
                  const SizedBox(height: 8),
                ],
                Expanded(
                  child: ListView.builder(
                    itemCount: filtered.length,
                    itemBuilder: (_, i) {
                      final s = filtered[i];
                      final u = s['name'] ?? '';
                      final info = parseRouterComment(s['comment'], storedMeta: _meta[u]);
                      final checked = selected.contains(u);
                      return CheckboxListTile(
                        value: checked,
                        activeColor: NovaColors.gold,
                        onChanged: running
                            ? null
                            : (v) => setS(() {
                                  if (v == true) {
                                    selected.add(u);
                                  } else {
                                    selected.remove(u);
                                  }
                                }),
                        title: Text(info.fullName.isNotEmpty ? '$u • ${info.fullName}' : u, style: const TextStyle(color: Colors.white, fontSize: 13.5, fontWeight: FontWeight.w700)),
                        subtitle: info.tower.isNotEmpty
                            ? Text('البرج الحالي: ${info.tower}', style: const TextStyle(color: NovaColors.sky, fontSize: 11.5))
                            : null,
                      );
                    },
                  ),
                ),
                const SizedBox(height: 8),
                NovaGoldButton(
                  label: 'ربط المحددين بالبرج (${selected.length})',
                  loading: running,
                  onPressed: selected.isEmpty || running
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: NovaColors.bg,
      body: NovaScaffoldBg(
        child: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                child: Row(
                  children: [
                    NovaIconButton(icon: Icons.arrow_back_rounded, onTap: () => Navigator.of(context).pop()),
                    const SizedBox(width: 10),
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('غرفة عمليات الأبراج', style: TextStyle(color: NovaColors.goldLight, fontSize: 18.5, fontWeight: FontWeight.w900)),
                          Text('إدارة القطاعات والربط الجماعي للمشتركين', style: TextStyle(color: NovaColors.muted, fontSize: 11.5)),
                        ],
                      ),
                    ),
                    NovaIconButton(icon: Icons.add_rounded, gold: true, onTap: _addTower, tooltip: 'إضافة برج'),
                    const SizedBox(width: 6),
                    NovaIconButton(icon: Icons.refresh_rounded, onTap: _loading ? null : _load),
                  ],
                ),
              ),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator(color: NovaColors.goldLight))
                    : _towers.isEmpty
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(Icons.cell_tower_rounded, color: NovaColors.gold, size: 48),
                                  const SizedBox(height: 12),
                                  const Text('لم تُضف أبراج بعد', style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w800)),
                                  const SizedBox(height: 6),
                                  const Text('أضف أبراجك هنا ثم اربط بها المشتركين ليعمل رادار سقوط البرج بدقة.', textAlign: TextAlign.center, style: TextStyle(color: NovaColors.muted, fontSize: 13)),
                                  const SizedBox(height: 16),
                                  NovaGoldButton(label: '+ إضافة أول برج', onPressed: _addTower),
                                ],
                              ),
                            ),
                          )
                        : ListView.builder(
                            padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
                            itemCount: _towers.length,
                            itemBuilder: (_, i) {
                              final t = _towers[i];
                              final pct = t.total > 0 ? t.online / t.total : 1.0;
                              final healthColor = pct >= 0.75 ? NovaColors.online : (pct >= 0.45 ? NovaColors.warn : NovaColors.offline);

                              return Padding(
                                padding: const EdgeInsets.only(bottom: 10),
                                child: NovaCard(
                                  accentStripe: healthColor,
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.stretch,
                                    children: [
                                      Row(
                                        children: [
                                          const Icon(Icons.cell_tower_rounded, color: NovaColors.sky, size: 22),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: Text(t.name, style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w900)),
                                          ),
                                          NovaTag(
                                            text: '${(pct * 100).round()}% شغّال',
                                            color: healthColor,
                                            bgColor: healthColor.withAlpha(32),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 8),
                                      Wrap(
                                        spacing: 6,
                                        children: [
                                          NovaTag(text: 'الإجمالي: ${t.total}'),
                                          NovaTag(text: 'شغّال: ${t.online}', color: NovaColors.online, bgColor: NovaColors.onlineBg),
                                          NovaTag(text: 'فاصل: ${t.offline}', color: NovaColors.offline, bgColor: NovaColors.offlineBg),
                                        ],
                                      ),
                                      const SizedBox(height: 8),
                                      ClipRRect(
                                        borderRadius: BorderRadius.circular(99),
                                        child: LinearProgressIndicator(
                                          value: pct.clamp(0.03, 1.0),
                                          minHeight: 5,
                                          backgroundColor: const Color(0x1CFFFFFF),
                                          valueColor: AlwaysStoppedAnimation<Color>(healthColor),
                                        ),
                                      ),
                                      const SizedBox(height: 10),
                                      Row(
                                        children: [
                                          Expanded(
                                            child: NovaGoldButton(
                                              label: 'عرض مشتركيه',
                                              height: 38,
                                              onPressed: () {
                                                Navigator.of(context).push(
                                                  MaterialPageRoute(builder: (_) => PppoeScreen(initialTowerFilter: t.name)),
                                                );
                                              },
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: NovaGhostButton(
                                              label: 'ربط مشتركين',
                                              height: 38,
                                              color: NovaColors.sky,
                                              borderColor: const Color(0x5538BDF8),
                                              onPressed: () => _bulkAssign(t.name),
                                            ),
                                          ),
                                          if (t.total == 0) ...[
                                            const SizedBox(width: 6),
                                            NovaIconButton(
                                              icon: Icons.delete_outline_rounded,
                                              color: NovaColors.offline,
                                              onTap: () async {
                                                await NovaDb.instance.deleteTower(t.name);
                                                _load();
                                              },
                                            ),
                                          ],
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
