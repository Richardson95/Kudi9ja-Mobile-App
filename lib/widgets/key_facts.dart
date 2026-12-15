import 'package:flutter/material.dart';

import '../core/theme/app_colors.dart';
import '../core/theme/app_theme.dart';
import '../core/utils/formatters.dart';
import '../data/models/models.dart';
import '../data/models/platform_settings.dart';
import 'primitives.dart';

/// "0.18%", "2%", "12.5%": up to two decimals, as the website prints rates.
String _pct(double fraction) {
  final rounded = (fraction * 10000).round() / 100;
  return rounded % 1 == 0 ? '${rounded.toStringAsFixed(0)}%' : '${rounded.toString()}%';
}

String _months(int n) => '$n ${n == 1 ? 'month' : 'months'}';

/// Kudi9ja lending in plain words, priced from the live settings: what a loan
/// costs, what lands in the wallet, what is repaid, and what happens if a
/// repayment is missed. The same as the website's, shown before signing.
class LendingKeyFacts extends StatelessWidget {
  const LendingKeyFacts({super.key});

  @override
  Widget build(BuildContext context) {
    final s = settings;
    final l = s.lending;
    final late = s.lateChargeDailyRate;
    final tenures = [1, 3, 6, 12, l.maxTenureMonths]
        .where((m) => m <= l.maxTenureMonths)
        .toSet()
        .toList();
    final example = Finance.loanPreview(200000, 3, terms: l);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Fact(
          icon: Icons.volunteer_activism_outlined,
          title: 'What you can borrow',
          text: '${l.minAmount.asNairaFlat} to ${l.maxAmount.asNairaFlat}, repaid over any month from 1 to ${l.maxTenureMonths}.',
        ),
        const _Fact(
          icon: Icons.balance_rounded,
          title: 'How interest works',
          text: 'One flat charge on the amount borrowed, worked out once. It never compounds and never grows, only the tenure you choose changes it.',
        ),
        _Fact(
          icon: Icons.receipt_long_outlined,
          title: 'Management and transaction fees',
          text: 'Management fee: ${l.flatProcessingFee.asNairaFlat} on any loan up to and including ${l.processingFeeThreshold.asNairaFlat}; above that, '
              '${_pct(l.processingFeeRate)} of the whole amount, taken from what you receive. Transaction fee: '
              '${_pct(l.repaymentFeeRate)} of each repayment, added to every instalment, weekly or monthly.',
        ),
        _Fact(
          icon: Icons.block_rounded,
          title: 'Late charge on a missed repayment',
          text: 'If a repayment is still unpaid 48 hours after it was due, ${_pct(late)} of that repayment is added, then the same again every 24 hours until it is paid, '
              '${(100000 * late).ceilToDouble().asNairaFlat} each time on a missed ${100000.asNairaFlat}. Paid within the 48 hours, nothing is added.',
        ),
        const _Fact(
          icon: Icons.event_available_rounded,
          title: 'Pay off early any time',
          text: 'Clear a loan ahead of schedule whenever you like. You pay what is still owed, interest and transaction fees included, no discount, and no charge.',
        ),
        const _Fact(
          icon: Icons.hourglass_bottom_rounded,
          title: 'Once it is paid out, it is yours to repay',
          text: 'A loan cannot be cancelled after it reaches your wallet. You repay it in full, with the interest and fees shown before you confirm.',
        ),
        const _Fact(
          icon: Icons.how_to_reg_outlined,
          title: 'A person decides',
          text: 'Every application is read by our team, your statement, your business and your guarantor. Nothing is refused by a score.',
        ),
        const _Fact(
          icon: Icons.phone_disabled_outlined,
          title: 'How we collect',
          text: 'We never contact your phone contacts, family or employer, and we only reach you between 8am and 8pm.',
        ),
        const SizedBox(height: AppSpacing.sm),
        Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.lg),
            border: Border.all(color: AppColors.gold.withValues(alpha: 0.25)),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              Container(
                color: AppColors.gold.withValues(alpha: 0.07),
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md, vertical: 10),
                child: Row(
                  children: [
                    Expanded(
                      child: Text('The rate for each tenure',
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: AppColors.gold)),
                    ),
                    Text('Flat, on the amount borrowed', style: TextStyle(fontSize: 11.5, color: AppColors.textTertiary)),
                  ],
                ),
              ),
              _RateRow('Repaid over', 'Total rate', '₦100,000: loan + interest', heading: true),
              for (final m in tenures)
                _RateRow(_months(m), _pct(l.rateFor(m)), (100000 * (1 + l.rateFor(m))).asNairaFlat),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        Container(
          padding: const EdgeInsets.all(AppSpacing.md),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.lg),
            border: Border.all(color: AppColors.stroke),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('An example: borrow ₦200,000 over 3 months',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
              const SizedBox(height: AppSpacing.sm),
              _ExampleLine('Management fee', '-${l.processingFeeFor(200000).asNaira}'),
              _ExampleLine('Lands in your wallet', example.net.asNaira, color: AppColors.success),
              _ExampleLine('Interest (${_pct(example.rate)} flat)', example.interest.asNaira),
              _ExampleLine('Transaction fee (${_pct(example.feeRate)} of each repayment)', example.fees.asNaira),
              Divider(color: AppColors.stroke, height: AppSpacing.md),
              _ExampleLine('You repay, monthly', '${example.total.asNaira} · 3 × ${example.each.asNaira}', strong: true),
            ],
          ),
        ),
      ],
    );
  }
}

class AccountKeyFacts extends StatelessWidget {
  const AccountKeyFacts({super.key});

  @override
  Widget build(BuildContext context) => const Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _Fact(
        icon: Icons.account_balance_outlined,
        title: 'Kudi9ja is not a bank',
        text: 'Your wallet is not a bank account and is not insured by the NDIC. Money reaches it only after our team confirms your transfer.',
      ),
      _Fact(
        icon: Icons.how_to_reg_outlined,
        title: 'Payouts only to you',
        text: 'Withdrawals go only to a bank account in your own name, and each one is reviewed by our team first.',
      ),
    ],
  );
}

class _Fact extends StatelessWidget {
  const _Fact({required this.icon, required this.title, required this.text});
  final IconData icon;
  final String title;
  final String text;

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(bottom: AppSpacing.sm),
    padding: const EdgeInsets.all(AppSpacing.md),
    decoration: BoxDecoration(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(AppRadius.lg),
      border: Border.all(color: AppColors.stroke),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            color: AppColors.gold.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(AppRadius.sm),
          ),
          child: Icon(icon, size: 16, color: AppColors.gold),
        ),
        const SizedBox(width: AppSpacing.md),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800)),
              const SizedBox(height: 2),
              Text(text, style: TextStyle(fontSize: 12.5, height: 1.45, color: AppColors.textSecondary)),
            ],
          ),
        ),
      ],
    ),
  );
}

class _RateRow extends StatelessWidget {
  const _RateRow(this.a, this.b, this.c, {this.heading = false});
  final String a;
  final String b;
  final String c;
  final bool heading;

  @override
  Widget build(BuildContext context) {
    final style = heading
        ? TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, letterSpacing: 0.8, color: AppColors.textTertiary)
        : const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700);
    return Container(
      decoration: BoxDecoration(border: Border(top: BorderSide(color: AppColors.stroke))),
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md, vertical: 9),
      child: Row(
        children: [
          Expanded(
            child: Text(heading ? a.toUpperCase() : a,
                style: heading ? style : TextStyle(fontSize: 13.5, color: AppColors.textSecondary)),
          ),
          Expanded(child: Text(heading ? b.toUpperCase() : b, textAlign: TextAlign.right, style: style)),
          Expanded(child: Text(heading ? c.toUpperCase() : c, textAlign: TextAlign.right, style: style)),
        ],
      ),
    );
  }
}

class _ExampleLine extends StatelessWidget {
  const _ExampleLine(this.label, this.value, {this.color, this.strong = false});
  final String label;
  final String value;
  final Color? color;
  final bool strong;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: Text(label, style: TextStyle(fontSize: 13, color: AppColors.textSecondary))),
        const SizedBox(width: AppSpacing.md),
        Text(value,
            style: TextStyle(fontSize: 13, fontWeight: strong ? FontWeight.w800 : FontWeight.w700, color: color)),
      ],
    ),
  );
}

/// The two boxes as the signup step shows them.
class KeyFactsCards extends StatelessWidget {
  const KeyFactsCards({super.key});

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      KCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.article_outlined, size: 20, color: AppColors.gold),
                const SizedBox(width: AppSpacing.md),
                Expanded(child: Text('Kudi9ja lending, in plain words', style: Theme.of(context).textTheme.titleMedium)),
              ],
            ),
            const SizedBox(height: AppSpacing.md),
            Text(
              'You do not have to borrow to have an account. If you ever do, these are the terms, the same ones the Lending Agreement sets out in full.',
              style: TextStyle(fontSize: 13, height: 1.45, color: AppColors.textSecondary),
            ),
            const SizedBox(height: AppSpacing.lg),
            const LendingKeyFacts(),
          ],
        ),
      ),
      const SizedBox(height: AppSpacing.lg),
      KCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Your account, in plain words', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: AppSpacing.md),
            const AccountKeyFacts(),
          ],
        ),
      ),
    ],
  );
}
