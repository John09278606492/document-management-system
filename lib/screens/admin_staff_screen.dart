import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'office_clusters.dart';

class AdminStaffScreen extends StatefulWidget {
  const AdminStaffScreen({super.key});

  @override
  State<AdminStaffScreen> createState() => _AdminStaffScreenState();
}

class _AdminStaffScreenState extends State<AdminStaffScreen> {
  final supabase = Supabase.instance.client;
  List<Map<String, dynamic>> staffList = [];
  bool isLoading = true;
  final _nameController = TextEditingController();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _resetPasswordController = TextEditingController();

  // This Admin's own office — staff they create belong to the same
  // office automatically (an Admin only ever manages the officers
  // under their own office), and the staff list below is scoped to
  // just that office instead of showing every staff account
  // system-wide. Null for an Admin account created before offices
  // existed; everything below falls back to the old, unscoped
  // behavior in that case rather than hiding everyone.
  String? _myCategoryId;
  String? _myOfficeName;

  @override
  void initState() {
    super.initState();
    _loadMyOffice();
  }

  Future<void> _loadMyOffice() async {
    try {
      final userId = supabase.auth.currentUser?.id;
      if (userId == null) {
        _loadStaff();
        return;
      }
      final row = await supabase
          .from('users')
          .select('category_id, categories(name)')
          .eq('id', userId)
          .single();
      _myCategoryId = row['category_id']?.toString();
      final cat = row['categories'];
      _myOfficeName = (cat is Map && cat['name'] != null)
          ? OfficeClusters.displayName(cat['name'].toString())
          : null;
    } catch (e) {
      debugPrint('Error loading office: $e');
    }
    _loadStaff();
  }

  @override
  void dispose() {
    _nameController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    _resetPasswordController.dispose();
    super.dispose();
  }

  Future<void> _loadStaff() async {
    try {
      var query = supabase.from('users').select().eq('role', 'staff');
      // Scope to this Admin's own office when we know it — otherwise
      // (an Admin with no office assigned yet) fall back to showing
      // every staff account, same as before this feature existed.
      if (_myCategoryId != null) {
        query = query.eq('category_id', _myCategoryId!);
      }
      final response = await query.order('created_at');
      setState(() {
        staffList = List<Map<String, dynamic>>.from(response);
        isLoading = false;
      });
    } catch (e) {
      setState(() => isLoading = false);
    }
  }

  Future<void> _addStaff() async {
    if (_nameController.text.trim().isEmpty ||
        _emailController.text.trim().isEmpty ||
        _passwordController.text.trim().isEmpty) {
      _showSnack('Please fill all fields', Colors.orange);
      return;
    }

    try {
      // Same server-side Edge Function manage_users_screen.dart (the
      // Super Admin's Add User) uses — the ONLY place the powerful
      // service_role key exists, since that key must never be shipped
      // inside the app. supabase.auth.admin.createUser() straight from
      // here always failed with "User not allowed / 403 / not_admin"
      // because this app only ever has the public anon key, which the
      // admin API rejects outright. The function itself checks that
      // THIS caller is actually an Admin, and — regardless of what's
      // sent below — always creates the new account as role 'staff' in
      // THIS Admin's own office; it never trusts the client for that.
      final response = await supabase.functions.invoke(
        'create-user',
        body: {
          'name': _nameController.text.trim(),
          'email': _emailController.text.trim(),
          'password': _passwordController.text.trim(),
        },
      );

      final data = response.data;
      final errorMsg =
          (data is Map && data['error'] != null) ? data['error'] as String : null;

      if (errorMsg != null) {
        _showSnack('Error: $errorMsg', Colors.red);
        return;
      }

      _nameController.clear();
      _emailController.clear();
      _passwordController.clear();
      Navigator.pop(context);
      _loadStaff();
      _showSnack('Staff added successfully!', Colors.green);
    } catch (e) {
      _showSnack('Error: $e', Colors.red);
    }
  }

  Future<void> _deleteStaff(String id, String name) async {
    try {
      // documents.uploaded_by is a foreign key to users.id, so Postgres
      // refuses to delete a user who has any documents on file — that's
      // correct for a records system (losing who-uploaded-what breaks
      // the audit trail), but the raw error is not something to show an
      // Admin. Check first and give a clear message instead.
      final docs = await supabase
          .from('documents')
          .select('id')
          .eq('uploaded_by', id);
      final docCount = (docs as List).length;
      if (docCount > 0) {
        _showSnack(
          '"$name" has $docCount document(s) on file and can\'t be removed. Use the deactivate button instead to remove their access.',
          Colors.orange,
        );
        return;
      }

      await supabase.from('users').delete().eq('id', id);
      _loadStaff();
      _showSnack('$name removed!', Colors.green);
    } on PostgrestException catch (e) {
      // Fallback in case a document was filed between the check above
      // and the delete itself — same friendly message instead of the
      // raw foreign-key error.
      if (e.code == '23503') {
        _showSnack(
          '"$name" has documents on file and can\'t be removed. Use the deactivate button instead to remove their access.',
          Colors.orange,
        );
      } else {
        _showSnack('Error: ${e.message}', Colors.red);
      }
    } catch (e) {
      _showSnack('Error: $e', Colors.red);
    }
  }

  // Deactivating blocks sign-in without touching any of the staff
  // member's existing documents — the audit trail (who uploaded what)
  // stays intact, unlike delete, which Postgres refuses once they have
  // documents on file anyway.
  Future<void> _toggleActive(
      String id, String name, bool currentlyActive) async {
    try {
      await supabase
          .from('users')
          .update({'is_active': !currentlyActive}).eq('id', id);
      _loadStaff();
      _showSnack(
        currentlyActive
            ? '"$name" deactivated — they can no longer sign in.'
            : '"$name" reactivated!',
        currentlyActive ? Colors.orange : Colors.green,
      );
    } catch (e) {
      _showSnack('Error: $e', Colors.red);
    }
  }

  void _confirmDeactivate(String id, String name) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.block_rounded, color: Colors.orange, size: 20),
            SizedBox(width: 8),
            Text('Deactivate Staff'),
          ],
        ),
        content: Text(
            '"$name" will no longer be able to sign in. Their existing documents stay on file and keep showing them as the uploader. You can reactivate them anytime.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(context);
              _toggleActive(id, name, true);
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.orange,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8)),
            ),
            child: const Text('Deactivate'),
          ),
        ],
      ),
    );
  }

  // Sets a new password directly, server-side — same reset-password
  // Edge Function pattern as create-user, so the service_role key
  // never has to live in the app. This exists because Supabase's
  // built-in "send recovery email" depends on its default email
  // sender, which is rate-limited and unreliable on a free-tier
  // project — not something to depend on when a staff member is
  // actually locked out.
  Future<void> _resetPassword(
      String id, String name, String newPassword) async {
    try {
      final response = await supabase.functions.invoke(
        'reset-password',
        body: {'userId': id, 'newPassword': newPassword},
      );

      final data = response.data;
      final errorMsg = (data is Map && data['error'] != null)
          ? data['error'] as String
          : null;

      if (errorMsg != null) {
        _showSnack('Error: $errorMsg', Colors.red);
        return;
      }

      _showSnack('Password reset for "$name"!', Colors.green);
    } catch (e) {
      _showSnack('Error: $e', Colors.red);
    }
  }

  void _showResetPasswordDialog(String id, String name) {
    _resetPasswordController.clear();
    bool obscure = true;
    showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16)),
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: const Color(0xFF1565C0).withOpacity(0.1),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(Icons.lock_reset_rounded,
                    color: Color(0xFF1565C0), size: 20),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text('Reset Password — $name',
                    style: const TextStyle(fontSize: 15),
                    overflow: TextOverflow.ellipsis),
              ),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Set a new password for this account. They can change it themselves after logging in.',
                style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _resetPasswordController,
                obscureText: obscure,
                autofocus: true,
                decoration: InputDecoration(
                  hintText: 'New password (min 6 characters)',
                  hintStyle:
                      TextStyle(color: Colors.grey.shade400, fontSize: 13),
                  prefixIcon: const Icon(Icons.lock_outline_rounded,
                      color: Color(0xFF1565C0), size: 20),
                  suffixIcon: IconButton(
                    icon: Icon(
                      obscure
                          ? Icons.visibility_off_outlined
                          : Icons.visibility_outlined,
                      color: Colors.grey.shade500,
                      size: 20,
                    ),
                    onPressed: () =>
                        setDialogState(() => obscure = !obscure),
                  ),
                  filled: true,
                  fillColor: Colors.grey.shade50,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: Colors.grey.shade300),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: Colors.grey.shade300),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: const BorderSide(
                        color: Color(0xFF1565C0), width: 2),
                  ),
                  contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16, vertical: 12),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel',
                  style: TextStyle(color: Colors.grey)),
            ),
            ElevatedButton(
              onPressed: () {
                final pw = _resetPasswordController.text.trim();
                if (pw.length < 6) {
                  _showSnack('Password must be at least 6 characters',
                      Colors.orange);
                  return;
                }
                Navigator.pop(context);
                _resetPassword(id, name, pw);
              },
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF1565C0),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8)),
              ),
              child: const Text('Reset Password'),
            ),
          ],
        ),
      ),
    );
  }

  void _showSnack(String msg, Color color) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: color,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10)),
    ));
  }

  void _showAddDialog() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.person_add_rounded,
                color: Color(0xFF1565C0), size: 22),
            SizedBox(width: 10),
            Text('Add New Staff',
                style: TextStyle(fontSize: 16)),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Info box
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFF1565C0).withOpacity(0.08),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                      color: const Color(0xFF1565C0).withOpacity(0.2)),
                ),
                child: const Row(
                  children: [
                    Icon(Icons.badge_rounded,
                        color: Color(0xFF1565C0), size: 14),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'This will create a Staff account with upload and scanner access only.',
                        style: TextStyle(
                            fontSize: 11,
                            color: Color(0xFF1565C0)),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              _field(_nameController, 'Full Name',
                  Icons.person_outline_rounded),
              const SizedBox(height: 12),
              _field(_emailController, 'Email Address',
                  Icons.email_outlined,
                  type: TextInputType.emailAddress),
              const SizedBox(height: 12),
              _field(_passwordController, 'Password',
                  Icons.lock_outline_rounded,
                  obscure: true),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              _nameController.clear();
              _emailController.clear();
              _passwordController.clear();
              Navigator.pop(context);
            },
            child: const Text('Cancel',
                style: TextStyle(color: Colors.grey)),
          ),
          ElevatedButton(
            onPressed: _addStaff,
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF1565C0),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8)),
            ),
            child: const Text('Add Staff'),
          ),
        ],
      ),
    );
  }

  void _confirmDelete(String id, String name) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.warning_rounded, color: Colors.red, size: 20),
            SizedBox(width: 8),
            Text('Remove Staff'),
          ],
        ),
        content: Text(
            'Are you sure you want to remove "$name"?\nThis cannot be undone.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(context);
              _deleteStaff(id, name);
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8)),
            ),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
  }

  Widget _field(TextEditingController ctrl, String hint,
      IconData icon,
      {TextInputType type = TextInputType.text,
      bool obscure = false}) {
    return TextField(
      controller: ctrl,
      keyboardType: type,
      obscureText: obscure,
      decoration: InputDecoration(
        hintText: hint,
        hintStyle:
            TextStyle(color: Colors.grey.shade400, fontSize: 13),
        prefixIcon: Icon(icon,
            color: const Color(0xFF1565C0), size: 20),
        filled: true,
        fillColor: Colors.grey.shade50,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: Colors.grey.shade300),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: Colors.grey.shade300),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(
              color: Color(0xFF1565C0), width: 2),
        ),
        contentPadding: const EdgeInsets.symmetric(
            horizontal: 16, vertical: 12),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF0F4FF),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _showAddDialog,
        backgroundColor: const Color(0xFF1565C0),
        icon: const Icon(Icons.person_add_rounded,
            color: Colors.white),
        label: const Text('Add Staff',
            style: TextStyle(
                color: Colors.white, fontWeight: FontWeight.w600)),
      ),
      body: Column(
        children: [
          // Header
          Container(
            decoration:
                const BoxDecoration(color: Color(0xFF1565C0)),
            child: Stack(
              children: [
                Positioned.fill(
                  child: Opacity(
                    opacity: 0.15,
                    child: Image.asset('assets/images/bisubal.jpg',
                        fit: BoxFit.cover),
                  ),
                ),
                Positioned(bottom: 0, left: 0, right: 0,
                    child: Container(height: 3,
                        color: const Color(0xFFFFD700))),
                SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(4, 0, 16, 0),
                    child: Row(
                      children: [
                        IconButton(
                          icon: const Icon(Icons.arrow_back,
                              color: Colors.white),
                          onPressed: () => Navigator.pop(context),
                        ),
                        ClipOval(
                          child: Image.asset(
                              'assets/images/bisu_logo.webp',
                              width: 32, height: 32,
                              fit: BoxFit.cover),
                        ),
                        const SizedBox(width: 10),
                        // Expanded so a long office name (interpolated
                        // into the title below) wraps to ellipsis instead
                        // of pushing the refresh button off-screen and
                        // overflowing the Row.
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('BISU Balilihan Campus',
                                  style: TextStyle(fontSize: 10,
                                      color: Color(0xFFFFD700),
                                      fontWeight: FontWeight.w700)),
                              Text(
                                  _myOfficeName != null
                                      ? 'Staff Management — $_myOfficeName'
                                      : 'Staff Management',
                                  style: const TextStyle(fontSize: 15,
                                      color: Colors.white,
                                      fontWeight: FontWeight.bold),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis),
                            ],
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.refresh_rounded,
                              color: Colors.white70),
                          onPressed: _loadStaff,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),

          // Stats
          Container(
            color: Colors.white,
            padding: const EdgeInsets.symmetric(
                horizontal: 16, vertical: 10),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 12, vertical: 4),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1565C0).withOpacity(0.08),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                        color:
                            const Color(0xFF1565C0).withOpacity(0.2)),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.badge_rounded,
                          color: Color(0xFF1565C0), size: 14),
                      const SizedBox(width: 6),
                      Text(
                        '${staffList.length} Staff Personnel',
                        style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF1565C0)),
                      ),
                    ],
                  ),
                ),
                const Spacer(),
                Text('Tap + to add staff',
                    style: TextStyle(
                        fontSize: 11,
                        color: Colors.grey.shade400)),
              ],
            ),
          ),

          // Staff list
          Expanded(
            child: isLoading
                ? const Center(child: CircularProgressIndicator())
                : staffList.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.people_outline_rounded,
                                size: 56,
                                color: Colors.grey.shade300),
                            const SizedBox(height: 12),
                            Text('No staff accounts yet',
                                style: TextStyle(
                                    color: Colors.grey.shade400,
                                    fontSize: 15)),
                            const SizedBox(height: 6),
                            Text('Tap the + button to add staff',
                                style: TextStyle(
                                    color: Colors.grey.shade400,
                                    fontSize: 12)),
                          ],
                        ),
                      )
                    : ListView.builder(
                        padding: const EdgeInsets.fromLTRB(
                            16, 16, 16, 80),
                        itemCount: staffList.length,
                        itemBuilder: (context, index) {
                          final staff = staffList[index];
                          final name =
                              staff['name'] ?? 'Unknown';
                          final email = staff['email'] ?? '';
                          final isActive = staff['is_active'] != false;

                          return Container(
                            margin:
                                const EdgeInsets.only(bottom: 10),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius:
                                  BorderRadius.circular(14),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.grey
                                      .withOpacity(0.08),
                                  blurRadius: 8,
                                  offset: const Offset(0, 3),
                                ),
                              ],
                            ),
                            child: Column(
                              children: [
                                // Role banner
                                Container(
                                  padding:
                                      const EdgeInsets.symmetric(
                                          horizontal: 16,
                                          vertical: 6),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF1B7A3E)
                                        .withOpacity(0.08),
                                    borderRadius:
                                        const BorderRadius.only(
                                      topLeft: Radius.circular(14),
                                      topRight: Radius.circular(14),
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      const Icon(Icons.badge_rounded,
                                          color: Color(0xFF1B7A3E),
                                          size: 12),
                                      const SizedBox(width: 6),
                                      const Text('Staff Personnel',
                                          style: TextStyle(
                                              fontSize: 11,
                                              fontWeight:
                                                  FontWeight.w700,
                                              color: Color(
                                                  0xFF1B7A3E))),
                                      const Spacer(),
                                      if (!isActive)
                                        Container(
                                          padding: const EdgeInsets
                                              .symmetric(
                                              horizontal: 8,
                                              vertical: 2),
                                          decoration: BoxDecoration(
                                            color: Colors.grey
                                                .withOpacity(0.18),
                                            borderRadius:
                                                BorderRadius.circular(
                                                    10),
                                          ),
                                          child: Row(
                                            children: [
                                              Icon(Icons.block_rounded,
                                                  color: Colors
                                                      .grey.shade700,
                                                  size: 11),
                                              const SizedBox(width: 3),
                                              Text('INACTIVE',
                                                  style: TextStyle(
                                                      fontSize: 10,
                                                      color: Colors
                                                          .grey
                                                          .shade700,
                                                      fontWeight:
                                                          FontWeight
                                                              .bold)),
                                            ],
                                          ),
                                        ),
                                    ],
                                  ),
                                ),

                                // Info. Split into two rows — identity
                                // on top, actions below — instead of one
                                // Row cramming the avatar, name/email
                                // column AND three icon buttons side by
                                // side. That old layout let the fixed-
                                // width IconButtons (each with a 48dp
                                // min tap target) eat so much width that
                                // the Expanded name/email column got
                                // squeezed down to a few pixels on a
                                // real phone, wrapping the text one
                                // character per line.
                                Padding(
                                  padding: const EdgeInsets.all(14),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Container(
                                            width: 46,
                                            height: 46,
                                            decoration: BoxDecoration(
                                              color: const Color(
                                                      0xFF1B7A3E)
                                                  .withOpacity(0.12),
                                              borderRadius:
                                                  BorderRadius.circular(
                                                      14),
                                              border: Border.all(
                                                  color: const Color(
                                                          0xFF1B7A3E)
                                                      .withOpacity(0.3)),
                                            ),
                                            child: Center(
                                              child: Text(
                                                name[0].toUpperCase(),
                                                style: const TextStyle(
                                                  color:
                                                      Color(0xFF1B7A3E),
                                                  fontSize: 18,
                                                  fontWeight:
                                                      FontWeight.bold,
                                                ),
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 12),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment
                                                      .start,
                                              children: [
                                                Text(name,
                                                    style: const TextStyle(
                                                      fontWeight:
                                                          FontWeight.w600,
                                                      fontSize: 14,
                                                      color: Color(
                                                          0xFF1A1A1A),
                                                    ),
                                                    overflow: TextOverflow
                                                        .ellipsis),
                                                const SizedBox(height: 2),
                                                Text(email,
                                                    style: TextStyle(
                                                      fontSize: 12,
                                                      color: Colors.grey
                                                          .shade500,
                                                    ),
                                                    overflow: TextOverflow
                                                        .ellipsis),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 8),
                                      // Actions row, on its own line so
                                      // it never competes with the name/
                                      // email column for width. Scrolls
                                      // horizontally as a last resort on
                                      // very narrow screens rather than
                                      // overflowing or squeezing.
                                      SingleChildScrollView(
                                        scrollDirection: Axis.horizontal,
                                        reverse: true,
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            IconButton(
                                              padding:
                                                  const EdgeInsets.all(8),
                                              constraints:
                                                  const BoxConstraints(),
                                              icon: const Icon(
                                                  Icons.lock_reset_rounded,
                                                  color: Color(0xFF1565C0),
                                                  size: 20),
                                              tooltip: 'Reset Password',
                                              onPressed: () =>
                                                  _showResetPasswordDialog(
                                                      staff['id'], name),
                                            ),
                                            IconButton(
                                              padding:
                                                  const EdgeInsets.all(8),
                                              constraints:
                                                  const BoxConstraints(),
                                              icon: Icon(
                                                isActive
                                                    ? Icons.block_rounded
                                                    : Icons
                                                        .check_circle_outline_rounded,
                                                color: isActive
                                                    ? Colors.orange
                                                    : Colors.green,
                                                size: 20,
                                              ),
                                              tooltip: isActive
                                                  ? 'Deactivate'
                                                  : 'Reactivate',
                                              onPressed: () => isActive
                                                  ? _confirmDeactivate(
                                                      staff['id'], name)
                                                  : _toggleActive(
                                                      staff['id'],
                                                      name,
                                                      false),
                                            ),
                                            IconButton(
                                              padding:
                                                  const EdgeInsets.all(8),
                                              constraints:
                                                  const BoxConstraints(),
                                              icon: const Icon(
                                                  Icons
                                                      .delete_outline_rounded,
                                                  color: Colors.red,
                                                  size: 20),
                                              onPressed: () =>
                                                  _confirmDelete(
                                                      staff['id'], name),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }
}