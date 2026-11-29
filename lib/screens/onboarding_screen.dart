import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../core/app_state.dart';
import '../core/market.dart';
import '../core/settings.dart';
import '../core/theme.dart';
import 'coop_logo.dart';

/// First run after signing in with a code: we only have a phone number or an
/// email, so ask for a name, whether they are a farmer or a vet, and where
/// the farm or practice is. Vets go on to the registration form.
class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key});
  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  final _key = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _email = TextEditingController();
  String? _province;
  bool _vet = false;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final s = AppState.instance;
    _province = s.province;
    // Older accounts already have a name: show it so they only confirm it.
    final meta = Supabase.instance.client.auth.currentUser?.userMetadata;
    _name.text = s.fullName.trim().isNotEmpty ? s.fullName.trim() : (meta?['full_name'] ?? '').toString().trim();
  }

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    super.dispose();
  }

  bool get _signedInByPhone {
    final u = Supabase.instance.client.auth.currentUser;
    return (u?.email ?? '').isEmpty;
  }

  Future<void> _save() async {
    if (!_key.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await AppState.instance.completeOnboarding(
        name: _name.text.trim(),
        province: _province,
        email: _signedInByPhone ? _email.text.trim() : null,
        wantsVet: _vet,
      );
      // AuthGate now shows the app.
    } catch (_) {
      if (mounted) setState(() => _error = context.tr('err_generic'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _roleCard(bool vet, IconData icon, String title, String sub) {
    final selected = _vet == vet;
    final scheme = Theme.of(context).colorScheme;
    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: selected ? scheme.primary : context.lineColor, width: selected ? 2 : 1),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => setState(() => _vet = vet),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Icon(icon, color: context.brand, size: 28),
              const Spacer(),
              Icon(selected ? Icons.check_circle : Icons.circle_outlined,
                  color: selected ? scheme.primary : context.muted),
            ]),
            const SizedBox(height: 10),
            Text(title, style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Text(sub, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: context.muted)),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Form(
                key: _key,
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  const Center(child: CoopLogo(height: 64)),
                  const SizedBox(height: 22),
                  Text(context.tr('ob_title'), style: t.titleLarge),
                  const SizedBox(height: 6),
                  Text(context.tr('ob_sub'), style: t.bodyMedium?.copyWith(color: context.muted)),
                  const SizedBox(height: 20),
                  TextFormField(
                    controller: _name,
                    textCapitalization: TextCapitalization.words,
                    autofillHints: const [AutofillHints.name],
                    decoration: InputDecoration(labelText: context.tr('full_name')),
                    validator: (v) => (v == null || v.trim().length < 2) ? context.tr('required') : null,
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    value: _province,
                    decoration: InputDecoration(labelText: context.tr('province')),
                    items: [
                      for (final p in zambiaProvinces) DropdownMenuItem(value: p, child: Text(p)),
                    ],
                    onChanged: (v) => setState(() => _province = v),
                  ),
                  if (_signedInByPhone) ...[
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _email,
                      keyboardType: TextInputType.emailAddress,
                      autocorrect: false,
                      decoration: InputDecoration(
                        labelText: context.tr('ob_email_optional'),
                        helperText: context.tr('ob_email_help'),
                      ),
                      validator: (v) {
                        final s = (v ?? '').trim();
                        if (s.isEmpty) return null;
                        return RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(s) ? null : context.tr('valid_email');
                      },
                    ),
                  ],
                  const SizedBox(height: 22),
                  Text(context.tr('ob_role'), style: t.labelLarge),
                  const SizedBox(height: 10),
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Expanded(
                      child: _roleCard(false, Icons.agriculture_outlined, context.tr('ob_farmer'), context.tr('ob_farmer_sub')),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: _roleCard(true, Icons.medical_services_outlined, context.tr('ob_vet'), context.tr('ob_vet_sub')),
                    ),
                  ]),
                  if (_error != null) ...[
                    const SizedBox(height: 14),
                    Text(_error!, style: t.bodyMedium?.copyWith(color: Theme.of(context).colorScheme.error)),
                  ],
                  const SizedBox(height: 24),
                  FilledButton(
                    onPressed: _busy ? null : _save,
                    child: _busy
                        ? const SizedBox(
                            width: 22,
                            height: 22,
                            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                        : Text(context.tr(_vet ? 'ob_continue_vet' : 'ob_continue')),
                  ),
                  const SizedBox(height: 8),
                  TextButton(
                    onPressed: _busy ? null : () => Supabase.instance.client.auth.signOut(),
                    child: Text(context.tr('sign_out')),
                  ),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
