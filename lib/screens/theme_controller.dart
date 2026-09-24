import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Controls the app's light/dark appearance, app-wide.
///
/// Office standard for this system: it always OPENS in day/light mode —
/// it never follows the phone's own system dark-mode setting, so a user
/// whose phone happens to be in dark mode does not land on a dark app by
/// surprise. Dark mode is opt-in only, via the "Dark Mode" switch in
/// More/Settings (see main_screen.dart's _buildMoreScreen). Once someone
/// explicitly turns it on, that personal choice is remembered for next
/// time they open the app — it isn't re-asked on every launch, but it is
/// never the *default* for a fresh install or a user who never touched
/// the switch.
final ValueNotifier<ThemeMode> themeModeNotifier =
    ValueNotifier(ThemeMode.light);

const _kDarkModeKey = 'dark_mode_enabled';

/// Call once at startup, before runApp(), so the correct theme is
/// already set on the very first frame — this avoids a flash of light
/// mode for someone who previously chose dark.
Future<void> loadSavedThemeMode() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final isDark = prefs.getBool(_kDarkModeKey) ?? false;
    themeModeNotifier.value = isDark ? ThemeMode.dark : ThemeMode.light;
  } catch (_) {
    // Can't read preferences (e.g. very first cold start edge case) —
    // fall back to the office-standard default: light mode.
    themeModeNotifier.value = ThemeMode.light;
  }
}

/// Flip the app's theme and remember the choice. Called from the Dark
/// Mode switch in More/Settings.
Future<void> setDarkModeEnabled(bool enabled) async {
  themeModeNotifier.value = enabled ? ThemeMode.dark : ThemeMode.light;
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kDarkModeKey, enabled);
  } catch (_) {
    // Non-fatal — the toggle still applies for this session even if it
    // fails to persist for next time.
  }
}

bool get isDarkModeEnabled => themeModeNotifier.value == ThemeMode.dark;

// BISU Balilihan Campus palette. Light is the primary "office" look;
// dark keeps the same navy/gold identity but on dark surfaces, so the
// app is still recognizably itself at night rather than a generic
// Material dark theme.
final ThemeData lightAppTheme = ThemeData(
  brightness: Brightness.light,
  colorScheme: ColorScheme.fromSeed(
    seedColor: const Color(0xFF003087),
    brightness: Brightness.light,
  ),
  scaffoldBackgroundColor: const Color(0xFFF5F6FA),
  useMaterial3: true,
  fontFamily: 'Roboto',
);

final ThemeData darkAppTheme = ThemeData(
  brightness: Brightness.dark,
  colorScheme: ColorScheme.fromSeed(
    seedColor: const Color(0xFF003087),
    brightness: Brightness.dark,
  ),
  scaffoldBackgroundColor: const Color(0xFF0A1628),
  cardColor: const Color(0xFF11213A),
  useMaterial3: true,
  fontFamily: 'Roboto',
);
