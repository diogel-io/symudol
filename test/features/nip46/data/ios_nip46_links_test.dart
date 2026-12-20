import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The iOS side of pairing links (#55): the URL scheme, Flutter's own deep
/// linking turned off, and the Universal Link domain.
void main() {
  final plist = File('ios/Runner/Info.plist').readAsStringSync();
  final entitlements = File(
    'ios/Runner/Runner.entitlements',
  ).readAsStringSync();
  final project = File(
    'ios/Runner.xcodeproj/project.pbxproj',
  ).readAsStringSync();

  group('iOS pairing links (#55)', () {
    test('registers the nostrconnect URL scheme', () {
      final urlTypes = RegExp(
        r'<key>CFBundleURLTypes</key>\s*<array>[\s\S]*?</array>\s*</dict>\s*</array>',
      ).stringMatch(plist);

      expect(urlTypes, isNotNull);
      expect(urlTypes, contains('<string>nostrconnect</string>'));
    });

    test('registers the symudol URL scheme, for clients to detect (#190)', () {
      final urlTypes = RegExp(
        r'<key>CFBundleURLTypes</key>\s*<array>[\s\S]*?</array>\s*</dict>\s*</array>',
      ).stringMatch(plist);

      expect(urlTypes, isNotNull);
      expect(urlTypes, contains('<string>symudol</string>'));
    });

    test('the Swift receiver accepts symudol://connect only', () {
      final appDelegate = File(
        'ios/Runner/AppDelegate.swift',
      ).readAsStringSync();

      expect(appDelegate, contains('case "symudol":'));
      expect(
        appDelegate,
        contains('return url.host?.lowercased() == "connect"'),
      );
    });

    test("turns off Flutter's deep linking, so a link is never a route", () {
      expect(
        plist,
        matches(RegExp(r'<key>FlutterDeepLinkingEnabled</key>\s*<false/>')),
      );
    });

    test('associates diogel.io for Universal Links', () {
      expect(
        entitlements,
        matches(
          RegExp(
            r'<key>com\.apple\.developer\.associated-domains</key>\s*<array>\s*'
            r'<string>applinks:diogel\.io</string>\s*</array>',
          ),
        ),
      );
    });

    test('every Runner configuration signs with the entitlements', () {
      final runnerConfigs = RegExp(
        r'buildSettings = \{[^}]*INFOPLIST_FILE = Runner/Info\.plist;[^}]*\}',
      ).allMatches(project).map((m) => m[0]!).toList();

      expect(runnerConfigs, isNotEmpty);
      for (final config in runnerConfigs) {
        expect(
          config,
          contains('CODE_SIGN_ENTITLEMENTS = Runner/Runner.entitlements;'),
        );
      }
    });

    test('the Swift side answers the channels Dart calls', () {
      final appDelegate = File(
        'ios/Runner/AppDelegate.swift',
      ).readAsStringSync();
      for (final dart in [
        'lib/features/nip46/data/method_channel_nip46_links.dart',
        'lib/features/nip46/data/method_channel_nip46_background_task.dart',
      ]) {
        final channel = RegExp(
          r"'(io\.diogel\.symudol/[a-z0-9_]+)'",
        ).firstMatch(File(dart).readAsStringSync())![1]!;
        expect(appDelegate, contains('"$channel"'), reason: dart);
      }
    });
  });
}
