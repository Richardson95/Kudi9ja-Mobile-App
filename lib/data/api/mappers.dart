/// Turns the server's JSON into the app's models.
///
/// Kept apart from each model's own `fromJson`, which reads what the app itself
/// wrote to disk. The two are genuinely different formats and merging them
/// would mean one parser guessing which it had been handed:
///
///   * **Enums.** On disk they are integer indices; on the wire they are names.
///     Indices are the app's own bad habit — reordering an enum silently
///     reinterprets every stored record — so nothing here reads one. Wire names
///     are matched by name, and an unrecognised name falls back to a safe value
///     rather than throwing, because a server that grows a new state must not
///     crash an app that has not been updated.
///   * **Field names.** `date` on disk, `occurredAt` on the wire, and so on.
///   * **Reach.** The server sends far more than the app models hold —
///     `statusLabel`, `progress`, `daysRemaining`, whole schedules. What the app
///     already computes for itself is ignored here; what only the server knows
///     is what these read.
///
/// Everything is defensive about nulls. A field the server stops sending should
/// degrade a screen, never crash one.
library;

import '../../core/constants/app_config.dart';
import '../../core/theme/app_colors.dart';
import '../legal/legal_models.dart';
import '../models/admin.dart';
import '../models/app_notification.dart';
import '../models/deposit.dart';
import '../models/loan_application.dart';
import '../models/models.dart';
import '../models/thrift.dart';
import '../models/withdrawal.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Primitives
// ─────────────────────────────────────────────────────────────────────────────

double _money(Object? value) => switch (value) {
      num n => n.toDouble(),
      String s => double.tryParse(s) ?? 0,
      _ => 0,
    };

double? _moneyOrNull(Object? value) => value == null ? null : _money(value);

int _int(Object? value, [int fallback = 0]) => switch (value) {
      num n => n.toInt(),
      String s => int.tryParse(s) ?? fallback,
      _ => fallback,
    };

bool _bool(Object? value, [bool fallback = false]) =>
    value is bool ? value : fallback;

String _str(Object? value, [String fallback = '']) =>
    value is String ? value : fallback;

/// Parses a timestamp, falling back to now.
///
/// A record with an unreadable date is still worth showing — a transaction that
/// vanishes because its timestamp was malformed is worse than one dated today,
/// since the customer can see the amount either way.
DateTime _date(Object? value, [DateTime? fallback]) {
  if (value is String) {
    final parsed = DateTime.tryParse(value);
    if (parsed != null) return parsed.toLocal();
  }
  return fallback ?? DateTime.now();
}

DateTime? _dateOrNull(Object? value) {
  if (value is! String) return null;
  return DateTime.tryParse(value)?.toLocal();
}

/// Matches a wire name against an enum, by name, tolerantly.
///
/// The server writes `SAVINGS_LOCK`; the app calls it `savingsLock`. Rather than
/// keep a table that has to be edited in two places every time a state is added,
/// both sides are reduced to letters and digits and compared.
T _enum<T extends Enum>(Object? value, List<T> values, T fallback) {
  if (value is! String) return fallback;
  final wanted = value.replaceAll(RegExp(r'[^A-Za-z0-9]'), '').toLowerCase();
  for (final candidate in values) {
    if (candidate.name.toLowerCase() == wanted) return candidate;
  }
  return fallback;
}

Map<String, dynamic> _obj(Object? value) =>
    value is Map ? value.cast<String, dynamic>() : const {};

List<Map<String, dynamic>> _list(Object? value) => value is List
    ? value.whereType<Map>().map((e) => e.cast<String, dynamic>()).toList()
    : const [];

// ─────────────────────────────────────────────────────────────────────────────
// User
// ─────────────────────────────────────────────────────────────────────────────

/// Reads a `ProfileResponse`.
///
/// The BVN and NIN arrive as their last four digits and nothing more — the
/// server never returns them in full, and the app has no reason to hold them.
/// They are kept in the model's `bvn`/`nin` fields as those four digits so the
/// profile screen can show `••••••• 1234` without a second field.
AppUser userFromApi(Map<String, dynamic> j) => AppUser(
      id: _str(j['id']),
      customerRef: j['customerRef'] as String?,
      fullName: _str(j['fullName']),
      email: _str(j['email']),
      phone: _str(j['phone']),
      // A closed account has its date of birth erased once the retention
      // period ends, so this can genuinely be absent.
      dateOfBirth: _date(j['dateOfBirth'], DateTime(1970)),
      gender: _str(j['gender']),
      bvn: _str(j['bvnLast4']),
      nin: _str(j['ninLast4']),
      address: _str(j['address']),
      state: _str(j['state']),
      payoutBank: _str(j['payoutBank']),
      payoutAccountNumber: _str(j['payoutAccountNumber']),
      createdAt: _date(j['createdAt']),
      kycTier: _enum(j['kycTier'], KycTier.values, KycTier.tier0),
      emailVerified: _bool(j['emailVerified']),
      phoneVerified: _bool(j['phoneVerified']),
      biometricsEnabled: _bool(j['biometricsEnabled']),
      securityQuestion: _str(j['securityQuestion']),
    );

/// The theme the account carries, so the choice follows the customer between
/// phones rather than living on one device.
AppThemeMode themeModeFromApi(Object? value) =>
    _enum(value, AppThemeMode.values, AppThemeMode.system);

String themeModeToApi(AppThemeMode mode) => switch (mode) {
      AppThemeMode.system => 'SYSTEM',
      AppThemeMode.light => 'LIGHT',
      AppThemeMode.dark => 'DARK',
    };

// ─────────────────────────────────────────────────────────────────────────────
// Ledger
// ─────────────────────────────────────────────────────────────────────────────

Transaction transactionFromApi(Map<String, dynamic> j) => Transaction(
      id: _str(j['id']),
      kind: _enum(j['kind'], TxKind.values, TxKind.fee),
      amount: _money(j['amount']),
      description: _str(j['description']),
      date: _date(j['occurredAt']),
      balanceAfter: _money(j['balanceAfter']),
      reference: _str(j['reference']),
      counterparty: _str(j['counterparty']),
      // An unknown status is treated as pending rather than successful. If the
      // app must guess about money, it should guess the cautious way: showing
      // an unsettled payment as settled is how a customer spends twice.
      status: _enum(j['status'], TxStatus.values, TxStatus.pending),
    );

List<Transaction> transactionsFromApi(Object? value) =>
    _list(value).map(transactionFromApi).toList();

/// What the wallet endpoint reports. These are the server's figures, not the
/// app's — the app used to add them up itself, and two totals that disagree is
/// worse than one that is occasionally stale.
class WalletSnapshot {
  const WalletSnapshot({
    required this.balance,
    required this.totalSaved,
    required this.totalOwed,
    required this.netWorth,
    required this.totalInterestEarned,
    required this.pendingWithdrawals,
    this.customerRef = '',
  });

  final double balance;
  final double totalSaved;
  final double totalOwed;
  final double netWorth;
  final double totalInterestEarned;
  final double pendingWithdrawals;
  final String customerRef;

  static WalletSnapshot fromApi(Map<String, dynamic> j) => WalletSnapshot(
        balance: _money(j['balance']),
        totalSaved: _money(j['totalSaved']),
        totalOwed: _money(j['totalOwed']),
        netWorth: _money(j['netWorth']),
        totalInterestEarned: _money(j['totalInterestEarned']),
        pendingWithdrawals: _money(j['pendingWithdrawals']),
        customerRef: _str(j['customerRef']),
      );
}

// ─────────────────────────────────────────────────────────────────────────────
// Savings
// ─────────────────────────────────────────────────────────────────────────────

SavingsPlan planFromApi(Map<String, dynamic> j) => SavingsPlan(
      id: _str(j['id']),
      title: _str(j['title']),
      principal: _money(j['principal']),
      lockDays: _int(j['lockDays']),
      interestPaid: _money(j['interestPaid']),
      startDate: _date(j['startDate']),
      maturityDate: _date(j['maturityDate']),
      status: _enum(j['status'], SavingsStatus.values, SavingsStatus.active),
      type: _enum(j['type'], SavingsType.values, SavingsType.fixed),
      targetAmount: _moneyOrNull(j['targetAmount']),
      emoji: _str(j['emoji'], '🎯'),
      autoFrequency: j['autoFrequency'] == null
          ? null
          : _enum(j['autoFrequency'], AutoFrequency.values, AutoFrequency.monthly),
      autoAmount: _moneyOrNull(j['autoAmount']),
      nextAutoRun: _dateOrNull(j['nextAutoRun']),
      autoEnabled: _bool(j['autoEnabled']),
      contributions: _int(j['contributions'], 1),
      bonusRate: _money(j['bonusRate']),
      bonusPaid: _bool(j['bonusPaid']),
    );

List<SavingsPlan> plansFromApi(Object? value) =>
    _list(value).map(planFromApi).toList();

// ─────────────────────────────────────────────────────────────────────────────
// Lending
// ─────────────────────────────────────────────────────────────────────────────

/// Reads a `LoanResponse`.
///
/// A pending loan has no disbursement date and no due date — it has not been
/// approved, so neither exists yet. Both fall back to the request date rather
/// than to now, so a loan requested last week does not appear to have been
/// disbursed today while it sits in the queue.
///
/// The server's own figures and schedule ride along in [LoanFigures], and the
/// loan reads them in preference to working anything out: weekly counts,
/// whole-naira rounding and the transaction fee on each instalment are the
/// server's arithmetic, and a phone that redoes it is a phone that can
/// disagree by a naira.
Loan loanFromApi(Map<String, dynamic> j) {
  final requested = _date(j['requestedAt']);
  final schedule = _list(j['schedule']).map(installmentFromApi).toList();
  final count = _int(j['installmentCount']);
  return Loan(
    id: _str(j['id']),
    principal: _money(j['principal']),
    tenureMonths: _int(j['tenureMonths'], 1),
    flatRate: _money(j['flatRate']),
    processingFee: _money(j['processingFee']),
    purpose: _str(j['purpose']),
    disbursedAt: _date(j['disbursedAt'], requested),
    dueDate: _date(j['dueDate'], requested),
    amountRepaid: _money(j['amountRepaid']),
    status: _enum(j['status'], LoanStatus.values, LoanStatus.pending),
    frequency: RepaymentFrequency.fromWire(j['repaymentFrequency']),
    installmentCount:
        count > 0 ? count : (schedule.isEmpty ? null : schedule.length),
    repaymentFeeRate: _money(j['repaymentFeeRate']),
    transactionFee: _money(j['transactionFee']),
    // Whole naira on every loan priced with the transaction fee; the rest
    // were split to the kobo.
    wholeNaira: _money(j['repaymentFeeRate']) > 0,
    figures: j.containsKey('totalRepayable')
        ? LoanFigures(
            totalInterest: _money(j['totalInterest']),
            totalRepayable: _money(j['totalRepayable']),
            outstanding: _money(j['outstanding']),
            installmentAmount:
                _money(j['installmentAmount'] ?? j['monthlyRepayment']),
            installmentBase:
                _money(j['installmentBase'] ?? j['installmentAmount']),
            installmentFee: _money(j['installmentFee']),
            totalRepaymentFees: _money(j['totalRepaymentFees']),
            loanAndInterest:
                _money(j['loanAndInterest'] ?? j['totalRepayable']),
            netDisbursed: _money(j['netDisbursed']),
            // Paying off early costs exactly what is outstanding. Whatever
            // the server sends wins.
            settlementAmount:
                _money(j['earlySettlementAmount'] ?? j['outstanding']),
            repaymentProgress: _money(j['repaymentProgress']),
            rebateGranted: _money(j['rebateGranted']),
            decisionReasons: _str(j['decisionReasons']),
            schedule: schedule,
          )
        : null,
  );
}

/// One row of a loan's schedule, as the server derives it.
Installment installmentFromApi(Map<String, dynamic> j) => Installment(
      number: _int(j['number']),
      dueDate: _date(j['dueDate']),
      amount: _money(j['amount']),
      amountPaid: _money(j['amountPaid']),
      fee: _money(j['fee']),
      status: _enum(
          j['status'], InstallmentStatus.values, InstallmentStatus.upcoming),
    );

List<Loan> loansFromApi(Object? value) => _list(value).map(loanFromApi).toList();

/// Whether this customer may apply, and the range they may ask within.
///
/// There is no offer and no score. The server says whether an application
/// can be made at all — identity verified, account not frozen, lending open
/// — and the smallest and largest loan the company writes. Everything
/// between is the customer's to ask for and a person's to decide.
///
/// It also says what this customer borrows **on**. A member of a loan group
/// is priced on the group's terms — their own rate card, fees and limits —
/// and quoting them the standard terms is quoting a price they will not be
/// charged.
class LoanEligibility {
  const LoanEligibility({
    required this.eligible,
    required this.minAmount,
    required this.maxAmount,
    this.reason = '',
    this.minMonths = 1,
    this.maxMonths = 0,
    this.groupPricing = false,
    this.terms,
  });

  final bool eligible;
  final double minAmount;
  final double maxAmount;
  final String reason;
  final int minMonths;
  final int maxMonths;

  /// True when this customer borrows on the loan-group terms.
  final bool groupPricing;

  /// Everything that prices this customer's loan, standard or group. Null
  /// from a server that predates group pricing.
  final LendingTerms? terms;

  static LoanEligibility fromApi(Map<String, dynamic> j) {
    final group = _bool(j['groupPricing']);
    return LoanEligibility(
      eligible: _bool(j['eligible'], true),
      minAmount: _money(j['minAmount']),
      maxAmount: _money(j['maxAmount']),
      reason: _str(j['reason']),
      minMonths: _int(j['minMonths'], 1),
      maxMonths: _int(j['maxMonths']),
      groupPricing: group,
      terms: j['terms'] is Map
          ? LendingTerms.fromApi(_obj(j['terms']), group: group)
          : null,
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Money in and out
// ─────────────────────────────────────────────────────────────────────────────

/// Reads a `ClaimResponse`.
///
/// `receiptPath` is left empty on purpose: on the server the receipt is a
/// private object, not a file, so there is no path the app can hold. What comes
/// back instead is `receiptUrl` — signed, expiring, and still refused without a
/// live panel session — which is what an admin opens. The customer's own view
/// of a claim carries `hasReceipt` and no URL, since a customer has no reason
/// to be handed a link to a document they attached themselves.
DepositClaim claimFromApi(Map<String, dynamic> j, {String customerName = '', String customerRef = ''}) =>
    DepositClaim(
      id: _str(j['id']),
      customerName: customerName,
      customerAccount: customerRef,
      amount: _money(j['amount']),
      claimedAt: _date(j['claimedAt']),
      reference: _str(j['reference']),
      purpose: _enum(j['purpose'], DepositPurpose.values, DepositPurpose.wallet),
      loanId: j['loanId'] as String?,
      loanPurpose: _str(j['loanPurpose']),
      receiptUrl: AppConfig.absoluteUrl(_str(j['receiptUrl'])),
      senderName: _str(j['senderName']),
      status: _enum(j['status'], DepositStatus.values, DepositStatus.pending),
      reviewedAt: _dateOrNull(j['reviewedAt']),
      reviewedBy: _str(j['reviewedBy']),
      note: _str(j['note']),
    );

List<DepositClaim> claimsFromApi(Object? value,
        {String customerName = '', String customerRef = ''}) =>
    _list(value)
        .map((e) => claimFromApi(e, customerName: customerName, customerRef: customerRef))
        .toList();

WithdrawalRequest withdrawalFromApi(Map<String, dynamic> j,
        {String customerName = '', String customerRef = ''}) =>
    WithdrawalRequest(
      id: _str(j['id']),
      customerName: customerName,
      customerAccount: customerRef,
      amount: _money(j['amount']),
      bank: _str(j['bank']),
      destinationAccount: _str(j['destinationAccount']),
      requestedAt: _date(j['requestedAt']),
      reference: _str(j['reference']),
      status: _enum(j['status'], WithdrawalStatus.values, WithdrawalStatus.pending),
      reviewedAt: _dateOrNull(j['reviewedAt']),
      reviewedBy: _str(j['reviewedBy']),
      note: _str(j['note']),
      payoutStatus: _str(j['payoutStatus']),
      payoutFailure: _str(j['payoutFailure']),
      paidOutAt: _dateOrNull(j['paidOutAt']),
      payoutProvider: _str(j['payoutProvider']),
      payoutReference: _str(j['payoutReference']),
    );

List<WithdrawalRequest> withdrawalsFromApi(Object? value,
        {String customerName = '', String customerRef = ''}) =>
    _list(value)
        .map((e) =>
            withdrawalFromApi(e, customerName: customerName, customerRef: customerRef))
        .toList();

/// Where to send a payment, and under what reference.
///
/// The reference is the whole point: the collection account is the same for
/// every customer, so the narration is the only thing telling one ₦50,000
/// transfer from another on the same statement.
class PaymentInstruction {
  const PaymentInstruction({
    required this.reference,
    required this.accountName,
    required this.accountNumber,
    required this.bank,
    this.note = '',
  });

  final String reference;
  final String accountName;
  final String accountNumber;
  final String bank;
  final String note;

  static PaymentInstruction fromApi(Map<String, dynamic> j) {
    final account = _obj(j['account']).isEmpty ? j : _obj(j['account']);
    return PaymentInstruction(
      reference: _str(j['reference']),
      accountName: _str(account['accountName']),
      accountNumber: _str(account['accountNumber']),
      bank: _str(account['bank']),
      note: _str(j['note'] ?? j['message']),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Thrift
// ─────────────────────────────────────────────────────────────────────────────

ThriftMember memberFromApi(Map<String, dynamic> j) => ThriftMember(
      customerRef: _str(j['customerRef']),
      name: _str(j['displayName']),
      initials: _str(j['initials']),
      isMe: _bool(j['isMe']),
    );

ThriftCircle circleFromApi(Map<String, dynamic> j) => ThriftCircle(
      id: _str(j['id']),
      name: _str(j['name']),
      contribution: _money(j['contribution']),
      frequency: _enum(j['frequency'], AutoFrequency.values, AutoFrequency.monthly),
      members: _list(j['members']).map(memberFromApi).toList(),
      startDate: _date(j['startDate']),
      createdByMe: _bool(j['createdByMe']),
      currentRound: _int(j['currentRound'], 1),
      roundsPaid: (j['myRoundsPaid'] as List?)?.map((e) => _int(e)).toList() ?? const [],
      inviteCode: _str(j['inviteCode']),
      emoji: _str(j['emoji'], '🤝'),
    );

List<ThriftCircle> circlesFromApi(Object? value) =>
    _list(value).map(circleFromApi).toList();

// ─────────────────────────────────────────────────────────────────────────────
// Notifications
// ─────────────────────────────────────────────────────────────────────────────

AppNotification notificationFromApi(Map<String, dynamic> j) => AppNotification(
      id: _str(j['id']),
      kind: _enum(j['kind'], NotifyKind.values, NotifyKind.general),
      title: _str(j['title']),
      body: _str(j['body']),
      date: _date(j['date']),
      read: _bool(j['read']),
      amount: _moneyOrNull(j['amount']),
    );

List<AppNotification> notificationsFromApi(Object? value) =>
    _list(value).map(notificationFromApi).toList();

// ─────────────────────────────────────────────────────────────────────────────
// Paging
// ─────────────────────────────────────────────────────────────────────────────

/// One page of a list endpoint.
///
/// The server pages everything that can grow without bound. Reading only
/// `content` and ignoring the rest is how a customer with two hundred
/// transactions is shown twenty-five and told that is all of them.
class Page<T> {
  const Page({
    required this.items,
    required this.page,
    required this.size,
    required this.totalElements,
    required this.totalPages,
  });

  final List<T> items;
  final int page;
  final int size;
  final int totalElements;
  final int totalPages;

  bool get hasMore => page + 1 < totalPages;

  static Page<T> fromApi<T>(Object? value, T Function(Map<String, dynamic>) build) {
    // A plain list, for the endpoints that return everything.
    if (value is List) {
      final items = _list(value).map(build).toList();
      return Page(
        items: items,
        page: 0,
        size: items.length,
        totalElements: items.length,
        totalPages: 1,
      );
    }
    final j = _obj(value);
    final items = _list(j['content'] ?? j['items']).map(build).toList();
    return Page(
      items: items,
      page: _int(j['page']),
      size: _int(j['size'], items.length),
      totalElements: _int(j['totalElements'], items.length),
      totalPages: _int(j['totalPages'], 1),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// The admin panel
// ─────────────────────────────────────────────────────────────────────────────

/// A row in the customer list.
///
/// The list endpoint is deliberately thin — it carries what a list shows and
/// nothing more. Balances beyond the wallet, identity numbers and scores come
/// from the detail endpoint, so browsing a page of customers does not spray
/// everyone's BVN across the wire.
CustomerRecord customerRowFromApi(Map<String, dynamic> j) => CustomerRecord(
      id: _str(j['id']),
      fullName: _str(j['fullName']),
      email: _str(j['email']),
      phone: _str(j['phone']),
      // The customer reference, not a Kudi9ja account number: Kudi9ja issues
      // none, and this is what a bank narration is matched against.
      accountNumber: _str(j['customerRef']),
      joinedAt: _date(j['createdAt']),
      balance: _money(j['balance']),
      totalSaved: 0,
      totalOwed: 0,
      interestPaid: 0,
      plansCount: 0,
      loansCount: 0,
      verified: _str(j['kycTier']) != 'TIER0',
      frozen: _str(j['accountStatus']) == 'FROZEN',
      accountStatus: _str(j['accountStatus']),
      accountStatusLabel: _str(j['accountStatusLabel']),
    );

/// The book-wide totals behind the panel's front page.
///
/// The server has counted the whole book; the app takes the answer rather than
/// adding up the page of customers it happens to be holding.
PlatformBook platformBookFromApi(Map<String, dynamic> j) {
  final book = _obj(j['book']);
  final people = _obj(j['people']);
  return PlatformBook(
    customers: _int(people['customers']),
    fundsHeld: _money(j['customerFundsHeld']),
    saved: _money(book['totalSaved']),
    lent: _money(book['totalLent']),
    interestPaid: _money(book['totalInterestPaid']),
    interestCharged: _money(book['totalInterestCharged']),
    feesCharged: _money(book['totalFeesCharged']),
    overdue: _money(book['totalOverdue']),
    activePlans: _int(book['activePlans']),
    activeLoans: _int(book['activeLoans']),
    overdueLoans: _int(book['overdueLoans']),
    repaidLoans: _int(book['repaidLoans']),
    outstanding: _money(book['totalOutstanding']),
    loansBehind: _int(book['loansBehind'], _int(book['overdueLoans'])),
    totalRepaid: _money(book['totalRepaid']),
    repayments: _int(book['repayments']),
    repaidThisMonth: _money(book['repaidThisMonth']),
    newThisWeek: _int(people['newThisWeek']),
    frozenCustomers: _int(people['frozenCustomers']),
  );
}

/// One row of `GET /api/v1/admin/loans/imports`: a paper loan whose borrower
/// has not signed up yet.
WaitingLoan waitingLoanFromApi(Map<String, dynamic> j) => WaitingLoan(
      id: _str(j['id']),
      fullName: _str(j['fullName']),
      email: _str(j['email']),
      phone: _str(j['phone']),
      principal: _money(j['principal']),
      outstanding: _money(j['outstanding']),
      tenureMonths: _int(j['tenureMonths'], 1),
      purpose: _str(j['purpose']),
      disbursedAt: _dateOrNull(j['disbursedAt']),
      dueDate: _dateOrNull(j['dueDate']),
    );

/// One row of `GET /api/v1/admin/loans`.
BookLoan bookLoanFromApi(Map<String, dynamic> j) => BookLoan(
      id: _str(j['loanId']),
      customerId: _str(j['customerId']),
      customerName: _str(j['customerName']),
      customerRef: _str(j['customerRef']),
      principal: _money(j['principal']),
      outstanding: _money(j['outstanding']),
      amountRepaid: _money(j['amountRepaid']),
      processingFee: _money(j['processingFee']),
      tenureMonths: _int(j['tenureMonths'], 1),
      purpose: _str(j['purpose']),
      status: _enum(j['status'], LoanStatus.values, LoanStatus.active),
      statusLabel: _str(j['statusLabel']),
      disbursedAt: _dateOrNull(j['disbursedAt']),
      dueDate: _dateOrNull(j['dueDate']),
      daysOverdue: _int(j['daysOverdue']),
      frequency: RepaymentFrequency.fromWire(j['repaymentFrequency']),
    );

/// The full customer record behind one row.
CustomerRecord customerDetailFromApi(Map<String, dynamic> j) {
  final money = _obj(j['financials']);
  return CustomerRecord(
    id: _str(j['id']),
    fullName: _str(j['fullName']),
    email: _str(j['email']),
    phone: _str(j['phone']),
    accountNumber: _str(j['customerRef']),
    joinedAt: _date(j['createdAt']),
    balance: _money(money['balance']),
    totalSaved: _money(money['totalSaved']),
    totalOwed: _money(money['totalOwed']),
    interestPaid: _money(money['totalInterestEarned']),
    plansCount: _int(money['totalPlans']),
    loansCount: _int(money['totalLoans']),
    state: _str(j['state']),
    // Four digits, which is all the server will ever return. The panel shows
    // them so a support call can be verified without anybody reading a whole
    // BVN aloud.
    bvn: _str(j['bvnLast4']),
    nin: _str(j['ninLast4']),
    address: _str(j['address']),
    gender: _str(j['gender']),
    dateOfBirth: _dateOrNull(j['dateOfBirth']),
    verified: _str(j['kycTier']) != 'TIER0',
    frozen: _str(j['accountStatus']) == 'FROZEN',
    accountStatus: _str(j['accountStatus']),
    accountStatusLabel: _str(j['accountStatusLabel']),
  );
}

/// A pay-in claim as the panel sees it — with the customer attached, which the
/// customer's own view of the same claim has no need of.
DepositClaim adminClaimFromApi(Map<String, dynamic> j) => claimFromApi(
      j,
      customerName: _str(j['customerName']),
      customerRef: _str(j['customerRef']),
    );

WithdrawalRequest adminWithdrawalFromApi(Map<String, dynamic> j) =>
    withdrawalFromApi(
      j,
      customerName: _str(j['customerName']),
      customerRef: _str(j['customerRef']),
    );

/// A role name off the wire, or null when the account holds no panel grant.
///
/// Null and "viewer" are different answers and the difference matters: the
/// first means there is no grant to describe, the second is the narrowest one
/// there is. Reading a missing role as viewer is what labelled owners "Viewer"
/// on the dashboard until they had opened the panel once.
AdminRole? adminRoleFromApi(Object? value) {
  if (value is! String) return null;
  final wanted = value.replaceAll(RegExp(r'[^A-Za-z0-9]'), '').toLowerCase();
  for (final role in AdminRole.values) {
    if (role.name.toLowerCase() == wanted) return role;
  }
  return null;
}

/// An application to borrow.
///
/// One reader for both views of it. The customer's carries `rejectionReason`
/// and no documents; the admin's carries the documents and the customer's name.
/// Absent fields read as empty rather than as a different shape.
LoanApplication loanApplicationFromApi(Map<String, dynamic> j) => LoanApplication(
      id: _str(j['id']),
      amount: _money(j['amount']),
      tenureMonths: _int(j['tenureMonths']),
      purpose: _str(j['purpose']),
      status: _enum(j['status'], LoanApplicationStatus.values,
          LoanApplicationStatus.pending),
      submittedAt: _date(j['submittedAt']),
      businessName: _str(j['businessName']),
      businessAddress: _str(j['businessAddress']),
      monthlyIncome: _money(j['monthlyIncome']),
      guarantors: _list(j['guarantors']).map(guarantorFromApi).toList(),
      documentsAttached: _int(j['documentsAttached']),
      reviewedAt: _dateOrNull(j['reviewedAt']),
      reviewedBy: _str(j['reviewedBy']),
      rejectionReason: _str(j['rejectionReason']),
      loanId: _str(j['loanId']),
      userId: _str(j['userId']),
      customerName: _str(j['customerName']),
      customerRef: _str(j['customerRef']),
      bankStatement: j['bankStatement'] == null
          ? null
          : applicationDocumentFromApi(
              (j['bankStatement'] as Map).cast<String, dynamic>()),
      statementPassword: _str(j['statementPassword']),
      selfie: j['selfie'] == null
          ? null
          : applicationDocumentFromApi(
              (j['selfie'] as Map).cast<String, dynamic>()),
      businessPhotos:
          _list(j['businessPhotos']).map(applicationDocumentFromApi).toList(),
      repaymentFrequency: RepaymentFrequency.fromWire(j['repaymentFrequency']),
      groupPricing: _bool(j['groupPricing']),
      offer: j['offer'] is Map
          ? termsOfferFromApi((j['offer'] as Map).cast<String, dynamic>())
          : null,
      termsAgreed: _bool(j['termsAgreed']),
    );

/// Changed terms on an application. Rates arrive as fractions: 0.3 for 30%.
TermsOffer termsOfferFromApi(Map<String, dynamic> j) => TermsOffer(
      amount: j['amount'] == null ? null : _money(j['amount']),
      months: _int(j['months']),
      flatRate: _money(j['flatRate']),
      managementFee: _money(j['managementFee']),
      repaymentFeeRate: _money(j['repaymentFeeRate']),
      note: _str(j['note']),
      offeredAt: _date(j['offeredAt']),
      offeredBy: _str(j['offeredBy']),
      agreedAt: _dateOrNull(j['agreedAt']),
    );

Guarantor guarantorFromApi(Map<String, dynamic> j) => Guarantor(
      fullName: _str(j['fullName']),
      phone: _str(j['phone']),
      address: _str(j['address']),
      state: _str(j['state']),
      localGovernment: _str(j['localGovernment']),
      landmark: _str(j['landmark']),
      relationship: _str(j['relationship']),
      bvn: _str(j['bvn']),
      occupation: _str(j['occupation']),
      email: _str(j['email']),
    );

/// A signed link to one document, resolved to something fetchable.
///
/// The server sends the path without a host, for the same reason a receipt
/// arrives that way — see [AppConfig.absoluteUrl].
ApplicationDocument applicationDocumentFromApi(Map<String, dynamic> j) =>
    ApplicationDocument(
      label: _str(j['label']),
      url: AppConfig.absoluteUrl(_str(j['url'])),
      contentType: _str(j['contentType']),
      sizeBytes: _int(j['sizeBytes']),
    );

List<LoanApplication> loanApplicationsFromApi(Object? value) =>
    _list(value).map(loanApplicationFromApi).toList();

AdminUser teamMemberFromApi(Map<String, dynamic> j) => AdminUser(
      id: _str(j['id']),
      name: _str(j['name']),
      email: _str(j['email']),
      role: _enum(j['role'], AdminRole.values, AdminRole.viewer),
      addedAt: _date(j['addedAt']),
      phone: _str(j['phone']),
      addedBy: _str(j['addedBy']),
      active: _bool(j['active'], true),
      lastActive: _dateOrNull(j['lastActiveAt']),
    );

AuditEntry auditRowFromApi(Map<String, dynamic> j) => AuditEntry(
      id: _str(j['id']),
      actor: _str(j['actor']),
      action: _str(j['action']),
      detail: _str(j['detail']),
      date: _date(j['date']),
      category: _enum(j['category'], AuditCategory.values, AuditCategory.general),
    );

// ─────────────────────────────────────────────────────────────────────────────
// Legal documents
// ─────────────────────────────────────────────────────────────────────────────

/// Reads a document from `GET /legal/{kind}` into the shape the reader draws.
///
/// The server holds the binding wording and decides which version is in
/// force. A copy bundled into the app goes stale the day a new version takes
/// effect — and then a customer is shown one wording and asked to accept a
/// version number the server refuses. Null when the body cannot be read, so
/// the bundled copy is shown instead of a blank page.
LegalDocument? legalDocumentFromApi(Map<String, dynamic> j) {
  final body = j['body'];
  final rawSections = body is List
      ? body
      : body is Map
          ? (body['sections'] as List? ?? const [])
          : (j['sections'] as List? ?? const []);
  final sections = <LegalSection>[];
  for (final section in _list(rawSections)) {
    final blocks = <LegalBlock>[];
    for (final b in _list(section['blocks'])) {
      final block = _legalBlock(b);
      if (block != null) blocks.add(block);
    }
    sections.add(LegalSection(_str(section['title']), blocks));
  }
  final id = _str(j['kind'], _str(j['id'])).toLowerCase();
  if (sections.isEmpty || id.isEmpty) return null;
  return LegalDocument(
    id: id,
    title: _str(j['title']),
    shortTitle: _str(j['shortTitle'], _str(j['title'])),
    summary: _str(j['summary']),
    version: _str(j['version']),
    effective: _date(j['effectiveFrom'] ?? j['effective']),
    readMinutes: _int(j['readMinutes'], 5),
    sections: sections,
  );
}

LegalBlock? _legalBlock(Map<String, dynamic> b) {
  switch (_str(b['type'])) {
    case 'text':
      return LegalText(_str(b['text']));
    case 'list':
      return LegalList(
        (b['items'] as List? ?? const []).map((e) => '$e').toList(),
        ordered: _bool(b['ordered']),
      );
    case 'definitions':
      return LegalDefs([
        for (final e in _list(b['entries']))
          (_str(e['term']), _str(e['meaning'])),
      ]);
    case 'note':
      return LegalNote(
        _str(b['text']),
        title: b['title'] as String?,
        tone: _enum(b['tone'], LegalTone.values, LegalTone.neutral),
      );
    case 'example':
      return LegalExample(_str(b['title']), [
        for (final r in _list(b['rows'])) (_str(r['label']), _str(r['value'])),
      ]);
  }
  return null;
}
