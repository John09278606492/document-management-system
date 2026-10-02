import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'all_documents_screen.dart';
import 'staff_documents_screen.dart';
import 'office_clusters.dart';

/// Admin's "My Documents" tab landing screen. Previously this tab went
/// straight into StaffDocumentsScreen, which only ever shows whoever is
/// currently logged in's own uploads — so an Admin had no way to see
/// what any of their office's Staff members had filed without asking
/// them directly. This splits the tab into folders instead: one per
/// Staff member in the Admin's own office (tapping one opens
/// AllDocumentsScreen locked to that person's uploads within this
/// office — the same lockedUploaderId drill-down AllDocumentsScreen
/// already supports for the DCO's Offices hub, just wired up here too),
/// plus a "My Documents" folder for the Admin's own uploads (reuses
/// StaffDocumentsScreen as-is, since that already filters to whoever is
/// currently logged in — which for this folder is the Admin herself).
class AdminDocumentsHubScreen extends StatefulWidget {
  final VoidCallback? onBack;

  // True when this is the currently-selected bottom nav tab. main_screen
  // keeps every tab mounted at once (IndexedStack), so switching tabs
  // never re-runs initState — meaning a new staff account, or a document
  // scanned/uploaded elsewhere, would never show up here until the app
  // was force-closed and reopened. didUpdateWidget below re-fetches the
  // moment this flips from false to true (i.e. the Admin just switched
  // onto this tab). Defaults to true so this still behaves normally if
  // ever pushed as its own screen instead of used as a tab.
  final bool isActive;

  const AdminDocumentsHubScreen({super.key, this.onBack, this.isActive = true});

  @override
  State<AdminDocumentsHubScreen> createState() =>
      _AdminDocumentsHubScreenState();
}

class _AdminDocumentsHubScreenState extends State<AdminDocumentsHubScreen> {
  final supabase = Supabase.instance.client;
  bool isLoading = true;
  String? _categoryId;
  // Raw bare office code (e.g. "HRM"), as stored in categories.name —
  // kept separate from _categoryName (the spelled-out display version)
  // because matching an incoming document's current_destination needs
  // the exact bare code, the same string the DCO's Send to Office
  // suggestion chips offer her to tap.
  String? _categoryCode;
  String? _categoryName;
  String? _adminName;
  int _adminDocCount = 0;
  int _incomingCount = 0;
  List<Map<String, dynamic>> _staffUsers = [];
  Map<String, int> _staffDocCounts = {};

  // Admin's theme color, matching main_screen's _themeColor for userRole
  // == 'admin' (see main_screen.dart) — kept as a local constant here
  // since this screen doesn't have access to that getter.
  static const Color _themeColor = Color(0xFF1565C0);

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant AdminDocumentsHubScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isActive && !oldWidget.isActive) {
      _load();
    }
  }

  Future<void> _load() async {
    setState(() => isLoading = true);
    try {
      final user = supabase.auth.currentUser;
      if (user == null) {
        if (mounted) setState(() => isLoading = false);
        return;
      }

      final me = await supabase
          .from('users')
          .select('id, name, category_id')
          .eq('id', user.id)
          .single();

      final categoryId = me['category_id']?.toString();
      final adminId = me['id']?.toString();
      final adminName = me['name']?.toString();

      String? categoryCode;
      String? categoryName;
      if (categoryId != null) {
        final cat = await supabase
            .from('categories')
            .select('name')
            .eq('id', categoryId)
            .maybeSingle();
        categoryCode = cat?['name']?.toString();
        categoryName = OfficeClusters.displayName(categoryCode);
      }

      var staff = <Map<String, dynamic>>[];
      final docCounts = <String, int>{};
      var adminCount = 0;
      var incomingCount = 0;

      if (categoryId != null) {
        final results = await Future.wait([
          supabase
              .from('users')
              .select('id, name')
              .eq('category_id', categoryId)
              .eq('role', 'staff')
              .order('name'),
          supabase
              .from('documents')
              .select('uploaded_by')
              .eq('category_id', categoryId),
        ]);

        staff = List<Map<String, dynamic>>.from(results[0]);
        final docs = List<Map<String, dynamic>>.from(results[1]);

        for (final doc in docs) {
          final uploader = doc['uploaded_by']?.toString();
          if (uploader == null) continue;
          if (uploader == adminId) {
            adminCount++;
          } else {
            docCounts[uploader] = (docCounts[uploader] ?? 0) + 1;
          }
        }

        // Documents from ANY office that the DCO has routed to THIS
        // office via Send to Office — a routed document never moves
        // category, so this can't reuse the eq('category_id', ...)
        // query above and has to match current_destination instead.
        // Never blocks the rest of the hub from loading if it fails.
        if (categoryCode != null && categoryCode.isNotEmpty) {
          try {
            final incoming = await supabase
                .from('documents')
                .select('id')
                .ilike('current_destination', categoryCode);
            incomingCount = List.from(incoming).length;
          } catch (_) {
            incomingCount = 0;
          }
        }
      }

      if (!mounted) return;
      setState(() {
        _categoryId = categoryId;
        _categoryCode = categoryCode;
        _categoryName = categoryName;
        _adminName = adminName;
        _staffUsers = staff;
        _staffDocCounts = docCounts;
        _adminDocCount = adminCount;
        _incomingCount = incomingCount;
        isLoading = false;
      });
    } catch (e) {
      if (mounted) setState(() => isLoading = false);
    }
  }

  void _openMyDocuments() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const StaffDocumentsScreen()),
    );
  }

  void _openIncoming() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => AllDocumentsScreen(
          lockedDestination: _categoryCode,
          lockedCategoryName: 'Incoming — ${_categoryName ?? 'This Office'}',
          lockedCategoryColor: const Color(0xFFE65100),
        ),
      ),
    );
  }

  void _openStaff(String staffId, String staffName) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => AllDocumentsScreen(
          lockedCategoryId: _categoryId,
          lockedCategoryName: _categoryName,
          lockedCategoryColor: _themeColor,
          lockedUploaderId: staffId,
          lockedUploaderName: staffName,
        ),
      ),
    );
  }

  Widget _folderCard({
    required IconData icon,
    required Color color,
    required String title,
    required String subtitle,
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
                          color: Color(0xFF1A1A1A)),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis),
                  const SizedBox(height: 4),
                  Text(subtitle,
                      style:
                          TextStyle(fontSize: 12, color: Colors.grey.shade600),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis),
                  const SizedBox(height: 8),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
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
    return Scaffold(
      backgroundColor: const Color(0xFFF5F6FA),
      body: Column(
        children: [
          // BISU Header
          Container(
            width: double.infinity,
            decoration: const BoxDecoration(color: _themeColor),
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
                        // Always shown: pops when pushed as its own
                        // route, otherwise falls back to onBack (jumps
                        // to the Home tab) when showing as the Admin's
                        // "Documents" bottom-nav tab.
                        IconButton(
                          icon: const Icon(Icons.arrow_back,
                              color: Colors.white),
                          onPressed: () {
                            if (Navigator.canPop(context)) {
                              Navigator.pop(context);
                            } else {
                              widget.onBack?.call();
                            }
                          },
                        ),
                        ClipOval(
                          child: Image.asset('assets/images/bisu_logo.webp',
                              width: 36, height: 36, fit: BoxFit.cover),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('BISU Balilihan Campus',
                                  style: TextStyle(
                                      fontSize: 11,
                                      color: Color(0xFFFFD700),
                                      fontWeight: FontWeight.w700)),
                              Text(
                                _categoryName ?? 'Documents',
                                style: const TextStyle(
                                    fontSize: 14,
                                    color: Colors.white,
                                    fontWeight: FontWeight.bold),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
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
            color: _themeColor.withValues(alpha: 0.05),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: const Text(
              'Choose a folder to see just that person\'s documents.',
              style: TextStyle(fontSize: 11, color: _themeColor),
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
                        _folderCard(
                          icon: Icons.folder_shared_rounded,
                          color: _themeColor,
                          title: 'My Documents',
                          subtitle: _adminName ?? 'Your own uploads',
                          docCount: _adminDocCount,
                          onTap: _openMyDocuments,
                        ),
                        // Documents the DCO has sent to this office from
                        // elsewhere — a distinct orange so it reads as
                        // "needs your attention" next to the blue/green
                        // folders above and below it. Only shown once the
                        // Admin actually has an office assigned.
                        if (_categoryCode != null && _categoryCode!.isNotEmpty)
                          _folderCard(
                            icon: Icons.move_to_inbox_rounded,
                            color: const Color(0xFFE65100),
                            title: 'Incoming',
                            subtitle:
                                'Sent to ${_categoryName ?? 'this office'} by the DCO',
                            docCount: _incomingCount,
                            onTap: _openIncoming,
                          ),
                        if (_staffUsers.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 24),
                            child: Center(
                              child: Text(
                                'No staff accounts in this office yet',
                                style: TextStyle(
                                    color: Colors.grey.shade400, fontSize: 13),
                              ),
                            ),
                          )
                        else
                          ..._staffUsers.map((s) {
                            final id = s['id']?.toString() ?? '';
                            final name = s['name']?.toString() ?? 'Unnamed';
                            final count = _staffDocCounts[id] ?? 0;
                            return _folderCard(
                              icon: Icons.badge_rounded,
                              color: const Color(0xFF1B7A3E),
                              title: name,
                              subtitle: 'Staff',
                              docCount: count,
                              onTap: () => _openStaff(id, name),
                            );
                          }),
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}
