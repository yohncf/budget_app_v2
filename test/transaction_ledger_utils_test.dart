import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:budget_app_v2/core/models/models.dart';
import 'package:budget_app_v2/features/transactions/transaction_ledger_utils.dart';

Transaction _makeTx({
  String id = 'tx-1',
  double amount = -100.0,
  String currency = 'MXN',
  DateTime? date,
  String? description = 'coffee',
  String? accountName = 'AMEX',
  String? categoryName = 'Groceries',
  String? categoryType = 'expense',
  String? tags,
}) {
  final ts = date ?? DateTime(2026, 11, 24, 5, 27, 34);
  return Transaction(
    id: id,
    accountId: 'acc-1',
    categoryId: 'cat-1',
    amount: amount,
    currency: currency,
    exchangeRate: 1.0,
    date: ts,
    description: description,
    status: 'cleared',
    isRecurring: false,
    tags: tags,
    createdAt: ts,
    accountName: accountName,
    categoryName: categoryName,
    categoryType: categoryType,
  );
}

void main() {
  group('Strict numeric prefix search matching', () {
    test('normalizes stored amounts into clean unsigned decimal strings', () {
      expect(normalizeAmountForSearch(-21572.33), '21572.33');
      expect(normalizeAmountForSearch(23.45), '23.45');
      expect(normalizeAmountForSearch(2.3), '2.30');
      expect(normalizeAmountForSearch(23940.0), '23940.00');
    });

    test('normalizes numeric queries by stripping commas, dollar signs, signs, and spaces', () {
      expect(normalizeNumericQuery('23'), '23');
      expect(normalizeNumericQuery('23.4'), '23.4');
      expect(normalizeNumericQuery('21,5'), '215');
      expect(normalizeNumericQuery('-\$ 21,572.3'), '21572.3');
      expect(normalizeNumericQuery('.5'), '0.5');
      expect(normalizeNumericQuery('mov'), isNull);
      expect(normalizeNumericQuery('amex 23'), isNull);
      expect(normalizeNumericQuery('   '), isNull);
    });

    test('typing 23 matches 23.45, 239.49, 2,394.00, and 23,940.00', () {
      final matchingAmounts = [-23.45, 23.45, -239.49, -2394.00, 23940.00];
      for (final amt in matchingAmounts) {
        final tx = _makeTx(amount: amt, description: 'unrelated');
        expect(
          matchesTransactionSearch(tx, '23'),
          isTrue,
          reason: 'Query "23" must match amount $amt',
        );
      }
    });

    test('typing 23 excludes 2.30, 123.00, 24.00, and 0.23', () {
      final nonMatchingAmounts = [-2.30, 2.30, -123.00, 123.00, -24.00, 0.23];
      for (final amt in nonMatchingAmounts) {
        final tx = _makeTx(amount: amt, description: 'Room 123');
        expect(
          matchesTransactionSearch(tx, '23'),
          isFalse,
          reason: 'Query "23" must NOT match amount $amt',
        );
      }
    });

    test('handles decimal and comma-formatted numeric prefix queries accurately', () {
      final txLarge = _makeTx(amount: -21572.33);
      expect(matchesTransactionSearch(txLarge, '21,5'), isTrue);
      expect(matchesTransactionSearch(txLarge, '\$21,57'), isTrue);
      expect(matchesTransactionSearch(txLarge, '21572.3'), isTrue);
      expect(matchesTransactionSearch(txLarge, '157'), isFalse);

      final txDecimal = _makeTx(amount: -23.45);
      expect(matchesTransactionSearch(txDecimal, '23.4'), isTrue);
      expect(matchesTransactionSearch(txDecimal, '23.5'), isFalse);
      expect(matchesTransactionSearch(_makeTx(amount: -234.50), '23.4'), isFalse);
    });
  });

  group('Text dual-mode search matching', () {
    test('performs case-insensitive substring matching across description, category, tags, and account', () {
      final tx = _makeTx(
        description: 'IMAX Dune tickets',
        categoryName: 'Movies',
        accountName: 'AMEX Gold',
        tags: 'weekend, date-night',
      );

      expect(matchesTransactionSearch(tx, 'mov'), isTrue);
      expect(matchesTransactionSearch(tx, 'dune'), isTrue);
      expect(matchesTransactionSearch(tx, 'amex'), isTrue);
      expect(matchesTransactionSearch(tx, 'date-night'), isTrue);
      expect(matchesTransactionSearch(tx, 'groceries'), isFalse);
    });

    test('ignores internal transfer_pair UUIDs in text search', () {
      final tx = _makeTx(
        description: 'Card Payment',
        categoryName: 'Transfer',
        categoryType: 'transfer',
        tags: 'transfer_pair:abc123def456',
      );
      expect(matchesTransactionSearch(tx, 'abc123'), isFalse);
      expect(matchesTransactionSearch(tx, 'transfer'), isTrue);
    });
  });

  group('Title-cased display description', () {
    test('formats lowercase descriptions without mutating original transaction', () {
      final tx = _makeTx(description: 'wishkas');
      expect(formatDisplayDescription(tx.description), 'Wishkas');
      expect(tx.description, 'wishkas'); // Raw text untouched

      expect(formatDisplayDescription('coffee'), 'Coffee');
      expect(formatDisplayDescription('uber eats dinner'), 'Uber Eats Dinner');
      expect(formatDisplayDescription('AMEX annual fee'), 'AMEX Annual Fee');
      expect(formatDisplayDescription(null), 'No Description');
      expect(formatDisplayDescription('   '), 'No Description');
    });
  });

  group('Multi-currency summary strip & date grouping', () {
    test('groups outflow, inflow, and net strictly by currency without mixing MXN and USD', () {
      final txs = [
        _makeTx(id: '1', amount: -21572.33, currency: 'MXN'),
        _makeTx(id: '2', amount: -1554.00, currency: 'MXN'),
        _makeTx(id: '3', amount: 5000.00, currency: 'MXN', categoryType: 'income'),
        _makeTx(id: '4', amount: -120.50, currency: 'USD'),
        _makeTx(id: '5', amount: -500.00, currency: 'MXN', categoryType: 'transfer', tags: 'transfer_pair:1'),
      ];

      final summaries = computeCurrencySummaries(txs);
      expect(summaries.length, 2);

      final mxn = summaries.firstWhere((s) => s.currency == 'MXN');
      expect(mxn.outflow, closeTo(-23126.33, 0.001));
      expect(mxn.inflow, closeTo(5000.00, 0.001));
      expect(mxn.net, closeTo(-18126.33, 0.001));
      expect(mxn.transferCount, 1);

      final usd = summaries.firstWhere((s) => s.currency == 'USD');
      expect(usd.outflow, closeTo(-120.50, 0.001));
      expect(usd.inflow, 0.0);
      expect(usd.net, closeTo(-120.50, 0.001));
    });

    test('groups transactions by calendar date with per-currency daily subtotals', () {
      final txs = [
        _makeTx(id: '1', amount: -50.0, currency: 'MXN', date: DateTime(2026, 11, 24, 18, 0, 0)),
        _makeTx(id: '2', amount: -30.0, currency: 'MXN', date: DateTime(2026, 11, 24, 5, 27, 34)),
        _makeTx(id: '3', amount: -10.0, currency: 'USD', date: DateTime(2026, 11, 23, 12, 0, 0)),
      ];

      final groups = groupTransactionsByDate(txs);
      expect(groups.length, 2);
      expect(groups[0].formattedHeaderDate, 'Nov 24, 2026');
      expect(groups[0].transactions.length, 2);
      expect(groups[0].dailyNetByCurrency['MXN'], closeTo(-80.0, 0.001));

      expect(groups[1].formattedHeaderDate, 'Nov 23, 2026');
      expect(groups[1].dailyNetByCurrency['USD'], closeTo(-10.0, 0.001));
    });

    test('formats 24hr timestamp and full date range labels correctly', () {
      expect(
        format24HourTimestamp(DateTime(2026, 11, 24, 5, 27, 34)),
        '05:27:34 hrs',
      );
      expect(
        formatDateRangeLabel(
          DateTimeRange(
            start: DateTime(2026, 11, 1),
            end: DateTime(2026, 11, 30),
          ),
        ),
        'Nov 01 – Nov 30, 2026',
      );
      expect(
        formatDateRangeLabel(
          DateTimeRange(
            start: DateTime(2025, 12, 15),
            end: DateTime(2026, 1, 15),
          ),
        ),
        'Dec 15, 2025 – Jan 15, 2026',
      );
      expect(formatDateRangeLabel(null), 'All Time');
    });
  });

  group('Tag utilities', () {
    test('appends user tags without duplicating and preserves transfer_pair prefix', () {
      const existing = 'transfer_pair:uuid-123, travel';
      expect(parseVisibleTags(existing), ['travel']);
      expect(
        appendTagToRawString(existing, 'reimbursable'),
        'transfer_pair:uuid-123, travel, reimbursable',
      );
      expect(
        appendTagToRawString(existing, 'TRAVEL'),
        'transfer_pair:uuid-123, travel',
      );
    });
  });
}
