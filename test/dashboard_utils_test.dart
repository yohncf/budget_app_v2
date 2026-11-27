import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:budget_app_v2/core/models/models.dart';
import 'package:budget_app_v2/features/dashboard/dashboard_page.dart';
import 'package:budget_app_v2/features/dashboard/dashboard_utils.dart';

void main() {
  group('Dashboard currency formatting', () {
    test('formats amounts cleanly with no space after dollar sign', () {
      expect(formatDashboardCurrency(3494.62), '\$3,494.62');
      expect(formatDashboardCurrency(-223263.97), '-\$223,263.97');
      expect(formatDashboardCurrency(0), '\$0.00');
      expect(formatDashboardCurrency(1250.5, showPlus: true), '+\$1,250.50');
      expect(
        formatDashboardCurrency(-500.0, currency: 'MXN'),
        '-\$500.00 MXN',
      );
    });

    test('formats compact axis labels cleanly without spaces', () {
      expect(formatCompactAxisCurrency(0), '\$0');
      expect(formatCompactAxisCurrency(500), '\$500');
      expect(formatCompactAxisCurrency(10000), '\$10k');
      expect(formatCompactAxisCurrency(20000), '\$20k');
      expect(formatCompactAxisCurrency(30000), '\$30k');
      expect(formatCompactAxisCurrency(1000000), '\$1M');
    });
  });

  group('Clean Y-axis scaling', () {
    test('produces clean round ticks like \$0, \$10k, \$20k, \$30k instead of \$8.8k / \$17.5k', () {
      final scale22k = computeCleanYAxisScale(22500);
      expect(scale22k.interval, 10000);
      expect(scale22k.maxY, 30000);
      expect(
        scale22k.ticks.map(formatCompactAxisCurrency).toList(),
        ['\$0', '\$10k', '\$20k', '\$30k'],
      );

      final scale31k = computeCleanYAxisScale(31000);
      expect(scale31k.interval, 10000);
      expect(scale31k.maxY, 40000);
      expect(
        scale31k.ticks.map(formatCompactAxisCurrency).toList(),
        ['\$0', '\$10k', '\$20k', '\$30k', '\$40k'],
      );
    });

    test('handles zero and small maxima cleanly', () {
      final zeroScale = computeCleanYAxisScale(0);
      expect(zeroScale.maxY, greaterThan(0));
      expect(zeroScale.interval, greaterThan(0));

      final smallScale = computeCleanYAxisScale(420);
      expect(
        smallScale.ticks.map(formatCompactAxisCurrency).toList(),
        ['\$0', '\$200', '\$400', '\$600'],
      );
    });
  });

  group('Ranked category expenses', () {
    final now = DateTime(2026, 11, 24);
    final startOfMonth = DateTime(2026, 11, 1);

    final catVacation = Category(
      id: 'cat-vac',
      name: 'Vacation',
      type: 'expense',
      createdAt: now,
    );
    final catFlights = Category(
      id: 'cat-flights',
      name: 'Flights',
      type: 'expense',
      parentId: 'cat-vac',
      createdAt: now,
    );
    final catGroceries = Category(
      id: 'cat-groc',
      name: 'Groceries',
      type: 'expense',
      createdAt: now,
    );
    final catTransfer = Category(
      id: 'cat-tr',
      name: 'Transfer',
      type: 'transfer',
      createdAt: now,
    );

    Transaction makeTx({
      required String id,
      required String categoryId,
      required String categoryType,
      required double amount,
      String currency = 'MXN',
      DateTime? date,
      String? tags,
    }) {
      final ts = date ?? now;
      return Transaction(
        id: id,
        accountId: 'acc-1',
        categoryId: categoryId,
        categoryType: categoryType,
        amount: amount,
        currency: currency,
        exchangeRate: 1.0,
        date: ts,
        status: 'cleared',
        isRecurring: false,
        tags: tags,
        createdAt: ts,
      );
    }

    test('ranks categories descending, rolls up subcategories, excludes transfers, and computes percentages', () {
      final txs = [
        makeTx(id: '1', categoryId: 'cat-vac', categoryType: 'expense', amount: -20000.00),
        makeTx(id: '2', categoryId: 'cat-flights', categoryType: 'expense', amount: -1572.33),
        makeTx(id: '3', categoryId: 'cat-groc', categoryType: 'expense', amount: -1554.00),
        makeTx(
          id: '4',
          categoryId: 'cat-tr',
          categoryType: 'transfer',
          amount: -5000.00,
          tags: 'transfer_pair:abc',
        ),
        // Previous month should be excluded
        makeTx(
          id: '5',
          categoryId: 'cat-groc',
          categoryType: 'expense',
          amount: -9999.00,
          date: DateTime(2026, 10, 15),
        ),
      ];

      final ranked = computeRankedCategoryExpenses(
        transactions: txs,
        categories: [catVacation, catFlights, catGroceries, catTransfer],
        startDate: startOfMonth,
      );

      expect(ranked.length, 2);
      expect(ranked[0].category.name, 'Vacation');
      expect(ranked[0].amount, closeTo(21572.33, 0.001));
      expect(ranked[0].percentage.round(), 93);

      expect(ranked[1].category.name, 'Groceries');
      expect(ranked[1].amount, closeTo(1554.00, 0.001));
      expect(ranked[1].percentage.round(), 7);
    });

    test('filters category breakdown by selected currency', () {
      final txs = [
        makeTx(id: '1', categoryId: 'cat-vac', categoryType: 'expense', amount: -1000, currency: 'MXN'),
        makeTx(id: '2', categoryId: 'cat-groc', categoryType: 'expense', amount: -200, currency: 'USD'),
      ];

      final usdOnly = computeRankedCategoryExpenses(
        transactions: txs,
        categories: [catVacation, catGroceries],
        startDate: startOfMonth,
        currencyFilter: 'USD',
      );
      expect(usdOnly.length, 1);
      expect(usdOnly[0].category.name, 'Groceries');
      expect(usdOnly[0].amount, closeTo(200.0, 0.001));
      expect(usdOnly[0].percentage, closeTo(100.0, 0.001));
    });
  });

  group('KPI sub-metric builder', () {
    test('builds account count and currency breakdown cleanly', () {
      final now = DateTime(2026, 11, 24);
      final accs = [
        Account(
          id: 'a1',
          name: 'BBVA',
          type: 'checking',
          institution: 'BBVA',
          currency: 'MXN',
          currentBalance: 1000,
          limit: 0,
          accountGroup: 'liquid_assets',
          status: 'active',
          createdAt: now,
          updatedAt: now,
        ),
        Account(
          id: 'a2',
          name: 'Chase',
          type: 'checking',
          institution: 'Chase',
          currency: 'USD',
          currentBalance: 500,
          limit: 0,
          accountGroup: 'liquid_assets',
          status: 'active',
          createdAt: now,
          updatedAt: now,
        ),
      ];
      expect(
        buildAccountSubMetric(accs, suffixNote: 'Tap + Holding'),
        'Across 2 accounts · MXN / USD · Tap + Holding',
      );
      expect(buildAccountSubMetric([]), 'No active accounts');
    });
  });

  group('Dashboard widget layout smoke tests', () {
    testWidgets('renders KPI row and CategoryExpenseChartCard without render box exceptions', (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      final now = DateTime.now();
      final cat = Category(id: 'c1', name: 'Vacation', type: 'expense', createdAt: now);
      final tx = Transaction(
        id: 't1',
        accountId: 'a1',
        categoryId: 'c1',
        categoryName: 'Vacation',
        categoryType: 'expense',
        amount: -21572.33,
        currency: 'MXN',
        exchangeRate: 1.0,
        date: now,
        description: 'hotel',
        status: 'cleared',
        isRecurring: false,
        createdAt: now,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: Column(
                children: [
                  const IntrinsicHeight(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(
                          child: HoverSummaryCard(
                            label: 'TOTAL CHECKING',
                            value: '\$3,494.62',
                            valueColor: Colors.white,
                            subMetric: 'Across 2 accounts',
                            icon: Icons.account_balance_wallet_outlined,
                            accentColor: Colors.green,
                          ),
                        ),
                        SizedBox(width: 16),
                        Expanded(
                          child: HoverSummaryCard(
                            label: 'NET CHECKING VS CREDIT',
                            value: '-\$223,263.97',
                            valueColor: Colors.redAccent,
                            subMetric: 'Credit exceeds checking',
                            icon: Icons.balance_rounded,
                            accentColor: Colors.redAccent,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        flex: 12,
                        child: CategoryExpenseChartCard(
                          chartTransactions: [tx],
                          categories: [cat],
                          chartRange: 'currentMonth',
                          sideBySide: true,
                          minHeight: 340,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      await tester.pumpAndSettle();
      expect(find.text('TOTAL CHECKING'), findsOneWidget);
      expect(find.text('\$3,494.62'), findsOneWidget);
      expect(find.text('Category Expenses'), findsOneWidget);
      expect(find.text('Vacation'), findsOneWidget);
    });
  });
}
