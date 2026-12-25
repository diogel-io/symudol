import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The iOS project's side of notifications (#53).
void main() {
  final project = File(
    'ios/Runner.xcodeproj/project.pbxproj',
  ).readAsStringSync();
  final plist = File('ios/Runner/Info.plist').readAsStringSync();

  test('only release builds use the production push environment', () {
    final entitlements = File(
      'ios/Runner/Runner.entitlements',
    ).readAsStringSync();
    expect(
      entitlements,
      matches(
        RegExp(
          r'<key>aps-environment</key>\s*'
          r'<string>\$\(APS_ENVIRONMENT\)</string>',
        ),
      ),
    );

    final environments = {
      for (final match in RegExp(
        r'APS_ENVIRONMENT = (\w+);[\s\S]*?name = (\w+);',
      ).allMatches(project))
        match[2]: match[1],
    };
    expect(environments, {
      'Debug': 'development',
      'Profile': 'development',
      'Release': 'production',
    });
  });

  // iOS shows the bare name if one is missing. The push service, in
  // diogel-io/notifications, sends exactly these.
  test('has the text for both names the push service sends', () {
    final strings = File(
      'ios/Runner/en.lproj/Localizable.strings',
    ).readAsStringSync();
    final names = RegExp(
      r'^"(\w+)" = "[^"]+";$',
      multiLine: true,
    ).allMatches(strings).map((match) => match[1]);

    expect(names, ['SIGNING_REQUEST_TITLE', 'SIGNING_REQUEST_BODY']);
    expect(project, contains('Localizable.strings in Resources'));
  });

  test('declares no background mode: a notification is only shown', () {
    expect(plist, isNot(contains('UIBackgroundModes')));
  });
}
