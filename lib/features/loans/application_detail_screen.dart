import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/formatters.dart';
import '../../data/models/loan_application.dart';
import '../../data/models/platform_settings.dart';
import '../../state/app_state.dart';
import '../../widgets/file_opener.dart';
import '../../widgets/primitives.dart';
import 'loan_detail_screen.dart';
import 'terms_offer_card.dart';

/// Colour for an application's status, the same on every list.
Color applicationColor(LoanApplicationStatus s) => switch (s) {
      LoanApplicationStatus.pending => AppColors.gold,
      LoanApplicationStatus.offered => AppColors.info,
      LoanApplicationStatus.approved => AppColors.success,
      LoanApplicationStatus.rejected => AppColors.danger,
      _ => AppColors.textTertiary,
    };

/// One of the customer's applications in full: what they asked for, what
/// they sent with it, and what became of it.
class ApplicationDetailScreen extends StatefulWidget {
  const ApplicationDetailScreen({super.key, required this.application});

  final LoanApplication application;

  @override
  State<ApplicationDetailScreen> createState() => _ApplicationDetailScreenState();
}

class _ApplicationDetailScreenState extends State<ApplicationDetailScreen> {
  late LoanApplication _a = widget.application;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    // The list carries the summary; the full record has the files.
    context.read<AppState>().loadMyApplication(_a.id).then((full) {
      if (full != null && mounted) setState(() => _a = full);
    });
  }

  Future<void> _withdraw() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Withdraw this application?'),
        content: const Text('It stops being reviewed. You can apply again later.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Keep it')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Withdraw')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    final app = context.read<AppState>();
    await app.withdrawLoanApplication(_a.id);
    if (!mounted) return;
    setState(() => _busy = false);
    final full = await app.loadMyApplication(_a.id);
    if (full != null && mounted) setState(() => _a = full);
    if (mounted) showToast(context, 'Application withdrawn');
  }

  @override
  Widget build(BuildContext context) {
    final a = _a;
    final offer = a.offer;
    final freq = a.repaymentFrequency.label;

    return Scaffold(
      appBar: AppBar(title: Text('${a.amount.asNaira} application')),
      body: Container(
        decoration: BoxDecoration(gradient: AppColors.nightGradient),
        child: SafeArea(
          top: false,
          child: ListView(
            padding: const EdgeInsets.all(AppSpacing.xl),
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      a.purpose,
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                    ),
                  ),
                  StatusPill(label: a.status.label.toUpperCase(), color: applicationColor(a.status)),
                ],
              ),
              const SizedBox(height: 4),
              Text('Sent ${a.submittedAt.asDayTime}',
                  style: TextStyle(fontSize: 12, color: AppColors.textTertiary)),
              const SizedBox(height: AppSpacing.lg),

              if (a.rejectionReason.isNotEmpty) ...[
                _Note(title: 'Declined', text: a.rejectionReason, color: AppColors.danger),
                const SizedBox(height: AppSpacing.lg),
              ],
              if (a.status == LoanApplicationStatus.termsDeclined) ...[
                _Note(
                  title: 'Terms turned down',
                  text: 'You turned down the new terms, so nothing was lent and this application is closed.',
                  color: AppColors.textTertiary,
                ),
                const SizedBox(height: AppSpacing.lg),
              ],
              if (a.isOffered && offer != null) ...[
                TermsOfferCard(application: a),
                const SizedBox(height: AppSpacing.lg),
              ],
              if (a.isPending) ...[
                GhostButton(label: 'Withdraw application', onPressed: _busy ? null : _withdraw),
                const SizedBox(height: AppSpacing.lg),
              ],
              if (a.loanId.isNotEmpty) ...[
                GoldButton(
                  label: 'View loan',
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => LoanDetailScreen(loanId: a.loanId)),
                  ),
                ),
                const SizedBox(height: AppSpacing.lg),
              ],

              const SectionHeader(title: 'The loan'),
              KCard(
                child: Column(
                  children: [
                    _Row('Amount asked for', a.amount.asNaira),
                    if (offer?.amount != null && offer!.amount != a.amount)
                      _Row('Amount offered', offer.amount!.asNaira),
                    _Row('Length asked for', '${a.tenureMonths} months, $freq'),
                    if (offer != null && offer.months != a.tenureMonths)
                      _Row('Length offered', '${offer.months} months, $freq'),
                    _Row('Purpose', a.purpose),
                    if (offer != null)
                      _Row('Interest (flat)', PlatformSettings.ratePct(offer.flatRate * 100)),
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.xl),

              const SectionHeader(title: 'Your business'),
              KCard(
                child: Column(
                  children: [
                    _Row('Name', a.businessName),
                    if (a.businessAddress.isNotEmpty) _Row('Address', a.businessAddress),
                    if (a.monthlyIncome > 0) _Row('Monthly income', a.monthlyIncome.asNaira),
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.xl),

              const SectionHeader(title: 'Progress'),
              KCard(
                child: Column(
                  children: [
                    _Row('Sent', a.submittedAt.asDayTime),
                    if (offer != null) _Row('New terms sent', offer.offeredAt.asDayTime),
                    if (offer?.agreedAt != null) _Row('You agreed', offer!.agreedAt!.asDayTime),
                    if (a.reviewedAt != null)
                      _Row(a.status == LoanApplicationStatus.cancelled ? 'Withdrawn' : 'Decided',
                          a.reviewedAt!.asDayTime),
                    _Row('Status', a.status.label),
                  ],
                ),
              ),

              for (final g in a.guarantors) ...[
                const SizedBox(height: AppSpacing.xl),
                const SectionHeader(title: 'Guarantor'),
                KCard(
                  child: Column(
                    children: [
                      _Row('Name', g.fullName),
                      _Row('Relationship', g.relationship),
                      _Row('Phone', g.phone),
                      _Row('BVN', g.bvn),
                      _Row('Address', [g.address, g.localGovernment, g.state].where((x) => x.isNotEmpty).join(', ')),
                      _Row('Landmark', g.landmark),
                      if (g.occupation.isNotEmpty) _Row('Occupation', g.occupation),
                      if (g.email.isNotEmpty) _Row('Email', g.email),
                    ],
                  ),
                ),
              ],

              const SizedBox(height: AppSpacing.xl),
              const SectionHeader(title: 'Documents you sent'),
              if (a.documents.isEmpty)
                Text('No documents to show.', style: TextStyle(fontSize: 12.5, color: AppColors.textTertiary))
              else
                for (final d in a.documents) ...[
                  KCard(
                    child: InkWell(
                      onTap: () => openAuthedFile(context, url: d.url, label: d.label, contentType: d.contentType),
                      child: Row(
                        children: [
                          Icon(d.isImage ? Icons.image_outlined : Icons.description_outlined,
                              size: 18, color: AppColors.gold),
                          const SizedBox(width: AppSpacing.md),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(d.label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                                if (d.label == 'Bank statement' && a.statementPassword.isNotEmpty)
                                  Text('Password: ${a.statementPassword}',
                                      style: TextStyle(fontSize: 11.5, color: AppColors.textTertiary)),
                              ],
                            ),
                          ),
                          Icon(Icons.open_in_new_rounded, size: 16, color: AppColors.textTertiary),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                ],
            ],
          ),
        ),
      ),
    );
  }
}

class _Note extends StatelessWidget {
  const _Note({required this.title, required this.text, required this.color});
  final String title;
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(AppSpacing.md),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(AppRadius.sm),
          border: Border.all(color: color.withValues(alpha: 0.35)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800, color: color)),
            const SizedBox(height: 4),
            Text(text, style: TextStyle(fontSize: 12, height: 1.45, color: AppColors.textSecondary)),
          ],
        ),
      );
}

class _Row extends StatelessWidget {
  const _Row(this.label, this.value);
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 130,
              child: Text(label, style: TextStyle(fontSize: 11.5, color: AppColors.textTertiary)),
            ),
            Expanded(
              child: Text(value.isEmpty ? '-' : value,
                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
            ),
          ],
        ),
      );
}
