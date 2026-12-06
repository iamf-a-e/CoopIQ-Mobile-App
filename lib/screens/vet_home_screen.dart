import 'package:flutter/material.dart';
import '../core/app_state.dart';
import '../core/market.dart';
import '../core/records.dart';
import '../core/settings.dart';
import '../core/theme.dart';
import '../core/vet_desk.dart';
import '../services/market_db.dart';
import 'home_screen.dart';
import 'library_screen.dart';
import 'market_widgets.dart';
import 'profile_pages.dart';
import 'vet_registration_screen.dart';

/// A vet's Home: built like the farmer Home, but around the vet's work. Going
/// online, new requests, jobs in hand, the next farm visit, this month's
/// earnings and the wallet.
class VetHomeScreen extends StatefulWidget {
  const VetHomeScreen({super.key});

  @override
  State<VetHomeScreen> createState() => _VetHomeScreenState();
}

class _VetHomeScreenState extends State<VetHomeScreen> {
  final _desk = VetDesk.instance;

  @override
  void initState() {
    super.initState();
    _desk.start();
  }

  @override
  Widget build(BuildContext context) {
    final s = AppState.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([s, _desk]),
      builder: (context, _) {
        final vet = s.vet;
        if (vet == null) return const SizedBox.shrink();
        final approved = vet.approved;
        final w = _desk.wallet;
        return RefreshIndicator(
          onRefresh: _desk.refresh,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 100),
            children: [
              HomeHeader(fallbackName: vet.displayName, vaccinationAlerts: false),
              const SizedBox(height: 18),
              _Hero(vet: vet),
              if (approved && w != null && !w.canTakeJobs) ...[
                const SizedBox(height: 14),
                _PausedCard(wallet: w),
              ],
              if (_desk.loadFailed && !_desk.loading) ...[
                const SizedBox(height: 14),
                Card(
                  child: ListTile(
                    leading: Icon(Icons.wifi_off, color: context.muted),
                    title: Text(context.tr('mk_load_fail')),
                    subtitle: Text(context.tr('mk_pull_refresh')),
                  ),
                ),
              ],
              const SizedBox(height: 18),
              if (approved) ...[
                Row(children: [
                  Expanded(
                    child: _CountTile(
                      icon: Icons.inbox_outlined,
                      label: context.tr('vh_new_requests'),
                      count: _desk.open.length,
                      loading: _desk.loading,
                      highlight: _desk.open.isNotEmpty,
                      onTap: () => s.openVetJobs(VetTabs.jobsNew),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _CountTile(
                      icon: Icons.assignment_outlined,
                      label: context.tr('vh_active_jobs'),
                      count: _desk.active.length,
                      loading: _desk.loading,
                      onTap: () => s.openVetJobs(VetTabs.jobsActive),
                    ),
                  ),
                ]),
                const SizedBox(height: 12),
              ],
              Row(children: [
                Expanded(
                  child: HomeAction(
                    Icons.center_focus_strong_outlined,
                    context.tr('check_photo'),
                    () => s.go(VetTabs.diagnose),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: HomeAction(Icons.menu_book_outlined, context.tr('act_library'), () {
                    Navigator.push(context, MaterialPageRoute(builder: (_) => const LibraryScreen()));
                  }),
                ),
              ]),
              if (approved) ...[
                const SizedBox(height: 22),
                _VisitCard(desk: _desk),
                const SizedBox(height: 14),
                _EarningsCard(month: _desk.month),
                if (w != null) ...[
                  const SizedBox(height: 14),
                  _WalletCard(wallet: w),
                ],
              ],
              DailyTipCard(title: context.tr('vh_tip')),
            ],
          ),
        );
      },
    );
  }
}

/// The dark green card at the top: online status and the switch, or where the
/// application stands if the vet is not approved yet.
class _Hero extends StatelessWidget {
  final VetProfile vet;
  const _Hero({required this.vet});

  Future<void> _setOnline(BuildContext context, bool online) async {
    final desk = VetDesk.instance;
    final done = context.tr(online ? 'vd_now_online' : 'vd_now_offline');
    final failed = context.tr('err_generic');
    try {
      await desk.setOnline(online);
      if (context.mounted) showSnack(context, done);
    } catch (e) {
      if (context.mounted) showSnack(context, friendlyError(e, failed));
    }
  }

  Future<void> _editProfile(BuildContext context) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => const VetRegistrationScreen()));
    VetDesk.instance.refresh();
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final busy = VetDesk.instance.togglingOnline;
    final String title, sub;
    final Widget button;

    final light = OutlinedButton.styleFrom(
      foregroundColor: Colors.white,
      side: const BorderSide(color: Colors.white70),
      minimumSize: const Size.fromHeight(52),
    );
    final bright = FilledButton.styleFrom(backgroundColor: CoopColors.amber, foregroundColor: CoopColors.ink);
    Widget spinner(Color color) =>
        SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: color));

    if (vet.approved) {
      title = context.tr(vet.isOnline ? 'vd_online' : 'vd_offline');
      sub = context.tr(vet.isOnline ? 'home_vet_online' : 'home_vet_offline');
      button = vet.isOnline
          ? OutlinedButton.icon(
              style: light,
              onPressed: busy ? null : () => _setOnline(context, false),
              icon: busy ? spinner(Colors.white) : const Icon(Icons.wifi_tethering_off),
              label: Text(context.tr('vh_go_offline')),
            )
          : FilledButton.icon(
              style: bright,
              onPressed: busy ? null : () => _setOnline(context, true),
              icon: busy ? spinner(CoopColors.ink) : const Icon(Icons.wifi_tethering),
              label: Text(context.tr('vh_go_online')),
            );
    } else if (vet.rejected) {
      title = context.tr('vd_rejected_title');
      sub = vet.reviewNote ?? context.tr('pf_vet_fix');
      button = FilledButton.icon(
        style: bright,
        onPressed: () => _editProfile(context),
        icon: const Icon(Icons.edit_outlined),
        label: Text(context.tr('vd_edit_profile')),
      );
    } else if (vet.suspended) {
      title = context.tr('vd_suspended_title');
      sub = vet.reviewNote ?? context.tr('vd_suspended_sub');
      button = OutlinedButton.icon(
        style: light,
        onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SupportScreen())),
        icon: const Icon(Icons.support_agent),
        label: Text(context.tr('support')),
      );
    } else {
      title = context.tr('vd_pending_title');
      sub = context.tr('vd_pending_sub');
      button = OutlinedButton.icon(
        style: light,
        onPressed: () => _editProfile(context),
        icon: const Icon(Icons.edit_outlined),
        label: Text(context.tr('vd_edit_profile')),
      );
    }

    return Container(
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(color: CoopColors.forest, borderRadius: BorderRadius.circular(22)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
            child: Text(context.tr('vh_hero_label'),
                style: t.titleMedium?.copyWith(color: CoopColors.amber, fontWeight: FontWeight.w700)),
          ),
          if (vet.approved)
            Container(
              width: 12,
              height: 12,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: vet.isOnline ? const Color(0xFF7CC796) : Colors.white38,
              ),
            ),
        ]),
        const SizedBox(height: 8),
        Text(title, style: t.headlineMedium?.copyWith(color: Colors.white)),
        const SizedBox(height: 6),
        Text(sub, style: t.bodyMedium?.copyWith(color: Colors.white70)),
        if (vet.approved && vet.rating != null && vet.ratingCount > 0) ...[
          const SizedBox(height: 10),
          Row(children: [
            const Icon(Icons.star_rounded, size: 18, color: CoopColors.amber),
            const SizedBox(width: 4),
            Text(
              '${vet.rating!.toStringAsFixed(1)} (${vet.ratingCount})',
              style: t.bodyMedium?.copyWith(color: Colors.white, fontWeight: FontWeight.w600),
            ),
          ]),
        ],
        const SizedBox(height: 18),
        button,
      ]),
    );
  }
}

/// Shown when the wallet is too low to take new requests.
class _PausedCard extends StatelessWidget {
  final WalletInfo wallet;
  const _PausedCard({required this.wallet});

  @override
  Widget build(BuildContext context) => Card(
        color: context.danger.withAlpha(24),
        child: ListTile(
          leading: Icon(Icons.account_balance_wallet_outlined, color: context.danger),
          title: Text(context.tr('vd_paused'), style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Text(context.tr('vd_paused_sub', {'balance': money(wallet.balance, wallet.currency)})),
          trailing: TextButton(
            onPressed: () => AppState.instance.openVetMoney(VetTabs.moneyWallet),
            child: Text(context.tr('vw_topup')),
          ),
        ),
      );
}

/// A number with a label, such as new requests waiting.
class _CountTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final int count;
  final bool loading, highlight;
  final VoidCallback onTap;
  const _CountTile({
    required this.icon,
    required this.label,
    required this.count,
    required this.onTap,
    this.loading = false,
    this.highlight = false,
  });

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Card(
      color: highlight ? CoopColors.amber.withAlpha(40) : null,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Icon(icon, color: context.brand, size: 26),
              const Spacer(),
              Icon(Icons.chevron_right, color: context.muted, size: 20),
            ]),
            const SizedBox(height: 10),
            Text(
              loading ? '–' : '$count',
              style: t.headlineMedium?.copyWith(fontWeight: FontWeight.w700, color: context.brand),
            ),
            const SizedBox(height: 2),
            Text(label, style: t.labelLarge, maxLines: 2, overflow: TextOverflow.ellipsis),
          ]),
        ),
      ),
    );
  }
}

/// The next booked farm visit, like the batch card on the farmer Home.
class _VisitCard extends StatelessWidget {
  final VetDesk desk;
  const _VisitCard({required this.desk});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final next = desk.nextVisit;
    final noTime = desk.visitsWithoutTime;
    final String title, sub;
    if (next != null) {
      title = context.tr('vh_next_visit', {'when': shortDateTime(next.scheduledFor!)});
      final place = next.farmLocation ?? next.province;
      sub = place == null ? next.name : '${next.name} · $place';
    } else if (noTime > 0) {
      title = context.tr('vh_needs_time', {'n': '$noTime'});
      sub = context.tr('vh_needs_time_sub');
    } else {
      title = context.tr('vh_no_visits');
      sub = context.tr('vh_no_visits_sub');
    }
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => AppState.instance.openVetJobs(VetTabs.jobsActive),
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Row(children: [
            const Icon(Icons.event_available, color: CoopColors.leaf, size: 30),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: t.titleMedium),
                const SizedBox(height: 4),
                Text(sub, style: t.bodyMedium?.copyWith(color: context.muted)),
              ]),
            ),
            const Icon(Icons.chevron_right),
          ]),
        ),
      ),
    );
  }
}

/// This month's earnings, like the farm records card on the farmer Home.
class _EarningsCard extends StatelessWidget {
  final List<MoneyEntry>? month;
  const _EarningsCard({required this.month});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final entries = month;
    final sum = entries == null ? null : MoneySummary.of(entries);
    final text = (sum == null || (sum.moneyIn == 0 && sum.moneyOut == 0))
        ? context.tr('vh_earn_empty')
        : context.tr('vh_earn_sub', {'earned': money(sum.moneyIn), 'net': money(sum.net)});
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => AppState.instance.openVetMoney(VetTabs.moneyEarnings),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(children: [
            Icon(Icons.receipt_long_outlined, color: context.brand, size: 28),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(context.tr('rec_title_vet'), style: t.titleMedium),
                const SizedBox(height: 4),
                Text(text, style: t.bodyMedium?.copyWith(color: context.muted)),
              ]),
            ),
            const Icon(Icons.chevron_right),
          ]),
        ),
      ),
    );
  }
}

/// Wallet balance and whether new requests can be accepted.
class _WalletCard extends StatelessWidget {
  final WalletInfo wallet;
  const _WalletCard({required this.wallet});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final w = wallet;
    final low = !w.canTakeJobs;
    final limit = money(-w.creditLimit, w.currency);
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => AppState.instance.openVetMoney(VetTabs.moneyWallet),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(children: [
            Icon(Icons.account_balance_wallet_outlined, color: low ? context.danger : context.brand, size: 28),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(context.tr('vw_balance'), style: t.titleMedium),
                const SizedBox(height: 4),
                Text(
                  context.tr(low ? 'vw_paused' : 'vw_ok', {'limit': limit}),
                  style: t.bodyMedium?.copyWith(color: low ? context.danger : context.muted),
                ),
              ]),
            ),
            const SizedBox(width: 10),
            Text(
              money(w.balance, w.currency),
              style: t.titleLarge?.copyWith(fontWeight: FontWeight.w700, color: low ? context.danger : context.brand),
            ),
          ]),
        ),
      ),
    );
  }
}
