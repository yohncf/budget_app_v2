import 'dart:math';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../core/config/app_colors.dart';
import '../../core/models/models.dart';
import '../../core/services/database_service.dart';
import 'add_transaction_bottom_sheet.dart';
import 'transaction_ledger_utils.dart';

/// Slide-over detail and edit drawer opened when clicking a ledger row.
class TransactionDetailDrawer extends StatefulWidget {
  final Transaction transaction;
  final List<Category> categories;
  final List<Account> accounts;
  final VoidCallback onSaved;

  const TransactionDetailDrawer({
    super.key,
    required this.transaction,
    required this.categories,
    required this.accounts,
    required this.onSaved,
  });

  /// Presents the drawer sliding in from the right edge of the viewport.
  static Future<void> show(
    BuildContext context, {
    required Transaction transaction,
    required List<Category> categories,
    required List<Account> accounts,
    required VoidCallback onSaved,
  }) {
    return showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Transaction details',
      barrierColor: Colors.black.withValues(alpha: 0.65),
      transitionDuration: const Duration(milliseconds: 220),
      pageBuilder: (context, animation, secondaryAnimation) {
        return Align(
          alignment: Alignment.centerRight,
          child: TransactionDetailDrawer(
            transaction: transaction,
            categories: categories,
            accounts: accounts,
            onSaved: onSaved,
          ),
        );
      },
      transitionBuilder: (context, animation, secondaryAnimation, child) {
        final curved = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic,
        );
        return SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(1.0, 0.0),
            end: Offset.zero,
          ).animate(curved),
          child: child,
        );
      },
    );
  }

  @override
  State<TransactionDetailDrawer> createState() => _TransactionDetailDrawerState();
}

class _TransactionDetailDrawerState extends State<TransactionDetailDrawer> {
  final _formKey = GlobalKey<FormState>();
  final _databaseService = DatabaseService();

  late int _typeIndex; // 0 = Expense, 1 = Income, 2 = Transfer
  late DateTime _selectedDate;
  late String _currency;
  late String _status;
  String? _categoryId;
  String? _accountId;
  String? _destAccountId;
  late bool _isRecurring;
  String? _recurringId;
  late List<String> _visibleTags;
  String? _transferPairTag;

  late final TextEditingController _amountController;
  late final TextEditingController _descriptionController;
  final _newTagController = TextEditingController();

  List<Category> _categories = [];
  List<Account> _accounts = [];
  List<Map<String, dynamic>> _recurringBudgets = [];
  Transaction? _counterpartTx;

  bool _isLoadingMeta = true;
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    final tx = widget.transaction;
    final isTransfer = isTransferTransaction(tx);
    _typeIndex = isTransfer ? 2 : (tx.amount < 0 ? 0 : 1);
    _selectedDate = tx.date.toLocal();
    _currency = tx.currency.isEmpty ? 'MXN' : tx.currency;
    _status = tx.status.isEmpty ? 'cleared' : tx.status;
    _categoryId = tx.categoryId;
    _accountId = tx.accountId;
    _isRecurring = tx.isRecurring;
    _recurringId = tx.recurringId;
    _visibleTags = List<String>.from(parseVisibleTags(tx.tags));
    _transferPairTag = extractTransferPairTag(tx.tags);

    _amountController = TextEditingController(
      text: tx.amount.abs().toStringAsFixed(2),
    );
    // Keep raw description intact when opening edit mode
    _descriptionController = TextEditingController(
      text: tx.description ?? '',
    );

    _categories = List<Category>.from(widget.categories);
    _accounts = widget.accounts.where((a) => a.status != 'archived').toList();
    _loadSupplementalMeta();
  }

  @override
  void dispose() {
    _amountController.dispose();
    _descriptionController.dispose();
    _newTagController.dispose();
    super.dispose();
  }

  Future<void> _loadSupplementalMeta() async {
    try {
      final futures = await Future.wait<dynamic>([
        if (_categories.isEmpty) _databaseService.fetchCategories() else Future.value(_categories),
        if (_accounts.isEmpty) _databaseService.fetchAccounts() else Future.value(_accounts),
        _databaseService.fetchActiveRecurringBudgets(),
        if (_transferPairTag != null)
          _databaseService.fetchTransferCounterpart(widget.transaction.id, _transferPairTag!)
        else
          Future.value(null),
      ]);

      final loadedCats = List<Category>.from(futures[0] as List<Category>)
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      final loadedAccs = (futures[1] as List<Account>)
          .where((a) => a.status != 'archived' || a.id == widget.transaction.accountId)
          .toList()
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      final recurring = futures[2] as List<Map<String, dynamic>>;
      final counterpart = futures[3] as Transaction?;

      if (!mounted) return;
      setState(() {
        _categories = loadedCats;
        _accounts = loadedAccs;
        _recurringBudgets = recurring;
        _counterpartTx = counterpart;

        if (_typeIndex == 2 && counterpart != null) {
          if (widget.transaction.amount < 0) {
            _accountId = widget.transaction.accountId;
            _destAccountId = counterpart.accountId;
          } else {
            _accountId = counterpart.accountId;
            _destAccountId = widget.transaction.accountId;
          }
        }
        _isLoadingMeta = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _isLoadingMeta = false);
    }
  }

  Color get _activeAccent {
    if (_typeIndex == 0) return AppColors.ledgerExpense;
    if (_typeIndex == 1) return AppColors.ledgerIncome;
    return AppColors.ledgerTransfer;
  }

  List<Category> _filteredCategories() {
    if (_typeIndex == 0) {
      return _categories.where((c) => c.type == 'expense' || c.type == 'tax').toList();
    } else if (_typeIndex == 1) {
      return _categories.where((c) => c.type == 'income' || c.type == 'reimbursement').toList();
    }
    return _categories.where((c) => c.type == 'transfer').toList();
  }

  List<Account> _filteredAccounts() {
    if (_typeIndex == 0) {
      return _accounts
          .where((acc) => acc.accountGroup == 'credit' || acc.type == 'checking' || acc.id == _accountId)
          .toList();
    } else if (_typeIndex == 1) {
      final cat = _categories.cast<Category?>().firstWhere(
            (c) => c?.id == _categoryId,
            orElse: () => null,
          );
      final isReimbursement = cat != null &&
          (cat.type == 'reimbursement' || cat.name.toLowerCase().contains('reimbursement'));
      return _accounts
          .where(
            (acc) =>
                acc.accountGroup == 'liquid_assets' ||
                acc.accountGroup == 'retirement' ||
                (isReimbursement && acc.accountGroup == 'credit') ||
                acc.id == _accountId,
          )
          .toList();
    }
    return _accounts.where((acc) => acc.accountGroup != 'capital' || acc.id == _accountId || acc.id == _destAccountId).toList();
  }

  void _onTypeChanged(int newIndex) {
    if (newIndex == _typeIndex) return;
    setState(() {
      _typeIndex = newIndex;
      final cats = _filteredCategories();
      if (!cats.any((c) => c.id == _categoryId)) {
        _categoryId = cats.isNotEmpty ? cats.first.id : null;
      }
      _syncRecurringForCategory();
    });
  }

  void _syncRecurringForCategory() {
    if (_typeIndex == 2 || _categoryId == null) {
      _isRecurring = false;
      _recurringId = null;
      return;
    }
    final match = _recurringBudgets.firstWhere(
      (r) => r['category_id'] == _categoryId,
      orElse: () => <String, dynamic>{},
    );
    if (match.isNotEmpty) {
      _isRecurring = true;
      _recurringId = match['id'] as String?;
    } else {
      _isRecurring = false;
      _recurringId = null;
    }
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _selectedDate,
      firstDate: DateTime(2000),
      lastDate: DateTime.now().add(const Duration(days: 365)),
      builder: (context, child) => Theme(
        data: Theme.of(context).copyWith(
          colorScheme: const ColorScheme.dark(
            primary: AppColors.ledgerLime,
            onPrimary: AppColors.ledgerBackground,
            surface: AppColors.ledgerSurface,
            onSurface: Colors.white,
          ),
        ),
        child: child!,
      ),
    );
    if (picked != null) {
      setState(() {
        _selectedDate = DateTime(
          picked.year,
          picked.month,
          picked.day,
          _selectedDate.hour,
          _selectedDate.minute,
          _selectedDate.second,
        );
      });
    }
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(_selectedDate),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
        child: Theme(
          data: Theme.of(context).copyWith(
            colorScheme: const ColorScheme.dark(
              primary: AppColors.ledgerLime,
              onPrimary: AppColors.ledgerBackground,
              surface: AppColors.ledgerSurface,
              onSurface: Colors.white,
            ),
          ),
          child: child!,
        ),
      ),
    );
    if (picked != null) {
      setState(() {
        _selectedDate = DateTime(
          _selectedDate.year,
          _selectedDate.month,
          _selectedDate.day,
          picked.hour,
          picked.minute,
          _selectedDate.second,
        );
      });
    }
  }

  void _addTagFromInput() {
    final clean = _newTagController.text.trim().replaceAll(',', '');
    if (clean.isEmpty) return;
    if (!_visibleTags.any((t) => t.toLowerCase() == clean.toLowerCase())) {
      setState(() {
        _visibleTags.add(clean);
      });
    }
    _newTagController.clear();
  }

  String _generateUuid() {
    final random = Random.secure();
    final values = List<int>.generate(16, (i) => random.nextInt(256));
    values[6] = (values[6] & 0x0f) | 0x40;
    values[8] = (values[8] & 0x3f) | 0x80;
    final buffer = StringBuffer();
    for (int i = 0; i < 16; i++) {
      if (i == 4 || i == 6 || i == 8 || i == 10) buffer.write('-');
      buffer.write(values[i].toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    if (_accountId == null || _categoryId == null) return;

    if (_typeIndex == 2 && (_destAccountId == null || _accountId == _destAccountId)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please choose different source and destination accounts.'),
          backgroundColor: AppColors.ledgerExpense,
        ),
      );
      return;
    }

    setState(() => _isSaving = true);
    try {
      final enteredAmount = double.parse(_amountController.text.trim());
      final rawDescription = _descriptionController.text.trim().isEmpty
          ? null
          : _descriptionController.text.trim();

      final selectedCat = _categories.firstWhere(
        (c) => c.id == _categoryId,
        orElse: () => Category(
          id: _categoryId!,
          name: widget.transaction.categoryName ?? '',
          type: widget.transaction.categoryType ?? 'expense',
          createdAt: DateTime.now(),
        ),
      );
      final sourceAcc = _accounts.firstWhere(
        (a) => a.id == _accountId,
        orElse: () => Account(
          id: _accountId!,
          name: widget.transaction.accountName ?? '',
          type: '',
          institution: '',
          currency: _currency,
          currentBalance: 0,
          limit: 0,
          accountGroup: '',
          status: 'active',
          createdAt: DateTime.now(),
          updatedAt: DateTime.now(),
        ),
      );

      if (_typeIndex == 2) {
        final destAcc = _accounts.firstWhere((a) => a.id == _destAccountId);
        final pairTag = _transferPairTag ?? 'transfer_pair:${_generateUuid()}';
        final composedTags = composeRawTags(_visibleTags, transferPairTag: pairTag);

        final sourceTx = Transaction(
          id: widget.transaction.amount < 0
              ? widget.transaction.id
              : (_counterpartTx != null && _counterpartTx!.amount < 0
                  ? _counterpartTx!.id
                  : _generateUuid()),
          accountId: _accountId!,
          categoryId: _categoryId!,
          amount: -enteredAmount,
          currency: _currency,
          exchangeRate: widget.transaction.exchangeRate,
          date: _selectedDate,
          description: rawDescription,
          status: _status,
          isRecurring: false,
          recurringId: null,
          tags: composedTags,
          createdAt: widget.transaction.createdAt,
          accountName: sourceAcc.name,
          categoryName: selectedCat.name,
          categoryType: selectedCat.type,
        );

        final destTx = Transaction(
          id: widget.transaction.amount > 0
              ? widget.transaction.id
              : (_counterpartTx != null && _counterpartTx!.amount > 0
                  ? _counterpartTx!.id
                  : _generateUuid()),
          accountId: _destAccountId!,
          categoryId: _categoryId!,
          amount: enteredAmount,
          currency: _currency,
          exchangeRate: widget.transaction.exchangeRate,
          date: _selectedDate,
          description: rawDescription,
          status: _status,
          isRecurring: false,
          recurringId: null,
          tags: composedTags,
          createdAt: widget.transaction.createdAt,
          accountName: destAcc.name,
          categoryName: selectedCat.name,
          categoryType: selectedCat.type,
        );

        Transaction? oldSourceTx;
        Transaction? oldDestTx;
        if (widget.transaction.amount < 0) {
          oldSourceTx = widget.transaction;
          oldDestTx = _counterpartTx;
        } else {
          oldSourceTx = _counterpartTx;
          oldDestTx = widget.transaction;
        }

        await _databaseService.saveTransferWithBalanceUpdate(
          sourceTx,
          destTx,
          oldSourceTx: oldSourceTx,
          oldDestTx: oldDestTx,
        );
      } else {
        final signedAmount = _typeIndex == 0 ? -enteredAmount : enteredAmount;
        final composedTags = composeRawTags(_visibleTags);

        final updatedTx = Transaction(
          id: widget.transaction.id,
          accountId: _accountId!,
          categoryId: _categoryId!,
          amount: signedAmount,
          currency: _currency,
          exchangeRate: widget.transaction.exchangeRate,
          date: _selectedDate,
          description: rawDescription,
          status: _status,
          isRecurring: _isRecurring,
          recurringId: _recurringId,
          tags: composedTags,
          sheetsRowId: widget.transaction.sheetsRowId,
          createdAt: widget.transaction.createdAt,
          accountName: sourceAcc.name,
          categoryName: selectedCat.name,
          categoryType: selectedCat.type,
        );

        if (_counterpartTx != null) {
          await _databaseService.deleteTransaction(_counterpartTx!);
        }
        await _databaseService.saveTransactionWithBalanceUpdate(
          updatedTx,
          oldTx: widget.transaction,
        );
      }

      widget.onSaved();
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Failed to save changes: $e'),
          backgroundColor: AppColors.ledgerExpense,
        ),
      );
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _delete() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.ledgerSurface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: AppColors.ledgerBorder),
        ),
        title: const Text(
          'Delete Transaction',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16),
        ),
        content: const Text(
          'Delete this transaction and revert associated account balance updates?',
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

    setState(() => _isSaving = true);
    try {
      await _databaseService.deleteTransaction(widget.transaction);
      widget.onSaved();
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Delete failed: $e'),
          backgroundColor: AppColors.ledgerExpense,
        ),
      );
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  InputDecoration _fieldDecoration(String label, {Widget? prefixIcon, String? prefixText}) {
    return InputDecoration(
      labelText: label,
      labelStyle: const TextStyle(color: AppColors.ledgerMutedText, fontSize: 12),
      prefixIcon: prefixIcon,
      prefixText: prefixText,
      prefixStyle: TextStyle(color: _activeAccent, fontWeight: FontWeight.w600),
      filled: true,
      fillColor: AppColors.ledgerBackground,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: AppColors.ledgerBorder),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: _activeAccent, width: 1.5),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: AppColors.ledgerExpense),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: AppColors.ledgerExpense, width: 1.5),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final drawerWidth = min(MediaQuery.of(context).size.width, 460.0);
    final selectedCat = _categories.cast<Category?>().firstWhere(
          (c) => c?.id == _categoryId,
          orElse: () => null,
        );
    final visual = resolveCategoryVisual(
      selectedCat?.name ?? widget.transaction.categoryName,
      categoryType: selectedCat?.type ?? widget.transaction.categoryType,
      colorHex: selectedCat?.colorHex,
    );

    final filteredCategories = _filteredCategories();
    final filteredAccounts = _filteredAccounts();

    // Ensure current IDs exist in items list to avoid Dropdown assertion errors
    final validCategoryId =
        filteredCategories.any((c) => c.id == _categoryId) ? _categoryId : null;
    final validAccountId =
        filteredAccounts.any((a) => a.id == _accountId) ? _accountId : null;
    final validDestAccountId =
        filteredAccounts.any((a) => a.id == _destAccountId) ? _destAccountId : null;

    return Material(
      color: Colors.transparent,
      child: Container(
        width: drawerWidth,
        height: double.infinity,
        decoration: const BoxDecoration(
          color: AppColors.ledgerSurface,
          border: Border(
            left: BorderSide(color: AppColors.ledgerBorder, width: 1),
          ),
          boxShadow: [
            BoxShadow(
              color: Color(0x88000000),
              blurRadius: 32,
              offset: Offset(-8, 0),
            ),
          ],
        ),
        child: SafeArea(
          child: Column(
            children: [
              // Drawer Header
              Container(
                padding: const EdgeInsets.fromLTRB(20, 16, 12, 16),
                decoration: const BoxDecoration(
                  border: Border(bottom: BorderSide(color: AppColors.ledgerBorder)),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        color: visual.color.withValues(alpha: 0.14),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: visual.color.withValues(alpha: 0.35),
                        ),
                      ),
                      child: Icon(visual.icon, color: visual.color, size: 18),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            formatDisplayDescription(
                              _descriptionController.text.isEmpty
                                  ? widget.transaction.description
                                  : _descriptionController.text,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${DateFormat('MMM dd, yyyy').format(_selectedDate)} • ${format24HourTimestamp(_selectedDate)}',
                            style: const TextStyle(
                              color: AppColors.ledgerMutedText,
                              fontSize: 11,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      onPressed: _isSaving ? null : _delete,
                      tooltip: 'Delete Transaction',
                      icon: const Icon(
                        Icons.delete_outline_rounded,
                        color: AppColors.ledgerExpense,
                        size: 20,
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.of(context).pop(),
                      tooltip: 'Close',
                      icon: const Icon(Icons.close_rounded, color: Colors.white70, size: 20),
                    ),
                  ],
                ),
              ),

              // Body Form
              Expanded(
                child: _isLoadingMeta
                    ? const Center(
                        child: CircularProgressIndicator(
                          valueColor: AlwaysStoppedAnimation<Color>(AppColors.ledgerLime),
                        ),
                      )
                    : SingleChildScrollView(
                        padding: const EdgeInsets.all(20),
                        child: Form(
                          key: _formKey,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              // Type Segmented Switch
                              Container(
                                padding: const EdgeInsets.all(4),
                                decoration: BoxDecoration(
                                  color: AppColors.ledgerBackground,
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(color: AppColors.ledgerBorder),
                                ),
                                child: Row(
                                  children: [
                                    _buildTypeSegment(0, 'Expense', AppColors.ledgerExpense),
                                    _buildTypeSegment(1, 'Income', AppColors.ledgerIncome),
                                    _buildTypeSegment(2, 'Transfer', AppColors.ledgerTransfer),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 18),

                              // Amount + Currency
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(
                                    flex: 3,
                                    child: TextFormField(
                                      controller: _amountController,
                                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                      inputFormatters: [DecimalTextInputFormatter()],
                                      style: TextStyle(
                                        color: _activeAccent,
                                        fontSize: 18,
                                        fontWeight: FontWeight.w700,
                                        fontFeatures: const [FontFeature.tabularFigures()],
                                      ),
                                      decoration: _fieldDecoration('Amount', prefixText: '\$ '),
                                      validator: (val) {
                                        if (val == null || val.trim().isEmpty) return 'Enter amount';
                                        final parsed = double.tryParse(val.trim());
                                        if (parsed == null || parsed <= 0) return 'Must be > 0';
                                        return null;
                                      },
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    flex: 2,
                                    child: DropdownButtonFormField<String>(
                                      initialValue: ['MXN', 'USD'].contains(_currency) ? _currency : 'MXN',
                                      dropdownColor: AppColors.ledgerSurface,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontWeight: FontWeight.w600,
                                        fontSize: 14,
                                      ),
                                      decoration: _fieldDecoration('Currency'),
                                      items: const [
                                        DropdownMenuItem(value: 'MXN', child: Text('MXN')),
                                        DropdownMenuItem(value: 'USD', child: Text('USD')),
                                      ],
                                      onChanged: (val) {
                                        if (val != null) setState(() => _currency = val);
                                      },
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 16),

                              // Description (raw text)
                              TextFormField(
                                controller: _descriptionController,
                                style: const TextStyle(color: Colors.white, fontSize: 14),
                                decoration: _fieldDecoration('Description (raw stored text)'),
                                onChanged: (_) => setState(() {}),
                              ),
                              const SizedBox(height: 16),

                              // Category
                              DropdownButtonFormField<String>(
                                initialValue: validCategoryId,
                                dropdownColor: AppColors.ledgerSurface,
                                isExpanded: true,
                                style: const TextStyle(color: Colors.white, fontSize: 14),
                                decoration: _fieldDecoration('Category'),
                                items: filteredCategories.map((c) {
                                  final v = resolveCategoryVisual(
                                    c.name,
                                    categoryType: c.type,
                                    colorHex: c.colorHex,
                                  );
                                  return DropdownMenuItem(
                                    value: c.id,
                                    child: Row(
                                      children: [
                                        Icon(v.icon, size: 16, color: v.color),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text(c.name, overflow: TextOverflow.ellipsis),
                                        ),
                                      ],
                                    ),
                                  );
                                }).toList(),
                                onChanged: (val) {
                                  setState(() {
                                    _categoryId = val;
                                    _syncRecurringForCategory();
                                  });
                                },
                                validator: (val) => val == null ? 'Select category' : null,
                              ),
                              const SizedBox(height: 16),

                              // Account (Source)
                              DropdownButtonFormField<String>(
                                initialValue: validAccountId,
                                dropdownColor: AppColors.ledgerSurface,
                                isExpanded: true,
                                style: const TextStyle(color: Colors.white, fontSize: 14),
                                decoration: _fieldDecoration(
                                  _typeIndex == 2 ? 'Source Account' : 'Account',
                                ),
                                items: filteredAccounts
                                    .map(
                                      (a) => DropdownMenuItem(
                                        value: a.id,
                                        child: Text(
                                          '${a.name} • ${a.currency}',
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    )
                                    .toList(),
                                onChanged: (val) => setState(() => _accountId = val),
                                validator: (val) => val == null ? 'Select account' : null,
                              ),

                              if (_typeIndex == 2) ...[
                                const SizedBox(height: 16),
                                DropdownButtonFormField<String>(
                                  initialValue: validDestAccountId,
                                  dropdownColor: AppColors.ledgerSurface,
                                  isExpanded: true,
                                  style: const TextStyle(color: Colors.white, fontSize: 14),
                                  decoration: _fieldDecoration('Destination Account'),
                                  items: filteredAccounts
                                      .map(
                                        (a) => DropdownMenuItem(
                                          value: a.id,
                                          child: Text(
                                            '${a.name} • ${a.currency}',
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                      )
                                      .toList(),
                                  onChanged: (val) => setState(() => _destAccountId = val),
                                  validator: (val) =>
                                      val == null ? 'Select destination account' : null,
                                ),
                              ],
                              const SizedBox(height: 16),

                              // Date & 24hr Time pickers
                              Row(
                                children: [
                                  Expanded(
                                    child: InkWell(
                                      onTap: _pickDate,
                                      borderRadius: BorderRadius.circular(10),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                                        decoration: BoxDecoration(
                                          color: AppColors.ledgerBackground,
                                          borderRadius: BorderRadius.circular(10),
                                          border: Border.all(color: AppColors.ledgerBorder),
                                        ),
                                        child: Row(
                                          children: [
                                            const Icon(
                                              Icons.calendar_today_outlined,
                                              size: 15,
                                              color: AppColors.ledgerLimeBright,
                                            ),
                                            const SizedBox(width: 8),
                                            Text(
                                              DateFormat('MMM dd, yyyy').format(_selectedDate),
                                              style: const TextStyle(
                                                color: Colors.white,
                                                fontSize: 13,
                                                fontFeatures: [FontFeature.tabularFigures()],
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: InkWell(
                                      onTap: _pickTime,
                                      borderRadius: BorderRadius.circular(10),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
                                        decoration: BoxDecoration(
                                          color: AppColors.ledgerBackground,
                                          borderRadius: BorderRadius.circular(10),
                                          border: Border.all(color: AppColors.ledgerBorder),
                                        ),
                                        child: Row(
                                          children: [
                                            const Icon(
                                              Icons.schedule_rounded,
                                              size: 15,
                                              color: AppColors.ledgerLimeBright,
                                            ),
                                            const SizedBox(width: 8),
                                            Text(
                                              format24HourTimestamp(_selectedDate),
                                              style: const TextStyle(
                                                color: Colors.white,
                                                fontSize: 13,
                                                fontFeatures: [FontFeature.tabularFigures()],
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 16),

                              // Status selector
                              const Text(
                                'STATUS',
                                style: TextStyle(
                                  color: AppColors.ledgerMutedText,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w600,
                                  letterSpacing: 1.1,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Row(
                                children: ['cleared', 'pending', 'reconciled'].map((st) {
                                  final selected = _status == st;
                                  return Expanded(
                                    child: Padding(
                                      padding: const EdgeInsets.only(right: 6),
                                      child: InkWell(
                                        onTap: () => setState(() => _status = st),
                                        borderRadius: BorderRadius.circular(8),
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(vertical: 8),
                                          alignment: Alignment.center,
                                          decoration: BoxDecoration(
                                            color: selected
                                                ? AppColors.ledgerLime.withValues(alpha: 0.16)
                                                : AppColors.ledgerBackground,
                                            borderRadius: BorderRadius.circular(8),
                                            border: Border.all(
                                              color: selected
                                                  ? AppColors.ledgerLime
                                                  : AppColors.ledgerBorder,
                                            ),
                                          ),
                                          child: Text(
                                            st[0].toUpperCase() + st.substring(1),
                                            style: TextStyle(
                                              color: selected
                                                  ? AppColors.ledgerLimeBright
                                                  : AppColors.ledgerMutedText,
                                              fontSize: 12,
                                              fontWeight:
                                                  selected ? FontWeight.w600 : FontWeight.normal,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  );
                                }).toList(),
                              ),
                              const SizedBox(height: 18),

                              // Tags editor
                              const Text(
                                'TAGS',
                                style: TextStyle(
                                  color: AppColors.ledgerMutedText,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w600,
                                  letterSpacing: 1.1,
                                ),
                              ),
                              const SizedBox(height: 8),
                              if (_visibleTags.isNotEmpty) ...[
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: _visibleTags.map((tag) {
                                    return Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                      decoration: BoxDecoration(
                                        color: AppColors.ledgerRowHover,
                                        borderRadius: BorderRadius.circular(999),
                                        border: Border.all(color: AppColors.ledgerBorder),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(
                                            '#$tag',
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 12,
                                            ),
                                          ),
                                          const SizedBox(width: 6),
                                          InkWell(
                                            onTap: () {
                                              setState(() => _visibleTags.remove(tag));
                                            },
                                            child: const Icon(
                                              Icons.close_rounded,
                                              size: 14,
                                              color: AppColors.ledgerMutedText,
                                            ),
                                          ),
                                        ],
                                      ),
                                    );
                                  }).toList(),
                                ),
                                const SizedBox(height: 8),
                              ],
                              Row(
                                children: [
                                  Expanded(
                                    child: TextField(
                                      controller: _newTagController,
                                      style: const TextStyle(color: Colors.white, fontSize: 13),
                                      decoration: _fieldDecoration('Add tag...'),
                                      onSubmitted: (_) => _addTagFromInput(),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  IconButton(
                                    onPressed: _addTagFromInput,
                                    style: IconButton.styleFrom(
                                      backgroundColor: AppColors.ledgerRowHover,
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(10),
                                        side: const BorderSide(color: AppColors.ledgerBorder),
                                      ),
                                    ),
                                    icon: const Icon(
                                      Icons.add_rounded,
                                      color: AppColors.ledgerLimeBright,
                                      size: 20,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 20),

                              // Audit Metadata Box
                              Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: AppColors.ledgerBackground,
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(color: AppColors.ledgerBorder),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text(
                                      'AUDIT TRAIL',
                                      style: TextStyle(
                                        color: AppColors.ledgerMutedText,
                                        fontSize: 10,
                                        fontWeight: FontWeight.w600,
                                        letterSpacing: 1.1,
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    _buildAuditRow('ID', widget.transaction.id),
                                    const SizedBox(height: 4),
                                    _buildAuditRow(
                                      'Created',
                                      '${DateFormat('MMM dd, yyyy').format(widget.transaction.createdAt.toLocal())} • ${format24HourTimestamp(widget.transaction.createdAt)}',
                                    ),
                                    if (_isRecurring) ...[
                                      const SizedBox(height: 4),
                                      _buildAuditRow('Recurring', 'Linked to active budget'),
                                    ],
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
              ),

              // Sticky Footer Actions
              Container(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
                decoration: const BoxDecoration(
                  border: Border(top: BorderSide(color: AppColors.ledgerBorder)),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: _isSaving ? null : () => Navigator.of(context).pop(),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white70,
                          side: const BorderSide(color: AppColors.ledgerBorder),
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                        child: const Text('Cancel'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      flex: 2,
                      child: ElevatedButton(
                        onPressed: _isSaving ? null : _save,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppColors.ledgerLime,
                          foregroundColor: AppColors.ledgerBackground,
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                        child: _isSaving
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: AppColors.ledgerBackground,
                                ),
                              )
                            : const Text(
                                'Save Changes',
                                style: TextStyle(fontWeight: FontWeight.w700),
                              ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTypeSegment(int index, String label, Color accent) {
    final isSelected = _typeIndex == index;
    return Expanded(
      child: InkWell(
        onTap: () => _onTypeChanged(index),
        borderRadius: BorderRadius.circular(7),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          padding: const EdgeInsets.symmetric(vertical: 8),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: isSelected ? accent.withValues(alpha: 0.16) : Colors.transparent,
            borderRadius: BorderRadius.circular(7),
            border: Border.all(
              color: isSelected ? accent.withValues(alpha: 0.45) : Colors.transparent,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: isSelected ? accent : AppColors.ledgerMutedText,
              fontSize: 12,
              fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAuditRow(String label, String value) {
    return Row(
      children: [
        SizedBox(
          width: 68,
          child: Text(
            label,
            style: const TextStyle(color: AppColors.ledgerMutedText, fontSize: 11),
          ),
        ),
        Expanded(
          child: Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Colors.white70,
              fontSize: 11,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ],
    );
  }
}
