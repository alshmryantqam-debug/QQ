import 'dart:async';
import 'package:flutter/material.dart';
import '../../core/mikrotik/mikrotik_client.dart';
import '../../core/theme/nova_theme.dart';

class PppoeScreen extends StatefulWidget {
  const PppoeScreen({super.key, required this.client});
  final MikrotikClient client;
  @override
  State<PppoeScreen> createState() => _PppoeState();
}

class _PppoeState extends State<PppoeScreen> {
  List<Map<String, String>> secrets = [];
  Set<String> active = {};
  bool loading = true, sheet = false, fetching = false;
  String filter = 'الكل', query = '';
  Timer? timer;

  @override
  void initState() {
    super.initState();
    _load();
    timer = Timer.periodic(const Duration(seconds: 5), (_) { if (!sheet) _load(); });
  }

  Future<void> _load() async {
    if (fetching) return;
    fetching = true;
    try {
      final activeResult = await widget.client.command('/ppp/active/print');
      final secretResult = await widget.client.command('/ppp/secret/print');
      if (!mounted) return;
      setState(() {
        active = activeResult.rows.map((row) => row['name'] ?? '').toSet();
        secrets = secretResult.rows;
        loading = false;
      });
    } finally {
      fetching = false;
      if (mounted && loading) setState(() => loading = false);
    }
  }

  Color _status(Map<String, String> user) {
    if (user['disabled'] == 'true') return NovaTheme.disabled;
    if (active.contains(user['name'])) return NovaTheme.online;
    final last = user['last-logged-out'] ?? '';
    if (last.isEmpty || last.startsWith('1970')) return NovaTheme.fresh;
    return NovaTheme.offline;
  }

  @override
  void dispose() { timer?.cancel(); super.dispose(); }

  @override
  Widget build(BuildContext context) {
    final rows = secrets.where((user) {
      final name = (user['name'] ?? '').toLowerCase();
      if (!name.contains(query.toLowerCase())) return false;
      if (filter == 'متصل') return active.contains(user['name']);
      if (filter == 'معطّل') return user['disabled'] == 'true';
      if (filter == 'جديد') return _status(user) == NovaTheme.fresh;
      if (filter == 'مقطوع') return !active.contains(user['name']) && user['disabled'] != 'true';
      return true;
    }).toList();

    return Scaffold(
      backgroundColor: NovaTheme.bg,
      appBar: AppBar(title: const Text('البرودباند'), actions: [
        Padding(padding: const EdgeInsetsDirectional.only(end: 5),
          child: Center(child: Directionality(textDirection: TextDirection.ltr, child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(color: const Color(0x2238BDF8), borderRadius: BorderRadius.circular(8)),
            child: const Text('PPPoE', style: TextStyle(color: NovaTheme.cyan, fontSize: 10, fontWeight: FontWeight.w900)))))),
        IconButton(onPressed: _load, icon: const Icon(Icons.refresh_rounded)),
      ]),
      body: SafeArea(bottom: false, child: Column(children: [
        Padding(padding: const EdgeInsets.fromLTRB(13, 8, 13, 10), child: TextField(
          onChanged: (value) => setState(() => query = value),
          decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'بحث عن مشترك'))),
        SizedBox(height: 45, child: ListView(scrollDirection: Axis.horizontal,
          children: ['الكل', 'متصل', 'مقطوع', 'جديد', 'معطّل'].map((value) => Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: ChoiceChip(label: Text(value), selected: filter == value,
              onSelected: (_) => setState(() => filter = value)))).toList())),
        Expanded(child: loading ? const Center(child: CircularProgressIndicator()) : RefreshIndicator(
          color: NovaTheme.light, onRefresh: _load,
          child: ListView.builder(padding: const EdgeInsets.fromLTRB(9, 8, 9, 28),
            physics: const AlwaysScrollableScrollPhysics(), itemCount: rows.length,
            itemBuilder: (context, index) {
              final user = rows[index], name = user['name'] ?? '—';
              final color = _status(user);
              final state = active.contains(name) ? 'شغّال' :
                color == NovaTheme.fresh ? 'جديد' : color == NovaTheme.disabled ? 'معطّل' : 'فاصل';
              return Container(margin: const EdgeInsets.symmetric(vertical: 5),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
                    colors: [Color(0xFF172236), Color(0xFF0B101B)]),
                  borderRadius: BorderRadius.circular(18), border: Border.all(color: color.withValues(alpha: .42)),
                  boxShadow: [BoxShadow(color: color.withValues(alpha: .055), blurRadius: 14)]),
                child: ListTile(contentPadding: const EdgeInsets.symmetric(horizontal: 13, vertical: 6),
                  leading: _speedRing(user, color),
                  title: Text(name, textDirection: TextDirection.ltr,
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 14)),
                  subtitle: Padding(padding: const EdgeInsets.only(top: 4),
                    child: Text(user['profile'] ?? 'بدون باقة', style: const TextStyle(color: Colors.white54, fontSize: 11))),
                  trailing: Container(padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                    decoration: BoxDecoration(color: color.withValues(alpha: .13), borderRadius: BorderRadius.circular(20)),
                    child: Text(state, style: TextStyle(color: color, fontSize: 10, fontWeight: FontWeight.w900))),
                  onTap: () => _details(user)));
            }))),
      ])),
    );
  }

  Widget _speedRing(Map<String, String> user, Color color) {
    final speed = RegExp(r'(\\d+)').firstMatch(user['profile'] ?? '')?.group(1);
    return SizedBox(width: 49, height: 49, child: Stack(alignment: Alignment.center, children: [
      CircularProgressIndicator(value: active.contains(user['name']) ? .82 : .18,
        strokeWidth: 3.2, backgroundColor: Colors.white10, valueColor: AlwaysStoppedAnimation(color)),
      Column(mainAxisSize: MainAxisSize.min, children: [
        Text(speed ?? '—', style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w900)),
        const Text('MB', style: TextStyle(color: Colors.white38, fontSize: 7)),
      ]),
    ]));
  }

  Future<void> _details(Map<String, String> user) async {
    sheet = true;
    final name = user['name'] ?? '';
    await showModalBottomSheet<void>(context: context, backgroundColor: const Color(0xFF141B2B),
      builder: (sheetContext) => SafeArea(child: Padding(padding: const EdgeInsets.all(18),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(name, textDirection: TextDirection.ltr, style: const TextStyle(fontSize: 20, color: NovaTheme.light)),
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 8, children: [
            OutlinedButton(onPressed: () async {
              final id = user['.id']; if (id == null) return;
              final result = await widget.client.command('/ppp/active/remove', {'numbers': id});
              if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(result.ok ? 'تم فصل الجلسة' : result.error ?? 'فشل')));
              await _load();
            }, child: const Text('قطع الجلسة')),
            OutlinedButton(onPressed: () async {
              final id = user['.id']; if (id == null) return;
              final result = await widget.client.command('/ppp/secret/set',
                {'numbers': id, 'disabled': user['disabled'] == 'true' ? 'false' : 'true'});
              if (!result.ok && mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(result.error ?? 'فشل')));
              await _load(); if (sheetContext.mounted) Navigator.pop(sheetContext);
            }, child: Text(user['disabled'] == 'true' ? 'تفعيل' : 'تعطيل')),
            OutlinedButton(onPressed: () async {
              final confirmed = await showDialog<bool>(context: sheetContext,
                builder: (dialogContext) => AlertDialog(title: const Text('حذف الحساب؟'),
                  content: Text('سيتم حذف $name من الراوتر.'),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('إلغاء')),
                    TextButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('حذف')),
                  ]));
              if (confirmed == true) {
                final id = user['.id'];
                if (id != null) {
                  await widget.client.command('/ppp/active/remove', {'numbers': id});
                  final result = await widget.client.command('/ppp/secret/remove', {'numbers': id});
                  if (!result.ok && mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(result.error ?? 'فشل الحذف')));
                  await _load();
                }
              }
              if (sheetContext.mounted) Navigator.pop(sheetContext);
            }, child: const Text('حذف')),
          ]),
        ]))));
    sheet = false;
  }
}
