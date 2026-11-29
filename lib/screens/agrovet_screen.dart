import 'package:flutter/material.dart';
import '../core/app_state.dart';
import '../core/market.dart';
import '../core/notify.dart';
import '../core/settings.dart';
import '../core/theme.dart';
import '../services/db.dart';
import '../services/inbox.dart';
import '../services/market_db.dart';
import 'market_widgets.dart';
import 'vet_directory_screen.dart';

/// The Vet tab for farmers: ask an independent vet for advice or book a farm
/// visit, either from a vet they pick or from the first available vet, and
/// follow their requests.
class AgrovetScreen extends StatefulWidget {
  const AgrovetScreen({super.key});
  @override
  State<AgrovetScreen> createState() => _AgrovetScreenState();
}

class _AgrovetScreenState extends State<AgrovetScreen> {
  final _name = TextEditingController();
  final _phone = TextEditingController();
  final _location = TextEditingController();
  final _details = TextEditingController();
  bool _urgent = false;
  String _farmType = 'Poultry';
  String _reason = 'Immunization';
  DateTime? _date;
  final _key = GlobalKey<FormState>();
  String? _lastPrefill;

  String? _province;
  VetListing? _vet; // null = any available vet
  List<VetListing> _pool = const [];
  bool _poolLoaded = false;
  String? _poolKey; // what _pool holds, or is loading: kind and province

  List<FarmerRequest> _requests = const [];
  bool _requestsLoaded = false;
  bool _sending = false;
  String? _lastInboxId;

  // The English values are what gets saved and sent to the vet. Only the
  // labels the farmer sees are translated.
  static const _farmTypes = {
    'Poultry': 'farm_poultry',
    'Livestock': 'farm_livestock',
    'Both': 'farm_both',
  };
  static const _reasons = {
    'Immunization': 'reason_immunization',
    'Treatment': 'reason_treatment',
    'Follow-up': 'reason_followup',
    'Other': 'reason_other',
  };

  @override
  void initState() {
    super.initState();
    final s = AppState.instance;
    _name.text = s.fullName;
    _phone.text = s.phone;
    _province = s.province;
    Inbox.instance.addListener(_onInbox);
    _loadRequests();
  }

  @override
  void dispose() {
    Inbox.instance.removeListener(_onInbox);
    _name.dispose();
    _phone.dispose();
    _location.dispose();
    _details.dispose();
    super.dispose();
  }

  /// A new notification about a request (a vet accepted, declined, finished)
  /// means the list is out of date.
  void _onInbox() {
    final items = Inbox.instance.items;
    if (items.isEmpty) return;
    final newest = items.first;
    if (newest.id == _lastInboxId) return;
    _lastInboxId = newest.id;
    if (newest.kind.startsWith('request') || newest.kind.startsWith('visit')) _loadRequests();
  }

  Future<void> _loadRequests() async {
    try {
      final r = await MarketDb.i.myRequests();
      if (mounted) {
        setState(() {
          _requests = r;
          _requestsLoaded = true;
        });
      }
    } catch (e) {
      debugPrint('Could not load requests: $e');
      if (mounted) setState(() => _requestsLoaded = true);
    }
  }

  /// Vets who could take this kind of request, for the fee range and the
  /// "how many are online" line.
  Future<void> _loadPool(bool visit, {bool force = false}) async {
    // Advice can come from any province, so only visits depend on it.
    final province = visit ? _province : null;
    final key = '${visit ? 'visit' : 'consult'}|${province ?? ''}';
    if (!force && key == _poolKey) return;
    _poolKey = key;
    try {
      final vets = await MarketDb.i.listVets(kind: visit ? 'visit' : 'consult', province: province);
      if (mounted && _poolKey == key) {
        setState(() {
          _pool = vets;
          _poolLoaded = true;
        });
      }
    } catch (e) {
      debugPrint('Could not load vets: $e');
      if (mounted && _poolKey == key) setState(() => _poolLoaded = true);
    }
  }

  Future<void> _pickVet(bool visit) async {
    final choice = await Navigator.push<VetChoice>(
      context,
      MaterialPageRoute(
        builder: (_) => VetDirectoryScreen(visit: visit, province: _province, selectedId: _vet?.id),
      ),
    );
    if (choice != null && mounted) setState(() => _vet = choice.vet);
  }

  Future<void> _send(bool visit) async {
    if (!_key.currentState!.validate()) return;
    final st = AppState.instance;
    final vet = _vet;
    if (vet != null && !vet.offers(visit: visit)) {
      await showNotice(context, title: context.tr('vet_no_service'), message: context.tr('vet_no_service_sub'), error: true);
      return;
    }
    setState(() => _sending = true);
    try {
      if (visit) {
        await Db.i.createVisit(
          name: _name.text.trim(),
          phone: _phone.text.trim(),
          email: st.email,
          location: _location.text.trim(),
          farmType: _farmType,
          reason: _reason,
          preferredDate: _date,
          notes: _details.text.trim(),
          diagnosisId: st.agrovetDiagnosisId,
          requestedVetId: vet?.id,
          province: _province,
        );
      } else {
        await Db.i.createConsultation(
          name: _name.text.trim(),
          phone: _phone.text.trim(),
          email: st.email,
          urgent: _urgent,
          details: _details.text.trim(),
          diagnosisId: st.agrovetDiagnosisId,
          requestedVetId: vet?.id,
          province: _province,
        );
      }
    } catch (e) {
      debugPrint('Vet request save failed: $e');
      if (mounted) {
        setState(() => _sending = false);
        await showNotice(
          context,
          title: context.tr('req_not_sent'),
          message: friendlyError(e, context.tr('req_not_sent_sub')),
          error: true,
        );
      }
      return; // keep the form filled in so nothing is lost
    }
    if (_province != null) st.setProvince(_province);
    st.agrovetDiagnosisId = null;
    st.agrovetPrefill = null;
    _lastPrefill = null;
    _details.clear();
    if (!mounted) return;
    setState(() => _sending = false);
    _loadRequests();
    await showNotice(
      context,
      title: context.tr(visit ? 'req_sent_visit' : 'req_sent'),
      message: vet == null
          ? context.tr('req_sent_any')
          : context.tr('req_sent_named', {'name': vet.displayName}),
    );
  }

  Future<void> _run(Future<void> Function() action, String doneMessage) async {
    try {
      await action();
      if (mounted) showSnack(context, doneMessage);
    } catch (e) {
      if (mounted) showSnack(context, friendlyError(e, context.tr('err_generic')));
    }
    await _loadRequests();
  }

  Future<void> _cancel(FarmerRequest r) async {
    final ok = await confirmAction(
      context,
      title: context.tr('req_cancel_q'),
      message: context.tr(r.vetId != null ? 'req_cancel_q_vet' : 'req_cancel_q_sub'),
      confirmLabel: context.tr('req_cancel'),
      danger: true,
    );
    if (!ok || !mounted) return;
    await _run(() => MarketDb.i.cancelRequest(r.kind, r.id), context.tr('req_cancelled'));
  }

  Future<void> _openToAll(FarmerRequest r) async {
    await _run(() => MarketDb.i.openToAllVets(r.kind, r.id), context.tr('req_opened'));
  }

  Future<void> _rate(FarmerRequest r) async {
    final result = await askRating(context, r.vetName ?? context.tr('mk_your_vet'));
    if (result == null || !mounted) return;
    await _run(() => MarketDb.i.rateRequest(r.kind, r.id, result.$1, result.$2), context.tr('req_rated'));
  }

  @override
  Widget build(BuildContext context) {
    final s = AppState.instance;
    final t = Theme.of(context).textTheme;
    return ListenableBuilder(
      listenable: s,
      builder: (context, _) {
        if (s.agrovetPrefill != null && s.agrovetPrefill != _lastPrefill) {
          _lastPrefill = s.agrovetPrefill;
          _details.text = s.agrovetPrefill!;
          _urgent = true;
        }
        final visit = s.agrovetMode == 1;
        // Runs after this frame; does nothing if the right list is loaded.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _loadPool(visit);
        });
        return RefreshIndicator(
          onRefresh: () => Future.wait([_loadRequests(), _loadPool(visit, force: true)]),
          child: ListView(padding: const EdgeInsets.fromLTRB(20, 20, 20, 40), children: [
            Text(context.tr('nav_agrovet'), style: t.headlineSmall),
            const SizedBox(height: 4),
            Text(context.tr('agrovet_intro'), style: t.bodyMedium?.copyWith(color: context.muted)),
            const SizedBox(height: 16),
            SegmentedButton<int>(
              segments: [
                ButtonSegment(value: 0, label: Text(context.tr('act_agrovet')), icon: const Icon(Icons.chat_outlined)),
                ButtonSegment(value: 1, label: Text(context.tr('farm_visit')), icon: const Icon(Icons.home_work_outlined)),
              ],
              selected: {s.agrovetMode},
              onSelectionChanged: (v) => s.openAgrovet(
                prefill: s.agrovetPrefill,
                diagnosisId: s.agrovetDiagnosisId,
                mode: v.first,
              ),
            ),
            const SizedBox(height: 16),
            _vetCard(visit),
            const SizedBox(height: 16),
            Form(
              key: _key,
              child: Column(children: [
                TextFormField(
                  controller: _name,
                  decoration: InputDecoration(labelText: context.tr('name')),
                  validator: _req,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _phone,
                  keyboardType: TextInputType.phone,
                  decoration: InputDecoration(labelText: context.tr('phone')),
                  validator: _req,
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  value: _province,
                  decoration: InputDecoration(
                    labelText: context.tr(visit ? 'farm_province' : 'your_province'),
                  ),
                  items: [
                    for (final p in zambiaProvinces) DropdownMenuItem(value: p, child: Text(p)),
                  ],
                  validator: (v) => (visit && v == null) ? context.tr('required') : null,
                  onChanged: (v) => setState(() => _province = v),
                ),
                const SizedBox(height: 12),
                if (visit) ...[
                  TextFormField(
                    controller: _location,
                    decoration: InputDecoration(labelText: context.tr('farm_location')),
                    validator: _req,
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    value: _farmType,
                    decoration: InputDecoration(labelText: context.tr('farm_type')),
                    items: _farmTypes.entries
                        .map((e) => DropdownMenuItem(value: e.key, child: Text(context.tr(e.value))))
                        .toList(),
                    onChanged: (v) => setState(() => _farmType = v!),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    value: _reason,
                    decoration: InputDecoration(labelText: context.tr('reason')),
                    items: _reasons.entries
                        .map((e) => DropdownMenuItem(value: e.key, child: Text(context.tr(e.value))))
                        .toList(),
                    onChanged: (v) => setState(() => _reason = v!),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                    onPressed: () async {
                      final d = await showDatePicker(
                        context: context,
                        initialDate: DateTime.now().add(const Duration(days: 1)),
                        firstDate: DateTime.now(),
                        lastDate: DateTime.now().add(const Duration(days: 120)),
                      );
                      if (d != null) setState(() => _date = d);
                    },
                    icon: const Icon(Icons.calendar_today),
                    label: Text(_date == null
                        ? context.tr('preferred_date')
                        : '${_date!.day}/${_date!.month}/${_date!.year}'),
                  ),
                  const SizedBox(height: 12),
                ] else ...[
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    value: _urgent,
                    activeColor: context.danger,
                    title: Text(context.tr('urgent')),
                    onChanged: (v) => setState(() => _urgent = v),
                  ),
                ],
                TextFormField(
                  controller: _details,
                  maxLines: 4,
                  decoration: InputDecoration(labelText: visit ? context.tr('notes') : context.tr('whats_going_on')),
                  validator: visit ? null : _req,
                ),
                const SizedBox(height: 12),
                _feeNote(visit),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: _sending ? null : () => _send(visit),
                  child: _sending
                      ? const SizedBox(
                          width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                      : Text(_vet == null
                          ? context.tr(visit ? 'request_visit' : 'send_agrovet')
                          : context.tr('send_to_named', {'name': _vet!.displayName})),
                ),
              ]),
            ),
            const SizedBox(height: 28),
            Text(context.tr('req_yours'), style: t.titleMedium),
            const SizedBox(height: 8),
            if (!_requestsLoaded)
              const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
            else if (_requests.isEmpty)
              Text(context.tr('req_none'), style: t.bodyMedium?.copyWith(color: context.muted))
            else
              for (final r in _requests)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: _RequestCard(
                    request: r,
                    onCancel: () => _cancel(r),
                    onOpenToAll: () => _openToAll(r),
                    onRate: () => _rate(r),
                  ),
                ),
          ]),
        );
      },
    );
  }

  Widget _vetCard(bool visit) {
    final t = Theme.of(context).textTheme;
    final vet = _vet;
    final online = _pool.where((v) => v.available).length;
    final String title;
    final String subtitle;
    if (vet == null) {
      title = context.tr('vet_any');
      if (!_poolLoaded) {
        subtitle = context.tr(visit ? 'vet_any_sub_visit' : 'vet_any_sub');
      } else if (online == 0) {
        subtitle = context.tr('vet_none_online');
      } else {
        subtitle = context.tr('vet_n_online', {'n': '$online'});
      }
    } else {
      title = vet.displayName;
      subtitle = [vet.practiceName, vet.place].whereType<String>().join(' · ');
    }
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => _pickVet(visit),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(children: [
            if (vet == null)
              CircleAvatar(
                radius: 22,
                backgroundColor: CoopColors.amber.withAlpha(60),
                child: const Icon(Icons.bolt, color: CoopColors.ink),
              )
            else
              VetAvatar(name: vet.displayName, online: vet.available),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(context.tr('vet_your_vet'), style: t.labelSmall?.copyWith(color: context.muted)),
                Text(title, style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                const SizedBox(height: 2),
                Text(subtitle, style: t.bodySmall?.copyWith(color: context.muted)),
              ]),
            ),
            const SizedBox(width: 8),
            Text(context.tr('vet_change'), style: TextStyle(color: context.link, fontWeight: FontWeight.w700)),
          ]),
        ),
      ),
    );
  }

  Widget _feeNote(bool visit) {
    final t = Theme.of(context).textTheme;
    final vet = _vet;
    String text;
    if (vet != null) {
      text = context.tr('fee_named', {'fee': money(vet.feeFor(visit: visit), vet.currency)});
    } else if (_pool.isNotEmpty) {
      final fees = _pool.map((v) => v.feeFor(visit: visit)).toList()..sort();
      final cur = _pool.first.currency;
      text = fees.first == fees.last
          ? context.tr('fee_named', {'fee': money(fees.first, cur)})
          : context.tr('fee_range', {'low': money(fees.first, cur), 'high': money(fees.last, cur)});
    } else {
      text = context.tr('fee_unknown');
    }
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: context.brand.withAlpha(18),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(Icons.payments_outlined, size: 20, color: context.brand),
        const SizedBox(width: 10),
        Expanded(child: Text(text, style: t.bodySmall)),
      ]),
    );
  }

  String? _req(String? v) => (v == null || v.trim().isEmpty) ? context.tr('required') : null;
}

class _RequestCard extends StatelessWidget {
  final FarmerRequest request;
  final VoidCallback onCancel, onOpenToAll, onRate;
  const _RequestCard({
    required this.request,
    required this.onCancel,
    required this.onOpenToAll,
    required this.onRate,
  });

  @override
  Widget build(BuildContext context) {
    final r = request;
    final t = Theme.of(context).textTheme;
    final hasVet = r.vetName != null && r.status != 'cancelled';
    final String who;
    if (r.vetName != null) {
      who = r.vetName!;
    } else if (r.requestedVetName != null) {
      who = context.tr('req_waiting_for', {'name': r.requestedVetName!});
    } else if (r.status == 'pending') {
      who = context.tr('req_waiting_any');
    } else {
      who = context.tr('mk_no_vet');
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(r.isVisit ? Icons.home_work_outlined : Icons.chat_outlined, size: 20, color: context.brand),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                context.tr(r.isVisit ? 'farm_visit' : 'act_agrovet'),
                style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
            StatusChip(r.status),
          ]),
          const SizedBox(height: 6),
          Text(who, style: t.bodyMedium?.copyWith(fontWeight: hasVet ? FontWeight.w600 : FontWeight.w400)),
          if (r.details != null && r.details!.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(r.details!, maxLines: 2, overflow: TextOverflow.ellipsis, style: t.bodySmall?.copyWith(color: context.muted)),
            ),
          if (r.scheduledFor != null && r.status == 'scheduled')
            InfoLine(Icons.event_outlined, shortDateTime(r.scheduledFor!)),
          if (r.fee != null) InfoLine(Icons.payments_outlined, context.tr('req_fee', {'fee': money(r.fee, r.currency)})),
          InfoLine(Icons.schedule, timeAgo(r.createdAt)),
          if (r.vetPhone != null && r.isOpen) ...[
            const SizedBox(height: 12),
            ContactButtons(
              phone: r.vetPhone!,
              whatsappText: context.tr('req_wa_hello', {'name': r.vetName ?? ''}),
            ),
          ],
          if (r.rating != null) ...[
            const SizedBox(height: 8),
            StarRow(r.rating!),
          ],
          Wrap(spacing: 4, children: [
            if (r.waitingForNamedVet)
              TextButton(onPressed: onOpenToAll, child: Text(context.tr('req_open_all'))),
            if (r.canRate)
              TextButton.icon(
                onPressed: onRate,
                icon: const Icon(Icons.star_outline_rounded),
                label: Text(context.tr('req_rate')),
              ),
            if (r.isOpen)
              TextButton(
                style: TextButton.styleFrom(foregroundColor: context.danger),
                onPressed: onCancel,
                child: Text(context.tr('req_cancel')),
              ),
          ]),
        ]),
      ),
    );
  }
}
