import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import 'qr_screen.dart';
import 'activity_logger.dart';

class StaffDocumentsScreen extends StatefulWidget {
  final VoidCallback? onBack;

  // True when this is the currently-selected bottom nav tab. main_screen
  // keeps every tab mounted at once (IndexedStack), so switching tabs
  // never re-runs initState — meaning a document scanned/uploaded on
  // the Scanner or Upload tab would never appear here until the app
  // was force-closed and reopened. didUpdateWidget below re-fetches
  // the moment this flips from false to true (i.e. the user just
  // switched onto this tab). Defaults to true so this still behaves
  // normally if ever pushed as its own screen instead of used as a tab.
  final bool isActive;

  const StaffDocumentsScreen({super.key, this.onBack, this.isActive = true});

  @override
  State<StaffDocumentsScreen> createState() => _StaffDocumentsScreenState();
}

class _StaffDocumentsScreenState extends State<StaffDocumentsScreen> {
  List<dynamic> documents = [];
  bool isLoading = true;
  final TextEditingController searchController = TextEditingController();
  String searchQuery = '';
  String selectedStatus = 'All';

  @override
  void initState() {
    super.initState();
    fetchMyDocuments();
  }

  @override
  void didUpdateWidget(covariant StaffDocumentsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Just switched onto this tab — refetch so a document scanned or
    // uploaded elsewhere in the app shows up right away instead of
    // needing a force-close/reopen (see the isActive doc comment above).
    if (widget.isActive && !oldWidget.isActive) {
      fetchMyDocuments();
    }
  }

  Future<void> fetchMyDocuments() async {
    try {
      final userId = Supabase.instance.client.auth.currentUser!.id;
      final response = await Supabase.instance.client
          .from('documents')
          .select()
          .eq('uploaded_by', userId)
          .order('created_at', ascending: false);

      setState(() {
        documents = response;
        isLoading = false;
      });
    } catch (e) {
      setState(() => isLoading = false);
    }
  }

  Future<void> openFile(String url) async {
    try {
      final uri = Uri.parse(url);
      await launchUrl(
        uri,
        mode: LaunchMode.externalNonBrowserApplication,
      );
    } catch (e) {
      // Fallback to browser
      try {
        final uri = Uri.parse(url);
        await launchUrl(
          uri,
          mode: LaunchMode.externalApplication,
        );
      } catch (e2) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Could not open file: $e2'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  void _showSnack(String msg, Color color) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: color,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    ));
  }

  Future<void> _copyLink(String? url) async {
    if (url == null || url.isEmpty) {
      _showSnack('No link available for this document', Colors.red);
      return;
    }
    await Clipboard.setData(ClipboardData(text: url));
    _showSnack('Link copied to clipboard', Colors.green);
  }

  Future<void> _renameDocument(dynamic doc) async {
    final fullName = (doc['file_name'] ?? '').toString();
    final hasExt = fullName.contains('.');
    final ext = hasExt ? '.${fullName.split('.').last}' : '';
    final baseName =
        hasExt ? fullName.substring(0, fullName.length - ext.length) : fullName;
    final controller = TextEditingController(text: baseName);

    final newBaseName = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Rename Document'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(
            border: const OutlineInputBorder(),
            suffixText: ext,
            hintText: 'Document name',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () =>
                Navigator.pop(dialogContext, controller.text.trim()),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF003087),
              foregroundColor: Colors.white,
              shape:
                  RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
            child: const Text('Save'),
          ),
        ],
      ),
    );

    if (newBaseName == null || newBaseName.isEmpty) return;

    try {
      await Supabase.instance.client
          .from('documents')
          .update({'file_name': '$newBaseName$ext'}).eq('id', doc['id']);
      await ActivityLogger.log('Renamed document',
          documentId: doc['id']?.toString());
      fetchMyDocuments();
      _showSnack('Document renamed!', Colors.green);
    } catch (e) {
      _showSnack('Error: $e', Colors.red);
    }
  }

  void _confirmDelete(String id, String fileName) {
    showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.warning_rounded, color: Colors.red, size: 20),
            SizedBox(width: 8),
            Text('Delete Document'),
          ],
        ),
        content: Text(
            'Are you sure you want to delete\n"$fileName"?\nThis cannot be undone.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(dialogContext);
              _deleteDocument(id);
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
              shape:
                  RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
  }

  Future<void> _deleteDocument(String id) async {
    try {
      // Log before deleting: activity_logs.document_id is a foreign key to
      // documents.id, so logging after the row is gone fails silently.
      await ActivityLogger.log('Deleted document', documentId: id);
      await Supabase.instance.client.from('documents').delete().eq('id', id);
      fetchMyDocuments();
      _showSnack('Document deleted!', Colors.green);
    } catch (e) {
      _showSnack('Error: $e', Colors.red);
    }
  }

  Color _getStatusColor(String? status) {
    switch (status) {
      case 'pending': return const Color(0xFF1B7A3E);
      case 'archived': return const Color(0xFF546E7A);
      default: return const Color(0xFFF57C00);
    }
  }

  // Documents only ever have status 'pending' or 'archived' (no
  // approve/reject workflow), so show 'pending' to the user as
  // "Uploaded" instead of the raw, approval-sounding DB value.
  String _statusLabel(String? status) =>
      status == 'archived' ? 'ARCHIVED' : 'UPLOADED';

  String _formatDate(String? dateStr) {
    if (dateStr == null) return 'Unknown';
    try {
      final date = DateTime.parse(dateStr);
      final months = [
        'Jan','Feb','Mar','Apr','May','Jun',
        'Jul','Aug','Sep','Oct','Nov','Dec'
      ];
      return '${months[date.month - 1]} ${date.day}, ${date.year}';
    } catch (_) {
      return dateStr.length >= 10 ? dateStr.substring(0, 10) : dateStr;
    }
  }

  void _showDetailsSheet(dynamic doc) {
    final fileName = doc['file_name'] ?? 'Document';
    final status = doc['status'] ?? 'pending';
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (context) => Container(
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.only(
            topLeft: Radius.circular(24),
            topRight: Radius.circular(24),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              margin: const EdgeInsets.only(top: 12),
              width: 40, height: 4,
              decoration: BoxDecoration(
                color: Colors.grey.shade300,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: 16),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: _getFileColor(fileName).withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(_getFileIcon(fileName),
                        color: _getFileColor(fileName), size: 24),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      fileName,
                      style: const TextStyle(
                          fontWeight: FontWeight.bold, fontSize: 14),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
            const Divider(height: 24),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _detailRow('Status', _statusLabel(status),
                      valueColor: _getStatusColor(status)),
                  const SizedBox(height: 12),
                  if ((doc['document_code'] ?? '').toString().isNotEmpty) ...[
                    _detailRow('Control No.', doc['document_code'],
                        valueColor: const Color(0xFF003087)),
                    const SizedBox(height: 12),
                  ],
                  _detailRow('Uploaded on',
                      _formatDate(doc['upload_date'] ?? doc['created_at'])),
                  if (doc['retention_date'] != null) ...[
                    const SizedBox(height: 12),
                    _detailRow('Retention until',
                        _formatDate(doc['retention_date'])),
                  ],
                  if ((doc['current_destination'] ?? '')
                      .toString()
                      .isNotEmpty) ...[
                    const SizedBox(height: 12),
                    _detailRow('Sent to', doc['current_destination'],
                        valueColor: const Color(0xFF1565C0)),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 20),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _sheetAction(Icons.open_in_new_rounded, 'Open File',
                      const Color(0xFF003087), () {
                    Navigator.pop(context);
                    final url = doc['file_url'];
                    if (url != null) openFile(url);
                  }),
                  const SizedBox(height: 10),
                  _sheetAction(Icons.qr_code_rounded, 'Generate QR Code',
                      const Color(0xFF6A1B9A), () {
                    Navigator.pop(context);
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => QRScreen(
                          documentId: doc['id'].toString(),
                          documentName: fileName,
                          fileUrl: doc['file_url'] ?? '',
                        ),
                      ),
                    );
                  }),
                  const SizedBox(height: 10),
                  _sheetAction(Icons.link_rounded, 'Copy Link',
                      const Color(0xFF00838F), () {
                    Navigator.pop(context);
                    _copyLink(doc['file_url']);
                  }),
                  const SizedBox(height: 10),
                  _sheetAction(Icons.drive_file_rename_outline_rounded,
                      'Rename Document', const Color(0xFF003087), () {
                    Navigator.pop(context);
                    _renameDocument(doc);
                  }),
                  const SizedBox(height: 10),
                  _sheetAction(Icons.delete_rounded, 'Delete', Colors.red, () {
                    Navigator.pop(context);
                    _confirmDelete(doc['id'].toString(), fileName);
                  }),
                ],
              ),
            ),
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }

  Widget _detailRow(String label, String value, {Color? valueColor}) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 110,
          child: Text(
            label,
            style: TextStyle(
                fontSize: 12,
                color: Colors.grey.shade500,
                fontWeight: FontWeight.w500),
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: valueColor ?? const Color(0xFF1A1A1A)),
          ),
        ),
      ],
    );
  }

  Widget _sheetAction(
      IconData icon, String label, Color color, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 14),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            Icon(icon, color: color, size: 20),
            const SizedBox(width: 10),
            Text(label,
                style: TextStyle(
                    color: color, fontWeight: FontWeight.w600, fontSize: 14)),
          ],
        ),
      ),
    );
  }

  IconData _getFileIcon(String? fileName) {
    if (fileName == null) return Icons.insert_drive_file;
    final ext = fileName.split('.').last.toLowerCase();
    switch (ext) {
      case 'pdf': return Icons.picture_as_pdf;
      case 'doc':
      case 'docx': return Icons.description;
      case 'xls':
      case 'xlsx':
      case 'csv': return Icons.table_chart;
      case 'jpg':
      case 'jpeg':
      case 'png': return Icons.image;
      default: return Icons.insert_drive_file;
    }
  }

  Color _getFileColor(String? fileName) {
    if (fileName == null) return Colors.grey;
    final ext = fileName.split('.').last.toLowerCase();
    switch (ext) {
      case 'pdf': return Colors.red;
      case 'doc':
      case 'docx': return const Color(0xFF003087);
      case 'xls':
      case 'xlsx':
      case 'csv': return const Color(0xFF0F9D58);
      case 'jpg':
      case 'jpeg':
      case 'png': return const Color(0xFF1B7A3E);
      default: return Colors.grey;
    }
  }

  @override
  Widget build(BuildContext context) {
    final filteredDocs = documents.where((doc) {
      final name = doc['file_name']?.toLowerCase() ?? '';
      final matchesSearch = name.contains(searchQuery.toLowerCase());
      final matchesStatus = selectedStatus == 'All' ||
          doc['status'] == selectedStatus.toLowerCase();
      return matchesSearch && matchesStatus;
    }).toList();

    return Scaffold(
      backgroundColor: const Color(0xFFF5F6FA),
      body: Column(
        children: [
          // BISU Header
          Container(
            width: double.infinity,
            decoration: const BoxDecoration(color: Color(0xFF003087)),
            child: Stack(
              children: [
                Positioned.fill(
                  child: Opacity(
                    opacity: 0.15,
                    child: Image.asset(
                      'assets/images/bisubal.jpg',
                      fit: BoxFit.cover,
                    ),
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
                        // route (e.g. from the Admin hub's "My
                        // Documents"), otherwise falls back to onBack
                        // (jumps to the Home tab) when showing as the
                        // Staff bottom-nav tab.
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
                        ClipOval(
                          child: Image.asset(
                            'assets/images/bisu_logo.webp',
                            width: 36, height: 36, fit: BoxFit.cover,
                          ),
                        ),
                        const SizedBox(width: 10),
                        const Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'BISU Balilihan Campus',
                              style: TextStyle(
                                fontSize: 11,
                                color: Color(0xFFFFD700),
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            Text(
                              'My Documents',
                              style: TextStyle(
                                fontSize: 14,
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                        const Spacer(),
                        IconButton(
                          icon: const Icon(Icons.refresh, color: Colors.white70),
                          onPressed: fetchMyDocuments,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),

          // Search and filter
          Container(
            color: Colors.white,
            padding: const EdgeInsets.all(12),
            child: Column(
              children: [
                TextField(
                  controller: searchController,
                  decoration: InputDecoration(
                    hintText: 'Search my documents...',
                    hintStyle: TextStyle(
                      color: Colors.grey.shade400,
                      fontSize: 13,
                    ),
                    prefixIcon: const Icon(
                      Icons.search,
                      color: Color(0xFF003087),
                      size: 20,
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
                        color: Color(0xFF003087),
                        width: 2,
                      ),
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                  ),
                  onChanged: (value) => setState(() => searchQuery = value),
                ),
                const SizedBox(height: 10),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: ['All', 'Pending', 'Archived']
                        .map((status) {
                      final isSelected = selectedStatus == status;
                      return Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: GestureDetector(
                          onTap: () =>
                              setState(() => selectedStatus = status),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: isSelected
                                  ? const Color(0xFF003087)
                                  : Colors.grey.shade100,
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(
                                color: isSelected
                                    ? const Color(0xFF003087)
                                    : Colors.grey.shade300,
                              ),
                            ),
                            child: Text(
                              status == 'Pending' ? 'Uploaded' : status,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: isSelected
                                    ? Colors.white
                                    : Colors.grey.shade600,
                              ),
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ),
              ],
            ),
          ),

          // Count
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(
              children: [
                Text(
                  '${filteredDocs.length} document(s)',
                  style: TextStyle(
                    fontSize: 12,
                    color: Colors.grey.shade500,
                  ),
                ),
              ],
            ),
          ),

          // Documents list — wrapped in RefreshIndicator (pull down to
          // refresh) as a manual fallback alongside the automatic
          // refetch-on-tab-select above, in case a document was just
          // uploaded from another device/session.
          Expanded(
            child: isLoading
                ? const Center(child: CircularProgressIndicator())
                : RefreshIndicator(
              onRefresh: fetchMyDocuments,
              child: filteredDocs.isEmpty
                ? ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              children: [
                SizedBox(
                  height: MediaQuery.of(context).size.height * 0.55,
                  child: Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.folder_open,
                    size: 64,
                    color: Colors.grey.shade300,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'No documents found',
                    style: TextStyle(
                      color: Colors.grey.shade400,
                      fontSize: 16,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Upload a document to get started',
                    style: TextStyle(
                      color: Colors.grey.shade400,
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
            ),
                ),
              ],
            )
                : ListView.builder(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: filteredDocs.length,
              itemBuilder: (context, index) {
                final doc = filteredDocs[index];
                final status = doc['status'] ?? 'pending';
                final fileName = doc['file_name'] ?? 'Unknown';

                return Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.grey.withValues(alpha: 0.08),
                        blurRadius: 8,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: ListTile(
                    onTap: () {
                      final url = doc['file_url'];
                      if (url != null && url.toString().isNotEmpty) {
                        openFile(url);
                      } else {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('No file attached to this document'),
                            backgroundColor: Colors.red,
                          ),
                        );
                      }
                    },
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 8,
                    ),
                    leading: Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: _getFileColor(fileName)
                            .withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(
                        _getFileIcon(fileName),
                        color: _getFileColor(fileName),
                        size: 24,
                      ),
                    ),
                    title: Text(
                      fileName,
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 13,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Row(
                      children: [
                        Container(
                          margin: const EdgeInsets.only(top: 4),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: _getStatusColor(status)
                                .withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            _statusLabel(status),
                            style: TextStyle(
                              color: _getStatusColor(status),
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        if ((doc['document_code'] ?? '').toString().isNotEmpty) ...[
                          const SizedBox(width: 6),
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Text(
                              doc['document_code'],
                              style: const TextStyle(
                                fontSize: 9.5,
                                color: Color(0xFF003087),
                                fontWeight: FontWeight.bold,
                                fontFamily: 'monospace',
                              ),
                            ),
                          ),
                        ],
                        if ((doc['current_destination'] ?? '')
                            .toString()
                            .isNotEmpty) ...[
                          const SizedBox(width: 6),
                          Expanded(
                            child: Container(
                              margin: const EdgeInsets.only(top: 4),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xFF1565C0)
                                    .withValues(alpha: 0.1),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(Icons.send_rounded,
                                      size: 10, color: Color(0xFF1565C0)),
                                  const SizedBox(width: 3),
                                  Flexible(
                                    child: Text(
                                      doc['current_destination'],
                                      style: const TextStyle(
                                        color: Color(0xFF1565C0),
                                        fontSize: 9.5,
                                        fontWeight: FontWeight.bold,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    trailing: IconButton(
                      icon: Icon(
                        Icons.more_vert_rounded,
                        color: Colors.grey.shade500,
                        size: 20,
                      ),
                      onPressed: () => _showDetailsSheet(doc),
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