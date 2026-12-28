import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'constants/app_colors.dart';
import 'screens/client/client_shell.dart';
import 'screens/lock_screen.dart';
import 'screens/login_screen.dart';
import 'screens/staff/staff_shell.dart';
import 'services/auth_service.dart';
import 'services/service_locator.dart';

/// The locales the app claims to support.
///
/// Exactly one, and it is not cosmetic. Every Material picker reads its week
/// start and its clock format from `MaterialLocalizations`, and Flutter falls
/// back to en_US when an app declares nothing — which is why the booking
/// screen's date picker opened on a Sunday while the calendar beside it,
/// whose Monday start is set directly on `TableCalendar`, did not.
const List<Locale> kSupportedLocales = [Locale('en', 'GB')];

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  setupLocator();
  runApp(const MojoApp());
}

class MojoApp extends StatefulWidget {
  const MojoApp({super.key});

  @override
  State<MojoApp> createState() => _MojoAppState();
}

class _MojoAppState extends State<MojoApp> with WidgetsBindingObserver {
  final AuthService _auth = getIt<AuthService>();
  final _navigator = GlobalKey<NavigatorState>();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _auth.addListener(_onAuthChanged);
    _auth.restore();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _auth.removeListener(_onAuthChanged);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Not `inactive`: that is the fingerprint sheet itself, or the control
    // centre pulled down over an app nobody has left.
    if (state == AppLifecycleState.hidden || state == AppLifecycleState.paused) {
      _auth.appHidden();
    } else if (state == AppLifecycleState.resumed) {
      _auth.appResumed();
    }
  }

  /// The back button must not work the screens underneath the lock.
  @override
  Future<bool> didPopRoute() async => _auth.lockCoversSession;

  void _onAuthChanged() {
    if (!mounted) return;
    if (_auth.lockCoversSession) FocusManager.instance.primaryFocus?.unfocus();
    // Signing out from the lock screen leaves whatever was open underneath
    // still on the stack, over the login form that has just replaced the home.
    if (!_auth.isRestoring && !_auth.isSignedIn) {
      _navigator.currentState?.popUntil((route) => route.isFirst);
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Mojo and Co',
      debugShowCheckedModeBanner: false,
      theme: AppColors.lightTheme(),
      darkTheme: AppColors.darkTheme(),
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: kSupportedLocales,
      navigatorKey: _navigator,
      home: _home(),
      builder: (context, child) => Stack(
        fit: StackFit.expand,
        children: [
          ExcludeSemantics(
            excluding: _auth.lockCoversSession,
            child: ExcludeFocus(
              excluding: _auth.lockCoversSession,
              child: child ?? const SizedBox.shrink(),
            ),
          ),
          if (_auth.lockCoversSession) const LockScreen(),
        ],
      ),
    );
  }

  Widget _home() {
    if (_auth.isRestoring) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    // A restored session waiting on a fingerprint or face. Checked before
    // isSignedIn: the token is valid and the user is known, so sending them to
    // the login form would ask for the password they turned biometrics on to
    // stop typing.
    if (_auth.isLocked && !_auth.lockCoversSession) return const LockScreen();
    if (!_auth.isSignedIn) return const LoginScreen();
    // Staff and clients get entirely different shells — a client never sees
    // the management surface at all.
    return _auth.isStaff
        ? StaffShell(key: ValueKey('staff-${_auth.user!.username}'))
        : ClientShell(key: ValueKey('client-${_auth.user!.username}'));
  }
}
