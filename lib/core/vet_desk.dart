import 'package:flutter/foundation.dart';
import '../services/inbox.dart';
import '../services/market_db.dart';
import '../services/records_db.dart';
import 'app_state.dart';
import 'market.dart';
import 'records.dart';

/// Tab positions in the vet's bottom bar. Diagnose and Profile sit where they
/// do for farmers.
class VetTabs {
  static const home = 0, diagnose = 1, jobs = 2, money = 3, profile = 4;

  // Views inside the Jobs tab.
  static const jobsNew = 0, jobsActive = 1, jobsDone = 2;

  // Views inside the Money tab.
  static const moneyEarnings = 0, moneyWallet = 1;
}

/// Everything a vet's screens show: open requests, their jobs, the wallet and
/// this month's earnings. Home, Jobs and Money all read from here, so a job
/// accepted on one tab shows on the others straight away.
class VetDesk extends ChangeNotifier {
  VetDesk._();
  static final instance = VetDesk._();

  List<OpenRequest> open = const [];
  List<VetJob> active = const [];
  List<VetJob> done = const [];
  WalletInfo? wallet;

  /// This month's money records, for the Home card. Null if they could not
  /// be loaded (for example before the records migration has been run).
  List<MoneyEntry>? month;

  /// True until the first load finishes.
  bool loading = true;
  bool loadFailed = false;
  bool togglingOnline = false;

  /// Goes up after every reload, so views with their own data (the
  /// earnings list) know to reload too.
  final changes = ValueNotifier<int>(0);

  bool _started = false;
  int _generation = 0;
  String? _lastInboxId;
  Future<void>? _inflight;
  bool _again = false;

  /// Starts loading and listening for new requests. Safe to call often.
  void start() {
    if (_started) return;
    _started = true;
    final items = Inbox.instance.items;
    _lastInboxId = items.isEmpty ? null : items.first.id;
    Inbox.instance.addListener(_onInbox);
    refresh();
  }

  /// Clears everything on sign-out.
  void reset() {
    if (_started) Inbox.instance.removeListener(_onInbox);
    _started = false;
    _generation++;
    open = const [];
    active = const [];
    done = const [];
    wallet = null;
    month = null;
    loading = true;
    loadFailed = false;
    togglingOnline = false;
    _lastInboxId = null;
    _inflight = null;
    _again = false;
  }

  void _onInbox() {
    final items = Inbox.instance.items;
    if (items.isEmpty || items.first.id == _lastInboxId) return;
    _lastInboxId = items.first.id;
    final k = items.first.kind;
    if (k.startsWith('vet_') || k.startsWith('wallet')) refresh();
  }

  /// Reloads everything. If a reload is already running, it runs once more
  /// when that one finishes, so the result always includes the latest change.
  Future<void> refresh() {
    final running = _inflight;
    if (running != null) {
      _again = true;
      return running;
    }
    final run = _run();
    _inflight = run;
    return run;
  }

  Future<void> _run() async {
    final gen = _generation;
    try {
      do {
        _again = false;
        await _load(gen);
      } while (_again && gen == _generation);
    } finally {
      if (gen == _generation) _inflight = null;
    }
  }

  Future<void> _load(int gen) async {
    List<MoneyEntry>? monthEntries;
    try {
      final results = await Future.wait<Object>([
        MarketDb.i.openRequests(),
        MarketDb.i.myJobs(done: false),
        MarketDb.i.myJobs(done: true),
        MarketDb.i.wallet(),
      ]);
      try {
        final (from, to) = RecordPeriod.thisMonth.range();
        monthEntries = await RecordsDb.i.entries(Book.vet, from: from, to: to);
      } catch (e) {
        debugPrint('Vet month earnings did not load: $e');
      }
      await AppState.instance.refreshVet();
      if (gen != _generation) return;
      open = results[0] as List<OpenRequest>;
      active = results[1] as List<VetJob>;
      done = results[2] as List<VetJob>;
      wallet = results[3] as WalletInfo;
      month = monthEntries;
      loadFailed = false;
    } catch (e) {
      debugPrint('Vet data load failed: $e');
      if (gen != _generation) return;
      loadFailed = true;
    }
    loading = false;
    changes.value++;
    notifyListeners();
  }

  /// Goes online or offline. Throws if the server refuses.
  Future<void> setOnline(bool online) async {
    togglingOnline = true;
    notifyListeners();
    try {
      await MarketDb.i.setOnline(online);
      await refresh();
    } finally {
      togglingOnline = false;
      notifyListeners();
    }
  }

  /// Accepted farm visits, earliest time first. Visits without a time come last.
  List<VetJob> get visits {
    final list = active.where((j) => j.isVisit).toList();
    list.sort((a, b) {
      final x = a.scheduledFor, y = b.scheduledFor;
      if (x == null && y == null) return a.createdAt.compareTo(b.createdAt);
      if (x == null) return 1;
      if (y == null) return -1;
      return x.compareTo(y);
    });
    return list;
  }

  /// The next booked visit that is not long past.
  VetJob? get nextVisit {
    final cutoff = DateTime.now().subtract(const Duration(hours: 12));
    for (final j in visits) {
      final when = j.scheduledFor;
      if (when != null && when.isAfter(cutoff)) return j;
    }
    return null;
  }

  /// Accepted visits the vet has not set a time for yet.
  int get visitsWithoutTime => active.where((j) => j.isVisit && j.scheduledFor == null).length;
}
