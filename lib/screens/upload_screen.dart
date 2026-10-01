import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:path_provider/path_provider.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:printing/printing.dart';
import 'local_database.dart';
import 'sync_service.dart';
import 'activity_logger.dart';
import 'classification_rules.dart';
import 'document_code.dart';
import 'department_logos.dart';
import 'office_clusters.dart';

class UploadScreen extends StatefulWidget {
  final VoidCallback? onBack;

  // Set together (all four) when this upload is meant to REPLACE/UPDATE
  // an existing document rather than create a brand new one — e.g.
  // launched from All Documents' "Upload New Revision" action. When
  // set, the upload reuses the original document's control number and
  // office instead of generating a new code or re-classifying, only
  // accepts a single file, and is stamped "Rev N" against that
  // document. See scanner_screen.dart for the same idea on the camera
  // scan flow.
  final String? revisionRootId;
  final String? revisionDocumentCode;
  final String? revisionCategoryId;
  final int? revisionNumber;
  final String? revisionOfName;

  // Set true only for the DCO's (Super Admin's) own Upload tab — see
  // main_screen.dart. The DCO no longer files actual DOCUMENTS this way
  // (that's an office Admin/Staff account's job now, via this same
  // screen or scanner_screen.dart); instead, this flips the whole
  // screen into uploading TEMPLATES: each selected file becomes a new
  // row in `templates`, tied to an office, so that office's Admin/Staff
  // accounts immediately see it as a detectable document type — the
  // same effect as scanning it in via scanner_screen.dart's Template
  // mode, just for a file that's already digital instead of a paper
  // form needing OCR. Mutually exclusive with revision uploads (a
  // revision is always a real document, never a template).
  final bool isTemplateMode;

  const UploadScreen({
    super.key,
    this.onBack,
    this.revisionRootId,
    this.revisionDocumentCode,
    this.revisionCategoryId,
    this.revisionNumber,
    this.revisionOfName,
    this.isTemplateMode = false,
  });

  @override
  State<UploadScreen> createState() => _UploadScreenState();
}

class _UploadScreenState extends State<UploadScreen> {
  int _currentStep = 0;
  List<PlatformFile> _selectedFiles = [];
  List<TextEditingController> _nameControllers = [];
  String? _selectedCategoryId;
  List<Map<String, dynamic>> _categories = [];
  bool _isUploading = false;
  bool _isOnline = true;
  int _pendingCount = 0;
  int _uploadedCount = 0;

  bool get isRevision => widget.revisionRootId != null;

  bool get isTemplateMode => widget.isTemplateMode;

  // Same idea as scanner_screen.dart: an Admin/Staff account is tied
  // to one office (set by the DCO in Manage Users), so their uploads
  // skip classification entirely and file straight into it. Null for
  // the Super Admin/DCO and for any account with no office assigned
  // yet — both keep the normal Auto-classify dropdown.
  String? _myOfficeCategoryId;

  // The DCO's templates for this account's office — the classification
  // rule source once the office itself is already known. See
  // ClassificationRules.suggestTemplateId and scanner_screen.dart,
  // which does the same thing for scans.
  List<Map<String, dynamic>> _myTemplates = [];

  // EVERY office's templates, unscoped — used only for exact
  // footer-code matching (ClassificationRules.classifyDocument), which
  // is safe across offices since the code itself already encodes which
  // office/division a form belongs to. See scanner_screen.dart, which
  // does the same thing for OCR'd scans; here it mainly helps when a
  // file's name happens to carry the printed code (e.g. a PDF saved as
  // "F-ADF-HRM-015 Training Design.pdf").
  List<Map<String, dynamic>> _allTemplates = [];

  bool get hasFixedOffice => !isRevision && _myOfficeCategoryId != null;

  String? get _myOfficeName {
    if (_myOfficeCategoryId == null) return null;
    final match = _categories.firstWhere(
      (c) => c['id'] == _myOfficeCategoryId,
      orElse: () => const {},
    );
    return OfficeClusters.displayName(match['name'] as String?);
  }

  @override
  void initState() {
    super.initState();
    if (isRevision) {
      _selectedCategoryId = widget.revisionCategoryId;
    }
    _loadCategories();
    _loadMyOffice();
    _loadAllTemplates();
    _checkStatus();
  }

  Future<void> _loadMyOffice() async {
    try {
      final userId = Supabase.instance.client.auth.currentUser?.id;
      if (userId == null) return;
      final row = await Supabase.instance.client
          .from('users')
          .select('category_id')
          .eq('id', userId)
          .single();
      if (!mounted) return;
      setState(() {
        _myOfficeCategoryId = row['category_id']?.toString();
        if (hasFixedOffice) {
          _selectedCategoryId = _myOfficeCategoryId;
        }
      });
      if (hasFixedOffice) {
        await _loadMyTemplates(_myOfficeCategoryId!);
      }
    } catch (e) {
      debugPrint('Error loading office: $e');
    }
  }

  Future<void> _loadMyTemplates(String categoryId) async {
    try {
      final rows = await Supabase.instance.client
          .from('templates')
          .select()
          .eq('category_id', categoryId);
      if (!mounted) return;
      setState(() => _myTemplates = List<Map<String, dynamic>>.from(rows));
    } catch (e) {
      debugPrint('Error loading templates: $e');
    }
  }

  Future<void> _loadAllTemplates() async {
    try {
      final online = await SyncService.instance.isOnline();
      if (!online) return;
      final rows = await Supabase.instance.client.from('templates').select();
      if (!mounted) return;
      setState(() => _allTemplates = List<Map<String, dynamic>>.from(rows));
    } catch (e) {
      debugPrint('Error loading all templates: $e');
    }
  }

  @override
  void dispose() {
    for (final c in _nameControllers) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _checkStatus() async {
    final online = await SyncService.instance.isOnline();
    final pending = await LocalDatabase.instance.pendingCount();
    if (mounted) {
      setState(() {
        _isOnline = online;
        _pendingCount = pending;
      });
    }

    // Auto sync if online and has pending
    if (online && pending > 0) {
      _syncNow();
    }
  }

  Future<void> _loadCategories() async {
    try {
      final online = await SyncService.instance.isOnline();
      if (!online) return;
      final response = await Supabase.instance.client
          .from('categories')
          .select()
          .order('name');
      if (mounted) {
        setState(() {
          _categories = List<Map<String, dynamic>>.from(response);
        });
      }
    } catch (e) {
      debugPrint('Error: $e');
    }
  }

  Future<void> _syncNow() async {
    _showSnack('Syncing offline documents...', Colors.blue);
    final result = await SyncService.instance.syncPendingUploads();
    final pending = await LocalDatabase.instance.pendingCount();
    if (mounted) {
      setState(() => _pendingCount = pending);
      if (result.success > 0) {
        _showSnack(
            '${result.success} document(s) synced successfully!',
            Colors.green);
      }
    }
  }

  Future<void> _pickFiles() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: [
          'pdf',
          'doc',
          'docx',
          'xls',
          'xlsx',
          'csv',
          'jpg',
          'jpeg',
          'png',
          'txt'
        ],
        // A revision replaces one specific document, so only one file
        // is ever accepted — never a batch — when this upload is
        // wired to an existing document via widget.revisionRootId.
        allowMultiple: !isRevision,
      );
      if (result != null && result.files.isNotEmpty) {
        setState(() {
          final files =
              isRevision ? [result.files.first] : result.files;
          if (isRevision) {
            // Replace rather than append — a revision upload only
            // ever has one slot.
            for (final c in _nameControllers) {
              c.dispose();
            }
            _selectedFiles = [];
            _nameControllers = [];
          }
          for (final file in files) {
            _selectedFiles.add(file);
            _nameControllers.add(TextEditingController(
                text: file.name.replaceAll(RegExp(r'\.[^.]+$'), '')));
          }
        });
      }
    } catch (e) {
      _showSnack('Error picking files: $e', Colors.red);
    }
  }

  void _removeFile(int index) {
    setState(() {
      _nameControllers[index].dispose();
      _nameControllers.removeAt(index);
      _selectedFiles.removeAt(index);
    });
  }

  // Keeps _selectedFiles and _nameControllers in lockstep when the user
  // drags a slot to a new position, so a file's typed-in name (and its
  // eventual upload order) always follows the file itself.
  void _onReorderFiles(int oldIndex, int newIndex) {
    setState(() {
      if (newIndex > oldIndex) newIndex -= 1;
      final file = _selectedFiles.removeAt(oldIndex);
      _selectedFiles.insert(newIndex, file);
      final controller = _nameControllers.removeAt(oldIndex);
      _nameControllers.insert(newIndex, controller);
    });
  }

  Future<void> _uploadAllDocuments() async {
    if (_selectedFiles.isEmpty) return;
    final total = _selectedFiles.length;

    final online = await SyncService.instance.isOnline();

    // Revisions must reach Supabase directly — the offline queue only
    // knows how to create brand-new documents (it has no column for
    // which document a queued upload would revise), so a revision
    // started with no connection would silently turn into an
    // unrelated new document once it eventually synced. Safer to ask
    // the user to reconnect than to let that happen.
    if (isRevision && !online) {
      _showSnack(
        'No internet connection — uploading a revision needs to reach the cloud directly. Please try again once you\'re online.',
        Colors.red,
      );
      return;
    }

    // Templates have nowhere to queue offline — the local pending-
    // upload store (and SyncService) only know how to push brand-new
    // DOCUMENTS to Supabase later, not template rows. Rather than
    // silently dropping (or mis-filing) a queued "template", ask the
    // DCO to reconnect first.
    if (isTemplateMode && !online) {
      _showSnack(
        'No internet connection — templates need to reach the cloud directly. Please try again once you\'re online.',
        Colors.red,
      );
      return;
    }

    setState(() {
      _isUploading = true;
      _uploadedCount = 0;
    });

    int successCount = 0;
    // Test Case 9: when classification finds no matching office (see the
    // guards added to _uploadOneOnline/_uploadOneOffline above), that
    // file must stay right where the uploader can fix it — not vanish
    // along with the rest of the form. These track which slots failed
    // and why, so the form can keep just those files selected and tell
    // the uploader specifically what to do next.
    final failedIndexes = <int>[];
    final failureMessages = <String>[];

    for (int i = 0; i < total; i++) {
      try {
        if (online) {
          await _uploadOneOnline(_selectedFiles[i], _nameControllers[i].text, i);
        } else {
          await _uploadOneOffline(_selectedFiles[i], _nameControllers[i].text, i);
        }
        successCount++;
      } catch (e) {
        debugPrint('Upload failed for ${_selectedFiles[i].name}: $e');
        failedIndexes.add(i);
        failureMessages.add(e.toString().replaceFirst('Exception: ', ''));
      }
      if (mounted) setState(() => _uploadedCount = i + 1);
    }

    if (!online) {
      final pending = await LocalDatabase.instance.pendingCount();
      if (mounted) setState(() => _pendingCount = pending);
    }

    if (failedIndexes.isEmpty) {
      _resetForm();
    } else if (mounted) {
      // Keep only the failed files/names selected, drop the rest (they
      // already made it in), and land back on the Category step so the
      // uploader can immediately pick an office for what's left.
      setState(() {
        final keptFiles = <PlatformFile>[];
        final keptControllers = <TextEditingController>[];
        for (int i = 0; i < total; i++) {
          if (failedIndexes.contains(i)) {
            keptFiles.add(_selectedFiles[i]);
            keptControllers.add(_nameControllers[i]);
          } else {
            _nameControllers[i].dispose();
          }
        }
        _selectedFiles = keptFiles;
        _nameControllers = keptControllers;
        _isUploading = false;
        _uploadedCount = 0;
        _currentStep = 2;
      });
    }

    final noun = isTemplateMode ? 'template' : 'document';
    if (failedIndexes.isEmpty) {
      _showSnack(
        online
            ? '$successCount $noun(s) uploaded successfully!'
            : '$successCount $noun(s) saved offline — will upload when internet is available.',
        online ? Colors.green : Colors.orange,
      );
    } else {
      final reason = failureMessages.first;
      _showSnack(
        successCount == 0
            ? reason
            : '$successCount of $total $noun(s) ${online ? 'uploaded' : 'saved offline'}. $reason',
        Colors.orange,
      );
    }
  }

  // Reads whatever printed footer/code/keywords actually sit inside an
  // uploaded file — the piece Upload was missing before. scanner_screen.dart
  // already runs the exact same ML Kit recognizer over a fresh camera
  // capture; this applies it to a file that's already digital instead,
  // so classification below isn't limited to just the file's name or
  // whatever was typed in "Name It". PDFs are rasterized to an image
  // first (ML Kit only reads pixels, not PDF text) — just the first
  // page, since a BISU form's footer code is always on page 1 and OCR-
  // ing an entire multi-page PDF would slow every upload down for no
  // real gain. Anything else (docx, txt, ...) isn't image-based, so
  // there's nothing here to OCR — it simply falls back to name-based
  // matching, same as before this existed. Any failure here (corrupt
  // file, unsupported format, OCR error) is swallowed on purpose: OCR is
  // a bonus signal for classification, never a requirement for the
  // upload to succeed.
  Future<String> _extractTextFromFile(PlatformFile file, Uint8List bytes) async {
    final ext = (file.extension ?? '').toLowerCase();
    String? imagePath;
    var ownsFile = false;
    try {
      if (ext == 'jpg' || ext == 'jpeg' || ext == 'png') {
        if (file.path != null) {
          imagePath = file.path;
        } else {
          final tempDir = await getTemporaryDirectory();
          final tempFile = File(
              '${tempDir.path}/ocr_${DateTime.now().millisecondsSinceEpoch}.$ext');
          await tempFile.writeAsBytes(bytes);
          imagePath = tempFile.path;
          ownsFile = true;
        }
      } else if (ext == 'pdf') {
        final tempDir = await getTemporaryDirectory();
        final pages = Printing.raster(bytes, pages: const [0], dpi: 150);
        final page = await pages.first;
        final pngBytes = await page.toPng();
        final tempFile = File(
            '${tempDir.path}/ocr_${DateTime.now().millisecondsSinceEpoch}.png');
        await tempFile.writeAsBytes(pngBytes);
        imagePath = tempFile.path;
        ownsFile = true;
      } else {
        return '';
      }

      final recognizer = TextRecognizer(script: TextRecognitionScript.latin);
      final result =
          await recognizer.processImage(InputImage.fromFilePath(imagePath!));
      await recognizer.close();
      return result.text;
    } catch (_) {
      return '';
    } finally {
      // Only ever delete a scratch file this method created itself —
      // never the caller's own picked file (file.path), which other
      // code in this same upload may still need to read.
      if (ownsFile && imagePath != null) {
        try {
          await File(imagePath).delete();
        } catch (_) {}
      }
    }
  }

  Future<void> _uploadOneOnline(
      PlatformFile file, String customName, int seq) async {
    final supabase = Supabase.instance.client;
    final userId = supabase.auth.currentUser!.id;
    final fileName =
        '${DateTime.now().millisecondsSinceEpoch}_${seq}_${file.name}';
    final ext = file.extension ?? 'pdf';
    final contentType = _getContentType(ext);

    Uint8List bytes;
    if (file.bytes != null) {
      bytes = file.bytes!;
    } else if (file.path != null) {
      bytes = await File(file.path!).readAsBytes();
    } else {
      throw Exception('Cannot read file');
    }

    // Template uploads land in their own storage folder, same
    // convention as scanner_screen.dart's _uploadAsTemplate(), so
    // template reference files don't mix in with filed documents.
    final storagePath =
        '$userId/${isTemplateMode ? 'templates' : 'documents'}/$fileName';
    await supabase.storage.from('documents').uploadBinary(
      storagePath,
      bytes,
      fileOptions: FileOptions(contentType: contentType),
    );

    final publicUrl =
        supabase.storage.from('documents').getPublicUrl(storagePath);
    final trimmedName = customName.trim();

    // Reads the file's own printed footer/code (see _extractTextFromFile
    // above) so classification below isn't limited to just the name
    // typed in "Name It" or the raw filename — this is what actually
    // makes Test Case 9's footer-code-first matching work for a photo
    // or PDF whose filename carries no useful information at all (e.g.
    // "Messenger_creation_....jpg").
    final ocrText = await _extractTextFromFile(file, bytes);

    // Classification is footer-code-first (see
    // ClassificationRules.classifyDocument / document_code_parser.dart):
    // if this file's OCR'd content or name happens to carry a printed
    // BISU code (e.g. "F-ADF-HRM-015"), that's used directly; otherwise
    // this falls back to keyword matching against whichever of OCR text,
    // typed name, or filename is available — same idea as
    // scanner_screen.dart's OCR'd-text matching, just also considering
    // the name/filename here since an uploaded file (unlike a fresh
    // camera capture) often has a meaningful one. The Document Control
    // Officer can still recategorize anything afterward.
    //
    // A revision skips all of this: it always reuses the original
    // document's office and control number instead (see isRevision).
    // An Admin/Staff account tied to one office (hasFixedOffice) still
    // always files into their own office, code or no code — see
    // scanner_screen.dart's identical rule for why.
    final classifyText =
        '${trimmedName.isNotEmpty ? trimmedName : file.name} ${file.name} $ocrText';
    final classification = ClassificationRules.classifyDocument(
      classifyText,
      _categories,
      allTemplates: _allTemplates,
      officeTemplates: _myTemplates,
    );

    // Template mode (the DCO's own Upload tab — see the class-level
    // doc comment on isTemplateMode): this file isn't a document being
    // filed anywhere, it's a TEMPLATE being defined for an office —
    // e.g. she uploads the office's own blank "Enrollment Form.docx"
    // once, and it immediately becomes something that office's
    // Admin/Staff accounts can be auto-matched against. No document
    // control number, no revision, no retention date — same as
    // scanner_screen.dart's own _uploadAsTemplate(), just for a file
    // that's already digital instead of a scanned paper form.
    if (isTemplateMode) {
      final categoryId = _selectedCategoryId ?? classification.categoryId;
      if (categoryId == null) {
        throw Exception(
            'Could not detect an office for "$trimmedName" — pick one '
            'manually instead of Auto-classify, or rename the file so it '
            'matches an office (or carries its own form code).');
      }
      await supabase.from('templates').insert({
        'category_id': categoryId,
        'name': trimmedName.isNotEmpty ? trimmedName : file.name,
        'keywords': '',
        if (classification.divisionLabel != null)
          'series_label': classification.divisionLabel,
        if (classification.matchedCode != null)
          'form_code': classification.matchedCode,
        'file_url': publicUrl,
        'file_name': fileName,
        'created_by': userId,
      });
      await ActivityLogger.log(
          'Uploaded template: ${trimmedName.isNotEmpty ? trimmedName : file.name}');
      return;
    }

    final resolvedCategoryId = isRevision
        ? widget.revisionCategoryId
        : (hasFixedOffice ? _myOfficeCategoryId : (_selectedCategoryId ?? classification.categoryId));

    // Test Case 9: a document that matches no office by code or keyword
    // must never be filed away silently under a fallback "Uncategorized"
    // bucket — it needs a human to say where it belongs. This can only
    // happen when nothing already pins the office (Auto-classify was
    // left selected and nothing matched); a revision always reuses its
    // original document's office and a fixed-office account always
    // files into its own office, so neither of those ever lands here.
    // Throwing here (before anything is written to `documents`) leaves
    // the office genuinely unassigned rather than guessed, and surfaces
    // back up through _uploadAllDocuments's per-file catch so the
    // uploader is prompted to pick a category manually and try again.
    if (resolvedCategoryId == null) {
      throw Exception(
          'Couldn\'t detect an office for "${trimmedName.isNotEmpty ? trimmedName : file.name}" '
          '— pick one from the Office Category dropdown instead of Auto-classify.');
    }

    // Second-stage: which specific template/type this is. A code-based
    // match is trusted even for an Admin/Staff account's fixed office
    // only when that code's own cluster agrees with the office this
    // upload is actually being filed into — otherwise it's discarded
    // and classification falls back to keyword matching within this
    // account's own templates (_myTemplates), exactly as before.
    //
    // Resolved before the control-number/office lookups below so a
    // missing template can stop a fixed-office upload before a control
    // number is even issued for it — see the check right after.
    Map<String, dynamic>? matchedTemplate;
    if (!isRevision) {
      final codeMatchUsable = classification.isCodeMatch &&
          (!hasFixedOffice || classification.categoryId == resolvedCategoryId);
      if (codeMatchUsable && classification.templateId != null) {
        matchedTemplate = _allTemplates.firstWhere(
            (t) => t['id'] == classification.templateId,
            orElse: () => const {});
      } else if (hasFixedOffice) {
        final templateId =
            ClassificationRules.suggestTemplateId(classifyText, _myTemplates);
        matchedTemplate = templateId != null
            ? _myTemplates.firstWhere((t) => t['id'] == templateId,
                orElse: () => const {})
            : null;
      }
    }
    final resolvedTemplate = matchedTemplate ?? const {};
    final resolvedTemplateId = resolvedTemplate['id']?.toString();

    // An Admin/Staff account's office is already fixed, so the part
    // that actually needs to come from the file is WHICH document type
    // this is — that's what the footer code (or, failing that, a
    // keyword match against this office's own templates) is for. If
    // neither matched anything, this file can't be tied to any known
    // document, so it's declined here instead of filed with no type.
    // The DCO isn't held to this (she isn't working from one office's
    // fixed set of pre-registered templates), so this only applies when
    // hasFixedOffice.
    if (hasFixedOffice && !isRevision && resolvedTemplateId == null) {
      throw Exception(
          'The code in "${trimmedName.isNotEmpty ? trimmedName : file.name}" couldn\'t be '
          'matched to any of your office\'s registered document types. Make '
          'sure the file carries a recognizable footer/code, or ask the DCO '
          'to register this as a template first.');
    }

    final resolvedCategory = _categories.firstWhere(
      (c) => c['id'] == resolvedCategoryId,
      orElse: () => const {'name': 'Uncategorized'},
    );
    final officeName = resolvedCategory['name'] as String? ?? 'Uncategorized';
    // Same Document Control Number scheme used by the scanner (e.g.
    // "CCIS-2026-0001"), so every document — scanned or uploaded — is
    // trackable the same way. This only stores the code; it isn't
    // burned into the uploaded file itself since it can be any format
    // the user picked, not one we generate.
    final documentCode =
        isRevision ? widget.revisionDocumentCode : await DocumentCode.next(officeName);
    final revisionNumber = isRevision ? (widget.revisionNumber ?? 2) : 1;

    // Retention period varies per office/category (set in the Office
    // Categories screen) instead of a flat 5 years for every document.
    // A matched template can override the office default — this is
    // what actually ties classification to retention notification.
    // Computed and stored explicitly now, at upload time, so changing
    // a category's or template's retention period later never moves an
    // already-set expiry date for documents already uploaded.
    final templateRetentionRaw = resolvedTemplate['retention_years'];
    final retentionYearsRaw =
        templateRetentionRaw ?? resolvedCategory['retention_years'];
    final retentionYears = retentionYearsRaw is int
        ? retentionYearsRaw
        : int.tryParse(retentionYearsRaw?.toString() ?? '') ?? 5;
    final retentionDate = DateTime.now()
        .add(Duration(days: 365 * retentionYears))
        .toIso8601String();

    final inserted = await supabase.from('documents').insert({
      'name': trimmedName.isNotEmpty ? trimmedName : file.name,
      'file_name':
          trimmedName.isNotEmpty ? '$trimmedName.$ext' : fileName,
      'file_url': publicUrl,
      'file_type': ext,
      'file_size': bytes.length,
      'uploaded_by': userId,
      'status': 'pending',
      'category_id': resolvedCategoryId,
      'template_id': ?resolvedTemplateId,
      'document_code': ?documentCode,
      'retention_date': retentionDate,
      'upload_date': DateTime.now().toIso8601String(),
      'created_at': DateTime.now().toIso8601String(),
      if (isRevision) 'parent_document_id': widget.revisionRootId,
      'revision_number': revisionNumber,
    }).select().single();

    await ActivityLogger.log('Uploaded document',
        documentId: inserted['id']?.toString());
  }

  Future<void> _uploadOneOffline(
      PlatformFile file, String customName, int seq) async {
    final supabase = Supabase.instance.client;
    final userId = supabase.auth.currentUser?.id ?? 'offline_user';
    final ext = file.extension ?? 'pdf';
    final fileName =
        '${DateTime.now().millisecondsSinceEpoch}_${seq}_${file.name}';

    // Save file to local storage
    final appDir = await getApplicationDocumentsDirectory();
    final localPath = '${appDir.path}/offline_uploads/$fileName';
    final localDir = Directory('${appDir.path}/offline_uploads');
    if (!await localDir.exists()) {
      await localDir.create(recursive: true);
    }

    Uint8List bytes;
    if (file.bytes != null) {
      bytes = file.bytes!;
      await File(localPath).writeAsBytes(bytes);
    } else if (file.path != null) {
      bytes = await File(file.path!).readAsBytes();
      await File(file.path!).copy(localPath);
    } else {
      throw Exception('Cannot read file');
    }

    final trimmedName = customName.trim();
    // Reads the file's own printed footer/code — same as
    // _uploadOneOnline above — so office detection here isn't limited
    // to just the typed name/filename either. ML Kit runs entirely
    // on-device, so this works fine with no internet connection.
    final ocrText = await _extractTextFromFile(file, bytes);
    // Footer-code-first here too (see _uploadOneOnline above) — offline
    // uploads skip template matching entirely (it's simply resolved
    // later, online, when SyncService actually pushes this to
    // Supabase), but the office/category itself is worth getting right
    // immediately so the RIGHT retention period is remembered below.
    final resolvedCategoryId = _selectedCategoryId ??
        ClassificationRules.classifyDocument(
          '${trimmedName.isNotEmpty ? trimmedName : file.name} ${file.name} $ocrText',
          _categories,
        ).categoryId;

    // Test Case 9, offline variant: same rule as _uploadOneOnline — an
    // unmatched document is never queued under a guessed/empty office.
    // Better to make the uploader pick a category now (they still have
    // the file in front of them) than to queue something that would
    // need correcting later once it reaches Supabase.
    if (resolvedCategoryId == null) {
      throw Exception(
          'Couldn\'t detect an office for "${trimmedName.isNotEmpty ? trimmedName : file.name}" '
          '— pick one from the Office Category dropdown instead of Auto-classify.');
    }

    // Remembered now (while the category list is in memory offline) so
    // that whenever this queued upload eventually gets pushed to
    // Supabase, its retention_date can be computed using the SAME
    // office retention period that was in effect at scan time — not
    // whatever the category's setting happens to be later, when it
    // finally gets a connection.
    final resolvedCategory = _categories.firstWhere(
      (c) => c['id'] == resolvedCategoryId,
      orElse: () => const {'retention_years': 5},
    );
    final retentionYearsRaw = resolvedCategory['retention_years'];
    final retentionYears = retentionYearsRaw is int
        ? retentionYearsRaw
        : int.tryParse(retentionYearsRaw?.toString() ?? '') ?? 5;

    // Save to local DB
    await LocalDatabase.instance.savePendingUpload({
      'file_name':
          trimmedName.isNotEmpty ? '$trimmedName.$ext' : fileName,
      'file_path': localPath,
      'file_type': ext,
      'file_size': file.size,
      'category_id': resolvedCategoryId,
      'retention_years': retentionYears,
      'uploaded_by': userId,
      'upload_date': DateTime.now().toIso8601String(),
      'created_at': DateTime.now().toIso8601String(),
      'synced': 0,
    });
  }

  void _resetForm() {
    if (mounted) {
      setState(() {
        for (final c in _nameControllers) {
          c.dispose();
        }
        _selectedFiles = [];
        _nameControllers = [];
        _selectedCategoryId = null;
        _currentStep = 0;
        _isUploading = false;
        _uploadedCount = 0;
      });
    }
  }

  String _getContentType(String ext) {
    switch (ext.toLowerCase()) {
      case 'pdf': return 'application/pdf';
      case 'jpg': case 'jpeg': return 'image/jpeg';
      case 'png': return 'image/png';
      case 'txt': return 'text/plain';
      case 'docx': return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
      default: return 'application/octet-stream';
    }
  }

  IconData _iconForExt(String? ext) {
    switch ((ext ?? '').toLowerCase()) {
      case 'pdf': return Icons.picture_as_pdf_rounded;
      case 'doc':
      case 'docx': return Icons.description_rounded;
      case 'jpg':
      case 'jpeg':
      case 'png': return Icons.image_rounded;
      case 'txt': return Icons.text_snippet_rounded;
      default: return Icons.insert_drive_file_rounded;
    }
  }

  void _showSnack(String msg, Color color) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: color,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10)),
    ));
  }

  String _formatSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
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
                Positioned(bottom: 0, left: 0, right: 0,
                    child: Container(
                        height: 3, color: const Color(0xFFFFD700))),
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
                                  width: 32, height: 32,
                                  fit: BoxFit.cover),
                            ),
                            const SizedBox(width: 10),
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text('BISU Balilihan Campus',
                                    style: TextStyle(
                                        fontSize: 10,
                                        color: Color(0xFFFFD700),
                                        fontWeight: FontWeight.w700)),
                                Text(
                                    isRevision
                                        ? 'Upload New Revision'
                                        : isTemplateMode
                                            ? 'Add Template'
                                            : 'Upload Document',
                                    style: const TextStyle(
                                        fontSize: 15,
                                        color: Colors.white,
                                        fontWeight: FontWeight.bold)),
                              ],
                            ),
                            const Spacer(),
                            // Connection status badge
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 4),
                              decoration: BoxDecoration(
                                color: _isOnline
                                    ? Colors.green.withValues(alpha: 0.2)
                                    : Colors.red.withValues(alpha: 0.2),
                                borderRadius: BorderRadius.circular(20),
                                border: Border.all(
                                  color: _isOnline
                                      ? Colors.green.withValues(alpha: 0.5)
                                      : Colors.red.withValues(alpha: 0.5),
                                ),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    _isOnline
                                        ? Icons.wifi_rounded
                                        : Icons.wifi_off_rounded,
                                    color: _isOnline
                                        ? Colors.green
                                        : Colors.red,
                                    size: 12,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    _isOnline ? 'Online' : 'Offline',
                                    style: TextStyle(
                                      color: _isOnline
                                          ? Colors.green
                                          : Colors.red,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),

          // Revision context banner — mirrors the one shown in the
          // scanner's editor for the same scenario, so the user always
          // sees which document this replaces and that it keeps the
          // same office/control number rather than becoming a new one.
          if (isRevision)
            Container(
              color: const Color(0xFF00695C).withValues(alpha: 0.08),
              padding:
                  const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              child: Row(
                children: [
                  const Icon(Icons.difference_outlined,
                      color: Color(0xFF00695C), size: 16),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'This will be saved as Rev ${widget.revisionNumber ?? 2} of '
                      '"${widget.revisionOfName ?? 'the original document'}" '
                      '(${widget.revisionDocumentCode ?? ''}) — same office and '
                      'control number, not a new document.',
                      style: const TextStyle(
                          fontSize: 11,
                          color: Color(0xFF00695C),
                          height: 1.3),
                    ),
                  ),
                ],
              ),
            ),

          // Offline banner + pending sync
          if (!_isOnline)
            Container(
              color: Colors.orange.shade50,
              padding: const EdgeInsets.symmetric(
                  horizontal: 16, vertical: 10),
              child: Row(
                children: [
                  const Icon(Icons.wifi_off_rounded,
                      color: Colors.orange, size: 16),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'Offline Mode — Documents will be saved locally and uploaded when internet is available.',
                      style: TextStyle(
                          fontSize: 11,
                          color: Colors.orange,
                          height: 1.3),
                    ),
                  ),
                ],
              ),
            ),

          if (_pendingCount > 0)
            GestureDetector(
              onTap: _isOnline ? _syncNow : null,
              child: Container(
                color: Colors.blue.shade50,
                padding: const EdgeInsets.symmetric(
                    horizontal: 16, vertical: 10),
                child: Row(
                  children: [
                    const Icon(Icons.cloud_upload_rounded,
                        color: Colors.blue, size: 16),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '$_pendingCount document(s) waiting to be uploaded to cloud.',
                        style: const TextStyle(
                            fontSize: 11,
                            color: Colors.blue,
                            height: 1.3),
                      ),
                    ),
                    if (_isOnline)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: Colors.blue,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: const Text('Sync Now',
                            style: TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                                fontWeight: FontWeight.w600)),
                      ),
                  ],
                ),
              ),
            ),

          // Steps
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Column(
                children: [
                  // Step indicators
                  Row(
                    children: [
                      _stepIndicator(1, 'Select Files', _currentStep >= 0),
                      _stepLine(_currentStep >= 1),
                      _stepIndicator(2, 'Name It', _currentStep >= 1),
                      _stepLine(_currentStep >= 2),
                      _stepIndicator(3, 'Category', _currentStep >= 2),
                    ],
                  ),
                  const SizedBox(height: 24),

                  // Step 1: Select Files (multiple)
                  if (_currentStep == 0) ...[
                    _stepCard(
                      '1',
                      'Select Documents',
                      'Choose one or more files from your device',
                      Icons.folder_open_rounded,
                      child: Column(
                        children: [
                          if (_selectedFiles.isEmpty)
                            GestureDetector(
                              onTap: _pickFiles,
                              child: Container(
                                width: double.infinity,
                                padding: const EdgeInsets.all(32),
                                decoration: BoxDecoration(
                                  border: Border.all(
                                    color: const Color(0xFF003087)
                                        .withValues(alpha: 0.3),
                                    style: BorderStyle.solid,
                                    width: 2,
                                  ),
                                  borderRadius: BorderRadius.circular(16),
                                  color: const Color(0xFF003087)
                                      .withValues(alpha: 0.04),
                                ),
                                child: Column(
                                  children: [
                                    Icon(Icons.cloud_upload_outlined,
                                        size: 48,
                                        color: const Color(0xFF003087)
                                            .withValues(alpha: 0.4)),
                                    const SizedBox(height: 12),
                                    const Text('Tap to browse files',
                                        style: TextStyle(
                                          fontSize: 15,
                                          color: Color(0xFF003087),
                                          fontWeight: FontWeight.w600,
                                        )),
                                    const SizedBox(height: 4),
                                    Text(
                                      'PDF, DOCX, JPG, PNG, TXT · select multiple at once',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                          fontSize: 12,
                                          color: Colors.grey.shade500),
                                    ),
                                  ],
                                ),
                              ),
                            )
                          else ...[
                            SizedBox(
                              height: 132,
                              child: ReorderableListView(
                                scrollDirection: Axis.horizontal,
                                buildDefaultDragHandles: false,
                                onReorder: _onReorderFiles,
                                children: [
                                  for (int i = 0;
                                      i < _selectedFiles.length;
                                      i++)
                                    ReorderableDragStartListener(
                                      key: ValueKey(_selectedFiles[i]),
                                      index: i,
                                      child: Padding(
                                        padding: const EdgeInsets.only(
                                            right: 12),
                                        child: _fileSlot(i),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            if (!isRevision) ...[
                              const SizedBox(height: 6),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(Icons.drag_indicator_rounded,
                                      size: 14, color: Colors.grey.shade400),
                                  const SizedBox(width: 4),
                                  Text(
                                    'Hold and drag a file to reorder it',
                                    style: TextStyle(
                                        fontSize: 11,
                                        color: Colors.grey.shade500),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 14),
                              Align(
                                alignment: Alignment.centerLeft,
                                child: _addMoreTile(),
                              ),
                            ],
                            const SizedBox(height: 20),
                            SizedBox(
                              width: double.infinity,
                              child: ElevatedButton(
                                onPressed: () =>
                                    setState(() => _currentStep = 1),
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: const Color(0xFF003087),
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(
                                      vertical: 14),
                                  shape: RoundedRectangleBorder(
                                      borderRadius:
                                          BorderRadius.circular(12)),
                                ),
                                child: Text(
                                    'Continue with ${_selectedFiles.length} file${_selectedFiles.length > 1 ? 's' : ''}'),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],

                  // Step 2: Name It (per file)
                  if (_currentStep == 1) ...[
                    _stepCard(
                      '2',
                      'Name Your Documents',
                      'Review and rename each file before uploading',
                      Icons.edit_rounded,
                      child: Column(
                        children: [
                          ..._selectedFiles.asMap().entries.map((entry) {
                            final index = entry.key;
                            final file = entry.value;
                            return Container(
                              margin: const EdgeInsets.only(bottom: 12),
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: Colors.grey.shade50,
                                borderRadius: BorderRadius.circular(12),
                                border:
                                    Border.all(color: Colors.grey.shade200),
                              ),
                              child: Row(
                                children: [
                                  Container(
                                    padding: const EdgeInsets.all(8),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF003087)
                                          .withValues(alpha: 0.1),
                                      borderRadius:
                                          BorderRadius.circular(8),
                                    ),
                                    child: Icon(
                                        _iconForExt(file.extension),
                                        color: const Color(0xFF003087),
                                        size: 18),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        TextField(
                                          controller:
                                              _nameControllers[index],
                                          style: const TextStyle(
                                              fontSize: 13,
                                              fontWeight:
                                                  FontWeight.w600),
                                          decoration: InputDecoration(
                                            isDense: true,
                                            border: InputBorder.none,
                                            hintText: isTemplateMode
                                                ? 'Template name (e.g. Enrollment Form)'
                                                : 'Document name',
                                          ),
                                        ),
                                        Text(_formatSize(file.size),
                                            style: TextStyle(
                                                fontSize: 10,
                                                color: Colors
                                                    .grey.shade500)),
                                      ],
                                    ),
                                  ),
                                  GestureDetector(
                                    onTap: () => _removeFile(index),
                                    child: Icon(Icons.close_rounded,
                                        size: 18,
                                        color: Colors.red.shade300),
                                  ),
                                ],
                              ),
                            );
                          }),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                child: OutlinedButton(
                                  onPressed: () =>
                                      setState(() => _currentStep = 0),
                                  style: OutlinedButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                        vertical: 14),
                                    shape: RoundedRectangleBorder(
                                        borderRadius:
                                            BorderRadius.circular(12)),
                                  ),
                                  child: const Text('Back'),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                flex: 2,
                                child: ElevatedButton(
                                  onPressed: _selectedFiles.isEmpty
                                      ? null
                                      : () =>
                                          setState(() => _currentStep = 2),
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor:
                                        const Color(0xFF003087),
                                    foregroundColor: Colors.white,
                                    padding: const EdgeInsets.symmetric(
                                        vertical: 14),
                                    shape: RoundedRectangleBorder(
                                        borderRadius:
                                            BorderRadius.circular(12)),
                                  ),
                                  child: const Text('Continue'),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],

                  // Step 3: Category + Upload All
                  if (_currentStep == 2) ...[
                    _stepCard(
                      '3',
                      (isRevision || hasFixedOffice)
                          ? 'Office Category (fixed)'
                          : 'Office Category',
                      isRevision
                          ? 'Locked to the document being revised'
                          : hasFixedOffice
                              ? 'Locked to your assigned office'
                              : 'Select or auto-classify — applies to all files',
                      Icons.folder_special_rounded,
                      child: Column(
                        children: [
                          if (isRevision || hasFixedOffice)
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(14),
                              decoration: BoxDecoration(
                                color: const Color(0xFF00695C)
                                    .withValues(alpha: 0.08),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                    color: const Color(0xFF00695C)
                                        .withValues(alpha: 0.3)),
                              ),
                              child: Row(
                                children: [
                                  const Icon(Icons.lock_outline_rounded,
                                      color: Color(0xFF00695C), size: 18),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Text(
                                      isRevision
                                          ? (widget.revisionDocumentCode != null
                                              ? 'Keeps the same office and control number: ${widget.revisionDocumentCode}'
                                              : 'Keeps the same office and control number as the original.')
                                          : 'This will be filed under your office: ${_myOfficeName ?? ''}',
                                      style: const TextStyle(
                                          fontSize: 12,
                                          color: Color(0xFF00695C),
                                          fontWeight: FontWeight.w600),
                                    ),
                                  ),
                                ],
                              ),
                            )
                          else
                            Container(
                              decoration: BoxDecoration(
                                color: Colors.grey.shade50,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                    color: Colors.grey.shade300),
                              ),
                              child: DropdownButtonFormField<String>(
                                initialValue: _selectedCategoryId,
                                isExpanded: true,
                                decoration: const InputDecoration(
                                  border: InputBorder.none,
                                  contentPadding: EdgeInsets.symmetric(
                                      horizontal: 16, vertical: 14),
                                  prefixIcon: Icon(
                                      Icons.folder_special_rounded,
                                      color: Color(0xFF003087), size: 20),
                                ),
                                hint: Text(!_isOnline
                                    ? 'Select category (offline)'
                                    : isTemplateMode
                                        ? 'Which office is this template for?'
                                        : 'Auto-classify by office'),
                                items: [
                                  const DropdownMenuItem(
                                      value: null,
                                      child: Text('Auto-classify')),
                                  ..._categories.map((cat) {
                                    final logo = DepartmentLogos.avatar(
                                        cat['name'],
                                        size: 20,
                                        logoUrl: cat['logo_url'] as String?);
                                    return DropdownMenuItem(
                                      value: cat['id'] as String,
                                      child: Row(
                                        children: [
                                          if (logo != null) ...[
                                            logo,
                                            const SizedBox(width: 8),
                                          ],
                                          Expanded(
                                            child: Text(
                                                OfficeClusters.displayName(
                                                    cat['name'] as String?),
                                                overflow:
                                                    TextOverflow.ellipsis),
                                          ),
                                        ],
                                      ),
                                    );
                                  }),
                                ],
                                onChanged: (v) => setState(
                                    () => _selectedCategoryId = v),
                              ),
                            ),
                          const SizedBox(height: 16),

                          // Upload mode info
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: _isOnline
                                  ? Colors.green.withValues(alpha: 0.08)
                                  : Colors.orange.withValues(alpha: 0.08),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: _isOnline
                                    ? Colors.green.withValues(alpha: 0.3)
                                    : Colors.orange.withValues(alpha: 0.3),
                              ),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  _isOnline
                                      ? Icons.cloud_done_rounded
                                      : Icons.save_rounded,
                                  color: _isOnline
                                      ? Colors.green
                                      : Colors.orange,
                                  size: 20,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    _isOnline
                                        ? (isTemplateMode
                                            ? 'Templates will be uploaded directly to Supabase — offices will be able to match documents against them right away.'
                                            : 'Documents will be uploaded directly to Supabase cloud storage.')
                                        : (isTemplateMode
                                            ? 'No internet — templates need a direct connection, reconnect before uploading.'
                                            : 'No internet — documents will be saved locally and uploaded automatically when internet is available.'),
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: _isOnline
                                          ? Colors.green.shade700
                                          : Colors.orange.shade700,
                                      height: 1.4,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 12),

                          // Batch summary
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: const Color(0xFF003087)
                                  .withValues(alpha: 0.05),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Row(
                              children: [
                                const Icon(Icons.folder_copy_rounded,
                                    color: Color(0xFF003087), size: 18),
                                const SizedBox(width: 8),
                                Text(
                                  '${_selectedFiles.length} ${isTemplateMode ? 'template' : 'document'}${_selectedFiles.length > 1 ? 's' : ''} ready to upload',
                                  style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: Color(0xFF003087)),
                                ),
                              ],
                            ),
                          ),

                          if (_isUploading) ...[
                            const SizedBox(height: 16),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(6),
                              child: LinearProgressIndicator(
                                value: _selectedFiles.isEmpty
                                    ? 0
                                    : _uploadedCount /
                                        _selectedFiles.length,
                                backgroundColor:
                                    const Color(0xFF003087).withValues(alpha: 0.1),
                                valueColor: const AlwaysStoppedAnimation(
                                    Color(0xFF003087)),
                                minHeight: 8,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              'Reading & uploading $_uploadedCount of ${_selectedFiles.length}...',
                              style: TextStyle(
                                  fontSize: 11,
                                  color: Colors.grey.shade600),
                            ),
                          ],
                          const SizedBox(height: 16),

                          Row(
                            children: [
                              Expanded(
                                child: OutlinedButton(
                                  onPressed: _isUploading
                                      ? null
                                      : () =>
                                          setState(() => _currentStep = 1),
                                  style: OutlinedButton.styleFrom(
                                    padding: const EdgeInsets.symmetric(
                                        vertical: 14),
                                    shape: RoundedRectangleBorder(
                                        borderRadius:
                                            BorderRadius.circular(12)),
                                  ),
                                  child: const Text('Back'),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                flex: 2,
                                child: ElevatedButton(
                                  onPressed: _isUploading
                                      ? null
                                      : _uploadAllDocuments,
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: _isOnline
                                        ? const Color(0xFF003087)
                                        : Colors.orange,
                                    foregroundColor: Colors.white,
                                    padding: const EdgeInsets.symmetric(
                                        vertical: 14),
                                    shape: RoundedRectangleBorder(
                                        borderRadius:
                                            BorderRadius.circular(12)),
                                  ),
                                  child: _isUploading
                                      ? const SizedBox(
                                          width: 20, height: 20,
                                          child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                              color: Colors.white))
                                      : Row(
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
                                          children: [
                                            Icon(
                                              _isOnline
                                                  ? Icons.cloud_upload_rounded
                                                  : Icons.save_rounded,
                                              size: 18,
                                            ),
                                            const SizedBox(width: 8),
                                            Text(
                                              _isOnline
                                                  ? (isTemplateMode
                                                      ? 'Save All Templates (${_selectedFiles.length})'
                                                      : 'Upload All (${_selectedFiles.length})')
                                                  : 'Save All Offline (${_selectedFiles.length})',
                                              style: const TextStyle(
                                                  fontSize: 14,
                                                  fontWeight:
                                                      FontWeight.bold),
                                            ),
                                          ],
                                        ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _fileSlot(int index) {
    final file = _selectedFiles[index];
    return Container(
      width: 100,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.grey.shade200),
        boxShadow: [
          BoxShadow(
            color: Colors.grey.withValues(alpha: 0.08),
            blurRadius: 8,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Column(
            children: [
              Container(
                width: 44, height: 44,
                decoration: BoxDecoration(
                  color: const Color(0xFF003087).withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(_iconForExt(file.extension),
                    color: const Color(0xFF003087), size: 22),
              ),
              const SizedBox(height: 6),
              Text(file.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      fontSize: 10, fontWeight: FontWeight.w600)),
              Text(_formatSize(file.size),
                  style: TextStyle(
                      fontSize: 9, color: Colors.grey.shade500)),
            ],
          ),
          Positioned(
            top: -8, right: -8,
            child: GestureDetector(
              onTap: () => _removeFile(index),
              child: Container(
                padding: const EdgeInsets.all(3),
                decoration: const BoxDecoration(
                    color: Colors.red, shape: BoxShape.circle),
                child: const Icon(Icons.close,
                    size: 12, color: Colors.white),
              ),
            ),
          ),
          // Order badge — shows this file's upload position (1st,
          // 2nd, ...), which updates live as files are dragged.
          Positioned(
            top: -8, left: -8,
            child: Container(
              padding: const EdgeInsets.all(5),
              decoration: const BoxDecoration(
                  color: Color(0xFF003087), shape: BoxShape.circle),
              child: Text(
                '${index + 1}',
                style: const TextStyle(
                    fontSize: 10,
                    color: Colors.white,
                    fontWeight: FontWeight.bold),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _addMoreTile() {
    return GestureDetector(
      onTap: _pickFiles,
      child: Container(
        width: 100, height: 100,
        decoration: BoxDecoration(
          border: Border.all(
              color: const Color(0xFF003087).withValues(alpha: 0.3), width: 2),
          borderRadius: BorderRadius.circular(14),
          color: const Color(0xFF003087).withValues(alpha: 0.04),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.add_rounded,
                color: const Color(0xFF003087).withValues(alpha: 0.5), size: 28),
            const SizedBox(height: 4),
            Text('Add File',
                style: TextStyle(
                    fontSize: 10,
                    color: const Color(0xFF003087).withValues(alpha: 0.6),
                    fontWeight: FontWeight.w600)),
          ],
        ),
      ),
    );
  }

  Widget _stepCard(String step, String title, String subtitle,
      IconData icon, {required Widget child}) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        boxShadow: [
          BoxShadow(
            color: Colors.grey.withValues(alpha: 0.08),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 32, height: 32,
                decoration: const BoxDecoration(
                  color: Color(0xFF003087),
                  shape: BoxShape.circle,
                ),
                child: Center(
                  child: Text(step,
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                          fontWeight: FontWeight.bold)),
                ),
              ),
              const SizedBox(width: 12),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                          color: Color(0xFF003087))),
                  Text(subtitle,
                      style: TextStyle(
                          fontSize: 11, color: Colors.grey.shade500)),
                ],
              ),
            ],
          ),
          const SizedBox(height: 20),
          child,
        ],
      ),
    );
  }

  Widget _stepIndicator(int num, String label, bool active) {
    return Expanded(
      child: Column(
        children: [
          Container(
            width: 32, height: 32,
            decoration: BoxDecoration(
              color: active
                  ? const Color(0xFF003087)
                  : Colors.grey.shade200,
              shape: BoxShape.circle,
            ),
            child: Center(
              child: Text('$num',
                  style: TextStyle(
                      color: active ? Colors.white : Colors.grey,
                      fontSize: 13,
                      fontWeight: FontWeight.bold)),
            ),
          ),
          const SizedBox(height: 4),
          Text(label,
              style: TextStyle(
                  fontSize: 10,
                  color: active
                      ? const Color(0xFF003087)
                      : Colors.grey.shade400,
                  fontWeight: active
                      ? FontWeight.w600
                      : FontWeight.normal)),
        ],
      ),
    );
  }

  Widget _stepLine(bool active) {
    return Container(
      height: 2,
      width: 24,
      color: active ? const Color(0xFF003087) : Colors.grey.shade200,
    );
  }
}
