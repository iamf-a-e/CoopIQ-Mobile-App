import 'dart:convert';
import 'package:flutter/services.dart' show rootBundle;

/// App settings. Each value comes from the first of these that has it:
///
///   1. --dart-define / --dart-define-from-file (the Vercel build uses this)
///   2. config/env.json, bundled with the app, so a plain `flutter run` works
///   3. the default written below
///
/// config/env.json is not committed (copy config/env.example.json). It is
/// packed into the app, so it may only hold values that are safe to make
/// public: the Supabase URL and anon key are designed to be public. Never put
/// the Gemini key, the service_role key or any other secret in it.
class AppConfig {
  static const envAsset = 'config/env.json';

  static Map<String, dynamic> _file = const {};

  /// Reads config/env.json if it was bundled. Call once before using any value.
  static Future<void> load() async {
    try {
      final decoded = jsonDecode(await rootBundle.loadString(envAsset));
      if (decoded is Map) _file = Map<String, dynamic>.from(decoded);
    } catch (_) {
      _file = const {}; // no file, or not valid JSON: use defines and defaults
    }
  }

  static String _string(String key, String defined, String fallback) {
    if (defined.isNotEmpty) return defined;
    final v = _file[key];
    if (v != null && v.toString().trim().isNotEmpty) return v.toString().trim();
    return fallback;
  }

  static bool _flag(String key, String defined) {
    final v = defined.isNotEmpty ? defined : (_file[key]?.toString() ?? '');
    return v.trim().toLowerCase() == 'true';
  }

  // Compile-time values, empty unless passed with --dart-define.
  static const _url = String.fromEnvironment('SUPABASE_URL');
  static const _anonKey = String.fromEnvironment('SUPABASE_ANON_KEY');
  static const _redirect = String.fromEnvironment('AUTH_REDIRECT_URL');
  static const _whatsApp = String.fromEnvironment('AGROVET_WHATSAPP');
  static const _sms = String.fromEnvironment('SMS_CODES_ENABLED');
  static const _call = String.fromEnvironment('CALL_CODES_ENABLED');

  static String get supabaseUrl =>
      _string('SUPABASE_URL', _url, 'https://bpimmhuezwuiobctzygd.supabase.co');

  /// Empty when not set anywhere, so the app shows how to configure it.
  static String get supabaseAnonKey => _string('SUPABASE_ANON_KEY', _anonKey, '');

  static String get authRedirectUrl =>
      _string('AUTH_REDIRECT_URL', _redirect, 'https://www.urbanmunda.com/auth/confirm');

  static String get agrovetWhatsApp => _string('AGROVET_WHATSAPP', _whatsApp, '260000000000');

  /// Sign-in codes by text message and by phone call need a Twilio account and
  /// the send-sms-hook Edge Function (supabase/functions/send-sms-hook). Until
  /// those are set up, leave these off: tapping Text or Call then says it is
  /// not working yet, and people sign in with an email code. To switch them on,
  /// set "SMS_CODES_ENABLED": "true" and "CALL_CODES_ENABLED": "true".
  static bool get smsCodesEnabled => _flag('SMS_CODES_ENABLED', _sms);
  static bool get callCodesEnabled => _flag('CALL_CODES_ENABLED', _call);

  static const supportEmail = 'hello@coopiq.africa';
  static const languages = ['English', 'Nyanja', 'Bemba', 'Lozi', 'Tonga'];
  static const diagnosisBucket = 'diagnosis-images';
}
