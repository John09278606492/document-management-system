import 'dart:io';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'activity_logger.dart';

/// Lets the Super Admin (Document Control Officer) upload BISU's actual
/// official letterhead as an image. Whichever one is marked active gets
/// used as the header banner on every scanned document PDF going
/// forward (see scanner_screen.dart's _generatePDF), replacing the
/// app's generic navy header — so exported documents look like BISU's
/// real official paperwork.
///
/// Uploading a new one (e.g. the letterhead design changes next school
/// year) just replaces which one is active; nothing about the app
/// itself needs to change. Past letterheads are kept, not deleted, so
/// you can always switch back to an older one.
///
/// Deliberately named LetterheadScreen, not "DocumentTemplateScreen" —
/// this has nothing to do with the classification templates defined in
/// manage_templates_screen.dart / uploaded via upload_screen.dart's
/// isTemplateMode (which describe document TYPES for auto-matching).
/// This screen only controls a cosmetic image on generated PDFs. Two
/// different features sharing the word "template" was exactly the kind
/// of collision worth renaming away from. The underlying Supabase table
/// is still `document_templates` (see document_template_migration.sql)
/// — only the app-facing name changed, to avoid a DB migration.
class LetterheadScreen extends StatefulWidget {
  const LetterheadScreen({super.key});

  @override
  State<LetterheadScreen> createState() => _LetterheadScreenState();
}

class _LetterheadScreenState extends State<LetterheadScreen> {
  final supabase = Supabase.instance.client;
  List<Map<String, dynamic>> letterheads = [];
  bool isLoading = true;
  bool isUploading = false;

  @override
  void initState() {
    super.initState();
    _loadLetterheads();
  }

  Future<void> _loadLetterheads() async {
    try {
      final response = await supabase
          .from('document_templates')
          .select('*, users(name)')
          .order('created_at', ascending: false);
      setState(() {
        letterheads = List<Map<String, dynamic>>.from(response);
        isLoading = false;
      });
    } catch (e) {
      setState(() => isLoading = false);
      if (mounted) {
        _showSnack(
          'Could not load letterheads — have you run document_template_migration.sql in Supabase yet?',
          Colors.red,
        );
      }
    }
  }

  Map<String, dynamic>? get _activeLetterhead {
    for (final t in letterheads) {
      if (t['is_active'] == true) return t;
    }
    return null;
  }

  Future<void> _uploadLetterhead() async {
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 16, 16, 4),
              child: Text('Upload Letterhead Template',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
            ),
            ListTile(
              leading: const Icon(Icons.camera_alt_rounded,
                  color: Color(0xFF003087)),
              title: const Text('Camera'),
              onTap: () => Navigator.pop(context, ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined,
                  color: Color(0xFF003087)),
              title: const Text('Gallery / Files'),
              onTap: () => Navigator.pop(context, ImageSource.gallery),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (source == null) return;

    try {
      final picker = ImagePicker();
      final XFile? image = await picker.pickImage(source: source, imageQuality: 95);
      if (image == null) return;

      setState(() => isUploading = true);

      final userId = supabase.auth.currentUser!.id;
      final bytes = await File(image.path).readAsBytes();
      final ext = image.path.split('.').last;
      final fileName =
          'letterheads/${DateTime.now().millisecondsSinceEpoch}.$ext';

      await supabase.storage.from('documents').uploadBinary(
            fileName,
            bytes,
            fileOptions: const FileOptions(contentType: 'image/*'),
          );
      final publicUrl = supabase.storage.from('documents').getPublicUrl(fileName);

      // Only one letterhead is ever active at a time — deactivate the
      // rest, then insert this one as the new active letterhead.
      await supabase
          .from('document_templates')
          .update({'is_active': false}).eq('is_active', true);

      await supabase.from('document_templates').insert({
        'image_url': publicUrl,
        'is_active': true,
        'uploaded_by': userId,
      });

      await ActivityLogger.log('Uploaded new letterhead');

      setState(() => isUploading = false);
      _loadLetterheads();
      _showSnack('Letterhead template is now active!', Colors.green);
    } catch (e) {
      setState(() => isUploading = false);
      _showSnack('Error uploading letterhead: $e', Colors.red);
    }
  }

  Future<void> _setActive(String id) async {
    try {
      await supabase
          .from('document_templates')
          .update({'is_active': false}).eq('is_active', true);
      await supabase
          .from('document_templates')
          .update({'is_active': true}).eq('id', id);
      await ActivityLogger.log('Switched active letterhead');
      _loadLetterheads();
      _showSnack('Active letterhead updated!', Colors.green);
    } catch (e) {
      _showSnack('Error: $e', Colors.red);
    }
  }

  void _showSnack(String msg, Color color) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: color,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    ));
  }

  String _formatDate(String? dateStr) {
    if (dateStr == null) return '';
    try {
      final date = DateTime.parse(dateStr);
      final months = [
        'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
        'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
      ];
      return '${months[date.month - 1]} ${date.day}, ${date.year}';
    } catch (_) {
      return dateStr;
    }
  }

  @override
  Widget build(BuildContext context) {
    final active = _activeLetterhead;
    final history = letterheads.where((t) => t['is_active'] != true).toList();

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
                    child: Image.asset('assets/images/bisubal.jpg', fit: BoxFit.cover),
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
                        ClipOval(
                          child: Image.asset('assets/images/bisu_logo.webp',
                              width: 32, height: 32, fit: BoxFit.cover),
                        ),
                        const SizedBox(width: 10),
                        const Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('BISU Balilihan Campus',
                                style: TextStyle(
                                    fontSize: 10,
                                    color: Color(0xFFFFD700),
                                    fontWeight: FontWeight.w700)),
                            Text('Letterhead',
                                style: TextStyle(
                                    fontSize: 15,
                                    color: Colors.white,
                                    fontWeight: FontWeight.bold)),
                          ],
                        ),
                        const Spacer(),
                        IconButton(
                          icon: const Icon(Icons.refresh_rounded, color: Colors.white70),
                          onPressed: () {
                            setState(() => isLoading = true);
                            _loadLetterheads();
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),

          Expanded(
            child: isLoading
                ? const Center(child: CircularProgressIndicator())
                : SingleChildScrollView(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: const Color(0xFF003087).withValues(alpha: 0.05),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                                color: const Color(0xFF003087).withValues(alpha: 0.15)),
                          ),
                          child: const Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(Icons.info_outline_rounded,
                                  color: Color(0xFF003087), size: 16),
                              SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'The active letterhead is used as the header banner on every scanned document PDF. Upload BISU\'s official letterhead image — replacing it later (e.g. next school year) takes effect immediately, no app update needed.',
                                  style: TextStyle(
                                      fontSize: 11.5,
                                      color: Color(0xFF003087),
                                      height: 1.4),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 20),

                        Row(
                          children: [
                            Container(
                              width: 22, height: 22,
                              alignment: Alignment.center,
                              decoration: const BoxDecoration(
                                  color: Color(0xFF1B7A3E), shape: BoxShape.circle),
                              child: const Icon(Icons.check_rounded,
                                  color: Colors.white, size: 14),
                            ),
                            const SizedBox(width: 8),
                            const Text('Active Letterhead',
                                style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                    color: Color(0xFF003087))),
                          ],
                        ),
                        const SizedBox(height: 10),

                        if (active == null)
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(20),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(color: Colors.grey.shade200),
                            ),
                            child: Column(
                              children: [
                                Icon(Icons.image_not_supported_outlined,
                                    size: 40, color: Colors.grey.shade300),
                                const SizedBox(height: 10),
                                Text('No letterhead uploaded yet',
                                    style: TextStyle(
                                        color: Colors.grey.shade500,
                                        fontWeight: FontWeight.w600)),
                                const SizedBox(height: 4),
                                Text(
                                  'Generated PDFs use the default BISU header until you upload one.',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                      fontSize: 11, color: Colors.grey.shade400),
                                ),
                              ],
                            ),
                          )
                        else
                          Container(
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                  color: const Color(0xFF1B7A3E).withValues(alpha: 0.3)),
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
                                ClipRRect(
                                  borderRadius: const BorderRadius.vertical(
                                      top: Radius.circular(14)),
                                  child: Image.network(
                                    active['image_url'],
                                    width: double.infinity,
                                    height: 140,
                                    fit: BoxFit.cover,
                                    errorBuilder: (context, error, stackTrace) =>
                                        Container(
                                      height: 140,
                                      color: Colors.grey.shade100,
                                      child: Icon(Icons.broken_image_outlined,
                                          color: Colors.grey.shade400),
                                    ),
                                  ),
                                ),
                                Padding(
                                  padding: const EdgeInsets.all(12),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          'Active since ${_formatDate(active['created_at'])}',
                                          style: const TextStyle(
                                              fontSize: 11.5,
                                              fontWeight: FontWeight.w600,
                                              color: Color(0xFF1B7A3E)),
                                        ),
                                      ),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 8, vertical: 3),
                                        decoration: BoxDecoration(
                                          color: const Color(0xFF1B7A3E)
                                              .withValues(alpha: 0.1),
                                          borderRadius: BorderRadius.circular(8),
                                        ),
                                        child: const Text('ACTIVE',
                                            style: TextStyle(
                                                fontSize: 9,
                                                fontWeight: FontWeight.bold,
                                                color: Color(0xFF1B7A3E))),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),

                        const SizedBox(height: 16),
                        SizedBox(
                          width: double.infinity,
                          child: ElevatedButton.icon(
                            onPressed: isUploading ? null : _uploadLetterhead,
                            icon: isUploading
                                ? const SizedBox(
                                    width: 16, height: 16,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2, color: Colors.white))
                                : const Icon(Icons.upload_rounded, size: 18),
                            label: Text(active == null
                                ? 'Upload Letterhead'
                                : 'Upload New Letterhead'),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFF003087),
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(vertical: 14),
                              shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12)),
                            ),
                          ),
                        ),

                        if (history.isNotEmpty) ...[
                          const SizedBox(height: 28),
                          Row(
                            children: [
                              Icon(Icons.history_rounded,
                                  size: 16, color: Colors.grey.shade500),
                              const SizedBox(width: 8),
                              Text('Previous Letterheads',
                                  style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                      color: Colors.grey.shade600)),
                            ],
                          ),
                          const SizedBox(height: 10),
                          ...history.map((t) => Container(
                                margin: const EdgeInsets.only(bottom: 10),
                                decoration: BoxDecoration(
                                  color: Colors.white,
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(color: Colors.grey.shade200),
                                ),
                                child: ListTile(
                                  leading: ClipRRect(
                                    borderRadius: BorderRadius.circular(8),
                                    child: Image.network(
                                      t['image_url'],
                                      width: 44, height: 44,
                                      fit: BoxFit.cover,
                                      errorBuilder: (context, error, stackTrace) =>
                                          Container(
                                        width: 44, height: 44,
                                        color: Colors.grey.shade100,
                                        child: Icon(Icons.broken_image_outlined,
                                            size: 18, color: Colors.grey.shade400),
                                      ),
                                    ),
                                  ),
                                  title: Text(_formatDate(t['created_at']),
                                      style: const TextStyle(
                                          fontSize: 12.5, fontWeight: FontWeight.w600)),
                                  subtitle: Text(
                                    'by ${(t['users'] is Map ? t['users']['name'] : null) ?? 'Unknown'}',
                                    style: TextStyle(
                                        fontSize: 10.5, color: Colors.grey.shade500),
                                  ),
                                  trailing: TextButton(
                                    onPressed: () => _setActive(t['id']),
                                    child: const Text('Set Active',
                                        style: TextStyle(
                                            fontSize: 11.5,
                                            color: Color(0xFF003087),
                                            fontWeight: FontWeight.w600)),
                                  ),
                                ),
                              )),
                        ],
                        const SizedBox(height: 20),
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}
