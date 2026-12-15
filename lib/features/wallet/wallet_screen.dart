import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:provider/provider.dart';

import '../../app.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/formatters.dart';
import '../../data/api/api_exception.dart';
import '../../data/api/mappers.dart' as wire show Page, WalletSnapshot;
import '../../data/models/deposit.dart';
import '../../data/models/models.dart';
import '../../data/models/paystack.dart';
import '../../data/models/withdrawal.dart';
import '../../state/app_state.dart';
import '../../widgets/primitives.dart';
import '../shell/home_shell.dart';
import 'add_money_screen.dart';
import 'transaction_list.dart';
import 'change_payout_screen.dart';
import 'withdraw_screen.dart';

class WalletScreen extends StatefulWidget {
  const WalletScreen({super.key});

  @override
  State<WalletScreen> createState() => _WalletScreenState();
}

enum _Tab { activity, payins, withdrawals }

class _WalletScreenState extends State<WalletScreen> {
  TxFilter _filter = TxFilter.all;
  _Tab _tab = _Tab.activity;
  wire.WalletSnapshot? _wallet;
  List<PaystackPayment>? _payins;
  List<DepositClaim> _claims = const [];

  @override
  void initState() {
    super.initState();
    final api = context.read<AppState>().api;
    api?.wallet().then((w) {
      if (mounted) setState(() => _wallet = w);
    }).catchError((_) {});
  }

  Future<void> _loadPayins() async {
    final api = context.read<AppState>().api;
    if (api == null) return;
    try {
      final results = await Future.wait([api.paystackPayments(size: 50), api.claims(size: 50)]);
      if (!mounted) return;
      setState(() {
        _payins = (results[0] as wire.Page<PaystackPayment>).items;
        _claims = (results[1] as wire.Page<DepositClaim>).items;
      });
    } on ApiException catch (e) {
      if (mounted) {
        setState(() => _payins = const []);
        showToast(context, e.message, error: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final txns = app.transactions.where(_filter.matches).toList();
    final grouped = _groupByDay(txns);
    // Withdrawals still on their way, or turned back, say so up front; the
    // ledger shows only that money left. On the Withdrawals filter, all of them.
    final payouts = _filter == TxFilter.withdrawals
        ? app.myWithdrawals
        : app.myWithdrawals
              .where((w) => w.isPending || w.isSending || w.bounced)
              .where((w) => DateTime.now().difference(w.requestedAt).inDays < 14)
              .toList();

    return SafeArea(
      bottom: false,
      child: CustomScrollView(
        physics: const BouncingScrollPhysics(),
        slivers: [
          const SliverToBoxAdapter(
            child: TabHeader(title: 'Wallet', subtitle: 'Every naira, accounted for'),
          ),
          SliverToBoxAdapter(child: _BalanceStrip(app: app)),
          const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.md)),
          SliverToBoxAdapter(child: _Figures(wallet: _wallet, hidden: app.hideBalance)),
          const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.lg)),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xl),
              child: SegmentedButton<_Tab>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: _Tab.activity, label: Text('Activity')),
                  ButtonSegment(value: _Tab.payins, label: Text('Payments in')),
                  ButtonSegment(value: _Tab.withdrawals, label: Text('Withdrawals')),
                ],
                selected: {_tab},
                onSelectionChanged: (v) {
                  setState(() => _tab = v.first);
                  if (_tab == _Tab.payins && _payins == null) _loadPayins();
                },
              ),
            ),
          ),
          const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.lg)),
          if (_tab == _Tab.payins)
            SliverToBoxAdapter(child: _PayIns(payins: _payins, claims: _claims))
          else if (_tab == _Tab.withdrawals)
            SliverToBoxAdapter(
              child: app.myWithdrawals.isEmpty
                  ? const EmptyState(
                      icon: Icons.north_east_rounded,
                      title: 'No withdrawals',
                      message: 'Money you send to your bank appears here.',
                    )
                  : _Payouts(items: app.myWithdrawals),
            )
          else ...[
          SliverToBoxAdapter(
            child: SizedBox(
              height: 38,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xl),
                itemCount: TxFilter.values.length,
                separatorBuilder: (_, _) => const SizedBox(width: AppSpacing.sm),
                itemBuilder: (_, i) {
                  final f = TxFilter.values[i];
                  final on = _filter == f;
                  return GestureDetector(
                    onTap: () => setState(() => _filter = f),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 180),
                      padding: const EdgeInsets.symmetric(horizontal: 15),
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
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: on ? AppColors.gold : AppColors.textSecondary,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
          const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.xl)),

          if (payouts.isNotEmpty) ...[
            SliverToBoxAdapter(child: _Payouts(items: payouts)),
            const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.lg)),
          ],

          if (txns.isEmpty)
            const SliverToBoxAdapter(
              child: EmptyState(
                icon: Icons.receipt_long_outlined,
                title: 'Nothing to show',
                message: 'Transactions matching this filter will appear here.',
              ),
            )
          else
            SliverList.builder(
              itemCount: grouped.length,
              itemBuilder: (_, i) {
                final (label, items) = grouped[i];
                return Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.xl,
                    0,
                    AppSpacing.xl,
                    AppSpacing.lg,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                        child: Text(
                          label,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 1.2,
                            color: AppColors.textTertiary,
                          ),
                        ),
                      ),
                      KCard(
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.lg,
                          vertical: AppSpacing.xs,
                        ),
                        child: Column(
                          children: [
                            for (var j = 0; j < items.length; j++) ...[
                              if (j > 0) const HairLine(indent: 52),
                              TransactionRow(
                                tx: items[j],
                                hidden: app.hideBalance,
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ).animate(delay: (40 * i).ms).fadeIn().slideY(begin: 0.08);
              },
            ),
          ],
          const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.huge)),
        ],
      ),
    );
  }

  List<(String, List<Transaction>)> _groupByDay(List<Transaction> txns) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final map = <String, List<Transaction>>{};

    for (final tx in txns) {
      final d = DateTime(tx.date.year, tx.date.month, tx.date.day);
      final diff = today.difference(d).inDays;
      final label = switch (diff) {
        0 => 'TODAY',
        1 => 'YESTERDAY',
        _ => tx.date.asDay.toUpperCase(),
      };
      map.putIfAbsent(label, () => []).add(tx);
    }
    return map.entries.map((e) => (e.key, e.value)).toList();
  }
}

/// Withdrawals and where each payout has got to.
/// "Paid in, all time" and "Net worth", what is waiting to be paid out, and
/// the server's line about what the wallet is.
class _Figures extends StatelessWidget {
  const _Figures({required this.wallet, required this.hidden});
  final wire.WalletSnapshot? wallet;
  final bool hidden;

  @override
  Widget build(BuildContext context) {
    final w = wallet;
    if (w == null) return const SizedBox.shrink();
    String money(double v) => hidden ? '₦ ••••' : v.asNaira;
    Widget tile(String label, String value, String? foot, Color color) => Expanded(
      child: KCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: TextStyle(fontSize: 11.5, color: AppColors.textTertiary)),
            const SizedBox(height: 4),
            Text(value, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: color)),
            if (foot != null) Text(foot, style: TextStyle(fontSize: 11, color: AppColors.textTertiary)),
          ],
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              tile('Paid in, all time', money(w.totalDeposited), null, AppColors.success),
              const SizedBox(width: AppSpacing.md),
              tile('Net worth', money(w.netWorth), 'Wallet − loans', AppColors.textPrimary),
            ],
          ),
          if (w.pendingWithdrawals > 0) ...[
            const SizedBox(height: AppSpacing.sm),
            Text('${money(w.pendingWithdrawals)} waiting to be paid out',
                style: TextStyle(fontSize: 12.5, color: AppColors.textTertiary)),
          ],
          if (w.disclosure.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.sm),
            Text(w.disclosure, style: TextStyle(fontSize: 12, height: 1.45, color: AppColors.textTertiary)),
          ],
        ],
      ),
    );
  }
}

/// Paystack payments in, then any bank-transfer claims from before Paystack.
class _PayIns extends StatelessWidget {
  const _PayIns({required this.payins, required this.claims});
  final List<PaystackPayment>? payins;
  final List<DepositClaim> claims;

  @override
  Widget build(BuildContext context) {
    final items = payins;
    if (items == null) {
      return const Padding(
        padding: EdgeInsets.all(AppSpacing.xl),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    Color paystackColor(PaystackStatus s) => switch (s) {
      PaystackStatus.successful => AppColors.success,
      PaystackStatus.initialized => AppColors.gold,
      _ => AppColors.danger,
    };
    Color claimColor(DepositStatus s) => switch (s) {
      DepositStatus.pending => AppColors.gold,
      DepositStatus.confirmed => AppColors.success,
      DepositStatus.rejected => AppColors.danger,
    };
    Widget row({
      required IconData? icon,
      required Color color,
      required String title,
      required String sub,
      String? note,
      required double amount,
      required String status,
    }) =>
        Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
          child: Row(
            children: [
              if (icon != null) ...[
                IconBadge(icon: icon, color: color, size: 40),
                const SizedBox(width: AppSpacing.md),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 2),
                    Text(sub, style: TextStyle(fontSize: 11.5, color: AppColors.textTertiary)),
                    if (note != null && note.isNotEmpty)
                      Text(note, style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary)),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(amount.asNaira, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 4),
                  StatusPill(label: status, color: color, dense: true),
                ],
              ),
            ],
          ),
        );

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (items.isEmpty)
            EmptyState(
              icon: Icons.credit_card_rounded,
              title: 'No payments yet',
              message: 'Pay in by card, bank transfer or USSD through Paystack.',
              action: GoldButton(
                label: 'Add money',
                onPressed: () => Navigator.of(context).push(slideRoute(const AddMoneyScreen())),
              ),
            )
          else
            KCard(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg, vertical: AppSpacing.xs),
              child: Column(
                children: [
                  for (var i = 0; i < items.length; i++) ...[
                    if (i > 0) const HairLine(indent: 52),
                    row(
                      icon: Icons.credit_card_rounded,
                      color: paystackColor(items[i].status),
                      title: '${items[i].purposeLabel}${items[i].cardLast4.isNotEmpty ? ' · ${items[i].cardType.isEmpty ? 'Card' : items[i].cardType} ${items[i].cardLast4}' : items[i].channel.isNotEmpty ? ' · ${items[i].channel}' : ''}',
                      sub: '${(items[i].paidAt ?? items[i].createdAt).asDayTime} · ${items[i].reference}',
                      amount: items[i].amount,
                      status: items[i].status == PaystackStatus.initialized ? 'Not completed' : items[i].statusLabel,
                    ),
                  ],
                ],
              ),
            ),
          if (claims.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.xl),
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.sm),
              child: Text(
                'EARLIER BANK-TRANSFER CLAIMS',
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, letterSpacing: 1.2, color: AppColors.textTertiary),
              ),
            ),
            KCard(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg, vertical: AppSpacing.xs),
              child: Column(
                children: [
                  for (var i = 0; i < claims.length; i++) ...[
                    if (i > 0) const HairLine(),
                    row(
                      icon: null,
                      color: claimColor(claims[i].status),
                      title: claims[i].purpose.label,
                      sub: '${claims[i].claimedAt.asDayTime} · ${claims[i].reference}',
                      note: claims[i].note,
                      amount: claims[i].amount,
                      status: claims[i].status.label,
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _Payouts extends StatelessWidget {
  const _Payouts({required this.items});
  final List<WithdrawalRequest> items;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xl),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: AppSpacing.sm),
          child: Text(
            'WITHDRAWALS',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              letterSpacing: 1.2,
              color: AppColors.textTertiary,
            ),
          ),
        ),
        KCard(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.lg,
            vertical: AppSpacing.xs,
          ),
          child: Column(
            children: [
              for (var i = 0; i < items.length; i++) ...[
                if (i > 0) const HairLine(indent: 52),
                _PayoutRow(w: items[i]),
              ],
            ],
          ),
        ),
      ],
    ),
  );
}

class _PayoutRow extends StatelessWidget {
  const _PayoutRow({required this.w});
  final WithdrawalRequest w;

  @override
  Widget build(BuildContext context) {
    final color = w.bounced || w.status == WithdrawalStatus.declined
        ? AppColors.danger
        : w.isPending || w.isSending
        ? AppColors.gold
        : AppColors.success;
    final why = w.payoutFailure.isNotEmpty ? w.payoutFailure : w.note;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          IconBadge(icon: Icons.north_east_rounded, color: color, size: 40),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'To ${w.bank} ${w.destinationAccount.length > 4 ? '••${w.destinationAccount.substring(w.destinationAccount.length - 4)}' : w.destinationAccount}',
                  style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 2),
                Text(
                  w.requestedAt.asDayTime,
                  style: TextStyle(fontSize: 11.5, color: AppColors.textTertiary),
                ),
                if (why.isNotEmpty && (w.bounced || w.status == WithdrawalStatus.declined)) ...[
                  const SizedBox(height: 2),
                  Text(
                    why,
                    style: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
                  ),
                ],
              ],
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                w.amount.asNaira,
                style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              StatusPill(label: w.stateLabel, color: color, dense: true),
            ],
          ),
        ],
      ),
    );
  }
}

class _BalanceStrip extends StatelessWidget {
  const _BalanceStrip({required this.app});
  final AppState app;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xl),
    child: KCard(
      gradient: AppColors.cardGradient,
      borderColor: AppColors.gold.withValues(alpha: 0.2),
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        children: [
          Text(
            'Available balance',
            style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary),
          ),
          const SizedBox(height: 5),
          Text(
            app.hideBalance ? '••••••' : app.balance.asNaira,
            style: const TextStyle(
              fontSize: 32,
              fontWeight: FontWeight.w800,
              letterSpacing: -1.3,
            ),
          ),
          const SizedBox(height: AppSpacing.xl),
          Row(
            children: [
              Expanded(
                child: _Action(
                  icon: Icons.add_rounded,
                  label: 'Add',
                  onTap: () => Navigator.of(
                    context,
                  ).push(slideRoute(const AddMoneyScreen())),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: _Action(
                  icon: Icons.account_balance_rounded,
                  label: 'Payout account',
                  onTap: () => Navigator.of(
                    context,
                  ).push(slideRoute(const ChangePayoutScreen())),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: _Action(
                  icon: Icons.north_east_rounded,
                  label: 'Withdraw',
                  onTap: () => Navigator.of(
                    context,
                  ).push(slideRoute(const WithdrawScreen())),
                ),
              ),
            ],
          ),
        ],
      ),
    ),
  ).animate().fadeIn().slideY(begin: 0.1);
}

class _Action extends StatelessWidget {
  const _Action({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: onTap,
    child: Container(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
      decoration: BoxDecoration(
        color: AppColors.black.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: AppColors.stroke),
      ),
      child: Column(
        children: [
          Icon(icon, size: 19, color: AppColors.gold),
          const SizedBox(height: 5),
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: AppColors.textSecondary,
            ),
          ),
        ],
      ),
    ),
  );
}
