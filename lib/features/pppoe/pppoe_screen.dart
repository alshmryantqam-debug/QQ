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
      appBar: AppBar(title: const Text('البرودباند PPPoE'), actions: [
        IconButton(onPressed: _load, icon: const Icon(Icons.refresh)),
      ]),
      body: Column(children: [
        Padding(padding: const EdgeInsets.all(12), child: TextField(
          onChanged: (value) => setState(() => query = value),
          decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'بحث عن مشترك'),
        )),
        SizedBox(height: 45, child: ListView(
          scrollDirection: Axis.horizontal,
          children: ['الكل', 'متصل', 'مقطوع', 'جديد', 'معطّل'].map((value) => Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: ChoiceChip(label: Text(value), selected: filter == value, onSelected: (_) => setState(() => filter = value)),
          )).toList(),
        )),
        Expanded(child: loading ? const Center(child: CircularProgressIndicator()) : RefreshIndicator(
          onRefresh: _load,
          child: ListView.builder(
            physics: const AlwaysScrollableScrollPhysics(),
            itemCount: rows.length,
            itemBuilder: (context, index) {
              final user = rows[index];
              final name = user['name'] ?? '—';
              final color = _status(user);
              final state = active.contains(name) ? 'شغّال' : color == NovaTheme.fresh ? 'جديد' : color == NovaTheme.disabled ? 'معطّل' : 'فاصل';
              return Card(child: ListTile(
                leading: Container(width: 5, height: 44, color: color),
                title: Text(name, textDirection: TextDirection.ltr),
                subtitle: Text(user['profile'] ?? 'بدون باقة'),
                trailing: Text(state, style: TextStyle(color: color)),
                onTap: () => _details(user),
              ));
            },
          ),
        )),
      ]),
    );
  }

  Future<void> _details(Map<String, String> user) async {
    sheet = true;
    final name = user['name'] ?? '';
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF141B2B),
      builder: (sheetContext) => SafeArea(child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(name, textDirection: TextDirection.ltr, style: const TextStyle(fontSize: 20, color: NovaTheme.light)),
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 8, children: [
            OutlinedButton(onPressed: () async {
              final id = user['.id'];
              if (id == null) return;
              final result = await widget.client.command('/ppp/active/remove', {'numbers': id});
              if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(result.ok ? 'تم فصل الجلسة' : result.error ?? 'فشل')));
              await _load();
            }, child: const Text('قطع الجلسة')),
            OutlinedButton(onPressed: () async {
              final id = user['.id'];
              if (id == null) return;
              final result = await widget.client.command('/ppp/secret/set', {
                'numbers': id, 'disabled': user['disabled'] == 'true' ? 'false' : 'true',
              });
              if (!result.ok && mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(result.error ?? 'فشل')));
              await _load();
              if (sheetContext.mounted) Navigator.pop(sheetContext);
            }, child: Text(user['disabled'] == 'true' ? 'تفعيل' : 'تعطيل')),
            OutlinedButton(onPressed: () async {
              final confirmed = await showDialog<bool>(
                context: sheetContext,
                builder: (dialogContext) => AlertDialog(
                  title: const Text('حذف الحساب؟'),
                  content: Text('سيتم حذف $name من الراوتر.'),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('إلغاء')),
                    TextButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('حذف')),
                  ],
                ),
              );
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
        ]),
      )),
    );
    sheet = false;
  }
}
