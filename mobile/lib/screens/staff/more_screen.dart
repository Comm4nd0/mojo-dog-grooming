import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../constants/app_colors.dart';
import '../../services/auth_service.dart';
import '../../services/data_service.dart';
import '../../services/service_locator.dart';
import '../../widgets/common.dart';
import '../account_switcher.dart';
import 'due_screen.dart';
import 'equipment_screen.dart';
import 'intake_review_screen.dart';
import 'invoices_screen.dart';
import 'logins_screen.dart';
import 'medical_and_breeds_screen.dart';
import 'repeat_bookings_screen.dart';
import 'settings_screen.dart';
import 'staff_shell.dart';
import 'todos_screen.dart';

/// Everything that isn't the dog list or the diary.
class MoreScreen extends StatefulWidget {
  const MoreScreen({super.key});

  @override
  State<MoreScreen> createState() => _MoreScreenState();
}

class _MoreScreenState extends State<MoreScreen> with WidgetsBindingObserver {
  final _data = getIt<DataService>();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refreshCounts();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // There are no notifications of any kind, so a booking request only
    // surfaces when Jess opens the app. Refreshing on resume is what makes
    // the badge worth having at all.
    if (state == AppLifecycleState.resumed) _refreshCounts();
  }

  Future<void> _refreshCounts() async {
    try {
      await _data.getPending();
      await _data.getTodos();
    } catch (_) {
      // A stale badge is better than an error on a screen that is mostly
      // navigation.
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = getIt<AuthService>().user;
    return Scaffold(
      appBar: AppBar(title: const Text('More')),
      body: PageBody(child: ListView(
        children: [
          _tile(
            context,
            icon: Icons.checklist,
            title: 'To-do',
            subtitle: 'Shampoo to order, calls to make',
            builder: (_) => const TodosScreen(),
            // The docked sheet on the calendar showed an outstanding count,
            // and that was the one thing about it that worked. Moving the list
            // here without the badge would just make it easy to forget.
            badge: DataService.outstandingTodos,
          ),
          _tile(
            context,
            icon: Icons.notifications_active_outlined,
            title: 'Due a groom',
            subtitle: 'Who is overdue and not booked in',
            builder: (_) => const DueScreen(),
          ),
          _tile(
            context,
            icon: Icons.event_repeat_outlined,
            title: 'Repeat bookings',
            subtitle: 'Change how often, or stop one',
            builder: (_) => const RepeatBookingsScreen(),
          ),
          _tile(
            context,
            icon: Icons.assignment_outlined,
            title: 'Waiting for you',
            subtitle: 'Intake forms, profile claims and detail changes',
            builder: (_) => const IntakeReviewScreen(),
            badge: DataService.pendingTotal,
          ),
          _tile(
            context,
            icon: Icons.receipt_long_outlined,
            title: 'Invoices',
            subtitle: 'Raise invoices and record payments',
            builder: (_) => const InvoicesScreen(),
          ),
          _tile(
            context,
            icon: Icons.content_cut_outlined,
            title: 'Equipment',
            subtitle: 'Blades, dryers — sharpening and PAT testing',
            builder: (_) => const EquipmentScreen(),
          ),
          // Its own top-level entry, at Jess's request — this used to be two
          // sections at the bottom of Settings, and neither is a setting.
          _tile(
            context,
            icon: Icons.medical_information_outlined,
            title: 'Medical and Breed Standards',
            subtitle: 'Look a condition or a breed up',
            builder: (_) => const MedicalAndBreedsScreen(),
          ),
          _tile(
            context,
            icon: Icons.settings_outlined,
            title: 'Settings',
            subtitle: 'Opening hours, temperament limits, services',
            builder: (_) => const SettingsScreen(),
          ),
          // Sending a reset link takes over an account, so it sits behind
          // superuser rather than ordinary staff access. The server checks the
          // same thing — hiding the tile is presentation, not protection.
          if (user?.isSuperuser == true)
            _tile(
              context,
              icon: Icons.key_outlined,
              title: 'Logins',
              subtitle: 'Send a password reset link, see who is locked out',
              builder: (_) => const LoginsScreen(),
            ),
          const Divider(height: 32),
          ListTile(
            leading: Icon(Icons.switch_account_outlined, color: context.mojo.accent),
            title: const Text('Switch account'),
            subtitle: const Text('Check what a client sees, without signing out'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => showAccountSwitcher(context),
          ),
          ListTile(
            leading: const Icon(Icons.logout, color: AppColors.error),
            title: const Text('Sign out', style: TextStyle(color: AppColors.error)),
            subtitle: Text(user?.displayName ?? ''),
            onTap: () => confirmSignOut(context),
          ),
          const SizedBox(height: 24),
          const Center(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: BrandLogo(height: 64),
            ),
          ),
        ],
      )),
    );
  }

  Widget _tile(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String subtitle,
    required WidgetBuilder builder,
    ValueListenable<int>? badge,
  }) {
    return ListTile(
      leading: Icon(icon, color: context.mojo.accent),
      title: Text(title),
      subtitle: Text(subtitle),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (badge != null)
            ValueListenableBuilder<int>(
              valueListenable: badge,
              builder: (context, count, _) => count == 0
                  ? const SizedBox.shrink()
                  : Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: InfoTag(label: '$count'),
                    ),
            ),
          const Icon(Icons.chevron_right),
        ],
      ),
      onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: builder)),
    );
  }
}
