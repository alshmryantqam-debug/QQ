import 'dart:math';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import '../../core/mikrotik/mikrotik_client.dart';
import '../../core/storage/router_store.dart';
import '../../core/theme/nova_theme.dart';
import '../../core/utils/router_parsers.dart';

class _HsCard {
  final String id;
  final String name;
  final String password;
  final String profile;
  final bool disabled;
  final bool online;
  final String state; // ready | used | expired | disabled
  final String uptime;
  final String limitUptime;
  final double dlBytes;
  final double ulBytes;
  final double limBytes;
  final String comment;

  const _HsCard({
    required this.id,
    required this.name,
    required this.password,
    required this.profile,
    required this.disabled,
    required this.online,
    required this.state,
    required this.uptime,
    required this.limitUptime,
    required this.dlBytes,
    required this.ulBytes,
    required this.limBytes,
    required this.comment,
  });
}

class HotspotScreen extends StatefulWidget {
  final bool autoLoad;
  const HotspotScreen({super.key, this.autoLoad = true});

  @override
  State<HotspotScreen> createState() => _HotspotScreenState();
}

class _HotspotScreenState extends State<HotspotScreen> {
  int _tab = 0; // 0: active, 1: cards, 2: generate, 3: profiles & hosts
  bool _loading = false;
  bool _busy = false;
  String _error = '';
  String _search = '';
  String _cardFilter = 'all';

  List<Map<String, String>> _actives = [];
  List<_HsCard> _cards = [];
  List<Map<String, String>> _profiles = [];
  List<Map<String, String>> _hosts = [];
  List<Map<String, String>> _bindings = [];

  // Generator controls
  final _netNameCtrl = TextEditingController(text: 'SAIF.NET');
  final _countCtrl = TextEditingController(text: '1');
  final _prefixCtrl = TextEditingController();
  final _timeLimCtrl = TextEditingController();
  final _byteValCtrl = TextEditingController();
  final _commentCtrl = TextEditingController();
  String _genProfile = 'default';
  int _genLen = 6;
  bool _genAlnum = false;
  String _genPwdMode = 'none'; // none | same | rand
  String _genByteUnit = 'GB';
  List<Map<String, String>> _genCreated = [];

  @override
  void initState() {
    super.initState();
    RouterStore.getNetworkName().then((n) {
      if (mounted) _netNameCtrl.text = n;
    });
    if (widget.autoLoad) _refresh();
  }

  @override
  void dispose() {
    _netNameCtrl.dispose();
    _countCtrl.dispose();
    _prefixCtrl.dispose();
    _timeLimCtrl.dispose();
    _byteValCtrl.dispose();
    _commentCtrl.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = '';
    });

    final api = MikroTikClient.instance;
    try {
      final actRes = await api.command('/ip/hotspot/active/print', {
        '.proplist': '.id,user,address,mac-address,uptime,session-time-left,bytes-in,bytes-out,server',
      });
      if (!actRes.ok) {
        if (mounted) {
          setState(() {
            _error = actRes.error;
            _loading = false;
          });
        }
        return;
      }

      final usrRes = await api.command('/ip/hotspot/user/print', {
        '.proplist': '.id,name,password,profile,disabled,dynamic,default,uptime,limit-uptime,limit-bytes-total,bytes-in,bytes-out,comment',
      }, const Duration(seconds: 35));
      final profRes = await api.command('/ip/hotspot/user/profile/print');
      final hostRes = await api.command('/ip/hotspot/host/print', {
        '.proplist': '.id,address,to-address,mac-address,authorized,bypassed,uptime,bytes-out,server',
      });
      final bindRes = await api.command('/ip/hotspot/ip-binding/print');

      final activeUsers = actRes.rows.map((e) => (e['user'] ?? '').trim()).where((e) => e.isNotEmpty).toSet();
      final cards = <_HsCard>[];
      if (usrRes.ok) {
        for (final u in usrRes.rows) {
          if (isRouterTrue(u['dynamic']) || isRouterTrue(u['default']) || u['name'] == 'default-trial') continue;
          final name = (u['name'] ?? '').trim();
          if (name.isEmpty) continue;
          final disabled = isRouterTrue(u['disabled']);
          final upSec = parseDurationSeconds(u['uptime']);
          final limSec = parseDurationSeconds(u['limit-uptime']);
          final dl = parseNum(u['bytes-out']);
          final ul = parseNum(u['bytes-in']);
          final limB = parseNum(u['limit-bytes-total']);
          final online = activeUsers.contains(name);
          final expired = (limSec > 0 && (limSec <= 1 || upSec >= limSec)) || (limB > 0 && (dl + ul) >= limB);

          String st = 'ready';
          if (expired) {
            st = 'expired';
          } else if (disabled) {
            st = 'disabled';
          } else if (online || upSec > 0 || (dl + ul) > 0) {
            st = 'used';
          }

          cards.add(_HsCard(
            id: u['.id'] ?? '',
            name: name,
            password: u['password'] ?? '',
            profile: (u['profile'] ?? 'default').trim(),
            disabled: disabled,
            online: online,
            state: st,
            uptime: u['uptime'] ?? '',
            limitUptime: u['limit-uptime'] ?? '',
            dlBytes: dl,
            ulBytes: ul,
            limBytes: limB,
            comment: u['comment'] ?? '',
          ));
        }
      }

      final profiles = profRes.ok ? profRes.rows : <Map<String, String>>[];
      if (!mounted) return;
      setState(() {
        _actives = actRes.rows;
        _cards = cards;
        _profiles = profiles;
        _hosts = hostRes.ok ? hostRes.rows : [];
        _bindings = bindRes.ok ? bindRes.rows : [];
        if (profiles.isNotEmpty && !profiles.any((p) => p['name'] == _genProfile)) {
          _genProfile = profiles.first['name'] ?? 'default';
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

  String _randomCode(int len, bool alnum) {
    final chars = alnum ? '23456789ABCDEFGHJKLMNPQRSTUVWXYZ' : '0123456789';
    final rnd = Random.secure();
    return List.generate(len, (_) => chars[rnd.nextInt(chars.length)]).join();
  }

  Future<void> _generateCards() async {
    if (_busy) return;
    final count = (int.tryParse(_countCtrl.text.trim()) ?? 1).clamp(1, 50);
    final prefix = _prefixCtrl.text.trim();
    final limTime = _timeLimCtrl.text.trim();
    final bVal = double.tryParse(_byteValCtrl.text.trim()) ?? 0;
    final limBytes = bVal > 0 ? (bVal * (_genByteUnit == 'GB' ? 1073741824 : 1048576)).round().toString() : '';
    final cmt = _commentCtrl.text.trim();
    await RouterStore.setNetworkName(_netNameCtrl.text);

    setState(() => _busy = true);
    final existing = _cards.map((e) => e.name.toLowerCase()).toSet();
    final created = <Map<String, String>>[];

    try {
      final api = MikroTikClient.instance;
      for (int i = 0; i < count; i++) {
        String code = '';
        int guard = 0;
        do {
          code = '$prefix${_randomCode(_genLen, _genAlnum)}';
          guard++;
        } while (existing.contains(code.toLowerCase()) && guard < 30);
        existing.add(code.toLowerCase());

        String pwd = '';
        if (_genPwdMode == 'same') pwd = code;
        if (_genPwdMode == 'rand') pwd = _randomCode(min(8, _genLen), _genAlnum);

        final params = <String, String>{
          'name': code,
          'profile': _genProfile,
          if (pwd.isNotEmpty) 'password': pwd,
          if (limTime.isNotEmpty) 'limit-uptime': limTime,
          if (limBytes.isNotEmpty) 'limit-bytes-total': limBytes,
          if (cmt.isNotEmpty) 'comment': cmt,
        };
        final r = await api.command('/ip/hotspot/user/add', params);
        if (r.ok) {
          created.add({
            'name': code,
            'password': pwd,
            'profile': _genProfile,
            'limitUptime': limTime,
            'limitBytes': bVal > 0 ? '$bVal $_genByteUnit' : '',
          });
        }
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _genCreated = created;
        });
        if (created.isNotEmpty) {
          showNovaToast(context, 'تم توليد ${created.length} كرت بنجاح ✓');
          _refresh();
        } else {
          showNovaToast(context, 'تعذر توليد الكروت', error: true);
        }
      }
    }
  }

  void _openVoucherStudio(Map<String, String> card) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _VoucherStudioSheet(
        netName: _netNameCtrl.text.trim().isEmpty ? 'SAIF.NET' : _netNameCtrl.text.trim(),
        card: card,
      ),
    );
  }

  Future<void> _cleanExpired() async {
    final targets = _cards.where((c) => !c.online && c.state == 'expired').toList();
    if (targets.isEmpty) {
      showNovaToast(context, 'لا توجد كروت منتهية للحذف');
      return;
    }
    setState(() => _busy = true);
    int done = 0;
    try {
      for (final c in targets) {
        final r = await MikroTikClient.instance.command('/ip/hotspot/user/remove', {'.id': c.id});
        if (r.ok) done++;
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        showNovaToast(context, 'تم تنظيف $done كرت منتهي ✓');
        _refresh();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final readyCnt = _cards.where((c) => c.state == 'ready').length;
    final expCnt = _cards.where((c) => c.state == 'expired').length;

    return Scaffold(
      backgroundColor: NovaColors.bg,
      body: NovaScaffoldBg(
        child: SafeArea(
          child: Column(
            children: [
              // Sticky Header
              Container(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                decoration: const BoxDecoration(
                  color: Color(0xEB05070C),
                  border: Border(bottom: BorderSide(color: Color(0x33D4AF37))),
                ),
                child: Column(
                  children: [
                    Row(
                      children: [
                        NovaIconButton(icon: Icons.arrow_back_rounded, onTap: () => Navigator.of(context).pop()),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('إدارة الهوتسبوت', style: TextStyle(color: NovaColors.goldLight, fontSize: 18.5, fontWeight: FontWeight.w900)),
                              Text('${_profiles.length} باقة • ${_hosts.length} جهاز بالبوابة', style: const TextStyle(color: NovaColors.muted, fontSize: 11.5)),
                            ],
                          ),
                        ),
                        NovaIconButton(icon: Icons.add_card_rounded, gold: true, onTap: () => setState(() => _tab = 2), tooltip: 'توليد كرت'),
                        const SizedBox(width: 6),
                        NovaIconButton(icon: Icons.refresh_rounded, onTap: _loading ? null : _refresh),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(child: _HsMiniStat('${_actives.length}', 'متصل الآن', NovaColors.online)),
                        const SizedBox(width: 6),
                        Expanded(child: _HsMiniStat('$readyCnt', 'كروت جاهزة', NovaColors.goldLight)),
                        const SizedBox(width: 6),
                        Expanded(child: _HsMiniStat('$expCnt', 'منتهية', NovaColors.offline)),
                        const SizedBox(width: 6),
                        Expanded(child: _HsMiniStat('${_cards.length}', 'كل الكروت', NovaColors.text)),
                      ],
                    ),
                    const SizedBox(height: 10),
                    // 4 Segmented Tabs
                    Container(
                      padding: const EdgeInsets.all(4),
                      decoration: BoxDecoration(
                        color: const Color(0xFF0A0E17),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: NovaColors.border),
                      ),
                      child: Row(
                        children: [
                          _segTab(0, 'المتصلون'),
                          _segTab(1, 'الكروت'),
                          _segTab(2, 'توليد كرت'),
                          _segTab(3, 'الباقات'),
                        ],
                      ),
                    ),
                    if (_tab != 2) ...[
                      const SizedBox(height: 8),
                      TextField(
                        onChanged: (v) => setState(() => _search = v),
                        decoration: const InputDecoration(
                          hintText: 'ابحث بالكود، IP، أو MAC...',
                          prefixIcon: Icon(Icons.search_rounded, color: NovaColors.gold),
                          contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        ),
                      ),
                    ],
                  ],
                ),
              ),

              Expanded(
                child: _error.isNotEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(20),
                          child: NovaCard(
                            borderColor: NovaColors.offline,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(_error, style: const TextStyle(color: Color(0xFFFCA5A5))),
                                const SizedBox(height: 10),
                                NovaGoldButton(label: 'إعادة المحاولة', onPressed: _refresh),
                              ],
                            ),
                          ),
                        ),
                      )
                    : _loading && _cards.isEmpty && _actives.isEmpty
                        ? const Center(child: CircularProgressIndicator(color: NovaColors.goldLight))
                        : _buildTabBody(),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _segTab(int idx, String label) {
    final on = _tab == idx;
    return Expanded(
      child: InkWell(
        onTap: () => setState(() => _tab = idx),
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            gradient: on ? NovaColors.goldGradient : null,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Center(
            child: Text(
              label,
              style: TextStyle(
                color: on ? const Color(0xFF090C12) : NovaColors.muted,
                fontSize: 12,
                fontWeight: FontWeight.w900,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTabBody() {
    final needle = _search.trim().toLowerCase();

    if (_tab == 0) {
      final list = _actives.where((a) {
        if (needle.isEmpty) return true;
        return '${a['user']} ${a['address']} ${a['mac-address']}'.toLowerCase().contains(needle);
      }).toList();
      if (list.isEmpty) return const Center(child: Text('لا يوجد متصلون على الهوتسبوت حالياً', style: TextStyle(color: NovaColors.muted)));
      return ListView.builder(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 24),
        itemCount: list.length,
        itemBuilder: (_, i) {
          final a = list[i];
          return Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: NovaCard(
              accentStripe: NovaColors.online,
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            NovaTag(text: a['user'] ?? '—', color: NovaColors.goldLight, bgColor: NovaColors.goldBg, ltr: true),
                            const SizedBox(width: 6),
                            const NovaTag(text: 'متصل', color: NovaColors.online, bgColor: NovaColors.onlineBg),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 5,
                          runSpacing: 4,
                          children: [
                            if ((a['address'] ?? '').isNotEmpty) NovaTag(text: a['address']!, ltr: true),
                            NovaTag(text: '↓ ${fmtBytes(parseNum(a['bytes-out']))} • ↑ ${fmtBytes(parseNum(a['bytes-in']))}', color: NovaColors.sky, bgColor: NovaColors.skyBg, ltr: true),
                            if ((a['uptime'] ?? '').isNotEmpty) NovaTag(text: '⏱ ${fmtUptimeAr(a['uptime'])}'),
                          ],
                        ),
                      ],
                    ),
                  ),
                  NovaIconButton(
                    icon: Icons.power_settings_new_rounded,
                    color: NovaColors.offline,
                    tooltip: 'فصل الجلسة',
                    onTap: () async {
                      final r = await MikroTikClient.instance.command('/ip/hotspot/active/remove', {'.id': a['.id'] ?? ''});
                      if (mounted) {
                        showNovaToast(context, r.ok ? 'تم فصل الجلسة ✓' : r.error, error: !r.ok);
                        if (r.ok) _refresh();
                      }
                    },
                  ),
                ],
              ),
            ),
          );
        },
      );
    }

    if (_tab == 1) {
      final list = _cards.where((c) {
        if (_cardFilter != 'all' && c.state != _cardFilter) return false;
        if (needle.isNotEmpty && !'${c.name} ${c.profile} ${c.comment}'.toLowerCase().contains(needle)) return false;
        return true;
      }).toList();
      final expCount = _cards.where((c) => !c.online && c.state == 'expired').length;

      return Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: SizedBox(
              height: 34,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  _chip('الكل (${_cards.length})', _cardFilter == 'all', () => setState(() => _cardFilter = 'all')),
                  _chip('جاهز', _cardFilter == 'ready', () => setState(() => _cardFilter = 'ready')),
                  _chip('شغّال', _cardFilter == 'used', () => setState(() => _cardFilter = 'used')),
                  _chip('منتهي', _cardFilter == 'expired', () => setState(() => _cardFilter = 'expired')),
                  _chip('معطّل', _cardFilter == 'disabled', () => setState(() => _cardFilter = 'disabled')),
                  if (expCount > 0)
                    Padding(
                      padding: const EdgeInsets.only(left: 6),
                      child: InkWell(
                        onTap: _busy ? null : _cleanExpired,
                        borderRadius: BorderRadius.circular(999),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          decoration: BoxDecoration(
                            color: NovaColors.offlineBg,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(color: NovaColors.offline),
                          ),
                          child: Center(
                            child: Text('🧹 تنظيف المنتهي ($expCount)', style: const TextStyle(color: Color(0xFFFCA5A5), fontSize: 11.5, fontWeight: FontWeight.w800)),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          Expanded(
            child: list.isEmpty
                ? const Center(child: Text('لا توجد كروت مطابقة', style: TextStyle(color: NovaColors.muted)))
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(12, 6, 12, 24),
                    itemCount: list.length,
                    itemBuilder: (_, i) {
                      final c = list[i];
                      final stColor = c.state == 'ready'
                          ? NovaColors.online
                          : (c.state == 'used' ? NovaColors.sky : NovaColors.offline);
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: NovaCard(
                          accentStripe: stColor,
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Wrap(
                                      spacing: 6,
                                      runSpacing: 4,
                                      children: [
                                        InkWell(
                                          onTap: () async {
                                            await copyToClipboard(c.name);
                                            if (mounted) showNovaToast(context, 'تم نسخ الكود ${c.name} ✓');
                                          },
                                          child: NovaTag(text: c.name, color: NovaColors.goldLight, bgColor: NovaColors.goldBg, ltr: true),
                                        ),
                                        NovaTag(text: c.profile, ltr: true),
                                        if (c.online) const NovaTag(text: 'متصل', color: NovaColors.online, bgColor: NovaColors.onlineBg),
                                      ],
                                    ),
                                    if (c.limitUptime.isNotEmpty || c.comment.isNotEmpty) ...[
                                      const SizedBox(height: 5),
                                      Text(
                                        [if (c.limitUptime.isNotEmpty) '⏱ ${c.limitUptime}', if (c.comment.isNotEmpty) c.comment].join(' • '),
                                        style: const TextStyle(color: NovaColors.muted, fontSize: 11.5),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                              NovaIconButton(
                                icon: Icons.image_rounded,
                                color: NovaColors.goldLight,
                                tooltip: 'صورة بطاقة للواتساب',
                                onTap: () => _openVoucherStudio({
                                  'name': c.name,
                                  'password': c.password,
                                  'profile': c.profile,
                                  'limitUptime': c.limitUptime,
                                  'limitBytes': c.limBytes > 0 ? fmtBytes(c.limBytes) : '',
                                }),
                              ),
                              const SizedBox(width: 6),
                              NovaIconButton(
                                icon: Icons.delete_outline_rounded,
                                color: NovaColors.offline,
                                tooltip: 'حذف الكرت',
                                onTap: () async {
                                  final r = await MikroTikClient.instance.command('/ip/hotspot/user/remove', {'.id': c.id});
                                  if (mounted) {
                                    showNovaToast(context, r.ok ? 'تم حذف الكرت ${c.name} ✓' : r.error, error: !r.ok);
                                    if (r.ok) _refresh();
                                  }
                                },
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      );
    }

    if (_tab == 2) {
      final profNames = _profiles.map((p) => (p['name'] ?? '').trim()).where((e) => e.isNotEmpty).toList();
      if (profNames.isEmpty) profNames.add('default');
      if (!profNames.contains(_genProfile)) _genProfile = profNames.first;

      return SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 26),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            NovaCard(
              borderColor: NovaColors.borderGold,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text('⚡ توليد كروت فورية', style: TextStyle(color: NovaColors.goldLight, fontSize: 15, fontWeight: FontWeight.w900)),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(child: TextField(controller: _netNameCtrl, decoration: const InputDecoration(labelText: 'اسم الشبكة'))),
                      const SizedBox(width: 8),
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: _genProfile,
                          dropdownColor: NovaColors.surface2,
                          decoration: const InputDecoration(labelText: 'الباقة'),
                          items: profNames.map((p) => DropdownMenuItem(value: p, child: LtrText(p))).toList(),
                          onChanged: (v) {
                            if (v != null) setState(() => _genProfile = v);
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _countCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: 'العدد (1-50)'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: DropdownButtonFormField<int>(
                          value: _genLen,
                          dropdownColor: NovaColors.surface2,
                          decoration: const InputDecoration(labelText: 'طول الكود'),
                          items: [6, 7, 8, 9, 10].map((n) => DropdownMenuItem(value: n, child: Text('$n خانات'))).toList(),
                          onChanged: (v) {
                            if (v != null) setState(() => _genLen = v);
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<bool>(
                          value: _genAlnum,
                          dropdownColor: NovaColors.surface2,
                          decoration: const InputDecoration(labelText: 'النوع'),
                          items: const [
                            DropdownMenuItem(value: false, child: Text('أرقام فقط')),
                            DropdownMenuItem(value: true, child: Text('أرقام وحروف')),
                          ],
                          onChanged: (v) {
                            if (v != null) setState(() => _genAlnum = v);
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: _genPwdMode,
                          dropdownColor: NovaColors.surface2,
                          decoration: const InputDecoration(labelText: 'كلمة المرور'),
                          items: const [
                            DropdownMenuItem(value: 'none', child: Text('بدون')),
                            DropdownMenuItem(value: 'same', child: Text('نفس الكود')),
                            DropdownMenuItem(value: 'rand', child: Text('عشوائية')),
                          ],
                          onChanged: (v) {
                            if (v != null) setState(() => _genPwdMode = v);
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: Directionality(
                          textDirection: TextDirection.ltr,
                          child: TextField(controller: _timeLimCtrl, decoration: const InputDecoration(labelText: 'حد الوقت', hintText: '1d / 3h')),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(controller: _byteValCtrl, keyboardType: TextInputType.number, decoration: InputDecoration(labelText: 'الرصيد ($_genByteUnit)')),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(child: Directionality(textDirection: TextDirection.ltr, child: TextField(controller: _prefixCtrl, decoration: const InputDecoration(labelText: 'بادئة', hintText: 'S-')))),
                      const SizedBox(width: 8),
                      Expanded(child: TextField(controller: _commentCtrl, decoration: const InputDecoration(labelText: 'تعليق / البائع'))),
                    ],
                  ),
                  const SizedBox(height: 14),
                  NovaGoldButton(label: 'توليد الكروت الآن', icon: Icons.bolt_rounded, loading: _busy, onPressed: _generateCards),
                ],
              ),
            ),
            if (_genCreated.isNotEmpty) ...[
              const SizedBox(height: 12),
              NovaCard(
                borderColor: NovaColors.online,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('✅ تم توليد ${_genCreated.length} كرت', style: const TextStyle(color: NovaColors.online, fontWeight: FontWeight.w900)),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: NovaGoldButton(
                            label: 'صورة بطاقة PNG',
                            icon: Icons.image_rounded,
                            height: 42,
                            onPressed: () => _openVoucherStudio(_genCreated.first),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: NovaGhostButton(
                            label: 'نسخ الكل للواتساب',
                            icon: Icons.copy_rounded,
                            height: 42,
                            onPressed: () async {
                              final lines = ['📶 *${_netNameCtrl.text}* — كروت (${_genCreated.length})'];
                              for (int i = 0; i < _genCreated.length; i++) {
                                final c = _genCreated[i];
                                lines.add('${i + 1}. `${c['name']}`${(c['password'] ?? '').isNotEmpty ? ' / ${c['password']}' : ''}');
                              }
                              await copyToClipboard(lines.join('\n'));
                              if (mounted) showNovaToast(context, 'تم نسخ الكروت للواتساب ✓');
                            },
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: _genCreated.map((c) => InkWell(
                            onTap: () => _openVoucherStudio(c),
                            child: NovaTag(text: c['name'] ?? '', color: NovaColors.goldLight, bgColor: NovaColors.goldBg, ltr: true),
                          )).toList(),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      );
    }

    // Tab 3: Profiles & Gateway Hosts (Bypass)
    final bypasses = _bindings.where((b) => b['type'] == 'bypassed').toList();
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 24),
      children: [
        const Text('📦 الباقات', style: TextStyle(color: NovaColors.goldLight, fontSize: 13.5, fontWeight: FontWeight.w900)),
        const SizedBox(height: 8),
        ..._profiles.map((p) => Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: NovaCard(
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          LtrText(p['name'] ?? '—', style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w900)),
                          const SizedBox(height: 4),
                          Wrap(
                            spacing: 6,
                            children: [
                              NovaTag(text: (p['rate-limit'] ?? '').isNotEmpty ? '⚡ ${p['rate-limit']}' : 'سرعة مفتوحة', color: NovaColors.sky, bgColor: NovaColors.skyBg, ltr: true),
                              NovaTag(text: '👥 أجهزة: ${p['shared-users'] ?? '1'}'),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            )),
        if (bypasses.isNotEmpty) ...[
          const SizedBox(height: 10),
          Text('🛡 أجهزة Bypass النشطة (${bypasses.length})', style: const TextStyle(color: NovaColors.sky, fontSize: 13.5, fontWeight: FontWeight.w900)),
          const SizedBox(height: 8),
          ...bypasses.map((b) => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: NovaCard(
                  accentStripe: NovaColors.sky,
                  child: Row(
                    children: [
                      Expanded(child: LtrText(b['mac-address'] ?? b['address'] ?? '—', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800))),
                      NovaGhostButton(
                        label: 'إلغاء',
                        height: 34,
                        color: const Color(0xFFFCA5A5),
                        borderColor: NovaColors.offline,
                        onPressed: () async {
                          final r = await MikroTikClient.instance.command('/ip/hotspot/ip-binding/remove', {'.id': b['.id'] ?? ''});
                          if (mounted) {
                            showNovaToast(context, r.ok ? 'تم إلغاء Bypass ✓' : r.error, error: !r.ok);
                            if (r.ok) _refresh();
                          }
                        },
                      ),
                    ],
                  ),
                ),
              )),
        ],
        const SizedBox(height: 10),
        Text('📡 الأجهزة المتصلة بالبوابة (${_hosts.length})', style: const TextStyle(color: NovaColors.goldLight, fontSize: 13.5, fontWeight: FontWeight.w900)),
        const SizedBox(height: 8),
        ..._hosts.take(60).map((h) {
          final isBy = isRouterTrue(h['bypassed']);
          final isAu = isRouterTrue(h['authorized']);
          return Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: NovaCard(
              accentStripe: isBy ? NovaColors.sky : (isAu ? NovaColors.online : NovaColors.warn),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        LtrText(h['to-address'] ?? h['address'] ?? '—', style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w900)),
                        const SizedBox(height: 3),
                        LtrText(h['mac-address'] ?? '', style: const TextStyle(color: NovaColors.muted, fontSize: 11.5)),
                      ],
                    ),
                  ),
                  if (!isBy && (h['mac-address'] ?? '').isNotEmpty)
                    NovaGhostButton(
                      label: 'Bypass',
                      height: 34,
                      color: NovaColors.goldLight,
                      borderColor: NovaColors.borderGold,
                      onPressed: () async {
                        final r = await MikroTikClient.instance.command('/ip/hotspot/ip-binding/add', {
                          'mac-address': h['mac-address']!.toUpperCase(),
                          'type': 'bypassed',
                          'comment': 'NOVA_BYPASS',
                        });
                        if (mounted) {
                          showNovaToast(context, r.ok ? 'تم عمل Bypass ✓' : r.error, error: !r.ok);
                          if (r.ok) _refresh();
                        }
                      },
                    ),
                ],
              ),
            ),
          );
        }),
      ],
    );
  }

  Widget _chip(String lbl, bool on, VoidCallback onTap) {
    return Padding(
      padding: const EdgeInsets.only(left: 6),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            gradient: on ? NovaColors.goldGradient : null,
            color: on ? null : const Color(0xFF141B2B),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: on ? NovaColors.goldLight : NovaColors.borderStrong),
          ),
          child: Center(
            child: Text(lbl, style: TextStyle(color: on ? const Color(0xFF090C12) : NovaColors.text, fontSize: 11.5, fontWeight: FontWeight.w800)),
          ),
        ),
      ),
    );
  }
}

class _HsMiniStat extends StatelessWidget {
  final String v;
  final String l;
  final Color c;
  const _HsMiniStat(this.v, this.l, this.c);

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
      decoration: BoxDecoration(
        gradient: NovaColors.cardGradient,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: NovaColors.border),
      ),
      child: Column(
        children: [
          LtrText(v, style: TextStyle(color: c, fontSize: 16, fontWeight: FontWeight.w900)),
          Text(l, style: const TextStyle(color: NovaColors.textSub, fontSize: 10, fontWeight: FontWeight.w700), maxLines: 1, overflow: TextOverflow.ellipsis),
        ],
      ),
    );
  }
}

class _VoucherStudioSheet extends StatefulWidget {
  final String netName;
  final Map<String, String> card;
  const _VoucherStudioSheet({required this.netName, required this.card});

  @override
  State<_VoucherStudioSheet> createState() => _VoucherStudioSheetState();
}

class _VoucherStudioSheetState extends State<_VoucherStudioSheet> {
  final GlobalKey _key = GlobalKey();

  String _txt() {
    final c = widget.card;
    return [
      '📶 *${widget.netName}* — بطاقة إنترنت',
      '🔑 الكود: *${c['name']}*',
      if ((c['password'] ?? '').isNotEmpty && c['password'] != c['name']) '🔒 كلمة المرور: *${c['password']}*',
      '📦 الباقة: ${c['profile'] ?? ''}',
      if ((c['limitUptime'] ?? '').isNotEmpty) '⏱ الصلاحية: ${c['limitUptime']}',
      if ((c['limitBytes'] ?? '').isNotEmpty) '📊 الرصيد: ${c['limitBytes']}',
    ].join('\n');
  }

  Future<void> _share() async {
    try {
      final b = _key.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (b == null) return;
      final img = await b.toImage(pixelRatio: 2.5);
      final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
      if (bytes == null) return;
      await sharePngBytes(bytes.buffer.asUint8List(), 'voucher_${widget.card['name']}.png', caption: _txt());
    } catch (_) {
      await copyToClipboard(_txt());
      if (mounted) showNovaToast(context, 'تم نسخ الكرت نصياً');
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.card;
    return Container(
      decoration: const BoxDecoration(
        color: Color(0xFF0C101B),
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(top: BorderSide(color: NovaColors.gold, width: 2)),
      ),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Expanded(child: Text('استوديو البطاقة', style: TextStyle(color: NovaColors.goldLight, fontSize: 16, fontWeight: FontWeight.w900))),
                NovaIconButton(icon: Icons.close_rounded, onTap: () => Navigator.of(context).pop()),
              ],
            ),
            const SizedBox(height: 12),
            RepaintBoundary(
              key: _key,
              child: Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  gradient: NovaColors.heroGradient,
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(color: NovaColors.gold, width: 2.2),
                ),
                child: Column(
                  children: [
                    Text(widget.netName, style: const TextStyle(color: NovaColors.goldLight, fontSize: 22, fontWeight: FontWeight.w900)),
                    const SizedBox(height: 3),
                    const Text('بطاقة دخول الإنترنت • HOTSPOT VOUCHER', style: TextStyle(color: NovaColors.muted, fontSize: 11)),
                    const SizedBox(height: 16),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 12),
                      decoration: BoxDecoration(
                        color: NovaColors.goldBg,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: NovaColors.gold, width: 1.5),
                      ),
                      child: Column(
                        children: [
                          const Text('رمز الدخول (CODE)', style: TextStyle(color: NovaColors.textSub, fontSize: 11.5, fontWeight: FontWeight.w700)),
                          const SizedBox(height: 6),
                          LtrText(
                            c['name'] ?? '',
                            style: const TextStyle(color: Colors.white, fontSize: 32, fontWeight: FontWeight.w900, letterSpacing: 2),
                          ),
                          if ((c['password'] ?? '').isNotEmpty && c['password'] != c['name']) ...[
                            const SizedBox(height: 6),
                            LtrText('Pass: ${c['password']}', style: const TextStyle(color: NovaColors.goldLight, fontSize: 14, fontWeight: FontWeight.w800)),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      alignment: WrapAlignment.center,
                      children: [
                        NovaTag(text: 'الباقة: ${c['profile'] ?? ''}', color: NovaColors.goldLight, bgColor: NovaColors.goldBg),
                        if ((c['limitUptime'] ?? '').isNotEmpty) NovaTag(text: '⏱ ${c['limitUptime']}'),
                        if ((c['limitBytes'] ?? '').isNotEmpty) NovaTag(text: '📊 ${c['limitBytes']}'),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 14),
            NovaGoldButton(
              label: 'إرسال البطاقة للواتساب كصورة',
              icon: Icons.share_rounded,
              gradient: NovaColors.okGradient,
              textColor: const Color(0xFF031B0D),
              onPressed: _share,
            ),
            const SizedBox(height: 8),
            NovaGhostButton(
              label: 'نسخ نص الكرت للواتساب',
              icon: Icons.copy_rounded,
              onPressed: () async {
                await copyToClipboard(_txt());
                if (context.mounted) showNovaToast(context, 'تم نسخ نص الكرت ✓');
              },
            ),
          ],
        ),
      ),
    );
  }
}
