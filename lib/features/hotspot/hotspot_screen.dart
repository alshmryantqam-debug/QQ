import 'dart:async';
import 'dart:math' show Random;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/mikrotik/mikrotik_client.dart';
import '../../core/theme/nova_theme.dart';
import '../../core/utils/router_parsers.dart';

/// NOVA Hotspot Studio. Fast first paint, staged RouterOS reads and lazy tabs.
class HotspotScreen extends StatefulWidget {
  final bool autoLoad;
  const HotspotScreen({super.key, this.autoLoad = true});

  @override
  State<HotspotScreen> createState() => _HotspotScreenState();
}

enum _Tab { vouchers, active, profiles, devices }

class _Voucher {
  const _Voucher(this.id, this.name, this.password, this.profile, this.comment,
      this.disabled, this.uptime, this.limitUptime, this.rx, this.tx, this.limitBytes, this.ip);
  final String id, name, password, profile, comment, uptime, limitUptime, ip;
  final bool disabled;
  final double rx, tx, limitBytes;
  double get used => rx + tx;
  bool get online => ip.isNotEmpty;
  bool get expired => (limitBytes > 0 && used >= limitBytes) ||
      (parseDurationSeconds(limitUptime) > 0 &&
       parseDurationSeconds(uptime) >= parseDurationSeconds(limitUptime));
  bool get fresh => !disabled && !online && !expired &&
      parseDurationSeconds(uptime) == 0 && used < 1024;
  String get status => disabled ? 'معطّل' : online ? 'متصل' : expired ? 'منتهي' : fresh ? 'جديد' : 'مستخدم';
  Color get color => disabled ? NovaColors.disabled : online ? NovaColors.online :
      expired ? NovaColors.offline : fresh ? NovaColors.fresh : NovaColors.sky;
}

class _Session {
  const _Session(this.id, this.user, this.ip, this.mac, this.uptime, this.rx, this.tx);
  final String id, user, ip, mac, uptime;
  final double rx, tx;
}

class _Profile {
  const _Profile(this.id, this.name, this.rate, this.shared, this.timeout, this.pool);
  final String id, name, rate, shared, timeout, pool;
}

class _Binding {
  const _Binding(this.id, this.mac, this.ip, this.type, this.comment, this.disabled);
  final String id, mac, ip, type, comment;
  final bool disabled;
}

class _Host {
  const _Host(this.mac, this.ip, this.authorized, this.bypassed, this.bytes);
  final String mac, ip;
  final bool authorized, bypassed;
  final double bytes;
}

class _HotspotScreenState extends State<HotspotScreen> with WidgetsBindingObserver {
  _Tab _tab = _Tab.vouchers;
  final _search = TextEditingController();
  Timer? _debounce, _activeTimer;
  int _generation = 0;
  bool _loading = false, _loadingActive = false, _loadingProfiles = false, _loadingDevices = false;
  bool _usersReady = false, _activeReady = false, _profilesReady = false, _devicesReady = false, _busy = false;
  String _error = '', _query = '', _filter = 'الكل';
  List<_Voucher> _users = const [];
  List<_Session> _sessions = const [];
  List<_Profile> _profiles = const [];
  List<_Host> _hosts = const [];
  List<_Binding> _bindings = const [];

  static const _filters = ['الكل', 'جديد', 'متصل', 'مستخدم', 'منتهي', 'معطّل'];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.autoLoad) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _refresh();
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _debounce?.cancel();
    _activeTimer?.cancel();
    _search.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _activeTimer?.cancel();
      _activeTimer = null;
    } else {
      _syncTimer();
    }
  }

  Future<void> _refresh() async {
    if (_loading) return;
    final token = ++_generation;
    setState(() { _loading = true; _error = ''; });
    try {
      final r = await MikroTikClient.instance.command(
        '/ip/hotspot/user/print',
        {'.proplist': '.id,name,password,profile,comment,uptime,limit-uptime,bytes-in,bytes-out,limit-bytes-total,disabled,default,dynamic'},
        const Duration(seconds: 12),
      );
      if (!mounted || token != _generation) return;
      if (!r.ok) {
        setState(() { _error = r.error; _loading = false; _usersReady = false; });
        return;
      }
      final users = <_Voucher>[];
      for (final row in r.rows) {
        if (isRouterTrue(row['default']) || isRouterTrue(row['dynamic'])) continue;
        final name = (row['name'] ?? '').trim();
        if (name.isEmpty) continue;
        users.add(_Voucher(
          row['.id'] ?? '', name, row['password'] ?? '', row['profile'] ?? 'default',
          row['comment'] ?? '', isRouterTrue(row['disabled']), row['uptime'] ?? '',
          row['limit-uptime'] ?? '', parseNum(row['bytes-in']), parseNum(row['bytes-out']),
          parseNum(row['limit-bytes-total']), '',
        ));
      }
      users.sort((a, b) => a.name.compareTo(b.name));
      setState(() { _users = users; _usersReady = true; _loading = false; });
      // Do not wait for secondary tables before showing the usable voucher list.
      unawaited(_loadSecondary(token));
    } catch (e) {
      if (!mounted || token != _generation) return;
      setState(() { _error = e.toString(); _loading = false; });
    }
  }

  Future<void> _loadSecondary(int token) async {
    try {
      final r = await MikroTikClient.instance.command(
        '/ip/hotspot/active/print',
        {'.proplist': '.id,user,address,mac-address,uptime,bytes-in,bytes-out'},
        const Duration(seconds: 8),
      );
      if (!mounted || token != _generation) return;
      if (r.ok) {
        final sessions = r.rows.map((x) => _Session(
          x['.id'] ?? '', x['user'] ?? '', x['address'] ?? '',
          (x['mac-address'] ?? '').toUpperCase(), x['uptime'] ?? '',
          parseNum(x['bytes-in']), parseNum(x['bytes-out']),
        )).toList(growable: false);
        final ipMap = <String, String>{for (final s in sessions) s.user: s.ip};
        setState(() {
          _sessions = sessions;
          _activeReady = true;
          _users = _users.map((u) => _Voucher(
            u.id, u.name, u.password, u.profile, u.comment, u.disabled,
            u.uptime, u.limitUptime, u.rx, u.tx, u.limitBytes, ipMap[u.name] ?? '',
          )).toList(growable: false);
        });
      }
      await _loadProfiles(token);
    } catch (_) {
      // Secondary tables never block the already rendered voucher list.
    }
    if (_tab == _Tab.devices) unawaited(_loadDevices(token));
  }

  Future<void> _loadProfiles([int? token]) async {
    if (_loadingProfiles) return;
    final expected = token ?? _generation;
    setState(() => _loadingProfiles = true);
    try {
      final r = await MikroTikClient.instance.command(
        '/ip/hotspot/user/profile/print',
        {'.proplist': '.id,name,rate-limit,shared-users,session-timeout,address-pool'},
        const Duration(seconds: 8),
      );
      if (!mounted || expected != _generation) return;
      if (r.ok) {
        setState(() {
          _profiles = r.rows.where((x) => (x['name'] ?? '').isNotEmpty).map((x) => _Profile(
            x['.id'] ?? '', x['name'] ?? '', x['rate-limit'] ?? '',
            x['shared-users'] ?? '1', x['session-timeout'] ?? '', x['address-pool'] ?? 'none',
          )).toList(growable: false);
          _profilesReady = true;
        });
      }
    } catch (_) {
      // User can retry from the profiles tab.
    } finally {
      if (mounted && expected == _generation) setState(() => _loadingProfiles = false);
    }
  }

  Future<void> _loadDevices([int? token]) async {
    if (_loadingDevices) return;
    final expected = token ?? _generation;
    setState(() => _loadingDevices = true);
    try {
      final hosts = await MikroTikClient.instance.command(
        '/ip/hotspot/host/print',
        {'.proplist': 'mac-address,address,bytes-in,bytes-out,authorized,bypassed'},
        const Duration(seconds: 8),
      );
      if (!mounted || expected != _generation) return;
      final bindings = await MikroTikClient.instance.command(
        '/ip/hotspot/ip-binding/print',
        {'.proplist': '.id,mac-address,address,type,comment,disabled'},
        const Duration(seconds: 8),
      );
      if (!mounted || expected != _generation) return;
      setState(() {
        if (hosts.ok) _hosts = hosts.rows.map((x) => _Host(
          (x['mac-address'] ?? '').toUpperCase(), x['address'] ?? '',
          isRouterTrue(x['authorized']), isRouterTrue(x['bypassed']),
          parseNum(x['bytes-in']) + parseNum(x['bytes-out']),
        )).toList(growable: false);
        if (bindings.ok) _bindings = bindings.rows.map((x) => _Binding(
          x['.id'] ?? '', (x['mac-address'] ?? '').toUpperCase(),
          x['address'] ?? '', (x['type'] ?? 'regular').toLowerCase(),
          x['comment'] ?? '', isRouterTrue(x['disabled']),
        )).toList(growable: false);
        _devicesReady = hosts.ok || bindings.ok;
        _loadingDevices = false;
      });
    } catch (_) {
      if (mounted && expected == _generation) setState(() => _loadingDevices = false);
    }
  }

  void _switchTab(_Tab next) {
    if (_tab == next) return;
    setState(() => _tab = next);
    _syncTimer();
    if (next == _Tab.active && !_activeReady) unawaited(_pollActive());
    if (next == _Tab.profiles && !_profilesReady) unawaited(_loadProfiles());
    if (next == _Tab.devices && !_devicesReady) unawaited(_loadDevices());
  }

  void _syncTimer() {
    _activeTimer?.cancel();
    _activeTimer = null;
    if (_tab == _Tab.active && mounted) {
      _activeTimer = Timer.periodic(const Duration(seconds: 5), (_) {
        if (mounted && !_loadingActive) unawaited(_pollActive());
      });
    }
  }

  Future<void> _pollActive() async {
    if (_loadingActive) return;
    setState(() => _loadingActive = true);
    try {
      final r = await MikroTikClient.instance.command(
        '/ip/hotspot/active/print',
        {'.proplist': '.id,user,address,mac-address,uptime,bytes-in,bytes-out'},
        const Duration(seconds: 7),
      );
      if (!mounted) return;
      if (r.ok) setState(() {
        _sessions = r.rows.map((x) => _Session(
          x['.id'] ?? '', x['user'] ?? '', x['address'] ?? '',
          (x['mac-address'] ?? '').toUpperCase(), x['uptime'] ?? '',
          parseNum(x['bytes-in']), parseNum(x['bytes-out']),
        )).toList(growable: false);
        _activeReady = true;
      });
    } catch (_) {
      // Keep last good snapshot during short disconnects.
    } finally {
      if (mounted) setState(() => _loadingActive = false);
    }
  }

  void _searchChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 220), () {
      if (mounted) setState(() => _query = value.trim().toLowerCase());
    });
  }

  List<_Voucher> get _visibleUsers => _users.where((u) {
    final text = (u.name + ' ' + u.password + ' ' + u.profile + ' ' + u.comment + ' ' + u.ip).toLowerCase();
    if (_query.isNotEmpty && !text.contains(_query)) return false;
    switch (_filter) {
      case 'جديد': return u.fresh;
      case 'متصل': return u.online;
      case 'مستخدم': return !u.disabled && !u.online && !u.expired && !u.fresh;
      case 'منتهي': return u.expired;
      case 'معطّل': return u.disabled;
      default: return true;
    }
  }).toList(growable: false);

  int _count(String kind) => _users.where((u) {
    if (kind == 'online') return u.online;
    if (kind == 'fresh') return u.fresh;
    if (kind == 'expired') return u.expired;
    return true;
  }).length;

  Future<void> _command(String path, Map<String, String> params, String success) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final r = await MikroTikClient.instance.command(path, params, const Duration(seconds: 10));
      if (!mounted) return;
      showNovaToast(context, r.ok ? success : r.error, error: !r.ok);
      if (r.ok) {
        await _refresh();
        if (_tab == _Tab.devices) await _loadDevices();
      }
    } catch (e) {
      if (mounted) showNovaToast(context, 'تعذر تنفيذ العملية: ' + e.toString(), error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _confirm(String title, String body) async {
    return await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: NovaColors.surface,
        title: Text(title, style: const TextStyle(color: NovaColors.text, fontWeight: FontWeight.w800)),
        content: Text(body, style: const TextStyle(color: NovaColors.textSub, height: 1.5)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('إلغاء')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: NovaColors.offline, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('تأكيد'),
          ),
        ],
      ),
    ) ?? false;
  }

  Future<void> _voucherActions(_Voucher u) async {
    await showModalBottomSheet<void>(
      context: context, backgroundColor: Colors.transparent, isScrollControlled: true,
      builder: (ctx) => _Sheet(title: u.name, subtitle: 'الباقة: ' + u.profile + ' • الحالة: ' + u.status, children: [
        _Action(icon: Icons.copy_rounded, title: 'نسخ بيانات الدخول', onTap: () async {
          final value = u.password.isEmpty || u.password == u.name ? u.name : u.name + '\n' + u.password;
          await Clipboard.setData(ClipboardData(text: value));
          if (ctx.mounted) Navigator.pop(ctx);
          if (mounted) showNovaToast(context, 'تم نسخ بيانات الكرت');
        }),
        _Action(icon: Icons.restart_alt_rounded, title: 'تصفير العدادات', onTap: () {
          Navigator.pop(ctx);
          _command('/ip/hotspot/user/reset-counters', {'.id': u.id}, 'تم تصفير العدادات');
        }),
        _Action(icon: u.disabled ? Icons.play_arrow_rounded : Icons.pause_rounded, title: u.disabled ? 'تفعيل الكرت' : 'تعطيل الكرت', onTap: () {
          Navigator.pop(ctx);
          _command('/ip/hotspot/user/set', {'.id': u.id, 'disabled': u.disabled ? 'no' : 'yes'}, 'تم تحديث حالة الكرت');
        }),
        _Action(icon: Icons.phonelink_erase_rounded, title: 'فك ارتباط MAC', onTap: () {
          Navigator.pop(ctx);
          _command('/ip/hotspot/user/set', {'.id': u.id, 'mac-address': '00:00:00:00:00:00'}, 'تم فك ارتباط MAC');
        }),
        _Action(icon: Icons.delete_outline_rounded, title: 'حذف الكرت نهائياً', danger: true, onTap: () async {
          Navigator.pop(ctx);
          if (await _confirm('حذف الحساب؟', 'سيتم حذف الكرت من الراوتر نهائياً.')) {
            _command('/ip/hotspot/user/remove', {'.id': u.id}, 'تم حذف الكرت');
          }
        }),
      ]),
    );
  }

  Future<void> _createVoucher() async {
    if (!_profilesReady) await _loadProfiles();
    if (!mounted) return;
    final name = TextEditingController(), pass = TextEditingController();
    String profile = _profiles.isEmpty ? 'default' : _profiles.first.name;
    bool saving = false;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setDialog) => AlertDialog(
        backgroundColor: NovaColors.surface,
        title: const Text('إنشاء كرت جديد', style: TextStyle(color: NovaColors.goldLight, fontWeight: FontWeight.w800)),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          _Field(controller: name, label: 'اسم المستخدم', ltr: true),
          const SizedBox(height: 10),
          _Field(controller: pass, label: 'كلمة المرور (اختياري)', ltr: true),
          const SizedBox(height: 10),
          DropdownButtonFormField<String>(
            value: profile, dropdownColor: NovaColors.surface,
            decoration: const InputDecoration(labelText: 'الباقة'),
            items: (_profiles.isEmpty ? ['default'] : _profiles.map((p) => p.name).toList())
                .map((p) => DropdownMenuItem(value: p, child: Text(p))).toList(),
            onChanged: (v) => setDialog(() => profile = v ?? 'default'),
          ),
        ]),
        actions: [
          TextButton(onPressed: saving ? null : () => Navigator.pop(ctx), child: const Text('إلغاء')),
          FilledButton(
            onPressed: saving ? null : () async {
              final code = name.text.trim();
              if (code.isEmpty) { showNovaToast(ctx, 'أدخل اسم المستخدم', error: true); return; }
              setDialog(() => saving = true);
              final r = await MikroTikClient.instance.command('/ip/hotspot/user/add', {
                'name': code, 'password': pass.text.trim().isEmpty ? code : pass.text.trim(), 'profile': profile,
              }, const Duration(seconds: 10));
              if (!ctx.mounted) return;
              if (r.ok) {
                Navigator.pop(ctx);
                showNovaToast(context, 'تم إنشاء الكرت ' + code);
                unawaited(_refresh());
              } else {
                setDialog(() => saving = false);
                showNovaToast(ctx, r.error, error: true);
              }
            },
            style: FilledButton.styleFrom(backgroundColor: NovaColors.gold, foregroundColor: NovaColors.goldTextDark),
            child: saving ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('إنشاء'),
          ),
        ],
      )),
    );
    name.dispose(); pass.dispose();
  }

  Future<void> _createBatchVouchers() async {
    if (!_usersReady) await _refresh();
    if (!mounted || !_usersReady) {
      if (mounted) showNovaToast(context, 'حمّل بيانات الراوتر أولاً ثم أعد المحاولة', error: true);
      return;
    }
    if (!_profilesReady) await _loadProfiles();
    if (!mounted) return;

    final count = TextEditingController(text: '25');
    final prefix = TextEditingController(text: 'N');
    String profile = _profiles.isEmpty ? 'default' : _profiles.first.name;
    int created = 0;
    int attempted = 0;
    bool running = false;
    String resultText = 'جاهز لإنشاء دفعة جديدة';
    final random = Random.secure();

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setDialog) => PopScope(
        canPop: !running,
        child: AlertDialog(
          backgroundColor: NovaColors.surface,
          title: const Text('مصنع الكروت الجماعي', style: TextStyle(color: NovaColors.goldLight, fontWeight: FontWeight.w900)),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('إنشاء أكواد فريدة مباشرة على الراوتر، مع متابعة التقدم دون تجميد الشاشة.', style: TextStyle(color: NovaColors.textSub, fontSize: 11, height: 1.5)),
            const SizedBox(height: 13),
            Row(children: [
              Expanded(child: _Field(controller: count, label: 'عدد الكروت (1–500)', keyboard: TextInputType.number, ltr: true)),
              const SizedBox(width: 8),
              Expanded(child: _Field(controller: prefix, label: 'بادئة الكرت', ltr: true)),
            ]),
            const SizedBox(height: 10),
            DropdownButtonFormField<String>(
              value: profile,
              dropdownColor: NovaColors.surface,
              decoration: const InputDecoration(labelText: 'الباقة المطبّقة'),
              items: (_profiles.isEmpty ? ['default'] : _profiles.map((p) => p.name).toList())
                  .map((p) => DropdownMenuItem(value: p, child: Text(p))).toList(),
              onChanged: running ? null : (v) => setDialog(() => profile = v ?? 'default'),
            ),
            const SizedBox(height: 14),
            if (running) ...[
              LinearProgressIndicator(value: int.tryParse(count.text) == 0 ? null : attempted / (int.tryParse(count.text) ?? 1), color: NovaColors.gold, backgroundColor: NovaColors.border),
              const SizedBox(height: 8),
            ],
            Text(resultText, style: const TextStyle(color: NovaColors.goldLight, fontSize: 11, fontWeight: FontWeight.w700)),
          ]),
          actions: [
            TextButton(
              onPressed: running ? null : () => Navigator.pop(ctx),
              child: const Text('إغلاق'),
            ),
            FilledButton.icon(
              onPressed: running ? null : () async {
                final total = int.tryParse(count.text.trim());
                final tag = prefix.text.trim();
                if (total == null || total < 1 || total > 500) {
                  showNovaToast(ctx, 'العدد يجب أن يكون بين 1 و500', error: true);
                  return;
                }
                if (!RegExp(r'^[A-Za-z0-9._-]{0,12}
    final name = TextEditingController(text: old?.name ?? '');
    final rate = TextEditingController(text: old?.rate ?? '4M/4M');
    final shared = TextEditingController(text: old?.shared ?? '1');
    final timeout = TextEditingController(text: old?.timeout ?? '');
    bool saving = false;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setDialog) => AlertDialog(
        backgroundColor: NovaColors.surface,
        title: Text(old == null ? 'باقة جديدة' : 'تعديل الباقة', style: const TextStyle(color: NovaColors.goldLight, fontWeight: FontWeight.w800)),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          _Field(controller: name, label: 'اسم الباقة'),
          const SizedBox(height: 9),
          _Field(controller: rate, label: 'السرعة RX/TX', ltr: true),
          const SizedBox(height: 9),
          _Field(controller: shared, label: 'عدد الأجهزة', ltr: true, keyboard: TextInputType.number),
          const SizedBox(height: 9),
          _Field(controller: timeout, label: 'مدة الجلسة مثل 1d أو 2h', ltr: true),
        ]),
        actions: [
          TextButton(onPressed: saving ? null : () => Navigator.pop(ctx), child: const Text('إلغاء')),
          FilledButton(
            onPressed: saving ? null : () async {
              final n = name.text.trim();
              if (n.isEmpty) { showNovaToast(ctx, 'أدخل اسم الباقة', error: true); return; }
              setDialog(() => saving = true);
              final params = <String, String>{
                'name': n, 'rate-limit': rate.text.trim(),
                'shared-users': shared.text.trim().isEmpty ? '1' : shared.text.trim(),
                if (timeout.text.trim().isNotEmpty) 'session-timeout': timeout.text.trim(),
              };
              final r = old == null
                  ? await MikroTikClient.instance.command('/ip/hotspot/user/profile/add', params)
                  : await MikroTikClient.instance.command('/ip/hotspot/user/profile/set', {'.id': old.id, ...params});
              if (!ctx.mounted) return;
              if (r.ok) {
                Navigator.pop(ctx);
                showNovaToast(context, 'تم حفظ الباقة');
                unawaited(_loadProfiles());
              } else {
                setDialog(() => saving = false);
                showNovaToast(ctx, r.error, error: true);
              }
            },
            style: FilledButton.styleFrom(backgroundColor: NovaColors.gold, foregroundColor: NovaColors.goldTextDark),
            child: saving ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('حفظ'),
          ),
        ],
      )),
    );
    name.dispose(); rate.dispose(); shared.dispose(); timeout.dispose();
  }

  Future<void> _addBinding() async {
    final mac = TextEditingController(), ip = TextEditingController(), note = TextEditingController();
    String type = 'bypassed';
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setDialog) => AlertDialog(
        backgroundColor: NovaColors.surface,
        title: const Text('إضافة استثناء أو حظر', style: TextStyle(color: NovaColors.goldLight, fontWeight: FontWeight.w800)),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'bypassed', label: Text('VIP'), icon: Icon(Icons.verified_user_rounded)),
              ButtonSegment(value: 'blocked', label: Text('حظر'), icon: Icon(Icons.block_rounded)),
            ],
            selected: {type}, onSelectionChanged: (v) => setDialog(() => type = v.first),
          ),
          const SizedBox(height: 10),
          _Field(controller: mac, label: 'MAC Address', ltr: true),
          const SizedBox(height: 8),
          _Field(controller: ip, label: 'IP Address (اختياري)', ltr: true),
          const SizedBox(height: 8),
          _Field(controller: note, label: 'ملاحظة'),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
          FilledButton(
            onPressed: () async {
              final m = mac.text.trim().toUpperCase(), address = ip.text.trim();
              if (m.isEmpty && address.isEmpty) { showNovaToast(ctx, 'أدخل MAC أو IP', error: true); return; }
              final params = <String, String>{
                'type': type, if (m.isNotEmpty) 'mac-address': m,
                if (address.isNotEmpty) 'address': address,
                if (note.text.trim().isNotEmpty) 'comment': note.text.trim(),
              };
              final r = await MikroTikClient.instance.command('/ip/hotspot/ip-binding/add', params);
              if (!ctx.mounted) return;
              if (r.ok) {
                Navigator.pop(ctx);
                showNovaToast(context, 'تم حفظ القاعدة');
                unawaited(_loadDevices());
              } else { showNovaToast(ctx, r.error, error: true); }
            },
            style: FilledButton.styleFrom(backgroundColor: NovaColors.gold, foregroundColor: NovaColors.goldTextDark),
            child: const Text('حفظ على الراوتر'),
          ),
        ],
      )),
    );
    mac.dispose(); ip.dispose(); note.dispose();
  }

  Future<void> _kick(_Session s) async {
    if (!await _confirm('فصل الجلسة؟', 'سيتم فصل ' + s.user + ' عن الشبكة الآن.')) return;
    await _command('/ip/hotspot/active/remove', {'.id': s.id}, 'تم فصل الجلسة');
    if (mounted) unawaited(_pollActive());
  }

  @override
  Widget build(BuildContext context) {
    final users = _visibleUsers;
    return Scaffold(
      backgroundColor: NovaColors.bg,
      body: SafeArea(child: Column(children: [
        _header(),
        _summary(),
        _tabs(),
        Expanded(child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 170),
          child: _tab == _Tab.vouchers ? _voucherPanel(users, key: const ValueKey('vouchers')) :
            _tab == _Tab.active ? _activePanel(key: const ValueKey('active')) :
            _tab == _Tab.profiles ? _profilePanel(key: const ValueKey('profiles')) :
            _devicePanel(key: const ValueKey('devices')),
        )),
      ])),
      floatingActionButton: _tab == _Tab.vouchers
          ? FloatingActionButton.extended(onPressed: _busy ? null : _createVoucher, backgroundColor: NovaColors.gold, foregroundColor: NovaColors.goldTextDark, icon: const Icon(Icons.add_rounded), label: const Text('كرت جديد'))
          : _tab == _Tab.profiles
              ? FloatingActionButton.extended(onPressed: _createProfile, backgroundColor: NovaColors.gold, foregroundColor: NovaColors.goldTextDark, icon: const Icon(Icons.add_rounded), label: const Text('باقة جديدة'))
              : _tab == _Tab.devices
                  ? FloatingActionButton.extended(onPressed: _addBinding, backgroundColor: NovaColors.gold, foregroundColor: NovaColors.goldTextDark, icon: const Icon(Icons.add_moderator_rounded), label: const Text('قاعدة جهاز'))
                  : null,
    );
  }

  Widget _header() => Padding(
    padding: const EdgeInsets.fromLTRB(15, 8, 15, 9),
    child: Row(children: [
      Container(width: 43, height: 43, decoration: BoxDecoration(gradient: NovaColors.goldGradient, borderRadius: BorderRadius.circular(14)),
        child: const Icon(Icons.wifi_tethering_rounded, color: NovaColors.goldTextDark, size: 23)),
      const SizedBox(width: 10),
      const Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('NOVA HOTSPOT', style: TextStyle(color: NovaColors.goldLight, fontSize: 9, letterSpacing: 2, fontWeight: FontWeight.w900)),
        SizedBox(height: 2),
        Text('إدارة الهوتسبوت', style: TextStyle(color: NovaColors.text, fontSize: 18, fontWeight: FontWeight.w900)),
      ])),
      IconButton(tooltip: 'مصنع الكروت الجماعي', onPressed: _loading ? null : _createBatchVouchers, icon: const Icon(Icons.auto_awesome_rounded, color: NovaColors.goldLight)),
      IconButton(tooltip: 'تحديث', onPressed: _loading ? null : _refresh, icon: Icon(Icons.refresh_rounded, color: _loading ? NovaColors.muted : NovaColors.goldLight)),
      IconButton(tooltip: 'رجوع', onPressed: () => Navigator.maybePop(context), icon: const Icon(Icons.arrow_forward_rounded, color: NovaColors.textSub)),
    ]),
  );

  Widget _summary() => Container(
    margin: const EdgeInsets.fromLTRB(14, 0, 14, 11),
    padding: const EdgeInsets.all(13),
    decoration: BoxDecoration(
      gradient: const LinearGradient(begin: Alignment.topRight, end: Alignment.bottomLeft, colors: [Color(0xFF211B10), Color(0xFF15161C), Color(0xFF0D0E13)]),
      borderRadius: BorderRadius.circular(21), border: Border.all(color: NovaColors.borderStrong),
    ),
    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        const Expanded(child: Text('مركز التحكم', style: TextStyle(color: NovaColors.text, fontWeight: FontWeight.w800, fontSize: 13))),
        _StatusPill(text: _usersReady ? 'البيانات جاهزة' : 'بانتظار البيانات', color: _usersReady ? NovaColors.online : NovaColors.fresh),
      ]),
      const SizedBox(height: 11),
      Row(children: [
        _Metric(value: _users.length.toString(), label: 'كل الكروت', color: NovaColors.goldLight),
        _divider(),
        _Metric(value: _count('online').toString(), label: 'متصل الآن', color: NovaColors.online),
        _divider(),
        _Metric(value: _count('fresh').toString(), label: 'جاهز للبيع', color: NovaColors.sky),
        _divider(),
        _Metric(value: _count('expired').toString(), label: 'منتهي', color: NovaColors.offline),
      ]),
      if (_loading && !_usersReady) ...[
        const SizedBox(height: 10),
        const LinearProgressIndicator(minHeight: 2, color: NovaColors.gold, backgroundColor: Color(0x22FFFFFF)),
        const SizedBox(height: 5),
        const Text('تحميل أولي خفيف… ستظهر الواجهة قبل اكتمال بقية البيانات', style: TextStyle(color: NovaColors.muted, fontSize: 10)),
      ],
    ]),
  );

  Widget _divider() => Container(width: 1, height: 31, margin: const EdgeInsets.symmetric(horizontal: 3), color: NovaColors.border);

  Widget _tabs() {
    const tabs = [
      (_Tab.vouchers, 'الكروت', Icons.confirmation_number_rounded),
      (_Tab.active, 'المتصلون', Icons.wifi_rounded),
      (_Tab.profiles, 'الباقات', Icons.speed_rounded),
      (_Tab.devices, 'الأجهزة', Icons.devices_rounded),
    ];
    return SizedBox(height: 49, child: ListView.separated(
      padding: const EdgeInsets.symmetric(horizontal: 14), scrollDirection: Axis.horizontal,
      itemCount: tabs.length, separatorBuilder: (_, __) => const SizedBox(width: 7),
      itemBuilder: (_, i) {
        final t = tabs[i], selected = _tab == t.$1;
        return InkWell(
          onTap: () => _switchTab(t.$1), borderRadius: BorderRadius.circular(13),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150), padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: BoxDecoration(gradient: selected ? NovaColors.goldGradient : null, color: selected ? null : NovaColors.surface,
              borderRadius: BorderRadius.circular(13), border: Border.all(color: selected ? Colors.transparent : NovaColors.border)),
            child: Row(children: [
              Icon(t.$3, size: 17, color: selected ? NovaColors.goldTextDark : NovaColors.gold),
              const SizedBox(width: 6),
              Text(t.$2, style: TextStyle(color: selected ? NovaColors.goldTextDark : NovaColors.textSub, fontSize: 12, fontWeight: FontWeight.w800)),
              if (t.$1 == _Tab.active) ...[const SizedBox(width: 6), _StatusPill(text: _sessions.length.toString(), color: selected ? NovaColors.goldTextDark : NovaColors.online)],
            ]),
          ),
        );
      },
    ));
  }

  Widget _voucherPanel(List<_Voucher> users, {Key? key}) => Column(key: key, children: [
    Padding(
      padding: const EdgeInsets.fromLTRB(14, 11, 14, 8),
      child: TextField(
        controller: _search, onChanged: _searchChanged,
        style: const TextStyle(color: NovaColors.text, fontSize: 13),
        decoration: InputDecoration(
          hintText: 'ابحث عن كرت أو كلمة مرور أو باقة…',
          prefixIcon: const Icon(Icons.search_rounded, color: NovaColors.gold),
          suffixIcon: _search.text.isEmpty ? null : IconButton(icon: const Icon(Icons.close_rounded), onPressed: () { _search.clear(); _searchChanged(''); }),
          filled: true, fillColor: NovaColors.surface,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(15), borderSide: const BorderSide(color: NovaColors.border)),
          enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(15), borderSide: const BorderSide(color: NovaColors.border)),
        ),
      ),
    ),
    SizedBox(height: 36, child: ListView.separated(
      padding: const EdgeInsets.symmetric(horizontal: 14), scrollDirection: Axis.horizontal,
      itemCount: _filters.length, separatorBuilder: (_, __) => const SizedBox(width: 6),
      itemBuilder: (_, i) {
        final f = _filters[i], selected = _filter == f;
        return ChoiceChip(
          label: Text(f), selected: selected, onSelected: (_) => setState(() => _filter = f),
          selectedColor: NovaColors.gold, backgroundColor: NovaColors.surface,
          labelStyle: TextStyle(color: selected ? NovaColors.goldTextDark : NovaColors.textSub, fontSize: 10.5, fontWeight: FontWeight.w700),
          side: BorderSide(color: selected ? Colors.transparent : NovaColors.border),
          visualDensity: VisualDensity.compact,
        );
      },
    )),
    const SizedBox(height: 7),
    Expanded(child: _loading && !_usersReady
      ? const _Loading(label: 'تحميل حسابات الهوتسبوت')
      : !_usersReady && _error.isNotEmpty
        ? _Empty(icon: Icons.cloud_off_rounded, title: 'تعذر تحميل البيانات', subtitle: _error, retry: _refresh)
        : users.isEmpty
          ? _Empty(icon: Icons.search_off_rounded, title: _users.isEmpty ? 'لا توجد كروت بعد' : 'لا توجد نتائج مطابقة',
              subtitle: _users.isEmpty ? 'أنشئ أول كرت من الزر بالأسفل.' : 'غيّر عبارة البحث أو الفلتر.', retry: _refresh)
          : ListView.builder(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 88), itemCount: users.length,
              itemBuilder: (_, i) => _VoucherTile(user: users[i], onTap: () => _voucherActions(users[i])),
            )),
  ]);

  Widget _activePanel({Key? key}) => Column(key: key, children: [
    Padding(padding: const EdgeInsets.fromLTRB(16, 10, 16, 7), child: Row(children: [
      const Expanded(child: Text('الجلسات المتصلة مباشرة', style: TextStyle(color: NovaColors.text, fontSize: 13, fontWeight: FontWeight.w800))),
      _StatusPill(text: _sessions.length.toString() + ' جلسة', color: NovaColors.online),
      IconButton(onPressed: _loadingActive ? null : _pollActive, icon: const Icon(Icons.refresh_rounded, color: NovaColors.gold)),
    ])),
    Expanded(child: _loadingActive && !_activeReady ? const _Loading(label: 'قراءة الجلسات') :
      _sessions.isEmpty ? _Empty(icon: Icons.wifi_off_rounded, title: 'لا توجد جلسات نشطة', subtitle: 'ستظهر الاتصالات هنا عند دخول العملاء.', retry: _pollActive) :
      ListView.builder(padding: const EdgeInsets.fromLTRB(14, 0, 14, 20), itemCount: _sessions.length, itemBuilder: (_, i) {
        final s = _sessions[i];
        return _Card(margin: const EdgeInsets.only(bottom: 8), child: Row(children: [
          const _IconBadge(icon: Icons.wifi_rounded, color: NovaColors.online),
          const SizedBox(width: 9),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(s.user, style: const TextStyle(color: NovaColors.text, fontWeight: FontWeight.w800)),
            Text(s.ip + ' • ' + s.mac, textDirection: TextDirection.ltr, style: const TextStyle(color: NovaColors.muted, fontSize: 9.5)),
            Text(fmtUptimeAr(s.uptime) + ' • ' + fmtBytes(s.rx + s.tx), style: const TextStyle(color: NovaColors.textSub, fontSize: 10.5)),
          ])),
          IconButton(onPressed: _busy ? null : () => _kick(s), icon: const Icon(Icons.power_settings_new_rounded, color: NovaColors.offline)),
        ]));
      })),
  ]);

  Widget _profilePanel({Key? key}) => Column(key: key, children: [
    Padding(padding: const EdgeInsets.fromLTRB(16, 10, 16, 7), child: Row(children: [
      const Expanded(child: Text('باقات السرعة والصلاحية', style: TextStyle(color: NovaColors.text, fontSize: 13, fontWeight: FontWeight.w800))),
      _StatusPill(text: _profiles.length.toString() + ' باقة', color: NovaColors.gold),
      IconButton(onPressed: _loadingProfiles ? null : _loadProfiles, icon: const Icon(Icons.refresh_rounded, color: NovaColors.gold)),
    ])),
    Expanded(child: _loadingProfiles && _profiles.isEmpty ? const _Loading(label: 'تحميل الباقات') :
      _profiles.isEmpty ? _Empty(icon: Icons.layers_outlined, title: 'لم تُقرأ الباقات', subtitle: 'تحقق من صلاحيات API ثم أعد المحاولة.', retry: _loadProfiles) :
      ListView.builder(padding: const EdgeInsets.fromLTRB(14, 0, 14, 88), itemCount: _profiles.length, itemBuilder: (_, i) {
        final p = _profiles[i];
        return _Card(margin: const EdgeInsets.only(bottom: 8), child: Row(children: [
          const _IconBadge(icon: Icons.speed_rounded, color: NovaColors.gold),
          const SizedBox(width: 9),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(p.name, style: const TextStyle(color: NovaColors.text, fontWeight: FontWeight.w800)),
            Text(p.rate + ' • ' + p.shared + ' أجهزة • ' + (p.timeout.isEmpty ? 'مفتوح' : p.timeout), textDirection: TextDirection.ltr, style: const TextStyle(color: NovaColors.muted, fontSize: 10)),
          ])),
          IconButton(onPressed: () => _createProfile(p), icon: const Icon(Icons.edit_rounded, color: NovaColors.gold)),
          IconButton(onPressed: p.name == 'default' ? null : () async {
            if (await _confirm('حذف الباقة؟', 'تأكد من عدم وجود حسابات تعتمد عليها.')) {
              await _command('/ip/hotspot/user/profile/remove', {'.id': p.id}, 'تم حذف الباقة');
              unawaited(_loadProfiles());
            }
          }, icon: const Icon(Icons.delete_outline_rounded, color: NovaColors.offline)),
        ]));
      })),
  ]);

  Widget _devicePanel({Key? key}) => Column(key: key, children: [
    Padding(padding: const EdgeInsets.fromLTRB(16, 10, 16, 7), child: Row(children: [
      const Expanded(child: Text('الأجهزة والاستثناءات', style: TextStyle(color: NovaColors.text, fontSize: 13, fontWeight: FontWeight.w800))),
      _StatusPill(text: _hosts.length.toString() + ' جهاز', color: NovaColors.sky),
      const SizedBox(width: 5),
      _StatusPill(text: _bindings.length.toString() + ' قاعدة', color: NovaColors.gold),
      IconButton(onPressed: _loadingDevices ? null : () => _loadDevices(), icon: const Icon(Icons.refresh_rounded, color: NovaColors.gold)),
    ])),
    Expanded(child: _loadingDevices && !_devicesReady ? const _Loading(label: 'قراءة الأجهزة والقواعد') :
      !_devicesReady ? _Empty(icon: Icons.devices_other_rounded, title: 'البيانات غير جاهزة', subtitle: 'أعد قراءة Hosts و IP-Bindings.', retry: _loadDevices) :
      ListView(padding: const EdgeInsets.fromLTRB(14, 0, 14, 24), children: [
        const _Section('الأجهزة المكتشفة'),
        if (_hosts.isEmpty) const _EmptyLine('لا توجد أجهزة حالياً'),
        ..._hosts.map((h) => _Card(margin: const EdgeInsets.only(bottom: 7), child: Row(children: [
          _IconBadge(icon: h.bypassed ? Icons.verified_user_rounded : Icons.devices_rounded, color: h.bypassed ? NovaColors.online : NovaColors.sky),
          const SizedBox(width: 9),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(h.ip.isEmpty ? 'IP غير متاح' : h.ip, textDirection: TextDirection.ltr, style: const TextStyle(color: NovaColors.text, fontWeight: FontWeight.w800)),
            Text(h.mac + ' • ' + (h.authorized ? 'مصرّح' : 'غير مصرّح') + ' • ' + fmtBytes(h.bytes), textDirection: TextDirection.ltr, style: const TextStyle(color: NovaColors.muted, fontSize: 9.5)),
          ])),
          if (h.bypassed) const _StatusPill(text: 'VIP', color: NovaColors.online),
        ]))),
        const SizedBox(height: 9),
        const _Section('قواعد IP-Binding'),
        if (_bindings.isEmpty) const _EmptyLine('لا توجد قواعد استثناء أو حظر'),
        ..._bindings.map((b) => _Card(margin: const EdgeInsets.only(bottom: 7), child: Row(children: [
          _IconBadge(icon: b.type == 'blocked' ? Icons.block_rounded : Icons.verified_user_rounded, color: b.type == 'blocked' ? NovaColors.offline : NovaColors.online),
          const SizedBox(width: 9),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(b.mac.isEmpty ? b.ip : b.mac, textDirection: TextDirection.ltr, style: const TextStyle(color: NovaColors.text, fontWeight: FontWeight.w800)),
            Text(b.type + ' • ' + (b.disabled ? 'معطّل' : 'فعّال') + (b.comment.isEmpty ? '' : ' • ' + b.comment), style: const TextStyle(color: NovaColors.muted, fontSize: 10)),
          ])),
          IconButton(onPressed: () async {
            if (await _confirm('حذف القاعدة؟', 'سيتم حذف IP-Binding من الراوتر.')) {
              await _command('/ip/hotspot/ip-binding/remove', {'.id': b.id}, 'تم حذف القاعدة');
              unawaited(_loadDevices());
            }
          }, icon: const Icon(Icons.delete_outline_rounded, color: NovaColors.offline)),
        ]))),
      ])),
  ]);
}

class _Card extends StatelessWidget {
  const _Card({required this.child, this.margin = EdgeInsets.zero});
  final Widget child;
  final EdgeInsets margin;
  @override
  Widget build(BuildContext context) => Container(
    margin: margin, padding: const EdgeInsets.all(11),
    decoration: BoxDecoration(gradient: NovaColors.cardGradient, borderRadius: BorderRadius.circular(17), border: Border.all(color: NovaColors.border)),
    child: child,
  );
}

class _VoucherTile extends StatelessWidget {
  const _VoucherTile({required this.user, required this.onTap});
  final _Voucher user;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final data = user.limitBytes > 0;
    final time = parseDurationSeconds(user.limitUptime);
    final dataRatio = data ? (user.used / user.limitBytes).clamp(0.0, 1.0) : 0.0;
    final timeRatio = time > 0 ? (parseDurationSeconds(user.uptime) / time).clamp(0.0, 1.0) : 0.0;
    return _Card(margin: const EdgeInsets.only(bottom: 8), child: InkWell(
      onTap: onTap, borderRadius: BorderRadius.circular(12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Container(width: 4, height: 39, decoration: BoxDecoration(color: user.color, borderRadius: BorderRadius.circular(8))),
          const SizedBox(width: 9),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(user.name, textDirection: TextDirection.ltr, style: const TextStyle(color: NovaColors.text, fontSize: 14, fontWeight: FontWeight.w900)),
            Text(user.profile + (user.ip.isEmpty ? '' : ' • ' + user.ip), textDirection: TextDirection.ltr, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: NovaColors.muted, fontSize: 10)),
          ])),
          _StatusPill(text: user.status, color: user.color),
          const SizedBox(width: 3),
          const Icon(Icons.more_horiz_rounded, color: NovaColors.muted),
        ]),
        if (data || time > 0) ...[
          const SizedBox(height: 9),
          Row(children: [
            if (data) Expanded(child: _Bar(label: fmtBytes(user.used) + ' / ' + fmtBytes(user.limitBytes), value: dataRatio, color: dataRatio > .9 ? NovaColors.offline : NovaColors.gold)),
            if (data && time > 0) const SizedBox(width: 10),
            if (time > 0) Expanded(child: _Bar(label: fmtUptimeAr(user.uptime) + ' / ' + fmtUptimeAr(user.limitUptime), value: timeRatio, color: timeRatio > .9 ? NovaColors.offline : NovaColors.sky)),
          ]),
        ],
      ]),
    ));
  }
}

class _Bar extends StatelessWidget {
  const _Bar({required this.label, required this.value, required this.color});
  final String label;
  final double value;
  final Color color;
  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
    Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: NovaColors.muted, fontSize: 9)),
    const SizedBox(height: 4),
    ClipRRect(borderRadius: BorderRadius.circular(20), child: LinearProgressIndicator(value: value, minHeight: 5, color: color, backgroundColor: const Color(0x22FFFFFF))),
  ]);
}

class _Metric extends StatelessWidget {
  const _Metric({required this.value, required this.label, required this.color});
  final String value, label;
  final Color color;
  @override
  Widget build(BuildContext context) => Expanded(child: Column(children: [
    Text(value, style: TextStyle(color: color, fontSize: 18, fontWeight: FontWeight.w900)),
    const SizedBox(height: 3),
    Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: NovaColors.muted, fontSize: 9)),
  ]));
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.text, required this.color});
  final String text;
  final Color color;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
    decoration: BoxDecoration(color: color.withOpacity(.13), borderRadius: BorderRadius.circular(30), border: Border.all(color: color.withOpacity(.3))),
    child: Text(text, style: TextStyle(color: color, fontSize: 9, fontWeight: FontWeight.w800)),
  );
}

class _IconBadge extends StatelessWidget {
  const _IconBadge({required this.icon, required this.color});
  final IconData icon;
  final Color color;
  @override
  Widget build(BuildContext context) => Container(
    width: 37, height: 37, decoration: BoxDecoration(color: color.withOpacity(.12), borderRadius: BorderRadius.circular(12), border: Border.all(color: color.withOpacity(.25))),
    child: Icon(icon, color: color, size: 18),
  );
}

class _Loading extends StatelessWidget {
  const _Loading({required this.label});
  final String label;
  @override
  Widget build(BuildContext context) => Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
    const SizedBox(width: 27, height: 27, child: CircularProgressIndicator(strokeWidth: 2.4, color: NovaColors.gold)),
    const SizedBox(height: 11),
    Text(label, style: const TextStyle(color: NovaColors.textSub, fontSize: 11)),
  ]));
}

class _Empty extends StatelessWidget {
  const _Empty({required this.icon, required this.title, required this.subtitle, required this.retry});
  final IconData icon;
  final String title, subtitle;
  final VoidCallback retry;
  @override
  Widget build(BuildContext context) => Center(child: Padding(
    padding: const EdgeInsets.all(24),
    child: Column(mainAxisSize: MainAxisSize.min, children: [
      Icon(icon, color: NovaColors.gold, size: 36),
      const SizedBox(height: 10),
      Text(title, style: const TextStyle(color: NovaColors.text, fontSize: 14, fontWeight: FontWeight.w800)),
      const SizedBox(height: 5),
      Text(subtitle, textAlign: TextAlign.center, style: const TextStyle(color: NovaColors.muted, fontSize: 11)),
      const SizedBox(height: 10),
      TextButton.icon(onPressed: retry, icon: const Icon(Icons.refresh_rounded), label: const Text('إعادة المحاولة')),
    ]),
  ));
}

class _Section extends StatelessWidget {
  const _Section(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(padding: const EdgeInsets.fromLTRB(2, 8, 2, 8), child: Text(text, style: const TextStyle(color: NovaColors.goldLight, fontSize: 12, fontWeight: FontWeight.w800)));
}

class _EmptyLine extends StatelessWidget {
  const _EmptyLine(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(padding: const EdgeInsets.symmetric(vertical: 12), child: Text(text, textAlign: TextAlign.center, style: const TextStyle(color: NovaColors.muted, fontSize: 10.5)));
}

class _Sheet extends StatelessWidget {
  const _Sheet({required this.title, required this.subtitle, required this.children});
  final String title, subtitle;
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Container(
    padding: EdgeInsets.fromLTRB(17, 14, 17, 18 + MediaQuery.paddingOf(context).bottom),
    decoration: const BoxDecoration(color: NovaColors.surface, borderRadius: BorderRadius.vertical(top: Radius.circular(25)), border: Border(top: BorderSide(color: NovaColors.borderStrong))),
    child: SafeArea(top: false, child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Center(child: Container(width: 40, height: 4, decoration: BoxDecoration(color: NovaColors.muted, borderRadius: BorderRadius.circular(9)))),
      const SizedBox(height: 14),
      Text(title, textDirection: TextDirection.ltr, style: const TextStyle(color: NovaColors.goldLight, fontSize: 18, fontWeight: FontWeight.w900)),
      const SizedBox(height: 4),
      Text(subtitle, style: const TextStyle(color: NovaColors.muted, fontSize: 10.5)),
      const SizedBox(height: 12),
      ...children,
    ]))),
  );
}

class _Action extends StatelessWidget {
  const _Action({required this.icon, required this.title, required this.onTap, this.danger = false});
  final IconData icon;
  final String title;
  final VoidCallback onTap;
  final bool danger;
  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero, leading: Icon(icon, color: danger ? NovaColors.offline : NovaColors.gold),
    title: Text(title, style: TextStyle(color: danger ? NovaColors.offline : NovaColors.text, fontSize: 12.5, fontWeight: FontWeight.w700)),
    onTap: onTap,
  );
}

class _Field extends StatelessWidget {
  const _Field({required this.controller, required this.label, this.ltr = false, this.keyboard});
  final TextEditingController controller;
  final String label;
  final bool ltr;
  final TextInputType? keyboard;
  @override
  Widget build(BuildContext context) => TextField(
    controller: controller, keyboardType: keyboard,
    textDirection: ltr ? TextDirection.ltr : TextDirection.rtl,
    style: const TextStyle(color: NovaColors.text, fontSize: 12.5),
    decoration: InputDecoration(labelText: label, filled: true, fillColor: NovaColors.surfaceInput, border: OutlineInputBorder(borderRadius: BorderRadius.circular(12))),
  );
}
).hasMatch(tag)) {
                  showNovaToast(ctx, 'البادئة: أحرف إنجليزية أو أرقام أو . _ - وبحد أقصى 12', error: true);
                  return;
                }
                setDialog(() {
                  running = true;
                  created = 0;
                  attempted = 0;
                  resultText = 'جارٍ تجهيز الأكواد…';
                });
                final used = _users.map((u) => u.name.toLowerCase()).toSet();
                final generated = <String>[];
                var failures = 0;
                for (var i = 0; i < total; i++) {
                  String code;
                  do {
                    final digits = List.generate(6, (_) => random.nextInt(10)).join();
                    code = '$tag$digits';
                  } while (used.contains(code.toLowerCase()));
                  used.add(code.toLowerCase());
                  final r = await MikroTikClient.instance.command('/ip/hotspot/user/add', {
                    'name': code,
                    'password': code,
                    'profile': profile,
                    'comment': 'NOVA-BATCH',
                  }, const Duration(seconds: 10));
                  attempted++;
                  if (r.ok) {
                    created++;
                    generated.add(code);
                  } else {
                    failures++;
                  }
                  if (ctx.mounted) {
                    setDialog(() {
                      resultText = 'تم إنشاء $created من $total • أخطاء: $failures';
                    });
                  }
                  if (!r.ok && failures >= 5) break;
                }
                if (!ctx.mounted) return;
                setDialog(() {
                  running = false;
                  resultText = 'اكتمل: $created • تعذّر: $failures';
                });
                if (generated.isNotEmpty) {
                  await Clipboard.setData(ClipboardData(text: generated.join('\n')));
                  if (ctx.mounted) {
                    showNovaToast(ctx, 'تم نسخ $created كرت إلى الحافظة');
                  }
                }
                if (mounted) unawaited(_refresh());
              },
              style: FilledButton.styleFrom(backgroundColor: NovaColors.gold, foregroundColor: NovaColors.goldTextDark),
              icon: const Icon(Icons.auto_awesome_rounded),
              label: const Text('ابدأ التصنيع'),
            ),
          ],
        ),
      )),
    );
    count.dispose();
    prefix.dispose();
  }

  Future<void> _createProfile([_Profile? old]) async {
    final name = TextEditingController(text: old?.name ?? '');
    final rate = TextEditingController(text: old?.rate ?? '4M/4M');
    final shared = TextEditingController(text: old?.shared ?? '1');
    final timeout = TextEditingController(text: old?.timeout ?? '');
    bool saving = false;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setDialog) => AlertDialog(
        backgroundColor: NovaColors.surface,
        title: Text(old == null ? 'باقة جديدة' : 'تعديل الباقة', style: const TextStyle(color: NovaColors.goldLight, fontWeight: FontWeight.w800)),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          _Field(controller: name, label: 'اسم الباقة'),
          const SizedBox(height: 9),
          _Field(controller: rate, label: 'السرعة RX/TX', ltr: true),
          const SizedBox(height: 9),
          _Field(controller: shared, label: 'عدد الأجهزة', ltr: true, keyboard: TextInputType.number),
          const SizedBox(height: 9),
          _Field(controller: timeout, label: 'مدة الجلسة مثل 1d أو 2h', ltr: true),
        ]),
        actions: [
          TextButton(onPressed: saving ? null : () => Navigator.pop(ctx), child: const Text('إلغاء')),
          FilledButton(
            onPressed: saving ? null : () async {
              final n = name.text.trim();
              if (n.isEmpty) { showNovaToast(ctx, 'أدخل اسم الباقة', error: true); return; }
              setDialog(() => saving = true);
              final params = <String, String>{
                'name': n, 'rate-limit': rate.text.trim(),
                'shared-users': shared.text.trim().isEmpty ? '1' : shared.text.trim(),
                if (timeout.text.trim().isNotEmpty) 'session-timeout': timeout.text.trim(),
              };
              final r = old == null
                  ? await MikroTikClient.instance.command('/ip/hotspot/user/profile/add', params)
                  : await MikroTikClient.instance.command('/ip/hotspot/user/profile/set', {'.id': old.id, ...params});
              if (!ctx.mounted) return;
              if (r.ok) {
                Navigator.pop(ctx);
                showNovaToast(context, 'تم حفظ الباقة');
                unawaited(_loadProfiles());
              } else {
                setDialog(() => saving = false);
                showNovaToast(ctx, r.error, error: true);
              }
            },
            style: FilledButton.styleFrom(backgroundColor: NovaColors.gold, foregroundColor: NovaColors.goldTextDark),
            child: saving ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('حفظ'),
          ),
        ],
      )),
    );
    name.dispose(); rate.dispose(); shared.dispose(); timeout.dispose();
  }

  Future<void> _addBinding() async {
    final mac = TextEditingController(), ip = TextEditingController(), note = TextEditingController();
    String type = 'bypassed';
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setDialog) => AlertDialog(
        backgroundColor: NovaColors.surface,
        title: const Text('إضافة استثناء أو حظر', style: TextStyle(color: NovaColors.goldLight, fontWeight: FontWeight.w800)),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'bypassed', label: Text('VIP'), icon: Icon(Icons.verified_user_rounded)),
              ButtonSegment(value: 'blocked', label: Text('حظر'), icon: Icon(Icons.block_rounded)),
            ],
            selected: {type}, onSelectionChanged: (v) => setDialog(() => type = v.first),
          ),
          const SizedBox(height: 10),
          _Field(controller: mac, label: 'MAC Address', ltr: true),
          const SizedBox(height: 8),
          _Field(controller: ip, label: 'IP Address (اختياري)', ltr: true),
          const SizedBox(height: 8),
          _Field(controller: note, label: 'ملاحظة'),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
          FilledButton(
            onPressed: () async {
              final m = mac.text.trim().toUpperCase(), address = ip.text.trim();
              if (m.isEmpty && address.isEmpty) { showNovaToast(ctx, 'أدخل MAC أو IP', error: true); return; }
              final params = <String, String>{
                'type': type, if (m.isNotEmpty) 'mac-address': m,
                if (address.isNotEmpty) 'address': address,
                if (note.text.trim().isNotEmpty) 'comment': note.text.trim(),
              };
              final r = await MikroTikClient.instance.command('/ip/hotspot/ip-binding/add', params);
              if (!ctx.mounted) return;
              if (r.ok) {
                Navigator.pop(ctx);
                showNovaToast(context, 'تم حفظ القاعدة');
                unawaited(_loadDevices());
              } else { showNovaToast(ctx, r.error, error: true); }
            },
            style: FilledButton.styleFrom(backgroundColor: NovaColors.gold, foregroundColor: NovaColors.goldTextDark),
            child: const Text('حفظ على الراوتر'),
          ),
        ],
      )),
    );
    mac.dispose(); ip.dispose(); note.dispose();
  }

  Future<void> _kick(_Session s) async {
    if (!await _confirm('فصل الجلسة؟', 'سيتم فصل ' + s.user + ' عن الشبكة الآن.')) return;
    await _command('/ip/hotspot/active/remove', {'.id': s.id}, 'تم فصل الجلسة');
    if (mounted) unawaited(_pollActive());
  }

  @override
  Widget build(BuildContext context) {
    final users = _visibleUsers;
    return Scaffold(
      backgroundColor: NovaColors.bg,
      body: SafeArea(child: Column(children: [
        _header(),
        _summary(),
        _tabs(),
        Expanded(child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 170),
          child: _tab == _Tab.vouchers ? _voucherPanel(users, key: const ValueKey('vouchers')) :
            _tab == _Tab.active ? _activePanel(key: const ValueKey('active')) :
            _tab == _Tab.profiles ? _profilePanel(key: const ValueKey('profiles')) :
            _devicePanel(key: const ValueKey('devices')),
        )),
      ])),
      floatingActionButton: _tab == _Tab.vouchers
          ? FloatingActionButton.extended(onPressed: _busy ? null : _createVoucher, backgroundColor: NovaColors.gold, foregroundColor: NovaColors.goldTextDark, icon: const Icon(Icons.add_rounded), label: const Text('كرت جديد'))
          : _tab == _Tab.profiles
              ? FloatingActionButton.extended(onPressed: _createProfile, backgroundColor: NovaColors.gold, foregroundColor: NovaColors.goldTextDark, icon: const Icon(Icons.add_rounded), label: const Text('باقة جديدة'))
              : _tab == _Tab.devices
                  ? FloatingActionButton.extended(onPressed: _addBinding, backgroundColor: NovaColors.gold, foregroundColor: NovaColors.goldTextDark, icon: const Icon(Icons.add_moderator_rounded), label: const Text('قاعدة جهاز'))
                  : null,
    );
  }

  Widget _header() => Padding(
    padding: const EdgeInsets.fromLTRB(15, 8, 15, 9),
    child: Row(children: [
      Container(width: 43, height: 43, decoration: BoxDecoration(gradient: NovaColors.goldGradient, borderRadius: BorderRadius.circular(14)),
        child: const Icon(Icons.wifi_tethering_rounded, color: NovaColors.goldTextDark, size: 23)),
      const SizedBox(width: 10),
      const Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('NOVA HOTSPOT', style: TextStyle(color: NovaColors.goldLight, fontSize: 9, letterSpacing: 2, fontWeight: FontWeight.w900)),
        SizedBox(height: 2),
        Text('إدارة الهوتسبوت', style: TextStyle(color: NovaColors.text, fontSize: 18, fontWeight: FontWeight.w900)),
      ])),
      IconButton(tooltip: 'تحديث', onPressed: _loading ? null : _refresh, icon: Icon(Icons.refresh_rounded, color: _loading ? NovaColors.muted : NovaColors.goldLight)),
      IconButton(tooltip: 'رجوع', onPressed: () => Navigator.maybePop(context), icon: const Icon(Icons.arrow_forward_rounded, color: NovaColors.textSub)),
    ]),
  );

  Widget _summary() => Container(
    margin: const EdgeInsets.fromLTRB(14, 0, 14, 11),
    padding: const EdgeInsets.all(13),
    decoration: BoxDecoration(
      gradient: const LinearGradient(begin: Alignment.topRight, end: Alignment.bottomLeft, colors: [Color(0xFF211B10), Color(0xFF15161C), Color(0xFF0D0E13)]),
      borderRadius: BorderRadius.circular(21), border: Border.all(color: NovaColors.borderStrong),
    ),
    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        const Expanded(child: Text('مركز التحكم', style: TextStyle(color: NovaColors.text, fontWeight: FontWeight.w800, fontSize: 13))),
        _StatusPill(text: _usersReady ? 'البيانات جاهزة' : 'بانتظار البيانات', color: _usersReady ? NovaColors.online : NovaColors.fresh),
      ]),
      const SizedBox(height: 11),
      Row(children: [
        _Metric(value: _users.length.toString(), label: 'كل الكروت', color: NovaColors.goldLight),
        _divider(),
        _Metric(value: _count('online').toString(), label: 'متصل الآن', color: NovaColors.online),
        _divider(),
        _Metric(value: _count('fresh').toString(), label: 'جاهز للبيع', color: NovaColors.sky),
        _divider(),
        _Metric(value: _count('expired').toString(), label: 'منتهي', color: NovaColors.offline),
      ]),
      if (_loading && !_usersReady) ...[
        const SizedBox(height: 10),
        const LinearProgressIndicator(minHeight: 2, color: NovaColors.gold, backgroundColor: Color(0x22FFFFFF)),
        const SizedBox(height: 5),
        const Text('تحميل أولي خفيف… ستظهر الواجهة قبل اكتمال بقية البيانات', style: TextStyle(color: NovaColors.muted, fontSize: 10)),
      ],
    ]),
  );

  Widget _divider() => Container(width: 1, height: 31, margin: const EdgeInsets.symmetric(horizontal: 3), color: NovaColors.border);

  Widget _tabs() {
    const tabs = [
      (_Tab.vouchers, 'الكروت', Icons.confirmation_number_rounded),
      (_Tab.active, 'المتصلون', Icons.wifi_rounded),
      (_Tab.profiles, 'الباقات', Icons.speed_rounded),
      (_Tab.devices, 'الأجهزة', Icons.devices_rounded),
    ];
    return SizedBox(height: 49, child: ListView.separated(
      padding: const EdgeInsets.symmetric(horizontal: 14), scrollDirection: Axis.horizontal,
      itemCount: tabs.length, separatorBuilder: (_, __) => const SizedBox(width: 7),
      itemBuilder: (_, i) {
        final t = tabs[i], selected = _tab == t.$1;
        return InkWell(
          onTap: () => _switchTab(t.$1), borderRadius: BorderRadius.circular(13),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150), padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: BoxDecoration(gradient: selected ? NovaColors.goldGradient : null, color: selected ? null : NovaColors.surface,
              borderRadius: BorderRadius.circular(13), border: Border.all(color: selected ? Colors.transparent : NovaColors.border)),
            child: Row(children: [
              Icon(t.$3, size: 17, color: selected ? NovaColors.goldTextDark : NovaColors.gold),
              const SizedBox(width: 6),
              Text(t.$2, style: TextStyle(color: selected ? NovaColors.goldTextDark : NovaColors.textSub, fontSize: 12, fontWeight: FontWeight.w800)),
              if (t.$1 == _Tab.active) ...[const SizedBox(width: 6), _StatusPill(text: _sessions.length.toString(), color: selected ? NovaColors.goldTextDark : NovaColors.online)],
            ]),
          ),
        );
      },
    ));
  }

  Widget _voucherPanel(List<_Voucher> users, {Key? key}) => Column(key: key, children: [
    Padding(
      padding: const EdgeInsets.fromLTRB(14, 11, 14, 8),
      child: TextField(
        controller: _search, onChanged: _searchChanged,
        style: const TextStyle(color: NovaColors.text, fontSize: 13),
        decoration: InputDecoration(
          hintText: 'ابحث عن كرت أو كلمة مرور أو باقة…',
          prefixIcon: const Icon(Icons.search_rounded, color: NovaColors.gold),
          suffixIcon: _search.text.isEmpty ? null : IconButton(icon: const Icon(Icons.close_rounded), onPressed: () { _search.clear(); _searchChanged(''); }),
          filled: true, fillColor: NovaColors.surface,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(15), borderSide: const BorderSide(color: NovaColors.border)),
          enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(15), borderSide: const BorderSide(color: NovaColors.border)),
        ),
      ),
    ),
    SizedBox(height: 36, child: ListView.separated(
      padding: const EdgeInsets.symmetric(horizontal: 14), scrollDirection: Axis.horizontal,
      itemCount: _filters.length, separatorBuilder: (_, __) => const SizedBox(width: 6),
      itemBuilder: (_, i) {
        final f = _filters[i], selected = _filter == f;
        return ChoiceChip(
          label: Text(f), selected: selected, onSelected: (_) => setState(() => _filter = f),
          selectedColor: NovaColors.gold, backgroundColor: NovaColors.surface,
          labelStyle: TextStyle(color: selected ? NovaColors.goldTextDark : NovaColors.textSub, fontSize: 10.5, fontWeight: FontWeight.w700),
          side: BorderSide(color: selected ? Colors.transparent : NovaColors.border),
          visualDensity: VisualDensity.compact,
        );
      },
    )),
    const SizedBox(height: 7),
    Expanded(child: _loading && !_usersReady
      ? const _Loading(label: 'تحميل حسابات الهوتسبوت')
      : !_usersReady && _error.isNotEmpty
        ? _Empty(icon: Icons.cloud_off_rounded, title: 'تعذر تحميل البيانات', subtitle: _error, retry: _refresh)
        : users.isEmpty
          ? _Empty(icon: Icons.search_off_rounded, title: _users.isEmpty ? 'لا توجد كروت بعد' : 'لا توجد نتائج مطابقة',
              subtitle: _users.isEmpty ? 'أنشئ أول كرت من الزر بالأسفل.' : 'غيّر عبارة البحث أو الفلتر.', retry: _refresh)
          : ListView.builder(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 88), itemCount: users.length,
              itemBuilder: (_, i) => _VoucherTile(user: users[i], onTap: () => _voucherActions(users[i])),
            )),
  ]);

  Widget _activePanel({Key? key}) => Column(key: key, children: [
    Padding(padding: const EdgeInsets.fromLTRB(16, 10, 16, 7), child: Row(children: [
      const Expanded(child: Text('الجلسات المتصلة مباشرة', style: TextStyle(color: NovaColors.text, fontSize: 13, fontWeight: FontWeight.w800))),
      _StatusPill(text: _sessions.length.toString() + ' جلسة', color: NovaColors.online),
      IconButton(onPressed: _loadingActive ? null : _pollActive, icon: const Icon(Icons.refresh_rounded, color: NovaColors.gold)),
    ])),
    Expanded(child: _loadingActive && !_activeReady ? const _Loading(label: 'قراءة الجلسات') :
      _sessions.isEmpty ? _Empty(icon: Icons.wifi_off_rounded, title: 'لا توجد جلسات نشطة', subtitle: 'ستظهر الاتصالات هنا عند دخول العملاء.', retry: _pollActive) :
      ListView.builder(padding: const EdgeInsets.fromLTRB(14, 0, 14, 20), itemCount: _sessions.length, itemBuilder: (_, i) {
        final s = _sessions[i];
        return _Card(margin: const EdgeInsets.only(bottom: 8), child: Row(children: [
          const _IconBadge(icon: Icons.wifi_rounded, color: NovaColors.online),
          const SizedBox(width: 9),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(s.user, style: const TextStyle(color: NovaColors.text, fontWeight: FontWeight.w800)),
            Text(s.ip + ' • ' + s.mac, textDirection: TextDirection.ltr, style: const TextStyle(color: NovaColors.muted, fontSize: 9.5)),
            Text(fmtUptimeAr(s.uptime) + ' • ' + fmtBytes(s.rx + s.tx), style: const TextStyle(color: NovaColors.textSub, fontSize: 10.5)),
          ])),
          IconButton(onPressed: _busy ? null : () => _kick(s), icon: const Icon(Icons.power_settings_new_rounded, color: NovaColors.offline)),
        ]));
      })),
  ]);

  Widget _profilePanel({Key? key}) => Column(key: key, children: [
    Padding(padding: const EdgeInsets.fromLTRB(16, 10, 16, 7), child: Row(children: [
      const Expanded(child: Text('باقات السرعة والصلاحية', style: TextStyle(color: NovaColors.text, fontSize: 13, fontWeight: FontWeight.w800))),
      _StatusPill(text: _profiles.length.toString() + ' باقة', color: NovaColors.gold),
      IconButton(onPressed: _loadingProfiles ? null : _loadProfiles, icon: const Icon(Icons.refresh_rounded, color: NovaColors.gold)),
    ])),
    Expanded(child: _loadingProfiles && _profiles.isEmpty ? const _Loading(label: 'تحميل الباقات') :
      _profiles.isEmpty ? _Empty(icon: Icons.layers_outlined, title: 'لم تُقرأ الباقات', subtitle: 'تحقق من صلاحيات API ثم أعد المحاولة.', retry: _loadProfiles) :
      ListView.builder(padding: const EdgeInsets.fromLTRB(14, 0, 14, 88), itemCount: _profiles.length, itemBuilder: (_, i) {
        final p = _profiles[i];
        return _Card(margin: const EdgeInsets.only(bottom: 8), child: Row(children: [
          const _IconBadge(icon: Icons.speed_rounded, color: NovaColors.gold),
          const SizedBox(width: 9),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(p.name, style: const TextStyle(color: NovaColors.text, fontWeight: FontWeight.w800)),
            Text(p.rate + ' • ' + p.shared + ' أجهزة • ' + (p.timeout.isEmpty ? 'مفتوح' : p.timeout), textDirection: TextDirection.ltr, style: const TextStyle(color: NovaColors.muted, fontSize: 10)),
          ])),
          IconButton(onPressed: () => _createProfile(p), icon: const Icon(Icons.edit_rounded, color: NovaColors.gold)),
          IconButton(onPressed: p.name == 'default' ? null : () async {
            if (await _confirm('حذف الباقة؟', 'تأكد من عدم وجود حسابات تعتمد عليها.')) {
              await _command('/ip/hotspot/user/profile/remove', {'.id': p.id}, 'تم حذف الباقة');
              unawaited(_loadProfiles());
            }
          }, icon: const Icon(Icons.delete_outline_rounded, color: NovaColors.offline)),
        ]));
      })),
  ]);

  Widget _devicePanel({Key? key}) => Column(key: key, children: [
    Padding(padding: const EdgeInsets.fromLTRB(16, 10, 16, 7), child: Row(children: [
      const Expanded(child: Text('الأجهزة والاستثناءات', style: TextStyle(color: NovaColors.text, fontSize: 13, fontWeight: FontWeight.w800))),
      _StatusPill(text: _hosts.length.toString() + ' جهاز', color: NovaColors.sky),
      const SizedBox(width: 5),
      _StatusPill(text: _bindings.length.toString() + ' قاعدة', color: NovaColors.gold),
      IconButton(onPressed: _loadingDevices ? null : () => _loadDevices(), icon: const Icon(Icons.refresh_rounded, color: NovaColors.gold)),
    ])),
    Expanded(child: _loadingDevices && !_devicesReady ? const _Loading(label: 'قراءة الأجهزة والقواعد') :
      !_devicesReady ? _Empty(icon: Icons.devices_other_rounded, title: 'البيانات غير جاهزة', subtitle: 'أعد قراءة Hosts و IP-Bindings.', retry: _loadDevices) :
      ListView(padding: const EdgeInsets.fromLTRB(14, 0, 14, 24), children: [
        const _Section('الأجهزة المكتشفة'),
        if (_hosts.isEmpty) const _EmptyLine('لا توجد أجهزة حالياً'),
        ..._hosts.map((h) => _Card(margin: const EdgeInsets.only(bottom: 7), child: Row(children: [
          _IconBadge(icon: h.bypassed ? Icons.verified_user_rounded : Icons.devices_rounded, color: h.bypassed ? NovaColors.online : NovaColors.sky),
          const SizedBox(width: 9),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(h.ip.isEmpty ? 'IP غير متاح' : h.ip, textDirection: TextDirection.ltr, style: const TextStyle(color: NovaColors.text, fontWeight: FontWeight.w800)),
            Text(h.mac + ' • ' + (h.authorized ? 'مصرّح' : 'غير مصرّح') + ' • ' + fmtBytes(h.bytes), textDirection: TextDirection.ltr, style: const TextStyle(color: NovaColors.muted, fontSize: 9.5)),
          ])),
          if (h.bypassed) const _StatusPill(text: 'VIP', color: NovaColors.online),
        ]))),
        const SizedBox(height: 9),
        const _Section('قواعد IP-Binding'),
        if (_bindings.isEmpty) const _EmptyLine('لا توجد قواعد استثناء أو حظر'),
        ..._bindings.map((b) => _Card(margin: const EdgeInsets.only(bottom: 7), child: Row(children: [
          _IconBadge(icon: b.type == 'blocked' ? Icons.block_rounded : Icons.verified_user_rounded, color: b.type == 'blocked' ? NovaColors.offline : NovaColors.online),
          const SizedBox(width: 9),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(b.mac.isEmpty ? b.ip : b.mac, textDirection: TextDirection.ltr, style: const TextStyle(color: NovaColors.text, fontWeight: FontWeight.w800)),
            Text(b.type + ' • ' + (b.disabled ? 'معطّل' : 'فعّال') + (b.comment.isEmpty ? '' : ' • ' + b.comment), style: const TextStyle(color: NovaColors.muted, fontSize: 10)),
          ])),
          IconButton(onPressed: () async {
            if (await _confirm('حذف القاعدة؟', 'سيتم حذف IP-Binding من الراوتر.')) {
              await _command('/ip/hotspot/ip-binding/remove', {'.id': b.id}, 'تم حذف القاعدة');
              unawaited(_loadDevices());
            }
          }, icon: const Icon(Icons.delete_outline_rounded, color: NovaColors.offline)),
        ]))),
      ])),
  ]);
}

class _Card extends StatelessWidget {
  const _Card({required this.child, this.margin = EdgeInsets.zero});
  final Widget child;
  final EdgeInsets margin;
  @override
  Widget build(BuildContext context) => Container(
    margin: margin, padding: const EdgeInsets.all(11),
    decoration: BoxDecoration(gradient: NovaColors.cardGradient, borderRadius: BorderRadius.circular(17), border: Border.all(color: NovaColors.border)),
    child: child,
  );
}

class _VoucherTile extends StatelessWidget {
  const _VoucherTile({required this.user, required this.onTap});
  final _Voucher user;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final data = user.limitBytes > 0;
    final time = parseDurationSeconds(user.limitUptime);
    final dataRatio = data ? (user.used / user.limitBytes).clamp(0.0, 1.0) : 0.0;
    final timeRatio = time > 0 ? (parseDurationSeconds(user.uptime) / time).clamp(0.0, 1.0) : 0.0;
    return _Card(margin: const EdgeInsets.only(bottom: 8), child: InkWell(
      onTap: onTap, borderRadius: BorderRadius.circular(12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Container(width: 4, height: 39, decoration: BoxDecoration(color: user.color, borderRadius: BorderRadius.circular(8))),
          const SizedBox(width: 9),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(user.name, textDirection: TextDirection.ltr, style: const TextStyle(color: NovaColors.text, fontSize: 14, fontWeight: FontWeight.w900)),
            Text(user.profile + (user.ip.isEmpty ? '' : ' • ' + user.ip), textDirection: TextDirection.ltr, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: NovaColors.muted, fontSize: 10)),
          ])),
          _StatusPill(text: user.status, color: user.color),
          const SizedBox(width: 3),
          const Icon(Icons.more_horiz_rounded, color: NovaColors.muted),
        ]),
        if (data || time > 0) ...[
          const SizedBox(height: 9),
          Row(children: [
            if (data) Expanded(child: _Bar(label: fmtBytes(user.used) + ' / ' + fmtBytes(user.limitBytes), value: dataRatio, color: dataRatio > .9 ? NovaColors.offline : NovaColors.gold)),
            if (data && time > 0) const SizedBox(width: 10),
            if (time > 0) Expanded(child: _Bar(label: fmtUptimeAr(user.uptime) + ' / ' + fmtUptimeAr(user.limitUptime), value: timeRatio, color: timeRatio > .9 ? NovaColors.offline : NovaColors.sky)),
          ]),
        ],
      ]),
    ));
  }
}

class _Bar extends StatelessWidget {
  const _Bar({required this.label, required this.value, required this.color});
  final String label;
  final double value;
  final Color color;
  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
    Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: NovaColors.muted, fontSize: 9)),
    const SizedBox(height: 4),
    ClipRRect(borderRadius: BorderRadius.circular(20), child: LinearProgressIndicator(value: value, minHeight: 5, color: color, backgroundColor: const Color(0x22FFFFFF))),
  ]);
}

class _Metric extends StatelessWidget {
  const _Metric({required this.value, required this.label, required this.color});
  final String value, label;
  final Color color;
  @override
  Widget build(BuildContext context) => Expanded(child: Column(children: [
    Text(value, style: TextStyle(color: color, fontSize: 18, fontWeight: FontWeight.w900)),
    const SizedBox(height: 3),
    Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: NovaColors.muted, fontSize: 9)),
  ]));
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.text, required this.color});
  final String text;
  final Color color;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
    decoration: BoxDecoration(color: color.withOpacity(.13), borderRadius: BorderRadius.circular(30), border: Border.all(color: color.withOpacity(.3))),
    child: Text(text, style: TextStyle(color: color, fontSize: 9, fontWeight: FontWeight.w800)),
  );
}

class _IconBadge extends StatelessWidget {
  const _IconBadge({required this.icon, required this.color});
  final IconData icon;
  final Color color;
  @override
  Widget build(BuildContext context) => Container(
    width: 37, height: 37, decoration: BoxDecoration(color: color.withOpacity(.12), borderRadius: BorderRadius.circular(12), border: Border.all(color: color.withOpacity(.25))),
    child: Icon(icon, color: color, size: 18),
  );
}

class _Loading extends StatelessWidget {
  const _Loading({required this.label});
  final String label;
  @override
  Widget build(BuildContext context) => Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
    const SizedBox(width: 27, height: 27, child: CircularProgressIndicator(strokeWidth: 2.4, color: NovaColors.gold)),
    const SizedBox(height: 11),
    Text(label, style: const TextStyle(color: NovaColors.textSub, fontSize: 11)),
  ]));
}

class _Empty extends StatelessWidget {
  const _Empty({required this.icon, required this.title, required this.subtitle, required this.retry});
  final IconData icon;
  final String title, subtitle;
  final VoidCallback retry;
  @override
  Widget build(BuildContext context) => Center(child: Padding(
    padding: const EdgeInsets.all(24),
    child: Column(mainAxisSize: MainAxisSize.min, children: [
      Icon(icon, color: NovaColors.gold, size: 36),
      const SizedBox(height: 10),
      Text(title, style: const TextStyle(color: NovaColors.text, fontSize: 14, fontWeight: FontWeight.w800)),
      const SizedBox(height: 5),
      Text(subtitle, textAlign: TextAlign.center, style: const TextStyle(color: NovaColors.muted, fontSize: 11)),
      const SizedBox(height: 10),
      TextButton.icon(onPressed: retry, icon: const Icon(Icons.refresh_rounded), label: const Text('إعادة المحاولة')),
    ]),
  ));
}

class _Section extends StatelessWidget {
  const _Section(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(padding: const EdgeInsets.fromLTRB(2, 8, 2, 8), child: Text(text, style: const TextStyle(color: NovaColors.goldLight, fontSize: 12, fontWeight: FontWeight.w800)));
}

class _EmptyLine extends StatelessWidget {
  const _EmptyLine(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(padding: const EdgeInsets.symmetric(vertical: 12), child: Text(text, textAlign: TextAlign.center, style: const TextStyle(color: NovaColors.muted, fontSize: 10.5)));
}

class _Sheet extends StatelessWidget {
  const _Sheet({required this.title, required this.subtitle, required this.children});
  final String title, subtitle;
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Container(
    padding: EdgeInsets.fromLTRB(17, 14, 17, 18 + MediaQuery.paddingOf(context).bottom),
    decoration: const BoxDecoration(color: NovaColors.surface, borderRadius: BorderRadius.vertical(top: Radius.circular(25)), border: Border(top: BorderSide(color: NovaColors.borderStrong))),
    child: SafeArea(top: false, child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Center(child: Container(width: 40, height: 4, decoration: BoxDecoration(color: NovaColors.muted, borderRadius: BorderRadius.circular(9)))),
      const SizedBox(height: 14),
      Text(title, textDirection: TextDirection.ltr, style: const TextStyle(color: NovaColors.goldLight, fontSize: 18, fontWeight: FontWeight.w900)),
      const SizedBox(height: 4),
      Text(subtitle, style: const TextStyle(color: NovaColors.muted, fontSize: 10.5)),
      const SizedBox(height: 12),
      ...children,
    ]))),
  );
}

class _Action extends StatelessWidget {
  const _Action({required this.icon, required this.title, required this.onTap, this.danger = false});
  final IconData icon;
  final String title;
  final VoidCallback onTap;
  final bool danger;
  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero, leading: Icon(icon, color: danger ? NovaColors.offline : NovaColors.gold),
    title: Text(title, style: TextStyle(color: danger ? NovaColors.offline : NovaColors.text, fontSize: 12.5, fontWeight: FontWeight.w700)),
    onTap: onTap,
  );
}

class _Field extends StatelessWidget {
  const _Field({required this.controller, required this.label, this.ltr = false, this.keyboard});
  final TextEditingController controller;
  final String label;
  final bool ltr;
  final TextInputType? keyboard;
  @override
  Widget build(BuildContext context) => TextField(
    controller: controller, keyboardType: keyboard,
    textDirection: ltr ? TextDirection.ltr : TextDirection.rtl,
    style: const TextStyle(color: NovaColors.text, fontSize: 12.5),
    decoration: InputDecoration(labelText: label, filled: true, fillColor: NovaColors.surfaceInput, border: OutlineInputBorder(borderRadius: BorderRadius.circular(12))),
  );
}
