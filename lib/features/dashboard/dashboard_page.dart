import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:budget_app_v2/core/config/app_colors.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:intl/intl.dart';
import '../../core/models/models.dart';
import '../../core/services/database_service.dart';
import '../transactions/add_transaction_bottom_sheet.dart';
import '../transactions/transaction_detail_drawer.dart';
import '../transactions/transaction_ledger_utils.dart';
import 'dashboard_utils.dart';

class DashboardPage extends StatefulWidget {
  final VoidCallback? onViewAllTransactions;
  final VoidCallback? onDataChanged;

  const DashboardPage({
    super.key,
    this.onViewAllTransactions,
    this.onDataChanged,
  });

  @override
  State<DashboardPage> createState() => DashboardPageState();
}

class DashboardPageState extends State<DashboardPage> {
  final _databaseService = DatabaseService();

  List<Account> _accounts = [];
  List<Transaction> _annualExpensesTransactions = [];
  List<Category> _categories = [];

  // Holds transaction history fetched from the database for the chart window (max 60 days).
  List<Transaction> _chartTransactions = [];
  List<RecurringBudget> _currentMonthRecurringBudgets = [];

  // Chart visualization mode: 'cumulative' shows running total trends, 'daily' shows discrete daily sums.
  String _chartMode = 'daily';

  // Chart time range: '60days' displays last 60 days, 'currentMonth' filters to current calendar month.
  String _chartRange = 'currentMonth';

  // Global currency filter: 'ALL', 'MXN', 'USD', etc.
  String _selectedCurrency = 'ALL';

  bool _isLoading = true;
  bool _showHoldingInChecking = false;

  @override
  void initState() {
    super.initState();
    loadData();
  }

  Future<void> loadData() async {
    setState(() {
      _isLoading = true;
    });
    try {
      final sixtyDaysAgo = DateTime.now().subtract(const Duration(days: 60));
      final now = DateTime.now();

      final results = await Future.wait<dynamic>([
        _databaseService.fetchAccounts(),
        _databaseService.fetchCategories(),
        _databaseService.fetchTransactions(
          startDate: sixtyDaysAgo,
          limit: 1000,
          offset: 0,
        ),
        _databaseService.fetchCurrentMonthRecurringBudgets(),
        _databaseService.fetchTransactionsByCategoryAndMonth('Annual Expenses', now),
      ]);

      final accounts = (results[0] as List<Account>)
          .where((acc) => acc.status != 'archived')
          .toList();
      final categories = results[1] as List<Category>;
      final chartTransactions = List<Transaction>.from(results[2] as List<Transaction>)
        ..sort((a, b) {
          final dateCmp = b.date.compareTo(a.date);
          if (dateCmp != 0) return dateCmp;
          return b.createdAt.compareTo(a.createdAt);
        });
      final currentMonthRecurring = results[3] as List<RecurringBudget>;
      final annualExpenses = results[4] as List<Transaction>;

      if (!mounted) return;
      setState(() {
        _accounts = accounts;
        _chartTransactions = chartTransactions;
        _categories = categories;
        _currentMonthRecurringBudgets = currentMonthRecurring;
        _annualExpensesTransactions = annualExpenses;
      });
    } catch (e) {
      debugPrint('Error loading dashboard data: $e');
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  List<String> get _availableCurrencies {
    final set = <String>{};
    for (final acc in _accounts) {
      if (acc.currency.trim().isNotEmpty) set.add(acc.currency.toUpperCase());
    }
    for (final tx in _chartTransactions) {
      if (tx.currency.trim().isNotEmpty) set.add(tx.currency.toUpperCase());
    }
    final list = set.toList()
      ..sort((a, b) {
        const order = {'MXN': 0, 'USD': 1};
        final oa = order[a] ?? 99;
        final ob = order[b] ?? 99;
        if (oa != ob) return oa.compareTo(ob);
        return a.compareTo(b);
      });
    return ['ALL', ...list];
  }

  List<Account> get _filteredAccounts {
    if (_selectedCurrency == 'ALL') return _accounts;
    return _accounts
        .where((acc) => acc.currency.toUpperCase() == _selectedCurrency)
        .toList();
  }

  List<Transaction> get _filteredTransactions {
    if (_selectedCurrency == 'ALL') return _chartTransactions;
    return _chartTransactions
        .where((tx) => tx.currency.toUpperCase() == _selectedCurrency)
        .toList();
  }

  List<Transaction> get _filteredAnnualExpenses {
    if (_selectedCurrency == 'ALL') return _annualExpensesTransactions;
    return _annualExpensesTransactions
        .where((tx) => tx.currency.toUpperCase() == _selectedCurrency)
        .toList();
  }

  double get _totalAnnualExpenses {
    return _filteredAnnualExpenses.fold(0.0, (sum, tx) => sum + tx.amount.abs());
  }

  Future<void> _refreshRecurringBudgets() async {
    try {
      final currentMonthRecurring = await _databaseService.fetchCurrentMonthRecurringBudgets();
      if (!mounted) return;
      setState(() {
        _currentMonthRecurringBudgets = currentMonthRecurring;
      });
    } catch (e) {
      debugPrint('Error refreshing recurring budgets: $e');
    }
  }

  Future<void> _markAsPaid(RecurringBudget budget) async {
    try {
      await _databaseService.markRecurringBudgetAsPaid(budget);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${budget.categoryName ?? "Expense"} marked as paid! Next due date advanced.'),
            backgroundColor: AppColors.ledgerSurface,
          ),
        );
      }
      await _refreshRecurringBudgets();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error marking as paid: $e'),
            backgroundColor: AppColors.ledgerExpense,
          ),
        );
      }
    }
  }

  Future<void> _selectNextDueDate(RecurringBudget budget, BuildContext pickerContext) async {
    final DateTime? picked = await showDatePicker(
      context: pickerContext,
      initialDate: budget.nextDueDate ?? DateTime.now(),
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
      builder: (context, child) {
        return Theme(
          data: Theme.of(context).copyWith(
            colorScheme: const ColorScheme.dark(
              primary: AppColors.ledgerLime,
              onPrimary: AppColors.ledgerBackground,
              surface: AppColors.ledgerSurface,
              onSurface: Colors.white,
            ),
          ),
          child: child!,
        );
      },
    );

    if (picked != null) {
      try {
        await _databaseService.updateRecurringBudgetNextDueDate(budget.id, picked);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Next due date updated successfully!'),
              backgroundColor: AppColors.ledgerSurface,
            ),
          );
        }
        await _refreshRecurringBudgets();
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Error updating next due date: $e'),
              backgroundColor: AppColors.ledgerExpense,
            ),
          );
        }
      }
    }
  }

  void _openAddTransaction() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => AddTransactionBottomSheet(
        onSaved: () {
          loadData();
          widget.onDataChanged?.call();
        },
      ),
    );
  }

  void _openTransactionDetail(Transaction tx) {
    TransactionDetailDrawer.show(
      context,
      transaction: tx,
      categories: _categories,
      accounts: _accounts,
      onSaved: () {
        loadData();
        widget.onDataChanged?.call();
      },
    );
  }

  // --- KPI METRICS ---

  String get _checkingCardTitle => _showHoldingInChecking ? 'CHECKING + HOLDING' : 'TOTAL CHECKING';

  List<Account> get _checkingAccountsList {
    final base = _filteredAccounts
        .where((acc) => acc.type == 'checking' && acc.name.toLowerCase() != 'holding')
        .toList();
    if (_showHoldingInChecking) {
      final holding = _filteredAccounts.where((acc) => acc.name.toLowerCase() == 'holding');
      base.addAll(holding);
    }
    return base;
  }

  bool get _hasHoldingAccount {
    return _filteredAccounts.any((acc) => acc.name.toLowerCase() == 'holding');
  }

  double get _totalChecking {
    return _checkingAccountsList.fold(0.0, (sum, acc) => sum + acc.currentBalance);
  }

  List<Account> get _creditCardAccountsList {
    return _filteredAccounts.where((acc) => acc.type == 'credit_card').toList();
  }

  double get _totalCreditCard {
    return _creditCardAccountsList.fold(0.0, (sum, acc) => sum + acc.currentBalance);
  }

  double get _checkingMinusCreditCard => _totalChecking - _totalCreditCard;

  List<Account> get _retirementAccountsList {
    return _filteredAccounts.where((acc) => acc.accountGroup == 'retirement').toList();
  }

  double get _totalRetirement {
    return _retirementAccountsList.fold(0.0, (sum, acc) => sum + acc.currentBalance);
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Scaffold(
        backgroundColor: AppColors.ledgerBackground,
        body: Center(
          child: CircularProgressIndicator(
            valueColor: AlwaysStoppedAnimation<Color>(AppColors.ledgerLime),
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: AppColors.ledgerBackground,
      body: LayoutBuilder(
        builder: (context, viewport) {
          final isWide = viewport.maxWidth >= 900;
          final horizontalPad = isWide ? 24.0 : 16.0;

          return SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(horizontalPad, isWide ? 24 : 16, horizontalPad, 36),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1200),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // 1. Header & Global Context Controls
                    _buildDashboardHeader(isWide),
                    const SizedBox(height: 20),

                    // 2. KPI Summary Cards (Strictly aligned to container width)
                    _buildKpiRow(),
                    const SizedBox(height: 20),

                    // 3. Cash Flow Overview Chart
                    _buildCashFlowCard(),
                    const SizedBox(height: 20),

                    // 4. Bottom 2-Column Split Grid (1.2fr Category Expenses : 1fr Recent Transactions)
                    _buildBottomSplitSection(),
                    const SizedBox(height: 20),

                    // 5. Expected Recurring Expenses
                    CurrentMonthRecurringExpensesCard(
                      recurringBudgets: _currentMonthRecurringBudgets,
                      onPaid: _markAsPaid,
                      onEditDueDate: _selectNextDueDate,
                    ),
                    const SizedBox(height: 20),

                    // 6. Annual Expenses Activity
                    _buildAnnualExpensesCard(),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildDashboardHeader(bool isWide) {
    final currencies = _availableCurrencies;
    final monthLabel = _chartRange == 'currentMonth'
        ? DateFormat('MMM yyyy').format(DateTime.now())
        : 'Last 60 Days';

    final currencySelector = Container(
      height: 36,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: AppColors.ledgerSurface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.ledgerBorder),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: currencies.map((curr) {
          final isSelected = _selectedCurrency == curr;
          return GestureDetector(
            onTap: () => setState(() => _selectedCurrency = curr),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: isSelected
                    ? AppColors.ledgerLime.withValues(alpha: 0.16)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(7),
                border: Border.all(
                  color: isSelected ? AppColors.ledgerLime : Colors.transparent,
                ),
              ),
              child: Text(
                curr == 'ALL' ? 'All' : curr,
                style: TextStyle(
                  color: isSelected ? AppColors.ledgerLimeBright : AppColors.ledgerMutedText,
                  fontSize: 12,
                  fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );

    final dateContextPill = InkWell(
      onTap: () {
        setState(() {
          _chartRange = _chartRange == 'currentMonth' ? '60days' : 'currentMonth';
        });
      },
      borderRadius: BorderRadius.circular(10),
      child: Container(
        height: 36,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: AppColors.ledgerSurface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: AppColors.ledgerBorder),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.calendar_today_outlined,
              size: 14,
              color: AppColors.ledgerLimeBright,
            ),
            const SizedBox(width: 7),
            Text(
              monthLabel,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );

    final addButton = SizedBox(
      height: 36,
      child: ElevatedButton.icon(
        onPressed: _openAddTransaction,
        style: ElevatedButton.styleFrom(
          backgroundColor: AppColors.ledgerLime,
          foregroundColor: AppColors.ledgerBackground,
          elevation: 0,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
        icon: const Icon(Icons.add_rounded, size: 17),
        label: const Text(
          'Add Transaction',
          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
        ),
      ),
    );

    if (isWide) {
      return Row(
        children: [
          const Text(
            'Dashboard',
            style: TextStyle(
              color: Colors.white,
              fontSize: 24,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.4,
            ),
          ),
          const Spacer(),
          if (currencies.length > 2) ...[
            currencySelector,
            const SizedBox(width: 10),
          ],
          dateContextPill,
          const SizedBox(width: 10),
          addButton,
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text(
              'Dashboard',
              style: TextStyle(
                color: Colors.white,
                fontSize: 22,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.3,
              ),
            ),
            addButton,
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            dateContextPill,
            if (currencies.length > 2) currencySelector,
          ],
        ),
      ],
    );
  }

  Widget _buildKpiRow() {
    final currencySuffix = _selectedCurrency == 'ALL' ? null : _selectedCurrency;
    final netBalance = _checkingMinusCreditCard;

    final cards = <Widget>[
      HoverSummaryCard(
        label: _checkingCardTitle,
        value: formatDashboardCurrency(_totalChecking, currency: currencySuffix),
        valueColor: const Color(0xFFFAFAFA),
        subMetric: buildAccountSubMetric(
          _checkingAccountsList,
          suffixNote: _hasHoldingAccount
              ? (_showHoldingInChecking ? 'Incl. Holding' : 'Tap + Holding')
              : null,
        ),
        icon: Icons.account_balance_wallet_outlined,
        accentColor: AppColors.ledgerLimeBright,
        onTap: _hasHoldingAccount
            ? () {
                setState(() {
                  _showHoldingInChecking = !_showHoldingInChecking;
                });
              }
            : null,
      ),
      HoverSummaryCard(
        label: 'CREDIT CARD DEBT',
        value: formatDashboardCurrency(_totalCreditCard, currency: currencySuffix),
        valueColor: _totalCreditCard > 0 ? AppColors.ledgerExpense : const Color(0xFFFAFAFA),
        subMetric: buildAccountSubMetric(_creditCardAccountsList),
        icon: Icons.credit_card_outlined,
        accentColor: AppColors.ledgerExpense,
      ),
      HoverSummaryCard(
        label: 'NET CHECKING VS CREDIT',
        value: formatDashboardCurrency(
          netBalance,
          showPlus: netBalance > 0,
          currency: currencySuffix,
        ),
        valueColor: netBalance < 0 ? AppColors.ledgerExpense : AppColors.ledgerIncome,
        subMetric: netBalance < 0
            ? 'Credit exceeds checking'
            : 'Positive liquid buffer',
        icon: Icons.balance_rounded,
        accentColor: netBalance < 0 ? AppColors.ledgerExpense : AppColors.ledgerIncome,
      ),
      HoverSummaryCard(
        label: 'RETIREMENT SAVINGS',
        value: formatDashboardCurrency(_totalRetirement, currency: currencySuffix),
        valueColor: const Color(0xFFFAFAFA),
        subMetric: buildAccountSubMetric(_retirementAccountsList),
        icon: Icons.trending_up_rounded,
        accentColor: const Color(0xFF38BDF8),
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= 900) {
          // Strict 4-column flex grid aligned to exact container width
          return IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (int i = 0; i < cards.length; i++) ...[
                  if (i > 0) const SizedBox(width: 16),
                  Expanded(child: cards[i]),
                ],
              ],
            ),
          );
        }
        if (constraints.maxWidth >= 540) {
          return Column(
            children: [
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: cards[0]),
                    const SizedBox(width: 14),
                    Expanded(child: cards[1]),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: cards[2]),
                    const SizedBox(width: 14),
                    Expanded(child: cards[3]),
                  ],
                ),
              ),
            ],
          );
        }
        return Column(
          children: [
            for (int i = 0; i < cards.length; i++) ...[
              if (i > 0) const SizedBox(height: 12),
              cards[i],
            ],
          ],
        );
      },
    );
  }

  Widget _buildCashFlowCard() {
    final isCurrentMonth = _chartRange == 'currentMonth';
    return Container(
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: AppColors.ledgerSurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.ledgerBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final isWide = constraints.maxWidth >= 680;
              final titleBlock = Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Cash Flow Overview',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    isCurrentMonth
                        ? 'Checking Income vs Credit Card Expenses (${DateFormat('MMMM yyyy').format(DateTime.now())})'
                        : 'Checking Income vs Credit Card Expenses (Last 60 Days)',
                    style: const TextStyle(
                      color: AppColors.ledgerMutedText,
                      fontSize: 12,
                    ),
                  ),
                ],
              );

              final controls = Wrap(
                spacing: 10,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _buildSegmentedControl(
                    selectedValue: _chartRange,
                    options: const [
                      ('60days', '60 Days'),
                      ('currentMonth', 'This Month'),
                    ],
                    onChanged: (val) => setState(() => _chartRange = val),
                  ),
                  _buildSegmentedControl(
                    selectedValue: _chartMode,
                    options: const [
                      ('cumulative', 'Cumulative'),
                      ('daily', 'Daily'),
                    ],
                    onChanged: (val) => setState(() => _chartMode = val),
                  ),
                ],
              );

              if (isWide) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(child: titleBlock),
                    const SizedBox(width: 16),
                    controls,
                  ],
                );
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  titleBlock,
                  const SizedBox(height: 12),
                  controls,
                ],
              );
            },
          ),
          const SizedBox(height: 14),
          // Inline Legend Row
          Wrap(
            spacing: 18,
            runSpacing: 6,
            children: [
              _buildLegendIndicator('Checking Income', AppColors.ledgerLimeBright),
              _buildLegendIndicator('CC Expenses', AppColors.lavenderPurple),
            ],
          ),
          const SizedBox(height: 20),
          SizedBox(
            height: 250,
            child: LineChart(_getMainChartData()),
          ),
        ],
      ),
    );
  }

  Widget _buildLegendIndicator(String label, Color color) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(3),
          ),
        ),
        const SizedBox(width: 6),
        Text(
          label,
          style: const TextStyle(
            color: AppColors.ledgerMutedText,
            fontSize: 12,
            fontWeight: FontWeight.w500,
          ),
        ),
      ],
    );
  }

  /// Unified segmented toggle pill styled consistently with the app's lime-green accent.
  Widget _buildSegmentedControl({
    required String selectedValue,
    required List<(String, String)> options,
    required ValueChanged<String> onChanged,
  }) {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: AppColors.ledgerBackground,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.ledgerBorder),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: options.map((opt) {
          final isSelected = selectedValue == opt.$1;
          return GestureDetector(
            onTap: () => onChanged(opt.$1),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: isSelected
                    ? AppColors.ledgerLime.withValues(alpha: 0.16)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(7),
                border: Border.all(
                  color: isSelected ? AppColors.ledgerLime : Colors.transparent,
                ),
              ),
              child: Text(
                opt.$2,
                style: TextStyle(
                  color: isSelected ? AppColors.ledgerLimeBright : AppColors.ledgerMutedText,
                  fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                  fontSize: 12,
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  LineChartData _getMainChartData() {
    final today = DateTime.now();
    final DateTime startDate;
    final int daysCount;

    if (_chartRange == 'currentMonth') {
      startDate = DateTime(today.year, today.month, 1);
      daysCount = DateTime(today.year, today.month + 1, 0).day;
    } else {
      startDate = DateTime(today.year, today.month, today.day)
          .subtract(const Duration(days: 59));
      daysCount = 60;
    }

    final dailyIncome = List<double>.filled(daysCount, 0.0);
    final dailyExpenses = List<double>.filled(daysCount, 0.0);
    final accountById = {for (final a in _filteredAccounts) a.id: a};

    for (final tx in _filteredTransactions) {
      final account = accountById[tx.accountId];
      if (account == null) continue;

      final local = tx.date.toLocal();
      final txNormalized = DateTime(local.year, local.month, local.day);
      final dayIndex = txNormalized.difference(startDate).inDays;

      if (dayIndex >= 0 && dayIndex < daysCount) {
        if (isTransferTransaction(tx)) continue;
        if (account.type == 'checking') {
          if (tx.categoryType == 'income' ||
              tx.categoryType == 'reimbursement' ||
              tx.amount > 0) {
            dailyIncome[dayIndex] += tx.amount.abs();
          }
        } else if (account.type == 'credit_card') {
          if (tx.categoryType == 'expense' ||
              tx.categoryType == 'tax' ||
              tx.amount < 0) {
            dailyExpenses[dayIndex] += tx.amount.abs();
          }
        }
      }
    }

    final List<double> incomePoints;
    final List<double> expensePoints;

    if (_chartMode == 'cumulative') {
      incomePoints = List<double>.filled(daysCount, 0.0);
      expensePoints = List<double>.filled(daysCount, 0.0);
      double runInc = 0.0;
      double runExp = 0.0;
      for (int i = 0; i < daysCount; i++) {
        runInc += dailyIncome[i];
        runExp += dailyExpenses[i];
        incomePoints[i] = runInc;
        expensePoints[i] = runExp;
      }
    } else {
      incomePoints = dailyIncome;
      expensePoints = dailyExpenses;
    }

    final incomeSpots = <FlSpot>[];
    final expenseSpots = <FlSpot>[];
    for (int i = 0; i < daysCount; i++) {
      incomeSpots.add(FlSpot(i.toDouble(), incomePoints[i]));
      expenseSpots.add(FlSpot(i.toDouble(), expensePoints[i]));
    }

    final maxIncome = incomePoints.isEmpty ? 0.0 : incomePoints.reduce(math.max);
    final maxExpense = expensePoints.isEmpty ? 0.0 : expensePoints.reduce(math.max);
    final maxVal = math.max(maxIncome, maxExpense);
    final yScale = computeCleanYAxisScale(maxVal, targetTicks: 4);

    return LineChartData(
      clipData: const FlClipData.all(),
      gridData: FlGridData(
        show: true,
        drawVerticalLine: false,
        horizontalInterval: yScale.interval,
        getDrawingHorizontalLine: (value) => const FlLine(
          color: AppColors.ledgerBorder,
          strokeWidth: 1,
        ),
      ),
      lineTouchData: LineTouchData(
        enabled: true,
        handleBuiltInTouches: true,
        getTouchedSpotIndicator: (barData, spotIndexes) {
          return spotIndexes.map((spotIndex) {
            final lineColor = barData.color ?? AppColors.ledgerLimeBright;
            return TouchedSpotIndicatorData(
              const FlLine(
                color: Color(0x40FFFFFF),
                strokeWidth: 1,
                dashArray: [4, 4],
              ),
              FlDotData(
                show: true,
                getDotPainter: (spot, percent, bar, index) => FlDotCirclePainter(
                  radius: 4.5,
                  color: lineColor,
                  strokeWidth: 2,
                  strokeColor: AppColors.ledgerBackground,
                ),
              ),
            );
          }).toList();
        },
        touchTooltipData: LineTouchTooltipData(
          getTooltipColor: (_) => const Color(0xFF18181D),
          tooltipBorder: const BorderSide(color: AppColors.ledgerBorder, width: 1),
          tooltipBorderRadius: const BorderRadius.all(Radius.circular(10)),
          tooltipPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          fitInsideHorizontally: true,
          fitInsideVertically: true,
          getTooltipItems: (List<LineBarSpot> touchedSpots) {
            if (touchedSpots.isEmpty) return [];
            final dayIndex = touchedSpots.first.x.toInt().clamp(0, daysCount - 1);
            final date = startDate.add(Duration(days: dayIndex));
            final dateStr = DateFormat('MMM dd, yyyy').format(date);
            final incVal = incomePoints[dayIndex];
            final expVal = expensePoints[dayIndex];
            final netVal = incVal - expVal;
            final netColor = netVal >= 0 ? AppColors.ledgerIncome : AppColors.ledgerExpense;

            return touchedSpots.asMap().entries.map((entry) {
              final idx = entry.key;
              final barSpot = entry.value;
              if (idx == 0) {
                return LineTooltipItem(
                  '$dateStr\n',
                  const TextStyle(
                    color: AppColors.ledgerMutedText,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                  textAlign: TextAlign.left,
                  children: [
                    const TextSpan(
                      text: 'Income: ',
                      style: TextStyle(color: AppColors.ledgerMutedText, fontSize: 11.5),
                    ),
                    TextSpan(
                      text: '${formatDashboardCurrency(incVal)}\n',
                      style: const TextStyle(
                        color: AppColors.ledgerLimeBright,
                        fontWeight: FontWeight.w700,
                        fontSize: 12,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                    const TextSpan(
                      text: 'CC Expenses: ',
                      style: TextStyle(color: AppColors.ledgerMutedText, fontSize: 11.5),
                    ),
                    TextSpan(
                      text: '${formatDashboardCurrency(expVal)}\n',
                      style: const TextStyle(
                        color: AppColors.lavenderPurple,
                        fontWeight: FontWeight.w700,
                        fontSize: 12,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                    const TextSpan(
                      text: 'Net: ',
                      style: TextStyle(color: AppColors.ledgerMutedText, fontSize: 11.5),
                    ),
                    TextSpan(
                      text: formatDashboardCurrency(netVal, showPlus: netVal > 0),
                      style: TextStyle(
                        color: netColor,
                        fontWeight: FontWeight.w700,
                        fontSize: 12,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                );
              }
              // Return null for subsequent spots so the single unified tooltip shows all 3 values cleanly
              return barSpot.barIndex == -1
                  ? const LineTooltipItem('', TextStyle())
                  : null;
            }).toList();
          },
        ),
      ),
      titlesData: FlTitlesData(
        show: true,
        rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
        topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
        bottomTitles: AxisTitles(
          sideTitles: SideTitles(
            showTitles: true,
            reservedSize: 28,
            interval: 1,
            getTitlesWidget: (value, meta) {
              final dayIndex = value.toInt();
              if (dayIndex < 0 || dayIndex >= daysCount) return const SizedBox.shrink();
              final bool shouldShow;
              if (daysCount == 60) {
                shouldShow = dayIndex == 0 ||
                    dayIndex == 15 ||
                    dayIndex == 30 ||
                    dayIndex == 45 ||
                    dayIndex == 59;
              } else {
                shouldShow = dayIndex == 0 ||
                    dayIndex == 7 ||
                    dayIndex == 14 ||
                    dayIndex == 21 ||
                    dayIndex == daysCount - 1;
              }
              if (!shouldShow) return const SizedBox.shrink();
              final date = startDate.add(Duration(days: dayIndex));
              return SideTitleWidget(
                meta: meta,
                space: 8,
                child: Text(
                  DateFormat('MM/dd').format(date),
                  style: const TextStyle(
                    color: AppColors.ledgerMutedText,
                    fontSize: 10.5,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
              );
            },
          ),
        ),
        leftTitles: AxisTitles(
          sideTitles: SideTitles(
            showTitles: true,
            interval: yScale.interval,
            reservedSize: 50,
            getTitlesWidget: (value, meta) {
              if (value < -0.01 || value > yScale.maxY + 0.01) {
                return const SizedBox.shrink();
              }
              // Only render labels aligned with our clean interval steps
              final stepMultiple = (value / yScale.interval).round();
              if ((value - stepMultiple * yScale.interval).abs() > yScale.interval * 0.05) {
                return const SizedBox.shrink();
              }
              return SideTitleWidget(
                meta: meta,
                space: 8,
                child: Text(
                  formatCompactAxisCurrency(value),
                  style: const TextStyle(
                    color: AppColors.ledgerMutedText,
                    fontSize: 10.5,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                  textAlign: TextAlign.right,
                ),
              );
            },
          ),
        ),
      ),
      borderData: FlBorderData(
        show: true,
        border: const Border(
          bottom: BorderSide(color: AppColors.ledgerBorder, width: 1),
        ),
      ),
      minX: 0,
      maxX: (daysCount - 1).toDouble(),
      minY: 0,
      maxY: yScale.maxY,
      lineBarsData: [
        LineChartBarData(
          spots: incomeSpots,
          isCurved: true,
          curveSmoothness: 0.22,
          preventCurveOverShooting: true,
          preventCurveOvershootingThreshold: 0.0,
          color: AppColors.ledgerLimeBright,
          barWidth: 2.6,
          isStrokeCapRound: true,
          dotData: FlDotData(
            show: true,
            checkToShowDot: (spot, barData) => _chartMode == 'daily' && spot.y > 0,
            getDotPainter: (spot, percent, barData, index) => FlDotCirclePainter(
              radius: 3.0,
              color: AppColors.ledgerLimeBright,
              strokeWidth: 1.5,
              strokeColor: AppColors.ledgerSurface,
            ),
          ),
          belowBarData: BarAreaData(
            show: true,
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                AppColors.ledgerLimeBright.withValues(alpha: 0.16),
                AppColors.ledgerLimeBright.withValues(alpha: 0.0),
              ],
            ),
          ),
        ),
        LineChartBarData(
          spots: expenseSpots,
          isCurved: true,
          curveSmoothness: 0.22,
          preventCurveOverShooting: true,
          preventCurveOvershootingThreshold: 0.0,
          color: AppColors.lavenderPurple,
          barWidth: 2.6,
          isStrokeCapRound: true,
          dotData: FlDotData(
            show: true,
            checkToShowDot: (spot, barData) => _chartMode == 'daily' && spot.y > 0,
            getDotPainter: (spot, percent, barData, index) => FlDotCirclePainter(
              radius: 3.0,
              color: AppColors.lavenderPurple,
              strokeWidth: 1.5,
              strokeColor: AppColors.ledgerSurface,
            ),
          ),
          belowBarData: BarAreaData(
            show: true,
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                AppColors.lavenderPurple.withValues(alpha: 0.18),
                AppColors.lavenderPurple.withValues(alpha: 0.0),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// 2-Column Split Grid (1.2fr Category Expenses : 1fr Recent Transactions Mini-Ledger)
  Widget _buildBottomSplitSection() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final isSplit = constraints.maxWidth >= 900;
        final donutSideBySide = isSplit || constraints.maxWidth >= 500;
        final minCardHeight = isSplit ? 340.0 : 0.0;

        final categoryCard = CategoryExpenseChartCard(
          chartTransactions: _filteredTransactions,
          categories: _categories,
          chartRange: _chartRange,
          currencyFilter: _selectedCurrency,
          sideBySide: donutSideBySide,
          minHeight: minCardHeight,
        );

        final recentCard = _RecentTransactionsCard(
          transactions: _filteredTransactions.take(5).toList(),
          onViewAll: widget.onViewAllTransactions,
          onTapTransaction: _openTransactionDetail,
          minHeight: minCardHeight,
        );

        if (isSplit) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: 12, child: categoryCard),
              const SizedBox(width: 20),
              Expanded(flex: 10, child: recentCard),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            categoryCard,
            const SizedBox(height: 20),
            recentCard,
          ],
        );
      },
    );
  }

  Widget _buildAnnualExpensesCard() {
    final txs = _filteredAnnualExpenses;
    final currencySuffix = _selectedCurrency == 'ALL' ? null : _selectedCurrency;

    return Container(
      decoration: BoxDecoration(
        color: AppColors.ledgerSurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.ledgerBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.all(20),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'ANNUAL EXPENSES · THIS MONTH',
                      style: TextStyle(
                        color: AppColors.ledgerMutedText,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.8,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      formatDashboardCurrency(_totalAnnualExpenses, currency: currencySuffix),
                      style: const TextStyle(
                        color: Color(0xFFFAFAFA),
                        fontSize: 22,
                        fontWeight: FontWeight.w700,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: AppColors.ledgerBackground,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: AppColors.ledgerBorder),
                  ),
                  child: Text(
                    '${txs.length} ${txs.length == 1 ? 'Transaction' : 'Transactions'}',
                    style: const TextStyle(
                      color: AppColors.ledgerMutedText,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const Divider(color: AppColors.ledgerBorder, height: 1),
          txs.isEmpty
              ? const Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(
                    child: Text(
                      'No transactions found for "Annual Expenses" this month.',
                      style: TextStyle(color: AppColors.ledgerMutedText, fontSize: 13),
                    ),
                  ),
                )
              : ListView.separated(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: txs.length,
                  separatorBuilder: (_, _) =>
                      const Divider(color: AppColors.ledgerBorder, height: 1),
                  itemBuilder: (context, index) {
                    final tx = txs[index];
                    final isIncome = tx.amount > 0;
                    return InkWell(
                      onTap: () => _openTransactionDetail(tx),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                        child: Row(
                          children: [
                            Container(
                              width: 32,
                              height: 32,
                              decoration: BoxDecoration(
                                color: (isIncome
                                        ? AppColors.ledgerIncome
                                        : AppColors.ledgerExpense)
                                    .withValues(alpha: 0.14),
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                isIncome
                                    ? Icons.south_west_rounded
                                    : Icons.north_east_rounded,
                                size: 16,
                                color: isIncome
                                    ? AppColors.ledgerIncome
                                    : AppColors.ledgerExpense,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    formatDisplayDescription(tx.description),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '${tx.accountName ?? "Account"} • ${DateFormat('MMM dd, yyyy').format(tx.date.toLocal())}',
                                    style: const TextStyle(
                                      color: AppColors.ledgerMutedText,
                                      fontSize: 11.5,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 12),
                            Text(
                              formatDashboardCurrency(
                                tx.amount,
                                showPlus: isIncome,
                              ),
                              style: TextStyle(
                                color: isIncome
                                    ? AppColors.ledgerIncome
                                    : AppColors.ledgerExpense,
                                fontWeight: FontWeight.w700,
                                fontSize: 14,
                                fontFeatures: const [FontFeature.tabularFigures()],
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ],
      ),
    );
  }
}

/// Inverted-hierarchy KPI summary card:
/// - Small, muted uppercase label (`12px`, `#A1A1AA`)
/// - Large, bold tabular hero value (`24-26px`, `#FAFAFA` or semantic color)
/// - Compact sub-metric footer to eliminate dead vertical space
class HoverSummaryCard extends StatefulWidget {
  final String label;
  final String value;
  final Color valueColor;
  final String subMetric;
  final IconData icon;
  final Color accentColor;
  final VoidCallback? onTap;

  const HoverSummaryCard({
    super.key,
    required this.label,
    required this.value,
    required this.valueColor,
    required this.subMetric,
    required this.icon,
    required this.accentColor,
    this.onTap,
  });

  @override
  State<HoverSummaryCard> createState() => _HoverSummaryCardState();
}

class _HoverSummaryCardState extends State<HoverSummaryCard> {
  bool _isHovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _isHovered = true),
      onExit: (_) => setState(() => _isHovered = false),
      cursor: widget.onTap != null ? SystemMouseCursors.click : SystemMouseCursors.basic,
      child: GestureDetector(
        onTap: widget.onTap,
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: _isHovered ? AppColors.ledgerRowHover : AppColors.ledgerSurface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: _isHovered
                  ? AppColors.ledgerLime.withValues(alpha: 0.45)
                  : AppColors.ledgerBorder,
              width: 1,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            mainAxisSize: MainAxisSize.min,
            children: [
              // Top Row: Small muted uppercase label + subtle icon badge
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Text(
                      widget.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.ledgerMutedText,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.6,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: widget.accentColor.withValues(alpha: 0.12),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: widget.accentColor.withValues(alpha: 0.25),
                      ),
                    ),
                    child: Icon(
                      widget.icon,
                      color: widget.accentColor,
                      size: 16,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),

              // Hero Figure: Large, bold, tabular-nums
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  widget.value,
                  style: TextStyle(
                    color: widget.valueColor,
                    fontSize: 25,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.5,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              const SizedBox(height: 8),

              // Compact Sub-Metric
              Text(
                widget.subMetric,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: AppColors.ledgerMutedText.withValues(alpha: 0.85),
                  fontSize: 11.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Compact Category Expenses Card:
/// Left side: compact donut ring with TOTAL EXPENSES + dollar sum centered inside.
/// Right side: ranked breakdown legend (Category Name, Dollar Amount, % share).
class CategoryExpenseChartCard extends StatefulWidget {
  final List<Transaction> chartTransactions;
  final List<Category> categories;
  final String chartRange;
  final String currencyFilter;
  final bool sideBySide;
  final double minHeight;

  const CategoryExpenseChartCard({
    super.key,
    required this.chartTransactions,
    required this.categories,
    required this.chartRange,
    this.currencyFilter = 'ALL',
    this.sideBySide = true,
    this.minHeight = 0.0,
  });

  @override
  State<CategoryExpenseChartCard> createState() => _CategoryExpenseChartCardState();
}

class _CategoryExpenseChartCardState extends State<CategoryExpenseChartCard> {
  int _hoveredIndex = -1;

  @override
  Widget build(BuildContext context) {
    final today = DateTime.now();
    final startDate = widget.chartRange == 'currentMonth'
        ? DateTime(today.year, today.month, 1)
        : DateTime(today.year, today.month, today.day).subtract(const Duration(days: 59));

    final segments = computeRankedCategoryExpenses(
      transactions: widget.chartTransactions,
      categories: widget.categories,
      startDate: startDate,
      currencyFilter: widget.currencyFilter,
    );

    final totalSum = segments.fold(0.0, (sum, s) => sum + s.amount);
    final subtitle = widget.chartRange == 'currentMonth'
        ? 'Distribution (${DateFormat('MMMM yyyy').format(today)})'
        : 'Distribution (Last 60 Days)';

    final activeIndex =
        (_hoveredIndex >= 0 && _hoveredIndex < segments.length) ? _hoveredIndex : -1;
    final activeSegment = activeIndex != -1 ? segments[activeIndex] : null;

    return Container(
      constraints: widget.minHeight > 0
          ? BoxConstraints(minHeight: widget.minHeight)
          : null,
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: AppColors.ledgerSurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.ledgerBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Category Expenses',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: const TextStyle(
                      color: AppColors.ledgerMutedText,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
              if (segments.isNotEmpty)
                Text(
                  '${segments.length} ${segments.length == 1 ? 'category' : 'categories'}',
                  style: const TextStyle(
                    color: AppColors.ledgerMutedText,
                    fontSize: 11.5,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 20),
          if (totalSum <= 0)
            const SizedBox(
              height: 180,
              child: Center(
                child: Text(
                  'No expenses recorded in this period.',
                  style: TextStyle(color: AppColors.ledgerMutedText, fontSize: 13),
                ),
              ),
            )
          else if (widget.sideBySide)
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                _buildCompactDonut(
                  segments: segments,
                  totalSum: totalSum,
                  activeIndex: activeIndex,
                  activeSegment: activeSegment,
                ),
                const SizedBox(width: 22),
                Expanded(
                  child: _buildRankedLegend(
                    segments: segments,
                    activeIndex: activeIndex,
                  ),
                ),
              ],
            )
          else
            Column(
              children: [
                Center(
                  child: _buildCompactDonut(
                    segments: segments,
                    totalSum: totalSum,
                    activeIndex: activeIndex,
                    activeSegment: activeSegment,
                  ),
                ),
                const SizedBox(height: 18),
                _buildRankedLegend(
                  segments: segments,
                  activeIndex: activeIndex,
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildCompactDonut({
    required List<RankedCategoryExpense> segments,
    required double totalSum,
    required int activeIndex,
    required RankedCategoryExpense? activeSegment,
  }) {
    const double donutSize = 188;
    return SizedBox(
      width: donutSize,
      height: donutSize,
      child: MouseRegion(
        onExit: (_) => setState(() => _hoveredIndex = -1),
        child: Stack(
          alignment: Alignment.center,
          children: [
            PieChart(
              PieChartData(
                pieTouchData: PieTouchData(
                  touchCallback: (event, response) {
                    setState(() {
                      if (!event.isInterestedForInteractions ||
                          response == null ||
                          response.touchedSection == null) {
                        _hoveredIndex = -1;
                        return;
                      }
                      _hoveredIndex = response.touchedSection!.touchedSectionIndex;
                    });
                  },
                ),
                borderData: FlBorderData(show: false),
                sectionsSpace: 2.5,
                centerSpaceRadius: 62,
                startDegreeOffset: -90,
                sections: List.generate(segments.length, (i) {
                  final seg = segments[i];
                  final isHighlighted = i == activeIndex;
                  final dimmed = activeIndex != -1 && !isHighlighted;
                  return PieChartSectionData(
                    color: dimmed ? seg.color.withValues(alpha: 0.35) : seg.color,
                    value: seg.amount,
                    title: '',
                    radius: isHighlighted ? 26 : 21,
                  );
                }),
              ),
            ),
            SizedBox(
              width: 112,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: activeSegment != null
                    ? [
                        Text(
                          activeSegment.category.name.toUpperCase(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: activeSegment.color,
                            fontSize: 9.5,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.8,
                          ),
                        ),
                        const SizedBox(height: 3),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            formatDashboardCurrency(activeSegment.amount),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${activeSegment.percentage.round()}%',
                          style: const TextStyle(
                            color: AppColors.ledgerMutedText,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ]
                    : [
                        const Text(
                          'TOTAL EXPENSES',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: AppColors.ledgerMutedText,
                            fontSize: 9,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 0.9,
                          ),
                        ),
                        const SizedBox(height: 4),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            formatDashboardCurrency(totalSum),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                      ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRankedLegend({
    required List<RankedCategoryExpense> segments,
    required int activeIndex,
  }) {
    final visibleSegments = segments.take(6).toList();
    final remainingCount = segments.length - visibleSegments.length;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (int i = 0; i < visibleSegments.length; i++) ...[
          if (i > 0) const SizedBox(height: 8),
          _buildLegendRow(visibleSegments[i], i, i == activeIndex),
        ],
        if (remainingCount > 0) ...[
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: Text(
              '+$remainingCount more ${remainingCount == 1 ? 'category' : 'categories'}',
              style: const TextStyle(
                color: AppColors.ledgerMutedText,
                fontSize: 11,
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildLegendRow(RankedCategoryExpense seg, int index, bool isHighlighted) {
    final pctLabel = seg.percentage < 1 && seg.percentage > 0
        ? '<1%'
        : '${seg.percentage.round()}%';

    return MouseRegion(
      onEnter: (_) => setState(() => _hoveredIndex = index),
      onExit: (_) => setState(() => _hoveredIndex = -1),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: isHighlighted ? AppColors.ledgerRowHover : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(
          children: [
            Row(
              children: [
                Container(
                  width: 9,
                  height: 9,
                  decoration: BoxDecoration(
                    color: seg.color,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    seg.category.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  formatDashboardCurrency(seg.amount),
                  style: const TextStyle(
                    color: Color(0xFFFAFAFA),
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(width: 6),
                SizedBox(
                  width: 38,
                  child: Text(
                    '($pctLabel)',
                    textAlign: TextAlign.right,
                    style: const TextStyle(
                      color: AppColors.ledgerMutedText,
                      fontSize: 11.5,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 5),
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                value: (seg.percentage / 100.0).clamp(0.0, 1.0),
                minHeight: 3,
                backgroundColor: Colors.white.withValues(alpha: 0.06),
                valueColor: AlwaysStoppedAnimation<Color>(seg.color),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Right Card of Bottom Split Grid: Recent Transactions Mini-Ledger (last 5 items)
/// with a direct "View All →" link to the Transactions page.
class _RecentTransactionsCard extends StatelessWidget {
  final List<Transaction> transactions;
  final VoidCallback? onViewAll;
  final ValueChanged<Transaction> onTapTransaction;
  final double minHeight;

  const _RecentTransactionsCard({
    required this.transactions,
    required this.onViewAll,
    required this.onTapTransaction,
    this.minHeight = 0.0,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: minHeight > 0 ? BoxConstraints(minHeight: minHeight) : null,
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: AppColors.ledgerSurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.ledgerBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Recent Transactions',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  SizedBox(height: 2),
                  Text(
                    'Latest 5 ledger entries',
                    style: TextStyle(
                      color: AppColors.ledgerMutedText,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
              if (onViewAll != null)
                TextButton(
                  onPressed: onViewAll,
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.ledgerLimeBright,
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    visualDensity: VisualDensity.compact,
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'View All',
                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                      ),
                      SizedBox(width: 4),
                      Icon(Icons.arrow_forward_rounded, size: 14),
                    ],
                  ),
                ),
            ],
          ),
          const SizedBox(height: 14),
          if (transactions.isEmpty)
            const SizedBox(
              height: 180,
              child: Center(
                child: Text(
                  'No recent transactions.',
                  style: TextStyle(color: AppColors.ledgerMutedText, fontSize: 13),
                ),
              ),
            )
          else
            Column(
              children: [
                for (int i = 0; i < transactions.length; i++) ...[
                  if (i > 0)
                    const Divider(height: 1, thickness: 1, color: AppColors.ledgerBorder),
                  _MiniLedgerRow(
                    transaction: transactions[i],
                    onTap: () => onTapTransaction(transactions[i]),
                  ),
                ],
              ],
            ),
        ],
      ),
    );
  }
}

class _MiniLedgerRow extends StatefulWidget {
  final Transaction transaction;
  final VoidCallback onTap;

  const _MiniLedgerRow({
    required this.transaction,
    required this.onTap,
  });

  @override
  State<_MiniLedgerRow> createState() => _MiniLedgerRowState();
}

class _MiniLedgerRowState extends State<_MiniLedgerRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final tx = widget.transaction;
    final isTransfer = isTransferTransaction(tx);
    final isIncome = tx.amount > 0;
    final visual = resolveCategoryVisual(
      tx.categoryName,
      categoryType: tx.categoryType,
    );
    final amountColor = isTransfer
        ? AppColors.ledgerTransfer
        : (isIncome ? AppColors.ledgerIncome : AppColors.ledgerExpense);

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: widget.onTap,
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
          decoration: BoxDecoration(
            color: _hovered ? AppColors.ledgerRowHover : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: visual.color.withValues(alpha: 0.14),
                  shape: BoxShape.circle,
                  border: Border.all(color: visual.color.withValues(alpha: 0.25)),
                ),
                child: Icon(visual.icon, size: 15, color: visual.color),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      formatDisplayDescription(tx.description),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${tx.categoryName ?? "Uncategorized"} · ${tx.accountName ?? "Account"} · ${DateFormat('MMM dd').format(tx.date.toLocal())}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.ledgerMutedText,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    formatDashboardCurrency(tx.amount, showPlus: isIncome),
                    style: TextStyle(
                      color: amountColor,
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  Text(
                    tx.currency,
                    style: TextStyle(
                      color: AppColors.ledgerMutedText.withValues(alpha: 0.75),
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Renders expected category expenses matching the current calendar month's `next_due_date`.
class CurrentMonthRecurringExpensesCard extends StatelessWidget {
  final List<RecurringBudget> recurringBudgets;
  final Function(RecurringBudget) onPaid;
  final Function(RecurringBudget, BuildContext) onEditDueDate;

  const CurrentMonthRecurringExpensesCard({
    super.key,
    required this.recurringBudgets,
    required this.onPaid,
    required this.onEditDueDate,
  });

  Color _parseHexColor(String? hexString, {Color fallback = AppColors.ledgerLimeBright}) {
    if (hexString == null || hexString.isEmpty) return fallback;
    try {
      final hex = hexString.replaceAll('#', '');
      if (hex.length == 6) {
        return Color(int.parse('FF$hex', radix: 16));
      } else if (hex.length == 8) {
        return Color(int.parse(hex, radix: 16));
      }
    } catch (_) {}
    return fallback;
  }

  @override
  Widget build(BuildContext context) {
    final monthYearStr = DateFormat('MMMM yyyy').format(DateTime.now());

    return Container(
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: AppColors.ledgerSurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.ledgerBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Expected Category Expenses',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Recurring category expenses scheduled for $monthYearStr',
                    style: const TextStyle(
                      color: AppColors.ledgerMutedText,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: AppColors.ledgerLime.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: AppColors.ledgerLime.withValues(alpha: 0.35)),
                ),
                child: Text(
                  '${recurringBudgets.length} Scheduled',
                  style: const TextStyle(
                    color: AppColors.ledgerLimeBright,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          if (recurringBudgets.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 20),
              child: Center(
                child: Text(
                  'No recurring category expenses scheduled for this month.',
                  style: TextStyle(color: AppColors.ledgerMutedText, fontSize: 13),
                ),
              ),
            )
          else
            ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: recurringBudgets.length,
              separatorBuilder: (_, _) => const SizedBox(height: 12),
              itemBuilder: (context, index) {
                final budget = recurringBudgets[index];
                final categoryColor = _parseHexColor(budget.categoryColorHex);
                final dueDateStr = budget.nextDueDate != null
                    ? DateFormat('MMM dd').format(budget.nextDueDate!)
                    : 'N/A';

                final isOverBudget = budget.runningAmount > budget.budget;
                final expenseColor =
                    isOverBudget ? AppColors.ledgerExpense : Colors.white70;

                return Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: AppColors.ledgerBackground,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: isOverBudget
                          ? AppColors.ledgerExpense.withValues(alpha: 0.35)
                          : AppColors.ledgerBorder,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Row(
                            children: [
                              CircleAvatar(
                                radius: 16,
                                backgroundColor: categoryColor.withValues(alpha: 0.16),
                                child: Icon(
                                  Icons.repeat_rounded,
                                  color: categoryColor,
                                  size: 16,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    budget.categoryName ?? 'Category Expense',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.w600,
                                      fontSize: 14,
                                    ),
                                  ),
                                  const SizedBox(height: 1),
                                  Text(
                                    budget.formattedFrequencyInterval,
                                    style: const TextStyle(
                                      color: AppColors.ledgerMutedText,
                                      fontSize: 11.5,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                icon: const Icon(
                                  Icons.check_circle_outline_rounded,
                                  color: AppColors.ledgerLimeBright,
                                  size: 22,
                                ),
                                tooltip: 'Mark as Paid',
                                onPressed: () => onPaid(budget),
                              ),
                              PopupMenuButton<String>(
                                color: AppColors.ledgerSurface,
                                icon: const Icon(
                                  Icons.more_vert_rounded,
                                  color: AppColors.ledgerMutedText,
                                  size: 18,
                                ),
                                tooltip: 'Options',
                                onSelected: (val) {
                                  if (val == 'edit_due_date') {
                                    onEditDueDate(budget, context);
                                  }
                                },
                                itemBuilder: (_) => const [
                                  PopupMenuItem<String>(
                                    value: 'edit_due_date',
                                    child: Text(
                                      'Edit next due date',
                                      style: TextStyle(color: Colors.white, fontSize: 13),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      const Divider(color: AppColors.ledgerBorder, height: 1),
                      const SizedBox(height: 10),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Row(
                            children: [
                              const Icon(
                                Icons.calendar_today_outlined,
                                color: AppColors.ledgerMutedText,
                                size: 13,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                'Due: $dueDateStr',
                                style: const TextStyle(
                                  color: AppColors.ledgerLimeBright,
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                          Row(
                            children: [
                              Icon(
                                Icons.receipt_long_outlined,
                                color: isOverBudget
                                    ? AppColors.ledgerExpense
                                    : AppColors.ledgerMutedText,
                                size: 13,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                '${formatDashboardCurrency(budget.runningAmount)} spent of ${formatDashboardCurrency(budget.budget)}',
                                style: TextStyle(
                                  color: expenseColor,
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  fontFeatures: const [FontFeature.tabularFigures()],
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ],
                  ),
                );
              },
            ),
        ],
      ),
    );
  }
}
