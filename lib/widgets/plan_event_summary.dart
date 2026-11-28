import 'package:flutter/material.dart';

import '../models/plan_events.dart';
import '../models/plan_models.dart';
import '../models/plan_parameters.dart';
import '../models/plan_timeline.dart';
import '../utils/formatting.dart';

/// The summary of the events that happen in the plan year [age]: the parameter
/// changes the plan records for it, against the years before it, and the
/// transitions and withdrawals the parameters trigger such as retirement or a
/// Roth IRA conversion.
///
/// Shown below the Save and Load buttons of the plan sidebar, for the age row
/// the sidebar is showing.
class PlanEventSummary extends StatelessWidget {
  final PlanParametersMap parametersMap;
  final PlanTimeline timeline;
  final int age;

  /// The plan totals of the selected year, from which the withdrawals it makes
  /// are read.
  final PlanTotals? yearTotals;

  const PlanEventSummary({super.key, required this.parametersMap, required this.timeline, required this.age, this.yearTotals});

  @override
  Widget build(BuildContext context) {
    final yearTotals = this.yearTotals;
    final events = <PlanEvent>[...PlanEvents.forAge(parametersMap: parametersMap, timeline: timeline, age: age, totals: yearTotals)];
    if (yearTotals != null) events.addAll(PlanEvents.withdrawalsFor(yearTotals));

    final eventList = events;
    final colorScheme = Theme.of(context).colorScheme;

    return Material(
      color: colorScheme.surfaceContainerLow,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(4),
        side: BorderSide(color: colorScheme.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Events',
              style: TextStyle(fontWeight: FontWeight.w600, color: colorScheme.onSurface),
            ),
            const SizedBox(height: 8),
            if (eventList.isEmpty) ...[
              Text(
                'No events.',
                style: TextStyle(fontStyle: FontStyle.italic, color: colorScheme.onSurfaceVariant),
              ),
            ] else ...[
              for (final event in eventList)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      Expanded(
                        child: Text(event.description, style: TextStyle(color: colorScheme.onSurface)),
                      ),
                      if (event.amount != null) ...[
                        const SizedBox(width: 16),
                        const Spacer(),
                        Text(
                          formatCurrency(event.amount!),
                          style: TextStyle(color: colorScheme.onSurface, fontWeight: FontWeight.bold),
                        ),
                      ],
                    ],
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
