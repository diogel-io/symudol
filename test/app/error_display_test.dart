import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:symudol/app/error_display.dart';

/// The release error box (#56): the error's type and stack, never its
/// message (SR-21).
void main() {
  const secret = 'SECRET-MARKER-7f3a';

  FlutterErrorDetails details() => FlutterErrorDetails(
    exception: const FormatException('Unexpected character: $secret'),
    stack: StackTrace.fromString(
      '#0      Foo.bar (package:symudol/foo.dart:12:3)\n'
      '#1      Baz.qux (package:symudol/baz.dart:4:5)\n',
    ),
    library: 'widgets library',
  );

  test('shows the type and stack frames, not the message', () {
    final text = errorDisplayText(details());

    expect(text, contains('FormatException'));
    expect(text, contains('In widgets library'));
    expect(text, contains('Foo.bar (package:symudol/foo.dart:12:3)'));
    expect(text, contains('Baz.qux'));
    expect(text, isNot(contains(secret)));
  });

  test('shows at most errorDisplayFrames frames', () {
    final stack = List.generate(
      40,
      (i) => '#$i      f$i (x.dart:$i)',
    ).join('\n');
    final text = errorDisplayText(
      FlutterErrorDetails(
        exception: StateError('x'),
        stack: StackTrace.fromString(stack),
      ),
    );

    expect(text, contains('f${errorDisplayFrames - 1} '));
    expect(text, isNot(contains('f$errorDisplayFrames ')));
  });

  testWidgets('builds with nothing above it', (tester) async {
    await tester.pumpWidget(ReleaseErrorBox(details: details()));

    expect(find.textContaining('FormatException'), findsOneWidget);
    expect(find.textContaining(secret), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('a release build installs the box, a debug build does not', () {
    final original = ErrorWidget.builder;
    addTearDown(() => ErrorWidget.builder = original);

    installErrorDisplay(debug: true);
    expect(ErrorWidget.builder, same(original));

    installErrorDisplay(debug: false);
    expect(ErrorWidget.builder(details()), isA<ReleaseErrorBox>());
  });
}
