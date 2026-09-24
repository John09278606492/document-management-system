import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'all_documents_screen.dart';

/// The middle step between the DCO's Offices hub and a document list.
/// Tapping an office (e.g. CCIS) lands here first, showing exactly two
/// choices — Admin and Staff — instead of a flat list of every person
/// in the office. That's deliberate: an office can gain staff over
/// time, and a screen that adds one tile per person would only get
/// more cluttered as it grows. Admin vs Staff stays exactly two tiles
/// no matter how many staff accounts that office ends up with.
///
/// Tapping either one opens AllDocumentsScreen locked to that office
/// AND that role (see lockedRole there) — so "Staff" shows every
/// staff member's uploads pooled together, not split person by person.
class OfficeMembersScreen extends StatefulWidget {
  final String categoryId;
  final String categoryName;
  final Color categoryColor;

  const OfficeMembersScreen({
    super.key,
    required this.categoryId,
    required this.categoryName,
    required this.categoryColor,
  });

  @override
  State<OfficeMembersScreen> createState() => _OfficeMembersScreenState();
}

class _OfficeMembersScreenState extends State<OfficeMembersScreen> {
  final supabase = Supabase.instance.client;
  List<Map<String, dynamic>> _adminUsers = [];
  List<Map<String, dynamic>> _staffUsers = [];
  int _adminDocCount = 0;
  int _staffDocCount = 0;
  bool isLoading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => isLoading = true);
    try {
      final results = await Future.wait([
        supabase
            .from('users')
            .select('id, name, role')
            .eq('category_id', widget.categoryId)
            .order('name'),
        // Joins each document's uploader role so the two buckets below
        // (Admin / Staff) can be counted without a second round trip
        // per person — same embedding pattern AllDocumentsScreen uses.
        supabase
            .from('documents')
            .select('uploaded_by, users(role)')
            .eq('category_id', widget.categoryId),
      ]);

      final users = List<Map<String, dynamic>>.from(results[0]);
      final docs = List<Map<String, dynamic>>.from(results[1]);

      final admins = users.where((u) => u['role'] == 'admin').toList();
      final staff = users.where((u) => u['role'] == 'staff').toList();

      int adminCount = 0;
      int staffCount = 0;
      for (final doc in docs) {
        final u = doc['users'];
        final role = (u is Map) ? u['role']?.toString() : null;
        if (role == 'admin') {
          adminCount++;
        } else if (role == 'staff') {
          staffCount++;
        }
      }

      if (!mounted) return;
      setState(() {
        _adminUsers = admins;
        _staffUsers = staff;
        _adminDocCount = adminCount;
        _staffDocCount = staffCount;
        isLoading = false;
      });
    } catch (e) {
      if (mounted) setState(() => isLoading = false);
    }
  }

  void _openRole(String role, String roleLabel) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => AllDocumentsScreen(
          lockedCategoryId: widget.categoryId,
          lockedCategoryName: widget.categoryName,
          lockedCategoryColor: widget.categoryColor,
          lockedRole: role,
          lockedRoleLabel: roleLabel,
        ),
      ),
    );
  }

  Widget _roleCard({
    required IconData icon,
    required Color color,
    required String title,
    required String peopleSubtitle,
    required int docCount,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        margin: const EdgeInsets.only(bottom: 14),
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: color.withValues(alpha: 0.2)),
          boxShadow: [
            BoxShadow(
              color: Colors.grey.withValues(alpha: 0.08),
              blurRadius: 10,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Row(
          children: [
            Container(
              width: 54,
              height: 54,
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Icon(icon, color: color, size: 26),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: const TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 16,
                          color: Color(0xFF1A1A1A))),
                  const SizedBox(height: 4),
                  Text(peopleSubtitle,
                      style: TextStyle(
                          fontSize: 12, color: Colors.grey.shade600),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis),
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text('$docCount document(s)',
                        style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                            color: color)),
                  ),
                ],
              ),
            ),
            Icon(Icons.arrow_forward_ios_rounded,
                size: 16, color: Colors.grey.shade400),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.categoryColor;

    final adminSubtitle = _adminUsers.isEmpty
        ? 'No admin assigned yet'
        : _adminUsers.map((u) => u['name'] ?? 'Unnamed').join(', ');
    final staffSubtitle = _staffUsers.isEmpty
        ? 'No staff accounts yet'
        : '${_staffUsers.length} staff member(s)';

    return Scaffold(
      backgroundColor: const Color(0xFFF5F6FA),
      body: Column(
        children: [
          // Header
          Container(
            decoration: const BoxDecoration(color: Color(0xFF003087)),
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
                  child: Container(height: 3, color: const Color(0xFFFFD700)),
                ),
                SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(4, 0, 16, 0),
                    child: Row(
                      children: [
                        IconButton(
                          icon: const Icon(Icons.arrow_back, color: Colors.white),
                          onPressed: () => Navigator.pop(context),
                        ),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('BISU Balilihan Campus',
                                  style: TextStyle(
                                      fontSize: 10,
                                      color: Color(0xFFFFD700),
                                      fontWeight: FontWeight.w700)),
                              Text(widget.categoryName,
                                  style: const TextStyle(
                                      fontSize: 15,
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
                          onPressed: _load,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),

          Container(
            width: double.infinity,
            color: color.withValues(alpha: 0.05),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Text(
              'Choose Admin or Staff to see just that group\'s documents from ${widget.categoryName}.',
              style: TextStyle(fontSize: 11, color: color),
            ),
          ),

          Expanded(
            child: isLoading
                ? const Center(child: CircularProgressIndicator())
                : RefreshIndicator(
                    onRefresh: _load,
                    child: ListView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.all(16),
                      children: [
                        _roleCard(
                          icon: Icons.business_rounded,
                          color: const Color(0xFF1565C0),
                          title: 'Admin',
                          peopleSubtitle: adminSubtitle,
                          docCount: _adminDocCount,
                          onTap: () => _openRole('admin', 'Admin'),
                        ),
                        _roleCard(
                          icon: Icons.badge_rounded,
                          color: const Color(0xFF1B7A3E),
                          title: 'Staff',
                          peopleSubtitle: staffSubtitle,
                          docCount: _staffDocCount,
                          onTap: () => _openRole('staff', 'Staff'),
                        ),
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}
