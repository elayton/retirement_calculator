import 'plan_constants.dart';
import 'plan_models.dart';
import 'plan_parameters.dart';
import 'plan_timeline.dart';
import '../utils/formatting.dart';

/// One event that happens in a plan year: a parameter change the projection
/// responds to, such as a new budget or a Roth IRA conversion.
class PlanEvent {
  final String description;

  /// The amount the event moved, when it has one to show.
  final double? amount;

  const PlanEvent(this.description, {this.amount});
}

/// The events that happen in the plan year [age]: every parameter change the
/// plan records for it, against the years before it, and the transitions the
/// parameters trigger such as retirement or a Roth IRA conversion.
abstract final class PlanEvents {
  static List<PlanEvent> forAge({required PlanParametersMap parametersMap, required PlanTimeline timeline, required int age, PlanTotals? totals}) {
    final events = <PlanEvent>[];

    final parameters = parametersMap.parametersInEffectFor(age);
    final previous = parametersMap.parametersInEffectFor(age - 1);

    /// Records an event when [next] is not the value the plan carried into the
    /// year before it, naming the parameter and the value it changed to. A
    /// parameter set to zero or cleared to nothing moves nothing, so it records
    /// no event.
    void changed(String label, double? next, double? previous, String value) {
      if (next == null || next == 0 || next == previous) return;
      events.add(PlanEvent('$label changed to $value'));
    }

    // The expenses of retirement, each a parameter that moves with the years.
    changed('Budget', parameters.budget, previous.budget, '${formatCurrency(parameters.budget ?? 0)}/mo');
    changed('Medical Insurance', parameters.medicalInsurance, previous.medicalInsurance, '${formatCurrency(parameters.medicalInsurance ?? 0)}/mo');
    changed('Medicare', parameters.medicare, previous.medicare, '${formatCurrency(parameters.medicare ?? 0)}/mo');
    changed('Premium Tax Credits', parameters.premiumTaxCredits, previous.premiumTaxCredits, '${formatCurrency(parameters.premiumTaxCredits ?? 0)}/mo');
    changed('Inflation', parameters.inflationRate, previous.inflationRate, formatPercent(parameters.inflationRate ?? 0, digits: 2));

    // The earned income while working, and the retirement contributions and
    // conversions that come off it.
    changed('Base Salary', parameters.baseSalary, previous.baseSalary, formatCurrency(parameters.baseSalary ?? 0));
    changed('Bonus', parameters.bonusRate, previous.bonusRate, formatPercent(parameters.bonusRate ?? 0, digits: 2));
    changed(
      'Employee 401(k) Contribution',
      parameters.employee401kContributionRate,
      previous.employee401kContributionRate,
      formatPercent(parameters.employee401kContributionRate ?? 0),
    );
    changed(
      'Employer 401(k) Contribution',
      parameters.employer401kContributionRate,
      previous.employer401kContributionRate,
      formatPercent(parameters.employer401kContributionRate ?? 0),
    );
    changed('Cash Contribution', parameters.cashContribution, previous.cashContribution, formatCurrency(parameters.cashContribution ?? 0));
    changed('Brokerage Contribution', parameters.brokerageContribution, previous.brokerageContribution, formatCurrency(parameters.brokerageContribution ?? 0));
    changed(
      'Traditional IRA Contribution',
      parameters.traditionalIraContribution,
      previous.traditionalIraContribution,
      formatCurrency(parameters.traditionalIraContribution ?? 0),
    );
    changed('Roth IRA Contribution', parameters.rothIraContribution, previous.rothIraContribution, formatCurrency(parameters.rothIraContribution ?? 0));
    changed('HSA Contribution', parameters.hsaContribution, previous.hsaContribution, formatCurrency(parameters.hsaContribution ?? 0));
    changed('Roth IRA Conversion', parameters.rothIraConversion, previous.rothIraConversion, formatCurrency(parameters.rothIraConversion ?? 0));

    // The investment growth assumed each year, and the threshold the HSA stops
    // investing above.
    changed('Cash Growth', parameters.cashGrowthRate, previous.cashGrowthRate, formatPercent(parameters.cashGrowthRate ?? 0, digits: 2));
    changed('Brokerage Growth', parameters.brokerageGrowthRate, previous.brokerageGrowthRate, formatPercent(parameters.brokerageGrowthRate ?? 0, digits: 2));
    changed('401(k) Growth', parameters.fourOhOneKGrowthRate, previous.fourOhOneKGrowthRate, formatPercent(parameters.fourOhOneKGrowthRate ?? 0, digits: 2));
    changed(
      'Traditional IRA Growth',
      parameters.traditionalIraGrowthRate,
      previous.traditionalIraGrowthRate,
      formatPercent(parameters.traditionalIraGrowthRate ?? 0, digits: 2),
    );
    changed('Roth IRA Growth', parameters.rothIraGrowthRate, previous.rothIraGrowthRate, formatPercent(parameters.rothIraGrowthRate ?? 0, digits: 2));
    changed(
      'HSA Investment Threshold',
      parameters.hsaInvestmentThreshold,
      previous.hsaInvestmentThreshold,
      formatCurrency(parameters.hsaInvestmentThreshold ?? 0),
    );
    changed('HSA Growth', parameters.hsaGrowthRate, previous.hsaGrowthRate, formatPercent(parameters.hsaGrowthRate ?? 0, digits: 2));

    // The household the premium tax credit is measured against.
    final familyMembers = parameters.familyMembers;
    if (familyMembers != null && familyMembers > 0 && familyMembers != previous.familyMembers) {
      events.add(PlanEvent('Family Members changed to $familyMembers'));
    }

    // The transitions the parameters trigger in their own year: retirement,
    // the Social Security and Medicare benefits, and the required minimum
    // distribution and Roth IRA conversion they set in motion.
    if (age == timeline.retirementAge + 1) events.add(const PlanEvent('Retirement began'));
    // The Social Security earnings the parameters set in motion, for the years
    // the benefits are in effect.
    if (age > timeline.primarySocialSecurityAge) {
      events.add(PlanEvent('Social Security Income', amount: (PlanConstants.socialSecurityBenefitByAge[timeline.primarySocialSecurityAge] ?? 0) * 12));
    }
    if (age > timeline.secondarySocialSecurityAge) {
      events.add(
        PlanEvent('Secondary Social Security Income', amount: ((PlanConstants.socialSecurityBenefitByAge[timeline.secondarySocialSecurityAge] ?? 0) / 2) * 12),
      );
    }
    if (age == PlanConstants.medicareStartAge + 1) events.add(const PlanEvent('Medicare began'));
    final rmdFactor = PlanConstants.rmdFactorFor(age);
    if (rmdFactor != null) {
      final traditionalIraBalance = totals?.balances[PlanColumn.traditionalIra]?.total ?? 0;
      events.add(PlanEvent('Required Minimum Distribution', amount: traditionalIraBalance / rmdFactor));
    }
    if ((parameters.rothIraConversion ?? 0) > 0) events.add(const PlanEvent('Roth IRA Conversion'));

    return events;
  }

  /// The withdrawals the plan makes in the year [totals]: paying expenses and
  /// taxes from the accounts, when there is nothing else to pay from. Each one
  /// names the account it came from and carries the amount it took.
  static List<PlanEvent> withdrawalsFor(PlanTotals totals) {
    final events = <PlanEvent>[];

    for (final entry in totals.balances.entries) {
      final source = switch (entry.key) {
        PlanColumn.cash => 'Cash',
        PlanColumn.brokerage => 'Brokerage',
        PlanColumn.fourOhOneK => '401(k)',
        PlanColumn.traditionalIra => 'Traditional IRA',
        PlanColumn.rothIra => 'Roth IRA',
        PlanColumn.hsa => 'HSA',
        _ => null,
      };
      if (source == null) continue;

      for (final (description, amount) in entry.value.adjustments) {
        // Paying expenses or taxes out of an account is a withdrawal, and the
        // adjustment records the amount taken.
        if (description == 'Pay Expenses') {
          final event = PlanEvent('Withdrawal from $source to Pay Expenses', amount: amount.abs());
          if (events.every((existing) => existing.description != event.description)) events.add(event);
        }
        if (description == 'Pay Taxes') {
          final event = PlanEvent('Withdrawal from $source to Pay Taxes', amount: amount.abs());
          if (events.every((existing) => existing.description != event.description)) events.add(event);
        }
      }
    }

    return events;
  }
}
