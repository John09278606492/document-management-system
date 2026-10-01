import 'dart:io';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'department_logos.dart';
import 'office_clusters.dart';
import 'document_code_parser.dart';

/// Reads a BISU footer code (e.g. "F-ADF-HRM-015") straight out of a
/// picked file's own filename, when the DCO's batch of real forms is
/// already named that way (as most of this campus's uploads are, e.g.
/// "F-ADF-HRM-015_Training Activity Design.docx") — so Form Code gets
/// pre-filled automatically per row instead of needing to be retyped by
/// hand for every single file in a batch. Returns the canonical form.
String? _autoDetectFormCode(String fileName) =>
    DocumentCodeParser.parse(fileName)?.canonical;

/// Lets the DCO pick MANY blank template files at once (e.g. a batch of
/// 14 real BISU forms downloaded from the office repository) instead of
/// going through "Add Document Type" one file at a time. Picking
/// multiple files there silently only kept the first one — this screen
/// is the real fix: every picked file gets its own row here (name
/// pre-filled from the filename, office guessed from the filename when
/// possible), the DCO fixes up whichever ones need it, then "Save All"
/// uploads every file and inserts every template row in one go.
class BulkAddTemplatesScreen extends StatefulWidget {
  final List<Map<String, dynamic>> categories;

  const BulkAddTemplatesScreen({super.key, required this.categories});

  @override
  State<BulkAddTemplatesScreen> createState() =>
      _BulkAddTemplatesScreenState();
}

class _PendingEntry {
  final PlatformFile file;
  final TextEditingController nameController;
  final TextEditingController formCodeController;
  final TextEditingController revisionController;
  final TextEditingController seriesController;
  String? categoryId;
  bool included;

  _PendingEntry({
    required this.file,
    required String initialName,
    String? initialFormCode,
    this.categoryId,
    this.included = true,
  })  : nameController = TextEditingController(text: initialName),
        formCodeController = TextEditingController(text: initialFormCode ?? ''),
        revisionController = TextEditingController(text: '1'),
        seriesController = TextEditingController();

  void dispose() {
    nameController.dispose();
    formCodeController.dispose();
    revisionController.dispose();
    seriesController.dispose();
  }
}

class _BulkAddTemplatesScreenState extends State<BulkAddTemplatesScreen> {
  final supabase = Supabase.instance.client;
  final List<_PendingEntry> _entries = [];
  bool _saving = false;
  int _savedCount = 0;
  int _saveTotal = 0;

  static const _allowedExtensions = [
    'pdf', 'doc', 'docx', 'xls', 'xlsx', 'csv', 'jpg', 'jpeg', 'png'
  ];

  @override
  void dispose() {
    for (final e in _entries) {
      e.dispose();
    }
    super.dispose();
  }

  // Turns "F-AQA-LMS-039_enrollment-form.docx" into "F AQA LMS 039
  // Enrollment Form" — a readable starting point the DCO can still edit,
  // not a final answer.
  String _deriveName(String fileName) {
    final base = fileName.contains('.')
        ? fileName.substring(0, fileName.lastIndexOf('.'))
        : fileName;
    final spaced = base.replaceAll(RegExp(r'[_\-]+'), ' ').trim();
    if (spaced.isEmpty) return fileName;
    return spaced
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .map((w) => w[0].toUpperCase() + (w.length > 1 ? w.substring(1) : ''))
        .join(' ');
  }

  // Best-effort guess at which office this file belongs to, purely from
  // its filename (e.g. a file named "LMS - Course Syllabus.pdf" or
  // "F-AQA-LMS-039.pdf" matches the "LMS" category). Never blocks
  // anything — the DCO can always change the office dropdown afterward
  // if this guesses wrong or can't tell.
  String? _guessCategoryId(String fileName) {
    final upper = fileName.toUpperCase();
    for (final cat in widget.categories) {
      final name = (cat['name'] ?? '').toString().toUpperCase();
      if (name.isEmpty) continue;
      final pattern =
          RegExp('(^|[^A-Z0-9])${RegExp.escape(name)}([^A-Z0-9]|\$)');
      if (pattern.hasMatch(upper)) return cat['id'] as String?;
    }
    return null;
  }

  Future<void> _pickFiles() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: _allowedExtensions,
      allowMultiple: true,
    );
    if (result == null || result.files.isEmpty) return;
    setState(() {
      for (final f in result.files) {
        _entries.add(_PendingEntry(
          file: f,
          initialName: _deriveName(f.name),
          initialFormCode: _autoDetectFormCode(f.name),
          categoryId: _guessCategoryId(f.name) ??
              (widget.categories.isNotEmpty
                  ? widget.categories.first['id'] as String?
                  : null),
        ));
      }
    });
  }

  void _removeEntry(int index) {
    setState(() {
      _entries[index].dispose();
      _entries.removeAt(index);
    });
  }

  List<_PendingEntry> get _readyEntries => _entries
      .where((e) =>
          e.included &&
          e.categoryId != null &&
          e.nameController.text.trim().isNotEmpty)
      .toList();

  IconData _fileIcon(String fileName) {
    final ext = fileName.contains('.')
        ? fileName.split('.').last.toLowerCase()
        : '';
    switch (ext) {
      case 'pdf':
        return Icons.picture_as_pdf_rounded;
      case 'doc':
      case 'docx':
        return Icons.description_rounded;
      case 'xls':
      case 'xlsx':
      case 'csv':
        return Icons.table_chart_rounded;
      case 'jpg':
      case 'jpeg':
      case 'png':
        return Icons.image_rounded;
      default:
        return Icons.insert_drive_file_rounded;
    }
  }

  String _fileSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  Future<void> _saveAll() async {
    final toSave = _readyEntries;
    if (toSave.isEmpty) return;

    setState(() {
      _saving = true;
      _savedCount = 0;
      _saveTotal = toSave.length;
    });

    final rows = <Map<String, dynamic>>[];
    final uploadFailures = <String>[];

    for (final entry in toSave) {
      try {
        Uint8List bytes;
        if (entry.file.bytes != null) {
          bytes = entry.file.bytes!;
        } else if (entry.file.path != null) {
          bytes = await File(entry.file.path!).readAsBytes();
        } else {
          bytes = Uint8List(0);
        }

        String? fileUrl;
        String? fileName;
        if (bytes.isNotEmpty) {
          final userId = supabase.auth.currentUser?.id ?? 'templates';
          final storagePath =
              '$userId/templates/${DateTime.now().millisecondsSinceEpoch}_${entry.file.name}';
          await supabase.storage
              .from('documents')
              .uploadBinary(storagePath, bytes);
          fileUrl = supabase.storage.from('documents').getPublicUrl(storagePath);
          fileName = entry.file.name;
        }

        // Form Code field wins if the DCO typed/kept one (pre-filled
        // from the filename when _pickFiles could read a code off it);
        // otherwise, last chance — try the (possibly hand-edited) Name
        // field too before leaving it blank.
        final typedFormCode = entry.formCodeController.text.trim();
        final effectiveFormCode = typedFormCode.isNotEmpty
            ? typedFormCode
            : _autoDetectFormCode(entry.nameController.text.trim());

        rows.add({
          'category_id': entry.categoryId,
          'name': entry.nameController.text.trim(),
          'keywords': '',
          if (fileUrl != null) 'file_url': fileUrl,
          if (fileName != null) 'file_name': fileName,
          if (effectiveFormCode != null && effectiveFormCode.isNotEmpty)
            'form_code': effectiveFormCode,
          if (entry.seriesController.text.trim().isNotEmpty)
            'series_label': entry.seriesController.text.trim(),
          'revision_number':
              int.tryParse(entry.revisionController.text.trim()) ?? 1,
          'created_by': supabase.auth.currentUser?.id,
        });
      } catch (e) {
        uploadFailures.add('${entry.file.name}: $e');
      }
      if (mounted) setState(() => _savedCount++);
    }

    var dbOk = true;
    String? dbError;
    if (rows.isNotEmpty) {
      try {
        await supabase.from('templates').insert(rows);
      } catch (e) {
        dbOk = false;
        dbError = e.toString();
      }
    }

    if (!mounted) return;
    setState(() => _saving = false);

    final successCount = dbOk ? rows.length : 0;

    if (!dbOk) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(
            'Files uploaded but saving to the database failed: $dbError\n\nTry Save All again.'),
        backgroundColor: Colors.red,
      ));
      return;
    }

    final message = uploadFailures.isEmpty
        ? '$successCount template${successCount == 1 ? '' : 's'} added!'
        : '$successCount added, ${uploadFailures.length} failed:\n${uploadFailures.join('\n')}';

    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(message),
      backgroundColor: uploadFailures.isEmpty ? Colors.green : Colors.orange,
      duration: const Duration(seconds: 5),
    ));

    if (successCount > 0) {
      Navigator.pop(context, true);
    } else {
      setState(() {}); // let the DCO retry the ones that failed
    }
  }

  @override
  Widget build(BuildContext context) {
    final readyCount = _readyEntries.length;

    return Scaffold(
      backgroundColor: const Color(0xFFF5F6FA),
      body: Column(
        children: [
          Container(
            decoration: const BoxDecoration(color: Color(0xFF003087)),
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(4, 0, 16, 12),
                child: Row(
                  children: [
                    IconButton(
                      icon: const Icon(Icons.arrow_back, color: Colors.white),
                      onPressed: () => Navigator.pop(context),
                    ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('Bulk Add',
                              style: TextStyle(
                                  fontSize: 10,
                                  color: Color(0xFFFFD700),
                                  fontWeight: FontWeight.w700)),
                          Text(
                            _entries.isEmpty
                                ? 'Document Types'
                                : '${_entries.length} file${_entries.length == 1 ? '' : 's'} picked',
                            style: const TextStyle(
                                fontSize: 15,
                                color: Colors.white,
                                fontWeight: FontWeight.bold),
                          ),
                        ],
                      ),
                    ),
                    if (_entries.isNotEmpty)
                      TextButton.icon(
                        onPressed: _saving ? null : _pickFiles,
                        icon: const Icon(Icons.add, color: Colors.white70, size: 18),
                        label: const Text('Add more',
                            style: TextStyle(color: Colors.white70, fontSize: 12)),
                      ),
                  ],
                ),
              ),
            ),
          ),
          Expanded(
            child: _entries.isEmpty
                ? Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.library_add_rounded,
                            size: 64, color: Colors.grey.shade300),
                        const SizedBox(height: 16),
                        Text(
                          'Pick every blank form file you downloaded —\n'
                          'as many at once as you like.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: Colors.grey.shade500, fontSize: 13),
                        ),
                        const SizedBox(height: 10),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 32),
                          child: Text(
                            'Tip: for a .docx form, put a paragraph that just '
                            'says [[CONTENT]] where the scanned text should '
                            'go — a matching scan then auto-fills that spot '
                            'and uploads the completed form, no manual '
                            'retyping in Word needed.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                                color: const Color(0xFF00838F),
                                fontSize: 11,
                                height: 1.4),
                          ),
                        ),
                        const SizedBox(height: 20),
                        ElevatedButton.icon(
                          onPressed: _pickFiles,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF003087),
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(
                                horizontal: 20, vertical: 12),
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10)),
                          ),
                          icon: const Icon(Icons.file_open_rounded),
                          label: const Text('Pick Files'),
                        ),
                      ],
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(14, 14, 14, 100),
                    itemCount: _entries.length,
                    itemBuilder: (context, index) =>
                        _buildEntryCard(index, _entries[index]),
                  ),
          ),
        ],
      ),
      bottomNavigationBar: _entries.isEmpty
          ? null
          : SafeArea(
              child: Container(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                decoration: BoxDecoration(
                  color: Colors.white,
                  boxShadow: [
                    BoxShadow(
                      color: Colors.grey.withValues(alpha: 0.15),
                      blurRadius: 8,
                      offset: const Offset(0, -2),
                    ),
                  ],
                ),
                child: _saving
                    ? Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          LinearProgressIndicator(
                            value: _saveTotal == 0 ? null : _savedCount / _saveTotal,
                            color: const Color(0xFF003087),
                            backgroundColor: Colors.grey.shade200,
                          ),
                          const SizedBox(height: 8),
                          Text('Saving $_savedCount of $_saveTotal…',
                              style: TextStyle(
                                  fontSize: 12, color: Colors.grey.shade600)),
                        ],
                      )
                    : Row(
                        children: [
                          Expanded(
                            child: Text(
                              '$readyCount of ${_entries.length} ready to save',
                              style: TextStyle(
                                  fontSize: 12.5, color: Colors.grey.shade600),
                            ),
                          ),
                          ElevatedButton.icon(
                            onPressed: readyCount == 0 ? null : _saveAll,
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFF003087),
                              foregroundColor: Colors.white,
                              disabledBackgroundColor: Colors.grey.shade300,
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 18, vertical: 12),
                              shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10)),
                            ),
                            icon: const Icon(Icons.cloud_upload_rounded, size: 18),
                            label: Text('Save All ($readyCount)'),
                          ),
                        ],
                      ),
              ),
            ),
    );
  }

  Widget _buildEntryCard(int index, _PendingEntry entry) {
    final needsOffice = entry.categoryId == null;
    final needsName = entry.nameController.text.trim().isEmpty;
    return Opacity(
      opacity: entry.included ? 1 : 0.45,
      child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: (needsOffice || needsName)
                ? Colors.orange.withValues(alpha: 0.4)
                : Colors.grey.withValues(alpha: 0.15),
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.grey.withValues(alpha: 0.06),
              blurRadius: 6,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(_fileIcon(entry.file.name),
                    color: const Color(0xFF003087), size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '${entry.file.name} · ${_fileSize(entry.file.size)}',
                    style: TextStyle(fontSize: 11, color: Colors.grey.shade500),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Checkbox(
                  value: entry.included,
                  onChanged: (v) => setState(() => entry.included = v ?? true),
                  visualDensity: VisualDensity.compact,
                ),
                IconButton(
                  icon: Icon(Icons.close_rounded,
                      size: 18, color: Colors.red.shade300),
                  onPressed: () => _removeEntry(index),
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                ),
              ],
            ),
            const SizedBox(height: 10),
            TextField(
              controller: entry.nameController,
              onChanged: (_) => setState(() {}),
              style: const TextStyle(fontSize: 13.5),
              decoration: InputDecoration(
                labelText: 'Document Type Name',
                labelStyle: const TextStyle(fontSize: 12),
                isDense: true,
                filled: true,
                fillColor: Colors.grey.shade50,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: Colors.grey.shade300),
                ),
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              ),
            ),
            const SizedBox(height: 8),
            Container(
              decoration: BoxDecoration(
                color: Colors.grey.shade50,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.grey.shade300),
              ),
              child: DropdownButtonFormField<String>(
                initialValue: entry.categoryId,
                isExpanded: true,
                hint: const Text('Pick an office', style: TextStyle(fontSize: 12.5)),
                decoration: const InputDecoration(
                  border: InputBorder.none,
                  isDense: true,
                  contentPadding:
                      EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  prefixIcon: Icon(Icons.business_rounded,
                      color: Color(0xFF003087), size: 18),
                ),
                items: widget.categories
                    .map((c) => DropdownMenuItem(
                          value: c['id'] as String,
                          child: Row(
                            children: [
                              if (DepartmentLogos.avatar(c['name'],
                                      size: 16, logoUrl: c['logo_url'] as String?) !=
                                  null) ...[
                                DepartmentLogos.avatar(c['name'],
                                    size: 16, logoUrl: c['logo_url'] as String?)!,
                                const SizedBox(width: 6),
                              ],
                              Expanded(
                                child: Text(
                                    OfficeClusters.displayName(
                                        c['name'] as String?),
                                    style: const TextStyle(fontSize: 12.5),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis),
                              ),
                            ],
                          ),
                        ))
                    .toList(),
                onChanged: (v) => setState(() => entry.categoryId = v),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: entry.seriesController,
              style: const TextStyle(fontSize: 13),
              decoration: InputDecoration(
                labelText: 'Series (optional)',
                hintText: 'e.g. C-01. HUMAN RESOURCE — groups it under this section',
                labelStyle: const TextStyle(fontSize: 12),
                hintStyle: TextStyle(fontSize: 11.5, color: Colors.grey.shade400),
                isDense: true,
                filled: true,
                fillColor: Colors.grey.shade50,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: Colors.grey.shade300),
                ),
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  flex: 3,
                  child: TextField(
                    controller: entry.formCodeController,
                    style: const TextStyle(fontSize: 13),
                    decoration: InputDecoration(
                      labelText: 'Form Code (optional)',
                      hintText: 'e.g. F-AQA-LMS-039',
                      labelStyle: const TextStyle(fontSize: 12),
                      hintStyle:
                          TextStyle(fontSize: 11.5, color: Colors.grey.shade400),
                      isDense: true,
                      filled: true,
                      fillColor: Colors.grey.shade50,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                        borderSide: BorderSide(color: Colors.grey.shade300),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 10),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 2,
                  child: TextField(
                    controller: entry.revisionController,
                    keyboardType: TextInputType.number,
                    style: const TextStyle(fontSize: 13),
                    decoration: InputDecoration(
                      labelText: 'Revision',
                      labelStyle: const TextStyle(fontSize: 12),
                      isDense: true,
                      filled: true,
                      fillColor: Colors.grey.shade50,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                        borderSide: BorderSide(color: Colors.grey.shade300),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 10),
                    ),
                  ),
                ),
              ],
            ),
            const Padding(
              padding: EdgeInsets.only(top: 4, left: 2),
              child: Text(
                'Set the real current revision from the office\'s own '
                'repository — it does not have to start at 1.',
                style: TextStyle(fontSize: 10.5, color: Colors.grey),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
