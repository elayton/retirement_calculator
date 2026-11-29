import 'portfolio_models.dart';

enum PlanColumn {
  expenses('Expenses'),
  income('Income'),
  cash('Cash'),
  brokerage('Brokerage'),
  fourOhOneK('401(k)'),
  traditionalIra('Traditional IRA'),
  rothIra('Roth IRA'),
  hsa('HSA'),
  taxBracket('Tax Bracket'),
  tax('Tax');

  final String label;

  const PlanColumn(this.label);
}

extension PortfolioAccountTypePlanColumn on PortfolioAccountType {
  PlanColumn? get planColumn => switch (this) {
    PortfolioAccountType.cash => PlanColumn.cash,
    PortfolioAccountType.brokerage => PlanColumn.brokerage,
    PortfolioAccountType.fourOhOneK => PlanColumn.fourOhOneK,
    PortfolioAccountType.traditionalIra => PlanColumn.traditionalIra,
    PortfolioAccountType.rothIra => PlanColumn.rothIra,
    PortfolioAccountType.hsa => PlanColumn.hsa,
    _ => null,
  };
}

class PlanBalance {
  final double initial;
  final List<(String, double)> adjustments = [];
  final List<(String, double?)> notes = [];
  double total;

  PlanBalance({this.initial = 0}) : total = initial;

  void add(String description, double amount) {
    adjustments.add((description, amount));
    total += amount;
  }

  void sub(String description, double amount) {
    adjustments.add((description, -amount));
    total -= amount;
  }

  /// Records a line for the breakdown that is context rather than a movement, so
  /// it shows in the tooltip without joining the [total].
  void note(String description, [double? amount]) {
    notes.add((description, amount));
  }
}

class PlanTotals {
  final Map<PlanColumn, PlanBalance> balances = {};

  double salary = 0;

  /// The Social Security benefits received this year, the taxable part and the
  /// tax-exempt part alike.
  double socialSecurity = 0;

  /// The taxable part of the Social Security benefits received this year.
  double taxableSocialSecurity = 0;

  /// The deductions this year takes off the gross income: the pre-tax 401(k)
  /// contribution and the deductible HSA contribution. The model counts the
  /// salary gross of both.
  double agiDeductions = 0;

  double ordinaryIncome = 0;
  double capitalGains = 0;

  double unpaidExpenses = 0;
  double unpaidTaxes = 0;

  double brokerageWithdrawals = 0;
  double fourOhOneKWithdrawals = 0;
  double traditionalIraWithdrawals = 0;
  double rothIraWithdrawals = 0;
  double hsaWithdrawals = 0;

  double taxBracket = 0;
  double tax = 0;

  /// The year's modified adjusted gross income, the figure the premium tax
  /// credit turns on. It is worked out only in the years that figure matters
  /// for, and is zero in the others.
  double magi = 0;

  /// The premium tax credits received this year: what the marketplace paid
  /// the insurance company on the household's behalf.
  double premiumTaxCredits = 0;

  /// The premium tax credits received this year that have to be paid back with
  /// the return for the year, because the year's MAGI passed four times the
  /// federal poverty level.
  double premiumTaxCreditRepayment = 0;

  /// The tax owed on the previous year's income, carried forward so it can be
  /// paid as part of this year's expenses after retirement. It is only carried
  /// forward when the previous year was a retired year, since before retirement
  /// the tax is paid from salary in the year it is incurred.
  double lastYearTax = 0;

  /// Whether the year was a retired year, so its tax is deferred to the
  /// following year rather than paid from salary.
  bool retired = false;

  PlanTotals.fromPortfolio(Portfolio portfolio) {
    for (final account in portfolio.accounts) {
      final column = account.type.planColumn;
      if (column == null) continue;

      balances[column] = PlanBalance(initial: portfolio.accounts.where((a) => a.type == account.type).fold<double>(0, (sum, a) => sum + a.balance));
    }
  }

  PlanTotals.fromPlanTotals(PlanTotals that) {
    balances[PlanColumn.cash] = PlanBalance(initial: that.balances[PlanColumn.cash]?.total ?? 0);
    balances[PlanColumn.brokerage] = PlanBalance(initial: that.balances[PlanColumn.brokerage]?.total ?? 0);
    balances[PlanColumn.fourOhOneK] = PlanBalance(initial: that.balances[PlanColumn.fourOhOneK]?.total ?? 0);
    balances[PlanColumn.traditionalIra] = PlanBalance(initial: that.balances[PlanColumn.traditionalIra]?.total ?? 0);
    balances[PlanColumn.rothIra] = PlanBalance(initial: that.balances[PlanColumn.rothIra]?.total ?? 0);
    balances[PlanColumn.hsa] = PlanBalance(initial: that.balances[PlanColumn.hsa]?.total ?? 0);

    // Carry the previous year's tax forward so it can be paid next year, but only
    // when that year was a retired year: before retirement the tax is paid from
    // salary in the year it is incurred.
    lastYearTax = that.retired ? that.tax : 0;
    retired = false;
  }

  /// The balance tracking [column], or an empty one for a column this portfolio
  /// holds no account in.
  PlanBalance balanceOf(PlanColumn column) => balances[column] ?? PlanBalance();

  double totalOf(PlanColumn column) => balances[column]?.total ?? 0;

  void add(PlanColumn column, String description, double amount) {
    balances.putIfAbsent(column, () => PlanBalance()).add(description, amount);
  }

  void sub(PlanColumn column, String description, double amount) {
    balances.putIfAbsent(column, () => PlanBalance()).add(description, -amount);
  }

  /// A [PlanBalance.note] against [column], leaving its total alone.
  void note(PlanColumn column, String description, [double? amount]) {
    balances.putIfAbsent(column, () => PlanBalance()).note(description, amount);
  }
}
