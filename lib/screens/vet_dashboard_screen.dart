import 'package:flutter/material.dart';
import '../core/app_state.dart';
import '../core/market.dart';
import '../core/records.dart';
import '../core/settings.dart';
import '../core/theme.dart';
import '../services/inbox.dart';
import '../services/market_db.dart';
import 'market_widgets.dart';
import 'records_screen.dart';
import 'storage_image.dart';
import 'vet_registration_screen.dart';
import 'vet_wallet.dart';

/// Where an independent vet works: go online, accept requests, follow jobs
/// through to done, and keep the wallet topped up.
/// Tab positions, for links into the dashboard.
const earningsTab = 3;
const walletTab = 4;

class VetDashboardScreen extends StatefulWidget {
  final int initialTab;
  const VetDashboardScreen({super.key, this.initialTab = 0});

  @override
  State<VetDashboardScreen> createState() => _VetDashboardScreenState();
}

class _VetDashboardScreenState extends State<VetDashboardScreen> with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 5, vsync: this, initialIndex: (widget.initialTab < 0 || widget.initialTab > 4) ? 0 : widget.initialTab);

  List<OpenRequest> _open = const [];
  List<VetJob> _active = const [];
  List<VetJob> _done = const [];
  WalletInfo? _wallet;
  bool _loading = true;
  bool _loadFailed = false;
  bool _togglingOnline = false;
  final Set<String> _busy = {};
  String? _lastInboxId;

  @override
  void initState() {
    super.initState();
    final items = Inbox.instance.items;
    _lastInboxId = items.isEmpty ? null : items.first.id;
    Inbox.instance.addListener(_onInbox);
    _refresh();
  }

  @override
  void dispose() {
    Inbox.instance.removeListener(_onInbox);
    _tabs.dispose();
    super.dispose();
  }

  void _onInbox() {
    final items = Inbox.instance.items;
    if (items.isEmpty || items.first.id == _lastInboxId) return;
    _lastInboxId = items.first.id;
    final k = items.first.kind;
    if (k.startsWith('vet_') || k.startsWith('wallet')) _refresh();
  }

  Future<void> _refresh() async {
    try {
      final results = await Future.wait<Object>([
        MarketDb.i.openRequests(),
        MarketDb.i.myJobs(done: false),
        MarketDb.i.myJobs(done: true),
        MarketDb.i.wallet(),
      ]);
      await AppState.instance.refreshVet();
      if (!mounted) return;
      setState(() {
        _open = results[0] as List<OpenRequest>;
        _active = results[1] as List<VetJob>;
        _done = results[2] as List<VetJob>;
        _wallet = results[3] as WalletInfo;
        _loading = false;
        _loadFailed = false;
      });
    } catch (e) {
      debugPrint('Vet dashboard load failed: $e');
      if (mounted) {
        setState(() {
          _loading = false;
          _loadFailed = true;
        });
      }
    }
  }

  Future<void> _setOnline(bool online) async {
    setState(() => _togglingOnline = true);
    try {
      await MarketDb.i.setOnline(online);
      await _refresh();
      if (mounted) showSnack(context, context.tr(online ? 'vd_now_online' : 'vd_now_offline'));
    } catch (e) {
      if (mounted) showSnack(context, friendlyError(e, context.tr('err_generic')));
    } finally {
      if (mounted) setState(() => _togglingOnline = false);
    }
  }

  /// Runs one action on a request, keeping its buttons disabled meanwhile.
  Future<bool> _act(String id, Future<void> Function() action, String doneMessage) async {
    setState(() => _busy.add(id));
    var ok = false;
    try {
      await action();
      ok = true;
      if (mounted) showSnack(context, doneMessage);
    } catch (e) {
      if (mounted) showSnack(context, friendlyError(e, context.tr('err_generic')));
    }
    await _refresh();
    if (mounted) setState(() => _busy.remove(id));
    return ok;
  }

  Future<void> _accept(OpenRequest r) async {
    final ok = await _act(r.id, () => MarketDb.i.accept(r.kind, r.id), context.tr('vd_accepted'));
    if (ok && mounted) _tabs.animateTo(1);
  }

  Future<void> _decline(OpenRequest r) async {
    if (r.direct) {
      final sure = await confirmAction(
        context,
        title: context.tr('vd_decline_q'),
        message: context.tr('vd_decline_q_sub'),
        confirmLabel: context.tr('vd_decline'),
      );
      if (!sure || !mounted) return;
    }
    await _act(r.id, () => MarketDb.i.decline(r.kind, r.id), context.tr(r.direct ? 'vd_declined' : 'vd_hidden'));
  }

  Future<void> _complete(VetJob j) async {
    final sure = await confirmAction(
      context,
      title: context.tr('vd_done_q'),
      message: (j.commission ?? 0) > 0
          ? context.tr('vd_done_q_sub', {'fee': money(j.commission, j.currency)})
          : context.tr('vd_done_q_free'),
      confirmLabel: context.tr('vd_mark_done'),
    );
    if (!sure || !mounted) return;
    final ok = await _act(j.id, () => MarketDb.i.complete(j.kind, j.id), context.tr('vd_completed'));
    if (ok && mounted) _tabs.animateTo(2);
  }

  Future<void> _release(VetJob j) async {
    final sure = await confirmAction(
      context,
      title: context.tr('vd_release_q'),
      message: context.tr('vd_release_q_sub'),
      confirmLabel: context.tr('vd_release'),
      danger: true,
    );
    if (!sure || !mounted) return;
    await _act(j.id, () => MarketDb.i.release(j.kind, j.id), context.tr('vd_released'));
  }

  Future<void> _schedule(VetJob j) async {
    final now = DateTime.now();
    final first = DateTime(now.year, now.month, now.day);
    final last = now.add(const Duration(days: 120));
    var start = j.scheduledFor ?? j.preferredDate ?? now.add(const Duration(days: 1));
    if (start.isBefore(first)) start = first;
    if (start.isAfter(last)) start = last;
    final day = await showDatePicker(
      context: context,
      initialDate: start,
      firstDate: first,
      lastDate: last,
    );
    if (day == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: j.scheduledFor == null ? const TimeOfDay(hour: 9, minute: 0) : TimeOfDay.fromDateTime(j.scheduledFor!),
    );
    if (time == null || !mounted) return;
    final when = DateTime(day.year, day.month, day.day, time.hour, time.minute);
    await _act(j.id, () => MarketDb.i.scheduleVisit(j.id, when), context.tr('vd_scheduled', {'when': shortDateTime(when)}));
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: AppState.instance,
      builder: (context, _) {
        final vet = AppState.instance.vet;
        return Scaffold(
          appBar: AppBar(
            title: Text(context.tr('vd_title')),
            actions: [
              IconButton(
                tooltip: context.tr('vd_edit_profile'),
                icon: const Icon(Icons.edit_outlined),
                onPressed: () async {
                  await Navigator.push(context, MaterialPageRoute(builder: (_) => const VetRegistrationScreen()));
                  _refresh();
                },
              ),
            ],
            bottom: TabBar(
              controller: _tabs,
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              tabs: [
                Tab(text: _open.isEmpty ? context.tr('vd_tab_new') : '${context.tr('vd_tab_new')} (${_open.length})'),
                Tab(text: _active.isEmpty ? context.tr('vd_tab_active') : '${context.tr('vd_tab_active')} (${_active.length})'),
                Tab(text: context.tr('vd_tab_done')),
                Tab(text: context.tr('vd_tab_earnings')),
                Tab(text: context.tr('vd_tab_wallet')),
              ],
            ),
          ),
          body: _loading
              ? const Center(child: CircularProgressIndicator())
              : TabBarView(controller: _tabs, children: [
                  _newTab(vet),
                  _activeTab(),
                  _doneTab(),
                  const RecordsView(book: Book.vet),
                  VetWalletTab(wallet: _wallet, onChanged: _refresh),
                ]),
        );
      },
    );
  }

  Widget _list(List<Widget> children) => RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 40), children: children),
      );

  Widget _newTab(VetProfile? vet) {
    final t = Theme.of(context).textTheme;
    final w = _wallet;
    final children = <Widget>[];

    if (vet == null || !vet.approved) {
      final key = vet == null
          ? 'vd_not_vet'
          : vet.suspended
              ? 'vd_suspended'
              : vet.rejected
                  ? 'vd_rejected'
                  : 'vd_pending';
      // An admin's note explains a rejection or suspension; an old note is
      // not shown while a resubmitted application waits.
      final note = (vet != null && (vet.rejected || vet.suspended)) ? vet.reviewNote : null;
      children.add(EmptyNote(
        icon: (vet?.suspended ?? false) ? Icons.block : Icons.hourglass_top_outlined,
        title: context.tr('${key}_title'),
        body: note ?? context.tr('${key}_sub'),
      ));
      return _list(children);
    }

    children.add(Card(
      child: SwitchListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        secondary: Icon(vet.isOnline ? Icons.wifi_tethering : Icons.wifi_tethering_off,
            color: vet.isOnline ? CoopColors.leaf : context.muted),
        value: vet.isOnline,
        onChanged: _togglingOnline ? null : _setOnline,
        title: Text(context.tr(vet.isOnline ? 'vd_online' : 'vd_offline'),
            style: const TextStyle(fontWeight: FontWeight.w700)),
        subtitle: Text(context.tr(vet.isOnline ? 'vd_online_sub' : 'vd_offline_sub')),
      ),
    ));

    if (w != null && !w.canTakeJobs) {
      children.add(const SizedBox(height: 10));
      children.add(Card(
        color: context.danger.withAlpha(24),
        child: ListTile(
          leading: Icon(Icons.account_balance_wallet_outlined, color: context.danger),
          title: Text(context.tr('vd_paused'), style: const TextStyle(fontWeight: FontWeight.w700)),
          subtitle: Text(context.tr('vd_paused_sub', {'balance': money(w.balance, w.currency)})),
          trailing: TextButton(onPressed: () => _tabs.animateTo(walletTab), child: Text(context.tr('vw_topup'))),
        ),
      ));
    }

    children.add(const SizedBox(height: 14));
    if (_loadFailed) {
      children.add(EmptyNote(icon: Icons.wifi_off, title: context.tr('mk_load_fail'), body: context.tr('mk_pull_refresh')));
    } else if (_open.isEmpty) {
      children.add(EmptyNote(
        icon: Icons.inbox_outlined,
        title: context.tr('vd_no_new'),
        body: context.tr(vet.isOnline ? 'vd_no_new_online' : 'vd_no_new_offline'),
      ));
    } else {
      children.add(Text(context.tr('vd_new_heading'), style: t.titleMedium));
      children.add(const SizedBox(height: 8));
      for (final r in _open) {
        children.add(Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: _OpenCard(
            request: r,
            busy: _busy.contains(r.id),
            canAccept: w?.canTakeJobs ?? true,
            onAccept: () => _accept(r),
            onDecline: () => _decline(r),
          ),
        ));
      }
    }
    return _list(children);
  }

  Widget _activeTab() {
    if (_active.isEmpty) {
      return _list([EmptyNote(icon: Icons.assignment_outlined, title: context.tr('vd_no_active'), body: context.tr('vd_no_active_sub'))]);
    }
    return _list([
      for (final j in _active)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: _JobCard(
            job: j,
            busy: _busy.contains(j.id),
            onSchedule: () => _schedule(j),
            onComplete: () => _complete(j),
            onRelease: () => _release(j),
          ),
        ),
    ]);
  }

  Widget _doneTab() {
    if (_done.isEmpty) {
      return _list([EmptyNote(icon: Icons.history, title: context.tr('vd_no_done'))]);
    }
    final completed = _done.where((j) => j.status == 'completed').toList();
    final earned = completed.fold<double>(0, (sum, j) => sum + (j.fee ?? 0) - (j.commission ?? 0));
    final currency = completed.isEmpty ? null : completed.first.currency;
    final t = Theme.of(context).textTheme;
    return _list([
      Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(context.tr('vd_jobs_done'), style: t.bodySmall?.copyWith(color: context.muted)),
                Text('${completed.length}', style: t.headlineSmall),
              ]),
            ),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(context.tr('vd_you_kept'), style: t.bodySmall?.copyWith(color: context.muted)),
                Text(money(earned, currency), style: t.headlineSmall?.copyWith(color: context.brand)),
              ]),
            ),
          ]),
        ),
      ),
      const SizedBox(height: 12),
      for (final j in _done)
        Padding(padding: const EdgeInsets.only(bottom: 10), child: _DoneCard(job: j)),
    ]);
  }
}

String _kindTitle(BuildContext context, bool visit) => context.tr(visit ? 'vd_kind_visit' : 'vd_kind_consult');

String? _reasonLabel(BuildContext context, String? reason) {
  if (reason == null) return null;
  const keys = {
    'immunization': 'reason_immunization',
    'treatment': 'reason_treatment',
    'follow_up': 'reason_followup',
    'other': 'reason_other',
  };
  return context.tr(keys[reason] ?? reason);
}

class _Tag extends StatelessWidget {
  final String text;
  final Color color;
  const _Tag(this.text, this.color);

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(left: 6),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(color: color.withAlpha(36), borderRadius: BorderRadius.circular(20)),
        child: Text(text, style: TextStyle(color: color, fontWeight: FontWeight.w700, fontSize: 11)),
      );
}

class _OpenCard extends StatelessWidget {
  final OpenRequest request;
  final bool busy, canAccept;
  final VoidCallback onAccept, onDecline;
  const _OpenCard({
    required this.request,
    required this.busy,
    required this.canAccept,
    required this.onAccept,
    required this.onDecline,
  });

  @override
  Widget build(BuildContext context) {
    final r = request;
    final t = Theme.of(context).textTheme;
    final place = [r.farmLocation, r.province].whereType<String>().join(', ');
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(r.isVisit ? Icons.home_work_outlined : Icons.chat_outlined, color: context.brand, size: 20),
            const SizedBox(width: 8),
            Expanded(child: Text(_kindTitle(context, r.isVisit), style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700))),
            if (r.direct) _Tag(context.tr('vd_for_you'), context.brand),
            if (r.urgent) _Tag(context.tr('vd_urgent'), context.danger),
          ]),
          if (r.details != null) ...[
            const SizedBox(height: 8),
            Text(r.details!, maxLines: 5, overflow: TextOverflow.ellipsis),
          ],
          if (place.isNotEmpty) InfoLine(Icons.place_outlined, place),
          if (r.isVisit && r.reason != null) InfoLine(Icons.medical_services_outlined, _reasonLabel(context, r.reason)!),
          if (r.preferredDate != null)
            InfoLine(Icons.event_outlined, context.tr('vd_preferred', {'date': shortDate(r.preferredDate!)})),
          if (r.diagnosisCondition != null)
            InfoLine(Icons.center_focus_strong_outlined, context.tr('vd_photo_check', {'c': r.diagnosisCondition!})),
          InfoLine(Icons.schedule, timeAgo(r.createdAt)),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(color: context.brand.withAlpha(18), borderRadius: BorderRadius.circular(10)),
            child: Text(
              context.tr('vd_earn', {
                'fee': money(r.fee, r.currency),
                'cut': money(r.commission, r.currency),
                'keep': money(r.fee - r.commission, r.currency),
              }),
              style: t.bodySmall,
            ),
          ),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
              child: OutlinedButton(
                style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(46)),
                onPressed: busy ? null : onDecline,
                child: Text(context.tr(r.direct ? 'vd_decline' : 'vd_hide')),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: FilledButton(
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(46)),
                onPressed: (busy || !canAccept) ? null : onAccept,
                child: busy
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                    : Text(context.tr('vd_accept')),
              ),
            ),
          ]),
        ]),
      ),
    );
  }
}

class _JobCard extends StatelessWidget {
  final VetJob job;
  final bool busy;
  final VoidCallback onSchedule, onComplete, onRelease;
  const _JobCard({
    required this.job,
    required this.busy,
    required this.onSchedule,
    required this.onComplete,
    required this.onRelease,
  });

  @override
  Widget build(BuildContext context) {
    final j = job;
    final t = Theme.of(context).textTheme;
    final place = [j.farmLocation, j.province].whereType<String>().join(', ');
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(j.name, style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                Text(_kindTitle(context, j.isVisit), style: t.bodySmall?.copyWith(color: context.muted)),
              ]),
            ),
            if (j.urgent) _Tag(context.tr('vd_urgent'), context.danger),
            const SizedBox(width: 6),
            StatusChip(j.status),
          ]),
          const SizedBox(height: 10),
          ContactButtons(phone: j.phone, whatsappText: context.tr('vd_wa_hello', {'name': j.name})),
          if (j.details != null) ...[
            const SizedBox(height: 10),
            Text(j.details!),
          ],
          if (place.isNotEmpty) InfoLine(Icons.place_outlined, place),
          if (j.isVisit && j.reason != null) InfoLine(Icons.medical_services_outlined, _reasonLabel(context, j.reason)!),
          if (j.preferredDate != null && j.scheduledFor == null)
            InfoLine(Icons.event_outlined, context.tr('vd_preferred', {'date': shortDate(j.preferredDate!)})),
          if (j.scheduledFor != null)
            InfoLine(Icons.event_available_outlined, context.tr('vd_visit_at', {'when': shortDateTime(j.scheduledFor!)})),
          if (j.diagnosisCondition != null) ...[
            const SizedBox(height: 10),
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (j.diagnosisImage != null) ...[
                StorageImage(path: j.diagnosisImage!, size: 64),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(context.tr('vd_photo_check', {'c': j.diagnosisCondition!}),
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  if (j.diagnosisSummary != null)
                    Text(j.diagnosisSummary!, style: t.bodySmall?.copyWith(color: context.muted)),
                ]),
              ),
            ]),
          ],
          if (j.fee != null)
            InfoLine(
              Icons.payments_outlined,
              context.tr('vd_collect', {'fee': money(j.fee, j.currency), 'cut': money(j.commission, j.currency)}),
            ),
          const SizedBox(height: 12),
          Row(children: [
            if (j.isVisit) ...[
              Expanded(
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(46)),
                  onPressed: busy ? null : onSchedule,
                  icon: const Icon(Icons.event_outlined, size: 18),
                  label: Text(context.tr(j.scheduledFor == null ? 'vd_set_time' : 'vd_change_time')),
                ),
              ),
              const SizedBox(width: 10),
            ],
            Expanded(
              child: FilledButton.icon(
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(46)),
                onPressed: busy ? null : onComplete,
                icon: const Icon(Icons.check, size: 18),
                label: Text(context.tr('vd_mark_done')),
              ),
            ),
          ]),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              style: TextButton.styleFrom(foregroundColor: context.danger),
              onPressed: busy ? null : onRelease,
              child: Text(context.tr('vd_cant_do')),
            ),
          ),
        ]),
      ),
    );
  }
}

class _DoneCard extends StatelessWidget {
  final VetJob job;
  const _DoneCard({required this.job});

  @override
  Widget build(BuildContext context) {
    final j = job;
    final t = Theme.of(context).textTheme;
    final when = j.completedAt ?? j.updatedAt ?? j.createdAt;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(
              child: Text('${j.name} · ${_kindTitle(context, j.isVisit)}',
                  style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
            ),
            StatusChip(j.status),
          ]),
          InfoLine(Icons.event_outlined, shortDate(when)),
          if (j.status == 'completed' && j.fee != null)
            InfoLine(
              Icons.payments_outlined,
              context.tr('vd_done_money', {
                'fee': money(j.fee, j.currency),
                'cut': money(j.commission, j.currency),
              }),
            ),
          if (j.rating != null) ...[
            const SizedBox(height: 8),
            StarRow(j.rating!),
            if (j.ratingComment != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text('"${j.ratingComment!}"', style: t.bodySmall?.copyWith(fontStyle: FontStyle.italic)),
              ),
          ],
        ]),
      ),
    );
  }
}
