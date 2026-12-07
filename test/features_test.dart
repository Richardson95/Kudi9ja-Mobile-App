import 'package:flutter_test/flutter_test.dart';
import 'package:kudi9ja/data/models/models.dart';
import 'package:kudi9ja/data/services/storage_service.dart';
import 'package:kudi9ja/state/app_state.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<AppState> _funded(double amount) async {
  SharedPreferences.setMockInitialValues({});
  final app = AppState(await StorageService.init());
  await app.fundWallet(amount, 'Test');
  return app;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Repayment schedule', () {
    Loan buildLoan({double repaid = 0}) => Loan(
      id: 'l1',
      principal: 120000,
      tenureMonths: 3,
      flatRate: 0.25,
      processingFee: 5000,
      purpose: 'Business',
      disbursedAt: DateTime.now().subtract(const Duration(days: 45)),
      dueDate: Finance.addMonths(
        DateTime.now().subtract(const Duration(days: 45)),
        3,
      ),
      amountRepaid: repaid,
    );

    test('produces one equal instalment per month', () {
      final loan = buildLoan();
      expect(loan.schedule.length, 3);
      final each = loan.totalRepayable / 3;
      for (final i in loan.schedule) {
        expect(i.amount, closeTo(each, 0.01));
      }
    });

    test('marks paid instalments from the amount actually repaid', () {
      final each = buildLoan().installmentAmount;
      final loan = buildLoan(repaid: each * 2);
      expect(loan.installmentsPaid, 2);
      expect(loan.schedule[0].status, InstallmentStatus.paid);
      expect(loan.schedule[1].status, InstallmentStatus.paid);
      expect(loan.schedule[2].status, isNot(InstallmentStatus.paid));
    });

    test('a part payment on a future instalment shows as partial', () {
      // Disbursed today, so instalment 1 is not yet due.
      final fresh = Loan(
        id: 'l1b',
        principal: 120000,
        tenureMonths: 3,
        flatRate: 0.25,
        processingFee: 5000,
        purpose: 'Business',
        disbursedAt: DateTime.now(),
        dueDate: Finance.addMonths(DateTime.now(), 3),
        amountRepaid: 0,
      );
      final partial = fresh.copyWith(
        amountRepaid: fresh.installmentAmount * 0.5,
      );
      expect(partial.schedule.first.status, InstallmentStatus.partial);
      expect(partial.installmentsPaid, 0);
    });

    test('a part payment on an already-due instalment reads as overdue', () {
      // Lateness outranks partial payment, the money is still late.
      final each = buildLoan().installmentAmount;
      final loan = buildLoan(repaid: each * 0.5);
      expect(loan.schedule.first.status, InstallmentStatus.overdue);
      expect(loan.installmentsPaid, 0);
    });

    test('nextInstallment is the first unsettled row', () {
      final each = buildLoan().installmentAmount;
      final loan = buildLoan(repaid: each * 2);
      expect(loan.nextInstallment?.number, 3);
    });

    test('a fully repaid loan has no next instalment', () {
      final loan = buildLoan(repaid: buildLoan().totalRepayable);
      expect(loan.nextInstallment, isNull);
      expect(loan.outstanding, 0);
    });
  });

  group('Early settlement', () {
    test('costs exactly what is still owed, paying early earns no discount', () {
      final start = DateTime.now().subtract(const Duration(days: 31));
      final loan = Loan(
        id: 'l2',
        principal: 100000,
        tenureMonths: 3,
        flatRate: 0.25,
        processingFee: 5000,
        purpose: 'Rent',
        disbursedAt: start,
        dueDate: Finance.addMonths(start, 3),
        amountRepaid: 40000,
      );
      expect(loan.settlementAmount, loan.outstanding);
      expect(loan.settlementAmount, closeTo(125000 - 40000, 0.01));
    });

    test('the server’s settlement figure is the one shown', () {
      final loan = Loan(
        id: 'l3',
        principal: 50000,
        tenureMonths: 3,
        flatRate: 0.25,
        processingFee: 5000,
        purpose: 'Personal',
        disbursedAt: DateTime.now(),
        dueDate: Finance.addMonths(DateTime.now(), 3),
        figures: const LoanFigures(
          totalInterest: 12500,
          totalRepayable: 63751,
          outstanding: 63751,
          installmentAmount: 21251,
          installmentBase: 20834,
          installmentFee: 417,
          totalRepaymentFees: 1251,
          loanAndInterest: 62500,
          netDisbursed: 45000,
          settlementAmount: 63751,
          repaymentProgress: 0,
          schedule: [],
        ),
      );
      expect(loan.settlementAmount, 63751);
      expect(loan.installmentAmount, 21251);
      expect(loan.totalRepaymentFees, 1251);
    });
  });

  group('Notifications', () {
    test('money events raise unread notifications', () async {
      final app = await _funded(200000);
      await app.requestWithdrawal(30000, 'GTBank', '0123456789');
      expect(app.unreadCount, greaterThan(0));

      await app.markNotificationsRead();
      expect(app.unreadCount, 0);
    });
  });
}
