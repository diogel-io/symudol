import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:symudol/features/nip46/application/nip46_push.dart';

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

  // A name that differs on one side would only look like a refusal.
  test('Swift and Dart use the same channel, methods and permissions', () {
    final swift = File('ios/Runner/PushRegistration.swift').readAsStringSync();
    final dart = File(
      'lib/features/nip46/data/method_channel_nip46_push.dart',
    ).readAsStringSync();

    expect(swift, contains('"io.diogel.symudol/nip46_push"'));
    expect(dart, contains("'io.diogel.symudol/nip46_push'"));
    for (final method in [
      'permission',
      'requestPermission',
      'register',
      'unregister',
    ]) {
      expect(swift, contains('case "$method":'));
      expect(dart, contains("'$method'"));
    }
    for (final permission in Nip46PushPermission.values) {
      expect(swift, contains('name = "${permission.name}"'));
    }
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
