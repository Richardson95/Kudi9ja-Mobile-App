import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/formatters.dart';
import '../../data/models/admin.dart';
import '../../data/models/deposit.dart';
import '../../data/models/withdrawal.dart';
import '../../state/app_state.dart';
import '../../widgets/primitives.dart';
import 'admin_deposits_section.dart';
import 'admin_paystack_list.dart';
import 'admin_shell.dart';

/// Every withdrawal request lands here for a human decision before money
/// leaves the platform.
class AdminPayoutsScreen extends StatefulWidget {
  const AdminPayoutsScreen({super.key});

  @override
  State<AdminPayoutsScreen> createState() => _AdminPayoutsScreenState();
}

class _AdminPayoutsScreenState extends State<AdminPayoutsScreen> {
  /// false = money coming in, true = money going out.
  bool _outgoing = false;
  WithdrawalStatus? _outFilter = WithdrawalStatus.pending;
  DepositStatus? _inFilter = DepositStatus.pending;

  /// Money in through Paystack, rather than the receipt claims.
  bool _paystack = false;

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();

    final outgoing = app.withdrawals;
    final incoming = app.deposits;

    final released = outgoing
        .where((w) => w.status == WithdrawalStatus.approved)
        .fold(0.0, (s, w) => s + w.amount);
    final collected = incoming
        .where((d) => d.status == DepositStatus.confirmed)
        .fold(0.0, (s, d) => s + d.amount);

    final outList = _outFilter == null
        ? outgoing
        : outgoing.where((w) => w.status == _outFilter).toList();
    final inList = _inFilter == null
        ? incoming
        : incoming.where((d) => d.status == _inFilter).toList();

    return ListView(
      padding: const EdgeInsets.all(AppSpacing.xl),
      children: [
        const AdminSectionLabel('PAYMENTS'),
        Row(
          children: [
            Expanded(
              child: MetricTile(
                label: 'To confirm',
                value: '${app.pendingDepositCount}',
                icon: Icons.south_west_rounded,
                tint: app.pendingDepositCount > 0
                    ? AppColors.gold
                    : AppColors.textTertiary,
                footnote: app.pendingDepositCount > 0
                    ? app.pendingDepositValue.asNaira
                    : null,
              ),
            ),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: MetricTile(
                label: 'To pay out',
                value: '${app.pendingWithdrawalCount}',
                icon: Icons.north_east_rounded,
                tint: app.pendingWithdrawalCount > 0
                    ? AppColors.gold
                    : AppColors.textTertiary,
                footnote: app.pendingWithdrawalCount > 0
                    ? app.pendingWithdrawalValue.asNaira
                    : null,
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        Row(
          children: [
            Expanded(
              child: MetricTile(
                label: 'Collected to date',
                value: collected.asNaira,
                icon: Icons.account_balance_wallet_rounded,
                tint: AppColors.success,
              ),
            ),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: MetricTile(
                label: 'Released to date',
                value: released.asNaira,
                icon: Icons.task_alt_rounded,
                tint: AppColors.info,
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.xl),

        // Money in / money out switch.
        Row(
          children: [
            Expanded(
              child: _Segment(
                label: 'Money in',
                count: app.pendingDepositCount,
                selected: !_outgoing,
                onTap: () => setState(() => _outgoing = false),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: _Segment(
                label: 'Money out',
                count: app.pendingWithdrawalCount,
                selected: _outgoing,
                onTap: () => setState(() => _outgoing = true),
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.lg),

        if (!_outgoing) ...[
          SizedBox(
            height: 34,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                _Chip(
                  label: 'Paystack',
                  selected: _paystack,
                  onTap: () => setState(() => _paystack = true),
                ),
                const SizedBox(width: AppSpacing.sm),
                _Chip(
                  label: 'To confirm',
                  count: app.pendingDepositCount,
                  selected: !_paystack && _inFilter == DepositStatus.pending,
                  onTap: () => setState(() {
                    _paystack = false;
                    _inFilter = DepositStatus.pending;
                  }),
                ),
                const SizedBox(width: AppSpacing.sm),
                _Chip(
                  label: 'Confirmed',
                  selected: !_paystack && _inFilter == DepositStatus.confirmed,
                  onTap: () => setState(() {
                    _paystack = false;
                    _inFilter = DepositStatus.confirmed;
                  }),
                ),
                const SizedBox(width: AppSpacing.sm),
                _Chip(
                  label: 'Rejected',
                  selected: !_paystack && _inFilter == DepositStatus.rejected,
                  onTap: () => setState(() {
                    _paystack = false;
                    _inFilter = DepositStatus.rejected;
                  }),
                ),
                const SizedBox(width: AppSpacing.sm),
                _Chip(
                  label: 'All receipts',
                  selected: !_paystack && _inFilter == null,
                  onTap: () => setState(() {
                    _paystack = false;
                    _inFilter = null;
                  }),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.lg),
          if (_paystack) ...[
            const AdminPaystackList(),
            const SizedBox(height: AppSpacing.lg),
            const _Footnote(
              text:
                  'Card, transfer and USSD payments through Paystack. Each is '
                  'credited the moment Paystack confirms it, there is nothing '
                  'to approve here.',
            ),
          ] else ...[
            AdminDepositList(claims: inList),
            const SizedBox(height: AppSpacing.lg),
            const _Footnote(
              text:
                  'Receipt claims for transfers to the collection account. Match each against the statement before confirming. Nothing reaches a wallet or a loan until you approve it.',
            ),
          ],
        ] else ...[
          SizedBox(
            height: 34,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                _Chip(
                  label: 'Pending',
                  count: app.pendingWithdrawalCount,
                  selected: _outFilter == WithdrawalStatus.pending,
                  onTap: () =>
                      setState(() => _outFilter = WithdrawalStatus.pending),
                ),
                const SizedBox(width: AppSpacing.sm),
                _Chip(
                  label: 'Approved',
                  selected: _outFilter == WithdrawalStatus.approved,
                  onTap: () =>
                      setState(() => _outFilter = WithdrawalStatus.approved),
                ),
                const SizedBox(width: AppSpacing.sm),
                _Chip(
                  label: 'Declined',
                  selected: _outFilter == WithdrawalStatus.declined,
                  onTap: () =>
                      setState(() => _outFilter = WithdrawalStatus.declined),
                ),
                const SizedBox(width: AppSpacing.sm),
                _Chip(
                  label: 'Everything',
                  selected: _outFilter == null,
                  onTap: () => setState(() => _outFilter = null),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.lg),
          if (outList.isEmpty)
            const EmptyState(
              icon: Icons.inbox_rounded,
              title: 'Nothing waiting',
              message:
                  'Withdrawal requests appear here the moment a customer submits one.',
            )
          else
            for (var i = 0; i < outList.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.md),
                child: _RequestCard(request: outList[i])
                    .animate(delay: (40 * i).ms)
                    .fadeIn()
                    .slideY(begin: 0.08),
              ),
          const SizedBox(height: AppSpacing.lg),
          const _Footnote(
            text:
                'The amount leaves the customer wallet the moment they request it, so it cannot be spent twice while you review. Declining refunds it in full and tells them why.',
          ),
        ],

        const SizedBox(height: AppSpacing.huge),
      ],
    );
  }
}

class _Segment extends StatelessWidget {
  const _Segment({
    required this.label,
    required this.count,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final int count;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: onTap,
    child: AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      height: 46,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: selected ? AppColors.goldWash : AppColors.surface,
        borderRadius: BorderRadius.circular(AppRadius.sm),
        border: Border.all(
          color: selected ? AppColors.gold : AppColors.stroke,
          width: selected ? 1.4 : 1,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: selected ? AppColors.gold : AppColors.textSecondary,
            ),
          ),
          if (count > 0) ...[
            const SizedBox(width: 7),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(
                color: AppColors.danger,
                borderRadius: BorderRadius.circular(AppRadius.pill),
              ),
              child: Text(
                '$count',
                style: const TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w800,
                  color: Colors.white,
                ),
              ),
            ),
          ],
        ],
      ),
    ),
  );
}

class _Footnote extends StatelessWidget {
  const _Footnote({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: TextStyle(
      fontSize: 11.5,
      height: 1.5,
      color: AppColors.textTertiary,
    ),
  );
}

class _Chip extends StatelessWidget {
  const _Chip({
    required this.label,
    required this.selected,
    required this.onTap,
    this.count = 0,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final int count;

  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: onTap,
    child: AnimatedContainer(
      duration: const Duration(milliseconds: 160),
      padding: const EdgeInsets.symmetric(horizontal: 14),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: selected ? AppColors.goldWash : AppColors.surface,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.all(color: selected ? AppColors.gold : AppColors.stroke),
      ),
      child: Row(
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: selected ? AppColors.gold : AppColors.textSecondary,
            ),
          ),
          if (count > 0) ...[
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(
                color: AppColors.gold,
                borderRadius: BorderRadius.circular(AppRadius.pill),
              ),
              child: Text(
                '$count',
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w800,
                  color: AppColors.textOnGold,
                ),
              ),
            ),
          ],
        ],
      ),
    ),
  );
}

class _RequestCard extends StatelessWidget {
  const _RequestCard({required this.request});
  final WithdrawalRequest request;

  @override
  Widget build(BuildContext context) {
    final app = context.read<AppState>();
    final canAct = app.adminRole.canApprovePayments;

    final tint = request.bounced
        ? AppColors.danger
        : request.isSending
        ? AppColors.info
        : switch (request.status) {
            WithdrawalStatus.pending => AppColors.gold,
            WithdrawalStatus.approved => AppColors.success,
            WithdrawalStatus.declined => AppColors.danger,
          };

    return KCard(
      borderColor: tint.withValues(alpha: 0.3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IconBadge(
                icon: Icons.north_east_rounded,
                color: tint,
                size: 44,
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      request.amount.asNaira,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.5,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      request.customerName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              StatusPill(
                label: (request.status == WithdrawalStatus.approved
                        ? request.stateLabel
                        : request.status.label)
                    .toUpperCase(),
                color: tint,
                dense: true,
              ),
            ],
          ),

          const SizedBox(height: AppSpacing.md),
          const HairLine(),
          const SizedBox(height: AppSpacing.md),

          _Line('Destination', '${request.bank} • ${request.destinationAccount}'),
          _Line('Requested', request.requestedAt.asDayTime),
          _Line('Reference', request.reference),
          if (request.reviewedAt != null)
            _Line(
              request.status == WithdrawalStatus.approved
                  ? 'Approved by'
                  : 'Declined by',
              '${request.reviewedBy} • ${request.reviewedAt!.asDay}',
            ),
          if (request.note.isNotEmpty) _Line('Reason', request.note),
          if (request.payoutProvider.isNotEmpty)
            _Line(
              'Sent by',
              request.payoutProvider == 'PAYSTACK' ? 'Paystack transfer' : 'Hand',
            ),
          if (request.payoutReference.isNotEmpty)
            _Line('Transfer reference', request.payoutReference),
          if (request.paidOutAt != null) _Line('Landed', request.paidOutAt!.asDayTime),
          if (request.payoutFailure.isNotEmpty)
            _Line(request.bounced ? 'Returned because' : 'Note', request.payoutFailure),

          if (request.isPending) ...[
            const SizedBox(height: AppSpacing.lg),
            if (request.age.inHours >= 24)
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.md),
                child: Row(
                  children: [
                    Icon(
                      Icons.schedule_rounded,
                      size: 14,
                      color: AppColors.danger,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      'Waiting ${request.age.inHours ~/ 24} day(s)',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: AppColors.danger,
                      ),
                    ),
                  ],
                ),
              ),
            Row(
              children: [
                Expanded(
                  child: GhostButton(
                    label: 'Decline',
                    danger: true,
                    onPressed: canAct
                        ? () => _decline(context, app, request)
                        : null,
                  ),
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: GoldButton(
                    label: 'Approve',
                    height: 54,
                    onPressed: canAct
                        ? () => _approve(context, app, request)
                        : null,
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            // Money already sent from the company account. Approving it the
            // ordinary way would have Paystack send it a second time.
            GhostButton(
              label: 'Paid by hand',
              icon: Icons.receipt_long_rounded,
              onPressed: canAct
                  ? () => _paidByHand(context, app, request)
                  : null,
            ),
            if (!canAct)
              Padding(
                padding: EdgeInsets.only(top: AppSpacing.sm),
                child: Text(
                  'Your role is read-only, so you cannot action payouts.',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: AppColors.textTertiary,
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }

  Future<void> _approve(
    BuildContext context,
    AppState app,
    WithdrawalRequest w,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Send ${w.amount.asNaira} to ${w.customerName}?'),
        content: Text(
          'Paystack transfers it to ${w.bank} ${w.destinationAccount}. If the '
          'bank refuses it, the full amount goes back to their wallet '
          'automatically. Already paid it yourself? Use Paid by hand instead.',
          style: TextStyle(color: AppColors.textSecondary, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(
              'Cancel',
              style: TextStyle(color: AppColors.textSecondary),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(
              'Approve and send',
              style: TextStyle(color: AppColors.success),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;

    await app.approveWithdrawal(w.id);
    if (!context.mounted) return;
    final error = app.lastError;
    if (error != null) {
      // Paystack refused, or the bank has no code it can send to. Nothing
      // left the account; the request is still waiting.
      showToast(context, error, error: true);
      return;
    }
    showToast(context, 'Approved, Paystack is sending it');
  }

  /// Records a transfer an admin already made from the company account.
  ///
  /// Paystack sends nothing. The bank's reference is required, so the record
  /// can be matched to the statement.
  Future<void> _paidByHand(
    BuildContext context,
    AppState app,
    WithdrawalRequest w,
  ) async {
    final reference = await showDialog<String>(
      context: context,
      builder: (_) => _PaidByHandDialog(request: w),
    );
    if (reference == null || !context.mounted) return;

    await app.approveWithdrawal(
      w.id,
      payoutReference: reference,
      paidByHand: true,
    );
    if (!context.mounted) return;
    final error = app.lastError;
    if (error != null) {
      showToast(context, error, error: true);
      return;
    }
    showToast(context, 'Recorded as paid by hand');
  }

  Future<void> _decline(
    BuildContext context,
    AppState app,
    WithdrawalRequest w,
  ) async {
    final controller = TextEditingController();

    final reason = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => Padding(
        padding: EdgeInsets.only(
          left: AppSpacing.xl,
          right: AppSpacing.xl,
          top: AppSpacing.sm,
          bottom: MediaQuery.of(sheetContext).viewInsets.bottom + AppSpacing.xl,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Decline this payout',
              style: Theme.of(sheetContext).textTheme.titleLarge,
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              '${w.amount.asNaira} goes straight back to ${w.customerName}. Tell them why.',
              style: TextStyle(
                fontSize: 12.5,
                height: 1.45,
                color: AppColors.textTertiary,
              ),
            ),
            const SizedBox(height: AppSpacing.xl),
            TextField(
              controller: controller,
              autofocus: true,
              maxLines: 3,
              maxLength: 140,
              style: const TextStyle(fontSize: 14.5),
              decoration: const InputDecoration(
                hintText: 'e.g. Account name does not match our records',
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            GhostButton(
              label: 'Decline and refund',
              danger: true,
              onPressed: () =>
                  Navigator.pop(sheetContext, controller.text.trim()),
            ),
          ],
        ),
      ),
    );

    if (reason == null || !context.mounted) return;

    await app.declineWithdrawal(w.id, reason);
    if (!context.mounted) return;
    final error = app.lastError;
    if (error != null) {
      showToast(context, error, error: true);
      return;
    }
    showToast(
      context,
      '${w.amount.asNaira} refunded to ${w.customerName}',
      error: true,
    );
  }
}

/// Asks for the bank's reference before a hand-made transfer is recorded.
class _PaidByHandDialog extends StatefulWidget {
  const _PaidByHandDialog({required this.request});

  final WithdrawalRequest request;

  @override
  State<_PaidByHandDialog> createState() => _PaidByHandDialogState();
}

class _PaidByHandDialogState extends State<_PaidByHandDialog> {
  final _reference = TextEditingController();

  @override
  void dispose() {
    _reference.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final w = widget.request;
    final enough = _reference.text.trim().length >= 3;
    return AlertDialog(
      title: Text('Already paid ${w.customerName}?'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Use this only if ${w.amount.asNaira} was already transferred to '
            '${w.bank} ${w.destinationAccount} by hand. It is recorded as paid '
            'and Paystack sends nothing.',
            style: TextStyle(color: AppColors.textSecondary, height: 1.5),
          ),
          const SizedBox(height: AppSpacing.md),
          TextField(
            controller: _reference,
            autofocus: true,
            maxLength: 120,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              hintText: 'Bank transfer reference',
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(
            'Cancel',
            style: TextStyle(color: AppColors.textSecondary),
          ),
        ),
        TextButton(
          onPressed: enough
              ? () => Navigator.pop(context, _reference.text.trim())
              : null,
          child: Text(
            'Record as paid',
            style: TextStyle(
              color: enough ? AppColors.success : AppColors.textTertiary,
            ),
          ),
        ),
      ],
    );
  }
}

class _Line extends StatelessWidget {
  const _Line(this.label, this.value);
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 92,
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              color: AppColors.textTertiary,
            ),
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    ),
  );
}
