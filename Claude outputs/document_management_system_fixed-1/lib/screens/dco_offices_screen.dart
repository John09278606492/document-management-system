import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'office_members_screen.dart';
import 'department_logos.dart';

/// The DCO's "Offices" hub — one clear, designated card per office
/// instead of every office's documents stacked together in one long
/// scroll. Each card shows which Admin (if any) handles that office
/// and how many documents it currently holds; tapping a card opens
/// OfficeMembersScreen, a drill-down of that office's Admin/Staff
/// accounts — tapping a person from there opens their documents
/// specifically (AllDocumentsScreen's lockedUploaderId), or the whole
/// office's documents together (lockedCategoryId, no uploader lock).
///
/// This is additive — the existing "All Documents" tab still shows
/// everything together for when the DCO needs to search across every
/// office at once. This screen is for when she wants to go straight
/// to one office without the others in the way.
class DcoOfficesScreen extends StatefulWidget {
  // True when this is the currently-selected bottom nav tab (the
  // Super Admin's "Documents" tab now opens straight into this screen,
  // same office -> Admin/Staff structure as the "Offices" menu item —
  // see main_screen.dart). main_screen keeps every tab mounted at once
  // (IndexedStack), so switching tabs never re-runs initState on its
  // own; didUpdateWidget below refetches the moment this flips to
  // true. Defaults to true so pushing this as its own screen (from the
  // More menu's "Offices" item) behaves exactly as before.
  final bool isActive;

  // Called when the back arrow is tapped while this screen is showing
  // as the bottom-nav tab itself (nothing to pop back to) — main_screen
  // wires this to jump back to the Home tab, same pattern as
  // UploadScreen/ScannerScreen/StaffDocumentsScreen/
  // AdminDocumentsHubScreen. Left null when pushed as its own route (the
  // More menu's "Offices" item), where popping is the correct behavior
  // instead.
  final VoidCallback? onBack;

  const DcoOfficesScreen({super.key, this.isActive = true, this.onBack});

  @override
  State<DcoOfficesScreen> createState() => _DcoOfficesScreenState();
}

class _DcoOfficesScreenState extends State<DcoOfficesScreen> {
  final supabase = Supabase.instance.client;
  List<Map<String, dynamic>> _categories = [];
  // categoryId -> list of admin names handling that office (usually
  // one, but shown as a list in case an office ever has more than one
  // Admin account).
  Map<String, List<String>> _adminsByCategory = {};
  // categoryId -> how many documents currently belong to that office.
  Map<String, int> _docCountByCategory = {};
  bool isLoading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant DcoOfficesScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isActive && !oldWidget.isActive) {
      _load();
    }
  }

  Future<void> _load() async {
    setState(() => isLoading = true);
    try {
      final results = await Future.wait([
        supabase.from('categories').select().order('name'),
        supabase.from('users').select('name, category_id').eq('role', 'admin'),
        supabase.from('documents').select('category_id'),
      ]);

      final cats = List<Map<String, dynamic>>.from(results[0]);
      final admins = List<Map<String, dynamic>>.from(results[1]);
      final docs = List<Map<String, dynamic>>.from(results[2]);

      final adminsByCat = <String, List<String>>{};
      for (final admin in admins) {
        final catId = admin['category_id']?.toString();
        if (catId == null) continue;
        adminsByCat.putIfAbsent(catId, () => []).add(
            (admin['name'] ?? 'Unnamed').toString());
      }

      final countByCat = <String, int>{};
      for (final doc in docs) {
        final catId = doc['category_id']?.toString();
        if (catId == null) continue;
        countByCat[catId] = (countByCat[catId] ?? 0) + 1;
      }

      if (!mounted) return;
      setState(() {
        _categories = cats;
        _adminsByCategory = adminsByCat;
        _docCountByCategory = countByCat;
        isLoading = false;
      });
    } catch (e) {
      if (mounted) setState(() => isLoading = false);
    }
  }

  Color _colorFor(String categoryName) {
    switch (categoryName) {
      case 'Administration and Finance': return const Color(0xFF003087);
      case 'Academic Affairs': return const Color(0xFFE65100);
      case 'Research, Innovation and Extension': return const Color(0xFF6A1B9A);
      case 'Student Affairs and Services': return const Color(0xFF00838F);
      case 'CCIS': return const Color(0xFF1565C0);
      case 'CTAS': return const Color(0xFF1B7A3E);
      case 'CCJ': return const Color(0xFF8B0000);
      default: return Colors.grey;
    }
  }

  IconData _iconFor(String categoryName) {
    switch (categoryName) {
      case 'Administration and Finance': return Icons.admin_panel_settings_rounded;
      case 'Academic Affairs': return Icons.school_rounded;
      case 'Research, Innovation and Extension': return Icons.science_rounded;
      case 'Student Affairs and Services': return Icons.groups_rounded;
      case 'CCIS': return Icons.computer_rounded;
      case 'CTAS': return Icons.engineering_rounded;
      case 'CCJ': return Icons.gavel_rounded;
      default: return Icons.folder_rounded;
    }
  }

  @override
  Widget build(BuildContext context) {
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
                        // Always shown now: pops back when this was
                        // pushed as its own route, otherwise (bottom nav
                        // tab, nothing to pop) falls back to onBack,
                        // which main_screen wires to jump to the Home
                        // tab.
                        IconButton(
                          icon: const Icon(Icons.arrow_back, color: Colors.white),
                          onPressed: () {
                            if (Navigator.canPop(context)) {
                              Navigator.pop(context);
                            } else {
                              widget.onBack?.call();
                            }
                          },
                        ),
                        const Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('BISU Balilihan Campus',
                                  style: TextStyle(
                                      fontSize: 10,
                                      color: Color(0xFFFFD700),
                                      fontWeight: FontWeight.w700)),
                              Text('Offices',
                                  style: TextStyle(
                                      fontSize: 15,
                                      color: Colors.white,
                                      fontWeight: FontWeight.bold)),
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
            color: const Color(0xFF003087).withValues(alpha: 0.05),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: const Text(
              'Tap an office to see only its documents — each office has its own dedicated space here.',
              style: TextStyle(fontSize: 11, color: Color(0xFF003087)),
            ),
          ),

          Expanded(
            child: isLoading
                ? const Center(child: CircularProgressIndicator())
                : _categories.isEmpty
                    ? Center(
                        child: Text('No offices set up yet',
                            style: TextStyle(color: Colors.grey.shade400)),
                      )
                    : RefreshIndicator(
                        onRefresh: _load,
                        child: ListView.builder(
                          padding: const EdgeInsets.all(16),
                          itemCount: _categories.length,
                          itemBuilder: (context, index) {
                            final cat = _categories[index];
                            final catId = cat['id'] as String;
                            final catName = cat['name'] ?? 'Unnamed Office';
                            final color = _colorFor(catName);
                            final admins = _adminsByCategory[catId] ?? [];
                            final docCount = _docCountByCategory[catId] ?? 0;
                            final logo = DepartmentLogos.avatar(catName, size: 36);

                            return GestureDetector(
                              onTap: () => Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => OfficeMembersScreen(
                                    categoryId: catId,
                                    categoryName: catName,
                                    categoryColor: color,
                                  ),
                                ),
                              ),
                              child: Container(
                                margin: const EdgeInsets.only(bottom: 12),
                                padding: const EdgeInsets.all(14),
                                decoration: BoxDecoration(
                                  color: Colors.white,
                                  borderRadius: BorderRadius.circular(16),
                                  border: Border.all(
                                      color: color.withValues(alpha: 0.2)),
                                  boxShadow: [
                                    BoxShadow(
                                      color: Colors.grey.withValues(alpha: 0.08),
                                      blurRadius: 8,
                                      offset: const Offset(0, 3),
                                    ),
                                  ],
                                ),
                                child: Row(
                                  children: [
                                    Container(
                                      width: 48,
                                      height: 48,
                                      decoration: BoxDecoration(
                                        color: color.withValues(alpha: 0.1),
                                        borderRadius: BorderRadius.circular(14),
                                      ),
                                      child: Center(
                                        child: logo ??
                                            Icon(_iconFor(catName),
                                                color: color, size: 24),
                                      ),
                                    ),
                                    const SizedBox(width: 14),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(catName,
                                              style: const TextStyle(
                                                  fontWeight: FontWeight.bold,
                                                  fontSize: 14,
                                                  color: Color(0xFF1A1A1A)),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis),
                                          const SizedBox(height: 4),
                                          Row(
                                            children: [
                                              Icon(
                                                  admins.isEmpty
                                                      ? Icons.person_off_outlined
                                                      : Icons.person_outline_rounded,
                                                  size: 12,
                                                  color: admins.isEmpty
                                                      ? Colors.orange
                                                      : Colors.grey.shade500),
                                              const SizedBox(width: 4),
                                              Expanded(
                                                child: Text(
                                                  admins.isEmpty
                                                      ? 'No admin assigned yet'
                                                      : 'Handled by: ${admins.join(", ")}',
                                                  style: TextStyle(
                                                    fontSize: 11,
                                                    color: admins.isEmpty
                                                        ? Colors.orange.shade800
                                                        : Colors.grey.shade600,
                                                    fontWeight: admins.isEmpty
                                                        ? FontWeight.w600
                                                        : FontWeight.normal,
                                                  ),
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 10, vertical: 6),
                                      decoration: BoxDecoration(
                                        color: color.withValues(alpha: 0.1),
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                      child: Column(
                                        children: [
                                          Text('$docCount',
                                              style: TextStyle(
                                                  fontSize: 14,
                                                  fontWeight: FontWeight.bold,
                                                  color: color)),
                                          Text(
                                              docCount == 1 ? 'file' : 'files',
                                              style: TextStyle(
                                                  fontSize: 9, color: color)),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Icon(Icons.chevron_right_rounded,
                                        color: Colors.grey.shade400),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                      ),
          ),
        ],
      ),
    );
  }
}
