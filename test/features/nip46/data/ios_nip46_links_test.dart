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
      expect(
        'CODE_SIGN_ENTITLEMENTS = Runner/Runner.entitlements;'
            .allMatches(project)
            .length,
        3,
      );
    });
  });
}
