import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

import '../../core/constants/app_config.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/formatters.dart';
import '../../data/api/api_exception.dart';
import '../../state/app_state.dart';
import '../../widgets/primitives.dart';

/// Download a copy of everything held, or close the account. The same as the
/// website's Privacy and your data page.
class PrivacyScreen extends StatefulWidget {
  const PrivacyScreen({super.key});

  @override
  State<PrivacyScreen> createState() => _PrivacyScreenState();
}

class _PrivacyScreenState extends State<PrivacyScreen> {
  Map<String, dynamic>? _closure;
  bool _exporting = false;

  @override
  void initState() {
    super.initState();
    _loadClosure();
  }

  Future<void> _loadClosure() async {
    final api = context.read<AppState>().api;
    if (api == null) return;
    try {
      final c = await api.closureEligibility();
      if (mounted) setState(() => _closure = c);
    } on ApiException catch (e) {
      if (mounted) showToast(context, e.message, error: true);
    }
  }

  Future<void> _export() async {
    final api = context.read<AppState>().api;
    if (api == null) return;
    setState(() => _exporting = true);
    try {
      final data = await api.dataExport();
      final dir = await getApplicationDocumentsDirectory();
      final day = DateTime.now().toIso8601String().substring(0, 10);
      final file = File('${dir.path}/kudi9ja-my-data-$day.json');
      await file.writeAsString(const JsonEncoder.withIndent('  ').convert(data), flush: true);
      final result = await OpenFilex.open(file.path, type: 'application/json');
      if (!mounted) return;
      showToast(
        context,
        result.type == ResultType.done ? 'Your data is ready' : 'Your data was saved to ${file.path}',
      );
    } on ApiException catch (e) {
      if (mounted) showToast(context, e.message, error: true);
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = _closure;
    final canClose = c?['canClose'] == true;
    final blockers = (c?['blockers'] as List? ?? const []).map((e) => '$e').toList();
    double money(String k) => (c?[k] as num?)?.toDouble() ?? 0;

    return Scaffold(
      appBar: AppBar(title: const Text('Privacy and your data')),
      body: Container(
        decoration: BoxDecoration(gradient: AppColors.nightGradient),
        child: SafeArea(
          top: false,
          child: ListView(
            padding: const EdgeInsets.all(AppSpacing.xl),
            children: [
              Text('Questions about your data: ${AppConfig.privacyEmail}',
                  style: TextStyle(fontSize: 12, color: AppColors.textTertiary)),
              const SizedBox(height: AppSpacing.lg),
              const SectionHeader(title: 'A copy of your data'),
              KCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Everything we hold about you, your profile, transactions, loans, card payments, '
                      'agreements and signature, loan groups, notifications, and your Help & complaints '
                      'conversations, in one file you can keep. Files you sent in a conversation are listed '
                      'by name; open them from Help & complaints.',
                      style: TextStyle(fontSize: 12.5, height: 1.45, color: AppColors.textSecondary),
                    ),
                    const SizedBox(height: AppSpacing.md),
                    GhostButton(
                      label: _exporting ? 'Preparing...' : 'Download my data',
                      icon: Icons.download_rounded,
                      onPressed: _exporting ? null : _export,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.xl),
              const SectionHeader(title: 'Close your account'),
              KCard(
                child: c == null
                    ? const Padding(
                        padding: EdgeInsets.all(AppSpacing.md),
                        child: Center(child: CircularProgressIndicator()),
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _Line('In your wallet', money('walletBalance').asNaira),
                          _Line('Owed on loans', money('outstandingOnLoans').asNaira),
                          const SizedBox(height: AppSpacing.md),
                          if (canClose)
                            Text('Closing cannot be undone. ${c['retentionNote'] ?? ''}',
                                style: TextStyle(fontSize: 12, height: 1.45, color: AppColors.gold))
                          else ...[
                            Text('Not yet', style: TextStyle(fontWeight: FontWeight.w800, color: AppColors.danger)),
                            for (final b in blockers)
                              Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: Text('* $b',
                                    style: TextStyle(fontSize: 12, height: 1.4, color: AppColors.textSecondary)),
                              ),
                          ],
                          const SizedBox(height: AppSpacing.md),
                          GhostButton(
                            label: 'Close my account',
                            icon: Icons.no_accounts_outlined,
                            danger: true,
                            onPressed: canClose
                                ? () => showModalBottomSheet<void>(
                                      context: context,
                                      isScrollControlled: true,
                                      builder: (_) => const _CloseAccountSheet(),
                                    )
                                : null,
                          ),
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

class _CloseAccountSheet extends StatefulWidget {
  const _CloseAccountSheet();

  @override
  State<_CloseAccountSheet> createState() => _CloseAccountSheetState();
}

class _CloseAccountSheetState extends State<_CloseAccountSheet> {
  final _code = TextEditingController();
  final _password = TextEditingController();
  final _reason = TextEditingController();
  bool _sent = false;
  bool _busy = false;

  @override
  void dispose() {
    _code.dispose();
    _password.dispose();
    _reason.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final api = context.read<AppState>().api;
    if (api == null) return;
    setState(() => _busy = true);
    try {
      await api.requestClosureCode();
      if (mounted) setState(() => _sent = true);
    } on ApiException catch (e) {
      if (mounted) showToast(context, e.message, error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _close() async {
    final app = context.read<AppState>();
    final api = app.api;
    if (api == null) return;
    setState(() => _busy = true);
    try {
      final done = await api.closeAccount(
        code: _code.text.trim(),
        password: _password.text,
        reason: _reason.text.trim(),
      );
      if (!mounted) return;
      final until = DateTime.tryParse('${done['retainUntil'] ?? ''}');
      showToast(context,
          'Your account is closed.${until != null ? ' Records are kept until ${until.asDay}, as the law requires.' : ''}');
      Navigator.of(context).popUntil((r) => r.isFirst);
      await app.signOut();
    } on ApiException catch (e) {
      if (mounted) {
        setState(() => _busy = false);
        showToast(context, e.message, error: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final ready = _code.text.trim().length >= 6 && _password.text.isNotEmpty && _reason.text.trim().length >= 3;
    return Padding(
      padding: EdgeInsets.fromLTRB(
          AppSpacing.xl, AppSpacing.xl, AppSpacing.xl, MediaQuery.of(context).viewInsets.bottom + AppSpacing.xl),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Close your account', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
          const SizedBox(height: 4),
          Text('We will email you a code to confirm it is you.',
              style: TextStyle(fontSize: 12, color: AppColors.textTertiary)),
          const SizedBox(height: AppSpacing.lg),
          if (!_sent) ...[
            Text(
              'Once closed you cannot sign in again, and this account number cannot be reused. You are taken '
              'out of any loan group, and any open conversation with us is closed. Your transaction records '
              'and your conversations with us, with the files in them, are kept for the period the law '
              'requires, then deleted.',
              style: TextStyle(fontSize: 12.5, height: 1.45, color: AppColors.textSecondary),
            ),
            const SizedBox(height: AppSpacing.lg),
            GoldButton(label: 'Email me a code', onPressed: _busy ? null : _send),
          ] else ...[
            TextField(
              controller: _code,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Code from your email'),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: AppSpacing.md),
            TextField(
              controller: _password,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'Your password'),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: AppSpacing.md),
            TextField(
              controller: _reason,
              maxLines: 3,
              maxLength: 500,
              decoration: const InputDecoration(labelText: 'Why are you leaving?'),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: AppSpacing.md),
            GhostButton(
              label: 'Close account permanently',
              danger: true,
              onPressed: ready && !_busy ? _close : null,
            ),
          ],
        ],
      ),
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
          children: [
            Expanded(child: Text(label, style: TextStyle(fontSize: 12, color: AppColors.textTertiary))),
            Text(value, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
          ],
        ),
      );
}
