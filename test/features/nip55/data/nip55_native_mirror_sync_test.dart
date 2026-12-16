import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:symudol/features/nip55/data/nip55_method_channel_gateway.dart';
import 'package:symudol/features/nip55/data/nip55_native_mirror_sync.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel(Nip55MethodChannelGateway.channelName);
  final privateKey = '${'0' * 63}1';

  group('hexToKeyBytes (#9)', () {
    test('turns a hex private key into its 32 bytes', () {
      final bytes = hexToKeyBytes('${'00' * 31}ff');

      expect(bytes, hasLength(32));
      expect(bytes.take(31), everyElement(0));
      expect(bytes.last, 0xff);
    });

    test('refuses anything but a 64-character key', () {
      expect(() => hexToKeyBytes('abcd'), throwsArgumentError);
      expect(() => hexToKeyBytes('${'00' * 32}00'), throwsArgumentError);
    });
  });

  group('the native side (#48)', () {
    late List<MethodCall> calls;

    setUp(() {
      calls = [];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return null;
      });
    });

    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(channel, null);
    });

    Future<void> callEverything(Nip55NativeMirrorSync sync) async {
      await sync.syncGrants(const []);
      await sync.setActiveIdentityPubkey('a' * 64);
      await sync.setActiveKey(
        privateKey: privateKey,
        publicKey: 'a' * 64,
        localId: 'id-1',
      );
      await sync.setLockDeadline(const Duration(seconds: 30));
      await sync.clearLockDeadline();
      await sync.clearActiveKey();
      await sync.wipeNativeState();
    }

    test('on iOS nothing is sent, the private key included', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final sync = Nip55NativeMirrorSync();

      expect(sync.hasNativeSide, isFalse);
      await callEverything(sync);

      expect(calls, isEmpty);
    });

    test('on iOS a malformed key is not even read', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;

      await Nip55NativeMirrorSync().setActiveKey(
        privateKey: 'not a key',
        publicKey: 'a' * 64,
        localId: 'id-1',
      );

      expect(calls, isEmpty);
    });

    test('on Android every call reaches the channel as before', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final sync = Nip55NativeMirrorSync();

      expect(sync.hasNativeSide, isTrue);
      await callEverything(sync);

      expect(calls.map((c) => c.method), [
        'syncNip55PermissionGrants',
        'setNip55ActiveIdentityPubkey',
        'setNip55ActiveKey',
        'setNip55LockDeadline',
        'clearNip55LockDeadline',
        'clearNip55ActiveKey',
        'wipeNip55NativeState',
      ]);
      final keyArgs = calls[2].arguments as Map;
      expect(keyArgs['privateKey'], isA<Uint8List>());
    });

    test('the flag overrides the platform', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;

      await callEverything(Nip55NativeMirrorSync(hasNativeSide: false));

      expect(calls, isEmpty);
    });
  });
}
