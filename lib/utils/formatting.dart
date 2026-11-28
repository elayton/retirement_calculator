import 'package:intl/intl.dart';

final _appCurrency = NumberFormat.currency(symbol: '\$', decimalDigits: 0);

/// Currency format used across the app, rounded to the nearest dollar (e.g. "$1,235").
String formatCurrency(num value) => _appCurrency.format(value);

/// Percent format for tax bracket rates (e.g. "22%"), or with [digits] decimal
/// places for rates that carry precision (e.g. "2.50%").
String formatPercent(num value, {int digits = 0}) => '${value.toStringAsFixed(digits)}%';

final _dateFormatter = DateFormat('yyyy-MM-dd');

/// Display format for account dates (e.g. "2026-10-06").
String formatDate(DateTime date) => _dateFormatter.format(date);

/// Formats accepted when parsing dates from portfolio files.
const dateParseFormats = <String>['MMM d, yyyy', 'MMM dd, yyyy', 'MMM-d-yyyy', 'MMM-dd-yyyy', 'M/d/yyyy', 'MM/dd/yyyy', 'yyyy-MM-dd'];
