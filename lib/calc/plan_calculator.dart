import 'dart:math';

import '../models/plan_models.dart';
import '../models/plan_constants.dart';
import '../models/plan_parameters.dart';
import '../models/plan_timeline.dart';
import 'tax_calculator.dart';
import 'tax_rules.dart';

/// Calculate successive rows of projected account totals by age.
class PlanCalculator {

  final DateTime portfolioDate;
  final PlanTimeline timeline;
  final PlanParametersMap parametersMap;

  PlanTotals totals;
  late PlanTotals next;

  /// Number of iteration steps completed so far.
  int _iteration = 0;

  /// The factor the year's nominal amounts are scaled by: the inflation rate
  /// compounded over the years the projection has run.
  double _inflation = 1;

  /// What one year of inflation is worth.
  double get _inflationYear => 1 + parametersMap.getInflationRate() / 100;

  /// The total tax paid from accounts this year, used to work out what remains
  /// unpaid after a taxable withdrawal.
  double _taxPaidThisYear = 0;

  /// The income this year's withdrawals and conversions added to the taxable
  /// income before the tax was worked out: the remainder of a required minimum
  /// distribution that was not spent, and a Roth IRA conversion. The tax on it is
  /// settled by those proceeds, so the accounts the tax is paid from owe only
  /// the tax beyond it.
  double _withdrawalProceedsIncome = 0;

  /// The capital gains this year's withdrawals added to the taxable gains
  /// before the tax was worked out, and so the tax on them is settled by those
  /// proceeds.
  double _withdrawalProceedsGains = 0;

  /// The tax this year's withdrawal proceeds have already settled, worked out
  /// as the tax on the income they added over the income without it.
  double _withdrawalProceedsTax = 0;

  /// The initial value of the average cost basis for the positions in
  /// brokerage accounts.  This is adjusted as we withdraw funds.
  double _brokerageCostBasis = PlanConstants.brokerageAverageCostBasis;

  /// The tax rules of the current year, retained so a taxable withdrawal can
  /// recompute the tax without re-recording it.
  TaxRules _taxRules = TaxRules.indexed(1);

  /// Begin a projection from [totals], copied into the shape the per-year steps
  /// read and add to.
  PlanCalculator({
    required this.portfolioDate,
    required this.timeline,
    required this.parametersMap,
    required this.totals,
  });

  /// [rate] percent of [amount].
  double _percentageOf(double amount, double rate) => amount * rate / 100;

  /// Scale [amount] to the share of the export year still to come, so a
  /// portfolio exported in June does not project a whole year at once.
  double _prorate(double amount) {
    if (_iteration > 0) return amount;

    final date = portfolioDate;

    final startOfYear = DateTime.utc(date.year);
    final dayOfYear = DateTime.utc(date.year, date.month, date.day).difference(startOfYear).inDays;
    final endOfYear = DateTime.utc(date.year, 12, 31);
    final daysLeftInYear = endOfYear.difference(startOfYear).inDays - dayOfYear;

    return amount * daysLeftInYear / 365;
  }

  /// [monthly] as an annual figure.
  double _monthlyToAnnual(double monthly) => monthly * 12;

  /// Strictly after the retirement age, so the year that reaches it still
  /// counts as working.
  bool _isAfterRetirementAge() => parametersMap.age > timeline.retirementAge;

  bool _isAfterIraWithdrawalAge() => parametersMap.age > PlanConstants.iraWithdrawalAge;

  /// Whether Medicare has taken over from private health insurance.
  bool _isAfterMedicareAge() => parametersMap.age > PlanConstants.medicareStartAge;

  /// Whether the MAGI is worth working out this year: the years after
  /// retirement, up to and including the year Medicare takes over.
  ///
  /// The MAGI is the figure the premium tax credit turns on, so it is only of
  /// interest once the salary has stopped and private insurance is still being
  /// bought, and in the year Medicare takes over.
  bool _isMagiYear() => _isAfterRetirementAge() && !_isAfterMedicareAge();

  /// Whether primary Social Security has started.
  bool _isAfterPrimarySocialSecurityAge() => parametersMap.age > timeline.primarySocialSecurityAge;

  /// Whether secondary Social Security has started.
  bool _isAfterSecondarySocialSecurityAge() => parametersMap.age > timeline.secondarySocialSecurityAge;

  /// Money going out over the year, and only once retired: the budget plus
  /// whichever health insurance applies, less any premium tax credits, plus
  /// the bill for last year's taxes.
  void _setExpenses() {
    if (_isAfterRetirementAge()) {
      final budget = _monthlyToAnnual(parametersMap.getBudget()) * _inflation;
      next.add(PlanColumn.expenses, "Budget", budget);

      if (_isAfterMedicareAge()) {
        final medicare = _monthlyToAnnual(parametersMap.getMedicare()) * _inflation;
        next.add(PlanColumn.expenses, "Medicare", medicare);

      } else {
        final medicalInsurance = _monthlyToAnnual(parametersMap.getMedicalInsurance()) * _inflation;
        next.add(PlanColumn.expenses, "Medical Insurance", medicalInsurance);

        final premiumTaxCredits = _monthlyToAnnual(parametersMap.getPremiumTaxCredits()) * _inflation;
        next.sub(PlanColumn.expenses, "Premium Tax Credits", premiumTaxCredits);

        // The credits received this year are the ones that have to be paid
        // back if the year's income turns out to be too high.
        next.premiumTaxCredits = premiumTaxCredits;
      }

      // The premium tax credits received last year have to be paid back when
      // last year's income passed above four times the poverty level. The bill
      // comes with last year's taxes, and is worth a year's inflation by the
      // time it is paid.
      final repayment = totals.premiumTaxCreditRepayment * _inflationYear;
      if (repayment > 0) {
        next.add(PlanColumn.expenses, "Premium Tax Credit Repayment", repayment);
      }
    }

    next.unpaidExpenses = next.totalOf(PlanColumn.expenses);
  }

  /// Salary and bonus while working.
  void _earnSalary() {
    if (!_isAfterRetirementAge()) {
      final salary = parametersMap.getBaseSalary() * _inflation;
      next.add(PlanColumn.income, "Salary", salary);
      next.salary += salary;
      next.ordinaryIncome += salary;

      final bonus = _percentageOf(salary, parametersMap.getBonusRate());
      next.add(PlanColumn.income, "Bonus", bonus);
      next.salary += bonus;
      next.ordinaryIncome += bonus;
    }
  }

  void _receiveSocialSecurity() {
    if (_isAfterPrimarySocialSecurityAge()) {
      final benefit = _monthlyToAnnual(PlanConstants.socialSecurityBenefitByAge[timeline.primarySocialSecurityAge] ?? 0) * _inflation;
      next.add(PlanColumn.income, "Primary Social Security", benefit);
      next.socialSecurity += benefit;
    }

    if (_isAfterSecondarySocialSecurityAge()) {
      final benefit = _monthlyToAnnual((PlanConstants.socialSecurityBenefitByAge[timeline.secondarySocialSecurityAge] ?? 0) / 2) * _inflation;
      next.add(PlanColumn.income, "Secondary Social Security", benefit);
      next.socialSecurity += benefit;
    }

    // Immediately pay expenses from Social Security.
    if (next.unpaidExpenses > 0) {
      final socialSecurityUsed = min(next.socialSecurity, next.unpaidExpenses);
      if (socialSecurityUsed > 0) {
        next.note(PlanColumn.expenses, "Paid from Social Security", socialSecurityUsed);
        next.unpaidExpenses -= socialSecurityUsed;
      }
    }
  }

  void _contributeTo401k() {
    if (_isAfterRetirementAge()) return;

    final employeeContribution = _percentageOf(next.salary, parametersMap.getEmployee401kContributionRate());
    next.add(PlanColumn.fourOhOneK, "Employee 401(k) Contribution", employeeContribution);

    // The contribution is pre-tax, so it comes out of the income.
    next.agiDeductions += employeeContribution;

    final employerContribution = _percentageOf(next.salary, parametersMap.getEmployer401kContributionRate());
    next.add(PlanColumn.fourOhOneK, "Employer 401(k) Contribution", employerContribution);
  }

  /// Contribute to cash.
  void _contributeToCash() {
    final contribution = parametersMap.getCashContribution() * _inflation;

    if (contribution > 0) {
      next.add(PlanColumn.cash, "Cash Contribution", contribution);
    }
  }

  /// Contribute to a brokerage account.
  void _contributeToBrokerage() {
    final contribution = parametersMap.getBrokerageContribution() * _inflation;

    if (contribution > 0) {
      next.add(PlanColumn.brokerage, "Brokerage Contribution", contribution);
    }
  }

  /// Contribute to a traditional IRA.
  void _contributeToTraditionalIra() {
    final contribution = min(parametersMap.getTraditionalIraContribution(), PlanConstants.iraContributionLimit) * _inflation;

    if (contribution > 0) {
      // The contribution is pre-tax, so it doesn't count against AGI.
      next.agiDeductions += contribution;

      next.add(PlanColumn.traditionalIra, "Traditional IRA Contribution", contribution);
    }
  }

  /// Contribute to a Roth IRA.
  void _contributeToRothIra() {
    final contribution = min(parametersMap.getRothIraContribution(), PlanConstants.iraContributionLimit) * _inflation;

    if (contribution > 0) {
      next.add(PlanColumn.rothIra, "Roth IRA Contribution", contribution);
    }
  }

  void _contributeToHsa() {
    if (_isAfterRetirementAge()) return;

    final hsaContribution = min(parametersMap.getHsaContribution(), PlanConstants.hsaContributionLimit) * _inflation;

    if (hsaContribution > 0) {
      next.add(PlanColumn.hsa, "HSA Contribution", hsaContribution);
    }

    // The contribution is deductible, so it doesn't count against AGI.
    next.agiDeductions += hsaContribution;

    if (PlanConstants.employerHsaContribution > 0) {
      next.add(PlanColumn.hsa, "Employer HSA Contribution", PlanConstants.employerHsaContribution);
    }
  }

  /// Transfer the 401(k) to a traditional IRA immediately after retirement.
  void _transferFourOhOneKToTraditionalIra() {
    if (!_isAfterRetirementAge()) return;

    final transferAmount = next.totalOf(PlanColumn.fourOhOneK);
    if (transferAmount <= 0) return;

    next.sub(PlanColumn.fourOhOneK, "Transfer to Traditional IRA", transferAmount);
    next.add(PlanColumn.traditionalIra, "Transfer from 401(k)", transferAmount);
  }

  /// Convert from a tratitional IRA to a Roth IRA.
  void _doRothConversion() {
    final conversionAmount = min(parametersMap.getRothIraConversion(), next.totalOf(PlanColumn.traditionalIra));
    if (conversionAmount <= 0) return;

    next.sub(PlanColumn.traditionalIra, "Convert to Roth IRA", conversionAmount);
    next.traditionalIraWithdrawals += conversionAmount;

    // Convert to Roth IRA.
    next.add(PlanColumn.rothIra, "Convert from Traditional IRA", conversionAmount);

    // Traditional IRA withdrawals for Roth conversions are taxable as ordinary income.
    next.add(PlanColumn.income, "Convert to Roth IRA from Traditional IRA", conversionAmount);
    next.ordinaryIncome += conversionAmount;

    // The conversion is withdrawal proceeds: the income it added is settled by
    // the conversion, so the sources owe only the tax beyond it.
    _withdrawalProceedsIncome += conversionAmount;
  }

  /// Withdraw the required minimum distribution from the traditional IRA once
  /// the RMD age arrives, and so tax it: the withdrawal is taxable income, as
  /// ordinary income, like any other the traditional IRA gives up. The 401(k)
  /// has by retirement been transferred into the traditional IRA, so the old
  /// age at which the rule bites is the traditional IRA that gets drawn down.
  ///
  /// The distribution is the account balance divided by the life expectancy
  /// factor the Uniform Lifetime Table publishes for the owner's age, which is
  /// only worked out for the ages the table covers. It pays any unpaid
  /// expenses of the year, and the tax on it is settled from the same proceeds
  /// once the year's tax is worked out.
  void _takeRmds() {
    final distributionFactor = PlanConstants.rmdFactorFor(parametersMap.age);
    if (distributionFactor == null || distributionFactor == 0) return;

    final balance = next.totalOf(PlanColumn.traditionalIra);
    final rmdAmount = balance / distributionFactor;
    if (rmdAmount <= 0) return;

    // The withdrawal comes out of the traditional IRA, and with it the income
    // the year is taxed on.
    next.sub(PlanColumn.traditionalIra, "Required Minimum Distribution", rmdAmount);
    next.add(PlanColumn.income, "Required Minimum Distribution", rmdAmount);
    next.traditionalIraWithdrawals += rmdAmount;
    next.ordinaryIncome += rmdAmount;

    // The required minimum distribution pays any unpaid expenses of the year,
    // and the tax on the withdrawal is settled from the same proceeds once the
    // year's tax has been worked out; what is left of it goes to the tax, and
    // the configured sources pay any remainder.
    final rmdForExpenses = next.unpaidExpenses > 0 ? min(rmdAmount, next.unpaidExpenses) : 0.0;
    if (rmdForExpenses > 0) {
      next.note(PlanColumn.expenses, "Paid from RMDs", rmdForExpenses);
      next.unpaidExpenses -= rmdForExpenses;
    }

    // Whatever the withdrawal did not go to expenses is taxable income, and
    // so is settled by the proceeds the withdrawal provided.
    _withdrawalProceedsIncome += rmdAmount - rmdForExpenses;
  }

  /// Withdraw from the cash balance to pay unpaid expenses.
  void _payExpensesFromCash() {
    if (!_isAfterRetirementAge()) return;
    if (next.unpaidExpenses <= 0) return;

    final withdrawalAmount = min(next.unpaidExpenses, next.totalOf(PlanColumn.cash));
    if (withdrawalAmount <= 0) return;

    // Pay expenses.  Cash is already taxes, so no need to add to income.
    next.sub(PlanColumn.cash, "Pay Expenses", withdrawalAmount);
    next.note(PlanColumn.expenses, "Paid from Cash", withdrawalAmount);
    next.unpaidExpenses -= withdrawalAmount;
  }

  /// Withdraw from the health savings account to pay unpaid expenses.
  ///
  /// A withdrawal from the HSA for medical expenses is tax free, so it is not
  /// income, and the rest of the balance is left for medical use.
  void _payExpensesFromHsa() {
    if (!_isAfterRetirementAge()) return;
    if (next.unpaidExpenses <= 0) return;

    final withdrawalAmount = min(next.unpaidExpenses, next.totalOf(PlanColumn.hsa));
    if (withdrawalAmount <= 0) return;

    next.sub(PlanColumn.hsa, "Pay Expenses", withdrawalAmount);
    next.note(PlanColumn.expenses, "Paid from HSA", withdrawalAmount);
    next.unpaidExpenses -= withdrawalAmount;
  }

  /// Withdraw from the brokerage account to pay unpaid expenses.
  void _payExpensesFromBrokerage() {
    if (!_isAfterRetirementAge()) return;
    if (next.unpaidExpenses <= 0) return;

    final withdrawalAmount = min(next.unpaidExpenses, next.totalOf(PlanColumn.brokerage));
    if (withdrawalAmount <= 0) return;

    next.brokerageWithdrawals += withdrawalAmount;

    // Pay expenses.
    next.add(PlanColumn.income, "Withdrawal from Brokerage (for expenses)", withdrawalAmount);
    next.sub(PlanColumn.brokerage, "Pay Expenses", withdrawalAmount);
    next.note(PlanColumn.expenses, "Paid from Brokerage", withdrawalAmount);
    next.unpaidExpenses -= withdrawalAmount;

    // Brokerage withdrawals are taxable as capital gains, adjusted for the
    // average cost basis of the funds: only the part above the cost basis
    // counts as a gain.
    final totalBrokerage = next.totalOf(PlanColumn.brokerage) + withdrawalAmount;
    final costBasisPortion = totalBrokerage > 0
        ? _brokerageCostBasis * withdrawalAmount / totalBrokerage
        : 0.0;

    // A withdrawal cannot produce a negative gain: at most the whole
    // withdrawal is return of capital, so the gain is floored at zero.
    final capitalGain = max(0.0, withdrawalAmount - costBasisPortion);

    // The cost basis leaves the account alongside the cash.
    _brokerageCostBasis = max(0.0, _brokerageCostBasis - costBasisPortion);

    next.capitalGains += capitalGain;

    // The gain the withdrawal produced is taxable, and so is settled by the
    // proceeds the withdrawal provided.
    _withdrawalProceedsGains += capitalGain;
  }

  /// Withdraw from the traditional IRA account to pay unpaid expenses.
  void _payExpensesFromTraditionalIra() {
    if (!_isAfterRetirementAge()) return;
    if (!_isAfterIraWithdrawalAge()) return;
    if (next.unpaidExpenses <= 0) return;

    final withdrawalAmount = min(next.unpaidExpenses, next.totalOf(PlanColumn.traditionalIra));
    if (withdrawalAmount <= 0) return;

    next.traditionalIraWithdrawals += withdrawalAmount;

    // Pay expenses.
    next.add(PlanColumn.income, "Withdrawal from Traditional IRA (for expenses)", withdrawalAmount);
    next.sub(PlanColumn.traditionalIra, "Pay Expenses", withdrawalAmount);
    next.note(PlanColumn.expenses, "Paid from Traditional IRA", withdrawalAmount);
    next.unpaidExpenses -= withdrawalAmount;

    // The withdrawal is taxable as ordinary income, and the income it added is
    // settled by the proceeds the withdrawal provided.
    _withdrawalProceedsIncome += withdrawalAmount;

    // Traditional IRA withdrawals are taxable as ordinary income.
    next.ordinaryIncome += withdrawalAmount;
  }

  /// Withdraw from the Roth IRA account to pay unpaid expenses.
  void _payExpensesFromRothIra() {
    if (!_isAfterRetirementAge()) return;
    if (!_isAfterIraWithdrawalAge()) return;
    if (next.unpaidExpenses <= 0) return;

    final withdrawalAmount = min(next.unpaidExpenses, next.totalOf(PlanColumn.rothIra));
    if (withdrawalAmount <= 0) return;

    next.rothIraWithdrawals += withdrawalAmount;

    // Pay expenses.  Roth IRA withdrawals are not taxable, so no need to add to income.
    next.sub(PlanColumn.rothIra, "Pay Expenses", withdrawalAmount);
    next.note(PlanColumn.expenses, "Paid from Roth IRA", withdrawalAmount);
    next.unpaidExpenses -= withdrawalAmount;
  }

  /// Add a year of growth to the cash balance.
  void _growCash() {
    final growthRate = parametersMap.getCashGrowthRate();
    final total = next.totalOf(PlanColumn.cash);
    final growthAmount = _prorate(_percentageOf(total, growthRate));

    // A negative growth rate takes a loss, which comes out negative, and has to
    // be recorded against the balance all the same.
    if (growthAmount != 0) {
      next.add(PlanColumn.cash, "Growth", growthAmount);
    }
  }

  /// Add a year of growth to the brokerage balance.
  void _growBrokerage() {
    final growthRate = parametersMap.getBrokerageGrowthRate();
    // Withdrawals are already deducted from the balance, so growth is worked
    // out against what remains.
    final total = next.totalOf(PlanColumn.brokerage);
    final growthAmount = _prorate(_percentageOf(total, growthRate));

    // A negative growth rate takes a loss, which comes out negative, and has to
    // be recorded against the balance all the same.
    if (growthAmount != 0) {
      next.add(PlanColumn.brokerage, "Growth", growthAmount);
    }
  }

  /// Add a year of growth to the 401(k) balance.
  void _growFourOhOneK() {
    final growthRate = parametersMap.getFourOhOneKGrowthRate();
    // Withdrawals are already deducted from the balance, so growth is worked
    // out against what remains.
    final total = next.totalOf(PlanColumn.fourOhOneK);
    final growthAmount = _prorate(_percentageOf(total, growthRate));

    // A negative growth rate takes a loss, which comes out negative, and has to
    // be recorded against the balance all the same.
    if (growthAmount != 0) {
      next.add(PlanColumn.fourOhOneK, "Growth", growthAmount);
    }
  }

  /// Add a year of growth to the pre-tax traditional IRA balance.
  void _growTraditionalIra() {
    final growthRate = parametersMap.getTraditionalIraGrowthRate();
    // Withdrawals are already deducted from the balance, so growth is worked
    // out against what remains.
    final total = next.totalOf(PlanColumn.traditionalIra);
    final growthAmount = _prorate(_percentageOf(total, growthRate));
    
    // A negative growth rate takes a loss, which comes out negative, and has to
    // be recorded against the balance all the same.
    if (growthAmount != 0) {
      next.add(PlanColumn.traditionalIra, "Growth", growthAmount);
    }
  }

  /// Add a year of growth to the after-tax Roth IRA balance.
  void _growRothIra() {
    final growthRate = parametersMap.getRothIraGrowthRate();
    // Withdrawals are already deducted from the balance, so growth is worked
    // out against what remains.
    final total = next.totalOf(PlanColumn.rothIra);
    final growthAmount = _prorate(_percentageOf(total, growthRate));
    
    // A negative growth rate takes a loss, which comes out negative, and has to
    // be recorded against the balance all the same.
    if (growthAmount != 0) {
      next.add(PlanColumn.rothIra, "Growth", growthAmount);
    }
  }

  /// Add a year of growth to the invested HSA balance.
  void _growHsa() {
    final growthRate = parametersMap.getHsaGrowthRate();
    final investmentThreshold = parametersMap.getHsaInvestmentThreshold();
    final total = next.totalOf(PlanColumn.hsa) - investmentThreshold;
    final growthAmount = _prorate(_percentageOf(total, growthRate));
    
    // A negative growth rate takes a loss, which comes out negative, and has to
    // be recorded against the balance all the same.
    if (growthAmount != 0) {
      next.add(PlanColumn.hsa, "Growth", growthAmount);
    }
  }

  /// Add the taxable part of the Social Security benefits to ordinary income.
  ///
  /// The benefit is taxed in proportion to the income around it, so the
  /// taxable part can only be worked out once the year's income is settled.
  void _taxableSocialSecurity() {
    if (next.socialSecurity <= 0) return;

    final taxable = TaxCalculator.taxableSocialSecurity(
      benefit: next.socialSecurity,
      // The combined income the worksheet measures against takes in the
      // capital gains along with the ordinary income.
      otherIncome: next.ordinaryIncome + next.capitalGains,
      deductions: next.agiDeductions,
    );

    next.taxableSocialSecurity = taxable;
    next.ordinaryIncome += taxable;
  }

  /// The notes for the year's tax column: the income each part of the tax was
  /// computed from, and the headroom to the next federal band as the lines above
  /// it.
  ///
  /// The plan records these against its totals; the calculator only works out
  /// what they should say. [agi] is the adjusted gross income the tax is worked
  /// out on, and [capitalGains] the gains the year produced, both with the
  /// indexed amounts of [rules] for the year's inflation.
  List<(String description, double? amount)> _addTaxNotes(TaxRules rules, double agi, double capitalGains, ({double ordinaryTaxable, double gainsTaxable, double stackTop}) stack) {
    final notes = <(String, double?)>[];

    if (agi > 0) notes.add(("From Ordinary Income", agi));
    if (capitalGains > 0) notes.add(("From Capital Gains", capitalGains));

    void noteHeadroom(List<(double?, double)> brackets, double position, String description, String atTopDescription) {
      if (position <= 0) return;

      final headroom = _headroomToNextBand(position, brackets);
      if (headroom != null) {
        notes.add((description, headroom));
      } else if (_inTopBand(position, brackets)) {
        notes.add((atTopDescription, null));
      }
    }

    noteHeadroom(rules.ordinaryIncomeBrackets, stack.ordinaryTaxable, 'Ordinary income to next federal bracket', 'Top federal bracket already');
    noteHeadroom(
      rules.capitalGainsTaxBrackets,
      stack.gainsTaxable > 0 ? stack.stackTop : 0,
      'Income to next capital gains bracket',
      'Top capital gains bracket already',
    );

    return notes;
  }

  /// How much further [position] could go before the band above it starts, or
  /// null in the uncapped top band, which has nothing above it.
  double? _headroomToNextBand(double position, List<(double?, double)> brackets) {
    if (position <= 0) return null;

    for (final (upperBound, _) in brackets) {
      if (upperBound == null) return null;
      if (position < upperBound) return upperBound - position;
    }

    return null;
  }

  /// Whether [position] has reached the uncapped top band, where there is no
  /// further headroom to report.
  bool _inTopBand(double position, List<(double?, double)> brackets) {
    if (position <= 0) return false;

    var lower = 0.0;
    for (final (upperBound, _) in brackets) {
      if (upperBound == null) return position >= lower;
      lower = upperBound;
    }

    return false;
  }

  /// Record the tax owed on this year's income, and the notes that explain
  /// the income each part of it was worked out from. See [TaxCalculator].
  void _calculateTax() {
    _taxRules = TaxRules.indexed(_inflation);

    // The income the tax is computed on is the adjusted gross income: the
    // ordinary income less the deductions the plan counts it gross of.
    final agi = next.ordinaryIncome - next.agiDeductions;
    final stack = TaxCalculator.stack(_taxRules, agi, next.capitalGains);
    final federalTax = TaxCalculator.federal(_taxRules, agi, next.capitalGains, stack);
    final stateTax = TaxCalculator.state(_taxRules, agi, next.capitalGains);

    next.tax = federalTax.tax + stateTax;
    next.taxBracket = federalTax.topRate;

    // The withdrawal proceeds this year have already added income that the tax
    // is worked out on, so the tax on that income is settled by the proceeds
    // and only the rest is owed from the accounts.
    final withoutProceedsAgi = agi - _withdrawalProceedsIncome;
    final withoutProceedsGains = next.capitalGains - _withdrawalProceedsGains;
    final withoutProceedsStack = TaxCalculator.stack(_taxRules, withoutProceedsAgi, withoutProceedsGains);
    final withoutProceedsFederalTax = TaxCalculator.federal(_taxRules, withoutProceedsAgi, withoutProceedsGains, withoutProceedsStack);
    final withoutProceedsStateTax = TaxCalculator.state(_taxRules, withoutProceedsAgi, withoutProceedsGains);
    _withdrawalProceedsTax = (federalTax.tax + stateTax) - (withoutProceedsFederalTax.tax + withoutProceedsStateTax);

    next.unpaidTaxes = _clampToZero(max(0.0, next.tax - _withdrawalProceedsTax - _taxPaidThisYear));

    if (federalTax.tax > 0) next.add(PlanColumn.tax, "Federal Tax", federalTax.tax);
    if (stateTax > 0) next.add(PlanColumn.tax, "Utah Tax", stateTax);

    for (final (description, amount) in _addTaxNotes(_taxRules, agi, next.capitalGains, stack)) {
      next.note(PlanColumn.tax, description, amount);
    }

    if (!_isAfterRetirementAge()) {
      // Tax before retirement is paid from salary.
      next.unpaidTaxes = 0;
    }

    // Show the year's tax as a note on expenses, without adding it to them.
    if (next.tax > 0) {
      next.note(PlanColumn.expenses, "Taxes", next.tax);
    }
  }

  /// Clamp a near-zero amount to zero.
  double _clampToZero(double amount) {
    return (amount < 1e-9 ? 0 : amount);
  }

  /// The tax this year's withdrawal proceeds have settled: the tax on the
  /// income they added over the income without it, which the proceeds themselves
  /// pay, so the accounts the tax is owed from only owe the rest.
  ///
  /// The year's tax is [next.tax], and the income it was worked out on without
  /// the proceeds is the ordinary income less the withdrawals and conversions
  /// that were their own settlement; the difference is the tax those proceeds
  /// have already paid, and the unpaid tax is what is left of the year's tax,
  /// less what has been paid from the accounts.
  void _settleUnpaidTaxes() {
    final withoutProceedsAgi = (next.ordinaryIncome - next.agiDeductions) - _withdrawalProceedsIncome;
    final withoutProceedsGains = next.capitalGains - _withdrawalProceedsGains;
    final withoutProceedsStack = TaxCalculator.stack(_taxRules, withoutProceedsAgi, withoutProceedsGains);
    final withoutProceedsFederal = TaxCalculator.federal(_taxRules, withoutProceedsAgi, withoutProceedsGains, withoutProceedsStack);
    final withoutProceedsState = TaxCalculator.state(_taxRules, withoutProceedsAgi, withoutProceedsGains);
    _withdrawalProceedsTax = next.tax - (withoutProceedsFederal.tax + withoutProceedsState);
    next.unpaidTaxes = _clampToZero(max(0.0, next.tax - _withdrawalProceedsTax - _taxPaidThisYear));
  }

  /// Withdraw this year's tax from the cash balance when that option is set.
  void _payTaxesFromCash() {
    final payTaxesFrom = parametersMap.getPayTaxesFrom() ?? const [];
    if (!payTaxesFrom.contains(PaymentSource.cash)) return;
    if (!_isAfterRetirementAge()) return;
    if (next.unpaidTaxes <= 0) return;

    final balance = next.totalOf(PlanColumn.cash);
    if (balance <= 0) return;

    final withdrawalAmount = min(next.unpaidTaxes, balance);
    if (withdrawalAmount <= 0) return;

    next.sub(PlanColumn.cash, "Pay Taxes", withdrawalAmount);
    _taxPaidThisYear += withdrawalAmount;
    // Withdrawing to pay the year's tax is paying an expense of the year, so
    // the obligation it releases sits against the year's expenses.
    next.unpaidExpenses = _clampToZero(next.unpaidExpenses - withdrawalAmount);
    // Withdrawals from cash are not taxable, so no need to add to income.
    _settleUnpaidTaxes();
  }

  /// Withdraw this year's tax from the brokerage account when that option is set.
  ///
  /// A brokerage withdrawal is itself taxable, so the amount taken out has to
  /// cover the tax on the withdrawal as well as the tax owed.
  void _payTaxesFromBrokerage() {
    final payTaxesFrom = parametersMap.getPayTaxesFrom() ?? const [];
    if (!payTaxesFrom.contains(PaymentSource.brokerage)) return;
    if (!_isAfterRetirementAge()) return;
    if (next.unpaidTaxes <= 0) return;

    final balance = next.totalOf(PlanColumn.brokerage);
    if (balance <= 0) return;

    final costBasisRatio = balance > 0 ? _brokerageCostBasis / balance : 0.0;
    final gainRatio = (1 - costBasisRatio).clamp(0.0, 1.0);

    // An approximate marginal rate on the gain portion of the withdrawal: the
    // federal capital gains rate plus the state rate.
    final netFactor = 1 - gainRatio * (PlanConstants.federalCapitalGainsRate + PlanConstants.stateRate) / 100;
    if (netFactor <= 0) return;

    var withdrawalAmount = next.unpaidTaxes / netFactor;
    if (withdrawalAmount > balance) withdrawalAmount = balance;
    if (withdrawalAmount <= 0) return;

    next.brokerageWithdrawals += withdrawalAmount;

    final totalBrokerage = next.totalOf(PlanColumn.brokerage) + withdrawalAmount;
    final costBasisPortion = totalBrokerage > 0
        ? _brokerageCostBasis * withdrawalAmount / totalBrokerage
        : 0.0;
    _brokerageCostBasis = max(0.0, _brokerageCostBasis - costBasisPortion);
    final capitalGain = max(0.0, withdrawalAmount - costBasisPortion);

    next.sub(PlanColumn.brokerage, "Pay Taxes", withdrawalAmount);
    next.add(PlanColumn.income, "Withdrawal from Brokerage (for taxes)", withdrawalAmount);
    next.capitalGains += capitalGain;

    // The gain the withdrawal produced is taxable, and so is settled by the
    // proceeds the withdrawal provided.
    _withdrawalProceedsGains += capitalGain;

    // The withdrawal settles the tax owed, and the gain it produced is settled
    // by the proceeds it provided.
    _taxPaidThisYear += next.unpaidTaxes;

    // The withdrawal is taxable, so recompute the tax and what remains unpaid.
    final brokerageAgi = next.ordinaryIncome - next.agiDeductions;
    final brokerageStack = TaxCalculator.stack(_taxRules, brokerageAgi, next.capitalGains);
    final brokerageFederal = TaxCalculator.federal(_taxRules, brokerageAgi, next.capitalGains, brokerageStack);
    final brokerageState = TaxCalculator.state(_taxRules, brokerageAgi, next.capitalGains);
    next.tax = brokerageFederal.tax + brokerageState;
    next.taxBracket = brokerageFederal.topRate;

    // The withdrawal settles the tax owed, releasing it from the year's
    // expenses.
    next.unpaidExpenses = _clampToZero(next.unpaidExpenses - next.unpaidTaxes);

    _settleUnpaidTaxes();
  }

  /// Withdraw this year's tax from the traditional IRA when that option is set.
  ///
  /// A traditional IRA withdrawal is taxed as ordinary income, so the amount
  /// taken out has to cover the tax on the withdrawal as well.
  void _payTaxesFromTraditionalIra() {
    final payTaxesFrom = parametersMap.getPayTaxesFrom() ?? const [];
    if (!payTaxesFrom.contains(PaymentSource.traditionalIra)) return;
    if (!_isAfterRetirementAge()) return;
    if (!_isAfterIraWithdrawalAge()) return;
    if (next.unpaidTaxes <= 0) return;

    final balance = next.totalOf(PlanColumn.traditionalIra);
    if (balance <= 0) return;

    // The withdrawal is taxed as ordinary income, so the amount taken out has
    // to cover the tax on the withdrawal as well; the year's top marginal
    // federal rate just worked out covers it, along with the state rate.
    final marginalFederalRate = next.taxBracket;
    final netFactor = 1 - (marginalFederalRate + PlanConstants.stateRate) / 100;
    if (netFactor <= 0) return;

    // The tax still owed is what the withdrawal has to settle: the gross amount
    // it takes out covers the tax on the withdrawal as well as the tax owed.
    final taxOwed = next.unpaidTaxes;
    var withdrawalAmount = taxOwed / netFactor;
    if (withdrawalAmount > balance) withdrawalAmount = balance;
    if (withdrawalAmount <= 0) return;

    next.traditionalIraWithdrawals += withdrawalAmount;

    next.sub(PlanColumn.traditionalIra, "Pay Taxes", withdrawalAmount);
    next.add(PlanColumn.income, "Withdrawal from Traditional IRA (for taxes)", withdrawalAmount);
    next.ordinaryIncome += withdrawalAmount;

    // The withdrawal settles the tax owed, and with it adds the income the tax
    // is worked out on, so it is withdrawal proceeds: the income it added is
    // settled by the proceeds it provided.
    _withdrawalProceedsIncome += withdrawalAmount;
    _taxPaidThisYear += taxOwed;

    final traditionalAgi = next.ordinaryIncome - next.agiDeductions;
    final traditionalStack = TaxCalculator.stack(_taxRules, traditionalAgi, next.capitalGains);
    final traditionalFederal = TaxCalculator.federal(_taxRules, traditionalAgi, next.capitalGains, traditionalStack);
    final traditionalState = TaxCalculator.state(_taxRules, traditionalAgi, next.capitalGains);
    next.tax = traditionalFederal.tax + traditionalState;
    next.taxBracket = traditionalFederal.topRate;

    // The withdrawal settles the tax owed, releasing it from the year's
    // expenses.
    next.unpaidExpenses = _clampToZero(next.unpaidExpenses - taxOwed);

    _settleUnpaidTaxes();
  }

  /// Withdraw this year's tax from the Roth IRA when that option is set.
  void _payTaxesFromRothIra() {
    final payTaxesFrom = parametersMap.getPayTaxesFrom() ?? const [];
    if (!payTaxesFrom.contains(PaymentSource.rothIra)) return;
    if (!_isAfterRetirementAge()) return;
    if (!_isAfterIraWithdrawalAge()) return;
    if (next.unpaidTaxes <= 0) return;

    final balance = next.totalOf(PlanColumn.rothIra);
    if (balance <= 0) return;

    final withdrawalAmount = min(next.unpaidTaxes, balance);
    if (withdrawalAmount <= 0) return;

    next.sub(PlanColumn.rothIra, "Pay Taxes", withdrawalAmount);
    next.rothIraWithdrawals += withdrawalAmount;
    _taxPaidThisYear += withdrawalAmount;
    // The withdrawal settles the tax owed, releasing it from the year's
    // expenses.
    next.unpaidExpenses = _clampToZero(next.unpaidExpenses - withdrawalAmount);
    // Roth IRA withdrawals are not taxable, so no need to add to income.
    _settleUnpaidTaxes();
  }

  /// Record the year's modified adjusted gross income, the figure the premium
  /// tax credit turns on. See [TaxCalculator.magi].
  ///
  /// Above four times the poverty level the credit allowed is nothing at all,
  /// so all of the credit received has to be paid back with the return for the
  /// year.
  void _calculateMagi() {
    if (_isMagiYear()) {
      final magi = TaxCalculator.magi(
        ordinaryIncome: next.ordinaryIncome,
        capitalGains: next.capitalGains,
        agiDeductions: next.agiDeductions,
        taxExemptSocialSecurity: next.socialSecurity - next.taxableSocialSecurity,
      );

      next.magi = magi;
      next.note(PlanColumn.tax, 'MAGI', magi);

      // The premium tax credit is gone once the MAGI passes four times the
      // federal poverty level, which moves with the years like the tax rules.
      final povertyLevel = TaxCalculator.federalPovertyLevelFor(parametersMap.getFamilyMembers()) * _inflation;

      next.note(PlanColumn.tax, '4x Federal Poverty Level', 4 * povertyLevel);

      if (magi > 4 * povertyLevel && next.premiumTaxCredits > 0) {
        next.premiumTaxCreditRepayment = next.premiumTaxCredits;
        next.note(PlanColumn.tax, 'Premium Tax Credit Repayment', next.premiumTaxCredits);
      }
    }
  }

  void _unpaidExpenses() {
    // The part of the year's expenses that remains unpaid after income and
    // withdrawals have been applied.
    next.note(PlanColumn.expenses, "Unpaid Expenses", next.unpaidExpenses);
  }

  void _unpaidTaxes() {
    // The tax that remains unpaid this year, after any payment from the accounts.
    next.note(PlanColumn.tax, "Unpaid Taxes", next.unpaidTaxes);
  }

  /// Advance the account totals by one year and return the new totals.
  PlanTotals calculateTotalsFor(int age) {
    parametersMap.age = age;

    _taxPaidThisYear = 0;
    _withdrawalProceedsIncome = 0;
    _withdrawalProceedsGains = 0;
    _withdrawalProceedsTax = 0;

    next = PlanTotals.fromPlanTotals(totals);

    _setExpenses();
    _earnSalary();
    _receiveSocialSecurity();

    _contributeTo401k();
    _contributeToCash();
    _contributeToBrokerage();
    _contributeToTraditionalIra();
    _contributeToRothIra();
    _contributeToHsa();

    _transferFourOhOneKToTraditionalIra();
    _doRothConversion();
    _takeRmds();

    parametersMap.getPayExpensesFrom()?.forEach((source) {
      if (source == PaymentSource.cash) { _payExpensesFromCash(); }
      if (source == PaymentSource.brokerage) { _payExpensesFromBrokerage(); }
      if (source == PaymentSource.traditionalIra) { _payExpensesFromTraditionalIra(); }
      if (source == PaymentSource.rothIra) { _payExpensesFromRothIra(); }
    });

    _growCash();
    _growBrokerage();
    _growFourOhOneK();
    _growTraditionalIra();
    _growRothIra();
    _growHsa();

    // The taxable part of Social Security depends on the whole year's income,
    // so it can only be worked out once all income is settled.
    _taxableSocialSecurity();

    _calculateTax();

    parametersMap.getPayTaxesFrom()?.forEach((source) {
      if (source == PaymentSource.cash) { _payTaxesFromCash(); }
      if (source == PaymentSource.brokerage) { _payTaxesFromBrokerage(); }
      if (source == PaymentSource.traditionalIra) { _payTaxesFromTraditionalIra(); }
      if (source == PaymentSource.rothIra) { _payTaxesFromRothIra(); }
    });

    _calculateMagi();

    _unpaidExpenses();
    _unpaidTaxes();

    ++_iteration;

    // The next year is worth a year's more inflation than this one.
    _inflation *= _inflationYear;

    totals = next;
    return totals;
  }
}
