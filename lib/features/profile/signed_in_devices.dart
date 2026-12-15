import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/formatters.dart';
import '../../data/api/api_exception.dart';
import '../../state/app_state.dart';
import '../../widgets/primitives.dart';
import '../admin/admin_lending_widgets.dart' show confirmAction;

/// Where the account is signed in, with a way to end any other session or
/// every session at once, as on the website's Security page.
class SignedInDevices extends StatefulWidget {
  const SignedInDevices({super.key});

  @override
  State<SignedInDevices> createState() => _SignedInDevicesState();
}

class _SignedInDevicesState extends State<SignedInDevices> {
  List<Map<String, dynamic>>? _sessions;
  String? _error;
  String? _ending;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final api = context.read<AppState>().api;
    if (api == null) return;
    try {
      final list = await api.sessions();
      if (mounted) {
        setState(() {
          _sessions = list;
          _error = null;
        });
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _end(String id) async {
    final api = context.read<AppState>().api;
    if (api == null) return;
    setState(() => _ending = id);
    try {
      await api.endSession(id);
      if (!mounted) return;
      showToast(context, 'Signed out of that device');
      await _load();
    } on ApiException catch (e) {
      if (mounted) showToast(context, e.message, error: true);
    } finally {
      if (mounted) setState(() => _ending = null);
    }
  }

  Future<void> _endAll() async {
    final app = context.read<AppState>();
    final ok = await confirmAction(
      context,
      title: 'Sign out of every device?',
      message: 'Including this one. You will need your password to come back in.',
      confirm: 'Sign out everywhere',
      danger: true,
    );
    if (!ok || !mounted) return;
    try {
      await app.api?.signOutEverywhere();
    } on ApiException catch (e) {
      if (mounted) showToast(context, e.message, error: true);
      return;
    }
    await app.signOut();
    if (mounted) Navigator.of(context).popUntil((r) => r.isFirst);
  }

  @override
  Widget build(BuildContext context) {
    final sessions = _sessions;
    return KCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text('Signed-in devices', style: Theme.of(context).textTheme.titleMedium)),
              TextButton(
                onPressed: _endAll,
                child: Text('Sign out everywhere', style: TextStyle(color: AppColors.gold, fontWeight: FontWeight.w700)),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          if (_error != null)
            Text(_error!, style: TextStyle(color: AppColors.danger, fontSize: 12.5))
          else if (sessions == null)
            const Padding(
              padding: EdgeInsets.all(AppSpacing.lg),
              child: Center(child: CircularProgressIndicator()),
            )
          else
            for (final s in sessions) _row(s),
        ],
      ),
    );
  }

  Widget _row(Map<String, dynamic> s) {
    final id = '${s['id'] ?? ''}';
    final device = '${s['device'] ?? ''}';
    final current = s['current'] == true;
    final ip = '${s['ipAddress'] ?? ''}';
    final seen = DateTime.tryParse('${s['lastSeenAt'] ?? s['createdAt'] ?? ''}')?.toLocal();
    final phone = RegExp('android|iphone|mobile|app', caseSensitive: false).hasMatch(device);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: AppColors.surfaceAlt,
              borderRadius: BorderRadius.circular(AppRadius.md),
            ),
            child: Icon(phone ? Icons.smartphone_rounded : Icons.laptop_rounded, size: 20, color: AppColors.textSecondary),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: AppSpacing.sm,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(device, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
                    if (current)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: AppColors.success.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(99),
                        ),
                        child: Text('This device',
                            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: AppColors.success)),
                      ),
                  ],
                ),
                Text(
                  '${ip.isEmpty ? '' : '$ip · '}active ${seen == null ? '' : seen.relative.toLowerCase()}',
                  style: TextStyle(fontSize: 11.5, color: AppColors.textTertiary),
                ),
              ],
            ),
          ),
          if (!current)
            TextButton.icon(
              onPressed: _ending == null ? () => _end(id) : null,
              icon: _ending == id
                  ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.logout_rounded, size: 16),
              label: const Text('Sign out'),
            ),
        ],
      ),
    );
  }
}
