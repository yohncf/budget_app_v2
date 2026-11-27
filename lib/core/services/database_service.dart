import 'dart:math';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/models.dart';

class DatabaseService {
  final SupabaseClient _client = Supabase.instance.client;

  // --- CATEGORIES ---
  Future<List<Category>> fetchCategories() async {
    try {
      final response = await _client.from('categories').select().order('name');
      return (response as List).map((json) => Category.fromJson(json)).toList();
    } catch (e) {
      print('Supabase fetchCategories error: $e');
      rethrow;
    }
  }

  // --- ACCOUNTS ---
  Future<List<Account>> fetchAccounts() async {
    try {
      final response = await _client.from('accounts').select().order('name');
      return (response as List).map((json) => Account.fromJson(json)).toList();
    } catch (e) {
      print('Supabase fetchAccounts error: $e');
      rethrow;
    }
  }

  Future<Account> saveAccount(Account account) async {
    try {
      final accountToSave = account.accountGroup == 'capital'
          ? account.copyWith(currentBalance: 0.0)
          : account;
      await _client.from('accounts').upsert(accountToSave.toJson());
      return accountToSave;
    } catch (e) {
      print('Supabase saveAccount error: $e');
      rethrow;
    }
  }

  Future<void> archiveAccount(String id) async {
    // Client-side rule: Verify balance is zero
    final accounts = await fetchAccounts();
    final account = accounts.firstWhere((acc) => acc.id == id);
    if (account.accountGroup != 'capital' && account.currentBalance != 0.0) {
      throw Exception('Cannot archive account. Current balance is not 0.0 (Actual: ${account.currentBalance})');
    }

    try {
      await _client.from('accounts').update({'status': 'archived'}).eq('id', id);
    } catch (e) {
      print('Supabase archiveAccount error: $e');
      rethrow;
    }
  }

  // --- TRANSACTIONS ---
  /// Fetches transactions from the Supabase database.
  /// Supports starting/ending date constraints, text search queries,
  /// and filtering by category types (expense, income, transfer).
  Future<List<Transaction>> fetchTransactions({
    DateTime? startDate,
    DateTime? endDate,
    String? query,
    String? typeFilter,
    required int limit,
    required int offset,
  }) async {
    try {
      // Fetch transactions with inner-joined categories to facilitate filtering on category type
      var queryBuilder = _client
          .from('transactions')
          .select('*, accounts(name), categories!inner(name, type)');

      // Apply date constraints if specified
      if (startDate != null) {
        final startOfDay = DateTime(startDate.year, startDate.month, startDate.day);
        queryBuilder = queryBuilder.gte('date', startOfDay.toIso8601String());
      }
      if (endDate != null) {
        final endOfDay = DateTime(endDate.year, endDate.month, endDate.day, 23, 59, 59, 999);
        queryBuilder = queryBuilder.lte('date', endOfDay.toIso8601String());
      }
      
      // Handle search queries (supports description, tags, account name, category name, and transaction amount)
      if (query != null && query.trim().isNotEmpty) {
        final q = query.trim();
        final numericVal = double.tryParse(q);
        if (numericVal != null) {
          // If query is numeric, search in text columns or matching positive/negative transaction amounts
          final absVal = numericVal.abs();
          queryBuilder = queryBuilder.or(
            'description.ilike.%$q%,tags.ilike.%$q%,account_name.ilike.%$q%,category_name.ilike.%$q%,amount.eq.$absVal,amount.eq.-$absVal',
          );
        } else {
          // If query is text, search in description, tags, account_name, or category_name
          queryBuilder = queryBuilder.or(
            'description.ilike.%$q%,tags.ilike.%$q%,account_name.ilike.%$q%,category_name.ilike.%$q%',
          );
        }
      }

      // Filter by category type based on chosen chip
      if (typeFilter != null) {
        if (typeFilter == 'expense') {
          queryBuilder = queryBuilder.inFilter('categories.type', ['expense', 'tax']);
        } else if (typeFilter == 'income') {
          queryBuilder = queryBuilder.inFilter('categories.type', ['income', 'reimbursement']);
        } else if (typeFilter == 'transfer') {
          queryBuilder = queryBuilder.eq('categories.type', 'transfer');
        }
      }

      // Execute paginated and ordered query: newest date/time first, fallback to newest created_at
      final response = await queryBuilder
          .order('date', ascending: false)
          .order('created_at', ascending: false)
          .range(offset, offset + limit - 1);

      return (response as List).map((json) => Transaction.fromJson(json)).toList();
    } catch (e) {
      print('Supabase fetchTransactions error: $e');
      rethrow;
    }
  }

  /// Quickly reassigns a transaction's category without modifying account balances.
  Future<Transaction> updateTransactionCategory(Transaction tx, Category newCategory) async {
    try {
      final updated = tx.copyWith(
        categoryId: newCategory.id,
        categoryName: newCategory.name,
        categoryType: newCategory.type,
      );
      await _client.from('transactions').update({
        'category_id': newCategory.id,
        'category_name': newCategory.name,
      }).eq('id', tx.id);

      // Keep recurring budgets in sync when expense category changes
      if (tx.amount < 0 && tx.categoryId != newCategory.id) {
        await processExpenseForRecurringBudget(tx, isDelete: true);
        await processExpenseForRecurringBudget(updated);
      }
      return updated;
    } catch (e) {
      debugPrint('Supabase updateTransactionCategory error: $e');
      rethrow;
    }
  }

  /// Bulk-reassigns categories for multiple transactions.
  Future<void> bulkUpdateTransactionCategories(
    List<Transaction> transactions,
    Category newCategory,
  ) async {
    for (final tx in transactions) {
      await updateTransactionCategory(tx, newCategory);
    }
  }

  /// Updates the raw tags string for a single transaction.
  Future<Transaction> updateTransactionTags(Transaction tx, String? newTags) async {
    try {
      await _client.from('transactions').update({
        'tags': newTags,
      }).eq('id', tx.id);
      return tx.copyWith(tags: newTags);
    } catch (e) {
      debugPrint('Supabase updateTransactionTags error: $e');
      rethrow;
    }
  }

  /// Bulk-deletes transactions while preventing double-deletion of paired transfers.
  Future<void> bulkDeleteTransactions(List<Transaction> transactions) async {
    final deletedPairTags = <String>{};
    for (final tx in transactions) {
      final pairTag = tx.tags != null && tx.tags!.startsWith('transfer_pair:')
          ? tx.tags!.split(',').first.trim()
          : null;
      if (pairTag != null && deletedPairTags.contains(pairTag)) {
        // Already deleted as counterpart of the first leg
        continue;
      }
      await deleteTransaction(tx);
      if (pairTag != null) {
        deletedPairTags.add(pairTag);
      }
    }
  }

  Future<List<Transaction>> fetchAllTransactionsForAccounts(List<String> accountIds) async {
    try {
      final response = await _client
          .from('transactions')
          .select('*, accounts(name), categories(name, type)')
          .inFilter('account_id', accountIds)
          .order('date', ascending: true);
      return (response as List).map((json) => Transaction.fromJson(json)).toList();
    } catch (e) {
      print('Supabase fetchAllTransactionsForAccounts error: $e');
      rethrow;
    }
  }

  Future<Transaction> saveTransaction(Transaction tx) async {
    try {
      // Supabase insert/upsert
      await _client.from('transactions').upsert(tx.toJson());
      return tx;
    } catch (e) {
      print('Supabase saveTransaction error: $e');
      rethrow;
    }
  }

  // --- RECURRING BUDGETS ---
  Future<List<Map<String, dynamic>>> fetchActiveRecurringBudgets() async {
    try {
      final response = await _client
          .from('recurring_budget')
          .select('category_id, id')
          .eq('status', 'active');
      return List<Map<String, dynamic>>.from(response as List);
    } catch (e) {
      print('Supabase fetchActiveRecurringBudgets error: $e');
      rethrow;
    }
  }

  /// Pure Dart helper to get total days in a month for accurate date calculations.
  int _getDaysInMonth(int year, int month) {
    if (month == 2) {
      final bool isLeapYear = (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0);
      return isLeapYear ? 29 : 28;
    }
    const daysInMonth = [0, 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];
    return daysInMonth[month];
  }

  /// Advances [baseDate] forward by [interval] steps of [frequency] ('daily', 'weekly', 'monthly', 'yearly').
  DateTime advanceDateByFrequency(DateTime baseDate, String frequency, int interval) {
    final freq = frequency.toLowerCase();
    if (freq == 'daily') {
      return baseDate.add(Duration(days: interval));
    } else if (freq == 'weekly') {
      return baseDate.add(Duration(days: interval * 7));
    } else if (freq == 'monthly') {
      int newYear = baseDate.year;
      int newMonth = baseDate.month + interval;
      while (newMonth > 12) {
        newYear++;
        newMonth -= 12;
      }
      int maxDays = _getDaysInMonth(newYear, newMonth);
      int newDay = baseDate.day > maxDays ? maxDays : baseDate.day;
      return DateTime(newYear, newMonth, newDay, baseDate.hour, baseDate.minute);
    } else if (freq == 'yearly') {
      int newYear = baseDate.year + interval;
      int maxDays = _getDaysInMonth(newYear, baseDate.month);
      int newDay = baseDate.day > maxDays ? maxDays : baseDate.day;
      return DateTime(newYear, baseDate.month, newDay, baseDate.hour, baseDate.minute);
    }
    return baseDate.add(Duration(days: interval * 30));
  }

  /// Checks if a recurring budget has crossed into a new period cycle based on frequency/interval.
  /// Resets running_amount to 0.0 in Supabase if the cycle has expired.
  Future<RecurringBudget> _checkAndRolloverRecurringBudgetCycle(RecurringBudget budget) async {
    final now = DateTime.now();
    if (budget.nextDueDate == null) return budget;

    final freq = budget.frequency.toLowerCase();
    bool isExpired = false;

    if (freq == 'monthly') {
      // Expired if current calendar year/month is past the next_due_date month/year cycle
      if (now.year > budget.nextDueDate!.year ||
          (now.year == budget.nextDueDate!.year && now.month > budget.nextDueDate!.month)) {
        isExpired = true;
      }
    } else if (freq == 'daily' || freq == 'weekly') {
      if (now.isAfter(budget.nextDueDate!)) {
        isExpired = true;
      }
    } else if (freq == 'yearly') {
      if (now.year > budget.nextDueDate!.year) {
        isExpired = true;
      }
    }

    if (isExpired && budget.runningAmount > 0) {
      try {
        await _client
            .from('recurring_budget')
            .update({'running_amount': 0.0})
            .eq('id', budget.id);

        return RecurringBudget(
          id: budget.id,
          categoryId: budget.categoryId,
          amount: budget.amount,
          frequency: budget.frequency,
          interval: budget.interval,
          startDate: budget.startDate,
          endDate: budget.endDate,
          nextDueDate: budget.nextDueDate,
          budget: budget.budget,
          runningAmount: 0.0,
          budgetPeriod: budget.budgetPeriod,
          budgetEndDate: budget.budgetEndDate,
          status: budget.status,
          description: budget.description,
          createdAt: budget.createdAt,
          categoryName: budget.categoryName,
          categoryIcon: budget.categoryIcon,
          categoryColorHex: budget.categoryColorHex,
        );
      } catch (e) {
        print('Error resetting recurring_budget cycle: $e');
      }
    }

    return budget;
  }

  /// Fetches all recurring budgets from Supabase joined with category details.
  /// Automatically evaluates cycle period rollovers, resetting running_amount when entering a new cycle.
  Future<List<RecurringBudget>> fetchRecurringBudgetsWithCategories() async {
    try {
      final response = await _client
          .from('recurring_budget')
          .select('*, categories(name, icon, color_hex)')
          .order('next_due_date', ascending: true);

      final List<RecurringBudget> budgets = [];
      for (final json in response as List) {
        RecurringBudget budget = RecurringBudget.fromJson(json);
        budget = await _checkAndRolloverRecurringBudgetCycle(budget);
        budgets.add(budget);
      }
      return budgets;
    } catch (e) {
      print('Supabase fetchRecurringBudgetsWithCategories error: $e');
      rethrow;
    }
  }

  /// Fetches active recurring budgets whose next_due_date matches the current calendar month & year.
  Future<List<RecurringBudget>> fetchCurrentMonthRecurringBudgets() async {
    try {
      final budgets = await fetchRecurringBudgetsWithCategories();
      final now = DateTime.now();
      return budgets.where((b) => b.status == 'active' && b.isDueInMonth(now)).toList();
    } catch (e) {
      print('Supabase fetchCurrentMonthRecurringBudgets error: $e');
      rethrow;
    }
  }

  /// Marks a recurring budget as paid by advancing its next_due_date,
  /// adjusting its running_amount according to the user's budget_end_date rules,
  /// and resetting its budget_end_date to the last day of the new next_due_date's month.
  Future<void> markRecurringBudgetAsPaid(RecurringBudget budget) async {
    try {
      final now = DateTime.now();
      // Generate next due date based on the date the checkmark was clicked
      final newDueDate = advanceDateByFrequency(now, budget.frequency, budget.interval);
      final newDueDateStr = newDueDate.toIso8601String().split('T').first;

      // Determine new budget_end_date: last day of the month of the new next_due_date
      final newBudgetEndDate = DateTime(newDueDate.year, newDueDate.month + 1, 0);
      final newBudgetEndDateStr = newBudgetEndDate.toIso8601String().split('T').first;

      final updateData = <String, dynamic>{
        'next_due_date': newDueDateStr,
        'budget_end_date': newBudgetEndDateStr,
      };

      // Reset running_amount to 0.0 ONLY if budget_end_date is due in the current month.
      // If it ends in another month, we keep the running_amount as is.
      final bool shouldReset = budget.budgetEndDate == null || 
          (budget.budgetEndDate!.year == now.year && budget.budgetEndDate!.month == now.month);
      
      if (shouldReset) {
        updateData['running_amount'] = 0.0;
      }

      await _client
          .from('recurring_budget')
          .update(updateData)
          .eq('id', budget.id);
    } catch (e) {
      print('Supabase markRecurringBudgetAsPaid error: $e');
      rethrow;
    }
  }

  /// Manually edits/updates the next_due_date of a recurring budget in Supabase.
  Future<void> updateRecurringBudgetNextDueDate(String budgetId, DateTime newDueDate) async {
    try {
      final dueDateStr = newDueDate.toIso8601String().split('T').first;
      await _client
          .from('recurring_budget')
          .update({'next_due_date': dueDateStr})
          .eq('id', budgetId);
    } catch (e) {
      print('Supabase updateRecurringBudgetNextDueDate error: $e');
      rethrow;
    }
  }

  /// Fetches all transactions of a specific calendar month that belong to a category name.
  Future<List<Transaction>> fetchTransactionsByCategoryAndMonth(String categoryName, DateTime month) async {
    try {
      final startDate = DateTime(month.year, month.month, 1);
      final endDate = DateTime(month.year, month.month + 1, 1).subtract(const Duration(milliseconds: 1));
      
      final response = await _client
          .from('transactions')
          .select('*, accounts(name), categories!inner(name, type)')
          .eq('categories.name', categoryName)
          .gte('date', startDate.toIso8601String())
          .lte('date', endDate.toIso8601String())
          .order('date', ascending: false);

      return (response as List).map((json) => Transaction.fromJson(json)).toList();
    } catch (e) {
      print('Supabase fetchTransactionsByCategoryAndMonth error: $e');
      rethrow;
    }
  }

  /// Updates running_amount and advances next_due_date for an active recurring budget
  /// whenever an expense transaction matching the recurring category is created, updated, or deleted.
  Future<void> processExpenseForRecurringBudget(Transaction tx, {Transaction? oldTx, bool isDelete = false}) async {
    try {
      // Only process expense transactions (negative amount)
      if (tx.amount >= 0 && (oldTx == null || oldTx.amount >= 0)) return;

      // Fetch active recurring budget matching tx.categoryId
      final response = await _client
          .from('recurring_budget')
          .select('*, categories(name, icon, color_hex)')
          .eq('category_id', tx.categoryId)
          .eq('status', 'active')
          .maybeSingle();

      if (response == null) return;

      RecurringBudget budget = RecurringBudget.fromJson(response);
      budget = await _checkAndRolloverRecurringBudgetCycle(budget);

      double currentRunning = budget.runningAmount;
      double newExpenseAmount = isDelete ? 0.0 : tx.amount.abs();
      double oldExpenseAmount = oldTx != null ? oldTx.amount.abs() : 0.0;

      if (isDelete) {
        currentRunning = max(0.0, currentRunning - tx.amount.abs());
      } else {
        currentRunning = max(0.0, currentRunning - oldExpenseAmount + newExpenseAmount);
      }

      // Advance next_due_date if expense is recorded for the current due cycle
      DateTime? updatedDueDate = budget.nextDueDate;
      if (!isDelete && budget.nextDueDate != null) {
        final now = DateTime.now();
        // If next_due_date is due in current month or past due, advance it by interval and frequency
        if (budget.nextDueDate!.year < now.year ||
            (budget.nextDueDate!.year == now.year && budget.nextDueDate!.month <= now.month)) {
          updatedDueDate = advanceDateByFrequency(budget.nextDueDate!, budget.frequency, budget.interval);
        }
      }

      final updateData = <String, dynamic>{
        'running_amount': currentRunning,
      };
      if (updatedDueDate != null) {
        updateData['next_due_date'] = updatedDueDate.toIso8601String().split('T').first;
      }

      await _client
          .from('recurring_budget')
          .update(updateData)
          .eq('id', budget.id);

    } catch (e) {
      print('Supabase processExpenseForRecurringBudget error: $e');
    }
  }

  // --- CATEGORIES WRITE ---
  Future<Category> saveCategory(Category category) async {
    try {
      await _client.from('categories').upsert(category.toJson());
      return category;
    } catch (e) {
      print('Supabase saveCategory error: $e');
      rethrow;
    }
  }

  // --- DELETIONS ---
  Future<void> deleteTransaction(Transaction tx) async {
    try {
      await _client.from('transactions').delete().eq('id', tx.id);
      await updateAccountBalance(tx.accountId, -tx.amount);
      
      if (tx.tags != null && tx.tags!.startsWith('transfer_pair:')) {
        final counterpart = await fetchTransferCounterpart(tx.id, tx.tags!);
        if (counterpart != null) {
          await _client.from('transactions').delete().eq('id', counterpart.id);
          await updateAccountBalance(counterpart.accountId, -counterpart.amount);
        }
      }

      // Revert recurring budget running_amount for deleted expense
      await processExpenseForRecurringBudget(tx, isDelete: true);
    } catch (e) {
      print('Supabase deleteTransaction error: $e');
      rethrow;
    }
  }

  // --- COUNTERPART ---
  Future<Transaction?> fetchTransferCounterpart(String txId, String tag) async {
    try {
      final pairPrefix = tag
          .split(',')
          .map((t) => t.trim())
          .firstWhere((t) => t.startsWith('transfer_pair:'), orElse: () => tag.trim());
      final response = await _client
          .from('transactions')
          .select('*, accounts(name), categories(name, type)')
          .like('tags', '$pairPrefix%')
          .neq('id', txId)
          .maybeSingle();
      if (response != null) {
        return Transaction.fromJson(response);
      }
      return null;
    } catch (e) {
      print('Supabase fetchTransferCounterpart error: $e');
      return null;
    }
  }

  // --- BALANCE UPDATES ---
  double _calculateNewBalance(Account account, double amountChange) {
    if (account.type == 'credit_card') {
      return account.currentBalance - amountChange;
    } else {
      return account.currentBalance + amountChange;
    }
  }

  Future<void> updateAccountBalance(String accountId, double amountChange) async {
    final response = await _client.from('accounts').select().eq('id', accountId).single();
    final account = Account.fromJson(response);
    final double newBalance = _calculateNewBalance(account, amountChange);
    await _client.from('accounts').update({'current_balance': newBalance}).eq('id', accountId);
    
    // Sync matching cash/fiat holding to reflect cash changes
    await syncFiatHolding(accountId);
  }

  Future<Transaction> saveTransactionWithBalanceUpdate(Transaction tx, {Transaction? oldTx}) async {
    try {
      await _client.from('transactions').upsert(tx.toJson());
      
      if (oldTx != null) {
        await updateAccountBalance(oldTx.accountId, -oldTx.amount);
      }
      await updateAccountBalance(tx.accountId, tx.amount);
      
      // Update recurring budget running_amount and next_due_date if applicable
      await processExpenseForRecurringBudget(tx, oldTx: oldTx);

      return tx;
    } catch (e) {
      print('Supabase saveTransactionWithBalanceUpdate error: $e');
      rethrow;
    }
  }

  Future<void> saveTransferWithBalanceUpdate(
    Transaction sourceTx, 
    Transaction destTx, {
    Transaction? oldSourceTx, 
    Transaction? oldDestTx,
  }) async {
    try {
      await _client.from('transactions').upsert(sourceTx.toJson());
      await _client.from('transactions').upsert(destTx.toJson());
      
      if (oldSourceTx != null) {
        await updateAccountBalance(oldSourceTx.accountId, -oldSourceTx.amount);
      }
      await updateAccountBalance(sourceTx.accountId, sourceTx.amount);
      
      if (oldDestTx != null) {
        await updateAccountBalance(oldDestTx.accountId, -oldDestTx.amount);
      }
      await updateAccountBalance(destTx.accountId, destTx.amount);
    } catch (e) {
      print('Supabase saveTransferWithBalanceUpdate error: $e');
      rethrow;
    }
  }

  // --- ACCOUNT SNAPSHOTS ---
  Future<void> createAccountSnapshots(List<AccountSnapshot> snapshots) async {
    try {
      final jsonList = snapshots.map((s) => s.toJson()).toList();
      await _client.from('account_snapshots').insert(jsonList);
    } catch (e) {
      print('Supabase createAccountSnapshots error: $e');
      rethrow;
    }
  }

  // --- HOLDINGS & ASSET TRANSACTIONS ---
  Future<List<Holding>> fetchHoldings() async {
    try {
      final response = await _client
          .from('holdings')
          .select('*, accounts(name), assets(*)');
      return (response as List).map((json) => Holding.fromJson(json)).toList();
    } catch (e) {
      print('Supabase fetchHoldings error: $e');
      rethrow;
    }
  }

  Future<List<AssetTransaction>> fetchAssetTransactions() async {
    try {
      final response = await _client
          .from('asset_transactions')
          .select('*, accounts(name), assets(*)')
          .order('executed_at', ascending: false);
      return (response as List).map((json) => AssetTransaction.fromJson(json)).toList();
    } catch (e) {
      print('Supabase fetchAssetTransactions error: $e');
      rethrow;
    }
  }

  // --- ASSET TRANSACTION OPERATIONS & LEDGER DYNAMICS ---
  String _generateUuid() {
    final random = Random.secure();
    final values = List<int>.generate(16, (i) => random.nextInt(256));
    values[6] = (values[6] & 0x0f) | 0x40; // Set version 4
    values[8] = (values[8] & 0x3f) | 0x80; // Set variant
    final buffer = StringBuffer();
    for (int i = 0; i < 16; i++) {
      if (i == 4 || i == 6 || i == 8 || i == 10) buffer.write('-');
      buffer.write(values[i].toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  Future<List<Asset>> fetchAssets() async {
    try {
      final response = await _client.from('assets').select().order('symbol');
      return (response as List).map((json) => Asset.fromJson(json)).toList();
    } catch (e) {
      print('Supabase fetchAssets error: $e');
      rethrow;
    }
  }

  Future<Holding?> fetchHolding(String accountId, String assetId) async {
    try {
      final response = await _client
          .from('holdings')
          .select()
          .eq('account_id', accountId)
          .eq('asset_id', assetId)
          .maybeSingle();
      if (response != null) {
        return Holding.fromJson(response);
      }
      return null;
    } catch (e) {
      print('Supabase fetchHolding error: $e');
      return null;
    }
  }

  /// Saves or updates a Holding record in the database.
  Future<void> saveHolding(Holding holding) async {
    try {
      await _client.from('holdings').upsert(holding.toJson());
    } catch (e) {
      print('Supabase saveHolding error: $e');
      rethrow;
    }
  }

  /// Writes an AssetTransaction row to Supabase and computes its cascading financial impacts on holdings.
  /// If [oldTx] is supplied, it represents an edit operation, so the previous transaction's
  /// impact is completely reversed before the new transaction's impact is applied.
  Future<void> saveAssetTransaction(AssetTransaction tx, {AssetTransaction? oldTx}) async {
    try {
      if (oldTx != null) {
        // Step 1: Revert all holdings adjustments associated with the old version
        await _reverseAssetTransactionImpact(oldTx);
      }
      // Step 2: Write the transaction row to database
      await _client.from('asset_transactions').upsert(tx.toJson());
      // Step 3: Compute and apply the new holdings modifications
      await _applyAssetTransactionImpact(tx);
    } catch (e) {
      print('Supabase saveAssetTransaction error: $e');
      rethrow;
    }
  }

  /// Deletes an AssetTransaction row from Supabase and reverses its financial impact.
  Future<void> deleteAssetTransaction(AssetTransaction tx) async {
    try {
      // Step 1: Revert all holdings adjustments first
      await _reverseAssetTransactionImpact(tx);
      // Step 2: Delete the transaction row from database
      await _client.from('asset_transactions').delete().eq('id', tx.id);
    } catch (e) {
      print('Supabase deleteAssetTransaction error: $e');
      rethrow;
    }
  }

  /// Computes and applies ledger impact updates on holdings tables.
  Future<void> _applyAssetTransactionImpact(AssetTransaction tx) async {
    final txType = tx.type.toLowerCase();
    
    // --- Reconcile Stock/ETF/Crypto holdings quantity & cost basis ---
    final holding = await fetchHolding(tx.accountId, tx.assetId);
    if (holding == null) {
      // If position doesn't exist, create a new holding position entry.
      double qty = tx.quantity;
      if (txType == 'sell') {
        qty = -tx.quantity;
      }
      final newHolding = Holding(
        id: _generateUuid(),
        accountId: tx.accountId,
        assetId: tx.assetId,
        quantity: qty,
        avgBuyPrice: tx.unitPrice,
        updatedAt: DateTime.now(),
      );
      await saveHolding(newHolding);
    } else {
      // Re-calculate quantities and weighted cost basis for active holdings.
      double oldQty = holding.quantity;
      double oldAvg = holding.avgBuyPrice;
      double newQty = oldQty;
      double newAvg = oldAvg;

      if (txType == 'buy' || txType == 'dividend_reinvest' || txType == 'reward') {
        // Accumulate quantities and calculate new weighted cost basis
        newQty = oldQty + tx.quantity;
        if (newQty > 0) {
          newAvg = ((oldQty * oldAvg) + (tx.quantity * tx.unitPrice)) / newQty;
        } else {
          newAvg = tx.unitPrice;
        }
      } else if (txType == 'sell') {
        // Subtract quantity. Average buy price (cost basis) does not change when selling.
        newQty = oldQty - tx.quantity;
      } else if (txType == 'split') {
        // Adjust quantity by split difference
        newQty = oldQty + tx.quantity;
      }

      final updatedHolding = Holding(
        id: holding.id,
        accountId: holding.accountId,
        assetId: holding.assetId,
        quantity: newQty,
        avgBuyPrice: newAvg,
        updatedAt: DateTime.now(),
      );
      await saveHolding(updatedHolding);
    }
  }

  /// Subtracts/Reverses a transaction's ledger impact on active holdings.
  Future<void> _reverseAssetTransactionImpact(AssetTransaction tx) async {
    final txType = tx.type.toLowerCase();

    // --- holdings Reversal ---
    final holding = await fetchHolding(tx.accountId, tx.assetId);
    if (holding != null) {
      double oldQty = holding.quantity;
      double oldAvg = holding.avgBuyPrice;
      double newQty = oldQty;
      double newAvg = oldAvg;

      if (txType == 'buy' || txType == 'dividend_reinvest' || txType == 'reward') {
        // Reverse quantity subtraction
        newQty = oldQty - tx.quantity;
        if (newQty > 0) {
          // De-weighted cost basis calculation formula
          newAvg = ((oldQty * oldAvg) - (tx.quantity * tx.unitPrice)) / newQty;
        } else {
          newAvg = 0.0;
        }
      } else if (txType == 'sell') {
        // Add back units cleared by the sell
        newQty = oldQty + tx.quantity;
      } else if (txType == 'split') {
        newQty = oldQty - tx.quantity;
      }

      final updatedHolding = Holding(
        id: holding.id,
        accountId: holding.accountId,
        assetId: holding.assetId,
        quantity: newQty,
        avgBuyPrice: newAvg,
        updatedAt: DateTime.now(),
      );
      await saveHolding(updatedHolding);
    }
  }

  /// Locates the master fiat asset row corresponding to a given currency code.
  /// Used to map account currency (USD or MXN) to its respective fiat holding entry.
  Future<Asset?> fetchFiatAssetForCurrency(String currency) async {
    try {
      final response = await _client
          .from('assets')
          .select()
          .eq('symbol', currency)
          .eq('type', 'fiat')
          .maybeSingle();
      if (response != null) {
        return Asset.fromJson(response);
      }
      return null;
    } catch (e) {
      print('Supabase fetchFiatAssetForCurrency error: $e');
      return null;
    }
  }

  /// Reconciles the cash position of a retirement account with the holdings table.
  /// NOTE: Capital accounts do not track cash positions or fiat holdings.
  Future<void> syncFiatHolding(String accountId) async {
    try {
      final response = await _client.from('accounts').select().eq('id', accountId).single();
      final account = Account.fromJson(response);
      
      if (account.accountGroup == 'capital') {
        // Capital accounts do not hold cash or fiat holdings. Clean up any legacy fiat holdings.
        final fiatAsset = await fetchFiatAssetForCurrency(account.currency);
        if (fiatAsset != null) {
          await _client.from('holdings').delete().eq('account_id', accountId).eq('asset_id', fiatAsset.id);
        }
        return;
      }

      // Sync rules only apply to retirement accounts holding investment assets
      if (account.accountGroup != 'retirement') return;

      final fiatAsset = await fetchFiatAssetForCurrency(account.currency);
      if (fiatAsset == null) {
        print('Fiat asset metadata not found in database for currency ${account.currency}');
        return;
      }

      // Fetch all holdings for this account to calculate non-cash book value sum
      // Filter out the fiat asset itself to avoid self-reference
      final holdingsResponse = await _client
          .from('holdings')
          .select()
          .eq('account_id', accountId)
          .neq('asset_id', fiatAsset.id);
      
      final holdingsList = (holdingsResponse as List).map((json) => Holding.fromJson(json)).toList();
      
      double nonCashBookValue = 0.0;
      for (final h in holdingsList) {
        nonCashBookValue += (h.quantity * h.avgBuyPrice);
      }

      // Loose cash quantity is the total account balance minus stock/ETF/crypto positions value
      final double cashQuantity = account.currentBalance - nonCashBookValue;

      final holding = await fetchHolding(accountId, fiatAsset.id);
      if (holding == null) {
        // Create new cash/fiat asset holding position
        final newHolding = Holding(
          id: _generateUuid(),
          accountId: accountId,
          assetId: fiatAsset.id,
          quantity: cashQuantity,
          avgBuyPrice: 1.0, // Fiat book value cost basis is always 1.0
          updatedAt: DateTime.now(),
        );
        await saveHolding(newHolding);
      } else {
        // Update existing cash position quantity to match residual balance
        final updatedHolding = Holding(
          id: holding.id,
          accountId: holding.accountId,
          assetId: holding.assetId,
          quantity: cashQuantity,
          avgBuyPrice: 1.0,
          updatedAt: DateTime.now(),
        );
        await saveHolding(updatedHolding);
      }
    } catch (e) {
      print('Error in syncFiatHolding: $e');
    }
  }

  /// Scans all active accounts and cleans up legacy fiat holdings for capital accounts
  /// while synchronizing retirement cash balances with the holdings database.
  Future<void> syncAllFiatHoldings() async {
    try {
      final accounts = await fetchAccounts();
      for (final account in accounts) {
        if (account.accountGroup == 'capital') {
          final fiatAsset = await fetchFiatAssetForCurrency(account.currency);
          if (fiatAsset != null) {
            await _client.from('holdings').delete().eq('account_id', account.id).eq('asset_id', fiatAsset.id);
          }
        } else if (account.accountGroup == 'retirement') {
          await syncFiatHolding(account.id);
        }
      }
    } catch (e) {
      print('Error in syncAllFiatHoldings: $e');
    }
  }
}


