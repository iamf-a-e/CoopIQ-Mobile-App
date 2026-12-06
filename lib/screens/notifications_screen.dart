import 'package:flutter/material.dart';
import '../core/app_state.dart';
import '../core/market.dart';
import '../core/settings.dart';
import '../core/theme.dart';
import '../core/vet_desk.dart';
import '../services/inbox.dart';
import 'admin_screen.dart';
import 'profile_pages.dart';

IconData _icon(String kind) {
  if (kind.startsWith('visit')) return Icons.home_work_outlined;
  if (kind.startsWith('request')) return Icons.medical_services_outlined;
  if (kind.startsWith('wallet')) return Icons.account_balance_wallet_outlined;
  if (kind.startsWith('vet_application')) return Icons.verified_outlined;
  if (kind.startsWith('vet_')) return Icons.assignment_outlined;
  if (kind.startsWith('admin_')) return Icons.admin_panel_settings_outlined;
  return Icons.notifications_none;
}

/// The vaccination reminder (worked out on the phone) and every notification
/// from the server: vet replies for farmers, new requests and wallet news
/// for vets, and applications and top-ups for admins.
class NotificationsScreen extends StatefulWidget {
  const NotificationsScreen({super.key});
  @override
  State<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends State<NotificationsScreen> {
  @override
  void initState() {
    super.initState();
    Inbox.instance.refresh();
  }

  @override
  void dispose() {
    // Mark everything read once the screen has closed, so unread items stay
    // highlighted while the person is looking at them.
    WidgetsBinding.instance.addPostFrameCallback((_) => Inbox.instance.markAllRead());
    super.dispose();
  }

  void _open(AppNotification n) {
    final s = AppState.instance;
    final k = n.kind;
    if (k.startsWith('admin_')) {
      Navigator.push(context, MaterialPageRoute(builder: (_) => AdminScreen(initialTab: k == 'admin_topup' ? 1 : 0)));
      return;
    }
    if (s.isVet) {
      // Vets: back to their tabs, on the view the notification is about.
      if (k.startsWith('wallet')) {
        s.openVetMoney(VetTabs.moneyWallet);
      } else if (k == 'vet_request_cancelled') {
        s.openVetJobs(VetTabs.jobsDone);
      } else if (k.startsWith('vet_application')) {
        s.go(VetTabs.home); // Home shows where the application stands
      } else if (k.startsWith('vet_')) {
        s.openVetJobs(VetTabs.jobsNew);
      } else {
        return;
      }
      Navigator.pop(context);
      return;
    }
    if (k.startsWith('request') || k.startsWith('visit')) {
      s.go(3); // the Vet tab lists the farmer's requests
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = AppState.instance;
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(context.tr('notifications')),
        actions: [
          IconButton(
            tooltip: context.tr('notif_prefs'),
            icon: const Icon(Icons.tune),
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const NotificationPrefsScreen()),
            ),
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: Listenable.merge([s, Settings.instance, Inbox.instance]),
        builder: (context, _) {
          // Vaccination reminders are for farmers; vets do not keep a flock here.
          final next = (Settings.instance.remindersOn && !s.isVet) ? s.nextVax : null;
          final items = Inbox.instance.items;
          if (next == null && items.isEmpty) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.notifications_none_rounded, size: 56, color: context.muted),
                  const SizedBox(height: 12),
                  Text(context.tr('no_notifs'), style: t.titleMedium),
                  const SizedBox(height: 4),
                  Text(context.tr('no_notifs_sub'),
                      textAlign: TextAlign.center, style: t.bodyMedium?.copyWith(color: context.muted)),
                ]),
              ),
            );
          }
          return RefreshIndicator(
            onRefresh: Inbox.instance.refresh,
            child: ListView(padding: const EdgeInsets.all(20), children: [
              if (next != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Card(
                    child: ListTile(
                      contentPadding: const EdgeInsets.all(16),
                      leading: Icon(Icons.vaccines_outlined, color: context.brand, size: 30),
                      title: Text(context.tr('vax_reminder'), style: t.titleMedium),
                      subtitle: Text(context.tr('next_vax', {'vaccine': next.vaccine, 'day': '${next.day}'})),
                      onTap: () {
                        s.go(2);
                        Navigator.pop(context);
                      },
                    ),
                  ),
                ),
              for (final n in items)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Card(
                    child: ListTile(
                      leading: Icon(_icon(n.kind), color: n.unread ? CoopColors.leaf : context.muted),
                      title: Text(n.title, style: TextStyle(fontWeight: n.unread ? FontWeight.w700 : FontWeight.w500)),
                      subtitle: n.body == null ? null : Text(n.body!),
                      trailing: Text(timeAgo(n.at), style: t.bodySmall?.copyWith(color: context.muted)),
                      onTap: () => _open(n),
                    ),
                  ),
                ),
            ]),
          );
        },
      ),
    );
  }
}
