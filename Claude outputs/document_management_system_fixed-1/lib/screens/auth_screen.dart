import 'dart:io';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'activity_logger.dart';
import 'main_screen.dart';

class AuthScreen extends StatefulWidget {
  const AuthScreen({super.key});

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  final supabase = Supabase.instance.client;
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _obscurePassword = true;
  bool _isLoading = false;

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  void _showSnack(String msg, Color color) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: color,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    ));
  }

  Future<void> _login() async {
    final email = _emailController.text.trim();
    final password = _passwordController.text.trim();

    if (email.isEmpty || password.isEmpty) {
      _showSnack('Please enter both email and password', Colors.orange);
      return;
    }

    setState(() => _isLoading = true);

    // On a slow/weak connection a single quick attempt can fail even
    // though the internet is genuinely working — so we give it a few
    // tries with a longer timeout before telling the user it failed.
    const maxAttempts = 3;
    for (int attempt = 1; attempt <= maxAttempts; attempt++) {
      try {
        final authResponse = await supabase.auth
            .signInWithPassword(email: email, password: password)
            .timeout(const Duration(seconds: 25));

        final user = authResponse.user;
        if (user == null) {
          throw Exception('Invalid login credentials');
        }

        final profile = await supabase
            .from('users')
            .select()
            .eq('id', user.id)
            .single()
            .timeout(const Duration(seconds: 25));

        // Supabase Auth and the users profile are separate — a deactivated
        // account (see Manage Users / Staff Management) can still pass
        // signInWithPassword, so block it here instead.
        if (profile['is_active'] == false) {
          await supabase.auth.signOut();
          _showSnack(
            'This account has been deactivated. Contact your administrator.',
            Colors.red,
          );
          if (mounted) setState(() => _isLoading = false);
          return;
        }

        // Save session locally so the app can detect an existing
        // login and continue working offline next time it's opened.
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('is_logged_in', true);
        await prefs.setString('user_id', user.id);
        await prefs.setString('user_email', profile['email'] ?? email);
        await prefs.setString('user_name', profile['name'] ?? '');
        await prefs.setString('user_role', profile['role'] ?? 'staff');

        await ActivityLogger.log('Logged in');

        if (mounted) {
          Navigator.of(context).pushReplacement(
            MaterialPageRoute(builder: (_) => const MainScreen()),
          );
        }
        break; // success — stop retrying
      } catch (e) {
        final isLastAttempt = attempt == maxAttempts;

        if (_isWeakConnectionError(e) && !isLastAttempt) {
          _showSnack(
            'Weak connection, retrying ($attempt/$maxAttempts)...',
            Colors.orange,
          );
          await Future.delayed(Duration(seconds: attempt * 2));
          continue;
        }

        _showSnack(_friendlyLoginError(e), Colors.red);
        break;
      }
    }

    if (mounted) setState(() => _isLoading = false);
  }

  // Only errors caused by a slow/flaky network are worth silently
  // retrying — wrong credentials or a missing account should fail fast.
  bool _isWeakConnectionError(Object e) {
    final msg = e.toString();
    return e is SocketException ||
        msg.contains('SocketException') ||
        msg.contains('Failed host lookup') ||
        msg.contains('AuthRetryableFetchException') ||
        msg.contains('TimeoutException');
  }

  // Turns raw exceptions (SocketException, AuthApiException, etc.) into a
  // short message a non-technical user can actually understand.
  String _friendlyLoginError(Object e) {
    final msg = e.toString();

    if (e is SocketException ||
        msg.contains('SocketException') ||
        msg.contains('Failed host lookup') ||
        msg.contains('AuthRetryableFetchException')) {
      return 'No internet connection. Please check your network and try again.';
    }
    if (msg.contains('Invalid login credentials')) {
      return 'Incorrect email or password. Please try again.';
    }
    if (msg.contains('Email not confirmed')) {
      return 'This account is not yet confirmed. Please contact your administrator.';
    }
    if (msg.contains('TimeoutException') || msg.contains('timed out')) {
      return 'The connection timed out. Please check your network and try again.';
    }
    if (msg.contains('PostgrestException')) {
      return 'We could not load your account details. Please try again or contact your administrator.';
    }
    return 'Login failed. Please check your details and try again.';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF003087),
      body: Stack(
        fit: StackFit.expand,
        children: [
          // Full-screen navy gradient background
          Container(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0xFF003087), Color(0xFF0A1628)],
              ),
            ),
          ),
          // Faint campus photo behind everything
          Positioned.fill(
            child: Opacity(
              opacity: 0.12,
              child: Image.asset('assets/images/bisubal.jpg',
                  fit: BoxFit.cover),
            ),
          ),
          // Gold accent bar at the very top
          Positioned(
            top: 0, left: 0, right: 0,
            child: Container(height: 4, color: const Color(0xFFFFD700)),
          ),

          SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(24, 32, 24, 24),
              child: Column(
                children: [
                  const SizedBox(height: 12),

                  // Glowing seal
                  Container(
                    padding: const EdgeInsets.all(4),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                          color: const Color(0xFFFFD700), width: 3),
                      boxShadow: [
                        BoxShadow(
                          color: const Color(0xFFFFD700).withOpacity(0.45),
                          blurRadius: 36,
                          spreadRadius: 4,
                        ),
                      ],
                    ),
                    child: ClipOval(
                      child: Image.asset('assets/images/bisu_logo.webp',
                          width: 130, height: 130, fit: BoxFit.cover),
                    ),
                  ),
                  const SizedBox(height: 20),

                  const Text(
                    'BOHOL ISLAND STATE UNIVERSITY',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 15,
                      color: Color(0xFFFFD700),
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1.2,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Balilihan Campus',
                    style: TextStyle(
                        fontSize: 14, color: Colors.white.withOpacity(0.75)),
                  ),
                  const SizedBox(height: 14),
                  Container(
                    width: 48,
                    height: 2,
                    color: const Color(0xFFFFD700),
                  ),
                  const SizedBox(height: 14),
                  const Text(
                    'Document Management System',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 16, color: Colors.white),
                  ),

                  const SizedBox(height: 32),

                  // Frosted glass sign-in card
                  ClipRRect(
                    borderRadius: BorderRadius.circular(24),
                    child: BackdropFilter(
                      filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(24),
                        decoration: BoxDecoration(
                          color: Colors.white.withOpacity(0.10),
                          borderRadius: BorderRadius.circular(24),
                          border: Border.all(
                              color: Colors.white.withOpacity(0.18)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Sign In',
                              style: TextStyle(
                                fontSize: 24,
                                fontWeight: FontWeight.bold,
                                color: Colors.white,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Access your account to continue',
                              style: TextStyle(
                                  fontSize: 13,
                                  color: Colors.white.withOpacity(0.65)),
                            ),
                            const SizedBox(height: 22),

                            // Email
                            _glassField(
                              controller: _emailController,
                              hint: 'Email Address',
                              icon: Icons.mail_outline_rounded,
                              keyboardType: TextInputType.emailAddress,
                            ),
                            const SizedBox(height: 14),

                            // Password
                            _glassField(
                              controller: _passwordController,
                              hint: 'Password',
                              icon: Icons.lock_outline_rounded,
                              obscure: _obscurePassword,
                              onSubmitted: (_) => _login(),
                              suffix: IconButton(
                                icon: Icon(
                                  _obscurePassword
                                      ? Icons.visibility_off_outlined
                                      : Icons.visibility_outlined,
                                  color: Colors.white.withOpacity(0.6),
                                  size: 20,
                                ),
                                onPressed: () => setState(() =>
                                    _obscurePassword = !_obscurePassword),
                              ),
                            ),
                            const SizedBox(height: 26),

                            // Sign in button
                            SizedBox(
                              width: double.infinity,
                              height: 54,
                              child: ElevatedButton(
                                onPressed: _isLoading ? null : _login,
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: const Color(0xFFFFD700),
                                  foregroundColor: const Color(0xFF003087),
                                  elevation: 4,
                                  shadowColor:
                                      const Color(0xFFFFD700).withOpacity(0.5),
                                  shape: RoundedRectangleBorder(
                                      borderRadius:
                                          BorderRadius.circular(14)),
                                ),
                                child: _isLoading
                                    ? const SizedBox(
                                        width: 22,
                                        height: 22,
                                        child: CircularProgressIndicator(
                                            strokeWidth: 2.5,
                                            color: Color(0xFF003087)),
                                      )
                                    : const Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          Icon(Icons.login_rounded, size: 20),
                                          SizedBox(width: 8),
                                          Text(
                                            'SIGN IN',
                                            style: TextStyle(
                                                fontSize: 15,
                                                fontWeight: FontWeight.bold,
                                                letterSpacing: 1),
                                          ),
                                        ],
                                      ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),

                  const SizedBox(height: 20),
                  Text(
                    'Access is restricted to authorized BISU personnel',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        fontSize: 12, color: Colors.white.withOpacity(0.55)),
                  ),
                  const SizedBox(height: 20),
                  Text(
                    'BISU DMS v1.0 · R.A. 9470 Compliant',
                    style: TextStyle(
                        fontSize: 10, color: Colors.white.withOpacity(0.35)),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _glassField({
    required TextEditingController controller,
    required String hint,
    required IconData icon,
    TextInputType keyboardType = TextInputType.text,
    bool obscure = false,
    Widget? suffix,
    void Function(String)? onSubmitted,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white.withOpacity(0.18)),
      ),
      child: TextField(
        controller: controller,
        keyboardType: keyboardType,
        obscureText: obscure,
        onSubmitted: onSubmitted,
        style: const TextStyle(color: Colors.white, fontSize: 14),
        decoration: InputDecoration(
          hintText: hint,
          hintStyle: TextStyle(color: Colors.white.withOpacity(0.55)),
          prefixIcon: Icon(icon, color: Colors.white.withOpacity(0.7), size: 20),
          suffixIcon: suffix,
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        ),
      ),
    );
  }
}
