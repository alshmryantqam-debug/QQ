import 'package:flutter_test/flutter_test.dart';
import 'package:nova_isp/core/mikrotik/mikrotik_client.dart';
import 'package:nova_isp/core/utils/network_diagnostics.dart';

void main() {
  test('API failure is unavailable, not an internet outage', () {
    final result = assessRouterPing(
      const ApiResult(ok: false, error: 'connection timeout'),
    );
    expect(result.state, PingEvidenceState.unavailable);
  });

  test('empty ping response remains unknown', () {
    final result = assessRouterPing(const ApiResult(ok: true));
    expect(result.state, PingEvidenceState.unknown);
  });

  test('successful replies prove reachability', () {
    final result = assessRouterPing(const ApiResult(ok: true, rows: [
      {'time': '12ms'},
      {'time': '15ms'},
    ]));
    expect(result.state, PingEvidenceState.reachable);
    expect(result.successes, 2);
    expect(result.total, 2);
  });

  test('mixed replies are intermittent, not fully healthy or fully down', () {
    final result = assessRouterPing(const ApiResult(ok: true, rows: [
      {'time': '12ms'},
      {'status': 'timeout'},
      {'status': 'timeout'},
    ]));
    expect(result.state, PingEvidenceState.partial);
    expect(result.successes, 1);
  });

  test('only explicit timeout samples prove no replies', () {
    final result = assessRouterPing(const ApiResult(ok: true, rows: [
      {'status': 'timeout'},
      {'status': 'timeout'},
    ]));
    expect(result.state, PingEvidenceState.unreachable);
  });
}
