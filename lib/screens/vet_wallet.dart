import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../core/market.dart';
import '../core/settings.dart';
import '../core/theme.dart';
import '../services/market_db.dart';
import 'market_widgets.dart';

/// The vet's CoopIQ wallet: balance, how commission works, top-ups and the
/// history of charges and credits.
class VetWalletTab extends StatefulWidget {
  final WalletInfo? wallet;
  final Future<void> Function() onChanged;
  const VetWalletTab({super.key, required this.wallet, required this.onChanged});

  @override
  State<VetWalletTab> createState() => _VetWalletTabState();
}

class _VetWalletTabState extends State<VetWalletTab> {
  late Future<(List<WalletEntry>, List<Topup>)> _history = _load();

  Future<(List<WalletEntry>, List<Topup>)> _load() async {
    final entries = await MarketDb.i.walletEntries();
    final topups = await MarketDb.i.myTopups();
    return (entries, topups);
  }

  @override
  void didUpdateWidget(covariant VetWalletTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The dashboard reloaded (a top-up was confirmed, a job was billed).
    if (oldWidget.wallet?.balance != widget.wallet?.balance) _history = _load();
  }

  Future<void> _refresh() async {
    setState(() => _history = _load());
    await Future.wait([widget.onChanged(), _history]);
  }

  Future<void> _topup() async {
    final w = widget.wallet;
    if (w == null) return;
    final sent = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _TopupSheet(wallet: w),
    );
    if (sent == true && mounted) {
      showSnack(context, context.tr('vw_topup_sent'));
      await _refresh();
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final w = widget.wallet;
    if (w == null) {
      return EmptyNote(icon: Icons.wifi_off, title: context.tr('mk_load_fail'), body: context.tr('mk_pull_refresh'));
    }
    final low = !w.canTakeJobs;
    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 40), children: [
        Card(
          color: low ? context.danger.withAlpha(24) : null,
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(context.tr('vw_balance'), style: t.bodyMedium?.copyWith(color: context.muted)),
              const SizedBox(height: 4),
              Text(
                money(w.balance, w.currency),
                style: t.headlineMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: w.balance < 0 ? context.danger : context.brand,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                low
                    ? context.tr('vw_paused', {'limit': money(-w.creditLimit, w.currency)})
                    : context.tr('vw_ok', {'limit': money(-w.creditLimit, w.currency)}),
                style: t.bodySmall,
              ),
              const SizedBox(height: 14),
              FilledButton.icon(
                onPressed: _topup,
                icon: const Icon(Icons.add_card_outlined),
                label: Text(context.tr('vw_topup')),
              ),
            ]),
          ),
        ),
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(context.tr('vw_how_title'), style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              Text(
                context.tr('vw_how', {'rate': w.commissionLabel, 'limit': money(w.creditLimit, w.currency)}),
                style: t.bodyMedium,
              ),
            ]),
          ),
        ),
        const SizedBox(height: 18),
        FutureBuilder<(List<WalletEntry>, List<Topup>)>(
          future: _history,
          builder: (context, snap) {
            if (snap.connectionState != ConnectionState.done) {
              return const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()));
            }
            if (snap.hasError || snap.data == null) {
              return EmptyNote(icon: Icons.wifi_off, title: context.tr('mk_load_fail'));
            }
            final (entries, topups) = snap.data!;
            final waiting = topups.where((x) => x.status == 'pending').toList();
            final turnedDown = topups.where((x) => x.status == 'rejected').take(3).toList();
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (waiting.isNotEmpty || turnedDown.isNotEmpty) ...[
                Text(context.tr('vw_topups'), style: t.titleMedium),
                const SizedBox(height: 8),
                for (final x in [...waiting, ...turnedDown])
                  Card(
                    child: ListTile(
                      leading: Icon(
                        x.status == 'pending' ? Icons.hourglass_top_outlined : Icons.error_outline,
                        color: x.status == 'pending' ? CoopColors.amber : context.danger,
                      ),
                      title: Text('${money(x.amount, w.currency)} · ${x.methodLabel}'),
                      subtitle: Text(x.status == 'pending'
                          ? context.tr('vw_topup_waiting', {'ref': x.reference})
                          : (x.reviewNote ?? context.tr('vw_topup_rejected'))),
                      trailing: StatusChip(x.status),
                    ),
                  ),
                const SizedBox(height: 16),
              ],
              Text(context.tr('vw_history'), style: t.titleMedium),
              const SizedBox(height: 8),
              if (entries.isEmpty)
                Text(context.tr('vw_no_history'), style: t.bodyMedium?.copyWith(color: context.muted))
              else
                Card(
                  child: Column(children: [
                    for (var i = 0; i < entries.length; i++) ...[
                      if (i > 0) const Divider(height: 1),
                      ListTile(
                        leading: Icon(
                          entries[i].amount < 0 ? Icons.remove_circle_outline : Icons.add_circle_outline,
                          color: entries[i].amount < 0 ? context.danger : CoopColors.leaf,
                        ),
                        title: Text(context.tr('vw_kind_${entries[i].kind}')),
                        subtitle: Text([
                          if (entries[i].note != null) entries[i].note!,
                          shortDateTime(entries[i].createdAt),
                        ].join('\n')),
                        isThreeLine: entries[i].note != null,
                        trailing: Text(
                          '${entries[i].amount > 0 ? '+' : ''}${money(entries[i].amount, w.currency)}',
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            color: entries[i].amount < 0 ? context.danger : CoopColors.leaf,
                          ),
                        ),
                      ),
                    ],
                  ]),
                ),
            ]);
          },
        ),
      ]),
    );
  }
}

class _TopupSheet extends StatefulWidget {
  final WalletInfo wallet;
  const _TopupSheet({required this.wallet});

  @override
  State<_TopupSheet> createState() => _TopupSheetState();
}

class _TopupSheetState extends State<_TopupSheet> {
  final _key = GlobalKey<FormState>();
  final _amount = TextEditingController();
  final _reference = TextEditingController();
  String _method = 'mtn_momo';
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    // Suggest enough to get back above zero, rounded up to K50.
    final w = widget.wallet;
    if (w.balance < 0) {
      final need = (-w.balance / 50).ceil() * 50;
      _amount.text = '$need';
    }
  }

  @override
  void dispose() {
    _amount.dispose();
    _reference.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (!_key.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await MarketDb.i.submitTopup(
        amount: double.parse(_amount.text.trim().replaceAll(',', '')),
        method: _method,
        reference: _reference.text.trim(),
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e, context.tr('err_generic')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final w = widget.wallet;
    return Padding(
      padding: EdgeInsets.fromLTRB(24, 0, 24, 24 + MediaQuery.of(context).viewInsets.bottom),
      child: Form(
        key: _key,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(context.tr('vw_topup'), style: t.titleLarge),
          const SizedBox(height: 8),
          Text(w.topupInstructions, style: t.bodyMedium?.copyWith(color: context.muted)),
          const SizedBox(height: 16),
          TextFormField(
            controller: _amount,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
            decoration: InputDecoration(labelText: context.tr('vw_amount'), prefixText: w.currency == 'ZMW' ? 'K ' : '${w.currency} '),
            validator: (s) {
              final v = double.tryParse((s ?? '').trim().replaceAll(',', ''));
              return (v == null || v <= 0 || v > 100000) ? context.tr('vr_bad_fee') : null;
            },
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            value: _method,
            decoration: InputDecoration(labelText: context.tr('vw_method')),
            items: [
              for (final m in topupMethods.keys) DropdownMenuItem(value: m, child: Text(topupMethodLabel(m))),
            ],
            onChanged: (v) => setState(() => _method = v ?? 'mtn_momo'),
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _reference,
            decoration: InputDecoration(labelText: context.tr('vw_reference'), helperText: context.tr('vw_reference_help')),
            validator: (s) => (s == null || s.trim().length < 3) ? context.tr('required') : null,
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
          const SizedBox(height: 18),
          FilledButton(
            onPressed: _busy ? null : _send,
            child: _busy
                ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : Text(context.tr('vw_topup_send')),
          ),
        ]),
      ),
    );
  }
}
