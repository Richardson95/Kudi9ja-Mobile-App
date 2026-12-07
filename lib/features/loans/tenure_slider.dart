import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../data/models/platform_settings.dart';
import '../../widgets/primitives.dart';
import '../admin/admin_number_field.dart';

/// Picks a repayment period anywhere from one month to the platform maximum.
///
/// Every tenure is priced separately, so the rate for the tenure typed is
/// shown beside it: choosing a period is choosing a price, and a borrower
/// should never make that choice blind. Months are typed into a box, as on
/// the website; there are no sliders anywhere in Kudi9ja.
class TenureSlider extends StatelessWidget {
  const TenureSlider({
    super.key,
    required this.tenure,
    required this.onChanged,
    this.terms,
  });

  final int tenure;
  final ValueChanged<int> onChanged;

  /// The rate card to draw, the borrower's own. The standard one if unset.
  final LendingTerms? terms;

  @override
  Widget build(BuildContext context) {
    final t = terms ?? settings.lending;
    final max = t.maxTenureMonths;
    final months = tenure.clamp(1, max);
    final perMonth = t.rateFor(months) * 100 / months;

    return KCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Text(
                  '$months ${months == 1 ? 'month' : 'months'}',
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.5,
                  ),
                ),
              ),
              StatusPill(
                label: '${PlatformSettings.ratePct(t.rateFor(months) * 100)} FLAT',
                color: AppColors.gold,
                dense: true,
              ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            '${perMonth.toStringAsFixed(2)}% a month',
            style: TextStyle(
              fontSize: 12,
              color: AppColors.textTertiary,
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              SizedBox(
                width: 120,
                child: AdminNumberField(
                  value: months.toDouble(),
                  min: 1,
                  suffix: 'months',
                  onChanged: (v) {
                    final n = v.round();
                    if (n >= 1 && n <= max) onChanged(n);
                  },
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  'Type 1 to $max months',
                  style: TextStyle(fontSize: 11.5, color: AppColors.textTertiary),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
