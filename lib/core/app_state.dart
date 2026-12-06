import 'package:flutter/foundation.dart';
import '../services/db.dart';
import '../services/market_db.dart';
import 'market.dart';
import 'models.dart';
import 'vet_desk.dart';

/// In-memory view of the signed-in user's data. Supabase is the source of truth.
class AppState extends ChangeNotifier {
  AppState._();
  static final instance = AppState._();

  int tab = 0;

  /// Which view the Jobs and Money tabs should show (vets only). [vetNavSeq]
  /// goes up with every request, so the same view can be asked for twice.
  int vetJobsView = 0;
  int vetMoneyView = 0;
  int vetNavSeq = 0;

  int agrovetMode = 0; // 0 = talk to a vet, 1 = farm visit
  String? agrovetPrefill;
  String? agrovetDiagnosisId;

  String fullName = '';
  String email = '';
  String phone = '';
  String language = 'English';
  String role = 'farmer';
  String? province;

  /// True once the profile row has been read, so a failed load (no signal)
  /// is not mistaken for a new account that still needs a name.
  bool profileLoaded = false;

  /// The user's own vet profile, if they have applied to be a vet.
  VetProfile? vet;

  /// Set during first-run setup when the person said they are a vet. The
  /// shell then opens the vet registration form once.
  bool startVetSignup = false;

  Flock? flock;
  List<FlockVax> vaccinations = [];
  List<Diagnosis> history = [];

  Future<void> load() async {
    try {
      var p = await Db.i.profile();
      if (p == null) {
        // Older accounts can be missing their profile row. Create it.
        try {
          await Db.i.ensureProfile();
          p = await Db.i.profile();
        } catch (e) {
          debugPrint('Could not create the missing profile: $e');
        }
      }
      if (p != null) {
        fullName = (p['full_name'] ?? '').toString();
        email = (p['email'] ?? '').toString();
        phone = _displayPhone((p['phone'] ?? '').toString());
        language = (p['language'] ?? 'English').toString();
        role = (p['role'] ?? 'farmer').toString();
        final prov = (p['province'] ?? '').toString();
        province = prov.isEmpty ? null : prov;
        profileLoaded = true;
      }
    } catch (_) {}
    try {
      vet = await MarketDb.i.myVet();
    } catch (_) {
      vet = null; // the marketplace tables may not exist yet
    }
    try {
      await refreshFlock(notify: false);
    } catch (_) {}
    try {
      history = await Db.i.recentDiagnoses();
    } catch (_) {}
    notifyListeners();
  }

  void reset() {
    tab = 0;
    vetJobsView = 0;
    vetMoneyView = 0;
    VetDesk.instance.reset();
    agrovetMode = 0;
    agrovetPrefill = null;
    agrovetDiagnosisId = null;
    fullName = email = phone = '';
    language = 'English';
    role = 'farmer';
    province = null;
    profileLoaded = false;
    _onboardedNow = false;
    vet = null;
    startVetSignup = false;
    flock = null;
    vaccinations = [];
    history = [];
  }

  Future<void> refreshFlock({bool notify = true}) async {
    flock = await Db.i.activeFlock();
    vaccinations = flock == null ? [] : await Db.i.vaccinations(flock!.id);
    if (notify) notifyListeners();
  }

  Future<void> updateDetails(String name, String phone) async {
    await Db.i.updateProfile({'full_name': name, 'phone': phone});
    fullName = name;
    this.phone = phone;
    notifyListeners();
  }

  bool get isAdmin => role == 'admin';
  bool get isApprovedVet => vet?.approved ?? false;

  /// Anyone with a vet profile (pending, approved, rejected or paused) uses
  /// the vet layout: their own Home, Jobs and Money tabs, and no farm tabs.
  bool get isVet => vet != null;

  /// Set once the first-run questions are saved in this session, in case the
  /// account metadata could not be updated.
  bool _onboardedNow = false;

  /// Every account answers the first-run questions once: a new account has no
  /// name yet, and older accounts were never asked whether they are a farmer
  /// or a vet. Vets who already applied are not asked again.
  bool get needsOnboarding {
    if (!profileLoaded) return false;
    if (fullName.trim().isEmpty) return true;
    return vet == null && !_onboardedNow && !Db.i.onboarded;
  }

  /// Phone sign-ins store the number as digits only (260971234567).
  static String _displayPhone(String p) =>
      RegExp(r'^\d{11,15}$').hasMatch(p) ? '+$p' : p;

  Future<void> completeOnboarding({
    required String name,
    String? province,
    String? email,
    required bool wantsVet,
  }) async {
    final values = <String, dynamic>{'full_name': name};
    if (province != null) values['province'] = province;
    if (email != null && email.isNotEmpty) values['email'] = email;
    try {
      await Db.i.updateProfile(values);
    } catch (e) {
      // The province column arrives with the vet marketplace migration. If
      // that has not been run yet, save the rest rather than block sign-in.
      if (!values.containsKey('province')) rethrow;
      debugPrint('Saving profile without province: $e');
      values.remove('province');
      province = null;
      await Db.i.updateProfile(values);
    }
    try {
      await Db.i.markOnboarded();
    } catch (e) {
      debugPrint('Could not mark the account as onboarded: $e');
    }
    _onboardedNow = true;
    fullName = name;
    if (province != null) this.province = province;
    if (email != null && email.isNotEmpty) this.email = email;
    startVetSignup = wantsVet;
    notifyListeners();
  }

  Future<void> setProvince(String? value) async {
    if (value == province) return;
    province = value;
    notifyListeners();
    try {
      await Db.i.updateProfile({'province': value});
    } catch (_) {}
  }

  Future<void> refreshVet() async {
    try {
      vet = await MarketDb.i.myVet();
    } catch (_) {}
    notifyListeners();
  }

  String get firstName => fullName.trim().isEmpty ? '' : fullName.trim().split(' ').first;

  String get initials {
    final parts = fullName.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return '?';
    if (parts.length == 1) return parts.first[0].toUpperCase();
    return (parts.first[0] + parts.last[0]).toUpperCase();
  }

  void go(int t) {
    tab = t;
    notifyListeners();
  }

  /// Vets: opens the Jobs tab on New, Active or Done (see [VetTabs]).
  void openVetJobs([int view = VetTabs.jobsNew]) {
    tab = VetTabs.jobs;
    vetJobsView = view;
    vetNavSeq++;
    notifyListeners();
  }

  /// Vets: opens the Money tab on Earnings or Wallet (see [VetTabs]).
  void openVetMoney([int view = VetTabs.moneyEarnings]) {
    tab = VetTabs.money;
    vetMoneyView = view;
    vetNavSeq++;
    notifyListeners();
  }

  void setLanguage(String l) {
    language = l;
    notifyListeners();
    Db.i.updateProfile({'language': l}).catchError((_) {});
  }

  /// Creates the batch, or edits the current one.
  Future<void> saveBatch(DateTime start, int count) async {
    final f = flock;
    if (f == null) {
      await Db.i.createFlock(count, start);
    } else {
      await Db.i.updateFlock(f, count, start, vaccinations);
    }
    await refreshFlock();
  }

  Future<void> clearBatch() async {
    final f = flock;
    if (f == null) return;
    await Db.i.closeFlock(f.id);
    await refreshFlock();
  }

  Future<void> toggleVax(FlockVax v) async {
    await Db.i.setVaxDone(v.id, !v.done);
    await refreshFlock();
  }

  DateTime get _today {
    final n = DateTime.now();
    return DateTime(n.year, n.month, n.day);
  }

  int? get batchDay => flock == null ? null : _today.difference(flock!.start).inDays + 1;

  /// First vaccination not yet ticked off (overdue ones come first).
  FlockVax? get nextVax {
    for (final v in vaccinations) {
      if (!v.done) return v;
    }
    return null;
  }

  void addDiagnosis(Diagnosis d) {
    history.insert(0, d);
    if (history.length > 20) history = history.sublist(0, 20);
    notifyListeners();
  }

  void openAgrovet({String? prefill, String? diagnosisId, int mode = 0}) {
    agrovetPrefill = prefill;
    agrovetDiagnosisId = diagnosisId;
    agrovetMode = mode;
    tab = 3; // Vet tab
    notifyListeners();
  }

  void escalate(Diagnosis d) => openAgrovet(
        prefill:
            'Photo diagnosis flagged ${d.condition} (${d.confidence} confidence) on ${d.species.toLowerCase()}. ${d.summary}',
        diagnosisId: d.id,
      );
}
