import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'office_clusters.dart';

class AuditTrailScreen extends StatefulWidget {
  const AuditTrailScreen({super.key});

  @override
  State<AuditTrailScreen> createState() => _AuditTrailScreenState();
}

class _AuditTrailScreenState extends State<AuditTrailScreen> {
  final supabase = Supabase.instance.client;
  List<Map<String, dynamic>> logs = [];
  bool isLoading = true;
  String searchQuery = '';
  // Toggles the log list between plain chronological order and sections
  // grouped by which of the 4 BISU clusters each log's user belongs to
  // (Super Admin, who has no single office, gets its own section) — the
  // Super Admin asked to be able to see activity broken down by office
  // cluster, not just as one long mixed feed.
  bool _groupByCluster = false;
  final TextEditingController _searchController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _loadLogs();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadLogs() async {
    try {
      // Nested-embed the acting user's office (categories(name)) the
      // same way manage_users_screen.dart does, so every entry here can
      // show which office that account belongs to and be grouped by
      // that office's cluster.
      final response = await supabase
          .from('activity_logs')
          .select('*, users(name, email, role, categories(name))')
          .order('timestamp', ascending: false)
          .limit(100);
      setState(() {
        logs = List<Map<String, dynamic>>.from(response);
        isLoading = false;
      });
    } catch (e) {
      setState(() => isLoading = false);
    }
  }

  // The acting user's office, spelled out for display (e.g. "DCO" ->
  // "Document Control"). Null for Super Admin (no single office) or any
  // account with no office assigned yet.
  String? _officeOf(Map? user) {
    final cat = user?['categories'];
    if (cat is Map && cat['name'] != null) {
      return OfficeClusters.displayName(cat['name'].toString());
    }
    return null;
  }

  // Which of the 4 real clusters the acting user's office reports up
  // through, null when it can't be resolved (no office, or a custom
  // office outside the seeded list).
  String? _clusterCodeOf(Map? user) {
    final cat = user?['categories'];
    if (cat is Map) {
      return OfficeClusters.clusterCodeOf(Map<String, dynamic>.from(cat));
    }
    return null;
  }

  String _formatDate(String? dateStr) {
    if (dateStr == null) return '';
    try {
      final date = DateTime.parse(dateStr).toLocal();
      final months = ['Jan','Feb','Mar','Apr','May','Jun',
                      'Jul','Aug','Sep','Oct','Nov','Dec'];
      return '${months[date.month-1]} ${date.day}, ${date.year} ${date.hour.toString().padLeft(2,'0')}:${date.minute.toString().padLeft(2,'0')}';
    } catch (_) {
      return dateStr.substring(0, 10);
    }
  }

  String _timeAgo(String? dateStr) {
    if (dateStr == null) return '';
    try {
      final date = DateTime.parse(dateStr).toLocal();
      final diff = DateTime.now().difference(date);
      if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
      if (diff.inHours < 24) return '${diff.inHours}h ago';
      if (diff.inDays < 7) return '${diff.inDays}d ago';
      return _formatDate(dateStr);
    } catch (_) {
      return '';
    }
  }

  IconData _getActionIcon(String? action) {
    if (action == null) return Icons.info_rounded;
    final a = action.toLowerCase();
    if (a.contains('upload')) return Icons.upload_file_rounded;
    if (a.contains('archive')) return Icons.archive_rounded;
    if (a.contains('delete')) return Icons.delete_rounded;
    if (a.contains('login')) return Icons.login_rounded;
    if (a.contains('logout')) return Icons.logout_rounded;
    if (a.contains('scan')) return Icons.document_scanner_rounded;
    if (a.contains('qr')) return Icons.qr_code_rounded;
    return Icons.history_rounded;
  }

  Color _getActionColor(String? action) {
    if (action == null) return Colors.grey;
    final a = action.toLowerCase();
    if (a.contains('upload') || a.contains('scan')) {
      return const Color(0xFF1B7A3E);
    }
    if (a.contains('delete')) return Colors.red;
    if (a.contains('archive')) return const Color(0xFF546E7A);
    if (a.contains('login')) return const Color(0xFF1565C0);
    if (a.contains('logout')) return Colors.orange;
    return const Color(0xFF003087);
  }

  String _getRoleLabel(String? role) {
    switch (role) {
      case 'super_admin': return 'Super Admin';
      case 'admin': return 'Admin';
      case 'staff': return 'Staff';
      default: return role ?? 'Unknown';
    }
  }

  Color _getRoleColor(String? role) {
    switch (role) {
      case 'super_admin': return const Color(0xFF003087);
      case 'admin': return const Color(0xFF1565C0);
      case 'staff': return const Color(0xFF1B7A3E);
      default: return Colors.grey;
    }
  }

  List<Map<String, dynamic>> get _filteredLogs {
    if (searchQuery.isEmpty) return logs;
    return logs.where((log) {
      final user = log['users'];
      final name = (user?['name'] ?? '').toLowerCase();
      final action = (log['action'] ?? '').toLowerCase();
      final doc = (log['document_id'] ?? '').toLowerCase();
      return name.contains(searchQuery.toLowerCase()) ||
          action.contains(searchQuery.toLowerCase()) ||
          doc.contains(searchQuery.toLowerCase());
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0A1628),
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
                Positioned(bottom: 0, left: 0, right: 0,
                    child: Container(height: 3,
                        color: const Color(0xFFFFD700))),
                SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(4, 0, 16, 12),
                    child: Column(
                      children: [
                        Row(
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
                            const Column(
                              crossAxisAlignment:
                                  CrossAxisAlignment.start,
                              children: [
                                Text('BISU Balilihan Campus',
                                    style: TextStyle(fontSize: 10,
                                        color: Color(0xFFFFD700),
                                        fontWeight: FontWeight.w700)),
                                Text('Audit Trail',
                                    style: TextStyle(fontSize: 15,
                                        color: Colors.white,
                                        fontWeight: FontWeight.bold)),
                              ],
                            ),
                            const Spacer(),
                            IconButton(
                              icon: const Icon(Icons.refresh_rounded,
                                  color: Colors.white70),
                              onPressed: () {
                                setState(() => isLoading = true);
                                _loadLogs();
                              },
                            ),
                          ],
                        ),
                        // Search
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                          child: Container(
                            height: 40,
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.25)),
                            ),
                            child: TextField(
                              controller: _searchController,
                              style: const TextStyle(
                                  color: Colors.white, fontSize: 13),
                              decoration: InputDecoration(
                                hintText: 'Search by user or action...',
                                hintStyle: TextStyle(
                                    color: Colors.white.withValues(alpha: 0.5),
                                    fontSize: 13),
                                prefixIcon: const Icon(Icons.search_rounded,
                                    color: Colors.white54, size: 18),
                                border: InputBorder.none,
                                contentPadding:
                                    const EdgeInsets.symmetric(
                                        horizontal: 16, vertical: 10),
                              ),
                              onChanged: (v) =>
                                  setState(() => searchQuery = v),
                            ),
                          ),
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
            color: Colors.white.withValues(alpha: 0.05),
            padding: const EdgeInsets.symmetric(
                horizontal: 16, vertical: 10),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 12, vertical: 4),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFD700).withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                        color: const Color(0xFFFFD700).withValues(alpha: 0.3)),
                  ),
                  child: Text(
                    '${_filteredLogs.length} record${_filteredLogs.length != 1 ? 's' : ''}',
                    style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFFFFD700)),
                  ),
                ),
                const SizedBox(width: 8),
                GestureDetector(
                  onTap: () =>
                      setState(() => _groupByCluster = !_groupByCluster),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: _groupByCluster
                          ? const Color(0xFFFFD700).withValues(alpha: 0.18)
                          : Colors.white.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: _groupByCluster
                            ? const Color(0xFFFFD700).withValues(alpha: 0.4)
                            : Colors.white.withValues(alpha: 0.15),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _groupByCluster
                              ? Icons.workspaces_rounded
                              : Icons.view_agenda_rounded,
                          size: 13,
                          color: _groupByCluster
                              ? const Color(0xFFFFD700)
                              : Colors.white70,
                        ),
                        const SizedBox(width: 5),
                        Text(
                          _groupByCluster ? 'Grouped' : 'Group by Cluster',
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                            color: _groupByCluster
                                ? const Color(0xFFFFD700)
                                : Colors.white70,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const Spacer(),
                Flexible(
                  child: Text('Last 100 activities',
                      textAlign: TextAlign.right,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 11,
                          color: Colors.white.withValues(alpha: 0.4))),
                ),
              ],
            ),
          ),

          // Logs list
          Expanded(
            child: isLoading
                ? const Center(
                    child: CircularProgressIndicator(
                        color: Color(0xFFFFD700)))
                : _filteredLogs.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.history_rounded,
                                size: 56,
                                color: Colors.white.withValues(alpha: 0.2)),
                            const SizedBox(height: 12),
                            Text('No activity logs found',
                                style: TextStyle(
                                    color: Colors.white.withValues(alpha: 0.4),
                                    fontSize: 15)),
                          ],
                        ),
                      )
                    : _groupByCluster
                        ? ListView(
                            padding: const EdgeInsets.all(16),
                            children: _buildGroupedSections(_filteredLogs),
                          )
                        : ListView.builder(
                            padding: const EdgeInsets.all(16),
                            itemCount: _filteredLogs.length,
                            itemBuilder: (context, index) =>
                                _logCard(_filteredLogs[index]),
                          ),
          ),
        ],
      ),
    );
  }

  Widget _logCard(Map<String, dynamic> log) {
    final user = log['users'];
    final userName = user?['name'] ?? 'Unknown User';
    final userRole = user?['role'];
    final office = _officeOf(user);
    final action = log['action'] ?? 'Action';
    final timestamp = log['timestamp'] ?? log['created_at'];
    final actionColor = _getActionColor(action);
    final roleColor = _getRoleColor(userRole);

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
            color: Colors.white.withValues(alpha: 0.08)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Action icon
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: actionColor.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(_getActionIcon(action),
                color: actionColor, size: 20),
          ),
          const SizedBox(width: 12),

          // Details
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Action
                Text(
                  action,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),

                // User name + role badge
                Row(
                  children: [
                    Icon(Icons.person_rounded,
                        size: 12,
                        color: Colors.white.withValues(alpha: 0.5)),
                    const SizedBox(width: 4),
                    // Expanded so a long name doesn't push the role
                    // badge off the edge of this log card — it just
                    // ellipsizes instead.
                    Expanded(
                      child: Text(
                        userName,
                        overflow: TextOverflow.ellipsis,
                        maxLines: 1,
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.white.withValues(alpha: 0.7),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 1),
                      decoration: BoxDecoration(
                        color: roleColor.withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        _getRoleLabel(userRole),
                        style: TextStyle(
                          fontSize: 9,
                          color: roleColor == const Color(0xFF003087)
                              ? const Color(0xFFFFD700)
                              : Colors.white,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ],
                ),

                // Office — which office this account belongs to, so
                // a Super Admin can tell at a glance where an action
                // came from without opening Manage Users.
                if (office != null) ...[
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Icon(Icons.apartment_rounded,
                          size: 11,
                          color: Colors.white.withValues(alpha: 0.4)),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          office,
                          overflow: TextOverflow.ellipsis,
                          maxLines: 1,
                          style: TextStyle(
                            fontSize: 10.5,
                            color: Colors.white.withValues(alpha: 0.5),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 4),

                // Time
                Row(
                  children: [
                    Icon(Icons.access_time_rounded,
                        size: 11,
                        color: Colors.white.withValues(alpha: 0.4)),
                    const SizedBox(width: 4),
                    Text(
                      _timeAgo(timestamp),
                      style: TextStyle(
                        fontSize: 10,
                        color: Colors.white.withValues(alpha: 0.4),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      _formatDate(timestamp),
                      style: TextStyle(
                        fontSize: 10,
                        color: Colors.white.withValues(alpha: 0.3),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // Buckets the filtered logs by which cluster the acting user's office
  // reports up through (fixed display order), with Super Admin entries
  // (no single office) in their own section and anything unresolved
  // under "Other Offices" — nothing silently disappears from the
  // grouped view.
  List<Widget> _buildGroupedSections(List<Map<String, dynamic>> items) {
    final buckets = <String, List<Map<String, dynamic>>>{};
    final superAdminBucket = <Map<String, dynamic>>[];
    final noOffice = <Map<String, dynamic>>[];

    for (final log in items) {
      final user = log['users'];
      final role = user?['role'];
      if (role == 'super_admin') {
        superAdminBucket.add(log);
        continue;
      }
      final code = _clusterCodeOf(user);
      if (code == null) {
        noOffice.add(log);
        continue;
      }
      buckets.putIfAbsent(code, () => []).add(log);
    }

    final widgets = <Widget>[];
    for (final cluster in OfficeClusters.clusterOrder) {
      final entries = buckets.remove(cluster['code']);
      if (entries == null || entries.isEmpty) continue;
      widgets.add(_clusterHeader(cluster['name']!,
          OfficeClusters.colorFor(cluster['name']), entries.length));
      widgets.addAll(entries.map(_logCard));
    }
    final leftover = buckets.values.expand((e) => e).toList();
    if (leftover.isNotEmpty) {
      widgets.add(_clusterHeader(
          'Other Offices', const Color(0xFF546E7A), leftover.length));
      widgets.addAll(leftover.map(_logCard));
    }
    if (noOffice.isNotEmpty) {
      widgets.add(_clusterHeader('No Office Assigned',
          Colors.white.withValues(alpha: 0.5), noOffice.length));
      widgets.addAll(noOffice.map(_logCard));
    }
    if (superAdminBucket.isNotEmpty) {
      widgets.add(_clusterHeader('Super Admin (System-Wide)',
          const Color(0xFFFFD700), superAdminBucket.length));
      widgets.addAll(superAdminBucket.map(_logCard));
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
}