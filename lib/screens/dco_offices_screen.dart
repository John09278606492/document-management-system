import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'office_members_screen.dart';
import 'department_logos.dart';
import 'office_clusters.dart';
import 'all_documents_screen.dart';

/// The DCO's "Offices" hub — one clear, designated card per office
/// instead of every office's documents stacked together in one long
/// scroll. Each card shows which Admin (if any) handles that office
/// and how many documents it currently holds; tapping a card opens
/// OfficeMembersScreen, a drill-down of that office's Admin/Staff
/// accounts — tapping a person from there opens their documents
/// specifically (AllDocumentsScreen's lockedUploaderId), or the whole
/// office's documents together (lockedCategoryId, no uploader lock).
///
/// Offices are grouped into the same 4 real BISU clusters as the Super
/// Admin's "Office Categories" screen (see office_clusters.dart), each
/// an expandable section — so a long flat list of 30+ offices reads as
/// 4 tidy groups instead of one undifferentiated scroll.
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
  // Documents an Admin has sent up to the DCO herself via Send to
  // Office (destination "DCO" — see all_documents_screen.dart's
  // _dcoDestination), the "vice versa" direction of the Receive folder
  // every office's Admin now has.
  int _receiveCount = 0;
  // code -> row from Supabase's `code_clusters` table (code, name,
  // rule_label, category_id, logo_url), read purely to pick up each
  // cluster's display-name override and uploaded logo — same table and
  // same read-only fallback behavior as the Office Categories screen
  // (see office_clusters.dart / categories_screen.dart). If this table
  // isn't reachable, sections still group correctly using
  // OfficeClusters' static names and no logos.
  Map<String, Map<String, dynamic>> _clusterRows = {};
  bool isLoading = true;

  // Which cluster sections are currently expanded, by code — collapsed
  // (not in this set) by default, same as before, just tracked here
  // instead of left to ExpansionTile's own internal state so the header
  // can be redrawn as a custom gradient banner (see _buildClusterSection).
  final Set<String> _expandedClusters = {};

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

  // How many documents have been sent up to the DCO (destination "DCO")
  // and are waiting in her Receive view. Kept separate from the main
  // Future.wait calls below and never allowed to throw, so a problem
  // here can't block the rest of the Offices hub from loading.
  Future<int> _fetchReceiveCount() async {
    try {
      final rows = await supabase
          .from('documents')
          .select('id')
          .ilike('current_destination', AllDocumentsScreen.dcoDestination);
      return List.from(rows).length;
    } catch (_) {
      return 0;
    }
  }

  Future<void> _load() async {
    setState(() => isLoading = true);
    final receiveCount = await _fetchReceiveCount();
    try {
      final results = await Future.wait([
        supabase.from('categories').select().order('name'),
        supabase.from('users').select('name, category_id').eq('role', 'admin'),
        supabase.from('documents').select('category_id'),
        supabase.from('code_clusters').select(),
      ]);

      final cats = List<Map<String, dynamic>>.from(results[0]);
      final admins = List<Map<String, dynamic>>.from(results[1]);
      final docs = List<Map<String, dynamic>>.from(results[2]);
      final clusters = List<Map<String, dynamic>>.from(results[3]);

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
        _receiveCount = receiveCount;
        _clusterRows = {
          for (final row in clusters)
            (row['code'] ?? '').toString().trim().toUpperCase(): row,
        };
        isLoading = false;
      });
    } catch (e) {
      // `code_clusters` failing to load shouldn't block the rest of the
      // screen — retry the other three without it so offices still show
      // up, just grouped with static fallback names and no logos.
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
          _receiveCount = receiveCount;
          isLoading = false;
        });
      } catch (_) {
        if (mounted) setState(() => isLoading = false);
      }
    }
  }

  Map<String, List<Map<String, dynamic>>> _groupByCluster() {
    return OfficeClusters.groupByCluster(_categories);
  }

  String _clusterDisplayName(String code) {
    final name = (_clusterRows[code]?['name'] ?? '').toString().trim();
    return name.isNotEmpty ? name : OfficeClusters.clusterFallbackName(code);
  }

  String? _clusterLogoUrl(String code) {
    final url = (_clusterRows[code]?['logo_url'] ?? '').toString().trim();
    return url.isEmpty ? null : url;
  }

  int _docCountForCluster(List<Map<String, dynamic>> catsInCluster) {
    var total = 0;
    for (final cat in catsInCluster) {
      total += _docCountByCategory[cat['id'] as String] ?? 0;
    }
    return total;
  }

  void _openReceive() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => const AllDocumentsScreen(
          lockedDestination: AllDocumentsScreen.dcoDestination,
          lockedCategoryName: 'Receive — Sent to the DCO',
          lockedCategoryColor: Color(0xFFE65100),
        ),
      ),
    );
  }

  // Same visual language as AdminDocumentsHubScreen's folder cards —
  // deliberately orange so an Admin's Receive folder and the DCO's own
  // Receive tile read as the same feature on both sides of Send to
  // Office.
  Widget _receiveTile() {
    return GestureDetector(
      onTap: _openReceive,
      child: Container(
        margin: const EdgeInsets.only(bottom: 14),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: const Color(0xFFE65100).withValues(alpha: 0.2)),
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
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: const Color(0xFFE65100).withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(14),
              ),
              child: const Icon(Icons.move_to_inbox_rounded,
                  color: Color(0xFFE65100), size: 24),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Receive',
                      style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 15,
                          color: Color(0xFF1A1A1A))),
                  const SizedBox(height: 2),
                  Text('Documents offices have sent up to you',
                      style: TextStyle(fontSize: 11.5, color: Colors.grey.shade600)),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: const Color(0xFFE65100).withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text('$_receiveCount document(s)',
                  style: const TextStyle(
                      fontSize: 11, fontWeight: FontWeight.bold, color: Color(0xFFE65100))),
            ),
            const SizedBox(width: 6),
            Icon(Icons.chevron_right_rounded, color: Colors.grey.shade400),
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
                        child: Builder(builder: (context) {
                          final groups = _groupByCluster();
                          final sectionCodes = [
                            for (final c in OfficeClusters.clusterOrder) c['code']!,
                            if (groups.containsKey('OTHER')) 'OTHER',
                          ];
                          return ListView(
                            padding: const EdgeInsets.all(16),
                            children: [
                              _receiveTile(),
                              for (final code in sectionCodes)
                                _buildClusterSection(code, groups[code] ?? []),
                            ],
                          );
                        }),
                      ),
          ),
        ],
      ),
    );
  }

  // One expandable, collapsed-by-default section per cluster. The header
  // is a colored gradient banner (not a plain white row) so the 4
  // clusters read as distinct, branded bands at a glance — it shows the
  // cluster's own uploaded logo (if the Super Admin has set one in
  // Office Categories) and name, plus how many offices and documents sit
  // inside it; expanding it reveals every office card that belongs to
  // it. Returns an empty widget for a cluster with no offices in it at
  // all.
  Widget _buildClusterSection(String code, List<Map<String, dynamic>> catsInCluster) {
    if (catsInCluster.isEmpty) return const SizedBox.shrink();

    final isOther = code == 'OTHER';
    final displayName = isOther ? 'Other Offices' : _clusterDisplayName(code);
    final color = OfficeClusters.colorFor(displayName);
    final logoUrl = isOther ? null : _clusterLogoUrl(code);
    final docTotal = _docCountForCluster(catsInCluster);
    final expanded = _expandedClusters.contains(code);

    return Container(
      key: PageStorageKey('cluster_$code'),
      margin: const EdgeInsets.only(bottom: 14),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: color.withValues(alpha: 0.2),
            blurRadius: 12,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: () => setState(() {
                if (expanded) {
                  _expandedClusters.remove(code);
                } else {
                  _expandedClusters.add(code);
                }
              }),
              child: Ink(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: OfficeClusters.gradientFor(color),
                  ),
                ),
                padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
                child: Row(
                  children: [
                    Container(
                      width: 46,
                      height: 46,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.18),
                        shape: BoxShape.circle,
                        border: Border.all(
                            color: Colors.white.withValues(alpha: 0.55), width: 1.5),
                      ),
                      child: Center(
                        child: logoUrl != null
                            ? ClipOval(
                                child: Image.network(
                                  logoUrl,
                                  width: 40,
                                  height: 40,
                                  fit: BoxFit.cover,
                                  errorBuilder: (_, __, ___) => Icon(
                                      isOther
                                          ? Icons.folder_rounded
                                          : OfficeClusters.iconFor(displayName),
                                      color: Colors.white,
                                      size: 21),
                                ),
                              )
                            : Icon(
                                isOther
                                    ? Icons.folder_rounded
                                    : OfficeClusters.iconFor(displayName),
                                color: Colors.white,
                                size: 21,
                              ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            displayName,
                            style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 15.5,
                                color: Colors.white),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              Icon(Icons.apartment_rounded,
                                  size: 12, color: Colors.white.withValues(alpha: 0.85)),
                              const SizedBox(width: 4),
                              Text(
                                '${catsInCluster.length} office${catsInCluster.length == 1 ? '' : 's'}',
                                style: TextStyle(
                                    fontSize: 11, color: Colors.white.withValues(alpha: 0.85)),
                              ),
                              const SizedBox(width: 10),
                              Icon(Icons.description_outlined,
                                  size: 12, color: Colors.white.withValues(alpha: 0.85)),
                              const SizedBox(width: 4),
                              Text(
                                '$docTotal doc${docTotal == 1 ? '' : 's'}',
                                style: TextStyle(
                                    fontSize: 11, color: Colors.white.withValues(alpha: 0.85)),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 6),
                    AnimatedRotation(
                      turns: expanded ? 0.5 : 0,
                      duration: const Duration(milliseconds: 220),
                      child: const Icon(Icons.keyboard_arrow_down_rounded,
                          color: Colors.white, size: 26),
                    ),
                  ],
                ),
              ),
            ),
          ),
          AnimatedCrossFade(
            duration: const Duration(milliseconds: 220),
            crossFadeState:
                expanded ? CrossFadeState.showSecond : CrossFadeState.showFirst,
            firstChild: const SizedBox(width: double.infinity, height: 0),
            secondChild: Column(
              children: [
                const SizedBox(height: 4),
                ...catsInCluster.map(_buildOfficeCard),
                const SizedBox(height: 6),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // One office card inside a cluster section — the same information the
  // old flat list showed, just laid out a touch tighter since it's now
  // nested one level in under its cluster.
  Widget _buildOfficeCard(Map<String, dynamic> cat) {
    final catId = cat['id'] as String;
    final catName = cat['name'] ?? 'Unnamed Office';
    final displayName = OfficeClusters.displayName(catName);
    final color = OfficeClusters.colorFor(catName);
    final admins = _adminsByCategory[catId] ?? [];
    final docCount = _docCountByCategory[catId] ?? 0;
    final logo = DepartmentLogos.avatar(catName,
        size: 36, logoUrl: cat['logo_url'] as String?);

    return GestureDetector(
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => OfficeMembersScreen(
            categoryId: catId,
            categoryName: displayName,
            categoryColor: color,
          ),
        ),
      ),
      child: Container(
        margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: color.withValues(alpha: 0.2)),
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
                    Icon(OfficeClusters.iconFor(catName), color: color, size: 24),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(displayName,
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
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                children: [
                  Text('$docCount',
                      style: TextStyle(
                          fontSize: 14, fontWeight: FontWeight.bold, color: color)),
                  Text(docCount == 1 ? 'file' : 'files',
                      style: TextStyle(fontSize: 9, color: color)),
                ],
              ),
            ),
            const SizedBox(width: 6),
            Icon(Icons.chevron_right_rounded, color: Colors.grey.shade400),
          ],
        ),
      ),
    );
  }
}
