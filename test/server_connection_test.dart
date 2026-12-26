import 'dart:async';

import 'package:croon_client/src/api.dart';
import 'package:croon_client/src/server_connection.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('后台暂停在线心跳，主动检查及离线重试不受影响', (tester) async {
    var requests = 0;
    var connected = true;
    final connection = ServerConnection(
      initialStatus: ServerStatus.online,
      probe: () async {
        requests++;
        if (!connected) throw TimeoutException('offline');
      },
      onStatusChanged: (_) {},
      onReachable: () {},
    );
    connection.setBackground(true);
    await tester.pump(const Duration(minutes: 5));
    expect(requests, 0);
    connected = false;
    expect(await connection.checkNow(), isFalse);
    await tester.pump(ServerConnection.retryStart);
    expect(connection.status, ServerStatus.offline);
    connected = true;
    await tester.pump(ServerConnection.retryStart);
    expect(connection.status, ServerStatus.online);
    await tester.pump(const Duration(minutes: 5));
    expect(requests, 3);
    connection.setBackground(false);
    await tester.pump(ServerConnection.heartbeat);
    expect(requests, 4);
    connection.dispose();
  });

  testWidgets('heartbeat detects outages and retries automatically', (
    tester,
  ) async {
    var requests = 0;
    var reachable = true;
    final states = <ServerStatus>[];
    final connection = ServerConnection(
      initialStatus: ServerStatus.online,
      probe: () async {
        requests++;
        if (!reachable) throw TimeoutException('server unavailable');
      },
      onStatusChanged: states.add,
      onReachable: () {},
    );
    addTearDown(connection.dispose);

    await tester.pump(ServerConnection.heartbeat);
    expect(requests, 1);

    reachable = false;
    await tester.pump(ServerConnection.heartbeat);
    expect(requests, 2);
    expect(states, isEmpty);
    await tester.pump(ServerConnection.retryStart);
    expect(states, [ServerStatus.offline]);
    await tester.pump(ServerConnection.retryStart);
    expect(requests, 4);
    await tester.pump(const Duration(seconds: 3));
    expect(requests, 4);

    reachable = true;
    await tester.pump(const Duration(seconds: 3));
    expect(requests, 5);
    expect(states, [ServerStatus.offline, ServerStatus.online]);
    connection.dispose();
  });

  testWidgets(
    'concurrent checks share one probe and expired sessions stop retrying',
    (tester) async {
      final response = Completer<void>();
      final states = <ServerStatus>[];
      var requests = 0;
      final connection = ServerConnection(
        initialStatus: ServerStatus.online,
        probe: () {
          requests++;
          return response.future;
        },
        onStatusChanged: states.add,
        onReachable: () {},
      );
      addTearDown(connection.dispose);

      final first = connection.checkNow();
      final second = connection.checkNow();
      expect(identical(first, second), isTrue);
      expect(requests, 1);
      response.completeError(ApiException(401, 'expired'));
      expect(await first, isFalse);
      expect(states, [ServerStatus.expired]);
      await tester.pump(const Duration(minutes: 2));
      expect(requests, 1);
      expect(await connection.checkNow(), isFalse);
      connection.dispose();
    },
  );
}
