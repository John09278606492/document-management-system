import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'dart:async';
import 'screens/auth_screen.dart';
import 'screens/main_screen.dart';
import 'screens/theme_controller.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  await Supabase.initialize(
    url: 'https://jvipyfmmrasrpywfkanm.supabase.co',
    anonKey:
        'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6Imp2aXB5Zm1tcmFzcnB5d2ZrYW5tIiwicm9sZSI6ImFub24iLCJpYXQiOjE3NzUxNDcyNTksImV4cCI6MjA5MDcyMzI1OX0.BH83ge05hPB3y6QMo_7Fc7I9j_I3WkhMO0m8uMIMG8g',
    authOptions: const FlutterAuthClientOptions(
      authFlowType: AuthFlowType.pkce,
      autoRefreshToken: true,
    ),
  );

  // Office standard: the app always opens in day/light mode — it never
  // silently follows the phone's own system dark-mode setting. If the
  // user has switched Dark Mode on before (More > Dark Mode), that
  // personal choice is restored here; otherwise light mode is the
  // default, every time, for every fresh install.
  await loadSavedThemeMode();

  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: themeModeNotifier,
      builder: (context, mode, _) {
        return MaterialApp(
          title: 'BISU Document Management System',
          debugShowCheckedModeBanner: false,
          theme: lightAppTheme,
          darkTheme: darkAppTheme,
          themeMode: mode,
          home: const _AppEntry(),
        );
      },
    );
  }
}

class _AppEntry extends StatefulWidget {
  const _AppEntry();

  @override
  State<_AppEntry> createState() => _AppEntryState();
}

class _AppEntryState extends State<_AppEntry> {
  bool _isOnline = true;
  bool _checking = true;
  bool _wasLoggedIn = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _initialize();
    _timer = Timer.periodic(const Duration(seconds: 3), (_) {
      _checkConnectivity();
    });

    Supabase.instance.client.auth.onAuthStateChange.listen((data) {
      if (!mounted) return;
      if (data.event == AuthChangeEvent.signedOut) {
        // Clear saved session on logout
        SharedPreferences.getInstance().then((prefs) {
          prefs.setBool('is_logged_in', false);
          prefs.remove('user_id');
          prefs.remove('user_email');
          prefs.remove('user_role');
          prefs.remove('user_name');
        });
        Navigator.of(context).pushAndRemoveUntil(
          MaterialPageRoute(builder: (_) => const AuthScreen()),
          (route) => false,
        );
      }
    });
  }

  Future<void> _initialize() async {
    // Check if user was previously logged in
    final prefs = await SharedPreferences.getInstance();
    _wasLoggedIn = prefs.getBool('is_logged_in') ?? false;
    await _checkConnectivity();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _checkConnectivity() async {
    // NOTE: this used to use dart:io's InternetAddress.lookup(), which
    // only works on mobile/desktop. On Flutter Web, dart:io sockets don't
    // exist at all, so that call always threw and _isOnline was forced to
    // false forever — the app showed "No Internet Connection" in an
    // infinite loop even with a perfectly good connection, because the
    // check itself could never succeed on web. connectivity_plus works
    // the same way on every platform (web included, via the browser's own
    // online/offline signal), so this one check now works everywhere.
    try {
      final results = await Connectivity()
          .checkConnectivity()
          .timeout(const Duration(seconds: 3));
      final online = results.isNotEmpty &&
          !results.every((r) => r == ConnectivityResult.none);
      if (mounted) {
        setState(() {
          _isOnline = online;
          _checking = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _isOnline = false;
          _checking = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_checking) {
      return const Scaffold(
        backgroundColor: Color(0xFF003087),
        body: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              CircularProgressIndicator(color: Color(0xFFFFD700)),
              SizedBox(height: 16),
              Text('Starting...',
                  style: TextStyle(color: Colors.white, fontSize: 14)),
            ],
          ),
        ),
      );
    }

    // Check Supabase session (works online)
    final session = Supabase.instance.client.auth.currentSession;

    if (session != null) {
      // Has active session - go to app
      return MainScreen(isOffline: !_isOnline);
    }

    // No active Supabase session - check local saved session
    if (_wasLoggedIn && !_isOnline) {
      // Was logged in before + now offline
      // Allow access with cached data
      return MainScreen(isOffline: true);
    }

    // Not logged in + offline = show offline login screen
    if (!_isOnline) {
      return _OfflineLoginScreen(onRetry: _checkConnectivity);
    }

    // Online + not logged in = show login
    return const AuthScreen();
  }
}

class _OfflineLoginScreen extends StatefulWidget {
  final VoidCallback onRetry;
  const _OfflineLoginScreen({required this.onRetry});

  @override
  State<_OfflineLoginScreen> createState() => _OfflineLoginScreenState();
}

class _OfflineLoginScreenState extends State<_OfflineLoginScreen>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _pulseAnim;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 2),
    )..repeat(reverse: true);
    _pulseAnim = Tween<double>(begin: 0.8, end: 1.1).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeInOut),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(
        children: [
          SizedBox.expand(
            child: Image.asset(
              'assets/images/bisubal.jpg',
              fit: BoxFit.cover,
              color: Colors.black.withValues(alpha: 0.75),
              colorBlendMode: BlendMode.darken,
            ),
          ),
          Positioned(
            top: 0, left: 0, right: 0,
            child: Container(
                height: 4, color: const Color(0xFFFFD700)),
          ),
          SafeArea(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    ClipOval(
                      child: Image.asset(
                        'assets/images/bisu_logo.webp',
                        width: 80, height: 80, fit: BoxFit.cover,
                      ),
                    ),
                    const SizedBox(height: 12),
                    const Text('BISU Balilihan Campus',
                        style: TextStyle(
                            color: Color(0xFFFFD700),
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 1)),
                    const Text('Document Management System',
                        style: TextStyle(
                            color: Colors.white70, fontSize: 11)),
                    const SizedBox(height: 40),
                    ScaleTransition(
                      scale: _pulseAnim,
                      child: Container(
                        padding: const EdgeInsets.all(24),
                        decoration: BoxDecoration(
                          color: Colors.red.withValues(alpha: 0.15),
                          shape: BoxShape.circle,
                          border: Border.all(
                              color: Colors.red.withValues(alpha: 0.4),
                              width: 2),
                        ),
                        child: const Icon(Icons.wifi_off_rounded,
                            color: Colors.red, size: 52),
                      ),
                    ),
                    const SizedBox(height: 24),
                    const Text('No Internet Connection',
                        style: TextStyle(
                            color: Colors.white,
                            fontSize: 22,
                            fontWeight: FontWeight.bold),
                        textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                            color: Colors.white.withValues(alpha: 0.15)),
                      ),
                      child: const Text(
                        'You need internet to log in for the first time.\n\n'
                        'If you have logged in before, open the app while connected to internet first, '
                        'then you can use it offline.',
                        style: TextStyle(
                            color: Colors.white70,
                            fontSize: 12,
                            height: 1.6),
                        textAlign: TextAlign.center,
                      ),
                    ),
                    const SizedBox(height: 20),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.amber.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                            color: Colors.amber.withValues(alpha: 0.3)),
                      ),
                      child: const Row(
                        children: [
                          Icon(Icons.tips_and_updates_rounded,
                              color: Colors.amber, size: 16),
                          SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Tip: Log in once with internet, then the app works offline automatically!',
                              style: TextStyle(
                                  color: Colors.amber,
                                  fontSize: 11,
                                  height: 1.4),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 28),
                    SizedBox(
                      width: double.infinity,
                      height: 52,
                      child: ElevatedButton.icon(
                        onPressed: widget.onRetry,
                        icon: const Icon(Icons.refresh_rounded, size: 20),
                        label: const Text('Try Again',
                            style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.bold)),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFFFFD700),
                          foregroundColor: const Color(0xFF003087),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14)),
                          elevation: 4,
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Auto-checking every 3 seconds...',
                      style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.3),
                          fontSize: 10),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Positioned(
            bottom: 24, left: 0, right: 0,
            child: Text(
              '© 2026 BISU Balilihan Campus · R.A. 9470 Compliant',
              style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.2), fontSize: 10),
              textAlign: TextAlign.center,
            ),
          ),
        ],
      ),
    );
  }
}
