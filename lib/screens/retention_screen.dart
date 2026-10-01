import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'office_clusters.dart';

class RetentionScreen extends StatefulWidget {
  const RetentionScreen({super.key});

  @override
  State<RetentionScreen> createState() => _RetentionScreenState();
}

class _RetentionScreenState extends State<RetentionScreen>
    with SingleTickerProviderStateMixin {
  final supabase = Supabase.instance.client;
  List<Map<String, dynamic>> expiredDocs = [];
  List<Map<String, dynamic>> expiringDocs = [];
  List<Map<String, dynamic>> safeDocs = [];
  List<Map<String, dynamic>> archivedDocs = [];
  bool isLoading = true;
  int totalDocs = 0;
  late TabController _tabController;
  // Super Admin sees every office's documents here, so grouping by
  // cluster (same toggle as the Audit Trail) helps them scan one
  // division at a time instead of one long mixed list. Admin/Staff are
  // already scoped to their own single office, so the toggle is hidden
  // for them — grouping one office into one section adds nothing.
  bool _isSuperAdmin = false;
  bool _groupByCluster = false;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 4, vsync: this);
    _loadRetentionData();
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _loadRetentionData() async {
    try {
      final now = DateTime.now();
      final in30Days = now.add(const Duration(days: 30));

      // Scope to the caller's own office unless they're the Super
      // Admin (system-wide) — same rule already applied to Recent
      // Activity and every other per-office screen. Without this, any
      // admin/staff account granted retention permission could see
      // (and even archive, via _archiveDocument below) every OTHER
      // office's documents here too, not just their own.
      final userId = supabase.auth.currentUser?.id;
      bool isSuperAdmin = false;
      String? categoryId;
      if (userId != null) {
        final profile = await supabase
            .from('users')
            .select('role, category_id')
            .eq('id', userId)
            .maybeSingle();
        isSuperAdmin = profile != null && profile['role'] == 'super_admin';
        if (!isSuperAdmin) {
          categoryId = profile?['category_id'] as String?;
        }
      }

      // An admin/staff account with no office assigned yet must see
      // NO documents here, not every office's — falling through to an
      // unfiltered query would silently undo the scoping above for
      // exactly the accounts it matters most for.
      if (!isSuperAdmin && categoryId == null) {
        setState(() {
          totalDocs = 0;
          expiredDocs = [];
          expiringDocs = [];
          safeDocs = [];
          archivedDocs = [];
          isLoading = false;
        });
        return;
      }

      _isSuperAdmin = isSuperAdmin;

      // Nested-embed each document's office (categories(name)) so a
      // Super Admin's system-wide view can show which office every
      // document belongs to and group them by cluster.
      var query = supabase.from('documents').select('*, categories(name)');
      if (categoryId != null) {
        query = query.eq('category_id', categoryId);
      }
      final all = await query.order('retention_date');

      final allList = List<Map<String, dynamic>>.from(all);

      setState(() {
        totalDocs = allList.length;

        expiredDocs = allList.where((doc) {
          if (doc['status'] == 'archived') return false;
          final date = DateTime.tryParse(doc['retention_date'] ?? '');
          return date != null && date.isBefore(now);
        }).toList();

        expiringDocs = allList.where((doc) {
          if (doc['status'] == 'archived') return false;
          final date = DateTime.tryParse(doc['retention_date'] ?? '');
          return date != null &&
              date.isAfter(now) &&
              date.isBefore(in30Days);
        }).toList();

        safeDocs = allList.where((doc) {
          if (doc['status'] == 'archived') return false;
          final date = DateTime.tryParse(doc['retention_date'] ?? '');
          return date != null && date.isAfter(in30Days);
        }).toList();

        archivedDocs = allList
            .where((doc) => doc['status'] == 'archived')
            .toList();

        isLoading = false;
      });
    } catch (e) {
      setState(() => isLoading = false);
    }
  }

  Future<void> _archiveDocument(String id) async {
    try {
      await supabase
          .from('documents')
          .update({'status': 'archived'}).eq('id', id);
      _loadRetentionData();
      _showSnack('Document archived!', Colors.green);
    } catch (e) {
      _showSnack('Error: $e', Colors.red);
    }
  }

  void _showSnack(String msg, Color color) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: color,
      behavior: SnackBarBehavior.floating,
      shape:
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    ));
  }

  int _daysUntil(String? dateStr) {
    if (dateStr == null) return 0;
    final date = DateTime.tryParse(dateStr);
    if (date == null) return 0;
    return date.difference(DateTime.now()).inDays;
  }

  int _daysOverdue(String? dateStr) {
    if (dateStr == null) return 0;
    final date = DateTime.tryParse(dateStr);
    if (date == null) return 0;
    return DateTime.now().difference(date).inDays;
  }

  // The document's office, spelled out for display (e.g. "DCO" ->
  // "Document Control"). Null when the document has no office/category
  // on file.
  String? _officeOf(Map doc) {
    final cat = doc['categories'];
    if (cat is Map && cat['name'] != null) {
      return OfficeClusters.displayName(cat['name'].toString());
    }
    return null;
  }

  // Which of the 4 real clusters the document's office reports up
  // through, null when it can't be resolved.
  String? _clusterCodeOf(Map doc) {
    final cat = doc['categories'];
    if (cat is Map) {
      return OfficeClusters.clusterCodeOf(Map<String, dynamic>.from(cat));
    }
    return null;
  }

  String _formatDate(String? dateStr) {
    if (dateStr == null) return 'Not set';
    try {
      final date = DateTime.parse(dateStr);
      final months = [
        'Jan','Feb','Mar','Apr','May','Jun',
        'Jul','Aug','Sep','Oct','Nov','Dec'
      ];
      return '${months[date.month - 1]} ${date.day}, ${date.year}';
    } catch (_) {
      return dateStr.substring(0, 10);
    }
  }

  String _cleanFileName(String fileName) {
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
    return fileName;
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
                  child: Container(
                      height: 3, color: const Color(0xFFFFD700)),
                ),
                SafeArea(
                  child: Column(
                    children: [
                      Padding(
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
                                  width: 32,
                                  height: 32,
                                  fit: BoxFit.cover),
                            ),
                            const SizedBox(width: 10),
                            const Column(
                              crossAxisAlignment:
                                  CrossAxisAlignment.start,
                              children: [
                                Text('BISU Balilihan Campus',
                                    style: TextStyle(
                                        fontSize: 10,
                                        color: Color(0xFFFFD700),
                                        fontWeight: FontWeight.w700)),
                                Text('Retention & Archive',
                                    style: TextStyle(
                                        fontSize: 15,
                                        color: Colors.white,
                                        fontWeight: FontWeight.bold)),
                              ],
                            ),
                            const Spacer(),
                            if (_isSuperAdmin)
                              IconButton(
                                icon: Icon(
                                    _groupByCluster
                                        ? Icons.workspaces_rounded
                                        : Icons.view_agenda_rounded,
                                    color: _groupByCluster
                                        ? const Color(0xFFFFD700)
                                        : Colors.white70),
                                tooltip: _groupByCluster
                                    ? 'Showing grouped by cluster — tap for plain list'
                                    : 'Group by cluster',
                                onPressed: () => setState(
                                    () => _groupByCluster = !_groupByCluster),
                              ),
                            IconButton(
                              icon: const Icon(Icons.refresh_rounded,
                                  color: Colors.white70),
                              onPressed: () {
                                setState(() => isLoading = true);
                                _loadRetentionData();
                              },
                            ),
                          ],
                        ),
                      ),

                      // Tab bar
                      TabBar(
                        controller: _tabController,
                        indicatorColor: const Color(0xFFFFD700),
                        indicatorWeight: 3,
                        labelColor: Colors.white,
                        unselectedLabelColor: Colors.white54,
                        isScrollable: true,
                        tabAlignment: TabAlignment.start,
                        labelStyle: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600),
                        tabs: [
                          Tab(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.warning_rounded,
                                    size: 13, color: Colors.red),
                                const SizedBox(width: 4),
                                Text('Overdue (${expiredDocs.length})'),
                              ],
                            ),
                          ),
                          Tab(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.access_time_rounded,
                                    size: 13, color: Colors.orange),
                                const SizedBox(width: 4),
                                Text('Soon (${expiringDocs.length})'),
                              ],
                            ),
                          ),
                          Tab(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.check_circle_rounded,
                                    size: 13, color: Colors.green),
                                const SizedBox(width: 4),
                                Text('Safe (${safeDocs.length})'),
                              ],
                            ),
                          ),
                          Tab(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.archive_rounded,
                                    size: 13, color: Colors.white70),
                                const SizedBox(width: 4),
                                Text('Archived (${archivedDocs.length})'),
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
          ),

          // Summary cards
          Container(
            color: Colors.white,
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Expanded(child: _summaryCard('Total', totalDocs,
                    Icons.folder_copy_rounded,
                    const Color(0xFF003087))),
                const SizedBox(width: 8),
                Expanded(child: _summaryCard('Overdue',
                    expiredDocs.length,
                    Icons.warning_rounded, Colors.red)),
                const SizedBox(width: 8),
                Expanded(child: _summaryCard('Expiring',
                    expiringDocs.length,
                    Icons.access_time_rounded, Colors.orange)),
                const SizedBox(width: 8),
                Expanded(child: _summaryCard('Archived',
                    archivedDocs.length,
                    Icons.archive_rounded,
                    const Color(0xFF546E7A))),
              ],
            ),
          ),

          // Policy banner
          Container(
            color: Colors.white,
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFF003087).withValues(alpha: 0.05),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                    color: const Color(0xFF003087).withValues(alpha: 0.15)),
              ),
              child: const Row(
                children: [
                  Icon(Icons.policy_rounded,
                      color: Color(0xFF003087), size: 14),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'R.A. 9470: BISU documents are retained per their office\'s retention period (set in Office Categories). Documents must be archived or disposed of after that period ends.',
                      style: TextStyle(
                          fontSize: 10,
                          color: Color(0xFF003087),
                          height: 1.4),
                    ),
                  ),
                ],
              ),
            ),
          ),

          // Tab content
          Expanded(
            child: isLoading
                ? const Center(child: CircularProgressIndicator())
                : TabBarView(
                    controller: _tabController,
                    children: [
                      // Overdue tab
                      _buildDocList(
                        docs: expiredDocs,
                        emptyMsg: '🎉 No overdue documents!',
                        emptySubMsg: 'All documents are within retention period',
                        itemBuilder: (doc) => _docCard(
                          doc: doc,
                          color: Colors.red,
                          badge: '${_daysOverdue(doc['retention_date'])} days overdue',
                          badgeIcon: Icons.warning_rounded,
                          showArchive: true,
                          showRetentionDetail: true,
                        ),
                      ),

                      // Expiring soon tab
                      _buildDocList(
                        docs: expiringDocs,
                        emptyMsg: '✅ No documents expiring soon!',
                        emptySubMsg: 'No documents expire within 30 days',
                        itemBuilder: (doc) => _docCard(
                          doc: doc,
                          color: Colors.orange,
                          badge: '${_daysUntil(doc['retention_date'])} days left',
                          badgeIcon: Icons.access_time_rounded,
                          showArchive: false,
                          showRetentionDetail: true,
                        ),
                      ),

                      // Safe tab
                      _buildDocList(
                        docs: safeDocs,
                        emptyMsg: 'No safe documents yet',
                        emptySubMsg: 'Upload documents to see them here',
                        itemBuilder: (doc) => _docCard(
                          doc: doc,
                          color: const Color(0xFF1B7A3E),
                          badge: '${(_daysUntil(doc['retention_date']) / 365).toStringAsFixed(1)} years left',
                          badgeIcon: Icons.verified_rounded,
                          showArchive: false,
                          showRetentionDetail: true,
                        ),
                      ),

                      // Archived tab
                      _buildDocList(
                        docs: archivedDocs,
                        emptyMsg: 'No archived documents',
                        emptySubMsg: 'Archived documents will appear here',
                        itemBuilder: (doc) => _archivedCard(doc),
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildDocList({
    required List<Map<String, dynamic>> docs,
    required String emptyMsg,
    required String emptySubMsg,
    required Widget Function(Map<String, dynamic>) itemBuilder,
  }) {
    if (docs.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: Colors.grey.shade100,
                shape: BoxShape.circle,
              ),
              child: Icon(Icons.folder_open_rounded,
                  size: 48, color: Colors.grey.shade300),
            ),
            const SizedBox(height: 16),
            Text(emptyMsg,
                style: const TextStyle(
                    fontSize: 16, fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            Text(emptySubMsg,
                style: TextStyle(
                    fontSize: 12, color: Colors.grey.shade500)),
          ],
        ),
      );
    }

    if (_groupByCluster) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: _buildGroupedSections(docs, itemBuilder),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: docs.length,
      itemBuilder: (context, index) => itemBuilder(docs[index]),
    );
  }

  // Buckets a doc list by cluster (Administration and Finance, Academic
  // Affairs, Research/Innovation/Extension, Student Affairs — in that
  // fixed display order), with a custom/unresolved office under "Other
  // Offices" and a document with no office at all under its own bucket,
  // so nothing silently disappears from the grouped view.
  List<Widget> _buildGroupedSections(
      List<Map<String, dynamic>> docs,
      Widget Function(Map<String, dynamic>) itemBuilder) {
    final buckets = <String, List<Map<String, dynamic>>>{};
    final noOffice = <Map<String, dynamic>>[];

    for (final doc in docs) {
      if (doc['categories'] == null) {
        noOffice.add(doc);
        continue;
      }
      final code = _clusterCodeOf(doc) ?? 'OTHER';
      buckets.putIfAbsent(code, () => []).add(doc);
    }

    final widgets = <Widget>[];
    for (final cluster in OfficeClusters.clusterOrder) {
      final entries = buckets.remove(cluster['code']);
      if (entries == null || entries.isEmpty) continue;
      widgets.add(_clusterHeader(cluster['name']!,
          OfficeClusters.colorFor(cluster['name']), entries.length));
      widgets.addAll(entries.map(itemBuilder));
    }
    final leftover = buckets.values.expand((e) => e).toList();
    if (leftover.isNotEmpty) {
      widgets.add(_clusterHeader(
          'Other Offices', const Color(0xFF546E7A), leftover.length));
      widgets.addAll(leftover.map(itemBuilder));
    }
    if (noOffice.isNotEmpty) {
      widgets.add(_clusterHeader(
          'No Office Assigned', Colors.grey.shade600, noOffice.length));
      widgets.addAll(noOffice.map(itemBuilder));
    }
    return widgets;
  }

  Widget _clusterHeader(String title, Color color, int count) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 18, 2, 8),
      child: Row(
        children: [
          Container(
            width: 3,
            height: 14,
            decoration: BoxDecoration(
                color: color, borderRadius: BorderRadius.circular(2)),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(title.toUpperCase(),
                style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: color,
                    letterSpacing: 0.8),
                maxLines: 1,
                overflow: TextOverflow.ellipsis),
          ),
          Text('$count',
              style: TextStyle(
                  fontSize: 11,
                  color: color.withValues(alpha: 0.7),
                  fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }

  Widget _docCard({
    required Map doc,
    required Color color,
    required String badge,
    required IconData badgeIcon,
    required bool showArchive,
    required bool showRetentionDetail,
  }) {
    final fileName = doc['file_name'] ?? 'Unknown';
    final cleanName = _cleanFileName(fileName);
    final retentionDate = doc['retention_date'];
    final uploadDate = doc['upload_date'];

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.2)),
        boxShadow: [
          BoxShadow(
            color: Colors.grey.withValues(alpha: 0.06),
            blurRadius: 8,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        children: [
          // Main row
          Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(Icons.insert_drive_file_rounded,
                      color: color, size: 22),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(cleanName,
                          style: const TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 13),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis),
                      if (_officeOf(doc) != null) ...[
                        const SizedBox(height: 2),
                        Row(
                          children: [
                            Icon(Icons.apartment_rounded,
                                size: 10, color: Colors.grey.shade500),
                            const SizedBox(width: 3),
                            Flexible(
                              child: Text(_officeOf(doc)!,
                                  style: TextStyle(
                                      fontSize: 10,
                                      color: Colors.grey.shade600,
                                      fontWeight: FontWeight.w600),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis),
                            ),
                          ],
                        ),
                      ],
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          Icon(badgeIcon, size: 12, color: color),
                          const SizedBox(width: 4),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 2),
                            decoration: BoxDecoration(
                              color: color.withValues(alpha: 0.1),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(badge,
                                style: TextStyle(
                                    color: color,
                                    fontSize: 10,
                                    fontWeight: FontWeight.bold)),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                if (showArchive)
                  ElevatedButton(
                    onPressed: () => _archiveDocument(doc['id']),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.red,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 6),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8)),
                    ),
                    child: const Text('Archive',
                        style: TextStyle(fontSize: 11)),
                  ),
              ],
            ),
          ),

          // Retention detail bar
          if (showRetentionDetail)
            Container(
              padding: const EdgeInsets.symmetric(
                  horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.04),
                borderRadius: const BorderRadius.only(
                  bottomLeft: Radius.circular(14),
                  bottomRight: Radius.circular(14),
                ),
                border: Border(
                    top: BorderSide(color: color.withValues(alpha: 0.1))),
              ),
              child: Column(
                children: [
                  Row(
                    children: [
                      Icon(Icons.calendar_today_rounded,
                          size: 11, color: Colors.grey.shade500),
                      const SizedBox(width: 6),
                      Text('Uploaded: ${_formatDate(uploadDate)}',
                          style: TextStyle(
                              fontSize: 10,
                              color: Colors.grey.shade500)),
                      const Spacer(),
                      Icon(Icons.event_busy_rounded,
                          size: 11, color: color),
                      const SizedBox(width: 6),
                      Text(
                          'Expires: ${_formatDate(retentionDate)}',
                          style: TextStyle(
                              fontSize: 10,
                              color: color,
                              fontWeight: FontWeight.w600)),
                    ],
                  ),
                  const SizedBox(height: 8),
                  // Retention progress bar
                  _retentionProgressBar(
                      uploadDate, retentionDate, color),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Icon(Icons.policy_rounded,
                          size: 10, color: Colors.grey.shade400),
                      const SizedBox(width: 4),
                      Text(
                          'Shelf life: ${_retentionPeriodLabel(uploadDate, retentionDate)} per R.A. 9470',
                          style: TextStyle(
                              fontSize: 9,
                              color: Colors.grey.shade400)),
                    ],
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  // The retention period is no longer a flat 5 years for every
  // document — each office/category can have its own (set in the
  // Office Categories screen). Rather than hardcoding a number
  // anywhere in this screen, this derives the actual period FROM the
  // gap between when a specific document was uploaded and when it's
  // set to expire, so the label is always correct for that document
  // even if different offices use different periods.
  String _retentionPeriodLabel(String? uploadDate, String? retentionDate) {
    try {
      final upload = DateTime.parse(uploadDate ?? '');
      final expiry = DateTime.parse(retentionDate ?? '');
      final years = (expiry.difference(upload).inDays / 365).round();
      if (years <= 0) return 'per office policy';
      return '$years year${years == 1 ? '' : 's'}';
    } catch (_) {
      return 'per office policy';
    }
  }

  Widget _retentionProgressBar(
      String? uploadDate, String? retentionDate, Color color) {
    double progress = 0.0;
    String label = '';
    try {
      final upload = DateTime.parse(uploadDate ?? '');
      final expiry = DateTime.parse(retentionDate ?? '');
      final total = expiry.difference(upload).inDays;
      final elapsed =
          DateTime.now().difference(upload).inDays;
      progress = (elapsed / total).clamp(0.0, 1.0);
      final pct = (progress * 100).round();
      label = '$pct% of retention period used';
    } catch (_) {
      label = 'Retention period varies by office';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: LinearProgressIndicator(
            value: progress,
            backgroundColor: color.withValues(alpha: 0.1),
            valueColor: AlwaysStoppedAnimation<Color>(color),
            minHeight: 8,
          ),
        ),
        const SizedBox(height: 4),
        Text(label,
            style: TextStyle(
                fontSize: 9, color: Colors.grey.shade400)),
      ],
    );
  }

  // Archived document card with retention info
  Widget _archivedCard(Map doc) {
    final fileName = doc['file_name'] ?? 'Unknown';
    const color = Color(0xFF546E7A);
    final retentionDate = doc['retention_date'];
    final uploadDate = doc['upload_date'];

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.2)),
        boxShadow: [
          BoxShadow(
            color: Colors.grey.withValues(alpha: 0.06),
            blurRadius: 8,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        children: [
          // Main row
          Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(Icons.archive_rounded,
                      color: color, size: 22),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(_cleanFileName(fileName),
                          style: const TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 13),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis),
                      if (_officeOf(doc) != null) ...[
                        const SizedBox(height: 2),
                        Row(
                          children: [
                            Icon(Icons.apartment_rounded,
                                size: 10, color: Colors.grey.shade500),
                            const SizedBox(width: 3),
                            Flexible(
                              child: Text(_officeOf(doc)!,
                                  style: TextStyle(
                                      fontSize: 10,
                                      color: Colors.grey.shade600,
                                      fontWeight: FontWeight.w600),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis),
                            ),
                          ],
                        ),
                      ],
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          const Icon(Icons.archive_rounded,
                              size: 12, color: color),
                          const SizedBox(width: 4),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 2),
                            decoration: BoxDecoration(
                              color: color.withValues(alpha: 0.1),
                              borderRadius:
                                  BorderRadius.circular(8),
                            ),
                            child: const Text('ARCHIVED',
                                style: TextStyle(
                                    color: color,
                                    fontSize: 10,
                                    fontWeight: FontWeight.bold)),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

          // Retention detail for archived
          Container(
            padding: const EdgeInsets.symmetric(
                horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.04),
              borderRadius: const BorderRadius.only(
                bottomLeft: Radius.circular(14),
                bottomRight: Radius.circular(14),
              ),
              border: Border(
                  top: BorderSide(color: color.withValues(alpha: 0.1))),
            ),
            child: Column(
              children: [
                Row(
                  children: [
                    Icon(Icons.calendar_today_rounded,
                        size: 11, color: Colors.grey.shade500),
                    const SizedBox(width: 6),
                    Text('Uploaded: ${_formatDate(uploadDate)}',
                        style: TextStyle(
                            fontSize: 10,
                            color: Colors.grey.shade500)),
                    const Spacer(),
                    const Icon(Icons.event_busy_rounded,
                        size: 11, color: color),
                    const SizedBox(width: 6),
                    Text(
                        'Retention: ${_formatDate(retentionDate)}',
                        style: const TextStyle(
                            fontSize: 10,
                            color: color,
                            fontWeight: FontWeight.w600)),
                  ],
                ),
                const SizedBox(height: 8),
                _retentionProgressBar(
                    uploadDate, retentionDate, color),
                const SizedBox(height: 8),

                // Archived disclaimer
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Colors.grey.shade100,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.info_outline_rounded,
                          size: 12, color: color),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'This document has been archived per R.A. 9470. It completed its ${_retentionPeriodLabel(uploadDate, retentionDate)} shelf life and is now in permanent archive storage.',
                          style: TextStyle(
                              fontSize: 9,
                              color: Colors.grey.shade500,
                              height: 1.4),
                        ),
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
  }

  Widget _summaryCard(String label, int value,
      IconData icon, Color color) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.2)),
      ),
      child: Column(
        children: [
          Icon(icon, color: color, size: 18),
          const SizedBox(height: 4),
          Text(value.toString(),
              style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                  color: color)),
          Text(label,
              style: TextStyle(
                  fontSize: 9,
                  color: color.withValues(alpha: 0.7),
                  fontWeight: FontWeight.w500)),
        ],
      ),
    );
  }
}
