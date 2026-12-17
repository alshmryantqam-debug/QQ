import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

const Map<String, String> kOuiVendors = {
  '14:CC:20': 'TP-Link', '50:C7:BF': 'TP-Link', 'C0:25:E9': 'TP-Link', 'F4:F2:6D': 'TP-Link',
  'A0:F3:C1': 'TP-Link', 'B0:4E:26': 'TP-Link', 'E8:94:F6': 'TP-Link', '98:DA:C4': 'TP-Link',
  '30:07:5C': 'TP-Link', '60:32:B1': 'TP-Link', 'D8:0D:17': 'TP-Link', '90:F6:52': 'TP-Link',
  'C8:3A:35': 'Tenda', 'CC:2D:21': 'Tenda', 'D8:32:14': 'Tenda', '50:0F:F5': 'Tenda',
  '04:8D:38': 'Netis', '00:26:44': 'Netis', 'E4:BE:ED': 'Netis',
  '1C:61:B4': 'Mercusys', '54:AF:97': 'Mercusys', 'E4:C3:2A': 'Mercusys',
  '78:44:76': 'TOTOLINK', 'F4:28:53': 'TOTOLINK',
  '00:26:5A': 'D-Link', '1C:7E:E5': 'D-Link', 'B8:A3:86': 'D-Link',
  '00:E0:FC': 'Huawei', '48:46:FB': 'Huawei', '28:6E:D4': 'Huawei',
  '64:09:80': 'Xiaomi', '34:CE:00': 'Xiaomi', '28:6C:07': 'Xiaomi',
  '00:15:6D': 'Ubiquiti', '00:27:22': 'Ubiquiti', '24:A4:3C': 'Ubiquiti', '74:83:C2': 'Ubiquiti',
  '78:8A:20': 'Ubiquiti', '80:2A:A8': 'Ubiquiti', 'DC:9F:DB': 'Ubiquiti', 'F0:9F:C2': 'Ubiquiti',
  '00:0C:42': 'MikroTik', '4C:5E:0C': 'MikroTik', '64:D1:54': 'MikroTik', '6C:3B:6B': 'MikroTik',
  '74:4D:28': 'MikroTik', 'B8:69:F4': 'MikroTik', 'C4:AD:34': 'MikroTik', 'CC:2D:E0': 'MikroTik',
  'D4:CA:6D': 'MikroTik', 'DC:2C:6E': 'MikroTik', 'E4:8D:8C': 'MikroTik', '2C:C8:1B': 'MikroTik',
  '20:B5:C6': 'Mimosa',
};

String vendorOfMac(String mac) {
  final clean = mac.trim().toUpperCase();
  if (clean.length < 8) return 'جهاز غير معروف';
  return kOuiVendors[clean.substring(0, 8)] ?? 'راوتر منزلي';
}

bool isRouterTrue(String? v) {
  if (v == null) return false;
  final s = v.trim().toLowerCase();
  return s == 'true' || s == 'yes';
}

double parseNum(String? v) {
  if (v == null || v.isEmpty) return 0;
  final clean = v.replaceAll(RegExp(r'[^0-9.-]'), '');
  return double.tryParse(clean) ?? 0;
}

int parseIntVal(String? v) {
  if (v == null || v.isEmpty) return 0;
  final clean = v.replaceAll(RegExp(r'[^0-9-]'), '');
  return int.tryParse(clean) ?? 0;
}

/// Parses RouterOS duration strings like 1w2d3h4m5s or 00:05:12 into seconds.
double parseDurationSeconds(String? raw) {
  if (raw == null) return 0;
  var s = raw.trim();
  if (s.isEmpty) return 0;
  double total = 0;

  final clk = RegExp(r'(\d+):(\d+):(\d+(?:\.\d+)?)').firstMatch(s);
  if (clk != null) {
    total += (double.tryParse(clk.group(1)!) ?? 0) * 3600 +
        (double.tryParse(clk.group(2)!) ?? 0) * 60 +
        (double.tryParse(clk.group(3)!) ?? 0);
    s = s.replaceFirst(clk.group(0)!, '');
  }

  const units = <String, double>{
    'w': 604800,
    'd': 86400,
    'h': 3600,
    'm': 60,
    's': 1,
    'ms': 0.001,
    'us': 0.000001,
    'ns': 0.000000001,
  };
  for (final m in RegExp(r'(\d+(?:\.\d+)?)(ms|us|ns|w|d|h|m|s)', caseSensitive: false).allMatches(s)) {
    final val = double.tryParse(m.group(1)!) ?? 0;
    final u = m.group(2)!.toLowerCase();
    total += val * (units[u] ?? 0);
  }
  return total;
}

/// Parses RouterOS v7 ping time like "850us", "1ms234us", "12ms", "00:00:01" into milliseconds.
double? parsePingMs(String? raw) {
  if (raw == null) return null;
  var s = raw.trim();
  if (s.isEmpty) return null;
  if (RegExp(r'^\d+(?:\.\d+)?$').hasMatch(s)) {
    return double.tryParse(s);
  }
  double ms = 0;
  bool matched = false;

  final clk = RegExp(r'(\d+):(\d+):(\d+(?:\.\d+)?)').firstMatch(s);
  if (clk != null) {
    ms += ((double.tryParse(clk.group(1)!) ?? 0) * 3600 +
            (double.tryParse(clk.group(2)!) ?? 0) * 60 +
            (double.tryParse(clk.group(3)!) ?? 0)) *
        1000;
    s = s.replaceFirst(clk.group(0)!, '');
    matched = true;
  }

  const units = <String, double>{
    'w': 604800000,
    'd': 86400000,
    'h': 3600000,
    'm': 60000,
    's': 1000,
    'ms': 1,
    'us': 0.001,
    'ns': 0.000001,
  };
  for (final m in RegExp(r'(\d+(?:\.\d+)?)(ms|us|ns|w|d|h|m|s)', caseSensitive: false).allMatches(s)) {
    final val = double.tryParse(m.group(1)!) ?? 0;
    final u = m.group(2)!.toLowerCase();
    ms += val * (units[u] ?? 0);
    matched = true;
  }
  return matched ? ms : null;
}

String fmtUptimeAr(String? raw) {
  final s = (raw ?? '').trim();
  if (s.isEmpty || s == '0s') return 'الآن';
  final parts = <String>[];
  final wM = RegExp(r'(\d+)w').firstMatch(s);
  final dM = RegExp(r'(\d+)d').firstMatch(s);
  final hM = RegExp(r'(\d+)h').firstMatch(s);
  final mM = RegExp(r'(\d+)m').firstMatch(s);
  if (wM != null) parts.add('${wM.group(1)} أ');
  if (dM != null) parts.add('${dM.group(1)} ي');
  if (hM != null && parts.length < 2) parts.add('${hM.group(1)} س');
  if (mM != null && parts.length < 2) parts.add('${mM.group(1)} د');
  return parts.isNotEmpty ? parts.join(' ') : 'أقل من دقيقة';
}

String fmtDropAgoAr(int diffSeconds) {
  if (diffSeconds < 60) return 'فصل للتو';
  final mins = diffSeconds ~/ 60;
  if (mins < 60) return 'فصل منذ $mins د';
  final hours = mins ~/ 60;
  if (hours < 24) {
    final remM = mins % 60;
    return remM > 0 ? 'فصل منذ $hours س $remM د' : 'فصل منذ $hours س';
  }
  final days = hours ~/ 24;
  return 'فصل منذ $days ي';
}

String fmtBytes(double b) {
  var v = b < 0 ? 0.0 : b;
  const u = ['B', 'KB', 'MB', 'GB', 'TB'];
  int i = 0;
  while (v >= 1024 && i < u.length - 1) {
    v /= 1024;
    i++;
  }
  return '${i == 0 ? v.round() : v.toStringAsFixed(1)} ${u[i]}';
}

class SpeedParts {
  final String value;
  final String unit;
  const SpeedParts(this.value, this.unit);
}

SpeedParts fmtSpeedParts(double bps) {
  final mbps = bps / 1000000.0;
  if (mbps >= 1.0) {
    final val = mbps >= 10 ? mbps.toStringAsFixed(1) : mbps.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
    return SpeedParts(val, 'Mbps');
  }
  return SpeedParts((bps / 1000.0).round().toString(), 'Kbps');
}

String fmtMbps(double bps) {
  final mbps = bps / 1000000.0;
  if (mbps >= 100) return '${mbps.toStringAsFixed(1)}M';
  if (mbps >= 1) return '${mbps.toStringAsFixed(2)}M';
  return '${(bps / 1000.0).round()}K';
}

String fmtDateIso(DateTime dt) {
  final y = dt.year.toString().padLeft(4, '0');
  final m = dt.month.toString().padLeft(2, '0');
  final d = dt.day.toString().padLeft(2, '0');
  return '$y-$m-$d';
}

DateTime? parseIsoDate(String? s) {
  if (s == null) return null;
  final m = RegExp(r'^(\d{4})-(\d{1,2})-(\d{1,2})$').firstMatch(s.trim());
  if (m == null) return null;
  final y = int.tryParse(m.group(1)!);
  final mo = int.tryParse(m.group(2)!);
  final d = int.tryParse(m.group(3)!);
  if (y == null || mo == null || d == null) return null;
  return DateTime(y, mo, d, 23, 59, 59);
}

String addDaysIso(String? baseIso, int days, {bool fromToday = false}) {
  final now = DateTime.now();
  DateTime start = now;
  if (!fromToday && baseIso != null && baseIso.isNotEmpty) {
    final parsed = parseIsoDate(baseIso);
    if (parsed != null && parsed.isAfter(now)) {
      start = parsed;
    }
  }
  return fmtDateIso(start.add(Duration(days: days)));
}

String shortDateAr(String iso) {
  final p = iso.split('-');
  return p.length == 3 ? '${p[2]}-${p[1]}' : iso;
}

const Map<String, int> _monthsMap = {
  'jan': 1, 'feb': 2, 'mar': 3, 'apr': 4, 'may': 5, 'jun': 6,
  'jul': 7, 'aug': 8, 'sep': 9, 'oct': 10, 'nov': 11, 'dec': 12,
};

/// Parses RouterOS /system/clock/print (date + time) or last-logged-out timestamps.
/// Returns null if empty or epoch 1970 (meaning never logged in).
DateTime? parseRouterDateTime(String? raw, {DateTime? referenceNow}) {
  if (raw == null) return null;
  final s = raw.trim();
  if (s.isEmpty) return null;
  if (s.contains('1970')) return null;

  // Format 1: YYYY-MM-DD HH:MM:SS (RouterOS v7.10+)
  final mIso = RegExp(r'^(\d{4})-(\d{2})-(\d{2})\s+(\d{2}):(\d{2}):(\d{2})').firstMatch(s);
  if (mIso != null) {
    return DateTime(
      int.parse(mIso.group(1)!),
      int.parse(mIso.group(2)!),
      int.parse(mIso.group(3)!),
      int.parse(mIso.group(4)!),
      int.parse(mIso.group(5)!),
      int.parse(mIso.group(6)!),
    );
  }

  // Format 2: mmm/dd/yyyy HH:MM:SS (RouterOS v6 / early v7)
  final mOld = RegExp(r'^([a-zA-Z]{3})/(\d{2})/(\d{4})\s+(\d{2}):(\d{2}):(\d{2})').firstMatch(s);
  if (mOld != null) {
    final mon = _monthsMap[mOld.group(1)!.toLowerCase()];
    if (mon != null) {
      return DateTime(
        int.parse(mOld.group(3)!),
        mon,
        int.parse(mOld.group(2)!),
        int.parse(mOld.group(4)!),
        int.parse(mOld.group(5)!),
        int.parse(mOld.group(6)!),
      );
    }
  }

  // Format 3: HH:MM:SS only (same day)
  final mTime = RegExp(r'^(\d{2}):(\d{2}):(\d{2})$').firstMatch(s);
  if (mTime != null) {
    final ref = referenceNow ?? DateTime.now();
    return DateTime(
      ref.year,
      ref.month,
      ref.day,
      int.parse(mTime.group(1)!),
      int.parse(mTime.group(2)!),
      int.parse(mTime.group(3)!),
    );
  }
  return null;
}

bool isGarbageName(String? s) {
  final t = (s ?? '').trim();
  if (t.isEmpty) return true;
  return RegExp(r'^[;,|\s\d:/$.-]+$').hasMatch(t);
}

String sanitizeName(String? raw) {
  var s = (raw ?? '').trim();
  s = s.replaceAll(RegExp(r'<[^>]*>'), ' ');
  // Remove leftover MikroTik script tails like ;0;19:34:01 or ;03:33:10
  s = s.replaceAll(RegExp(r';(?:\d+;)?\d{1,2}:\d{2}(?::\d{2})?'), ' ');
  // Remove standalone $ symbols
  s = s.replaceAll(RegExp(r'(?:^|\s)\$(?=\s|$)'), ' ');
  s = s.replaceAll(RegExp(r'[;|]+'), ' ');
  s = s.replaceAll(RegExp(r'\s+'), ' ').trim();
  return isGarbageName(s) ? '' : s;
}

class ParsedComment {
  final String fullName;
  final String tower;
  final String price;
  final String expiry;
  final String scriptTail;
  final String gps;

  const ParsedComment({
    this.fullName = '',
    this.tower = '',
    this.price = '',
    this.expiry = '',
    this.scriptTail = '',
    this.gps = '',
  });
}

ParsedComment parseRouterComment(String? raw, {Map<String, dynamic>? storedMeta}) {
  var text = (raw ?? '').trim();
  String tower = '';
  String price = '';
  String expiry = '';
  String gps = '';
  String scriptTail = '';

  text = text.replaceAllMapped(RegExp(r'#tower\s*[=:]\s*([^\n#]+)', caseSensitive: false), (m) {
    tower = m.group(1)!.trim();
    return ' ';
  });
  text = text.replaceAllMapped(RegExp(r'#gps\s*[=:]\s*([-\d.]+\s*,\s*[-\d.]+)', caseSensitive: false), (m) {
    gps = m.group(1)!.replaceAll(RegExp(r'\s+'), '');
    return ' ';
  });
  text = text.replaceAllMapped(RegExp(r'#exp\s*[=:]\s*(\d{4}-\d{1,2}-\d{1,2})', caseSensitive: false), (m) {
    expiry = m.group(1)!.trim();
    return ' ';
  });

  // MikroTik expiry script formats: 2026-06-15;0;19:34:01 or 2026-06-15;03:33:10
  text = text.replaceAllMapped(RegExp(r'\b(20\d{2}-\d{2}-\d{2})(;[^\s#]+)'), (m) {
    if (expiry.isEmpty) expiry = m.group(1)!;
    scriptTail = m.group(2)!.trim();
    return ' ';
  });

  if (expiry.isEmpty) {
    final isoM = RegExp(r'\b(20\d{2}-\d{2}-\d{2})\b').firstMatch(text);
    if (isoM != null) {
      expiry = isoM.group(1)!;
      text = text.replaceFirst(isoM.group(0)!, ' ');
    } else {
      final dmyM = RegExp(r'\b(\d{2})-(\d{2})-(20\d{2})\b').firstMatch(text);
      if (dmyM != null) {
        expiry = '${dmyM.group(3)}-${dmyM.group(2)}-${dmyM.group(1)}';
        text = text.replaceFirst(dmyM.group(0)!, ' ');
      }
    }
  }

  // Strip standalone script time tails like ;0;19:34:01 or ;03:34:52
  text = text.replaceAllMapped(RegExp(r';(?:\d+;)?\d{1,2}:\d{2}(?::\d{2})?'), (m) {
    if (scriptTail.isEmpty) scriptTail = m.group(0)!.trim();
    return ' ';
  });

  // Extract price like 10$ or $10
  text = text.replaceAllMapped(RegExp(r'(\d+(?:\.\d+)?)\s*\$|\$\s*(\d+(?:\.\d+)?)'), (m) {
    price = (m.group(1) ?? m.group(2) ?? '').trim();
    return ' ';
  });

  final cleanName = sanitizeName(text);
  final m = storedMeta ?? const <String, dynamic>{};
  final storedName = sanitizeName(m['full_name']?.toString());
  final storedTower = (m['tower']?.toString() ?? '').trim();
  final storedPrice = (m['price']?.toString() ?? '').trim();
  final storedExpiry = (m['expiry']?.toString() ?? '').trim();
  final storedTail = (m['script_tail']?.toString() ?? '').trim();
  final storedGps = (m['gps']?.toString() ?? '').trim();

  return ParsedComment(
    fullName: cleanName.isNotEmpty ? cleanName : storedName,
    tower: tower.isNotEmpty ? tower : storedTower,
    price: price.isNotEmpty ? price : storedPrice,
    expiry: expiry.isNotEmpty ? expiry : storedExpiry,
    scriptTail: scriptTail.isNotEmpty ? scriptTail : storedTail,
    gps: gps.isNotEmpty ? gps : storedGps,
  );
}

/// Composes a single-line MikroTik-safe comment preserving scriptTail if present.
String composeRouterComment({
  required String fullName,
  required String price,
  required String tower,
  required String expiry,
  required String scriptTail,
  required String gps,
}) {
  final parts = <String>[];
  final cleanN = sanitizeName(fullName);
  if (cleanN.isNotEmpty) parts.add(cleanN);
  final cleanP = price.replaceAll('\$', '').trim();
  if (cleanP.isNotEmpty) parts.add('$cleanP\$');
  if (tower.trim().isNotEmpty) parts.add('#tower=${tower.trim()}');
  if (expiry.trim().isNotEmpty) {
    if (scriptTail.trim().isNotEmpty) {
      parts.add('${expiry.trim()}${scriptTail.trim()}');
    } else {
      parts.add('#exp=${expiry.trim()}');
    }
  }
  if (gps.trim().isNotEmpty) parts.add('#gps=${gps.trim()}');
  return parts.join(' ').replaceAll(RegExp(r'[\r\n]+'), ' ').trim();
}

enum ExpiryKind { none, valid, soon, expired }

class ExpiryInfo {
  final ExpiryKind kind;
  final String label;
  final int? daysLeft;
  const ExpiryInfo(this.kind, this.label, this.daysLeft);
}

ExpiryInfo computeExpiryInfo(String iso) {
  if (iso.trim().isEmpty) return const ExpiryInfo(ExpiryKind.none, '', null);
  final dt = parseIsoDate(iso);
  if (dt == null) return const ExpiryInfo(ExpiryKind.none, '', null);
  final diffDays = ((dt.millisecondsSinceEpoch - DateTime.now().millisecondsSinceEpoch) / 86400000).ceil();
  if (diffDays < 0) return ExpiryInfo(ExpiryKind.expired, 'منتهي ${shortDateAr(iso)}', diffDays);
  if (diffDays <= 3) {
    return ExpiryInfo(ExpiryKind.soon, diffDays == 0 ? 'ينتهي اليوم' : 'متبقي $diffDays ي', diffDays);
  }
  return ExpiryInfo(ExpiryKind.valid, 'ينتهي ${shortDateAr(iso)}', diffDays);
}

Future<bool> openExternalUrl(String rawUrl) async {
  try {
    final uri = Uri.parse(rawUrl.trim());
    if (uri.scheme != 'http' && uri.scheme != 'https') return false;
    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!launched) {
      return await launchUrl(uri, mode: LaunchMode.platformDefault);
    }
    return true;
  } catch (_) {
    return false;
  }
}

Future<void> copyToClipboard(String text) async {
  await Clipboard.setData(ClipboardData(text: text));
}

Future<bool> sharePngBytes(Uint8List pngBytes, String fileName, {String? caption}) async {
  try {
    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}/$fileName');
    await file.writeAsBytes(pngBytes, flush: true);
    await Share.shareXFiles([XFile(file.path, mimeType: 'image/png')], text: caption);
    return true;
  } catch (_) {
    return false;
  }
}
