import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// How many stack frames the release error box shows.
const int errorDisplayFrames = 12;

/// In a profile or release build, replaces Flutter's error box, which is a
/// plain light-grey area, with one that says what failed (#56). A tester
/// can then send a screenshot instead of describing a blank screen.
///
/// Shows the error's type and its stack frames, never its message, as for
/// logs (SR-21): a message can quote what failed to parse or decrypt, and a
/// stack trace holds only code locations. Debug builds keep Flutter's own
/// red box.
void installErrorDisplay({bool debug = kDebugMode}) {
  if (debug) return;
  ErrorWidget.builder = (details) => ReleaseErrorBox(details: details);
}

/// The text the release error box shows for [details].
@visibleForTesting
String errorDisplayText(FlutterErrorDetails details) {
  final frames = (details.stack?.toString() ?? '')
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .take(errorDisplayFrames);
  return [
    'Symudol hit an error (${details.exception.runtimeType}).',
    'Please take a screenshot of this screen for the developers.',
    '',
    if (details.library != null) 'In ${details.library}',
    ...frames,
  ].join('\n');
}

/// Dark, so it can't be mistaken for a blank page. Builds without a
/// MaterialApp above it: an error can happen anywhere in the tree.
class ReleaseErrorBox extends StatelessWidget {
  const ReleaseErrorBox({super.key, required this.details});

  final FlutterErrorDetails details;

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: ColoredBox(
        color: const Color(0xFF5A1010),
        child: ClipRect(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 48, 16, 16),
            child: Align(
              alignment: Alignment.topLeft,
              child: Text(
                errorDisplayText(details),
                style: const TextStyle(
                  color: Color(0xFFFFFFFF),
                  fontSize: 12,
                  height: 1.3,
                  fontFamily: 'Courier',
                  decoration: TextDecoration.none,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
