import 'package:flutter/material.dart';
import '../core/app_state.dart';
import '../core/settings.dart';
import '../core/vet_desk.dart';
import 'agrovet_screen.dart';
import 'chat_screen.dart';
import 'diagnose_screen.dart';
import 'flock_screen.dart';
import 'home_screen.dart';
import 'profile_screen.dart';
import 'vet_dashboard_screen.dart';
import 'vet_home_screen.dart';
import 'vet_money_screen.dart';
import 'vet_registration_screen.dart';

class Shell extends StatefulWidget {
  const Shell({super.key});
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  /// Whether the vet layout was showing last time, to notice a switch.
  bool? _wasVet;

  @override
  void initState() {
    super.initState();
    // Someone who said "I'm a vet" during first-run setup goes straight to
    // the vet registration form, once.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final s = AppState.instance;
      if (!mounted || !s.startVetSignup) return;
      s.startVetSignup = false;
      if (s.vet != null) return;
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => const VetRegistrationScreen()));
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = AppState.instance;
    return ListenableBuilder(
      listenable: Listenable.merge([s, VetDesk.instance]),
      builder: (context, _) {
        final vet = s.isVet;
        // Someone who has just registered as a vet starts on the vet Home,
        // where their application status shows. The tab numbers mean
        // different screens in the two layouts.
        if (_wasVet != null && _wasVet != vet) s.tab = VetTabs.home;
        _wasVet = vet;
        return vet ? _vetLayout(context, s) : _farmerLayout(context, s);
      },
    );
  }

  /// Farmers: Home, Diagnose, Flock, Vet and Profile.
  Widget _farmerLayout(BuildContext context, AppState s) => Scaffold(
        key: const ValueKey('farmer-layout'),
        body: SafeArea(
          child: IndexedStack(index: s.tab, children: const [
            HomeScreen(),
            DiagnoseScreen(),
            FlockScreen(),
            AgrovetScreen(),
            ProfileScreen(),
          ]),
        ),
        // The Ask bubble floats over Home, Diagnose and Flock. It is hidden on the
        // Vet forms and Profile so it never covers a button.
        floatingActionButton: s.tab <= 2 ? _AskBubble(onTap: () => openChat(context)) : null,
        bottomNavigationBar: NavigationBar(
          selectedIndex: s.tab,
          onDestinationSelected: s.go,
          destinations: [
            NavigationDestination(
                icon: const Icon(Icons.home_outlined),
                selectedIcon: const Icon(Icons.home),
                label: context.tr('nav_home')),
            NavigationDestination(
                icon: const Icon(Icons.center_focus_strong_outlined),
                selectedIcon: const Icon(Icons.center_focus_strong),
                label: context.tr('nav_diagnose')),
            NavigationDestination(
                icon: const Icon(Icons.event_note_outlined),
                selectedIcon: const Icon(Icons.event_note),
                label: context.tr('nav_flock')),
            NavigationDestination(
                icon: const Icon(Icons.medical_services_outlined),
                selectedIcon: const Icon(Icons.medical_services),
                label: context.tr('nav_agrovet')),
            NavigationDestination(
                icon: const Icon(Icons.person_outline),
                selectedIcon: const Icon(Icons.person),
                label: context.tr('nav_profile')),
          ],
        ),
      );

  /// Vets: their own Home, Diagnose, Jobs, Money and Profile. No farm tabs.
  Widget _vetLayout(BuildContext context, AppState s) {
    final newRequests = VetDesk.instance.open.length;
    return Scaffold(
      key: const ValueKey('vet-layout'),
      body: SafeArea(
        child: IndexedStack(index: s.tab, children: const [
          VetHomeScreen(),
          DiagnoseScreen(),
          VetJobsScreen(),
          VetMoneyScreen(),
          ProfileScreen(),
        ]),
      ),
      // Over Home and Diagnose only: on Jobs and Money it would cover buttons.
      floatingActionButton: s.tab <= VetTabs.diagnose ? _AskBubble(onTap: () => openChat(context)) : null,
      bottomNavigationBar: NavigationBar(
        selectedIndex: s.tab,
        onDestinationSelected: s.go,
        destinations: [
          NavigationDestination(
              icon: const Icon(Icons.home_outlined),
              selectedIcon: const Icon(Icons.home),
              label: context.tr('nav_home')),
          NavigationDestination(
              icon: const Icon(Icons.center_focus_strong_outlined),
              selectedIcon: const Icon(Icons.center_focus_strong),
              label: context.tr('nav_diagnose')),
          NavigationDestination(
              icon: Badge(
                isLabelVisible: newRequests > 0,
                label: Text('$newRequests'),
                child: const Icon(Icons.assignment_outlined),
              ),
              selectedIcon: Badge(
                isLabelVisible: newRequests > 0,
                label: Text('$newRequests'),
                child: const Icon(Icons.assignment),
              ),
              label: context.tr('nav_jobs')),
          NavigationDestination(
              icon: const Icon(Icons.account_balance_wallet_outlined),
              selectedIcon: const Icon(Icons.account_balance_wallet),
              label: context.tr('nav_money')),
          NavigationDestination(
              icon: const Icon(Icons.person_outline),
              selectedIcon: const Icon(Icons.person),
              label: context.tr('nav_profile')),
        ],
      ),
    );
  }
}

class _AskBubble extends StatelessWidget {
  final VoidCallback onTap;
  const _AskBubble({required this.onTap});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final ring = Theme.of(context).scaffoldBackgroundColor;
    return Tooltip(
      message: context.tr('ask_coopiq'),
      child: SizedBox(
        width: 62,
        height: 62,
        child: Stack(clipBehavior: Clip.none, children: [
          Positioned.fill(
            child: Material(
              color: scheme.primary,
              elevation: 5,
              clipBehavior: Clip.antiAlias,
              shape: CircleBorder(side: BorderSide(color: ring, width: 3)),
              child: InkWell(
                onTap: onTap,
                child: const Center(child: Icon(Icons.chat_bubble_rounded, color: Colors.white, size: 27)),
              ),
            ),
          ),
          Positioned(
            right: 1,
            top: 1,
            child: Container(
              width: 15,
              height: 15,
              decoration: BoxDecoration(
                color: const Color(0xFF3F8F5B),
                shape: BoxShape.circle,
                border: Border.all(color: ring, width: 2),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}
