import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemNavigator;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'auth_screen.dart';
import 'office_clusters.dart';
import 'upload_screen.dart';
import 'scanner_screen.dart';
import 'dashboard_screen.dart';
import 'retention_screen.dart';
import 'staff_documents_screen.dart';
import 'admin_documents_hub_screen.dart';
import 'qr_scanner_screen.dart';
import 'manage_users_screen.dart';
import 'categories_screen.dart';
import 'audit_trail_screen.dart';
import 'admin_staff_screen.dart';
import 'activity_logger.dart';
import 'retention_notifier.dart';
import 'notifications_screen.dart';
import 'dco_offices_screen.dart';
import 'document_requests_screen.dart';
import 'manage_templates_screen.dart';
import 'manage_document_codes_screen.dart';
import 'letterhead_screen.dart';
import 'document_code_parser.dart';
import 'theme_controller.dart';

class MainScreen extends StatefulWidget {
  final bool isOffline;
  const MainScreen({super.key, this.isOffline = false});

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen> {
  String? userRole;
  String? userName;
  String? userEmail;
  // The office this Admin/Staff account is assigned to (full display
  // name, e.g. "Human Resource Management" rather than a bare code) —
  // null for Super Admin, who isn't tied to a single office. Shown on
  // the profile card in the More tab so an Admin/Staff account always
  // makes clear which office it represents.
  String? _officeName;
  bool isLoading = true;
  int _currentIndex = 0;
  List<Map<String, dynamic>> _recentActivity = [];
  Map<String, int> _stats = {'docs': 0, 'users': 0, 'pending': 0};
  bool _hasRetentionPermission = false;
  int _unreadNotifications = 0;

  @override
  void initState() {
    super.initState();
    _loadUserData();
    // Loads the Super Admin's editable DocType/Cluster/Division codes
    // (see ManageDocumentCodesScreen and document_codes_migration.sql)
    // so classification uses the latest additions from app startup —
    // not awaited, since the parser already ships with the current
    // codes as a fallback and shouldn't block the home screen from
    // showing.
    DocumentCodeParser.loadFromSupabase(Supabase.instance.client);
  }

  Future<void> _loadUserData() async {
    try {
      final user = Supabase.instance.client.auth.currentUser;
      if (user != null) {
        final response = await Supabase.instance.client
            .from('users')
            .select()
            .eq('id', user.id)
            .single();
        final categoryId = response['category_id']?.toString();
        setState(() {
          userRole = response['role'];
          userName = response['name'];
          userEmail = response['email'];
          // Check retention permission
          final perms = response['permissions'];
          if (userRole == 'super_admin') {
            _hasRetentionPermission = true;
          } else if (perms != null && perms is Map) {
            _hasRetentionPermission = perms['retention'] == true;
          } else {
            _hasRetentionPermission = false;
          }
          isLoading = false;
        });
        // Look up the office name separately rather than joining it onto
        // the query above — Super Admin has no category_id at all, and
        // this shouldn't block the rest of the profile from loading if
        // it fails for any reason.
        if (categoryId != null) {
          try {
            final cat = await Supabase.instance.client
                .from('categories')
                .select('name')
                .eq('id', categoryId)
                .maybeSingle();
            if (mounted) {
              setState(() {
                _officeName =
                    OfficeClusters.displayName(cat?['name']?.toString());
              });
            }
          } catch (_) {
            // Leave _officeName null — the profile card just omits the
            // office line rather than showing an error for this.
          }
        }
        _loadStats();
        _loadActivity();
        _checkNotifications();
      }
    } catch (e) {
      setState(() => isLoading = false);
    }
  }

  // Turns the passive "you'd have to remember to check" retention
  // screen into an actual notification: scans for anything newly
  // overdue/expiring on every app open (for whoever has retention
  // permission — always the Document Control Officer, and any
  // admin/staff account she's granted it to), then loads the unread
  // count for the bell icon. See retention_notifier.dart.
  Future<void> _checkNotifications() async {
    // Retention alerts themselves are still only ever generated for
    // whoever actually has retention permission — unrelated to this
    // check. But Send to Office / Document Requests notifications
    // (document_sent, document_opened, document_requested,
    // request_fulfilled) apply to every Admin and the Super Admin
    // regardless of retention permission, so the unread badge below
    // can't stay gated the same way the retention scan is.
    if (_hasRetentionPermission) {
      await RetentionNotifier.checkAndCreateNotifications();
    }
    if (!_hasRetentionPermission &&
        userRole != 'admin' &&
        userRole != 'super_admin') {
      return;
    }
    final count = await RetentionNotifier.unreadCount();
    if (mounted) setState(() => _unreadNotifications = count);
  }

  Future<void> _openNotifications() async {
    await Navigator.push(context,
        MaterialPageRoute(builder: (_) => const NotificationsScreen()));
    // Refresh the badge count in case anything was read/changed while
    // the notifications screen was open.
    final count = await RetentionNotifier.unreadCount();
    if (mounted) setState(() => _unreadNotifications = count);
  }

  Future<void> _loadStats() async {
    try {
      final docs = await Supabase.instance.client
          .from('documents').select();
      final users = await Supabase.instance.client
          .from('users').select();
      final pending = await Supabase.instance.client
          .from('documents').select().eq('status', 'pending');
      if (mounted) {
        setState(() {
          _stats = {
            'docs': (docs as List).length,
            'users': (users as List).length,
            'pending': (pending as List).length,
          };
        });
      }
    } catch (e) {
      // Stats are a nice-to-have on the home screen — leave the last
      // known values on screen rather than showing an error for this.
    }
  }

  Future<void> _loadActivity() async {
    try {
      final userId = Supabase.instance.client.auth.currentUser?.id;
      var query = Supabase.instance.client.from('documents').select();

      // The Super Admin (DCO) is the records office itself, so her Home
      // screen legitimately shows everything, system-wide. Everyone
      // else — Admin or Staff — should only ever see THEIR OWN uploads
      // here, same as their My Documents tab; without this filter,
      // this query had no scope at all and showed the 5 most recent
      // documents from EVERY office to EVERYONE, e.g. a CCIS Staff
      // account seeing a CTAS Admin's upload on their own dashboard.
      if (userRole != 'super_admin' && userId != null) {
        query = query.eq('uploaded_by', userId);
      }

      final recent =
          await query.order('created_at', ascending: false).limit(5);
      if (mounted) {
        setState(() {
          _recentActivity =
              List<Map<String, dynamic>>.from(recent);
        });
      }
    } catch (e) {
      // Recent-activity list is best-effort — leave it empty/stale on
      // failure rather than surfacing an error on the home screen.
    }
  }

  Future<void> _logout() async {
    showDialog(
      context: context,
      builder: (dialogContext) {
        // Local to this dialog's lifetime — toggled via setDialogState
        // below so the dialog can show a spinner while signing out
        // without needing any state on MainScreen itself.
        bool isLoggingOut = false;
        return StatefulBuilder(
          builder: (dialogContext, setDialogState) => AlertDialog(
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16)),
            title: const Row(
              children: [
                Icon(Icons.logout, color: Colors.red, size: 20),
                SizedBox(width: 8),
                Text('Logout'),
              ],
            ),
            content: Text(isLoggingOut
                ? 'Logging you out…'
                : 'Are you sure you want to logout?'),
            actions: [
              TextButton(
                onPressed: isLoggingOut
                    ? null
                    : () => Navigator.pop(dialogContext),
                child: const Text('Cancel'),
              ),
              ElevatedButton(
                onPressed: isLoggingOut
                    ? null
                    : () async {
                        // Show the spinner and keep the dialog open —
                        // previously it closed immediately and left the
                        // user staring at the same screen with nothing
                        // visibly happening while signOut() worked (or
                        // hung) in the background, which read as "stuck".
                        setDialogState(() => isLoggingOut = true);
                        // Log this before signing out — once signed out
                        // there's no current user id left to attach the
                        // log entry to. ActivityLogger already swallows
                        // its own failures, so it never blocks this.
                        await ActivityLogger.log('Logged out');
                        try {
                          // A dropped/weak connection used to leave this
                          // call hanging forever with no timeout and no
                          // fallback — that was the actual "stuck on
                          // logout" bug. On success, main.dart's
                          // Supabase auth-state listener still handles
                          // clearing the saved session and navigating to
                          // AuthScreen the moment `signOut()` fires, via
                          // pushAndRemoveUntil (wipes the whole nav
                          // stack, not just the top route).
                          await Supabase.instance.client.auth
                              .signOut()
                              .timeout(const Duration(seconds: 12));
                        } catch (_) {
                          // signOut() didn't confirm with the server in
                          // time, or errored outright (e.g. no
                          // internet). Don't leave the user stuck —
                          // end the LOCAL session ourselves and go
                          // straight to AuthScreen. They'll simply need
                          // to log in again once back online, same as
                          // the rest of the app already treats a lost
                          // connection.
                          final prefs =
                              await SharedPreferences.getInstance();
                          await prefs.setBool('is_logged_in', false);
                          await prefs.remove('user_id');
                          await prefs.remove('user_email');
                          await prefs.remove('user_role');
                          await prefs.remove('user_name');
                          if (dialogContext.mounted) {
                            Navigator.of(dialogContext, rootNavigator: true)
                                .pushAndRemoveUntil(
                              MaterialPageRoute(
                                  builder: (_) => const AuthScreen()),
                              (route) => false,
                            );
                          }
                        }
                      },
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.red,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8)),
                ),
                child: isLoggingOut
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white),
                      )
                    : const Text('Logout'),
              ),
            ],
          ),
        );
      },
    );
  }

  // The Home tab is the root of the app — there's no screen "behind" it
  // to pop back to, so its back arrow (see _buildHeader) asks to close
  // the app instead of silently doing nothing.
  void _confirmExitApp() {
    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.exit_to_app_rounded, color: Color(0xFF003087), size: 20),
            SizedBox(width: 8),
            Text('Exit App'),
          ],
        ),
        content: const Text('Are you sure you want to close the app?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(dialogContext);
              SystemNavigator.pop();
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF003087),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8)),
            ),
            child: const Text('Exit'),
          ),
        ],
      ),
    );
  }

  Color get _themeColor {
    if (userRole == 'super_admin') return const Color(0xFF003087);
    if (userRole == 'admin') return const Color(0xFF1565C0);
    return const Color(0xFF1B7A3E);
  }

  String get _roleLabel {
    if (userRole == 'super_admin') return 'Super Administrator';
    if (userRole == 'admin') return 'Department Administrator';
    return 'Staff Personnel';
  }

  IconData get _roleIcon {
    if (userRole == 'super_admin') return Icons.verified_user_rounded;
    if (userRole == 'admin') return Icons.business_rounded;
    return Icons.badge_rounded;
  }

  List<Widget> get _screens {
    if (userRole == 'super_admin') {
      // The DCO no longer scans/identifies documents herself — her
      // fourth tab is Templates instead of Scanner. Admin/Staff still
      // scan (see the other branches below); those scans are now
      // matched against whichever templates the DCO defines here. See
      // manage_templates_screen.dart and templates_migration.sql.
      return [
        _buildSuperAdminHome(),
        // The Documents tab now opens straight into the same
        // office -> Admin/Staff structure as the More menu's "Offices"
        // item, instead of the old flat everything-at-once list — that
        // flat list was the exact thing that gets confusing once an
        // office has many documents from many people. AllDocumentsScreen
        // itself is unchanged and still does the actual document
        // listing once a specific office (and Admin/Staff bucket) is
        // picked — see office_members_screen.dart.
        DcoOfficesScreen(
            isActive: _currentIndex == 1,
            onBack: () => setState(() => _currentIndex = 0)),
        // Template mode: the DCO no longer files actual DOCUMENTS
        // through Upload (that moved to each office's Admin/Staff
        // account — see the 'admin'/else branches below); this tab now
        // adds TEMPLATES straight from an already-digital file (a
        // blank form she has as a Word/PDF file), the same destination
        // as scanning one in via the Templates tab, just without
        // needing a physical paper to scan. See upload_screen.dart's
        // isTemplateMode doc comment.
        UploadScreen(
          onBack: () => setState(() => _currentIndex = 0),
          isTemplateMode: true,
        ),
        ManageTemplatesScreen(
            onBack: () => setState(() => _currentIndex = 0)),
        _buildMoreScreen(),
      ];
    } else if (userRole == 'admin') {
      return [
        _buildAdminHome(),
        // Was StaffDocumentsScreen (own uploads only) — now a folder
        // hub: one folder per Staff member in this office, plus "My
        // Documents" for the Admin's own uploads. See
        // admin_documents_hub_screen.dart.
        AdminDocumentsHubScreen(
            onBack: () => setState(() => _currentIndex = 0),
            isActive: _currentIndex == 1),
        UploadScreen(onBack: () => setState(() => _currentIndex = 0)),
        ScannerScreen(onBack: () => setState(() => _currentIndex = 0)),
        _buildMoreScreen(),
      ];
    } else {
      return [
        _buildStaffHome(),
        StaffDocumentsScreen(
            onBack: () => setState(() => _currentIndex = 0),
            isActive: _currentIndex == 1),
        UploadScreen(onBack: () => setState(() => _currentIndex = 0)),
        ScannerScreen(onBack: () => setState(() => _currentIndex = 0)),
      ];
    }
  }

  List<BottomNavigationBarItem> get _navItems {
    if (userRole == 'super_admin') {
      // No Scanner tab for the DCO, and her Upload tab is retitled
      // "New Template" — she reviews/checks documents and defines
      // Document Types (the classification rule source) instead of
      // filing documents herself; actual document intake (scan or
      // upload) now only happens through an office's Admin/Staff
      // account. See _screens above and upload_screen.dart's
      // isTemplateMode doc comment.
      return [
        BottomNavigationBarItem(
          icon: const Icon(Icons.home_rounded),
          activeIcon: Icon(Icons.home_rounded, color: _themeColor),
          label: 'Home',
        ),
        BottomNavigationBarItem(
          icon: const Icon(Icons.folder_rounded),
          activeIcon: Icon(Icons.folder_rounded, color: _themeColor),
          label: 'Documents',
        ),
        BottomNavigationBarItem(
          icon: Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: _themeColor,
              shape: BoxShape.circle,
            ),
            child: const Icon(Icons.add_rounded,
                color: Colors.white, size: 22),
          ),
          label: 'New Template',
        ),
        BottomNavigationBarItem(
          icon: const Icon(Icons.description_rounded),
          activeIcon: Icon(Icons.description_rounded, color: _themeColor),
          label: 'Types',
        ),
        BottomNavigationBarItem(
          icon: const Icon(Icons.more_horiz_rounded),
          activeIcon: Icon(Icons.more_horiz_rounded,
              color: _themeColor),
          label: 'More',
        ),
      ];
    } else if (userRole == 'admin') {
      return [
        BottomNavigationBarItem(
          icon: const Icon(Icons.home_rounded),
          activeIcon: Icon(Icons.home_rounded, color: _themeColor),
          label: 'Home',
        ),
        BottomNavigationBarItem(
          icon: const Icon(Icons.folder_rounded),
          activeIcon: Icon(Icons.folder_rounded, color: _themeColor),
          label: 'Documents',
        ),
        BottomNavigationBarItem(
          icon: Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: _themeColor,
              shape: BoxShape.circle,
            ),
            child: const Icon(Icons.add_rounded,
                color: Colors.white, size: 22),
          ),
          label: 'Upload',
        ),
        BottomNavigationBarItem(
          icon: const Icon(Icons.document_scanner_rounded),
          activeIcon: Icon(Icons.document_scanner_rounded,
              color: _themeColor),
          label: 'Scanner',
        ),
        BottomNavigationBarItem(
          icon: const Icon(Icons.more_horiz_rounded),
          activeIcon: Icon(Icons.more_horiz_rounded,
              color: _themeColor),
          label: 'More',
        ),
      ];
    } else {
      return [
        BottomNavigationBarItem(
          icon: const Icon(Icons.home_rounded),
          activeIcon: Icon(Icons.home_rounded, color: _themeColor),
          label: 'Home',
        ),
        BottomNavigationBarItem(
          icon: const Icon(Icons.folder_rounded),
          activeIcon: Icon(Icons.folder_rounded, color: _themeColor),
          label: 'My Docs',
        ),
        BottomNavigationBarItem(
          icon: Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: _themeColor,
              shape: BoxShape.circle,
            ),
            child: const Icon(Icons.add_rounded,
                color: Colors.white, size: 22),
          ),
          label: 'Upload',
        ),
        BottomNavigationBarItem(
          icon: const Icon(Icons.document_scanner_rounded),
          activeIcon: Icon(Icons.document_scanner_rounded,
              color: _themeColor),
          label: 'Scanner',
        ),
      ];
    }
  }

  @override
  Widget build(BuildContext context) {
    if (isLoading) {
      return Scaffold(
        body: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              ClipOval(
                child: Image.asset(
                    'assets/images/bisu_logo.webp',
                    width: 60, height: 60, fit: BoxFit.cover),
              ),
              const SizedBox(height: 16),
              const CircularProgressIndicator(),
            ],
          ),
        ),
      );
    }

    return PopScope(
      canPop: false,
      onPopInvoked: (didPop) {
        if (didPop) return;
        if (_currentIndex != 0) {
          setState(() => _currentIndex = 0);
        } else {
          // Already on the Home tab — the hardware/gesture back button
          // used to just do nothing here. Now it matches the new Home
          // tab back arrow: ask before closing the app instead of
          // silently swallowing the press.
          _confirmExitApp();
        }
      },
      child: Scaffold(
        body: IndexedStack(
          index: _currentIndex,
          children: _screens,
        ),
        // Bottom nav is the one piece of chrome visible no matter which
        // tab/role screen is showing, so it's the first thing made
        // theme-aware — individual screens (each with their own nested
        // Scaffold) still need their own pass, coming next.
        bottomNavigationBar: Builder(
          builder: (context) {
            final isDarkMode =
                Theme.of(context).brightness == Brightness.dark;
            final navBg =
                isDarkMode ? const Color(0xFF11213A) : Colors.white;
            return Container(
              decoration: BoxDecoration(
                color: navBg,
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: isDarkMode ? 0.3 : 0.08),
                    blurRadius: 20,
                    offset: const Offset(0, -5),
                  ),
                ],
                borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(24),
                  topRight: Radius.circular(24),
                ),
              ),
              child: ClipRRect(
                borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(24),
                  topRight: Radius.circular(24),
                ),
                child: BottomNavigationBar(
                  currentIndex: _currentIndex,
                  onTap: (index) =>
                      setState(() => _currentIndex = index),
                  type: BottomNavigationBarType.fixed,
                  backgroundColor: navBg,
                  selectedItemColor: _themeColor,
                  unselectedItemColor: isDarkMode
                      ? Colors.grey.shade600
                      : Colors.grey.shade400,
                  selectedFontSize: 11,
                  unselectedFontSize: 10,
                  elevation: 0,
                  items: _navItems,
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  // ── SHARED HEADER ───────────────────────────────────────────
  Widget _buildHeader({required Color bgColor, double height = 220}) {
    return SliverAppBar(
      expandedHeight: height,
      floating: false,
      pinned: true,
      backgroundColor: bgColor,
      automaticallyImplyLeading: false,
      // Home is the root tab — there's nothing to pop back to — so this
      // leading arrow asks to exit the app instead, rather than the tab
      // simply having no back affordance at all.
      leading: IconButton(
        icon: const Icon(Icons.arrow_back, color: Colors.white),
        onPressed: _confirmExitApp,
      ),
      actions: [
        // Admin and Super Admin always get the bell — Send to Office and
        // Document Requests notifications apply to them regardless of
        // retention permission. Staff/others keep the original
        // retention-only gating.
        if (_hasRetentionPermission ||
            userRole == 'admin' ||
            userRole == 'super_admin')
          Stack(
            clipBehavior: Clip.none,
            children: [
              IconButton(
                icon: const Icon(Icons.notifications_outlined,
                    color: Colors.white70),
                onPressed: _openNotifications,
              ),
              if (_unreadNotifications > 0)
                Positioned(
                  top: 8,
                  right: 6,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                    constraints: const BoxConstraints(minWidth: 16),
                    decoration: BoxDecoration(
                      color: const Color(0xFFC62828),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: bgColor, width: 1.5),
                    ),
                    child: Text(
                      _unreadNotifications > 9 ? '9+' : '$_unreadNotifications',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 9,
                          fontWeight: FontWeight.bold),
                    ),
                  ),
                ),
            ],
          ),
        IconButton(
          icon: const Icon(Icons.logout_rounded,
              color: Colors.white70),
          onPressed: _logout,
        ),
      ],
      flexibleSpace: FlexibleSpaceBar(
        background: Stack(
          fit: StackFit.expand,
          children: [
            Image.asset(
              'assets/images/bisubal.jpg',
              fit: BoxFit.cover,
              color: Colors.black.withValues(alpha: 0.6),
              colorBlendMode: BlendMode.darken,
            ),
            Positioned(
              bottom: 0, left: 0, right: 0,
              child: Container(
                  height: 3, color: const Color(0xFFFFD700)),
            ),
            Positioned(
              bottom: 20, left: 20, right: 70,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      ClipOval(
                        child: Image.asset(
                            'assets/images/bisu_logo.webp',
                            width: 22, height: 22,
                            fit: BoxFit.cover),
                      ),
                      const SizedBox(width: 6),
                      const Text('BISU Balilihan Campus',
                          style: TextStyle(
                              color: Colors.white70,
                              fontSize: 10)),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Hello, ${userName ?? 'User'}!',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 24,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                          color: Colors.white.withValues(alpha: 0.3)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(_roleIcon,
                            size: 12, color: Colors.white),
                        const SizedBox(width: 4),
                        Text(_roleLabel,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            )),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── SUPER ADMIN HOME ────────────────────────────────────────
  Widget _buildSuperAdminHome() {
    return Scaffold(
      // Office standard: the home screen background is always white,
      // regardless of role — only the header band and the Quick Access
      // tiles keep their brand colors. This used to be a dark navy
      // background for super_admin specifically; the office use case
      // calls for the same clean light look every role gets.
      backgroundColor: Colors.white,
      body: RefreshIndicator(
        onRefresh: () async {
          await _loadStats();
          await _loadActivity();
        },
        child: CustomScrollView(
          slivers: [
            _buildHeader(bgColor: const Color(0xFF003087)),
            SliverPadding(
              padding: const EdgeInsets.all(16),
              sliver: SliverList(
                delegate: SliverChildListDelegate([
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(child: _statCard('Documents',
                          _stats['docs'].toString(),
                          Icons.folder_rounded,
                          const Color(0xFF1565C0))),
                      const SizedBox(width: 10),
                      Expanded(child: _statCard('Users',
                          _stats['users'].toString(),
                          Icons.people_rounded,
                          const Color(0xFF1B7A3E))),
                      const SizedBox(width: 10),
                      Expanded(child: _statCard('Uploaded',
                          _stats['pending'].toString(),
                          Icons.pending_actions_rounded,
                          _stats['pending']! > 0
                              ? const Color(0xFFC62828)
                              : const Color(0xFFFFD700))),
                    ],
                  ),
                  const SizedBox(height: 20),
                  _lightSectionLabel('QUICK ACCESS', _themeColor),
                  const SizedBox(height: 12),
                  GridView.count(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    crossAxisCount: 3,
                    crossAxisSpacing: 10,
                    mainAxisSpacing: 10,
                    childAspectRatio: 0.85,
                    children: [
                      _quickTile(Icons.folder_copy_rounded,
                          'All Docs', const Color(0xFF1565C0),
                          () => setState(() => _currentIndex = 1)),
                      _quickTile(Icons.bar_chart_rounded,
                          'Dashboard', const Color(0xFF6A1B9A),
                          () => Navigator.push(context,
                              MaterialPageRoute(builder: (_) =>
                                  const DashboardScreen()))),
                      _quickTile(
                          Icons.notifications_active_rounded,
                          'Retention',
                          _stats['pending']! > 0
                              ? const Color(0xFFC62828)
                              : const Color(0xFF00838F),
                          () => Navigator.push(context,
                              MaterialPageRoute(builder: (_) =>
                                  const RetentionScreen()))),
                      _quickTile(Icons.people_rounded,
                          'Users', const Color(0xFF00838F),
                          () => Navigator.push(context,
                              MaterialPageRoute(builder: (_) =>
                                  const ManageUsersScreen()))),
                      _quickTile(Icons.category_rounded,
                          'Categories', const Color(0xFFE65100),
                          () => Navigator.push(context,
                              MaterialPageRoute(builder: (_) =>
                                  const CategoriesScreen()))),
                      _quickTile(Icons.history_rounded,
                          'Audit Trail', const Color(0xFFFFD700),
                          () => Navigator.push(context,
                              MaterialPageRoute(builder: (_) =>
                                  const AuditTrailScreen()))),
                    ],
                  ),
                  const SizedBox(height: 20),
                  _lightSectionLabel('RECENT ACTIVITY', _themeColor),
                  const SizedBox(height: 12),
                  ..._recentActivity
                      .map((doc) => _lightActivityItem(doc, _themeColor)),
                  if (_recentActivity.isEmpty)
                    Container(
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        color: Colors.grey.shade50,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: Colors.grey.shade100),
                      ),
                      child: Center(
                        child: Text('No recent activity',
                            style: TextStyle(
                                color: Colors.grey.shade400, fontSize: 13)),
                      ),
                    ),
                  const SizedBox(height: 20),
                ]),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // Documents only ever have status 'pending' or 'archived' (no
  // approve/reject workflow), so we show 'pending' to the user as
  // "Uploaded" instead of the raw, approval-sounding DB value.
  String _statusLabel(String status) =>
      status == 'archived' ? 'ARCHIVED' : 'UPLOADED';

  String _timeAgo(String dateStr) {
    try {
      final date = DateTime.parse(dateStr);
      final diff = DateTime.now().difference(date);
      if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
      if (diff.inHours < 24) return '${diff.inHours}h ago';
      if (diff.inDays < 7) return '${diff.inDays}d ago';
      return '${date.day}/${date.month}/${date.year}';
    } catch (_) {
      return '';
    }
  }

  String _cleanName(String fileName) {
    if (fileName.startsWith('SCAN_') || fileName.startsWith('DOC_')) {
      final parts = fileName.split('_');
      if (parts.length > 1) {
        final ts = parts[1].split('.').first;
        if (ts.length > 8) {
          try {
            final date =
                DateTime.fromMillisecondsSinceEpoch(int.parse(ts));
            final ext = fileName.split('.').last;
            return 'Scan ${date.day}/${date.month}/${date.year}.$ext';
          } catch (_) {}
        }
      }
    }
    final regex = RegExp(r'^\d{10,}_(.+)$');
    final match = regex.firstMatch(fileName);
    if (match != null) return match.group(1) ?? fileName;
    return fileName;
  }

  Widget _quickTile(IconData icon, String label,
      Color color, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: color.withValues(alpha: 0.25)),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.2),
                shape: BoxShape.circle,
              ),
              child: Icon(icon, color: color, size: 22),
            ),
            const SizedBox(height: 8),
            Text(label,
                style: TextStyle(
                  color: color,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
                textAlign: TextAlign.center),
          ],
        ),
      ),
    );
  }

  Widget _statCard(String label, String value,
      IconData icon, Color color) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Column(
        children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(height: 6),
          Text(value,
              style: TextStyle(
                color: color,
                fontSize: 22,
                fontWeight: FontWeight.bold,
              )),
          Text(label,
              style: TextStyle(
                color: color.withValues(alpha: 0.7),
                fontSize: 9,
                fontWeight: FontWeight.w500,
              )),
        ],
      ),
    );
  }

  // ── MORE SCREEN ─────────────────────────────────────────────
  Widget _buildMoreScreen() {
    final isDark = userRole == 'super_admin';
    final bgColor = isDark ? const Color(0xFF0A1628) : Colors.white;
    final textColor = isDark ? Colors.white : const Color(0xFF1A1A1A);

    return Scaffold(
      backgroundColor: bgColor,
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // "More" is a bottom-nav tab too, so — same as every other
              // tab — its back arrow goes to the Home tab rather than
              // being left off just because there's no pushed route to
              // pop.
              Row(
                children: [
                  IconButton(
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                    icon: Icon(Icons.arrow_back, color: textColor),
                    onPressed: () => setState(() => _currentIndex = 0),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              // Profile card
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: _themeColor.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: _themeColor.withValues(alpha: 0.2)),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 52, height: 52,
                      decoration: BoxDecoration(
                        color: _themeColor,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Center(
                        child: Text(
                          (userName ?? 'U')[0].toUpperCase(),
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 22,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(userName ?? 'User',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                                color: textColor,
                              )),
                          Text(userEmail ?? '',
                              style: TextStyle(
                                fontSize: 11,
                                color: Colors.grey.shade500,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis),
                          const SizedBox(height: 4),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 2),
                            decoration: BoxDecoration(
                              color: _themeColor.withValues(alpha: 0.1),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(_roleLabel,
                                style: TextStyle(
                                  fontSize: 10,
                                  color: _themeColor,
                                  fontWeight: FontWeight.w600,
                                )),
                          ),
                          // Which office this account is assigned to —
                          // Super Admin has none (oversees every office),
                          // so this line is simply omitted for her.
                          if (_officeName != null) ...[
                            const SizedBox(height: 6),
                            Row(
                              children: [
                                Icon(Icons.business_rounded,
                                    size: 12,
                                    color: Colors.grey.shade500),
                                const SizedBox(width: 4),
                                Expanded(
                                  child: Text(_officeName!,
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: Colors.grey.shade600,
                                        fontWeight: FontWeight.w600,
                                      ),
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis),
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 24),

              // Super Admin menu
              if (userRole == 'super_admin') ...[
                _moreMenuItem(Icons.people_rounded,
                    'Manage Users', 'Add, edit, delete all users',
                    const Color(0xFF00838F),
                    () => Navigator.push(context, MaterialPageRoute(
                        builder: (_) => const ManageUsersScreen()))),
                _moreMenuItem(Icons.business_rounded,
                    'Offices', 'Browse documents one office at a time',
                    const Color(0xFF1565C0),
                    () => Navigator.push(context, MaterialPageRoute(
                        builder: (_) => const DcoOfficesScreen()))),
                _moreMenuItem(Icons.category_rounded,
                    'Office Categories', 'Manage BISU office categories',
                    const Color(0xFFE65100),
                    () => Navigator.push(context, MaterialPageRoute(
                        builder: (_) => const CategoriesScreen()))),
                _moreMenuItem(Icons.bar_chart_rounded,
                    'Dashboard', 'View statistics and analytics',
                    const Color(0xFF6A1B9A),
                    () => Navigator.push(context, MaterialPageRoute(
                        builder: (_) => const DashboardScreen()))),
                _moreMenuItem(Icons.notifications_active_rounded,
                    'Retention Alerts', 'Monitor document deadlines',
                    const Color(0xFFC62828),
                    () => Navigator.push(context, MaterialPageRoute(
                        builder: (_) => const RetentionScreen()))),
                _moreMenuItem(Icons.history_rounded,
                    'Audit Trail', 'View all user activity logs',
                    const Color(0xFFFFD700),
                    () => Navigator.push(context, MaterialPageRoute(
                        builder: (_) => const AuditTrailScreen()))),
                _moreMenuItem(Icons.qr_code_scanner_rounded,
                    'Scan QR Code', 'Open document via QR',
                    const Color(0xFF1565C0),
                    () => Navigator.push(context, MaterialPageRoute(
                        builder: (_) => const QRScannerScreen()))),
                _moreMenuItem(Icons.qr_code_2_rounded,
                    'Manage Document Codes',
                    'Add new DocType/Cluster/Division codes',
                    const Color(0xFF00838F),
                    () => Navigator.push(context, MaterialPageRoute(
                        builder: (_) => const ManageDocumentCodesScreen()))),
                _moreMenuItem(Icons.branding_watermark_rounded,
                    'Manage Letterhead',
                    'Set the official header used on generated PDFs',
                    const Color(0xFF6A1B9A),
                    () => Navigator.push(context, MaterialPageRoute(
                        builder: (_) => const LetterheadScreen()))),
                _moreMenuItem(Icons.mark_email_unread_rounded,
                    'Document Requests',
                    'Ask an office for a document, or see their requests',
                    const Color(0xFF00897B),
                    () => Navigator.push(context, MaterialPageRoute(
                        builder: (_) => const DocumentRequestsScreen()))),
              ]
              // Admin menu
              else if (userRole == 'admin') ...[
                _moreMenuItem(Icons.people_rounded,
                    'Staff Management', 'Add and manage staff accounts',
                    const Color(0xFF1B7A3E),
                    () => Navigator.push(context, MaterialPageRoute(
                        builder: (_) => const AdminStaffScreen()))),
                _moreMenuItem(Icons.mark_email_unread_rounded,
                    'Document Requests',
                    'Ask the DCO for a document, or see their requests',
                    const Color(0xFF00897B),
                    () => Navigator.push(context, MaterialPageRoute(
                        builder: (_) => const DocumentRequestsScreen()))),
                if (_hasRetentionPermission)
                  _moreMenuItem(Icons.notifications_active_rounded,
                      'Retention Alerts', 'Monitor document deadlines',
                      const Color(0xFFC62828),
                      () => Navigator.push(context, MaterialPageRoute(
                          builder: (_) => const RetentionScreen()))),
                _moreMenuItem(Icons.qr_code_scanner_rounded,
                    'Scan QR Code', 'Open document via QR',
                    const Color(0xFF6A1B9A),
                    () => Navigator.push(context, MaterialPageRoute(
                        builder: (_) => const QRScannerScreen()))),
              ],

              const SizedBox(height: 8),
              if (userRole == 'staff' && _hasRetentionPermission)
                _moreMenuItem(Icons.notifications_active_rounded,
                    'Retention Alerts', 'Monitor document deadlines',
                    const Color(0xFFC62828),
                    () => Navigator.push(context, MaterialPageRoute(
                        builder: (_) => const RetentionScreen()))),
              _darkModeToggle(isDark),
              _moreMenuItem(Icons.logout_rounded,
                  'Logout', 'Sign out of your account',
                  Colors.red, _logout),
              const SizedBox(height: 24),

              // App info
              Center(
                child: Column(
                  children: [
                    ClipOval(
                      child: Image.asset(
                          'assets/images/bisu_logo.webp',
                          width: 40, height: 40, fit: BoxFit.cover),
                    ),
                    const SizedBox(height: 8),
                    Text('BISU DMS v1.0',
                        style: TextStyle(
                            fontSize: 12,
                            color: Colors.grey.shade400,
                            fontWeight: FontWeight.w500)),
                    Text('Balilihan Campus © 2026',
                        style: TextStyle(
                            fontSize: 10, color: Colors.grey.shade400)),
                    const SizedBox(height: 4),
                    Text('R.A. 9470 Compliant',
                        style: TextStyle(
                            fontSize: 10, color: Colors.grey.shade400)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // Dark Mode switch — the actual app-wide theme control (separate from
  // the `roleDark` styling super_admin's own More screen already uses
  // for its navy look). Reads/writes theme_controller.dart's global
  // ThemeMode notifier directly, so flipping it re-themes every screen
  // immediately without needing a full app restart.
  Widget _darkModeToggle(bool roleDark) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: themeModeNotifier,
      builder: (context, mode, _) {
        final isDarkModeOn = mode == ThemeMode.dark;
        return Container(
          margin: const EdgeInsets.only(bottom: 10),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: roleDark ? Colors.white.withValues(alpha: 0.05) : Colors.white,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: roleDark
                  ? Colors.white.withValues(alpha: 0.08)
                  : Colors.grey.shade100,
            ),
            boxShadow: roleDark
                ? []
                : [
                    BoxShadow(
                      color: Colors.grey.withValues(alpha: 0.06),
                      blurRadius: 8,
                      offset: const Offset(0, 3),
                    ),
                  ],
          ),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFF6A1B9A).withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                    isDarkModeOn
                        ? Icons.dark_mode_rounded
                        : Icons.light_mode_rounded,
                    color: const Color(0xFF6A1B9A),
                    size: 20),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Dark Mode',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: roleDark
                              ? Colors.white
                              : const Color(0xFF6A1B9A),
                        )),
                    Text(
                        isDarkModeOn
                            ? 'On — the app opens in light mode by default'
                            : 'Off — office standard, always opens this way',
                        style: TextStyle(
                          fontSize: 11,
                          color: roleDark
                              ? Colors.white.withValues(alpha: 0.4)
                              : Colors.grey.shade500,
                        )),
                  ],
                ),
              ),
              Switch(
                value: isDarkModeOn,
                activeThumbColor: const Color(0xFF6A1B9A),
                onChanged: (val) => setDarkModeEnabled(val),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _moreMenuItem(IconData icon, String title,
      String subtitle, Color color, VoidCallback onTap) {
    final isDark = userRole == 'super_admin';
    return GestureDetector(
      onTap: onTap,
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: isDark ? Colors.white.withValues(alpha: 0.05) : Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: isDark
                ? Colors.white.withValues(alpha: 0.08)
                : Colors.grey.shade100,
          ),
          boxShadow: isDark
              ? []
              : [
                  BoxShadow(
                    color: Colors.grey.withValues(alpha: 0.06),
                    blurRadius: 8,
                    offset: const Offset(0, 3),
                  ),
                ],
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, color: color, size: 20),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: isDark ? Colors.white : color,
                      )),
                  Text(subtitle,
                      style: TextStyle(
                        fontSize: 11,
                        color: isDark
                            ? Colors.white.withValues(alpha: 0.4)
                            : Colors.grey.shade500,
                      )),
                ],
              ),
            ),
            Icon(Icons.chevron_right_rounded,
                size: 18,
                color: isDark
                    ? Colors.white.withValues(alpha: 0.3)
                    : Colors.grey.shade400),
          ],
        ),
      ),
    );
  }

  // ── ADMIN HOME ──────────────────────────────────────────────
  Widget _buildAdminHome() {
    return Scaffold(
      backgroundColor: const Color(0xFFF0F4FF),
      body: RefreshIndicator(
        onRefresh: () async => await _loadActivity(),
        child: CustomScrollView(
          slivers: [
            _buildHeader(bgColor: const Color(0xFF1565C0)),
            SliverPadding(
              padding: const EdgeInsets.all(16),
              sliver: SliverList(
                delegate: SliverChildListDelegate([
                  const SizedBox(height: 8),
                  _lightSectionLabel('QUICK ACTIONS',
                      const Color(0xFF1565C0)),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(child: _colorCard(
                        Icons.folder_open_rounded,
                        'My Documents', 'View department files',
                        const Color(0xFF1565C0),
                        () => setState(() => _currentIndex = 1),
                      )),
                      const SizedBox(width: 12),
                      Expanded(child: _colorCard(
                        Icons.cloud_upload_rounded,
                        'Upload File', 'Submit new document',
                        const Color(0xFF00838F),
                        () => setState(() => _currentIndex = 2),
                      )),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(child: _colorCard(
                        Icons.document_scanner_rounded,
                        'Scan Doc', 'OCR document scan',
                        const Color(0xFF6A1B9A),
                        () => setState(() => _currentIndex = 3),
                      )),
                      const SizedBox(width: 12),
                      Expanded(child: _colorCard(
                        Icons.people_rounded,
                        'Staff Mgmt', 'Manage staff accounts',
                        const Color(0xFF1B7A3E),
                        () => Navigator.push(context,
                            MaterialPageRoute(builder: (_) =>
                                const AdminStaffScreen())),
                      )),
                    ],
                  ),
                  // FIX: this used to be nested INSIDE the Row above
                  // (as an extra, un-Expanded child) instead of sitting
                  // after it as its own row. A Row can't lay out a
                  // whole other Row full of Expanded children as a
                  // direct child like that — Expanded needs a bounded
                  // width, and a Row gives its children unbounded width
                  // unless they're wrapped in Expanded/Flexible
                  // themselves. That threw a layout error on every
                  // build for any admin/staff with retention
                  // permission, which is exactly why the whole Home tab
                  // rendered blank for dr_sheila.olaguir specifically.
                  if (_hasRetentionPermission) ...[
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(child: _colorCard(
                          Icons.notifications_active_rounded,
                          'Retention Alerts', 'Monitor deadlines',
                          const Color(0xFFC62828),
                          () => Navigator.push(context,
                              MaterialPageRoute(builder: (_) =>
                                  const RetentionScreen())),
                        )),
                        const SizedBox(width: 12),
                        const Expanded(child: SizedBox()),
                      ],
                    ),
                  ],
                  const SizedBox(height: 20),
                  _lightSectionLabel('RECENT ACTIVITY',
                      const Color(0xFF1565C0)),
                  const SizedBox(height: 12),
                  ..._recentActivity.map((doc) =>
                      _lightActivityItem(doc, const Color(0xFF1565C0))),
                  if (_recentActivity.isEmpty)
                    Container(
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Center(
                        child: Text('No recent activity',
                            style: TextStyle(color: Colors.grey)),
                      ),
                    ),
                  const SizedBox(height: 20),
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: const Color(0xFF1565C0).withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                          color: const Color(0xFF1565C0).withValues(alpha: 0.2)),
                    ),
                    child: const Row(
                      children: [
                        Icon(Icons.info_outline_rounded,
                            color: Color(0xFF1565C0), size: 16),
                        SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'As Department Administrator, you can manage your office documents and staff accounts. Contact Super Admin for system-wide access.',
                            style: TextStyle(
                                fontSize: 11, color: Color(0xFF1565C0)),
                          ),
                        ),
                      ],
                    ),
                  ),
                ]),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── STAFF HOME ──────────────────────────────────────────────
  Widget _buildStaffHome() {
    return Scaffold(
      backgroundColor: const Color(0xFFF0F7F4),
      body: RefreshIndicator(
        onRefresh: () async => await _loadActivity(),
        child: CustomScrollView(
          slivers: [
            _buildHeader(bgColor: const Color(0xFF1B7A3E)),
            SliverPadding(
              padding: const EdgeInsets.all(16),
              sliver: SliverList(
                delegate: SliverChildListDelegate([
                  const SizedBox(height: 8),
                  // Upload CTA
                  GestureDetector(
                    onTap: () => setState(() => _currentIndex = 2),
                    child: Container(
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          colors: [Color(0xFF1B7A3E), Color(0xFF2E7D52)],
                        ),
                        borderRadius: BorderRadius.circular(18),
                        boxShadow: [
                          BoxShadow(
                            color: const Color(0xFF1B7A3E).withValues(alpha: 0.3),
                            blurRadius: 12,
                            offset: const Offset(0, 6),
                          ),
                        ],
                      ),
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: const Icon(Icons.cloud_upload_rounded,
                                color: Colors.white, size: 28),
                          ),
                          const SizedBox(width: 16),
                          const Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('Upload Document',
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 16,
                                      fontWeight: FontWeight.bold,
                                    )),
                                SizedBox(height: 4),
                                Text('Tap to submit a new document',
                                    style: TextStyle(
                                      color: Colors.white70,
                                      fontSize: 12,
                                    )),
                              ],
                            ),
                          ),
                          const Icon(Icons.arrow_forward_ios_rounded,
                              color: Colors.white54, size: 16),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),
                  _lightSectionLabel('QUICK ACTIONS', const Color(0xFF1B7A3E)),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(child: _colorCard(
                        Icons.folder_open_rounded,
                        'My Documents', 'View your files',
                        const Color(0xFF1B7A3E),
                        () => setState(() => _currentIndex = 1),
                      )),
                      const SizedBox(width: 12),
                      Expanded(child: _colorCard(
                        Icons.document_scanner_rounded,
                        'Scan Document', 'OCR scan + upload',
                        const Color(0xFF00838F),
                        () => setState(() => _currentIndex = 3),
                      )),
                    ],
                  ),
                  if (_hasRetentionPermission) ...[
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(child: _colorCard(
                          Icons.notifications_active_rounded,
                          'Retention Alerts', 'Monitor deadlines',
                          const Color(0xFFC62828),
                          () => Navigator.push(context,
                              MaterialPageRoute(builder: (_) =>
                                  const RetentionScreen())),
                        )),
                        const SizedBox(width: 12),
                        const Expanded(child: SizedBox()),
                      ],
                    ),
                  ],
                  const SizedBox(height: 20),
                  _lightSectionLabel('MY RECENT UPLOADS',
                      const Color(0xFF1B7A3E)),
                  const SizedBox(height: 12),
                  ..._recentActivity.map((doc) =>
                      _lightActivityItem(doc, const Color(0xFF1B7A3E))),
                  if (_recentActivity.isEmpty)
                    Container(
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Center(
                        child: Text('No uploads yet',
                            style: TextStyle(color: Colors.grey)),
                      ),
                    ),
                  const SizedBox(height: 20),
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: const Color(0xFF1B7A3E).withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                          color: const Color(0xFF1B7A3E).withValues(alpha: 0.2)),
                    ),
                    child: const Row(
                      children: [
                        Icon(Icons.info_outline_rounded,
                            color: Color(0xFF1B7A3E), size: 16),
                        SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Documents you upload will be reviewed by the administrator.',
                            style: TextStyle(
                                fontSize: 11, color: Color(0xFF1B7A3E)),
                          ),
                        ),
                      ],
                    ),
                  ),
                ]),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _colorCard(IconData icon, String title,
      String subtitle, Color color, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: color.withValues(alpha: 0.15)),
          boxShadow: [
            BoxShadow(
              color: color.withValues(alpha: 0.08),
              blurRadius: 10,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, color: color, size: 22),
            ),
            const SizedBox(height: 12),
            Text(title,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
                  color: color,
                )),
            Text(subtitle,
                style: TextStyle(
                  fontSize: 10,
                  color: Colors.grey.shade500,
                )),
          ],
        ),
      ),
    );
  }

  Widget _lightActivityItem(Map doc, Color color) {
    final fileName = doc['file_name'] ?? 'Unknown';
    final status = doc['status'] ?? 'pending';
    final date = doc['created_at'] != null
        ? _timeAgo(doc['created_at'])
        : '';
    final statusColor =
        status == 'archived' ? Colors.grey : const Color(0xFFF57C00);

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.grey.shade100),
        boxShadow: [
          BoxShadow(
            color: Colors.grey.withValues(alpha: 0.05),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(Icons.insert_drive_file_rounded,
                color: color, size: 18),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _cleanName(fileName),
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF1A1A1A),
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(date,
                    style: TextStyle(
                        fontSize: 10, color: Colors.grey.shade400)),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: statusColor.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              _statusLabel(status),
              style: TextStyle(
                fontSize: 9,
                fontWeight: FontWeight.bold,
                color: statusColor,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _lightSectionLabel(String text, Color color) {
    return Row(
      children: [
        Container(
          width: 3, height: 14,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(width: 8),
        Text(text,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: color.withValues(alpha: 0.7),
              letterSpacing: 1,
            )),
      ],
    );
  }
}
