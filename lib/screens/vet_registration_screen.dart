import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import '../core/app_state.dart';
import '../core/market.dart';
import '../core/notify.dart';
import '../core/settings.dart';
import '../core/theme.dart';
import '../services/market_db.dart';

/// Apply to join CoopIQ as an independent vet, or edit an existing vet
/// profile. New applications and licence changes are checked by an admin
/// before the vet can receive requests.
class VetRegistrationScreen extends StatefulWidget {
  const VetRegistrationScreen({super.key});
  @override
  State<VetRegistrationScreen> createState() => _VetRegistrationScreenState();
}

class _VetRegistrationScreenState extends State<VetRegistrationScreen> {
  final _key = GlobalKey<FormState>();
  final _displayName = TextEditingController();
  final _practice = TextEditingController();
  final _phone = TextEditingController();
  final _licence = TextEditingController();
  final _qualification = TextEditingController();
  final _town = TextEditingController();
  final _bio = TextEditingController();
  final _consultFee = TextEditingController();
  final _visitFee = TextEditingController();

  String? _province;
  final Set<String> _serves = {};
  final Set<String> _species = {'poultry'};
  bool _remote = true;
  bool _visits = true;
  bool _agreed = false;

  Uint8List? _docBytes;
  String _docMime = 'image/jpeg';
  String? _existingDoc;

  WalletInfo? _terms;
  bool _busy = false;
  String? _error;

  VetProfile? get _vet => AppState.instance.vet;
  bool get _editing => _vet != null;

  @override
  void initState() {
    super.initState();
    final s = AppState.instance;
    final v = _vet;
    if (v != null) {
      _displayName.text = v.displayName;
      _practice.text = v.practiceName ?? '';
      _phone.text = v.phone;
      _licence.text = v.licenceNumber;
      _qualification.text = v.qualification ?? '';
      _town.text = v.town ?? '';
      _bio.text = v.bio ?? '';
      _consultFee.text = _fee(v.consultFee);
      _visitFee.text = _fee(v.visitFee);
      _province = zambiaProvinces.contains(v.province) ? v.province : null;
      _serves.addAll(v.servesProvinces.where(zambiaProvinces.contains));
      _species
        ..clear()
        ..addAll(v.species);
      _remote = v.offersRemote;
      _visits = v.offersVisits;
      _existingDoc = v.licenceDocPath;
      _agreed = true;
    } else {
      final name = s.fullName.trim();
      _displayName.text = name.isEmpty || name.toLowerCase().startsWith('dr') ? name : 'Dr $name';
      _phone.text = s.phone;
      _province = s.province;
    }
    MarketDb.i.wallet().then((w) {
      if (mounted) setState(() => _terms = w);
    }).catchError((Object _) {});
  }

  @override
  void dispose() {
    for (final c in [
      _displayName,
      _practice,
      _phone,
      _licence,
      _qualification,
      _town,
      _bio,
      _consultFee,
      _visitFee,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  static String _fee(double v) => v == v.truncateToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(2);

  double? _parseFee(String s) {
    final v = double.tryParse(s.trim().replaceAll(',', ''));
    if (v == null || v < 0 || v > 100000) return null;
    return v;
  }

  String? _opt(TextEditingController c) {
    final s = c.text.trim();
    return s.isEmpty ? null : s;
  }

  Future<void> _pickDoc(ImageSource source) async {
    final f = await ImagePicker().pickImage(source: source, maxWidth: 2000, imageQuality: 85);
    if (f == null) return;
    final bytes = await f.readAsBytes();
    final name = f.name.toLowerCase();
    setState(() {
      _docBytes = bytes;
      _docMime = name.endsWith('.png') ? 'image/png' : 'image/jpeg';
    });
  }

  Future<void> _save() async {
    setState(() => _error = null);
    if (!_key.currentState!.validate()) return;
    if (_province == null) {
      setState(() => _error = context.tr('vr_need_province'));
      return;
    }
    if (_species.isEmpty) {
      setState(() => _error = context.tr('vr_need_species'));
      return;
    }
    if (!_remote && !_visits) {
      setState(() => _error = context.tr('vr_need_service'));
      return;
    }
    if (_docBytes == null && _existingDoc == null) {
      setState(() => _error = context.tr('vr_need_doc'));
      return;
    }
    if (!_agreed) {
      setState(() => _error = context.tr('vr_need_agree'));
      return;
    }

    setState(() => _busy = true);
    try {
      String? docPath;
      if (_docBytes != null) {
        docPath = await MarketDb.i.uploadLicence(
          _docBytes!,
          mime: _docMime,
          ext: _docMime == 'image/png' ? 'png' : 'jpg',
        );
      }
      final values = <String, dynamic>{
        'display_name': _displayName.text.trim(),
        'practice_name': _opt(_practice),
        'phone': _phone.text.trim(),
        'licence_number': _licence.text.trim(),
        'qualification': _opt(_qualification),
        'bio': _opt(_bio),
        'province': _province,
        'town': _opt(_town),
        'serves_provinces': _serves.where((p) => p != _province).toList(),
        'species': _species.toList(),
        'offers_remote': _remote,
        'offers_visits': _visits,
        'consult_fee': _parseFee(_consultFee.text) ?? 0,
        'visit_fee': _parseFee(_visitFee.text) ?? 0,
      };
      if (docPath != null) values['licence_doc_path'] = docPath;

      // Read before saving: once the row exists, _editing is true.
      final creating = !_editing;
      final wasPending = _vet?.pending ?? false;
      if (creating) {
        await MarketDb.i.applyAsVet(values);
      } else {
        await MarketDb.i.updateVet(values);
      }
      await AppState.instance.refreshVet();
      if (!mounted) return;

      // The database puts the profile back to pending after a rejection or a
      // licence change; tell the vet it is waiting for review again.
      final nowPending = AppState.instance.vet?.pending ?? false;
      if (creating || (nowPending && !wasPending)) {
        await showNotice(
          context,
          title: context.tr(creating ? 'vr_sent' : 'vr_resubmitted'),
          message: context.tr('vr_sent_sub'),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(context.tr('vr_saved'))));
      }
      if (mounted) Navigator.pop(context);
    } catch (e) {
      debugPrint('Vet profile save failed: $e');
      if (mounted) setState(() => _error = friendlyError(e, context.tr('vr_save_fail')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _section(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(2, 22, 2, 10),
        child: Text(text, style: Theme.of(context).textTheme.titleMedium),
      );

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final terms = _terms;
    final v = _vet;
    return Scaffold(
      appBar: AppBar(title: Text(context.tr(_editing ? 'vr_edit_title' : 'vr_title'))),
      body: Form(
        key: _key,
        child: ListView(padding: const EdgeInsets.fromLTRB(20, 8, 20, 40), children: [
          if (v != null && v.rejected && v.reviewNote != null)
            Card(
              color: context.danger.withAlpha(24),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(context.tr('vr_rejected'), style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 4),
                  Text(v.reviewNote!),
                ]),
              ),
            )
          else if (!_editing)
            Text(context.tr('vr_intro'), style: t.bodyMedium?.copyWith(color: context.muted)),
          _section(context.tr('vr_sec_you')),
          TextFormField(
            controller: _displayName,
            textCapitalization: TextCapitalization.words,
            decoration: InputDecoration(labelText: context.tr('vr_display_name'), helperText: context.tr('vr_display_help')),
            validator: (s) => (s == null || s.trim().length < 2) ? context.tr('required') : null,
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _practice,
            textCapitalization: TextCapitalization.words,
            decoration: InputDecoration(labelText: context.tr('vr_practice')),
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _phone,
            keyboardType: TextInputType.phone,
            decoration: InputDecoration(labelText: context.tr('vr_phone'), helperText: context.tr('vr_phone_help')),
            validator: (s) => (s == null || s.replaceAll(RegExp(r'\D'), '').length < 9) ? context.tr('otp_bad_phone') : null,
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _bio,
            maxLines: 3,
            maxLength: 400,
            decoration: InputDecoration(labelText: context.tr('vr_bio')),
          ),
          _section(context.tr('vr_sec_licence')),
          TextFormField(
            controller: _licence,
            textCapitalization: TextCapitalization.characters,
            decoration: InputDecoration(labelText: context.tr('vr_licence'), helperText: context.tr('vr_licence_help')),
            validator: (s) => (s == null || s.trim().length < 3) ? context.tr('required') : null,
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _qualification,
            decoration: InputDecoration(labelText: context.tr('vr_qualification'), hintText: 'BVetMed, Diploma in Animal Health'),
          ),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text(context.tr('vr_doc'), style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                const SizedBox(height: 4),
                Text(context.tr('vr_doc_help'), style: t.bodySmall?.copyWith(color: context.muted)),
                const SizedBox(height: 10),
                if (_docBytes != null)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: Image.memory(_docBytes!, height: 160, fit: BoxFit.cover),
                  )
                else if (_existingDoc != null)
                  Row(children: [
                    Icon(Icons.check_circle, color: context.brand),
                    const SizedBox(width: 8),
                    Expanded(child: Text(context.tr('vr_doc_on_file'))),
                  ]),
                const SizedBox(height: 10),
                Row(children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _busy ? null : () => _pickDoc(ImageSource.camera),
                      icon: const Icon(Icons.photo_camera_outlined),
                      label: Text(context.tr('camera')),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _busy ? null : () => _pickDoc(ImageSource.gallery),
                      icon: const Icon(Icons.upload_outlined),
                      label: Text(context.tr('upload')),
                    ),
                  ),
                ]),
              ]),
            ),
          ),
          if (_editing && (v?.approved ?? false)) ...[
            const SizedBox(height: 8),
            Text(context.tr('vr_licence_recheck'), style: t.bodySmall?.copyWith(color: context.muted)),
          ],
          _section(context.tr('vr_sec_where')),
          DropdownButtonFormField<String>(
            value: _province,
            decoration: InputDecoration(labelText: context.tr('vr_base_province')),
            items: [for (final p in zambiaProvinces) DropdownMenuItem(value: p, child: Text(p))],
            validator: (p) => p == null ? context.tr('required') : null,
            onChanged: (p) => setState(() => _province = p),
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _town,
            textCapitalization: TextCapitalization.words,
            decoration: InputDecoration(labelText: context.tr('vr_town')),
          ),
          const SizedBox(height: 14),
          Text(context.tr('vr_animals'), style: t.labelLarge),
          const SizedBox(height: 6),
          Wrap(spacing: 8, runSpacing: 4, children: [
            for (final e in vetSpecies.entries)
              FilterChip(
                label: Text(context.tr(e.value)),
                selected: _species.contains(e.key),
                onSelected: (on) => setState(() => on ? _species.add(e.key) : _species.remove(e.key)),
              ),
          ]),
          _section(context.tr('vr_sec_services')),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _remote,
            title: Text(context.tr('vr_remote')),
            subtitle: Text(context.tr('vr_remote_sub')),
            onChanged: (on) => setState(() => _remote = on),
          ),
          if (_remote)
            TextFormField(
              controller: _consultFee,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(labelText: context.tr('vr_consult_fee'), prefixText: 'K '),
              validator: (s) => _remote && _parseFee(s ?? '') == null ? context.tr('vr_bad_fee') : null,
            ),
          const SizedBox(height: 8),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _visits,
            title: Text(context.tr('vr_visits')),
            subtitle: Text(context.tr('vr_visits_sub')),
            onChanged: (on) => setState(() => _visits = on),
          ),
          if (_visits) ...[
            TextFormField(
              controller: _visitFee,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(labelText: context.tr('vr_visit_fee'), prefixText: 'K '),
              validator: (s) => _visits && _parseFee(s ?? '') == null ? context.tr('vr_bad_fee') : null,
            ),
            const SizedBox(height: 12),
            Text(context.tr('vr_also_serve'), style: t.labelLarge),
            const SizedBox(height: 6),
            Wrap(spacing: 8, runSpacing: 4, children: [
              for (final p in zambiaProvinces.where((p) => p != _province))
                FilterChip(
                  label: Text(p),
                  selected: _serves.contains(p),
                  onSelected: (on) => setState(() => on ? _serves.add(p) : _serves.remove(p)),
                ),
            ]),
          ],
          const SizedBox(height: 20),
          Card(
            color: context.brand.withAlpha(18),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(context.tr('vr_terms_title'), style: t.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                const SizedBox(height: 6),
                Text(
                  context.tr('vr_terms', {
                    'rate': terms?.commissionLabel ?? '15%',
                    'limit': money(terms?.creditLimit ?? 200, terms?.currency),
                  }),
                  style: t.bodyMedium,
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: _agreed,
                  onChanged: (on) => setState(() => _agreed = on ?? false),
                  title: Text(context.tr('vr_agree')),
                ),
              ]),
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 14),
            Text(_error!, style: t.bodyMedium?.copyWith(color: Theme.of(context).colorScheme.error)),
          ],
          const SizedBox(height: 18),
          FilledButton(
            onPressed: _busy ? null : _save,
            child: _busy
                ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : Text(context.tr(_editing ? 'vr_save' : 'vr_submit')),
          ),
        ]),
      ),
    );
  }
}
