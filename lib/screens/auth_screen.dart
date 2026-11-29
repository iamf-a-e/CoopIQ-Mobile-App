import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../core/config.dart';
import '../core/notify.dart';
import '../core/settings.dart';
import '../core/theme.dart';
import '../services/db.dart';
import '../services/market_db.dart';
import 'coop_logo.dart';

/// Where the password-reset email link opens the app. This must also be added
/// under Authentication > URL Configuration > Redirect URLs in Supabase, and
/// to the Android manifest and iOS Info.plist (see the setup notes).
const resetRedirect = 'coopiq://reset-password';

/// How the one-time code reaches the person.
enum OtpVia { sms, call, email }

enum _Step { contact, code, password }

class _Country {
  final String dial, name;
  const _Country(this.dial, this.name);
}

const _countries = [
  _Country('260', 'Zambia'),
  _Country('263', 'Zimbabwe'),
  _Country('265', 'Malawi'),
  _Country('267', 'Botswana'),
  _Country('264', 'Namibia'),
  _Country('258', 'Mozambique'),
  _Country('244', 'Angola'),
  _Country('243', 'DR Congo'),
  _Country('255', 'Tanzania'),
  _Country('254', 'Kenya'),
  _Country('256', 'Uganda'),
  _Country('27', 'South Africa'),
];

/// "+260971234567" from "0971 234 567", "971234567", "260971234567" or
/// "+260 97...". Returns null when it cannot be a phone number.
String? toE164(String dial, String input) {
  var s = input.replaceAll(RegExp(r'[\s\-().]'), '');
  if (s.isEmpty) return null;
  if (s.startsWith('+')) {
    s = s.substring(1);
  } else if (s.startsWith('00')) {
    s = s.substring(2);
  } else {
    if (s.startsWith('0')) s = s.substring(1);
    final hasCode = s.startsWith(dial) && s.length >= dial.length + 8;
    if (!hasCode) s = '$dial$s';
  }
  if (!RegExp(r'^[1-9]\d{7,14}$').hasMatch(s)) return null;
  return '+$s';
}

bool _looksLikeEmail(String s) => RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(s);

/// Whether this way of sending codes is switched on (see AppConfig).
bool _works(OtpVia v) => switch (v) {
      OtpVia.sms => AppConfig.smsCodesEnabled,
      OtpVia.call => AppConfig.callCodesEnabled,
      OtpVia.email => true,
    };

/// The first phone option that works, or null if neither text nor call does.
OtpVia? get _phoneVia => AppConfig.smsCodesEnabled
    ? OtpVia.sms
    : (AppConfig.callCodesEnabled ? OtpVia.call : null);

/// Where the method picker starts: text if it works, otherwise email.
OtpVia get _startVia => _phoneVia ?? OtpVia.email;

/// Sign in or sign up. The main way in is a one-time code sent by SMS, by a
/// phone call or by email. New accounts are created on the first code, and
/// the app asks for a name afterwards. Email and password still works for
/// accounts made before codes existed.
class AuthScreen extends StatefulWidget {
  const AuthScreen({super.key});
  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  _Step _step = _Step.contact;
  OtpVia _via = _startVia;
  String _dial = '260';
  final _phoneCtl = TextEditingController();
  final _emailCtl = TextEditingController();
  final _codeCtl = TextEditingController();

  /// The phone number (+260...) or email address the last code went to.
  String? _target;
  bool _busy = false;
  String? _msg;
  bool _isError = true;

  // Supabase allows one code per number or address every 60 seconds.
  int _cooldown = 0;
  Timer? _timer;

  // Email and password mode.
  final _pwKey = GlobalKey<FormState>();
  final _pass = TextEditingController();
  final _name = TextEditingController();
  final _phone = TextEditingController();
  bool _signUp = false;
  String? _pendingEmail;

  GoTrueClient get _auth => Supabase.instance.client.auth;

  @override
  void dispose() {
    _timer?.cancel();
    _phoneCtl.dispose();
    _emailCtl.dispose();
    _codeCtl.dispose();
    _pass.dispose();
    _name.dispose();
    _phone.dispose();
    super.dispose();
  }

  void _show(String msg, {bool error = true}) {
    if (!mounted) return;
    setState(() {
      _msg = msg;
      _isError = error;
    });
  }

  void _startCooldown() {
    _timer?.cancel();
    setState(() => _cooldown = 60);
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      setState(() => _cooldown = _cooldown > 0 ? _cooldown - 1 : 0);
      if (_cooldown == 0) t.cancel();
    });
  }

  String _authMessage(AuthException e) {
    debugPrint('Auth error ${e.statusCode}: ${e.message}');
    final m = e.message.toLowerCase();
    // The server could not send the email or SMS, for example because its
    // email settings are wrong. The details are in Supabase's Auth logs.
    if (m.contains('error sending') || m.contains('unexpected_failure')) {
      return context.tr(_via == OtpVia.email ? 'otp_email_fail' : 'otp_sms_fail');
    }
    if (e.statusCode == '429' || m.contains('only request this after') || m.contains('rate limit')) {
      return context.tr('otp_wait');
    }
    if (m.contains('phone') && (m.contains('provider') || m.contains('disabled') || m.contains('unsupported'))) {
      return context.tr('otp_phone_off');
    }
    if (m.contains('expired') || m.contains('invalid') || m.contains('token')) {
      return context.tr('otp_wrong');
    }
    return e.message;
  }

  /// Text and call codes are not set up yet: say so instead of trying.
  Future<void> _notWorkingYet(OtpVia v) => showNotice(
        context,
        title: context.tr(v == OtpVia.call ? 'otp_call_soon_title' : 'otp_sms_soon_title'),
        message: context.tr('otp_soon_body'),
      );

  void _pick(OtpVia v) {
    if (!_works(v)) {
      _notWorkingYet(v);
      return; // stay on the option that works
    }
    setState(() {
      _via = v;
      _msg = null;
    });
  }

  /// Asks Supabase Auth for a code. For phone codes we first record whether
  /// to text or call, which the send-sms-hook Edge Function reads.
  Future<void> _send({OtpVia? via}) async {
    final v = via ?? _via;
    if (!_works(v)) {
      await _notWorkingYet(v);
      return;
    }
    final String target;
    if (v == OtpVia.email) {
      final email = _emailCtl.text.trim();
      if (!_looksLikeEmail(email)) {
        _show(context.tr('valid_email'));
        return;
      }
      target = email;
    } else {
      final phone = toE164(_dial, _phoneCtl.text);
      if (phone == null) {
        _show(context.tr('otp_bad_phone'));
        return;
      }
      target = phone;
    }

    setState(() {
      _busy = true;
      _msg = null;
    });
    try {
      final meta = {'language': Settings.instance.langName};
      if (v == OtpVia.email) {
        await _auth.signInWithOtp(
          email: target,
          shouldCreateUser: true,
          data: meta,
          emailRedirectTo: AppConfig.authRedirectUrl,
        );
      } else {
        try {
          await MarketDb.i.setOtpChannel(target, voice: v == OtpVia.call);
        } catch (e) {
          // Without the choice on record the hook sends an SMS, which still works.
          debugPrint('Could not record the code delivery choice: $e');
        }
        await _auth.signInWithOtp(phone: target, shouldCreateUser: true, data: meta);
      }
      if (!mounted) return;
      setState(() {
        _via = v;
        _target = target;
        _step = _Step.code;
        _codeCtl.clear();
        _msg = null;
      });
      _startCooldown();
    } on AuthException catch (e) {
      _show(_authMessage(e));
    } catch (_) {
      _show(context.tr('err_generic'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _verify() async {
    final code = _codeCtl.text.trim();
    if (code.length < 6 || _busy) return;
    setState(() {
      _busy = true;
      _msg = null;
    });
    try {
      if (_via == OtpVia.email) {
        await _auth.verifyOTP(email: _target, token: code, type: OtpType.email);
      } else {
        await _auth.verifyOTP(phone: _target, token: code, type: OtpType.sms);
      }
      // AuthGate takes over as soon as the session starts.
    } on AuthException catch (e) {
      _show(_authMessage(e));
    } catch (_) {
      _show(context.tr('err_generic'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _back({OtpVia? via}) {
    _timer?.cancel();
    setState(() {
      _step = _Step.contact;
      if (via != null) _via = via;
      _cooldown = 0;
      _msg = null;
    });
  }

  // ---------------------------------------------------------------- password

  Future<void> _submitPassword() async {
    if (!_pwKey.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _msg = null;
    });
    try {
      final email = _emailCtl.text.trim();
      if (_signUp) {
        final started = await Db.i.signUp(email, _pass.text, {
          'full_name': _name.text.trim(),
          'phone': _phone.text.trim(),
          'language': Settings.instance.langName,
        });
        if (!started && mounted) {
          setState(() {
            _signUp = false;
            _isError = false;
            _pendingEmail = email;
            _msg = context.tr('account_created');
          });
        }
      } else {
        await Db.i.signIn(email, _pass.text);
      }
    } on AuthException catch (e) {
      if (mounted) {
        setState(() {
          _isError = true;
          _msg = e.message;
          if (e.message.toLowerCase().contains('not confirmed')) _pendingEmail = _emailCtl.text.trim();
        });
      }
    } catch (_) {
      _show(context.tr('err_generic'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _resendConfirmation() async {
    final email = _pendingEmail;
    if (email == null) return;
    setState(() => _busy = true);
    try {
      await Db.i.resendConfirmation(email);
      _show(context.tr('resent', {'email': email}), error: false);
    } on AuthException catch (e) {
      _show(e.message);
    } catch (_) {
      _show(context.tr('err_email'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Sends a password reset email to the address typed in the email box.
  Future<void> _forgot() async {
    final email = _emailCtl.text.trim();
    if (!email.contains('@')) {
      _show(context.tr('enter_email_first'));
      return;
    }
    setState(() {
      _busy = true;
      _msg = null;
    });
    try {
      await _auth.resetPasswordForEmail(email, redirectTo: resetRedirect);
      // Same message whether or not the account exists, so nobody can probe for accounts.
      _show(context.tr('reset_sent', {'email': email}), error: false);
    } on AuthException catch (e) {
      _show(e.message);
    } catch (_) {
      _show(context.tr('err_email'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ------------------------------------------------------------------- build

  ButtonStyle get _linkStyle => TextButton.styleFrom(
        foregroundColor: context.link,
        textStyle: const TextStyle(fontWeight: FontWeight.w700),
      );

  Widget _spinner() => const SizedBox(
        width: 22,
        height: 22,
        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
      );

  Widget _message() {
    if (_msg == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Text(
        _msg!,
        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: _isError ? Theme.of(context).colorScheme.error : context.brand,
            ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final Widget body;
    switch (_step) {
      case _Step.contact:
        body = _contactStep(t);
        break;
      case _Step.code:
        body = _codeStep(t);
        break;
      case _Step.password:
        body = _passwordStep(t);
        break;
    }
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                const Center(child: CoopLogo(height: 88)),
                const SizedBox(height: 10),
                Text(
                  context.tr('hero_title'),
                  textAlign: TextAlign.center,
                  style: t.bodyMedium?.copyWith(color: context.muted),
                ),
                const SizedBox(height: 28),
                body,
              ]),
            ),
          ),
        ),
      ),
    );
  }

  Widget _contactStep(TextTheme t) {
    final phone = _via != OtpVia.email;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(context.tr('otp_title'), style: t.titleLarge),
      const SizedBox(height: 6),
      Text(context.tr('otp_subtitle'), style: t.bodyMedium?.copyWith(color: context.muted)),
      const SizedBox(height: 18),
      Text(context.tr('otp_how'), style: t.labelLarge),
      const SizedBox(height: 8),
      SegmentedButton<OtpVia>(
        showSelectedIcon: false,
        segments: [
          ButtonSegment(value: OtpVia.sms, icon: const Icon(Icons.sms_outlined), label: Text(context.tr('otp_via_sms'))),
          ButtonSegment(value: OtpVia.call, icon: const Icon(Icons.phone_in_talk_outlined), label: Text(context.tr('otp_via_call'))),
          ButtonSegment(value: OtpVia.email, icon: const Icon(Icons.mail_outline), label: Text(context.tr('otp_via_email'))),
        ],
        selected: {_via},
        onSelectionChanged: _busy ? null : (v) => _pick(v.first),
      ),
      const SizedBox(height: 16),
      if (phone)
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(
            width: 112,
            child: DropdownButtonFormField<String>(
              value: _dial,
              isExpanded: true,
              decoration: InputDecoration(labelText: context.tr('otp_country')),
              selectedItemBuilder: (_) => [
                for (final c in _countries) Align(alignment: Alignment.centerLeft, child: Text('+${c.dial}')),
              ],
              items: [
                for (final c in _countries) DropdownMenuItem(value: c.dial, child: Text('+${c.dial}  ${c.name}')),
              ],
              onChanged: (v) => setState(() => _dial = v ?? '260'),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: TextField(
              controller: _phoneCtl,
              keyboardType: TextInputType.phone,
              autofillHints: const [AutofillHints.telephoneNumber],
              decoration: InputDecoration(labelText: context.tr('phone_number'), hintText: '097 123 4567'),
              onSubmitted: (_) => _send(),
            ),
          ),
        ])
      else
        TextField(
          controller: _emailCtl,
          keyboardType: TextInputType.emailAddress,
          autocorrect: false,
          autofillHints: const [AutofillHints.email],
          decoration: InputDecoration(labelText: context.tr('email')),
          onSubmitted: (_) => _send(),
        ),
      const SizedBox(height: 8),
      Text(
        context.tr(_via == OtpVia.call ? 'otp_call_note' : (_via == OtpVia.sms ? 'otp_sms_note' : 'otp_email_note')),
        style: t.bodySmall?.copyWith(color: context.muted),
      ),
      _message(),
      const SizedBox(height: 18),
      FilledButton.icon(
        onPressed: _busy ? null : () => _send(),
        icon: _busy ? _spinner() : Icon(_via == OtpVia.call ? Icons.phone_callback_outlined : Icons.send_outlined),
        label: Text(context.tr(_via == OtpVia.call ? 'otp_call_me' : 'otp_send')),
      ),
      const SizedBox(height: 20),
      Row(children: [
        const Expanded(child: Divider()),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Text(context.tr('or'), style: t.bodySmall?.copyWith(color: context.muted)),
        ),
        const Expanded(child: Divider()),
      ]),
      const SizedBox(height: 8),
      TextButton(
        style: _linkStyle,
        onPressed: _busy
            ? null
            : () => setState(() {
                  _step = _Step.password;
                  _msg = null;
                }),
        child: Text(context.tr('otp_use_password')),
      ),
    ]);
  }

  Widget _codeStep(TextTheme t) {
    final phone = _via != OtpVia.email;
    final sentKey = switch (_via) {
      OtpVia.sms => 'otp_sent_sms',
      OtpVia.call => 'otp_sent_call',
      OtpVia.email => 'otp_sent_email',
    };
    final wait = _cooldown > 0;
    final waitText = '0:${_cooldown.toString().padLeft(2, '0')}';
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(context.tr('otp_enter'), style: t.titleLarge),
      const SizedBox(height: 6),
      Text(context.tr(sentKey, {'to': _target ?? ''}), style: t.bodyMedium?.copyWith(color: context.muted)),
      const SizedBox(height: 20),
      TextField(
        controller: _codeCtl,
        autofocus: true,
        keyboardType: TextInputType.number,
        textAlign: TextAlign.center,
        maxLength: 10,
        autofillHints: const [AutofillHints.oneTimeCode],
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        style: t.headlineMedium?.copyWith(letterSpacing: 10, fontWeight: FontWeight.w700),
        decoration: const InputDecoration(counterText: '', hintText: '------'),
        onChanged: (v) {
          if (v.length == 6) _verify();
        },
        onSubmitted: (_) => _verify(),
      ),
      _message(),
      const SizedBox(height: 16),
      FilledButton(
        onPressed: _busy ? null : _verify,
        child: _busy ? _spinner() : Text(context.tr('otp_verify')),
      ),
      const SizedBox(height: 10),
      TextButton(
        style: _linkStyle,
        onPressed: (_busy || wait) ? null : () => _send(),
        child: Text(wait ? context.tr('otp_resend_in', {'time': waitText}) : context.tr('otp_resend')),
      ),
      const SizedBox(height: 14),
      Text(context.tr('otp_no_code'), textAlign: TextAlign.center, style: t.labelLarge),
      const SizedBox(height: 8),
      if (phone) ...[
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
          onPressed: (_busy || wait) ? null : () => _send(via: _via == OtpVia.sms ? OtpVia.call : OtpVia.sms),
          icon: Icon(_via == OtpVia.sms ? Icons.phone_in_talk_outlined : Icons.sms_outlined),
          label: Text(context.tr(_via == OtpVia.sms ? 'otp_try_call' : 'otp_try_sms')),
        ),
        const SizedBox(height: 8),
      ],
      // From an email code, offer the phone only if text or call works.
      if (phone || _phoneVia != null)
        OutlinedButton.icon(
          style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48)),
          onPressed: _busy ? null : () => _back(via: phone ? OtpVia.email : _phoneVia),
          icon: Icon(phone ? Icons.mail_outline : Icons.phone_android),
          label: Text(context.tr(phone ? 'otp_try_email' : 'otp_try_phone')),
        ),
      const SizedBox(height: 8),
      TextButton(
        style: _linkStyle,
        onPressed: _busy ? null : () => _back(),
        child: Text(context.tr(phone ? 'otp_change_number' : 'otp_change_email')),
      ),
    ]);
  }

  Widget _passwordStep(TextTheme t) {
    return Form(
      key: _pwKey,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(_signUp ? context.tr('create_account_title') : context.tr('welcome_back'), style: t.titleLarge),
        const SizedBox(height: 16),
        if (_signUp) ...[
          TextFormField(
            controller: _name,
            textCapitalization: TextCapitalization.words,
            decoration: InputDecoration(labelText: context.tr('full_name')),
            validator: (v) => (v == null || v.trim().isEmpty) ? context.tr('required') : null,
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _phone,
            keyboardType: TextInputType.phone,
            decoration: InputDecoration(labelText: context.tr('phone_number')),
          ),
          const SizedBox(height: 12),
        ],
        TextFormField(
          controller: _emailCtl,
          keyboardType: TextInputType.emailAddress,
          autocorrect: false,
          decoration: InputDecoration(labelText: context.tr('email')),
          validator: (v) => (v == null || !v.contains('@')) ? context.tr('valid_email') : null,
        ),
        const SizedBox(height: 12),
        TextFormField(
          controller: _pass,
          obscureText: true,
          decoration: InputDecoration(labelText: context.tr('password')),
          validator: (v) => (v == null || v.length < 6) ? context.tr('pass_min') : null,
          onFieldSubmitted: (_) => _submitPassword(),
        ),
        if (!_signUp)
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              style: _linkStyle,
              onPressed: _busy ? null : _forgot,
              child: Text(context.tr('forgot_password')),
            ),
          ),
        _message(),
        if (_pendingEmail != null)
          TextButton(
            style: _linkStyle,
            onPressed: _busy ? null : _resendConfirmation,
            child: Text(context.tr('resend_confirm')),
          ),
        const SizedBox(height: 18),
        FilledButton(
          onPressed: _busy ? null : _submitPassword,
          child: _busy ? _spinner() : Text(_signUp ? context.tr('create_account') : context.tr('sign_in')),
        ),
        const SizedBox(height: 8),
        TextButton(
          style: _linkStyle,
          onPressed: _busy
              ? null
              : () => setState(() {
                    _signUp = !_signUp;
                    _msg = null;
                  }),
          child: Text(_signUp ? context.tr('have_account') : context.tr('new_here')),
        ),
        TextButton(
          style: _linkStyle,
          onPressed: _busy ? null : () => _back(via: _startVia),
          child: Text(context.tr('otp_use_code')),
        ),
      ]),
    );
  }
}
