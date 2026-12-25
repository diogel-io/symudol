import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:symudol/features/nip46/application/nip46_push.dart';
import 'package:symudol/features/nip46/data/method_channel_nip46_push.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('io.diogel.symudol/nip46_push');
  const push = MethodChannelNip46Push();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  void answer(Future<Object?> Function(String method) handler) => messenger
      .setMockMethodCallHandler(channel, (call) => handler(call.method));

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'reads each permission iOS reports, and treats others as denied',
    () async {
      for (final permission in Nip46PushPermission.values) {
        answer((_) async => permission.name);
        expect(await push.permission(), permission);
      }
      answer((_) async => 'something new');
      expect(await push.permission(), Nip46PushPermission.denied);
    },
  );

  test('passes on what the user answers and the token', () async {
    answer(
      (method) async => switch (method) {
        'requestPermission' => true,
        'register' => 'ab12',
        _ => null,
      },
    );
    expect(await push.requestPermission(), isTrue);
    expect(await push.register(), 'ab12');
  });

  test('gives no token when iOS refuses one', () async {
    answer((_) async => throw PlatformException(code: 'failed'));
    expect(await push.register(), isNull);
    expect(await push.requestPermission(), isFalse);
  });

  testWidgets('stops waiting for a token when iOS never answers', (
    tester,
  ) async {
    answer((_) => Completer<Object?>().future);
    String? token = 'unset';
    unawaited(push.register().then((value) => token = value));
    await tester.pump(MethodChannelNip46Push.registerTimeout);
    expect(token, isNull);
  });

  test('has no push where nothing answers the channel', () async {
    expect(await push.permission(), Nip46PushPermission.denied);
    expect(await push.requestPermission(), isFalse);
    expect(await push.register(), isNull);
    await push.unregister();
  });
}
