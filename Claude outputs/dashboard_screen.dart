import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'office_clusters.dart';

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key});

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen>
    with SingleTickerProviderStateMixin {
  final supabase = Supabase.instance.client;
  int totalDocuments = 0;
  int totalUsers = 0;
  int totalCategories = 0;
  int uploadedDocuments = 0;
  int archivedDocuments = 0;
  Map<String, int> categoryStats = {};
  List<Map<String, dynamic>> recentDocuments = [];
  bool isLoading = true;
  late AnimationController _animController;
  late Animation<double> _anim;

  @override
  void initState() {
    super.initState();
    _animController = AnimationController(
      duration: const Duration(milliseconds: 1200),
      vsync: this,
    );
    _anim = CurvedAnimation(
      parent: _animController,
      curve: Curves.easeOutCubic,
    );
    _loadStats();
  }

  @override
  void dispose() {
    _animController.dispose();
    super.dispose();
  }

  Future<void> _loadStats() async {
    try {
      final docs = await supabase.from('documents').select();
      final users = await supabase.from('users').select();
      final cats = await supabase.from('categories').select();
      final recent = await supabase
          .from('documents')
          .select()
          .order('created_at', ascending: false)
          .limit(5);

      final docList = List<Map<String, dynamic>>.from(docs);
      final catList = List<Map<String, dynamic>>.from(cats);

      // Build category stats
      final catMap = <String, String>{};
      for (final cat in catList) {
        catMap[cat['id']] = cat['name'];
      }
      final catStats = <String, int>{};
      for (final doc in docList) {
        final catId = doc['category_id'];
        final catName =
            catId != null ? catMap[catId] ?? 'Uncategorized' : 'Uncategorized';
        catStats[catName] = (catStats[catName] ?? 0) + 1;
      }

      setState(() {
        totalDocuments = docList.length;
        totalUsers = List.from(users).length;
        totalCategories = catList.length;
        // Documents only ever have status 'pending' or 'archived' in the
        // database (see _statusLabel below) — 'pending' just means "filed,
        // not archived," not "awaiting review." This used to also populate
        // a separate pendingDocuments count for a second "Pending" bar
        // below, which duplicated this one number under two different
        // labels ("Pending" and "Uploaded") and made the status breakdown
        // look like it had more documents than it really did. Now there's
        // one count, shown once, with the same non-alarming wording used
        // everywhere else in the app.
        uploadedDocuments =
            docList.where((d) => d['status'] == 'pending').length;
        archivedDocuments =
            docList.where((d) => d['status'] == 'archived').length;
        categoryStats = catStats;
        recentDocuments = List<Map<String, dynamic>>.from(recent);
        isLoading = false;
      });
      _animController.forward(from: 0);
    } catch (e) {
      setState(() => isLoading = false);
    }
  }

  Color _getCategoryColor(String name) {
    switch (name) {
      case 'Research': return const Color(0xFF6A1B9A);
      case 'Extension': return const Color(0xFF00838F);
      case 'CCIS': return const Color(0xFF1565C0);
      case 'CTAS': return const Color(0xFF1B7A3E);
      case 'CCJ': return const Color(0xFF8B0000);
      case 'Administration': return const Color(0xFF003087);
      case 'Uncategorized': return Colors.grey;
      default: return const Color(0xFFE65100);
    }
  }

  Color _getStatusColor(String status) {
    switch (status) {
      case 'pending': return const Color(0xFF1B7A3E);
      case 'archived': return const Color(0xFF546E7A);
      default: return const Color(0xFFF57C00);
    }
  }

  String _formatDate(String? dateStr) {
    if (dateStr == null) return '';
    try {
      final date = DateTime.parse(dateStr);
      final months = ['Jan','Feb','Mar','Apr','May','Jun',
                      'Jul','Aug','Sep','Oct','Nov','Dec'];
      return '${months[date.month-1]} ${date.day}, ${date.year}';
    } catch (_) {
      return dateStr.substring(0, 10);
    }
  }

  // Documents only ever have status 'pending' or 'archived' (no
  // approve/reject workflow), so show 'pending' to the user as
  // "Uploaded" instead of the raw, approval-sounding DB value.
  String _statusLabel(String status) =>
      status == 'archived' ? 'ARCHIVED' : 'UPLOADED';

  String _cleanFileName(String fileName) {
    if (fileName.startsWith('SCAN_') || fileName.startsWith('DOC_')) {
      final parts = fileName.split('_');
      if (parts.length > 1) {
        final timestamp = parts[1].split('.').first;
        if (timestamp.length > 8) {
          try {
            final ts = int.parse(timestamp);
            final date = DateTime.fromMillisecondsSinceEpoch(ts);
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
                              width: 34, height: 34,
                              fit: BoxFit.cover),
                        ),
                        const SizedBox(width: 10),
                        const Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('BISU Balilihan Campus',
                                style: TextStyle(fontSize: 10,
                                    color: Color(0xFFFFD700),
                                    fontWeight: FontWeight.w700)),
                            Text('System Dashboard',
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
                            _loadStats();
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),

          // Body
          Expanded(
            child: isLoading
                ? const Center(child: CircularProgressIndicator())
                : AnimatedBuilder(
                    animation: _anim,
                    builder: (context, child) {
                      return SingleChildScrollView(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // Date
                            Row(
                              children: [
                                const Icon(Icons.access_time_rounded,
                                    size: 13, color: Colors.grey),
                                const SizedBox(width: 4),
                                Text(
                                  'Updated: ${_formatDate(DateTime.now().toIso8601String())}',
                                  style: TextStyle(
                                      fontSize: 11,
                                      color: Colors.grey.shade500),
                                ),
                              ],
                            ),
                            const SizedBox(height: 16),

                            // Top stats
                            Row(
                              children: [
                                Expanded(child: _topStatCard(
                                  'Total Documents',
                                  totalDocuments,
                                  Icons.folder_copy_rounded,
                                  const Color(0xFF003087),
                                )),
                                const SizedBox(width: 10),
                                Expanded(child: _topStatCard(
                                  'Total Users',
                                  totalUsers,
                                  Icons.people_rounded,
                                  const Color(0xFF1B7A3E),
                                )),
                                const SizedBox(width: 10),
                                Expanded(child: _topStatCard(
                                  'Categories',
                                  totalCategories,
                                  Icons.category_rounded,
                                  const Color(0xFFE65100),
                                )),
                              ],
                            ),
                            const SizedBox(height: 20),

                            // Document status bar chart
                            _sectionTitle('Document Status Overview'),
                            const SizedBox(height: 12),
                            Container(
                              padding: const EdgeInsets.all(20),
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(16),
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.grey.withValues(alpha: 0.08),
                                    blurRadius: 10,
                                    offset: const Offset(0, 4),
                                  ),
                                ],
                              ),
                              child: Column(
                                children: [
                                  _statusBarItem(
                                    'Uploaded',
                                    uploadedDocuments,
                                    totalDocuments,
                                    const Color(0xFF1B7A3E),
                                    Icons.check_circle_rounded,
                                  ),
                                  const SizedBox(height: 16),
                                  _statusBarItem(
                                    'Archived',
                                    archivedDocuments,
                                    totalDocuments,
                                    const Color(0xFF546E7A),
                                    Icons.archive_rounded,
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 20),

                            // Category distribution
                            if (categoryStats.isNotEmpty) ...[
                              _sectionTitle('Documents by Office'),
                              const SizedBox(height: 12),
                              Container(
                                padding: const EdgeInsets.all(20),
                                decoration: BoxDecoration(
                                  color: Colors.white,
                                  borderRadius: BorderRadius.circular(16),
                                  boxShadow: [
                                    BoxShadow(
                                      color:
                                          Colors.grey.withValues(alpha: 0.08),
                                      blurRadius: 10,
                                      offset: const Offset(0, 4),
                                    ),
                                  ],
                                ),
                                child: Column(
                                  children: [
                                    // Bar chart
                                    ...categoryStats.entries.map((e) {
                                      final color =
                                          _getCategoryColor(e.key);
                                      return Padding(
                                        padding: const EdgeInsets.only(
                                            bottom: 14),
                                        child: _categoryBarItem(
                                            OfficeClusters.displayName(e.key),
                                            e.value,
                                            totalDocuments, color),
                                      );
                                    }),
                                    const SizedBox(height: 8),
                                    const Divider(),
                                    const SizedBox(height: 8),
                                    // Donut summary
                                    _donutChart(),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 20),
                            ],

                            // Recent documents
                            _sectionTitle('Recent Documents'),
                            const SizedBox(height: 12),
                            recentDocuments.isEmpty
                                ? Container(
                                    padding: const EdgeInsets.all(24),
                                    decoration: BoxDecoration(
                                      color: Colors.white,
                                      borderRadius:
                                          BorderRadius.circular(12),
                                    ),
                                    child: const Center(
                                      child: Text('No documents yet',
                                          style: TextStyle(
                                              color: Colors.grey)),
                                    ),
                                  )
                                : Container(
                                    decoration: BoxDecoration(
                                      color: Colors.white,
                                      borderRadius:
                                          BorderRadius.circular(16),
                                      boxShadow: [
                                        BoxShadow(
                                          color: Colors.grey
                                              .withValues(alpha: 0.08),
                                          blurRadius: 10,
                                          offset: const Offset(0, 4),
                                        ),
                                      ],
                                    ),
                                    child: ListView.separated(
                                      shrinkWrap: true,
                                      physics:
                                          const NeverScrollableScrollPhysics(),
                                      itemCount: recentDocuments.length,
                                      separatorBuilder: (_, _) =>
                                          Divider(
                                              height: 1,
                                              color:
                                                  Colors.grey.shade100),
                                      itemBuilder: (context, index) {
                                        final doc =
                                            recentDocuments[index];
                                        final status =
                                            doc['status'] ?? 'pending';
                                        final fileName =
                                            doc['file_name'] ?? 'Unknown';
                                        final statusColor =
                                            _getStatusColor(status);
                                        return ListTile(
                                          contentPadding:
                                              const EdgeInsets.symmetric(
                                                  horizontal: 16,
                                                  vertical: 6),
                                          leading: Container(
                                            width: 40,
                                            height: 40,
                                            decoration: BoxDecoration(
                                              color: const Color(0xFF003087)
                                                  .withValues(alpha: 0.08),
                                              borderRadius:
                                                  BorderRadius.circular(
                                                      10),
                                            ),
                                            child: const Icon(
                                              Icons
                                                  .insert_drive_file_rounded,
                                              color: Color(0xFF003087),
                                              size: 20,
                                            ),
                                          ),
                                          title: Text(
                                            _cleanFileName(fileName),
                                            style: const TextStyle(
                                              fontSize: 13,
                                              fontWeight: FontWeight.w600,
                                            ),
                                            maxLines: 1,
                                            overflow:
                                                TextOverflow.ellipsis,
                                          ),
                                          subtitle: Text(
                                            _formatDate(doc['upload_date']),
                                            style: TextStyle(
                                                fontSize: 11,
                                                color:
                                                    Colors.grey.shade400),
                                          ),
                                          trailing: Container(
                                            padding:
                                                const EdgeInsets.symmetric(
                                                    horizontal: 8,
                                                    vertical: 4),
                                            decoration: BoxDecoration(
                                              color: statusColor
                                                  .withValues(alpha: 0.1),
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                            ),
                                            child: Text(
                                              _statusLabel(status),
                                              style: TextStyle(
                                                fontSize: 9,
                                                fontWeight:
                                                    FontWeight.bold,
                                                color: statusColor,
                                              ),
                                            ),
                                          ),
                                        );
                                      },
                                    ),
                                  ),
                            const SizedBox(height: 24),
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

  Widget _topStatCard(
      String title, int value, IconData icon, Color color) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.2)),
        boxShadow: [
          BoxShadow(
            color: color.withValues(alpha: 0.08),
            blurRadius: 8,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, color: color, size: 18),
          ),
          const SizedBox(height: 10),
          Text(
            (value * _anim.value).round().toString(),
            style: TextStyle(
              fontSize: 26,
              fontWeight: FontWeight.bold,
              color: color,
            ),
          ),
          Text(
            title,
            style: TextStyle(
              fontSize: 10,
              color: Colors.grey.shade500,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }

  Widget _statusBarItem(String label, int value, int total,
      Color color, IconData icon) {
    final percent = total == 0 ? 0.0 : value / total;
    return Column(
      children: [
        Row(
          children: [
            Icon(icon, color: color, size: 16),
            const SizedBox(width: 8),
            Text(label,
                style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: Colors.grey.shade700)),
            const Spacer(),
            Text(
              '$value',
              style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                  color: color),
            ),
            Text(
              total == 0
                  ? '  (0%)'
                  : '  (${(percent * 100).round()}%)',
              style: TextStyle(
                  fontSize: 11, color: Colors.grey.shade400),
            ),
          ],
        ),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: LinearProgressIndicator(
            value: percent * _anim.value,
            backgroundColor: color.withValues(alpha: 0.1),
            valueColor: AlwaysStoppedAnimation<Color>(color),
            minHeight: 10,
          ),
        ),
      ],
    );
  }

  Widget _categoryBarItem(
      String label, int value, int total, Color color) {
    final percent = total == 0 ? 0.0 : value / total;
    return Row(
      children: [
        Container(
          width: 10, height: 10,
          decoration: BoxDecoration(
              color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 8),
        SizedBox(
          width: 100,
          child: Text(
            label,
            style: const TextStyle(
                fontSize: 12, fontWeight: FontWeight.w500),
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: percent * _anim.value,
              backgroundColor: color.withValues(alpha: 0.1),
              valueColor: AlwaysStoppedAnimation<Color>(color),
              minHeight: 8,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Text(
          '$value',
          style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: color),
        ),
      ],
    );
  }

  Widget _donutChart() {
    if (categoryStats.isEmpty) return const SizedBox();
    return Column(
      children: [
        const Text(
          'Office Distribution',
          style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: Colors.grey),
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: 120,
          child: CustomPaint(
            painter: _DonutChartPainter(
              data: categoryStats,
              colors: categoryStats.keys
                  .map((k) => _getCategoryColor(k))
                  .toList(),
              progress: _anim.value,
            ),
            child: Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    totalDocuments.toString(),
                    style: const TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF003087)),
                  ),
                  const Text('Total',
                      style: TextStyle(
                          fontSize: 10, color: Colors.grey)),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        // Legend
        Wrap(
          spacing: 12,
          runSpacing: 6,
          alignment: WrapAlignment.center,
          children: categoryStats.entries.map((e) {
            final color = _getCategoryColor(e.key);
            return Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 10, height: 10,
                  decoration: BoxDecoration(
                      color: color, shape: BoxShape.circle),
                ),
                const SizedBox(width: 4),
                Text('${OfficeClusters.displayName(e.key)} (${e.value})',
                    style: const TextStyle(fontSize: 10)),
              ],
            );
          }).toList(),
        ),
      ],
    );
  }

  Widget _sectionTitle(String title) {
    return Row(
      children: [
        Container(
          width: 4, height: 18,
          decoration: BoxDecoration(
            color: const Color(0xFFFFD700),
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(width: 8),
        Text(title,
            style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.bold,
                color: Color(0xFF003087))),
      ],
    );
  }
}

// Donut chart painter
class _DonutChartPainter extends CustomPainter {
  final Map<String, int> data;
  final List<Color> colors;
  final double progress;

  _DonutChartPainter({
    required this.data,
    required this.colors,
    required this.progress,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final total = data.values.fold(0, (a, b) => a + b);
    if (total == 0) return;

    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.height / 2 - 8;
    const strokeWidth = 20.0;

    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;

    double startAngle = -3.14159 / 2;
    int i = 0;
    for (final entry in data.entries) {
      final sweepAngle =
          (entry.value / total) * 2 * 3.14159 * progress;
      paint.color = colors[i % colors.length];
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        startAngle,
        sweepAngle - 0.05,
        false,
        paint,
      );
      startAngle += sweepAngle;
      i++;
    }
  }

  @override
  bool shouldRepaint(_DonutChartPainter old) =>
      old.progress != progress;
}
