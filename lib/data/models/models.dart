import 'platform_settings.dart';

export 'platform_settings.dart' show RepaymentFrequency, LendingTerms;

// ── User ──────────────────────────────────────────────────────────────────

enum KycTier { tier0, tier1, tier2 }

extension KycTierX on KycTier {
  String get label => switch (this) {
    KycTier.tier0 => 'Unverified',
    KycTier.tier1 => 'Verified',
    KycTier.tier2 => 'Fully Verified',
  };
}

class AppUser {
  AppUser({
    required this.id,
    required this.fullName,
    required this.email,
    required this.phone,
    required this.dateOfBirth,
    required this.gender,
    required this.bvn,
    required this.nin,
    required this.address,
    required this.state,
    required this.payoutBank,
    required this.payoutAccountNumber,
    required this.createdAt,
    this.kycTier = KycTier.tier2,
    this.emailVerified = true,
    this.phoneVerified = true,
    this.biometricsEnabled = false,
    this.securityQuestion = '',
    this.securityAnswer = '',
    String? customerRef,
  }) : _customerRef = customerRef;

  final String id;
  final String fullName;
  final String email;
  final String phone;
  final DateTime dateOfBirth;
  final String gender;
  final String bvn;
  final String nin;
  final String address;
  final String state;
  /// Kudi9ja does not issue account numbers. Money leaves the wallet to the
  /// customer's own bank account, which is what these two hold. The name on
  /// it must match [fullName], we only pay out to the customer.
  final String payoutBank;
  final String payoutAccountNumber;

  /// Whether a payout destination has been set at all.
  bool get hasPayoutAccount =>
      payoutBank.isNotEmpty && payoutAccountNumber.isNotEmpty;
  final DateTime createdAt;
  final KycTier kycTier;
  final bool emailVerified;
  final bool phoneVerified;
  final bool biometricsEnabled;
  final String securityQuestion;
  final String securityAnswer;

  String get firstName => fullName.trim().split(RegExp(r'\s+')).first;

  final String? _customerRef;

  /// A short, stable code identifying this customer on a bank transfer and
  /// in the admin queues. It replaces the account number Kudi9ja used to
  /// issue, it is a reference, not an account anyone can pay into directly.
  ///
  /// **The server issues this.** It is what an admin matches a bank statement
  /// against, so a locally invented one would not be found: the derivation
  /// below is a fallback for accounts that predate the app talking to a
  /// server, and for tests, never a second source of truth.
  String get customerRef =>
      _customerRef ??
      'K9-${id.replaceAll('-', '').substring(0, 6).toUpperCase()}';

  AppUser copyWith({
    String? fullName,
    String? email,
    String? phone,
    String? address,
    String? state,
    String? payoutBank,
    String? payoutAccountNumber,
    bool? biometricsEnabled,
    KycTier? kycTier,
  }) => AppUser(
    id: id,
    fullName: fullName ?? this.fullName,
    email: email ?? this.email,
    phone: phone ?? this.phone,
    dateOfBirth: dateOfBirth,
    gender: gender,
    bvn: bvn,
    nin: nin,
    address: address ?? this.address,
    state: state ?? this.state,
    payoutBank: payoutBank ?? this.payoutBank,
    payoutAccountNumber: payoutAccountNumber ?? this.payoutAccountNumber,
    createdAt: createdAt,
    kycTier: kycTier ?? this.kycTier,
    emailVerified: emailVerified,
    phoneVerified: phoneVerified,
    biometricsEnabled: biometricsEnabled ?? this.biometricsEnabled,
    securityQuestion: securityQuestion,
    securityAnswer: securityAnswer,
    customerRef: _customerRef,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'fullName': fullName,
    'email': email,
    'phone': phone,
    'dateOfBirth': dateOfBirth.toIso8601String(),
    'gender': gender,
    'bvn': bvn,
    'nin': nin,
    'address': address,
    'state': state,
    'payoutBank': payoutBank,
    'payoutAccountNumber': payoutAccountNumber,
    'createdAt': createdAt.toIso8601String(),
    'kycTier': kycTier.index,
    'emailVerified': emailVerified,
    'phoneVerified': phoneVerified,
    'biometricsEnabled': biometricsEnabled,
    'securityQuestion': securityQuestion,
    'securityAnswer': securityAnswer,
    'customerRef': _customerRef,
  };

  factory AppUser.fromJson(Map<String, dynamic> j) => AppUser(
    id: j['id'] as String,
    fullName: j['fullName'] as String,
    email: j['email'] as String,
    phone: j['phone'] as String,
    dateOfBirth: DateTime.parse(j['dateOfBirth'] as String),
    gender: j['gender'] as String? ?? '',
    bvn: j['bvn'] as String? ?? '',
    nin: j['nin'] as String? ?? '',
    address: j['address'] as String? ?? '',
    state: j['state'] as String? ?? '',
    payoutBank: j['payoutBank'] as String? ?? '',
    // Accounts opened before Kudi9ja stopped issuing its own numbers carry
    // 'accountNumber'. It was never a real bank account, so it is dropped
    // rather than migrated, the customer sets a payout account instead.
    payoutAccountNumber: j['payoutAccountNumber'] as String? ?? '',
    createdAt: DateTime.parse(j['createdAt'] as String),
    kycTier: KycTier.values[j['kycTier'] as int? ?? 2],
    emailVerified: j['emailVerified'] as bool? ?? true,
    phoneVerified: j['phoneVerified'] as bool? ?? true,
    biometricsEnabled: j['biometricsEnabled'] as bool? ?? false,
    securityQuestion: j['securityQuestion'] as String? ?? '',
    securityAnswer: j['securityAnswer'] as String? ?? '',
    customerRef: j['customerRef'] as String?,
  );
}

/// Overdue only from midnight in Lagos (UTC+1) after the due day: the whole
/// due day is on time. The same rule the server and the website use.
bool isOverdue(DateTime due, [DateTime? now]) {
  const lagos = Duration(hours: 1);
  final local = due.toUtc().add(lagos);
  final endOfDueDay = DateTime.utc(local.year, local.month, local.day).add(const Duration(days: 1)).subtract(lagos);
  return !(now ?? DateTime.now()).toUtc().isBefore(endOfDueDay);
}

// ── Loans ─────────────────────────────────────────────────────────────────

enum LoanStatus {
  pending,
  active,
  repaid,
  overdue,
  rejected,

  /// Cancelled inside the change-of-mind window loans once had. No new loan
  /// reaches this state, a loan in the wallet is repaid in full, with
  /// interest, but the ones already cancelled keep their row.
  cancelled,

  /// Given up on by Kudi9ja after it went bad. The debt is not forgiven, it
  /// stays on the customer's record and can still be pursued, but it stops
  /// accruing and stops appearing as money the business expects to collect.
  writtenOff,
}

extension LoanStatusX on LoanStatus {
  String get label => switch (this) {
    LoanStatus.pending => 'Under review',
    LoanStatus.active => 'Active',
    LoanStatus.repaid => 'Fully repaid',
    LoanStatus.overdue => 'Overdue',
    LoanStatus.rejected => 'Declined',
    LoanStatus.cancelled => 'Cancelled',
    LoanStatus.writtenOff => 'Written off',
  };

  /// Whether the customer still owes anything on this loan.
  ///
  /// A written-off loan is deliberately **not** open: it must not sit in the
  /// customer's list of things to repay or be added into what they owe, even
  /// though the debt itself has not been forgiven.
  bool get isOpen => this == LoanStatus.active || this == LoanStatus.overdue;
}

/// What the server worked out about a loan, as it sends it.
///
/// Held beside the loan rather than recomputed, because the server is the one
/// that charges: a schedule rounded on the phone a naira differently from the
/// one on the server is a customer told they owe a naira they do not.
class LoanFigures {
  const LoanFigures({
    required this.totalInterest,
    required this.totalRepayable,
    required this.outstanding,
    required this.installmentAmount,
    required this.installmentBase,
    required this.installmentFee,
    required this.totalRepaymentFees,
    required this.loanAndInterest,
    required this.netDisbursed,
    required this.settlementAmount,
    required this.repaymentProgress,
    required this.schedule,
    this.rebateGranted = 0,
    this.decisionReasons = '',
    this.lateCharges = 0,
    this.lateChargePerDay = 0,
  });

  final double totalInterest;
  final double totalRepayable;
  final double outstanding;

  /// One instalment, transaction fee included, and its two parts.
  final double installmentAmount;
  final double installmentBase;
  final double installmentFee;

  /// What the transaction fees on every instalment add up to.
  final double totalRepaymentFees;

  /// The loan and its interest, before the transaction fees.
  final double loanAndInterest;
  final double netDisbursed;

  /// What clears the loan today: everything still owed, interest included.
  final double settlementAmount;
  final double repaymentProgress;
  final List<Installment> schedule;

  /// Interest handed back on an early settlement, on the loans that were
  /// written while that was offered.
  final double rebateGranted;
  final String decisionReasons;

  /// Late charges added so far, included in [outstanding].
  final double lateCharges;

  /// What is added every 24 hours right now while a repayment stays missed.
  final double lateChargePerDay;

  Map<String, dynamic> toJson() => {
    'totalInterest': totalInterest,
    'totalRepayable': totalRepayable,
    'outstanding': outstanding,
    'installmentAmount': installmentAmount,
    'installmentBase': installmentBase,
    'installmentFee': installmentFee,
    'totalRepaymentFees': totalRepaymentFees,
    'loanAndInterest': loanAndInterest,
    'netDisbursed': netDisbursed,
    'settlementAmount': settlementAmount,
    'repaymentProgress': repaymentProgress,
    'rebateGranted': rebateGranted,
    'decisionReasons': decisionReasons,
    'lateCharges': lateCharges,
    'lateChargePerDay': lateChargePerDay,
    'schedule': schedule.map((i) => i.toJson()).toList(),
  };

  static LoanFigures? fromJson(Object? value) {
    if (value is! Map) return null;
    final j = value.cast<String, dynamic>();
    double n(String k) => (j[k] as num?)?.toDouble() ?? 0;
    return LoanFigures(
      totalInterest: n('totalInterest'),
      totalRepayable: n('totalRepayable'),
      outstanding: n('outstanding'),
      installmentAmount: n('installmentAmount'),
      installmentBase: n('installmentBase'),
      installmentFee: n('installmentFee'),
      totalRepaymentFees: n('totalRepaymentFees'),
      loanAndInterest: n('loanAndInterest'),
      netDisbursed: n('netDisbursed'),
      settlementAmount: n('settlementAmount'),
      repaymentProgress: n('repaymentProgress'),
      rebateGranted: n('rebateGranted'),
      decisionReasons: j['decisionReasons'] as String? ?? '',
      lateCharges: n('lateCharges'),
      lateChargePerDay: n('lateChargePerDay'),
      schedule: (j['schedule'] as List? ?? const [])
          .whereType<Map>()
          .map((e) => Installment.fromJson(e.cast<String, dynamic>()))
          .toList(),
    );
  }
}

class Loan {
  Loan({
    required this.id,
    required this.principal,
    required this.tenureMonths,
    required this.flatRate,
    required this.processingFee,
    required this.purpose,
    required this.disbursedAt,
    required this.dueDate,
    this.amountRepaid = 0,
    this.status = LoanStatus.active,
    this.frequency = RepaymentFrequency.monthly,
    int? installmentCount,
    this.repaymentFeeRate = 0,
    this.transactionFee = 0,
    this.wholeNaira = false,
    this.figures,
  }) : installmentCount =
           installmentCount ?? frequency.installments(tenureMonths, disbursedAt);

  final String id;
  final double principal;
  final int tenureMonths;

  /// The flat rate charged on [principal], fixed at the rate published for
  /// this loan's tenure on the day it was disbursed. Later rate changes never
  /// touch a running loan.
  final double flatRate;
  final double processingFee;
  final String purpose;
  final DateTime disbursedAt;
  final DateTime dueDate;
  final double amountRepaid;
  final LoanStatus status;

  /// Weekly or monthly. The tenure is still counted in months.
  final RepaymentFrequency frequency;

  /// How many instalments, fixed on the day the loan was paid out.
  final int installmentCount;

  /// The transaction fee on every repayment, as a fraction: 0.02 for 2%.
  /// Zero on loans priced before it existed.
  final double repaymentFeeRate;

  /// A flat fee taken off the payout, older loans only.
  final double transactionFee;

  /// Instalments in whole naira, rounded up, every loan since the repayment
  /// fee. Older loans were split to the kobo.
  final bool wholeNaira;

  /// The server's own figures, when the loan came from it.
  final LoanFigures? figures;

  /// The loan and its interest, before the transaction fees.
  double get loanAndInterest {
    final f = figures;
    if (f != null) return f.loanAndInterest;
    final total = principal * (1 + flatRate);
    return wholeNaira ? Finance.ceilNaira(total) : total;
  }

  List<InstalmentPart> get _plan => Finance.instalmentPlan(
    loanAndInterest,
    installmentCount,
    repaymentFeeRate,
    wholeNaira: wholeNaira,
  );

  double get totalInterest => figures?.totalInterest ?? loanAndInterest - principal;

  /// What the transaction fees on all the instalments add up to.
  double get totalRepaymentFees =>
      figures?.totalRepaymentFees ?? _plan.fold(0.0, (sum, p) => sum + p.fee);

  /// Everything repaid: the loan, the interest and every transaction fee.
  double get totalRepayable =>
      figures?.totalRepayable ?? loanAndInterest + totalRepaymentFees;

  /// One instalment, fee included. The last can be a little smaller.
  double get installmentAmount {
    final f = figures;
    if (f != null) return f.installmentAmount;
    final plan = _plan;
    return plan.isEmpty ? 0 : plan.first.total;
  }

  /// The share of the loan and interest in one instalment, and the fee on it.
  double get installmentBase {
    final f = figures;
    if (f != null) return f.installmentBase;
    final plan = _plan;
    return plan.isEmpty ? 0 : plan.first.base;
  }

  double get installmentFee {
    final f = figures;
    if (f != null) return f.installmentFee;
    final plan = _plan;
    return plan.isEmpty ? 0 : plan.first.fee;
  }

  /// What reached the wallet: the loan less the management fee (and, on an
  /// older loan, the flat transaction fee).
  double get netDisbursed =>
      figures?.netDisbursed ?? principal - processingFee - transactionFee;

  double get outstanding {
    final f = figures;
    if (f != null) return f.outstanding;
    final left = totalRepayable - amountRepaid;
    return left < 0.01 ? 0 : left;
  }

  /// Late charges added so far, and what another 24 hours adds now.
  double get lateCharges => figures?.lateCharges ?? 0;
  double get lateChargePerDay => figures?.lateChargePerDay ?? 0;

  /// What clears the loan today. Paying early earns no discount: it costs
  /// exactly what is still owed.
  double get settlementAmount => figures?.settlementAmount ?? outstanding;

  double get repaymentProgress =>
      figures?.repaymentProgress ??
      (totalRepayable <= 0 ? 0 : (amountRepaid / totalRepayable).clamp(0.0, 1.0));

  bool get isOpen => status == LoanStatus.active || status == LoanStatus.overdue;

  /// The repayment schedule, the server's when it sent one, otherwise
  /// derived from what has actually been repaid so far: oldest first,
  /// covered → paid, partly → part paid, past its date and not covered →
  /// overdue.
  List<Installment> get schedule {
    final f = figures;
    if (f != null && f.schedule.isNotEmpty) return f.schedule;

    var covered = amountRepaid;
    final now = DateTime.now();
    final plan = _plan;

    return List.generate(plan.length, (i) {
      final each = plan[i].total;
      final due = frequency.due(disbursedAt, i + 1);
      final paidHere = covered >= each ? each : (covered > 0 ? covered : 0.0);
      covered -= paidHere;

      final settled = paidHere >= each - 0.01;
      return Installment(
        number: i + 1,
        dueDate: due,
        amount: each,
        amountPaid: paidHere,
        fee: plan[i].fee,
        status: settled
            ? InstallmentStatus.paid
            : (isOverdue(due, now)
                  ? InstallmentStatus.overdue
                  : (paidHere > 0
                        ? InstallmentStatus.partial
                        : InstallmentStatus.upcoming)),
      );
    });
  }

  /// The next instalment the user owes, or null once the loan is settled.
  Installment? get nextInstallment {
    for (final i in schedule) {
      if (i.status != InstallmentStatus.paid) return i;
    }
    return null;
  }

  int get installmentsPaid =>
      schedule.where((i) => i.status == InstallmentStatus.paid).length;

  /// "6 months, repaid monthly" or "26 weeks, repaid weekly".
  String get termPhrase =>
      '${frequency.length(tenureMonths, count: installmentCount)}, '
      'repaid ${frequency.adjective}';

  Loan copyWith({double? amountRepaid, LoanStatus? status}) => Loan(
    id: id,
    principal: principal,
    tenureMonths: tenureMonths,
    flatRate: flatRate,
    processingFee: processingFee,
    purpose: purpose,
    disbursedAt: disbursedAt,
    dueDate: dueDate,
    amountRepaid: amountRepaid ?? this.amountRepaid,
    status: status ?? this.status,
    frequency: frequency,
    installmentCount: installmentCount,
    repaymentFeeRate: repaymentFeeRate,
    transactionFee: transactionFee,
    wholeNaira: wholeNaira,
    // The server's figures describe the loan as it was sent. A change made
    // here, only ever on a device with no server, is worked out afresh.
    figures: amountRepaid == null && status == null ? figures : null,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'principal': principal,
    'tenureMonths': tenureMonths,
    'flatRate': flatRate,
    'processingFee': processingFee,
    'purpose': purpose,
    'disbursedAt': disbursedAt.toIso8601String(),
    'dueDate': dueDate.toIso8601String(),
    'amountRepaid': amountRepaid,
    'status': status.index,
    'frequency': frequency.wire,
    'installmentCount': installmentCount,
    'repaymentFeeRate': repaymentFeeRate,
    'transactionFee': transactionFee,
    'wholeNaira': wholeNaira,
    if (figures != null) 'figures': figures!.toJson(),
  };

  factory Loan.fromJson(Map<String, dynamic> j) => Loan(
    id: j['id'] as String,
    principal: (j['principal'] as num).toDouble(),
    tenureMonths: j['tenureMonths'] as int,
    flatRate: (j['flatRate'] ?? j['monthlyRate'] as num).toDouble(),
    processingFee: (j['processingFee'] as num).toDouble(),
    purpose: j['purpose'] as String,
    disbursedAt: DateTime.parse(j['disbursedAt'] as String),
    dueDate: DateTime.parse(j['dueDate'] as String),
    amountRepaid: (j['amountRepaid'] as num).toDouble(),
    status: LoanStatus.values[j['status'] as int],
    // Loans cached before weekly repayment and the transaction fee read as
    // what they were: monthly, with no fee, split to the kobo.
    frequency: RepaymentFrequency.fromWire(j['frequency']),
    installmentCount: j['installmentCount'] as int?,
    repaymentFeeRate: (j['repaymentFeeRate'] as num?)?.toDouble() ?? 0,
    transactionFee: (j['transactionFee'] as num?)?.toDouble() ?? 0,
    wholeNaira: j['wholeNaira'] as bool? ?? false,
    figures: LoanFigures.fromJson(j['figures']),
  );
}

enum InstallmentStatus { paid, partial, upcoming, overdue }

extension InstallmentStatusX on InstallmentStatus {
  String get label => switch (this) {
    InstallmentStatus.paid => 'Paid',
    InstallmentStatus.partial => 'Part paid',
    InstallmentStatus.upcoming => 'Upcoming',
    InstallmentStatus.overdue => 'Overdue',
  };
}

/// One row of a loan's repayment schedule.
class Installment {
  const Installment({
    required this.number,
    required this.dueDate,
    required this.amount,
    required this.amountPaid,
    required this.status,
    this.fee = 0,
  });

  final int number;
  final DateTime dueDate;

  /// The whole instalment, transaction fee included.
  final double amount;
  final double amountPaid;
  final InstallmentStatus status;

  /// The transaction fee within [amount].
  final double fee;

  /// The share of the loan and interest, before the transaction fee.
  double get base => amount - fee;

  double get outstanding {
    final left = amount - amountPaid;
    return left < 0.01 ? 0 : left;
  }

  int get daysUntilDue => dueDate.difference(DateTime.now()).inDays;

  Map<String, dynamic> toJson() => {
    'number': number,
    'dueDate': dueDate.toIso8601String(),
    'amount': amount,
    'amountPaid': amountPaid,
    'status': status.index,
    'fee': fee,
  };

  factory Installment.fromJson(Map<String, dynamic> j) => Installment(
    number: j['number'] as int? ?? 0,
    dueDate: DateTime.tryParse(j['dueDate'] as String? ?? '') ?? DateTime.now(),
    amount: (j['amount'] as num?)?.toDouble() ?? 0,
    amountPaid: (j['amountPaid'] as num?)?.toDouble() ?? 0,
    status: InstallmentStatus.values[(j['status'] as int? ?? 2)
        .clamp(0, InstallmentStatus.values.length - 1)],
    fee: (j['fee'] as num?)?.toDouble() ?? 0,
  );
}

// ── Transactions ──────────────────────────────────────────────────────────

enum TxKind {
  deposit,
  withdrawal,
  loanDisbursement,
  loanRepayment,
  fee,
}

extension TxKindX on TxKind {
  String get label => switch (this) {
    TxKind.deposit => 'Wallet funding',
    TxKind.withdrawal => 'Withdrawal',
    TxKind.loanDisbursement => 'Loan disbursed',
    TxKind.loanRepayment => 'Loan repayment',
    TxKind.fee => 'Service fee',
  };

  bool get isCredit => switch (this) {
    TxKind.deposit ||
    TxKind.loanDisbursement => true,
    _ => false,
  };
}

/// Where a transaction stands. Most settle instantly; withdrawals wait for
/// an admin, and a declined one is reversed.
enum TxStatus { pending, successful, reversed }

extension TxStatusX on TxStatus {
  String get label => switch (this) {
    TxStatus.pending => 'Awaiting approval',
    TxStatus.successful => 'Successful',
    TxStatus.reversed => 'Reversed',
  };
}

class Transaction {
  Transaction({
    required this.id,
    required this.kind,
    required this.amount,
    required this.description,
    required this.date,
    required this.balanceAfter,
    this.reference = '',
    this.counterparty = '',
    this.status = TxStatus.successful,
  });

  final String id;
  final TxKind kind;
  final double amount;
  final String description;
  final DateTime date;
  final double balanceAfter;
  final String reference;
  final String counterparty;
  final TxStatus status;

  bool get isCredit => kind.isCredit;
  bool get isPending => status == TxStatus.pending;

  Transaction copyWith({TxStatus? status, String? description}) => Transaction(
    id: id,
    kind: kind,
    amount: amount,
    description: description ?? this.description,
    date: date,
    balanceAfter: balanceAfter,
    reference: reference,
    counterparty: counterparty,
    status: status ?? this.status,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'kind': kind.name,
    'amount': amount,
    'description': description,
    'date': date.toIso8601String(),
    'balanceAfter': balanceAfter,
    'reference': reference,
    'counterparty': counterparty,
    'status': status.index,
  };

  factory Transaction.fromJson(Map<String, dynamic> j) => Transaction(
    id: j['id'] as String,
    kind: _cachedTxKind(j['kind']),
    amount: (j['amount'] as num).toDouble(),
    description: j['description'] as String,
    date: DateTime.parse(j['date'] as String),
    balanceAfter: (j['balanceAfter'] as num).toDouble(),
    reference: j['reference'] as String? ?? '',
    counterparty: j['counterparty'] as String? ?? '',
    status: TxStatus.values[j['status'] as int? ?? 1],
  );
}

/// Reads a cached kind. Cached by name now; older builds cached the position
/// in a longer list, which is translated here.
TxKind _cachedTxKind(Object? v) {
  if (v is String) {
    return TxKind.values.firstWhere((k) => k.name == v, orElse: () => TxKind.fee);
  }
  const older = {0: TxKind.deposit, 1: TxKind.withdrawal, 5: TxKind.loanDisbursement, 6: TxKind.loanRepayment, 7: TxKind.fee};
  return older[v] ?? TxKind.fee;
}

/// The filter set shared by the customer wallet and the admin customer
/// record, so both screens slice history the same way.
enum TxFilter { all, deposits, withdrawals, loans, fees }

extension TxFilterX on TxFilter {
  String get label => switch (this) {
    TxFilter.all => 'All',
    TxFilter.deposits => 'Deposits',
    TxFilter.withdrawals => 'Withdrawals',
    TxFilter.loans => 'Loans',
    TxFilter.fees => 'Fees',
  };

  bool matches(Transaction tx) => switch (this) {
    TxFilter.all => true,
    TxFilter.deposits => tx.kind == TxKind.deposit,
    TxFilter.withdrawals => tx.kind == TxKind.withdrawal,
    TxFilter.loans =>
      tx.kind == TxKind.loanDisbursement || tx.kind == TxKind.loanRepayment,
    TxFilter.fees => tx.kind == TxKind.fee,
  };
}

// ── Finance engine ────────────────────────────────────────────────────────

/// Every money rule in one place, so the UI never invents its own maths.
abstract final class Finance {
  /// Flat interest on the amount borrowed, at the rate published for a
  /// tenure of [months], rounded up to the naira as loans are now priced.
  static double loanInterest(double principal, int months, [LendingTerms? terms]) =>
      loanTotal(principal, months, terms) - principal;

  /// The loan and its interest, before the transaction fees, whole naira,
  /// rounded up.
  static double loanTotal(double principal, int months, [LendingTerms? terms]) =>
      principal <= 0
      ? 0
      : ceilNaira(principal * (1 + (terms ?? settings.lending).rateFor(months)));

  /// The management fee on a loan of [principal]: flat up to and including
  /// the threshold, ₦5,000 to ₦250,000 at the shipped setting, and a
  /// percentage of the whole principal, not of the excess, above it. The
  /// rules meet exactly at the threshold, so the fee curve is continuous.
  /// Always taken out of the disbursement.
  static double processingFee(double principal, [LendingTerms? terms]) =>
      (terms ?? settings.lending).processingFeeFor(principal);

  /// What actually reaches the wallet once the fee is taken off. Nothing else
  /// comes off: the transaction fee is paid with each repayment.
  static double netDisbursed(double principal, [LendingTerms? terms]) =>
      (terms ?? settings.lending).netDisbursedFor(principal);

  /// Human-readable description of how this loan's fee was worked out.
  static String processingFeeBasis(double principal, [LendingTerms? terms]) =>
      (terms ?? settings.lending).feeBasisFor(principal);

  /// Rounds up to the whole naira, ignoring floating-point dust, 10,417.000000001
  /// is 10,417, not 10,418.
  static double ceilNaira(double v) =>
      ((v * 1e6).roundToDouble() / 1e6).ceilToDouble();

  /// Splits the loan and interest into [count] instalments and puts the
  /// transaction fee on each.
  ///
  /// In whole naira, as loans are now priced: each share is the total divided
  /// equally and rounded **up** to the naira, the last takes whatever is left
  /// so the shares sum to the total exactly, and the fee on each is [feeRate]
  /// of its share, also rounded up. ₦125,000 over 12 weeks at 2% is ₦10,417 +
  /// ₦209 a week, the last ₦10,413 + ₦209. Loans priced before that were
  /// split to the kobo with no fee, and are split here exactly as they were.
  /// Mirrors `Finance.instalmentPlan` on the server.
  static List<InstalmentPart> instalmentPlan(
    double loanTotal,
    int count,
    double feeRate, {
    bool wholeNaira = true,
  }) {
    if (count <= 0) return const [];
    double round2(double v) => (v * 100).roundToDouble() / 100;
    var each = wholeNaira ? ceilNaira(loanTotal / count) : round2(loanTotal / count);
    var last = round2(loanTotal - each * (count - 1));
    if (wholeNaira && last <= 0) {
      // Only a tiny loan over very many weeks: rounding every share up would
      // leave nothing for the last, so round them down instead.
      each = (loanTotal / count).floorToDouble();
      last = round2(loanTotal - each * (count - 1));
    }
    return List.generate(count, (i) {
      final base = i == count - 1 ? last : each;
      final fee = wholeNaira ? ceilNaira(base * feeRate) : round2(base * feeRate);
      return InstalmentPart(base, fee);
    });
  }

  /// Everything a borrower should see before they ask for a loan, priced on
  /// [terms], theirs, which for a member of a loan group are the group's.
  ///
  /// A preview. The server prices the application again and its answer is
  /// the one charged; this mirrors its arithmetic so the two agree.
  static LoanPreview loanPreview(
    double principal,
    int months, {
    RepaymentFrequency frequency = RepaymentFrequency.monthly,
    LendingTerms? terms,
    DateTime? start,
    double? flatRate,
    double? managementFee,
    double? repaymentFeeRate,
  }) {
    // [flatRate], [managementFee] and [repaymentFeeRate] are prices an admin
    // set on this one loan, in place of what [terms] would charge.
    final t = terms ?? settings.lending;
    final rate = flatRate ?? t.rateFor(months);
    final loanTotal =
        principal <= 0 ? 0.0 : ceilNaira(principal * (1 + rate));
    final feeRate = repaymentFeeRate ?? t.repaymentFeeRate;
    final count = frequency.installments(months, start);
    final plan = instalmentPlan(loanTotal, count, feeRate);
    final fees = plan.fold(0.0, (sum, p) => sum + p.fee);
    final first = plan.isEmpty ? const InstalmentPart(0, 0) : plan.first;
    final fee = managementFee ??
        (principal > 0 ? t.processingFeeFor(principal) : 0.0);
    return LoanPreview(
      rate: rate,
      interest: (loanTotal - principal).clamp(0, double.infinity).toDouble(),
      loanTotal: loanTotal,
      fees: fees,
      total: loanTotal + fees,
      frequency: frequency,
      count: count,
      each: first.total,
      base: first.base,
      instalmentFee: first.fee,
      feeRate: feeRate,
      fee: fee,
      net: principal - fee,
    );
  }

  /// Whole months elapsed between two dates.
  static int monthsBetween(DateTime from, DateTime to) {
    final months = (to.year - from.year) * 12 + (to.month - from.month);
    return to.day < from.day ? months - 1 : months;
  }

  /// Adds [months] calendar months, clamping the day to the target month's end.
  static DateTime addMonths(DateTime from, int months) {
    final totalMonths = from.month - 1 + months;
    final year = from.year + totalMonths ~/ 12;
    final month = totalMonths % 12 + 1;
    final lastDay = DateTime(year, month + 1, 0).day;
    return DateTime(
      year,
      month,
      from.day > lastDay ? lastDay : from.day,
      from.hour,
      from.minute,
    );
  }
}

/// One instalment: its share of the loan and interest, and the transaction
/// fee on that share.
class InstalmentPart {
  const InstalmentPart(this.base, this.fee);
  final double base;
  final double fee;
  double get total => base + fee;
}

/// What a loan will cost, worked out before anyone asks for it.
class LoanPreview {
  const LoanPreview({
    required this.rate,
    required this.interest,
    required this.loanTotal,
    required this.fees,
    required this.total,
    required this.frequency,
    required this.count,
    required this.each,
    required this.base,
    required this.instalmentFee,
    required this.feeRate,
    required this.fee,
    required this.net,
  });

  /// The flat rate for the tenure.
  final double rate;

  /// Flat interest, whole naira, rounded up.
  final double interest;

  /// The loan and its interest, before the transaction fees.
  final double loanTotal;

  /// The transaction fee on every instalment, added up.
  final double fees;

  /// Everything repaid: the loan, the interest and every transaction fee.
  final double total;
  final RepaymentFrequency frequency;

  /// How many instalments.
  final int count;

  /// One instalment, fee included, and its two parts. The last can be a
  /// little smaller.
  final double each;
  final double base;
  final double instalmentFee;

  /// The transaction fee rate on each repayment: 0.02 for 2%.
  final double feeRate;

  /// The management fee, the only thing taken off the payout.
  final double fee;

  /// What reaches the wallet.
  final double net;
}
