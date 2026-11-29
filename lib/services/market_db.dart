import 'dart:typed_data';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../core/market.dart';

const vetDocsBucket = 'vet-documents';

/// Supabase calls for the vet marketplace and sign-in codes. The rules
/// (who may accept what, commission, wallet limits) live in the database
/// functions; this class only calls them.
class MarketDb {
  MarketDb._();
  static final i = MarketDb._();

  SupabaseClient get _c => Supabase.instance.client;
  String get uid => _c.auth.currentUser!.id;

  List<Map<String, dynamic>> _rows(dynamic res) =>
      res is List ? res.map((e) => Map<String, dynamic>.from(e as Map)).toList() : <Map<String, dynamic>>[];

  // ---- sign-in codes ----

  /// Tells the SMS hook whether to text or call this number with the next code.
  Future<void> setOtpChannel(String phone, {required bool voice}) async {
    await _c.rpc('set_otp_channel', params: {'p_phone': phone, 'p_channel': voice ? 'voice' : 'sms'});
  }

  // ---- the signed-in user's vet profile ----

  Future<VetProfile?> myVet() async {
    final r = await _c.from('vets').select().eq('id', uid).maybeSingle();
    return r == null ? null : VetProfile.fromRow(r);
  }

  Future<void> applyAsVet(Map<String, dynamic> values) async {
    await _c.from('vets').insert({...values, 'id': uid});
  }

  Future<void> updateVet(Map<String, dynamic> values) async {
    await _c.from('vets').update(values).eq('id', uid);
  }

  Future<void> setOnline(bool online) async {
    await _c.from('vets').update({'is_online': online}).eq('id', uid);
  }

  Future<String> uploadLicence(Uint8List bytes, {required String mime, required String ext}) async {
    final path = '$uid/licence-${DateTime.now().millisecondsSinceEpoch}.$ext';
    await _c.storage.from(vetDocsBucket).uploadBinary(path, bytes, fileOptions: FileOptions(contentType: mime));
    return path;
  }

  Future<String> licenceUrl(String path) => _c.storage.from(vetDocsBucket).createSignedUrl(path, 600);

  // ---- farmers ----

  Future<List<VetListing>> listVets({String? kind, String? province, String? species}) async {
    final res = await _c.rpc('list_vets', params: {
      'p_kind': kind,
      'p_province': province,
      'p_species': species,
    });
    return _rows(res).map(VetListing.fromRow).toList();
  }

  Future<List<FarmerRequest>> myRequests() async {
    final res = await _c.rpc('my_requests', params: {'p_limit': 30});
    return _rows(res).map(FarmerRequest.fromRow).toList();
  }

  Future<void> cancelRequest(String kind, String id) async {
    await _c.rpc('cancel_my_request', params: {'p_kind': kind, 'p_id': id});
  }

  Future<void> openToAllVets(String kind, String id) async {
    await _c.rpc('open_my_request', params: {'p_kind': kind, 'p_id': id});
  }

  Future<void> rateRequest(String kind, String id, int stars, String comment) async {
    await _c.rpc('rate_my_request', params: {
      'p_kind': kind,
      'p_id': id,
      'p_rating': stars,
      'p_comment': comment,
    });
  }

  // ---- vets ----

  Future<List<OpenRequest>> openRequests() async {
    final res = await _c.rpc('vet_open_requests');
    return _rows(res).map(OpenRequest.fromRow).toList();
  }

  Future<List<VetJob>> myJobs({required bool done}) async {
    final res = await _c.rpc('vet_my_jobs', params: {'p_done': done});
    return _rows(res).map(VetJob.fromRow).toList();
  }

  Future<void> accept(String kind, String id) async {
    await _c.rpc('vet_accept_request', params: {'p_kind': kind, 'p_id': id});
  }

  Future<void> decline(String kind, String id) async {
    await _c.rpc('vet_decline_request', params: {'p_kind': kind, 'p_id': id});
  }

  Future<void> release(String kind, String id) async {
    await _c.rpc('vet_release_request', params: {'p_kind': kind, 'p_id': id});
  }

  Future<void> scheduleVisit(String id, DateTime when) async {
    await _c.rpc('vet_schedule_visit', params: {'p_id': id, 'p_when': when.toUtc().toIso8601String()});
  }

  Future<void> complete(String kind, String id) async {
    await _c.rpc('vet_complete_request', params: {'p_kind': kind, 'p_id': id});
  }

  Future<WalletInfo> wallet() async {
    final res = await _c.rpc('my_wallet');
    return WalletInfo.fromJson(Map<String, dynamic>.from(res as Map));
  }

  Future<List<WalletEntry>> walletEntries() async {
    final rows = await _c
        .from('vet_wallet_entries')
        .select()
        .eq('vet_id', uid)
        .order('created_at', ascending: false)
        .limit(100);
    return rows.map(WalletEntry.fromRow).toList();
  }

  Future<List<Topup>> myTopups() async {
    final rows = await _c
        .from('vet_topups')
        .select()
        .eq('vet_id', uid)
        .order('created_at', ascending: false)
        .limit(20);
    return rows.map(Topup.fromRow).toList();
  }

  Future<void> submitTopup({required double amount, required String method, required String reference}) async {
    await _c.from('vet_topups').insert({
      'vet_id': uid,
      'amount': amount,
      'method': method,
      'reference': reference,
    });
  }

  // ---- admins ----

  Future<List<AdminVet>> adminVets({String? status}) async {
    final res = await _c.rpc('admin_list_vets', params: {'p_status': status});
    return _rows(res).map(AdminVet.fromRow).toList();
  }

  Future<void> reviewVet(String vetId, String status, String note) async {
    await _c.rpc('admin_review_vet', params: {'p_vet': vetId, 'p_status': status, 'p_note': note});
  }

  Future<void> setVetCommission(String vetId, double? rate) async {
    await _c.from('vets').update({'commission_rate': rate}).eq('id', vetId);
  }

  Future<List<Topup>> adminTopups({required bool pendingOnly}) async {
    var q = _c.from('vet_topups').select('*, vets(display_name, phone)');
    if (pendingOnly) q = q.eq('status', 'pending');
    final rows = await q.order('created_at', ascending: false).limit(100);
    return rows.map(Topup.fromRow).toList();
  }

  Future<void> reviewTopup(String id, {required bool approve, String note = ''}) async {
    await _c.rpc('admin_review_topup', params: {'p_id': id, 'p_approve': approve, 'p_note': note});
  }

  Future<void> adjustWallet(String vetId, double amount, String note) async {
    await _c.rpc('admin_adjust_wallet', params: {'p_vet': vetId, 'p_amount': amount, 'p_note': note});
  }

  Future<PlatformSettings> settings() async {
    final r = await _c.from('platform_settings').select().eq('id', true).single();
    return PlatformSettings.fromRow(r);
  }

  Future<void> saveSettings({
    required double commissionRate,
    required double creditLimit,
    required String currency,
    required String topupInstructions,
  }) async {
    await _c.from('platform_settings').update({
      'commission_rate': commissionRate,
      'credit_limit': creditLimit,
      'currency': currency,
      'topup_instructions': topupInstructions,
    }).eq('id', true);
  }
}

/// Turns errors into a sentence for the person. Messages raised by our own
/// database functions are written for people already, so they pass through.
String friendlyError(Object e, String fallback) {
  if (e is PostgrestException) {
    final m = e.message;
    if (m.contains('vet_topups_reference_idx')) return 'That transaction ID was already sent.';
    if (m.contains('vets_pkey')) return 'You have already applied. Pull down to refresh.';
    if (e.code == 'P0001') return m;
    return fallback;
  }
  if (e is AuthException) return e.message;
  return fallback;
}
