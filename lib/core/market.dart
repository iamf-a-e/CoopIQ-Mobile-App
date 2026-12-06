/// Models and helpers for the vet marketplace: vets, requests, jobs and the
/// vet wallet. Rows come from the tables and functions in
/// supabase/migrations/20261129000100_vet_marketplace.sql.
library;

import 'settings.dart';
import 'strings.dart';

/// Text in the person's chosen language, for helpers that have no context.
String _t(String key, [Map<String, String>? args]) => Strings.lookup(Settings.instance.lang, key, args);

/// Zambia's ten provinces. Vets say which ones they cover for farm visits and
/// farmers say where the farm is.
const zambiaProvinces = [
  'Central',
  'Copperbelt',
  'Eastern',
  'Luapula',
  'Lusaka',
  'Muchinga',
  'North-Western',
  'Northern',
  'Southern',
  'Western',
];

/// Animals a vet works with. Database value -> translation key.
const vetSpecies = {
  'poultry': 'sp_poultry',
  'cattle': 'sp_cattle',
  'goats_sheep': 'sp_goats_sheep',
  'pigs': 'sp_pigs',
};

/// Ways a vet can pay CoopIQ for a wallet top-up. Database value -> brand
/// name, or a translation key for the ones that are not brands.
const topupMethods = {
  'mtn_momo': 'MTN MoMo',
  'airtel_money': 'Airtel Money',
  'zamtel_kwacha': 'Zamtel Kwacha',
  'bank': 'topup_bank',
  'cash': 'topup_cash',
  'other': 'topup_other',
};

String topupMethodLabel(String method) {
  final v = topupMethods[method] ?? method;
  return v.startsWith('topup_') ? _t(v) : v;
}

double? _num(dynamic v) {
  if (v == null) return null;
  if (v is num) return v.toDouble();
  return double.tryParse(v.toString());
}

int? _int(dynamic v) {
  if (v == null) return null;
  if (v is int) return v;
  if (v is num) return v.toInt();
  return int.tryParse(v.toString());
}

DateTime? _ts(dynamic v) {
  if (v == null) return null;
  return DateTime.tryParse(v.toString())?.toLocal();
}

/// Date columns ("2026-12-01") as a local calendar date.
DateTime? _date(dynamic v) {
  if (v == null) return null;
  final s = v.toString();
  if (s.length < 10) return null;
  final d = DateTime.tryParse(s.substring(0, 10));
  return d == null ? null : DateTime(d.year, d.month, d.day);
}

String? _str(dynamic v) {
  if (v == null) return null;
  final s = v.toString();
  return s.isEmpty ? null : s;
}

List<String> _strs(dynamic v) => v is List ? v.map((e) => e.toString()).toList() : const <String>[];

/// K150, K22.50, -K215 for kwacha. Other currencies as "USD 150".
String money(double? amount, [String? currency]) {
  if (amount == null) return '';
  final cur = (currency == null || currency.isEmpty) ? 'ZMW' : currency;
  final negative = amount < 0;
  final a = amount.abs();
  final fixed = a == a.truncateToDouble() ? a.toStringAsFixed(0) : a.toStringAsFixed(2);
  final dot = fixed.indexOf('.');
  final whole = dot == -1 ? fixed : fixed.substring(0, dot);
  final cents = dot == -1 ? '' : fixed.substring(dot);
  final grouped = StringBuffer();
  for (var i = 0; i < whole.length; i++) {
    if (i > 0 && (whole.length - i) % 3 == 0) grouped.write(',');
    grouped.write(whole[i]);
  }
  final symbol = cur == 'ZMW' ? 'K' : '$cur ';
  return '${negative ? '-' : ''}$symbol$grouped$cents';
}

const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// "Tue 3 Dec" in English. Other languages get "3/12/2026", the same numeric
/// style the app uses elsewhere, rather than English day and month names.
String shortDate(DateTime d) => Settings.instance.lang == 'en'
    ? '${_days[d.weekday - 1]} ${d.day} ${_months[d.month - 1]}'
    : '${d.day}/${d.month}/${d.year}';

/// "Tue 3 Dec, 14:30"
String shortDateTime(DateTime d) =>
    '${shortDate(d)}, ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

/// "5 min ago", "3 h ago", "2 d ago", in the chosen language.
String timeAgo(DateTime t) {
  final d = DateTime.now().difference(t);
  if (d.inMinutes < 1) return _t('time_now');
  if (d.inMinutes < 60) return _t('time_min_ago', {'n': '${d.inMinutes}'});
  if (d.inHours < 24) return _t('time_h_ago', {'n': '${d.inHours}'});
  if (d.inDays < 30) return _t('time_d_ago', {'n': '${d.inDays}'});
  return shortDate(t);
}

/// Phone number in the form wa.me and tel: links expect, digits only.
/// Local Zambian numbers (0977...) get the 260 country code.
String phoneDigits(String phone, {String defaultCountry = '260'}) {
  var d = phone.replaceAll(RegExp(r'\D'), '');
  if (d.startsWith('00')) d = d.substring(2);
  if (d.startsWith('0')) d = '$defaultCountry${d.substring(1)}';
  if (d.length <= 9) d = '$defaultCountry$d';
  return d;
}

String initialsOf(String name) {
  final parts = name
      .replaceAll(RegExp(r'^(dr\.?|doctor)\s+', caseSensitive: false), '')
      .trim()
      .split(RegExp(r'\s+'))
      .where((p) => p.isNotEmpty)
      .toList();
  if (parts.isEmpty) return '?';
  if (parts.length == 1) return parts.first[0].toUpperCase();
  return (parts.first[0] + parts.last[0]).toUpperCase();
}

/// The signed-in user's own row in public.vets.
class VetProfile {
  final String id, displayName, phone, licenceNumber, province, status;
  final String? practiceName, licenceDocPath, qualification, bio, town, reviewNote;
  final List<String> servesProvinces, species;
  final bool offersRemote, offersVisits, isOnline;
  final double consultFee, visitFee;
  final double? commissionRate;
  final int ratingCount;
  final double? rating;

  const VetProfile({
    required this.id,
    required this.displayName,
    required this.phone,
    required this.licenceNumber,
    required this.province,
    required this.status,
    this.practiceName,
    this.licenceDocPath,
    this.qualification,
    this.bio,
    this.town,
    this.reviewNote,
    required this.servesProvinces,
    required this.species,
    required this.offersRemote,
    required this.offersVisits,
    required this.isOnline,
    required this.consultFee,
    required this.visitFee,
    this.commissionRate,
    required this.ratingCount,
    this.rating,
  });

  bool get approved => status == 'approved';
  bool get pending => status == 'pending';
  bool get rejected => status == 'rejected';
  bool get suspended => status == 'suspended';

  factory VetProfile.fromRow(Map<String, dynamic> r) {
    final count = _int(r['rating_count']) ?? 0;
    final sum = _int(r['rating_sum']) ?? 0;
    return VetProfile(
      id: r['id'].toString(),
      displayName: (r['display_name'] ?? '').toString(),
      phone: (r['phone'] ?? '').toString(),
      licenceNumber: (r['licence_number'] ?? '').toString(),
      province: (r['province'] ?? '').toString(),
      status: (r['status'] ?? 'pending').toString(),
      practiceName: _str(r['practice_name']),
      licenceDocPath: _str(r['licence_doc_path']),
      qualification: _str(r['qualification']),
      bio: _str(r['bio']),
      town: _str(r['town']),
      reviewNote: _str(r['review_note']),
      servesProvinces: _strs(r['serves_provinces']),
      species: _strs(r['species']),
      offersRemote: r['offers_remote'] != false,
      offersVisits: r['offers_visits'] != false,
      isOnline: r['is_online'] == true,
      consultFee: _num(r['consult_fee']) ?? 0,
      visitFee: _num(r['visit_fee']) ?? 0,
      commissionRate: _num(r['commission_rate']),
      ratingCount: count,
      rating: count > 0 ? sum / count : null,
    );
  }
}

/// A vet as farmers see them in the directory (list_vets).
class VetListing {
  final String id, displayName, province, currency;
  final String? practiceName, qualification, bio, town;
  final List<String> servesProvinces, species;
  final bool offersRemote, offersVisits, isOnline, available;
  final double consultFee, visitFee;
  final double? rating;
  final int ratingCount;

  const VetListing({
    required this.id,
    required this.displayName,
    required this.province,
    required this.currency,
    this.practiceName,
    this.qualification,
    this.bio,
    this.town,
    required this.servesProvinces,
    required this.species,
    required this.offersRemote,
    required this.offersVisits,
    required this.isOnline,
    required this.available,
    required this.consultFee,
    required this.visitFee,
    this.rating,
    required this.ratingCount,
  });

  double feeFor({required bool visit}) => visit ? visitFee : consultFee;
  bool offers({required bool visit}) => visit ? offersVisits : offersRemote;
  String get place => town == null ? province : '$town, $province';

  factory VetListing.fromRow(Map<String, dynamic> r) => VetListing(
        id: r['id'].toString(),
        displayName: (r['display_name'] ?? '').toString(),
        province: (r['province'] ?? '').toString(),
        currency: (r['currency'] ?? 'ZMW').toString(),
        practiceName: _str(r['practice_name']),
        qualification: _str(r['qualification']),
        bio: _str(r['bio']),
        town: _str(r['town']),
        servesProvinces: _strs(r['serves_provinces']),
        species: _strs(r['species']),
        offersRemote: r['offers_remote'] == true,
        offersVisits: r['offers_visits'] == true,
        isOnline: r['is_online'] == true,
        available: r['available'] == true,
        consultFee: _num(r['consult_fee']) ?? 0,
        visitFee: _num(r['visit_fee']) ?? 0,
        rating: _num(r['rating']),
        ratingCount: _int(r['rating_count']) ?? 0,
      );
}

/// A farmer's own request (my_requests). kind is 'consult' or 'visit'.
class FarmerRequest {
  final String kind, id, status;
  final DateTime createdAt;
  final String? urgency, details, reason, farmLocation, province;
  final DateTime? preferredDate, scheduledFor, completedAt;
  final String? requestedVetId, requestedVetName, vetId, vetName, vetPractice, vetPhone, currency;
  final double? fee;
  final int? rating;

  const FarmerRequest({
    required this.kind,
    required this.id,
    required this.status,
    required this.createdAt,
    this.urgency,
    this.details,
    this.reason,
    this.farmLocation,
    this.province,
    this.preferredDate,
    this.scheduledFor,
    this.completedAt,
    this.requestedVetId,
    this.requestedVetName,
    this.vetId,
    this.vetName,
    this.vetPractice,
    this.vetPhone,
    this.currency,
    this.fee,
    this.rating,
  });

  bool get isVisit => kind == 'visit';
  bool get isOpen => const ['pending', 'accepted', 'scheduled', 'contacted'].contains(status);
  bool get waitingForNamedVet => status == 'pending' && requestedVetId != null;
  bool get canRate => status == 'completed' && rating == null && vetId != null;

  factory FarmerRequest.fromRow(Map<String, dynamic> r) => FarmerRequest(
        kind: (r['kind'] ?? 'consult').toString(),
        id: r['id'].toString(),
        status: (r['status'] ?? 'pending').toString(),
        createdAt: _ts(r['created_at']) ?? DateTime.now(),
        urgency: _str(r['urgency']),
        details: _str(r['details']),
        reason: _str(r['reason']),
        farmLocation: _str(r['farm_location']),
        province: _str(r['province']),
        preferredDate: _date(r['preferred_date']),
        scheduledFor: _ts(r['scheduled_for']),
        completedAt: _ts(r['completed_at']),
        requestedVetId: _str(r['requested_vet_id']),
        requestedVetName: _str(r['requested_vet_name']),
        vetId: _str(r['vet_id']),
        vetName: _str(r['vet_name']),
        vetPractice: _str(r['vet_practice']),
        vetPhone: _str(r['vet_phone']),
        currency: _str(r['currency']),
        fee: _num(r['fee']),
        rating: _int(r['rating']),
      );
}

/// A request a vet can accept (vet_open_requests). The farmer's name and
/// phone are only shared once the vet accepts.
class OpenRequest {
  final String kind, id, currency;
  final DateTime createdAt;
  final bool direct;
  final String? urgency, details, reason, farmType, farmLocation, province;
  final String? diagnosisCondition, diagnosisSummary;
  final DateTime? preferredDate;
  final double fee, commission;

  const OpenRequest({
    required this.kind,
    required this.id,
    required this.currency,
    required this.createdAt,
    required this.direct,
    this.urgency,
    this.details,
    this.reason,
    this.farmType,
    this.farmLocation,
    this.province,
    this.diagnosisCondition,
    this.diagnosisSummary,
    this.preferredDate,
    required this.fee,
    required this.commission,
  });

  bool get isVisit => kind == 'visit';
  bool get urgent => urgency == 'urgent';

  factory OpenRequest.fromRow(Map<String, dynamic> r) => OpenRequest(
        kind: (r['kind'] ?? 'consult').toString(),
        id: r['id'].toString(),
        currency: (r['currency'] ?? 'ZMW').toString(),
        createdAt: _ts(r['created_at']) ?? DateTime.now(),
        direct: r['direct'] == true,
        urgency: _str(r['urgency']),
        details: _str(r['details']),
        reason: _str(r['reason']),
        farmType: _str(r['farm_type']),
        farmLocation: _str(r['farm_location']),
        province: _str(r['province']),
        diagnosisCondition: _str(r['diagnosis_condition']),
        diagnosisSummary: _str(r['diagnosis_summary']),
        preferredDate: _date(r['preferred_date']),
        fee: _num(r['fee']) ?? 0,
        commission: _num(r['commission']) ?? 0,
      );
}

/// A job the vet has accepted (vet_my_jobs).
class VetJob {
  final String kind, id, status, name, phone;
  final DateTime createdAt;
  final String? urgency, email, details, reason, farmType, farmLocation, province, currency;
  final String? ratingComment, diagnosisId, diagnosisCondition, diagnosisSummary, diagnosisImage;
  final DateTime? preferredDate, scheduledFor, acceptedAt, completedAt, updatedAt;
  final double? fee, commission;
  final int? rating;

  const VetJob({
    required this.kind,
    required this.id,
    required this.status,
    required this.name,
    required this.phone,
    required this.createdAt,
    this.urgency,
    this.email,
    this.details,
    this.reason,
    this.farmType,
    this.farmLocation,
    this.province,
    this.currency,
    this.ratingComment,
    this.diagnosisId,
    this.diagnosisCondition,
    this.diagnosisSummary,
    this.diagnosisImage,
    this.preferredDate,
    this.scheduledFor,
    this.acceptedAt,
    this.completedAt,
    this.updatedAt,
    this.fee,
    this.commission,
    this.rating,
  });

  bool get isVisit => kind == 'visit';
  bool get urgent => urgency == 'urgent';
  bool get open => const ['accepted', 'scheduled', 'contacted'].contains(status);

  factory VetJob.fromRow(Map<String, dynamic> r) => VetJob(
        kind: (r['kind'] ?? 'consult').toString(),
        id: r['id'].toString(),
        status: (r['status'] ?? '').toString(),
        name: (r['name'] ?? '').toString(),
        phone: (r['phone'] ?? '').toString(),
        createdAt: _ts(r['created_at']) ?? DateTime.now(),
        urgency: _str(r['urgency']),
        email: _str(r['email']),
        details: _str(r['details']),
        reason: _str(r['reason']),
        farmType: _str(r['farm_type']),
        farmLocation: _str(r['farm_location']),
        province: _str(r['province']),
        currency: _str(r['currency']),
        ratingComment: _str(r['rating_comment']),
        diagnosisId: _str(r['diagnosis_id']),
        diagnosisCondition: _str(r['diagnosis_condition']),
        diagnosisSummary: _str(r['diagnosis_summary']),
        diagnosisImage: _str(r['diagnosis_image']),
        preferredDate: _date(r['preferred_date']),
        scheduledFor: _ts(r['scheduled_for']),
        acceptedAt: _ts(r['accepted_at']),
        completedAt: _ts(r['completed_at']),
        updatedAt: _ts(r['updated_at']),
        fee: _num(r['fee']),
        commission: _num(r['commission']),
        rating: _int(r['rating']),
      );
}

/// my_wallet(). For someone who is not a vet, only the platform terms are set.
class WalletInfo {
  final bool isVet, canTakeJobs;
  final String? status;
  final double balance, creditLimit, commissionRate;
  final String currency, topupInstructions;

  const WalletInfo({
    required this.isVet,
    required this.canTakeJobs,
    this.status,
    required this.balance,
    required this.creditLimit,
    required this.commissionRate,
    required this.currency,
    required this.topupInstructions,
  });

  /// "15%" or "12.5%"
  String get commissionLabel {
    final p = commissionRate * 100;
    return p == p.truncateToDouble() ? '${p.toStringAsFixed(0)}%' : '${p.toStringAsFixed(1)}%';
  }

  factory WalletInfo.fromJson(Map<String, dynamic> j) => WalletInfo(
        isVet: j['is_vet'] == true,
        canTakeJobs: j['can_take_jobs'] == true,
        status: _str(j['status']),
        balance: _num(j['balance']) ?? 0,
        creditLimit: _num(j['credit_limit']) ?? 0,
        commissionRate: _num(j['commission_rate']) ?? 0,
        currency: (j['currency'] ?? 'ZMW').toString(),
        topupInstructions: (j['topup_instructions'] ?? '').toString(),
      );
}

class WalletEntry {
  final int id;
  final String kind;
  final double amount;
  final String? note;
  final DateTime createdAt;

  const WalletEntry({required this.id, required this.kind, required this.amount, this.note, required this.createdAt});

  factory WalletEntry.fromRow(Map<String, dynamic> r) => WalletEntry(
        id: _int(r['id']) ?? 0,
        kind: (r['kind'] ?? '').toString(),
        amount: _num(r['amount']) ?? 0,
        note: _str(r['note']),
        createdAt: _ts(r['created_at']) ?? DateTime.now(),
      );
}

class Topup {
  final String id, vetId, method, reference, status;
  final double amount;
  final String? reviewNote, vetName, vetPhone;
  final DateTime createdAt;

  const Topup({
    required this.id,
    required this.vetId,
    required this.method,
    required this.reference,
    required this.status,
    required this.amount,
    this.reviewNote,
    this.vetName,
    this.vetPhone,
    required this.createdAt,
  });

  String get methodLabel => topupMethodLabel(method);

  factory Topup.fromRow(Map<String, dynamic> r) {
    final vet = r['vets'];
    return Topup(
      id: r['id'].toString(),
      vetId: (r['vet_id'] ?? '').toString(),
      method: (r['method'] ?? 'other').toString(),
      reference: (r['reference'] ?? '').toString(),
      status: (r['status'] ?? 'pending').toString(),
      amount: _num(r['amount']) ?? 0,
      reviewNote: _str(r['review_note']),
      vetName: vet is Map ? _str(vet['display_name']) : null,
      vetPhone: vet is Map ? _str(vet['phone']) : null,
      createdAt: _ts(r['created_at']) ?? DateTime.now(),
    );
  }
}

/// A vet as admins see them (admin_list_vets).
class AdminVet {
  final String id, displayName, phone, licenceNumber, province, status;
  final String? practiceName, email, licenceDocPath, qualification, bio, town, reviewNote;
  final List<String> servesProvinces, species;
  final bool offersRemote, offersVisits, isOnline;
  final double consultFee, visitFee, balance;
  final double? commissionRate, rating;
  final int jobsDone, ratingCount;
  final DateTime createdAt;

  const AdminVet({
    required this.id,
    required this.displayName,
    required this.phone,
    required this.licenceNumber,
    required this.province,
    required this.status,
    this.practiceName,
    this.email,
    this.licenceDocPath,
    this.qualification,
    this.bio,
    this.town,
    this.reviewNote,
    required this.servesProvinces,
    required this.species,
    required this.offersRemote,
    required this.offersVisits,
    required this.isOnline,
    required this.consultFee,
    required this.visitFee,
    required this.balance,
    this.commissionRate,
    this.rating,
    required this.jobsDone,
    required this.ratingCount,
    required this.createdAt,
  });

  factory AdminVet.fromRow(Map<String, dynamic> r) => AdminVet(
        id: r['id'].toString(),
        displayName: (r['display_name'] ?? '').toString(),
        phone: (r['phone'] ?? '').toString(),
        licenceNumber: (r['licence_number'] ?? '').toString(),
        province: (r['province'] ?? '').toString(),
        status: (r['status'] ?? 'pending').toString(),
        practiceName: _str(r['practice_name']),
        email: _str(r['email']),
        licenceDocPath: _str(r['licence_doc_path']),
        qualification: _str(r['qualification']),
        bio: _str(r['bio']),
        town: _str(r['town']),
        reviewNote: _str(r['review_note']),
        servesProvinces: _strs(r['serves_provinces']),
        species: _strs(r['species']),
        offersRemote: r['offers_remote'] == true,
        offersVisits: r['offers_visits'] == true,
        isOnline: r['is_online'] == true,
        consultFee: _num(r['consult_fee']) ?? 0,
        visitFee: _num(r['visit_fee']) ?? 0,
        balance: _num(r['balance']) ?? 0,
        commissionRate: _num(r['commission_rate']),
        rating: _num(r['rating']),
        jobsDone: _int(r['jobs_done']) ?? 0,
        ratingCount: _int(r['rating_count']) ?? 0,
        createdAt: _ts(r['created_at']) ?? DateTime.now(),
      );
}

class PlatformSettings {
  final double commissionRate, creditLimit;
  final String currency, topupInstructions;

  const PlatformSettings({
    required this.commissionRate,
    required this.creditLimit,
    required this.currency,
    required this.topupInstructions,
  });

  factory PlatformSettings.fromRow(Map<String, dynamic> r) => PlatformSettings(
        commissionRate: _num(r['commission_rate']) ?? 0.15,
        creditLimit: _num(r['credit_limit']) ?? 200,
        currency: (r['currency'] ?? 'ZMW').toString(),
        topupInstructions: (r['topup_instructions'] ?? '').toString(),
      );
}
