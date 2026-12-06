import 'package:flutter/material.dart';
import '../core/app_state.dart';
import '../core/records.dart';
import '../core/settings.dart';
import '../core/vet_desk.dart';
import 'records_screen.dart';
import 'vet_wallet.dart';

/// The vet's Money tab: earnings records, and the CoopIQ wallet.
class VetMoneyScreen extends StatefulWidget {
  const VetMoneyScreen({super.key});

  @override
  State<VetMoneyScreen> createState() => _VetMoneyScreenState();
}

/// A Money view index, or Earnings if it is out of range.
int _view(int v) => (v < 0 || v > 1) ? VetTabs.moneyEarnings : v;

class _VetMoneyScreenState extends State<VetMoneyScreen> with SingleTickerProviderStateMixin {
  final _desk = VetDesk.instance;
  late final TabController _tabs = TabController(
    length: 2,
    vsync: this,
    initialIndex: _view(AppState.instance.vetMoneyView),
  );
  // Read in initState, so a request made before this tab was opened is not
  // mistaken for one already handled.
  int _seenNav = 0;

  @override
  void initState() {
    super.initState();
    _seenNav = AppState.instance.vetNavSeq;
    AppState.instance.addListener(_onNav);
    _desk.start();
  }

  @override
  void dispose() {
    AppState.instance.removeListener(_onNav);
    _tabs.dispose();
    super.dispose();
  }

  /// Home cards and notifications ask for a view (Earnings or Wallet).
  void _onNav() {
    final s = AppState.instance;
    if (s.vetNavSeq == _seenNav) return;
    _seenNav = s.vetNavSeq;
    if (s.tab != VetTabs.money) return;
    final view = _view(s.vetMoneyView);
    if (_tabs.index != view) _tabs.animateTo(view);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
        child: SizedBox(
          height: 48,
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(context.tr('nav_money'), style: t.headlineSmall),
          ),
        ),
      ),
      TabBar(
        controller: _tabs,
        tabs: [
          Tab(text: context.tr('vd_tab_earnings')),
          Tab(text: context.tr('vd_tab_wallet')),
        ],
      ),
      Expanded(
        child: TabBarView(controller: _tabs, children: [
          // Finished jobs and CoopIQ fees appear by themselves, so the list
          // reloads whenever the vet data does.
          RecordsView(book: Book.vet, reloadOn: _desk.changes, onChanged: _desk.refresh),
          ListenableBuilder(
            listenable: _desk,
            builder: (context, _) => _desk.loading
                ? const Center(child: CircularProgressIndicator())
                : VetWalletTab(wallet: _desk.wallet, onChanged: _desk.refresh),
          ),
        ]),
      ),
    ]);
  }
}
