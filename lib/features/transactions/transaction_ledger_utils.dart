import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../core/config/app_colors.dart';
import '../../core/models/models.dart';

/// Identifies whether a transaction represents an account transfer.
bool isTransferTransaction(Transaction tx) {
  return tx.categoryType == 'transfer' ||
      (tx.categoryName?.toLowerCase() == 'transfer') ||
      (tx.tags != null &&
          tx.tags!
              .split(',')
              .any((t) => t.trim().startsWith('transfer_pair:')));
}

/// Converts a raw description into title case for display ONLY,
/// without mutating the underlying stored text.
/// Examples:
/// - "coffee" -> "Coffee"
/// - "wishkas" -> "Wishkas"
/// - "uber eats dinner" -> "Uber Eats Dinner"
/// - "AMEX fee" -> "AMEX Fee"
String formatDisplayDescription(String? rawDescription) {
  if (rawDescription == null || rawDescription.trim().isEmpty) {
    return 'No Description';
  }
  final trimmed = rawDescription.trim();
  // Preserve separators while title-casing each word
  return trimmed.replaceAllMapped(RegExp(r'\S+'), (match) {
    final word = match.group(0)!;
    // Keep existing all-uppercase acronyms (e.g. AMEX, ATM, USD, MXN) intact
    if (word.length >= 2 &&
        word == word.toUpperCase() &&
        RegExp(r'[A-Z]').hasMatch(word)) {
      return word;
    }
    // Find first alphabetic character to capitalize (handles quotes/parens like "(coffee)")
    final firstLetterIdx = word.indexOf(RegExp(r'[A-Za-zÀ-ÿ]'));
    if (firstLetterIdx == -1) return word;
    return word.substring(0, firstLetterIdx) +
        word[firstLetterIdx].toUpperCase() +
        word.substring(firstLetterIdx + 1);
  });
}

/// Normalizes a stored numeric amount into a clean unsigned string for prefix matching.
/// Example: -21572.33 -> "21572.33", 23.45 -> "23.45", 2.3 -> "2.30".
String normalizeAmountForSearch(double amount) {
  return amount.abs().toStringAsFixed(2);
}

/// Normalizes a user's search query if it is a numeric query.
/// Strips commas, currency symbols ($), whitespace, and optional leading +/-.
/// Returns `null` if the query should be treated as a text search instead.
String? normalizeNumericQuery(String rawQuery) {
  final stripped = rawQuery
      .replaceAll(RegExp(r'[\s,\$]'), '')
      .replaceFirst(RegExp(r'^[+-]'), '');

  if (stripped.isEmpty) return null;

  // Must contain only digits and at most one decimal point, with at least one digit
  if (!RegExp(r'^(?:\d+\.?\d*|\.\d+)$').hasMatch(stripped)) {
    return null;
  }

  // Handle queries starting with a decimal point like ".5" -> "0.5"
  if (stripped.startsWith('.')) {
    return '0$stripped';
  }

  // Strip redundant leading zeros before whole digits (e.g. "0023" -> "23"),
  // while keeping "0" or "0.xx" intact.
  if (stripped.length > 1 && stripped.startsWith('0') && !stripped.startsWith('0.')) {
    final trimmedZeros = stripped.replaceFirst(RegExp(r'^0+'), '');
    if (trimmedZeros.isEmpty) return '0';
    if (trimmedZeros.startsWith('.')) return '0$trimmedZeros';
    return trimmedZeros;
  }

  return stripped;
}

/// Returns true if the query is interpreted as a strict numeric prefix query.
bool isNumericSearchQuery(String query) {
  return normalizeNumericQuery(query) != null;
}

/// Dual-mode search filter for transactions:
/// - Numeric queries (digits, decimals, commas, $, whitespace):
///   Matches transaction amounts strictly by prefix from the leading significant digit
///   of the whole number (`normalizedAmount.startsWith(normalizedQuery)`).
/// - Text queries:
///   Case-insensitive substring match against description, category, tags, account name, and currency.
bool matchesTransactionSearch(Transaction tx, String query) {
  final trimmed = query.trim();
  if (trimmed.isEmpty) return true;

  final normalizedNumeric = normalizeNumericQuery(trimmed);
  if (normalizedNumeric != null) {
    final normalizedAmount = normalizeAmountForSearch(tx.amount);
    return normalizedAmount.startsWith(normalizedNumeric);
  }

  final lowerQuery = trimmed.toLowerCase();
  final desc = (tx.description ?? '').toLowerCase();
  final cat = (tx.categoryName ?? '').toLowerCase();
  final acc = (tx.accountName ?? '').toLowerCase();
  final curr = tx.currency.toLowerCase();
  final visibleTags = parseVisibleTags(tx.tags).join(' ').toLowerCase();
  final isTransfer = isTransferTransaction(tx);

  return desc.contains(lowerQuery) ||
      cat.contains(lowerQuery) ||
      acc.contains(lowerQuery) ||
      curr.contains(lowerQuery) ||
      visibleTags.contains(lowerQuery) ||
      (isTransfer && 'transfer'.contains(lowerQuery));
}

/// Extracts user-facing tags, filtering out internal `transfer_pair:<uuid>` metadata tags.
List<String> parseVisibleTags(String? rawTags) {
  if (rawTags == null || rawTags.trim().isEmpty) return const [];
  return rawTags
      .split(',')
      .map((t) => t.trim())
      .where((t) => t.isNotEmpty && !t.startsWith('transfer_pair:'))
      .toList();
}

/// Extracts the internal `transfer_pair:...` tag if present.
String? extractTransferPairTag(String? rawTags) {
  if (rawTags == null || rawTags.trim().isEmpty) return null;
  for (final part in rawTags.split(',')) {
    final trimmed = part.trim();
    if (trimmed.startsWith('transfer_pair:')) {
      return trimmed;
    }
  }
  return null;
}

/// Appends [newTag] to an existing comma-separated tags string without duplicating
/// and while preserving any internal `transfer_pair:...` token at the start.
String? appendTagToRawString(String? existingTags, String newTag) {
  final cleanNew = newTag.trim().replaceAll(',', '');
  if (cleanNew.isEmpty) return existingTags;

  final transferPair = extractTransferPairTag(existingTags);
  final visible = parseVisibleTags(existingTags);

  final alreadyExists =
      visible.any((t) => t.toLowerCase() == cleanNew.toLowerCase());
  final updatedVisible = alreadyExists ? visible : [...visible, cleanNew];

  final parts = <String>[
    ?transferPair,
    ...updatedVisible,
  ];
  return parts.isEmpty ? null : parts.join(', ');
}

/// Builds a raw tags string from user-facing tags while preserving an optional transfer pair tag.
String? composeRawTags(List<String> visibleTags, {String? transferPairTag}) {
  final cleaned = <String>[];
  final seen = <String>{};
  for (final tag in visibleTags) {
    final t = tag.trim().replaceAll(',', '');
    if (t.isNotEmpty && !t.startsWith('transfer_pair:')) {
      if (seen.add(t.toLowerCase())) {
        cleaned.add(t);
      }
    }
  }
  final all = <String>[
    if (transferPairTag != null && transferPairTag.isNotEmpty) transferPairTag,
    ...cleaned,
  ];
  return all.isEmpty ? null : all.join(', ');
}

/// Formats a transaction timestamp in 24-hour format: e.g., "05:27:34 hrs".
String format24HourTimestamp(DateTime date) {
  return '${DateFormat('HH:mm:ss').format(date.toLocal())} hrs';
}

/// Formats a DateTimeRange for the ledger header with full year context.
/// Examples:
/// - Same year: "Nov 01 – Nov 30, 2026"
/// - Different years: "Dec 15, 2025 – Jan 15, 2026"
/// - Null: "All Time"
String formatDateRangeLabel(DateTimeRange? range) {
  if (range == null) return 'All Time';
  final start = range.start;
  final end = range.end;
  if (start.year == end.year) {
    final startStr = DateFormat('MMM dd').format(start);
    final endStr = DateFormat('MMM dd, yyyy').format(end);
    return '$startStr – $endStr';
  }
  final startStr = DateFormat('MMM dd, yyyy').format(start);
  final endStr = DateFormat('MMM dd, yyyy').format(end);
  return '$startStr – $endStr';
}

/// Formats an amount compactly with sign and optional currency suffix.
/// Examples:
/// - -23126.33, currency: 'MXN' -> "-$23,126.33 MXN"
/// - 5000.0, showPlus: true, currency: 'USD' -> "+$5,000.00 USD"
String formatLedgerAmount(
  double amount, {
  bool showPlus = false,
  String? currency,
}) {
  final isNegative = amount < 0;
  final isPositive = amount > 0;
  final absVal = amount.abs();
  final formatted = NumberFormat('#,##0.00', 'en_US').format(absVal);
  final sign = isNegative ? '-' : (showPlus && isPositive ? '+' : '');
  final suffix = (currency != null && currency.isNotEmpty) ? ' $currency' : '';
  return '$sign\$$formatted$suffix';
}

/// Per-currency financial summary for the Filtered Summary Strip.
class CurrencySummary {
  final String currency;
  final double outflow; // Stored as negative or 0.0
  final double inflow; // Stored as positive or 0.0
  final double transferVolume; // Sum of absolute amounts of transfer legs
  final int count;
  final int transferCount;

  const CurrencySummary({
    required this.currency,
    required this.outflow,
    required this.inflow,
    required this.transferVolume,
    required this.count,
    required this.transferCount,
  });

  double get net => inflow + outflow;
}

/// Computes per-currency outflow, inflow, net, and transfer metrics without
/// ever summing different currencies together.
List<CurrencySummary> computeCurrencySummaries(List<Transaction> transactions) {
  final Map<String, _CurrencyAccumulator> accumulators = {};

  for (final tx in transactions) {
    final code = tx.currency.trim().isEmpty ? 'MXN' : tx.currency.toUpperCase();
    final acc = accumulators.putIfAbsent(code, () => _CurrencyAccumulator());
    acc.count++;

    if (isTransferTransaction(tx)) {
      acc.transferCount++;
      acc.transferVolume += tx.amount.abs();
    } else if (tx.amount < 0) {
      acc.outflow += tx.amount;
    } else if (tx.amount > 0) {
      acc.inflow += tx.amount;
    }
  }

  final entries = accumulators.entries.toList()
    ..sort((a, b) {
      // Keep MXN first if present, then USD, then alphabetical
      const priority = {'MXN': 0, 'USD': 1};
      final pa = priority[a.key] ?? 99;
      final pb = priority[b.key] ?? 99;
      if (pa != pb) return pa.compareTo(pb);
      return a.key.compareTo(b.key);
    });

  return entries
      .map(
        (e) => CurrencySummary(
          currency: e.key,
          outflow: e.value.outflow,
          inflow: e.value.inflow,
          transferVolume: e.value.transferVolume,
          count: e.value.count,
          transferCount: e.value.transferCount,
        ),
      )
      .toList();
}

class _CurrencyAccumulator {
  double outflow = 0.0;
  double inflow = 0.0;
  double transferVolume = 0.0;
  int count = 0;
  int transferCount = 0;
}

/// Represents a calendar-day section in the ledger.
class DailyTransactionGroup {
  final DateTime date; // Local calendar date (year, month, day)
  final List<Transaction> transactions;
  final Map<String, double> dailyNetByCurrency;

  const DailyTransactionGroup({
    required this.date,
    required this.transactions,
    required this.dailyNetByCurrency,
  });

  String get formattedHeaderDate => DateFormat('MMM dd, yyyy').format(date);
}

/// Groups an already-sorted list of transactions into local calendar-day sections,
/// computing per-currency daily net subtotals (excluding internal transfers from net).
List<DailyTransactionGroup> groupTransactionsByDate(List<Transaction> transactions) {
  final List<DailyTransactionGroup> groups = [];
  final Map<DateTime, List<Transaction>> grouped = {};
  final List<DateTime> orderedDays = [];

  for (final tx in transactions) {
    final local = tx.date.toLocal();
    final dayKey = DateTime(local.year, local.month, local.day);
    if (!grouped.containsKey(dayKey)) {
      grouped[dayKey] = [];
      orderedDays.add(dayKey);
    }
    grouped[dayKey]!.add(tx);
  }

  for (final day in orderedDays) {
    final dayTxs = grouped[day]!;
    final Map<String, double> subtotals = {};
    for (final tx in dayTxs) {
      if (isTransferTransaction(tx)) continue;
      final code = tx.currency.trim().isEmpty ? 'MXN' : tx.currency.toUpperCase();
      subtotals[code] = (subtotals[code] ?? 0.0) + tx.amount;
    }
    groups.add(
      DailyTransactionGroup(
        date: day,
        transactions: dayTxs,
        dailyNetByCurrency: subtotals,
      ),
    );
  }

  return groups;
}

/// Visual styling for category icons and pills.
class CategoryVisual {
  final IconData icon;
  final Color color;

  const CategoryVisual({
    required this.icon,
    required this.color,
  });
}

/// Maps category names, types, and optional DB colorHex into cohesive high-contrast
/// dark-mode icons and accent colors.
CategoryVisual resolveCategoryVisual(
  String? categoryName, {
  String? categoryType,
  String? colorHex,
}) {
  final name = (categoryName ?? '').trim().toLowerCase();
  final type = (categoryType ?? '').trim().toLowerCase();

  // Explicit transfer styling
  if (type == 'transfer' || name == 'transfer') {
    return const CategoryVisual(
      icon: Icons.swap_horiz_rounded,
      color: AppColors.ledgerTransfer,
    );
  }

  // Curated category mappings
  if (name.contains('vacation') || name.contains('travel') || name.contains('flight') || name.contains('hotel')) {
    return const CategoryVisual(icon: Icons.flight_takeoff_rounded, color: Color(0xFF38BDF8));
  }
  if (name.contains('movie') || name.contains('cinema') || name.contains('entertain') || name.contains('stream')) {
    return const CategoryVisual(icon: Icons.movie_outlined, color: Color(0xFFC084FC));
  }
  if (name.contains('grocer') || name.contains('supermarket') || name.contains('market')) {
    return const CategoryVisual(icon: Icons.shopping_cart_outlined, color: Color(0xFF34D399));
  }
  if (name.contains('dog') || name.contains('pet') || name.contains('cat') || name.contains('vet')) {
    return const CategoryVisual(icon: Icons.pets_rounded, color: Color(0xFFFBBF24));
  }
  if (name == 'out' || name.contains('dining') || name.contains('restaurant') || name.contains('bar') || name.contains('coffee') || name.contains('food') || name.contains('eat')) {
    return const CategoryVisual(icon: Icons.restaurant_rounded, color: Color(0xFFFB923C));
  }
  if (name.contains('rent') || name.contains('home') || name.contains('hous') || name.contains('util') || name.contains('electric') || name.contains('internet')) {
    return const CategoryVisual(icon: Icons.home_outlined, color: Color(0xFF60A5FA));
  }
  if (name.contains('car') || name.contains('gas') || name.contains('fuel') || name.contains('uber') || name.contains('transport') || name.contains('transit')) {
    return const CategoryVisual(icon: Icons.directions_car_outlined, color: Color(0xFF2DD4BF));
  }
  if (name.contains('health') || name.contains('med') || name.contains('gym') || name.contains('doctor') || name.contains('pharm')) {
    return const CategoryVisual(icon: Icons.favorite_border_rounded, color: Color(0xFFF472B6));
  }
  if (name.contains('shop') || name.contains('cloth') || name.contains('amazon')) {
    return const CategoryVisual(icon: Icons.shopping_bag_outlined, color: Color(0xFFF472B6));
  }
  if (name.contains('subscrip') || name.contains('software') || name.contains('tech')) {
    return const CategoryVisual(icon: Icons.subscriptions_outlined, color: Color(0xFF818CF8));
  }
  if (name.contains('salary') || name.contains('payroll') || name.contains('income') || name.contains('bonus') || name.contains('dividend') || type == 'income') {
    return const CategoryVisual(icon: Icons.south_west_rounded, color: AppColors.ledgerIncome);
  }
  if (name.contains('reimburse') || name.contains('cashback') || type == 'reimbursement') {
    return const CategoryVisual(icon: Icons.replay_rounded, color: Color(0xFFA3E635));
  }
  if (name.contains('tax') || type == 'tax') {
    return const CategoryVisual(icon: Icons.account_balance_outlined, color: Color(0xFFF87171));
  }

  // Optional DB colorHex fallback
  Color resolvedColor = _deterministicCategoryColor(name);
  if (colorHex != null && colorHex.trim().isNotEmpty) {
    final parsed = _tryParseHexColor(colorHex);
    if (parsed != null) resolvedColor = parsed;
  }

  return CategoryVisual(
    icon: Icons.label_outline_rounded,
    color: resolvedColor,
  );
}

Color _deterministicCategoryColor(String seed) {
  const palette = [
    Color(0xFF38BDF8),
    Color(0xFFC084FC),
    Color(0xFF34D399),
    Color(0xFFFB923C),
    Color(0xFFFBBF24),
    Color(0xFFF472B6),
    Color(0xFF2DD4BF),
    Color(0xFF818CF8),
  ];
  if (seed.isEmpty) return const Color(0xFF94A3B8);
  var hash = 0;
  for (final codeUnit in seed.codeUnits) {
    hash = (hash * 31 + codeUnit) & 0x7FFFFFFF;
  }
  return palette[hash % palette.length];
}

Color? _tryParseHexColor(String hex) {
  final cleaned = hex.trim().replaceFirst('#', '');
  if (cleaned.length == 6) {
    final value = int.tryParse('FF$cleaned', radix: 16);
    if (value != null) return Color(value);
  } else if (cleaned.length == 8) {
    final value = int.tryParse(cleaned, radix: 16);
    if (value != null) return Color(value);
  }
  return null;
}
