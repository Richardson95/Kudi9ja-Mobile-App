import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/formatters.dart';
import '../../data/api/api_exception.dart';
import '../../data/legal/agreement_pdf.dart' show saveFileAndOpen;
import '../../data/models/lending_admin.dart';
import '../../data/reports/report_files.dart';
import '../../state/app_state.dart';
import '../../widgets/primitives.dart';

enum _Range { month, lastMonth, year, all, custom }

extension on _Range {
  String get label => switch (this) {
    _Range.month => 'This month',
    _Range.lastMonth => 'Last month',
    _Range.year => 'This year',
    _Range.all => 'All time',
    _Range.custom => 'Choose dates',
  };
}

enum _Format { excel, pdf }

/// Reports to download as Excel or PDF. The server gathers the rows (and logs
/// who took them); the file is built here on the phone.
class AdminReportsScreen extends StatefulWidget {
  const AdminReportsScreen({super.key});

  @override
  State<AdminReportsScreen> createState() => _AdminReportsScreenState();
}

class _AdminReportsScreenState extends State<AdminReportsScreen> {
  _Range _range = _Range.month;
  DateTime? _from;
  DateTime? _to;
  (ExportReportName, _Format)? _busy;

  (DateTime?, DateTime?) get _period {
    final now = DateTime.now();
    return switch (_range) {
      _Range.month => (DateTime(now.year, now.month, 1), now),
      _Range.lastMonth => (DateTime(now.year, now.month - 1, 1), DateTime(now.year, now.month, 0)),
      _Range.year => (DateTime(now.year, 1, 1), now),
      _Range.custom => (_from, _to),
      _Range.all => (null, null),
    };
  }

  bool get _badRange => _range == _Range.custom && _from != null && _to != null && _from!.isAfter(_to!);

  Future<void> _download(ExportReportName name, _Format format) async {
    final admin = context.read<AppState>().adminApi;
    if (admin == null) return;
    setState(() => _busy = (name, format));
    try {
      final (from, to) = _period;
      final report = await admin.exportReport(name, from: from, to: to);
      if (!mounted) return;
      if (report.rows.isEmpty) {
        showToast(context, 'Nothing in ${report.title.toLowerCase()} for ${report.period.toLowerCase()}.');
        return;
      }
      final stem = reportFileStem(report);
      if (format == _Format.excel) {
        await saveFileAndOpen(context, reportExcel(report), '$stem.xlsx',
            mime: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet', kind: 'Excel');
      } else {
        final bytes = await reportPdf(report);
        if (!mounted) return;
        await saveFileAndOpen(context, bytes, '$stem.pdf', mime: 'application/pdf', kind: 'PDF');
      }
      if (mounted) showToast(context, '${report.title} downloaded · ${report.rows.length.asPlain} rows');
    } on ApiException catch (e) {
      if (mounted) showToast(context, e.message, error: true);
    } catch (_) {
      if (mounted) showToast(context, 'The report could not be downloaded. Try again.', error: true);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _pick(bool from) async {
    final picked = await showDatePicker(
      context: context,
      firstDate: DateTime(2024),
      lastDate: DateTime.now(),
      initialDate: (from ? _from : _to) ?? DateTime.now(),
    );
    if (picked != null) setState(() => from ? _from = picked : _to = picked);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Reports')),
      body: Container(
        decoration: BoxDecoration(gradient: AppColors.nightGradient),
        child: SafeArea(
          top: false,
          child: ListView(
            padding: const EdgeInsets.all(AppSpacing.xl),
            children: [
              Text(
                'Download for Excel, or as a PDF to print or share. Every download is recorded in the audit log.',
                style: TextStyle(fontSize: 13, color: AppColors.textSecondary),
              ),
              const SizedBox(height: AppSpacing.lg),
              KCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Period', style: TextStyle(fontWeight: FontWeight.w700)),
                    const SizedBox(height: AppSpacing.md),
                    Wrap(
                      spacing: AppSpacing.sm,
                      runSpacing: AppSpacing.sm,
                      children: [
                        for (final r in _Range.values)
                          ChoiceChip(
                            label: Text(r.label),
                            selected: _range == r,
                            onSelected: (_) => setState(() => _range = r),
                          ),
                      ],
                    ),
                    if (_range == _Range.custom) ...[
                      const SizedBox(height: AppSpacing.md),
                      Row(
                        children: [
                          Expanded(child: _DateBox(label: 'From', value: _from, onTap: () => _pick(true))),
                          const SizedBox(width: AppSpacing.md),
                          Expanded(child: _DateBox(label: 'To', value: _to, onTap: () => _pick(false))),
                        ],
                      ),
                      if (_badRange) ...[
                        const SizedBox(height: AppSpacing.sm),
                        Text('Ends before it starts', style: TextStyle(fontSize: 12, color: AppColors.danger)),
                      ],
                    ],
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.lg),
              for (final r in ExportReportName.values)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.md),
                  child: KCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            IconBadge(icon: _icon(r), size: 42),
                            const SizedBox(width: AppSpacing.md),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(r.label, style: const TextStyle(fontWeight: FontWeight.w700)),
                                  Text(r.blurb, style: TextStyle(fontSize: 12, color: AppColors.textTertiary)),
                                  const SizedBox(height: 4),
                                  Text('Dated by when it ${r.dated}.',
                                      style: TextStyle(fontSize: 11.5, color: AppColors.textTertiary)),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.md),
                        Row(
                          children: [
                            _FormatButton(
                              label: 'Excel',
                              icon: Icons.grid_on_rounded,
                              busy: _busy == (r, _Format.excel),
                              onPressed: _busy != null || _badRange ? null : () => _download(r, _Format.excel),
                            ),
                            const SizedBox(width: AppSpacing.sm),
                            _FormatButton(
                              label: 'PDF',
                              icon: Icons.description_outlined,
                              busy: _busy == (r, _Format.pdf),
                              onPressed: _busy != null || _badRange ? null : () => _download(r, _Format.pdf),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  IconData _icon(ExportReportName r) => switch (r) {
    ExportReportName.customers => Icons.people_alt_outlined,
    ExportReportName.loans => Icons.volunteer_activism_outlined,
    ExportReportName.repayments => Icons.receipt_long_outlined,
    ExportReportName.transactions => Icons.account_balance_outlined,
    ExportReportName.paystack => Icons.south_west_rounded,
    ExportReportName.withdrawals => Icons.north_east_rounded,
    ExportReportName.applications => Icons.assignment_outlined,
  };
}

class _DateBox extends StatelessWidget {
  const _DateBox({required this.label, required this.value, required this.onTap});
  final String label;
  final DateTime? value;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(AppRadius.md),
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md, vertical: AppSpacing.md),
      decoration: BoxDecoration(
        border: Border.all(color: AppColors.stroke),
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(fontSize: 11.5, color: AppColors.textTertiary)),
          const SizedBox(height: 2),
          Text(value?.asDay ?? 'Choose', style: const TextStyle(fontWeight: FontWeight.w700)),
        ],
      ),
    ),
  );
}

class _FormatButton extends StatelessWidget {
  const _FormatButton({required this.label, required this.icon, required this.busy, this.onPressed});
  final String label;
  final IconData icon;
  final bool busy;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
    onPressed: onPressed,
    icon: busy
        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
        : Icon(icon, size: 16),
    label: Text(label),
    style: OutlinedButton.styleFrom(
      foregroundColor: AppColors.textPrimary,
      side: BorderSide(color: AppColors.stroke),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.md)),
    ),
  );
}
