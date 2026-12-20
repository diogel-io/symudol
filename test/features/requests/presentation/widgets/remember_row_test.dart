import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:symudol/features/permissions/domain/approval_timeframe.dart';
import 'package:symudol/features/requests/presentation/widgets/remember_row.dart';

/// The remember row fits an iPhone at the default text size (#192).
void main() {
  for (final width in [320.0, 375.0]) {
    testWidgets('each option is one line at $width points wide', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      var value = ApprovalTimeframe.justOnce;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Padding(
              // The approval screen's action bar padding.
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: StatefulBuilder(
                builder: (context, setState) => TimeframeRow(
                  value: value,
                  onChanged: (v) => setState(() => value = v),
                ),
              ),
            ),
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      for (final label in ['Just once', '8 hours', 'Always']) {
        final paragraph = tester.renderObject<RenderParagraph>(
          find.text(label),
        );
        // Laid out with no width limit, the text is one line: the label
        // must be no taller than that.
        final oneLine = TextPainter(
          text: paragraph.text,
          textDirection: TextDirection.ltr,
          textScaler: paragraph.textScaler,
        )..layout();
        addTearDown(oneLine.dispose);
        expect(paragraph.size.height, oneLine.height, reason: label);
      }
      expect(
        find.descendant(
          of: find.byType(TimeframeRow),
          matching: find.byType(Icon),
        ),
        findsNothing,
      );

      await tester.tap(find.text('Always'));
      await tester.pump();
      expect(value, ApprovalTimeframe.always);
      expect(
        find.text('All future requests from this app will be auto-approved.'),
        findsOneWidget,
      );
    });
  }
}
