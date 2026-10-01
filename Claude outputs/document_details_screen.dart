import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import 'qr_screen.dart';

class DocumentDetailsScreen extends StatefulWidget {
  final Map doc;
  final String categoryName;
  final Color categoryColor;

  const DocumentDetailsScreen({
    super.key,
    required this.doc,
    required this.categoryName,
    required this.categoryColor,
  });

  @override
  State<DocumentDetailsScreen> createState() =>
      _DocumentDetailsScreenState();
}

class _DocumentDetailsScreenState extends State<DocumentDetailsScreen> {
  String? uploaderName;
  bool isLoading = true;

  @override
  void initState() {
    super.initState();
    _loadUploaderName();
  }

  Future<void> _loadUploaderName() async {
    try {
      final uploadedBy = widget.doc['uploaded_by'];
      if (uploadedBy != null) {
        final response = await Supabase.instance.client
            .from('users')
            .select('name')
            .eq('id', uploadedBy)
            .single();
        setState(() {
          uploaderName = response['name'];
          isLoading = false;
        });
      } else {
        setState(() => isLoading = false);
      }
    } catch (e) {
      setState(() => isLoading = false);
    }
  }



  Future<void> _updateStatus(String newStatus) async {
    try {
      await Supabase.instance.client
          .from('documents')
          .update({'status': newStatus})
          .eq('id', widget.doc['id']);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(newStatus == 'archived'
                ? 'Document archived!'
                : 'Status updated!'),
            backgroundColor: Colors.green,
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10)),
          ),
        );
        Navigator.pop(context, true);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error: $e'),
            backgroundColor: Colors.red,
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10)),
          ),
        );
      }
    }
  }

  Future<void> openFile(String url) async {
    try {
      final uri = Uri.parse(url);
      if (await canLaunchUrl(uri)) {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
      } else {
        await launchUrl(uri, mode: LaunchMode.platformDefault);
      }
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not open file: $e'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  // Documents only ever have status 'pending' or 'archived' (no
  // approve/reject workflow), so show 'pending' to the user as
  // "Uploaded" instead of the raw, approval-sounding DB value.
  String _statusLabel(String status) =>
      status == 'archived' ? 'ARCHIVED' : 'UPLOADED';

  String _formatFileSize(dynamic size) {
    if (size == null) return 'Unknown';
    final bytes = size is int ? size : int.tryParse(size.toString()) ?? 0;
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final doc = widget.doc;
    final fileName = doc['file_name'] ?? 'Unknown';
    final status = doc['status'] ?? 'pending';
    final fileType = doc['file_type'] ?? 'unknown';
    final fileSize = _formatFileSize(doc['file_size']);
    final uploadDate = doc['upload_date'] != null
        ? doc['upload_date'].toString().substring(0, 10)
        : 'Unknown';
    final retentionDate = doc['retention_date'] ?? 'Not set';

    final statusColor = status == 'archived' ? Colors.grey : const Color(0xFF1B7A3E);

    return Scaffold(
      backgroundColor: const Color(0xFFF5F6FA),
      body: Column(
        children: [
          // BISU Header
          Container(
            width: double.infinity,
            decoration:
            BoxDecoration(color: widget.categoryColor),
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
                            width: 36, height: 36, fit: BoxFit.cover,
                          ),
                        ),
                        const SizedBox(width: 10),
                        const Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('BISU Balilihan Campus',
                                style: TextStyle(
                                    fontSize: 11,
                                    color: Color(0xFFFFD700),
                                    fontWeight: FontWeight.w700)),
                            Text('Document Details',
                                style: TextStyle(
                                    fontSize: 14,
                                    color: Colors.white,
                                    fontWeight: FontWeight.bold)),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),

          // Content
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // File header card
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(20),
                    decoration: BoxDecoration(
                      color: widget.categoryColor,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Column(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.2),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            _getFileIcon(fileName),
                            color: Colors.white,
                            size: 36,
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          fileName,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                          textAlign: TextAlign.center,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 4),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.2),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text(
                            _statusLabel(status),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),

                  // Details card
                  Container(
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
                        _detailRow(
                            Icons.folder, 'Category',
                            widget.categoryName,
                            widget.categoryColor),
                        _divider(),
                        _detailRow(
                            Icons.insert_drive_file, 'File Type',
                            fileType.toUpperCase(),
                            const Color(0xFF003087)),
                        _divider(),
                        _detailRow(
                            Icons.data_usage, 'File Size',
                            fileSize,
                            const Color(0xFF003087)),
                        _divider(),
                        _detailRow(
                            Icons.calendar_today, 'Upload Date',
                            uploadDate,
                            const Color(0xFF1B7A3E)),
                        _divider(),
                        _detailRow(
                            Icons.event_busy, 'Retention Date',
                            retentionDate.toString(),
                            const Color(0xFFC62828)),
                        _divider(),
                        _detailRow(
                            Icons.person, 'Uploaded By',
                            isLoading
                                ? 'Loading...'
                                : uploaderName ?? 'Unknown',
                            const Color(0xFF6A1B9A)),
                        _divider(),
                        _detailRow(
                            Icons.info_outline, 'Status',
                            _statusLabel(status),
                            statusColor),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),

                  // Action buttons
                  const Text(
                    'Actions',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                      color: Color(0xFF003087),
                    ),
                  ),
                  const SizedBox(height: 12),

                  // Open file button
                  _actionButton(
                    Icons.open_in_new,
                    'Open Document',
                    'View the file in browser or viewer',
                    const Color(0xFF003087),
                        () {
                      final url = doc['file_url'];
                      if (url != null) openFile(url);
                    },
                  ),
                  const SizedBox(height: 10),

                  // Archive button
                  if (status != 'archived')
                    Column(
                      children: [
                        _actionButton(
                          Icons.archive,
                          'Archive Document',
                          'Move to archive storage',
                          const Color(0xFF546E7A),
                              () => _updateStatus('archived'),
                        ),
                        const SizedBox(height: 10),
                      ],
                    ),

                  // QR Code button
                  _actionButton(
                    Icons.qr_code,
                    'Generate QR Code',
                    'Create a QR code for this document',
                    const Color(0xFF6A1B9A),
                        () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => QRScreen(
                            documentId: doc['id'],
                            documentName: fileName,
                            fileUrl: doc['file_url'] ?? '',
                          ),
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: 24),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _detailRow(
      IconData icon, String label, String value, Color color) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(icon, color: color, size: 18),
          ),
          const SizedBox(width: 12),
          // Expanded so a long value (a full office name like "College
          // of Computing and Information Sciences") wraps onto a second
          // line within this row instead of overflowing past the
          // screen's edge — there's no sibling after this Column, but
          // the Row still has no width constraint on its own without it.
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 11,
                    color: Colors.grey.shade500,
                  ),
                ),
                Text(
                  value,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF1A1A1A),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _divider() {
    return Divider(
      height: 1,
      color: Colors.grey.shade100,
      indent: 16,
      endIndent: 16,
    );
  }

  Widget _actionButton(IconData icon, String title, String subtitle,
      Color color, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withValues(alpha: 0.3)),
          boxShadow: [
            BoxShadow(
              color: Colors.grey.withValues(alpha: 0.06),
              blurRadius: 8,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(icon, color: color, size: 22),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                      color: color,
                    ),
                  ),
                  Text(
                    subtitle,
                    style: TextStyle(
                      fontSize: 11,
                      color: Colors.grey.shade500,
                    ),
                  ),
                ],
              ),
            ),
            Icon(Icons.arrow_forward_ios,
                size: 14, color: color.withValues(alpha: 0.5)),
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
      case 'txt': return Icons.text_snippet;
      default: return Icons.insert_drive_file;
    }
  }
}