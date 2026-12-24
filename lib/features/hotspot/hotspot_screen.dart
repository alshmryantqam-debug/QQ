import 'dart:async';
import 'dart:math' show Random;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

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

  Future<void> _createQuickVoucher() async {
    if (!_usersReady) await _refresh();
    if (!mounted || !_usersReady) {
      if (mounted) showNovaToast(context, 'تعذّر تحميل حسابات الراوتر؛ أعد المحاولة', error: true);
      return;
    }
    if (!_profilesReady) await _loadProfiles();
    if (!mounted) return;
    final used = _users.map((u) => u.name.toLowerCase()).toSet();
    final random = Random.secure();
    String code;
    do { code = 'N' + List.generate(7, (_) => random.nextInt(10)).join(); } while (used.contains(code.toLowerCase()));
    final profile = _profiles.isEmpty ? 'default' : _profiles.first.name;
    final r = await MikroTikClient.instance.command('/ip/hotspot/user/add', {
      'name': code, 'password': code, 'profile': profile, 'comment': 'NOVA-QUICK',
    }, const Duration(seconds: 10));
    if (!mounted) return;
    if (!r.ok) { showNovaToast(context, r.error, error: true); return; }
    await Clipboard.setData(ClipboardData(text: '$code\n$code'));
    if (!mounted) return;
    showNovaToast(context, 'تم إنشاء البطاقة ونسخ بياناتها: $code');
    unawaited(_refresh());
  }
  Future<void> _createVoucher() => _openVoucherStudio(batch: false);

  Future<void> _createBatchVouchers() => _openVoucherStudio(batch: true);

  Future<void> _openVoucherStudio({required bool batch}) async {
    if (!_profilesReady) await _loadProfiles();
    if (!mounted) return;

    final name = TextEditingController();
    final password = TextEditingController();
    final count = TextEditingController(text: batch ? '25' : '1');
    final duration = TextEditingController();
    final quota = TextEditingController();
    String profile = _profiles.isEmpty ? 'default' : _profiles.first.name;
    String quotaUnit = 'MB';
    String durationUnit = 'h';
    bool unlimited = true;
    bool running = false;
    int created = 0;
    int failed = 0;
    String progress = 'جاهز للإنشاء';
    final random = Random.secure();

    String makeCode(Set<String> used, {int length = 6}) {
      String code;
      do {
        code = List.generate(length, (_) => random.nextInt(10)).join();
      } while (used.contains(code));
      used.add(code);
      return code;
    }

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) => PopScope(
          canPop: !running,
          child: Dialog(
            backgroundColor: NovaColors.surface,
            insetPadding: const EdgeInsets.symmetric(horizontal: 15, vertical: 22),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(26),
              side: const BorderSide(color: NovaColors.borderStrong),
            ),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * .88),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    padding: const EdgeInsets.fromLTRB(19, 18, 19, 15),
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topRight,
                        end: Alignment.bottomLeft,
                        colors: [Color(0xFF292116), Color(0xFF171820)],
                      ),
                      borderRadius: BorderRadius.vertical(top: Radius.circular(26)),
                    ),
                    child: Row(children: [
                      Container(
                        width: 43, height: 43,
                        decoration: BoxDecoration(
                          gradient: NovaColors.goldGradient,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Icon(batch ? Icons.auto_awesome_rounded : Icons.confirmation_number_rounded,
                          color: NovaColors.goldTextDark, size: 22),
                      ),
                      const SizedBox(width: 11),
                      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(batch ? 'مصنع بطاقات NOVA' : 'إنشاء بطاقة هوتسبوت',
                          style: const TextStyle(color: NovaColors.goldLight, fontSize: 17, fontWeight: FontWeight.w900)),
                        const SizedBox(height: 3),
                        Text(batch ? 'إنشاء دفعة منظمة بإعدادات موحّدة' : 'بطاقة جديدة بإعداداتك الخاصة',
                          style: const TextStyle(color: NovaColors.textSub, fontSize: 10.5)),
                      ])),
                      IconButton(
                        onPressed: running ? null : () => Navigator.pop(ctx),
                        icon: const Icon(Icons.close_rounded, color: NovaColors.muted),
                      ),
                    ]),
                  ),
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(18, 16, 18, 12),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                        if (batch) ...[
                          _Field(controller: count, label: 'عدد البطاقات (1–500)', ltr: true, keyboard: TextInputType.number),
                        ] else ...[
                          _Field(controller: name, label: 'اسم المستخدم', ltr: true),
                          const SizedBox(height: 10),
                          _Field(controller: password, label: 'كلمة المرور (فارغ = نفس الاسم)', ltr: true),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: TextButton.icon(
                              onPressed: running ? null : () {
                                final used = _users.map((u) => u.name.toLowerCase()).toSet();
                                final code = makeCode(used, length: 5);
                                final passCode = List.generate(3, (_) => random.nextInt(10)).join();
                                setDialog(() { name.text = code; password.text = passCode; });
                              },
                              icon: const Icon(Icons.casino_rounded, size: 17),
                              label: const Text('توليد أرقام جديدة'),
                            ),
                          ),
                        ],
                        const SizedBox(height: 9),
                        DropdownButtonFormField<String>(
                          value: profile,
                          dropdownColor: NovaColors.surface,
                          decoration: const InputDecoration(labelText: 'البروفايل / الباقة'),
                          items: (_profiles.isEmpty ? ['default'] : _profiles.map((p) => p.name).toList())
                            .map((p) => DropdownMenuItem(value: p, child: Text(p))).toList(),
                          onChanged: running ? null : (v) => setDialog(() => profile = v ?? 'default'),
                        ),
                        const SizedBox(height: 13),
                        _StudioSectionLabel(icon: Icons.schedule_rounded, title: 'مدة صلاحية البطاقة'),
                        const SizedBox(height: 7),
                        Row(children: [
                          Expanded(child: _Field(controller: duration, label: 'المدة بالأرقام فقط', ltr: true, keyboard: TextInputType.number)),
                          const SizedBox(width: 9),
                          Expanded(child: DropdownButtonFormField<String>(
                            value: durationUnit,
                            dropdownColor: NovaColors.surface,
                            decoration: const InputDecoration(labelText: 'وحدة المدة'),
                            items: const [
                              DropdownMenuItem(value: 'm', child: Text('دقائق')),
                              DropdownMenuItem(value: 'h', child: Text('ساعات')),
                              DropdownMenuItem(value: 'd', child: Text('أيام')),
                              DropdownMenuItem(value: 'w', child: Text('أسابيع')),
                            ],
                            onChanged: running ? null : (v) => setDialog(() => durationUnit = v ?? 'h'),
                          )),
                        ]),
                        const SizedBox(height: 13),
                        _StudioSectionLabel(icon: Icons.data_usage_rounded, title: 'حجم الاستخدام المسموح'),
                        const SizedBox(height: 7),
                        Row(children: [
                          Expanded(
                            child: _Field(
                              controller: quota,
                              label: unlimited ? 'فارغ = غير محدود' : 'أدخل الحجم',
                              ltr: true,
                              keyboard: const TextInputType.numberWithOptions(decimal: true),
                            ),
                          ),
                          const SizedBox(width: 8),
                          SegmentedButton<String>(
                            segments: const [
                              ButtonSegment(value: 'MB', label: Text('ميغا')),
                              ButtonSegment(value: 'GB', label: Text('جيغا')),
                            ],
                            selected: {quotaUnit},
                            onSelectionChanged: running ? null : (v) => setDialog(() => quotaUnit = v.first),
                            style: ButtonStyle(
                              foregroundColor: WidgetStateProperty.resolveWith((s) =>
                                s.contains(WidgetState.selected) ? NovaColors.goldTextDark : NovaColors.textSub),
                              backgroundColor: WidgetStateProperty.resolveWith((s) =>
                                s.contains(WidgetState.selected) ? NovaColors.gold : NovaColors.surfaceInput),
                              visualDensity: VisualDensity.compact,
                            ),
                          ),
                        ]),
                        CheckboxListTile(
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          value: unlimited,
                          activeColor: NovaColors.gold,
                          checkColor: NovaColors.goldTextDark,
                          title: const Text('استهلاك غير محدود', style: TextStyle(color: NovaColors.textSub, fontSize: 11)),
                          onChanged: running ? null : (v) => setDialog(() {
                            unlimited = v ?? true;
                            if (unlimited) quota.clear();
                          }),
                        ),
                        if (running || progress != 'جاهز للإنشاء') ...[
                          const SizedBox(height: 8),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(20),
                            child: LinearProgressIndicator(
                              minHeight: 6,
                              value: running ? (created + failed) / (int.tryParse(count.text) ?? 1) : 1,
                              color: NovaColors.gold,
                              backgroundColor: NovaColors.border,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(progress, textAlign: TextAlign.center,
                            style: const TextStyle(color: NovaColors.goldLight, fontSize: 11, fontWeight: FontWeight.w800)),
                        ],
                      ]),
                    ),
                  ),
                  Container(
                    padding: EdgeInsets.fromLTRB(16, 12, 16, 14 + MediaQuery.paddingOf(ctx).bottom * .15),
                    decoration: const BoxDecoration(
                      border: Border(top: BorderSide(color: NovaColors.border)),
                    ),
                    child: Row(children: [
                      Expanded(
                        flex: 2,
                        child: FilledButton.icon(
                          onPressed: running ? null : () async {
                            final total = batch ? int.tryParse(count.text.trim()) : 1;
                            final singleName = name.text.trim();
                            final durationNumber = duration.text.trim().isEmpty ? null : int.tryParse(duration.text.trim());
                            final timeLimit = durationNumber == null ? '' : '$durationNumber$durationUnit';
                            final quotaValue = unlimited || quota.text.trim().isEmpty ? null : double.tryParse(quota.text.trim());
                            if (total == null || total < 1 || total > 500) {
                              showNovaToast(ctx, 'عدد البطاقات يجب أن يكون بين 1 و500', error: true);
                              return;
                            }
                            if (!batch && singleName.isEmpty) {
                              showNovaToast(ctx, 'أدخل اسم المستخدم أو ولّد أرقاماً جديدة', error: true);
                              return;
                            }
                            if (duration.text.trim().isNotEmpty && (durationNumber == null || durationNumber < 1 || durationNumber > 99999)) {
                              showNovaToast(ctx, 'أدخل مدة رقمية صحيحة أكبر من صفر', error: true);
                              return;
                            }
                            if (!unlimited && quotaValue == null) {
                              showNovaToast(ctx, 'أدخل حجماً صحيحاً أو فعّل غير محدود', error: true);
                              return;
                            }
                            if (quotaValue != null && quotaValue <= 0) {
                              showNovaToast(ctx, 'الحجم يجب أن يكون أكبر من صفر', error: true);
                              return;
                            }
                            final bytes = quotaValue == null ? null :
                              (quotaValue * (quotaUnit == 'GB' ? 1073741824 : 1048576)).round();
                            final used = _users.map((u) => u.name.toLowerCase()).toSet();
                            if (!batch && used.contains(singleName.toLowerCase())) {
                              showNovaToast(ctx, 'اسم المستخدم موجود مسبقاً', error: true);
                              return;
                            }
                            setDialog(() { running = true; created = 0; failed = 0; progress = 'جارٍ إنشاء البطاقات…'; });
                            final output = <String>[];
                            for (var i = 0; i < total; i++) {
                              final code = batch ? makeCode(used, length: 6) : singleName;
                              final pass = batch || password.text.trim().isEmpty ? code : password.text.trim();
                              final params = <String, String>{
                                'name': code,
                                'password': pass,
                                'profile': profile,
                                'comment': batch ? 'NOVA-BATCH' : 'NOVA-CARD',
                                if (timeLimit.isNotEmpty) 'limit-uptime': timeLimit,
                                if (bytes != null) 'limit-bytes-total': bytes.toString(),
                              };
                              final result = await MikroTikClient.instance.command(
                                '/ip/hotspot/user/add', params, const Duration(seconds: 12));
                              if (result.ok) {
                                created++;
                                output.add('اسم المستخدم: ' + code + '\nكلمة المرور: ' + pass);
                              } else {
                                failed++;
                              }
                              if (ctx.mounted) {
                                setDialog(() => progress = 'تم إنشاء ' + created.toString() + ' من ' +
                                  total.toString() + ' • فشل ' + failed.toString());
                              }
                              if (failed >= 5) break;
                            }
                            if (!ctx.mounted) return;
                            setDialog(() {
                              running = false;
                              progress = 'اكتمل التنفيذ • نجاح ' + created.toString() + ' • فشل ' + failed.toString();
                            });
                            if (mounted) unawaited(_refresh());
                            if (output.isNotEmpty && ctx.mounted) {
                              final shareText = 'بطاقات هوتسبوت من NOVA\n' + output.join('\n\n');
                              Navigator.pop(ctx);
                              try {
                                await SharePlus.instance.share(ShareParams(
                                  text: shareText,
                                  title: 'مشاركة بطاقات الهوتسبوت',
                                  subject: 'بيانات بطاقات الهوتسبوت',
                                ));
                              } catch (e) {
                                if (mounted) showNovaToast(context, 'تعذرت المشاركة: $e', error: true);
                              }
                            }
                          },
                          style: FilledButton.styleFrom(
                            backgroundColor: NovaColors.gold,
                            foregroundColor: NovaColors.goldTextDark,
                            minimumSize: const Size(0, 48),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(15)),
                          ),
                          icon: const Icon(Icons.auto_awesome_rounded, size: 18),
                          label: Text(running ? 'جارٍ التنفيذ' : batch ? 'إنشاء الدفعة' : 'إنشاء البطاقة',
                            style: const TextStyle(fontWeight: FontWeight.w900)),
                        ),
                      ),
                      const SizedBox(width: 9),
                      Expanded(
                        child: OutlinedButton(
                          onPressed: running ? null : () => Navigator.pop(ctx),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: NovaColors.textSub,
                            side: const BorderSide(color: NovaColors.borderStrong),
                            minimumSize: const Size(0, 48),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(15)),
                          ),
                          child: const Text('إلغاء'),
                        ),
                      ),
                    ]),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    name.dispose();
    password.dispose();
    count.dispose();
    duration.dispose();
    quota.dispose();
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
      IconButton(tooltip: 'إنشاء بطاقة سريعة', onPressed: _loading ? null : _createQuickVoucher, icon: const Icon(Icons.bolt_rounded, color: NovaColors.goldLight)),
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
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('إدارة البطاقات', style: TextStyle(color: NovaColors.text, fontSize: 15, fontWeight: FontWeight.w900)),
            SizedBox(height: 2),
            Text('ابحث، صفِّ، وافتح البطاقة لإدارتها', style: TextStyle(color: NovaColors.muted, fontSize: 10)),
          ])),
          _StatusPill(text: users.length.toString() + ' بطاقة', color: NovaColors.gold),
        ]),
        const SizedBox(height: 10),
        TextField(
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
      ]),
    ),
    SizedBox(height: 38, child: ListView.separated(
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
    final hasDataLimit = user.limitBytes > 0;
    final timeLimit = parseDurationSeconds(user.limitUptime);
    final dataRatio = hasDataLimit ? (user.used / user.limitBytes).clamp(0.0, 1.0) : 0.0;
    final timeRatio = timeLimit > 0
        ? (parseDurationSeconds(user.uptime) / timeLimit).clamp(0.0, 1.0)
        : 0.0;
    final hasLimits = hasDataLimit || timeLimit > 0;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        gradient: const LinearGradient(
          begin: Alignment.topRight, end: Alignment.bottomLeft,
          colors: [Color(0xFF292317), Color(0xFF171920), Color(0xFF0B0D13)],
          stops: [0, .48, 1],
        ),
        border: Border.all(color: user.color.withOpacity(.38)),
        boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 18, offset: Offset(0, 8))],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(21),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 13, 14, 13),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                Container(
                  width: 38, height: 38,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(colors: [user.color.withOpacity(.24), user.color.withOpacity(.07)]),
                    borderRadius: BorderRadius.circular(13),
                    border: Border.all(color: user.color.withOpacity(.42)),
                  ),
                  child: Icon(Icons.confirmation_number_rounded, color: user.color, size: 20),
                ),
                const SizedBox(width: 10),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Text('NOVA  •  HOTSPOT PASS',
                    style: TextStyle(color: NovaColors.gold, fontSize: 9, letterSpacing: 1.35, fontWeight: FontWeight.w900)),
                  const SizedBox(height: 3),
                  Text(user.profile, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: NovaColors.textSub, fontSize: 11, fontWeight: FontWeight.w600)),
                ])),
                _StatusPill(text: user.status, color: user.color),
                const SizedBox(width: 5),
                const Icon(Icons.more_vert_rounded, color: NovaColors.muted, size: 19),
              ]),
              const SizedBox(height: 13),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 12),
                decoration: BoxDecoration(
                  color: const Color(0xFF090A0F).withOpacity(.78),
                  borderRadius: BorderRadius.circular(15),
                  border: Border.all(color: NovaColors.border),
                ),
                child: Row(children: [
                  Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Text('اسم البطاقة', style: TextStyle(color: NovaColors.muted, fontSize: 9, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 4),
                    Directionality(textDirection: TextDirection.ltr, child: Text(user.name,
                      maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: NovaColors.goldLight, fontSize: 22, fontWeight: FontWeight.w900, letterSpacing: 1.15))),
                  ])),
                  Container(width: 1, height: 38, margin: const EdgeInsets.symmetric(horizontal: 12), color: NovaColors.border),
                  Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                    const Text('الحالة', style: TextStyle(color: NovaColors.muted, fontSize: 9)),
                    const SizedBox(height: 5),
                    Row(mainAxisSize: MainAxisSize.min, children: [
                      Container(width: 6, height: 6, decoration: BoxDecoration(color: user.color, shape: BoxShape.circle)),
                      const SizedBox(width: 5),
                      Text(user.status, style: TextStyle(color: user.color, fontSize: 11, fontWeight: FontWeight.w800)),
                    ]),
                  ]),
                ]),
              ),
              const SizedBox(height: 10),
              Row(children: [
                Expanded(child: _voucherMeta(Icons.layers_rounded, 'الباقة', user.profile)),
                const SizedBox(width: 8),
                Expanded(child: _voucherMeta(Icons.router_outlined, 'عنوان IP', user.ip.isEmpty ? 'غير متصل' : user.ip, ltr: true)),
              ]),
              if (hasLimits) ...[
                const SizedBox(height: 12),
                Container(height: 1, color: NovaColors.border),
                const SizedBox(height: 10),
                if (hasDataLimit) _Bar(
                  label: 'الاستهلاك  •  \${fmtBytes(user.used)} من \${fmtBytes(user.limitBytes)}',
                  value: dataRatio, color: dataRatio > .9 ? NovaColors.offline : NovaColors.gold),
                if (hasDataLimit && timeLimit > 0) const SizedBox(height: 9),
                if (timeLimit > 0) _Bar(
                  label: 'الوقت  •  \${fmtUptimeAr(user.uptime)} من \${fmtUptimeAr(user.limitUptime)}',
                  value: timeRatio, color: timeRatio > .9 ? NovaColors.offline : NovaColors.sky),
              ] else ...[
                const SizedBox(height: 9),
                Row(children: [
                  const Icon(Icons.all_inclusive_rounded, size: 15, color: NovaColors.online),
                  const SizedBox(width: 5),
                  const Text('بدون حدود استخدام محددة', style: TextStyle(color: NovaColors.online, fontSize: 10, fontWeight: FontWeight.w700)),
                  const Spacer(),
                  const Text('إدارة البطاقة', style: TextStyle(color: NovaColors.gold, fontSize: 10, fontWeight: FontWeight.w700)),
                  const SizedBox(width: 4),
                  const Icon(Icons.arrow_back_ios_new_rounded, color: NovaColors.gold, size: 10),
                ]),
              ],
            ]),
          ),
        ),
      ),
    );
  }
}

Widget _voucherMeta(IconData icon, String label, String value, {bool ltr = false}) {
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 8),
    decoration: BoxDecoration(
      color: Colors.white.withOpacity(.025),
      borderRadius: BorderRadius.circular(11),
      border: Border.all(color: NovaColors.border),
    ),
    child: Row(children: [
      Icon(icon, size: 14, color: NovaColors.muted),
      const SizedBox(width: 6),
      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: const TextStyle(color: NovaColors.muted, fontSize: 8.5)),
        const SizedBox(height: 2),
        Directionality(
          textDirection: ltr ? TextDirection.ltr : TextDirection.rtl,
          child: Text(value, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: NovaColors.textSub, fontSize: 10, fontWeight: FontWeight.w700)),
        ),
      ])),
    ]),
  );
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

class _StudioSectionLabel extends StatelessWidget {
  const _StudioSectionLabel({required this.icon, required this.title});
  final IconData icon;
  final String title;

  @override
  Widget build(BuildContext context) => Row(children: [
    Icon(icon, color: NovaColors.gold, size: 17),
    const SizedBox(width: 7),
    Text(title, style: const TextStyle(
      color: NovaColors.goldLight,
      fontSize: 12,
      fontWeight: FontWeight.w900,
    )),
  ]);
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
