import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../core/models/models.dart';
import '../transactions/transaction_ledger_utils.dart';

/// Formats a currency amount with NO space after the dollar sign.
/// Examples:
/// - 3494.62 -> "$3,494.62"
/// - -223263.97 -> "-$223,263.97"
/// - 500.0 (showPlus: true) -> "+$500.00"
String formatDashboardCurrency(
  double amount, {
  bool showPlus = false,
  String? currency,
}) {
  final isNegative = amount < 0;
  final isPositive = amount > 0;
  final formatted = NumberFormat('#,##0.00', 'en_US').format(amount.abs());
  final sign = isNegative ? '-' : (showPlus && isPositive ? '+' : '');
  final suffix = (currency != null && currency.isNotEmpty) ? ' $currency' : '';
  return '$sign\$$formatted$suffix';
}

/// Formats a Y-axis tick value cleanly without spaces or awkward decimals.
/// Examples:
/// - 0 -> "$0"
/// - 500 -> "$500"
/// - 10000 -> "$10k"
/// - 2500 -> "$2.5k"
/// - 1000000 -> "$1M"
String formatCompactAxisCurrency(double value) {
  if (value.abs() < 0.001) return '\$0';
  final absVal = value.abs();
  final sign = value < 0 ? '-' : '';

  if (absVal >= 1000000) {
    final mVal = absVal / 1000000;
    final text = (mVal - mVal.roundToDouble()).abs() < 0.01
        ? '${mVal.round()}M'
        : '${mVal.toStringAsFixed(1)}M';
    return '$sign\$$text';
  }
  if (absVal >= 1000) {
    final kVal = absVal / 1000;
    final text = (kVal - kVal.roundToDouble()).abs() < 0.01
        ? '${kVal.round()}k'
        : '${kVal.toStringAsFixed(1)}k';
    return '$sign\$$text';
  }
  return '$sign\$${absVal.round()}';
}

/// Represents a clean Y-axis scale with round tick intervals (e.g. $0, $10k, $20k, $30k).
class CleanAxisScale {
  final double maxY;
  final double interval;

  const CleanAxisScale({
    required this.maxY,
    required this.interval,
  });

  List<double> get ticks {
    final result = <double>[];
    final steps = (maxY / interval).round();
    for (int i = 0; i <= steps; i++) {
      result.add(i * interval);
    }
    return result;
  }
}

/// Computes clean, human-readable round Y-axis ticks (3 to 5 intervals)
/// using a 1-2-5 nice-number progression so labels are always clean
/// (e.g. $0, $10k, $20k, $30k instead of $8.8k, $17.5k, $26.3k).
CleanAxisScale computeCleanYAxisScale(double rawMaxValue, {int targetTicks = 4}) {
  final safeMax = rawMaxValue <= 0 ? 100.0 : rawMaxValue;
  final roughStep = safeMax / targetTicks;
  final magnitude = math.pow(10, (math.log(roughStep) / math.ln10).floor()).toDouble();
  final residual = roughStep / magnitude;

  double niceFraction;
  if (residual <= 1.0) {
    niceFraction = 1.0;
  } else if (residual <= 2.0) {
    niceFraction = 2.0;
  } else if (residual <= 5.0) {
    niceFraction = 5.0;
  } else {
    niceFraction = 10.0;
  }

  final step = niceFraction * magnitude;
  final tickCount = math.max(2, (safeMax / step).ceil());
  final maxY = tickCount * step;

  return CleanAxisScale(maxY: maxY, interval: step);
}

/// Ranked expense category segment for the Category Expenses donut + legend card.
class RankedCategoryExpense {
  final Category category;
  final double amount;
  final double percentage; // 0..100
  final Color color;

  const RankedCategoryExpense({
    required this.category,
    required this.amount,
    required this.percentage,
    required this.color,
  });
}

/// Aggregates expense transactions into ranked top-level categories (rolling up subcategories
/// to their parent category) within the specified [startDate] window and optional [currencyFilter].
List<RankedCategoryExpense> computeRankedCategoryExpenses({
  required List<Transaction> transactions,
  required List<Category> categories,
  required DateTime startDate,
  String? currencyFilter,
}) {
  final categoryMap = {for (final c in categories) c.id: c};
  final Map<String, double> sums = {};

  for (final tx in transactions) {
    final localDate = tx.date.toLocal();
    if (localDate.isBefore(startDate)) continue;
    if (currencyFilter != null &&
        currencyFilter != 'ALL' &&
        tx.currency.toUpperCase() != currencyFilter.toUpperCase()) {
      continue;
    }

    if (isTransferTransaction(tx)) continue;
    final isExpense = tx.categoryType == 'expense' ||
        tx.categoryType == 'tax' ||
        tx.amount < 0;
    if (!isExpense) continue;

    final cat = categoryMap[tx.categoryId];
    if (cat == null) continue;

    Category targetCat = cat;
    if (cat.parentId != null && cat.parentId!.isNotEmpty) {
      final parent = categoryMap[cat.parentId!];
      if (parent != null) targetCat = parent;
    }

    sums[targetCat.id] = (sums[targetCat.id] ?? 0.0) + tx.amount.abs();
  }

  final total = sums.values.fold(0.0, (a, b) => a + b);
  if (total <= 0) return const [];

  final sortedEntries = sums.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));

  return sortedEntries.map((entry) {
    final cat = categoryMap[entry.key]!;
    final visual = resolveCategoryVisual(
      cat.name,
      categoryType: cat.type,
      colorHex: cat.colorHex,
    );
    return RankedCategoryExpense(
      category: cat,
      amount: entry.value,
      percentage: (entry.value / total) * 100.0,
      color: visual.color,
    );
  }).toList();
}

/// Summarizes account counts and currency tags for KPI card sub-metrics.
String buildAccountSubMetric(List<Account> accounts, {String? suffixNote}) {
  if (accounts.isEmpty) {
    return suffixNote ?? 'No active accounts';
  }
  final currencies = accounts
      .map((a) => a.currency.toUpperCase())
      .where((c) => c.isNotEmpty)
      .toSet()
      .toList()
    ..sort();
  final countLabel =
      'Across ${accounts.length} ${accounts.length == 1 ? 'account' : 'accounts'}';
  final currencyLabel = currencies.isNotEmpty ? currencies.join(' / ') : '';
  final parts = <String>[
    countLabel,
    if (currencyLabel.isNotEmpty) currencyLabel,
    if (suffixNote != null && suffixNote.isNotEmpty) suffixNote,
  ];
  return parts.join(' · ');
}
