import 'package:flutter/material.dart';
import '../../core/mikrotik/mikrotik_client.dart';
import '../../core/storage/nova_db.dart';
import '../../core/theme/nova_theme.dart';

class TowersScreen extends StatefulWidget {
  const TowersScreen({super.key, required this.client});
  final MikrotikClient client;
  @override
  State<TowersScreen> createState() => _TowersState();
}

class _TowersState extends State<TowersScreen> {
  List<String> names = [];
  bool loading = true;

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    final result = await widget.client.command('/ppp/secret/print');
    final fromRouter = result.rows.map((row) =>
      RegExp(r'#tower=([^\s;]+)').firstMatch(row['comment'] ?? '')?.group(1) ?? ''
    ).where((name) => name.isNotEmpty);
    final saved = await NovaDb.instance.towers();
    if (!mounted) return;
    setState(() {
      names = {...fromRouter, ...saved}.toList()..sort();
      loading = false;
    });
  }

  Future<void> _add() async {
    final controller = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('إضافة برج'),
        content: TextField(controller: controller, decoration: const InputDecoration(labelText: 'اسم البرج')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('إلغاء')),
          ElevatedButton(onPressed: () async {
            await NovaDb.instance.addTower(controller.text);
            if (dialogContext.mounted) Navigator.pop(dialogContext);
            await _load();
          }, child: const Text('حفظ')),
        ],
      ),
    );
    controller.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('غرفة الأبراج'), actions: [
      IconButton(onPressed: _add, icon: const Icon(Icons.add)),
      IconButton(onPressed: _load, icon: const Icon(Icons.refresh)),
    ]),
    body: loading ? const Center(child: CircularProgressIndicator())
      : names.isEmpty ? const Center(child: Text('لا توجد أبراج مسجلة بعد'))
      : ListView(children: names.map((name) => Card(child: ListTile(
          leading: const Icon(Icons.cell_tower, color: NovaTheme.light),
          title: Text(name),
        ))).toList()),
  );
}
