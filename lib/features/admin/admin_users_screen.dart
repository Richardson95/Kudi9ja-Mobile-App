import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/formatters.dart';

import '../../data/api/api_exception.dart';
import '../../data/models/admin.dart';
import '../../data/models/deposit.dart';
import '../../data/models/loan_application.dart';
import '../../data/models/models.dart';
import '../../data/models/paystack.dart';
import '../../data/models/withdrawal.dart';
import '../loans/application_detail_screen.dart' show applicationColor;
import 'admin_loan_applications_section.dart' show openAdminApplication;
import '../wallet/transaction_list.dart';
import '../../state/app_state.dart';
import '../../widgets/company_account.dart';
import '../../widgets/primitives.dart';
import 'admin_customer_extras.dart';
import 'admin_shell.dart';

class AdminUsersScreen extends StatefulWidget {
  const AdminUsersScreen({super.key});

  @override
  State<AdminUsersScreen> createState() => _AdminUsersScreenState();
}

class _AdminUsersScreenState extends State<AdminUsersScreen> {
  final _search = TextEditingController();
  String _query = '';
  String _filter = 'All';

  static const _filters = ['All', 'Borrowers', 'Overdue risk'];

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  bool _matches(CustomerRecord c) {
    if (_query.isNotEmpty) {
      final q = _query.toLowerCase();
      final hit =
          c.fullName.toLowerCase().contains(q) ||
          c.email.toLowerCase().contains(q) ||
          c.phone.contains(q) ||
          c.accountNumber.contains(q);
      if (!hit) return false;
    }
    return switch (_filter) {
      'Borrowers' => c.totalOwed > 0,
      'Overdue risk' => c.totalOwed > c.netWorth,
      _ => true,
    };
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final all = app.customers;
    final list = all.where(_matches).toList();

    return ListView(
      padding: const EdgeInsets.all(AppSpacing.xl),
      children: [
        TextField(
          controller: _search,
          onChanged: (v) => setState(() => _query = v),
          style: const TextStyle(fontSize: 14.5),
          decoration: InputDecoration(
            hintText: 'Search name, email, phone or account',
            prefixIcon: Icon(
              Icons.search_rounded,
              size: 19,
              color: AppColors.textTertiary,
            ),
            suffixIcon: _query.isEmpty
                ? null
                : IconButton(
                    onPressed: () {
                      _search.clear();
                      setState(() => _query = '');
                    },
                    icon: const Icon(Icons.close_rounded, size: 17),
                  ),
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        SizedBox(
          height: 34,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: _filters.length,
            separatorBuilder: (_, _) => const SizedBox(width: AppSpacing.sm),
            itemBuilder: (_, i) {
              final f = _filters[i];
              final on = _filter == f;
              return GestureDetector(
                onTap: () => setState(() => _filter = f),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: on ? AppColors.goldWash : AppColors.surface,
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                    border: Border.all(
                      color: on ? AppColors.gold : AppColors.stroke,
                    ),
                  ),
                  child: Text(
                    f,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: on ? AppColors.gold : AppColors.textSecondary,
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        Text(
          '${list.length} of ${all.length} customers',
          style: TextStyle(fontSize: 11.5, color: AppColors.textTertiary),
        ),
        const SizedBox(height: AppSpacing.md),

        if (list.isEmpty)
          const EmptyState(
            icon: Icons.person_search_rounded,
            title: 'No match',
            message: 'Nobody matches that search or filter.',
          )
        else
          for (var i = 0; i < list.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.md),
              child: _CustomerTile(customer: list[i])
                  .animate(delay: (40 * i).ms)
                  .fadeIn()
                  .slideY(begin: 0.08),
            ),
        const SizedBox(height: AppSpacing.huge),
      ],
    );
  }
}

class _CustomerTile extends StatelessWidget {
  const _CustomerTile({required this.customer});
  final CustomerRecord customer;

  @override
  Widget build(BuildContext context) => KCard(
    onTap: () => Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => AdminCustomerDetailScreen(customer: customer),
      ),
    ),
    child: Row(
      children: [
        Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: customer.isThisDevice ? AppColors.goldGradient : null,
            color: customer.isThisDevice ? null : AppColors.surfaceHigh,
          ),
          alignment: Alignment.center,
          child: Text(
            initialsOf(customer.fullName),
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w800,
              color: customer.isThisDevice
                  ? AppColors.textOnGold
                  : AppColors.textSecondary,
            ),
          ),
        ),
        const SizedBox(width: AppSpacing.md),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Flexible(
                    child: Text(
                      customer.fullName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  SourcePill(
                    isThisDevice: customer.isThisDevice,
                  ),
                  if (customer.awaitingActivation)
                    StatusPill(
                      label: 'NOT SIGNED UP',
                      color: AppColors.info,
                      dense: true,
                    )
                  else if (customer.frozen)
                    StatusPill(
                      label: 'FROZEN',
                      color: AppColors.danger,
                      dense: true,
                    ),
                ],
              ),
              const SizedBox(height: 2),
              Text(
                '${customer.accountNumber} • ${customer.state.isEmpty ? 'Nigeria' : customer.state}',
                style: TextStyle(
                  fontSize: 11.5,
                  color: AppColors.textTertiary,
                ),
              ),
            ],
          ),
        ),
        Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(
              customer.netWorth.asNaira,
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.3,
              ),
            ),
            Text(
              customer.totalOwed > 0
                  ? 'owes ${customer.totalOwed.asNaira}'
                  : 'no debt',
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w600,
                color: customer.totalOwed > 0
                    ? AppColors.gold
                    : AppColors.textTertiary,
              ),
            ),
          ],
        ),
      ],
    ),
  );
}

/// Everything the panel knows about one customer.
class AdminCustomerDetailScreen extends StatefulWidget {
  const AdminCustomerDetailScreen({super.key, required this.customer});
  final CustomerRecord customer;

  @override
  State<AdminCustomerDetailScreen> createState() =>
      _AdminCustomerDetailScreenState();
}

class _AdminCustomerDetailScreenState
    extends State<AdminCustomerDetailScreen> {
  TxFilter _txFilter = TxFilter.all;

  /// The full record, once it arrives.
  ///
  /// The row this screen is opened from comes out of the customer list, which
  /// carries a name, an email and a balance and nothing else, identity numbers
  /// and totals are deliberately not sent for two hundred people because
  /// somebody scrolled. So the row alone renders a record with no date of
  /// birth, no address and no BVN, which reads as "we never asked" rather than
  /// "not fetched yet". This asks for the rest.
  CustomerRecord? _full;

  /// This customer's own records, fetched for the person being looked at.
  List<Loan> _loans = const [];
  List<LoanApplication> _applications = const [];
  List<Transaction> _ledger = const [];
  List<DepositClaim> _payIns = const [];
  List<PaystackPayment> _paystack = const [];
  List<WithdrawalRequest> _withdrawals = const [];
  bool _loaded = false;

  /// The full BVN and NIN, once an admin has tapped Show. Fetched once for
  /// both rows, because every fetch is a logged reveal, and kept on this
  /// screen only.
  ({String bvn, String nin})? _ids;
  bool _revealing = false;
  bool _bvnShown = false;
  bool _ninShown = false;

  Future<bool> _revealIds() async {
    if (_ids != null) return true;
    final app = context.read<AppState>();
    setState(() => _revealing = true);
    final numbers = await app.revealIdentityNumbers(widget.customer.id);
    if (!mounted) return false;
    setState(() {
      _revealing = false;
      _ids = numbers;
    });
    if (numbers == null) {
      showToast(
        context,
        app.lastError ?? 'The full numbers could not be shown.',
        error: true,
      );
    }
    return numbers != null;
  }

  /// A BVN or NIN row: masked, with Show beside it when there is a number and
  /// a server to ask. Hide masks it again without asking twice.
  Widget _identityRow(
    String label,
    String last4,
    String? full,
    bool shown,
    ValueChanged<bool> setShown,
  ) {
    if (last4.isEmpty) return _Detail(label, '-');
    final online = context.read<AppState>().isOnline;
    final visible = shown && full != null && full.isNotEmpty;
    return _Detail(
      label,
      visible ? full : maskTail(last4),
      trailing: online
          ? TextButton.icon(
              onPressed: _revealing
                  ? null
                  : () async => setShown(!visible && await _revealIds()),
              style: TextButton.styleFrom(
                foregroundColor: AppColors.gold,
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              icon: Icon(
                visible
                    ? Icons.visibility_off_outlined
                    : Icons.visibility_outlined,
                size: 16,
              ),
              label: Text(
                visible ? 'Hide' : 'Show',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            )
          : null,
    );
  }

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final app = context.read<AppState>();
    final id = widget.customer.id;

    final detail = await app.loadCustomer(id);
    if (mounted && detail != null) setState(() => _full = detail);

    final loans = await app.loadCustomerLoans(id);
    final applications = await app.loadCustomerApplications(id);
    final ledger = await app.loadCustomerTransactions(id);
    final payIns = await app.loadCustomerPayIns(id);
    final withdrawals = await app.loadCustomerWithdrawals(id);
    var paystack = const <PaystackPayment>[];
    try {
      paystack = (await app.adminApi?.paystackPayments(customerId: id))?.items ?? const [];
    } on ApiException {
      // The rest of the record still shows.
    }
    if (!mounted) return;
    setState(() {
      _loans = loans;
      _applications = applications;
      _ledger = ledger;
      _payIns = payIns;
      _paystack = paystack;
      _withdrawals = withdrawals;
      _loaded = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    // The row until the full record lands, so the screen opens immediately with
    // the name and balance rather than on a spinner.
    final c = _full ?? widget.customer;
    // The records of the customer being looked at. Without a server there is
    // only the account on this device, which is what the demo panel shows.
    final ledger = app.isOnline ? _ledger : app.transactionsFor(c);
    final payIns = app.isOnline ? _payIns : app.depositsFor(c);
    final filtered = ledger.where(_txFilter.matches).toList();

    return Scaffold(
      appBar: AppBar(title: const Text('Customer')),
      body: Container(
        decoration: BoxDecoration(gradient: AppColors.nightGradient),
        child: SafeArea(
          top: false,
          child: ListView(
            padding: const EdgeInsets.all(AppSpacing.xl),
            children: [
              _Header(customer: c),
              const SizedBox(height: AppSpacing.xl),

              const AdminSectionLabel('POSITION'),
              Row(
                children: [
                  Expanded(
                    child: MetricTile(
                      label: 'Wallet',
                      value: c.balance.asNaira,
                      icon: Icons.account_balance_wallet_outlined,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.md),
              Row(
                children: [
                  Expanded(
                    child: MetricTile(
                      label: 'Owed on loans',
                      value: c.totalOwed.asNaira,
                      icon: Icons.request_quote_outlined,
                      tint: c.totalOwed > 0
                          ? AppColors.gold
                          : AppColors.textTertiary,
                    ),
                  ),
                ],
              ),

              const SizedBox(height: AppSpacing.xxl),
              const AdminSectionLabel('IDENTITY & KYC'),
              KCard(
                child: Column(
                  children: [
                    _Detail('Full name', c.fullName),
                    _Detail('Email', c.email),
                    _Detail('Phone', c.phone),
                    _Detail('Customer reference', c.accountNumber),
                    _Detail(
                      'Date of birth',
                      c.dateOfBirth?.asDay ?? 'Not on file',
                    ),
                    _Detail('Gender', c.gender.isEmpty ? '-' : c.gender),
                    _Detail('Address', c.address.isEmpty ? '-' : c.address),
                    _Detail('State', c.state.isEmpty ? '-' : c.state),
                    _identityRow(
                      'BVN',
                      c.bvn,
                      _ids?.bvn,
                      _bvnShown,
                      (v) => setState(() => _bvnShown = v),
                    ),
                    _identityRow(
                      'NIN',
                      c.nin,
                      _ids?.nin,
                      _ninShown,
                      (v) => setState(() => _ninShown = v),
                    ),
                    _Detail('Joined', c.joinedAt.asDay),
                    if (c.accountStatusLabel.isNotEmpty)
                      _Detail(
                        'Account',
                        c.awaitingActivation
                            ? '${c.accountStatusLabel}, opened by the team; '
                                  'they activate it by signing up with the BVN'
                            : c.accountStatusLabel,
                      ),
                    _Detail(
                      'KYC',
                      c.verified ? 'Tier 2, fully verified' : 'Incomplete',
                      last: true,
                    ),
                  ],
                ),
              ),

              const SizedBox(height: AppSpacing.xl),
              const AdminSectionLabel('ACTIVITY'),
              KCard(
                child: Column(
                  children: [
                    _Detail('Loans taken', '${c.loansCount}', last: true),
                  ],
                ),
              ),

              // Shown for every customer. These sections were fenced behind
              // "is this the account on this device", because that was the
              // only account whose records the panel held, so an admin
              // opening a real borrower saw no loans, no pay-ins and an empty
              // ledger, and nothing said why.
              if (_loaded) ...[
                const SizedBox(height: AppSpacing.xl),
                const AdminSectionLabel('PAID IN THROUGH PAYSTACK'),
                _MoneyList(
                  rows: [
                    for (final p in _paystack)
                      (
                        '${p.amount.asNaira} · ${p.purposeLabel}',
                        '${(p.paidAt ?? p.createdAt).asDayTime} · ${p.reference}${p.channel.isNotEmpty ? ' · ${p.channel}' : ''}${p.fees > 0 ? ' · fee ${p.fees.asNaira}' : ''}',
                        p.statusLabel,
                        switch (p.status) {
                          PaystackStatus.successful => AppColors.success,
                          PaystackStatus.initialized => AppColors.gold,
                          _ => AppColors.danger,
                        },
                      ),
                  ],
                ),
                const SizedBox(height: AppSpacing.xl),
                const AdminSectionLabel('WITHDRAWALS'),
                _MoneyList(
                  rows: [
                    for (final w in _withdrawals)
                      (
                        '${w.amount.asNaira} to ${w.bank} ••${w.destinationAccount.length > 4 ? w.destinationAccount.substring(w.destinationAccount.length - 4) : w.destinationAccount}',
                        '${w.requestedAt.asDayTime} · ${w.reference}${w.payoutFailure.isNotEmpty ? ' · ${w.payoutFailure}' : ''}',
                        w.stateLabel,
                        w.bounced || w.status == WithdrawalStatus.declined
                            ? AppColors.danger
                            : w.isPending || w.isSending
                                ? AppColors.gold
                                : AppColors.success,
                      ),
                  ],
                ),
              ],
              if (payIns.isNotEmpty) ...[
                const SizedBox(height: AppSpacing.xl),
                const AdminSectionLabel('EARLIER RECEIPT CLAIMS'),
                _PayIns(claims: payIns),
              ],
              if (_loans.isNotEmpty || !_loaded) ...[
                const SizedBox(height: AppSpacing.xl),
                const AdminSectionLabel('LOANS'),
                _LiveRecords(loans: _loans),
              ],
              if (_applications.isNotEmpty) ...[
                const SizedBox(height: AppSpacing.xl),
                const AdminSectionLabel('APPLICATIONS'),
                KCard(
                  child: Column(
                    children: [
                      for (final a in _applications)
                        InkWell(
                          onTap: () => openAdminApplication(context, a.id),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        '${a.amount.asNaira} · ${a.tenureMonths} months · ${a.purpose}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                                      ),
                                      Text(
                                        '${a.businessName} · sent ${a.submittedAt.asDay}',
                                        style: TextStyle(fontSize: 11.5, color: AppColors.textTertiary),
                                      ),
                                    ],
                                  ),
                                ),
                                StatusPill(label: a.status.label.toUpperCase(), color: applicationColor(a.status), dense: true),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],

              const SizedBox(height: AppSpacing.xl),
              Row(
                children: [
                  const Expanded(
                    child: AdminSectionLabel('TRANSACTION HISTORY'),
                  ),
                  Text(
                    '${filtered.length} of ${ledger.length}',
                    style: TextStyle(
                      fontSize: 11,
                      color: AppColors.textTertiary,
                    ),
                  ),
                ],
              ),
              SizedBox(
                height: 34,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: TxFilter.values.length,
                  separatorBuilder: (_, _) =>
                      const SizedBox(width: AppSpacing.sm),
                  itemBuilder: (_, i) {
                    final f = TxFilter.values[i];
                    final on = _txFilter == f;
                    return GestureDetector(
                      onTap: () => setState(() => _txFilter = f),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 160),
                        padding: const EdgeInsets.symmetric(horizontal: 13),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: on ? AppColors.goldWash : AppColors.surface,
                          borderRadius: BorderRadius.circular(AppRadius.pill),
                          border: Border.all(
                            color: on ? AppColors.gold : AppColors.stroke,
                          ),
                        ),
                        child: Text(
                          f.label,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: on
                                ? AppColors.gold
                                : AppColors.textSecondary,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              if (filtered.isEmpty)
                KCard(
                  child: Text(
                    'No ${_txFilter == TxFilter.all ? '' : '${_txFilter.label.toLowerCase()} '}transactions on this record.',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: AppColors.textTertiary,
                    ),
                  ),
                )
              else
                KCard(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.lg,
                    vertical: AppSpacing.xs,
                  ),
                  child: Column(
                    children: [
                      for (var i = 0; i < filtered.length; i++) ...[
                        if (i > 0) const HairLine(indent: 52),
                        TransactionRow(tx: filtered[i]),
                      ],
                    ],
                  ),
                ),

              CustomerExtras(customer: c),

              const SizedBox(height: AppSpacing.xl),
              const AdminSectionLabel('ACTIONS'),
              _Actions(customer: c, onChanged: _load),
              const SizedBox(height: AppSpacing.huge),
            ],
          ),
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.customer});
  final CustomerRecord customer;

  @override
  Widget build(BuildContext context) => KCard(
    gradient: AppColors.cardGradient,
    borderColor: AppColors.gold.withValues(alpha: 0.22),
    padding: const EdgeInsets.all(AppSpacing.xl),
    child: Column(
      children: [
        Row(
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: AppColors.goldGradient,
              ),
              alignment: Alignment.center,
              child: Text(
                initialsOf(customer.fullName),
                style: TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w800,
                  color: AppColors.textOnGold,
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.lg),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    customer.fullName,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 3),
                  Text(
                    customer.email,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: AppColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Row(
                    children: [
                      SourcePill(
                            isThisDevice: customer.isThisDevice,
                      ),
                      const SizedBox(width: 6),
                      StatusPill(
                        label: customer.verified ? 'VERIFIED' : 'UNVERIFIED',
                        color: customer.verified
                            ? AppColors.success
                            : AppColors.danger,
                        dense: true,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.lg),
        const HairLine(),
        const SizedBox(height: AppSpacing.md),
        Row(
          children: [
            Text(
              'Net worth',
              style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary),
            ),
            const Spacer(),
            Text(
              customer.netWorth.asNaira,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.6,
                color: AppColors.gold,
              ),
            ),
          ],
        ),
      ],
    ),
  );
}

/// This customer's pay-ins, newest first.
///
/// Every deposit carries its own K9 reference, so an admin reading a
/// narration off the bank statement can match it to exactly one claim, and
/// see straight away whether it is still waiting on them.
/// A plain list of money rows: what, when and reference, and a status pill.
class _MoneyList extends StatelessWidget {
  const _MoneyList({required this.rows});
  final List<(String, String, String, Color)> rows;

  @override
  Widget build(BuildContext context) => KCard(
    child: rows.isEmpty
        ? Text('None.', style: TextStyle(fontSize: 12.5, color: AppColors.textTertiary))
        : Column(
            children: [
              for (var i = 0; i < rows.length; i++) ...[
                if (i > 0)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: AppSpacing.sm),
                    child: HairLine(),
                  ),
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(rows[i].$1, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                          const SizedBox(height: 2),
                          Text(rows[i].$2, style: TextStyle(fontSize: 11.5, color: AppColors.textTertiary)),
                        ],
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    StatusPill(label: rows[i].$3, color: rows[i].$4, dense: true),
                  ],
                ),
              ],
            ],
          ),
  );
}

class _PayIns extends StatelessWidget {
  const _PayIns({required this.claims});

  final List<DepositClaim> claims;

  @override
  Widget build(BuildContext context) {
    if (claims.isEmpty) {
      return KCard(
        child: Text(
          'No pay-ins yet.',
          style: TextStyle(fontSize: 12.5, color: AppColors.textTertiary),
        ),
      );
    }

    return KCard(
      child: Column(
        children: [
          for (var i = 0; i < claims.length; i++) ...[
            _PayInRow(claim: claims[i]),
            if (i != claims.length - 1)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: AppSpacing.md),
                child: HairLine(),
              ),
          ],
        ],
      ),
    );
  }
}

class _PayInRow extends StatelessWidget {
  const _PayInRow({required this.claim});

  final DepositClaim claim;

  @override
  Widget build(BuildContext context) {
    final (label, colour) = switch (claim.status) {
      DepositStatus.pending => ('AWAITING YOU', AppColors.warning),
      DepositStatus.confirmed => ('CONFIRMED', AppColors.success),
      DepositStatus.rejected => ('REJECTED', AppColors.danger),
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                claim.amount.asNaira,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            StatusPill(label: label, color: colour, dense: true),
          ],
        ),
        const SizedBox(height: 4),
        // The narration the customer was told to quote.
        Text(
          claim.reference,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.4,
            color: AppColors.gold,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          [
            claim.purpose == DepositPurpose.loanRepayment
                ? 'Loan repayment${claim.loanPurpose.isEmpty ? '' : ', ${claim.loanPurpose}'}'
                : 'Wallet top-up',
            claim.claimedAt.asDayTime,
            if (claim.senderName.isNotEmpty) 'from ${claim.senderName}',
          ].join(' • '),
          style: TextStyle(
            fontSize: 11.5,
            height: 1.4,
            color: AppColors.textTertiary,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        // The receipt the customer attached. It is the evidence the whole
        // approval rests on, so it is reachable from their record too, not
        // only from the payments queue.
        if (claim.hasReceipt)
          GestureDetector(
            onTap: () => showReceipt(
              context,
              claim.receiptPath,
              url: claim.receiptUrl,
              headers: context.read<AppState>().receiptHeaders,
            ),
            child: Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(AppRadius.xs),
                  child: ReceiptImage(
                    path: claim.receiptPath,
                    url: claim.receiptUrl,
                    headers: context.read<AppState>().receiptHeaders,
                    width: 38,
                    height: 38,
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Text(
                  'View receipt',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: AppColors.gold,
                  ),
                ),
              ],
            ),
          )
        else
          Text(
            'No receipt attached',
            style: TextStyle(fontSize: 11.5, color: AppColors.danger),
          ),
        if (claim.note.isNotEmpty) ...[
          const SizedBox(height: 3),
          Text(
            claim.note,
            style: TextStyle(
              fontSize: 11.5,
              height: 1.4,
              color: AppColors.textSecondary,
            ),
          ),
        ],
      ],
    );
  }
}

/// What this customer holds: their loans with what falls due next. They are
/// fetched for the customer being looked at, reading them off
/// the signed-in admin showed one person's money under another's name.
class _LiveRecords extends StatelessWidget {
  const _LiveRecords({required this.loans});
  final List<Loan> loans;

  /// The next instalment in words: which one, how much, and when.
  ///
  /// Instalments are monthly, the tenure is a number of months and the nth
  /// falls due a calendar month after disbursement. There is no weekly
  /// schedule in this product, so nothing here has to choose between them.
  static String _nextDue(Loan l) {
    final next = l.nextInstallment;
    if (next == null) {
      return l.status.isOpen
          ? 'Nothing scheduled'
          : 'Closed, ${l.status.label.toLowerCase()}';
    }
    final of = 'Instalment ${next.number} of ${l.tenureMonths}';
    final due = '${next.outstanding.asNaira} due ${next.dueDate.asDay}';
    final late = isOverdue(next.dueDate);
    return late ? '$of • $due (overdue)' : '$of • $due';
  }

  @override
  Widget build(BuildContext context) => KCard(
    child: Column(
      children: [
        for (final l in loans.take(4)) ...[
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.bolt_rounded,
                      size: 16,
                      color: AppColors.gold,
                    ),
                    const SizedBox(width: AppSpacing.md),
                    Expanded(
                      child: Text(
                        '${l.purpose} loan',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13),
                      ),
                    ),
                    Text(
                      l.outstanding.asNaira,
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    StatusPill(
                      label: l.status.label.toUpperCase(),
                      color: l.status == LoanStatus.overdue
                          ? AppColors.danger
                          : (l.status.isOpen
                              ? AppColors.gold
                              : AppColors.success),
                      dense: true,
                    ),
                  ],
                ),
                // What falls due next, which is the question an admin opens a
                // borrower to answer. The server derives the schedule from what
                // has actually been repaid, so this cannot drift from the
                // ledger the way a stored date would.
                Padding(
                  padding: const EdgeInsets.only(left: 28, top: 3),
                  child: Text(
                    l.lateCharges > 0
                        ? '${_nextDue(l)} • late charges ${l.lateCharges.asNaira}'
                        : _nextDue(l),
                    style: TextStyle(
                      fontSize: 11.5,
                      height: 1.4,
                      color: l.status == LoanStatus.overdue
                          ? AppColors.danger
                          : AppColors.textTertiary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        if (loans.isEmpty)
          Text(
            'No loans on this account yet.',
            style: TextStyle(fontSize: 12.5, color: AppColors.textTertiary),
          ),
      ],
    ),
  );
}

class _Actions extends StatelessWidget {
  const _Actions({required this.customer, required this.onChanged});
  final CustomerRecord customer;

  /// Re-reads the record after its status changed.
  final Future<void> Function() onChanged;

  @override
  Widget build(BuildContext context) {
    final app = context.read<AppState>();
    final canAct = app.adminRole.canManageCustomers;
    final frozen = customer.frozen;

    return Column(
      children: [
        _ActionRow(
          icon: Icons.mail_outline_rounded,
          label: 'Copy contact details',
          onTap: () {
            Clipboard.setData(
              ClipboardData(
                text: '${customer.fullName}\n${customer.email}\n${customer.phone}',
              ),
            );
            showToast(context, 'Contact details copied');
          },
        ),
        const SizedBox(height: AppSpacing.md),
        if (customer.accountStatus == 'FLAGGED' && app.isOnline)
          _ActionRow(
            icon: Icons.verified_user_outlined,
            label: 'Clear flag',
            tint: AppColors.success,
            onTap: !canAct
                ? null
                : () async {
                    final done = await changeCustomerStatus(
                      context,
                      customer: customer,
                      status: 'ACTIVE',
                      title: 'Clear flag',
                      message: 'Recorded in the audit log, and the customer is told.',
                      confirm: 'Clear flag',
                    );
                    if (done && context.mounted) {
                      showToast(context, 'Status updated');
                      await onChanged();
                    }
                  },
          )
        else
        _ActionRow(
          icon: Icons.flag_outlined,
          label: 'Flag for compliance review',
          tint: AppColors.gold,
          onTap: !canAct
              ? null
              : () async {
                  if (app.isOnline) {
                    final done = await changeCustomerStatus(
                      context,
                      customer: customer,
                      status: 'FLAGGED',
                      title: 'Flag for review?',
                      message: '${customer.fullName} is marked for compliance review.',
                      confirm: 'Flag',
                    );
                    if (done && context.mounted) {
                      showToast(context, 'Flagged and written to the audit log');
                      await onChanged();
                    }
                    return;
                  }
                  await app.logAdminAction(
                    AuditCategory.customer,
                    'Customer flagged',
                    '${customer.fullName} (${customer.accountNumber}) flagged for compliance review.',
                  );
                  if (!context.mounted) return;
                  showToast(context, 'Flagged and written to the audit log');
                },
        ),
        const SizedBox(height: AppSpacing.md),
        _ActionRow(
          icon: frozen ? Icons.lock_open_rounded : Icons.ac_unit_rounded,
          label: frozen ? 'Unfreeze account' : 'Freeze account',
          tint: frozen ? AppColors.success : AppColors.danger,
          onTap: !canAct
              ? null
              : app.isOnline
              ? () async {
                  final done = await changeCustomerStatus(
                    context,
                    customer: customer,
                    status: frozen ? 'ACTIVE' : 'FROZEN',
                    title: frozen ? 'Unfreeze this account?' : 'Freeze this account?',
                    message: frozen
                        ? '${customer.fullName} can move money again.'
                        : '${customer.fullName} will not be able to move money until an admin unfreezes them.',
                    confirm: frozen ? 'Unfreeze' : 'Freeze',
                  );
                  if (done && context.mounted) {
                    showToast(context, frozen ? '${customer.fullName} unfrozen' : '${customer.fullName} frozen');
                    await onChanged();
                  }
                }
              : () => _confirmFreeze(context, app, customer),
        ),
        if (!canAct) ...[
          const SizedBox(height: AppSpacing.md),
          Text(
            'Your role is read-only, so account actions are disabled.',
            style: TextStyle(fontSize: 11.5, color: AppColors.textTertiary),
          ),
        ],
      ],
    );
  }

  void _confirmFreeze(
    BuildContext context,
    AppState app,
    CustomerRecord c,
  ) {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Freeze this account?'),
        content: Text(
          '${c.fullName} will not be able to move money until an admin unfreezes them. The action is recorded in the audit log.',
          style: TextStyle(color: AppColors.textSecondary, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(
              'Cancel',
              style: TextStyle(color: AppColors.textSecondary),
            ),
          ),
          TextButton(
            onPressed: () async {
              Navigator.pop(dialogContext);
              await app.logAdminAction(
                AuditCategory.customer,
                'Account frozen',
                '${c.fullName} (${c.accountNumber}) was frozen.',
              );
              if (!context.mounted) return;
              showToast(context, '${c.fullName} frozen', error: true);
            },
            child: Text(
              'Freeze',
              style: TextStyle(color: AppColors.danger),
            ),
          ),
        ],
      ),
    );
  }
}

class _ActionRow extends StatelessWidget {
  const _ActionRow({
    required this.icon,
    required this.label,
    required this.onTap,
    this.tint,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final Color? tint;

  @override
  Widget build(BuildContext context) => Opacity(
    opacity: onTap == null ? 0.45 : 1,
    child: KCard(
      onTap: onTap,
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Row(
        children: [
          Icon(icon, size: 19, color: tint),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: tint,
              ),
            ),
          ),
          Icon(
            Icons.chevron_right_rounded,
            size: 18,
            color: AppColors.textTertiary,
          ),
        ],
      ),
    ),
  );
}

class _Detail extends StatelessWidget {
  const _Detail(this.label, this.value, {this.last = false, this.trailing});
  final String label;
  final String value;
  final bool last;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 118,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12,
                color: AppColors.textTertiary,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          ?trailing,
        ],
      ),
      if (!last)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: AppSpacing.md),
          child: HairLine(),
        ),
    ],
  );
}
