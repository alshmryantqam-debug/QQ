import '../mikrotik/mikrotik_client.dart';

enum PingEvidenceState { reachable, partial, unreachable, unavailable, unknown }

class PingAssessment {
  final PingEvidenceState state;
  final int successes;
  final int total;
  final String message;

  const PingAssessment({
    required this.state,
    required this.successes,
    required this.total,
    this.message = '',
  });
}

/// Interprets only explicit RouterOS ping evidence; an API failure or empty
/// response is never misreported as proof that the internet is down.
PingAssessment assessRouterPing(ApiResult result) {
  if (!result.ok) {
    return PingAssessment(
      state: PingEvidenceState.unavailable,
      successes: 0,
      total: 0,
      message: result.error,
    );
  }

  if (result.rows.isEmpty) {
    return const PingAssessment(
      state: PingEvidenceState.unknown,
      successes: 0,
      total: 0,
    );
  }

  final successes = result.rows.where((row) {
    return (row['time'] ?? '').trim().isNotEmpty &&
        (row['status'] ?? '').trim().isEmpty;
  }).length;
  final total = result.rows.length;

  if (successes == total) {
    return PingAssessment(
      state: PingEvidenceState.reachable,
      successes: successes,
      total: total,
    );
  }
  if (successes > 0) {
    return PingAssessment(
      state: PingEvidenceState.partial,
      successes: successes,
      total: total,
    );
  }

  final explicitTimeouts = result.rows.every((row) {
    final status = (row['status'] ?? '').toLowerCase();
    return status.contains('timeout') || status.contains('no route');
  });
  return PingAssessment(
    state: explicitTimeouts
        ? PingEvidenceState.unreachable
        : PingEvidenceState.unknown,
    successes: 0,
    total: total,
  );
}
