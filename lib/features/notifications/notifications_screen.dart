import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/formatters.dart';
import '../../data/models/app_notification.dart';
import '../../state/app_state.dart';
import '../../widgets/primitives.dart';
import '../../data/api/api_exception.dart';
import '../admin/admin_lending_widgets.dart' show confirmAction;

class NotificationsScreen extends StatefulWidget {
  const NotificationsScreen({super.key});

  @override
  State<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends State<NotificationsScreen> {
  @override
  void initState() {
    super.initState();
    // Opening the centre is what marks everything as seen, after reading
    // what is there now, so a decision made a minute ago is on the list
    // rather than waiting for the next refresh.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final app = context.read<AppState>();
      await app.refreshNotifications();
      if (mounted) await app.markNotificationsRead();
    });
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final items = app.notifications;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Notifications'),
        actions: [
          if (items.isNotEmpty)
            TextButton(
              onPressed: () async {
                final ok = await confirmAction(
                  context,
                  title: 'Clear notifications?',
                  message: 'They are removed from this list. Security alerts are kept on record.',
                  confirm: 'Clear',
                );
                if (!ok) return;
                await app.clearNotifications();
                if (context.mounted) showToast(context, 'Cleared');
              },
              child: Text(
                'Clear',
                style: TextStyle(color: AppColors.gold, fontSize: 13),
              ),
            ),
        ],
      ),
      body: Container(
        decoration: BoxDecoration(gradient: AppColors.nightGradient),
        child: SafeArea(
          top: false,
          child: ListView(
            padding: const EdgeInsets.all(AppSpacing.xl),
            children: [
              if (items.isEmpty)
                const SizedBox(
                  height: 280,
                  child: EmptyState(
                    icon: Icons.notifications_none_rounded,
                    title: 'No notifications',
                    message: 'Payments, loans and replies from the team show up here.',
                  ),
                )
              else
                for (var i = 0; i < items.length; i++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: AppSpacing.md),
                    child: _NotificationCard(item: items[i])
                        .animate(delay: (40 * i).ms)
                        .fadeIn()
                        .slideY(begin: 0.1),
                  ),
              const SizedBox(height: AppSpacing.md),
              const _Preferences(),
            ],
          ),
        ),
      ),
    );
  }
}

/// "What to tell me about": a switch per kind; the ones too important to
/// miss cannot be switched off.
class _Preferences extends StatefulWidget {
  const _Preferences();

  @override
  State<_Preferences> createState() => _PreferencesState();
}

class _PreferencesState extends State<_Preferences> {
  List<Map<String, dynamic>>? _prefs;
  String? _busy;

  @override
  void initState() {
    super.initState();
    final api = context.read<AppState>().api;
    api?.notificationPreferences().then((p) {
      if (mounted) setState(() => _prefs = p);
    }).catchError((_) {});
  }

  Future<void> _set(String kind, bool on) async {
    final api = context.read<AppState>().api;
    if (api == null) return;
    setState(() => _busy = kind);
    try {
      final updated = await api.setNotificationPreference(kind, on);
      if (mounted) setState(() => _prefs = updated);
    } on ApiException catch (e) {
      if (mounted) showToast(context, e.message, error: true);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final prefs = _prefs;
    if (prefs == null || prefs.isEmpty) return const SizedBox.shrink();
    return KCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('What to tell me about', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: AppSpacing.sm),
          for (final p in prefs)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('${p['label'] ?? p['kind']}',
                            style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                        if (p['canBeSwitchedOff'] != true)
                          Text('${p['whyNot'] ?? 'Always on, too important to miss.'}',
                              style: TextStyle(fontSize: 11.5, color: AppColors.textTertiary)),
                      ],
                    ),
                  ),
                  Switch(
                    value: p['enabled'] == true,
                    onChanged: p['canBeSwitchedOff'] != true || _busy != null
                        ? null
                        : (on) => _set('${p['kind']}', on),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

(IconData, Color) styleFor(NotifyKind kind) => switch (kind) {
  NotifyKind.repaymentDue => (Icons.event_rounded, AppColors.danger),
  NotifyKind.repaymentPaid => (Icons.check_circle_rounded, AppColors.success),
  NotifyKind.security => (Icons.shield_rounded, AppColors.info),
  NotifyKind.general => (Icons.info_outline_rounded, AppColors.textSecondary),
  NotifyKind.support => (Icons.support_agent_rounded, AppColors.gold),
};

class _NotificationCard extends StatelessWidget {
  const _NotificationCard({required this.item});
  final AppNotification item;

  @override
  Widget build(BuildContext context) {
    final (icon, color) = styleFor(item.kind);

    return KCard(
      borderColor: item.read ? null : color.withValues(alpha: 0.3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          IconBadge(icon: icon, color: color, size: 42),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        item.title,
                        style: const TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (!item.read)
                      Container(
                        width: 7,
                        height: 7,
                        margin: const EdgeInsets.only(left: 6, top: 4),
                        decoration: BoxDecoration(
                          color: AppColors.gold,
                          shape: BoxShape.circle,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  item.body,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.5,
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                Row(
                  children: [
                    Text(
                      item.date.relative,
                      style: TextStyle(
                        fontSize: 11,
                        color: AppColors.textTertiary,
                      ),
                    ),
                    if (item.amount != null && item.amount! > 0) ...[
                      const Spacer(),
                      Text(
                        item.amount!.asNaira,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w800,
                          color: color,
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
