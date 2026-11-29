import 'package:flutter/material.dart';
import '../core/market.dart';
import '../core/settings.dart';
import '../core/theme.dart';
import '../services/market_db.dart';
import 'market_widgets.dart';

/// For CoopIQ admins: approve vets, confirm wallet top-ups and set the
/// commission. Only profiles with role 'admin' see the way in, and the
/// database refuses these actions for anyone else.
class AdminScreen extends StatefulWidget {
  final int initialTab;
  const AdminScreen({super.key, this.initialTab = 0});

  @override
  State<AdminScreen> createState() => _AdminScreenState();
}

class _AdminScreenState extends State<AdminScreen> with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 3, vsync: this, initialIndex: widget.initialTab);

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: Text(context.tr('ad_title')),
          bottom: TabBar(controller: _tabs, tabs: [
            Tab(text: context.tr('ad_tab_vets')),
            Tab(text: context.tr('ad_tab_topups')),
            Tab(text: context.tr('ad_tab_settings')),
          ]),
        ),
        body: TabBarView(controller: _tabs, children: const [
          _VetsTab(),
          _TopupsTab(),
          _SettingsTab(),
        ]),
      );
}

// ───────────────────────── Vets ─────────────────────────

class _VetsTab extends StatefulWidget {
  const _VetsTab();
  @override
  State<_VetsTab> createState() => _VetsTabState();
}

class _VetsTabState extends State<_VetsTab> {
  String? _status = 'pending';
  late Future<List<AdminVet>> _vets = MarketDb.i.adminVets(status: _status);

  void _reload() => setState(() => _vets = MarketDb.i.adminVets(status: _status));

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    const filters = [null, 'pending', 'approved', 'suspended', 'rejected'];
    return RefreshIndicator(
      onRefresh: () async {
        _reload();
        await _vets;
      },
      child: ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 40), children: [
        Wrap(spacing: 8, runSpacing: 4, children: [
          for (final f in filters)
            ChoiceChip(
              label: Text(f == null ? context.tr('ad_all') : context.tr('st_$f')),
              selected: _status == f,
              onSelected: (_) {
                _status = f;
                _reload();
              },
            ),
        ]),
        const SizedBox(height: 12),
        FutureBuilder<List<AdminVet>>(
          future: _vets,
          builder: (context, snap) {
            if (snap.connectionState != ConnectionState.done) {
              return const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()));
            }
            if (snap.hasError) {
              return EmptyNote(icon: Icons.error_outline, title: friendlyError(snap.error!, context.tr('mk_load_fail')));
            }
            final vets = snap.data ?? const <AdminVet>[];
            if (vets.isEmpty) return EmptyNote(icon: Icons.inbox_outlined, title: context.tr('ad_no_vets'));
            return Column(children: [
              for (final v in vets)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Card(
                    child: ListTile(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                      leading: VetAvatar(name: v.displayName, online: v.isOnline),
                      title: Text(v.displayName, style: const TextStyle(fontWeight: FontWeight.w700)),
                      subtitle: Text(
                        '${v.licenceNumber} · ${v.province}\n'
                        '${context.tr('ad_balance')}: ${money(v.balance)} · ${context.tr('ad_jobs', {'n': '${v.jobsDone}'})}',
                        style: t.bodySmall,
                      ),
                      isThreeLine: true,
                      trailing: StatusChip(v.status),
                      onTap: () async {
                        await Navigator.push(
                          context,
                          MaterialPageRoute(builder: (_) => AdminVetScreen(vet: v)),
                        );
                        _reload();
                      },
                    ),
                  ),
                ),
            ]);
          },
        ),
      ]),
    );
  }
}

class AdminVetScreen extends StatefulWidget {
  final AdminVet vet;
  const AdminVetScreen({super.key, required this.vet});

  @override
  State<AdminVetScreen> createState() => _AdminVetScreenState();
}

class _AdminVetScreenState extends State<AdminVetScreen> {
  late final Future<String?> _doc = widget.vet.licenceDocPath == null
      ? Future.value(null)
      : MarketDb.i.licenceUrl(widget.vet.licenceDocPath!).then<String?>((u) => u).catchError((Object _) => null);
  bool _busy = false;

  Future<void> _do(Future<void> Function() action, String done, {bool close = true}) async {
    setState(() => _busy = true);
    try {
      await action();
      if (!mounted) return;
      showSnack(context, done);
      if (close) Navigator.pop(context);
    } catch (e) {
      if (mounted) showSnack(context, friendlyError(e, context.tr('err_generic')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _setStatus(String status) async {
    final needsNote = status == 'rejected' || status == 'suspended';
    String note = '';
    if (needsNote) {
      final n = await askText(
        context,
        title: context.tr(status == 'rejected' ? 'ad_reject_q' : 'ad_suspend_q'),
        label: context.tr('ad_note_for_vet'),
        confirmLabel: context.tr(status == 'rejected' ? 'ad_reject' : 'ad_suspend'),
        keyboard: TextInputType.multiline,
        mustFill: true,
      );
      if (n == null || !mounted) return;
      note = n;
    } else {
      final ok = await confirmAction(
        context,
        title: context.tr('ad_approve_q', {'name': widget.vet.displayName}),
        message: context.tr('ad_approve_q_sub'),
        confirmLabel: context.tr('ad_approve'),
      );
      if (!ok || !mounted) return;
    }
    await _do(() => MarketDb.i.reviewVet(widget.vet.id, status, note), context.tr('ad_saved'));
  }

  Future<void> _adjust() async {
    final amount = await askText(
      context,
      title: context.tr('ad_adjust'),
      label: context.tr('ad_adjust_amount'),
      message: context.tr('ad_adjust_help'),
      confirmLabel: context.tr('ad_next'),
      keyboard: const TextInputType.numberWithOptions(decimal: true, signed: true),
      mustFill: true,
    );
    if (amount == null || !mounted) return;
    final value = double.tryParse(amount.replaceAll(',', ''));
    if (value == null || value == 0) {
      showSnack(context, context.tr('vr_bad_fee'));
      return;
    }
    final note = await askText(
      context,
      title: context.tr('ad_adjust'),
      label: context.tr('ad_adjust_note'),
      confirmLabel: context.tr('ad_adjust_save', {'amount': money(value)}),
      mustFill: true,
    );
    if (note == null || !mounted) return;
    await _do(() => MarketDb.i.adjustWallet(widget.vet.id, value, note), context.tr('ad_saved'));
  }

  Future<void> _commission() async {
    final current = widget.vet.commissionRate;
    final text = await askText(
      context,
      title: context.tr('ad_commission_vet'),
      label: context.tr('ad_commission_pct'),
      message: context.tr('ad_commission_vet_help'),
      initial: current == null ? '' : (current * 100).toStringAsFixed(1).replaceAll('.0', ''),
      confirmLabel: context.tr('ad_save'),
      keyboard: const TextInputType.numberWithOptions(decimal: true),
    );
    if (text == null || !mounted) return;
    double? rate;
    if (text.isNotEmpty) {
      final p = double.tryParse(text.replaceAll('%', '').trim());
      if (p == null || p < 0 || p >= 100) {
        showSnack(context, context.tr('ad_bad_pct'));
        return;
      }
      rate = p / 100;
    }
    await _do(() => MarketDb.i.setVetCommission(widget.vet.id, rate), context.tr('ad_saved'));
  }

  @override
  Widget build(BuildContext context) {
    final v = widget.vet;
    final t = Theme.of(context).textTheme;
    final species = v.species.map((s) => context.tr(vetSpecies[s] ?? s)).join(', ');
    return Scaffold(
      appBar: AppBar(title: Text(v.displayName)),
      body: ListView(padding: const EdgeInsets.fromLTRB(20, 8, 20, 40), children: [
        Row(children: [
          VetAvatar(name: v.displayName, size: 56, online: v.isOnline),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(v.displayName, style: t.titleLarge),
              if (v.practiceName != null) Text(v.practiceName!, style: t.bodyMedium?.copyWith(color: context.muted)),
              const SizedBox(height: 4),
              StatusChip(v.status),
            ]),
          ),
        ]),
        const SizedBox(height: 14),
        InfoLine(Icons.badge_outlined, '${context.tr('vr_licence')}: ${v.licenceNumber}'),
        if (v.qualification != null) InfoLine(Icons.school_outlined, v.qualification!),
        InfoLine(Icons.call_outlined, v.phone),
        if (v.email != null) InfoLine(Icons.mail_outline, v.email!),
        InfoLine(Icons.place_outlined, v.town == null ? v.province : '${v.town}, ${v.province}'),
        if (v.servesProvinces.isNotEmpty)
          InfoLine(Icons.home_work_outlined, context.tr('vet_visits_in', {'places': v.servesProvinces.join(', ')})),
        if (species.isNotEmpty) InfoLine(Icons.pets_outlined, species),
        InfoLine(
          Icons.payments_outlined,
          [
            if (v.offersRemote) '${context.tr('vet_fee_consult')}: ${money(v.consultFee)}',
            if (v.offersVisits) '${context.tr('vet_fee_visit')}: ${money(v.visitFee)}',
          ].join(' · '),
        ),
        InfoLine(Icons.calendar_today_outlined, context.tr('ad_applied', {'date': shortDate(v.createdAt)})),
        if (v.bio != null) ...[
          const SizedBox(height: 12),
          Text(v.bio!),
        ],
        if (v.reviewNote != null) ...[
          const SizedBox(height: 12),
          Text('${context.tr('ad_last_note')}: ${v.reviewNote}', style: t.bodySmall?.copyWith(color: context.muted)),
        ],
        const SizedBox(height: 18),
        Text(context.tr('vr_doc'), style: t.titleMedium),
        const SizedBox(height: 8),
        FutureBuilder<String?>(
          future: _doc,
          builder: (context, snap) {
            if (snap.connectionState != ConnectionState.done) {
              return const SizedBox(height: 120, child: Center(child: CircularProgressIndicator()));
            }
            final url = snap.data;
            if (url == null) return Text(context.tr('ad_no_doc'), style: t.bodyMedium?.copyWith(color: context.danger));
            return ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: InteractiveViewer(
                child: Image.network(
                  url,
                  fit: BoxFit.contain,
                  errorBuilder: (_, __, ___) => Text(context.tr('ad_doc_not_image')),
                ),
              ),
            );
          },
        ),
        const SizedBox(height: 20),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(context.tr('ad_wallet'), style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              Text('${context.tr('ad_balance')}: ${money(v.balance)}'),
              Text(context.tr('ad_jobs', {'n': '${v.jobsDone}'})),
              Text(
                '${context.tr('ad_commission')}: '
                '${v.commissionRate == null ? context.tr('ad_commission_default') : '${(v.commissionRate! * 100).toStringAsFixed(1)}%'}',
              ),
              const SizedBox(height: 8),
              Wrap(spacing: 8, children: [
                OutlinedButton(onPressed: _busy ? null : _adjust, child: Text(context.tr('ad_adjust'))),
                OutlinedButton(onPressed: _busy ? null : _commission, child: Text(context.tr('ad_commission_vet'))),
              ]),
            ]),
          ),
        ),
        const SizedBox(height: 20),
        if (v.status != 'approved')
          FilledButton.icon(
            onPressed: _busy ? null : () => _setStatus('approved'),
            icon: const Icon(Icons.verified_outlined),
            label: Text(context.tr(v.status == 'suspended' ? 'ad_reinstate' : 'ad_approve')),
          ),
        const SizedBox(height: 10),
        if (v.status == 'pending')
          OutlinedButton(
            style: OutlinedButton.styleFrom(foregroundColor: context.danger, minimumSize: const Size.fromHeight(48)),
            onPressed: _busy ? null : () => _setStatus('rejected'),
            child: Text(context.tr('ad_reject')),
          ),
        if (v.status == 'approved')
          OutlinedButton(
            style: OutlinedButton.styleFrom(foregroundColor: context.danger, minimumSize: const Size.fromHeight(48)),
            onPressed: _busy ? null : () => _setStatus('suspended'),
            child: Text(context.tr('ad_suspend')),
          ),
      ]),
    );
  }
}

// ───────────────────────── Top-ups ─────────────────────────

class _TopupsTab extends StatefulWidget {
  const _TopupsTab();
  @override
  State<_TopupsTab> createState() => _TopupsTabState();
}

class _TopupsTabState extends State<_TopupsTab> {
  bool _pendingOnly = true;
  late Future<List<Topup>> _topups = MarketDb.i.adminTopups(pendingOnly: _pendingOnly);
  final Set<String> _busy = {};

  void _reload() => setState(() => _topups = MarketDb.i.adminTopups(pendingOnly: _pendingOnly));

  Future<void> _review(Topup x, bool approve) async {
    var note = '';
    if (approve) {
      final ok = await confirmAction(
        context,
        title: context.tr('ad_confirm_q', {'amount': money(x.amount)}),
        message: context.tr('ad_confirm_q_sub', {'ref': x.reference, 'method': x.methodLabel}),
        confirmLabel: context.tr('ad_confirm'),
      );
      if (!ok || !mounted) return;
    } else {
      final n = await askText(
        context,
        title: context.tr('ad_reject_topup_q'),
        label: context.tr('ad_note_for_vet'),
        confirmLabel: context.tr('ad_reject'),
        mustFill: true,
      );
      if (n == null || !mounted) return;
      note = n;
    }
    setState(() => _busy.add(x.id));
    try {
      await MarketDb.i.reviewTopup(x.id, approve: approve, note: note);
      if (mounted) showSnack(context, context.tr(approve ? 'ad_topup_confirmed' : 'ad_topup_rejected'));
    } catch (e) {
      if (mounted) showSnack(context, friendlyError(e, context.tr('err_generic')));
    }
    if (mounted) {
      _busy.remove(x.id);
      _reload();
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return RefreshIndicator(
      onRefresh: () async {
        _reload();
        await _topups;
      },
      child: ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 40), children: [
        Wrap(spacing: 8, children: [
          ChoiceChip(
            label: Text(context.tr('st_pending')),
            selected: _pendingOnly,
            onSelected: (_) {
              _pendingOnly = true;
              _reload();
            },
          ),
          ChoiceChip(
            label: Text(context.tr('ad_all')),
            selected: !_pendingOnly,
            onSelected: (_) {
              _pendingOnly = false;
              _reload();
            },
          ),
        ]),
        const SizedBox(height: 12),
        FutureBuilder<List<Topup>>(
          future: _topups,
          builder: (context, snap) {
            if (snap.connectionState != ConnectionState.done) {
              return const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()));
            }
            if (snap.hasError) {
              return EmptyNote(icon: Icons.error_outline, title: friendlyError(snap.error!, context.tr('mk_load_fail')));
            }
            final list = snap.data ?? const <Topup>[];
            if (list.isEmpty) return EmptyNote(icon: Icons.inbox_outlined, title: context.tr('ad_no_topups'));
            return Column(children: [
              for (final x in list)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Card(
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Row(children: [
                          Expanded(
                            child: Text(
                              '${money(x.amount)} · ${x.vetName ?? context.tr('mk_your_vet')}',
                              style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                            ),
                          ),
                          StatusChip(x.status),
                        ]),
                        InfoLine(Icons.account_balance_wallet_outlined, '${x.methodLabel} · ${context.tr('ad_ref')} ${x.reference}'),
                        if (x.vetPhone != null) InfoLine(Icons.call_outlined, x.vetPhone!),
                        InfoLine(Icons.schedule, shortDateTime(x.createdAt)),
                        if (x.reviewNote != null) InfoLine(Icons.notes, x.reviewNote!),
                        if (x.status == 'pending') ...[
                          const SizedBox(height: 10),
                          Row(children: [
                            Expanded(
                              child: OutlinedButton(
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: context.danger,
                                  minimumSize: const Size.fromHeight(44),
                                ),
                                onPressed: _busy.contains(x.id) ? null : () => _review(x, false),
                                child: Text(context.tr('ad_reject')),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: FilledButton(
                                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(44)),
                                onPressed: _busy.contains(x.id) ? null : () => _review(x, true),
                                child: Text(context.tr('ad_confirm')),
                              ),
                            ),
                          ]),
                        ],
                      ]),
                    ),
                  ),
                ),
            ]);
          },
        ),
      ]),
    );
  }
}

// ───────────────────────── Settings ─────────────────────────

class _SettingsTab extends StatefulWidget {
  const _SettingsTab();
  @override
  State<_SettingsTab> createState() => _SettingsTabState();
}

class _SettingsTabState extends State<_SettingsTab> {
  final _key = GlobalKey<FormState>();
  final _rate = TextEditingController();
  final _limit = TextEditingController();
  final _currency = TextEditingController();
  final _instructions = TextEditingController();
  bool _loaded = false;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    MarketDb.i.settings().then((s) {
      if (!mounted) return;
      setState(() {
        final pct = s.commissionRate * 100;
        _rate.text = pct == pct.truncateToDouble() ? pct.toStringAsFixed(0) : pct.toStringAsFixed(2);
        _limit.text = s.creditLimit.toStringAsFixed(0);
        _currency.text = s.currency;
        _instructions.text = s.topupInstructions;
        _loaded = true;
      });
    }).catchError((Object e) {
      if (mounted) {
        setState(() {
          _error = friendlyError(e, context.tr('mk_load_fail'));
          _loaded = true;
        });
      }
    });
  }

  @override
  void dispose() {
    _rate.dispose();
    _limit.dispose();
    _currency.dispose();
    _instructions.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_key.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await MarketDb.i.saveSettings(
        commissionRate: double.parse(_rate.text.trim()) / 100,
        creditLimit: double.parse(_limit.text.trim()),
        currency: _currency.text.trim().toUpperCase(),
        topupInstructions: _instructions.text.trim(),
      );
      if (mounted) showSnack(context, context.tr('ad_saved'));
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e, context.tr('err_generic')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded) return const Center(child: CircularProgressIndicator());
    final t = Theme.of(context).textTheme;
    return Form(
      key: _key,
      child: ListView(padding: const EdgeInsets.fromLTRB(20, 16, 20, 40), children: [
        TextFormField(
          controller: _rate,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(
            labelText: context.tr('ad_commission_pct'),
            suffixText: '%',
            helperText: context.tr('ad_commission_help'),
          ),
          validator: (s) {
            final v = double.tryParse((s ?? '').trim());
            return (v == null || v < 0 || v >= 100) ? context.tr('ad_bad_pct') : null;
          },
        ),
        const SizedBox(height: 14),
        TextFormField(
          controller: _limit,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(labelText: context.tr('ad_credit_limit'), helperText: context.tr('ad_credit_help')),
          validator: (s) {
            final v = double.tryParse((s ?? '').trim());
            return (v == null || v < 0) ? context.tr('vr_bad_fee') : null;
          },
        ),
        const SizedBox(height: 14),
        TextFormField(
          controller: _currency,
          textCapitalization: TextCapitalization.characters,
          decoration: InputDecoration(labelText: context.tr('ad_currency'), helperText: 'ZMW'),
          validator: (s) => RegExp(r'^[A-Za-z]{3}$').hasMatch((s ?? '').trim()) ? null : context.tr('required'),
        ),
        const SizedBox(height: 14),
        TextFormField(
          controller: _instructions,
          maxLines: 4,
          decoration: InputDecoration(labelText: context.tr('ad_topup_instructions'), helperText: context.tr('ad_topup_instructions_help')),
          validator: (s) => (s == null || s.trim().length < 10) ? context.tr('required') : null,
        ),
        if (_error != null) ...[
          const SizedBox(height: 12),
          Text(_error!, style: t.bodyMedium?.copyWith(color: Theme.of(context).colorScheme.error)),
        ],
        const SizedBox(height: 20),
        FilledButton(
          onPressed: _busy ? null : _save,
          child: _busy
              ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
              : Text(context.tr('ad_save')),
        ),
      ]),
    );
  }
}
