import 'package:flutter/foundation.dart' show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:budget_app_v2/core/config/app_colors.dart';
import '../../core/models/models.dart';
import '../../core/services/database_service.dart';
import 'add_transaction_bottom_sheet.dart';
import 'transaction_detail_drawer.dart';
import 'transaction_ledger_utils.dart';

class TransactionsPage extends StatefulWidget {
  /// Optional callback invoked when transactions mutate so sibling views
  /// (Dashboard, Accounts) can refresh their balances.
  final VoidCallback? onDataChanged;

  const TransactionsPage({
    super.key,
    this.onDataChanged,
  });

  @override
  State<TransactionsPage> createState() => TransactionsPageState();
}

class TransactionsPageState extends State<TransactionsPage> {
  final _databaseService = DatabaseService();
  final _scrollController = ScrollController();
  final _searchController = TextEditingController();
  final _searchFocusNode = FocusNode();

  final List<Transaction> _transactions = [];
  List<Category> _categories = [];
  List<Account> _accounts = [];

  bool _isLoading = false;
  bool _isBulkProcessing = false;
  bool _hasMore = true;
  int _offset = 0;
  final int _limit = 500;

  // Filters & search state
  DateTimeRange? _dateRange;
  late DateTimeRange _defaultDateRange;
  String _searchQuery = '';
  String? _selectedTypeFilter; // null ('All'), 'expense', 'income', 'transfer'

  // Bulk selection state
  final Set<String> _selectedIds = {};

  /// Default date range: current calendar month (e.g. Nov 01 – Nov 30, 2026)
  DateTimeRange _buildDefaultDateRange() {
    final now = DateTime.now();
    final start = DateTime(now.year, now.month, 1);
    final end = DateTime(now.year, now.month + 1, 0);
    return DateTimeRange(start: start, end: end);
  }

  @override
  void initState() {
    super.initState();
    _defaultDateRange = _buildDefaultDateRange();
    _dateRange = _defaultDateRange;
    _loadReferenceData();
    loadTransactions();
    _scrollController.addListener(_onScroll);
    HardwareKeyboard.instance.addHandler(_handleGlobalKeyEvent);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleGlobalKeyEvent);
    _scrollController.dispose();
    _searchController.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  /// Handles ⌘K / Ctrl+K or `/` to focus the search input, and Esc to clear/unfocus.
  bool _handleGlobalKeyEvent(KeyEvent event) {
    if (!mounted || event is! KeyDownEvent) return false;

    // Only intercept when this page is the current active route (no modal open)
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return false;

    final isMetaOrCtrl = HardwareKeyboard.instance.isMetaPressed ||
        HardwareKeyboard.instance.isControlPressed;

    if (isMetaOrCtrl && event.logicalKey == LogicalKeyboardKey.keyK) {
      _searchFocusNode.requestFocus();
      _searchController.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _searchController.text.length,
      );
      return true;
    }

    if (event.logicalKey == LogicalKeyboardKey.slash && !_searchFocusNode.hasFocus) {
      final primaryFocus = FocusManager.instance.primaryFocus;
      final isTypingElsewhere = primaryFocus?.context?.widget is EditableText;
      if (!isTypingElsewhere) {
        _searchFocusNode.requestFocus();
        return true;
      }
    }

    if (event.logicalKey == LogicalKeyboardKey.escape) {
      if (_searchFocusNode.hasFocus) {
        if (_searchQuery.isNotEmpty) {
          _clearSearch();
        } else {
          _searchFocusNode.unfocus();
        }
        return true;
      } else if (_selectedIds.isNotEmpty) {
        setState(() => _selectedIds.clear());
        return true;
      }
    }

    return false;
  }

  Future<void> _loadReferenceData() async {
    try {
      final results = await Future.wait([
        _databaseService.fetchCategories(),
        _databaseService.fetchAccounts(),
      ]);
      if (!mounted) return;
      final cats = List<Category>.from(results[0] as List<Category>)
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      final accs = List<Account>.from(results[1] as List<Account>)
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      setState(() {
        _categories = cats;
        _accounts = accs;
      });
    } catch (e) {
      debugPrint('Error loading reference data for transactions ledger: $e');
    }
  }

  /// Fetches transactions from backend for the active date range and type filter.
  /// Dual-mode search filtering (including strict numeric prefix matching) is applied
  /// client-side so results and filtered summary metrics update instantaneously.
  Future<void> loadTransactions({bool reset = false}) async {
    if (_isLoading) return;

    setState(() {
      _isLoading = true;
      if (reset) {
        _transactions.clear();
        _selectedIds.clear();
        _offset = 0;
        _hasMore = true;
      }
    });

    try {
      final list = await _databaseService.fetchTransactions(
        startDate: _dateRange?.start,
        endDate: _dateRange?.end,
        typeFilter: _selectedTypeFilter,
        limit: _limit,
        offset: _offset,
      );

      if (!mounted) return;
      setState(() {
        _transactions.addAll(list);
        _transactions.sort((a, b) {
          final dateCmp = b.date.compareTo(a.date);
          if (dateCmp != 0) return dateCmp;
          return b.createdAt.compareTo(a.createdAt);
        });
        _offset += list.length;
        if (list.length < _limit) {
          _hasMore = false;
        }
      });
    } catch (e) {
      debugPrint('Error loading transactions: $e');
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    if (_scrollController.position.pixels >=
        _scrollController.position.maxScrollExtent - 240) {
      if (_hasMore && !_isLoading) {
        loadTransactions();
      }
    }
  }

  List<Transaction> get _filteredTransactions {
    if (_searchQuery.trim().isEmpty) return _transactions;
    return _transactions
        .where((tx) => matchesTransactionSearch(tx, _searchQuery))
        .toList();
  }

  void _onSearchChanged(String query) {
    setState(() {
      _searchQuery = query;
    });
  }

  void _clearSearch() {
    _searchController.clear();
    setState(() {
      _searchQuery = '';
    });
  }

  bool _isSameDateRange(DateTimeRange? a, DateTimeRange? b) {
    if (a == null && b == null) return true;
    if (a == null || b == null) return false;
    return a.start.year == b.start.year &&
        a.start.month == b.start.month &&
        a.start.day == b.start.day &&
        a.end.year == b.end.year &&
        a.end.month == b.end.month &&
        a.end.day == b.end.day;
  }

  bool get _hasActiveFilters {
    return _searchQuery.isNotEmpty ||
        !_isSameDateRange(_dateRange, _defaultDateRange) ||
        _selectedTypeFilter != null;
  }

  void _clearAllFilters() {
    _searchController.clear();
    setState(() {
      _searchQuery = '';
      _dateRange = _defaultDateRange;
      _selectedTypeFilter = null;
      _selectedIds.clear();
    });
    loadTransactions(reset: true);
  }

  Future<void> _selectDateRange() async {
    final now = DateTime.now();
    final picked = await showDateRangePicker(
      context: context,
      initialDateRange: _dateRange ?? _defaultDateRange,
      firstDate: DateTime(2000),
      lastDate: DateTime(now.year + 2, 12, 31),
      helpText: 'Select Transaction Date Range',
      saveText: 'Apply',
      builder: (context, child) {
        return Theme(
          data: Theme.of(context).copyWith(
            colorScheme: const ColorScheme.dark(
              primary: AppColors.ledgerLime,
              onPrimary: AppColors.ledgerBackground,
              surface: AppColors.ledgerSurface,
              onSurface: Colors.white,
              secondary: AppColors.ledgerLimeBright,
            ),
            dialogTheme: const DialogThemeData(
              backgroundColor: AppColors.ledgerSurface,
            ),
            scaffoldBackgroundColor: AppColors.ledgerBackground,
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520, maxHeight: 680),
              child: child!,
            ),
          ),
        );
      },
    );

    if (picked != null && !_isSameDateRange(picked, _dateRange)) {
      setState(() => _dateRange = picked);
      loadTransactions(reset: true);
    }
  }

  void _applyDatePreset(String preset) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    DateTimeRange? next;
    switch (preset) {
      case 'this_month':
        next = _buildDefaultDateRange();
        break;
      case 'last_30':
        next = DateTimeRange(
          start: today.subtract(const Duration(days: 29)),
          end: today,
        );
        break;
      case 'last_month':
        final prevStart = DateTime(now.year, now.month - 1, 1);
        final prevEnd = DateTime(now.year, now.month, 0);
        next = DateTimeRange(start: prevStart, end: prevEnd);
        break;
      case 'ytd':
        next = DateTimeRange(start: DateTime(now.year, 1, 1), end: today);
        break;
      case 'all_time':
        next = null;
        break;
      case 'custom':
        _selectDateRange();
        return;
    }

    if (!_isSameDateRange(next, _dateRange)) {
      setState(() => _dateRange = next);
      loadTransactions(reset: true);
    }
  }

  void _openAddTransaction() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => AddTransactionBottomSheet(
        onSaved: () {
          loadTransactions(reset: true);
          widget.onDataChanged?.call();
        },
      ),
    );
  }

  void _openDetailDrawer(Transaction tx) {
    TransactionDetailDrawer.show(
      context,
      transaction: tx,
      categories: _categories,
      accounts: _accounts,
      onSaved: () {
        loadTransactions(reset: true);
        widget.onDataChanged?.call();
      },
    );
  }

  void _toggleSelection(String txId) {
    setState(() {
      if (_selectedIds.contains(txId)) {
        _selectedIds.remove(txId);
      } else {
        _selectedIds.add(txId);
      }
    });
  }

  List<Category> _compatibleCategoriesFor(Transaction tx) {
    if (isTransferTransaction(tx)) {
      return _categories.where((c) => c.type == 'transfer').toList();
    } else if (tx.amount < 0) {
      return _categories.where((c) => c.type == 'expense' || c.type == 'tax').toList();
    } else {
      return _categories
          .where((c) => c.type == 'income' || c.type == 'reimbursement')
          .toList();
    }
  }

  /// Opens a lightweight inline category picker for rapid single-row reassignment.
  Future<void> _showInlineCategoryPicker(Transaction tx) async {
    if (_categories.isEmpty) {
      await _loadReferenceData();
    }
    if (!mounted) return;
    final options = _compatibleCategoriesFor(tx);
    if (options.isEmpty) return;

    final chosen = await _showCategoryPickerDialog(
      title: 'Reassign Category',
      subtitle: formatDisplayDescription(tx.description),
      options: options,
      currentCategoryId: tx.categoryId,
    );

    if (chosen == null || chosen.id == tx.categoryId) return;

    try {
      final updated = await _databaseService.updateTransactionCategory(tx, chosen);
      if (!mounted) return;
      setState(() {
        final idx = _transactions.indexWhere((item) => item.id == tx.id);
        if (idx != -1) {
          _transactions[idx] = updated;
        }
      });
      widget.onDataChanged?.call();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Category updated to ${chosen.name}'),
          backgroundColor: AppColors.ledgerSurface,
          duration: const Duration(seconds: 2),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not update category: $e'),
          backgroundColor: AppColors.ledgerExpense,
        ),
      );
    }
  }

  Future<Category?> _showCategoryPickerDialog({
    required String title,
    String? subtitle,
    required List<Category> options,
    String? currentCategoryId,
  }) async {
    String filterText = '';
    return showDialog<Category>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            final filtered = filterText.trim().isEmpty
                ? options
                : options
                    .where((c) =>
                        c.name.toLowerCase().contains(filterText.trim().toLowerCase()))
                    .toList();
            return AlertDialog(
              backgroundColor: AppColors.ledgerSurface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: const BorderSide(color: AppColors.ledgerBorder),
              ),
              titlePadding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
              contentPadding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              title: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.ledgerMutedText,
                        fontSize: 12,
                        fontWeight: FontWeight.normal,
                      ),
                    ),
                  ],
                ],
              ),
              content: SizedBox(
                width: 340,
                height: 340,
                child: Column(
                  children: [
                    TextField(
                      autofocus: true,
                      style: const TextStyle(color: Colors.white, fontSize: 13),
                      onChanged: (v) => setDialogState(() => filterText = v),
                      decoration: InputDecoration(
                        hintText: 'Filter categories...',
                        hintStyle: const TextStyle(color: AppColors.ledgerMutedText),
                        prefixIcon: const Icon(
                          Icons.search_rounded,
                          size: 18,
                          color: AppColors.ledgerMutedText,
                        ),
                        filled: true,
                        fillColor: AppColors.ledgerBackground,
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide: const BorderSide(color: AppColors.ledgerBorder),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide: const BorderSide(color: AppColors.ledgerBorder),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide: const BorderSide(color: AppColors.ledgerLime),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Expanded(
                      child: ListView.separated(
                        itemCount: filtered.length,
                        separatorBuilder: (_, _) => const Divider(
                          height: 1,
                          color: AppColors.ledgerBorder,
                        ),
                        itemBuilder: (_, index) {
                          final cat = filtered[index];
                          final visual = resolveCategoryVisual(
                            cat.name,
                            categoryType: cat.type,
                            colorHex: cat.colorHex,
                          );
                          final isCurrent = cat.id == currentCategoryId;
                          return ListTile(
                            dense: true,
                            contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                            leading: Container(
                              width: 28,
                              height: 28,
                              decoration: BoxDecoration(
                                color: visual.color.withValues(alpha: 0.14),
                                shape: BoxShape.circle,
                              ),
                              child: Icon(visual.icon, size: 15, color: visual.color),
                            ),
                            title: Text(
                              cat.name,
                              style: TextStyle(
                                color: isCurrent ? AppColors.ledgerLimeBright : Colors.white,
                                fontSize: 13,
                                fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w500,
                              ),
                            ),
                            trailing: isCurrent
                                ? const Icon(
                                    Icons.check_rounded,
                                    size: 16,
                                    color: AppColors.ledgerLimeBright,
                                  )
                                : Text(
                                    cat.type,
                                    style: const TextStyle(
                                      color: AppColors.ledgerMutedText,
                                      fontSize: 10,
                                    ),
                                  ),
                            onTap: () => Navigator.of(ctx).pop(cat),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  // --- BULK ACTIONS ---

  List<Transaction> get _selectedTransactions {
    return _transactions.where((tx) => _selectedIds.contains(tx.id)).toList();
  }

  Future<void> _bulkChangeCategory() async {
    final selected = _selectedTransactions;
    if (selected.isEmpty) return;
    if (_categories.isEmpty) await _loadReferenceData();
    if (!mounted) return;

    final chosen = await _showCategoryPickerDialog(
      title: 'Change Category',
      subtitle: '${selected.length} selected transaction${selected.length == 1 ? '' : 's'}',
      options: _categories,
    );
    if (chosen == null) return;

    setState(() => _isBulkProcessing = true);
    try {
      await _databaseService.bulkUpdateTransactionCategories(selected, chosen);
      if (!mounted) return;
      setState(() => _selectedIds.clear());
      await loadTransactions(reset: true);
      widget.onDataChanged?.call();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Updated category to "${chosen.name}" for ${selected.length} items'),
          backgroundColor: AppColors.ledgerSurface,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Bulk category update failed: $e'),
          backgroundColor: AppColors.ledgerExpense,
        ),
      );
    } finally {
      if (mounted) setState(() => _isBulkProcessing = false);
    }
  }

  Future<void> _bulkAddTag() async {
    final selected = _selectedTransactions;
    if (selected.isEmpty) return;

    final tagController = TextEditingController();
    final newTag = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.ledgerSurface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: AppColors.ledgerBorder),
        ),
        title: Text(
          'Add Tag to ${selected.length} Transaction${selected.length == 1 ? '' : 's'}',
          style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700),
        ),
        content: TextField(
          controller: tagController,
          autofocus: true,
          style: const TextStyle(color: Colors.white, fontSize: 14),
          onSubmitted: (val) => Navigator.of(ctx).pop(val.trim()),
          decoration: InputDecoration(
            hintText: 'e.g. reimbursable, trip, tax-deductible',
            hintStyle: const TextStyle(color: AppColors.ledgerMutedText, fontSize: 13),
            filled: true,
            fillColor: AppColors.ledgerBackground,
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: const BorderSide(color: AppColors.ledgerBorder),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: const BorderSide(color: AppColors.ledgerLime),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel', style: TextStyle(color: Colors.white70)),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(tagController.text.trim()),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.ledgerLime,
              foregroundColor: AppColors.ledgerBackground,
            ),
            child: const Text('Add Tag'),
          ),
        ],
      ),
    );
    tagController.dispose();

    if (newTag == null || newTag.trim().isEmpty) return;

    setState(() => _isBulkProcessing = true);
    try {
      for (final tx in selected) {
        final nextTags = appendTagToRawString(tx.tags, newTag);
        await _databaseService.updateTransactionTags(tx, nextTags);
      }
      if (!mounted) return;
      setState(() => _selectedIds.clear());
      await loadTransactions(reset: true);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Added tag "#${newTag.trim()}" to ${selected.length} items'),
          backgroundColor: AppColors.ledgerSurface,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Bulk tag update failed: $e'),
          backgroundColor: AppColors.ledgerExpense,
        ),
      );
    } finally {
      if (mounted) setState(() => _isBulkProcessing = false);
    }
  }

  Future<void> _bulkDelete() async {
    final selected = _selectedTransactions;
    if (selected.isEmpty) return;

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.ledgerSurface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: AppColors.ledgerBorder),
        ),
        title: Text(
          'Delete ${selected.length} Transaction${selected.length == 1 ? '' : 's'}?',
          style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700),
        ),
        content: const Text(
          'This will permanently delete the selected transactions and revert their account balance impacts.',
          style: TextStyle(color: AppColors.ledgerMutedText, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel', style: TextStyle(color: Colors.white70)),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.ledgerExpense,
              foregroundColor: AppColors.ledgerBackground,
            ),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirm != true) return;

    setState(() => _isBulkProcessing = true);
    try {
      await _databaseService.bulkDeleteTransactions(selected);
      if (!mounted) return;
      setState(() => _selectedIds.clear());
      await loadTransactions(reset: true);
      widget.onDataChanged?.call();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Deleted ${selected.length} transaction${selected.length == 1 ? '' : 's'}'),
          backgroundColor: AppColors.ledgerSurface,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Bulk delete failed: $e'),
          backgroundColor: AppColors.ledgerExpense,
        ),
      );
    } finally {
      if (mounted) setState(() => _isBulkProcessing = false);
    }
  }

  // --- UI BUILDERS ---

  @override
  Widget build(BuildContext context) {
    final filtered = _filteredTransactions;
    final summaries = computeCurrencySummaries(filtered);
    final groups = groupTransactionsByDate(filtered);
    final isWide = MediaQuery.of(context).size.width >= 760;

    return Scaffold(
      backgroundColor: AppColors.ledgerBackground,
      body: Stack(
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1200),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // 1. Dedicated View Header
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      isWide ? 24 : 16,
                      isWide ? 24 : 16,
                      isWide ? 24 : 16,
                      14,
                    ),
                    child: _buildHeader(isWide),
                  ),

                  // 2. Search Bar & Filter Controls
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: isWide ? 24 : 16),
                    child: _buildSearchAndFilters(isWide),
                  ),
                  const SizedBox(height: 12),

                  // 3. Filtered Summary Metrics Strip
                  Padding(
                    padding: EdgeInsets.symmetric(horizontal: isWide ? 24 : 16),
                    child: _buildSummaryStrip(filtered.length, summaries),
                  ),
                  const SizedBox(height: 14),

                  // 4. Compact Grouped Financial Ledger
                  Expanded(
                    child: _buildLedgerBody(filtered, groups, isWide),
                  ),
                ],
              ),
            ),
          ),

          // 5. Floating Bulk Action Bar
          AnimatedPositioned(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOutCubic,
            left: 16,
            right: 16,
            bottom: _selectedIds.isNotEmpty ? 20 : -96,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: _buildBulkActionBar(filtered),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader(bool isWide) {
    final datePickerPill = Container(
      height: 38,
      decoration: BoxDecoration(
        color: AppColors.ledgerSurface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.ledgerBorder),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            onTap: _selectDateRange,
            borderRadius: const BorderRadius.horizontal(left: Radius.circular(10)),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.calendar_month_outlined,
                    size: 16,
                    color: AppColors.ledgerLimeBright,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    formatDateRangeLabel(_dateRange),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
          ),
          Container(width: 1, height: 20, color: AppColors.ledgerBorder),
          PopupMenuButton<String>(
            tooltip: 'Date Presets',
            color: AppColors.ledgerSurface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
              side: const BorderSide(color: AppColors.ledgerBorder),
            ),
            onSelected: _applyDatePreset,
            itemBuilder: (_) => const [
              PopupMenuItem(
                value: 'this_month',
                child: Text('This Month', style: TextStyle(color: Colors.white, fontSize: 13)),
              ),
              PopupMenuItem(
                value: 'last_30',
                child: Text('Last 30 Days', style: TextStyle(color: Colors.white, fontSize: 13)),
              ),
              PopupMenuItem(
                value: 'last_month',
                child: Text('Last Month', style: TextStyle(color: Colors.white, fontSize: 13)),
              ),
              PopupMenuItem(
                value: 'ytd',
                child: Text('Year to Date', style: TextStyle(color: Colors.white, fontSize: 13)),
              ),
              PopupMenuDivider(),
              PopupMenuItem(
                value: 'custom',
                child: Text('Custom Range...', style: TextStyle(color: AppColors.ledgerLimeBright, fontSize: 13)),
              ),
              PopupMenuItem(
                value: 'all_time',
                child: Text('All Time', style: TextStyle(color: AppColors.ledgerMutedText, fontSize: 13)),
              ),
            ],
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              child: Icon(
                Icons.keyboard_arrow_down_rounded,
                size: 18,
                color: AppColors.ledgerMutedText,
              ),
            ),
          ),
        ],
      ),
    );

    final addButton = SizedBox(
      height: 38,
      child: ElevatedButton.icon(
        onPressed: _openAddTransaction,
        style: ElevatedButton.styleFrom(
          backgroundColor: AppColors.ledgerLime,
          foregroundColor: AppColors.ledgerBackground,
          elevation: 0,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
        icon: const Icon(Icons.add_rounded, size: 18),
        label: const Text(
          'Add Transaction',
          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
        ),
      ),
    );

    if (isWide) {
      return Row(
        children: [
          const Text(
            'Transactions',
            style: TextStyle(
              color: Colors.white,
              fontSize: 24,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.4,
            ),
          ),
          const Spacer(),
          datePickerPill,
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
              'Transactions',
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
        datePickerPill,
      ],
    );
  }

  Widget _buildSearchAndFilters(bool isWide) {
    final isNumeric = _searchQuery.trim().isNotEmpty && isNumericSearchQuery(_searchQuery);
    final isMac = defaultTargetPlatform == TargetPlatform.macOS;
    final shortcutLabel = isMac ? '⌘K' : '/';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Dual-Mode Search Bar
        SizedBox(
          height: 44,
          child: TextField(
            controller: _searchController,
            focusNode: _searchFocusNode,
            onChanged: _onSearchChanged,
            style: const TextStyle(color: Colors.white, fontSize: 13.5),
            decoration: InputDecoration(
              hintText: 'Search description, category, tags, account, or amount prefix (e.g. 23, 21,5)...',
              hintStyle: const TextStyle(color: AppColors.ledgerMutedText, fontSize: 13),
              prefixIcon: Icon(
                isNumeric ? Icons.tag_rounded : Icons.search_rounded,
                size: 18,
                color: _searchQuery.isNotEmpty
                    ? AppColors.ledgerLimeBright
                    : AppColors.ledgerMutedText,
              ),
              suffixIcon: _searchQuery.isNotEmpty
                  ? Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (isNumeric && isWide)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: AppColors.ledgerLime.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: AppColors.ledgerLime.withValues(alpha: 0.35),
                              ),
                            ),
                            child: const Text(
                              'Amount prefix',
                              style: TextStyle(
                                color: AppColors.ledgerLimeBright,
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        IconButton(
                          tooltip: 'Clear search',
                          onPressed: _clearSearch,
                          icon: const Icon(
                            Icons.close_rounded,
                            size: 17,
                            color: AppColors.ledgerMutedText,
                          ),
                        ),
                      ],
                    )
                  : Padding(
                      padding: const EdgeInsets.only(right: 10),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                            decoration: BoxDecoration(
                              color: AppColors.ledgerRowHover,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: AppColors.ledgerBorder),
                            ),
                            child: Text(
                              shortcutLabel,
                              style: const TextStyle(
                                color: AppColors.ledgerMutedText,
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
              filled: true,
              fillColor: AppColors.ledgerSurface,
              contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: AppColors.ledgerBorder),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: const BorderSide(color: AppColors.ledgerLime, width: 1.4),
              ),
            ),
          ),
        ),
        const SizedBox(height: 10),

        // Type Filter Pills + Clear Filters
        Row(
          children: [
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    _buildTypePill('All', null),
                    const SizedBox(width: 8),
                    _buildTypePill('Expense', 'expense'),
                    const SizedBox(width: 8),
                    _buildTypePill('Income', 'income'),
                    const SizedBox(width: 8),
                    _buildTypePill('Transfer', 'transfer'),
                  ],
                ),
              ),
            ),
            if (_hasActiveFilters) ...[
              const SizedBox(width: 8),
              TextButton.icon(
                onPressed: _clearAllFilters,
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.ledgerMutedText,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  visualDensity: VisualDensity.compact,
                ),
                icon: const Icon(Icons.filter_alt_off_outlined, size: 15),
                label: const Text('Reset', style: TextStyle(fontSize: 12)),
              ),
            ],
          ],
        ),
      ],
    );
  }

  Widget _buildTypePill(String label, String? typeValue) {
    final isSelected = _selectedTypeFilter == typeValue;
    return InkWell(
      onTap: () {
        if (_selectedTypeFilter == typeValue) return;
        setState(() => _selectedTypeFilter = typeValue);
        loadTransactions(reset: true);
      },
      borderRadius: BorderRadius.circular(8),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: isSelected
              ? AppColors.ledgerLime.withValues(alpha: 0.16)
              : AppColors.ledgerSurface,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: isSelected ? AppColors.ledgerLime : AppColors.ledgerBorder,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: isSelected ? AppColors.ledgerLimeBright : AppColors.ledgerMutedText,
            fontSize: 12,
            fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      ),
    );
  }

  Widget _buildSummaryStrip(int totalCount, List<CurrencySummary> summaries) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.ledgerSurface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.ledgerBorder),
      ),
      child: Wrap(
        spacing: 16,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          // Total Filtered Count
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.receipt_long_outlined,
                size: 15,
                color: AppColors.ledgerLimeBright,
              ),
              const SizedBox(width: 6),
              Text(
                '$totalCount ${totalCount == 1 ? 'transaction' : 'transactions'}',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),

          // Per-currency metrics (never combines mixed currencies)
          for (final summary in summaries) ...[
            Container(width: 1, height: 16, color: AppColors.ledgerBorder),
            _buildCurrencyMetricGroup(summary),
          ],
        ],
      ),
    );
  }

  Widget _buildCurrencyMetricGroup(CurrencySummary summary) {
    final showTransfersOnly = _selectedTypeFilter == 'transfer' ||
        (summary.outflow == 0 && summary.inflow == 0 && summary.transferCount > 0);

    if (showTransfersOnly) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildCurrencyBadge(summary.currency),
          const SizedBox(width: 8),
          const Text(
            'Transfers ',
            style: TextStyle(color: AppColors.ledgerMutedText, fontSize: 12),
          ),
          Text(
            formatLedgerAmount(summary.transferVolume, currency: summary.currency),
            style: const TextStyle(
              color: AppColors.ledgerTransfer,
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ],
      );
    }

    final netColor = summary.net > 0
        ? AppColors.ledgerIncome
        : (summary.net < 0 ? AppColors.ledgerExpense : Colors.white70);

    return Wrap(
      spacing: 12,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        _buildCurrencyBadge(summary.currency),
        if (summary.outflow < 0)
          _buildMetricItem(
            label: 'Outflow',
            value: formatLedgerAmount(summary.outflow, currency: summary.currency),
            valueColor: AppColors.ledgerExpense,
          ),
        if (summary.inflow > 0)
          _buildMetricItem(
            label: 'Inflow',
            value: formatLedgerAmount(
              summary.inflow,
              showPlus: true,
              currency: summary.currency,
            ),
            valueColor: AppColors.ledgerIncome,
          ),
        _buildMetricItem(
          label: 'Net',
          value: formatLedgerAmount(
            summary.net,
            showPlus: summary.net > 0,
            currency: summary.currency,
          ),
          valueColor: netColor,
          emphasize: true,
        ),
      ],
    );
  }

  Widget _buildCurrencyBadge(String currency) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: AppColors.ledgerBackground,
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: AppColors.ledgerBorder),
      ),
      child: Text(
        currency,
        style: const TextStyle(
          color: AppColors.ledgerMutedText,
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.6,
        ),
      ),
    );
  }

  Widget _buildMetricItem({
    required String label,
    required String value,
    required Color valueColor,
    bool emphasize = false,
  }) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '$label ',
          style: const TextStyle(color: AppColors.ledgerMutedText, fontSize: 12),
        ),
        Text(
          value,
          style: TextStyle(
            color: valueColor,
            fontSize: 12.5,
            fontWeight: emphasize ? FontWeight.w700 : FontWeight.w600,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }

  Widget _buildLedgerBody(
    List<Transaction> filtered,
    List<DailyTransactionGroup> groups,
    bool isWide,
  ) {
    if (_transactions.isEmpty && _isLoading) {
      return const Center(
        child: CircularProgressIndicator(
          valueColor: AlwaysStoppedAnimation<Color>(AppColors.ledgerLime),
        ),
      );
    }

    if (filtered.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: AppColors.ledgerSurface,
                  shape: BoxShape.circle,
                  border: Border.all(color: AppColors.ledgerBorder),
                ),
                child: const Icon(
                  Icons.search_off_rounded,
                  color: AppColors.ledgerMutedText,
                  size: 22,
                ),
              ),
              const SizedBox(height: 12),
              const Text(
                'No matching transactions',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                _searchQuery.isNotEmpty
                    ? 'Try adjusting your search term or date range.'
                    : 'No transactions recorded for ${formatDateRangeLabel(_dateRange)}.',
                style: const TextStyle(color: AppColors.ledgerMutedText, fontSize: 13),
              ),
              if (_hasActiveFilters) ...[
                const SizedBox(height: 14),
                OutlinedButton(
                  onPressed: _clearAllFilters,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.ledgerLimeBright,
                    side: const BorderSide(color: AppColors.ledgerLime),
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  ),
                  child: const Text('Reset Filters', style: TextStyle(fontSize: 12.5)),
                ),
              ],
            ],
          ),
        ),
      );
    }

    final horizontalPad = isWide ? 24.0 : 16.0;
    final bottomPad = _selectedIds.isNotEmpty ? 96.0 : 32.0;

    return ListView.builder(
      controller: _scrollController,
      padding: EdgeInsets.fromLTRB(horizontalPad, 0, horizontalPad, bottomPad),
      itemCount: groups.length + (_hasMore ? 1 : 0),
      itemBuilder: (context, groupIndex) {
        if (groupIndex == groups.length) {
          return const Padding(
            padding: EdgeInsets.symmetric(vertical: 20),
            child: Center(
              child: CircularProgressIndicator(
                strokeWidth: 2.2,
                valueColor: AlwaysStoppedAnimation<Color>(AppColors.ledgerLime),
              ),
            ),
          );
        }

        final group = groups[groupIndex];
        return Padding(
          padding: const EdgeInsets.only(bottom: 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Date Section Header with Daily Subtotal(s)
              _buildDateSectionHeader(group),
              const SizedBox(height: 6),

              // Compact Ledger Container for the day's rows
              Container(
                decoration: BoxDecoration(
                  color: AppColors.ledgerSurface,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppColors.ledgerBorder),
                ),
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: [
                    for (int i = 0; i < group.transactions.length; i++) ...[
                      if (i > 0)
                        const Divider(
                          height: 1,
                          thickness: 1,
                          color: AppColors.ledgerBorder,
                        ),
                      _LedgerTransactionRow(
                        transaction: group.transactions[i],
                        isSelected: _selectedIds.contains(group.transactions[i].id),
                        isBulkMode: _selectedIds.isNotEmpty,
                        isWide: isWide,
                        onToggleSelect: () => _toggleSelection(group.transactions[i].id),
                        onTapRow: () => _openDetailDrawer(group.transactions[i]),
                        onTapCategory: () => _showInlineCategoryPicker(group.transactions[i]),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildDateSectionHeader(DailyTransactionGroup group) {
    final subtotalEntries = group.dailyNetByCurrency.entries.toList();
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      child: Row(
        children: [
          Text(
            group.formattedHeaderDate,
            style: const TextStyle(
              color: AppColors.ledgerMutedText,
              fontSize: 12,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.3,
            ),
          ),
          const SizedBox(width: 8),
          Text(
            '(${group.transactions.length})',
            style: TextStyle(
              color: AppColors.ledgerMutedText.withValues(alpha: 0.65),
              fontSize: 11,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const Spacer(),
          if (subtotalEntries.isNotEmpty)
            Wrap(
              spacing: 10,
              children: subtotalEntries.map((entry) {
                final val = entry.value;
                final color = val > 0
                    ? AppColors.ledgerIncome
                    : (val < 0 ? AppColors.ledgerMutedText : AppColors.ledgerMutedText);
                return Text(
                  formatLedgerAmount(
                    val,
                    showPlus: val > 0,
                    currency: entry.key,
                  ),
                  style: TextStyle(
                    color: color,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                );
              }).toList(),
            ),
        ],
      ),
    );
  }

  Widget _buildBulkActionBar(List<Transaction> filtered) {
    final allFilteredSelected = filtered.isNotEmpty &&
        filtered.every((tx) => _selectedIds.contains(tx.id));

    return Material(
      color: Colors.transparent,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: const Color(0xFF18181D),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: AppColors.ledgerLime.withValues(alpha: 0.45),
            width: 1,
          ),
          boxShadow: const [
            BoxShadow(
              color: Color(0xAA000000),
              blurRadius: 24,
              offset: Offset(0, 8),
            ),
          ],
        ),
        child: Wrap(
          spacing: 10,
          runSpacing: 8,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: AppColors.ledgerLime.withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    '${_selectedIds.length} selected',
                    style: const TextStyle(
                      color: AppColors.ledgerLimeBright,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                TextButton(
                  onPressed: _isBulkProcessing
                      ? null
                      : () {
                          setState(() {
                            if (allFilteredSelected) {
                              _selectedIds.clear();
                            } else {
                              _selectedIds.addAll(filtered.map((tx) => tx.id));
                            }
                          });
                        },
                  style: TextButton.styleFrom(
                    foregroundColor: Colors.white70,
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  child: Text(
                    allFilteredSelected ? 'Deselect All' : 'Select All',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ],
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _buildBulkActionButton(
                  icon: Icons.category_outlined,
                  label: 'Category',
                  color: Colors.white,
                  onTap: _isBulkProcessing ? null : _bulkChangeCategory,
                ),
                const SizedBox(width: 8),
                _buildBulkActionButton(
                  icon: Icons.sell_outlined,
                  label: 'Add Tag',
                  color: Colors.white,
                  onTap: _isBulkProcessing ? null : _bulkAddTag,
                ),
                const SizedBox(width: 8),
                _buildBulkActionButton(
                  icon: Icons.delete_outline_rounded,
                  label: 'Delete',
                  color: AppColors.ledgerExpense,
                  onTap: _isBulkProcessing ? null : _bulkDelete,
                ),
                const SizedBox(width: 4),
                IconButton(
                  tooltip: 'Clear selection',
                  visualDensity: VisualDensity.compact,
                  onPressed: _isBulkProcessing
                      ? null
                      : () => setState(() => _selectedIds.clear()),
                  icon: const Icon(
                    Icons.close_rounded,
                    size: 18,
                    color: AppColors.ledgerMutedText,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBulkActionButton({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback? onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: AppColors.ledgerRowHover,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: AppColors.ledgerBorder),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 15, color: color),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                color: color,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Compact, scannable ledger row (~54px height) with hover checkbox, category icon,
/// title-cased description, clickable category pill, dedicated account/currency column,
/// 24hr timestamp, and right-aligned tabular amount.
class _LedgerTransactionRow extends StatefulWidget {
  final Transaction transaction;
  final bool isSelected;
  final bool isBulkMode;
  final bool isWide;
  final VoidCallback onToggleSelect;
  final VoidCallback onTapRow;
  final VoidCallback onTapCategory;

  const _LedgerTransactionRow({
    required this.transaction,
    required this.isSelected,
    required this.isBulkMode,
    required this.isWide,
    required this.onToggleSelect,
    required this.onTapRow,
    required this.onTapCategory,
  });

  @override
  State<_LedgerTransactionRow> createState() => _LedgerTransactionRowState();
}

class _LedgerTransactionRowState extends State<_LedgerTransactionRow> {
  bool _isHovered = false;

  @override
  Widget build(BuildContext context) {
    final tx = widget.transaction;
    final isTransfer = isTransferTransaction(tx);
    final isIncome = tx.amount > 0;
    final visual = resolveCategoryVisual(
      tx.categoryName,
      categoryType: tx.categoryType,
    );
    final visibleTags = parseVisibleTags(tx.tags);

    final amountColor = isTransfer
        ? AppColors.ledgerTransfer
        : (isIncome ? AppColors.ledgerIncome : AppColors.ledgerExpense);

    final rowBg = widget.isSelected
        ? AppColors.ledgerLime.withValues(alpha: 0.08)
        : (_isHovered ? AppColors.ledgerRowHover : AppColors.ledgerSurface);

    final showCheckbox = _isHovered || widget.isSelected || widget.isBulkMode;

    return MouseRegion(
      onEnter: (_) => setState(() => _isHovered = true),
      onExit: (_) => setState(() => _isHovered = false),
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTapRow,
        onLongPress: widget.onToggleSelect,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          constraints: const BoxConstraints(minHeight: 54),
          padding: EdgeInsets.symmetric(
            horizontal: widget.isWide ? 14 : 10,
            vertical: 8,
          ),
          color: rowBg,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              // Column 1: Hover/Selection Checkbox + Circular Category Icon
              SizedBox(
                width: 24,
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 120),
                  opacity: showCheckbox ? 1.0 : 0.0,
                  child: IgnorePointer(
                    ignoring: !showCheckbox,
                    child: GestureDetector(
                      onTap: widget.onToggleSelect,
                      behavior: HitTestBehavior.opaque,
                      child: Center(
                        child: Container(
                          width: 17,
                          height: 17,
                          decoration: BoxDecoration(
                            color: widget.isSelected
                                ? AppColors.ledgerLime
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(4),
                            border: Border.all(
                              color: widget.isSelected
                                  ? AppColors.ledgerLime
                                  : Colors.white38,
                              width: 1.4,
                            ),
                          ),
                          child: widget.isSelected
                              ? const Icon(
                                  Icons.check_rounded,
                                  size: 13,
                                  color: AppColors.ledgerBackground,
                                )
                              : null,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: visual.color.withValues(alpha: 0.14),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: visual.color.withValues(alpha: 0.28),
                    width: 1,
                  ),
                ),
                child: Icon(visual.icon, size: 16, color: visual.color),
              ),
              const SizedBox(width: 12),

              // Column 2: Title-cased Description + Clickable Category Pill (+ tags)
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            formatDisplayDescription(tx.description),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        // Clickable Category Pill for fast inline reassignment
                        GestureDetector(
                          onTap: widget.onTapCategory,
                          child: Tooltip(
                            message: 'Click to reassign category',
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2.5,
                              ),
                              decoration: BoxDecoration(
                                color: visual.color.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(
                                  color: visual.color.withValues(alpha: 0.30),
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    tx.categoryName ?? 'Uncategorized',
                                    style: TextStyle(
                                      color: visual.color,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(width: 2),
                                  Icon(
                                    Icons.expand_more_rounded,
                                    size: 13,
                                    color: visual.color.withValues(alpha: 0.8),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        if (widget.isWide && visibleTags.isNotEmpty) ...[
                          const SizedBox(width: 6),
                          ...visibleTags.take(2).map(
                                (tag) => Padding(
                                  padding: const EdgeInsets.only(right: 4),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: Colors.white.withValues(alpha: 0.05),
                                      borderRadius: BorderRadius.circular(5),
                                      border: Border.all(color: AppColors.ledgerBorder),
                                    ),
                                    child: Text(
                                      '#$tag',
                                      style: const TextStyle(
                                        color: AppColors.ledgerMutedText,
                                        fontSize: 10,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          if (visibleTags.length > 2)
                            Text(
                              '+${visibleTags.length - 2}',
                              style: const TextStyle(
                                color: AppColors.ledgerMutedText,
                                fontSize: 10,
                              ),
                            ),
                        ],
                      ],
                    ),
                    // Compact secondary meta on narrow screens
                    if (!widget.isWide) ...[
                      const SizedBox(height: 3),
                      Row(
                        children: [
                          Text(
                            '${tx.accountName ?? "Unknown"} • ${tx.currency}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: AppColors.ledgerMutedText,
                              fontSize: 11,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            format24HourTimestamp(tx.date),
                            style: TextStyle(
                              color: AppColors.ledgerMutedText.withValues(alpha: 0.75),
                              fontSize: 10.5,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),

              // Column 3: Dedicated Account & Currency Pill (middle-right on desktop/tablet)
              if (widget.isWide) ...[
                const SizedBox(width: 12),
                SizedBox(
                  width: 190,
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: AppColors.ledgerBackground,
                        borderRadius: BorderRadius.circular(7),
                        border: Border.all(color: AppColors.ledgerBorder),
                      ),
                      child: Text(
                        '${tx.accountName ?? "Unknown"} • ${tx.currency}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
                ),
              ],

              // Column 4: Right-Aligned Tabular Amount + 24hr Timestamp
              const SizedBox(width: 14),
              SizedBox(
                width: widget.isWide ? 148 : 112,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      formatLedgerAmount(
                        tx.amount,
                        showPlus: isIncome,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.right,
                      style: TextStyle(
                        color: amountColor,
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    if (widget.isWide) ...[
                      const SizedBox(height: 2),
                      Text(
                        format24HourTimestamp(tx.date),
                        textAlign: TextAlign.right,
                        style: TextStyle(
                          color: AppColors.ledgerMutedText.withValues(alpha: 0.78),
                          fontSize: 11,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
