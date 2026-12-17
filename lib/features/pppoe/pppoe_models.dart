import '../../core/utils/router_parsers.dart';

enum ConnState { online, offline, fresh, disabled }

class LiveSpeed {
  final double dlBps;
  final double ulBps;
  final double dlTotal;
  final double ulTotal;

  const LiveSpeed({
    this.dlBps = 0,
    this.ulBps = 0,
    this.dlTotal = 0,
    this.ulTotal = 0,
  });
}

class TurboInfo {
  final String queueId;
  final String maxLimit;
  const TurboInfo(this.queueId, this.maxLimit);
}

class PppoeSubscriber {
  final String secretId;
  final String activeId;
  final String username;
  final String password;
  final String profile;
  final bool disabled;
  final bool online;
  final ConnState connState;

  final String ip;
  final String mac;
  final String boundMac;
  final String uptime;
  final String uptimeShort;
  final String lastLoggedOut;
  final DateTime? droppedAt;
  final int? droppedSecondsAgo;
  final bool justDropped;

  final String fullName;
  final String tower;
  final String price;
  final String expiry;
  final String scriptTail;
  final ExpiryInfo expiryInfo;
  final String gps;
  final String phone;
  final String routerPort;
  final int frozenDays;

  final int flaps;
  final TurboInfo? turbo;

  const PppoeSubscriber({
    required this.secretId,
    required this.activeId,
    required this.username,
    required this.password,
    required this.profile,
    required this.disabled,
    required this.online,
    required this.connState,
    required this.ip,
    required this.mac,
    required this.boundMac,
    required this.uptime,
    required this.uptimeShort,
    required this.lastLoggedOut,
    required this.droppedAt,
    required this.droppedSecondsAgo,
    required this.justDropped,
    required this.fullName,
    required this.tower,
    required this.price,
    required this.expiry,
    required this.scriptTail,
    required this.expiryInfo,
    required this.gps,
    required this.phone,
    required this.routerPort,
    required this.frozenDays,
    required this.flaps,
    required this.turbo,
  });

  String get displayTitle => fullName.isNotEmpty ? fullName : username;
}

class OutageAlert {
  final String scopeLabel;
  final String towerName; // empty if general outage
  final List<String> affectedUsers;
  final int agoSeconds;

  const OutageAlert({
    required this.scopeLabel,
    required this.towerName,
    required this.affectedUsers,
    required this.agoSeconds,
  });
}
