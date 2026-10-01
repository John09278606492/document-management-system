import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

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
      final response = await supabase
          .from('activity_logs')
          .select('*, users(name, email, role)')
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
                const Spacer(),
                Text('Last 100 activities',
                    style: TextStyle(
                        fontSize: 11,
                        color: Colors.white.withValues(alpha: 0.4))),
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
                    : ListView.builder(
                        padding: const EdgeInsets.all(16),
                        itemCount: _filteredLogs.length,
                        itemBuilder: (context, index) {
                          final log = _filteredLogs[index];
                          final user = log['users'];
                          final userName =
                              user?['name'] ?? 'Unknown User';
                          final userRole = user?['role'];
                          final action = log['action'] ?? 'Action';
                          final timestamp = log['timestamp'] ??
                              log['created_at'];
                          final actionColor =
                              _getActionColor(action);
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
                              crossAxisAlignment:
                                  CrossAxisAlignment.start,
                              children: [
                                // Action icon
                                Container(
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    color:
                                        actionColor.withValues(alpha: 0.15),
                                    borderRadius:
                                        BorderRadius.circular(12),
                                  ),
                                  child: Icon(
                                      _getActionIcon(action),
                                      color: actionColor,
                                      size: 20),
                                ),
                                const SizedBox(width: 12),

                                // Details
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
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
                                              color: Colors.white
                                                  .withValues(alpha: 0.5)),
                                          const SizedBox(width: 4),
                                          // Expanded so a long name doesn't
                                          // push the role badge off the
                                          // edge of this log card — it
                                          // just ellipsizes instead.
                                          Expanded(
                                            child: Text(
                                              userName,
                                              overflow: TextOverflow.ellipsis,
                                              maxLines: 1,
                                              style: TextStyle(
                                                fontSize: 12,
                                                color: Colors.white
                                                    .withValues(alpha: 0.7),
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 6),
                                          Container(
                                            padding:
                                                const EdgeInsets.symmetric(
                                                    horizontal: 6,
                                                    vertical: 1),
                                            decoration: BoxDecoration(
                                              color: roleColor
                                                  .withValues(alpha: 0.2),
                                              borderRadius:
                                                  BorderRadius.circular(
                                                      6),
                                            ),
                                            child: Text(
                                              _getRoleLabel(userRole),
                                              style: TextStyle(
                                                fontSize: 9,
                                                color: roleColor ==
                                                        const Color(
                                                            0xFF003087)
                                                    ? const Color(
                                                        0xFFFFD700)
                                                    : Colors.white,
                                                fontWeight:
                                                    FontWeight.bold,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 4),

                                      // Time
                                      Row(
                                        children: [
                                          Icon(Icons.access_time_rounded,
                                              size: 11,
                                              color: Colors.white
                                                  .withValues(alpha: 0.4)),
                                          const SizedBox(width: 4),
                                          Text(
                                            _timeAgo(timestamp),
                                            style: TextStyle(
                                              fontSize: 10,
                                              color: Colors.white
                                                  .withValues(alpha: 0.4),
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          Text(
                                            _formatDate(timestamp),
                                            style: TextStyle(
                                              fontSize: 10,
                                              color: Colors.white
                                                  .withValues(alpha: 0.3),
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
                        },
                      ),
          ),
        ],
      ),
    );
  }
}