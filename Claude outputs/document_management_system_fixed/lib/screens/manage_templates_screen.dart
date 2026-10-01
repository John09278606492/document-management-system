import 'dart:io';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import 'scanner_screen.dart';
import 'department_logos.dart';
import 'classification_rules.dart';

/// The DCO's Templates screen — this is where "upload a template" and
/// "rule-based classification" actually meet now that the scanner has
/// been removed from her role.
///
/// A template is a document TYPE the DCO defines for one office (e.g.
/// "Enrollment Form" under Academic Affairs), with keywords that let
/// the system auto-detect that type once an office uploads or scans a
/// matching document — see ClassificationRules.suggestTemplateId. The
/// office itself no longer needs guessing (the uploader's own account
/// already belongs to one office), so this is the second, finer-grained
/// stage of classification: not "which office", but "which kind of
/// document within that office" — and that type can carry its own
/// retention period, which is what actually ties classification to
/// retention notification.
///
/// Optionally, the DCO can also attach the real blank template FILE
/// here, so offices have something to literally download and fill out
/// — but that's a convenience, not what drives classification.
class ManageTemplatesScreen extends StatefulWidget {
  // Called when the back arrow is tapped while showing as the Super
  // Admin's "Types" bottom-nav tab (nothing to pop back to) — main_screen
  // wires this to jump back to the Home tab, same pattern used by the
  // other tab screens (UploadScreen, ScannerScreen, DcoOfficesScreen...).
  final VoidCallback? onBack;

  const ManageTemplatesScreen({super.key, this.onBack});

  @override
  State<ManageTemplatesScreen> createState() => _ManageTemplatesScreenState();
}

class _ManageTemplatesScreenState extends State<ManageTemplatesScreen> {
  final supabase = Supabase.instance.client;
  List<Map<String, dynamic>> _templates = [];
  List<Map<String, dynamic>> _categories = [];
  bool isLoading = true;
  String? _filterCategoryId; // null = show every office's templates

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => isLoading = true);
    try {
      final results = await Future.wait([
        supabase
            .from('templates')
            .select('*, categories(name)')
            .order('created_at'),
        supabase.from('categories').select().order('name'),
      ]);
      if (!mounted) return;
      setState(() {
        _templates = List<Map<String, dynamic>>.from(results[0]);
        _categories = List<Map<String, dynamic>>.from(results[1]);
        isLoading = false;
      });
    } catch (e) {
      if (mounted) setState(() => isLoading = false);
    }
  }

  // A few real example keywords for the given office, pulled straight
  // from the same fixed rule list that already drives automatic office
  // classification (classification_rules.dart) — so the DCO sees real,
  // relevant words instead of guessing what "good keywords" look like.
  // Returns '' if this office isn't one of the built-in rule labels
  // (e.g. a custom category the DCO added herself).
  String _exampleKeywordsFor(String? categoryId) {
    if (categoryId == null) return '';
    final match = _categories.firstWhere((c) => c['id'] == categoryId,
        orElse: () => const {});
    final officeName = match['name'] as String?;
    if (officeName == null) return '';
    final keywords = ClassificationRules.rules[officeName];
    if (keywords == null || keywords.isEmpty) return '';
    return keywords.take(6).join(', ');
  }

  // Shared "office look" form styling — mirrors the Add User / Set Office
  // dialogs in manage_users_screen.dart so every admin-facing form in the
  // app feels like the same product instead of a mix of plain default
  // dialogs and branded ones.
  Widget _fieldLabel(String label) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Text(label,
          style: const TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: Color(0xFF003087),
          )),
    );
  }

  Widget _inputField({
    required TextEditingController controller,
    required String hint,
    required IconData icon,
    TextInputType keyboardType = TextInputType.text,
    int maxLines = 1,
  }) {
    return TextField(
      controller: controller,
      keyboardType: keyboardType,
      maxLines: maxLines,
      decoration: InputDecoration(
        hintText: hint,
        hintStyle: TextStyle(color: Colors.grey.shade400, fontSize: 13),
        prefixIcon: Icon(icon, color: const Color(0xFF003087), size: 20),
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
          borderSide: const BorderSide(color: Color(0xFF003087), width: 2),
        ),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      ),
    );
  }

  Widget _officeDropdown({
    required String? value,
    required ValueChanged<String?> onChanged,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.grey.shade50,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.grey.shade300),
      ),
      child: DropdownButtonFormField<String>(
        initialValue: value,
        isExpanded: true,
        decoration: const InputDecoration(
          border: InputBorder.none,
          contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          prefixIcon:
              Icon(Icons.business_rounded, color: Color(0xFF003087), size: 20),
        ),
        items: _categories
            .map((c) => DropdownMenuItem(
                  value: c['id'] as String,
                  child: Row(
                    children: [
                      if (DepartmentLogos.avatar(c['name'], size: 18) !=
                          null) ...[
                        DepartmentLogos.avatar(c['name'], size: 18)!,
                        const SizedBox(width: 8),
                      ],
                      Expanded(
                        child: Text(c['name'] ?? 'Unnamed',
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                    ],
                  ),
                ))
            .toList(),
        onChanged: onChanged,
      ),
    );
  }

  // Compact labeled action used on each template card. A Wrap of these
  // (see build()) can never overflow horizontally — unlike a fixed Row
  // of icon buttons, it just moves the next action to a new line if the
  // card is narrow, and the label makes each action self-explanatory for
  // someone opening this screen for the first time.
  Widget _cardAction(
      IconData icon, String label, Color color, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 15, color: color),
            const SizedBox(width: 4),
            Text(label,
                style: TextStyle(
                    fontSize: 12, color: color, fontWeight: FontWeight.w600)),
          ],
        ),
      ),
    );
  }

  Color _colorFor(String? categoryName) {
    switch (categoryName) {
      case 'Administration and Finance':
        return const Color(0xFF003087);
      case 'Academic Affairs':
        return const Color(0xFFE65100);
      case 'Research, Innovation and Extension':
        return const Color(0xFF6A1B9A);
      case 'Student Affairs and Services':
        return const Color(0xFF00838F);
      case 'CCIS':
        return const Color(0xFF1565C0);
      case 'CTAS':
        return const Color(0xFF1B7A3E);
      case 'CCJ':
        return const Color(0xFF8B0000);
      default:
        return Colors.grey;
    }
  }

  // Two ways to add a document type: scan the actual blank form (the
  // scanner's OCR + rule-based classify() suggests the office and
  // matching keywords automatically — see scanner_screen.dart's
  // isTemplateMode) or type it in by hand for a quick/simple type that
  // doesn't need a reference file.
  Future<void> _showAddChoiceSheet() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 16, 16, 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text('Add Document Type',
                    style: TextStyle(
                        fontSize: 15, fontWeight: FontWeight.bold)),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.document_scanner_rounded,
                  color: Color(0xFF6A1B9A)),
              title: const Text('Scan a blank template'),
              subtitle: const Text(
                  'System suggests the office & keywords from what it reads'),
              onTap: () => Navigator.pop(context, 'scan'),
            ),
            ListTile(
              leading: const Icon(Icons.edit_note_rounded,
                  color: Color(0xFF003087)),
              title: const Text('Type it in manually'),
              subtitle: const Text('Quick entry, no reference file'),
              onTap: () => Navigator.pop(context, 'manual'),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );

    if (choice == 'scan') {
      await Navigator.push(
        context,
        MaterialPageRoute(
            builder: (_) => const ScannerScreen(isTemplateMode: true)),
      );
      _load();
    } else if (choice == 'manual') {
      _showAddTemplateDialog();
    }
  }

  // Rescan an EXISTING template to replace its reference file/name/
  // keywords — e.g. the office reprinted the form with small changes.
  // Passes the current template row to ScannerScreen so it can
  // snapshot the old state into template_versions before overwriting,
  // same as editing manually, just via a fresh scan instead of typing.
  Future<void> _rescanTemplate(Map<String, dynamic> tpl) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ScannerScreen(
          isTemplateMode: true,
          replaceTemplate: tpl,
        ),
      ),
    );
    _load();
  }

  Future<void> _showAddTemplateDialog() async {
    final nameController = TextEditingController();
    final keywordsController = TextEditingController();
    final retentionController = TextEditingController();
    final seriesController = TextEditingController();
    final formCodeController = TextEditingController();
    String? selectedCategoryId =
        _categories.isNotEmpty ? _categories.first['id'] as String? : null;
    PlatformFile? attachedFile;

    await showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: const Color(0xFF003087).withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(Icons.note_add_rounded,
                    color: Color(0xFF003087), size: 20),
              ),
              const SizedBox(width: 10),
              const Text('Add Document Type', style: TextStyle(fontSize: 16)),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _fieldLabel('Office'),
                _officeDropdown(
                  value: selectedCategoryId,
                  onChanged: (val) =>
                      setDialogState(() => selectedCategoryId = val),
                ),
                const SizedBox(height: 14),
                _fieldLabel('Document Type Name'),
                _inputField(
                  controller: nameController,
                  hint: 'e.g. Enrollment Form',
                  icon: Icons.description_outlined,
                ),
                const SizedBox(height: 12),
                _fieldLabel('Series (optional)'),
                _inputField(
                  controller: seriesController,
                  hint: 'e.g. A-01. INSTRUCTION — groups it under this section',
                  icon: Icons.folder_open_rounded,
                ),
                const SizedBox(height: 12),
                _fieldLabel('Form Code (optional)'),
                _inputField(
                  controller: formCodeController,
                  hint: 'e.g. F-AQA-INS-039',
                  icon: Icons.tag_rounded,
                ),
                const SizedBox(height: 12),
                _fieldLabel('Keywords (comma-separated)'),
                _inputField(
                  controller: keywordsController,
                  hint: 'enrollment, enrolment, class list',
                  icon: Icons.sell_outlined,
                  maxLines: 2,
                ),
                const Padding(
                  padding: EdgeInsets.only(top: 6, left: 2),
                  child: Text(
                    'A matching document is auto-detected as this type '
                    'when its text contains these words.',
                    style: TextStyle(fontSize: 11, color: Colors.grey),
                  ),
                ),
                if (_exampleKeywordsFor(selectedCategoryId).isNotEmpty)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    margin: const EdgeInsets.only(top: 10),
                    decoration: BoxDecoration(
                      color: const Color(0xFF00838F).withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                          color: const Color(0xFF00838F).withValues(alpha: 0.25)),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Icons.lightbulb_outline_rounded,
                            size: 16, color: Color(0xFF00838F)),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Words this office already uses: '
                            '${_exampleKeywordsFor(selectedCategoryId)}\n'
                            'Pick just the ones specific to THIS document '
                            'type, not the whole list.',
                            style: const TextStyle(
                                fontSize: 11,
                                color: Color(0xFF00838F),
                                height: 1.3),
                          ),
                        ),
                      ],
                    ),
                  ),
                const SizedBox(height: 14),
                _fieldLabel('Retention Override (years)'),
                _inputField(
                  controller: retentionController,
                  hint: 'Leave blank to use the office default',
                  icon: Icons.event_repeat_rounded,
                  keyboardType: TextInputType.number,
                ),
                const SizedBox(height: 14),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: const Color(0xFF003087),
                    side: BorderSide(color: Colors.grey.shade300),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10)),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                  onPressed: () async {
                    final result = await FilePicker.platform.pickFiles(
                      type: FileType.custom,
                      allowedExtensions: [
                        'pdf',
                        'doc',
                        'docx',
                        'jpg',
                        'jpeg',
                        'png'
                      ],
                    );
                    if (result != null && result.files.isNotEmpty) {
                      setDialogState(() => attachedFile = result.files.first);
                    }
                  },
                  icon: const Icon(Icons.attach_file_rounded, size: 18),
                  label: Text(
                    attachedFile == null
                        ? 'Attach blank template file (optional)'
                        : attachedFile!.name,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
          actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child:
                  const Text('Cancel', style: TextStyle(color: Colors.grey)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF003087),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8)),
              ),
              onPressed: () async {
                if (selectedCategoryId == null ||
                    nameController.text.trim().isEmpty) {
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                    content: Text('Please pick an office and a name'),
                    backgroundColor: Colors.orange,
                  ));
                  return;
                }
                Navigator.pop(context);
                await _addTemplate(
                  categoryId: selectedCategoryId!,
                  name: nameController.text.trim(),
                  keywords: keywordsController.text.trim(),
                  retentionYears: int.tryParse(retentionController.text.trim()),
                  file: attachedFile,
                  seriesLabel: seriesController.text.trim(),
                  formCode: formCodeController.text.trim(),
                );
              },
              child: const Text('Add'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _addTemplate({
    required String categoryId,
    required String name,
    required String keywords,
    int? retentionYears,
    PlatformFile? file,
    String? seriesLabel,
    String? formCode,
  }) async {
    try {
      String? fileUrl;
      String? fileName;
      if (file != null) {
        Uint8List bytes;
        if (file.bytes != null) {
          bytes = file.bytes!;
        } else if (file.path != null) {
          bytes = await File(file.path!).readAsBytes();
        } else {
          bytes = Uint8List(0);
        }
        if (bytes.isNotEmpty) {
          final userId = supabase.auth.currentUser?.id ?? 'templates';
          final storagePath =
              '$userId/templates/${DateTime.now().millisecondsSinceEpoch}_${file.name}';
          await supabase.storage.from('documents').uploadBinary(
                storagePath,
                bytes,
              );
          fileUrl = supabase.storage.from('documents').getPublicUrl(storagePath);
          fileName = file.name;
        }
      }

      await supabase.from('templates').insert({
        'category_id': categoryId,
        'name': name,
        'keywords': keywords,
        'retention_years': ?retentionYears,
        'file_url': ?fileUrl,
        'file_name': ?fileName,
        if (seriesLabel != null && seriesLabel.isNotEmpty)
          'series_label': seriesLabel,
        if (formCode != null && formCode.isNotEmpty) 'form_code': formCode,
        'created_by': supabase.auth.currentUser?.id,
      });

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Document type added'),
        backgroundColor: Colors.green,
      ));
      _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Error adding document type: $e'),
        backgroundColor: Colors.red,
      ));
    }
  }

  // Edit Document Type — same fields as Add, pre-filled with the
  // template's current values. Saving snapshots the CURRENT state into
  // template_versions BEFORE overwriting it, so nothing is lost — the
  // template's own revision_number then bumps, the same "Rev N" idea
  // documents already use.
  Future<void> _showEditTemplateDialog(Map<String, dynamic> tpl) async {
    final nameController = TextEditingController(text: tpl['name'] ?? '');
    final keywordsController =
        TextEditingController(text: (tpl['keywords'] ?? '').toString());
    final retentionController = TextEditingController(
        text: tpl['retention_years'] != null
            ? tpl['retention_years'].toString()
            : '');
    final seriesController =
        TextEditingController(text: (tpl['series_label'] ?? '').toString());
    final formCodeController =
        TextEditingController(text: (tpl['form_code'] ?? '').toString());
    String? selectedCategoryId = tpl['category_id'] as String?;
    PlatformFile? attachedFile;
    String? existingFileName = tpl['file_name'] as String?;

    await showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: const Color(0xFF003087).withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(Icons.edit_note_rounded,
                    color: Color(0xFF003087), size: 20),
              ),
              const SizedBox(width: 10),
              const Text('Edit Document Type', style: TextStyle(fontSize: 16)),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _fieldLabel('Office'),
                _officeDropdown(
                  value: selectedCategoryId,
                  onChanged: (val) =>
                      setDialogState(() => selectedCategoryId = val),
                ),
                const SizedBox(height: 14),
                _fieldLabel('Document Type Name'),
                _inputField(
                  controller: nameController,
                  hint: 'e.g. Enrollment Form',
                  icon: Icons.description_outlined,
                ),
                const SizedBox(height: 12),
                _fieldLabel('Series (optional)'),
                _inputField(
                  controller: seriesController,
                  hint: 'e.g. A-01. INSTRUCTION — groups it under this section',
                  icon: Icons.folder_open_rounded,
                ),
                const SizedBox(height: 12),
                _fieldLabel('Form Code (optional)'),
                _inputField(
                  controller: formCodeController,
                  hint: 'e.g. F-AQA-INS-039',
                  icon: Icons.tag_rounded,
                ),
                const SizedBox(height: 12),
                _fieldLabel('Keywords (comma-separated)'),
                _inputField(
                  controller: keywordsController,
                  hint: 'enrollment, enrolment, class list',
                  icon: Icons.sell_outlined,
                  maxLines: 2,
                ),
                const Padding(
                  padding: EdgeInsets.only(top: 6, left: 2),
                  child: Text(
                    'A matching document is auto-detected as this type '
                    'when its text contains these words.',
                    style: TextStyle(fontSize: 11, color: Colors.grey),
                  ),
                ),
                if (_exampleKeywordsFor(selectedCategoryId).isNotEmpty)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    margin: const EdgeInsets.only(top: 10),
                    decoration: BoxDecoration(
                      color: const Color(0xFF00838F).withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                          color: const Color(0xFF00838F).withValues(alpha: 0.25)),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Icons.lightbulb_outline_rounded,
                            size: 16, color: Color(0xFF00838F)),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Words this office already uses: '
                            '${_exampleKeywordsFor(selectedCategoryId)}\n'
                            'Pick just the ones specific to THIS document '
                            'type, not the whole list.',
                            style: const TextStyle(
                                fontSize: 11,
                                color: Color(0xFF00838F),
                                height: 1.3),
                          ),
                        ),
                      ],
                    ),
                  ),
                const SizedBox(height: 14),
                _fieldLabel('Retention Override (years)'),
                _inputField(
                  controller: retentionController,
                  hint: 'Leave blank to use the office default',
                  icon: Icons.event_repeat_rounded,
                  keyboardType: TextInputType.number,
                ),
                const SizedBox(height: 14),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: const Color(0xFF003087),
                    side: BorderSide(color: Colors.grey.shade300),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10)),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                  onPressed: () async {
                    final result = await FilePicker.platform.pickFiles(
                      type: FileType.custom,
                      allowedExtensions: [
                        'pdf',
                        'doc',
                        'docx',
                        'jpg',
                        'jpeg',
                        'png'
                      ],
                    );
                    if (result != null && result.files.isNotEmpty) {
                      setDialogState(() => attachedFile = result.files.first);
                    }
                  },
                  icon: const Icon(Icons.attach_file_rounded, size: 18),
                  label: Text(
                    attachedFile != null
                        ? 'Replacing with: ${attachedFile!.name}'
                        : existingFileName != null
                            ? 'Replace file (current: $existingFileName)'
                            : 'Attach blank template file (optional)',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
          actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child:
                  const Text('Cancel', style: TextStyle(color: Colors.grey)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF003087),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8)),
              ),
              onPressed: () async {
                if (selectedCategoryId == null ||
                    nameController.text.trim().isEmpty) {
                  ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                    content: Text('Please pick an office and a name'),
                    backgroundColor: Colors.orange,
                  ));
                  return;
                }
                Navigator.pop(context);
                await _editTemplate(
                  original: tpl,
                  categoryId: selectedCategoryId!,
                  name: nameController.text.trim(),
                  keywords: keywordsController.text.trim(),
                  retentionYears:
                      int.tryParse(retentionController.text.trim()),
                  newFile: attachedFile,
                  seriesLabel: seriesController.text.trim(),
                  formCode: formCodeController.text.trim(),
                );
              },
              child: const Text('Save Changes'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _editTemplate({
    required Map<String, dynamic> original,
    required String categoryId,
    required String name,
    required String keywords,
    int? retentionYears,
    PlatformFile? newFile,
    String? seriesLabel,
    String? formCode,
  }) async {
    try {
      // Snapshot the CURRENT (pre-edit) state before touching anything,
      // so "Version History" can show exactly what this template used
      // to say — keywords, retention, and reference file included.
      final currentRevision = (original['revision_number'] as int?) ?? 1;
      await supabase.from('template_versions').insert({
        'template_id': original['id'],
        'revision_number': currentRevision,
        'name': original['name'],
        'keywords': original['keywords'],
        'retention_years': original['retention_years'],
        'file_url': original['file_url'],
        'file_name': original['file_name'],
        'changed_by': supabase.auth.currentUser?.id,
      });

      String? fileUrl = original['file_url'] as String?;
      String? fileName = original['file_name'] as String?;
      if (newFile != null) {
        Uint8List bytes;
        if (newFile.bytes != null) {
          bytes = newFile.bytes!;
        } else if (newFile.path != null) {
          bytes = await File(newFile.path!).readAsBytes();
        } else {
          bytes = Uint8List(0);
        }
        if (bytes.isNotEmpty) {
          final userId = supabase.auth.currentUser?.id ?? 'templates';
          final storagePath =
              '$userId/templates/${DateTime.now().millisecondsSinceEpoch}_${newFile.name}';
          await supabase.storage
              .from('documents')
              .uploadBinary(storagePath, bytes);
          fileUrl = supabase.storage.from('documents').getPublicUrl(storagePath);
          fileName = newFile.name;
        }
      }

      await supabase.from('templates').update({
        'category_id': categoryId,
        'name': name,
        'keywords': keywords,
        'retention_years': retentionYears,
        'file_url': fileUrl,
        'file_name': fileName,
        'series_label': (seriesLabel != null && seriesLabel.isNotEmpty)
            ? seriesLabel
            : null,
        'form_code': (formCode != null && formCode.isNotEmpty)
            ? formCode
            : null,
        'revision_number': currentRevision + 1,
        'updated_at': DateTime.now().toIso8601String(),
      }).eq('id', original['id']);

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Saved as Rev ${currentRevision + 1}'),
        backgroundColor: Colors.green,
      ));
      _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Error saving changes: $e'),
        backgroundColor: Colors.red,
      ));
    }
  }

  Future<void> _showVersionHistory(Map<String, dynamic> tpl) async {
    List<Map<String, dynamic>> versions = [];
    try {
      final rows = await supabase
          .from('template_versions')
          .select()
          .eq('template_id', tpl['id'])
          .order('revision_number', ascending: false);
      versions = List<Map<String, dynamic>>.from(rows);
    } catch (e) {
      debugPrint('Error loading template versions: $e');
    }
    if (!mounted) return;

    final currentRevision = (tpl['revision_number'] as int?) ?? 1;

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (context) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        builder: (context, scrollController) => Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Version History — ${tpl['name'] ?? 'Untitled'}',
                  style:
                      const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
              const SizedBox(height: 4),
              Text(
                  versions.isEmpty
                      ? 'No earlier revisions — this is the only version.'
                      : '${versions.length} earlier revision${versions.length == 1 ? '' : 's'}.',
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade600)),
              const SizedBox(height: 12),
              Expanded(
                child: ListView(
                  controller: scrollController,
                  children: [
                    _versionTile(
                      revisionNumber: currentRevision,
                      name: tpl['name'] ?? 'Untitled',
                      keywords: (tpl['keywords'] ?? '').toString(),
                      date: tpl['updated_at'] ?? tpl['created_at'],
                      isCurrent: true,
                      fileUrl: tpl['file_url'] as String?,
                      fileName: tpl['file_name'] as String?,
                    ),
                    ...versions.map((v) => _versionTile(
                          revisionNumber: v['revision_number'] as int? ?? 1,
                          name: v['name'] ?? 'Untitled',
                          keywords: (v['keywords'] ?? '').toString(),
                          date: v['changed_at'],
                          isCurrent: false,
                          fileUrl: v['file_url'] as String?,
                          fileName: v['file_name'] as String?,
                        )),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _versionTile({
    required int revisionNumber,
    required String name,
    required String keywords,
    dynamic date,
    required bool isCurrent,
    String? fileUrl,
    String? fileName,
  }) {
    final hasFile = fileUrl != null && fileUrl.isNotEmpty;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: isCurrent
            ? const Color(0xFF003087).withValues(alpha: 0.06)
            : Colors.grey.shade50,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
            color: isCurrent
                ? const Color(0xFF003087).withValues(alpha: 0.25)
                : Colors.grey.shade200),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: hasFile ? () => _openFile(fileUrl) : null,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: isCurrent
                          ? const Color(0xFF003087)
                          : Colors.grey.shade400,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text('Rev $revisionNumber',
                        style: const TextStyle(
                            fontSize: 10,
                            color: Colors.white,
                            fontWeight: FontWeight.bold)),
                  ),
                  if (isCurrent) ...[
                    const SizedBox(width: 6),
                    const Text('Current',
                        style: TextStyle(
                            fontSize: 11,
                            color: Color(0xFF003087),
                            fontWeight: FontWeight.bold)),
                  ] else ...[
                    const SizedBox(width: 6),
                    Text('Obsolete',
                        style: TextStyle(
                            fontSize: 11,
                            color: Colors.red.shade700,
                            fontWeight: FontWeight.bold,
                            fontStyle: FontStyle.italic)),
                  ],
                  const Spacer(),
                  Text(_formatDate(date),
                      style: TextStyle(
                          fontSize: 11, color: Colors.grey.shade500)),
                ],
              ),
              const SizedBox(height: 6),
              Text(name, style: const TextStyle(fontWeight: FontWeight.w600)),
              if (keywords.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text('Keywords: $keywords',
                    style:
                        TextStyle(fontSize: 11, color: Colors.grey.shade600)),
              ],
              if (hasFile) ...[
                const SizedBox(height: 6),
                Row(
                  children: [
                    Icon(Icons.open_in_new_rounded,
                        size: 12, color: Colors.blue.shade700),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                          'Tap to view: ${fileName ?? 'reference file'}',
                          style: TextStyle(
                              fontSize: 11,
                              color: Colors.blue.shade700,
                              fontWeight: FontWeight.w600),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openFile(String url) async {
    final uri = Uri.parse(url);
    try {
      final opened =
          await launchUrl(uri, mode: LaunchMode.externalNonBrowserApplication);
      if (!opened) throw Exception('no app handled it');
    } catch (_) {
      try {
        final opened =
            await launchUrl(uri, mode: LaunchMode.externalApplication);
        if (!opened && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
              content: Text('Could not open file'),
              backgroundColor: Colors.red));
        }
      } catch (e) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Could not open file'), backgroundColor: Colors.red));
      }
    }
  }

  String _formatDate(dynamic date) {
    if (date == null) return '';
    try {
      final parsed = DateTime.parse(date.toString());
      const months = [
        'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
        'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
      ];
      return '${months[parsed.month - 1]} ${parsed.day}, ${parsed.year}';
    } catch (_) {
      return '';
    }
  }

  Future<void> _deleteTemplate(String id) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete Document Type'),
        content: const Text(
            'Documents already matched to this document type keep their type '
            'and retention date — only this document type is removed, '
            'so future uploads will no longer auto-detect it.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Delete',
                  style: TextStyle(color: Colors.red))),
        ],
      ),
    );
    if (confirm != true) return;
    try {
      await supabase.from('templates').delete().eq('id', id);
      _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Error deleting document type: $e'),
        backgroundColor: Colors.red,
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _filterCategoryId == null
        ? _templates
        : _templates
            .where((t) => t['category_id'] == _filterCategoryId)
            .toList();

    return Scaffold(
      backgroundColor: const Color(0xFFF5F6FA),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: const Color(0xFF003087),
        onPressed: _showAddChoiceSheet,
        icon: const Icon(Icons.add, color: Colors.white),
        label: const Text('Add Type', style: TextStyle(color: Colors.white)),
      ),
      body: Column(
        children: [
          Container(
            decoration: const BoxDecoration(color: Color(0xFF003087)),
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(4, 0, 16, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        // This screen is normally reached as the Super
                        // Admin's "Types" bottom-nav tab (see main_screen's
                        // _screens list), where there's nothing to pop —
                        // pressing the arrow there now falls back to
                        // widget.onBack, which main_screen wires to jump
                        // to the Home tab, so the button stays visible and
                        // does something useful either way.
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
                              Text('Document Types',
                                  style: TextStyle(
                                      fontSize: 15,
                                      color: Colors.white,
                                      fontWeight: FontWeight.bold)),
                            ],
                          ),
                        ),
                      ],
                    ),
                    Padding(
                      padding: const EdgeInsets.only(left: 48, right: 8),
                      child: Text(
                        'Define document types per office. Matching uploads are '
                        'auto-detected by keyword and get that type\'s retention '
                        'period — this is where classification now happens.',
                        style: TextStyle(
                            fontSize: 11, color: Colors.white.withValues(alpha: 0.85)),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Container(
            height: 3,
            color: const Color(0xFFFFD700),
            width: double.infinity,
          ),
          Container(
            height: 44,
            color: Colors.white,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              children: [
                _filterChip('All', _filterCategoryId == null,
                    () => setState(() => _filterCategoryId = null)),
                ..._categories.map((c) => _filterChip(
                      c['name'] ?? 'Unnamed',
                      _filterCategoryId == c['id'],
                      () => setState(() => _filterCategoryId = c['id'] as String),
                      color: _colorFor(c['name']),
                      logoFor: c['name'] as String?,
                    )),
              ],
            ),
          ),
          Expanded(
            child: isLoading
                ? const Center(child: CircularProgressIndicator())
                : filtered.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            'No document types yet. Tap "Add Type" to define the '
                            'first document type for an office.',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: Colors.grey.shade500),
                          ),
                        ),
                      )
                    : RefreshIndicator(
                        onRefresh: _load,
                        child: ListView(
                          padding: const EdgeInsets.all(16),
                          children: _buildGroupedRows(filtered),
                        ),
                      ),
          ),
        ],
      ),
    );
  }

  // Groups the filtered templates by their series_label (e.g.
  // "A-01. INSTRUCTION") the same way BISU's real Internal Forms
  // repository groups its coded form entries under a series header.
  // Templates with no series just fall into a plain "Other Document
  // Types" group at the end instead of being hidden or erroring.
  List<Widget> _buildGroupedRows(List<Map<String, dynamic>> templates) {
    final grouped = <String, List<Map<String, dynamic>>>{};
    for (final t in templates) {
      final series = (t['series_label'] as String? ?? '').trim();
      grouped.putIfAbsent(series, () => []).add(t);
    }
    final keys = grouped.keys.toList()
      ..sort((a, b) {
        if (a.isEmpty && b.isEmpty) return 0;
        if (a.isEmpty) return 1;
        if (b.isEmpty) return -1;
        return a.compareTo(b);
      });

    final rows = <Widget>[];
    for (final key in keys) {
      rows.add(_seriesHeader(key.isEmpty ? 'Other Document Types' : key));
      for (final tpl in grouped[key]!) {
        rows.add(_buildTemplateCard(tpl));
      }
    }
    return rows;
  }

  Widget _seriesHeader(String label) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10, top: 4),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFF003087),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(label.toUpperCase(),
          style: const TextStyle(
              color: Colors.white,
              fontSize: 12.5,
              fontWeight: FontWeight.bold,
              letterSpacing: 0.4)),
    );
  }

  Widget _buildTemplateCard(Map<String, dynamic> tpl) {
    final catRow =
                                tpl['categories'] as Map<String, dynamic>?;
                            final catName = catRow?['name'] as String? ?? '—';
                            final color = _colorFor(catName);
                            final keywords =
                                (tpl['keywords'] ?? '').toString();
                            final retention = tpl['retention_years'];
                            final revisionNumber =
                                (tpl['revision_number'] as int?) ?? 1;
                            final updatedDate = _formatDate(
                                tpl['updated_at'] ?? tpl['created_at']);
                            final formCode =
                                (tpl['form_code'] as String? ?? '').trim();
                            final displayName = formCode.isNotEmpty
                                ? '[$formCode] ${tpl['name'] ?? 'Unnamed'}'
                                : (tpl['name'] ?? 'Unnamed');

                            return Container(
                              margin: const EdgeInsets.only(bottom: 12),
                              padding: const EdgeInsets.all(14),
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(16),
                                border:
                                    Border.all(color: color.withValues(alpha: 0.2)),
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black.withValues(alpha: 0.03),
                                    blurRadius: 8,
                                    offset: const Offset(0, 2),
                                  ),
                                ],
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  // Header: icon + name/office on the left,
                                  // a small Rev badge pinned top-right —
                                  // each side can shrink/wrap on its own so
                                  // this row can't overflow horizontally.
                                  Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.all(9),
                                        decoration: BoxDecoration(
                                          color: color.withValues(alpha: 0.1),
                                          borderRadius:
                                              BorderRadius.circular(11),
                                        ),
                                        child: Icon(Icons.description_rounded,
                                            color: color, size: 20),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(displayName,
                                                style: const TextStyle(
                                                    fontWeight:
                                                        FontWeight.bold,
                                                    fontSize: 15),
                                                maxLines: 2,
                                                overflow:
                                                    TextOverflow.ellipsis),
                                            const SizedBox(height: 4),
                                            Row(
                                              children: [
                                                if (DepartmentLogos.avatar(
                                                        catName,
                                                        size: 14) !=
                                                    null) ...[
                                                  DepartmentLogos.avatar(
                                                      catName, size: 14)!,
                                                  const SizedBox(width: 5),
                                                ],
                                                Expanded(
                                                  child: Text(catName,
                                                      style: TextStyle(
                                                          fontSize: 12,
                                                          color: color,
                                                          fontWeight:
                                                              FontWeight
                                                                  .w600),
                                                      maxLines: 1,
                                                      overflow: TextOverflow
                                                          .ellipsis),
                                                ),
                                              ],
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 8, vertical: 4),
                                        decoration: BoxDecoration(
                                          color: Colors.grey.shade100,
                                          borderRadius:
                                              BorderRadius.circular(8),
                                        ),
                                        child: Text('Rev $revisionNumber',
                                            style: TextStyle(
                                                fontSize: 10,
                                                color: Colors.grey.shade700,
                                                fontWeight: FontWeight.bold)),
                                      ),
                                    ],
                                  ),
                                  if (updatedDate.isNotEmpty) ...[
                                    const SizedBox(height: 8),
                                    Padding(
                                      padding:
                                          const EdgeInsets.only(left: 50),
                                      child: Text('Updated $updatedDate',
                                          style: TextStyle(
                                              fontSize: 11,
                                              color: Colors.grey.shade500)),
                                    ),
                                  ],
                                  if (keywords.isNotEmpty) ...[
                                    const SizedBox(height: 10),
                                    Padding(
                                      padding:
                                          const EdgeInsets.only(left: 50),
                                      child: Wrap(
                                        spacing: 6,
                                        runSpacing: 6,
                                        children: keywords
                                            .split(',')
                                            .map((k) => k.trim())
                                            .where((k) => k.isNotEmpty)
                                            .map((k) => Container(
                                                  padding: const EdgeInsets
                                                      .symmetric(
                                                      horizontal: 8,
                                                      vertical: 3),
                                                  decoration: BoxDecoration(
                                                    color:
                                                        Colors.grey.shade100,
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                            20),
                                                  ),
                                                  child: Text(k,
                                                      style: TextStyle(
                                                          fontSize: 10.5,
                                                          color: Colors
                                                              .grey.shade700)),
                                                ))
                                            .toList(),
                                      ),
                                    ),
                                  ],
                                  if (retention != null) ...[
                                    const SizedBox(height: 8),
                                    Padding(
                                      padding:
                                          const EdgeInsets.only(left: 50),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 8, vertical: 4),
                                        decoration: BoxDecoration(
                                          color: Colors.orange.shade50,
                                          borderRadius:
                                              BorderRadius.circular(8),
                                          border: Border.all(
                                              color: Colors.orange.shade200),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(Icons.event_repeat_rounded,
                                                size: 12,
                                                color: Colors.orange.shade800),
                                            const SizedBox(width: 4),
                                            Text(
                                                'Kept $retention yrs (override)',
                                                style: TextStyle(
                                                    fontSize: 10.5,
                                                    color:
                                                        Colors.orange.shade800,
                                                    fontWeight:
                                                        FontWeight.w600)),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ],
                                  if (tpl['file_url'] != null) ...[
                                    const SizedBox(height: 8),
                                    Padding(
                                      padding:
                                          const EdgeInsets.only(left: 50),
                                      child: Row(
                                        children: [
                                          Icon(Icons.attach_file_rounded,
                                              size: 13,
                                              color: Colors.grey.shade500),
                                          const SizedBox(width: 4),
                                          Expanded(
                                            child: Text(
                                                tpl['file_name'] ??
                                                    'Attached file',
                                                style: TextStyle(
                                                    fontSize: 11,
                                                    color:
                                                        Colors.grey.shade500),
                                                maxLines: 1,
                                                overflow:
                                                    TextOverflow.ellipsis),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                  const SizedBox(height: 12),
                                  Divider(
                                      height: 1, color: Colors.grey.shade100),
                                  const SizedBox(height: 6),
                                  // Labeled actions in a Wrap — this can
                                  // never overflow the card: on a narrow
                                  // phone it simply drops to a second line
                                  // instead of clipping, and the labels
                                  // (not just bare icons) make each action
                                  // clear to a first-time user.
                                  Wrap(
                                    spacing: 4,
                                    runSpacing: 4,
                                    children: [
                                      _cardAction(
                                          Icons.document_scanner_outlined,
                                          'Rescan',
                                          const Color(0xFF6A1B9A),
                                          () => _rescanTemplate(tpl)),
                                      _cardAction(
                                          Icons.edit_outlined,
                                          'Edit',
                                          const Color(0xFF003087),
                                          () => _showEditTemplateDialog(tpl)),
                                      _cardAction(
                                          Icons.history_rounded,
                                          'History',
                                          Colors.grey.shade700,
                                          () => _showVersionHistory(tpl)),
                                      _cardAction(
                                          Icons.delete_outline_rounded,
                                          'Delete',
                                          Colors.redAccent,
                                          () => _deleteTemplate(
                                              tpl['id'] as String)),
                                    ],
                                  ),
                                ],
                              ),
                            );
  }

  Widget _filterChip(String label, bool selected, VoidCallback onTap,
      {Color? color, String? logoFor}) {
    final chipColor = color ?? const Color(0xFF003087);
    final logo = logoFor != null
        ? DepartmentLogos.avatar(logoFor, size: 16)
        : null;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ChoiceChip(
        avatar: logo,
        label: Text(label, style: const TextStyle(fontSize: 12)),
        selected: selected,
        onSelected: (_) => onTap(),
        selectedColor: chipColor.withValues(alpha: 0.15),
        labelStyle: TextStyle(
            color: selected ? chipColor : Colors.grey.shade700,
            fontWeight: selected ? FontWeight.bold : FontWeight.normal),
        side: BorderSide(color: selected ? chipColor : Colors.grey.shade300),
      ),
    );
  }
}
