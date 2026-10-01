import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show compute;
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
import 'package:archive/archive.dart';
import 'package:xml/xml.dart' as xml;
import 'classification_rules.dart';
import 'document_code_parser.dart';
import 'activity_logger.dart';
import 'document_code.dart';
import 'department_logos.dart';
import 'office_clusters.dart';

// The placeholder a DCO-registered .docx template's body should contain
// to mark exactly where a matched scan's recognized text gets inserted —
// e.g. a paragraph that just reads "[[CONTENT]]" (see the hint shown in
// manage_templates_screen.dart's template file upload). Matching is
// case/whitespace-insensitive so a stray space or capitalization doesn't
// silently break it.
final RegExp _docxContentPlaceholder =
    RegExp(r'\[\[\s*CONTENT\s*\]\]', caseSensitive: false);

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

  // A matched template's own file, keyed by its storage URL — this one
  // scan screen often downloads the SAME registered template more than
  // once (a live preview/"Open With" pass, then the real Save), and
  // without this every one of those re-fetches the full file over the
  // network again. Cleared automatically whenever the screen itself is
  // disposed (it's never persisted), so this is purely a this-scan,
  // in-memory convenience, never a source of a stale file across scans.
  final Map<String, Uint8List> _templateByteCache = {};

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

  // Every division code (a footer code's 3rd segment, e.g. "HRM" in
  // "F-ADF-HRM-015") actually used by one of THIS office's own
  // registered templates — read directly off their stored form_code,
  // never from the categories table. The cross-office guards below
  // also check ClassificationRules.classifyDocument's own verdict, but
  // that depends on resolving a full category id for the scanned
  // code — which silently fails, and falls through to a keyword guess
  // against this office's own templates as if no code had been found
  // at all, the moment a scanned division isn't mapped to any
  // registered category yet (no "Administrative Services" category
  // exists in Manage Document Codes, say, even though "ADM" itself is
  // a perfectly real, recognized division). This doesn't need that
  // resolution to work at all — it only asks whether the scanned
  // code's division is one this office's own forms actually use.
  Set<String> get _myOwnDivisions => _myTemplates
      .map((t) => DocumentCodeParser.parse((t['form_code'] ?? '').toString())
          ?.division)
      .whereType<String>()
      .toSet();

  String? get _myOfficeName {
    if (_myOfficeCategoryId == null) return null;
    final match = categories.firstWhere(
      (c) => c['id'] == _myOfficeCategoryId,
      orElse: () => const {},
    );
    return OfficeClusters.displayName(match['name'] as String?);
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

      // A fixed-office account can only ever scan its OWN office's
      // documents — checked right here, the instant OCR reads the
      // page, instead of waiting until Save/Upload. Confirmed against
      // a real test scan: the code DOES get read correctly (e.g.
      // "F-ADF-ADM-011", division "ADM") — the earlier attempts at
      // this still "scanning" weren't a detection failure, they just
      // only blocked the final Save step, so a scan that was never
      // taken that far still looked like it "worked". Rejecting here
      // instead means the page is never even added to the scan, so
      // there's nothing left to accidentally keep filling in a title
      // for and saving. (_uploadDocument still carries its own copy of
      // this same check too, for the case of a multi-page scan where a
      // LATER page turns out to be the foreign one.)
      if (hasFixedOffice) {
        final detectedCode = DocumentCodeParser.parse(text);
        final myDivisions = _myOwnDivisions;
        if (detectedCode != null &&
            myDivisions.isNotEmpty &&
            !myDivisions.contains(detectedCode.division)) {
          setState(() => isProcessing = false);
          final friendlyName = DocumentCodeParser.divisionName(
              detectedCode.cluster, detectedCode.division);
          await _showForeignOfficeDialog(
              friendlyName ?? detectedCode.division, detectedCode.canonical);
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
      // Rebuilt into real reading order (see _reconstructReadingOrder)
      // rather than ML Kit's own block order — which does NOT reliably
      // match how the page reads, most visibly on anything laid out in
      // columns (like this form's "ITEM | DESCRIPTION" table, where
      // the two columns come back as unrelated blocks). This still
      // contains every character ML Kit recognized, including the
      // printed footer code (e.g. "F-ADF-HRM-015") — it only ever
      // reorders/regroups text, never removes any, so
      // ClassificationRules.classifyDocument (which reads this same
      // text to match the scan to a template) keeps working exactly as
      // before. Any actual trimming for how the text looks inside the
      // filled .docx happens later, on a throwaway copy — see
      // _bodyOnlyForDocx, used only at fill time.
      return _reconstructReadingOrder(result);
    } catch (e) {
      return '';
    }
  }

  // ML Kit groups recognized text into blocks, but neither the block
  // order nor a block's own line order reliably matches how a human
  // reads the page — most visible on anything laid out in columns: a
  // left column and its matching right column (an "ITEM | DESCRIPTION"
  // table row, a label and its value side by side) come back as two
  // separate, unrelated blocks, often nowhere near each other in the
  // result. This throws that grouping away and rebuilds it purely from
  // where each line actually sits: every recognized line, sorted
  // top-to-bottom by its own position, and any lines whose vertical
  // span substantially overlaps (so: sitting on the same visual row)
  // joined left-to-right onto one line — separated by a run of spaces,
  // same as someone would type a table in plain text — instead of
  // scattering them as unrelated, separate lines.
  String _reconstructReadingOrder(RecognizedText result) {
    final allLines = <TextLine>[
      for (final block in result.blocks) ...block.lines,
    ];
    if (allLines.isEmpty) return result.text;

    allLines.sort(
        (a, b) => a.boundingBox.top.compareTo(b.boundingBox.top));

    final rows = <List<TextLine>>[];
    for (final line in allLines) {
      final box = line.boundingBox;
      final lineHeight = (box.bottom - box.top).abs();
      List<TextLine>? targetRow;
      for (final row in rows) {
        final rowTop =
            row.map((l) => l.boundingBox.top).reduce((a, b) => a < b ? a : b);
        final rowBottom = row
            .map((l) => l.boundingBox.bottom)
            .reduce((a, b) => a > b ? a : b);
        final overlap = (rowBottom < box.bottom ? rowBottom : box.bottom) -
            (rowTop > box.top ? rowTop : box.top);
        // More than half this line's own height has to fall inside the
        // row's span — generous enough to tolerate the usual baseline
        // jitter between two side-by-side columns, strict enough not
        // to fuse two genuinely separate lines of running text.
        if (overlap > lineHeight * 0.5) {
          targetRow = row;
          break;
        }
      }
      if (targetRow != null) {
        targetRow.add(line);
      } else {
        rows.add([line]);
      }
    }

    final reconstructed = rows.map((row) {
      row.sort((a, b) => a.boundingBox.left.compareTo(b.boundingBox.left));
      return row.map((l) => l.text).join('     ');
    });

    final joined = reconstructed.join('\n');
    return joined.trim().isEmpty ? result.text : joined;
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

  // Shown the moment OCR reads a printed footer code whose division
  // doesn't belong to this account's own fixed office (see
  // _myOwnDivisions) — a hard stop, not a choice like
  // _confirmNoTextDetected above: there's no legitimate reason for
  // this office to be scanning that document, so the only action is
  // acknowledging it and retaking/removing the page.
  Future<void> _showForeignOfficeDialog(
      String scannedOfficeName, String scannedCode) async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.red.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Icon(Icons.block_rounded,
                  color: Colors.red, size: 20),
            ),
            const SizedBox(width: 10),
            const Expanded(
              child:
                  Text('Not Your Office\'s Document', style: TextStyle(fontSize: 15)),
            ),
          ],
        ),
        content: Text(
          'This page\'s printed code ($scannedCode) belongs to '
          '$scannedOfficeName, not ${_myOfficeName ?? 'your office'}. '
          'It wasn\'t added to this scan — scan it from that office\'s '
          'own account instead, or ask the DCO to handle it.',
          style: const TextStyle(fontSize: 13, height: 1.4),
        ),
        actions: [
          ElevatedButton(
            onPressed: () => Navigator.pop(context),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF003087),
              foregroundColor: Colors.white,
              shape:
                  RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
            child: const Text('OK'),
          ),
        ],
      ),
    );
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

  Future<Uint8List> _generatePDF({
    String? documentCode,
    String? officeName,
    String? uploaderName,
    String? uploaderRole,
    int revisionNumber = 1,
    // Which registered document type (see manage_templates_screen.dart)
    // this scan was matched to — printed in the footer alongside the
    // DMS's own sequential Document Control No. so the exported file
    // also shows BISU's own official form code/name for that document
    // type, not just the internal tracking number. Both null when the
    // scan wasn't matched to any registered template (e.g. the DCO's
    // own uploads, which aren't held to a fixed template set).
    String? templateFormCode,
    String? templateName,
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
    // officeName itself stays the bare code above (that's what the logo
    // lookup keys on) — only the text actually printed on the page below
    // should read out the full office name.
    final officeDisplayName = OfficeClusters.displayName(officeName);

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
        footer: (showPageNumbers ||
                documentCode != null ||
                (templateFormCode ?? '').isNotEmpty ||
                (templateName ?? '').isNotEmpty)
            ? (context) => pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.stretch,
                  children: [
                    // The "Document Type" line is shown whenever a
                    // template was matched, even with no Document
                    // Control No. yet — that number only gets issued at
                    // actual save time (it's a real atomic sequence, not
                    // something Preview should burn a number from just
                    // to show what the file will look like), but the
                    // matched template itself is already known and
                    // should show up in Preview too, not just the final
                    // saved file.
                    if (documentCode != null ||
                        (templateFormCode ?? '').isNotEmpty ||
                        (templateName ?? '').isNotEmpty) ...[
                      pw.Divider(
                          color: PdfColor.fromHex('CCCCCC'), thickness: 0.5),
                      pw.SizedBox(height: 2),
                      if (documentCode != null)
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
                              'Office: ${officeDisplayName.isEmpty ? 'Uncategorized' : officeDisplayName}',
                              style: const pw.TextStyle(
                                  fontSize: 7.5, color: PdfColors.grey700),
                            ),
                          ],
                        ),
                      if ((templateFormCode ?? '').isNotEmpty ||
                          (templateName ?? '').isNotEmpty) ...[
                        if (documentCode != null) pw.SizedBox(height: 1),
                        pw.Text(
                          'Document Type: '
                          '${(templateFormCode ?? '').isNotEmpty ? templateFormCode : ''}'
                          '${(templateFormCode ?? '').isNotEmpty && (templateName ?? '').isNotEmpty ? ' · ' : ''}'
                          '${templateName ?? ''}',
                          style: pw.TextStyle(
                              fontSize: 7.5,
                              color: PdfColor.fromHex('003087'),
                              fontWeight: pw.FontWeight.bold),
                        ),
                      ],
                      if (documentCode != null &&
                          (uploaderName ?? '').isNotEmpty) ...[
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
          // moving the border to pageTheme) was correct but beside the
          // point: this bare Text was never actually allowed to span
          // pages, so any scan whose text was taller than one page —
          // regardless of border/header settings — hit this exact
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
    final officeDisplayName = OfficeClusters.displayName(officeName);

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
      successMessage =
          'Template "$templateName" saved to ${officeDisplayName.isEmpty ? "office" : officeDisplayName}';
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

  // Same footer-code-first / keyword-fallback matching _uploadDocument
  // runs below, but as a read-only lookup — used by "Open With..." to
  // decide whether a REGISTERED template's own reference file (see
  // manage_templates_screen.dart's Form Code / file upload) should be
  // opened for editing instead of a freshly-generated, generic scan
  // export. Kept deliberately separate from _uploadDocument's own
  // matching (rather than sharing one method) so this can be called
  // safely at any time — e.g. before the office/control-number/file
  // work that method only does once it's actually saving — without
  // touching that already-working save path.
  //
  // Returns null for a revision (which always keeps its original
  // document, never a freshly-matched template) or when nothing in this
  // office's registered document types matches the current scan.
  Map<String, dynamic>? _matchTemplateForCurrentScan() {
    if (isRevision) return null;
    final scanText = '${_titleController.text} ${_textController.text}';
    final classification = ClassificationRules.classifyDocument(
      scanText,
      categories,
      allTemplates: _allTemplates,
      officeTemplates: _myTemplates,
    );
    final resolvedCategoryId = hasFixedOffice
        ? _myOfficeCategoryId
        : (selectedCategoryId ?? classification.categoryId);
    final codeMatchUsable = classification.isCodeMatch &&
        (!hasFixedOffice || classification.categoryId == resolvedCategoryId);
    if (codeMatchUsable && classification.templateId != null) {
      final match = _allTemplates.firstWhere(
          (t) => t['id'] == classification.templateId,
          orElse: () => const {});
      return match.isEmpty ? null : match;
    }
    // A printed code WAS found, and it names a real office — just not
    // this account's own one (e.g. an ADM form scanned from the HRM
    // account). That's a confident "this isn't ours" signal, not "no
    // match, fall back to a guess" — never let a keyword match or the
    // single-template last resort below quietly pretend some other
    // office's document is this office's own. Two checks, since either
    // one alone can miss it: classifyDocument's own verdict (works even
    // when the code's division has no registered template anywhere),
    // and a direct division comparison against this office's OWN
    // templates (works even when classifyDocument couldn't resolve a
    // category for that division at all — see _myOwnDivisions).
    // (_uploadDocument carries the same two guards, where a hit
    // actually rejects the save with an explanation instead of just
    // showing no match here.)
    final crossOfficeCode = hasFixedOffice &&
        classification.isCodeMatch &&
        classification.categoryId != null &&
        classification.categoryId != resolvedCategoryId;
    final rawCode = DocumentCodeParser.parse(scanText);
    final myDivisions = _myOwnDivisions;
    final foreignDivisionCode = hasFixedOffice &&
        rawCode != null &&
        myDivisions.isNotEmpty &&
        !myDivisions.contains(rawCode.division);
    if (crossOfficeCode || foreignDivisionCode) return null;
    if (hasFixedOffice) {
      final templateId =
          ClassificationRules.suggestTemplateId(scanText, _myTemplates);
      if (templateId != null) {
        final match = _myTemplates.firstWhere((t) => t['id'] == templateId,
            orElse: () => const {});
        if (match.isNotEmpty) return match;
      }
      // Nothing matched by footer code or by keyword — there is no
      // longer a "well, this office only has one template, so it must
      // be that one" guess here. That used to apply even to a scan
      // with NO printed code and NO keyword overlap at all (a plain
      // letter with nobody's footer on it, say), which is exactly the
      // access-scoping rule above exists to prevent: zero real
      // evidence this document is even this office's. An office with
      // one template now just shows no match in Preview/Open With
      // until a code or a keyword actually hits — same as any other
      // office — rather than guessing.
      return null;
    }
    return null;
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

      // Test Case 9: a scan that matches no office by code or keyword
      // must never be filed under a guessed "Uncategorized" bucket — the
      // same rule _uploadAsTemplate already applies above for templates.
      // This only triggers when nothing already pins the office (no
      // footer code, no keyword match, and the DCO never picked one
      // manually below); a revision always keeps its original document's
      // office and a fixed-office account always files into its own, so
      // neither of those reaches here. Throwing now — before the file is
      // generated/uploaded or a control number is issued — is caught by
      // _uploadDocument's catch below, which leaves the scanned pages
      // and text exactly as they were so the DCO/Staff member can just
      // pick an office from the dropdown and tap Save again.
      if (resolvedCategoryId == null) {
        throw Exception('Couldn\'t detect an office for this document — '
            'pick one manually below, or tap "Suggest" first, before saving.');
      }

      // A fixed-office account (Admin/Staff) can only ever file into
      // its OWN office — but a printed code that clearly names a
      // DIFFERENT, real office (e.g. an ADM form scanned from the HRM
      // account) is not the same situation as "no code at all, fall
      // back to a keyword guess". It's a confident "this document
      // isn't this office's to scan" signal, and it has to stop the
      // save here, before any keyword/last-resort template guessing,
      // control number, or generated file — otherwise the fallbacks
      // below would happily keyword-match it against this office's own
      // templates, or (if this office only has one template
      // registered) silently file it under that one template anyway,
      // which is exactly the bug this guard exists to prevent.
      if (hasFixedOffice &&
          classification.isCodeMatch &&
          classification.categoryId != null &&
          classification.categoryId != resolvedCategoryId) {
        final scannedOfficeRow = categories.firstWhere(
            (c) => c['id'] == classification.categoryId,
            orElse: () => const {});
        final scannedOfficeName =
            OfficeClusters.displayName(scannedOfficeRow['name'] as String?) ??
                scannedOfficeRow['name'] as String? ??
                'a different office';
        throw Exception(
            'This scan\'s printed code belongs to $scannedOfficeName, not '
            '${_myOfficeName ?? 'your office'} — it wasn\'t saved. Scan it '
            'from that office\'s own account instead, or ask the DCO to '
            'handle it.');
      }

      // Second guard, for the same situation: the check above only
      // fires once classifyDocument manages to resolve a full category
      // for the scanned code — which it CAN'T when that division has
      // no registered template anywhere yet (no "Administrative
      // Services"/ADM category exists in Manage Document Codes, say,
      // even though "ADM" itself is a perfectly real, recognized
      // division). classifyDocument then quietly falls through to a
      // keyword guess against THIS office's own templates, as if no
      // code had been found at all — which is how a scan with a clear,
      // readable, but unregistered foreign code could still slip
      // through the check above. This compares the scanned code's
      // division directly against the divisions THIS office's own
      // templates actually use (see _myOwnDivisions) — no category
      // resolution involved, so there's nothing for it to fail at.
      final rawCode = DocumentCodeParser.parse(scanText);
      final myDivisions = _myOwnDivisions;
      if (hasFixedOffice &&
          rawCode != null &&
          myDivisions.isNotEmpty &&
          !myDivisions.contains(rawCode.division)) {
        final friendlyName =
            DocumentCodeParser.divisionName(rawCode.cluster, rawCode.division);
        throw Exception(
            'This scan\'s printed code is for ${friendlyName ?? rawCode.division} '
            '(${rawCode.division}), not ${_myOfficeName ?? 'your office'} — it '
            'wasn\'t saved. Scan it from that office\'s own account instead, or '
            'ask the DCO to handle it.');
      }

      // Second-stage: which specific template/type this is. A
      // code-based match is trusted even when it names a DIFFERENT
      // office than an Admin/Staff account's own fixed one is only
      // meaningful when that code's cluster actually agrees with the
      // office this upload is being filed into — otherwise its
      // template is discarded too (never silently attach a template
      // from an office this document isn't even being filed under),
      // and classification falls back to keyword matching within this
      // account's own templates (_myTemplates), exactly as before.
      //
      // Resolved before the office/control-number work below so that,
      // for a fixed-office account, a missing template can stop the
      // save before anything (a control number, a generated file) is
      // produced for it — see the check right after.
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
          // No more "this office only has one template, so it must be
          // that one" guess when neither a code nor a keyword actually
          // matched. That shortcut is exactly what let a document with
          // NO printed footer code and NO real keyword overlap — a
          // plain letter with nobody's footer on it — get silently
          // accepted and filed as this office's own, which is the one
          // thing the access-scoping check above exists to prevent. A
          // scan with zero real evidence now just hard-fails below with
          // "couldn't be matched", the same as any other office that
          // has more than one template, rather than being guessed.
        }
      }
      final resolvedTemplate = matchedTemplate ?? const {};
      final resolvedTemplateId = resolvedTemplate['id']?.toString();

      // An Admin/Staff account's office is always fixed, so the part
      // that's actually supposed to come from the scan is WHICH
      // document type this is — that's what the footer code (or, failing
      // that, a keyword match against this office's own templates) is
      // for. If neither found anything, this scan can't be matched to a
      // known document at all, so it's declined here rather than filed
      // with no type — same idea as the office-level check above, just
      // one stage further in. The DCO's own uploads aren't held to this
      // (she doesn't work from a fixed set of pre-registered templates
      // the way an office does), so this only applies when hasFixedOffice.
      if (hasFixedOffice && !isRevision && resolvedTemplateId == null) {
        throw Exception(
            'This scan\'s code couldn\'t be matched to any of your office\'s '
            'registered document types. Make sure the form\'s footer/code is '
            'clearly visible in the scan, or ask the DCO to register this as '
            'a template first.');
      }

      final resolvedCategory = categories.firstWhere(
        (c) => c['id'] == resolvedCategoryId,
        orElse: () => const {'name': 'Uncategorized'},
      );
      final officeName = resolvedCategory['name'] as String? ?? 'Uncategorized';
      // officeName stays the bare code (DocumentCode.next matches control
      // numbers against it) — this is only for text actually shown/saved
      // for a person to read: the stamped .txt footer and the success
      // snackbar below.
      final officeDisplayName = OfficeClusters.displayName(officeName);
      final documentCode = isRevision
          ? widget.revisionDocumentCode
          : await DocumentCode.next(officeName);
      final revisionNumber = isRevision ? (widget.revisionNumber ?? 2) : 1;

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

      // Auto-fill straight from the matched template — no manual "Open
      // With" round-trip needed at all: if this office's DCO-registered
      // template for this document type has its own .docx file with a
      // `[[CONTENT]]` placeholder (see _fillDocxTemplate above), download
      // it and drop the scanned text straight into it. Skipped entirely
      // when the user already attached their own edited file below (that
      // deliberate final review always wins), or when there's simply
      // nothing to auto-fill from (no template match, not a .docx, or a
      // template that hasn't been given a placeholder yet) — in which
      // case this just stays null and the existing PDF/TXT/JPG export
      // further down runs exactly as it always has.
      Uint8List? autoFilledTemplateBytes;
      // Set only when a matched template's own file ISN'T a .docx (a
      // .pdf/.doc/.xlsx registered form, say) — there's no auto-fill
      // for those yet, but that's no reason to throw the match away.
      // See the fallback right below where uploadBytes is chosen: using
      // this office's own real, correctly-identified template file
      // as-is is still far closer to right than silently generating a
      // disconnected, generic "Scanned Document" page as if nothing had
      // matched at all — which is exactly what used to happen here,
      // and is why a scan that clearly WAS recognized as "the other
      // template" could still end up saved as a blank generic layout.
      Uint8List? nonDocxTemplateBytes;
      String? nonDocxTemplateExt;
      if (_attachedEditedFile == null) {
        final templateFileUrl = resolvedTemplate['file_url'] as String?;
        if (templateFileUrl != null && templateFileUrl.isNotEmpty) {
          final ext = _templateFileExt(
              templateFileUrl, resolvedTemplate['file_name'] as String?);
          if (ext == 'docx') {
            final rawTemplateBytes = await _downloadTemplateBytes(templateFileUrl);
            if (rawTemplateBytes != null) {
              // Put the pages back in the document's own real order
              // (by its printed "Page X of Y" stamp) before filling —
              // purely local to this save, never touches the live
              // editor/page strip — so the saved file reads correctly
              // even when the office scanned its pages out of order.
              final reordered =
                  _reorderPagesByPrintedStamp(pages, _textController.text);
              autoFilledTemplateBytes = _fillDocxTemplate(
                  rawTemplateBytes,
                  _bodyOnlyForDocx(reordered?.text ?? _textController.text),
                  scannedPages: reordered?.pages ?? pages);
            }
          } else {
            final rawTemplateBytes = await _downloadTemplateBytes(templateFileUrl);
            if (rawTemplateBytes != null) {
              nonDocxTemplateBytes = rawTemplateBytes;
              nonDocxTemplateExt = ext;
            }
          }
        }
      }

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
      } else if (autoFilledTemplateBytes != null) {
        uploadBytes = autoFilledTemplateBytes;
        fileName = 'SCAN_${DateTime.now().millisecondsSinceEpoch}.docx';
        contentType = _extContentType('docx');
        fileTypeForDb = 'docx';
      } else if (nonDocxTemplateBytes != null && nonDocxTemplateExt != null) {
        uploadBytes = nonDocxTemplateBytes;
        fileName =
            'SCAN_${DateTime.now().millisecondsSinceEpoch}.$nonDocxTemplateExt';
        contentType = _extContentType(nonDocxTemplateExt);
        fileTypeForDb = nonDocxTemplateExt;
      } else if (selectedExportType == 'PDF') {
        uploadBytes = await _generatePDF(
          documentCode: documentCode,
          officeName: officeName,
          uploaderName: uploaderName,
          uploaderRole: uploaderRole,
          revisionNumber: revisionNumber,
          templateFormCode: resolvedTemplate['form_code'] as String?,
          templateName: resolvedTemplate['name'] as String?,
        );
        fileName = 'SCAN_${DateTime.now().millisecondsSinceEpoch}.pdf';
        contentType = 'application/pdf';
        fileTypeForDb = 'pdf';
      } else if (selectedExportType == 'TXT') {
        final textBody = _textController.text.isNotEmpty
            ? _textController.text
            : 'No text extracted';
        final revSuffix = revisionNumber > 1 ? ' · Rev $revisionNumber' : '';
        final templateLabel = [
          if ((resolvedTemplate['form_code'] as String?)?.isNotEmpty == true)
            resolvedTemplate['form_code'],
          if ((resolvedTemplate['name'] as String?)?.isNotEmpty == true)
            resolvedTemplate['name'],
        ].join(' · ');
        final stampedText = documentCode != null
            ? '$textBody\n\n---\nDocument Control No.: $documentCode$revSuffix\nOffice: $officeDisplayName'
                '${templateLabel.isNotEmpty ? '\nDocument Type: $templateLabel' : ''}'
                '\nUploaded by: $uploaderName${uploaderRole.isNotEmpty ? ' ($uploaderRole)' : ''}'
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
        autoFilledTemplateBytes != null
            ? 'Auto-filled "${detectedTypeName ?? 'registered template'}" '
                'with your scanned text and uploaded it to $officeDisplayName!'
            : detectedTypeName != null
                ? (matchedByCode
                    ? 'Uploaded to $officeDisplayName · Matched by code '
                        '${classification.matchedCode} · Type: $detectedTypeName'
                    : 'Uploaded to $officeDisplayName · Detected type: $detectedTypeName')
                : matchedByCode
                    ? 'Uploaded to $officeDisplayName · Matched by code '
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
      // Preview should show what Save would actually produce, not a
      // disconnected generic reflow — that's the read-only template
      // lookup Save uses (no document number is issued here — that's a
      // real atomic sequence and Preview shouldn't burn one just to
      // render a preview). When the match has its own registered file:
      //   - a matched .docx template gets auto-filled exactly like Save
      //     does, then opened in Word — there's no way to render a
      //     .docx inside the system print-preview sheet, so "preview"
      //     for a Word template means opening the real, filled-in thing;
      //   - a matched .pdf template's own file is fed straight into the
      //     system print-preview sheet (unfilled — there's no
      //     [[CONTENT]] merge for PDFs), still the actual registered
      //     form rather than a generic page;
      //   - anything else (no match, a download failure, other file
      //     types) falls back to the generic PDF, same as before —
      //     still stamped with the matched template's name/code when
      //     there is one.
      final matchedTemplate = _matchTemplateForCurrentScan();
      final templateFileUrl = matchedTemplate?['file_url'] as String?;
      if (templateFileUrl != null && templateFileUrl.isNotEmpty) {
        final ext = _templateFileExt(
            templateFileUrl, matchedTemplate!['file_name'] as String?);
        if (ext == 'docx') {
          final opened = await _openTemplateFileExternally(
            templateFileUrl,
            matchedTemplate['file_name'] as String?,
            matchedTemplate['name'] as String?,
          );
          if (opened) return;
          // Download/open failed — fall through to the generic PDF below
          // instead of leaving the user with nothing.
        } else if (ext == 'pdf') {
          final rawBytes = await _downloadTemplateBytes(templateFileUrl);
          if (rawBytes != null) {
            await Printing.layoutPdf(onLayout: (format) async => rawBytes);
            return;
          }
        }
      }

      final previewCategoryId =
          hasFixedOffice ? _myOfficeCategoryId : selectedCategoryId;
      final previewCategory = previewCategoryId != null
          ? categories.firstWhere((c) => c['id'] == previewCategoryId,
              orElse: () => const {})
          : const {};
      final pdfBytes = await _generatePDF(
        officeName: previewCategory['name'] as String?,
        templateFormCode: matchedTemplate?['form_code'] as String?,
        templateName: matchedTemplate?['name'] as String?,
      );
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

  // Plain GET over dart:io's HttpClient, consolidated into one Uint8List.
  // Deliberately NOT using Flutter's consolidateHttpClientResponseBytes
  // helper — that one isn't a reliable public export of
  // package:flutter/services.dart across Flutter versions, which is
  // exactly what failed to compile the first time this was tried here.
  // A plain BytesBuilder over the response stream needs nothing beyond
  // dart:io/dart:typed_data, both already imported above. Returns null
  // (never throws) on any failure — a bad URL, no connection, a
  // non-200 response, etc.
  Future<Uint8List?> _downloadBytes(String url) async {
    try {
      final request = await HttpClient().getUrl(Uri.parse(url));
      final response = await request.close();
      if (response.statusCode != 200) return null;
      final bytesBuilder = BytesBuilder(copy: false);
      await for (final chunk in response) {
        bytesBuilder.add(chunk);
      }
      return bytesBuilder.toBytes();
    } catch (_) {
      return null;
    }
  }

  // Same as [_downloadBytes], but for a matched REGISTERED template's
  // own file specifically — reused by every call site that fetches one
  // (preview/"Open With", the real Save, and classification's own
  // lookups), via [_templateByteCache] keyed by the template's storage
  // URL, so scanning one office form doesn't re-download that same
  // template's file over the network two or three times in a row. A
  // failed download is never cached — the next call simply tries again.
  Future<Uint8List?> _downloadTemplateBytes(String url) async {
    final cached = _templateByteCache[url];
    if (cached != null) return cached;
    final bytes = await _downloadBytes(url);
    if (bytes != null) _templateByteCache[url] = bytes;
    return bytes;
  }

  // A template's own file extension, preferring its stored file_name
  // (set at registration time — see manage_templates_screen.dart) and
  // falling back to whatever the storage URL itself ends in.
  String _templateFileExt(String fileUrl, String? fileName) {
    final nameExt = (fileName != null && fileName.contains('.'))
        ? fileName.split('.').last
        : null;
    final urlExt = Uri.parse(fileUrl).path.contains('.')
        ? Uri.parse(fileUrl).path.split('.').last
        : null;
    return (nameExt ?? urlExt ?? 'pdf').toLowerCase();
  }

  // Auto-fills a REGISTERED .docx template with this scan's recognized
  // text — fully automatically, with nothing for the DCO to set up and
  // nothing for the user to retype. Two cases:
  //
  //   1. The template HAS a `[[CONTENT]]` placeholder paragraph
  //      somewhere in its body (see _docxContentPlaceholder above, and
  //      the hint shown when uploading a template in
  //      manage_templates_screen.dart) — that one paragraph is replaced
  //      with one new paragraph per line of [scannedText], reusing its
  //      own formatting so the filled-in content keeps looking like it
  //      belongs there. Everything else in the template is untouched.
  //   2. The template has NO placeholder — true for most of this
  //      campus's real, already-registered templates, which all
  //      predate the placeholder convention. Rather than leaving the
  //      scan untranscribed, every line [scannedText] recognized (the
  //      same lines, dots, and bullets read off the physical page, in
  //      the same order) is appended as a new "— Scanned Content —"
  //      section at the end of the template's own content. The DCO
  //      never has to open Word and mark anything first.
  //
  // A .docx is just a zip of XML files, so this unzips it (package
  // archive), edits word/document.xml as a real XML tree (package xml —
  // not a blind string replace, since Word freely splits one visible
  // phrase across several <w:t> runs), then rezips it.
  //
  // [scannedPages], when given, is the office's own photographed pages
  // (the same bytes shown in the page strip up top) — appended, each on
  // its own new page, AFTER the transcribed text above, so the saved
  // file is the completed official form, a full transcript of what was
  // on the paper, AND a visual copy of the real paper, all in one file.
  // Purely additive: with no pages (the default), this skips that part.
  //
  // Returns null (never throws) only when [templateBytes] isn't a
  // valid .docx — callers should treat null as "couldn't touch this
  // file at all" and fall back to the blank template (or the old
  // generic export) instead.
  //
  // BISU's official forms all share one masthead on every page —
  // "Republic of the Philippines", the university name and address, an
  // "Office of the ___" line, and the "Balance | Integrity |
  // Stewardship | Uprightness" tagline — followed by that page's own
  // title (e.g. "TRAINING ACTIVITY DESIGN"), and end with the same
  // printed footer stamp ("F-ADF-HRM-015 | Rev. 2 | ... | Page X of
  // Y"). All of that is already on the uploaded template itself, so
  // re-transcribing it off the photo only duplicates it in the filled
  // document — and the small seal/ISO badge graphics that sit inside
  // that header band are usually what turns into OCR gibberish (e.g.
  // "TONRhotedon", "ACONc PIRIPHAS").
  //
  // This crops that masthead (and the page's own already-templated
  // title, and the footer stamp) off a COPY of the recognized text,
  // used only for what gets appended into the "— Scanned Content —"
  // section below. It must never touch [_textController.text] /
  // [pageTexts] themselves — those stay the full, untouched OCR
  // output, because ClassificationRules.classifyDocument reads that
  // same footer stamp to match the scan to a template in the first
  // place; cropping it at the source broke matching entirely. This
  // works line-by-line (not by OCR bounding box) so it can run here,
  // safely downstream of classification, on each page's text in turn
  // (pages are joined with the "Page Break" separator used throughout
  // this screen). A page with no masthead line found (e.g. a plain
  // continuation page) is kept exactly as recognized.
  // Plain edit-distance between two strings — used below so a one- or
  // two-letter OCR slip ("Itegrity" for "Integrity", "IAGONG" for
  // "BAGONG") still counts as a match on the landmark word, instead of
  // silently missing it the way an exact substring check would.
  static int _editDistance(String a, String b) {
    final m = a.length, n = b.length;
    final dp = List.generate(m + 1, (_) => List<int>.filled(n + 1, 0));
    for (var i = 0; i <= m; i++) dp[i][0] = i;
    for (var j = 0; j <= n; j++) dp[0][j] = j;
    for (var i = 1; i <= m; i++) {
      for (var j = 1; j <= n; j++) {
        final cost = a[i - 1] == b[j - 1] ? 0 : 1;
        final deletion = dp[i - 1][j] + 1;
        final insertion = dp[i][j - 1] + 1;
        final substitution = dp[i - 1][j - 1] + cost;
        dp[i][j] = [deletion, insertion, substitution].reduce(
            (x, y) => x < y ? x : y);
      }
    }
    return dp[m][n];
  }

  // True if any word in [text] is within [maxDistance] edits of
  // [target] (both compared upper-case). Skips words whose length is
  // wildly different from the target first, purely so this stays fast
  // on a full page of text.
  static bool _fuzzyContainsWord(String text, String target, int maxDistance) {
    final upperTarget = target.toUpperCase();
    for (final word in text.split(RegExp(r'[^A-Za-z]+'))) {
      if (word.isEmpty) continue;
      if ((word.length - upperTarget.length).abs() > maxDistance + 1) continue;
      if (_editDistance(word.toUpperCase(), upperTarget) <= maxDistance) {
        return true;
      }
    }
    return false;
  }

  String _bodyOnlyForDocx(String fullText) {
    const separator = '\n\n─────── Page Break ───────\n\n';
    bool isFooterStamp(String line) {
      final hasRev =
          RegExp(r'\bRev\.?\s*\d', caseSensitive: false).hasMatch(line);
      final hasPageOf = RegExp(r'\bPage\s*\d+\s*of\s*\d+', caseSensitive: false)
          .hasMatch(line);
      return hasRev && hasPageOf;
    }

    // The small seal/certification badges printed in the header of
    // every BISU form — the "Bagong Pilipinas" logo and the
    // "Management System ISO 9001:2015 / TÜV Rheinland CERTIFIED"
    // rosette — are graphics, not real text, but OCR still tries to
    // read the tiny print inside them and is almost always wrong
    // ("TÜVAhointand", "1S0 8001:2016", "BAGONG PILIPINNAS"...).
    // Unlike the masthead block above, ML Kit doesn't reliably return
    // these in top-to-bottom order, so they can surface anywhere in
    // the recognized text, not just at the very top of a page — this
    // catches the ones that still read as clearly badge-shaped
    // wherever they land, rather than only as a prefix.
    bool isBadgeNoise(String rawLine) {
      final deUmlaut = rawLine.replaceAll(RegExp('[ÜŰüű]'), 'U');
      final normalized =
          deUmlaut.replaceAll(RegExp(r'[^A-Za-z0-9]'), '').toUpperCase();
      if (normalized.isEmpty) return false;
      if (normalized.contains('TUV')) return true;
      // Fuzzy, not an exact substring check — OCR mangles this badly
      // and inconsistently from one scan to the next ("IAGONG
      // PILIPIPIAS", "BAGONG PILIPINNAS").
      if (_fuzzyContainsWord(rawLine, 'BAGONG', 2) &&
          _fuzzyContainsWord(rawLine, 'PILIPINAS', 3)) {
        return true;
      }
      if (_fuzzyContainsWord(rawLine, 'CERTIFIED', 2) &&
          rawLine.trim().length <= 14) {
        return true;
      }
      // "ISO 9001:2015" reads as wildly different letters/digits scan
      // to scan ("1S0 8001:2016", "1SO 90012016", "180 3001:2016") —
      // what stays stable is the SHAPE: a short alnum tag immediately
      // followed by one or two digit groups, optionally colon- or
      // dot-separated, nothing else on the line.
      if (RegExp(r'^[A-Za-z0-9]{2,4}\s*\d{3,4}[:.]?\d{2,4}$')
          .hasMatch(rawLine.trim())) {
        return true;
      }
      return false;
    }

    final croppedPages = fullText.split(separator).map((page) {
      final lines = page.split('\n');
      var taglineIndex = -1;
      for (var i = 0; i < lines.length; i++) {
        // Fuzzy — OCR regularly drops or swaps a letter here ("Itegrity"
        // for "Integrity"), and an exact substring check would simply
        // never find the tagline on a scan like that.
        if (_fuzzyContainsWord(lines[i], 'INTEGRITY', 2) &&
            (_fuzzyContainsWord(lines[i], 'BALANCE', 2) ||
                _fuzzyContainsWord(lines[i], 'STEWARDSHIP', 3))) {
          taglineIndex = i;
          break;
        }
      }

      List<String> workingLines;
      if (taglineIndex == -1) {
        // No masthead detected on this page (e.g. a plain continuation
        // page) — keep everything, only the noise filters below apply.
        workingLines = lines;
      } else {
        // ML Kit's RecognizedText.text joins separate text BLOCKS with
        // a blank line (a single '\n' only separates lines within the
        // same block) — and the tagline and the page's own title below
        // it are almost always two different blocks. So the very next
        // line here is often blank, not the title itself; skip over
        // that gap before looking for the title, or the title line
        // below would never get matched and would slip through
        // uncropped.
        var startIndex = taglineIndex + 1;
        while (startIndex < lines.length && lines[startIndex].trim().isEmpty) {
          startIndex++;
        }
        if (startIndex < lines.length &&
            RegExp(r'^[A-Z0-9\s\-&.,()/]+$')
                .hasMatch(lines[startIndex].trim())) {
          startIndex++; // the page's own ALL-CAPS title — already on the template too
        }
        workingLines =
            startIndex >= lines.length ? const [] : lines.sublist(startIndex);
      }

      final body = workingLines
          .where((l) => !isFooterStamp(l) && !isBadgeNoise(l))
          .join('\n');
      return body.trim().isEmpty ? page : body;
    });

    return croppedPages.join(separator);
  }

  // Scanned pages land in [pages]/[pageTexts] in whatever order the
  // user tapped the shutter in — not necessarily the document's own
  // reading order (e.g. physical page 3 scanned before physical page
  // 1). Every BISU form prints a "F-XXX-NNN | Rev. N | date | Page X
  // of Y" stamp at the bottom of every page, so when EVERY captured
  // page's recognized text carries one of these stamps, with the same
  // Y and all of 1..Y present exactly once, this reorders both the
  // photos and the text to match that real physical order. Returns
  // null (change nothing) whenever the stamps don't unambiguously
  // agree — a page missing its footer, a partial subset, two
  // different documents scanned together, or pages already in order —
  // all fall back to capture order instead of risking a wrong guess.
  ({List<Uint8List> pages, String text})? _reorderPagesByPrintedStamp(
      List<Uint8List> imgPages, String joinedText) {
    const separator = '\n\n─────── Page Break ───────\n\n';
    final chunks = joinedText.split(separator);
    if (imgPages.length < 2 || chunks.length != imgPages.length) return null;

    final stampRe = RegExp(r'Page\s*(\d+)\s*of\s*(\d+)', caseSensitive: false);
    final pageNumbers = <int>[];
    int? totalPages;
    for (final chunk in chunks) {
      final matches = stampRe.allMatches(chunk).toList();
      if (matches.isEmpty) return null;
      // The real footer stamp sits at the very bottom of the page —
      // trust the LAST match if more than one "X of Y"-shaped phrase
      // got recognized on that page.
      final m = matches.last;
      final pageNum = int.tryParse(m.group(1)!);
      final total = int.tryParse(m.group(2)!);
      if (pageNum == null || total == null) return null;
      totalPages ??= total;
      if (totalPages != total) return null;
      pageNumbers.add(pageNum);
    }
    if (totalPages != chunks.length) return null;
    final seen = pageNumbers.toSet();
    if (seen.length != pageNumbers.length ||
        !seen.containsAll(List.generate(totalPages!, (i) => i + 1))) {
      return null;
    }

    final order = List<int>.generate(chunks.length, (i) => i)
      ..sort((a, b) => pageNumbers[a].compareTo(pageNumbers[b]));
    if (List.generate(order.length, (i) => i).every((i) => order[i] == i)) {
      return null; // already in the right order — nothing to do
    }
    return (
      pages: [for (final i in order) imgPages[i]],
      text: [for (final i in order) chunks[i]].join(separator),
    );
  }

  // A recognized blank-to-fill field inside a REGISTERED .docx
  // template — e.g. the "Rationale:" caption sitting by itself in a
  // bordered table cell on BISU's standard forms, with empty space
  // below it for someone to write or type into. [container] is the
  // table cell (or the document body, for a template that isn't laid
  // out in a table) that owns [labelParagraph]; [label] is that
  // paragraph's own exact text, used to find the same caption again
  // inside the scanned text. [numeral] is that SAME row's own outline
  // number read straight off the template ("VI" for the row whose
  // caption is "Participants:") when the template lays its fields out
  // with the number in its own column to the left of the caption —
  // null when there isn't one (not a table row, or no such column).
  List<({xml.XmlElement container, xml.XmlElement labelParagraph, String label, String? numeral})>
      _findTemplateFields(xml.XmlDocument xmlDoc) {
    // A short, single-line caption ending in a colon — "Rationale:",
    // "Schedule / Venue:", "Budget Allocation:" all match; a full
    // prose paragraph, or a signature placeholder like
    // "Date: __________" or "<Name & Signature>", doesn't.
    final labelShape = RegExp(r'^[A-Za-z][A-Za-z0-9\s/&(),.\-]{1,58}:$');
    final fields =
        <({xml.XmlElement container, xml.XmlElement labelParagraph, String label, String? numeral})>[];

    void scan(xml.XmlElement container) {
      for (final p in container.findElements('w:p')) {
        final text =
            p.findAllElements('w:t').map((t) => t.innerText).join().trim();
        if (text.isEmpty || !labelShape.hasMatch(text)) continue;
        final numeral = container.name.local == 'tc'
            ? _rowNumeralFor(container)
            : null;
        fields.add((
          container: container,
          labelParagraph: p,
          label: text,
          numeral: numeral,
        ));
      }
    }

    // Table cells first — most of BISU's forms lay their fields out in
    // one bordered table — then any plain body paragraphs that aren't
    // inside a table at all (body.findElements only sees its OWN
    // direct-child paragraphs, so table-contained ones are never
    // double-counted here).
    for (final tc in xmlDoc.findAllElements('w:tc')) {
      scan(tc);
    }
    scan(xmlDoc.findAllElements('w:body').first);

    return fields;
  }

  // The bare roman-numeral token ("VI", not "VI.") printed in the
  // table CELL immediately to the left of [cell], within the same row
  // — the outline-number column BISU's forms put next to every
  // caption. Returns null when [cell] isn't inside a table row at all,
  // or no earlier cell in that row holds just a roman numeral.
  String? _rowNumeralFor(xml.XmlElement cell) {
    final parent = cell.parent;
    if (parent is! xml.XmlElement || parent.name.local != 'tr') return null;
    final cells = parent.findElements('w:tc').toList();
    final myIndex = cells.indexOf(cell);
    if (myIndex <= 0) return null;
    for (var i = myIndex - 1; i >= 0; i--) {
      final text = cells[i]
          .findAllElements('w:t')
          .map((t) => t.innerText)
          .join()
          .trim();
      final m = RegExp(r'^([IVXLCDM]{1,4})\.?$').firstMatch(text);
      if (m != null) return m.group(1);
    }
    return null;
  }

  // Fixes up a garbled outline numeral IN FRONT of a line the scan
  // otherwise recognizably matched to one of [fields]' own captions —
  // e.g. rewrites "DX.     Budget Allocation:" to "IX.     Budget
  // Allocation:" because the template's own "Budget Allocation:" row
  // is numbered "IX" — using the template's OWN printed numeral as
  // ground truth rather than guessing from the garbled letters
  // themselves. Only ever replaces that one leading token (never the
  // caption or spacing around it), and only on a line that already
  // LOOKS like a numbered heading (a short roman-numeral-shaped prefix
  // followed by a period) — a line with no such prefix at all (OCR
  // missed or mangled it beyond recognizing it as roman numerals, e.g.
  // "N." for "IV.") is left exactly as recognized rather than guessed.
  String _correctHeaderNumerals(
      String text,
      List<({xml.XmlElement container, xml.XmlElement labelParagraph, String label, String? numeral})>
          fields) {
    final withNumerals = fields.where((f) => f.numeral != null).toList()
      ..sort((a, b) => b.label.length.compareTo(a.label.length));
    if (withNumerals.isEmpty) return text;

    final leadingNumeral = RegExp(r'^(\s*)([IVXLCDM]{1,4})(\.\s+)');
    final lines = text.split('\n');
    for (var i = 0; i < lines.length; i++) {
      final match = leadingNumeral.firstMatch(lines[i]);
      if (match == null) continue;
      final restOfLine = lines[i].substring(match.end);
      for (final field in withNumerals) {
        if (_labelMatchLength(restOfLine, field.label) != null) {
          lines[i] =
              '${match.group(1)}${field.numeral}${match.group(3)}$restOfLine';
          break;
        }
      }
    }
    return lines.join('\n');
  }

  // How many leading characters of [line] a [label] caption consumes,
  // or null if [label] doesn't open this line closely enough to count.
  // Tolerant of two things real scans hit constantly: (1) a short
  // outline numeral ("VI.", "A.") immediately before the label, since
  // OCR's row reconstruction merges a printed numeral column and its
  // label column into one line whenever they sit at the same height on
  // the page; and (2) the odd dropped/garbled letter in the label
  // itself, the same way the badge/tagline filters above do.
  int? _labelMatchLength(String line, String label) {
    final normalizedLabel = label.trim().toLowerCase();
    if (normalizedLabel.isEmpty) return null;
    final normalizedLine = line.toLowerCase();
    final windowEnd = (normalizedLabel.length + 12).clamp(0, normalizedLine.length);
    final searchWindow = normalizedLine.substring(0, windowEnd);

    final exactIndex = searchWindow.indexOf(normalizedLabel);
    if (exactIndex != -1 &&
        searchWindow.substring(0, exactIndex).trim().length <= 6) {
      return exactIndex + normalizedLabel.length;
    }

    final maxDistance = (normalizedLabel.length / 8).ceil().clamp(1, 4);
    final maxStart = (searchWindow.length - normalizedLabel.length).clamp(0, 8);
    for (var start = 0; start <= maxStart; start++) {
      final end = start + normalizedLabel.length;
      if (end > searchWindow.length) break;
      if (searchWindow.substring(0, start).trim().length > 6) continue;
      final slice = searchWindow.substring(start, end);
      if (_editDistance(slice, normalizedLabel) <= maxDistance) {
        return end;
      }
    }
    return null;
  }

  // Walks the (already cropped) scanned text once, assigning each line
  // to whichever recognized [templateLabels] caption most recently
  // opened — exactly how a reader would: once "Rationale:" is seen,
  // every following line belongs to Rationale until the next
  // recognized caption ("Objectives:") appears. A caption with inline
  // content on the same line ("Schedule / Venue: September 30, 2026")
  // captures that remainder immediately instead of waiting for the
  // next line.
  Map<String, List<String>> _captureFieldValues(
      String scannedBody, List<String> templateLabels) {
    // Longest labels first, so e.g. "Training Evaluation and Final
    // Outcomes:" is tried before any shorter caption that might
    // otherwise match the start of that same line.
    final sortedLabels = [...templateLabels]
      ..sort((a, b) => b.length.compareTo(a.length));

    // A page with no recognized caption of its own (BISU's signature
    // block — "PREPARED BY:", "NOTED BY:", "APPROVED BY:" — never ends
    // in a bare "Label:" the way the content captions above it do)
    // would otherwise just keep draining into whichever caption came
    // last, so these stop an in-progress capture outright instead of
    // letting the names/positions/dates on that page get swept into
    // e.g. "Training Evaluation and Final Outcomes:".
    final stopMarkers = RegExp(
        r'^(PREPARED BY|NOTED BY|RECOMMENDING APPROVAL|APPROVED BY)\b',
        caseSensitive: false);

    final captured = <String, List<String>>{};
    String? currentLabel;
    for (final rawLine in scannedBody.split('\n')) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      if (line.replaceAll('─', '').trim().toLowerCase() == 'page break') {
        continue; // the "─── Page Break ───" marker itself, not content
      }
      if (stopMarkers.hasMatch(line)) {
        currentLabel = null;
        continue;
      }

      String? bestLabel;
      var bestConsumed = -1;
      for (final label in sortedLabels) {
        final consumed = _labelMatchLength(rawLine, label);
        if (consumed != null && consumed > bestConsumed) {
          bestLabel = label;
          bestConsumed = consumed;
        }
      }

      if (bestLabel != null) {
        currentLabel = bestLabel;
        final bucket = captured.putIfAbsent(currentLabel, () => []);
        final remainder = rawLine.substring(bestConsumed.clamp(0, rawLine.length)).trim();
        if (remainder.isNotEmpty && bucket.length < 200) bucket.add(remainder);
        continue;
      }

      if (currentLabel != null && captured[currentLabel]!.length < 200) {
        captured[currentLabel]!.add(line);
      }
    }
    return captured;
  }

  Uint8List? _fillDocxTemplate(
    Uint8List templateBytes,
    String scannedText, {
    List<Uint8List> scannedPages = const [],
  }) {
    try {
      final archive = ZipDecoder().decodeBytes(templateBytes);
      final docEntry = archive.files.firstWhere(
        (f) =>
            f.isFile &&
            f.name.toLowerCase().endsWith('document.xml') &&
            !f.name.toLowerCase().contains('.rels'),
        orElse: () => throw StateError('Not a .docx (no document.xml)'),
      );
      final xmlDoc = xml.XmlDocument.parse(utf8.decode(docEntry.content));

      xml.XmlElement? targetParagraph;
      for (final p in xmlDoc.findAllElements('w:p')) {
        final text = p.findAllElements('w:t').map((t) => t.innerText).join();
        if (_docxContentPlaceholder.hasMatch(text)) {
          targetParagraph = p;
          break;
        }
      }

      // Both bonus steps below only apply on the "no `[[CONTENT]]`
      // marker" path — that marker is the DCO's own deliberate
      // override and always wins exactly as it did before either of
      // these existed.
      List<({xml.XmlElement container, xml.XmlElement labelParagraph, String label, String? numeral})>
          templateFields = const [];
      var correctedScannedText = scannedText;
      if (targetParagraph == null) {
        try {
          templateFields = _findTemplateFields(xmlDoc);
          if (templateFields.isNotEmpty) {
            // Fix up garbled outline numerals ("DX." -> "IX.") using
            // the template's OWN printed numeral as ground truth,
            // before this text is used for anything else below — both
            // the "— Scanned Content —" transcript and the field
            // auto-fill matching read this same corrected copy.
            correctedScannedText =
                _correctHeaderNumerals(scannedText, templateFields);
          }
        } catch (_) {
          // Never let a problem here block the fill entirely.
        }
      }

      final trimmed = correctedScannedText.trim();
      final lines = trimmed.isEmpty
          ? ['(No text was recognized from this scan.)']
          : trimmed.split('\n');

      // Auto-fill the template's OWN blank fields — e.g. drop the
      // recognized Rationale text straight under this form's own
      // "Rationale:" caption — whenever this template is laid out with
      // recognizable "Label:" captions (see _findTemplateFields). This
      // is purely ADDITIVE: the full "— Scanned Content —" transcript
      // still gets appended afterwards exactly as before, so a
      // template whose captions don't match anything in the scan — or
      // isn't laid out this way at all — looks exactly like it did
      // before this was added.
      if (targetParagraph == null && templateFields.isNotEmpty) {
        try {
          final captured = _captureFieldValues(
              trimmed, [for (final f in templateFields) f.label]);
          for (final field in templateFields.reversed) {
            final values = captured[field.label];
            if (values == null || values.isEmpty) continue;
            final index =
                field.container.children.indexOf(field.labelParagraph);
            if (index == -1) continue;
            field.container.children.insertAll(
                index + 1, values.map((v) => _docxTextParagraph(v)));
          }
        } catch (_) {
          // Field auto-fill is a bonus on top of the always-present
          // "Scanned Content" transcript below — never let a problem
          // here block the fill entirely.
        }
      }

      if (targetParagraph != null && targetParagraph.parent != null) {
        // `[[CONTENT]]` found — the precise case: drop the recognized
        // text exactly where the DCO marked it, reusing that
        // paragraph's own <w:pPr> (alignment, spacing, style) on every
        // new line so it keeps looking like it belongs in the template.
        final parent = targetParagraph.parent!;
        final pPrMatches = targetParagraph.findElements('w:pPr');
        final pPr = pPrMatches.isEmpty ? null : pPrMatches.first;
        final newParagraphs =
            lines.map((line) => _docxTextParagraph(line, pPr: pPr)).toList();

        final index = parent.children.indexOf(targetParagraph);
        parent.children.insertAll(index, newParagraphs);
        parent.children.remove(targetParagraph);
      } else {
        // No `[[CONTENT]]` marker — the common case for this campus's
        // existing registered forms, which all predate that convention.
        // Rather than leaving the scan untranscribed, append EVERY line
        // the scanner recognized (in order — the same lines, dots, and
        // bullets the OCR itself saw on the physical page) as a new
        // section at the end of the template's own content, right
        // before the trailing <w:sectPr> (which must stay the body's
        // last child). This is what makes it fully automatic even for
        // a template nobody has touched: the DCO never has to open
        // Word and add a marker first — every matched scan just lands
        // inside the real template, typed out, with nothing for the
        // user to retype.
        final body = xmlDoc.findAllElements('w:body').first;
        final bodyChildren = body.children;
        final sectPrIndex = bodyChildren.indexWhere(
            (n) => n is xml.XmlElement && n.name.local == 'sectPr');
        final appendedText = <xml.XmlElement>[
          _docxPageBreakHeadingParagraph('— Scanned Content —'),
          ...lines.map((line) => _docxTextParagraph(line)),
        ];
        if (sectPrIndex == -1) {
          bodyChildren.addAll(appendedText);
        } else {
          bodyChildren.insertAll(sectPrIndex, appendedText);
        }
      }

      // --- Attach the original scanned photos after the filled content ---
      //
      // A .docx embeds an image in three places that all have to agree:
      // the image bytes themselves (word/media/imageN.jpeg), a
      // relationship entry (word/_rels/document.xml.rels) that gives
      // that file an r:id, and the <w:drawing> in document.xml that
      // references that r:id. All three are built here; none of it
      // touches the template's OWN existing images (logo, letterhead),
      // which are simply carried over untouched like every other part
      // of the zip below.
      final newMediaFiles = <ArchiveFile>[];
      String? newRelsXml;
      bool relsEntryExisted = false;
      String? newContentTypesXml;
      bool contentTypesEntryExisted = false;

      if (scannedPages.isNotEmpty) {
        relsEntryExisted = archive.files.any((f) =>
            f.isFile && f.name.toLowerCase() == 'word/_rels/document.xml.rels');
        final relsDoc = relsEntryExisted
            ? xml.XmlDocument.parse(utf8.decode(archive.files
                .firstWhere((f) =>
                    f.name.toLowerCase() == 'word/_rels/document.xml.rels')
                .content))
            : xml.XmlDocument.parse(
                '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
                '<Relationships xmlns="http://schemas.openxmlformats.org/'
                'package/2006/relationships"></Relationships>');
        final relationshipsRoot = relsDoc.rootElement;

        // Highest existing numeric rId / media index, so new ones can
        // never collide with whatever the template's own
        // logo/letterhead already uses.
        var maxRid = 0;
        for (final rel in relationshipsRoot.findElements('Relationship')) {
          final n = int.tryParse(
              (rel.getAttribute('Id') ?? '').replaceFirst('rId', ''));
          if (n != null && n > maxRid) maxRid = n;
        }
        var maxImageIndex = 0;
        for (final f in archive.files) {
          final m = RegExp(r'word/media/image(\d+)\.', caseSensitive: false)
              .firstMatch(f.name);
          if (m != null) {
            final n = int.tryParse(m.group(1)!);
            if (n != null && n > maxImageIndex) maxImageIndex = n;
          }
        }

        // 6 inches wide (914400 EMU/inch) — fits inside a normal 1"
        // margin on both US Letter and A4 either way up.
        const maxWidthEmu = 5486400;
        final attachedParagraphs = <xml.XmlElement>[
          _docxPageBreakHeadingParagraph(
              '— Original Scanned Document (attached below) —'),
        ];

        for (var i = 0; i < scannedPages.length; i++) {
          final pageBytes = scannedPages[i];
          maxRid++;
          maxImageIndex++;
          final rId = 'rId$maxRid';
          final mediaName = 'image$maxImageIndex.jpeg';

          // Attach a resized, recompressed COPY of the photo here, not
          // the raw camera capture — this is only ever displayed at 6"
          // wide in the saved file, so embedding a full 12MP capture
          // (shot at quality 95 for OCR accuracy, often 2-4 MB each) is
          // pure waste: a typical 4-page scan's saved .docx was coming
          // out past 10 MB, which is what was making both the upload
          // (saving a scan) and every later download (opening/sharing
          // that same file) slow. OCR already ran on the ORIGINAL bytes
          // earlier in the pipeline, and [pages] itself (the editor's
          // own page strip, retake, etc.) is never touched here — only
          // this attached copy is affected.
          var embeddedBytes = pageBytes;
          // Keep the photo's own aspect ratio instead of stretching it.
          var heightEmu = (maxWidthEmu * 1.414).round(); // A4-ish fallback
          try {
            final decoded = img.decodeImage(pageBytes);
            if (decoded != null && decoded.width > 0) {
              heightEmu =
                  (maxWidthEmu * decoded.height / decoded.width).round();
              final resized = decoded.width > 1400
                  ? img.copyResize(decoded, width: 1400)
                  : decoded;
              embeddedBytes =
                  Uint8List.fromList(img.encodeJpg(resized, quality: 72));
            }
          } catch (_) {
            // Keep the original bytes/ratio — one unreadable page
            // should never block attaching the rest.
          }

          newMediaFiles.add(ArchiveFile(
              'word/media/$mediaName', embeddedBytes.length, embeddedBytes));

          relationshipsRoot.children.add(xml.XmlElement.tag(
            'Relationship',
            attributes: [
              xml.XmlAttribute(xml.XmlName.fromString('Id'), rId),
              xml.XmlAttribute(
                xml.XmlName.fromString('Type'),
                'http://schemas.openxmlformats.org/officeDocument/2006/'
                'relationships/image',
              ),
              xml.XmlAttribute(
                  xml.XmlName.fromString('Target'), 'media/$mediaName'),
            ],
          ));

          attachedParagraphs.add(_docxImageParagraph(
            rId: rId,
            name: 'Scanned Page ${i + 1}',
            docPrId: 1000 + i,
            widthEmu: maxWidthEmu,
            heightEmu: heightEmu,
            pageBreakBefore: true,
          ));
        }

        // Insert the attached-pages block at the very end of the body,
        // but BEFORE a trailing <w:sectPr> — that element has to stay
        // the body's last child, or Word treats the file as damaged.
        final body = xmlDoc.findAllElements('w:body').first;
        final bodyChildren = body.children;
        final sectPrIndex = bodyChildren.indexWhere(
            (n) => n is xml.XmlElement && n.name.local == 'sectPr');
        if (sectPrIndex == -1) {
          bodyChildren.addAll(attachedParagraphs);
        } else {
          bodyChildren.insertAll(sectPrIndex, attachedParagraphs);
        }

        newRelsXml = relsDoc.toXmlString();

        // [Content_Types].xml has to declare the "jpeg" extension or
        // Word won't know what to do with the embedded bytes — most
        // real templates already do (any existing logo image), but a
        // plain text-only template might not.
        contentTypesEntryExisted = archive.files
            .any((f) => f.isFile && f.name == '[Content_Types].xml');
        if (contentTypesEntryExisted) {
          final ctEntry = archive.files
              .firstWhere((f) => f.name == '[Content_Types].xml');
          final ctDoc = xml.XmlDocument.parse(utf8.decode(ctEntry.content));
          final hasJpeg = ctDoc.rootElement
              .findElements('Default')
              .any((d) => (d.getAttribute('Extension') ?? '').toLowerCase() ==
                  'jpeg');
          if (!hasJpeg) {
            ctDoc.rootElement.children.add(xml.XmlElement.tag(
              'Default',
              attributes: [
                xml.XmlAttribute(
                    xml.XmlName.fromString('Extension'), 'jpeg'),
                xml.XmlAttribute(
                    xml.XmlName.fromString('ContentType'), 'image/jpeg'),
              ],
            ));
            newContentTypesXml = ctDoc.toXmlString();
          }
        }
      }

      final newDocBytes =
          Uint8List.fromList(utf8.encode(xmlDoc.toXmlString()));

      // Rebuild the zip rather than mutating the decoded Archive in
      // place — ArchiveFile has no content setter. Every OTHER entry
      // (styles, theme, existing media, relationships...) is carried
      // over byte-for-byte and re-added under its own original name, so
      // nothing about the template's look, images, or structure changes
      // beyond what's explicitly rebuilt above.
      final newArchive = Archive();
      for (final f in archive.files) {
        if (!f.isFile) continue;
        if (identical(f, docEntry)) {
          newArchive.addFile(
              ArchiveFile(f.name, newDocBytes.length, newDocBytes));
        } else if (relsEntryExisted &&
            newRelsXml != null &&
            f.name.toLowerCase() == 'word/_rels/document.xml.rels') {
          final bytes = Uint8List.fromList(utf8.encode(newRelsXml));
          newArchive.addFile(ArchiveFile(f.name, bytes.length, bytes));
        } else if (contentTypesEntryExisted &&
            newContentTypesXml != null &&
            f.name == '[Content_Types].xml') {
          final bytes = Uint8List.fromList(utf8.encode(newContentTypesXml));
          newArchive.addFile(ArchiveFile(f.name, bytes.length, bytes));
        } else {
          newArchive.addFile(ArchiveFile(f.name, f.size, f.content));
        }
      }
      // A template with NO pre-existing relationships file at all (rare
      // — means it has zero images/hyperlinks of its own) needs one
      // added fresh, since the loop above only ever REPLACES an entry
      // that was already there.
      if (scannedPages.isNotEmpty && !relsEntryExisted && newRelsXml != null) {
        final bytes = Uint8List.fromList(utf8.encode(newRelsXml));
        newArchive.addFile(ArchiveFile(
            'word/_rels/document.xml.rels', bytes.length, bytes));
      }
      for (final media in newMediaFiles) {
        newArchive.addFile(media);
      }
      return ZipEncoder().encodeBytes(newArchive);
    } catch (_) {
      return null;
    }
  }

  // One line of recognized scan text as its own Word paragraph,
  // optionally carrying over an existing paragraph's <w:pPr> (used only
  // when replacing a `[[CONTENT]]` placeholder, so the filled line
  // keeps that paragraph's alignment/spacing/style) — the no-
  // placeholder append path calls this with no [pPr], which just takes
  // whatever the template's default paragraph style is.
  xml.XmlElement _docxTextParagraph(String line, {xml.XmlElement? pPr}) {
    return xml.XmlElement.tag('w:p', children: [
      if (pPr != null) pPr.copy(),
      xml.XmlElement.tag('w:r', children: [
        xml.XmlElement.tag(
          'w:t',
          attributes: [
            xml.XmlAttribute(xml.XmlName.fromString('xml:space'), 'preserve'),
          ],
          children: [xml.XmlText(line)],
        ),
      ]),
    ]);
  }

  // A short italic heading ("— Original Scanned Document (attached
  // below) —") on its own page, marking where the template's own
  // content ends and the attached scan photos begin — without it, a
  // reader flipping through the saved file would have no indication
  // the trailing pages are the original paper, not more of the form.
  xml.XmlElement _docxPageBreakHeadingParagraph(String text) {
    return xml.XmlElement.tag('w:p', children: [
      xml.XmlElement.tag('w:r', children: [
        xml.XmlElement.tag('w:br',
            attributes: [xml.XmlAttribute(xml.XmlName.fromString('w:type'), 'page')]),
      ]),
      xml.XmlElement.tag('w:r', children: [
        xml.XmlElement.tag('w:rPr', children: [
          xml.XmlElement.tag('w:b'),
          xml.XmlElement.tag('w:i'),
        ]),
        xml.XmlElement.tag('w:t', children: [xml.XmlText(text)]),
      ]),
    ]);
  }

  // One embedded scanned photo, inline, sized to [widthEmu]x[heightEmu]
  // EMU (914400 EMU per inch) while preserving its real aspect ratio —
  // see the OOXML DrawingML spec for why a <w:drawing> needs all of
  // wp:inline/a:graphic/pic:pic nested like this; every namespace it
  // needs (wp/a/pic/r) is declared right on the element that first uses
  // it, so this is self-contained even in a template whose own
  // document.xml never declared them (a plain text-only template has no
  // reason to).
  xml.XmlElement _docxImageParagraph({
    required String rId,
    required String name,
    required int docPrId,
    required int widthEmu,
    required int heightEmu,
    bool pageBreakBefore = false,
  }) {
    final drawing = xml.XmlElement.tag('w:drawing', children: [
      xml.XmlElement.tag('wp:inline', attributes: [
        xml.XmlAttribute(
          xml.XmlName.fromString('xmlns:wp'),
          'http://schemas.openxmlformats.org/drawingml/2006/'
          'wordprocessingDrawing',
        ),
        xml.XmlAttribute(xml.XmlName.fromString('distT'), '0'),
        xml.XmlAttribute(xml.XmlName.fromString('distB'), '0'),
        xml.XmlAttribute(xml.XmlName.fromString('distL'), '0'),
        xml.XmlAttribute(xml.XmlName.fromString('distR'), '0'),
      ], children: [
        xml.XmlElement.tag('wp:extent', attributes: [
          xml.XmlAttribute(xml.XmlName.fromString('cx'), '$widthEmu'),
          xml.XmlAttribute(xml.XmlName.fromString('cy'), '$heightEmu'),
        ]),
        xml.XmlElement.tag('wp:docPr', attributes: [
          xml.XmlAttribute(xml.XmlName.fromString('id'), '$docPrId'),
          xml.XmlAttribute(xml.XmlName.fromString('name'), name),
        ]),
        xml.XmlElement.tag('a:graphic', attributes: [
          xml.XmlAttribute(
            xml.XmlName.fromString('xmlns:a'),
            'http://schemas.openxmlformats.org/drawingml/2006/main',
          ),
        ], children: [
          xml.XmlElement.tag('a:graphicData', attributes: [
            xml.XmlAttribute(
              xml.XmlName.fromString('uri'),
              'http://schemas.openxmlformats.org/drawingml/2006/picture',
            ),
          ], children: [
            xml.XmlElement.tag('pic:pic', attributes: [
              xml.XmlAttribute(
                xml.XmlName.fromString('xmlns:pic'),
                'http://schemas.openxmlformats.org/drawingml/2006/picture',
              ),
            ], children: [
              xml.XmlElement.tag('pic:nvPicPr', children: [
                xml.XmlElement.tag('pic:cNvPr', attributes: [
                  xml.XmlAttribute(xml.XmlName.fromString('id'), '$docPrId'),
                  xml.XmlAttribute(xml.XmlName.fromString('name'), name),
                ]),
                xml.XmlElement.tag('pic:cNvPicPr'),
              ]),
              xml.XmlElement.tag('pic:blipFill', children: [
                xml.XmlElement.tag('a:blip', attributes: [
                  xml.XmlAttribute(
                    xml.XmlName.fromString('xmlns:r'),
                    'http://schemas.openxmlformats.org/officeDocument/2006/'
                    'relationships',
                  ),
                  xml.XmlAttribute(xml.XmlName.fromString('r:embed'), rId),
                ]),
                xml.XmlElement.tag('a:stretch',
                    children: [xml.XmlElement.tag('a:fillRect')]),
              ]),
              xml.XmlElement.tag('pic:spPr', children: [
                xml.XmlElement.tag('a:xfrm', children: [
                  xml.XmlElement.tag('a:off', attributes: [
                    xml.XmlAttribute(xml.XmlName.fromString('x'), '0'),
                    xml.XmlAttribute(xml.XmlName.fromString('y'), '0'),
                  ]),
                  xml.XmlElement.tag('a:ext', attributes: [
                    xml.XmlAttribute(
                        xml.XmlName.fromString('cx'), '$widthEmu'),
                    xml.XmlAttribute(
                        xml.XmlName.fromString('cy'), '$heightEmu'),
                  ]),
                ]),
                xml.XmlElement.tag('a:prstGeom', attributes: [
                  xml.XmlAttribute(xml.XmlName.fromString('prst'), 'rect'),
                ], children: [
                  xml.XmlElement.tag('a:avLst'),
                ]),
              ]),
            ]),
          ]),
        ]),
      ]),
    ]);

    return xml.XmlElement.tag('w:p', children: [
      if (pageBreakBefore)
        xml.XmlElement.tag('w:r', children: [
          xml.XmlElement.tag('w:br', attributes: [
            xml.XmlAttribute(xml.XmlName.fromString('w:type'), 'page'),
          ]),
        ]),
      xml.XmlElement.tag('w:r', children: [drawing]),
    ]);
  }

  // Downloads a REGISTERED template's own reference file (e.g. HRM's
  // registered "Leave Form" .docx from manage_templates_screen.dart) and
  // opens it with whatever app the device has for that file type — the
  // actual official form, not a freshly-generated reflow of the OCR'd
  // scan text. If it's a .docx with a `[[CONTENT]]` placeholder, the
  // scanned text is auto-filled into it first (see _fillDocxTemplate)
  // so what opens is already populated, not blank. Used by
  // _openScanExternally below when this scan's footer code (or a
  // keyword match) matches one of this office's registered document
  // types. Returns true once it's launched an external app for it
  // (success or "no app found" are both handled and shown to the user
  // there); false only means the download/open itself failed, so the
  // caller can fall back to the old generic-export path instead of
  // leaving the user with nothing.
  Future<bool> _openTemplateFileExternally(
      String fileUrl, String? fileName, String? templateName) async {
    final bytes = await _downloadTemplateBytes(fileUrl);
    if (bytes == null) return false;
    try {
      final ext = _templateFileExt(fileUrl, fileName);
      final reordered = ext == 'docx'
          ? _reorderPagesByPrintedStamp(pages, _textController.text)
          : null;
      final filled = ext == 'docx'
          ? _fillDocxTemplate(
              bytes, _bodyOnlyForDocx(reordered?.text ?? _textController.text),
              scannedPages: reordered?.pages ?? pages)
          : null;
      final finalBytes = filled ?? bytes;

      final tempDir = await getTemporaryDirectory();
      final safeName = (templateName ?? 'template')
          .trim()
          .replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
      final tempFile = File(
          '${tempDir.path}/${safeName}_${DateTime.now().millisecondsSinceEpoch}.$ext');
      await tempFile.writeAsBytes(finalBytes);

      final result = await OpenFile.open(tempFile.path);
      if (!mounted) return true;
      if (result.type != ResultType.done) {
        _showSnack(
          'Could not find an app on this device to open a .$ext file '
          '(${result.message}).',
          Colors.orange,
        );
      } else if (filled != null) {
        _showSnack(
          'Opened the registered "${templateName ?? 'template'}" form — '
          'already filled in with your scanned text. Check it over, save '
          'if you make changes, then tap "Attach Edited File" to upload.',
          Colors.blue,
        );
      } else {
        _showSnack(
          'Opened the registered "${templateName ?? 'template'}" form for '
          'editing — fill it in there, save, then come back and tap '
          '"Attach Edited File" to upload your final version.',
          Colors.blue,
        );
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  // "Open With..." — if this scan matches a registered document type
  // that has its own reference file on file, that's what gets opened
  // (see _openTemplateFileExternally above) so editing starts from
  // BISU's actual official form. Otherwise, falls back to generating
  // the export exactly as Save would (same PDF/TXT/JPG bytes), writes
  // it to a temp file, then asks the OS to open it with whatever app
  // the phone has for that file type — Word, Acrobat, an image editor,
  // PowerPoint, etc. Editing happens entirely inside that external app;
  // this screen has no way to know when the user is done there. To
  // bring the finished result back in, the user picks it with "Attach
  // Edited File" below once they've saved it.
  Future<void> _openScanExternally() async {
    if (pages.isEmpty) {
      _showSnack('Please scan a document first!', Colors.orange);
      return;
    }
    setState(() => _isOpeningExternally = true);
    try {
      final matchedTemplate = _matchTemplateForCurrentScan();
      final templateFileUrl = matchedTemplate?['file_url'] as String?;
      if (templateFileUrl != null && templateFileUrl.isNotEmpty) {
        final opened = await _openTemplateFileExternally(
          templateFileUrl,
          matchedTemplate!['file_name'] as String?,
          matchedTemplate['name'] as String?,
        );
        // Only bail out here on genuine success — a download/open
        // failure falls through to the generic export below instead of
        // leaving the user with nothing to open at all.
        if (opened) return;
      }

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

      // Same foreign-office check as a fresh scan (see _processImage)
      // — a retake can just as easily turn out to be someone else's
      // document as the original capture could.
      if (hasFixedOffice) {
        final detectedCode = DocumentCodeParser.parse(text);
        final myDivisions = _myOwnDivisions;
        if (detectedCode != null &&
            myDivisions.isNotEmpty &&
            !myDivisions.contains(detectedCode.division)) {
          final friendlyName = DocumentCodeParser.divisionName(
              detectedCode.cluster, detectedCode.division);
          await _showForeignOfficeDialog(
              friendlyName ?? detectedCode.division, detectedCode.canonical);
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

                  // Extracted Text used to have its own editable section
                  // here — removed from the UI since the office no
                  // longer needs to read or correct raw OCR text by
                  // hand: Preview/Open Externally below already open the
                  // real matched template (Word, PDF, Excel, whatever
                  // the DCO registered) instead of a plain-text
                  // transcript. _textController itself is UNCHANGED and
                  // still silently holds the scanned text in the
                  // background — footer-code matching and the [[CONTENT]]
                  // auto-fill still read from it exactly as before, this
                  // only hides the manual-correction box nobody was
                  // using anymore.

                  // Export type
                  _sectionHeader('3', Icons.save_alt_outlined, 'Save As',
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

                  // The old "PDF Options" panel (font, page size,
                  // orientation, margins, header/page-number/border
                  // toggles) was removed — it only styled the generic
                  // fallback PDF, which barely matters anymore now that
                  // Preview/Open Externally show the DCO's own
                  // registered file (Word, PDF, Excel, whatever was
                  // actually uploaded) instead. The underlying state
                  // (selectedFont, showHeader, etc.) still exists and
                  // still feeds _generatePDF for that rare fallback
                  // case, just at its sensible defaults, with no UI
                  // clutter for something nobody needs to tune anymore.
                  // Preview itself stays, and now always shows — not
                  // just when "PDF" is the chosen Save As type — since
                  // it already decides on its own what to actually open.
                  OutlinedButton.icon(
                    onPressed: _previewPDF,
                    icon: const Icon(Icons.preview, size: 18),
                    label: const Text('Preview PDF'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFF003087),
                      side: const BorderSide(color: Color(0xFF003087)),
                      minimumSize: const Size(double.infinity, 48),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                  ),
                  const SizedBox(height: 12),

                  // Round-trip editing — works for any export type (PDF,
                  // TXT, or the JPG page), not just PDF.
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
                  _sectionHeader('4', Icons.folder_special_outlined,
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
                            final logo = DepartmentLogos.avatar(cat['name'],
                                size: 20, logoUrl: cat['logo_url'] as String?);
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
