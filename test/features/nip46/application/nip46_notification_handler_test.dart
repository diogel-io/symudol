import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:symudol/features/nip46/application/nip46_notification_handler.dart';

import '../../../fakes/fake_nip46_notifications.dart';

void main() {
  late FakeNip46Notifications notifications;
  late bool unlocked;
  late bool pending;
  late List<String> messages;
  late Nip46NotificationHandler handler;

  setUp(() {
    notifications = FakeNip46Notifications();
    unlocked = true;
    pending = false;
    messages = [];
    handler = Nip46NotificationHandler(
      notifications: notifications,
      isUnlocked: () => unlocked,
      hasPendingRequest: () => pending,
      showMessage: messages.add,
    );
  });

  /// Runs [body], then lets the handler's patience run out.
  Future<void> run(WidgetTester tester, Future<void> Function() body) async {
    unawaited(handler.start());
    await tester.pump();
    await body();
    await tester.pump();
    await tester.pump(handler.patience);
    handler.dispose();
  }

  testWidgets('says so when a tap leads to no request', (tester) async {
    await run(tester, () async => notifications.tap());
    expect(messages.single, startsWith('Nothing is waiting for you'));
  });

  testWidgets('says nothing when a request is there, or comes', (tester) async {
    await run(tester, () async {
      pending = true;
      notifications.tap();
    });
    expect(messages, isEmpty);

    pending = false;
    await run(tester, () async {
      notifications.tap();
      await tester.pump(const Duration(seconds: 5));
      handler.onRequestPending();
    });
    expect(messages, isEmpty);
  });

  testWidgets('opening Symudol without a tap says nothing', (tester) async {
    await run(tester, () async => unawaited(handler.onShown()));
    expect(messages, isEmpty);
  });

  testWidgets(
    'a tap waits for the unlock, and the notifications stay until then',
    (tester) async {
      unlocked = false;
      await run(tester, () async {
        notifications.tap();
        await tester.pump(const Duration(minutes: 1));
        expect(messages, isEmpty);
        expect(notifications.clears, 0);

        unlocked = true;
        unawaited(handler.onShown());
        await tester.pump();
        expect(notifications.clears, 1);
      });
      expect(messages, hasLength(1));
    },
  );

  testWidgets('says nothing over the PIN screen', (tester) async {
    await run(tester, () async {
      notifications.tap();
      await tester.pump(const Duration(seconds: 5));
      unlocked = false;
      handler.onLocked();
    });
    expect(messages, isEmpty);
  });
}
