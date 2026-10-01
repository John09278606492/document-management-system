import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'auth_screen.dart';
import 'upload_screen.dart';
import 'all_documents_screen.dart';
import 'categories_screen.dart';
import 'manage_users_screen.dart';
import 'dashboard_screen.dart';
import 'retention_screen.dart';
import 'staff_documents_screen.dart';
import 'scanner_screen.dart';
import 'qr_scanner_screen.dart';
import 'office_clusters.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  String? userRole;
  String? userName;
  String? userEmail;
  // This account's office (Admin/Staff only — Super Admin oversees every
  // office, so there's no single one to show). Joined in from
  // categories(name) the same way manage_users_screen.dart and
  // admin_staff_screen.dart already do it.
  String? userOffice;
  bool isLoading = true;

  @override
  void initState() {
    super.initState();
    _loadUserData();
  }

  Future<void> _loadUserData() async {
    try {
      final user = Supabase.instance.client.auth.currentUser;
      if (user != null) {
        final response = await Supabase.instance.client
            .from('users')
            .select('*, categories(name)')
            .eq('id', user.id)
            .single();
        final cat = response['categories'];
        setState(() {
          userRole = response['role'];
          userName = response['name'];
          userEmail = response['email'];
          userOffice = (cat is Map && cat['name'] != null)
              ? OfficeClusters.displayName(cat['name'].toString())
              : null;
          isLoading = false;
        });
      }
    } catch (e) {
      setState(() => isLoading = false);
    }
  }

  Future<void> _logout() async {
    await Supabase.instance.client.auth.signOut();
    if (mounted) {
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => const AuthScreen()),
      );
    }
  }

  void _navigate(String title) {
    if (title == 'Upload Document') {
      Navigator.push(context,
          MaterialPageRoute(builder: (_) => const UploadScreen()));
    } else if (title == 'All Documents') {
      Navigator.push(context,
          MaterialPageRoute(builder: (_) => const AllDocumentsScreen()));
    } else if (title == 'My Documents' ||
        title == 'Search Documents' ||
        title == 'Search' ||
        title == 'History') {
      Navigator.push(context,
          MaterialPageRoute(builder: (_) => const StaffDocumentsScreen()));
    } else if (title == 'Categories') {
      Navigator.push(context,
          MaterialPageRoute(builder: (_) => const CategoriesScreen()));
    } else if (title == 'Manage Users') {
      Navigator.push(context,
          MaterialPageRoute(builder: (_) => const ManageUsersScreen()));
    } else if (title == 'Dashboard') {
      Navigator.push(context,
          MaterialPageRoute(builder: (_) => const DashboardScreen()));
    } else if (title == 'Retention Alerts') {
      Navigator.push(context,
          MaterialPageRoute(builder: (_) => const RetentionScreen()));
    } else if (title == 'Scan Document') {
      Navigator.push(context,
          MaterialPageRoute(builder: (_) => const ScannerScreen()));
    } else if (title == 'Scan QR Code') {
      Navigator.push(context,
          MaterialPageRoute(builder: (_) => const QRScannerScreen()));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (isLoading) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }
    if (userRole == 'super_admin') return _buildSuperAdminScreen();
    if (userRole == 'admin') return _buildAdminScreen();
    return _buildStaffScreen();
  }

  // ============================================================
  // SUPER ADMIN — Dark navy + gold, full control
  // ============================================================
  Widget _buildSuperAdminScreen() {
    return Scaffold(
      backgroundColor: const Color(0xFF0A1628),
      body: Column(
        children: [
          _superAdminHeader(),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(height: 4),
                  _sectionLabel('QUICK ACCESS'),
                  const SizedBox(height: 12),
                  Row(children: [
                    Expanded(child: _superAdminCard(Icons.folder_copy, 'All Documents', 'View & manage', const Color(0xFF1565C0))),
                    const SizedBox(width: 12),
                    Expanded(child: _superAdminCard(Icons.dashboard, 'Dashboard', 'Statistics', const Color(0xFF6A1B9A))),
                  ]),
                  const SizedBox(height: 12),
                  Row(children: [
                    Expanded(child: _superAdminCard(Icons.upload_file, 'Upload Document', 'Add new file', const Color(0xFF1B7A3E))),
                    const SizedBox(width: 12),
                    Expanded(child: _superAdminCard(Icons.notifications_active, 'Retention Alerts', 'Expiry alerts', const Color(0xFFC62828))),
                  ]),
                  const SizedBox(height: 12),
                  Row(children: [
                    Expanded(child: _superAdminCard(Icons.document_scanner, 'Scan Document', 'Scan + OCR', const Color(0xFF00838F))),
                    const SizedBox(width: 12),
                    Expanded(child: _superAdminCard(Icons.qr_code_scanner, 'Scan QR Code', 'Open via QR', const Color(0xFF6A1B9A))),
                  ]),
                  const SizedBox(height: 24),
                  _sectionLabel('MANAGEMENT'),
                  const SizedBox(height: 12),
                  _superAdminListCard(Icons.people, 'Manage Users', 'Add, edit and delete system users', const Color(0xFF00838F)),
                  const SizedBox(height: 8),
                  _superAdminListCard(Icons.category, 'Categories', 'Organize document categories', const Color(0xFFE65100)),
                  const SizedBox(height: 24),
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.05),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.verified_user, color: Color(0xFFFFD700), size: 16),
                        const SizedBox(width: 8),
                        Text(
                          'BISU DMS v1.0  ·  Super Admin  ·  ${DateTime.now().year}',
                          style: const TextStyle(color: Colors.white38, fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _superAdminHeader() {
    return Container(
      width: double.infinity,
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF0A1628), Color(0xFF1a3a6b)],
        ),
      ),
      child: Stack(
        children: [
          Positioned.fill(
            child: Opacity(
              opacity: 0.1,
              child: Image.asset('assets/images/bisubal.jpg', fit: BoxFit.cover),
            ),
          ),
          Positioned(bottom: 0, left: 0, right: 0,
            child: Container(height: 2, color: const Color(0xFFFFD700))),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(2),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(color: const Color(0xFFFFD700), width: 2),
                        ),
                        child: ClipOval(
                          child: Image.asset('assets/images/bisu_logo.webp',
                              width: 32, height: 32, fit: BoxFit.cover),
                        ),
                      ),
                      const SizedBox(width: 10),
                      const Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('BOHOL ISLAND STATE UNIVERSITY',
                              style: TextStyle(fontSize: 9, color: Color(0xFFFFD700),
                                  fontWeight: FontWeight.w800, letterSpacing: 0.8)),
                          Text('Document Management System',
                              style: TextStyle(fontSize: 10, color: Colors.white70)),
                        ],
                      ),
                      const Spacer(),
                      GestureDetector(
                        onTap: _logout,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(color: Colors.white.withValues(alpha: 0.2)),
                          ),
                          child: const Row(
                            children: [
                              Icon(Icons.logout, color: Colors.white70, size: 14),
                              SizedBox(width: 4),
                              Text('Logout', style: TextStyle(color: Colors.white70, fontSize: 12)),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Container(
                        width: 48,
                        height: 48,
                        decoration: BoxDecoration(
                          gradient: const LinearGradient(
                            colors: [Color(0xFFFFD700), Color(0xFFFFB300)],
                          ),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Center(
                          child: Text(
                            (userName ?? 'S')[0].toUpperCase(),
                            style: const TextStyle(
                              color: Color(0xFF0A1628),
                              fontSize: 20,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(userName ?? 'Super Admin',
                              style: const TextStyle(color: Colors.white, fontSize: 17,
                                  fontWeight: FontWeight.bold)),
                          const SizedBox(height: 4),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                            decoration: BoxDecoration(
                              color: const Color(0xFFFFD700).withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: const Color(0xFFFFD700).withValues(alpha: 0.4)),
                            ),
                            child: const Row(
                              children: [
                                Icon(Icons.verified_user, size: 11, color: Color(0xFFFFD700)),
                                SizedBox(width: 4),
                                Text('Super Administrator',
                                    style: TextStyle(color: Color(0xFFFFD700),
                                        fontSize: 11, fontWeight: FontWeight.w600)),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionLabel(String text) {
    return Row(
      children: [
        Container(
          width: 3, height: 14,
          decoration: BoxDecoration(
            color: const Color(0xFFFFD700),
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(width: 8),
        Text(text,
            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700,
                color: Colors.white54, letterSpacing: 1.2)),
      ],
    );
  }

  Widget _superAdminCard(IconData icon, String title, String subtitle, Color color) {
    return GestureDetector(
      onTap: () => _navigate(title),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: color.withValues(alpha: 0.3)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.2),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, color: color, size: 24),
            ),
            const SizedBox(height: 12),
            Text(title, style: const TextStyle(fontSize: 13,
                fontWeight: FontWeight.bold, color: Colors.white)),
            Text(subtitle, style: TextStyle(fontSize: 11,
                color: Colors.white.withValues(alpha: 0.5))),
          ],
        ),
      ),
    );
  }

  Widget _superAdminListCard(IconData icon, String title, String subtitle, Color color) {
    return GestureDetector(
      onTap: () => _navigate(title),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.05),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(icon, color: color, size: 22),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: const TextStyle(fontSize: 14,
                      fontWeight: FontWeight.w600, color: Colors.white)),
                  Text(subtitle, style: TextStyle(fontSize: 11,
                      color: Colors.white.withValues(alpha: 0.4))),
                ],
              ),
            ),
            Icon(Icons.arrow_forward_ios, size: 14,
                color: Colors.white.withValues(alpha: 0.3)),
          ],
        ),
      ),
    );
  }

  // ============================================================
  // ADMIN — Blue + white, department head design
  // ============================================================
  Widget _buildAdminScreen() {
    return Scaffold(
      backgroundColor: const Color(0xFFF0F4FF),
      body: Column(
        children: [
          // Admin Header
          Container(
            width: double.infinity,
            decoration: const BoxDecoration(color: Color(0xFF1565C0)),
            child: Stack(
              children: [
                Positioned.fill(
                  child: Opacity(
                    opacity: 0.1,
                    child: Image.asset('assets/images/bisubal.jpg', fit: BoxFit.cover),
                  ),
                ),
                Positioned(bottom: 0, left: 0, right: 0,
                    child: Container(height: 3, color: const Color(0xFFFFD700))),
                SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            ClipOval(
                              child: Image.asset('assets/images/bisu_logo.webp',
                                  width: 30, height: 30, fit: BoxFit.cover),
                            ),
                            const SizedBox(width: 8),
                            const Text('BISU · Document Management System',
                                style: TextStyle(fontSize: 11, color: Colors.white70)),
                            const Spacer(),
                            GestureDetector(
                              onTap: _logout,
                              child: const Icon(Icons.logout, color: Colors.white70, size: 20),
                            ),
                          ],
                        ),
                        const SizedBox(height: 20),
                        Row(
                          children: [
                            Container(
                              width: 52,
                              height: 52,
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(color: const Color(0xFFFFD700), width: 2),
                              ),
                              child: Center(
                                child: Text(
                                  (userName ?? 'A')[0].toUpperCase(),
                                  style: const TextStyle(
                                    color: Color(0xFF1565C0),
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
                                  Text(
                                    'Hello, ${userName?.split(' ').first ?? 'Admin'}!',
                                    style: const TextStyle(color: Colors.white,
                                        fontSize: 19, fontWeight: FontWeight.bold),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 4,
                                    crossAxisAlignment: WrapCrossAlignment.center,
                                    children: [
                                      Container(
                                        margin: const EdgeInsets.only(top: 4),
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 10, vertical: 3),
                                        decoration: BoxDecoration(
                                          color: Colors.white.withValues(alpha: 0.2),
                                          borderRadius: BorderRadius.circular(10),
                                        ),
                                        child: const Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(Icons.business, size: 11, color: Colors.white),
                                            SizedBox(width: 4),
                                            Text('Department Administrator',
                                                style: TextStyle(color: Colors.white,
                                                    fontSize: 11, fontWeight: FontWeight.w600)),
                                          ],
                                        ),
                                      ),
                                      if (userOffice != null)
                                        Container(
                                          margin: const EdgeInsets.only(top: 4),
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 10, vertical: 3),
                                          decoration: BoxDecoration(
                                            color: Colors.white.withValues(alpha: 0.12),
                                            borderRadius: BorderRadius.circular(10),
                                            border: Border.all(
                                                color: Colors.white.withValues(alpha: 0.3)),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              const Icon(Icons.apartment_rounded,
                                                  size: 11, color: Colors.white),
                                              const SizedBox(width: 4),
                                              ConstrainedBox(
                                                constraints:
                                                    const BoxConstraints(maxWidth: 160),
                                                child: Text(userOffice!,
                                                    style: const TextStyle(color: Colors.white,
                                                        fontSize: 11, fontWeight: FontWeight.w600),
                                                    maxLines: 1,
                                                    overflow: TextOverflow.ellipsis),
                                              ),
                                            ],
                                          ),
                                        ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),

          // Admin body
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(height: 4),

                  // Upload quick action
                  GestureDetector(
                    onTap: () => _navigate('Upload Document'),
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          colors: [Color(0xFF1565C0), Color(0xFF1976D2)],
                        ),
                        borderRadius: BorderRadius.circular(16),
                        boxShadow: [
                          BoxShadow(
                            color: const Color(0xFF1565C0).withValues(alpha: 0.3),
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
                            child: const Icon(Icons.cloud_upload,
                                color: Colors.white, size: 28),
                          ),
                          const SizedBox(width: 16),
                          const Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('Upload Document',
                                    style: TextStyle(color: Colors.white,
                                        fontSize: 16, fontWeight: FontWeight.bold)),
                                SizedBox(height: 4),
                                Text('Submit a new document for review',
                                    style: TextStyle(color: Colors.white70, fontSize: 12)),
                              ],
                            ),
                          ),
                          const Icon(Icons.arrow_forward_ios,
                              color: Colors.white54, size: 16),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),

                  const Text('My Department',
                      style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold,
                          color: Color(0xFF1565C0))),
                  const SizedBox(height: 12),

                  _adminCard(Icons.folder_open, 'My Documents',
                      'View your department documents', const Color(0xFF1565C0), 'View'),
                  const SizedBox(height: 10),
                  _adminCard(Icons.document_scanner, 'Scan Document',
                      'Scan a physical document', const Color(0xFF00838F), 'Scan'),
                  const SizedBox(height: 10),
                  _adminCard(Icons.qr_code_scanner, 'Scan QR Code',
                      'Open document via QR code', const Color(0xFF6A1B9A), 'Scan QR'),
                  const SizedBox(height: 10),
                  _adminCard(Icons.search, 'Search Documents',
                      'Find documents by name or category', const Color(0xFF1565C0), 'Search'),
                  const SizedBox(height: 20),

                  // Info
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: const Color(0xFF1565C0).withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                          color: const Color(0xFF1565C0).withValues(alpha: 0.2)),
                    ),
                    child: const Row(
                      children: [
                        Icon(Icons.info_outline, color: Color(0xFF1565C0), size: 16),
                        SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'As a Department Administrator, you can view and manage documents from your office. Contact the Super Admin for system-wide access.',
                            style: TextStyle(fontSize: 11, color: Color(0xFF1565C0)),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _adminCard(IconData icon, String title, String subtitle,
      Color color, String label) {
    return GestureDetector(
      onTap: () => _navigate(title),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          boxShadow: [
            BoxShadow(
              color: Colors.grey.withValues(alpha: 0.08),
              blurRadius: 8,
              offset: const Offset(0, 4),
            ),
          ],
          border: Border.all(color: Colors.grey.shade100),
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, color: color, size: 24),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: const TextStyle(fontSize: 14,
                      fontWeight: FontWeight.bold, color: Color(0xFF1A1A1A))),
                  Text(subtitle, style: TextStyle(fontSize: 11,
                      color: Colors.grey.shade500)),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(label, style: TextStyle(fontSize: 11,
                  color: color, fontWeight: FontWeight.w600)),
            ),
          ],
        ),
      ),
    );
  }

  // ============================================================
  // STAFF — Green + white, simple upload design
  // ============================================================
  Widget _buildStaffScreen() {
    return Scaffold(
      backgroundColor: const Color(0xFFF0F7F4),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            decoration: const BoxDecoration(color: Color(0xFF1B7A3E)),
            child: Stack(
              children: [
                Positioned.fill(
                  child: Opacity(
                    opacity: 0.1,
                    child: Image.asset('assets/images/bisubal.jpg',
                        fit: BoxFit.cover),
                  ),
                ),
                Positioned(bottom: 0, left: 0, right: 0,
                    child: Container(height: 3, color: const Color(0xFFFFD700))),
                SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            ClipOval(
                              child: Image.asset('assets/images/bisu_logo.webp',
                                  width: 30, height: 30, fit: BoxFit.cover),
                            ),
                            const SizedBox(width: 8),
                            const Text('BISU · Document Management System',
                                style: TextStyle(fontSize: 11, color: Colors.white70)),
                            const Spacer(),
                            GestureDetector(
                              onTap: _logout,
                              child: const Icon(Icons.logout,
                                  color: Colors.white70, size: 20),
                            ),
                          ],
                        ),
                        const SizedBox(height: 20),
                        Row(
                          children: [
                            Container(
                              width: 52,
                              height: 52,
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(16),
                              ),
                              child: Center(
                                child: Text(
                                  (userName ?? 'S')[0].toUpperCase(),
                                  style: const TextStyle(
                                    color: Color(0xFF1B7A3E),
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
                                  Text(
                                    'Hello, ${userName?.split(' ').first ?? 'Staff'}!',
                                    style: const TextStyle(color: Colors.white,
                                        fontSize: 19, fontWeight: FontWeight.bold),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 4,
                                    crossAxisAlignment: WrapCrossAlignment.center,
                                    children: [
                                      Container(
                                        margin: const EdgeInsets.only(top: 4),
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 10, vertical: 3),
                                        decoration: BoxDecoration(
                                          color: Colors.white.withValues(alpha: 0.2),
                                          borderRadius: BorderRadius.circular(10),
                                        ),
                                        child: const Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(Icons.badge, size: 11, color: Colors.white),
                                            SizedBox(width: 4),
                                            Text('Staff Personnel',
                                                style: TextStyle(color: Colors.white,
                                                    fontSize: 11, fontWeight: FontWeight.w600)),
                                          ],
                                        ),
                                      ),
                                      if (userOffice != null)
                                        Container(
                                          margin: const EdgeInsets.only(top: 4),
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 10, vertical: 3),
                                          decoration: BoxDecoration(
                                            color: Colors.white.withValues(alpha: 0.12),
                                            borderRadius: BorderRadius.circular(10),
                                            border: Border.all(
                                                color: Colors.white.withValues(alpha: 0.3)),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              const Icon(Icons.apartment_rounded,
                                                  size: 11, color: Colors.white),
                                              const SizedBox(width: 4),
                                              ConstrainedBox(
                                                constraints:
                                                    const BoxConstraints(maxWidth: 160),
                                                child: Text(userOffice!,
                                                    style: const TextStyle(color: Colors.white,
                                                        fontSize: 11, fontWeight: FontWeight.w600),
                                                    maxLines: 1,
                                                    overflow: TextOverflow.ellipsis),
                                              ),
                                            ],
                                          ),
                                        ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),

          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(height: 4),

                  // Big upload button
                  GestureDetector(
                    onTap: () => _navigate('Upload Document'),
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          colors: [Color(0xFF1B7A3E), Color(0xFF2E7D52)],
                        ),
                        borderRadius: BorderRadius.circular(16),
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
                            child: const Icon(Icons.cloud_upload,
                                color: Colors.white, size: 28),
                          ),
                          const SizedBox(width: 16),
                          const Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('Upload Document',
                                    style: TextStyle(color: Colors.white,
                                        fontSize: 16, fontWeight: FontWeight.bold)),
                                SizedBox(height: 4),
                                Text('Tap to submit a new document',
                                    style: TextStyle(
                                        color: Colors.white70, fontSize: 12)),
                              ],
                            ),
                          ),
                          const Icon(Icons.arrow_forward_ios,
                              color: Colors.white54, size: 16),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),

                  const Text('My Documents',
                      style: TextStyle(fontSize: 15,
                          fontWeight: FontWeight.bold, color: Color(0xFF1B7A3E))),
                  const SizedBox(height: 12),

                  _staffCard(Icons.folder_open, 'My Documents',
                      'View all your uploaded files',
                      const Color(0xFF1B7A3E), 'View Files'),
                  const SizedBox(height: 10),
                  _staffCard(Icons.document_scanner, 'Scan Document',
                      'Scan a physical document with OCR',
                      const Color(0xFF00838F), 'Scan'),
                  const SizedBox(height: 20),

                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: const Color(0xFF1B7A3E).withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                          color: const Color(0xFF1B7A3E).withValues(alpha: 0.2)),
                    ),
                    child: const Row(
                      children: [
                        Icon(Icons.info_outline,
                            color: Color(0xFF1B7A3E), size: 16),
                        SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'Documents you upload will be reviewed by the administrator before approval.',
                            style: TextStyle(
                                fontSize: 11, color: Color(0xFF1B7A3E)),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _staffCard(IconData icon, String title, String subtitle,
      Color color, String label) {
    return GestureDetector(
      onTap: () => _navigate(title),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          boxShadow: [
            BoxShadow(
              color: Colors.grey.withValues(alpha: 0.08),
              blurRadius: 8,
              offset: const Offset(0, 4),
            ),
          ],
          border: Border.all(color: Colors.grey.shade100),
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, color: color, size: 24),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: const TextStyle(fontSize: 14,
                      fontWeight: FontWeight.bold, color: Color(0xFF1A1A1A))),
                  Text(subtitle, style: TextStyle(fontSize: 11,
                      color: Colors.grey.shade500)),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(label, style: TextStyle(fontSize: 11,
                  color: color, fontWeight: FontWeight.w600)),
            ),
          ],
        ),
      ),
    );
  }
}