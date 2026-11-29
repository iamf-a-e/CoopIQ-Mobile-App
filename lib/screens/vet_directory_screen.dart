import 'package:flutter/material.dart';
import '../core/market.dart';
import '../core/settings.dart';
import '../core/theme.dart';
import '../services/market_db.dart';
import 'market_widgets.dart';

/// What the farmer picked in the directory. vet == null means "any
/// available vet".
class VetChoice {
  final VetListing? vet;
  const VetChoice(this.vet);
}

/// Approved independent vets. Opened from the Vet tab; returns a VetChoice,
/// or nothing if the farmer backs out.
class VetDirectoryScreen extends StatefulWidget {
  final bool visit;
  final String? province;
  final String? selectedId;
  const VetDirectoryScreen({super.key, required this.visit, this.province, this.selectedId});

  @override
  State<VetDirectoryScreen> createState() => _VetDirectoryScreenState();
}

class _VetDirectoryScreenState extends State<VetDirectoryScreen> {
  late String? _province = widget.province;
  String? _species;
  late Future<List<VetListing>> _vets = _load();

  Future<List<VetListing>> _load() => MarketDb.i.listVets(
        kind: widget.visit ? 'visit' : 'consult',
        province: _province,
        species: _species,
      );

  void _reload() => setState(() => _vets = _load());

  Future<void> _showVet(VetListing v) async {
    final pick = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _VetSheet(vet: v, visit: widget.visit),
    );
    if (pick == true && mounted) Navigator.pop(context, VetChoice(v));
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: Text(context.tr(widget.visit ? 'dir_title_visit' : 'dir_title'))),
      body: RefreshIndicator(
        onRefresh: () async {
          _reload();
          await _vets;
        },
        child: ListView(padding: const EdgeInsets.fromLTRB(20, 4, 20, 32), children: [
          Row(children: [
            Expanded(
              child: DropdownButtonFormField<String?>(
                value: _province,
                isExpanded: true,
                decoration: InputDecoration(labelText: context.tr('province')),
                items: [
                  DropdownMenuItem<String?>(value: null, child: Text(context.tr('dir_all_provinces'))),
                  for (final p in zambiaProvinces) DropdownMenuItem<String?>(value: p, child: Text(p)),
                ],
                onChanged: (v) {
                  _province = v;
                  _reload();
                },
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: DropdownButtonFormField<String?>(
                value: _species,
                isExpanded: true,
                decoration: InputDecoration(labelText: context.tr('dir_animals')),
                items: [
                  DropdownMenuItem<String?>(value: null, child: Text(context.tr('dir_all_animals'))),
                  for (final e in vetSpecies.entries)
                    DropdownMenuItem<String?>(value: e.key, child: Text(context.tr(e.value))),
                ],
                onChanged: (v) {
                  _species = v;
                  _reload();
                },
              ),
            ),
          ]),
          const SizedBox(height: 14),
          Card(
            child: ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              leading: CircleAvatar(
                backgroundColor: CoopColors.amber.withAlpha(60),
                child: const Icon(Icons.bolt, color: CoopColors.ink),
              ),
              title: Text(context.tr('vet_any'), style: const TextStyle(fontWeight: FontWeight.w700)),
              subtitle: Text(context.tr(widget.visit ? 'vet_any_sub_visit' : 'vet_any_sub')),
              trailing: widget.selectedId == null ? Icon(Icons.check_circle, color: context.brand) : null,
              onTap: () => Navigator.pop(context, const VetChoice(null)),
            ),
          ),
          const SizedBox(height: 18),
          Text(context.tr('dir_or_choose'), style: t.titleMedium),
          const SizedBox(height: 8),
          FutureBuilder<List<VetListing>>(
            future: _vets,
            builder: (context, snap) {
              if (snap.connectionState != ConnectionState.done) {
                return const Padding(
                  padding: EdgeInsets.all(32),
                  child: Center(child: CircularProgressIndicator()),
                );
              }
              if (snap.hasError) {
                return EmptyNote(
                  icon: Icons.wifi_off,
                  title: context.tr('mk_load_fail'),
                  body: context.tr('mk_pull_refresh'),
                );
              }
              final vets = snap.data ?? const <VetListing>[];
              if (vets.isEmpty) {
                return EmptyNote(
                  icon: Icons.person_search_outlined,
                  title: context.tr('dir_empty'),
                  body: context.tr('dir_empty_sub'),
                );
              }
              return Column(children: [
                for (final v in vets)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: _VetTile(
                      vet: v,
                      visit: widget.visit,
                      selected: v.id == widget.selectedId,
                      onTap: () => _showVet(v),
                    ),
                  ),
              ]);
            },
          ),
        ]),
      ),
    );
  }
}

class _VetTile extends StatelessWidget {
  final VetListing vet;
  final bool visit, selected;
  final VoidCallback onTap;
  const _VetTile({required this.vet, required this.visit, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Card(
      shape: selected
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: Theme.of(context).colorScheme.primary, width: 2),
            )
          : null,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            VetAvatar(name: vet.displayName, online: vet.available),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(vet.displayName, style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                if (vet.practiceName != null)
                  Text(vet.practiceName!, style: t.bodySmall?.copyWith(color: context.muted)),
                const SizedBox(height: 4),
                Text(vet.place, style: t.bodySmall),
                const SizedBox(height: 4),
                Row(children: [
                  RatingLabel(rating: vet.rating, count: vet.ratingCount),
                  const SizedBox(width: 10),
                  Text(
                    context.tr(vet.available ? 'vet_online' : 'vet_offline'),
                    style: t.bodySmall?.copyWith(
                      color: vet.available ? CoopColors.leaf : context.muted,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ]),
              ]),
            ),
            const SizedBox(width: 8),
            Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Text(
                money(vet.feeFor(visit: visit), vet.currency),
                style: t.titleMedium?.copyWith(fontWeight: FontWeight.w700, color: context.brand),
              ),
              Text(context.tr(visit ? 'vet_per_visit' : 'vet_per_consult'), style: t.bodySmall?.copyWith(color: context.muted)),
            ]),
          ]),
        ),
      ),
    );
  }
}

class _VetSheet extends StatelessWidget {
  final VetListing vet;
  final bool visit;
  const _VetSheet({required this.vet, required this.visit});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final species = vet.species.map((s) => context.tr(vetSpecies[s] ?? s)).join(', ');
    final serves = {vet.province, ...vet.servesProvinces}.join(', ');
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            VetAvatar(name: vet.displayName, size: 56, online: vet.available),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(vet.displayName, style: t.titleLarge),
                if (vet.practiceName != null) Text(vet.practiceName!, style: t.bodyMedium?.copyWith(color: context.muted)),
                const SizedBox(height: 4),
                RatingLabel(rating: vet.rating, count: vet.ratingCount),
              ]),
            ),
          ]),
          const SizedBox(height: 14),
          if (vet.qualification != null) InfoLine(Icons.school_outlined, vet.qualification!),
          InfoLine(Icons.place_outlined, vet.place),
          if (vet.offersVisits) InfoLine(Icons.home_work_outlined, context.tr('vet_visits_in', {'places': serves})),
          if (species.isNotEmpty) InfoLine(Icons.pets_outlined, species),
          InfoLine(
            Icons.circle,
            context.tr(vet.available ? 'vet_online' : 'vet_offline_long'),
          ),
          if (vet.bio != null) ...[
            const SizedBox(height: 14),
            Text(vet.bio!, style: t.bodyMedium),
          ],
          const SizedBox(height: 16),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(children: [
                if (vet.offersRemote) _feeRow(context, context.tr('vet_fee_consult'), money(vet.consultFee, vet.currency)),
                if (vet.offersRemote && vet.offersVisits) const Divider(height: 18),
                if (vet.offersVisits) _feeRow(context, context.tr('vet_fee_visit'), money(vet.visitFee, vet.currency)),
              ]),
            ),
          ),
          const SizedBox(height: 8),
          Text(context.tr('vet_pay_direct'), style: t.bodySmall?.copyWith(color: context.muted)),
          const SizedBox(height: 18),
          FilledButton(
            onPressed: vet.offers(visit: visit) ? () => Navigator.pop(context, true) : null,
            child: Text(context.tr('vet_choose', {'name': vet.displayName})),
          ),
        ]),
      ),
    );
  }

  Widget _feeRow(BuildContext context, String label, String value) => Row(children: [
        Expanded(child: Text(label)),
        Text(value, style: const TextStyle(fontWeight: FontWeight.w700)),
      ]);
}
