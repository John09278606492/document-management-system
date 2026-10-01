import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'department_logos.dart';
import 'office_clusters.dart';

class ManageUsersScreen extends StatefulWidget {
  const ManageUsersScreen({super.key});

  @override
  State<ManageUsersScreen> createState() => _ManageUsersScreenState();
}

class _ManageUsersScreenState extends State<ManageUsersScreen> {
  final supabase = Supabase.instance.client;
  List<Map<String, dynamic>> users = [];
  List<Map<String, dynamic>> _categories = [];
  bool isLoading = true;
  final _nameController = TextEditingController();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _resetPasswordController = TextEditingController();
  String _selectedRole = 'staff';
  // Which office this Admin/Staff account belongs to — irrelevant for
  // Super Admin, who oversees every office and keeps using
  // Auto-classify in the scanner/upload screens instead of one fixed
  // office. Required for Admin/Staff so their scans can skip
  // classification entirely and file straight into their own office.
  String? _selectedCategoryId;

  @override
  void initState() {
    super.initState();
    _loadUsers();
    _loadCategories();
  }

  Future<void> _loadUsers() async {
    try {
      // Joins each user's assigned office (if any) so the list below
      // can show it — this is what lets the DCO see at a glance which
      // office every Admin/Staff account represents.
      final response = await supabase
          .from('users')
          .select('*, categories(name)')
          .order('created_at');
      setState(() {
        users = List<Map<String, dynamic>>.from(response);
        isLoading = false;
      });
    } catch (e) {
      setState(() => isLoading = false);
    }
  }

  Future<void> _loadCategories() async {
    try {
      final response =
          await supabase.from('categories').select().order('name');
      setState(() {
        _categories = List<Map<String, dynamic>>.from(response);
      });
    } catch (e) {
      debugPrint('Error loading categories: $e');
    }
  }

  String? _officeNameOf(Map<String, dynamic> user) {
    final cat = user['categories'];
    if (cat is Map && cat['name'] != null) {
      return OfficeClusters.displayName(cat['name'].toString());
    }
    return null;
  }

  Future<void> _deleteUser(String id, String name) async {
    try {
      // documents.uploaded_by is a foreign key to users.id, so Postgres
      // refuses to delete a user who has any documents on file — correct
      // for a records system (losing who-uploaded-what breaks the audit
      // trail), but the raw error is not something to show the DCO.
      // Check first and give a clear message instead.
      final docs = await supabase
          .from('documents')
          .select('id')
          .eq('uploaded_by', id);
      final docCount = (docs as List).length;
      if (docCount > 0) {
        _showSnack(
          '"$name" has $docCount document(s) on file and can\'t be deleted. Use the deactivate button instead to remove their access.',
          Colors.orange,
        );
        return;
      }

      await supabase.from('users').delete().eq('id', id);
      _loadUsers();
      _showSnack('User deleted!', Colors.green);
    } on PostgrestException catch (e) {
      // Fallback in case a document was filed between the check above
      // and the delete itself — same friendly message instead of the
      // raw foreign-key error.
      if (e.code == '23503') {
        _showSnack(
          '"$name" has documents on file and can\'t be deleted. Use the deactivate button instead to remove their access.',
          Colors.orange,
        );
      } else {
        _showSnack('Error: ${e.message}', Colors.red);
      }
    } catch (e) {
      _showSnack('Error: $e', Colors.red);
    }
  }

  // Deactivating blocks sign-in without touching any of the user's
  // existing documents — the audit trail (who uploaded what) stays
  // intact, unlike delete, which Postgres refuses once they have
  // documents on file anyway.
  Future<void> _toggleActive(
      String id, String name, bool currentlyActive) async {
    if (currentlyActive && id == supabase.auth.currentUser?.id) {
      _showSnack(
          'You can\'t deactivate your own account while signed in.',
          Colors.orange);
      return;
    }
    try {
      await supabase
          .from('users')
          .update({'is_active': !currentlyActive}).eq('id', id);
      _loadUsers();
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
            Text('Deactivate User'),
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
  // project — not something to depend on when someone is actually
  // locked out.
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
                  color: const Color(0xFF003087).withOpacity(0.1),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(Icons.lock_reset_rounded,
                    color: Color(0xFF003087), size: 20),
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
                  prefixIcon: const Icon(Icons.lock_outlined,
                      color: Color(0xFF003087), size: 20),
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
                        color: Color(0xFF003087), width: 2),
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
                backgroundColor: const Color(0xFF003087),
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

  Future<void> _addUser() async {
    if (_nameController.text.trim().isEmpty ||
        _emailController.text.trim().isEmpty ||
        _passwordController.text.trim().isEmpty) {
      _showSnack('Please fill all fields', Colors.orange);
      return;
    }
    // Admin/Staff must have an office so their scans/uploads can file
    // straight into it — only Super Admin (who oversees every office)
    // skips this.
    if (_selectedRole != 'super_admin' && _selectedCategoryId == null) {
      _showSnack('Please select an office for this account', Colors.orange);
      return;
    }

    try {
      // Account creation happens server-side now, in the create-user
      // Edge Function — that's the only place the powerful service_role
      // key is allowed to exist (never inside the app itself). The
      // function checks that WE are actually the Super Admin before it
      // does anything, then creates the account already confirmed and
      // usable immediately — every time, regardless of the project's
      // "Confirm email" setting, since the function forces it rather
      // than depending on that toggle staying off forever.
      final response = await supabase.functions.invoke(
        'create-user',
        body: {
          'name': _nameController.text.trim(),
          'email': _emailController.text.trim(),
          'password': _passwordController.text.trim(),
          'role': _selectedRole,
          if (_selectedRole != 'super_admin')
            'categoryId': _selectedCategoryId,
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
      _selectedCategoryId = null;
      Navigator.pop(context);
      _loadUsers();
      _showSnack('User added successfully!', Colors.green);
    } catch (e) {
      _showSnack('Error: $e', Colors.red);
    }
  }

  // Assigns/changes which office an existing Admin/Staff account
  // belongs to — needed for any account created before this feature
  // existed (they start with category_id = null), not just new ones.
  Future<void> _setUserOffice(String userId, String? categoryId) async {
    try {
      await supabase
          .from('users')
          .update({'category_id': categoryId}).eq('id', userId);
      _loadUsers();
      _showSnack('Office updated!', Colors.green);
    } catch (e) {
      _showSnack('Error: $e', Colors.red);
    }
  }

  void _showSetOfficeDialog(Map<String, dynamic> user) {
    String? picked = user['category_id']?.toString();
    showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: const Color(0xFF003087).withOpacity(0.1),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(Icons.business_rounded,
                    color: Color(0xFF003087), size: 20),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text('Set Office — ${user['name'] ?? ''}',
                    style: const TextStyle(fontSize: 15),
                    overflow: TextOverflow.ellipsis),
              ),
            ],
          ),
          content: Container(
            decoration: BoxDecoration(
              color: Colors.grey.shade50,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.grey.shade300),
            ),
            child: DropdownButtonFormField<String>(
              value: picked,
              isExpanded: true,
              decoration: const InputDecoration(
                border: InputBorder.none,
                contentPadding:
                    EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                prefixIcon: Icon(Icons.business_rounded,
                    color: Color(0xFF003087), size: 20),
              ),
              hint: const Text('Select an office'),
              items: _categories
                  .map((cat) => DropdownMenuItem(
                        value: cat['id'] as String,
                        child: Row(
                          children: [
                            if (DepartmentLogos.avatar(cat['name'],
                                    size: 18,
                                    logoUrl: cat['logo_url'] as String?) !=
                                null) ...[
                              DepartmentLogos.avatar(cat['name'],
                                  size: 18,
                                  logoUrl: cat['logo_url'] as String?)!,
                              const SizedBox(width: 8),
                            ],
                            Expanded(
                              child: Text(
                                  OfficeClusters.displayName(
                                      cat['name'] as String?),
                                  overflow: TextOverflow.ellipsis),
                            ),
                          ],
                        ),
                      ))
                  .toList(),
              onChanged: (value) {
                setDialogState(() => picked = value);
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel', style: TextStyle(color: Colors.grey)),
            ),
            ElevatedButton(
              onPressed: picked == null
                  ? null
                  : () {
                      Navigator.pop(context);
                      _setUserOffice(user['id'], picked);
                    },
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF003087),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8)),
              ),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
  }

  // Toggle retention permission for a user
  Future<void> _toggleRetention(String userId, bool currentValue) async {
    try {
      await supabase.from('users').update({
        'permissions': {'retention': !currentValue}
      }).eq('id', userId);
      _loadUsers();
      _showSnack(
        !currentValue
            ? 'Retention access granted!'
            : 'Retention access removed!',
        !currentValue ? Colors.green : Colors.orange,
      );
    } catch (e) {
      _showSnack('Error: $e', Colors.red);
    }
  }

  bool _hasRetention(Map<String, dynamic> user) {
    try {
      final perms = user['permissions'];
      if (perms == null) return false;
      if (perms is Map) return perms['retention'] == true;
      return false;
    } catch (_) {
      return false;
    }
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

  void _showAddUserDialog() {
    showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: const Color(0xFF003087).withOpacity(0.1),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(Icons.person_add,
                    color: Color(0xFF003087), size: 20),
              ),
              const SizedBox(width: 10),
              const Text('Add New User',
                  style: TextStyle(fontSize: 16)),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _fieldLabel('Full Name'),
                _inputField(
                  controller: _nameController,
                  hint: 'Enter full name',
                  icon: Icons.person_outline,
                ),
                const SizedBox(height: 14),
                _fieldLabel('Email Address'),
                _inputField(
                  controller: _emailController,
                  hint: 'Enter email address',
                  icon: Icons.email_outlined,
                  keyboardType: TextInputType.emailAddress,
                ),
                const SizedBox(height: 14),
                _fieldLabel('Password'),
                _inputField(
                  controller: _passwordController,
                  hint: 'Enter password',
                  icon: Icons.lock_outlined,
                  obscure: true,
                ),
                const SizedBox(height: 14),
                _fieldLabel('Role'),
                Container(
                  decoration: BoxDecoration(
                    color: Colors.grey.shade50,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Colors.grey.shade300),
                  ),
                  child: DropdownButtonFormField<String>(
                    value: _selectedRole,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      border: InputBorder.none,
                      contentPadding: EdgeInsets.symmetric(
                          horizontal: 16, vertical: 12),
                      prefixIcon: Icon(Icons.badge_outlined,
                          color: Color(0xFF003087), size: 20),
                    ),
                    items: const [
                      DropdownMenuItem(
                        value: 'super_admin',
                        child: Text('Super Admin (RMO Staff)'),
                      ),
                      DropdownMenuItem(
                        value: 'admin',
                        child: Text('Admin (Dean / Director)'),
                      ),
                      DropdownMenuItem(
                        value: 'staff',
                        child: Text('Staff (Personnel)'),
                      ),
                    ],
                    onChanged: (value) {
                      setDialogState(() {
                        _selectedRole = value!;
                        // Super Admin has no single office — clear
                        // whatever was picked so it never gets saved
                        // for that role.
                        if (_selectedRole == 'super_admin') {
                          _selectedCategoryId = null;
                        }
                      });
                    },
                  ),
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: _getRoleColor(_selectedRole)
                        .withOpacity(0.07),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: _getRoleColor(_selectedRole)
                          .withOpacity(0.2),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(_getRoleIcon(_selectedRole),
                          color: _getRoleColor(_selectedRole),
                          size: 16),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _getRoleDescription(_selectedRole),
                          style: TextStyle(
                            fontSize: 11,
                            color: _getRoleColor(_selectedRole),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                if (_selectedRole != 'super_admin') ...[
                  const SizedBox(height: 14),
                  _fieldLabel('Office'),
                  Container(
                    decoration: BoxDecoration(
                      color: Colors.grey.shade50,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: Colors.grey.shade300),
                    ),
                    child: DropdownButtonFormField<String>(
                      value: _selectedCategoryId,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        border: InputBorder.none,
                        contentPadding: EdgeInsets.symmetric(
                            horizontal: 16, vertical: 12),
                        prefixIcon: Icon(Icons.business_rounded,
                            color: Color(0xFF003087), size: 20),
                      ),
                      hint: const Text('Select this account\'s office'),
                      items: _categories
                          .map((cat) => DropdownMenuItem(
                                value: cat['id'] as String,
                                child: Row(
                                  children: [
                                    if (DepartmentLogos.avatar(cat['name'],
                                            size: 18,
                                            logoUrl:
                                                cat['logo_url'] as String?) !=
                                        null) ...[
                                      DepartmentLogos.avatar(cat['name'],
                                          size: 18,
                                          logoUrl:
                                              cat['logo_url'] as String?)!,
                                      const SizedBox(width: 8),
                                    ],
                                    Expanded(
                                      child: Text(
                                          OfficeClusters.displayName(
                                              cat['name'] as String?),
                                          overflow: TextOverflow.ellipsis),
                                    ),
                                  ],
                                ),
                              ))
                          .toList(),
                      onChanged: (value) {
                        setDialogState(() => _selectedCategoryId = value);
                      },
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Their scans/uploads will file straight into this office — no manual category picking needed.',
                    style: TextStyle(fontSize: 10.5, color: Colors.grey.shade500),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () {
                _nameController.clear();
                _emailController.clear();
                _passwordController.clear();
                _selectedCategoryId = null;
                Navigator.pop(context);
              },
              child: const Text('Cancel',
                  style: TextStyle(color: Colors.grey)),
            ),
            ElevatedButton(
              onPressed: _addUser,
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF003087),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8)),
              ),
              child: const Text('Add User'),
            ),
          ],
        ),
      ),
    );
  }

  void _confirmDelete(String id, String name) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.red.withOpacity(0.1),
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Icon(Icons.warning_amber,
                  color: Colors.red, size: 20),
            ),
            const SizedBox(width: 10),
            const Text('Delete User'),
          ],
        ),
        content: Text(
            'Are you sure you want to delete "$name"?\nThis action cannot be undone.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(context);
              _deleteUser(id, name);
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8)),
            ),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
  }

  Widget _fieldLabel(String label) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Text(label,
          style: const TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: Color(0xFF003087),
          )),
    );
  }

  Widget _inputField({
    required TextEditingController controller,
    required String hint,
    required IconData icon,
    TextInputType keyboardType = TextInputType.text,
    bool obscure = false,
  }) {
    return TextField(
      controller: controller,
      keyboardType: keyboardType,
      obscureText: obscure,
      decoration: InputDecoration(
        hintText: hint,
        hintStyle:
            TextStyle(color: Colors.grey.shade400, fontSize: 13),
        prefixIcon:
            Icon(icon, color: const Color(0xFF003087), size: 20),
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
          borderSide:
              const BorderSide(color: Color(0xFF003087), width: 2),
        ),
        contentPadding: const EdgeInsets.symmetric(
            horizontal: 16, vertical: 12),
      ),
    );
  }

  Color _getRoleColor(String? role) {
    switch (role) {
      case 'super_admin': return const Color(0xFFFFD700);
      case 'admin': return const Color(0xFF1565C0);
      case 'staff': return const Color(0xFF1B7A3E);
      default: return Colors.grey;
    }
  }

  String _getRoleLabel(String? role) {
    switch (role) {
      case 'super_admin': return 'Super Admin';
      case 'admin': return 'Admin';
      case 'staff': return 'Staff';
      default: return 'Unknown';
    }
  }

  String _getRoleDescription(String? role) {
    switch (role) {
      case 'super_admin':
        return 'Full system control — manages all documents, users, categories, and retention alerts.';
      case 'admin':
        return 'Department head access — Deans, Directors. Can view and manage department documents.';
      case 'staff':
        return 'Basic access — can upload documents and scan files only.';
      default: return '';
    }
  }

  IconData _getRoleIcon(String? role) {
    switch (role) {
      case 'super_admin': return Icons.verified_user;
      case 'admin': return Icons.business;
      case 'staff': return Icons.badge;
      default: return Icons.person;
    }
  }

  Color _getRoleBgColor(String? role) {
    switch (role) {
      case 'super_admin': return const Color(0xFF0A1628);
      case 'admin': return const Color(0xFF1565C0);
      case 'staff': return const Color(0xFF1B7A3E);
      default: return Colors.grey;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF5F6FA),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _showAddUserDialog,
        backgroundColor: const Color(0xFF003087),
        icon: const Icon(Icons.person_add, color: Colors.white),
        label: const Text('Add User',
            style: TextStyle(
                color: Colors.white, fontWeight: FontWeight.w600)),
      ),
      body: Column(
        children: [
          // Header
          Container(
            width: double.infinity,
            decoration:
                const BoxDecoration(color: Color(0xFF003087)),
            child: Stack(
              children: [
                Positioned.fill(
                  child: Opacity(
                    opacity: 0.15,
                    child: Image.asset('assets/images/bisubal.jpg',
                        fit: BoxFit.cover),
                  ),
                ),
                Positioned(
                    bottom: 0, left: 0, right: 0,
                    child: Container(
                        height: 3,
                        color: const Color(0xFFFFD700))),
                SafeArea(
                  child: Padding(
                    padding:
                        const EdgeInsets.fromLTRB(4, 0, 16, 0),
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
                              width: 36,
                              height: 36,
                              fit: BoxFit.cover),
                        ),
                        const SizedBox(width: 10),
                        const Column(
                          crossAxisAlignment:
                              CrossAxisAlignment.start,
                          children: [
                            Text('BISU Balilihan Campus',
                                style: TextStyle(
                                    fontSize: 11,
                                    color: Color(0xFFFFD700),
                                    fontWeight: FontWeight.w700)),
                            Text('Manage Users',
                                style: TextStyle(
                                    fontSize: 14,
                                    color: Colors.white,
                                    fontWeight: FontWeight.bold)),
                          ],
                        ),
                        const Spacer(),
                        IconButton(
                          icon: const Icon(Icons.refresh,
                              color: Colors.white70),
                          onPressed: _loadUsers,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),

          // Stats bar
          Container(
            color: Colors.white,
            padding: const EdgeInsets.symmetric(
                horizontal: 16, vertical: 12),
            child: Row(
              children: [
                _statChip('Total', users.length.toString(),
                    const Color(0xFF003087)),
                const SizedBox(width: 8),
                _statChip(
                    'Super Admin',
                    users
                        .where((u) => u['role'] == 'super_admin')
                        .length
                        .toString(),
                    const Color(0xFF0A1628)),
                const SizedBox(width: 8),
                _statChip(
                    'Admin',
                    users
                        .where((u) => u['role'] == 'admin')
                        .length
                        .toString(),
                    const Color(0xFF1565C0)),
                const SizedBox(width: 8),
                _statChip(
                    'Staff',
                    users
                        .where((u) => u['role'] == 'staff')
                        .length
                        .toString(),
                    const Color(0xFF1B7A3E)),
              ],
            ),
          ),

          // Permission info banner
          Container(
            color: const Color(0xFF003087).withOpacity(0.05),
            padding: const EdgeInsets.symmetric(
                horizontal: 16, vertical: 8),
            child: Row(
              children: [
                const Icon(Icons.info_outline_rounded,
                    color: Color(0xFF003087), size: 14),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'Toggle the 🔔 switch to grant or remove Retention Notification access per user.',
                    style: TextStyle(
                        fontSize: 11, color: Color(0xFF003087)),
                  ),
                ),
              ],
            ),
          ),

          // Users list
          Expanded(
            child: isLoading
                ? const Center(child: CircularProgressIndicator())
                : users.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisAlignment:
                              MainAxisAlignment.center,
                          children: [
                            Icon(Icons.people_outline,
                                size: 64,
                                color: Colors.grey.shade300),
                            const SizedBox(height: 16),
                            Text('No users found',
                                style: TextStyle(
                                    color: Colors.grey.shade400,
                                    fontSize: 16)),
                          ],
                        ),
                      )
                    : ListView.builder(
                        padding: const EdgeInsets.fromLTRB(
                            16, 16, 16, 80),
                        itemCount: users.length,
                        itemBuilder: (context, index) {
                          final user = users[index];
                          final role = user['role'] ?? 'staff';
                          final color = _getRoleColor(role);
                          final bgColor = _getRoleBgColor(role);
                          final hasRetention =
                              _hasRetention(user);
                          final isSuperAdmin =
                              role == 'super_admin';
                          final isActive =
                              user['is_active'] != false;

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
                                  offset: const Offset(0, 4),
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
                                    color:
                                        bgColor.withOpacity(0.08),
                                    borderRadius:
                                        const BorderRadius.only(
                                      topLeft:
                                          Radius.circular(14),
                                      topRight:
                                          Radius.circular(14),
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      Icon(_getRoleIcon(role),
                                          color: bgColor,
                                          size: 12),
                                      const SizedBox(width: 6),
                                      Text(
                                        _getRoleLabel(role),
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight:
                                              FontWeight.w700,
                                          color: bgColor,
                                        ),
                                      ),
                                      const Spacer(),
                                      // Inactive badge
                                      if (!isActive)
                                        Container(
                                          margin: EdgeInsets.only(
                                              right:
                                                  hasRetention ? 6 : 0),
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
                                      // Retention badge
                                      if (hasRetention)
                                        Container(
                                          padding: const EdgeInsets
                                              .symmetric(
                                              horizontal: 8,
                                              vertical: 2),
                                          decoration:
                                              BoxDecoration(
                                            color: Colors.red
                                                .withOpacity(0.1),
                                            borderRadius:
                                                BorderRadius
                                                    .circular(10),
                                          ),
                                          child: const Row(
                                            children: [
                                              Icon(
                                                  Icons
                                                      .notifications_active_rounded,
                                                  color: Colors.red,
                                                  size: 11),
                                              SizedBox(width: 3),
                                              Text('Retention',
                                                  style: TextStyle(
                                                      fontSize: 10,
                                                      color:
                                                          Colors.red,
                                                      fontWeight:
                                                          FontWeight
                                                              .bold)),
                                            ],
                                          ),
                                        ),
                                    ],
                                  ),
                                ),

                                // User info. Split into two rows —
                                // identity on top, actions below —
                                // instead of one Row cramming the
                                // avatar, name/email column AND four
                                // icon buttons plus a switch side by
                                // side. That old single-Row layout let
                                // the fixed-width controls (switch +
                                // up to 4 IconButtons, each with a
                                // 48dp min tap target) eat so much of
                                // the card's width that the Expanded
                                // name/email column was squeezed down
                                // to only a few pixels on a real phone
                                // — Flutter still wraps a Text in that
                                // situation, just one character per
                                // line, which is the vertical-letter
                                // rendering that was showing up here.
                                // Giving the identity row its own line
                                // means it only ever shares width with
                                // the fixed-size avatar, so it can't be
                                // squeezed no matter how many action
                                // buttons a role ends up with.
                                Padding(
                                  padding:
                                      const EdgeInsets.symmetric(
                                          horizontal: 16,
                                          vertical: 12),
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
                                              color: color
                                                  .withOpacity(0.12),
                                              borderRadius:
                                                  BorderRadius.circular(
                                                      14),
                                              border: Border.all(
                                                  color: color
                                                      .withOpacity(
                                                          0.3)),
                                            ),
                                            child: Center(
                                              child: Text(
                                                (user['name'] ??
                                                        'U')[0]
                                                    .toUpperCase(),
                                                style: TextStyle(
                                                  color: color,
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
                                                Text(
                                                  user['name'] ??
                                                      'Unknown',
                                                  style:
                                                      const TextStyle(
                                                    fontWeight:
                                                        FontWeight.w600,
                                                    fontSize: 14,
                                                    color: Color(
                                                        0xFF1A1A1A),
                                                  ),
                                                  overflow:
                                                      TextOverflow
                                                          .ellipsis,
                                                ),
                                                const SizedBox(
                                                    height: 2),
                                                Text(
                                                  user['email'] ?? '',
                                                  style: TextStyle(
                                                    fontSize: 12,
                                                    color: Colors.grey
                                                        .shade500,
                                                  ),
                                                  overflow:
                                                      TextOverflow
                                                          .ellipsis,
                                                ),
                                                if (_officeNameOf(user) != null) ...[
                                                  const SizedBox(height: 2),
                                                  Row(
                                                    children: [
                                                      Icon(Icons.business_rounded,
                                                          size: 10,
                                                          color: Colors.grey.shade500),
                                                      const SizedBox(width: 3),
                                                      Flexible(
                                                        child: Text(
                                                          _officeNameOf(user)!,
                                                          style: TextStyle(
                                                            fontSize: 10.5,
                                                            color: Colors.grey.shade600,
                                                            fontWeight: FontWeight.w600,
                                                          ),
                                                          overflow: TextOverflow.ellipsis,
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ],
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
                                            // Retention toggle
                                            Column(
                                              mainAxisSize:
                                                  MainAxisSize.min,
                                              children: [
                                                const Text('🔔',
                                                    style: TextStyle(
                                                        fontSize: 10)),
                                                Switch(
                                                  value: hasRetention,
                                                  onChanged: isSuperAdmin
                                                      ? null // Super admin always has it
                                                      : (val) =>
                                                          _toggleRetention(
                                                              user['id'],
                                                              hasRetention),
                                                  activeColor:
                                                      Colors.red,
                                                  materialTapTargetSize:
                                                      MaterialTapTargetSize
                                                          .shrinkWrap,
                                                ),
                                              ],
                                            ),

                                            // Set office button — only
                                            // meaningful for Admin/Staff;
                                            // Super Admin has no single
                                            // office.
                                            if (role != 'super_admin')
                                              IconButton(
                                                padding:
                                                    const EdgeInsets.all(8),
                                                constraints:
                                                    const BoxConstraints(),
                                                icon: const Icon(
                                                    Icons.business_rounded,
                                                    color: Color(0xFF003087),
                                                    size: 20),
                                                tooltip: 'Set Office',
                                                onPressed: () =>
                                                    _showSetOfficeDialog(user),
                                              ),

                                            // Reset password button
                                            IconButton(
                                              padding:
                                                  const EdgeInsets.all(8),
                                              constraints:
                                                  const BoxConstraints(),
                                              icon: const Icon(
                                                  Icons.lock_reset_rounded,
                                                  color: Color(0xFF003087),
                                                  size: 20),
                                              tooltip: 'Reset Password',
                                              onPressed: () =>
                                                  _showResetPasswordDialog(
                                                      user['id'],
                                                      user['name'] ??
                                                          'this user'),
                                            ),

                                            // Deactivate/reactivate button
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
                                                      user['id'],
                                                      user['name'] ??
                                                          'this user')
                                                  : _toggleActive(
                                                      user['id'],
                                                      user['name'] ??
                                                          'this user',
                                                      false),
                                            ),

                                            // Delete button
                                            IconButton(
                                              padding:
                                                  const EdgeInsets.all(8),
                                              constraints:
                                                  const BoxConstraints(),
                                              icon: const Icon(
                                                  Icons.delete_outline,
                                                  color: Colors.red,
                                                  size: 20),
                                              onPressed: () =>
                                                  _confirmDelete(
                                                      user['id'],
                                                      user['name'] ??
                                                          'this user'),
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

  Widget _statChip(String label, String count, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(
          horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withOpacity(0.08),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withOpacity(0.2)),
      ),
      child: Row(
        children: [
          Text(count,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.bold,
                color: color,
              )),
          const SizedBox(width: 4),
          Text(label,
              style: TextStyle(fontSize: 10, color: color)),
        ],
      ),
    );
  }
}
