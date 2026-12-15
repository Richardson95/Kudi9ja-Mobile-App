import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/formatters.dart';
import '../../data/api/api_exception.dart';
import '../../data/models/lending_admin.dart';
import '../../state/app_state.dart';
import '../../widgets/primitives.dart';
import 'admin_offline_loans_screen.dart';
import 'admin_users_screen.dart';

/// Every borrower one team member looks after, as on the website's Team page.
class AdminOfficerBookScreen extends StatefulWidget {
  const AdminOfficerBookScreen({super.key, required this.officerId, required this.name});
  final String officerId;
  final String name;

  @override
  State<AdminOfficerBookScreen> createState() => _AdminOfficerBookScreenState();
}

class _AdminOfficerBookScreenState extends State<AdminOfficerBookScreen> {
  List<OfficerBorrower>? _book;
  String? _error;

  @override
  void initState() {
    super.initState();
    final admin = context.read<AppState>().adminApi;
    admin?.officerBook(widget.officerId).then((b) {
      if (mounted) setState(() => _book = b);
    }).catchError((Object e) {
      if (mounted) setState(() => _error = e is ApiException ? e.message : 'Could not load the borrowers.');
    });
  }

  Future<void> _open(OfficerBorrower b) async {
    if (b.customerId.isEmpty) {
      await Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => AdminOfflineLoanScreen(importId: b.importedLoanId)),
      );
      return;
    }
    final customer = await context.read<AppState>().loadCustomer(b.customerId);
    if (!mounted || customer == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => AdminCustomerDetailScreen(customer: customer)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final book = _book;
    return Scaffold(
      appBar: AppBar(title: Text("${widget.name}'s borrowers")),
      body: Container(
        decoration: BoxDecoration(gradient: AppColors.nightGradient),
        child: SafeArea(
          top: false,
          child: ListView(
            padding: const EdgeInsets.all(AppSpacing.xl),
            children: [
              Text(
                "Lead first in each borrower's list; these are all the borrowers they look after.",
                style: TextStyle(fontSize: 12.5, color: AppColors.textSecondary),
              ),
              const SizedBox(height: AppSpacing.lg),
              if (_error != null)
                Text(_error!, style: TextStyle(color: AppColors.danger))
              else if (book == null)
                const Center(child: CircularProgressIndicator())
              else if (book.isEmpty)
                Text('No borrowers yet.', style: TextStyle(fontSize: 13, color: AppColors.textTertiary))
              else
                KCard(
                  padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg, vertical: AppSpacing.xs),
                  child: Column(
                    children: [
                      for (var i = 0; i < book.length; i++) ...[
                        if (i > 0) const HairLine(),
                        InkWell(
                          onTap: () => _open(book[i]),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(book[i].name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
                                      Text(
                                        '${book[i].customerRef.isEmpty ? 'Not signed up' : book[i].customerRef} · since ${book[i].assignedAt.asDay}',
                                        style: TextStyle(fontSize: 11.5, color: AppColors.textTertiary),
                                      ),
                                    ],
                                  ),
                                ),
                                if (book[i].lead) StatusPill(label: 'Lead', color: AppColors.gold, dense: true),
                                Icon(Icons.chevron_right_rounded, color: AppColors.textTertiary),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
