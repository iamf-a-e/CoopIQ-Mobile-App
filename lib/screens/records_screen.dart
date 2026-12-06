import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../core/market.dart';
import '../core/records.dart';
import '../core/settings.dart';
import '../core/theme.dart';
import '../services/market_db.dart';
import '../services/records_db.dart';
import 'market_widgets.dart';

/// Farm records as a full screen (from Home or a batch on the Flock tab).
class RecordsScreen extends StatelessWidget {
  final Book book;
  final String? batchId;
  const RecordsScreen({super.key, required this.book, this.batchId});

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(context.tr(book == Book.farm ? 'rec_title_farm' : 'rec_title_vet'))),
        body: RecordsView(book: book, batchId: batchId),
      );
}

/// Totals, where the money went and every entry for one book. Used as a
/// screen for farmers and as the Earnings view in the vet's Money tab.
class RecordsView extends StatefulWidget {
  final Book book;
  final String? batchId;

  /// Reloads the list whenever this fires (vets: after jobs reload, since
  /// finished jobs and CoopIQ fees appear here by themselves).
  final Listenable? reloadOn;

  /// Called after a record is added, changed or deleted.
  final VoidCallback? onChanged;

  const RecordsView({super.key, required this.book, this.batchId, this.reloadOn, this.onChanged});

  @override
  State<RecordsView> createState() => _RecordsViewState();
}

class _RecordsViewState extends State<RecordsView> {
  late RecordPeriod _period = widget.batchId != null ? RecordPeriod.all : RecordPeriod.thisMonth;
  late String? _batchId = widget.batchId;
  List<BatchOption> _batches = const [];
  late Future<List<MoneyEntry>> _entries = _load();

  bool get _farm => widget.book == Book.farm;

  @override
  void initState() {
    super.initState();
    widget.reloadOn?.addListener(_reloadFromOutside);
    if (_farm) {
      RecordsDb.i.batches().then((b) {
        if (mounted) setState(() => _batches = b);
      }).catchError((Object e) {
        debugPrint('Could not load batches: $e');
      });
    }
  }

  @override
  void didUpdateWidget(covariant RecordsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.reloadOn != widget.reloadOn) {
      oldWidget.reloadOn?.removeListener(_reloadFromOutside);
      widget.reloadOn?.addListener(_reloadFromOutside);
    }
  }

  @override
  void dispose() {
    widget.reloadOn?.removeListener(_reloadFromOutside);
    super.dispose();
  }

  void _reloadFromOutside() {
    if (mounted) _reload();
  }

  Future<List<MoneyEntry>> _load() {
    final (from, to) = _period.range();
    return RecordsDb.i.entries(widget.book, from: from, to: to);
  }

  Future<void> _reload() async {
    setState(() => _entries = _load());
    try {
      await _entries;
    } catch (_) {
      // The FutureBuilder shows the error.
    }
  }

  BatchOption? _batch(String? id) {
    if (id == null) return null;
    for (final b in _batches) {
      if (b.id == id) return b;
    }
    return null;
  }

  String _batchLabel(BatchOption b) =>
      '${b.name}, ${shortDate(b.start)} · ${context.tr('birds_count', {'n': '${b.birds}'})}';

  Future<void> _edit([MoneyEntry? entry]) async {
    if (entry != null && !entry.manual) {
      showSnack(context, context.tr('rec_auto_note'));
      return;
    }
    final changed = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _RecordSheet(
        book: widget.book,
        entry: entry,
        batches: _batches,
        defaultBatchId: _batchId ?? (_batches.isNotEmpty && _batches.first.active ? _batches.first.id : null),
      ),
    );
    if (changed != null && mounted) {
      showSnack(context, context.tr(changed == 'deleted' ? 'rec_deleted' : 'rec_saved'));
      final onChanged = widget.onChanged;
      // When someone else reloads the data, this list reloads with it.
      if (onChanged != null && widget.reloadOn != null) {
        onChanged();
      } else {
        _reload();
        onChanged?.call();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return RefreshIndicator(
      onRefresh: _reload,
      child: ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 48), children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(children: [
            for (final p in RecordPeriod.values)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ChoiceChip(
                  label: Text(context.tr(p.labelKey)),
                  selected: _period == p,
                  onSelected: (_) {
                    _period = p;
                    _reload();
                  },
                ),
              ),
          ]),
        ),
        if (_farm && _batches.isNotEmpty) ...[
          const SizedBox(height: 12),
          DropdownButtonFormField<String?>(
            key: ValueKey('batch-${_batches.length}'),
            initialValue: _batch(_batchId)?.id,
            isExpanded: true,
            decoration: InputDecoration(labelText: context.tr('rec_batch_label')),
            items: [
              DropdownMenuItem<String?>(value: null, child: Text(context.tr('rec_all_batches'))),
              for (final b in _batches)
                DropdownMenuItem<String?>(value: b.id, child: Text(_batchLabel(b), overflow: TextOverflow.ellipsis)),
            ],
            onChanged: (v) => setState(() => _batchId = v),
          ),
        ],
        const SizedBox(height: 14),
        FilledButton.icon(
          onPressed: () => _edit(),
          icon: const Icon(Icons.add),
          label: Text(context.tr('rec_add_title')),
        ),
        const SizedBox(height: 14),
        FutureBuilder<List<MoneyEntry>>(
          future: _entries,
          builder: (context, snap) {
            if (snap.connectionState != ConnectionState.done) {
              return const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()));
            }
            if (snap.hasError) {
              return EmptyNote(
                icon: Icons.wifi_off,
                title: friendlyError(snap.error!, context.tr('mk_load_fail')),
                body: context.tr('mk_pull_refresh'),
              );
            }
            var entries = snap.data ?? const <MoneyEntry>[];
            if (_batchId != null) entries = entries.where((e) => e.flockId == _batchId).toList();
            final sum = MoneySummary.of(entries);
            final batch = _batch(_batchId);
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              _SummaryCard(book: widget.book, summary: sum, batch: batch),
              if (entries.isEmpty)
                EmptyNote(
                  icon: Icons.receipt_long_outlined,
                  title: context.tr('rec_empty'),
                  body: context.tr(_farm ? 'rec_empty_sub_farm' : 'rec_empty_sub_vet'),
                )
              else ...[
                if (!_farm && sum.inByCategory.isNotEmpty)
                  _Breakdown(title: context.tr('rec_where_from'), parts: sum.inByCategory, total: sum.moneyIn, moneyIn: true),
                if (sum.outByCategory.isNotEmpty)
                  _Breakdown(title: context.tr('rec_where_spent'), parts: sum.outByCategory, total: sum.moneyOut, moneyIn: false),
                if (_farm && sum.inByCategory.isNotEmpty)
                  _Breakdown(title: context.tr('rec_where_from'), parts: sum.inByCategory, total: sum.moneyIn, moneyIn: true),
                const SizedBox(height: 8),
                Text(context.tr('rec_entries'), style: t.titleMedium),
                const SizedBox(height: 8),
                Card(
                  child: Column(children: [
                    for (var i = 0; i < entries.length; i++) ...[
                      if (i > 0) const Divider(height: 1),
                      _EntryTile(
                        entry: entries[i],
                        batchName: _batch(entries[i].flockId)?.name,
                        onTap: () => _edit(entries[i]),
                      ),
                    ],
                  ]),
                ),
              ],
            ]);
          },
        ),
      ]),
    );
  }
}

class _Stat extends StatelessWidget {
  final String label, value;
  final Color color;
  const _Stat(this.label, this.value, this.color);

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Expanded(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: t.bodySmall?.copyWith(color: context.muted)),
        const SizedBox(height: 2),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(value, style: t.titleLarge?.copyWith(fontWeight: FontWeight.w700, color: color)),
        ),
      ]),
    );
  }
}

class _SummaryCard extends StatelessWidget {
  final Book book;
  final MoneySummary summary;
  final BatchOption? batch;
  const _SummaryCard({required this.book, required this.summary, this.batch});

  @override
  Widget build(BuildContext context) {
    final s = summary;
    final t = Theme.of(context).textTheme;
    final net = s.net;
    final netColor = net < 0 ? context.danger : context.brand;
    final farm = book == Book.farm;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: farm
              ? [
                  _Stat(context.tr('rec_spent'), money(s.moneyOut), context.danger),
                  _Stat(context.tr('rec_earned'), money(s.moneyIn), CoopColors.leaf),
                  _Stat(context.tr(net < 0 ? 'rec_loss' : 'rec_profit'), money(net.abs()), netColor),
                ]
              : [
                  _Stat(context.tr('rec_earned'), money(s.moneyIn), CoopColors.leaf),
                  _Stat(context.tr('rec_costs'), money(s.moneyOut), context.danger),
                  _Stat(context.tr('rec_net'), money(net), netColor),
                ]),
          if (farm && batch != null && batch!.birds > 0 && s.moneyOut > 0) ...[
            const SizedBox(height: 10),
            Text(
              context.tr('rec_per_bird', {'amount': money(s.moneyOut / batch!.birds)}),
              style: t.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
            ),
          ],
          if (!farm && s.jobs > 0) ...[
            const SizedBox(height: 10),
            Text(context.tr('rec_jobs', {'n': '${s.jobs}'}), style: t.bodySmall?.copyWith(color: context.muted)),
          ],
        ]),
      ),
    );
  }
}

class _Breakdown extends StatelessWidget {
  final String title;
  final Map<String, double> parts;
  final double total;
  final bool moneyIn;
  const _Breakdown({required this.title, required this.parts, required this.total, required this.moneyIn});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final color = moneyIn ? CoopColors.leaf : context.danger;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 10),
          for (final e in MoneySummary.sorted(parts)) ...[
            Row(children: [
              Icon(categoryIcon(e.key), size: 18, color: context.muted),
              const SizedBox(width: 8),
              Expanded(child: Text(context.tr('rc_${e.key}'))),
              Text(money(e.value), style: const TextStyle(fontWeight: FontWeight.w600)),
            ]),
            const SizedBox(height: 4),
            LinearProgressIndicator(
              value: total <= 0 ? 0 : (e.value / total).clamp(0.0, 1.0),
              minHeight: 6,
              borderRadius: BorderRadius.circular(6),
              color: color,
              backgroundColor: context.lineColor,
            ),
            const SizedBox(height: 10),
          ],
        ]),
      ),
    );
  }
}

class _EntryTile extends StatelessWidget {
  final MoneyEntry entry;
  final String? batchName;
  final VoidCallback onTap;
  const _EntryTile({required this.entry, required this.batchName, required this.onTap});

  String _qty(double q) => q == q.truncateToDouble() ? q.toStringAsFixed(0) : q.toStringAsFixed(2);

  @override
  Widget build(BuildContext context) {
    final e = entry;
    final category = context.tr('rc_${e.category}');
    final color = e.moneyIn ? CoopColors.leaf : context.danger;
    final details = <String>[
      if (e.item != null) category,
      if (e.quantity != null) '${_qty(e.quantity!)}${e.unit == null ? '' : ' ${e.unit}'}',
      if (e.supplier != null) e.supplier!,
      if (batchName != null) batchName!,
      shortDate(e.date),
      if (!e.manual) context.tr('rec_from_coopiq'),
    ];
    return ListTile(
      onTap: onTap,
      leading: CircleAvatar(
        backgroundColor: color.withAlpha(30),
        child: Icon(categoryIcon(e.category), color: color, size: 20),
      ),
      title: Text(e.item ?? category, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(details.join(' · '), maxLines: 2, overflow: TextOverflow.ellipsis),
      trailing: Text(
        '${e.moneyIn ? '+' : '-'}${money(e.amount)}',
        style: TextStyle(fontWeight: FontWeight.w700, color: color),
      ),
    );
  }
}

/// Add or edit one record. Pops with 'saved' or 'deleted'.
class _RecordSheet extends StatefulWidget {
  final Book book;
  final MoneyEntry? entry;
  final List<BatchOption> batches;
  final String? defaultBatchId;
  const _RecordSheet({required this.book, this.entry, required this.batches, this.defaultBatchId});

  @override
  State<_RecordSheet> createState() => _RecordSheetState();
}

class _RecordSheetState extends State<_RecordSheet> {
  final _amount = TextEditingController();
  final _item = TextEditingController();
  final _quantity = TextEditingController();
  final _unit = TextEditingController();
  final _supplier = TextEditingController();
  final _note = TextEditingController();
  late bool _moneyIn;
  late String _category;
  late DateTime _date;
  String? _batchId;
  bool _busy = false;
  String? _error;

  bool get _farm => widget.book == Book.farm;
  List<String> get _categories => categoriesFor(widget.book, moneyIn: _moneyIn);

  static String _num(double v) => v == v.truncateToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(2);

  @override
  void initState() {
    super.initState();
    final e = widget.entry;
    if (e != null) {
      _moneyIn = e.moneyIn;
      _category = e.category;
      _date = e.date;
      _batchId = e.flockId;
      _amount.text = _num(e.amount);
      _item.text = e.item ?? '';
      _quantity.text = e.quantity == null ? '' : _num(e.quantity!);
      _unit.text = e.unit ?? '';
      _supplier.text = e.supplier ?? '';
      _note.text = e.note ?? '';
    } else {
      // Vets mostly add extra money in; farmers mostly add spending.
      _moneyIn = !_farm;
      _category = _categories.first;
      final now = DateTime.now();
      _date = DateTime(now.year, now.month, now.day);
      _batchId = widget.defaultBatchId;
    }
    if (!widget.batches.any((b) => b.id == _batchId)) _batchId = null;
  }

  @override
  void dispose() {
    for (final c in [_amount, _item, _quantity, _unit, _supplier, _note]) {
      c.dispose();
    }
    super.dispose();
  }

  double? _parse(String s) => double.tryParse(s.trim().replaceAll(',', ''));

  String? _opt(TextEditingController c) {
    final s = c.text.trim();
    return s.isEmpty ? null : s;
  }

  Future<void> _save() async {
    final amount = _parse(_amount.text);
    if (amount == null || amount <= 0 || amount > 10000000) {
      setState(() => _error = context.tr('vr_bad_fee'));
      return;
    }
    final qtyText = _quantity.text.trim();
    final qty = qtyText.isEmpty ? null : _parse(qtyText);
    if (qtyText.isNotEmpty && (qty == null || qty <= 0)) {
      setState(() => _error = context.tr('rec_bad_quantity'));
      return;
    }
    final values = <String, dynamic>{
      'direction': _moneyIn ? 'in' : 'out',
      'category': _category,
      'amount': amount,
      'item': _opt(_item),
      'quantity': qty,
      'unit': qty == null ? null : _opt(_unit),
      'supplier': (_farm && !_moneyIn) ? _opt(_supplier) : null,
      'flock_id': _farm ? _batchId : null,
      'occurred_on': dateParam(_date),
      'note': _opt(_note),
    };
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final e = widget.entry;
      if (e == null) {
        await RecordsDb.i.add(widget.book, values);
      } else {
        await RecordsDb.i.update(e.id, values);
      }
      if (mounted) Navigator.pop(context, 'saved');
    } catch (e) {
      debugPrint('Record save failed: $e');
      if (mounted) setState(() => _error = friendlyError(e, context.tr('err_generic')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete() async {
    final e = widget.entry;
    if (e == null) return;
    final sure = await confirmAction(
      context,
      title: context.tr('rec_delete_q'),
      message: '${e.item ?? context.tr('rc_${e.category}')} · ${money(e.amount)}',
      confirmLabel: context.tr('rec_delete'),
      danger: true,
    );
    if (!sure || !mounted) return;
    setState(() => _busy = true);
    try {
      await RecordsDb.i.delete(e.id);
      if (mounted) Navigator.pop(context, 'deleted');
    } catch (err) {
      if (mounted) setState(() => _error = friendlyError(err, context.tr('err_generic')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final d = await showDatePicker(
      context: context,
      initialDate: _date.isAfter(now) ? now : _date,
      firstDate: DateTime(2015),
      lastDate: now,
    );
    if (d != null) setState(() => _date = d);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final editing = widget.entry != null;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(context.tr(editing ? 'rec_edit_title' : 'rec_add_title'), style: t.titleLarge),
          const SizedBox(height: 14),
          SegmentedButton<bool>(
            showSelectedIcon: false,
            segments: [
              ButtonSegment(
                value: false,
                icon: const Icon(Icons.trending_down),
                label: Text(context.tr(_farm ? 'rec_out_farm' : 'rec_out_vet')),
              ),
              ButtonSegment(
                value: true,
                icon: const Icon(Icons.trending_up),
                label: Text(context.tr(_farm ? 'rec_in_farm' : 'rec_in_vet')),
              ),
            ],
            selected: {_moneyIn},
            onSelectionChanged: _busy
                ? null
                : (v) => setState(() {
                      _moneyIn = v.first;
                      if (!_categories.contains(_category)) _category = _categories.first;
                    }),
          ),
          const SizedBox(height: 16),
          Text(context.tr('rec_category'), style: t.labelLarge),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 6, children: [
            for (final c in _categories)
              ChoiceChip(
                avatar: Icon(categoryIcon(c), size: 18),
                label: Text(context.tr('rc_$c')),
                selected: _category == c,
                onSelected: (_) => setState(() => _category = c),
              ),
          ]),
          const SizedBox(height: 16),
          TextField(
            controller: _amount,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
            decoration: InputDecoration(labelText: context.tr('rec_amount'), prefixText: 'K '),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _item,
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(labelText: context.tr('rec_item'), hintText: context.tr('rec_item_hint')),
          ),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
              child: TextField(
                controller: _quantity,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
                decoration: InputDecoration(labelText: context.tr('rec_quantity')),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: TextField(
                controller: _unit,
                decoration: InputDecoration(labelText: context.tr('rec_unit'), hintText: context.tr('rec_unit_hint')),
              ),
            ),
          ]),
          if (_farm && widget.batches.isNotEmpty) ...[
            const SizedBox(height: 12),
            DropdownButtonFormField<String?>(
              initialValue: _batchId,
              isExpanded: true,
              decoration: InputDecoration(labelText: context.tr('rec_batch_label')),
              items: [
                DropdownMenuItem<String?>(value: null, child: Text(context.tr('rec_no_batch'))),
                for (final b in widget.batches)
                  DropdownMenuItem<String?>(
                    value: b.id,
                    child: Text('${b.name}, ${shortDate(b.start)}', overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: (v) => setState(() => _batchId = v),
            ),
          ],
          if (_farm && !_moneyIn) ...[
            const SizedBox(height: 12),
            TextField(
              controller: _supplier,
              textCapitalization: TextCapitalization.words,
              decoration: InputDecoration(labelText: context.tr('rec_supplier')),
            ),
          ],
          const SizedBox(height: 12),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(50)),
            onPressed: _busy ? null : _pickDate,
            icon: const Icon(Icons.calendar_today_outlined, size: 18),
            label: Text('${context.tr('rec_date')}: ${shortDate(_date)}'),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _note,
            maxLines: 2,
            decoration: InputDecoration(labelText: context.tr('rec_note')),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
          const SizedBox(height: 18),
          FilledButton(
            onPressed: _busy ? null : _save,
            child: _busy
                ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : Text(context.tr('rec_save')),
          ),
          if (editing) ...[
            const SizedBox(height: 6),
            TextButton(
              style: TextButton.styleFrom(foregroundColor: context.danger),
              onPressed: _busy ? null : _delete,
              child: Text(context.tr('rec_delete')),
            ),
          ],
        ]),
      ),
    );
  }
}

/// Home screen card: this month's farm spending, and the way into records.
class FarmRecordsCard extends StatefulWidget {
  const FarmRecordsCard({super.key});
  @override
  State<FarmRecordsCard> createState() => _FarmRecordsCardState();
}

class _FarmRecordsCardState extends State<FarmRecordsCard> {
  late Future<List<MoneyEntry>> _month = _load();

  Future<List<MoneyEntry>> _load() {
    final (from, to) = RecordPeriod.thisMonth.range();
    return RecordsDb.i.entries(Book.farm, from: from, to: to);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () async {
          await Navigator.push(context, MaterialPageRoute(builder: (_) => const RecordsScreen(book: Book.farm)));
          if (mounted) setState(() => _month = _load());
        },
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(children: [
            Icon(Icons.receipt_long_outlined, color: context.brand, size: 28),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(context.tr('rec_home_title'), style: t.titleMedium),
                const SizedBox(height: 4),
                FutureBuilder<List<MoneyEntry>>(
                  future: _month,
                  builder: (context, snap) {
                    final entries = snap.data;
                    final spent = entries == null ? 0.0 : MoneySummary.of(entries).moneyOut;
                    final text = (entries == null || spent == 0)
                        ? context.tr('rec_home_empty')
                        : context.tr('rec_home_sub', {'amount': money(spent)});
                    return Text(text, style: t.bodyMedium?.copyWith(color: context.muted));
                  },
                ),
              ]),
            ),
            const Icon(Icons.chevron_right),
          ]),
        ),
      ),
    );
  }
}

/// Flock tab card: what this batch has cost so far, and per bird.
class BatchCostCard extends StatefulWidget {
  final String batchId;
  final int birds;
  const BatchCostCard({super.key, required this.batchId, required this.birds});

  @override
  State<BatchCostCard> createState() => _BatchCostCardState();
}

class _BatchCostCardState extends State<BatchCostCard> {
  late Future<List<MoneyEntry>> _all = RecordsDb.i.entries(Book.farm);

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () async {
          await Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => RecordsScreen(book: Book.farm, batchId: widget.batchId)),
          );
          if (mounted) setState(() => _all = RecordsDb.i.entries(Book.farm));
        },
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(children: [
            Icon(Icons.savings_outlined, color: context.brand, size: 28),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(context.tr('rec_batch_costs'), style: t.titleMedium),
                const SizedBox(height: 4),
                FutureBuilder<List<MoneyEntry>>(
                  future: _all,
                  builder: (context, snap) {
                    final mine = (snap.data ?? const <MoneyEntry>[]).where((e) => e.flockId == widget.batchId);
                    final spent = MoneySummary.of(mine).moneyOut;
                    if (spent == 0) {
                      return Text(context.tr('rec_batch_empty'), style: t.bodyMedium?.copyWith(color: context.muted));
                    }
                    final perBird = widget.birds > 0
                        ? ' · ${context.tr('rec_per_bird', {'amount': money(spent / widget.birds)})}'
                        : '';
                    return Text(
                      '${context.tr('rec_batch_card', {'amount': money(spent)})}$perBird',
                      style: t.bodyMedium?.copyWith(color: context.muted),
                    );
                  },
                ),
              ]),
            ),
            const Icon(Icons.chevron_right),
          ]),
        ),
      ),
    );
  }
}
