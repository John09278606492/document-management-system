import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart'
    show compute, consolidateHttpClientResponseBytes;
import 'package:flutter/services.dart' show rootBundle;
import 'package:image_picker/image_picker.dart';
import 'package:image_cropper/image_cropper.dart';
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';
import 'package:file_picker/file_picker.dart';
import 'package:open_file/open_file.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'classification_rules.dart';
import 'document_code_parser.dart';
import 'activity_logger.dart';
import 'document_code.dart';
import 'department_logos.dart';

// Runs on a background isolate via compute() so rotating a large photo
// doesn't freeze the UI thread. Must be a top-level (or static) function —
// compute() sends it to a separate isolate and can't capture instance state.
Uint8List _rotateImageBytesIsolate(Uint8List bytes) {
  final decoded = img.decodeImage(bytes);
  if (decoded == null) throw Exception('Could not read image');
  final rotated = img.copyRotate(decoded, angle: 90);
  return Uint8List.fromList(img.encodeJpg(rotated, quality: 92));
}

class ScannerScreen extends StatefulWidget {
  final VoidCallback? onBack;

  // Set together (all four) when this scan is meant to REPLACE/UPDATE
  // an existing document rather than create a brand new one — e.g.
  // launched from All Documents' "Upload New Revision" action. When
  // set, the upload reuses the original document's control number and
  // office instead of generating a new code or re-classifying, and
  // stamps this as "Rev N" in the footer and document list.
  final String? revisionRootId;
  final String? revisionDocumentCode;
  final String? revisionCategoryId;
  final int? revisionNumber;
  final String? revisionOfName;

  // When true, this scan defines a new DOCUMENT TYPE (template) instead
  // of filing an actual document — the DCO's replacement for scanning
  // real documents herself. The office is auto-suggested from the
  // scanned text using the same rule-based engine that used to run on
  // every DCO scan (ClassificationRules.classify), and the result is
  // saved to the `templates` table instead of `documents`. See
  // manage_templates_screen.dart, which launches this mode.
  final bool isTemplateMode;

  // Set (together with isTemplateMode: true) when this scan should
  // REPLACE an existing template's reference file/name/keywords instead
  // of creating a brand new template — e.g. the DCO reprints/updates a
  // form and wants to rescan it. Pass the template's current row (from
  // the `templates` table, as loaded by manage_templates_screen.dart)
  // so its old state can be snapshotted into template_versions before
  // being overwritten, and its revision_number bumped — same "Rev N"
  // idea as document revisions. Its retention_years is left untouched
  // by a rescan; only Edit (the manual form) changes that.
  final Map<String, dynamic>? replaceTemplate;

  const ScannerScreen({
    super.key,
    this.onBack,
    this.revisionRootId,
    this.revisionDocumentCode,
    this.revisionCategoryId,
    this.revisionNumber,
    this.revisionOfName,
    this.isTemplateMode = false,
    this.replaceTemplate,
  });

  @override
  State<ScannerScreen> createState() => _ScannerScreenState();
}

class _ScannerScreenState extends State<ScannerScreen> {
  List<Uint8List> pages = [];
  List<String> pageTexts = [];
  int currentPageIndex = 0;

  bool isProcessing = false;
  bool isUploading = false;
  bool showEditor = false;
  bool _isOpeningExternally = false;

  // Round-trip editing: after scanning, the DCO/office staff can hand the
  // generated file off to Word/Acrobat/PowerPoint ("Open With..."), edit
  // it there, then bring the finished file back in here ("Attach Edited
  // File") to upload instead of the raw scan output. Null means "just
  // upload the scan as generated below" — the normal path.
  PlatformFile? _attachedEditedFile;

  String selectedExportType = 'PDF';
  String? selectedCategoryId;
  List<Map<String, dynamic>> categories = [];

  // PDF options - expanded
  String selectedFont = 'Helvetica';
  double fontSize = 12;
  double lineSpacing = 1.5;
  bool isBold = false;
  bool isItalic = false;
  bool isUnderline = false;
  String selectedAlignment = 'Left';
  String selectedPageSize = 'A4';
  String selectedMargin = 'Normal';
  bool showPageNumbers = true;
  bool showHeader = true;
  bool showBorder = true;
  String selectedOrientation = 'Portrait';
  // Custom margin controllers
  final TextEditingController _topMarginController = TextEditingController(text: '40');
  final TextEditingController _bottomMarginController = TextEditingController(text: '40');
  final TextEditingController _leftMarginController = TextEditingController(text: '40');
  final TextEditingController _rightMarginController = TextEditingController(text: '40');

  final TextEditingController _textController = TextEditingController();
  final TextEditingController _titleController = TextEditingController();
  // Only used in template mode — the DCO's editable keyword list for
  // the new template, pre-fillable from the scanned text via the
  // "Suggest office & keywords" action below.
  final TextEditingController _keywordsController = TextEditingController();
  // Only used in template mode — the BISU footer code (e.g.
  // "F-ADF-HRM-015") and series header (e.g. "A-01. INSTRUCTION") for
  // this template, matching manage_templates_screen.dart's own
  // form_code/series_label fields. Auto-filled by "Suggest" below when
  // the scanned form's own footer code is detected, since the DCO is
  // very often scanning the REAL physical form that already has this
  // code printed on it — no reason to make her retype what the page
  // already shows. Still freely editable, same as every other field.
  final TextEditingController _formCodeController = TextEditingController();
  final TextEditingController _seriesLabelController = TextEditingController();

  bool get isTemplateMode => widget.isTemplateMode;

  bool get isReplacingTemplate => widget.replaceTemplate != null;

  final List<String> exportTypes = ['PDF', 'TXT', 'Image (JPG)'];
  final List<String> fontOptions = [
    'Helvetica',
    'Times Roman',
    'Courier',
    'Helvetica Bold',
    'Times Bold',
    'Courier Bold',
  ];
  final List<String> alignmentOptions = ['Left', 'Center', 'Right', 'Justify'];
  final List<String> pageSizeOptions = [
    'A4',
    'A3',
    'A5',
    'Letter',
    'Legal',
    'Executive',
  ];
  final List<String> marginOptions = ['Narrow', 'Normal', 'Wide', 'Custom'];
  final List<String> orientationOptions = ['Portrait', 'Landscape'];
  final List<double> fontSizeOptions = [
    8, 9, 10, 11, 12, 14, 16, 18, 20, 22, 24, 28, 32, 36
  ];
  final List<double> lineSpacingOptions = [1.0, 1.15, 1.5, 2.0, 2.5, 3.0];

  bool get isRevision => widget.revisionRootId != null;

  // The office this account is permanently tied to (set by the DCO in
  // Manage Users) — an Admin/Staff account belongs to one specific
  // office, so their scans skip classification entirely and file
  // straight into it. Null for the Super Admin/DCO (she oversees every
  // office, so she keeps using Auto-classify below) and for any
  // Admin/Staff account created before offices existed.
  String? _myOfficeCategoryId;

  // The DCO's templates for THIS account's office — the new
  // classification rule source now that the DCO no longer scans
  // documents herself. Once the office is known (hasFixedOffice), this
  // scan is matched against these templates by keyword to detect its
  // TYPE, the same way the office itself used to be guessed. See
  // ClassificationRules.suggestTemplateId.
  List<Map<String, dynamic>> _myTemplates = [];

  // EVERY office's templates, unscoped — used only for exact
  // footer-code matching (ClassificationRules.classifyDocument), which
  // is safe to search across offices since the code itself already
  // encodes which office/division a form belongs to. Keyword-based
  // matching still uses _myTemplates (scoped to one office) above,
  // since a keyword guess across every office's templates at once
  // would be far more likely to cross-match the wrong office.
  List<Map<String, dynamic>> _allTemplates = [];

  bool get hasFixedOffice => !isRevision && _myOfficeCategoryId != null;

  String? get _myOfficeName {
    if (_myOfficeCategoryId == null) return null;
    final match = categories.firstWhere(
      (c) => c['id'] == _myOfficeCategoryId,
      orElse: () => const {},
    );
    return match['name'] as String?;
  }

  @override
  void initState() {
    super.initState();
    _loadCategories();
    _loadMyOffice();
    _loadAllTemplates();
    if (isRevision) {
      // A revision always belongs to the same office as the original
      // — pre-select it so the dropdown reflects what will actually
      // be used, even though the upload logic below forces this
      // regardless of what's selected.
      selectedCategoryId = widget.revisionCategoryId;
    }
    if (isReplacingTemplate) {
      // Pre-fill with the template being replaced so the DCO can just
      // rescan the updated form without retyping its name/keywords —
      // she can still edit either, or tap Suggest again to re-detect
      // from the freshly scanned text.
      final tpl = widget.replaceTemplate!;
      _titleController.text = (tpl['name'] ?? '').toString();
      _keywordsController.text = (tpl['keywords'] ?? '').toString();
      _formCodeController.text = (tpl['form_code'] ?? '').toString();
      _seriesLabelController.text = (tpl['series_label'] ?? '').toString();
      selectedCategoryId = tpl['category_id'] as String?;
    }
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
          selectedCategoryId = _myOfficeCategoryId;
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

  // Unscoped — every office's templates, for exact footer-code matching
  // (see _allTemplates' doc comment above). Loaded once up front since
  // the templates table is small; if this scan turns out to have no
  // code at all, it's simply unused for the keyword fallback path.
  Future<void> _loadAllTemplates() async {
    try {
      final rows = await Supabase.instance.client.from('templates').select();
      if (!mounted) return;
      setState(() => _allTemplates = List<Map<String, dynamic>>.from(rows));
    } catch (e) {
      debugPrint('Error loading all templates: $e');
    }
  }

  @override
  void dispose() {
    _textController.dispose();
    _titleController.dispose();
    _keywordsController.dispose();
    _formCodeController.dispose();
    _seriesLabelController.dispose();
    _topMarginController.dispose();
    _bottomMarginController.dispose();
    _leftMarginController.dispose();
    _rightMarginController.dispose();
    super.dispose();
  }

  Future<void> _loadCategories() async {
    try {
      final response = await Supabase.instance.client
          .from('categories')
          .select()
          .order('name');
      setState(() {
        categories = List<Map<String, dynamic>>.from(response);
      });
    } catch (e) {
      debugPrint('Error: $e');
    }
  }

  Future<void> _pickImage(ImageSource source) async {
    try {
      final picker = ImagePicker();
      final XFile? image = await picker.pickImage(
        source: source,
        imageQuality: 95,
      );
      if (image == null) return;
      await _processImage(image.path);
    } catch (e) {
      _showSnack('Error: $e', Colors.red);
    }
  }

  Future<void> _processImage(String path) async {
    setState(() => isProcessing = true);
    try {
      final bytes = await File(path).readAsBytes();
      final text = await _performOCR(path);

      if (!_hasReadableText(text)) {
        setState(() => isProcessing = false);
        final keepAnyway = await _confirmNoTextDetected();
        if (!keepAnyway) {
          _showSnack('Scan discarded — no readable text found', Colors.orange);
          return;
        }
      }

      setState(() {
        pages.add(bytes);
        pageTexts.add(text);
        currentPageIndex = pages.length - 1;
        isProcessing = false;
        showEditor = true;
        _textController.text =
            pageTexts.join('\n\n─────── Page Break ───────\n\n');
      });
    } catch (e) {
      setState(() => isProcessing = false);
      _showSnack('Error processing image: $e', Colors.red);
    }
  }

  Future<String> _performOCR(String imagePath) async {
    try {
      final inputImage = InputImage.fromFilePath(imagePath);
      final recognizer =
          TextRecognizer(script: TextRecognitionScript.latin);
      final result = await recognizer.processImage(inputImage);
      await recognizer.close();
      return result.text;
    } catch (e) {
      return '';
    }
  }

  // Guards against accepting a blank page, an out-of-focus photo, or a
  // photo of something that isn't a document at all — this system is
  // meant to scan actual paperwork, so a capture with basically no
  // letters in it shouldn't silently become a "scanned page". A small
  // threshold (not just >0) avoids rejecting real text on one stray
  // OCR misfire while still catching genuinely blank/unreadable shots.
  bool _hasReadableText(String text) {
    final letterCount = RegExp(r'[A-Za-z]').allMatches(text).length;
    return letterCount >= 3;
  }

  // Shown when OCR finds no readable text. Defaults to "Retake" (the
  // page is discarded) since that's almost always a capture mistake,
  // but "Use Anyway" is offered as an escape hatch for a legitimate
  // non-text page (e.g. an ID photo, a seal, a signature-only sheet).
  Future<bool> _confirmNoTextDetected() async {
    final keepAnyway = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.orange.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Icon(Icons.text_fields_rounded,
                  color: Colors.orange, size: 20),
            ),
            const SizedBox(width: 10),
            const Expanded(
              child: Text('No Text Detected', style: TextStyle(fontSize: 15)),
            ),
          ],
        ),
        content: const Text(
          'This page doesn\'t seem to contain any readable text. Make sure the document is in focus, well-lit, and fills the frame, then try again.',
          style: TextStyle(fontSize: 13, height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child:
                const Text('Use Anyway', style: TextStyle(color: Colors.grey)),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, false),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF003087),
              foregroundColor: Colors.white,
              shape:
                  RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
            child: const Text('Retake'),
          ),
        ],
      ),
    );
    return keepAnyway == true;
  }

  void _showSnack(String msg, Color color) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: color,
      behavior: SnackBarBehavior.floating,
      shape:
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    ));
  }

  pw.TextAlign _getPdfAlignment() {
    switch (selectedAlignment) {
      case 'Center': return pw.TextAlign.center;
      case 'Right': return pw.TextAlign.right;
      case 'Justify': return pw.TextAlign.justify;
      default: return pw.TextAlign.left;
    }
  }

  pw.Font _getPdfFont() {
    if (selectedFont == 'Times Roman' || selectedFont == 'Times Bold') {
      if (selectedFont == 'Times Bold' || isBold && isItalic) return pw.Font.timesBoldItalic();
      if (selectedFont == 'Times Bold' || isBold) return pw.Font.timesBold();
      if (isItalic) return pw.Font.timesItalic();
      return pw.Font.times();
    } else if (selectedFont == 'Courier' || selectedFont == 'Courier Bold') {
      if (selectedFont == 'Courier Bold' && isItalic) return pw.Font.courierBoldOblique();
      if (selectedFont == 'Courier Bold' || isBold) return pw.Font.courierBold();
      if (isItalic) return pw.Font.courierOblique();
      return pw.Font.courier();
    } else {
      // Helvetica and Helvetica Bold
      if (selectedFont == 'Helvetica Bold' && isItalic) return pw.Font.helveticaBoldOblique();
      if (selectedFont == 'Helvetica Bold' || isBold) return pw.Font.helveticaBold();
      if (isItalic) return pw.Font.helveticaOblique();
      return pw.Font.helvetica();
    }
  }

  PdfPageFormat _getPageFormat() {
    PdfPageFormat format;
    switch (selectedPageSize) {
      case 'A3': format = PdfPageFormat.a3; break;
      case 'A5': format = PdfPageFormat.a5; break;
      case 'Letter': format = PdfPageFormat.letter; break;
      case 'Legal': format = PdfPageFormat.legal; break;
      case 'Executive': format = PdfPageFormat(7.25*72, 10.5*72); break;
      default: format = PdfPageFormat.a4;
    }
    if (selectedOrientation == 'Landscape') {
      return format.landscape;
    }
    return format;
  }

  double _getMargin() {
    switch (selectedMargin) {
      case 'Narrow': return 20;
      case 'Wide': return 72;
      case 'Custom': return double.tryParse(_topMarginController.text) ?? 40;
      default: return 40;
    }
  }

  pw.EdgeInsets _getMarginEdgeInsets() {
    if (selectedMargin == 'Custom') {
      return pw.EdgeInsets.only(
        top: double.tryParse(_topMarginController.text) ?? 40,
        bottom: double.tryParse(_bottomMarginController.text) ?? 40,
        left: double.tryParse(_leftMarginController.text) ?? 40,
        right: double.tryParse(_rightMarginController.text) ?? 40,
      );
    }
    final m = _getMargin();
    return pw.EdgeInsets.all(m);
  }

  // Maps a raw `users.role` value to the label shown in the footer.
  String _uploaderRoleLabel(String? role) {
    switch (role) {
      case 'super_admin':
        return 'Super Admin';
      case 'admin':
        return 'Admin';
      case 'staff':
        return 'Staff';
      default:
        return '';
    }
  }

  // Loads a Flutter asset as a PDF-embeddable image. Used for the
  // university logo (and, once you add the files — see
  // department_logos.dart — each office's own logo) in the generated
  // PDF's header. Never throws: if the asset is missing, or is a format
  // the PDF library's pure-Dart image decoder can't read, this quietly
  // returns null and the header just renders without that image instead
  // of crashing the whole PDF generation.
  Future<pw.MemoryImage?> _loadPdfImage(String assetPath) async {
    try {
      final data = await rootBundle.load(assetPath);
      return pw.MemoryImage(data.buffer.asUint8List());
    } catch (_) {
      return null;
    }
  }

  // Downloads a network image (used for the uploaded letterhead
  // template, which lives in Supabase Storage, not app assets) and
  // wraps it for the PDF library. Same null-safe contract as
  // _loadPdfImage above — never throws, just returns null on failure.
  Future<pw.MemoryImage?> _loadNetworkPdfImage(String url) async {
    try {
      final client = HttpClient();
      final request = await client.getUrl(Uri.parse(url));
      final response = await request.close();
      final bytes = await consolidateHttpClientResponseBytes(response);
      client.close();
      return pw.MemoryImage(bytes);
    } catch (_) {
      return null;
    }
  }

  // The Super Admin's uploaded official letterhead (Document Template
  // screen), if one has been set active. Null if none has been
  // uploaded yet, or on any error — callers fall back to the app's
  // default header design in that case.
  Future<pw.MemoryImage?> _loadActiveLetterhead() async {
    try {
      final rows = await Supabase.instance.client
          .from('document_templates')
          .select()
          .eq('is_active', true)
          .order('created_at', ascending: false)
          .limit(1);
      if (rows.isEmpty) return null;
      final imageUrl = rows.first['image_url'] as String?;
      if (imageUrl == null || imageUrl.isEmpty) return null;
      return _loadNetworkPdfImage(imageUrl);
    } catch (_) {
      return null;
    }
  }

  Future<Uint8List> _generatePDF({
    String? documentCode,
    String? officeName,
    String? uploaderName,
    String? uploaderRole,
    int revisionNumber = 1,
  }) async {
    final pdf = pw.Document();
    final title = _titleController.text.isNotEmpty
        ? _titleController.text
        : 'Scanned Document';

    // University logo — always attempted, since assets/images/bisu_logo.webp
    // already exists in the project. Department logo — only attempted if
    // this document's office is one you've added a logo for (see
    // department_logos.dart); both are null-safe if missing.
    final universityLogo = await _loadPdfImage('assets/images/bisu_logo.webp');
    final departmentLogoPath = DepartmentLogos.assetFor(officeName);
    final departmentLogo = departmentLogoPath != null
        ? await _loadPdfImage(departmentLogoPath)
        : null;

    // The Super Admin's uploaded official letterhead (Document Template
    // screen), if any. When set, it REPLACES the generic navy header
    // below entirely — so an exported document matches BISU's real
    // official paperwork instead of the app's own generic design.
    final letterheadImage = await _loadActiveLetterhead();

    pdf.addPage(
      pw.MultiPage(
        // "Text Border" used to wrap the scanned text in a single
        // pw.Container, which can't split across pages — a Container is
        // one solid widget, and MultiPage errors out the moment its
        // content is taller than one page (pdf 3.12.0 has no top-level
        // `decoration` param on MultiPage — that was my mistake last
        // time). The correct, version-stable way to repeat a border on
        // every page is pageTheme.buildBackground, which the library
        // calls once per rendered page, so it works no matter how many
        // pages the scanned text actually needs.
        pageTheme: pw.PageTheme(
          pageFormat: _getPageFormat(),
          margin: _getMarginEdgeInsets(),
          buildBackground: !showBorder
              ? null
              : (context) => pw.FullPage(
                    ignoreMargins: true,
                    child: pw.Container(
                      margin: const pw.EdgeInsets.all(12),
                      decoration: pw.BoxDecoration(
                        border:
                            pw.Border.all(color: PdfColor.fromHex('CCCCCC')),
                        borderRadius: pw.BorderRadius.circular(4),
                      ),
                    ),
                  ),
        ),
        header: !showHeader
            ? null
            : letterheadImage != null
                ? (context) => pw.Container(
                      width: double.infinity,
                      // Capped height — a header has to fit entirely on
                      // one page (unlike the body text, it can't split
                      // across pages), so if the uploaded letterhead
                      // photo is tall/portrait rather than a short
                      // banner strip, scaling it to fill the page WIDTH
                      // with no height limit (the old fitWidth-only
                      // behavior) could make it taller than the page
                      // itself. BoxFit.contain inside a fixed height
                      // keeps it a reasonable banner size no matter what
                      // shape the source photo actually is.
                      height: 70,
                      padding: const pw.EdgeInsets.only(bottom: 10),
                      child: pw.Image(letterheadImage, fit: pw.BoxFit.contain),
                    )
                : (context) => pw.Container(
                  padding: const pw.EdgeInsets.all(12),
                  decoration: pw.BoxDecoration(
                    color: PdfColor.fromHex('003087'),
                    borderRadius: pw.BorderRadius.circular(6),
                  ),
                  child: pw.Row(
                    mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                    crossAxisAlignment: pw.CrossAxisAlignment.center,
                    children: [
                      pw.Row(
                        children: [
                          if (universityLogo != null) ...[
                            pw.Container(
                              width: 26,
                              height: 26,
                              decoration: pw.BoxDecoration(
                                shape: pw.BoxShape.circle,
                                color: PdfColors.white,
                                image: pw.DecorationImage(
                                    image: universityLogo,
                                    fit: pw.BoxFit.cover),
                              ),
                            ),
                            pw.SizedBox(width: 8),
                          ],
                          pw.Column(
                            crossAxisAlignment: pw.CrossAxisAlignment.start,
                            children: [
                              pw.Text(
                                'BOHOL ISLAND STATE UNIVERSITY',
                                style: pw.TextStyle(
                                  color: PdfColors.white,
                                  fontSize: 11,
                                  fontWeight: pw.FontWeight.bold,
                                ),
                              ),
                              pw.Text(
                                'Balilihan Campus - Document Management System',
                                style: const pw.TextStyle(
                                    color: PdfColors.white, fontSize: 8),
                              ),
                            ],
                          ),
                        ],
                      ),
                      pw.Row(
                        crossAxisAlignment: pw.CrossAxisAlignment.center,
                        children: [
                          pw.Column(
                            crossAxisAlignment: pw.CrossAxisAlignment.end,
                            children: [
                              pw.Text(
                                'Scanned: ${DateTime.now().toString().substring(0, 10)}',
                                style: const pw.TextStyle(
                                    color: PdfColors.white, fontSize: 8),
                              ),
                              pw.Text(
                                'Pages: ${pages.length}',
                                style: const pw.TextStyle(
                                    color: PdfColors.white, fontSize: 8),
                              ),
                            ],
                          ),
                          if (departmentLogo != null) ...[
                            pw.SizedBox(width: 8),
                            pw.Container(
                              width: 24,
                              height: 24,
                              decoration: pw.BoxDecoration(
                                shape: pw.BoxShape.circle,
                                color: PdfColors.white,
                                image: pw.DecorationImage(
                                    image: departmentLogo,
                                    fit: pw.BoxFit.cover),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
        footer: (showPageNumbers || documentCode != null)
            ? (context) => pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.stretch,
                  children: [
                    if (documentCode != null) ...[
                      pw.Divider(
                          color: PdfColor.fromHex('CCCCCC'), thickness: 0.5),
                      pw.SizedBox(height: 2),
                      pw.Row(
                        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                        children: [
                          pw.Text(
                            'Document Control No.: $documentCode${revisionNumber > 1 ? ' · Rev $revisionNumber' : ''}',
                            style: pw.TextStyle(
                                fontSize: 7.5,
                                color: PdfColor.fromHex('003087'),
                                fontWeight: pw.FontWeight.bold),
                          ),
                          pw.Text(
                            'Office: ${officeName ?? 'Uncategorized'}',
                            style: const pw.TextStyle(
                                fontSize: 7.5, color: PdfColors.grey700),
                          ),
                        ],
                      ),
                      if ((uploaderName ?? '').isNotEmpty) ...[
                        pw.SizedBox(height: 1),
                        pw.Text(
                          'Uploaded by: $uploaderName'
                          '${(uploaderRole ?? '').isNotEmpty ? ' (${uploaderRole!})' : ''}',
                          style: const pw.TextStyle(
                              fontSize: 7.5, color: PdfColors.grey700),
                        ),
                      ],
                      pw.SizedBox(height: 3),
                    ],
                    if (showPageNumbers)
                      pw.Row(
                        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                        children: [
                          pw.Text(
                            title,
                            style: const pw.TextStyle(
                                fontSize: 8, color: PdfColors.grey),
                          ),
                          pw.Text(
                            'Page ${context.pageNumber} of ${context.pagesCount}',
                            style: const pw.TextStyle(
                                fontSize: 8, color: PdfColors.grey),
                          ),
                        ],
                      ),
                  ],
                )
            : null,
        build: (pw.Context context) => [
          // Document title
          pw.Text(
            title,
            style: pw.TextStyle(
              fontSize: fontSize + 4,
              fontWeight: pw.FontWeight.bold,
              color: PdfColor.fromHex('003087'),
            ),
            overflow: pw.TextOverflow.span,
          ),
          pw.SizedBox(height: 4),
          pw.Divider(color: PdfColor.fromHex('FFD700'), thickness: 2),
          pw.SizedBox(height: 16),

          // Content — plain pw.Text as a direct MultiPage child (not
          // wrapped in a Container) so the library CAN split it across
          // as many pages as the scanned text actually needs.
          //
          // THE ACTUAL ROOT CAUSE of every "Widget won't fit into the
          // page" error so far: pw.Text/pw.RichText only behaves as a
          // SpanningWidget (able to break across pages) when its
          // `overflow` is explicitly set to TextOverflow.span — its
          // real default is TextOverflow.visible, which is NOT
          // splittable. Every earlier fix (removing the Container,
          // moving the border to pageTheme, capping the letterhead
          // height) was correct but beside the point: this bare Text
          // was never actually allowed to span pages, so any scan
          // whose text was taller than one page — regardless of
          // border/header/letterhead settings — hit this exact
          // exception. Setting overflow: TextOverflow.span here is
          // the fix.
          pw.Text(
            _textController.text.isNotEmpty
                ? _textController.text
                : 'No text extracted',
            style: pw.TextStyle(
              font: _getPdfFont(),
              fontSize: fontSize,
              lineSpacing: lineSpacing,
              decoration: isUnderline
                  ? pw.TextDecoration.underline
                  : pw.TextDecoration.none,
            ),
            textAlign: _getPdfAlignment(),
            overflow: pw.TextOverflow.span,
          ),
          pw.SizedBox(height: 20),
          pw.Divider(),
          pw.Text(
            'Generated by BISU DMS © ${DateTime.now().year} · R.A. 9470 Compliant',
            style: const pw.TextStyle(
                fontSize: 7, color: PdfColors.grey),
          ),
        ],
      ),
    );
    return pdf.save();
  }

  // Template mode only: runs the SAME rule-based engine that used to
  // auto-classify every DCO scan (ClassificationRules.classify) against
  // this scanned text, and uses the result to pre-fill both the office
  // dropdown and the keywords field — showing, visibly, exactly which
  // words triggered the suggestion. The DCO can still edit either
  // before saving; this only assists, it never locks the choice in.
  // A few real example keywords for the currently-selected office, from
  // the same fixed rule list that drives automatic office
  // classification — shown so the DCO isn't guessing what to type.
  // Mirrors manage_templates_screen.dart's helper of the same purpose.
  String _exampleKeywordsFor(String? categoryId) {
    if (categoryId == null) return '';
    final match = categories.firstWhere((c) => c['id'] == categoryId,
        orElse: () => const {});
    final officeName = match['name'] as String?;
    if (officeName == null) return '';
    final keywords = ClassificationRules.rules[officeName];
    if (keywords == null || keywords.isEmpty) return '';
    return keywords.take(6).join(', ');
  }

  void _suggestOfficeAndKeywords() {
    final text = '${_titleController.text} ${_textController.text}';
    if (text.trim().isEmpty) {
      _showSnack('Scan some text first', Colors.orange);
      return;
    }

    // Footer-code-first: the DCO is very often scanning the actual
    // physical BISU form to register it as a template, and that form
    // already has its own code printed in the footer — e.g.
    // "F-ADF-HRM-015". When it's there, use it directly instead of
    // guessing from keywords: it names the exact office AND division,
    // and pre-fills the form code field itself, not just the office.
    final parsed = DocumentCodeParser.parse(text);
    if (parsed != null) {
      final categoryId = DocumentCodeParser.categoryIdFor(
          parsed, categories, ClassificationRules.matchCategoryId);
      if (categoryId != null) {
        final division =
            DocumentCodeParser.divisionName(parsed.cluster, parsed.division);
        setState(() {
          selectedCategoryId = categoryId;
          _formCodeController.text = parsed.canonical;
          if (division != null) {
            _seriesLabelController.text = division;
          }
        });
        _showSnack(
            'Matched by document code ${parsed.canonical}'
            '${division != null ? ' → $division' : ''}',
            Colors.green);
        return;
      }
      // Code found, but its cluster doesn't match any existing
      // category yet — still worth telling the DCO why nothing
      // auto-filled, instead of silently falling through to keywords.
      _showSnack(
          'Found code ${parsed.canonical}, but no matching office/category '
          'exists yet — pick one manually below',
          Colors.orange);
    }

    final label = ClassificationRules.classify(text);
    if (label == null) {
      _showSnack(
          'No office matched this text — pick one manually below',
          Colors.orange);
      return;
    }
    final matched = ClassificationRules.matchedKeywords(text, label);
    final categoryId = ClassificationRules.matchCategoryId(label, categories);
    setState(() {
      if (categoryId != null) selectedCategoryId = categoryId;
      _keywordsController.text = matched.join(', ');
    });
    _showSnack('Suggested: $label (matched: ${matched.join(", ")})',
        Colors.green);
  }

  // Template mode's own upload path — saves to `templates` instead of
  // `documents`. No document control number, no revision, no retention
  // date: a template is a rule definition, not a filed record. Reuses
  // the same export/PDF machinery as a normal scan purely for
  // convenience (so the DCO gets a clean reference file), and the same
  // footer-code-first engine (classifyDocument) as the fallback if she
  // never tapped "Suggest" above — so saving directly still detects the
  // office (and, if the DCO left Form Code blank, the code itself) from
  // whatever the physical form's own footer already says.
  Future<void> _uploadAsTemplate() async {
    final supabase = Supabase.instance.client;
    final userId = supabase.auth.currentUser!.id;

    final templateName = _titleController.text.trim();
    if (templateName.isEmpty) {
      throw Exception('Please enter a template name');
    }

    final text = '${_titleController.text} ${_textController.text}';
    final classification =
        ClassificationRules.classifyDocument(text, categories);
    final categoryId = selectedCategoryId ?? classification.categoryId;
    if (categoryId == null) {
      throw Exception('Could not detect an office for this template — '
          'pick one manually or tap Suggest with clearer text');
    }
    // The DCO may have saved without tapping "Suggest" — still worth
    // filling the code/division fields from a detected code rather
    // than leaving them blank, same as Suggest itself does.
    if (_formCodeController.text.trim().isEmpty &&
        classification.matchedCode != null) {
      _formCodeController.text = classification.matchedCode!;
    }
    if (_seriesLabelController.text.trim().isEmpty &&
        classification.divisionLabel != null) {
      _seriesLabelController.text = classification.divisionLabel!;
    }
    final category = categories.firstWhere((c) => c['id'] == categoryId,
        orElse: () => const {'name': null});
    final officeName = category['name'] as String?;

    Uint8List uploadBytes;
    String fileName;
    String contentType;

    // A file brought back from Word/Acrobat/PowerPoint via "Attach
    // Edited File" always wins over the generated scan — that's the
    // whole point of the round trip.
    if (_attachedEditedFile != null) {
      final attached = _attachedEditedFile!;
      uploadBytes = attached.bytes != null
          ? attached.bytes!
          : (attached.path != null
              ? await File(attached.path!).readAsBytes()
              : Uint8List(0));
      fileName =
          'TEMPLATE_${DateTime.now().millisecondsSinceEpoch}_${attached.name}';
      contentType = _extContentType(attached.extension ?? 'pdf');
    } else if (selectedExportType == 'PDF') {
      uploadBytes = await _generatePDF(
        officeName: officeName,
        uploaderName: 'Document Control Officer',
        uploaderRole: '',
      );
      fileName = 'TEMPLATE_${DateTime.now().millisecondsSinceEpoch}.pdf';
      contentType = 'application/pdf';
    } else if (selectedExportType == 'TXT') {
      final textBody = _textController.text.isNotEmpty
          ? _textController.text
          : 'No text extracted';
      uploadBytes = Uint8List.fromList(textBody.codeUnits);
      fileName = 'TEMPLATE_${DateTime.now().millisecondsSinceEpoch}.txt';
      contentType = 'text/plain';
    } else {
      uploadBytes = pages[0];
      fileName = 'TEMPLATE_${DateTime.now().millisecondsSinceEpoch}.jpg';
      contentType = 'image/jpeg';
    }

    final filePath = '$userId/templates/$fileName';
    await supabase.storage.from('documents').uploadBinary(
          filePath, uploadBytes,
          fileOptions: FileOptions(contentType: contentType));
    final publicUrl =
        supabase.storage.from('documents').getPublicUrl(filePath);

    String successMessage;

    if (isReplacingTemplate) {
      // Rescan replacing an EXISTING template: snapshot its current
      // state first (same as the manual Edit form does), then update
      // it in place and bump its revision number. retention_years is
      // deliberately left untouched here — a rescan only ever changes
      // the reference file, name, keywords and office; the manual Edit
      // form is still how retention gets adjusted.
      final original = widget.replaceTemplate!;
      final currentRevision = (original['revision_number'] as int?) ?? 1;

      await supabase.from('template_versions').insert({
        'template_id': original['id'],
        'revision_number': currentRevision,
        'name': original['name'],
        'keywords': original['keywords'],
        'retention_years': original['retention_years'],
        'file_url': original['file_url'],
        'file_name': original['file_name'],
        'changed_by': userId,
      });

      final formCode = _formCodeController.text.trim();
      final seriesLabel = _seriesLabelController.text.trim();
      await supabase.from('templates').update({
        'category_id': categoryId,
        'name': templateName,
        'keywords': _keywordsController.text.trim(),
        if (seriesLabel.isNotEmpty) 'series_label': seriesLabel,
        if (formCode.isNotEmpty) 'form_code': formCode,
        'file_url': publicUrl,
        'file_name': fileName,
        'revision_number': currentRevision + 1,
        'updated_at': DateTime.now().toIso8601String(),
      }).eq('id', original['id']);

      await ActivityLogger.log(
          'Rescanned template: $templateName (Rev ${currentRevision + 1})');
      successMessage =
          'Saved as Rev ${currentRevision + 1} of "$templateName"';
    } else {
      final formCode = _formCodeController.text.trim();
      final seriesLabel = _seriesLabelController.text.trim();
      await supabase.from('templates').insert({
        'category_id': categoryId,
        'name': templateName,
        'keywords': _keywordsController.text.trim(),
        if (seriesLabel.isNotEmpty) 'series_label': seriesLabel,
        if (formCode.isNotEmpty) 'form_code': formCode,
        'file_url': publicUrl,
        'file_name': fileName,
        'created_by': userId,
      });

      await ActivityLogger.log('Scanned new template: $templateName');
      successMessage = 'Template "$templateName" saved to ${officeName ?? "office"}';
    }

    setState(() {
      pages.clear();
      pageTexts.clear();
      isUploading = false;
      showEditor = false;
      currentPageIndex = 0;
      _textController.clear();
      _titleController.clear();
      _keywordsController.clear();
      _formCodeController.clear();
      _seriesLabelController.clear();
      _attachedEditedFile = null;
    });

    _showSnack(successMessage, Colors.green);
  }

  Future<void> _uploadDocument() async {
    if (pages.isEmpty) {
      _showSnack('Please scan a document first!', Colors.orange);
      return;
    }
    setState(() => isUploading = true);
    try {
      if (isTemplateMode) {
        await _uploadAsTemplate();
        return;
      }
      final supabase = Supabase.instance.client;
      final userId = supabase.auth.currentUser!.id;

      // Resolve the office/category BEFORE building the file, so a
      // Document Control Number can be generated and — for PDFs —
      // actually printed in the footer of the file itself, not just
      // stored in the database after the fact.
      //
      // Classification is footer-code-first now: BISU's own printed
      // forms, system procedures, and manuals already carry a control
      // code in their footer (e.g. "F-ADF-HRM-015"), and
      // ClassificationRules.classifyDocument reads that directly off
      // the OCR'd text before ever falling back to keyword guessing —
      // see document_code_parser.dart for how the code is parsed and
      // resolved. The Document Control Officer can still recategorize
      // anything afterward; this only assists, same as before.
      //
      // Revision uploads are the exception: they always keep the
      // ORIGINAL document's office and control number — a corrected
      // re-scan of the same paperwork is still the same document, so
      // it shouldn't get auto-classified into a different office or
      // handed a brand new, unrelated control number.
      final scanText = '${_titleController.text} ${_textController.text}';
      final classification = ClassificationRules.classifyDocument(
        scanText,
        categories,
        allTemplates: _allTemplates,
        officeTemplates: _myTemplates,
      );

      // An Admin/Staff account tied to one office still always files
      // into THEIR OWN office, code or no code — that's a deliberate
      // access-scoping rule, not something a scanned code should ever
      // override. Only the DCO (or a legacy account with no office
      // assigned) actually lets the code — or, failing that, a keyword
      // guess — pick the office at all.
      final resolvedCategoryId = isRevision
          ? widget.revisionCategoryId
          : (hasFixedOffice
              ? _myOfficeCategoryId
              : (selectedCategoryId ?? classification.categoryId));
      final resolvedCategory = categories.firstWhere(
        (c) => c['id'] == resolvedCategoryId,
        orElse: () => const {'name': 'Uncategorized'},
      );
      final officeName = resolvedCategory['name'] as String? ?? 'Uncategorized';
      final documentCode = isRevision
          ? widget.revisionDocumentCode
          : await DocumentCode.next(officeName);
      final revisionNumber = isRevision ? (widget.revisionNumber ?? 2) : 1;

      // Second-stage: which specific template/type this is. A
      // code-based match is trusted even when it names a DIFFERENT
      // office than an Admin/Staff account's own fixed one is only
      // meaningful when that code's cluster actually agrees with the
      // office this upload is being filed into — otherwise its
      // template is discarded too (never silently attach a template
      // from an office this document isn't even being filed under),
      // and classification falls back to keyword matching within this
      // account's own templates (_myTemplates), exactly as before.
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
              ClassificationRules.suggestTemplateId(scanText, _myTemplates);
          matchedTemplate = templateId != null
              ? _myTemplates.firstWhere((t) => t['id'] == templateId,
                  orElse: () => const {})
              : null;
        }
      }
      final resolvedTemplate = matchedTemplate ?? const {};
      final resolvedTemplateId = resolvedTemplate['id']?.toString();

      // Retention period now varies per office/category (set in the
      // Office Categories screen) instead of a flat 5 years for every
      // document. A matched template can override the office default
      // (e.g. "Enrollment Form" kept longer than a routine memo) — this
      // is what actually connects classification to retention
      // notification, not just to filing. Computed and stored
      // explicitly here — at the moment of upload — so a later change
      // to a category's or template's retention period never
      // retroactively moves an already-set expiry date.
      final templateRetentionRaw = resolvedTemplate['retention_years'];
      final retentionYearsRaw =
          templateRetentionRaw ?? resolvedCategory['retention_years'];
      final retentionYears = retentionYearsRaw is int
          ? retentionYearsRaw
          : int.tryParse(retentionYearsRaw?.toString() ?? '') ?? 5;
      final retentionDate = DateTime.now()
          .add(Duration(days: 365 * retentionYears))
          .toIso8601String();

      // Who's uploading this — shown in the footer alongside the
      // control code so a printed/exported copy identifies both WHAT
      // the document is (office + control number) and WHO submitted it
      // (name + whether they're an Admin or Staff account), without
      // needing to look it up in the app.
      String uploaderName = 'Unknown';
      String uploaderRole = '';
      try {
        final userRow = await supabase
            .from('users')
            .select('name, role')
            .eq('id', userId)
            .single();
        uploaderName = (userRow['name'] ?? 'Unknown').toString();
        uploaderRole = _uploaderRoleLabel(userRow['role']?.toString());
      } catch (_) {
        // Falls back to 'Unknown' — never blocks the upload over this.
      }

      Uint8List uploadBytes;
      String fileName;
      String contentType;
      String fileTypeForDb;

      // A file brought back from Word/Acrobat/PowerPoint via "Attach
      // Edited File" always wins over the generated scan — the office
      // staff's final, edited version is what should reach the DCO, not
      // the raw OCR/photo output. Everything else (document code,
      // office, retention, uploader) is still resolved above regardless,
      // since those are record-keeping fields, not about the file itself.
      if (_attachedEditedFile != null) {
        final attached = _attachedEditedFile!;
        uploadBytes = attached.bytes != null
            ? attached.bytes!
            : (attached.path != null
                ? await File(attached.path!).readAsBytes()
                : Uint8List(0));
        final ext = (attached.extension ?? 'pdf').toLowerCase();
        fileName =
            'SCAN_${DateTime.now().millisecondsSinceEpoch}_${attached.name}';
        contentType = _extContentType(ext);
        fileTypeForDb = ext;
      } else if (selectedExportType == 'PDF') {
        uploadBytes = await _generatePDF(
          documentCode: documentCode,
          officeName: officeName,
          uploaderName: uploaderName,
          uploaderRole: uploaderRole,
          revisionNumber: revisionNumber,
        );
        fileName = 'SCAN_${DateTime.now().millisecondsSinceEpoch}.pdf';
        contentType = 'application/pdf';
        fileTypeForDb = 'pdf';
      } else if (selectedExportType == 'TXT') {
        final textBody = _textController.text.isNotEmpty
            ? _textController.text
            : 'No text extracted';
        final revSuffix = revisionNumber > 1 ? ' · Rev $revisionNumber' : '';
        final stampedText = documentCode != null
            ? '$textBody\n\n---\nDocument Control No.: $documentCode$revSuffix\nOffice: $officeName\nUploaded by: $uploaderName${uploaderRole.isNotEmpty ? ' ($uploaderRole)' : ''}'
            : textBody;
        uploadBytes = Uint8List.fromList(stampedText.codeUnits);
        fileName = 'SCAN_${DateTime.now().millisecondsSinceEpoch}.txt';
        contentType = 'text/plain';
        fileTypeForDb = 'txt';
      } else {
        uploadBytes = pages[0];
        fileName = 'SCAN_${DateTime.now().millisecondsSinceEpoch}.jpg';
        contentType = 'image/jpeg';
        fileTypeForDb = 'jpg';
      }

      final filePath = '$userId/scanned/$fileName';
      await supabase.storage.from('documents').uploadBinary(
            filePath, uploadBytes,
            fileOptions: FileOptions(contentType: contentType));

      final publicUrl =
          supabase.storage.from('documents').getPublicUrl(filePath);

      final inserted = await supabase.from('documents').insert({
        'name': fileName,
        'file_name': fileName,
        'file_url': publicUrl,
        'file_type': fileTypeForDb,
        'file_size': uploadBytes.length,
        'uploaded_by': userId,
        'status': 'pending',
        'category_id': resolvedCategoryId,
        'template_id': ?resolvedTemplateId,
        'document_code': ?documentCode,
        if (isRevision) 'parent_document_id': widget.revisionRootId,
        'revision_number': revisionNumber,
        'retention_date': retentionDate,
        'upload_date': DateTime.now().toIso8601String(),
        'created_at': DateTime.now().toIso8601String(),
      }).select().single();

      await ActivityLogger.log('Uploaded scanned document',
          documentId: inserted['id']?.toString());

      final wasAttachedFile = _attachedEditedFile != null;

      setState(() {
        pages.clear();
        pageTexts.clear();
        isUploading = false;
        showEditor = false;
        currentPageIndex = 0;
        _textController.clear();
        _titleController.clear();
        _attachedEditedFile = null;
      });

      final detectedTypeName = resolvedTemplate['name'] as String?;
      final matchedByCode = !isRevision && classification.isCodeMatch;
      _showSnack(
        detectedTypeName != null
            ? (matchedByCode
                ? 'Uploaded to $officeName · Matched by code '
                    '${classification.matchedCode} · Type: $detectedTypeName'
                : 'Uploaded to $officeName · Detected type: $detectedTypeName')
            : matchedByCode
                ? 'Uploaded to $officeName · Matched by code '
                    '${classification.matchedCode}'
                : wasAttachedFile
                    ? 'Uploaded your edited file!'
                    : 'Uploaded as $selectedExportType!',
        Colors.green,
      );
    } catch (e) {
      setState(() => isUploading = false);
      _showSnack('Upload failed: $e', Colors.red);
    }
  }

  Future<void> _previewPDF() async {
    try {
      final pdfBytes = await _generatePDF();
      await Printing.layoutPdf(onLayout: (format) async => pdfBytes);
    } catch (e) {
      _showSnack('Preview error: $e', Colors.red);
    }
  }

  // Maps a file extension to its proper MIME type for Supabase Storage —
  // covers the Office formats on top of what this screen already
  // generates itself (pdf/txt/jpg), since "Attach Edited File" lets the
  // user bring back a .docx/.pptx/etc. from an external app.
  String _extContentType(String ext) {
    switch (ext.toLowerCase()) {
      case 'pdf':
        return 'application/pdf';
      case 'doc':
        return 'application/msword';
      case 'docx':
        return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
      case 'ppt':
        return 'application/vnd.ms-powerpoint';
      case 'pptx':
        return 'application/vnd.openxmlformats-officedocument.presentationml.presentation';
      case 'xls':
        return 'application/vnd.ms-excel';
      case 'xlsx':
        return 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
      case 'jpg':
      case 'jpeg':
        return 'image/jpeg';
      case 'png':
        return 'image/png';
      case 'txt':
        return 'text/plain';
      default:
        return 'application/octet-stream';
    }
  }

  IconData _iconForAttachedExt(String? ext) {
    switch ((ext ?? '').toLowerCase()) {
      case 'pdf':
        return Icons.picture_as_pdf_rounded;
      case 'doc':
      case 'docx':
        return Icons.description_rounded;
      case 'ppt':
      case 'pptx':
        return Icons.slideshow_rounded;
      case 'xls':
      case 'xlsx':
        return Icons.grid_on_rounded;
      case 'jpg':
      case 'jpeg':
      case 'png':
        return Icons.image_rounded;
      case 'txt':
        return Icons.text_snippet_rounded;
      default:
        return Icons.insert_drive_file_rounded;
    }
  }

  // "Open With..." — generates the export exactly as Save would (same
  // PDF/TXT/JPG bytes), writes it to a temp file, then asks the OS to
  // open it with whatever app the phone has for that file type — Word,
  // Acrobat, an image editor, PowerPoint, etc. Editing happens entirely
  // inside that external app; this screen has no way to know when the
  // user is done there. To bring the finished result back in, the user
  // picks it with "Attach Edited File" below once they've saved it.
  Future<void> _openScanExternally() async {
    if (pages.isEmpty) {
      _showSnack('Please scan a document first!', Colors.orange);
      return;
    }
    setState(() => _isOpeningExternally = true);
    try {
      Uint8List bytes;
      String ext;
      if (selectedExportType == 'PDF') {
        bytes = await _generatePDF();
        ext = 'pdf';
      } else if (selectedExportType == 'TXT') {
        final textBody = _textController.text.isNotEmpty
            ? _textController.text
            : 'No text extracted';
        bytes = Uint8List.fromList(textBody.codeUnits);
        ext = 'txt';
      } else {
        bytes = pages[0];
        ext = 'jpg';
      }

      final tempDir = await getTemporaryDirectory();
      final safeTitle = _titleController.text.trim().isNotEmpty
          ? _titleController.text
              .trim()
              .replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_')
          : 'scan';
      final tempFile = File(
          '${tempDir.path}/${safeTitle}_${DateTime.now().millisecondsSinceEpoch}.$ext');
      await tempFile.writeAsBytes(bytes);

      final result = await OpenFile.open(tempFile.path);
      if (!mounted) return;
      if (result.type != ResultType.done) {
        _showSnack(
          'Could not find an app on this device to open a .$ext file '
          '(${result.message}).',
          Colors.orange,
        );
      } else {
        _showSnack(
          'Opened — after you edit and save it there, come back and tap '
          '"Attach Edited File" to upload your final version.',
          Colors.blue,
        );
      }
    } catch (e) {
      _showSnack('Could not open externally: $e', Colors.red);
    } finally {
      if (mounted) setState(() => _isOpeningExternally = false);
    }
  }

  // Lets the user pick the file they just finished editing in Word /
  // Acrobat / PowerPoint (or anywhere else) so it — not the raw scan
  // output — is what gets uploaded when they tap Save/Upload.
  Future<void> _pickAttachedEditedFile() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: [
        'pdf', 'doc', 'docx', 'ppt', 'pptx', 'xls', 'xlsx',
        'jpg', 'jpeg', 'png', 'txt',
      ],
    );
    if (result != null && result.files.isNotEmpty) {
      setState(() => _attachedEditedFile = result.files.first);
      _showSnack(
        'Attached "${result.files.first.name}" — this replaces the scan '
        'output when you save.',
        Colors.green,
      );
    }
  }

  void _clearAttachedEditedFile() {
    setState(() => _attachedEditedFile = null);
  }

  void _removePage(int index) {
    setState(() {
      pages.removeAt(index);
      pageTexts.removeAt(index);
      if (pages.isEmpty) {
        showEditor = false;
        _textController.clear();
        currentPageIndex = 0;
      } else {
        currentPageIndex = 0;
        _textController.text =
            pageTexts.join('\n\n─────── Page Break ───────\n\n');
      }
    });
  }

  // Keeps pages and pageTexts in lockstep when a page thumbnail is
  // dragged to a new position.
  void _onReorderPages(int oldIndex, int newIndex) {
    setState(() {
      if (newIndex > oldIndex) newIndex -= 1;
      final page = pages.removeAt(oldIndex);
      pages.insert(newIndex, page);
      final text = pageTexts.removeAt(oldIndex);
      pageTexts.insert(newIndex, text);
      currentPageIndex = newIndex;
      _textController.text =
          pageTexts.join('\n\n─────── Page Break ───────\n\n');
    });
  }

  void _showBlockingSpinner() {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(
        child: CircularProgressIndicator(color: Color(0xFFFFD700)),
      ),
    );
  }

  void _hideBlockingSpinner() {
    if (mounted) Navigator.of(context, rootNavigator: true).pop();
  }

  // Replaces one page's photo (camera or gallery) without deleting and
  // rescanning the whole page, and re-runs OCR on just that page.
  Future<void> _retakePage(int index) async {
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
              child: Text('Retake This Page',
                  style: TextStyle(
                      fontWeight: FontWeight.bold, fontSize: 15)),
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
              title: const Text('Gallery'),
              onTap: () => Navigator.pop(context, ImageSource.gallery),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (source == null) return;

    // Tracks whether the spinner is still on screen, so the catch block
    // below never pops a second, unrelated route (e.g. the "no text
    // detected" dialog or the editor itself) if an error happens after
    // the spinner was already dismissed.
    var spinnerVisible = false;

    try {
      final picker = ImagePicker();
      final XFile? image =
          await picker.pickImage(source: source, imageQuality: 95);
      if (image == null) return;

      _showBlockingSpinner();
      spinnerVisible = true;
      final bytes = await File(image.path).readAsBytes();
      final text = await _performOCR(image.path);
      _hideBlockingSpinner();
      spinnerVisible = false;

      if (!_hasReadableText(text)) {
        final keepAnyway = await _confirmNoTextDetected();
        if (!keepAnyway) {
          _showSnack('Retake discarded — no readable text found', Colors.orange);
          return;
        }
      }

      setState(() {
        pages[index] = bytes;
        pageTexts[index] = text;
        _textController.text =
            pageTexts.join('\n\n─────── Page Break ───────\n\n');
      });
      _showSnack('Page ${index + 1} retaken', Colors.green);
    } catch (e) {
      if (spinnerVisible) _hideBlockingSpinner();
      _showSnack('Error retaking page: $e', Colors.red);
    }
  }

  // Rotates one page 90° clockwise — fixes a sideways/upside-down scan.
  // The actual decode/rotate/encode work runs on a background isolate
  // (via compute) so a large camera photo doesn't freeze the UI while
  // it processes — this is what made rotating feel slow/janky before.
  Future<void> _rotatePage(int index) async {
    _showBlockingSpinner();
    try {
      final encoded = await compute(_rotateImageBytesIsolate, pages[index]);
      if (!mounted) return;
      setState(() => pages[index] = encoded);
      _hideBlockingSpinner();
    } catch (e) {
      _hideBlockingSpinner();
      _showSnack('Error rotating page: $e', Colors.red);
    }
  }

  // Lets the user straighten/crop one page using the device's native
  // crop UI, then swaps the cropped result back into `pages`.
  Future<void> _cropPage(int index) async {
    try {
      final tempDir = await getTemporaryDirectory();
      final tempPath =
          '${tempDir.path}/scan_crop_${DateTime.now().millisecondsSinceEpoch}.jpg';
      await File(tempPath).writeAsBytes(pages[index]);

      final cropped = await ImageCropper().cropImage(
        sourcePath: tempPath,
        compressFormat: ImageCompressFormat.jpg,
        compressQuality: 92,
        uiSettings: [
          AndroidUiSettings(
            toolbarTitle: 'Crop Page',
            toolbarColor: const Color(0xFF003087),
            toolbarWidgetColor: Colors.white,
            initAspectRatio: CropAspectRatioPreset.original,
            lockAspectRatio: false,
          ),
          IOSUiSettings(title: 'Crop Page'),
        ],
      );
      if (cropped == null) return;

      _showBlockingSpinner();
      final croppedBytes = await File(cropped.path).readAsBytes();
      setState(() => pages[index] = croppedBytes);
      _hideBlockingSpinner();
    } catch (e) {
      _hideBlockingSpinner();
      _showSnack('Error cropping page: $e', Colors.red);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF5F6FA),
      body: showEditor ? _buildEditor() : _buildScanner(),
    );
  }

  // ── SCANNER ─────────────────────────────────────────────────
  Widget _buildScanner() {
    return Column(
      children: [
        Container(
          decoration: const BoxDecoration(color: Color(0xFF003087)),
          child: SafeArea(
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
                            width: 28, height: 28,
                            fit: BoxFit.cover),
                      ),
                      const SizedBox(width: 8),
                      const Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('BISU Balilihan Campus',
                              style: TextStyle(
                                  fontSize: 10,
                                  color: Color(0xFFFFD700),
                                  fontWeight: FontWeight.w700)),
                          Text('BISU Scanner',
                              style: TextStyle(
                                  fontSize: 15,
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold)),
                        ],
                      ),
                      const Spacer(),
                      if (pages.isNotEmpty)
                        GestureDetector(
                          onTap: () =>
                              setState(() => showEditor = true),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 6),
                            decoration: BoxDecoration(
                              color: const Color(0xFFFFD700),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Row(
                              children: [
                                const Icon(Icons.edit_document,
                                    size: 14,
                                    color: Color(0xFF003087)),
                                const SizedBox(width: 4),
                                Text(
                                  '${pages.length} page${pages.length > 1 ? 's' : ''}',
                                  style: const TextStyle(
                                    color: Color(0xFF003087),
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),

                  // OCR Disclaimer Banner
                  Container(
                    margin: const EdgeInsets.fromLTRB(4, 4, 4, 0),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Colors.amber.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                          color: Colors.amber.withValues(alpha: 0.5)),
                    ),
                    child: const Row(
                      children: [
                        Icon(Icons.info_outline_rounded,
                            color: Colors.amber, size: 16),
                        SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'OCR works best on printed/typed text. '
                            'For handwritten text, accuracy may vary. '
                            'Always review and edit the extracted text before uploading.',
                            style: TextStyle(
                                color: Colors.amber,
                                fontSize: 10,
                                height: 1.4),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),

        // Main scanner area
        Expanded(
          child: Container(
            color: const Color(0xFF0A0A0A),
            child: isProcessing
                ? _buildProcessing()
                : Column(
                    children: [
                      // Viewfinder
                      Expanded(
                        child: Center(
                          child: Container(
                            margin: const EdgeInsets.all(24),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: Colors.white.withValues(alpha: 0.2),
                                width: 1,
                              ),
                            ),
                            child: AspectRatio(
                              aspectRatio: 0.75,
                              child: Stack(
                                children: [
                                  ..._cornerGuides(),
                                  if (pages.isNotEmpty)
                                    Positioned(
                                      bottom: 12,
                                      left: 12,
                                      right: 12,
                                      child: Column(
                                        children: [
                                          Row(
                                            mainAxisAlignment:
                                                MainAxisAlignment.center,
                                            children: List.generate(
                                              pages.length,
                                              (i) => GestureDetector(
                                                onTap: () => setState(
                                                    () =>
                                                        currentPageIndex =
                                                            i),
                                                child: Container(
                                                  margin: const EdgeInsets
                                                      .only(right: 4),
                                                  width: 24,
                                                  height: 24,
                                                  decoration:
                                                      BoxDecoration(
                                                    color: currentPageIndex ==
                                                            i
                                                        ? const Color(
                                                            0xFFFFD700)
                                                        : Colors.white
                                                            .withValues(
                                                                alpha: 0.3),
                                                    shape:
                                                        BoxShape.circle,
                                                  ),
                                                  child: Center(
                                                    child: Text(
                                                      '${i + 1}',
                                                      style: TextStyle(
                                                        fontSize: 10,
                                                        fontWeight:
                                                            FontWeight.bold,
                                                        color: currentPageIndex ==
                                                                i
                                                            ? const Color(
                                                                0xFF0A0A0A)
                                                            : Colors.white,
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                          const SizedBox(height: 8),
                                          SizedBox(
                                            height: 60,
                                            child: ListView.builder(
                                              scrollDirection:
                                                  Axis.horizontal,
                                              itemCount: pages.length,
                                              itemBuilder: (context, i) {
                                                return GestureDetector(
                                                  onTap: () => setState(
                                                      () =>
                                                          currentPageIndex =
                                                              i),
                                                  child: Container(
                                                    margin: const EdgeInsets
                                                        .only(right: 8),
                                                    width: 44,
                                                    decoration:
                                                        BoxDecoration(
                                                      borderRadius:
                                                          BorderRadius
                                                              .circular(6),
                                                      border: Border.all(
                                                        color: currentPageIndex ==
                                                                i
                                                            ? const Color(
                                                                0xFFFFD700)
                                                            : Colors
                                                                .white30,
                                                        width: 2,
                                                      ),
                                                    ),
                                                    child: ClipRRect(
                                                      borderRadius:
                                                          BorderRadius
                                                              .circular(4),
                                                      child: Image.memory(
                                                        pages[i],
                                                        fit: BoxFit.cover,
                                                      ),
                                                    ),
                                                  ),
                                                );
                                              },
                                            ),
                                          ),
                                        ],
                                      ),
                                    )
                                  else
                                    Center(
                                      child: Column(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          Icon(
                                            Icons.document_scanner_outlined,
                                            size: 48,
                                            color: Colors.white
                                                .withValues(alpha: 0.3),
                                          ),
                                          const SizedBox(height: 12),
                                          Text(
                                            'Position document\nwithin the frame',
                                            textAlign: TextAlign.center,
                                            style: TextStyle(
                                              color: Colors.white
                                                  .withValues(alpha: 0.5),
                                              fontSize: 13,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),

                      // Scanning tips
                      Container(
                        margin: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 8),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.05),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: const Row(
                          children: [
                            Icon(Icons.lightbulb_outline,
                                color: Color(0xFFFFD700), size: 14),
                            SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Tips: Use bright lighting · Keep document flat · '
                                'Best for printed/typed text · Hold camera steady',
                                style: TextStyle(
                                    color: Colors.white54,
                                    fontSize: 10),
                              ),
                            ),
                          ],
                        ),
                      ),

                      // Bottom toolbar
                      Container(
                        padding: const EdgeInsets.fromLTRB(
                            24, 16, 24, 32),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.5),
                          borderRadius: const BorderRadius.only(
                            topLeft: Radius.circular(30),
                            topRight: Radius.circular(30),
                          ),
                        ),
                        child: Row(
                          mainAxisAlignment:
                              MainAxisAlignment.spaceEvenly,
                          children: [
                            _toolBtn(
                              Icons.photo_library_outlined,
                              'Gallery',
                              Colors.white70,
                              () => _pickImage(ImageSource.gallery),
                            ),
                            GestureDetector(
                              onTap: () =>
                                  _pickImage(ImageSource.camera),
                              child: Container(
                                width: 72, height: 72,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  gradient: const LinearGradient(
                                    begin: Alignment.topLeft,
                                    end: Alignment.bottomRight,
                                    colors: [
                                      Color(0xFFFFD700),
                                      Color(0xFFFFB300),
                                    ],
                                  ),
                                  boxShadow: [
                                    BoxShadow(
                                      color: const Color(0xFFFFD700)
                                          .withValues(alpha: 0.5),
                                      blurRadius: 20,
                                      spreadRadius: 4,
                                    ),
                                  ],
                                ),
                                child: const Icon(
                                  Icons.camera_alt_rounded,
                                  color: Color(0xFF003087),
                                  size: 32,
                                ),
                              ),
                            ),
                            pages.isNotEmpty
                                ? _toolBtn(
                                    Icons.edit_document,
                                    'Edit',
                                    const Color(0xFFFFD700),
                                    () => setState(
                                        () => showEditor = true),
                                  )
                                : _toolBtn(
                                    Icons.tips_and_updates_outlined,
                                    'Tips',
                                    Colors.white70,
                                    _showScanTips,
                                  ),
                          ],
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      ],
    );
  }

  Widget _buildProcessing() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: const Color(0xFF003087).withValues(alpha: 0.3),
              shape: BoxShape.circle,
            ),
            child: const CircularProgressIndicator(
              color: Color(0xFFFFD700), strokeWidth: 3),
          ),
          const SizedBox(height: 20),
          const Text('Processing...',
              style: TextStyle(color: Colors.white, fontSize: 16)),
          const SizedBox(height: 8),
          Text('Extracting text with OCR',
              style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.5), fontSize: 12)),
          const SizedBox(height: 4),
          Text('Please wait...',
              style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.3), fontSize: 11)),
        ],
      ),
    );
  }

  Widget _toolBtn(IconData icon, String label, Color color,
      VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(icon, color: color, size: 24),
          ),
          const SizedBox(height: 6),
          Text(label,
              style: TextStyle(
                  color: color,
                  fontSize: 11,
                  fontWeight: FontWeight.w500)),
        ],
      ),
    );
  }

  // Compact action button used in the per-page toolbar (Retake, Rotate,
  // Crop, Remove) — sized to fit four across one row without overflow.
  Widget _pageActionBtn(
      IconData icon, String label, Color color, VoidCallback onTap) {
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 3),
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, color: color, size: 17),
              const SizedBox(height: 2),
              Text(label,
                  style: TextStyle(
                      fontSize: 9.5,
                      color: color,
                      fontWeight: FontWeight.w600)),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _cornerGuides() {
    const color = Color(0xFFFFD700);
    const size = 24.0;
    const thick = 3.0;
    return [
      Positioned(top: 0, left: 0,
          child: Container(width: size, height: thick, color: color)),
      Positioned(top: 0, left: 0,
          child: Container(width: thick, height: size, color: color)),
      Positioned(top: 0, right: 0,
          child: Container(width: size, height: thick, color: color)),
      Positioned(top: 0, right: 0,
          child: Container(width: thick, height: size, color: color)),
      Positioned(bottom: 0, left: 0,
          child: Container(width: size, height: thick, color: color)),
      Positioned(bottom: 0, left: 0,
          child: Container(width: thick, height: size, color: color)),
      Positioned(bottom: 0, right: 0,
          child: Container(width: size, height: thick, color: color)),
      Positioned(bottom: 0, right: 0,
          child: Container(width: thick, height: size, color: color)),
    ];
  }

  void _showScanTips() {
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1A1A2E),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.only(
          topLeft: Radius.circular(24),
          topRight: Radius.circular(24),
        ),
      ),
      builder: (context) => Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('📸 Scanning Tips',
                style: TextStyle(
                    color: Colors.white,
                    fontSize: 18,
                    fontWeight: FontWeight.bold)),
            const SizedBox(height: 16),
            _tip(Icons.wb_sunny_outlined,
                'Use bright, even lighting for clearer scans'),
            _tip(Icons.crop_free,
                'Keep document flat and fully within the frame'),
            _tip(Icons.camera_alt_outlined,
                'Hold camera steady before tapping the button'),
            _tip(Icons.text_fields_rounded,
                'OCR works BEST on printed or typed text'),
            _tip(Icons.draw_outlined,
                'Handwritten text may not be extracted accurately'),
            _tip(Icons.add_photo_alternate_outlined,
                'Scan multiple pages — tap camera again to add'),
            _tip(Icons.edit_rounded,
                'Always review and edit extracted text before uploading'),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Widget _tip(IconData icon, String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          Icon(icon, color: const Color(0xFFFFD700), size: 20),
          const SizedBox(width: 12),
          Expanded(
            child: Text(text,
                style: const TextStyle(
                    color: Colors.white70, fontSize: 13)),
          ),
        ],
      ),
    );
  }

  // ── EDITOR ───────────────────────────────────────────────────
  Widget _buildEditor() {
    return Scaffold(
      backgroundColor: const Color(0xFFF5F6FA),
      body: Column(
        children: [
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
                        height: 3,
                        color: const Color(0xFFFFD700))),
                SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(4, 0, 16, 0),
                    child: Row(
                      children: [
                        IconButton(
                          icon: const Icon(Icons.arrow_back,
                              color: Colors.white),
                          onPressed: () =>
                              setState(() => showEditor = false),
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
                            const Text('BISU Scanner',
                                style: TextStyle(
                                    fontSize: 11,
                                    color: Color(0xFFFFD700),
                                    fontWeight: FontWeight.w700)),
                            Text(
                              '${pages.length} page${pages.length > 1 ? 's' : ''} scanned',
                              style: const TextStyle(
                                  fontSize: 13,
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold),
                            ),
                          ],
                        ),
                        const Spacer(),
                        GestureDetector(
                          onTap: () =>
                              setState(() => showEditor = false),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 6),
                            decoration: BoxDecoration(
                              color: const Color(0xFFFFD700)
                                  .withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(
                                  color: const Color(0xFFFFD700)
                                      .withValues(alpha: 0.5)),
                            ),
                            child: const Row(
                              children: [
                                Icon(Icons.add, color: Color(0xFFFFD700), size: 14),
                                SizedBox(width: 4),
                                Text('Add Page',
                                    style: TextStyle(
                                        color: Color(0xFFFFD700),
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600)),
                              ],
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

          // Revision banner — only shown when this scan was launched
          // as "Upload New Revision" of an existing document, so it's
          // obvious this won't create a brand new, unrelated entry.
          if (isRevision)
            Container(
              width: double.infinity,
              color: Colors.white,
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
              child: Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFF1565C0).withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                      color: const Color(0xFF1565C0).withValues(alpha: 0.3)),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(Icons.difference_outlined,
                        color: Color(0xFF1565C0), size: 16),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'This will be saved as Rev ${widget.revisionNumber ?? 2} of '
                        '"${widget.revisionOfName ?? 'the original document'}" '
                        '(${widget.revisionDocumentCode ?? ''}) — same office and control number, not a new document.',
                        style: const TextStyle(
                            fontSize: 11,
                            color: Color(0xFF1565C0),
                            height: 1.35,
                            fontWeight: FontWeight.w500),
                      ),
                    ),
                  ],
                ),
              ),
            ),

          // Template-mode banner — makes it obvious this scan is
          // defining a new document TYPE, not filing an actual record.
          if (isTemplateMode)
            Container(
              width: double.infinity,
              color: Colors.white,
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
              child: Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFF6A1B9A).withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                      color: const Color(0xFF6A1B9A).withValues(alpha: 0.3)),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(Icons.auto_awesome_rounded,
                        color: Color(0xFF6A1B9A), size: 16),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        isReplacingTemplate
                            ? 'This will replace "${widget.replaceTemplate?['name'] ?? 'this template'}" '
                                'as Rev ${((widget.replaceTemplate?['revision_number'] as int?) ?? 1) + 1} '
                                '— its previous version is kept in History.'
                            : 'Scanning a blank template — this saves as a document '
                                'TYPE other offices\' uploads get auto-matched against, '
                                'not as a filed document itself.',
                        style: const TextStyle(
                            fontSize: 11,
                            color: Color(0xFF6A1B9A),
                            height: 1.35,
                            fontWeight: FontWeight.w500),
                      ),
                    ),
                  ],
                ),
              ),
            ),

          // OCR disclaimer in editor too
          Container(
            width: double.infinity,
            color: Colors.white,
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
            child: Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.amber.shade50,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.amber.shade200),
              ),
              child: const Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.info_outline_rounded,
                      color: Colors.orange, size: 16),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'OCR accuracy may vary for handwritten text. Please review and correct the extracted text below before uploading.',
                      style: TextStyle(
                          fontSize: 11,
                          color: Color(0xFF8A5A00),
                          height: 1.35,
                          fontWeight: FontWeight.w500),
                    ),
                  ),
                ],
              ),
            ),
          ),

          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Page thumbnails
                  if (pages.length > 1) ...[
                    _sectionHeader('1', Icons.collections_outlined,
                        'Scanned Pages',
                        subtitle:
                            '${pages.length} pages captured — tap to select, hold to reorder'),
                    const SizedBox(height: 10),
                    SizedBox(
                      height: 90,
                      child: ReorderableListView(
                        scrollDirection: Axis.horizontal,
                        buildDefaultDragHandles: false,
                        onReorder: _onReorderPages,
                        children: [
                          for (int index = 0;
                              index < pages.length;
                              index++)
                            ReorderableDragStartListener(
                              key: ValueKey(pages[index]),
                              index: index,
                              child: GestureDetector(
                                onTap: () => setState(
                                    () => currentPageIndex = index),
                                child: Container(
                                  margin:
                                      const EdgeInsets.only(right: 10),
                                  width: 64,
                                  decoration: BoxDecoration(
                                    borderRadius:
                                        BorderRadius.circular(10),
                                    border: Border.all(
                                      color: currentPageIndex == index
                                          ? const Color(0xFF003087)
                                          : Colors.grey.shade300,
                                      width: currentPageIndex == index
                                          ? 2.5
                                          : 1,
                                    ),
                                  ),
                                  child: Stack(
                                    children: [
                                      ClipRRect(
                                        borderRadius:
                                            BorderRadius.circular(8),
                                        child: Image.memory(
                                            pages[index],
                                            fit: BoxFit.cover,
                                            width: 64, height: 90),
                                      ),
                                      Positioned(
                                        top: 4, right: 4,
                                        child: Container(
                                          padding: const EdgeInsets
                                              .symmetric(
                                              horizontal: 5,
                                              vertical: 2),
                                          decoration: BoxDecoration(
                                            color: currentPageIndex ==
                                                    index
                                                ? const Color(0xFF003087)
                                                : Colors.black54,
                                            borderRadius:
                                                BorderRadius.circular(
                                                    6),
                                          ),
                                          child: Text('P${index + 1}',
                                              style: const TextStyle(
                                                  color: Colors.white,
                                                  fontSize: 9,
                                                  fontWeight:
                                                      FontWeight.bold)),
                                        ),
                                      ),
                                      Positioned(
                                        bottom: 4, right: 4,
                                        child: GestureDetector(
                                          onTap: () =>
                                              _removePage(index),
                                          child: Container(
                                            padding:
                                                const EdgeInsets.all(3),
                                            decoration:
                                                const BoxDecoration(
                                              color: Colors.red,
                                              shape: BoxShape.circle,
                                            ),
                                            child: const Icon(
                                                Icons.close,
                                                size: 10,
                                                color: Colors.white),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],

                  // Current page preview
                  if (pages.isNotEmpty) ...[
                    Container(
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(16),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.grey.withValues(alpha: 0.1),
                            blurRadius: 10,
                            offset: const Offset(0, 4),
                          ),
                        ],
                      ),
                      child: Column(
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(
                                12, 12, 12, 8),
                            child: Row(
                              children: [
                                Container(
                                  padding: const EdgeInsets.all(6),
                                  decoration: BoxDecoration(
                                    color: Colors.green.withValues(alpha: 0.1),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: const Icon(Icons.check_circle,
                                      color: Colors.green, size: 16),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  'Page ${currentPageIndex + 1} of ${pages.length}',
                                  style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 13),
                                ),
                              ],
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 9),
                            child: Row(
                              children: [
                                _pageActionBtn(
                                  Icons.camera_alt_outlined,
                                  'Retake',
                                  const Color(0xFF003087),
                                  () => _retakePage(currentPageIndex),
                                ),
                                _pageActionBtn(
                                  Icons.rotate_right_rounded,
                                  'Rotate',
                                  const Color(0xFF1565C0),
                                  () => _rotatePage(currentPageIndex),
                                ),
                                _pageActionBtn(
                                  Icons.crop_rounded,
                                  'Crop',
                                  const Color(0xFF6A1B9A),
                                  () => _cropPage(currentPageIndex),
                                ),
                                _pageActionBtn(
                                  Icons.delete_outline_rounded,
                                  'Remove',
                                  Colors.red,
                                  () => _removePage(currentPageIndex),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 10),
                          ClipRRect(
                            borderRadius: const BorderRadius.only(
                              bottomLeft: Radius.circular(16),
                              bottomRight: Radius.circular(16),
                            ),
                            child: Image.memory(
                                pages[currentPageIndex],
                                width: double.infinity,
                                height: 200,
                                fit: BoxFit.cover),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],

                  // Document Title (or Template Name, in template mode)
                  _sectionHeader('2', Icons.description_outlined,
                      isTemplateMode ? 'Template Details' : 'Document Details',
                      subtitle: isTemplateMode
                          ? 'Name this document type, then tap Suggest below'
                          : 'Give this document a clear, searchable title'),
                  const SizedBox(height: 10),
                  _sectionCard(
                    child: TextField(
                      controller: _titleController,
                      decoration: InputDecoration(
                        labelText:
                            isTemplateMode ? 'Template Name' : 'Document Title',
                        labelStyle: const TextStyle(
                            color: Color(0xFF003087), fontSize: 13),
                        hintText: isTemplateMode
                            ? 'e.g. Enrollment Form'
                            : 'e.g. Faculty Meeting Minutes - Aug 2026',
                        hintStyle: TextStyle(
                            color: Colors.grey.shade400, fontSize: 12),
                        prefixIcon: const Icon(Icons.title_rounded,
                            color: Color(0xFF003087), size: 20),
                        filled: true,
                        fillColor: Colors.grey.shade50,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide:
                              BorderSide(color: Colors.grey.shade300),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide:
                              BorderSide(color: Colors.grey.shade300),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: const BorderSide(
                              color: Color(0xFF003087), width: 2),
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 14),
                      ),
                    ),
                  ),
                  if (isTemplateMode) ...[
                    const SizedBox(height: 12),
                    _sectionCard(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // BISU's real form code (e.g. "F-ADF-HRM-015") and
                          // series header (e.g. "Human Resource
                          // Management") — auto-filled by "Suggest" below
                          // when the scanned form's own footer code is
                          // detected, but always editable in case the DCO
                          // is registering a document that doesn't have
                          // one yet, or wants to correct it.
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _formCodeController,
                                  decoration: InputDecoration(
                                    labelText: 'Form Code',
                                    labelStyle: const TextStyle(
                                        color: Color(0xFF003087),
                                        fontSize: 13),
                                    hintText: 'F-ADF-HRM-015',
                                    hintStyle: TextStyle(
                                        color: Colors.grey.shade400,
                                        fontSize: 12),
                                    filled: true,
                                    fillColor: Colors.grey.shade50,
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(10),
                                      borderSide: BorderSide(
                                          color: Colors.grey.shade300),
                                    ),
                                    contentPadding:
                                        const EdgeInsets.symmetric(
                                            horizontal: 16, vertical: 14),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: TextField(
                                  controller: _seriesLabelController,
                                  decoration: InputDecoration(
                                    labelText: 'Division / Series',
                                    labelStyle: const TextStyle(
                                        color: Color(0xFF003087),
                                        fontSize: 13),
                                    hintText: 'Human Resource Management',
                                    hintStyle: TextStyle(
                                        color: Colors.grey.shade400,
                                        fontSize: 12),
                                    filled: true,
                                    fillColor: Colors.grey.shade50,
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(10),
                                      borderSide: BorderSide(
                                          color: Colors.grey.shade300),
                                    ),
                                    contentPadding:
                                        const EdgeInsets.symmetric(
                                            horizontal: 16, vertical: 14),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: _keywordsController,
                            maxLines: 2,
                            decoration: InputDecoration(
                              labelText: 'Keywords (comma-separated)',
                              labelStyle: const TextStyle(
                                  color: Color(0xFF003087), fontSize: 13),
                              hintText: 'enrollment, enrolment, class list',
                              hintStyle: TextStyle(
                                  color: Colors.grey.shade400, fontSize: 12),
                              filled: true,
                              fillColor: Colors.grey.shade50,
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                                borderSide:
                                    BorderSide(color: Colors.grey.shade300),
                              ),
                              contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 16, vertical: 14),
                            ),
                          ),
                          if (_exampleKeywordsFor(selectedCategoryId)
                              .isNotEmpty)
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.all(10),
                              margin: const EdgeInsets.only(top: 10),
                              decoration: BoxDecoration(
                                color: const Color(0xFF00838F)
                                    .withValues(alpha: 0.08),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                    color: const Color(0xFF00838F)
                                        .withValues(alpha: 0.25)),
                              ),
                              child: Text(
                                'Words this office already uses: '
                                '${_exampleKeywordsFor(selectedCategoryId)}\n'
                                'Pick just the ones specific to THIS '
                                'document type, not the whole list.',
                                style: const TextStyle(
                                    fontSize: 11,
                                    color: Color(0xFF00838F),
                                    height: 1.3),
                              ),
                            ),
                          const SizedBox(height: 10),
                          SizedBox(
                            width: double.infinity,
                            child: OutlinedButton.icon(
                              onPressed: _suggestOfficeAndKeywords,
                              icon: const Icon(Icons.auto_awesome_rounded,
                                  size: 18, color: Color(0xFF003087)),
                              label: const Text(
                                  'Suggest office, code & keywords from scanned text',
                                  style: TextStyle(color: Color(0xFF003087))),
                              style: OutlinedButton.styleFrom(
                                side: const BorderSide(
                                    color: Color(0xFF003087)),
                                padding: const EdgeInsets.symmetric(
                                    vertical: 12),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 18),

                  // Extracted text
                  _sectionHeader(
                    '3',
                    Icons.text_snippet_outlined,
                    'Extracted Text',
                    subtitle: 'Editable — correct any OCR mistakes before uploading',
                    trailing: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: Colors.orange.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Row(
                        children: [
                          Icon(Icons.edit_rounded,
                              color: Colors.orange, size: 12),
                          SizedBox(width: 4),
                          Text('Review',
                              style: TextStyle(
                                  color: Colors.orange,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w600)),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Container(
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                          color: const Color(0xFF003087).withValues(alpha: 0.25)),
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
                        // Text toolbar
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 8),
                          decoration: BoxDecoration(
                            color: const Color(0xFF003087)
                                .withValues(alpha: 0.04),
                            borderRadius: const BorderRadius.only(
                              topLeft: Radius.circular(12),
                              topRight: Radius.circular(12),
                            ),
                          ),
                          child: Row(
                            children: [
                              _styleBtn('B', isBold,
                                  () => setState(() => isBold = !isBold),
                                  bold: true),
                              const SizedBox(width: 4),
                              _styleBtn('I', isItalic,
                                  () => setState(
                                      () => isItalic = !isItalic),
                                  italic: true),
                              const SizedBox(width: 4),
                              _styleBtn('U', isUnderline,
                                  () => setState(
                                      () => isUnderline = !isUnderline)),
                              const SizedBox(width: 8),
                              ...alignmentOptions.map((a) => Padding(
                                    padding:
                                        const EdgeInsets.only(right: 4),
                                    child: GestureDetector(
                                      onTap: () => setState(
                                          () => selectedAlignment = a),
                                      child: Container(
                                        padding: const EdgeInsets.all(6),
                                        decoration: BoxDecoration(
                                          color: selectedAlignment == a
                                              ? const Color(0xFF003087)
                                              : Colors.transparent,
                                          borderRadius:
                                              BorderRadius.circular(6),
                                        ),
                                        child: Icon(
                                          a == 'Left'
                                              ? Icons.format_align_left
                                              : a == 'Center'
                                                  ? Icons
                                                      .format_align_center
                                                  : a == 'Right'
                                                      ? Icons
                                                          .format_align_right
                                                      : Icons
                                                          .format_align_justify,
                                          size: 16,
                                          color: selectedAlignment == a
                                              ? Colors.white
                                              : Colors.grey,
                                        ),
                                      ),
                                    ),
                                  )),
                            ],
                          ),
                        ),
                        TextField(
                          controller: _textController,
                          maxLines: 8,
                          style: TextStyle(
                            fontSize: fontSize,
                            fontWeight: isBold
                                ? FontWeight.bold
                                : FontWeight.normal,
                            fontStyle: isItalic
                                ? FontStyle.italic
                                : FontStyle.normal,
                            decoration: isUnderline
                                ? TextDecoration.underline
                                : TextDecoration.none,
                          ),
                          textAlign:
                              selectedAlignment == 'Center'
                                  ? TextAlign.center
                                  : selectedAlignment == 'Right'
                                      ? TextAlign.right
                                      : TextAlign.left,
                          decoration: InputDecoration(
                            hintText:
                                'Extracted text appears here — tap to edit...',
                            hintStyle: TextStyle(
                                color: Colors.grey.shade400,
                                fontSize: 12),
                            border: InputBorder.none,
                            contentPadding:
                                const EdgeInsets.all(14),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),

                  // Export type
                  _sectionHeader('4', Icons.save_alt_outlined, 'Save As',
                      subtitle: 'Choose the file format for this document'),
                  const SizedBox(height: 10),
                  Row(
                    children: exportTypes.map((type) {
                      final isSelected = selectedExportType == type;
                      return Expanded(
                        child: GestureDetector(
                          onTap: () => setState(
                              () => selectedExportType = type),
                          child: Container(
                            margin: const EdgeInsets.only(right: 8),
                            padding: const EdgeInsets.symmetric(
                                vertical: 14),
                            decoration: BoxDecoration(
                              color: isSelected
                                  ? const Color(0xFF003087)
                                  : Colors.white,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: isSelected
                                    ? const Color(0xFF003087)
                                    : Colors.grey.shade200,
                              ),
                              boxShadow: [
                                BoxShadow(
                                  color: isSelected
                                      ? const Color(0xFF003087)
                                          .withValues(alpha: 0.2)
                                      : Colors.grey.withValues(alpha: 0.06),
                                  blurRadius: 8,
                                  offset: const Offset(0, 3),
                                ),
                              ],
                            ),
                            child: Column(
                              children: [
                                Icon(
                                  type == 'PDF'
                                      ? Icons.picture_as_pdf
                                      : type == 'TXT'
                                          ? Icons.text_snippet
                                          : Icons.image,
                                  color: isSelected
                                      ? Colors.white
                                      : Colors.grey.shade400,
                                  size: 24,
                                ),
                                const SizedBox(height: 6),
                                Text(type,
                                    style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: isSelected
                                            ? Colors.white
                                            : Colors.grey.shade500)),
                              ],
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 16),

                  // PDF options - EXPANDED
                  if (selectedExportType == 'PDF') ...[
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: Colors.grey.shade100),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.all(6),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF003087)
                                      .withValues(alpha: 0.08),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: const Icon(Icons.tune,
                                    color: Color(0xFF003087), size: 16),
                              ),
                              const SizedBox(width: 10),
                              const Expanded(
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.start,
                                  children: [
                                    Text('PDF Options',
                                        style: TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.bold,
                                            color: Color(0xFF003087))),
                                    SizedBox(height: 2),
                                    Text('Formatting applied to the exported file',
                                        style: TextStyle(
                                            fontSize: 10.5,
                                            color: Color(0xFF8A93A6))),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 14),
                          Divider(color: Colors.grey.shade200, height: 1),
                          const SizedBox(height: 14),

                          // Row 1: Font + Page Size
                          Row(
                            children: [
                              Expanded(child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  _optionLabel('Font Family'),
                                  _dropdown(
                                      value: selectedFont,
                                      items: fontOptions,
                                      onChanged: (v) => setState(
                                          () => selectedFont = v!)),
                                ],
                              )),
                              const SizedBox(width: 12),
                              Expanded(child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  _optionLabel('Page Size'),
                                  _dropdown(
                                      value: selectedPageSize,
                                      items: pageSizeOptions,
                                      onChanged: (v) => setState(
                                          () => selectedPageSize = v!)),
                                ],
                              )),
                            ],
                          ),
                          const SizedBox(height: 12),

                          // Row 2: Orientation + Margin
                          Row(
                            children: [
                              Expanded(child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  _optionLabel('Orientation'),
                                  _dropdown(
                                      value: selectedOrientation,
                                      items: orientationOptions,
                                      onChanged: (v) => setState(
                                          () => selectedOrientation = v!)),
                                ],
                              )),
                              const SizedBox(width: 12),
                              Expanded(child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  _optionLabel('Margins'),
                                  _dropdown(
                                      value: selectedMargin,
                                      items: marginOptions,
                                      onChanged: (v) => setState(
                                          () => selectedMargin = v!)),
                                ],
                              )),
                            ],
                          ),
                          const SizedBox(height: 12),

                          // Custom margin fields
                          if (selectedMargin == 'Custom') ...[
                            _optionLabel('Custom Margins (pt)'),
                            const SizedBox(height: 6),
                            Row(
                              children: [
                                Expanded(child: _marginField('Top', _topMarginController)),
                                const SizedBox(width: 8),
                                Expanded(child: _marginField('Bottom', _bottomMarginController)),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                Expanded(child: _marginField('Left', _leftMarginController)),
                                const SizedBox(width: 8),
                                Expanded(child: _marginField('Right', _rightMarginController)),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: const Color(0xFF003087).withValues(alpha: 0.05),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: const Text(
                                '1 inch = 72 pt · Normal = 40pt · Narrow = 20pt · Wide = 72pt',
                                style: TextStyle(fontSize: 9, color: Color(0xFF003087)),
                              ),
                            ),
                            const SizedBox(height: 12),
                          ],

                          // Font size dropdown
                          _optionLabel('Font Size'),
                          _dropdown(
                            value: fontSize.toString(),
                            items: fontSizeOptions.map((s) => s.toString()).toList(),
                            onChanged: (v) => setState(
                                () => fontSize = double.parse(v!)),
                          ),
                          const SizedBox(height: 12),

                          // Line spacing dropdown
                          _optionLabel('Line Spacing'),
                          _dropdown(
                            value: lineSpacing.toString(),
                            items: lineSpacingOptions.map((s) => s.toString()).toList(),
                            onChanged: (v) => setState(
                                () => lineSpacing = double.parse(v!)),
                          ),
                          const SizedBox(height: 14),

                          // Toggles
                          _optionLabel('Options'),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(child: _toggleOption(
                                'Show Header',
                                Icons.web_asset_rounded,
                                showHeader,
                                () => setState(() => showHeader = !showHeader),
                              )),
                              const SizedBox(width: 8),
                              Expanded(child: _toggleOption(
                                'Page Numbers',
                                Icons.format_list_numbered_rounded,
                                showPageNumbers,
                                () => setState(() => showPageNumbers = !showPageNumbers),
                              )),
                              const SizedBox(width: 8),
                              Expanded(child: _toggleOption(
                                'Text Border',
                                Icons.border_all_rounded,
                                showBorder,
                                () => setState(() => showBorder = !showBorder),
                              )),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),

                    // Preview button
                    OutlinedButton.icon(
                      onPressed: _previewPDF,
                      icon: const Icon(Icons.preview, size: 18),
                      label: const Text('Preview PDF'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFF003087),
                        side: const BorderSide(
                            color: Color(0xFF003087)),
                        minimumSize: const Size(double.infinity, 48),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],

                  // Round-trip editing — works for any export type (PDF,
                  // TXT, or the JPG page), not just PDF, so it sits
                  // outside the "PDF Options" block above.
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: Colors.grey.shade100),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(6),
                              decoration: BoxDecoration(
                                color: const Color(0xFF00838F)
                                    .withValues(alpha: 0.08),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: const Icon(Icons.edit_document,
                                  color: Color(0xFF00838F), size: 16),
                            ),
                            const SizedBox(width: 10),
                            const Expanded(
                              child: Column(
                                crossAxisAlignment:
                                    CrossAxisAlignment.start,
                                children: [
                                  Text('Edit Externally (Optional)',
                                      style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.bold,
                                          color: Color(0xFF00838F))),
                                  SizedBox(height: 2),
                                  Text(
                                      'Open in Word, Acrobat, or PowerPoint to finish formatting, then attach the saved result',
                                      style: TextStyle(
                                          fontSize: 10.5,
                                          color: Color(0xFF8A93A6))),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: _isOpeningExternally
                                    ? null
                                    : _openScanExternally,
                                icon: _isOpeningExternally
                                    ? const SizedBox(
                                        width: 16,
                                        height: 16,
                                        child: CircularProgressIndicator(
                                            strokeWidth: 2))
                                    : const Icon(Icons.open_in_new_rounded,
                                        size: 16),
                                label: const Text('Open With...',
                                    style: TextStyle(fontSize: 12.5)),
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: const Color(0xFF00838F),
                                  side: const BorderSide(
                                      color: Color(0xFF00838F)),
                                  padding: const EdgeInsets.symmetric(
                                      vertical: 12),
                                  shape: RoundedRectangleBorder(
                                      borderRadius:
                                          BorderRadius.circular(10)),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: _pickAttachedEditedFile,
                                icon: const Icon(Icons.attach_file_rounded,
                                    size: 16),
                                label: const Text('Attach Edited File',
                                    style: TextStyle(fontSize: 12.5)),
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: const Color(0xFF003087),
                                  side: BorderSide(
                                      color: Colors.grey.shade300),
                                  padding: const EdgeInsets.symmetric(
                                      vertical: 12),
                                  shape: RoundedRectangleBorder(
                                      borderRadius:
                                          BorderRadius.circular(10)),
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (_attachedEditedFile != null) ...[
                          const SizedBox(height: 10),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 10),
                            decoration: BoxDecoration(
                              color: const Color(0xFF2E7D32)
                                  .withValues(alpha: 0.08),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                  color: const Color(0xFF2E7D32)
                                      .withValues(alpha: 0.25)),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                    _iconForAttachedExt(
                                        _attachedEditedFile!.extension),
                                    color: const Color(0xFF2E7D32),
                                    size: 18),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    'Will upload: ${_attachedEditedFile!.name}',
                                    style: const TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: Color(0xFF2E7D32)),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                GestureDetector(
                                  onTap: _clearAttachedEditedFile,
                                  child: Icon(Icons.close_rounded,
                                      color: Colors.grey.shade600,
                                      size: 18),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),

                  // Category
                  _sectionHeader('5', Icons.folder_special_outlined,
                      'Office Category',
                      subtitle: isRevision
                          ? 'Locked to the document being revised'
                          : hasFixedOffice
                              ? 'Locked to your assigned office'
                              : 'Leave as Auto-classify to let the system suggest one based on content'),
                  const SizedBox(height: 10),
                  if (isRevision || hasFixedOffice)
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: const Color(0xFF00695C).withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                            color: const Color(0xFF00695C).withValues(alpha: 0.3)),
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
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: Colors.grey.shade200),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.grey.withValues(alpha: 0.06),
                            blurRadius: 8,
                            offset: const Offset(0, 3),
                          ),
                        ],
                      ),
                      child: DropdownButtonFormField<String>(
                        initialValue: selectedCategoryId,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          border: InputBorder.none,
                          contentPadding: EdgeInsets.symmetric(
                              horizontal: 16, vertical: 14),
                          prefixIcon: Icon(Icons.folder_special_rounded,
                              color: Color(0xFF003087), size: 20),
                        ),
                        hint: const Text('Auto-classify by office'),
                        items: [
                          const DropdownMenuItem(
                              value: null,
                              child: Text('Auto-classify')),
                          ...categories.map((cat) {
                            final logo = DepartmentLogos.avatar(cat['name'], size: 20);
                            return DropdownMenuItem(
                              value: cat['id'] as String,
                              child: Row(
                                children: [
                                  if (logo != null) ...[
                                    logo,
                                    const SizedBox(width: 8),
                                  ],
                                  Expanded(
                                    child: Text(cat['name'],
                                        overflow: TextOverflow.ellipsis),
                                  ),
                                ],
                              ),
                            );
                          }),
                        ],
                        onChanged: (v) =>
                            setState(() => selectedCategoryId = v),
                      ),
                    ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Icon(Icons.tag_rounded, size: 12, color: Colors.grey.shade400),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          'A Document Control No. (e.g. CCIS-2026-0001) is generated for this office automatically on upload.',
                          style: TextStyle(fontSize: 10, color: Colors.grey.shade500, height: 1.3),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 22),
                  Divider(color: Colors.grey.shade200, height: 1),
                  const SizedBox(height: 18),

                  // Upload button
                  SizedBox(
                    width: double.infinity,
                    height: 54,
                    child: ElevatedButton(
                      onPressed: isUploading ? null : _uploadDocument,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF003087),
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14)),
                        elevation: 3,
                      ),
                      child: isUploading
                          ? const SizedBox(
                              width: 24, height: 24,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white))
                          : Row(
                              mainAxisAlignment:
                                  MainAxisAlignment.center,
                              children: [
                                const Icon(Icons.cloud_upload,
                                    size: 20),
                                const SizedBox(width: 10),
                                Text(
                                  isReplacingTemplate
                                      ? 'SAVE AS REV ${((widget.replaceTemplate?['revision_number'] as int?) ?? 1) + 1}'
                                      : isTemplateMode
                                          ? 'SAVE TEMPLATE'
                                          : _attachedEditedFile != null
                                              ? 'UPLOAD EDITED FILE'
                                              : 'UPLOAD AS $selectedExportType',
                                  style: const TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.bold,
                                      letterSpacing: 0.5),
                                ),
                              ],
                            ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(Icons.verified_user_outlined,
                          size: 12, color: Colors.grey.shade400),
                      const SizedBox(width: 4),
                      Text('This action is recorded in the Audit Trail',
                          style: TextStyle(
                              fontSize: 10.5, color: Colors.grey.shade500)),
                    ],
                  ),
                  const SizedBox(height: 20),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Consistent, "formal form" style section header used throughout the
  /// editor: a numbered navy badge + icon + title, optionally with a
  /// small trailing status chip (e.g. "Review before upload").
  Widget _sectionHeader(String step, IconData icon, String title,
      {Widget? trailing, String? subtitle}) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 22,
          height: 22,
          alignment: Alignment.center,
          decoration: const BoxDecoration(
            color: Color(0xFF003087),
            shape: BoxShape.circle,
          ),
          child: Text(
            step,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 11,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Icon(icon, color: const Color(0xFF003087), size: 16),
        const SizedBox(width: 6),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title,
                  style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF003087))),
              if (subtitle != null) ...[
                const SizedBox(height: 2),
                Text(subtitle,
                    style: TextStyle(
                        fontSize: 10.5,
                        color: Colors.grey.shade500,
                        height: 1.3)),
              ],
            ],
          ),
        ),
        ?trailing,
      ],
    );
  }

  /// Wraps section content in the same elevated white card look used
  /// across the editor (Extracted Text, PDF Options) so every section
  /// reads as one consistent, formal document form instead of a mix of
  /// bare fields and cards.
  Widget _sectionCard({required Widget child, EdgeInsetsGeometry? padding}) {
    return Container(
      width: double.infinity,
      padding: padding ?? const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.grey.shade200),
        boxShadow: [
          BoxShadow(
            color: Colors.grey.withValues(alpha: 0.06),
            blurRadius: 8,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: child,
    );
  }

  Widget _optionLabel(String label) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Text(label,
          style: TextStyle(
              fontSize: 11,
              color: Colors.grey.shade500,
              fontWeight: FontWeight.w600)),
    );
  }

  Widget _toggleOption(
      String label, IconData icon, bool value, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
        decoration: BoxDecoration(
          color: value
              ? const Color(0xFF003087).withValues(alpha: 0.1)
              : Colors.grey.shade100,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: value
                ? const Color(0xFF003087).withValues(alpha: 0.3)
                : Colors.grey.shade300,
          ),
        ),
        child: Column(
          children: [
            Icon(icon,
                color: value
                    ? const Color(0xFF003087)
                    : Colors.grey.shade400,
                size: 18),
            const SizedBox(height: 4),
            Text(label,
                textAlign: TextAlign.center,
                style: TextStyle(
                    fontSize: 9,
                    color: value
                        ? const Color(0xFF003087)
                        : Colors.grey.shade500,
                    fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            Container(
              width: 28,
              height: 14,
              decoration: BoxDecoration(
                color: value ? const Color(0xFF003087) : Colors.grey.shade300,
                borderRadius: BorderRadius.circular(7),
              ),
              child: Align(
                alignment:
                    value ? Alignment.centerRight : Alignment.centerLeft,
                child: Container(
                  width: 10, height: 10,
                  margin: const EdgeInsets.symmetric(horizontal: 2),
                  decoration: const BoxDecoration(
                    color: Colors.white,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _styleBtn(String label, bool isActive, VoidCallback onTap,
      {bool bold = false, bool italic = false}) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 32, height: 32,
        decoration: BoxDecoration(
          color: isActive
              ? const Color(0xFF003087)
              : Colors.grey.shade100,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: isActive
                ? const Color(0xFF003087)
                : Colors.grey.shade300,
          ),
        ),
        child: Center(
          child: Text(label,
              style: TextStyle(
                fontSize: 14,
                fontWeight: bold ? FontWeight.bold : FontWeight.normal,
                fontStyle: italic ? FontStyle.italic : FontStyle.normal,
                color: isActive ? Colors.white : Colors.grey,
              )),
        ),
      ),
    );
  }

  Widget _marginField(String label, TextEditingController ctrl) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: TextStyle(
                fontSize: 10,
                color: Colors.grey.shade500,
                fontWeight: FontWeight.w600)),
        const SizedBox(height: 4),
        TextField(
          controller: ctrl,
          keyboardType: TextInputType.number,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            suffixText: 'pt',
            suffixStyle: TextStyle(
                fontSize: 11, color: Colors.grey.shade400),
            filled: true,
            fillColor: Colors.grey.shade50,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: BorderSide(color: Colors.grey.shade200),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: BorderSide(color: Colors.grey.shade200),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: const BorderSide(
                  color: Color(0xFF003087), width: 2),
            ),
            contentPadding: const EdgeInsets.symmetric(
                horizontal: 10, vertical: 10),
          ),
          style: const TextStyle(fontSize: 12),
        ),
      ],
    );
  }

  Widget _dropdown({
    required String value,
    required List<String> items,
    required void Function(String?) onChanged,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: Colors.grey.shade50,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.grey.shade200),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: value,
          isExpanded: true,
          style: const TextStyle(fontSize: 12, color: Colors.black87),
          items: items
              .map((item) =>
                  DropdownMenuItem(value: item, child: Text(item)))
              .toList(),
          onChanged: onChanged,
        ),
      ),
    );
  }
}
