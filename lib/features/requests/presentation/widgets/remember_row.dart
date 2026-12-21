import 'package:flutter/material.dart';

import '../../../../../theme/tokens.dart';
import '../../../permissions/domain/approval_timeframe.dart';

class TimeframeRow extends StatelessWidget {
  const TimeframeRow({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final ApprovalTimeframe value;
  final ValueChanged<ApprovalTimeframe> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: DiogelSpacing.space3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Remember this decision',
            style: Theme.of(context).textTheme.labelMedium?.copyWith(
              color: DiogelColors.textSecondary,
            ),
          ),
          const SizedBox(height: DiogelSpacing.space2),
          // No icons and no tick: with them, "Just once" wraps on an iPhone
          // (#192). The selected option shows by its fill, and a label that
          // still doesn't fit, at a large text size, shrinks to one line.
          SegmentedButton<ApprovalTimeframe>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(
                value: ApprovalTimeframe.justOnce,
                label: _OneLine('Just once'),
              ),
              ButtonSegment(
                value: ApprovalTimeframe.eightHours,
                label: _OneLine('8 hours'),
              ),
              ButtonSegment(
                value: ApprovalTimeframe.always,
                label: _OneLine('Always'),
              ),
            ],
            selected: {value},
            onSelectionChanged: (s) => onChanged(s.first),
            style: const ButtonStyle(
              visualDensity: VisualDensity.compact,
            ),
          ),
          const SizedBox(height: DiogelSpacing.space1),
          Text(
            _hintFor(value),
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: DiogelColors.textTertiary,
            ),
          ),
        ],
      ),
    );
  }

  static String _hintFor(ApprovalTimeframe timeframe) => switch (timeframe) {
    ApprovalTimeframe.justOnce =>
      'This decision applies to this single request only.',
    ApprovalTimeframe.eightHours =>
      'Requests from this app will be auto-approved for 8 hours.',
    ApprovalTimeframe.always =>
      'All future requests from this app will be auto-approved.',
  };
}

/// A segment label kept to one line, shrunk to fit if it must (#192).
class _OneLine extends StatelessWidget {
  const _OneLine(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Text(text, maxLines: 1, softWrap: false),
    );
  }
}
