import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../core/constants/app_config.dart';
import '../core/theme/app_colors.dart';
import '../data/legal/legal_documents.dart';
import '../data/models/admin.dart';
import '../data/models/app_review.dart';
import '../data/models/app_notification.dart';
import '../data/models/deposit.dart';
import '../data/models/lending_admin.dart';
import '../data/models/loan_application.dart';
import '../data/models/models.dart';
import '../data/models/paystack.dart';
import '../data/models/support.dart';
import '../data/models/thrift.dart';
import '../data/models/withdrawal.dart';
import '../data/services/push_service.dart';
import '../data/services/security_service.dart';
import '../data/api/admin_api.dart';
import '../data/api/api_client.dart';
import '../data/api/api_exception.dart';
import '../data/api/kudi9ja_api.dart';
import '../data/api/mappers.dart';
import '../data/services/storage_service.dart';
import '../data/models/platform_settings.dart';

const _uuid = Uuid();
final _random = Random.secure();

/// One agreement the server says this customer has not yet accepted.
class AgreementNotice {
  const AgreementNotice({
    required this.id,
    required this.title,
    required this.version,
    required this.changeSummary,
  });

  /// 'terms', 'privacy' or 'lending' — the same id the shipped copies use.
  final String id;
  final String title;
  final String version;
  final String changeSummary;

  static AgreementNotice fromApi(Map<String, dynamic> j) => AgreementNotice(
        id: (j['id'] as String? ?? '').toLowerCase(),
        title: j['title'] as String? ?? 'Agreement',
        version: j['version'] as String? ?? '',
        changeSummary: j['changeSummary'] as String? ?? '',
      );
}

enum AuthStage {
  /// First run — show onboarding.
  onboarding,

  /// No account on the device.
  signedOut,

  /// Account exists, app is locked behind the sign-in passcode.
  locked,

  /// Fully unlocked.
  unlocked,
}

/// The single controller behind the app: session, wallet, savings and loans.
///
/// It works in two modes, and the difference is one constructor argument.
///
/// **With an [api]** — how the real app runs — the server owns everything.
/// Balances, interest, loan offers and credit scores are asked for rather than
/// worked out here, and every movement of money is a request whose answer
/// replaces local state. The device keeps a copy only so a screen has something
/// to draw before the first response arrives.
///
/// **Without one**, every calculation happens on the device against
/// [StorageService]. That is what the test suite exercises and what the app did
/// before there was a server. It is kept deliberately: the arithmetic in here
/// was checked against the product rules line by line, and deleting it in
/// favour of trusting the server would throw away the only independent check
/// that the two agree.
///
/// Nothing above this class changes between the two. Screens call the same
/// methods and read the same getters either way.
class AppState extends ChangeNotifier {
  AppState(this._store, {Kudi9jaApi? api, PushService? push})
      : _api = api,
        _push = push {
    _hydrate();
  }

  final StorageService _store;

  /// The server, when there is one.
  final Kudi9jaApi? _api;

  /// Push, when the build has Firebase. Absent in tests and in any build where
  /// Firebase was never configured — which the app runs perfectly well without,
  /// because notifications are written on the server either way and appear the
  /// moment Kudi9ja is opened.
  final PushService? _push;

  /// This customer's own applications to borrow, newest first.
  List<LoanApplication> _applications = [];

  /// The queue the panel reads. Separate from [_applications] because they are
  /// different sets of rows — everybody's, against this customer's own.
  List<LoanApplication> _adminApplications = [];

  /// Whether this handset is currently reachable by push.
  bool get pushActive => _push?.isActive ?? false;

  /// The admin half of the API, built on the same client.
  ///
  /// Present whenever there is a server. Holding it does not grant anything —
  /// every call it makes is authorised again server-side, per action, so a
  /// support user calling an owner-only endpoint is refused there.
  AdminApi? get _admin =>
      _api == null ? null : (_adminApi ??= AdminApi(_api.client));
  AdminApi? _adminApi;

  /// What the server says this admin may do. Read from the panel rather than
  /// assumed from a locally stored role.
  AdminRole? _serverAdminRole;

  /// Records the server's latest word on panel access.
  ///
  /// Every path that learns it — sign-in, sign-up, the profile refresh, the
  /// panel's own "who am I" — goes through here, so the flag and the role
  /// cannot disagree, and so the answer survives the app being killed. Before
  /// this only sign-in set the flag: a cold start came up with it false and
  /// nothing ever set it true again, so the panel entrance vanished until the
  /// owner signed out and back in. The stored copy is a hint for the first
  /// frame; the server decides again on every admin request.
  void _setPanelAccess({required bool admin, required AdminRole? role}) {
    _isAdminOnServer = admin;
    _serverAdminRole = admin ? role : null;
    unawaited(_store.setPanelRole(
        admin ? (role ?? AdminRole.viewer).name : null));
  }

  /// The customer list, the queues and the team, as the server reports them.
  List<CustomerRecord> _serverCustomers = [];

  /// The book-wide totals, as the server counts them. Null until the panel has
  /// loaded once, which is what [platformMetrics] falls back on.
  PlatformBook? _book;

  /// Every loan on the platform, for the panel's lending screen. Distinct from
  /// [_loans], which is this account's own.
  List<BookLoan> _bookLoans = [];

  /// Paper loans waiting for their borrower to sign up. Money out of the door
  /// that is on nobody's account yet, so it appears in no other total here.
  List<WaitingLoan> _waitingLoans = [];

  /// Every bank a payout can go to, as the server names them.
  ///
  /// Fetched rather than bundled, because the server matches a payout account
  /// by bank *name* — so a list the app maintains separately is a list that
  /// will eventually disagree, and a customer whose bank is spelled differently
  /// here is simply refused.
  List<String> _banks = [];
  List<String> get banks => List.unmodifiable(_banks);
  bool _loadingBanks = false;

  /// Whether this app is talking to a server at all.
  bool get isOnline => _api != null;

  /// The server, for the sign-up wizard.
  ///
  /// Sign-up is the one flow that runs before there is an account, so it cannot
  /// go through the usual methods here — it drives the server's draft directly,
  /// step by step, and only becomes an account at the end.
  Kudi9jaApi? get api => _api;

  /// Set while a refresh is in flight, so a screen can show that figures are
  /// being brought up to date rather than silently showing stale ones.
  bool _syncing = false;
  bool get isSyncing => _syncing;

  /// What went wrong on the last server call, if anything. Cleared by the next
  /// successful one.
  String? _lastError;
  String? get lastError => _lastError;

  /// Whether the server currently grants this account panel access.
  ///
  /// Checked again by the server on every admin request, so this only decides
  /// whether to show the way in. It grants nothing by itself.
  bool _isAdminOnServer = false;

  AuthStage _stage = AuthStage.onboarding;
  AppUser? _user;
  double _balance = 0;
  List<SavingsPlan> _plans = [];
  List<Loan> _loans = [];
  List<Transaction> _txns = [];
  List<ThriftCircle> _circles = [];
  List<AppNotification> _notifications = [];
  bool _hideBalance = false;
  AppThemeMode _themeMode = AppThemeMode.dark;
  bool _autoDebit = false;
  List<AdminUser> _admins = [];
  List<AuditEntry> _audit = [];

  /// Agreements published since this customer last accepted, as the server
  /// reports them. The app asks on the next open; it never blocks.
  List<AgreementNotice> _outstandingAgreements = [];

  /// What customers say about the app: the headline, the latest few, and
  /// this customer's own. Read on its own after the main refresh, never
  /// inside it — a reviews endpoint having a bad minute must not cost the
  /// customer their balance.
  ReviewSummary _reviewSummary = ReviewSummary.empty;
  List<AppReview> _reviews = [];
  AppReview? _myReview;
  ReviewSummary get reviewSummary => _reviewSummary;
  List<AppReview> get reviews => List.unmodifiable(_reviews);
  AppReview? get myReview => _myReview;
  List<AgreementNotice> get outstandingAgreements =>
      List.unmodifiable(_outstandingAgreements);
  List<WithdrawalRequest> _withdrawals = [];
  List<DepositClaim> _deposits = [];
  int _failedAttempts = 0;

  // ── Getters ─────────────────────────────────────────────────────────────
  AuthStage get stage => _stage;
  AppUser? get user => _user;
  double get balance => _balance;
  bool get hideBalance => _hideBalance;
  int get failedAttempts => _failedAttempts;
  int get attemptsLeft => settings.maxPasscodeAttempts - _failedAttempts;
  bool get hasAccount => _user != null;

  /// The headers a receipt image has to be fetched with.
  ///
  /// The signed URL proves the link was minted for that receipt and has not
  /// expired. The bearer proves the person opening it still holds the panel —
  /// the server checks both, deliberately, so a link that leaks is not a key to
  /// somebody's bank details. An Image.network without these is a 401.
  Map<String, String> get receiptHeaders {
    final token = _api?.client.tokens.accessToken;
    return token == null ? const {} : {'Authorization': 'Bearer $token'};
  }
  bool get biometricsEnabled => _user?.biometricsEnabled ?? false;

  List<LoanApplication> get loanApplications =>
      List.unmodifiable(_applications);

  /// The one waiting on a decision, if there is one. At most one can be open.
  LoanApplication? get pendingLoanApplication {
    for (final a in _applications) {
      if (a.isPending) return a;
    }
    return null;
  }

  /// Applications whose terms the team changed, waiting for this customer to
  /// agree or turn them down. At most one in practice, since only one can be
  /// open.
  List<LoanApplication> get offeredLoanApplications =>
      _applications.where((a) => a.isOffered).toList();

  /// The most recent refusal, so the borrow screen can lead with what to fix.
  LoanApplication? get lastDeclinedApplication {
    for (final a in _applications) {
      if (a.wasDeclined) return a;
    }
    return null;
  }

  List<LoanApplication> get adminLoanApplications =>
      List.unmodifiable(_adminApplications);

  int get pendingLoanApplicationCount =>
      _adminApplications.where((a) => a.isPending).length;

  List<SavingsPlan> get plans =>
      List.unmodifiable(_plans..sort((a, b) => b.startDate.compareTo(a.startDate)));

  List<SavingsPlan> get activePlans =>
      _plans.where((p) => p.isOpen).toList()
        ..sort((a, b) => a.maturityDate.compareTo(b.maturityDate));

  List<Loan> get loans =>
      List.unmodifiable(_loans..sort((a, b) => b.disbursedAt.compareTo(a.disbursedAt)));

  List<Loan> get activeLoans => _loans.where((l) => l.isOpen).toList();

  List<Transaction> get transactions =>
      List.unmodifiable(_txns..sort((a, b) => b.date.compareTo(a.date)));

  bool get autoDebit => _autoDebit;

  List<ThriftCircle> get circles => List.unmodifiable(_circles);

  List<ThriftCircle> get activeCircles =>
      _circles.where((c) => !c.isComplete).toList();

  List<AppNotification> get notifications =>
      List.unmodifiable(_notifications..sort((a, b) => b.date.compareTo(a.date)));

  int get unreadCount => _notifications.where((n) => !n.read).length;

  /// Plans with an auto-save rule currently switched on.
  List<SavingsPlan> get autoSavePlans =>
      _plans.where((p) => p.autoEnabled && p.isOpen).toList();

  /// Total committed to thrift circles that have not finished.
  double get thriftCommitted => activeCircles.fold(
    0.0,
    (sum, c) => sum + c.contribution * c.roundsPaid.length,
  );

  /// The instalment falling due soonest across every open loan.
  ({Loan loan, Installment installment})? get nextRepayment {
    ({Loan loan, Installment installment})? best;
    for (final l in activeLoans) {
      final next = l.nextInstallment;
      if (next == null) continue;
      if (best == null || next.dueDate.isBefore(best.installment.dueDate)) {
        best = (loan: l, installment: next);
      }
    }
    return best;
  }

  /// Instalments due within the next week, across all loans.
  List<({Loan loan, Installment installment})> get upcomingRepayments {
    final out = <({Loan loan, Installment installment})>[];
    for (final l in activeLoans) {
      for (final i in l.schedule) {
        if (i.status == InstallmentStatus.paid) continue;
        if (i.daysUntilDue <= 7) out.add((loan: l, installment: i));
      }
    }
    out.sort((a, b) => a.installment.dueDate.compareTo(b.installment.dueDate));
    return out;
  }

  /// Total principal currently locked away in savings.
  double get totalSaved =>
      activePlans.fold(0.0, (sum, p) => sum + p.principal);

  /// Every naira of 17% interest this user has been paid, ever.
  double get totalInterestEarned =>
      _plans.fold(0.0, (sum, p) => sum + p.interestPaid);

  double get totalOwed => activeLoans.fold(0.0, (sum, l) => sum + l.outstanding);

  /// Wallet + locked savings — the headline net worth figure.
  double get netWorth => _balance + totalSaved;

  // ── Hydration ───────────────────────────────────────────────────────────
  void _hydrate() {
    _user = _store.user;
    _balance = _store.balance;
    _plans = _store.plans;
    _loans = _store.loans;
    _txns = _store.transactions;
    _circles = _store.circles;
    _notifications = _store.notifications;
    _hideBalance = _store.hideBalance;
    // Kudi9ja is gold on black. Light mode is a deliberate choice, not
    // something a phone's setting turns on for a customer who never asked.
    final saved = _store.themeMode;
    _themeMode = saved == null
        ? AppThemeMode.dark
        : AppThemeMode.values[saved.clamp(0, AppThemeMode.values.length - 1)];
    _autoDebit = _store.autoDebit;
    // The server's last word on the panel, so the entrance is drawn on the
    // first frame rather than after the first round trip. Corrected by the
    // profile refresh that follows, and by every admin request after that.
    final panelRole = _store.panelRole;
    _isAdminOnServer = panelRole != null;
    _serverAdminRole = adminRoleFromApi(panelRole);
    _admins = _store.admins;
    _audit = _store.audit;
    _withdrawals = _store.withdrawals;
    _deposits = _store.deposits;
    applySettings(_store.platformSettings);

    if (!_store.hasSeenOnboarding) {
      _stage = AuthStage.onboarding;
    } else if (_user == null) {
      _stage = AuthStage.signedOut;
    } else {
      _stage = AuthStage.locked;
    }
    _refreshMaturity();

    // Online, whether there is a session is the keystore's answer, not the
    // cached user's. A cached profile with no token is a signed-out account
    // that would otherwise sit at the passcode screen refusing every code.
    if (_api != null) unawaited(_restoreSession());
  }

  /// Decides, on a cold start, whether the stored session is still usable.
  Future<void> _restoreSession() async {
    final api = _api;
    if (api == null) return;

    await api.client.tokens.load();
    if (!api.client.hasSession) {
      if (_stage != AuthStage.onboarding) _stage = AuthStage.signedOut;
      notifyListeners();
      return;
    }
    if (_stage == AuthStage.signedOut) {
      _stage = AuthStage.locked;
      notifyListeners();
    }
  }

  /// Flips plans past their maturity date so the UI is always truthful.
  void _refreshMaturity() {
    var changed = false;
    for (var i = 0; i < _plans.length; i++) {
      final p = _plans[i];
      if (p.status == SavingsStatus.active && p.isMature) {
        // A matured target plan stops contributing; its bonus is credited
        // when the customer withdraws.
        _plans[i] = p.copyWith(
          status: SavingsStatus.matured,
          autoEnabled: false,
        );
        changed = true;
      }
    }
    for (var i = 0; i < _loans.length; i++) {
      final l = _loans[i];
      if (l.status == LoanStatus.active &&
          DateTime.now().isAfter(l.dueDate) &&
          l.outstanding > 0) {
        _loans[i] = l.copyWith(status: LoanStatus.overdue);
        changed = true;
      }
    }
    if (changed) {
      _store.savePlans(_plans);
      _store.saveLoans(_loans);
    }
  }

  // ── Onboarding & session ────────────────────────────────────────────────
  Future<void> completeOnboarding() async {
    await _store.setSeenOnboarding();
    _stage = hasAccount ? AuthStage.locked : AuthStage.signedOut;
    notifyListeners();
  }

  /// Which palette the customer has chosen.
  AppThemeMode get themeMode => _themeMode;

  Future<void> setThemeMode(AppThemeMode mode) async {
    _themeMode = mode;
    // Kept on the device as well as the account, so the app opens in the right
    // palette before the first response arrives rather than flashing the wrong
    // one.
    await _store.setThemeMode(mode.index);
    notifyListeners();
    if (_api != null) {
      try {
        await _api.updateProfile(themeMode: mode);
      } on ApiException {
        // A preference that did not reach the server is not worth interrupting
        // anybody for. It is already applied here and will be sent again with
        // the next profile change.
      }
    }
  }

  Future<void> toggleHideBalance() async {
    _hideBalance = !_hideBalance;
    await _store.setHideBalance(_hideBalance);
    notifyListeners();
    if (_api != null) {
      try {
        await _api.updateProfile(hideBalance: _hideBalance);
      } on ApiException {
        // See setThemeMode: a preference, not a transaction.
      }
    }
  }

  /// Persists a brand-new account at the end of the signup journey.
  Future<void> createAccount({
    required AppUser user,
    required String password,
    required String signInPasscode,
    required String transactionPin,
  }) async {
    _user = user;
    await _store.saveUser(user);
    await _store.savePassword(SecurityService.hash(password));
    await _store.saveSignInPasscode(SecurityService.hash(signInPasscode));
    await _store.saveTxnPin(SecurityService.hash(transactionPin));
    await _store.setSignedIn(true);

    // A new account starts empty. Money only ever enters a wallet through a
    // confirmed bank transfer.
    _balance = 0;
    _plans = [];
    _loans = [];
    _txns = [];

    await _grantBootstrapOwnerIfConfigured(user);

    _failedAttempts = 0;
    _stage = AuthStage.unlocked;
    notifyListeners();
  }

  /// Turns a completed server draft into an account, and signs the customer in.
  ///
  /// Nothing about the account is decided here. The server has been validating
  /// each step as it arrived, so this only asks it to finish, and takes the
  /// session and profile it hands back.
  ///
  /// The customer lands **unlocked** rather than locked. They have just typed
  /// their passcode twice while setting it; asking for it a third time, ten
  /// seconds later, reads as the app not having noticed.
  ///
  /// The signature goes with it: no account opens without one, and the server
  /// keeps it beside the versions accepted as the record of the agreement.
  Future<void> completeSignupFromDraft(
    Kudi9jaApi api,
    String draftId, {
    required Map<String, String> acceptedVersions,
    required String signatureImage,
    required String typedName,
  }) async {
    final session = await api.completeSignup(
      draftId,
      acceptedVersions: acceptedVersions,
      signatureImage: signatureImage,
      typedName: typedName,
    );

    _user = session.user;
    _setPanelAccess(admin: session.isAdmin, role: session.adminRole);
    await _store.saveUser(session.user);
    await _store.setSignedIn(true);

    // A new account starts empty. Money only ever enters a wallet through a
    // confirmed bank transfer.
    _balance = 0;
    _plans = [];
    _loans = [];
    _txns = [];
    _circles = [];
    _notifications = [];

    _failedAttempts = 0;
    _lastError = null;
    _stage = AuthStage.unlocked;
    notifyListeners();

    unawaited(refreshFromServer());
    unawaited(_push?.start());
  }

  /// Why the last sign-in was refused, when the server said. Lets the sign-in
  /// screen tell a wrong password from an account the team opened that its
  /// customer has not activated yet — which is answered by signing up, not by
  /// trying another password.
  ApiErrorCode? _lastSignInRefusal;
  ApiErrorCode? get lastSignInRefusal => _lastSignInRefusal;

  /// Email + password sign-in used when returning from a signed-out state.
  ///
  /// Online this is the server's decision, and it is the only one that counts:
  /// the device has no password to check against once there is a server, and
  /// checking a local copy would let a stolen phone in with a password the
  /// account no longer has.
  Future<bool> signInWithPassword(String email, String password) async {
    _lastSignInRefusal = null;
    final api = _api;
    if (api != null) {
      try {
        final session = await api.signIn(email: email.trim(), password: password);
        _user = session.user;
        _setPanelAccess(admin: session.isAdmin, role: session.adminRole);
        await _store.saveUser(session.user);
        await _store.setSignedIn(true);
        _lastError = null;
        _failedAttempts = 0;
        // Straight to locked, not unlocked: signing in proves the password,
        // and the passcode is a second gate rather than a formality.
        _stage = AuthStage.locked;
        notifyListeners();
        unawaited(refreshFromServer());
        // Registered against the account that just signed in, so a customer on
        // two handsets is reachable on both.
        unawaited(_push?.start());
        return true;
      } on ApiException catch (e) {
        _lastError = e.message;
        _lastSignInRefusal = e.code;
        notifyListeners();
        return false;
      }
    }

    final u = _user;
    if (u == null) return false;
    final emailOk = u.email.toLowerCase() == email.trim().toLowerCase();
    if (emailOk && SecurityService.verify(password, _store.passwordHash)) {
      _store.setSignedIn(true);
      _stage = AuthStage.locked;
      notifyListeners();
      return true;
    }
    return false;
  }

  /// The passcode gate shown every time the app is reopened.
  ///
  /// Online the passcode goes to the server, which counts the failures. A
  /// counter kept on the phone is reset by reinstalling the app, which makes
  /// it no counter at all.
  Future<bool> unlock(String passcode) async {
    final api = _api;
    if (api != null) {
      try {
        await api.verifyPasscode(passcode);
        _failedAttempts = 0;
        _lastError = null;
        _stage = AuthStage.unlocked;
        notifyListeners();
        unawaited(refreshFromServer());
        return true;
      } on ApiException catch (e) {
        _lastError = e.message;
        // The server tells us how many tries are left; it is the authority on
        // the count, so its answer replaces ours rather than adding to it.
        final left = e.details['attemptsLeft'];
        if (left is num) {
          _failedAttempts = (settings.maxPasscodeAttempts - left.toInt())
              .clamp(0, settings.maxPasscodeAttempts);
        } else {
          _failedAttempts++;
        }
        if (e.code == ApiErrorCode.accountLocked ||
            _failedAttempts >= settings.maxPasscodeAttempts) {
          await signOut();
          return false;
        }
        notifyListeners();
        return false;
      }
    }

    return _unlockLocally(passcode);
  }

  bool _unlockLocally(String passcode) {
    if (SecurityService.verify(passcode, _store.signInPasscodeHash)) {
      _failedAttempts = 0;
      _stage = AuthStage.unlocked;
      _refreshMaturity();
      notifyListeners();
      // Catch the schedule up on anything that fell due while the app was shut.
      unawaited(runDueAutoSaves());
      return true;
    }
    _failedAttempts++;
    if (_failedAttempts >= settings.maxPasscodeAttempts) {
      _stage = AuthStage.signedOut;
      _store.setSignedIn(false);
      _failedAttempts = 0;
    }
    notifyListeners();
    return false;
  }

  void unlockViaBiometrics() {
    _failedAttempts = 0;
    _stage = AuthStage.unlocked;
    _refreshMaturity();
    notifyListeners();
  }

  // ── Talking to the server ───────────────────────────────────────────────

  /// Pulls everything the customer's screens need, in one pass.
  ///
  /// One dashboard call rather than six, because six would each pay their own
  /// round trip and arrive at different moments — the balance would settle
  /// before the savings total and the screen would visibly rearrange itself
  /// under the customer's thumb. The lists that are not in the dashboard are
  /// fetched alongside it rather than after it.
  ///
  /// **Never throws.** A refresh that fails leaves the last known figures on
  /// screen and records why in [lastError]. Losing the whole dashboard because
  /// one list timed out would be worse than showing figures a minute old.
  Future<void> refreshFromServer() async {
    final api = _api;
    if (api == null || _stage == AuthStage.signedOut) return;

    _syncing = true;
    notifyListeners();

    try {
      final results = await Future.wait([
        api.dashboard(),
        api.transactions(size: 100),
        api.plans(),
        api.loans(),
        api.circles(),
        api.notifications(size: 100),
        // Pulled with everything else so the borrow screen can lead with what
        // happened to the last one. A refusal the customer has to go looking
        // for is a refusal they will read as silence.
        api.loanApplications(),
        // The profile is not part of the dashboard payload, and it is the
        // only place the server says whether this account holds the panel.
        // Without it a killed-and-reopened app never learned it was an admin.
        api.profile(),
        // Anything the company has changed the terms of since this customer
        // agreed to them. Fetched here so the ask lands on the next open.
        api.outstandingAgreements(),
      ]);

      _applyDashboard(results[0] as Map<String, dynamic>);
      _txns = (results[1] as Page<Transaction>).items;
      _plans = results[2] as List<SavingsPlan>;
      _loans = results[3] as List<Loan>;
      _circles = results[4] as List<ThriftCircle>;
      _notifications = (results[5] as Page<AppNotification>).items;
      _applications = results[6] as List<LoanApplication>;
      _applyProfile(results[7] as Map<String, dynamic>);
      _outstandingAgreements = (results[8] as List<Map<String, dynamic>>)
          .map(AgreementNotice.fromApi)
          // Only documents this build carries a copy of can be read and
          // accepted here; anything newer waits for the build that has it.
          .where((n) => allLegalDocuments().any((d) => d.id == n.id))
          .toList();

      // Kept on the device so the next cold start has something to draw before
      // the first response arrives. It is a cache, never the source of truth.
      await _cacheEverything();
      _lastError = null;
    } on ApiException catch (e) {
      _lastError = e.message;
    } finally {
      _syncing = false;
      notifyListeners();
    }
    unawaited(refreshReviews());
    unawaited(refreshExtras());
  }

  // ── What prices a loan, and the documents that bind it ──────────────────

  /// Whether this customer may apply, the range, and the terms they borrow
  /// on. Null until the server has answered.
  LoanEligibility? _eligibility;
  LoanEligibility? get eligibility => _eligibility;

  /// The terms this customer's loans are priced on: the loan-group terms for
  /// a member of a group, the standard ones for everybody else.
  ///
  /// Read from the eligibility answer, which knows who is asking. The public
  /// settings only know the two sets exist.
  LendingTerms get lendingTerms => _eligibility?.terms ?? settings.lending;

  /// True when this customer borrows on the loan-group terms.
  bool get groupPricing => _eligibility?.groupPricing ?? false;

  /// Who at Kudi9ja looks after this customer's loan, lead first.
  List<MyOfficer> _officers = [];
  List<MyOfficer> get officers => List.unmodifiable(_officers);

  /// Whether paying in through Paystack is switched on. Null until known.
  bool? _paystackEnabled;
  bool? get paystackEnabled => _paystackEnabled;

  /// This customer's own withdrawals, newest first, with where each payout
  /// has got to. Kept apart from the panel's queue, which is everybody's.
  List<WithdrawalRequest> _myWithdrawals = [];
  List<WithdrawalRequest> get myWithdrawals => List.unmodifiable(_myWithdrawals);

  /// Reads the live rates, the binding documents and the rest of what the
  /// customer's screens price and promise from.
  ///
  /// Kept out of [refreshFromServer]'s single wait on purpose, and each read
  /// on its own: a settings endpoint having a bad minute must not cost the
  /// customer their balance, and none of these must cost each other.
  /// Never throws.
  Future<void> refreshExtras() async {
    final api = _api;
    if (api == null || _stage == AuthStage.signedOut) return;

    Future<void> quietly(Future<void> Function() read) async {
      try {
        await read();
      } on ApiException {
        // What was there stays. Each of these is a refinement, not the page.
      } catch (_) {
        // Same.
      }
    }

    await Future.wait([
      quietly(() async {
        final live = PlatformSettings.fromPublicApi(await api.publicSettings());
        applySettings(live);
        if (live.version != null) _settingsVersion = live.version!;
        await _store.savePlatformSettings(live);
      }),
      quietly(() async => _eligibility = await api.eligibility()),
      quietly(() async => _officers = await api.myOfficers()),
      quietly(() async => _paystackEnabled = await api.paystackEnabled()),
      quietly(() async => _myWithdrawals = (await api.withdrawals(size: 25)).items),
      quietly(() async => _supportUnread = await api.supportUnread()),
      quietly(() async {
        final docs = await api.legalDocuments();
        if (docs.isNotEmpty) useServerLegalDocuments(docs);
      }),
    ]);
    notifyListeners();
  }

  /// Reads the documents in force before a screen that asks for acceptance
  /// of them, so the versions it sends are the ones the server holds.
  /// Signed-out callers included: sign-up is where this matters most.
  Future<void> loadLegalDocuments() async {
    final api = _api;
    if (api == null) return;
    try {
      final docs = await api.legalDocuments();
      if (docs.isNotEmpty) {
        useServerLegalDocuments(docs);
        notifyListeners();
      }
    } on ApiException {
      // The bundled copies stand in.
    }
  }

  /// Reads the live rates without a session — before sign-in, so the
  /// calculators on the welcome screens quote today's prices.
  Future<void> loadPublicSettings() async {
    final api = _api;
    if (api == null) return;
    try {
      final live = PlatformSettings.fromPublicApi(await api.publicSettings());
      applySettings(live);
      await _store.savePlatformSettings(live);
      notifyListeners();
    } on ApiException {
      // The last settings this device saw stand in.
    }
  }

  /// Re-reads the reviews section. Never throws, and touches nothing else.
  Future<void> refreshReviews() async {
    final api = _api;
    if (api == null || _stage == AuthStage.signedOut) return;
    try {
      final results = await Future.wait<Object?>([
        api.reviewSummary(),
        api.reviews(size: 20),
        api.myReview(),
      ]);
      _reviewSummary = results[0] as ReviewSummary;
      _reviews = (results[1] as Page<AppReview>).items;
      _myReview = results[2] as AppReview?;
      notifyListeners();
    } on ApiException {
      // Left as it was. The section is a nicety; nothing depends on it.
    }
  }

  /// Writes or rewrites this customer's review. Returns a message on failure.
  Future<String?> submitReview({required int rating, required String comment}) async {
    final api = _api;
    if (api == null) return 'You are offline. Try again when connected.';
    try {
      _myReview = await api.submitReview(rating: rating, comment: comment);
      notifyListeners();
      await refreshReviews();
      return null;
    } on ApiException catch (e) {
      return e.message;
    }
  }

  Future<String?> withdrawReview() async {
    final api = _api;
    if (api == null) return 'You are offline. Try again when connected.';
    try {
      await api.withdrawReview();
      _myReview = null;
      notifyListeners();
      await refreshReviews();
      return null;
    } on ApiException catch (e) {
      return e.message;
    }
  }

  /// An admin removing a review. The reason is audited server-side.
  Future<String?> removeReview(String id, {required String reason}) async {
    final api = _api;
    if (api == null) return 'You are offline. Try again when connected.';
    try {
      await api.removeReview(id, reason: reason);
      await refreshReviews();
      return null;
    } on ApiException catch (e) {
      return e.message;
    }
  }

  /// Accepts every outstanding agreement, each by the version the server
  /// named. Returns null on success, or a message to show.
  ///
  /// One at a time rather than all-or-nothing on purpose: if the second is
  /// refused because a newer version landed in between, the first is still
  /// recorded, and the next refresh asks only about what is left.
  Future<String?> acceptOutstandingAgreements() async {
    final api = _api;
    if (api == null) return 'You are offline. Try again when connected.';
    for (final notice in List.of(_outstandingAgreements)) {
      try {
        await api.acceptAgreement(document: notice.id, version: notice.version);
        _outstandingAgreements =
            _outstandingAgreements.where((n) => n.id != notice.id).toList();
        notifyListeners();
      } on ApiException catch (e) {
        unawaited(refreshFromServer());
        return e.message;
      }
    }
    return null;
  }

  /// Reads the profile into the account fields and the panel entrance.
  ///
  /// This used to look for a `profile` object inside the dashboard payload,
  /// which the server never sends, so none of it ever ran: the account, the
  /// theme and — the one that was noticed — the admin flag stayed at whatever
  /// sign-in left them.
  void _applyProfile(Map<String, dynamic> profile) {
    if (profile.isEmpty) return;
    _user = userFromApi(profile);
    _themeMode = themeModeFromApi(profile['themeMode']);
    _hideBalance = profile['hideBalance'] as bool? ?? _hideBalance;
    _autoDebit = profile['autoDebit'] as bool? ?? _autoDebit;
    // A revoked grant sends the flag false and drops the role entirely, so
    // the previous role is only worth keeping while there is still a grant
    // to describe.
    final admin = profile['admin'] as bool? ?? _isAdminOnServer;
    _setPanelAccess(
      admin: admin,
      role: admin
          ? (adminRoleFromApi(profile['adminRole']) ?? _serverAdminRole)
          : null,
    );
    unawaited(_store.saveUser(_user!));
  }

  /// Reads the dashboard payload into the figures the screens show.
  void _applyDashboard(Map<String, dynamic> body) {
    final wallet = body['wallet'];
    if (wallet is Map) {
      _balance = WalletSnapshot.fromApi(wallet.cast<String, dynamic>()).balance;
    } else if (body['balance'] != null) {
      _balance = (body['balance'] as num).toDouble();
    }
  }

  /// Refreshes only the wallet and ledger.
  ///
  /// What every money operation needs afterwards: the balance and the entry
  /// that explains it. Pulling the whole dashboard after each one would be
  /// several times the work for the same answer.
  Future<void> _refreshWallet() async {
    final api = _api;
    if (api == null) return;
    try {
      final results = await Future.wait([api.wallet(), api.transactions(size: 100)]);
      _balance = (results[0] as WalletSnapshot).balance;
      _txns = (results[1] as Page<Transaction>).items;
      await _store.saveBalance(_balance);
      await _store.saveTransactions(_txns);
    } on ApiException {
      // The operation itself succeeded; only the follow-up read failed. The
      // next refresh will catch up, and throwing here would tell the customer
      // their payment failed when it did not.
    }
  }

  Future<void> _cacheEverything() async {
    await Future.wait([
      _store.saveBalance(_balance),
      _store.saveTransactions(_txns),
      _store.savePlans(_plans),
      _store.saveLoans(_loans),
      _store.saveCircles(_circles),
      _store.saveNotifications(_notifications),
    ]);
  }

  /// Turns a failed call into a message a customer can act on.
  ///
  /// Returns the message rather than throwing, so a screen can show it without
  /// every call site needing its own try/catch around a money operation.
  String _describe(Object error) {
    if (error is ApiException) return error.message;
    return 'Something went wrong. Please try again.';
  }

  /// The refresh token was refused: expired, rotated away, or signed out from
  /// another device.
  ///
  /// Everything cached is left alone. The customer signs in again and the same
  /// figures are still there, which is a great deal less alarming than an app
  /// that empties itself because a token ran out.
  void handleSessionLost() {
    if (_stage == AuthStage.signedOut) return;
    _setPanelAccess(admin: false, role: null);
    _stage = AuthStage.signedOut;
    _lastError = 'Your session has ended. Please sign in again.';
    unawaited(_store.setSignedIn(false));
    notifyListeners();
  }

  /// A push arrived while the app was open.
  ///
  /// The notification itself carries only a title and a line of body — the
  /// server deliberately keeps balances off a lock screen. So this refreshes
  /// rather than trying to apply what the message said: the figures come from
  /// the ledger, as they do everywhere else.
  void handlePush() {
    if (_stage == AuthStage.signedOut) return;
    unawaited(refreshFromServer());
    // A reply from the team arrives as a push too; the list and the badge
    // follow it even when the stream is not open.
    unawaited(refreshSupport());
  }

  // ── The admin panel ─────────────────────────────────────────────────────

  /// Pulls everything the panel shows.
  ///
  /// Called when the panel is opened and after any action that changes a queue.
  /// Like [refreshFromServer] it never throws: a panel that goes blank because
  /// one list failed is less useful than one showing a queue a minute old.
  ///
  /// Each list is applied on its own. This was one `Future.wait` over all six
  /// calls, which reads as concurrency and behaves as an all-or-nothing rule:
  /// the first failure discarded the other five answers, and every field kept
  /// its starting value. A broken audit query was enough to show an owner an
  /// empty panel labelled Viewer — not a message about the audit log, which is
  /// the one thing that had actually gone wrong. What one endpoint cannot
  /// answer is now the only thing missing.
  Future<void> refreshAdminPanel() async {
    final admin = _admin;
    if (admin == null) return;

    _syncing = true;
    notifyListeners();

    final failures = <String>[];

    // Whether the caller still holds the panel at all, which is the one answer
    // the rest depends on: without a grant there is nothing to show, and
    // pretending otherwise leaves somebody on a screen whose every button
    // fails.
    var stillAnAdmin = true;
    try {
      final me = await admin.whoAmI();
      _setPanelAccess(admin: true, role: adminRoleFromApi(me['role']));
    } on ApiException catch (e) {
      if (e.code == ApiErrorCode.notAnAdmin || e.code == ApiErrorCode.forbidden) {
        // Access was revoked while the panel was open. Say so rather than
        // leaving somebody looking at a screen whose every button now fails.
        _setPanelAccess(admin: false, role: null);
        stillAnAdmin = false;
      }
      failures.add(e.message);
    }

    if (stillAnAdmin) {
      await Future.wait([
        _loadIntoPanel(
            'Customers',
            () async => _serverCustomers = (await admin.customers(size: 200)).items,
            failures),
        _loadIntoPanel(
            'Pay-ins',
            () async => _deposits = await _everyStatus(
                (status) => admin.payIns(size: 100, status: status),
                const ['PENDING', 'CONFIRMED', 'REJECTED']),
            failures),
        _loadIntoPanel(
            'Withdrawals',
            () async => _withdrawals = await _everyStatus(
                (status) => admin.withdrawals(size: 100, status: status),
                const ['PENDING', 'APPROVED', 'DECLINED']),
            failures),
        _loadIntoPanel(
            'The team',
            () async => _admins = await admin.team(),
            failures),
        _loadIntoPanel(
            'The audit log',
            () async => _audit = (await admin.audit(size: 200)).items,
            failures),
        // The open ones, asked for by name. Unfiltered, the server answers
        // newest first and at most 100 to a page, so an application left with
        // a customer for a week could fall off the end of the queue.
        _loadIntoPanel(
            'Loan applications',
            () async {
              final pages = await Future.wait([
                for (final status in const [
                  LoanApplicationStatus.pending,
                  LoanApplicationStatus.offered,
                ])
                  admin.loanApplications(size: 100, status: status),
              ]);
              _adminApplications = [for (final page in pages) ...page.items];
            },
            failures),
        _loadIntoPanel(
            'The book',
            () async => _book = await admin.book(),
            failures),
        _loadIntoPanel(
            'The lending book',
            () async => _bookLoans = (await admin.loans(size: 200)).items,
            failures),
        _loadIntoPanel(
            'Loans waiting to be claimed',
            () async => _waitingLoans = await admin.waitingLoans(),
            failures),
        _loadIntoPanel(
            'Help and complaints',
            () async => _supportSummary = await admin.supportSummary(),
            failures),
        // The rates the controls screen edits, as the server holds them now.
        loadPublicSettings(),
      ]);
    }

    // One line, however many failed. A stack of near-identical errors tells an
    // admin no more than the first and buries the panel that did load.
    _lastError = failures.isEmpty ? null : failures.first;

    _syncing = false;
    notifyListeners();
  }

  /// One queue, read a status at a time and put back together.
  ///
  /// The server's pay-in and withdrawal lists answer only the status asked
  /// for, and PENDING when none is named. Asking without one returned the
  /// pending rows alone, so a payment vanished from the panel the moment it
  /// was approved: the Approved and Confirmed lists stayed empty and the
  /// to-date totals stayed at zero however much had moved. The server caps a
  /// page at 100.
  Future<List<T>> _everyStatus<T>(
    Future<Page<T>> Function(String status) load,
    List<String> statuses,
  ) async {
    final pages = await Future.wait(statuses.map(load));
    return [for (final page in pages) ...page.items];
  }

  /// Runs one of the panel's loads, and never throws.
  ///
  /// A section that cannot be read keeps whatever it last had — a queue a
  /// minute old is worth more than an empty one — and says so through
  /// [failures] rather than by taking the rest of the panel down with it.
  Future<void> _loadIntoPanel(
    String what,
    Future<void> Function() load,
    List<String> failures,
  ) async {
    try {
      await load();
    } on ApiException catch (e) {
      failures.add('$what could not be loaded. ${e.message}');
    } catch (_) {
      failures.add('$what could not be loaded.');
    }
  }

  /// The full record behind one row in the customer list.
  ///
  /// Fetched on demand rather than with the list: identity numbers and balances
  /// should not cross the wire for two hundred people because somebody scrolled.
  /// One customer's ledger, pay-ins and withdrawals.
  ///
  /// Each has a per-customer endpoint that nothing was calling: the panel
  /// filtered its own device's records instead, so every real customer's
  /// record read "no transactions" however much had moved through it.
  Future<List<Transaction>> loadCustomerTransactions(String id) async {
    final admin = _admin;
    if (admin == null) return const [];
    try {
      final page = await admin.customerTransactions(id, size: 200);
      _lastError = null;
      return page.items;
    } on ApiException catch (e) {
      _lastError = e.message;
      notifyListeners();
      return const [];
    }
  }

  Future<List<DepositClaim>> loadCustomerPayIns(String id) async {
    final admin = _admin;
    if (admin == null) return const [];
    try {
      final page = await admin.customerPayIns(id);
      _lastError = null;
      return page.items;
    } on ApiException catch (e) {
      _lastError = e.message;
      notifyListeners();
      return const [];
    }
  }

  Future<List<WithdrawalRequest>> loadCustomerWithdrawals(String id) async {
    final admin = _admin;
    if (admin == null) return const [];
    try {
      final page = await admin.customerWithdrawals(id);
      _lastError = null;
      return page.items;
    } on ApiException catch (e) {
      _lastError = e.message;
      notifyListeners();
      return const [];
    }
  }

  /// One customer's loans, with the repayment schedule the server derives.
  ///
  /// The panel's customer screen used to render `loans` — the loans belonging
  /// to whoever was signed in — so an admin opening a borrower saw their own
  /// borrowing under somebody else's name.
  Future<List<Loan>> loadCustomerLoans(String id) async {
    final admin = _admin;
    if (admin == null) return const [];
    try {
      final loans = await admin.customerLoans(id);
      _lastError = null;
      return loans;
    } on ApiException catch (e) {
      _lastError = e.message;
      notifyListeners();
      return const [];
    }
  }

  /// One customer's savings plans, for the same reason.
  Future<List<SavingsPlan>> loadCustomerPlans(String id) async {
    final admin = _admin;
    if (admin == null) return const [];
    try {
      final plans = await admin.customerPlans(id);
      _lastError = null;
      return plans;
    } on ApiException catch (e) {
      _lastError = e.message;
      notifyListeners();
      return const [];
    }
  }

  Future<CustomerRecord?> loadCustomer(String id) async {
    final admin = _admin;
    if (admin == null) {
      return _serverCustomers.where((c) => c.id == id).firstOrNull ??
          (thisDeviceCustomer?.id == id ? thisDeviceCustomer : null);
    }
    try {
      final detail = customerDetailFromApi(await admin.customer(id));
      _lastError = null;
      return detail;
    } on ApiException catch (e) {
      _lastError = e.message;
      return null;
    }
  }

  /// A customer's full BVN and NIN, for an admin who tapped Show. Each call
  /// is one logged reveal on the server, so the screen keeps the answer.
  Future<({String bvn, String nin})?> revealIdentityNumbers(String id) async {
    final admin = _admin;
    if (admin == null) return null;
    try {
      final numbers = await admin.customerIdentityNumbers(id);
      _lastError = null;
      return numbers;
    } on ApiException catch (e) {
      _lastError = e.message;
      notifyListeners();
      return null;
    }
  }

  /// Puts the server's version of a plan in place of the local one.
  void _replacePlan(SavingsPlan plan) {
    final i = _plans.indexWhere((p) => p.id == plan.id);
    if (i < 0) {
      _plans = [plan, ..._plans];
    } else {
      _plans[i] = plan;
    }
  }

  /// Re-reads plans and the wallet after an operation that moved both.
  ///
  /// Read back rather than adjusted here. A plan withdrawal credits principal
  /// and possibly a bonus, and works out the tax of breaking early; doing that
  /// arithmetic twice — once on the server, once on the phone — is how the two
  /// come to disagree.
  Future<void> _reloadPlansAndWallet() async {
    final api = _api;
    if (api == null) return;
    try {
      final results = await Future.wait([api.plans(), api.wallet()]);
      _plans = results[0] as List<SavingsPlan>;
      _balance = (results[1] as WalletSnapshot).balance;
      await _store.savePlans(_plans);
      await _store.saveBalance(_balance);
      await _refreshLedger();
    } on ApiException {
      // The operation succeeded; only the follow-up read failed. Saying it
      // failed would be worse than showing figures a moment out of date.
    }
    notifyListeners();
  }

  Future<void> _reloadLoansAndWallet() async {
    final api = _api;
    if (api == null) return;
    try {
      final results = await Future.wait([api.loans(), api.wallet()]);
      _loans = results[0] as List<Loan>;
      _balance = (results[1] as WalletSnapshot).balance;
      await _store.saveLoans(_loans);
      await _store.saveBalance(_balance);
      await _refreshLedger();
    } on ApiException {
      // See above.
    }
    notifyListeners();
  }

  Future<void> _reloadCirclesAndWallet() async {
    final api = _api;
    if (api == null) return;
    try {
      final results = await Future.wait([api.circles(), api.wallet()]);
      _circles = results[0] as List<ThriftCircle>;
      _balance = (results[1] as WalletSnapshot).balance;
      await _store.saveCircles(_circles);
      await _store.saveBalance(_balance);
      await _refreshLedger();
    } on ApiException {
      // See above.
    }
    notifyListeners();
  }

  /// Re-reads the ledger. Every money movement writes an entry, and a balance
  /// that changed with nothing to explain it is what makes a customer call.
  Future<void> _refreshLedger() async {
    final api = _api;
    if (api == null) return;
    try {
      _txns = (await api.transactions(size: 100)).items;
      await _store.saveTransactions(_txns);
    } on ApiException {
      // Not worth reporting on its own.
    }
  }

  /// The receipt's type, from its extension.
  ///
  /// Sent so the server stores it as what it is. A wrong or missing value is
  /// not guessed at — the server falls back to the filename, exactly as it does
  /// for a browser upload.
  static String? _contentTypeFor(String path) {
    final lower = path.toLowerCase();
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
    if (lower.endsWith('.heic')) return 'image/heic';
    if (lower.endsWith('.webp')) return 'image/webp';
    if (lower.endsWith('.pdf')) return 'application/pdf';
    // A bank statement is whatever the bank sent. Named here so it is stored
    // and served as itself rather than as an opaque download.
    if (lower.endsWith('.doc')) return 'application/msword';
    if (lower.endsWith('.docx')) {
      return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
    }
    if (lower.endsWith('.odt')) return 'application/vnd.oasis.opendocument.text';
    if (lower.endsWith('.csv')) return 'text/csv';
    if (lower.endsWith('.xls')) return 'application/vnd.ms-excel';
    if (lower.endsWith('.xlsx')) {
      return 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
    }
    return null;
  }

  /// Loads the bank list, once.
  ///
  /// Cached on the device so the picker has something to show instantly on the
  /// next launch, and so a customer on a bad connection is not stuck at the
  /// payout step. Never throws: the bundled fallback covers a failure.
  Future<void> loadBanks() async {
    if (_loadingBanks || _banks.isNotEmpty) return;
    final api = _api;

    // The cached copy first, so the sheet is not empty while the call runs.
    final cached = _store.banks;
    if (cached.isNotEmpty) {
      _banks = cached;
      notifyListeners();
    }
    if (api == null) return;

    _loadingBanks = true;
    try {
      final fetched = (await api.banks())
          .map((b) => (b['name'] as String?) ?? '')
          .where((n) => n.isNotEmpty)
          .toList();
      if (fetched.isNotEmpty) {
        _banks = fetched;
        await _store.saveBanks(fetched);
        notifyListeners();
      }
    } on ApiException {
      // The fallback list is shown. Not worth telling anybody about.
    } finally {
      _loadingBanks = false;
    }
  }

  /// Wakes the server, and pulls the bank list while it is there.
  ///
  /// Called when a screen is opened that will shortly need the server. The
  /// hosting tier sleeps the instance after fifteen idle minutes and takes the
  /// better part of a minute to bring it back; without this that entire wait
  /// lands on whichever button the customer presses first.
  ///
  /// Costs one small request and never throws. Nothing waits on it.
  Future<void> warmUp() async {
    final api = _api;
    if (api == null) return;
    try {
      await api.banks();
    } on ApiException {
      // The point was to wake the instance. Whether the answer arrived is not
      // this method's business.
    }
    unawaited(loadBanks());
  }

  /// Called whenever the app leaves the foreground.
  void lock() {
    // Nothing is pushed to a locked screen.
    stopSupportLive();
    if (_stage == AuthStage.unlocked) {
      _stage = AuthStage.locked;
      notifyListeners();
    }
  }

  /// Drops the session but keeps the account — the user comes back in with
  /// their email and password.
  Future<void> signOut() async {
    // Unregistered before the session goes, since removing a device needs the
    // session that owns it. Only this handset: signing out on one phone must
    // not silence the customer's other devices.
    await _push?.stop();
    stopSupportLive();
    _openThread = null;
    _supportConversations = [];
    _supportUnread = 0;
    _eligibility = null;
    _officers = [];

    // Told to the server first, so the session is ended there too — but the
    // local clear happens either way. A customer signing out on a phone they
    // are about to hand over must not still be signed in because the network
    // was down.
    await _api?.signOut();
    await _store.setSignedIn(false);
    _failedAttempts = 0;
    _setPanelAccess(admin: false, role: null);
    _stage = AuthStage.signedOut;
    notifyListeners();
  }

  /// Removes the account **from this device**.
  ///
  /// Not a closure. Online the account carries on existing and the customer can
  /// sign back in — closing it for good is a separate, deliberate act that
  /// needs a code and a password, because it cannot be undone.
  ///
  /// The session token is cleared as well as the cached data. Wiping the cache
  /// while leaving a valid refresh token behind would leave the next person to
  /// pick up the phone signed in to an account the screen says was removed.
  Future<void> deleteAccount() async {
    await _push?.stop();
    await _api?.client.tokens.clear();
    await _store.wipeAccount();
    _user = null;
    _balance = 0;
    _plans = [];
    _loans = [];
    _txns = [];
    _stage = AuthStage.signedOut;
    notifyListeners();
  }

  // ── Credential checks & changes ─────────────────────────────────────────

  /// Checks the transaction PIN on its own.
  ///
  /// Used only where there is nothing to attach it to — confirming it is really
  /// the customer before letting them set a new one. Money movements do not
  /// come through here: they send the PIN with the operation, so it is checked
  /// and acted on in the same breath.
  Future<bool> verifyTransactionPin(String pin) async {
    final api = _api;
    if (api != null) {
      try {
        await api.verifyPin(pin);
        _lastError = null;
        return true;
      } on ApiException catch (e) {
        _lastError = e.message;
        return false;
      }
    }
    return SecurityService.verify(pin, _store.txnPinHash);
  }

  Future<bool> verifySignInPasscode(String code) async {
    final api = _api;
    if (api != null) {
      try {
        await api.verifyPasscode(code);
        _lastError = null;
        return true;
      } on ApiException catch (e) {
        _lastError = e.message;
        return false;
      }
    }
    return SecurityService.verify(code, _store.signInPasscodeHash);
  }

  /// Replaces the sign-in passcode.
  ///
  /// The server wants the current one alongside the new one, and is right to:
  /// it will not take a change on the word of whoever happens to be holding an
  /// unlocked phone. [current] comes from the screen that just asked for it.
  Future<void> changeSignInPasscode(String next, {String? current}) async {
    final api = _api;
    if (api != null) {
      await api.changePasscode(
        currentPasscode: current ?? '',
        newPasscode: next,
      );
      _lastError = null;
      notifyListeners();
      return;
    }
    await _store.saveSignInPasscode(SecurityService.hash(next));
    notifyListeners();
  }

  Future<void> changeTransactionPin(String next, {String? current}) async {
    final api = _api;
    if (api != null) {
      await api.changePin(currentPin: current ?? '', newPin: next);
      _lastError = null;
      notifyListeners();
      return;
    }
    await _store.saveTxnPin(SecurityService.hash(next));
    notifyListeners();
  }

  /// Replaces the account password.
  ///
  /// Online only — offline there is no server to hold the new one, and a
  /// password changed on one device that no other device knows about is worse
  /// than no change at all.
  Future<void> changePassword({
    required String current,
    required String next,
  }) async {
    final api = _api;
    if (api == null) {
      await _store.savePassword(SecurityService.hash(next));
      notifyListeners();
      return;
    }
    await api.changePassword(currentPassword: current, newPassword: next);
    _lastError = null;
    notifyListeners();
  }

  Future<void> setBiometrics(bool on) async {
    final u = _user;
    if (u == null) return;
    _user = u.copyWith(biometricsEnabled: on);
    await _store.saveUser(_user!);
    notifyListeners();
    if (_api != null) {
      try {
        await _api.updateProfile(biometricsEnabled: on);
      } on ApiException {
        // Applied locally; the server copy catches up on the next change.
      }
    }
  }

  Future<void> updateProfile({String? phone, String? address, String? state}) async {
    final u = _user;
    if (u == null) return;

    final api = _api;
    if (api != null) {
      // The server's answer replaces the local copy rather than being merged
      // into it, so a field it normalised — a phone number written differently
      // — is shown as it was actually stored.
      _user = await api.updateProfile(phone: phone, address: address, state: state);
      await _store.saveUser(_user!);
      _lastError = null;
      notifyListeners();
      return;
    }

    _user = u.copyWith(phone: phone, address: address, state: state);
    await _store.saveUser(_user!);
    notifyListeners();
  }

  // ── Wallet ──────────────────────────────────────────────────────────────
  Future<Transaction> _credit(
    double amount,
    TxKind kind,
    String description, {
    String counterparty = '',
  }) async {
    _balance += amount;
    return _record(amount, kind, description, counterparty: counterparty);
  }

  Future<Transaction> _debit(
    double amount,
    TxKind kind,
    String description, {
    String counterparty = '',
    TxStatus status = TxStatus.successful,
  }) async {
    _balance -= amount;
    return _record(
      amount,
      kind,
      description,
      counterparty: counterparty,
      status: status,
    );
  }

  Future<Transaction> _record(
    double amount,
    TxKind kind,
    String description, {
    String counterparty = '',
    TxStatus status = TxStatus.successful,
  }) async {
    final tx = Transaction(
      id: _uuid.v4(),
      kind: kind,
      amount: amount,
      description: description,
      date: DateTime.now(),
      balanceAfter: _balance,
      reference: SecurityService.reference('K9'),
      counterparty: counterparty,
      status: status,
    );
    _txns.insert(0, tx);
    await _store.saveBalance(_balance);
    await _store.saveTransactions(_txns);
    return tx;
  }

  /// Credits the wallet directly, with no claim and no approval.
  ///
  /// **This is not a customer path.** Money only reaches a wallet when an
  /// admin confirms a deposit claim against the bank statement — see
  /// [submitDepositClaim] and [confirmDeposit]. This exists to seed a wallet
  /// in tests.
  @visibleForTesting
  Future<Transaction> fundWallet(double amount, String source) async {
    final tx = await _credit(
      amount,
      TxKind.deposit,
      'Wallet funded via $source',
      counterparty: source,
    );
    notifyListeners();
    return tx;
  }

  /// Submits a withdrawal for admin approval. The money leaves the wallet
  /// straight away so it cannot be spent twice while the request is in the
  /// queue; declining it refunds the customer in full.
  Future<WithdrawalRequest> requestWithdrawal(
    double amount,
    String bank,
    String accountNumber, {
    String? pin,
  }) async {
    final api = _api;
    if (api != null) {
      final request = await api.requestWithdrawal(
        amount: amount,
        pin: pin ?? '',
        bank: bank,
        accountNumber: accountNumber,
      );
      _withdrawals = [request, ..._withdrawals];
      _myWithdrawals = [request, ..._myWithdrawals];
      await _store.saveWithdrawals(_withdrawals);
      // The wallet was debited server-side; read back what it says rather than
      // subtracting here, so the figure on screen is the one the ledger holds.
      await _refreshWallet();
      _lastError = null;
      notifyListeners();
      return request;
    }

    final tx = await _debit(
      amount,
      TxKind.withdrawal,
      'Withdrawal to $bank - awaiting approval',
      counterparty: maskedTail(accountNumber),
      status: TxStatus.pending,
    );

    final request = WithdrawalRequest(
      id: tx.id,
      customerName: _user?.fullName ?? 'Customer',
      customerAccount: _user?.customerRef ?? '',
      amount: amount,
      bank: bank,
      destinationAccount: accountNumber,
      requestedAt: DateTime.now(),
      reference: tx.reference,
    );

    _withdrawals.insert(0, request);
    await _store.saveWithdrawals(_withdrawals);
    await _notify(
      NotifyKind.general,
      'Withdrawal submitted',
      '${amount.toStringAsFixed(0)} to $bank is with our team for approval. You will be told as soon as it is released.',
      amount: amount,
    );

    notifyListeners();
    return request;
  }

  /// Changes the bank account withdrawals are paid into.
  ///
  /// The payout account is part of who the customer is, not a field filled in
  /// on the way out of a withdrawal. It was checked against their own name when
  /// they gave it at sign-up, and it can only be moved to another account in
  /// that same name — which is what stops the withdrawal flow being used to
  /// push money into somebody else's account.
  ///
  /// **This is the seam.** Against the server this is
  /// `PATCH /api/v1/me/payout`, carrying the emailed code and the transaction
  /// PIN, and the server resolves the new account name with the bank and
  /// refuses the change outright if it is not the customer's own.
  /// Asks the server to email a code authorising a payout-account change.
  ///
  /// Changing where money leaves to is the single most valuable thing an
  /// account takeover can do, which is why it takes a code sent out of band as
  /// well as the transaction PIN — a stolen unlocked phone is then not enough
  /// on its own.
  Future<bool> requestPayoutChangeCode() async {
    final api = _api;
    if (api == null) return true;
    try {
      await api.requestPayoutChangeCode();
      _lastError = null;
      return true;
    } on ApiException catch (e) {
      _lastError = e.message;
      notifyListeners();
      return false;
    }
  }

  Future<void> changePayoutAccount({
    required String bank,
    required String accountNumber,
    String? code,
    String? pin,
  }) async {
    final u = _user;
    if (u == null) return;

    final api = _api;
    if (api != null) {
      _user = await api.changePayoutAccount(
        bank: bank,
        accountNumber: accountNumber,
        code: code ?? '',
        pin: pin ?? '',
      );
      await _store.saveUser(_user!);
      _lastError = null;
      notifyListeners();
      return;
    }

    final was = u.hasPayoutAccount
        ? '${u.payoutBank} ${maskedTail(u.payoutAccountNumber)}'
        : 'none on file';

    _user = u.copyWith(payoutBank: bank, payoutAccountNumber: accountNumber);
    await _store.saveUser(_user!);

    // Told, not merely recorded: if this was not the customer, the message is
    // how they find out in time to stop the next payout.
    await _notify(
      NotifyKind.security,
      'Your payout account changed',
      'Withdrawals will now go to $bank ${maskedTail(accountNumber)} '
          '(was $was). If this was not you, contact ${AppConfig.supportEmail} '
          'immediately.',
    );

    notifyListeners();
  }

  static String maskedTail(String v) =>
      v.length <= 4 ? v : '******${v.substring(v.length - 4)}';

  // ── Savings ─────────────────────────────────────────────────────────────
  /// **Fixed Savings.** Locks [principal] for [months] and pays the full 17%
  /// return straight into the wallet immediately. The principal cannot be
  /// touched again until maturity — these plans can never be broken.
  Future<SavingsPlan> createFixedPlan({
    required String title,
    required double principal,
    required int days,
    String emoji = '🔒',
    String? pin,
  }) async {
    final api = _api;
    if (api != null) {
      // The server prices the plan. Same formula, but quoting locally and being
      // told a different figure afterwards is how a customer ends up arguing
      // about their own savings.
      final plan = await api.createFixedPlan(
        title: title,
        principal: principal,
        days: days,
        emoji: emoji,
        pin: pin ?? '',
      );
      _plans = [plan, ..._plans.where((p) => p.id != plan.id)];
      await _store.savePlans(_plans);
      await _refreshWallet();
      _lastError = null;
      notifyListeners();
      return plan;
    }
    final interest = Finance.savingsInterest(principal, days);
    final now = DateTime.now();
    final plan = SavingsPlan(
      id: _uuid.v4(),
      title: title,
      principal: principal,
      lockDays: days,
      interestPaid: interest,
      startDate: now,
      maturityDate: now.add(Duration(days: days)),
      type: SavingsType.fixed,
      emoji: emoji,
    );

    _plans.insert(0, plan);
    await _store.savePlans(_plans);

    await _debit(principal, TxKind.savingsLock, 'Locked into "$title"');
    await _credit(
      interest,
      TxKind.interestPayout,
      'Upfront ${settings.savingsRatePct.toStringAsFixed(0)}% return on "$title"',
      counterparty: 'Kudi9ja',
    );
    await _notify(
      NotifyKind.interest,
      'Fixed Savings opened',
      'Your ${interest.toStringAsFixed(0)} return is already in your wallet. The principal is locked until ${plan.maturityDate.toIso8601String().split('T').first}.',
      amount: interest,
    );

    notifyListeners();
    return plan;
  }

  /// **Target Savings.** The customer names a [goal] and a term; we work out
  /// what has to go in each day or week and pull it automatically. Nothing is
  /// paid until the final day, when a bonus on everything saved is credited —
  /// 2.5%, 5% or 10% depending on the term. Breaking the plan forfeits it.
  Future<SavingsPlan> createTargetPlan({
    required String title,
    required String emoji,
    required double goal,
    required AutoFrequency frequency,
    required int months,
    String? pin,
  }) async {
    final api = _api;
    if (api != null) {
      final plan = await api.createTargetPlan(
        title: title,
        goal: goal,
        frequency: frequency.name.toUpperCase(),
        months: months,
        emoji: emoji,
        pin: pin ?? '',
      );
      _plans = [plan, ..._plans.where((p) => p.id != plan.id)];
      await _store.savePlans(_plans);
      await _refreshWallet();
      _lastError = null;
      notifyListeners();
      return plan;
    }
    final now = DateTime.now();
    final amount = Finance.targetPerDeposit(goal, frequency, months);
    final rate = Finance.targetRateFor(months);
    final maturity = Finance.addMonths(now, months);

    final plan = SavingsPlan(
      id: _uuid.v4(),
      title: title,
      principal: 0,
      // Target terms are chosen in months; the plan still records the real
      // span in days so every screen can speak the same unit.
      lockDays: maturity.difference(now).inDays,
      interestPaid: 0,
      startDate: now,
      maturityDate: maturity,
      type: SavingsType.target,
      targetAmount: goal,
      emoji: emoji,
      autoFrequency: frequency,
      autoAmount: amount,
      nextAutoRun: now.add(frequency.interval),
      autoEnabled: true,
      contributions: 0,
      bonusRate: rate,
    );

    _plans.insert(0, plan);
    await _store.savePlans(_plans);
    await _notify(
      NotifyKind.autoSave,
      'Target Savings started',
      'We will move ${amount.toStringAsFixed(2)} ${frequency.adverb} towards your ${goal.toStringAsFixed(0)} goal. Finish it and you collect a ${(rate * 100).toStringAsFixed(1)}% bonus.',
    );
    notifyListeners();
    return plan;
  }

  Future<void> setAutoSaveEnabled(String planId, bool on) async {
    final api = _api;
    if (api != null) {
      try {
        _replacePlan(await api.setAutoSave(planId, enabled: on));
        _lastError = null;
      } on ApiException catch (e) {
        _lastError = e.message;
      }
      notifyListeners();
      return;
    }
    final i = _plans.indexWhere((p) => p.id == planId);
    if (i < 0) return;
    _plans[i] = _plans[i].copyWith(
      autoEnabled: on,
      nextAutoRun: on
          ? DateTime.now().add(
              _plans[i].autoFrequency?.interval ?? const Duration(days: 1),
            )
          : null,
    );
    await _store.savePlans(_plans);
    notifyListeners();
  }

  /// Runs every Target Savings contribution that has fallen due. Called on
  /// unlock so the schedule catches up whether or not the app was open.
  Future<int> runDueAutoSaves() async {
    var ran = 0;
    for (var i = 0; i < _plans.length; i++) {
      final p = _plans[i];
      if (!p.autoIsDue) continue;

      final amount = p.autoAmount ?? 0;
      if (amount <= 0) continue;

      if (amount > _balance) {
        await _notify(
          NotifyKind.autoSave,
          'Contribution skipped',
          'We could not move ${amount.toStringAsFixed(0)} into "${p.title}" — your wallet was short. We will try again next cycle.',
        );
        _plans[i] = p.copyWith(
          nextAutoRun: DateTime.now().add(p.autoFrequency!.interval),
        );
        continue;
      }

      // Target Savings pays nothing now; the bonus lands on the final day.
      _plans[i] = p.copyWith(
        principal: p.principal + amount,
        contributions: p.contributions + 1,
        nextAutoRun: DateTime.now().add(p.autoFrequency!.interval),
      );

      await _debit(amount, TxKind.savingsLock, 'Saved into "${p.title}"');
      ran++;
    }

    if (ran > 0) {
      await _store.savePlans(_plans);
      notifyListeners();
    }
    return ran;
  }

  /// Manual top-up. Both products accept extra money.
  ///
  /// On **Fixed Savings** the top-up earns its own 17%, pro-rated over the
  /// months still to run, and that interest is paid to the wallet at once —
  /// the same deal as the opening deposit. The extra is locked like the rest.
  ///
  /// On **Target Savings** it simply counts towards the total, and so towards
  /// the bonus at the end.
  Future<bool> topUpPlan(String planId, double amount, {String? pin}) async {
    final api = _api;
    if (api != null) {
      try {
        _replacePlan(await api.topUpPlan(planId, amount: amount, pin: pin ?? ''));
        await _refreshWallet();
        _lastError = null;
        notifyListeners();
        return true;
      } on ApiException catch (e) {
        _lastError = e.message;
        notifyListeners();
        return false;
      }
    }
    final i = _plans.indexWhere((p) => p.id == planId);
    if (i < 0) return false;
    final p = _plans[i];
    if (!p.isOpen || amount <= 0) return false;

    if (p.isFixed) {
      final daysLeft = _daysLeft(p);
      final interest = Finance.savingsInterest(amount, daysLeft);

      _plans[i] = p.copyWith(
        principal: p.principal + amount,
        interestPaid: p.interestPaid + interest,
        contributions: p.contributions + 1,
      );
      await _store.savePlans(_plans);

      await _debit(amount, TxKind.savingsLock, 'Top-up on "${p.title}"');
      await _credit(
        interest,
        TxKind.interestPayout,
        'Upfront return on top-up to "${p.title}"',
        counterparty: 'Kudi9ja',
      );
      await _notify(
        NotifyKind.interest,
        'Top-up added',
        'Your ${interest.toStringAsFixed(0)} return on this top-up is already in your wallet.',
        amount: interest,
      );
      notifyListeners();
      return true;
    }

    _plans[i] = p.copyWith(
      principal: p.principal + amount,
      contributions: p.contributions + 1,
    );
    await _store.savePlans(_plans);
    await _debit(amount, TxKind.savingsLock, 'Top-up on "${p.title}"');
    notifyListeners();
    return true;
  }

  /// Whole months still to run on a plan, floored at one.
  /// Whole days a plan still has to run. A top-up earns the return for the
  /// time it will actually be locked, not for the plan's original term.
  int _daysLeft(SavingsPlan p) {
    final days = p.maturityDate.difference(DateTime.now()).inDays;
    return days.clamp(0, settings.maxLockDays);
  }

  /// Releases a matured plan. A Fixed plan returns its principal (the 17%
  /// was paid on day one); a Target plan returns the principal plus its 10%
  /// bonus, earned by running to term.
  Future<({double principal, double bonus})> withdrawPlan(
    String planId, {
    String? pin,
  }) async {
    final api = _api;
    if (api != null) {
      try {
        final result = await api.withdrawPlan(planId, pin: pin ?? '');
        await _reloadPlansAndWallet();
        _lastError = null;
        return (
          principal: (result['principalReturned'] as num?)?.toDouble() ?? 0,
          bonus: (result['bonusPaid'] as num?)?.toDouble() ?? 0,
        );
      } on ApiException catch (e) {
        _lastError = e.message;
        notifyListeners();
        return (principal: 0.0, bonus: 0.0);
      }
    }
    final i = _plans.indexWhere((p) => p.id == planId);
    if (i < 0) return (principal: 0.0, bonus: 0.0);

    final p = _plans[i];
    final bonus = p.isTarget && !p.bonusPaid ? p.bonusEarned : 0.0;

    _plans[i] = p.copyWith(
      status: SavingsStatus.withdrawn,
      bonusPaid: true,
      interestPaid: p.interestPaid + bonus,
    );
    await _store.savePlans(_plans);

    await _credit(
      p.principal,
      TxKind.savingsRelease,
      'Matured savings released: "${p.title}"',
    );
    if (bonus > 0) {
      await _credit(
        bonus,
        TxKind.interestPayout,
        '${(p.bonusRate * 100).toStringAsFixed(1)}% completion bonus on "${p.title}"',
        counterparty: 'Kudi9ja',
      );
      await _notify(
        NotifyKind.interest,
        'Bonus paid',
        'You finished "${p.title}" and earned ${bonus.toStringAsFixed(0)}.',
        amount: bonus,
      );
    }

    notifyListeners();
    return (principal: p.principal, bonus: bonus);
  }

  /// Breaks a Target Savings plan. Every naira saved comes back, but the 10%
  /// bonus is forfeited in full. Fixed plans cannot be broken and this is a
  /// no-op for them.
  Future<double> breakPlan(String planId, {String? pin}) async {
    final api = _api;
    if (api != null) {
      try {
        final result = await api.breakPlan(planId, pin: pin ?? '');
        await _reloadPlansAndWallet();
        _lastError = null;
        return (result['totalCredited'] as num?)?.toDouble() ??
            (result['principalReturned'] as num?)?.toDouble() ??
            0;
      } on ApiException catch (e) {
        _lastError = e.message;
        notifyListeners();
        return 0;
      }
    }
    final i = _plans.indexWhere((p) => p.id == planId);
    if (i < 0) return 0;
    final p = _plans[i];
    if (!p.canBreak) return 0;

    _plans[i] = p.copyWith(status: SavingsStatus.broken, autoEnabled: false);
    await _store.savePlans(_plans);

    await _credit(
      p.principal,
      TxKind.savingsRelease,
      'Broken early: "${p.title}"',
    );
    await _notify(
      NotifyKind.general,
      'Savings broken',
      'Your ${p.principal.toStringAsFixed(0)} is back in your wallet. The ${(p.bonusRate * 100).toStringAsFixed(1)}% bonus was forfeited.',
    );

    notifyListeners();
    return p.principal;
  }

  // -- Borrowing -----------------------------------------------------------

  /// Applies to borrow.
  ///
  /// This used to be `requestLoan`, and it used to end with money in the
  /// wallet. It no longer does, and that is the whole change: an application
  /// carries a bank statement, three photographs of the business and two
  /// guarantors, and a person reads all of it before anything moves. What comes
  /// back is a pending row, not a loan.
  Future<LoanApplication> submitLoanApplication({
    required double principal,
    required int months,
    RepaymentFrequency frequency = RepaymentFrequency.monthly,
    required String purpose,
    required String businessName,
    required String businessAddress,
    required double monthlyIncome,
    required List<Guarantor> guarantors,
    required String bankStatementPath,
    String statementPassword = '',
    required String selfiePath,
    required List<String> businessPhotoPaths,
    required String pin,
  }) async {
    final api = _api;
    if (api != null) {
      final application = await api.applyForLoan(
        amount: principal,
        months: months,
        frequency: frequency,
        purpose: purpose,
        businessName: businessName,
        businessAddress: businessAddress,
        monthlyIncome: monthlyIncome,
        guarantors: guarantors,
        bankStatement: await _part('bankStatement', bankStatementPath),
        statementPassword: statementPassword,
        selfie: await _part('selfie', selfiePath),
        businessPhotos: [
          for (final path in businessPhotoPaths)
            await _part('businessPhotos', path),
        ],
        pin: pin,
      );

      _applications = [application, ..._applications];
      _lastError = null;
      notifyListeners();
      // Deliberately no wallet refresh: applying moves no money.
      return application;
    }

    final application = LoanApplication(
      id: _uuid.v4(),
      amount: principal,
      tenureMonths: months,
      repaymentFrequency: frequency,
      purpose: purpose,
      status: LoanApplicationStatus.pending,
      submittedAt: DateTime.now(),
      businessName: businessName,
      businessAddress: businessAddress,
      monthlyIncome: monthlyIncome,
      guarantors: guarantors,
      documentsAttached: 2 + businessPhotoPaths.length,
      customerName: _user?.fullName ?? 'Customer',
      customerRef: _user?.customerRef ?? '',
    );
    _applications.insert(0, application);
    // On a device with no server the same person is both sides of this, as
    // they are for a pay-in claim. The panel reads the same row.
    _adminApplications.insert(0, application);
    await _notify(
      NotifyKind.general,
      'Application received',
      'Your application to borrow ${principal.toStringAsFixed(0)} is with our team. '
          'Nothing has been added to your wallet yet.',
    );
    notifyListeners();
    return application;
  }

  /// Reads one file off the handset for upload.
  Future<UploadPart> _part(String field, String path) async {
    final bytes = await File(path).readAsBytes();
    return UploadPart(
      field: field,
      filename: path.split(RegExp(r'[/\\]')).last,
      bytes: bytes,
      contentType: _contentTypeFor(path),
    );
  }

  /// Every application this customer has made. Never throws: the borrow screen
  /// is still usable without the history above it.
  Future<void> refreshLoanApplications() async {
    final api = _api;
    if (api == null) return;
    try {
      _applications = await api.loanApplications();
      notifyListeners();
    } on ApiException {
      // Left as it was. An application list a minute old beats an empty one.
    }
  }

  Future<void> withdrawLoanApplication(String id) async {
    final api = _api;
    if (api != null) {
      try {
        final updated = await api.withdrawLoanApplication(id);
        _applications = [
          for (final a in _applications) if (a.id == id) updated else a,
        ];
        _lastError = null;
      } on ApiException catch (e) {
        _lastError = e.message;
      }
      notifyListeners();
      return;
    }
    _applications = [
      for (final a in _applications)
        if (a.id == id)
          a.copyWith(
            status: LoanApplicationStatus.cancelled,
            reviewedAt: DateTime.now(),
          )
        else
          a,
    ];
    notifyListeners();
  }

  /// Agrees to the terms the team changed. The application goes back to them
  /// for a decision, now priced on those terms. The server checks [pin].
  Future<bool> agreeToLoanTerms(String id, {required String pin}) async {
    final api = _api;
    if (api != null) {
      try {
        final updated = await api.agreeToLoanTerms(id, pin: pin);
        _replaceApplication(updated);
        _lastError = null;
        notifyListeners();
        return true;
      } on ApiException catch (e) {
        _lastError = e.message;
        notifyListeners();
        return false;
      }
    }
    _answerTermsLocally(id, agreed: true);
    return true;
  }

  /// Turns the changed terms down. That closes the application; nothing is
  /// lent and the customer is free to apply again.
  Future<bool> turnDownLoanTerms(String id) async {
    final api = _api;
    if (api != null) {
      try {
        final updated = await api.turnDownLoanTerms(id);
        _replaceApplication(updated);
        _lastError = null;
        notifyListeners();
        return true;
      } on ApiException catch (e) {
        _lastError = e.message;
        notifyListeners();
        return false;
      }
    }
    _answerTermsLocally(id, agreed: false);
    await _notify(
      NotifyKind.general,
      'Loan application closed',
      'You turned down the new terms, so nothing was lent. You are welcome '
          'to apply again.',
    );
    return true;
  }

  void _replaceApplication(LoanApplication updated) {
    _applications = [
      for (final a in _applications) if (a.id == updated.id) updated else a,
    ];
  }

  /// The customer's answer, on a device with no server behind it. Written to
  /// both lists, since here the panel and the customer share one.
  void _answerTermsLocally(String id, {required bool agreed}) {
    LoanApplication answer(LoanApplication a) => a.copyWith(
          status: agreed
              ? LoanApplicationStatus.pending
              : LoanApplicationStatus.termsDeclined,
          reviewedAt: agreed ? null : DateTime.now(),
          offer: agreed ? a.offer?.agree(DateTime.now()) : null,
        );
    _applications = [
      for (final a in _applications) if (a.id == id) answer(a) else a,
    ];
    _adminApplications = [
      for (final a in _adminApplications) if (a.id == id) answer(a) else a,
    ];
    notifyListeners();
  }

  Future<void> repayLoan(String loanId, double amount, {String? pin}) async {
    final api = _api;
    if (api != null) {
      try {
        await api.repayLoan(loanId, amount: amount, pin: pin ?? '');
        await _reloadLoansAndWallet();
        _lastError = null;
      } on ApiException catch (e) {
        _lastError = e.message;
        notifyListeners();
      }
      return;
    }
    final i = _loans.indexWhere((l) => l.id == loanId);
    if (i < 0) return;
    final l = _loans[i];
    final paid = amount > l.outstanding ? l.outstanding : amount;
    final nextRepaid = l.amountRepaid + paid;
    final settled = nextRepaid >= l.totalRepayable - 0.01;

    _loans[i] = l.copyWith(
      amountRepaid: nextRepaid,
      status: settled ? LoanStatus.repaid : LoanStatus.active,
    );
    await _store.saveLoans(_loans);
    await _debit(paid, TxKind.loanRepayment, 'Loan repayment');
    notifyListeners();
  }

  // -- Deciding an application ---------------------------------------------

  /// Approves and disburses. The money reaches the customer on this call.
  ///
  /// The whole panel is reloaded afterwards rather than only this row: a
  /// disbursement changes the book, the overview and the customer's balance,
  /// and a queue that ticks down while the figures beside it do not is how an
  /// admin ends up approving the same loan twice.
  Future<bool> approveLoanApplication(String id, {String? note}) async {
    final admin = _admin;
    if (admin != null) {
      try {
        await admin.approveLoanApplication(id, note: note);
        _lastError = null;
      } on ApiException catch (e) {
        _lastError = e.message;
        notifyListeners();
        return false;
      }
      await refreshAdminPanel();
      return true;
    }

    final approved = _adminApplications.firstWhere(
      (a) => a.id == id,
      orElse: () => throw StateError('No application $id'),
    );
    final loan = await _disburseLocally(
      principal: approved.hasAgreedTerms ? approved.pricedAmount : approved.amount,
      months: approved.pricedMonths,
      frequency: approved.repaymentFrequency,
      purpose: approved.purpose,
      agreed: approved.hasAgreedTerms ? approved.offer : null,
    );
    _adminApplications = [
      for (final a in _adminApplications)
        if (a.id == id)
          a.copyWith(
            status: LoanApplicationStatus.approved,
            reviewedAt: DateTime.now(),
            reviewedBy: currentAdmin?.name ?? 'Admin',
            loanId: loan.id,
          )
        else
          a,
    ];
    _applications = [
      for (final a in _applications)
        if (a.id == id)
          a.copyWith(
            status: LoanApplicationStatus.approved,
            reviewedAt: DateTime.now(),
            loanId: loan.id,
          )
        else
          a,
    ];
    notifyListeners();
    return true;
  }

  /// Writes and disburses a loan on the device.
  ///
  /// Only reached with no server behind the app. On a deployment this is the
  /// backend's job and happens inside the approval — which is why it is private
  /// and why nothing but [approveLoanApplication] calls it: a loan that can be
  /// created from anywhere is a loan that will be.
  Future<Loan> _disburseLocally({
    required double principal,
    required int months,
    RepaymentFrequency frequency = RepaymentFrequency.monthly,
    required String purpose,
    TermsOffer? agreed,
  }) async {
    final now = DateTime.now();
    final terms = settings.lending;
    // Changed terms the customer agreed to price this loan alone.
    final fee = agreed?.managementFee ?? Finance.processingFee(principal, terms);
    final count = frequency.installments(months, now);
    final loan = Loan(
      id: _uuid.v4(),
      principal: principal,
      tenureMonths: months,
      flatRate: agreed?.flatRate ?? terms.rateFor(months),
      processingFee: fee,
      purpose: purpose,
      disbursedAt: now,
      dueDate: frequency.due(now, count),
      frequency: frequency,
      installmentCount: count,
      // Priced as the server prices a loan today: whole naira, with the
      // transaction fee on every instalment.
      repaymentFeeRate: agreed?.repaymentFeeRate ?? terms.repaymentFeeRate,
      wholeNaira: true,
    );

    _loans.insert(0, loan);
    await _store.saveLoans(_loans);

    // Booked gross then netted, so the ledger shows both the loan and the fee
    // that came out of it rather than one blended figure.
    await _credit(
      principal,
      TxKind.loanDisbursement,
      'Loan disbursed - $purpose',
      counterparty: 'Kudi9ja Credit',
    );
    await _debit(
      fee,
      TxKind.fee,
      'Processing fee deducted from loan',
      counterparty: 'Kudi9ja Credit',
    );
    await _notify(
      NotifyKind.general,
      'Loan disbursed',
      '${(principal - fee).toStringAsFixed(0)} reached your wallet '
          'after the ${fee.toStringAsFixed(0)} processing fee.',
      amount: principal - fee,
    );
    return loan;
  }

  /// Declines, with a reason the customer is shown word for word.
  /// Reminds a borrower what is owed.
  ///
  /// The server sends it, logs it, and refuses outside 8am–8pm Lagos time,
  /// which the Privacy Policy commits to. The panel used only to write a local
  /// audit line saying a reminder had gone out — a record of something that
  /// never happened.
  Future<bool> remindBorrower(String loanId, {String? note}) async {
    final admin = _admin;
    if (admin == null) return false;
    try {
      await admin.remindBorrower(loanId, note: note);
      _lastError = null;
    } on ApiException catch (e) {
      _lastError = e.message;
      notifyListeners();
      return false;
    }
    await refreshAdminPanel();
    return true;
  }

  /// Changes the amount, rate, fees or months and sends them to the customer.
  ///
  /// Rates are fractions here, as everywhere in the app: 0.3 for 30%. Returns
  /// the application as it now stands, or null with [lastError] set when the
  /// server refused — terms identical to what it is priced on, say.
  Future<LoanApplication?> offerLoanApplicationTerms(
    String id, {
    required double amount,
    required int months,
    required double flatRate,
    required double managementFee,
    required double repaymentFeeRate,
    String note = '',
  }) async {
    final admin = _admin;
    if (admin != null) {
      try {
        final updated = await admin.offerLoanApplicationTerms(
          id,
          amount: amount,
          months: months,
          // Percentages on the wire, as an admin types them.
          interestRatePct: _pct(flatRate),
          managementFee: managementFee,
          transactionFeePct: _pct(repaymentFeeRate),
          note: note.trim().isEmpty ? null : note.trim(),
        );
        _lastError = null;
        await refreshAdminPanel();
        return updated;
      } on ApiException catch (e) {
        _lastError = e.message;
        notifyListeners();
        return null;
      }
    }

    final offer = TermsOffer(
      amount: amount,
      months: months,
      flatRate: flatRate,
      managementFee: managementFee,
      repaymentFeeRate: repaymentFeeRate,
      note: note.trim(),
      offeredAt: DateTime.now(),
      offeredBy: currentAdmin?.name ?? 'Admin',
    );
    LoanApplication offered(LoanApplication a) =>
        a.copyWith(status: LoanApplicationStatus.offered, offer: offer);
    LoanApplication? result;
    _adminApplications = [
      for (final a in _adminApplications)
        if (a.id == id) result = offered(a) else a,
    ];
    _applications = [
      for (final a in _applications) if (a.id == id) offered(a) else a,
    ];
    await _notify(
      NotifyKind.general,
      'New terms for your loan application',
      'We have reviewed your application and can offer it on changed terms. '
          'Open Loans to agree to them or turn them down. Nothing is lent '
          'until you agree.',
    );
    notifyListeners();
    return result;
  }

  /// A fraction as the percentage an admin would type, without float dust:
  /// 0.175 is 17.5, not 17.499999999999996.
  static double _pct(double fraction) =>
      (fraction * 1000000).roundToDouble() / 10000;

  Future<bool> rejectLoanApplication(String id, String reason) async {
    final admin = _admin;
    if (admin != null) {
      try {
        await admin.rejectLoanApplication(id, reason);
        _lastError = null;
      } on ApiException catch (e) {
        _lastError = e.message;
        notifyListeners();
        return false;
      }
      await refreshAdminPanel();
      return true;
    }

    _adminApplications = [
      for (final a in _adminApplications)
        if (a.id == id)
          a.copyWith(
            status: LoanApplicationStatus.rejected,
            reviewedAt: DateTime.now(),
            reviewedBy: currentAdmin?.name ?? 'Admin',
            rejectionReason: reason,
          )
        else
          a,
    ];
    _applications = [
      for (final a in _applications)
        if (a.id == id)
          a.copyWith(
            status: LoanApplicationStatus.rejected,
            reviewedAt: DateTime.now(),
            rejectionReason: reason,
          )
        else
          a,
    ];
    await _notify(
      NotifyKind.general,
      'Loan application declined',
      'We could not approve your application. $reason',
    );
    notifyListeners();
    return true;
  }

  /// One application in full, with signed links to its documents.
  ///
  /// Fetched on demand rather than with the queue: signing a link to every
  /// customer's bank statement because somebody scrolled past their row is
  /// exactly what the signing is meant to prevent.
  Future<LoanApplication?> loadLoanApplication(String id) async {
    final admin = _admin;
    if (admin == null) {
      for (final a in _adminApplications) {
        if (a.id == id) return a;
      }
      return null;
    }
    try {
      return await admin.loanApplication(id);
    } on ApiException catch (e) {
      _lastError = e.message;
      notifyListeners();
      return null;
    }
  }

  // ── Notifications ───────────────────────────────────────────────────────
  Future<void> _notify(
    NotifyKind kind,
    String title,
    String body, {
    double? amount,
  }) async {
    _notifications.insert(
      0,
      AppNotification(
        id: _uuid.v4(),
        kind: kind,
        title: title,
        body: body,
        date: DateTime.now(),
        amount: amount,
      ),
    );
    if (_notifications.length > 60) {
      _notifications = _notifications.sublist(0, 60);
    }
    await _store.saveNotifications(_notifications);
  }

  /// Re-reads the notification list on its own. Never throws: the list a
  /// minute old is still worth showing.
  Future<void> refreshNotifications() async {
    final api = _api;
    if (api == null) return;
    try {
      _notifications = (await api.notifications(size: 100)).items;
      await _store.saveNotifications(_notifications);
      notifyListeners();
    } on ApiException {
      // Left as it was.
    }
  }

  Future<void> markNotificationsRead() async {
    final api = _api;
    if (api != null) {
      try {
        await api.markNotificationsRead();
        _notifications = [for (final n in _notifications) n.copyWith(read: true)];
        await _store.saveNotifications(_notifications);
      } on ApiException catch (e) {
        _lastError = _describe(e);
      }
      notifyListeners();
      return;
    }

    _notifications = _notifications.map((n) => n.copyWith(read: true)).toList();
    await _store.saveNotifications(_notifications);
    notifyListeners();
  }

  Future<void> clearNotifications() async {
    final api = _api;
    if (api != null) {
      try {
        await api.clearNotifications();
        _notifications = [];
        await _store.saveNotifications(_notifications);
      } on ApiException catch (e) {
        _lastError = _describe(e);
      }
      notifyListeners();
      return;
    }

    _notifications = [];
    await _store.saveNotifications(_notifications);
    notifyListeners();
  }

  // ── Thrift circles (ajo) ────────────────────────────────────────────────
  Future<ThriftCircle> createCircle({
    required String name,
    required String emoji,
    required double contribution,
    required AutoFrequency frequency,
    required List<ThriftMember> members,
    String? pin,
  }) async {
    final api = _api;
    if (api != null) {
      // Members go by customer reference, and the server checks each one is a
      // real account. A circle built around people who do not exist collects
      // nothing from them and pays the pot out anyway.
      final circle = await api.createCircle(
        name: name,
        contribution: contribution,
        frequency: frequency.name.toUpperCase(),
        memberRefs: [
          for (final m in members)
            if (!m.isMe && m.customerRef.isNotEmpty) m.customerRef,
        ],
        emoji: emoji,
        pin: pin ?? '',
      );
      _circles = [circle, ..._circles.where((c) => c.id != circle.id)];
      await _store.saveCircles(_circles);
      await _refreshWallet();
      _lastError = null;
      notifyListeners();
      return circle;
    }
    final circle = ThriftCircle(
      id: _uuid.v4(),
      name: name,
      emoji: emoji,
      contribution: contribution,
      frequency: frequency,
      members: members,
      startDate: DateTime.now(),
      createdByMe: true,
      inviteCode: SecurityService.reference('AJO'),
    );
    _circles.insert(0, circle);
    await _store.saveCircles(_circles);
    await _notify(
      NotifyKind.thrift,
      'Circle created',
      '"$name" is live with ${members.length} members. Share your invite code to fill it up.',
    );
    notifyListeners();
    return circle;
  }

  /// Pays this user's contribution into the current round.
  Future<void> contributeToCircle(String circleId, {String? pin}) async {
    final api = _api;
    if (api != null) {
      try {
        await api.contributeToCircle(circleId, pin: pin ?? '');
        await _reloadCirclesAndWallet();
        _lastError = null;
      } on ApiException catch (e) {
        _lastError = e.message;
        notifyListeners();
      }
      return;
    }
    final i = _circles.indexWhere((c) => c.id == circleId);
    if (i < 0) return;
    final c = _circles[i];
    if (c.hasPaidThisRound) return;

    await _debit(
      c.contribution,
      TxKind.savingsLock,
      'Contribution to "${c.name}" — round ${c.currentRound}',
      counterparty: c.name,
    );

    _circles[i] = c.copyWith(roundsPaid: [...c.roundsPaid, c.currentRound]);
    await _store.saveCircles(_circles);
    await _notify(
      NotifyKind.thrift,
      'Contribution received',
      'Round ${c.currentRound} of "${c.name}" is settled on your side.',
      amount: c.contribution,
    );
    notifyListeners();
  }

  /// Advances the rotation. When it is this user's turn, the pot is paid out.
  Future<double> advanceCircle(String circleId, {String? pin}) async {
    final api = _api;
    if (api != null) {
      try {
        final result = await api.collectCirclePot(circleId, pin: pin ?? '');
        await _reloadCirclesAndWallet();
        _lastError = null;
        return (result['payout'] as num?)?.toDouble() ?? 0;
      } on ApiException catch (e) {
        _lastError = e.message;
        notifyListeners();
        return 0;
      }
    }
    final i = _circles.indexWhere((c) => c.id == circleId);
    if (i < 0) return 0;
    final c = _circles[i];
    if (c.isComplete) return 0;

    var payout = 0.0;
    if (c.currentRound == c.myRound) {
      payout = c.potSize;
      await _credit(
        payout,
        TxKind.savingsRelease,
        'Payout from "${c.name}" — your turn',
        counterparty: c.name,
      );
      await _notify(
        NotifyKind.thrift,
        'You collected the pot',
        '${payout.toStringAsFixed(0)} from "${c.name}" is in your wallet.',
        amount: payout,
      );
    }

    _circles[i] = c.copyWith(currentRound: c.currentRound + 1);
    await _store.saveCircles(_circles);
    notifyListeners();
    return payout;
  }

  Future<void> leaveCircle(String circleId) async {
    final api = _api;
    if (api != null) {
      try {
        await api.leaveCircle(circleId);
        await _reloadCirclesAndWallet();
        _lastError = null;
      } on ApiException catch (e) {
        _lastError = e.message;
        notifyListeners();
      }
      return;
    }
    _circles.removeWhere((c) => c.id == circleId);
    await _store.saveCircles(_circles);
    notifyListeners();
  }

  // ── Loan servicing ──────────────────────────────────────────────────────
  Future<void> setAutoDebit(bool on) async {
    _autoDebit = on;
    await _store.setAutoDebit(on);
    notifyListeners();
    if (_api != null) {
      try {
        // It is the server that pulls instalments from the wallet, so a
        // preference it never hears about does nothing at all.
        await _api.updateProfile(autoDebit: on);
      } on ApiException catch (e) {
        _lastError = e.message;
        notifyListeners();
      }
    }
  }

  /// Clears a loan ahead of schedule, from the wallet.
  ///
  /// It costs exactly what is still owed. Paying early once earned back part
  /// of the interest; it no longer does, and `rebate` is only ever non-zero
  /// for a server that still grants one.
  Future<({double paid, double rebate})> payOffEarly(
    String loanId, {
    String? pin,
  }) async {
    final api = _api;
    if (api != null) {
      try {
        final result = await api.settleLoan(loanId, pin: pin ?? '');
        await _reloadLoansAndWallet();
        _lastError = null;
        return (
          paid: (result['amountPaid'] as num?)?.toDouble() ?? 0,
          rebate: (result['rebate'] as num?)?.toDouble() ?? 0,
        );
      } on ApiException catch (e) {
        _lastError = e.message;
        notifyListeners();
        return (paid: 0.0, rebate: 0.0);
      }
    }
    final i = _loans.indexWhere((l) => l.id == loanId);
    if (i < 0) return (paid: 0.0, rebate: 0.0);

    final l = _loans[i];
    final due = l.outstanding;

    _loans[i] = l.copyWith(
      amountRepaid: l.totalRepayable,
      status: LoanStatus.repaid,
    );
    await _store.saveLoans(_loans);
    await _debit(due, TxKind.loanRepayment, 'Early settlement — ${l.purpose} loan');
    await _notify(
      NotifyKind.repaymentPaid,
      'Loan settled early',
      'You cleared your ${l.purpose} loan.',
      amount: due,
    );
    notifyListeners();
    return (paid: due, rebate: 0.0);
  }

  // ── Paystack ────────────────────────────────────────────────────────────

  /// Opens a Paystack checkout for money into the wallet, or onto a loan.
  ///
  /// Moves nothing. The customer pays on Paystack's own page, and
  /// [confirmPaystack] is what asks the server — which asks Paystack — whether
  /// the money arrived.
  Future<PaystackCheckout> startPaystack({
    required double amount,
    DepositPurpose purpose = DepositPurpose.wallet,
    String? loanId,
  }) async {
    final api = _api;
    if (api == null) {
      throw ApiException(
        code: ApiErrorCode.featureDisabled,
        message: 'Paying in needs a connection to Kudi9ja.',
      );
    }
    return api.startPaystack(
      amount: amount,
      purpose: purpose,
      loanId: purpose == DepositPurpose.loanRepayment ? loanId : null,
      callbackUrl: AppConfig.paystackCallbackUrl,
    );
  }

  /// Back from checkout. Credits once if Paystack says it succeeded, and
  /// brings the wallet and loans up to date when it has.
  Future<PaystackPayment> confirmPaystack(String reference) async {
    final api = _api;
    if (api == null) {
      throw ApiException(
        code: ApiErrorCode.network,
        message: 'We could not reach Kudi9ja to confirm the payment.',
      );
    }
    final payment = await api.confirmPaystack(reference);
    if (payment.credited) await _reloadLoansAndWallet();
    return payment;
  }

  // ── Help and complaints ─────────────────────────────────────────────────

  List<SupportConversation> _supportConversations = [];
  List<SupportConversation> get supportConversations =>
      List.unmodifiable(_supportConversations);

  /// Replies from the team this customer has not read yet.
  int _supportUnread = 0;
  int get supportUnread => _supportUnread;

  /// The thread open on screen, kept current by the live stream.
  SupportThread? _openThread;
  SupportThread? get openThread => _openThread;

  /// Who is typing in which conversation, until when.
  final Map<String, ({String name, DateTime until})> _typing = {};

  /// The name of whoever is typing in [conversationId] right now, if anyone.
  String? typingIn(String conversationId) {
    final t = _typing[conversationId];
    return t != null && t.until.isAfter(DateTime.now()) ? t.name : null;
  }

  StreamSubscription<SupportEvent>? _supportLive;

  /// How many screens want the stream open. A thread opened from the list is
  /// two holders; the stream closes when the last one leaves.
  int _supportLiveHolders = 0;
  bool get _supportLiveWanted => _supportLiveHolders > 0;
  Duration _supportRetry = const Duration(seconds: 2);

  /// Holds the event stream open while a help screen is showing, so replies
  /// arrive the moment they are written. Reconnects with a growing pause if
  /// it drops, and catches up on anything missed when it does. Every call is
  /// matched by one to [releaseSupportLive].
  void holdSupportLive({bool staff = false}) {
    _supportLiveHolders++;
    startSupportLive(staff: staff);
  }

  void releaseSupportLive() {
    if (_supportLiveHolders > 0) _supportLiveHolders--;
    if (_supportLiveHolders == 0) {
      unawaited(_supportLive?.cancel());
      _supportLive = null;
    }
  }

  void startSupportLive({bool staff = false}) {
    if (!_supportLiveWanted || _supportLive != null) return;
    final events = staff ? _admin?.supportEvents() : _api?.supportEvents();
    if (events == null) return;
    _supportLive = events.listen(
      (e) {
        _supportRetry = const Duration(seconds: 2);
        _applySupportEvent(e, staff: staff);
      },
      onError: (_) => _supportStreamEnded(staff),
      onDone: () => _supportStreamEnded(staff),
      cancelOnError: true,
    );
  }

  /// Closes the stream outright — on lock and sign-out — whoever holds it.
  void stopSupportLive() {
    _supportLiveHolders = 0;
    unawaited(_supportLive?.cancel());
    _supportLive = null;
  }

  void _supportStreamEnded(bool staff) {
    _supportLive = null;
    if (!_supportLiveWanted || _stage != AuthStage.unlocked) return;
    final pause = _supportRetry;
    _supportRetry = Duration(
        seconds: (_supportRetry.inSeconds * 2).clamp(2, 30));
    Future<void>.delayed(pause, () async {
      if (!_supportLiveWanted) return;
      // Whatever was said while the stream was down.
      if (staff) {
        _supportStaffChanged++;
        notifyListeners();
      } else {
        await refreshSupport();
      }
      final open = _openThread;
      if (open != null) unawaited(loadSupportThread(open.conversation.id, staff: staff));
      startSupportLive(staff: staff);
    });
  }

  /// Bumped whenever the staff queue changed underneath the panel, so the
  /// queue screen knows to read it again.
  int _supportStaffChanged = 0;
  int get supportStaffChanged => _supportStaffChanged;

  void _applySupportEvent(SupportEvent e, {required bool staff}) {
    switch (e) {
      case SupportTypingEvent():
        _typing[e.conversationId] = (
          name: e.name.isEmpty ? 'Someone' : e.name,
          until: DateTime.now().add(const Duration(milliseconds: 4500)),
        );
        notifyListeners();
        // Draw the indicator away again once it has run out.
        Future<void>.delayed(const Duration(milliseconds: 4600), notifyListeners);
        return;
      case SupportMessageEvent():
        _typing.remove(e.conversation.id);
        final open = _openThread;
        if (open != null && open.conversation.id == e.conversation.id) {
          _openThread = open.withMessage(e.message, e.conversation);
        }
        _upsertConversation(e.conversation);
      case SupportConversationEvent():
        final open = _openThread;
        if (open != null && open.conversation.id == e.conversation.id) {
          _openThread = SupportThread(conversation: e.conversation, messages: open.messages);
        }
        _upsertConversation(e.conversation);
    }
    if (staff) {
      _supportStaffChanged++;
    } else {
      _supportUnread = _supportConversations.fold(0, (sum, c) => sum + c.unread);
    }
    notifyListeners();
  }

  void _upsertConversation(SupportConversation c) {
    _supportConversations = [
      c,
      ..._supportConversations.where((o) => o.id != c.id),
    ]..sort((a, b) => b.lastMessageAt.compareTo(a.lastMessageAt));
  }

  /// Re-reads this customer's conversations. Never throws.
  Future<void> refreshSupport() async {
    final api = _api;
    if (api == null) return;
    try {
      _supportConversations = await api.supportConversations();
      _supportUnread = _supportConversations.fold(0, (sum, c) => sum + c.unread);
      notifyListeners();
    } on ApiException catch (e) {
      _lastError = e.message;
      notifyListeners();
    }
  }

  /// Opens a thread on screen and marks it read. Null if it could not be read.
  Future<SupportThread?> loadSupportThread(String id, {bool staff = false}) async {
    try {
      final thread = staff
          ? await _admin?.supportThread(id)
          : await _api?.supportThread(id);
      if (thread == null) return null;
      _openThread = thread;
      if (!staff) {
        _upsertConversation(thread.conversation);
        _supportUnread = _supportConversations.fold(0, (sum, c) => sum + c.unread);
      }
      notifyListeners();
      return thread;
    } on ApiException catch (e) {
      _lastError = e.message;
      notifyListeners();
      return null;
    }
  }

  void closeSupportThread() => _openThread = null;

  /// Starts a conversation. Returns the thread, or throws with the server's
  /// reason.
  Future<SupportThread> openSupportConversation({
    required SupportKind kind,
    required String category,
    required String subject,
    required String message,
  }) async {
    final api = _api;
    if (api == null) {
      throw ApiException(
        code: ApiErrorCode.network,
        message: 'Help and complaints needs a connection to Kudi9ja.',
      );
    }
    final thread = await api.openSupportConversation(
      kind: kind,
      category: category,
      subject: subject,
      message: message,
    );
    _openThread = thread;
    _upsertConversation(thread.conversation);
    notifyListeners();
    return thread;
  }

  /// Writes in the open conversation — text, a file, or both. Returns null,
  /// or what to tell the person writing.
  Future<String?> sendSupportMessage(
    String conversationId, {
    String body = '',
    List<int>? fileBytes,
    String? filename,
    String? contentType,
    bool staff = false,
  }) async {
    try {
      SupportMessage? message;
      if (fileBytes != null && filename != null) {
        message = staff
            ? await _admin?.supportAttach(conversationId,
                bytes: fileBytes, filename: filename, contentType: contentType, body: body)
            : await _api?.sendSupportAttachment(conversationId,
                bytes: fileBytes, filename: filename, contentType: contentType, body: body);
      } else {
        message = staff
            ? await _admin?.supportReply(conversationId, body)
            : await _api?.sendSupportMessage(conversationId, body);
      }
      if (message == null) return 'You are offline. Try again when connected.';
      final open = _openThread;
      if (open != null && open.conversation.id == conversationId) {
        _openThread = open.withMessage(message);
      }
      notifyListeners();
      return null;
    } on ApiException catch (e) {
      return e.message;
    }
  }

  /// Says the person is typing. Throttled by the caller; never throws.
  void supportTyping(String conversationId, {bool staff = false}) {
    if (staff) {
      unawaited(_admin?.supportTyping(conversationId));
    } else {
      unawaited(_api?.supportTyping(conversationId));
    }
  }

  /// Marks a conversation sorted, from the customer's side.
  Future<String?> resolveSupportConversation(String id) async {
    final api = _api;
    if (api == null) return 'You are offline. Try again when connected.';
    try {
      final c = await api.resolveSupportConversation(id);
      _upsertConversation(c);
      final open = _openThread;
      if (open != null && open.conversation.id == id) {
        _openThread = SupportThread(conversation: c, messages: open.messages);
      }
      notifyListeners();
      return null;
    } on ApiException catch (e) {
      return e.message;
    }
  }

  /// Replaces the open thread's conversation after the team acted on it.
  void applySupportConversation(SupportConversation c) {
    final open = _openThread;
    if (open != null && open.conversation.id == c.id) {
      _openThread = SupportThread(conversation: c, messages: open.messages);
    }
    _supportStaffChanged++;
    notifyListeners();
  }

  /// Fetches a file from a conversation or a loan with this session.
  Future<DownloadedFile> download(String url) {
    final api = _api;
    if (api == null) {
      throw ApiException(
        code: ApiErrorCode.network,
        message: 'Opening a file needs a connection to Kudi9ja.',
      );
    }
    return api.client.download(url);
  }

  // ── Signed agreements ───────────────────────────────────────────────────

  /// The signatures this customer gave, with the image — their own copy.
  Future<List<SignatureRecord>> loadMySignatures() async {
    final api = _api;
    if (api == null) return const [];
    try {
      return await api.mySignatures();
    } on ApiException catch (e) {
      _lastError = e.message;
      notifyListeners();
      return const [];
    }
  }

  // ── Admin ───────────────────────────────────────────────────────────────

  /// The panel's half of the server, for the screens that read and act on
  /// it directly — groups, officers, paper loans, repayments, support,
  /// reports. Null with no server. Every call is authorised again
  /// server-side, per action.
  AdminApi? get adminApi => _admin;

  List<AdminUser> get admins =>
      List.unmodifiable(_admins..sort((a, b) => a.role.index - b.role.index));

  List<AuditEntry> get auditLog =>
      List.unmodifiable(_audit..sort((a, b) => b.date.compareTo(a.date)));

  PlatformSettings get platformSettings => settings;

  /// The admin record matching the signed-in account, if there is one.
  AdminUser? get currentAdmin {
    final email = _user?.email.toLowerCase();
    if (email == null) return null;
    for (final a in _admins) {
      if (a.email.toLowerCase() == email && a.active) return a;
    }
    return null;
  }

  /// Drives the "Go to admin" entry point on the dashboard.
  /// Whether to show the way into the admin panel.
  ///
  /// Online this is the server's answer, and it decides nothing else: every
  /// admin request is authorised again server-side, so hiding or showing the
  /// entrance grants no access by itself.
  bool get isAdmin => isOnline ? _isAdminOnServer : currentAdmin != null;

  /// What this admin may do.
  ///
  /// Online the server's answer, which is also the one enforced. The panel uses
  /// it to hide controls a person cannot use; hiding a button has never stopped
  /// anybody, which is why the server checks again on every call.
  ///
  /// The fallback is only reached before the server has answered at all. It
  /// used to be reached on every sign-in — the session said whether the panel
  /// was allowed but not what it allowed — so an owner read "Signed in as
  /// Viewer" on their own dashboard until they had opened the panel once and
  /// come back. The role now arrives with the session.
  AdminRole get adminRole => isOnline
      ? (_serverAdminRole ?? AdminRole.viewer)
      : (currentAdmin?.role ?? AdminRole.viewer);

  /// The first account opened on a device becomes the owner, so the panel is
  /// reachable at all. Every later admin is added from inside it.
  /// Grants owner access if this is the account deployment configuration
  /// names, and there is no owner yet.
  ///
  /// Panel access is never earned by signing up first. The device build used to
  /// make the first account on the phone an owner, which is a development
  /// affordance and indefensible on a server: there the first account is a
  /// stranger. So the first owner is *named* instead, and if configuration
  /// names nobody — which is the default — no owner is ever created here and
  /// the panel has to be seeded deliberately.
  ///
  /// **Seam:** the server does this in `AdminBootstrapService` when an account
  /// is opened, and reports the result on `GET /api/v1/me` as `admin`.
  Future<void> _grantBootstrapOwnerIfConfigured(AppUser user) async {
    final configured = AppConfig.bootstrapOwnerEmail.trim().toLowerCase();
    if (configured.isEmpty) return;
    if (configured != user.email.trim().toLowerCase()) return;
    if (_admins.any((a) => a.role == AdminRole.owner && a.active)) return;

    _admins = [
      ..._admins,
      AdminUser(
        id: _uuid.v4(),
        name: user.fullName,
        email: user.email,
        phone: user.phone,
        role: AdminRole.owner,
        addedAt: DateTime.now(),
        addedBy: 'System (bootstrap owner from deployment configuration)',
      ),
    ];
    await _store.saveAdmins(_admins);
    await _log(
      AuditCategory.team,
      'Owner provisioned',
      '${user.fullName} (${user.email}) was granted owner access as the '
          'bootstrap owner named in deployment configuration.',
    );
  }

  /// Panel access is granted by an owner, never earned by signing up first.
  ///
  /// The device build used to make the first account on the phone an owner,
  /// which is a development affordance and indefensible on a server: there the
  /// first account is a stranger. The server names the first owner in
  /// deployment configuration and grants it when that email opens an account.
  ///
  /// Nothing replaces it here, so a fresh install has no admin at all until
  /// the server says otherwise — which is the correct answer.

  Future<void> _log(
    AuditCategory category,
    String action,
    String detail,
  ) async {
    _audit.insert(
      0,
      AuditEntry(
        id: _uuid.v4(),
        actor: _user?.fullName ?? 'System',
        action: action,
        detail: detail,
        date: DateTime.now(),
        category: category,
      ),
    );
    if (_audit.length > 200) _audit = _audit.sublist(0, 200);
    await _store.saveAudit(_audit);
  }

  /// Grants panel access to an email address.
  /// Grants panel access to an account that already exists.
  ///
  /// Membership is keyed on the **email address** and nothing else: access is
  /// matched on it at every sign-in, so it is the only field that decides
  /// anything. The name and phone are copied off the chosen account for the
  /// team list to show — never typed, so an owner cannot grant access to an
  /// address nobody holds by mistyping it.
  Future<({bool ok, String message})> addAdmin({
    required CustomerRecord customer,
    required AdminRole role,
  }) async {
    final clean = customer.email.trim().toLowerCase();
    if (clean.isEmpty) {
      return (ok: false, message: 'That account has no email address.');
    }

    // Online the grant is the server's to make, and only the server's: it is
    // what the panel entrance is checked against at that person's next
    // request. This method used to stop at the local list below, report
    // success, and leave nothing on the server — so the new admin saw no
    // panel, and the next refresh of the team list quietly dropped them.
    final admin = _admin;
    if (admin != null) {
      try {
        final granted = await admin.grantAccess(
          email: clean,
          role: role.name.toUpperCase(),
        );
        await refreshAdminPanel();
        return (
          ok: true,
          message: '${granted.name} now has ${granted.role.label} access.',
        );
      } on ApiException catch (e) {
        // "No account uses that email", "already has access", "only an
        // owner may" — each comes back worded for the person reading it.
        return (ok: false, message: e.message);
      }
    }

    if (_admins.any((a) => a.email.toLowerCase() == clean)) {
      return (ok: false, message: 'That email already has panel access.');
    }
    if (!adminRole.canManageTeam) {
      return (ok: false, message: 'Only an owner can add admins.');
    }

    _admins.add(
      AdminUser(
        id: _uuid.v4(),
        name: customer.fullName.trim().isEmpty
            ? clean
            : customer.fullName.trim(),
        email: clean,
        phone: customer.phone.trim(),
        role: role,
        addedAt: DateTime.now(),
        addedBy: _user?.fullName ?? 'Unknown',
      ),
    );
    await _store.saveAdmins(_admins);
    await _log(
      AuditCategory.team,
      'Admin added',
      '$clean was granted ${role.label} access.',
    );
    notifyListeners();
    return (ok: true, message: '$clean now has ${role.label} access.');
  }

  Future<void> changeAdminRole(String id, AdminRole role) async {
    final admin = _admin;
    if (admin != null) {
      try {
        await admin.changeRole(id, role.name.toUpperCase());
        await refreshAdminPanel();
      } on ApiException catch (e) {
        _lastError = e.message;
        notifyListeners();
      }
      return;
    }
    final i = _admins.indexWhere((a) => a.id == id);
    if (i < 0 || !adminRole.canManageTeam) return;
    // Demoting yourself would drop the permission that allows the change to
    // be reversed, so your own role is only movable by another owner.
    if (_admins[i].id == currentAdmin?.id) return;
    final before = _admins[i];
    _admins[i] = before.copyWith(role: role);
    await _store.saveAdmins(_admins);
    await _log(
      AuditCategory.team,
      'Role changed',
      '${before.name} moved from ${before.role.label} to ${role.label}.',
    );
    notifyListeners();
  }

  Future<void> setAdminActive(String id, bool active) async {
    final admin = _admin;
    if (admin != null) {
      try {
        await admin.setActive(id, active);
        await refreshAdminPanel();
      } on ApiException catch (e) {
        _lastError = e.message;
        notifyListeners();
      }
      return;
    }
    final i = _admins.indexWhere((a) => a.id == id);
    if (i < 0 || !adminRole.canManageTeam) return;
    // Suspending yourself would revoke the very permission needed to undo it,
    // so self-suspension is refused outright.
    if (_admins[i].id == currentAdmin?.id) return;
    _admins[i] = _admins[i].copyWith(active: active);
    await _store.saveAdmins(_admins);
    await _log(
      AuditCategory.team,
      active ? 'Access restored' : 'Access suspended',
      '${_admins[i].name} was ${active ? 'reinstated' : 'suspended'}.',
    );
    notifyListeners();
  }

  Future<({bool ok, String message})> removeAdmin(String id) async {
    final admin = _admin;
    if (admin != null) {
      try {
        await admin.revokeAccess(id);
        await refreshAdminPanel();
        return (ok: true, message: 'Panel access removed.');
      } on ApiException catch (e) {
        // The server refuses to remove the last owner, and refuses to let an
        // admin lock themselves out. Both come back with a message that says
        // which, so it is passed through rather than replaced.
        return (ok: false, message: e.message);
      }
    }
    final i = _admins.indexWhere((a) => a.id == id);
    if (i < 0) return (ok: false, message: 'Admin not found.');
    if (!adminRole.canManageTeam) {
      return (ok: false, message: 'Only an owner can remove admins.');
    }
    final target = _admins[i];
    if (target.id == currentAdmin?.id) {
      return (
        ok: false,
        message: 'You cannot remove your own access from inside the panel.',
      );
    }
    if (target.role == AdminRole.owner &&
        _admins.where((a) => a.role == AdminRole.owner).length == 1) {
      return (
        ok: false,
        message: 'You cannot remove the last owner — promote someone first.',
      );
    }

    _admins.removeAt(i);
    await _store.saveAdmins(_admins);
    await _log(
      AuditCategory.team,
      'Admin removed',
      '${target.name} (${target.email}) lost panel access.',
    );
    notifyListeners();
    return (ok: true, message: '${target.name} no longer has access.');
  }

  /// Persists a settings change and records exactly what moved.
  /// The version of the settings this app last read from the server.
  ///
  /// Sent back on a save so the server can refuse it if somebody else changed
  /// the rate card in the meantime. Two admins editing at once is not exotic —
  /// it is a Monday morning — and the loser of that race would otherwise
  /// silently undo the winner's change.
  int _settingsVersion = 0;

  Future<void> updatePlatformSettings(
    PlatformSettings next,
    List<String> changes,
  ) async {
    final admin = _admin;
    if (admin != null) {
      // Read the live settings first, then lay this app's fields over them.
      //
      // Sending only what the app knows about would wipe anything it does not.
      // The server already has a field the app has never heard of —
      // loanCancellationHours, the window a borrower may cancel in — and a save
      // that omitted it would quietly set it to nothing, taking the
      // cancellation window with it. Overlaying rather than replacing means a
      // field the app cannot edit is a field it cannot destroy, today or after
      // the next server release.
      final current = await admin.settings();
      final live = Map<String, dynamic>.from(
          (current['settings'] as Map?)?.cast<String, dynamic>() ?? current);

      final version = live.remove('version');
      live.remove('createdAt');
      live.remove('createdBy');
      // The version this screen was drawn from, when it was drawn from the
      // server; otherwise the one just read. Checking against the version
      // just read would let a screen loaded an hour ago overwrite whatever a
      // colleague saved since without either of them knowing.
      if (_settingsVersion == 0 && version is num) {
        _settingsVersion = version.toInt();
      }

      final draft = next.toJson()..remove('version');

      // Saved before it is applied. Applying first and only then trying to save
      // is how a rejected change still appears to have worked — and every rate
      // on this screen is a price a real customer will be charged.
      final saved = await admin.saveSettings(
        expectedVersion: _settingsVersion,
        settings: {...live, ...draft},
      );
      final savedVersion =
          saved['version'] ?? (saved['settings'] as Map?)?['version'];
      if (savedVersion is num) _settingsVersion = savedVersion.toInt();

      final applied = next.copyWith(version: _settingsVersion);
      applySettings(applied);
      await _store.savePlatformSettings(applied);
      _lastError = null;
      notifyListeners();
      return;
    }

    applySettings(next);
    await _store.savePlatformSettings(next);
    if (changes.isNotEmpty) {
      await _log(
        AuditCategory.settings,
        'Settings updated',
        changes.join(' • '),
      );
    }
    notifyListeners();
  }

  Future<void> logAdminAction(
    AuditCategory category,
    String action,
    String detail,
  ) async {
    // Online the server writes the audit trail itself, as part of the action it
    // is recording. Adding an entry here as well would put a line in the log
    // that no server-side action backs — and an audit trail is only worth
    // anything if every line in it is true.
    if (isOnline) return;
    await _log(category, action, detail);
    notifyListeners();
  }

  // ── Admin: customer view ────────────────────────────────────────────────
  /// The account on this device, expressed as an admin customer record.
  CustomerRecord? get thisDeviceCustomer {
    final u = _user;
    if (u == null) return null;
    return CustomerRecord(
      id: u.id,
      fullName: u.fullName,
      email: u.email,
      phone: u.phone,
      accountNumber: u.customerRef,
      joinedAt: u.createdAt,
      balance: _balance,
      totalSaved: totalSaved,
      totalOwed: totalOwed,
      interestPaid: totalInterestEarned,
      plansCount: _plans.length,
      loansCount: _loans.length,
      state: u.state,
      bvn: u.bvn,
      nin: u.nin,
      address: u.address,
      gender: u.gender,
      dateOfBirth: u.dateOfBirth,
      verified: u.kycTier == KycTier.tier2,
      isThisDevice: true,
    );
  }

  /// Every customer the panel can see.
  ///
  /// Device-local, so today that is the one account on this phone. Against the
  /// server this is a page of `GET /api/v1/admin/customers`, which searches on
  /// name, email, phone or customer reference.
  ///
  /// There are deliberately no illustrative rows here. Fabricated customers in
  /// a panel that also freezes accounts and approves payments are a standing
  /// invitation to act on one by mistake.
  /// Every customer the panel can see.
  ///
  /// Offline this is only the account on this device, because there is nowhere
  /// else to learn about anybody — the panel used to invent no one, and still
  /// does not. Online it is what the server returns.
  List<CustomerRecord> get customers => isOnline
      ? List.unmodifiable(_serverCustomers.map(_withBookDebt))
      : [if (thisDeviceCustomer != null) thisDeviceCustomer!];

  /// Fills a customer row in from the lending book already in hand, so the
  /// list can say what somebody owes. Without this every row reads "no debt",
  /// because the list endpoint carries a wallet balance and nothing else.
  CustomerRecord _withBookDebt(CustomerRecord c) {
    final theirs = _bookLoans.where((l) => l.customerId == c.id && l.isOpen);
    if (theirs.isEmpty) return c;
    return c.withDebt(
      owed: theirs.fold(0.0, (s, l) => s + l.outstanding),
      loans: theirs.length,
    );
  }

  // ── Admin: platform metrics ─────────────────────────────────────────────
  /// Book-wide figures across every customer the panel can see.
  ({
    int customers,
    double deposits,
    double saved,
    double lent,
    double interestPaid,
    double interestCharged,
    double feesCharged,
    int activePlans,
    int activeLoans,
    double overdue,
  })
  get platformMetrics {
    // The server counts the whole book. The app used to add these up from a
    // page of customer rows, which carry a wallet balance and nothing else —
    // so every savings and lending figure on this screen was zero however much
    // the company had lent, and no amount of refreshing would change it.
    final book = _book;
    if (book != null) {
      return (
        customers: book.customers,
        deposits: book.fundsHeld,
        saved: book.saved,
        lent: book.lent,
        interestPaid: book.interestPaid,
        interestCharged: book.interestCharged,
        feesCharged: book.feesCharged,
        activePlans: book.activePlans,
        activeLoans: book.activeLoans,
        overdue: book.overdue,
      );
    }

    // No server: the demo account on this device is the whole platform.
    final all = customers;
    return (
      customers: all.length,
      deposits: all.fold(0.0, (s, c) => s + c.balance),
      saved: all.fold(0.0, (s, c) => s + c.totalSaved),
      lent: all.fold(0.0, (s, c) => s + c.totalOwed),
      interestPaid: all.fold(0.0, (s, c) => s + c.interestPaid),
      interestCharged: _loans
          .where((l) => l.status.isOpen)
          .fold(0.0, (s, l) => s + l.totalInterest),
      feesCharged: _loans
          .where((l) => l.status.isOpen)
          .fold(0.0, (s, l) => s + l.processingFee),
      activePlans: all.fold(0, (s, c) => s + c.plansCount),
      activeLoans: all.fold(0, (s, c) => s + c.loansCount),
      overdue: _loans
          .where((l) => l.status == LoanStatus.overdue)
          .fold(0.0, (s, l) => s + l.outstanding),
    );
  }

  /// The book as the server counts it, with everything the overview shows
  /// beyond [platformMetrics] — still owed, repaid, loans behind. Null until
  /// the panel has loaded.
  PlatformBook? get book => _book;

  /// The help-and-complaints queue's counts, for the panel's badge.
  SupportQueueSummary _supportSummary = const SupportQueueSummary();
  SupportQueueSummary get supportSummary => _supportSummary;

  /// Loans written on paper whose borrower has not opened an account yet.
  /// Empty without a server: there is nothing to have imported into.
  List<WaitingLoan> get waitingLoans => List.unmodifiable(_waitingLoans);

  /// What those waiting loans still have owing on them.
  double get waitingLoansOutstanding =>
      _waitingLoans.fold(0.0, (s, l) => s + l.outstanding);

  /// The lending book the panel lists: every loan on the platform when there
  /// is a server, and this device's own when there is not.
  List<BookLoan> get bookLoans => isOnline
      ? List.unmodifiable(_bookLoans)
      : List.unmodifiable(_loans.map(_asBookLoan));

  /// A loan on this account, shaped as a book row, so the lending screen has
  /// one thing to render whether or not there is a server behind it.
  BookLoan _asBookLoan(Loan l) {
    final me = thisDeviceCustomer;
    return BookLoan(
      id: l.id,
      customerId: me?.id ?? '',
      customerName: me?.fullName ?? 'This device',
      customerRef: me?.accountNumber ?? '',
      principal: l.principal,
      outstanding: l.outstanding,
      amountRepaid: l.amountRepaid,
      processingFee: l.processingFee,
      tenureMonths: l.tenureMonths,
      purpose: l.purpose,
      status: l.status,
      statusLabel: l.status.label,
      disbursedAt: l.disbursedAt,
      dueDate: l.dueDate,
      daysOverdue: 0,
    );
  }

  // ── Incoming payments ───────────────────────────────────────────────────
  List<DepositClaim> get deposits => List.unmodifiable(
    _deposits..sort((a, b) => b.claimedAt.compareTo(a.claimedAt)),
  );

  List<DepositClaim> get pendingDeposits =>
      _deposits.where((d) => d.isPending).toList();

  int get pendingDepositCount => pendingDeposits.length;

  double get pendingDepositValue =>
      pendingDeposits.fold(0.0, (s, d) => s + d.amount);

  /// Everything waiting on an admin, in or out.
  int get pendingPaymentCount => pendingDepositCount + pendingWithdrawalCount;

  /// The narration a customer must quote so a transfer can be matched.
  ///
  /// Every pay-in gets its **own** reference, not one shared across all of a
  /// customer's payments: two transfers of the same amount on the same day
  /// are otherwise impossible to tell apart on a bank statement. The
  /// customer's own code is embedded in it, so an admin reading a narration
  /// can find the person without a lookup.
  ///
  ///     K9-A1B2C3-7F4K
  ///     ^^^^^^^^^ the customer   ^^^^ this payment
  /// The reference currently on this customer's pay-in screen.
  ///
  /// Idempotent online: asking twice gives the same one back. A customer who
  /// opens the screen three times has not made three payments, and three
  /// references on their record would be three things for an admin to rule out.
  Future<String> paymentReference() async {
    final api = _api;
    if (api == null) return newPaymentReference();
    try {
      final instruction = await api.paymentReference();
      _lastError = null;
      return instruction.reference;
    } on ApiException catch (e) {
      _lastError = e.message;
      // Nothing usable to show. An invented reference would be worse than
      // none: the customer would quote it on a real transfer and no admin
      // would ever find it.
      return '';
    }
  }

  /// Records that the reference was copied, and returns the next one.
  ///
  /// The copy is the event worth recording. Until then it is text on a screen;
  /// afterwards it is on its way into a bank narration, and the admin holding
  /// the statement needs it on the customer's record to match against.
  Future<String> markReferenceCopied() async {
    final api = _api;
    if (api == null) return newPaymentReference();
    try {
      final next = await api.referenceCopied();
      _lastError = null;
      return next.reference;
    } on ApiException catch (e) {
      _lastError = e.message;
      // The copy did not register, so the reference on screen is still the
      // live one. Returning it unchanged is right — replacing it would leave
      // the customer quoting a reference the server has no record of.
      return '';
    }
  }

  /// Offline only: a reference minted on the device.
  String newPaymentReference() {
    final base = _user?.customerRef ?? 'K9-000000';
    const alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    final suffix = List.generate(
      4,
      (_) => alphabet[_random.nextInt(alphabet.length)],
    ).join();
    return '$base-$suffix';
  }

  /// A customer says they have paid into the collection account. Nothing
  /// moves until an admin matches the receipt against the bank statement.
  Future<DepositClaim> submitDepositClaim({
    required double amount,
    required DepositPurpose purpose,
    /// The narration the customer was shown and quoted on the transfer.
    /// Issued by the server when the pay-in screen opened.
    required String reference,
    String receiptPath = '',
    String senderName = '',
    String? loanId,
    String loanPurpose = '',
  }) async {
    final api = _api;
    if (api != null) {
      // The receipt is part of the claim rather than an attachment to it: a
      // claim without one cannot be submitted, because it is what an admin
      // looks at when the narration is wrong or missing.
      final file = File(receiptPath);
      final bytes = await file.readAsBytes();

      final claim = await api.submitClaim(
        amount: amount,
        reference: reference,
        senderName: senderName,
        purpose: purpose,
        loanId: loanId,
        receiptBytes: bytes,
        receiptFilename: receiptPath.split(RegExp(r'[/\\]')).last,
        receiptContentType: _contentTypeFor(receiptPath),
      );

      _deposits = [claim, ..._deposits];
      await _store.saveDeposits(_deposits);
      _lastError = null;
      notifyListeners();
      // Deliberately no wallet refresh: submitting a claim moves no money. The
      // balance changes only when an admin matches it against the statement.
      return claim;
    }
    final claim = DepositClaim(
      id: _uuid.v4(),
      customerName: _user?.fullName ?? 'Customer',
      customerAccount: _user?.customerRef ?? '',
      amount: amount,
      claimedAt: DateTime.now(),
      reference: reference,
      purpose: purpose,
      loanId: loanId,
      loanPurpose: loanPurpose,
      receiptPath: receiptPath,
      senderName: senderName,
    );

    _deposits.insert(0, claim);
    await _store.saveDeposits(_deposits);
    await _notify(
      NotifyKind.general,
      'Payment submitted',
      'Your ${amount.toStringAsFixed(0)} ${purpose == DepositPurpose.loanRepayment ? 'loan repayment' : 'transfer'} is with our team. We will confirm it against the bank statement shortly.',
      amount: amount,
    );

    notifyListeners();
    return claim;
  }

  /// Admin has matched the receipt to the statement. Credits the wallet, or
  /// reduces the loan, depending on what the customer said it was for.
  Future<void> confirmDeposit(String id) async {
    final admin = _admin;
    if (admin != null) {
      try {
        await admin.confirmPayIn(id);
        // The customer's wallet was credited server-side. Re-reading the queue
        // is how the panel learns what actually happened, rather than assuming.
        await refreshAdminPanel();
      } on ApiException catch (e) {
        _lastError = e.message;
        notifyListeners();
      }
      return;
    }
    final i = _deposits.indexWhere((d) => d.id == id);
    if (i < 0 || !_deposits[i].isPending) return;
    if (!adminRole.canActOnLoans) return;

    final d = _deposits[i];
    _deposits[i] = d.copyWith(
      status: DepositStatus.confirmed,
      reviewedAt: DateTime.now(),
      reviewedBy: _user?.fullName ?? 'Admin',
    );
    await _store.saveDeposits(_deposits);

    if (d.isLoanRepayment && d.loanId != null) {
      // The money never entered the wallet, so credit it and immediately
      // apply it to the loan — the ledger shows both legs.
      await _credit(
        d.amount,
        TxKind.deposit,
        'Transfer confirmed for loan repayment',
        counterparty: settings.companyBank,
      );
      await repayLoan(d.loanId!, d.amount);
      await _notify(
        NotifyKind.repaymentPaid,
        'Repayment confirmed',
        'Your ${d.amount.toStringAsFixed(0)} payment has been confirmed and applied to your ${d.loanPurpose} loan.',
        amount: d.amount,
      );
    } else {
      await _credit(
        d.amount,
        TxKind.deposit,
        'Bank transfer confirmed',
        counterparty: settings.companyBank,
      );
      await _notify(
        NotifyKind.general,
        'Payment confirmed',
        '${d.amount.toStringAsFixed(0)} has been added to your wallet.',
        amount: d.amount,
      );
    }

    await _log(
      AuditCategory.customer,
      'Payment confirmed',
      '${d.amount.toStringAsFixed(0)} from ${d.customerName} (${d.reference}) confirmed as ${d.purpose.label.toLowerCase()}.',
    );
    notifyListeners();
  }

  /// Admin could not find the payment, or the receipt does not match.
  Future<void> rejectDeposit(String id, String reason) async {
    final admin = _admin;
    if (admin != null) {
      try {
        await admin.rejectPayIn(id, note: reason);
        await refreshAdminPanel();
      } on ApiException catch (e) {
        _lastError = e.message;
        notifyListeners();
      }
      return;
    }
    final i = _deposits.indexWhere((d) => d.id == id);
    if (i < 0 || !_deposits[i].isPending) return;
    if (!adminRole.canActOnLoans) return;

    final d = _deposits[i];
    _deposits[i] = d.copyWith(
      status: DepositStatus.rejected,
      reviewedAt: DateTime.now(),
      reviewedBy: _user?.fullName ?? 'Admin',
      note: reason,
    );
    await _store.saveDeposits(_deposits);

    // Nothing was ever credited, so there is no money to reverse.
    await _notify(
      NotifyKind.general,
      'Payment not confirmed',
      reason.isEmpty
          ? 'We could not match your ${d.amount.toStringAsFixed(0)} payment. Please contact support.'
          : 'We could not confirm your ${d.amount.toStringAsFixed(0)} payment. Reason: $reason',
      amount: d.amount,
    );
    await _log(
      AuditCategory.customer,
      'Payment rejected',
      '${d.amount.toStringAsFixed(0)} from ${d.customerName} (${d.reference}) rejected. Reason: ${reason.isEmpty ? 'none given' : reason}',
    );
    notifyListeners();
  }

  // ── Withdrawals ─────────────────────────────────────────────────────────
  List<WithdrawalRequest> get withdrawals => List.unmodifiable(
    _withdrawals..sort((a, b) => b.requestedAt.compareTo(a.requestedAt)),
  );

  List<WithdrawalRequest> get pendingWithdrawals =>
      _withdrawals.where((w) => w.isPending).toList();

  int get pendingWithdrawalCount => pendingWithdrawals.length;

  double get pendingWithdrawalValue =>
      pendingWithdrawals.fold(0.0, (s, w) => s + w.amount);

  /// Releases the money to the customer's bank. The wallet was already
  /// debited when they asked, so approval only settles the record.
  ///
  /// With Paystack switched on, approving sends the transfer itself, and the
  /// payout reads "sending" until the bank confirms it. [paidByHand] records
  /// a transfer already made from the company account instead — Paystack
  /// sends nothing, and [payoutReference] is the bank's reference for it.
  /// Leaves [lastError] set when the server refused.
  Future<void> approveWithdrawal(
    String id, {
    String? payoutReference,
    bool paidByHand = false,
  }) async {
    final admin = _admin;
    if (admin != null) {
      _lastError = null;
      try {
        await admin.approveWithdrawal(
          id,
          payoutReference: payoutReference,
          paidByHand: paidByHand,
        );
        await refreshAdminPanel();
      } on ApiException catch (e) {
        _lastError = e.message;
        notifyListeners();
      }
      return;
    }
    final i = _withdrawals.indexWhere((w) => w.id == id);
    if (i < 0 || !_withdrawals[i].isPending) return;
    if (!adminRole.canActOnLoans) return;

    final w = _withdrawals[i];
    _withdrawals[i] = w.copyWith(
      status: WithdrawalStatus.approved,
      reviewedAt: DateTime.now(),
      reviewedBy: _user?.fullName ?? 'Admin',
    );
    await _store.saveWithdrawals(_withdrawals);

    final t = _txns.indexWhere((tx) => tx.id == id);
    if (t >= 0) {
      _txns[t] = _txns[t].copyWith(
        status: TxStatus.successful,
        description: 'Withdrawal to ${w.bank}',
      );
      await _store.saveTransactions(_txns);
    }

    await _notify(
      NotifyKind.general,
      'Withdrawal approved',
      '${w.amount.toStringAsFixed(0)} is on its way to your ${w.bank} account.',
      amount: w.amount,
    );
    await _log(
      AuditCategory.customer,
      'Withdrawal approved',
      '${w.amount.toStringAsFixed(0)} to ${w.bank} for ${w.customerName} (${w.reference}).',
    );
    notifyListeners();
  }

  /// Refuses the request and puts every naira back in the wallet.
  Future<void> declineWithdrawal(String id, String reason) async {
    final admin = _admin;
    if (admin != null) {
      _lastError = null;
      try {
        await admin.declineWithdrawal(id, reason: reason);
        await refreshAdminPanel();
      } on ApiException catch (e) {
        _lastError = e.message;
        notifyListeners();
      }
      return;
    }
    final i = _withdrawals.indexWhere((w) => w.id == id);
    if (i < 0 || !_withdrawals[i].isPending) return;
    if (!adminRole.canActOnLoans) return;

    final w = _withdrawals[i];
    _withdrawals[i] = w.copyWith(
      status: WithdrawalStatus.declined,
      reviewedAt: DateTime.now(),
      reviewedBy: _user?.fullName ?? 'Admin',
      note: reason,
    );
    await _store.saveWithdrawals(_withdrawals);

    final t = _txns.indexWhere((tx) => tx.id == id);
    if (t >= 0) {
      _txns[t] = _txns[t].copyWith(
        status: TxStatus.reversed,
        description: 'Withdrawal to ${w.bank} - declined',
      );
    }

    await _credit(
      w.amount,
      TxKind.deposit,
      'Refund: withdrawal declined',
      counterparty: 'Kudi9ja',
    );
    await _notify(
      NotifyKind.general,
      'Withdrawal declined',
      reason.isEmpty
          ? '${w.amount.toStringAsFixed(0)} has been returned to your wallet.'
          : '${w.amount.toStringAsFixed(0)} has been returned to your wallet. Reason: $reason',
      amount: w.amount,
    );
    await _log(
      AuditCategory.customer,
      'Withdrawal declined',
      '${w.amount.toStringAsFixed(0)} to ${w.bank} for ${w.customerName} refunded. Reason: ${reason.isEmpty ? 'none given' : reason}',
    );
    notifyListeners();
  }

  /// Every transaction on a customer's record, for the admin panel. The
  /// device account returns its real ledger; sample customers return a
  /// clearly-labelled illustrative history.
  /// Every pay-in this customer has claimed, newest first — pending ones
  /// included, so an admin sees what is waiting on them without leaving the
  /// customer's record.
  List<DepositClaim> depositsFor(CustomerRecord customer) => customer
      .isThisDevice
      ? deposits
      : const <DepositClaim>[];

  /// Every withdrawal this customer has requested, newest first.
  List<WithdrawalRequest> withdrawalsFor(CustomerRecord customer) => customer
      .isThisDevice
      ? withdrawals
      : const <WithdrawalRequest>[];

  /// Every movement on this customer's wallet, newest first.
  ///
  /// Empty for anybody but the account on this device, because there is nobody
  /// else here. Against the server this is
  /// `GET /api/v1/admin/customers/{id}/transactions`, which is filterable by
  /// the same kinds the customer's own wallet screen uses.
  ///
  /// There is deliberately no illustrative history behind this. The generator
  /// that used to fill it invented transactions labelled "Wallet funded via
  /// Card" — a route this product does not have — in a panel that also freezes
  /// accounts and releases money. Fabricated rows in that company are a
  /// standing invitation to act on one by mistake.
  List<Transaction> transactionsFor(CustomerRecord customer) =>
      customer.isThisDevice ? transactions : const <Transaction>[];
}
