import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import '../../core/mikrotik/mikrotik_client.dart';
import '../../core/storage/nova_db.dart';
import '../../core/theme/nova_theme.dart';
import '../../core/theme/nova_theme_pro.dart';
import '../../core/utils/router_parsers.dart';

/// ============================================================================
/// NOVA BLACK-BOX BACKUP & RESTORE VAULT PRO
/// File: lib/features/backup/backup_restore_screen.dart
///
/// Two-layers-deeper RouterOS v6/v7 Disaster Recovery & Vault Center:
///  • Animated Dual-Ring Vault Storage & Protection Telemetry Hero Gauge
///  • 100% Reactive to all 4 NovaThemePro palettes (Obsidian Gold, Aurora Emerald,
///    Crimson Noir, Cobalt Ice) via NovaThemeScope, NovaBackdrop & NovaProCard
///  • 4 Pro Operational Tabs:
///      1) Vault (الخزنة):
///         - Instant Encrypted `.backup` creator (optional AES password or unencrypted)
///         - Instant `.rsc` RouterOS export (full / show-sensitive / compact)
///         - Filterable & searchable snapshots timeline with exact size & timestamp
///         - Safe Restore Engine: optional decryption password + auto pre-restore
///           safety snapshot (`pre_restore_...`) before reboot!
///         - Direct `.rsc` Script Inspector (syntax-tinted viewer, copy & share)
///         - Safe `/import` execution & 1-tap Smart Rotation (keep latest 3/5)
///      2) Auto-Scheduler (الجدولة التلقائية):
///         - Real `/system/scheduler` manager on RouterOS
///         - 1-Tap Auto-Backup Installer (Daily / Every 3d / Weekly, custom dawn
///           time, Backup+RSC or Backup-only, rolling overwrite so flash stays safe)
///         - Enable / Disable / Run-Count / Delete live schedules
///      3) Off-Router & Local DB (سحب للخارج):
///         - Real Off-Router Config Dumper over API 8728: extracts live PPPoE,
///           Profiles, Hotspot, Multi-WAN Routes, Mangle/PCC/NAT/Address-Lists,
///           Simple Queues & WireGuard Peers into a valid `.rsc` file on your phone
///           and shares directly to Google Drive / WhatsApp / Telegram!
///         - Nova SQLite Local DB Vault: live counts (Towers, Subscribers Meta,
///           Payments Ledger + Total $), JSON Export & Safe JSON Merge Restore!
///      4) Storage & Audit (الذاكرة):
///         - Segmented Flash Usage Bar (.backup vs .rsc vs Other vs Free)
///         - Large non-backup files inspector + 1-tap cleanup
///         - Pre-Upgrade Safety Checklist & Safe Router Reboot
/// ============================================================================

class _RouterFile {
  final String id;
  final String name;
  final String type;
  final double sizeBytes;
  final String createdAt;
  final String contents;

  const _RouterFile({
    required this.id,
    required this.name,
    required this.type,
    required this.sizeBytes,
    required this.createdAt,
    required this.contents,
  });

  bool get isBackup => name.toLowerCase().endsWith('.backup');
  bool get isRsc => name.toLowerCase().endsWith('.rsc');
  bool get isSnapshot => isBackup || isRsc;
  bool get isDir => type.toLowerCase() == 'directory';
}

class _AutoSched {
  final String id;
  final String name;
  final String startDate;
  final String startTime;
  final String interval;
  final String nextRun;
  final String runCount;
  final String onEvent;
  final String comment;
  final bool disabled;

  const _AutoSched({
    required this.id,
    required this.name,
    required this.startDate,
    required this.startTime,
    required this.interval,
    required this.nextRun,
    required this.runCount,
    required this.onEvent,
    required this.comment,
    required this.disabled,
  });

  bool get isBackupRelated {
    final hay = '$name $onEvent $comment'.toLowerCase();
    return hay.contains('backup') || hay.contains('export') || hay.contains('nova_auto');
  }
}

void _hTap() {
  try {
    HapticFeedback.selectionClick();
  } catch (_) {}
}

void _hMed() {
  try {
    HapticFeedback.lightImpact();
  } catch (_) {}
}

void _hHeavy() {
  try {
    HapticFeedback.mediumImpact();
  } catch (_) {}
}

String _rscVal(String raw) {
  final s = raw.trim();
  if (s.isEmpty) return '""';
  if (RegExp(r'^[A-Za-z0-9_./:-]+$').hasMatch(s)) return s;
  final escaped = s.replaceAll('\\', '\\\\').replaceAll('"', '\\"').replaceAll('\$', '\\\$');
  return '"$escaped"';
}

class BackupRestoreScreen extends StatefulWidget {
  const BackupRestoreScreen({super.key});

  @override
  State<BackupRestoreScreen> createState() => _BackupRestoreScreenState();
}

class _BackupRestoreScreenState extends State<BackupRestoreScreen> with SingleTickerProviderStateMixin {
  late final AnimationController _pulseCtrl;

  // 0: Vault, 1: Auto-Scheduler, 2: Off-Router & DB, 3: Storage & Audit
  int _tab = 0;

  bool _loading = true;
  bool _busy = false;
  String _busyLabel = '';
  String _error = '';

  // Router Identity & Flash Storage
  String _identity = 'Nova';
  String _board = '—';
  String _version = '—';
  double _hddTotalBytes = 0;
  double _hddFreeBytes = 0;

  // Router Files & Schedulers
  List<_RouterFile> _allFiles = [];
  List<_AutoSched> _schedulers = [];

  // Vault filters
  final _searchCtrl = TextEditingController();
  String _fileFilter = 'snapshots'; // snapshots | backup | rsc | all

  // Auto-Scheduler form
  String _schedInterval = '1d 00:00:00'; // 1d | 3d | 7d
  String _schedTime = '03:00:00';
  bool _schedIncludeRsc = true;
  bool _schedRollingOverwrite = true;

  // Off-Router RSC Extractor selections
  bool _dumpPppoe = true;
  bool _dumpHotspot = true;
  bool _dumpRoutes = true;
  bool _dumpFirewall = true;
  bool _dumpQueues = true;
  bool _dumpWireguard = true;
  String _lastDumpedScript = '';
  int _lastDumpedLines = 0;

  // Local SQLite DB Stats
  int _dbTowers = 0;
  int _dbMeta = 0;
  int _dbPayments = 0;
  double _dbPaymentsSum = 0;

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 2200))..repeat();
    _loadAll();
  }

  @override
  void dispose() {
    _pulseCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadAll() async {
    setState(() {
      _loading = true;
      _error = '';
    });
    final api = MikroTikClient.instance;
    try {
      final fRes = await api.command('/file/print', {'.proplist': '.id,name,type,size,creation-time'});
      if (!fRes.ok) {
        if (mounted) {
          setState(() {
            _error = fRes.error;
            _loading = false;
          });
        }
        return;
      }

      final idRes = await api.command('/system/identity/print');
      final resRes = await api.command('/system/resource/print', {'.proplist': 'board-name,version,total-hdd-space,free-hdd-space'});
      final schRes = await api.command('/system/scheduler/print');

      // Local SQLite DB Telemetry
      final towers = await NovaDb.instance.getCustomTowers();
      final meta = await NovaDb.instance.getAllMeta();
      final pays = await NovaDb.instance.getPayments(limit: 5000);
      final paySum = pays.fold<double>(0, (s, e) => s + e.amount);

      if (!mounted) return;

      final files = <_RouterFile>[];
      for (final r in fRes.rows) {
        final name = (r['name'] ?? '').trim();
        if (name.isEmpty) continue;
        files.add(_RouterFile(
          id: r['.id'] ?? '',
          name: name,
          type: (r['type'] ?? '').trim(),
          sizeBytes: parseNum(r['size']),
          createdAt: (r['creation-time'] ?? '').trim(),
          contents: (r['contents'] ?? '').trim(),
        ));
      }
      // Sort newest-looking creation time / snapshots first
      files.sort((a, b) {
        if (a.isSnapshot != b.isSnapshot) return a.isSnapshot ? -1 : 1;
        final c = b.createdAt.compareTo(a.createdAt);
        if (c != 0) return c;
        return b.name.compareTo(a.name);
      });

      final scheds = <_AutoSched>[];
      if (schRes.ok) {
        for (final s in schRes.rows) {
          scheds.add(_AutoSched(
            id: s['.id'] ?? '',
            name: (s['name'] ?? '').trim(),
            startDate: (s['start-date'] ?? '').trim(),
            startTime: (s['start-time'] ?? '').trim(),
            interval: (s['interval'] ?? '').trim(),
            nextRun: (s['next-run'] ?? '').trim(),
            runCount: (s['run-count'] ?? '0').trim(),
            onEvent: (s['on-event'] ?? '').trim(),
            comment: (s['comment'] ?? '').trim(),
            disabled: isRouterTrue(s['disabled']),
          ));
        }
        scheds.sort((a, b) {
          if (a.isBackupRelated != b.isBackupRelated) return a.isBackupRelated ? -1 : 1;
          return a.name.compareTo(b.name);
        });
      }

      final r0 = resRes.ok && resRes.rows.isNotEmpty ? resRes.rows.first : const <String, String>{};
      final idName = idRes.ok && idRes.rows.isNotEmpty ? (idRes.rows.first['name'] ?? '').trim() : '';

      setState(() {
        _identity = idName.isNotEmpty ? idName : 'Nova';
        _board = (r0['board-name'] ?? '').isNotEmpty ? r0['board-name']! : '—';
        _version = (r0['version'] ?? '').split(' ').take(2).join(' ').trim();
        _hddTotalBytes = parseNum(r0['total-hdd-space']);
        _hddFreeBytes = parseNum(r0['free-hdd-space']);
        _allFiles = files;
        _schedulers = scheds;
        _dbTowers = towers.length;
        _dbMeta = meta.length;
        _dbPayments = pays.length;
        _dbPaymentsSum = paySum;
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

  String _stampName(String prefix) {
    final now = DateTime.now();
    final hh = now.hour.toString().padLeft(2, '0');
    final mm = now.minute.toString().padLeft(2, '0');
    return '${prefix}_${fmtDateIso(now)}_$hh$mm';
  }

  // ---------------------------------------------------------------------------
  // 1. SNAPSHOT CREATION DIALOGS (ENCRYPTED .BACKUP & CUSTOM .RSC)
  // ---------------------------------------------------------------------------

  Future<void> _openCreateBackupSheet() async {
    _hTap();
    final pal = NovaThemeScope.of(context);
    final nameCtrl = TextEditingController(text: _stampName('nova'));
    final passCtrl = TextEditingController();
    bool encrypt = false;
    bool alsoRsc = true;

    await showModalBottomSheet<void>(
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
                const SizedBox(height: 14),
                Text('إنشاء لقطة خزنة جديدة', style: TextStyle(color: pal.g1, fontSize: 18, fontWeight: FontWeight.w700)),
                const SizedBox(height: 4),
                Text('تحفظ كامل إعدادات الراوتر الثنائية مع خيار التشفير ونسخة RSC مرافقة', style: TextStyle(color: pal.muted, fontSize: 12)),
                const SizedBox(height: 14),
                Directionality(
                  textDirection: TextDirection.ltr,
                  child: TextField(
                    controller: nameCtrl,
                    style: TextStyle(color: pal.text, fontSize: 14),
                    decoration: const InputDecoration(labelText: 'اسم النسخة (بدون امتداد)'),
                  ),
                ),
                const SizedBox(height: 8),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  activeTrackColor: pal.g2,
                  title: Text('تشفير النسخة بكلمة مرور AES', style: TextStyle(color: pal.text, fontSize: 13.5, fontWeight: FontWeight.w600)),
                  subtitle: Text('تمنع استعادة النسخة بدون كلمة السر', style: TextStyle(color: pal.muted, fontSize: 11)),
                  value: encrypt,
                  onChanged: (v) => setS(() => encrypt = v),
                ),
                if (encrypt) ...[
                  const SizedBox(height: 6),
                  Directionality(
                    textDirection: TextDirection.ltr,
                    child: TextField(
                      controller: passCtrl,
                      obscureText: true,
                      style: TextStyle(color: pal.text, fontSize: 14),
                      decoration: const InputDecoration(labelText: 'كلمة سر التشفير'),
                    ),
                  ),
                  const SizedBox(height: 6),
                ],
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  activeTrackColor: pal.ok,
                  title: Text('تصدير سكربت .rsc مرافق تلقائياً', style: TextStyle(color: pal.text, fontSize: 13.5, fontWeight: FontWeight.w600)),
                  subtitle: Text('ينفعك لو بدّلت الراوتر لموديل مختلف لاحقاً', style: TextStyle(color: pal.muted, fontSize: 11)),
                  value: alsoRsc,
                  onChanged: (v) => setS(() => alsoRsc = v),
                ),
                const SizedBox(height: 12),
                _VaultBtn(
                  label: alsoRsc ? 'حفظ Backup + RSC الآن' : 'حفظ Backup الآن',
                  icon: Icons.verified_user_outlined,
                  primary: true,
                  onTap: () async {
                    final rawName = nameCtrl.text.trim().replaceAll(RegExp(r'\.(backup|rsc)$', caseSensitive: false), '');
                    if (rawName.isEmpty) {
                      showNovaToast(ctx, 'أدخل اسماً للنسخة', error: true);
                      return;
                    }
                    final pwd = passCtrl.text.trim();
                    if (encrypt && pwd.isEmpty) {
                      showNovaToast(ctx, 'أدخل كلمة سر التشفير أو أوقف خيار التشفير', error: true);
                      return;
                    }
                    Navigator.of(ctx).pop();
                    await _createRouterSnapshot(name: rawName, password: encrypt ? pwd : '', alsoRsc: alsoRsc);
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _createRouterSnapshot({
    required String name,
    required String password,
    required bool alsoRsc,
  }) async {
    _hHeavy();
    setState(() {
      _busy = true;
      _busyLabel = 'جارٍ حفظ النسخة $name…';
    });
    final api = MikroTikClient.instance;
    try {
      final params = <String, String>{
        'name': name,
        if (password.isNotEmpty) 'password': password else 'dont-encrypt': 'yes',
      };
      var r = await api.command('/system/backup/save', params, const Duration(seconds: 25));
      if (!r.ok && params.containsKey('dont-encrypt')) {
        r = await api.command('/system/backup/save', {'name': name}, const Duration(seconds: 25));
      }
      if (!r.ok) throw Exception(r.error);

      if (alsoRsc) {
        if (mounted) setState(() => _busyLabel = 'جارٍ تصدير السكربت $name.rsc…');
        var er = await api.command('/export', {'file': name, 'show-sensitive': 'yes'}, const Duration(seconds: 35));
        if (!er.ok) {
          er = await api.command('/export', {'file': name}, const Duration(seconds: 35));
        }
      }
      if (mounted) {
        showNovaToast(context, alsoRsc ? 'تم إنشاء $name.backup و $name.rsc بنجاح ✓' : 'تم إنشاء $name.backup بنجاح ✓');
      }
      await _loadAll();
    } catch (e) {
      if (mounted) showNovaToast(context, e.toString().replaceFirst('Exception: ', ''), error: true);
    } finally {
      if (mounted) setState(() { _busy = false; _busyLabel = ''; });
    }
  }

  Future<void> _quickExportRsc() async {
    _hMed();
    final name = _stampName('nova_cfg');
    setState(() {
      _busy = true;
      _busyLabel = 'جارٍ تصدير $name.rsc…';
    });
    final api = MikroTikClient.instance;
    try {
      var r = await api.command('/export', {'file': name, 'show-sensitive': 'yes'}, const Duration(seconds: 35));
      if (!r.ok) {
        r = await api.command('/export', {'file': name}, const Duration(seconds: 35));
      }
      if (!r.ok) throw Exception(r.error);
      if (mounted) showNovaToast(context, 'تم تصدير السكربت $name.rsc ✓');
      await _loadAll();
    } catch (e) {
      if (mounted) showNovaToast(context, e.toString().replaceFirst('Exception: ', ''), error: true);
    } finally {
      if (mounted) setState(() { _busy = false; _busyLabel = ''; });
    }
  }

  // ---------------------------------------------------------------------------
  // 2. SAFE RESTORE ENGINE (PRE-RESTORE SAFETY SNAPSHOT + OPTIONAL PASSWORD)
  // ---------------------------------------------------------------------------

  Future<void> _openSafeRestoreSheet(_RouterFile file) async {
    _hMed();
    final pal = NovaThemeScope.of(context);
    final passCtrl = TextEditingController();
    bool takeSafetyFirst = true;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => Container(
          padding: EdgeInsets.fromLTRB(18, 12, 18, 22 + MediaQuery.of(ctx).viewInsets.bottom + MediaQuery.paddingOf(ctx).bottom),
          decoration: BoxDecoration(
            gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [pal.cardTop, pal.cardBot]),
            borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
            border: Border(top: BorderSide(color: pal.warn.withAlpha(0x88), width: 1.4)),
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(child: Container(width: 42, height: 4, decoration: BoxDecoration(color: const Color(0x26FFFFFF), borderRadius: BorderRadius.circular(4)))),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(color: pal.warnBg, borderRadius: BorderRadius.circular(13)),
                      child: Icon(Icons.restore_rounded, color: pal.warn, size: 23),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('الاستعادة الآمنة للراوتر', style: TextStyle(color: pal.warn, fontSize: 17.5, fontWeight: FontWeight.w800)),
                          _Ltr(file.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.muted, fontSize: 11.5)),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(11),
                  decoration: BoxDecoration(color: pal.errBg, borderRadius: BorderRadius.circular(14)),
                  child: Text(
                    'تنبيه: استعادة النسخة ستعيد تشغيل الراوتر فوراً وتستبدل الإعدادات الحالية (${fmtBytes(file.sizeBytes)} • ${file.createdAt}).',
                    style: TextStyle(color: pal.err, fontSize: 12, height: 1.4),
                  ),
                ),
                const SizedBox(height: 10),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  activeTrackColor: pal.ok,
                  title: Text('حفظ نسخة أمان طارئة قبل الاستعادة', style: TextStyle(color: pal.text, fontSize: 13.5, fontWeight: FontWeight.w600)),
                  subtitle: Text('تُحفظ باسم pre_restore_... حتى لا تفقد وضعك الحالي أبداً', style: TextStyle(color: pal.muted, fontSize: 11)),
                  value: takeSafetyFirst,
                  onChanged: (v) => setS(() => takeSafetyFirst = v),
                ),
                const SizedBox(height: 6),
                Directionality(
                  textDirection: TextDirection.ltr,
                  child: TextField(
                    controller: passCtrl,
                    obscureText: true,
                    style: TextStyle(color: pal.text, fontSize: 14),
                    decoration: const InputDecoration(labelText: 'كلمة سر النسخة (اتركه فارغاً إن لم تكن مشفّرة)'),
                  ),
                ),
                const SizedBox(height: 14),
                _VaultBtn(
                  label: 'تأكيد الاستعادة وإعادة التشغيل الآن',
                  icon: Icons.history_rounded,
                  danger: true,
                  onTap: () async {
                    Navigator.of(ctx).pop();
                    await _executeSafeRestore(file: file, password: passCtrl.text.trim(), takeSafetyFirst: takeSafetyFirst);
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _executeSafeRestore({
    required _RouterFile file,
    required String password,
    required bool takeSafetyFirst,
  }) async {
    _hHeavy();
    setState(() {
      _busy = true;
      _busyLabel = takeSafetyFirst ? 'جارٍ حفظ نسخة أمان قبل الاستعادة…' : 'جارٍ استعادة ${file.name}…';
    });
    final api = MikroTikClient.instance;
    try {
      if (takeSafetyFirst) {
        final safeName = _stampName('pre_restore');
        await api.command('/system/backup/save', {'name': safeName, 'dont-encrypt': 'yes'}, const Duration(seconds: 20));
      }
      if (mounted) setState(() => _busyLabel = 'جارٍ تحميل ${file.name} وإعادة التشغيل…');
      final params = <String, String>{
        'name': file.name,
        if (password.isNotEmpty) 'password': password,
      };
      final r = await api.command('/system/backup/load', params, const Duration(seconds: 20));
      if (!mounted) return;
      showNovaToast(
        context,
        r.ok ? 'بدأت استعادة ${file.name} — سيعود الراوتر خلال دقيقة ✓' : r.error,
        error: !r.ok,
      );
    } catch (e) {
      if (mounted) showNovaToast(context, 'تعذر بدء الاستعادة: $e', error: true);
    } finally {
      if (mounted) setState(() { _busy = false; _busyLabel = ''; });
    }
  }

  // ---------------------------------------------------------------------------
  // 3. RSC INSPECTOR & SAFE /import
  // ---------------------------------------------------------------------------

  Future<void> _inspectRscFile(_RouterFile file) async {
    _hTap();
    setState(() {
      _busy = true;
      _busyLabel = 'جارٍ قراءة محتوى ${file.name}…';
    });
    String content = file.contents;
    try {
      if (content.isEmpty) {
        final r = await MikroTikClient.instance.command(
          '/file/print',
          {'?name': file.name, '.proplist': 'name,contents,size'},
          const Duration(seconds: 12),
        );
        if (r.ok && r.rows.isNotEmpty) {
          content = (r.rows.first['contents'] ?? '').trim();
        }
      }
    } finally {
      if (mounted) setState(() { _busy = false; _busyLabel = ''; });
    }

    if (!mounted) return;
    final pal = NovaThemeScope.of(context);
    final tooLarge = content.isEmpty && file.sizeBytes > 4095;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.86),
        padding: EdgeInsets.fromLTRB(18, 12, 18, 20 + MediaQuery.paddingOf(ctx).bottom),
        decoration: BoxDecoration(
          gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [pal.cardTop, pal.cardBot]),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
          border: Border(top: BorderSide(color: pal.g1.withAlpha(0x4D), width: 1.2)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(child: Container(width: 42, height: 4, decoration: BoxDecoration(color: const Color(0x26FFFFFF), borderRadius: BorderRadius.circular(4)))),
            const SizedBox(height: 12),
            _Ltr(file.name, style: TextStyle(color: pal.g1, fontSize: 16.5, fontWeight: FontWeight.w800)),
            Text('${fmtBytes(file.sizeBytes)} • ${file.createdAt}', style: TextStyle(color: pal.muted, fontSize: 11.5)),
            const SizedBox(height: 12),
            if (tooLarge)
              Container(
                padding: const EdgeInsets.all(13),
                decoration: BoxDecoration(color: pal.warnBg, borderRadius: BorderRadius.circular(15)),
                child: Text(
                  'حجم هذا السكربت (${fmtBytes(file.sizeBytes)}) أكبر من حد القراءة المباشرة في API RouterOS (4KB).\n\nاستخدم تبويب «سحب للخارج» لاستخراج كامل إعدادات الراوتر بملف .rsc جاهز للمشاركة على هاتفك بأي حجم!',
                  style: TextStyle(color: pal.warn, fontSize: 12.5, height: 1.5),
                ),
              )
            else
              Flexible(
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: pal.bg,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: pal.g1.withAlpha(0x2A)),
                  ),
                  child: SingleChildScrollView(
                    child: Directionality(
                      textDirection: TextDirection.ltr,
                      child: SelectableText(
                        content.isNotEmpty ? content : '# ملف فارغ',
                        style: TextStyle(color: pal.g1, fontSize: 11.5, fontFamily: 'monospace', height: 1.45),
                      ),
                    ),
                  ),
                ),
              ),
            const SizedBox(height: 12),
            Row(
              children: [
                if (content.isNotEmpty) ...[
                  Expanded(
                    child: _VaultBtn(
                      label: 'نسخ السكربت',
                      icon: Icons.copy_rounded,
                      onTap: () async {
                        await copyToClipboard(content);
                        if (ctx.mounted) showNovaToast(ctx, 'تم نسخ محتوى السكربت ✓');
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _VaultBtn(
                      label: 'مشاركة .rsc',
                      icon: Icons.ios_share_rounded,
                      primary: true,
                      onTap: () async {
                        final dir = await getTemporaryDirectory();
                        final f = File('${dir.path}/${file.name}');
                        await f.writeAsString(content);
                        await Share.shareXFiles([XFile(f.path)], text: 'سكربت RouterOS: ${file.name}');
                      },
                    ),
                  ),
                ] else
                  Expanded(
                    child: _VaultBtn(
                      label: 'فتح أداة سحب الإعدادات للخارج',
                      icon: Icons.cloud_download_outlined,
                      primary: true,
                      onTap: () {
                        Navigator.of(ctx).pop();
                        setState(() => _tab = 2);
                      },
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            _VaultBtn(
              label: 'تطبيق هذا السكربت على الراوتر (/import)',
              icon: Icons.play_circle_outline_rounded,
              danger: true,
              onTap: () async {
                Navigator.of(ctx).pop();
                final confirm = await showDialog<bool>(
                  context: context,
                  builder: (dCtx) => AlertDialog(
                    backgroundColor: pal.cardTop,
                    title: Text('تأكيد تنفيذ السكربت', style: TextStyle(color: pal.warn)),
                    content: Text('سيتم تشغيل /import لملف ${file.name} على الراوتر مباشرة. متأكد؟'),
                    actions: [
                      TextButton(onPressed: () => Navigator.of(dCtx).pop(false), child: const Text('إلغاء')),
                      ElevatedButton(
                        style: ElevatedButton.styleFrom(backgroundColor: pal.warn, foregroundColor: pal.gDark),
                        onPressed: () => Navigator.of(dCtx).pop(true),
                        child: const Text('تنفيذ'),
                      ),
                    ],
                  ),
                );
                if (confirm != true || !mounted) return;
                setState(() {
                  _busy = true;
                  _busyLabel = 'جارٍ تطبيق ${file.name}…';
                });
                final r = await MikroTikClient.instance.command('/import', {'file-name': file.name}, const Duration(seconds: 30));
                if (mounted) {
                  setState(() { _busy = false; _busyLabel = ''; });
                  showNovaToast(context, r.ok ? 'تم تنفيذ السكربت ${file.name} ✓' : r.error, error: !r.ok);
                }
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _deleteFile(_RouterFile file) async {
    final pal = NovaThemeScope.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: pal.cardTop,
        title: Text('حذف الملف', style: TextStyle(color: pal.err)),
        content: Text('حذف ${file.name} (${fmtBytes(file.sizeBytes)}) نهائياً من ذاكرة الراوتر؟'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('إلغاء')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: pal.err, foregroundColor: Colors.white),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('حذف'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    _hMed();
    final r = await MikroTikClient.instance.command('/file/remove', {'.id': file.id});
    if (mounted) {
      showNovaToast(context, r.ok ? 'تم حذف ${file.name} ✓' : r.error, error: !r.ok);
      if (r.ok) _loadAll();
    }
  }

  Future<void> _smartRotateSnapshots(int keepCount) async {
    final bks = _allFiles.where((f) => f.isBackup).toList();
    final rscs = _allFiles.where((f) => f.isRsc).toList();
    final toDel = <_RouterFile>[
      if (bks.length > keepCount) ...bks.skip(keepCount),
      if (rscs.length > keepCount) ...rscs.skip(keepCount),
    ];
    if (toDel.isEmpty) {
      showNovaToast(context, 'عدد النسخ لديك لا يتجاوز $keepCount — لا يوجد نسخ قديمة للحذف ✓');
      return;
    }
    final pal = NovaThemeScope.of(context);
    final savedBytes = toDel.fold<double>(0, (s, f) => s + f.sizeBytes);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: pal.cardTop,
        title: Text('تدوير ذكي للنسخ القديمة', style: TextStyle(color: pal.g1)),
        content: Text('سيتم الإبقاء على أحدث $keepCount نسخ وحذف ${toDel.length} ملف قديم (توفير ${fmtBytes(savedBytes)}). موافق؟'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('إلغاء')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: pal.g2, foregroundColor: pal.gDark),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('تنظيف الآن'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    _hHeavy();
    setState(() {
      _busy = true;
      _busyLabel = 'جارٍ حذف ${toDel.length} نسخة قديمة…';
    });
    int done = 0;
    try {
      for (final f in toDel) {
        final r = await MikroTikClient.instance.command('/file/remove', {'.id': f.id});
        if (r.ok) done++;
      }
    } finally {
      if (mounted) {
        setState(() { _busy = false; _busyLabel = ''; });
        showNovaToast(context, 'تم تدوير الخزنة وحذف $done ملف قديم ✓');
        _loadAll();
      }
    }
  }

  // ---------------------------------------------------------------------------
  // 4. AUTO-BACKUP SCHEDULER ENGINE (/system/scheduler)
  // ---------------------------------------------------------------------------

  Future<void> _installAutoScheduler() async {
    _hHeavy();
    setState(() {
      _busy = true;
      _busyLabel = 'جارٍ تثبيت جدول النسخ التلقائي على الراوتر…';
    });
    final api = MikroTikClient.instance;
    try {
      const schedName = 'NOVA_AUTO_BACKUP';
      final eventScript = _schedRollingOverwrite
          ? (_schedIncludeRsc
              ? '/system backup save name=nova_auto_latest dont-encrypt=yes; /export file=nova_auto_latest'
              : '/system backup save name=nova_auto_latest dont-encrypt=yes')
          : (_schedIncludeRsc
              ? ':local d [/system clock get date]; /system backup save name=("nova_auto_".\$d) dont-encrypt=yes; /export file=("nova_auto_".\$d)'
              : ':local d [/system clock get date]; /system backup save name=("nova_auto_".\$d) dont-encrypt=yes');

      final existing = _schedulers.where((s) => s.name == schedName).toList();
      final params = <String, String>{
        'name': schedName,
        'start-time': _schedTime,
        'interval': _schedInterval,
        'on-event': eventScript,
        'disabled': 'no',
        'comment': 'Nova Automatic Vault Backup',
      };
      final r = existing.isEmpty
          ? await api.command('/system/scheduler/add', params)
          : await api.command('/system/scheduler/set', {'.id': existing.first.id, ...params});
      if (!r.ok) throw Exception(r.error);
      if (mounted) showNovaToast(context, 'تم تفعيل النسخ التلقائي على الراوتر ($schedName) ✓');
      await _loadAll();
    } catch (e) {
      if (mounted) showNovaToast(context, e.toString().replaceFirst('Exception: ', ''), error: true);
    } finally {
      if (mounted) setState(() { _busy = false; _busyLabel = ''; });
    }
  }

  // ---------------------------------------------------------------------------
  // 5. OFF-ROUTER LIVE .RSC CONFIG DUMPER OVER PORT 8728 (GENUINE 2-LAYERS-DEEP!)
  // ---------------------------------------------------------------------------

  Future<void> _extractOffRouterRscAndShare() async {
    if (!_dumpPppoe && !_dumpHotspot && !_dumpRoutes && !_dumpFirewall && !_dumpQueues && !_dumpWireguard) {
      showNovaToast(context, 'اختر قسماً واحداً على الأقل للسحب', error: true);
      return;
    }
    _hHeavy();
    setState(() {
      _busy = true;
      _busyLabel = 'جارٍ سحب الإعدادات الحية عبر API 8728…';
    });

    final api = MikroTikClient.instance;
    final sb = StringBuffer();
    sb.writeln('# ================================================================');
    sb.writeln('# NOVA OFF-ROUTER DISASTER RECOVERY SCRIPT (.rsc)');
    sb.writeln('# Router: $_identity | Board: $_board | ROS: $_version');
    sb.writeln('# Extracted: ${DateTime.now().toIso8601String()}');
    sb.writeln('# ================================================================\n');

    void writeSection(String header, String cmd, List<Map<String, String>> rows, List<String> fields, {bool skipDynamic = true}) {
      final valid = rows.where((r) => !(skipDynamic && isRouterTrue(r['dynamic'])) && !isRouterTrue(r['default'])).toList();
      if (valid.isEmpty) return;
      sb.writeln('# --- $header (${valid.length}) ---');
      sb.writeln(cmd);
      for (final r in valid) {
        final parts = <String>[];
        for (final k in fields) {
          final v = (r[k] ?? '').trim();
          if (v.isEmpty) continue;
          if (k == 'disabled' && v == 'false') continue;
          parts.add('$k=${_rscVal(v)}');
        }
        if (parts.isNotEmpty) {
          sb.writeln('add ${parts.join(' ')}');
        }
      }
      sb.writeln('');
    }

    try {
      if (_dumpPppoe) {
        if (mounted) setState(() => _busyLabel = 'جارٍ سحب باقات ومشتركي PPPoE…');
        final pr = await api.command('/ppp/profile/print');
        if (pr.ok) {
          writeSection('PPP Profiles', '/ppp profile', pr.rows, ['name', 'local-address', 'remote-address', 'rate-limit', 'dns-server', 'only-one', 'comment']);
        }
        final sc = await api.command('/ppp/secret/print');
        if (sc.ok) {
          writeSection('PPP Secrets', '/ppp secret', sc.rows, ['name', 'password', 'service', 'profile', 'local-address', 'remote-address', 'caller-id', 'disabled', 'comment']);
        }
      }

      if (_dumpHotspot) {
        if (mounted) setState(() => _busyLabel = 'جارٍ سحب كروت وباقات الهوتسبوت…');
        final hp = await api.command('/ip/hotspot/user/profile/print');
        if (hp.ok) {
          writeSection('Hotspot Profiles', '/ip hotspot user profile', hp.rows, ['name', 'rate-limit', 'shared-users', 'session-timeout', 'add-mac-cookie', 'address-pool']);
        }
        final hu = await api.command('/ip/hotspot/user/print');
        if (hu.ok) {
          writeSection('Hotspot Users', '/ip hotspot user', hu.rows, ['name', 'password', 'profile', 'limit-uptime', 'limit-bytes-total', 'mac-address', 'disabled', 'comment']);
        }
        final hb = await api.command('/ip/hotspot/ip-binding/print');
        if (hb.ok) {
          writeSection('Hotspot IP Bindings', '/ip hotspot ip-binding', hb.rows, ['mac-address', 'address', 'to-address', 'type', 'disabled', 'comment']);
        }
      }

      if (_dumpRoutes) {
        if (mounted) setState(() => _busyLabel = 'جارٍ سحب المسارات و Multi-WAN…');
        final rt = await api.command('/ip/route/print');
        if (rt.ok) {
          writeSection('Static IP Routes', '/ip route', rt.rows, ['dst-address', 'gateway', 'distance', 'routing-table', 'routing-mark', 'check-gateway', 'disabled', 'comment']);
        }
      }

      if (_dumpFirewall) {
        if (mounted) setState(() => _busyLabel = 'جارٍ سحب Mangle / PCC / NAT / Address-Lists…');
        final mg = await api.command('/ip/firewall/mangle/print');
        if (mg.ok) {
          writeSection('Firewall Mangle / PCC', '/ip firewall mangle', mg.rows, [
            'chain', 'action', 'protocol', 'src-address', 'dst-address', 'src-address-list', 'dst-address-list',
            'in-interface', 'out-interface', 'connection-mark', 'new-connection-mark', 'new-routing-mark',
            'per-connection-classifier', 'passthrough', 'disabled', 'comment',
          ]);
        }
        final nat = await api.command('/ip/firewall/nat/print');
        if (nat.ok) {
          writeSection('Firewall NAT', '/ip firewall nat', nat.rows, ['chain', 'action', 'protocol', 'src-address', 'dst-address', 'out-interface', 'to-addresses', 'to-ports', 'disabled', 'comment']);
        }
        final al = await api.command('/ip/firewall/address-list/print');
        if (al.ok) {
          writeSection('Firewall Address-Lists', '/ip firewall address-list', al.rows, ['list', 'address', 'disabled', 'comment']);
        }
      }

      if (_dumpQueues) {
        if (mounted) setState(() => _busyLabel = 'جارٍ سحب الكيوز (Simple Queues)…');
        final qs = await api.command('/queue/simple/print');
        if (qs.ok) {
          writeSection('Simple Queues', '/queue simple', qs.rows, ['name', 'target', 'parent', 'max-limit', 'limit-at', 'priority', 'queue', 'disabled', 'comment']);
        }
      }

      if (_dumpWireguard) {
        if (mounted) setState(() => _busyLabel = 'جارٍ سحب أقران WireGuard VPN…');
        final wg = await api.command('/interface/wireguard/peers/print');
        if (wg.ok) {
          writeSection('WireGuard Peers', '/interface wireguard peers', wg.rows, ['interface', 'name', 'public-key', 'allowed-address', 'endpoint-address', 'endpoint-port', 'persistent-keepalive', 'disabled', 'comment']);
        }
      }

      final script = sb.toString();
      final lineCnt = script.split('\n').length;
      final dir = await getTemporaryDirectory();
      final safeId = _identity.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
      final f = File('${dir.path}/nova_offrouter_${safeId}_${fmtDateIso(DateTime.now())}.rsc');
      await f.writeAsString(script);

      if (mounted) {
        setState(() {
          _lastDumpedScript = script;
          _lastDumpedLines = lineCnt;
        });
      }
      await Share.shareXFiles(
        [XFile(f.path)],
        text: 'نسخة إنقاذ خارجية لراوتر $_identity ($lineCnt سطر .rsc) — احفظها في Google Drive أو واتساب',
      );
    } catch (e) {
      if (mounted) showNovaToast(context, 'تعذر السحب الخارجي: $e', error: true);
    } finally {
      if (mounted) setState(() { _busy = false; _busyLabel = ''; });
    }
  }

  // ---------------------------------------------------------------------------
  // 6. LOCAL NOVA SQLITE DB EXPORT & MERGE RESTORE
  // ---------------------------------------------------------------------------

  Future<void> _exportLocalDbJson() async {
    _hMed();
    try {
      final payload = {
        'app': 'Nova ISP',
        'version': 2,
        'router': _identity,
        'exported_at': DateTime.now().toIso8601String(),
        'towers': await NovaDb.instance.getCustomTowers(),
        'subscribers': await NovaDb.instance.getAllMeta(),
        'payments': (await NovaDb.instance.getPayments(limit: 5000)).map((e) => e.toMap()).toList(),
      };
      final jsonStr = const JsonEncoder.withIndent('  ').convert(payload);
      final dir = await getTemporaryDirectory();
      final f = File('${dir.path}/nova_db_${fmtDateIso(DateTime.now())}.json');
      await f.writeAsString(jsonStr);
      await Share.shareXFiles(
        [XFile(f.path)],
        text: 'نسخة قاعدة بيانات Nova ($_dbMeta مشترك • $_dbPayments دفعة • $_dbTowers برج)',
      );
    } catch (e) {
      if (mounted) showNovaToast(context, 'تعذر تصدير قاعدة البيانات: $e', error: true);
    }
  }

  Future<void> _openRestoreDbSheet() async {
    _hTap();
    final pal = NovaThemeScope.of(context);
    final jsonCtrl = TextEditingController();
    bool includePayments = false;

    await showModalBottomSheet<void>(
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
                const SizedBox(height: 14),
                Text('استعادة قاعدة بيانات Nova (JSON)', style: TextStyle(color: pal.g1, fontSize: 17.5, fontWeight: FontWeight.w700)),
                const SizedBox(height: 4),
                Text('الصق نص ملف nova_db_*.json لاسترجاع الأبراج وأرقام الهواتف والبيانات', style: TextStyle(color: pal.muted, fontSize: 12)),
                const SizedBox(height: 12),
                Directionality(
                  textDirection: TextDirection.ltr,
                  child: TextField(
                    controller: jsonCtrl,
                    maxLines: 6,
                    style: TextStyle(color: pal.text, fontSize: 11.5, fontFamily: 'monospace'),
                    decoration: const InputDecoration(hintText: '{"towers": [...], "subscribers": {...}}'),
                  ),
                ),
                const SizedBox(height: 6),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  activeTrackColor: pal.ok,
                  title: Text('دمج سجل الدفعات أيضاً (Payments)', style: TextStyle(color: pal.text, fontSize: 13)),
                  subtitle: Text('يتخطّى الدفعات المتطابقة تلقائياً لتجنب التكرار', style: TextStyle(color: pal.muted, fontSize: 11)),
                  value: includePayments,
                  onChanged: (v) => setS(() => includePayments = v),
                ),
                const SizedBox(height: 10),
                _VaultBtn(
                  label: 'استعادة ودمج البيانات الآن',
                  icon: Icons.merge_type_rounded,
                  primary: true,
                  onTap: () async {
                    final raw = jsonCtrl.text.trim();
                    if (raw.isEmpty) {
                      showNovaToast(ctx, 'الصق نص الـ JSON أولاً', error: true);
                      return;
                    }
                    try {
                      final decoded = jsonDecode(raw);
                      if (decoded is! Map) throw Exception('صيغة JSON غير صالحة');
                      int tDone = 0, mDone = 0, pDone = 0;

                      final tList = decoded['towers'];
                      if (tList is List) {
                        for (final item in tList) {
                          final tn = item.toString().trim();
                          if (tn.isNotEmpty) {
                            await NovaDb.instance.addTower(tn);
                            tDone++;
                          }
                        }
                      }

                      final sMap = decoded['subscribers'];
                      if (sMap is Map) {
                        for (final entry in sMap.entries) {
                          if (entry.value is Map) {
                            final m = Map<String, dynamic>.from(entry.value as Map);
                            await NovaDb.instance.upsertMeta(entry.key.toString(), m);
                            mDone++;
                          }
                        }
                      }

                      if (includePayments && decoded['payments'] is List) {
                        final curPays = await NovaDb.instance.getPayments(limit: 5000);
                        final sigs = curPays.map((p) => '${p.username}|${p.amount}|${p.createdAt}').toSet();
                        for (final item in (decoded['payments'] as List)) {
                          if (item is Map) {
                            final u = (item['username'] ?? '').toString();
                            final amt = parseNum(item['amount']?.toString());
                            final cr = (item['created_at'] ?? item['createdAt'] ?? '').toString();
                            final sig = '$u|$amt|$cr';
                            if (u.isNotEmpty && amt > 0 && !sigs.contains(sig)) {
                              sigs.add(sig);
                              await NovaDb.instance.addPayment(PaymentRecord(
                                username: u,
                                fullName: (item['full_name'] ?? item['fullName'] ?? u).toString(),
                                amount: amt,
                                days: parseIntVal(item['days']?.toString()),
                                newExpiry: (item['new_expiry'] ?? item['newExpiry'] ?? '').toString(),
                                kind: (item['kind'] ?? 'renew').toString(),
                                createdAt: cr.isNotEmpty ? cr : fmtDateIso(DateTime.now()),
                              ));
                              pDone++;
                            }
                          }
                        }
                      }

                      if (ctx.mounted) Navigator.of(ctx).pop();
                      if (mounted) {
                        _hHeavy();
                        showNovaToast(context, 'تمت الاستعادة: $mDone مشترك • $tDone برج • $pDone دفعة ✓');
                        _loadAll();
                      }
                    } catch (e) {
                      if (ctx.mounted) showNovaToast(ctx, 'خطأ في قراءة JSON: $e', error: true);
                    }
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // BUILD
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);

    final backups = _allFiles.where((f) => f.isBackup).toList();
    final rscs = _allFiles.where((f) => f.isRsc).toList();
    final snapBytes = _allFiles.where((f) => f.isSnapshot).fold<double>(0, (s, f) => s + f.sizeBytes);
    final usedBytes = (_hddTotalBytes - _hddFreeBytes).clamp(0.0, double.infinity);
    final usedRatio = _hddTotalBytes > 0 ? (usedBytes / _hddTotalBytes).clamp(0.0, 1.0) : 0.0;
    final hasAuto = _schedulers.any((s) => s.isBackupRelated && !s.disabled);

    final String shieldStatus;
    final Color shieldCol;
    if (usedRatio >= 0.90) {
      shieldStatus = 'تنبيه: الذاكرة ممتلئة';
      shieldCol = pal.err;
    } else if (backups.isEmpty) {
      shieldStatus = 'غير محمي — أنشئ نسخة';
      shieldCol = pal.warn;
    } else if (hasAuto) {
      shieldStatus = 'خزنة محمية وتلقائية ✓';
      shieldCol = pal.ok;
    } else {
      shieldStatus = 'محمي يدوياً (${backups.length} نسخة)';
      shieldCol = pal.g1;
    }

    return Scaffold(
      backgroundColor: pal.bg,
      body: NovaBackdrop(
        child: SafeArea(
          child: Column(
            children: [
              // ===============================================================
              // 1. FROSTED GLASS TOP BAR
              // ===============================================================
              ClipRect(
                child: BackdropFilter(
                  filter: ui.ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                    decoration: BoxDecoration(
                      color: pal.bg.withAlpha(0xB8),
                      border: Border(bottom: BorderSide(color: pal.g2.withAlpha(0x2E), width: 1)),
                    ),
                    child: Row(
                      children: [
                        _TopBtn(icon: Icons.arrow_back_ios_new_rounded, onTap: () => Navigator.of(context).pop()),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('خزنة النسخ والاستعادة', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 17, fontWeight: FontWeight.w700)),
                              Text('$_identity • ${backups.length} Backup • ${rscs.length} RSC', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.muted, fontSize: 11)),
                            ],
                          ),
                        ),
                        _TopBtn(
                          icon: Icons.add_circle_outline_rounded,
                          gold: true,
                          onTap: _busy ? null : _openCreateBackupSheet,
                        ),
                        const SizedBox(width: 6),
                        _TopBtn(
                          icon: Icons.refresh_rounded,
                          onTap: _loading || _busy ? null : _loadAll,
                        ),
                      ],
                    ),
                  ),
                ),
              ),

              // ===============================================================
              // 2. BUSY OPERATION PROGRESS BANNER
              // ===============================================================
              if (_busy)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
                  color: pal.g2.withAlpha(0x22),
                  child: Row(
                    children: [
                      SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: pal.g1)),
                      const SizedBox(width: 10),
                      Expanded(child: Text(_busyLabel, style: TextStyle(color: pal.g1, fontSize: 12.5, fontWeight: FontWeight.w600))),
                    ],
                  ),
                ),

              if (_error.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 0),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                    decoration: BoxDecoration(color: pal.errBg, borderRadius: BorderRadius.circular(14)),
                    child: Row(
                      children: [
                        Icon(Icons.warning_amber_rounded, color: pal.err, size: 18),
                        const SizedBox(width: 8),
                        Expanded(child: Text(_error, style: TextStyle(color: pal.err, fontSize: 12))),
                        TextButton(onPressed: _loadAll, child: Text('إعادة', style: TextStyle(color: pal.g1, fontWeight: FontWeight.w700))),
                      ],
                    ),
                  ),
                ),

              // ===============================================================
              // 3. COMPACT ANIMATED VAULT HERO CARD
              // ===============================================================
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
                child: NovaProCard(
                  radius: 26,
                  goldTint: true,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
                  child: Row(
                    children: [
                      // Animated Dual-Ring Vault Storage Gauge
                      SizedBox(
                        width: 84,
                        height: 84,
                        child: AnimatedBuilder(
                          animation: _pulseCtrl,
                          builder: (_, __) => CustomPaint(
                            painter: _VaultRingPainter(
                              ratio: usedRatio,
                              pulse: _pulseCtrl.value,
                              pal: pal,
                              statusColor: shieldCol,
                            ),
                            child: Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  _Ltr('${(usedRatio * 100).round()}%', style: TextStyle(color: pal.text, fontSize: 17, fontWeight: FontWeight.w800, height: 1.05)),
                                  Text('الذاكرة', style: TextStyle(color: pal.muted, fontSize: 9.5)),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 13),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                              decoration: BoxDecoration(color: shieldCol.withAlpha(0x26), borderRadius: BorderRadius.circular(99)),
                              child: Text(shieldStatus, style: TextStyle(color: shieldCol, fontSize: 10.5, fontWeight: FontWeight.w800)),
                            ),
                            const SizedBox(height: 6),
                            _Ltr(
                              _hddTotalBytes > 0 ? '${fmtBytes(usedBytes)} / ${fmtBytes(_hddTotalBytes)}' : '—',
                              style: TextStyle(color: pal.text, fontSize: 14, fontWeight: FontWeight.w700),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              backups.isNotEmpty
                                  ? 'آخر نسخة: ${backups.first.createdAt.isNotEmpty ? backups.first.createdAt : backups.first.name}'
                                  : 'لم تُؤخذ نسخة .backup على الراوتر بعد',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: pal.muted, fontSize: 11),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'حجم اللقطات: ${fmtBytes(snapBytes)} • النسخ التلقائي: ${hasAuto ? 'مفعّل' : 'متوقف'}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: pal.g2, fontSize: 10.8, fontWeight: FontWeight.w600),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              // ===============================================================
              // 4. 4-TAB LUXURY COMMAND DOCK
              // ===============================================================
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
                child: Container(
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: pal.input,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: pal.g1.withAlpha(0x24)),
                  ),
                  child: Row(
                    children: [
                      _tabChip(0, 'الخزنة', Icons.lock_clock_outlined, pal),
                      _tabChip(1, 'التلقائي', Icons.schedule_rounded, pal),
                      _tabChip(2, 'سحب خارجي', Icons.cloud_upload_outlined, pal),
                      _tabChip(3, 'الذاكرة', Icons.pie_chart_outline_rounded, pal),
                    ],
                  ),
                ),
              ),

              // ===============================================================
              // 5. TAB VIEWPORT
              // ===============================================================
              Expanded(
                child: _loading
                    ? Center(child: CircularProgressIndicator(color: pal.g1))
                    : IndexedStack(
                        index: _tab,
                        children: [
                          _buildVaultTab(pal),
                          _buildSchedulerTab(pal),
                          _buildOffRouterTab(pal),
                          _buildStorageTab(pal),
                        ],
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // TAB 0: VAULT & SNAPSHOTS TIMELINE
  // ---------------------------------------------------------------------------

  Widget _buildVaultTab(NovaPalette pal) {
    final q = _searchCtrl.text.trim().toLowerCase();
    final filtered = _allFiles.where((f) {
      if (f.isDir) return false;
      if (_fileFilter == 'snapshots' && !f.isSnapshot) return false;
      if (_fileFilter == 'backup' && !f.isBackup) return false;
      if (_fileFilter == 'rsc' && !f.isRsc) return false;
      if (q.isNotEmpty && !'${f.name} ${f.createdAt}'.toLowerCase().contains(q)) return false;
      return true;
    }).toList();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: _VaultBtn(
                      label: 'نسخة Backup (مع تشفير)',
                      icon: Icons.shield_outlined,
                      primary: true,
                      onTap: _busy ? null : _openCreateBackupSheet,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _VaultBtn(
                      label: 'تصدير RSC فوري',
                      icon: Icons.code_rounded,
                      onTap: _busy ? null : _quickExportRsc,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _searchCtrl,
                      onChanged: (_) => setState(() {}),
                      style: TextStyle(color: pal.text, fontSize: 13),
                      decoration: InputDecoration(
                        hintText: 'ابحث في النسخ بالاسم أو التاريخ…',
                        prefixIcon: Icon(Icons.search_rounded, color: pal.g2),
                      ),
                    ),
                  ),
                  const SizedBox(width: 7),
                  _TopBtn(
                    icon: Icons.auto_delete_outlined,
                    onTap: _busy ? null : () => _smartRotateSnapshots(3),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: 30,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    _pill('النسخ (${_allFiles.where((f) => f.isSnapshot).length})', _fileFilter == 'snapshots', () => setState(() => _fileFilter = 'snapshots'), pal),
                    _pill('.backup (${_allFiles.where((f) => f.isBackup).length})', _fileFilter == 'backup', () => setState(() => _fileFilter = 'backup'), pal),
                    _pill('.rsc (${_allFiles.where((f) => f.isRsc).length})', _fileFilter == 'rsc', () => setState(() => _fileFilter = 'rsc'), pal),
                    _pill('كل ملفات الراوتر (${_allFiles.where((f) => !f.isDir).length})', _fileFilter == 'all', () => setState(() => _fileFilter = 'all'), pal),
                  ],
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: RefreshIndicator(
            color: pal.g1,
            backgroundColor: pal.cardTop,
            onRefresh: _loadAll,
            child: filtered.isEmpty
                ? ListView(
                    children: [
                      const SizedBox(height: 48),
                      Icon(Icons.inventory_2_outlined, color: pal.muted, size: 46),
                      const SizedBox(height: 10),
                      Center(child: Text('لا توجد نسخ محفوظة مطابقة حالياً', style: TextStyle(color: pal.muted, fontSize: 13.5))),
                    ],
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(14, 2, 14, 34),
                    itemCount: filtered.length,
                    itemBuilder: (context, idx) {
                      final f = filtered[idx];
                      final isLatest = idx == 0 && f.isSnapshot;
                      final accent = f.isBackup ? pal.g1 : (f.isRsc ? pal.sky : pal.muted);
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: NovaProCard(
                          radius: 22,
                          goldTint: isLatest,
                          accentStripe: accent,
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Row(
                                children: [
                                  Container(
                                    width: 42,
                                    height: 42,
                                    decoration: BoxDecoration(
                                      color: accent.withAlpha(0x22),
                                      borderRadius: BorderRadius.circular(13),
                                      border: Border.all(color: accent.withAlpha(0x55)),
                                    ),
                                    child: Icon(
                                      f.isBackup ? Icons.lock_outline_rounded : (f.isRsc ? Icons.code_rounded : Icons.insert_drive_file_outlined),
                                      color: accent,
                                      size: 21,
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Expanded(
                                              child: _Ltr(f.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 13.8, fontWeight: FontWeight.w700)),
                                            ),
                                            if (isLatest) ...[
                                              const SizedBox(width: 6),
                                              Container(
                                                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                                decoration: BoxDecoration(color: pal.okBg, borderRadius: BorderRadius.circular(99)),
                                                child: Text('الأحدث', style: TextStyle(color: pal.ok, fontSize: 9.5, fontWeight: FontWeight.w800)),
                                              ),
                                            ],
                                          ],
                                        ),
                                        const SizedBox(height: 3),
                                        _Ltr(
                                          '${fmtBytes(f.sizeBytes)} • ${f.createdAt.isNotEmpty ? f.createdAt : f.type}',
                                          style: TextStyle(color: pal.muted, fontSize: 11),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 9),
                              Row(
                                children: [
                                  if (f.isBackup)
                                    Expanded(
                                      child: _smallAction('استعادة آمنة', Icons.restore_rounded, pal.warn, () => _openSafeRestoreSheet(f)),
                                    )
                                  else if (f.isRsc)
                                    Expanded(
                                      child: _smallAction('معاينة وتطبيق', Icons.visibility_outlined, pal.sky, () => _inspectRscFile(f)),
                                    )
                                  else
                                    Expanded(
                                      child: _smallAction('نسخ الاسم', Icons.copy_rounded, pal.g1, () async {
                                        await copyToClipboard(f.name);
                                        if (mounted) showNovaToast(context, 'تم نسخ اسم الملف ✓');
                                      }),
                                    ),
                                  const SizedBox(width: 7),
                                  _smallAction('حذف', Icons.delete_outline_rounded, pal.err, () => _deleteFile(f)),
                                ],
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // TAB 1: AUTO-BACKUP SCHEDULER (/system/scheduler)
  // ---------------------------------------------------------------------------

  Widget _buildSchedulerTab(NovaPalette pal) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(14, 2, 14, 34),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          NovaProCard(
            radius: 24,
            goldTint: true,
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(gradient: pal.gold, borderRadius: BorderRadius.circular(13)),
                      child: Icon(Icons.auto_mode_rounded, color: pal.gDark, size: 22),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('محرّك النسخ التلقائي داخل الراوتر', style: TextStyle(color: pal.g1, fontSize: 15.5, fontWeight: FontWeight.w700)),
                          Text('يعمل ذاتياً على RouterOS حتى وهاتفك مغلق', style: TextStyle(color: pal.muted, fontSize: 11.5)),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text('التكرار', style: TextStyle(color: pal.g2, fontSize: 12, fontWeight: FontWeight.w600)),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(child: _choice('يومياً', _schedInterval == '1d 00:00:00', () => setState(() => _schedInterval = '1d 00:00:00'), pal)),
                    const SizedBox(width: 6),
                    Expanded(child: _choice('كل 3 أيام', _schedInterval == '3d 00:00:00', () => setState(() => _schedInterval = '3d 00:00:00'), pal)),
                    const SizedBox(width: 6),
                    Expanded(child: _choice('أسبوعياً', _schedInterval == '7d 00:00:00', () => setState(() => _schedInterval = '7d 00:00:00'), pal)),
                  ],
                ),
                const SizedBox(height: 10),
                Text('وقت التنفيذ (يفضّل الفجر)', style: TextStyle(color: pal.g2, fontSize: 12, fontWeight: FontWeight.w600)),
                const SizedBox(height: 6),
                Row(
                  children: [
                    for (final t in const [('02:00:00', '2 فجراً'), ('03:00:00', '3 فجراً'), ('04:00:00', '4 فجراً'), ('05:00:00', '5 فجراً')]) ...[
                      Expanded(child: _choice(t.$2, _schedTime == t.$1, () => setState(() => _schedTime = t.$1), pal)),
                      if (t.$1 != '05:00:00') const SizedBox(width: 5),
                    ],
                  ],
                ),
                const SizedBox(height: 8),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  activeTrackColor: pal.ok,
                  title: Text('تصدير Backup + RSC معاً', style: TextStyle(color: pal.text, fontSize: 13)),
                  value: _schedIncludeRsc,
                  onChanged: (v) => setState(() => _schedIncludeRsc = v),
                ),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  activeTrackColor: pal.g2,
                  title: Text('تحديث ملف ثابت (nova_auto_latest)', style: TextStyle(color: pal.text, fontSize: 13)),
                  subtitle: Text('يمنع امتلاء فلاش الراوتر بالملفات المتراكمة', style: TextStyle(color: pal.muted, fontSize: 11)),
                  value: _schedRollingOverwrite,
                  onChanged: (v) => setState(() => _schedRollingOverwrite = v),
                ),
                const SizedBox(height: 10),
                _VaultBtn(
                  label: 'تثبيت / تحديث جدول النسخ التلقائي',
                  icon: Icons.check_circle_outline_rounded,
                  primary: true,
                  onTap: _busy ? null : _installAutoScheduler,
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Text('جداول الراوتر الحالية (${_schedulers.length})', style: TextStyle(color: pal.g2, fontSize: 13.5, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          if (_schedulers.isEmpty)
            NovaProCard(
              radius: 20,
              padding: const EdgeInsets.all(18),
              child: Center(child: Text('لا توجد مهام مجدولة على الراوتر حالياً', style: TextStyle(color: pal.muted))),
            )
          else
            ..._schedulers.map((s) {
              final col = s.disabled ? pal.muted : (s.isBackupRelated ? pal.ok : pal.g2);
              return Padding(
                padding: const EdgeInsets.only(bottom: 9),
                child: NovaProCard(
                  radius: 20,
                  accentStripe: col,
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _Ltr(s.name, style: TextStyle(color: pal.text, fontSize: 14, fontWeight: FontWeight.w700)),
                            const SizedBox(height: 2),
                            _Ltr('كل ${s.interval} • البدء ${s.startTime} • نُفّذ ${s.runCount} مرة', style: TextStyle(color: pal.muted, fontSize: 11)),
                            if (s.nextRun.isNotEmpty)
                              _Ltr('التشغيل القادم: ${s.nextRun}', style: TextStyle(color: col, fontSize: 11, fontWeight: FontWeight.w600)),
                          ],
                        ),
                      ),
                      IconButton(
                        icon: Icon(s.disabled ? Icons.play_arrow_rounded : Icons.pause_rounded, color: pal.g1, size: 21),
                        onPressed: () async {
                          final r = await MikroTikClient.instance.command('/system/scheduler/set', {'.id': s.id, 'disabled': s.disabled ? 'no' : 'yes'});
                          if (mounted) {
                            showNovaToast(context, r.ok ? (s.disabled ? 'تم تفعيل الجدول ✓' : 'تم إيقاف الجدول ✓') : r.error, error: !r.ok);
                            if (r.ok) _loadAll();
                          }
                        },
                      ),
                      IconButton(
                        icon: Icon(Icons.delete_outline_rounded, color: pal.err, size: 20),
                        onPressed: () async {
                          final r = await MikroTikClient.instance.command('/system/scheduler/remove', {'.id': s.id});
                          if (mounted) {
                            showNovaToast(context, r.ok ? 'تم حذف الجدول ✓' : r.error, error: !r.ok);
                            if (r.ok) _loadAll();
                          }
                        },
                      ),
                    ],
                  ),
                ),
              );
            }),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // TAB 2: OFF-ROUTER RSC EXTRACTOR + LOCAL SQLITE DB VAULT
  // ---------------------------------------------------------------------------

  Widget _buildOffRouterTab(NovaPalette pal) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(14, 2, 14, 34),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 1. Off-Router Live .rsc Config Dumper
          NovaProCard(
            radius: 24,
            goldTint: true,
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(gradient: pal.gold, borderRadius: BorderRadius.circular(13)),
                      child: Icon(Icons.cloud_download_rounded, color: pal.gDark, size: 22),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('سحب نسخة إنقاذ خارجية (.rsc)', style: TextStyle(color: pal.g1, fontSize: 15.5, fontWeight: FontWeight.w700)),
                          Text('تسحب إعدادات الراوتر مباشرة لهاتفك ← Drive / واتساب', style: TextStyle(color: pal.muted, fontSize: 11.5)),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 7,
                  runSpacing: 7,
                  children: [
                    _modChip('مشتركو PPPoE والباقات', _dumpPppoe, () => setState(() => _dumpPppoe = !_dumpPppoe), pal),
                    _modChip('الهوتسبوت', _dumpHotspot, () => setState(() => _dumpHotspot = !_dumpHotspot), pal),
                    _modChip('المسارات و Multi-WAN', _dumpRoutes, () => setState(() => _dumpRoutes = !_dumpRoutes), pal),
                    _modChip('Mangle / PCC / NAT', _dumpFirewall, () => setState(() => _dumpFirewall = !_dumpFirewall), pal),
                    _modChip('Simple Queues', _dumpQueues, () => setState(() => _dumpQueues = !_dumpQueues), pal),
                    _modChip('WireGuard VPN', _dumpWireguard, () => setState(() => _dumpWireguard = !_dumpWireguard), pal),
                  ],
                ),
                const SizedBox(height: 12),
                _VaultBtn(
                  label: 'سحب الإعدادات ومشاركتها كملف .rsc الآن',
                  icon: Icons.ios_share_rounded,
                  primary: true,
                  onTap: _busy ? null : _extractOffRouterRscAndShare,
                ),
                if (_lastDumpedScript.isNotEmpty) ...[
                  const SizedBox(height: 9),
                  Row(
                    children: [
                      Expanded(
                        child: Text('آخر سحب جاهز: $_lastDumpedLines سطر RouterOS', style: TextStyle(color: pal.ok, fontSize: 11.5, fontWeight: FontWeight.w600)),
                      ),
                      TextButton(
                        onPressed: () async {
                          await copyToClipboard(_lastDumpedScript);
                          if (mounted) showNovaToast(context, 'تم نسخ كامل السكربت ($_lastDumpedLines سطر) ✓');
                        },
                        child: Text('نسخ النص', style: TextStyle(color: pal.g1, fontWeight: FontWeight.w700)),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),

          const SizedBox(height: 12),

          // 2. Local SQLite NovaDb Vault (Towers + Metadata + Billing)
          NovaProCard(
            radius: 24,
            accentStripe: pal.ok,
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('خزنة بيانات التطبيق المحلية (SQLite)', style: TextStyle(color: pal.ok, fontSize: 15.5, fontWeight: FontWeight.w700)),
                const SizedBox(height: 3),
                Text('تحمي أرقام الهواتف، الأبراج، وسجل مبيعات الصندوق عند تغيير الهاتف', style: TextStyle(color: pal.muted, fontSize: 11.5)),
                const SizedBox(height: 12),
                Row(
                  children: [
                    _miniStat('المشتركين', '$_dbMeta', pal.g1, pal),
                    const SizedBox(width: 7),
                    _miniStat('الأبراج', '$_dbTowers', pal.sky, pal),
                    const SizedBox(width: 7),
                    _miniStat('الدفعات', '$_dbPayments', pal.ok, pal),
                    const SizedBox(width: 7),
                    _miniStat('الإجمالي', '${_dbPaymentsSum.toStringAsFixed(0)}\$', pal.warn, pal),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: _VaultBtn(
                        label: 'تصدير JSON',
                        icon: Icons.upload_file_rounded,
                        gradient: pal.okGrad,
                        textColor: Colors.white,
                        onTap: _exportLocalDbJson,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _VaultBtn(
                        label: 'استعادة JSON',
                        icon: Icons.download_done_rounded,
                        onTap: _openRestoreDbSheet,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // TAB 3: STORAGE BREAKDOWN, CLEANUP & SAFE REBOOT
  // ---------------------------------------------------------------------------

  Widget _buildStorageTab(NovaPalette pal) {
    final bkBytes = _allFiles.where((f) => f.isBackup).fold<double>(0, (s, f) => s + f.sizeBytes);
    final rscBytes = _allFiles.where((f) => f.isRsc).fold<double>(0, (s, f) => s + f.sizeBytes);
    final usedTotal = (_hddTotalBytes - _hddFreeBytes).clamp(0.0, double.infinity);
    final otherBytes = (usedTotal - bkBytes - rscBytes).clamp(0.0, double.infinity);
    final tot = math.max(1.0, _hddTotalBytes);

    final bigNonSnaps = _allFiles.where((f) => !f.isDir && !f.isSnapshot && f.sizeBytes > 0).toList()
      ..sort((a, b) => b.sizeBytes.compareTo(a.sizeBytes));

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(14, 2, 14, 34),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          NovaProCard(
            radius: 24,
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('تحليل استهلاك ذاكرة الراوتر (Flash)', style: TextStyle(color: pal.g1, fontSize: 15, fontWeight: FontWeight.w700)),
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(99),
                  child: SizedBox(
                    height: 12,
                    child: Row(
                      children: [
                        if (bkBytes > 0) Expanded(flex: math.max(1, ((bkBytes / tot) * 1000).round()), child: Container(color: pal.g1)),
                        if (rscBytes > 0) Expanded(flex: math.max(1, ((rscBytes / tot) * 1000).round()), child: Container(color: pal.sky)),
                        if (otherBytes > 0) Expanded(flex: math.max(1, ((otherBytes / tot) * 1000).round()), child: Container(color: pal.warn)),
                        if (_hddFreeBytes > 0) Expanded(flex: math.max(1, ((_hddFreeBytes / tot) * 1000).round()), child: Container(color: const Color(0x1CFFFFFF))),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 12,
                  runSpacing: 6,
                  children: [
                    _legendDot('Backup: ${fmtBytes(bkBytes)}', pal.g1, pal),
                    _legendDot('RSC: ${fmtBytes(rscBytes)}', pal.sky, pal),
                    _legendDot('نظام وأخرى: ${fmtBytes(otherBytes)}', pal.warn, pal),
                    _legendDot('فارغ: ${fmtBytes(_hddFreeBytes)}', pal.ok, pal),
                  ],
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: _VaultBtn(
                        label: 'إبقاء أحدث 3 نسخ',
                        icon: Icons.cleaning_services_outlined,
                        primary: true,
                        onTap: _busy ? null : () => _smartRotateSnapshots(3),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _VaultBtn(
                        label: 'إبقاء أحدث 5 نسخ',
                        icon: Icons.filter_5_rounded,
                        onTap: _busy ? null : () => _smartRotateSnapshots(5),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),

          if (bigNonSnaps.isNotEmpty) ...[
            const SizedBox(height: 14),
            Text('أكبر الملفات الأخرى على الفلاش', style: TextStyle(color: pal.g2, fontSize: 13.5, fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            ...bigNonSnaps.take(12).map((f) => Padding(
                  padding: const EdgeInsets.only(bottom: 7),
                  child: NovaProCard(
                    radius: 18,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _Ltr(f.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text, fontSize: 13, fontWeight: FontWeight.w600)),
                              _Ltr('${fmtBytes(f.sizeBytes)} • ${f.type}', style: TextStyle(color: pal.muted, fontSize: 11)),
                            ],
                          ),
                        ),
                        IconButton(
                          icon: Icon(Icons.delete_outline_rounded, color: pal.err, size: 19),
                          onPressed: () => _deleteFile(f),
                        ),
                      ],
                    ),
                  ),
                )),
          ],

          const SizedBox(height: 14),
          NovaProCard(
            radius: 22,
            accentStripe: pal.err,
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('إعادة تشغيل الراوتر الآمنة', style: TextStyle(color: pal.err, fontSize: 14.5, fontWeight: FontWeight.w700)),
                const SizedBox(height: 4),
                Text('للصيانة أو بعد تحديثات RouterOS ($_board • $_version)', style: TextStyle(color: pal.muted, fontSize: 11.5)),
                const SizedBox(height: 10),
                _VaultBtn(
                  label: 'إعادة تشغيل الراوتر الآن',
                  icon: Icons.power_settings_new_rounded,
                  danger: true,
                  onTap: () async {
                    final ok = await showDialog<bool>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        backgroundColor: pal.cardTop,
                        title: Text('إعادة تشغيل الراوتر', style: TextStyle(color: pal.err)),
                        content: const Text('ستنقطع الخدمة عن المشتركين عدة دقائق. هل أنت متأكد؟'),
                        actions: [
                          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('إلغاء')),
                          ElevatedButton(
                            style: ElevatedButton.styleFrom(backgroundColor: pal.err, foregroundColor: Colors.white),
                            onPressed: () => Navigator.of(ctx).pop(true),
                            child: const Text('تأكيد'),
                          ),
                        ],
                      ),
                    );
                    if (ok != true || !mounted) return;
                    final r = await MikroTikClient.instance.command('/system/reboot');
                    if (mounted) showNovaToast(context, r.ok ? 'تم إرسال أمر إعادة التشغيل ✓' : r.error, error: !r.ok);
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // MICRO UI HELPERS
  // ---------------------------------------------------------------------------

  Widget _tabChip(int idx, String label, IconData icon, NovaPalette pal) {
    final on = _tab == idx;
    return Expanded(
      child: InkWell(
        onTap: () {
          _hTap();
          setState(() => _tab = idx);
        },
        borderRadius: BorderRadius.circular(12),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 170),
          padding: const EdgeInsets.symmetric(vertical: 7),
          decoration: BoxDecoration(gradient: on ? pal.gold : null, borderRadius: BorderRadius.circular(12)),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16, color: on ? pal.gDark : pal.muted),
              const SizedBox(height: 2),
              Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: on ? pal.gDark : pal.muted, fontSize: 10.5, fontWeight: FontWeight.w700)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _pill(String label, bool on, VoidCallback onTap, NovaPalette pal) {
    return Padding(
      padding: const EdgeInsets.only(left: 6),
      child: InkWell(
        onTap: () {
          _hTap();
          onTap();
        },
        borderRadius: BorderRadius.circular(99),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11),
          decoration: BoxDecoration(
            gradient: on ? pal.gold : null,
            color: on ? null : pal.pill,
            borderRadius: BorderRadius.circular(99),
            border: on ? null : Border.all(color: pal.g1.withAlpha(0x28)),
          ),
          child: Center(child: Text(label, style: TextStyle(color: on ? pal.gDark : pal.muted, fontSize: 11, fontWeight: FontWeight.w600))),
        ),
      ),
    );
  }

  Widget _choice(String label, bool on, VoidCallback onTap, NovaPalette pal) {
    return InkWell(
      onTap: () {
        _hTap();
        onTap();
      },
      borderRadius: BorderRadius.circular(11),
      child: Container(
        height: 36,
        decoration: BoxDecoration(
          gradient: on ? pal.gold : null,
          color: on ? null : pal.pill,
          borderRadius: BorderRadius.circular(11),
          border: on ? null : Border.all(color: pal.g1.withAlpha(0x24)),
        ),
        child: Center(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: on ? pal.gDark : pal.muted, fontSize: 11.5, fontWeight: FontWeight.w700))),
      ),
    );
  }

  Widget _modChip(String label, bool on, VoidCallback onTap, NovaPalette pal) {
    return InkWell(
      onTap: () {
        _hTap();
        onTap();
      },
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: on ? pal.g2.withAlpha(0x2E) : pal.pill,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: on ? pal.g1 : pal.g1.withAlpha(0x22)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(on ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded, color: on ? pal.g1 : pal.muted, size: 15),
            const SizedBox(width: 5),
            Text(label, style: TextStyle(color: on ? pal.text : pal.muted, fontSize: 11.5, fontWeight: FontWeight.w600)),
          ],
        ),
      ),
    );
  }

  Widget _smallAction(String label, IconData icon, Color col, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(11),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
        decoration: BoxDecoration(color: col.withAlpha(0x20), borderRadius: BorderRadius.circular(11), border: Border.all(color: col.withAlpha(0x45))),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: col, size: 15),
            const SizedBox(width: 5),
            Text(label, style: TextStyle(color: col, fontSize: 11.5, fontWeight: FontWeight.w700)),
          ],
        ),
      ),
    );
  }

  Widget _miniStat(String k, String v, Color col, NovaPalette pal) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
        decoration: BoxDecoration(color: pal.pill, borderRadius: BorderRadius.circular(13), border: Border.all(color: col.withAlpha(0x35))),
        child: Column(
          children: [
            _Ltr(v, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: col, fontSize: 14, fontWeight: FontWeight.w800)),
            const SizedBox(height: 2),
            Text(k, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.muted, fontSize: 9.8)),
          ],
        ),
      ),
    );
  }

  Widget _legendDot(String text, Color col, NovaPalette pal) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(width: 8, height: 8, decoration: BoxDecoration(color: col, shape: BoxShape.circle)),
        const SizedBox(width: 5),
        Text(text, style: TextStyle(color: pal.sub, fontSize: 11.5)),
      ],
    );
  }
}

/* ============================================================================
 * ANIMATED DUAL-RING VAULT GAUGE PAINTER
 * ==========================================================================*/

class _VaultRingPainter extends CustomPainter {
  final double ratio;
  final double pulse;
  final NovaPalette pal;
  final Color statusColor;

  _VaultRingPainter({
    required this.ratio,
    required this.pulse,
    required this.pal,
    required this.statusColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    final outerR = size.width / 2 - 4;
    final innerR = outerR - 8;

    // Outer subtle breathing halo
    final haloR = outerR + 1.5 + (math.sin(pulse * math.pi * 2) * 1.5);
    canvas.drawCircle(
      c,
      haloR,
      Paint()
        ..color = statusColor.withAlpha(0x32)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4,
    );

    // Track ring
    canvas.drawCircle(
      c,
      outerR - 3,
      Paint()
        ..color = const Color(0x18FFFFFF)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6.5,
    );

    // Metallic active progress arc
    final rect = Rect.fromCircle(center: c, radius: outerR - 3);
    final sweep = (ratio.clamp(0.05, 1.0)) * math.pi * 2;
    canvas.drawArc(
      rect,
      -math.pi / 2,
      sweep,
      false,
      Paint()
        ..shader = SweepGradient(
          startAngle: -math.pi / 2,
          endAngle: math.pi * 1.5,
          colors: [pal.g3, pal.g1, statusColor, pal.g3],
        ).createShader(rect)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6.5
        ..strokeCap = StrokeCap.round,
    );

    // Inner dashed security vault ticks
    final tickPaint = Paint()
      ..color = pal.g2.withAlpha(0x55)
      ..strokeWidth = 1.1;
    const ticks = 24;
    for (int i = 0; i < ticks; i++) {
      final a = (i / ticks) * math.pi * 2;
      final p0 = Offset(c.dx + math.cos(a) * (innerR - 2.5), c.dy + math.sin(a) * (innerR - 2.5));
      final p1 = Offset(c.dx + math.cos(a) * innerR, c.dy + math.sin(a) * innerR);
      canvas.drawLine(p0, p1, tickPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _VaultRingPainter old) =>
      old.ratio != ratio || old.pulse != pulse || old.pal.id != pal.id || old.statusColor != statusColor;
}

/* ============================================================================
 * MICRO CONTROLS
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
        style: (style ?? const TextStyle()).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
      ),
    );
  }
}

class _TopBtn extends StatelessWidget {
  final IconData icon;
  final bool gold;
  final VoidCallback? onTap;
  const _TopBtn({required this.icon, this.gold = false, this.onTap});

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    return InkWell(
      onTap: onTap == null
          ? null
          : () {
              _hTap();
              onTap!();
            },
      borderRadius: BorderRadius.circular(13),
      child: Container(
        width: 37,
        height: 37,
        decoration: BoxDecoration(
          gradient: gold ? pal.gold : pal.cardBg,
          borderRadius: BorderRadius.circular(13),
          border: gold ? null : Border.all(color: pal.g1.withAlpha(0x32)),
        ),
        child: Icon(icon, size: 18.5, color: gold ? pal.gDark : pal.g1),
      ),
    );
  }
}

class _VaultBtn extends StatelessWidget {
  final String label;
  final IconData? icon;
  final bool primary;
  final bool danger;
  final Gradient? gradient;
  final Color? textColor;
  final VoidCallback? onTap;

  const _VaultBtn({
    required this.label,
    this.icon,
    this.primary = false,
    this.danger = false,
    this.gradient,
    this.textColor,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final pal = NovaThemeScope.of(context);
    final grad = gradient ?? (primary ? pal.gold : null);
    final fg = textColor ?? (primary ? pal.gDark : (danger ? pal.err : pal.g1));
    return Opacity(
      opacity: onTap == null ? 0.45 : 1.0,
      child: InkWell(
        onTap: onTap == null
            ? null
            : () {
                _hTap();
                onTap!();
              },
        borderRadius: BorderRadius.circular(15),
        child: Container(
          height: 44,
          decoration: BoxDecoration(
            gradient: grad,
            color: grad == null ? pal.pill : null,
            borderRadius: BorderRadius.circular(15),
            border: grad != null ? null : Border.all(color: danger ? pal.err.withAlpha(0x66) : pal.g1.withAlpha(0x30)),
          ),
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (icon != null) ...[Icon(icon, color: fg, size: 17.5), const SizedBox(width: 6)],
                  Flexible(
                    child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: fg, fontSize: 12.8, fontWeight: FontWeight.w700)),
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
