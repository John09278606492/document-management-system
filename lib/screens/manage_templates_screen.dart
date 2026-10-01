import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import 'scanner_screen.dart';
import 'department_logos.dart';
import 'classification_rules.dart';
import 'bulk_add_templates_screen.dart';
import 'office_clusters.dart';
import 'document_code_parser.dart';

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
///
/// Tries to read a BISU footer code (e.g. "F-ADF-HRM-015") straight out
/// of [name] (the Document Type Name the DCO typed) or, failing that,
/// [fileName] (the attached file's own filename) — so a DCO who already
/// includes the code when naming a template or a file (as most of this
/// campus's real uploads already do, e.g. "F-ADF-HRM-015 Training
/// Activity Design.docx") doesn't also have to retype it a second time,
/// separately, into the dedicated Form Code field for the scanned-code
/// matching to work. Only used to fill in a BLANK Form Code field — an
/// explicitly typed Form Code always wins, this never overwrites one.
/// Returns the canonical form (e.g. "F-ADF-HRM-015") so what's stored is
/// always clean regardless of how it was originally punctuated/spaced.
String? autoDetectFormCode(String? name, String? fileName) {
  final fromName = DocumentCodeParser.parse(name ?? '');
  if (fromName != null) return fromName.canonical;
  final fromFile = DocumentCodeParser.parse(fileName ?? '');
  if (fromFile != null) return fromFile.canonical;
  return null;
}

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

  // code -> row from Supabase's `code_clusters` table (code, name,
  // rule_label, category_id, logo_url) — read the same way, for the
  // same reason, as categories_screen.dart / dco_offices_screen.dart:
  // just a display-name/logo override for a cluster banner. If this
  // table isn't reachable, sections still group correctly using
  // OfficeClusters' static names and no logos.
  Map<String, Map<String, dynamic>> _clusterRows = {};

  // Which cluster sections are expanded, by code — collapsed by default,
  // same pattern as the Office Categories / Offices screens.
  final Set<String> _expandedClusters = {};

  // Screen-edge auto-scroll while dragging a template card to reorder it.
  // Every office's ReorderableListView stays shrink-wrapped (so ALL of its
  // templates are always visible, laid out in the outer page's own
  // ListView) — which means the reorder list itself has no scroll extent
  // to auto-scroll with. Instead we track raw pointer position with a
  // Listener wrapping the page's scroll area (this fires no matter which
  // widget's gesture recognizer "wins" the drag) and nudge the PAGE's own
  // ScrollController when the drag gets near the top/bottom edge of the
  // visible screen.
  final ScrollController _scrollController = ScrollController();
  final GlobalKey _scrollViewportKey = GlobalKey();
  bool _isDraggingReorder = false;
  Timer? _autoScrollTimer;
  double? _autoScrollDelta;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _autoScrollTimer?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  void _handleDragPointerMove(PointerMoveEvent event) {
    if (!_isDraggingReorder) return;
    final box =
        _scrollViewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return;
    final topLeft = box.localToGlobal(Offset.zero);
    final viewportTop = topLeft.dy;
    final viewportBottom = topLeft.dy + box.size.height;
    const edgeZone = 80.0;
    const maxSpeed = 18.0;
    final pointerY = event.position.dy;

    double delta = 0;
    if (pointerY < viewportTop + edgeZone) {
      final proximity =
          ((viewportTop + edgeZone) - pointerY).clamp(0, edgeZone) / edgeZone;
      delta = -maxSpeed * proximity;
    } else if (pointerY > viewportBottom - edgeZone) {
      final proximity =
          (pointerY - (viewportBottom - edgeZone)).clamp(0, edgeZone) /
              edgeZone;
      delta = maxSpeed * proximity;
    }

    if (delta == 0) {
      _stopAutoScroll();
    } else {
      _startAutoScroll(delta);
    }
  }

  void _startAutoScroll(double delta) {
    _autoScrollDelta = delta;
    _autoScrollTimer ??= Timer.periodic(const Duration(milliseconds: 16), (_) {
      if (!_scrollController.hasClients || _autoScrollDelta == null) return;
      final pos = _scrollController.position;
      final next = (pos.pixels + _autoScrollDelta!)
          .clamp(pos.minScrollExtent, pos.maxScrollExtent);
      if (next != pos.pixels) {
        _scrollController.jumpTo(next);
      }
    });
  }

  void _stopAutoScroll() {
    _autoScrollTimer?.cancel();
    _autoScrollTimer = null;
    _autoScrollDelta = null;
  }

  Future<void> _load() async {
    setState(() => isLoading = true);
    try {
      final results = await Future.wait([
        supabase
            .from('templates')
            .select('*, categories(name, logo_url)')
            .order('created_at'),
        supabase.from('categories').select().order('name'),
        supabase.from('code_clusters').select(),
      ]);
      if (!mounted) return;
      setState(() {
        _templates = List<Map<String, dynamic>>.from(results[0]);
        _categories = List<Map<String, dynamic>>.from(results[1]);
        _clusterRows = {
          for (final row in List<Map<String, dynamic>>.from(results[2]))
            (row['code'] ?? '').toString().trim().toUpperCase(): row,
        };
        isLoading = false;
      });
    } catch (e) {
      // `code_clusters` failing to load shouldn't block the rest of the
      // screen — retry the other two without it so templates still show
      // up, just grouped with static fallback cluster names and no logos.
      try {
        final results = await Future.wait([
          supabase
              .from('templates')
              .select('*, categories(name, logo_url)')
              .order('created_at'),
          supabase.from('categories').select().order('name'),
        ]);
        if (!mounted) return;
        setState(() {
          _templates = List<Map<String, dynamic>>.from(results[0]);
          _categories = List<Map<String, dynamic>>.from(results[1]);
          isLoading = false;
        });
      } catch (_) {
        if (mounted) setState(() => isLoading = false);
      }
    }
  }

  String _clusterDisplayName(String code) {
    final name = (_clusterRows[code]?['name'] ?? '').toString().trim();
    return name.isNotEmpty ? name : OfficeClusters.clusterFallbackName(code);
  }

  String? _clusterLogoUrl(String code) {
    final url = (_clusterRows[code]?['logo_url'] ?? '').toString().trim();
    return url.isEmpty ? null : url;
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
                      if (DepartmentLogos.avatar(c['name'],
                              size: 18, logoUrl: c['logo_url'] as String?) !=
                          null) ...[
                        DepartmentLogos.avatar(c['name'],
                            size: 18, logoUrl: c['logo_url'] as String?)!,
                        const SizedBox(width: 8),
                      ],
                      Expanded(
                        child: Text(
                            OfficeClusters.displayName(c['name'] as String?),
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
            ListTile(
              leading: const Icon(Icons.library_add_rounded,
                  color: Color(0xFF00838F)),
              title: const Text('Attach several files at once'),
              subtitle: const Text(
                  'Pick many blank forms together, then save them all'),
              onTap: () => Navigator.pop(context, 'bulk'),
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
    } else if (choice == 'bulk') {
      final added = await Navigator.push<bool>(
        context,
        MaterialPageRoute(
          builder: (_) => BulkAddTemplatesScreen(categories: _categories),
        ),
      );
      if (added == true) _load();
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

  // Lets the DCO set ONE Series label across every template of a chosen
  // office in one go — built for exactly the situation where a batch of
  // templates (e.g. 30 HRM forms added via Bulk Add, which has no Series
  // field of its own) all landed in the "Other Document Types" bucket at
  // once because none of them had a series_label yet. Only ever touches
  // templates that are CURRENTLY BLANK — a template that already has its
  // own Series set (typed individually, or from an earlier bulk-set) is
  // left alone, so this can never silently overwrite a deliberate value.
  // Scans every template with a BLANK Form Code and tries to recover
  // one from its Document Type Name or attached file's filename (see
  // autoDetectFormCode's doc comment above the class). This exists
  // because autoDetectFormCode only runs automatically going forward,
  // on a fresh Add/Edit/Bulk Add save — it can't reach back and fix
  // templates uploaded before this existed, and that's most of this
  // campus's real templates, which is exactly why scanned-code matching
  // kept failing even though the code was right there in the name all
  // along (e.g. "F ADF HRM 015 Training Activity Design"). Only ever
  // fills a field that is CURRENTLY BLANK — a template that already has
  // its own Form Code (typed or previously auto-filled) is never
  // touched, so this is safe to run repeatedly.
  Future<void> _autoFillMissingFormCodes() async {
    final candidates = <Map<String, dynamic>>[];
    for (final tpl in _templates) {
      final existing = (tpl['form_code'] as String? ?? '').trim();
      if (existing.isNotEmpty) continue;
      final detected = autoDetectFormCode(
        tpl['name'] as String?,
        tpl['file_name'] as String?,
      );
      if (detected != null) {
        candidates.add({...tpl, '_detected': detected});
      }
    }

    if (candidates.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text(
            'No templates with a missing Form Code could be auto-detected '
            '— the rest will need it typed in manually via Edit.'),
        backgroundColor: Colors.orange,
      ));
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Auto-fill Form Codes?'),
        content: Text(
          'Found ${candidates.length} template(s) with a blank Form Code '
          'but a code readable from their Name or attached file — e.g. '
          '"${candidates.first['name']}" → '
          '"${candidates.first['_detected']}".\n\n'
          'Fill these in automatically? Templates that already have a '
          'Form Code are never touched.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child:
                const Text('Cancel', style: TextStyle(color: Colors.grey)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF003087),
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: Text('Fill in ${candidates.length}'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    var updated = 0;
    for (final tpl in candidates) {
      try {
        await supabase
            .from('templates')
            .update({'form_code': tpl['_detected']}).eq('id', tpl['id']);
        updated++;
      } catch (_) {
        // Skip failures silently — the summary snackbar below reports
        // the true count either way, and nothing destructive happened.
      }
    }

    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(
          'Filled in Form Code for $updated of ${candidates.length} '
          'template(s).'),
      backgroundColor: Colors.green,
    ));
    _load();
  }

  Future<void> _showBulkSeriesDialog() async {
    String? selectedCategoryId = _filterCategoryId ?? _categories.firstWhere(
        (c) => c['id'] != null,
        orElse: () => const {})['id'] as String?;
    final seriesController = TextEditingController();
    bool overwriteExisting = false;

    await showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) {
          final blankCount = selectedCategoryId == null
              ? 0
              : _templates
                  .where((t) =>
                      t['category_id'] == selectedCategoryId &&
                      (t['series_label'] as String? ?? '').trim().isEmpty)
                  .length;
          // With "overwrite" on, this also counts templates that already
          // have a DIFFERENT Series — e.g. a first batch saved under
          // "ADF-HRM" and a second batch that (by typo or a different
          // session) ended up under "Human Resource Management" instead.
          // Those look like two separate offices in the list even though
          // both are really HRM, purely because the grouping is an exact
          // text match on series_label — this is how the two get merged
          // back into one.
          final matchCount = selectedCategoryId == null
              ? 0
              : overwriteExisting
                  ? _templates
                      .where((t) => t['category_id'] == selectedCategoryId)
                      .length
                  : blankCount;
          return AlertDialog(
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
                  child: const Icon(Icons.playlist_add_check_rounded,
                      color: Color(0xFF003087), size: 20),
                ),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text('Bulk-set Series', style: TextStyle(fontSize: 16)),
                ),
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
                  _fieldLabel('Series Label'),
                  _inputField(
                    controller: seriesController,
                    hint: 'e.g. C-01. HUMAN RESOURCE',
                    icon: Icons.folder_open_rounded,
                  ),
                  const SizedBox(height: 4),
                  CheckboxListTile(
                    value: overwriteExisting,
                    onChanged: (v) =>
                        setDialogState(() => overwriteExisting = v ?? false),
                    controlAffinity: ListTileControlAffinity.leading,
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: const Text(
                      'Also overwrite templates that already have a '
                      'DIFFERENT Series',
                      style: TextStyle(fontSize: 12.5),
                    ),
                    subtitle: const Text(
                      'Turn this on to merge two groups that should be one '
                      '— e.g. one batch saved as "ADF-HRM" and another as '
                      '"Human Resource Management".',
                      style: TextStyle(fontSize: 11, color: Colors.grey),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: const Color(0xFF00838F).withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                          color: const Color(0xFF00838F).withValues(alpha: 0.25)),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Icons.info_outline_rounded,
                            size: 16, color: Color(0xFF00838F)),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            matchCount == 0
                                ? (overwriteExisting
                                    ? 'This office has no templates at all.'
                                    : 'No templates in this office are '
                                        'missing a Series right now — turn '
                                        'on the option above if you need to '
                                        'merge an existing group instead.')
                                : overwriteExisting
                                    ? '$matchCount template${matchCount == 1 ? '' : 's'} in '
                                        'this office — including ones that '
                                        'already have a different Series — '
                                        'will be set to this label.'
                                    : '$matchCount template${matchCount == 1 ? '' : 's'} in '
                                        'this office currently has no Series and '
                                        'will be set to this label. Templates that '
                                        'already have a Series are left untouched.',
                            style: const TextStyle(
                                fontSize: 11.5, color: Color(0xFF00838F)),
                          ),
                        ),
                      ],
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
                onPressed: (selectedCategoryId == null ||
                        seriesController.text.trim().isEmpty ||
                        matchCount == 0)
                    ? null
                    : () async {
                        Navigator.pop(context);
                        await _bulkSetSeries(
                            selectedCategoryId!, seriesController.text.trim(),
                            overwriteExisting: overwriteExisting);
                      },
                child: const Text('Apply'),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _bulkSetSeries(String categoryId, String seriesLabel,
      {bool overwriteExisting = false}) async {
    final ids = _templates
        .where((t) =>
            t['category_id'] == categoryId &&
            (overwriteExisting ||
                (t['series_label'] as String? ?? '').trim().isEmpty))
        .map((t) => t['id'])
        .toList();
    if (ids.isEmpty) return;
    try {
      for (final id in ids) {
        await supabase
            .from('templates')
            .update({'series_label': seriesLabel}).eq('id', id);
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(
            '${ids.length} template${ids.length == 1 ? '' : 's'} moved under "$seriesLabel"'),
        backgroundColor: Colors.green,
      ));
      _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Error applying Series: $e'),
        backgroundColor: Colors.red,
      ));
    }
  }

  Future<void> _showAddTemplateDialog() async {
    final nameController = TextEditingController();
    final keywordsController = TextEditingController();
    final retentionController = TextEditingController();
    final seriesController = TextEditingController();
    final formCodeController = TextEditingController();
    final revisionController = TextEditingController(text: '1');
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
                _fieldLabel('Current Revision Number'),
                _inputField(
                  controller: revisionController,
                  hint: 'e.g. 1',
                  icon: Icons.layers_rounded,
                  keyboardType: TextInputType.number,
                ),
                const Padding(
                  padding: EdgeInsets.only(top: 6, left: 2),
                  child: Text(
                    'If this office\'s real copy is already at a later '
                    'revision (like Rev 3 or 4 in their own files), set '
                    'that number here — it does not have to start at 1.',
                    style: TextStyle(fontSize: 11, color: Colors.grey),
                  ),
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
                        'xls',
                        'xlsx',
                        'csv',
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
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFF00838F).withValues(alpha: 0.06),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Text(
                    'Tip: for a .docx file, put a paragraph that just says '
                    '[[CONTENT]] wherever the scanned text should go. When '
                    'a staff scan matches this template by its footer code, '
                    'the app auto-fills that spot with the recognized text '
                    'and uploads the completed form — no manual retyping in '
                    'Word needed. Other file types (PDF, image) still open '
                    'for manual editing as before.',
                    style: TextStyle(
                        fontSize: 10.5,
                        color: Color(0xFF00838F),
                        height: 1.4),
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
                  revisionNumber:
                      int.tryParse(revisionController.text.trim()) ?? 1,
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
    int revisionNumber = 1,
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

      // Don't make the DCO type the footer code twice — if she left the
      // Form Code field blank but the code is already right there in
      // the Document Type Name or the attached file's name (as it is
      // for almost every real template on this campus), pick it up
      // automatically. An explicitly typed Form Code is never touched.
      final effectiveFormCode = (formCode != null && formCode.isNotEmpty)
          ? formCode
          : autoDetectFormCode(name, fileName);

      await supabase.from('templates').insert({
        'category_id': categoryId,
        'name': name,
        'keywords': keywords,
        'retention_years': ?retentionYears,
        'file_url': ?fileUrl,
        'file_name': ?fileName,
        if (seriesLabel != null && seriesLabel.isNotEmpty)
          'series_label': seriesLabel,
        if (effectiveFormCode != null && effectiveFormCode.isNotEmpty)
          'form_code': effectiveFormCode,
        'revision_number': revisionNumber,
        'created_by': supabase.auth.currentUser?.id,
      });

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(revisionNumber > 1
            ? 'Document type added at Revision $revisionNumber'
            : 'Document type added'),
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
    final currentRevisionForDialog = (tpl['revision_number'] as int?) ?? 1;
    final revisionController =
        TextEditingController(text: currentRevisionForDialog.toString());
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
                _fieldLabel('Revision Number'),
                _inputField(
                  controller: revisionController,
                  hint: 'e.g. 1',
                  icon: Icons.layers_rounded,
                  keyboardType: TextInputType.number,
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 6, left: 2),
                  child: Text(
                    attachedFile != null
                        ? 'A new file is attached, so this becomes a new '
                            'revision — the current one will automatically '
                            'be marked Obsolete in Version History.'
                        : 'Correcting this number (with no new file '
                            'attached) just fixes the label — it will NOT '
                            'create an Obsolete entry, since nothing about '
                            'the document itself changed.',
                    style: const TextStyle(fontSize: 11, color: Colors.grey),
                  ),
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
                        'xls',
                        'xlsx',
                        'csv',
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
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFF00838F).withValues(alpha: 0.06),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Text(
                    'Tip: for a .docx file, put a paragraph that just says '
                    '[[CONTENT]] wherever the scanned text should go. When '
                    'a staff scan matches this template by its footer code, '
                    'the app auto-fills that spot with the recognized text '
                    'and uploads the completed form — no manual retyping in '
                    'Word needed. Other file types (PDF, image) still open '
                    'for manual editing as before.',
                    style: TextStyle(
                        fontSize: 10.5,
                        color: Color(0xFF00838F),
                        height: 1.4),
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
                  revisionNumber:
                      int.tryParse(revisionController.text.trim()),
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
    int? revisionNumber,
  }) async {
    try {
      final currentRevision = (original['revision_number'] as int?) ?? 1;
      final enteredRevision = revisionNumber ?? currentRevision;

      // Two different things can be happening to the revision number here:
      //  - No new file, and the DCO just typed a different number: this is
      //    a CORRECTION (e.g. the template was registered as Rev 1 but the
      //    office's real physical copy is already Rev 4). Nothing about
      //    the document actually changed, so there's no prior state to
      //    archive — just fix the label, no fake Obsolete entry.
      //  - A new file was attached (or the number was left alone): this is
      //    a genuine new revision event, same as before — snapshot the
      //    current state into template_versions (it becomes Obsolete) and
      //    move the live row forward.
      final isCorrectionOnly =
          newFile == null && enteredRevision != currentRevision;

      int finalRevision;
      if (isCorrectionOnly) {
        finalRevision = enteredRevision;
      } else {
        // Snapshot the CURRENT (pre-edit) state before touching anything,
        // so "Version History" can show exactly what this template used
        // to say — keywords, retention, and reference file included.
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
        finalRevision = newFile != null
            ? (enteredRevision > currentRevision
                ? enteredRevision
                : currentRevision + 1)
            : currentRevision + 1;
      }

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

      // Same auto-detect as _addTemplate — only kicks in when the DCO
      // left Form Code blank; never overrides what she actually typed.
      final effectiveFormCode = (formCode != null && formCode.isNotEmpty)
          ? formCode
          : autoDetectFormCode(name, fileName);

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
        'form_code':
            (effectiveFormCode != null && effectiveFormCode.isNotEmpty)
                ? effectiveFormCode
                : null,
        'revision_number': finalRevision,
        'updated_at': DateTime.now().toIso8601String(),
      }).eq('id', original['id']);

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(isCorrectionOnly
            ? 'Revision number corrected to $finalRevision'
            : 'Saved as Revision $finalRevision'),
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
                    child: Text('Revision $revisionNumber',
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
                        IconButton(
                          tooltip: 'Auto-fill missing Form Codes',
                          icon: const Icon(Icons.auto_fix_high_rounded,
                              color: Colors.white),
                          onPressed: _autoFillMissingFormCodes,
                        ),
                        IconButton(
                          tooltip: 'Bulk-set Series for one office',
                          icon: const Icon(Icons.playlist_add_check_rounded,
                              color: Colors.white),
                          onPressed: _showBulkSeriesDialog,
                        ),
                      ],
                    ),
                    Padding(
                      padding: const EdgeInsets.only(left: 48, right: 8),
                      child: Text(
                        'Define document types per office. Matching uploads are '
                        'auto-detected by keyword and get that type\'s retention '
                        'period — this is where classification now happens. '
                        'Drag a card by its ⋮⋮ handle to set your own order — '
                        'it\'s saved and stays that way.',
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
                      OfficeClusters.displayName(c['name'] as String?),
                      _filterCategoryId == c['id'],
                      () => setState(() => _filterCategoryId = c['id'] as String),
                      color: _colorFor(c['name']),
                      logoFor: c['name'] as String?,
                      logoUrl: c['logo_url'] as String?,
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
                    : Listener(
                        key: _scrollViewportKey,
                        onPointerMove: _handleDragPointerMove,
                        onPointerUp: (_) => _stopAutoScroll(),
                        onPointerCancel: (_) => _stopAutoScroll(),
                        child: RefreshIndicator(
                          onRefresh: _load,
                          child: ListView(
                            controller: _scrollController,
                            padding: const EdgeInsets.all(16),
                            children: _buildGroupedRows(filtered),
                          ),
                        ),
                      ),
          ),
        ],
      ),
    );
  }

  // Groups the filtered templates by CLUSTER, then by OFFICE within that
  // cluster — the same hierarchy Office Categories and Offices/Documents
  // already use, so a template always sits under its real parent cluster
  // instead of scattering into whatever loose Series text happened to be
  // typed for it. series_label is still stored on a template (it can
  // still be useful for BISU's own internal numbering), it's just no
  // longer what groups this screen.
  List<Widget> _buildGroupedRows(List<Map<String, dynamic>> templates) {
    final byCluster = <String, List<Map<String, dynamic>>>{};
    for (final t in templates) {
      final cat = _categories.firstWhere((c) => c['id'] == t['category_id'],
          orElse: () => const {});
      final code = OfficeClusters.clusterCodeOf(cat) ?? 'OTHER';
      byCluster.putIfAbsent(code, () => []).add(t);
    }
    final sectionCodes = [
      for (final c in OfficeClusters.clusterOrder) c['code']!,
      if (byCluster.containsKey('OTHER')) 'OTHER',
    ];
    return [
      for (final code in sectionCodes)
        _buildClusterSection(code, byCluster[code] ?? []),
    ];
  }

  // One expandable, collapsed-by-default cluster section — same gradient
  // banner style as Office Categories / Offices screens, so a cluster
  // reads the same everywhere in the app. Inside, templates are further
  // split into one labeled block per office.
  Widget _buildClusterSection(
      String code, List<Map<String, dynamic>> templatesInCluster) {
    if (templatesInCluster.isEmpty) return const SizedBox.shrink();

    final isOther = code == 'OTHER';
    final displayName = isOther ? 'Other Offices' : _clusterDisplayName(code);
    final color = OfficeClusters.colorFor(displayName);
    final logoUrl = isOther ? null : _clusterLogoUrl(code);
    final expanded = _expandedClusters.contains(code);

    // Split this cluster's templates by office, in the same order
    // offices appear in _categories, so the layout is stable run to run.
    final byOffice = <String, List<Map<String, dynamic>>>{};
    for (final t in templatesInCluster) {
      final catId = (t['category_id'] ?? '').toString();
      byOffice.putIfAbsent(catId, () => []).add(t);
    }
    // Within each office, respect the DCO's own drag-to-reorder choice
    // (sort_order) instead of always falling back to upload order. A
    // template with no sort_order yet (nothing dragged there yet) sorts
    // as 0 — List.sort isn't guaranteed stable in Dart, so the original
    // position is carried along as a tiebreaker to keep those templates
    // from silently reshuffling on every rebuild.
    for (final list in byOffice.values) {
      final indexed = list.asMap().entries.toList();
      indexed.sort((a, b) {
        final ao = (a.value['sort_order'] as int?) ?? 0;
        final bo = (b.value['sort_order'] as int?) ?? 0;
        if (ao != bo) return ao.compareTo(bo);
        return a.key.compareTo(b.key);
      });
      list
        ..clear()
        ..addAll(indexed.map((e) => e.value));
    }
    final officeIds = _categories
        .map((c) => c['id'] as String)
        .where((id) => byOffice.containsKey(id))
        .toList();

    return Container(
      key: PageStorageKey('tpl_cluster_$code'),
      margin: const EdgeInsets.only(bottom: 14),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: color.withValues(alpha: 0.2),
            blurRadius: 12,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: () => setState(() {
                if (expanded) {
                  _expandedClusters.remove(code);
                } else {
                  _expandedClusters.add(code);
                }
              }),
              child: Ink(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: OfficeClusters.gradientFor(color),
                  ),
                ),
                padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
                child: Row(
                  children: [
                    Container(
                      width: 46,
                      height: 46,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.18),
                        shape: BoxShape.circle,
                        border: Border.all(
                            color: Colors.white.withValues(alpha: 0.55),
                            width: 1.5),
                      ),
                      child: Center(
                        child: logoUrl != null
                            ? ClipOval(
                                child: Image.network(
                                  logoUrl,
                                  width: 40,
                                  height: 40,
                                  fit: BoxFit.cover,
                                  errorBuilder: (_, __, ___) => Icon(
                                      isOther
                                          ? Icons.folder_rounded
                                          : OfficeClusters.iconFor(
                                              displayName),
                                      color: Colors.white,
                                      size: 21),
                                ),
                              )
                            : Icon(
                                isOther
                                    ? Icons.folder_rounded
                                    : OfficeClusters.iconFor(displayName),
                                color: Colors.white,
                                size: 21,
                              ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            displayName,
                            style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 15.5,
                                color: Colors.white),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              Icon(Icons.apartment_rounded,
                                  size: 12,
                                  color: Colors.white.withValues(alpha: 0.85)),
                              const SizedBox(width: 4),
                              Text(
                                '${officeIds.length} office${officeIds.length == 1 ? '' : 's'}',
                                style: TextStyle(
                                    fontSize: 11,
                                    color:
                                        Colors.white.withValues(alpha: 0.85)),
                              ),
                              const SizedBox(width: 10),
                              Icon(Icons.description_outlined,
                                  size: 12,
                                  color: Colors.white.withValues(alpha: 0.85)),
                              const SizedBox(width: 4),
                              Text(
                                '${templatesInCluster.length} type${templatesInCluster.length == 1 ? '' : 's'}',
                                style: TextStyle(
                                    fontSize: 11,
                                    color:
                                        Colors.white.withValues(alpha: 0.85)),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 6),
                    AnimatedRotation(
                      turns: expanded ? 0.5 : 0,
                      duration: const Duration(milliseconds: 220),
                      child: const Icon(Icons.keyboard_arrow_down_rounded,
                          color: Colors.white, size: 26),
                    ),
                  ],
                ),
              ),
            ),
          ),
          AnimatedCrossFade(
            duration: const Duration(milliseconds: 220),
            crossFadeState:
                expanded ? CrossFadeState.showSecond : CrossFadeState.showFirst,
            firstChild: const SizedBox(width: double.infinity, height: 0),
            secondChild: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              child: Column(
                children: [
                  for (final officeId in officeIds) ...[
                    _officeSubHeader(
                        _categories.firstWhere((c) => c['id'] == officeId,
                            orElse: () => const {}),
                        byOffice[officeId]!.length),
                    _buildOfficeTemplateList(byOffice[officeId]!),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // A bold labeled block marking which office, inside this cluster, the
  // templates right below it belong to — deliberately made to stand out
  // more than a template's own card (bigger name, solid left accent
  // stripe, uppercase) since this is the thing a DCO scans for first
  // when scrolling a long cluster.
  Widget _officeSubHeader(Map<String, dynamic> cat, int count) {
    final rawName = cat['name'] as String?;
    final displayName = OfficeClusters.displayName(rawName);
    final color = _colorFor(rawName);
    final logo = DepartmentLogos.avatar(rawName,
        size: 24, logoUrl: cat['logo_url'] as String?);
    return Container(
      margin: const EdgeInsets.only(bottom: 10, top: 6),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border(left: BorderSide(color: color, width: 4)),
      ),
      child: Row(
        children: [
          if (logo != null) ...[
            logo,
            const SizedBox(width: 10),
          ] else ...[
            Icon(OfficeClusters.iconFor(rawName), color: color, size: 22),
            const SizedBox(width: 10),
          ],
          Expanded(
            child: Text(displayName.toUpperCase(),
                style: TextStyle(
                    color: color,
                    fontWeight: FontWeight.w900,
                    fontSize: 15.5,
                    letterSpacing: 0.3),
                maxLines: 2,
                overflow: TextOverflow.ellipsis),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(20),
            ),
            child: Text('$count',
                style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 12)),
          ),
        ],
      ),
    );
  }

  // Always shrink-wrapped and non-scrolling, no matter how many templates
  // an office has — it lays out fully in place inside the page's own
  // ListView, so every template stays visible (nothing gets boxed into a
  // small independently-scrolling pane). Screen-edge auto-scroll while
  // dragging is handled separately, by nudging the PAGE's ScrollController
  // (see _handleDragPointerMove above) — onReorderStart/onReorderEnd here
  // just flip the flag that turns that on/off.
  Widget _buildOfficeTemplateList(List<Map<String, dynamic>> items) {
    return ReorderableListView(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      buildDefaultDragHandles: false,
      onReorderStart: (_) => _isDraggingReorder = true,
      onReorderEnd: (_) {
        _isDraggingReorder = false;
        _stopAutoScroll();
      },
      onReorder: (oldIndex, newIndex) =>
          _reorderTemplates(items, oldIndex, newIndex),
      children: [
        for (var i = 0; i < items.length; i++)
          _buildTemplateCard(items[i],
              key: ValueKey(items[i]['id']), dragIndex: i),
      ],
    );
  }

  // Saves the DCO's own manual order for one office's templates — drag a
  // card by its ⋮⋮ handle and this is what makes the new position stick
  // for good (not just for this screen session): every card in that
  // office gets its sort_order rewritten 0, 1, 2… in the new order, and
  // _buildClusterSection sorts by that column every time it loads, so it
  // never quietly reshuffles back to upload order on its own.
  Future<void> _reorderTemplates(
      List<Map<String, dynamic>> officeTemplates,
      int oldIndex,
      int newIndex) async {
    if (newIndex > oldIndex) newIndex -= 1;
    final reordered = List<Map<String, dynamic>>.from(officeTemplates);
    final moved = reordered.removeAt(oldIndex);
    reordered.insert(newIndex, moved);

    setState(() {
      for (var i = 0; i < reordered.length; i++) {
        final tplId = reordered[i]['id'];
        final idx = _templates.indexWhere((t) => t['id'] == tplId);
        if (idx != -1) {
          _templates[idx] = {..._templates[idx], 'sort_order': i};
        }
      }
    });

    try {
      for (var i = 0; i < reordered.length; i++) {
        await supabase
            .from('templates')
            .update({'sort_order': i}).eq('id', reordered[i]['id']);
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Could not save the new order: $e'),
        backgroundColor: Colors.red,
      ));
    }
  }

  Widget _buildTemplateCard(Map<String, dynamic> tpl,
      {Key? key, int? dragIndex}) {
    final catRow =
                                tpl['categories'] as Map<String, dynamic>?;
                            final catName = catRow?['name'] as String? ?? '—';
                            final catDisplayName =
                                OfficeClusters.displayName(catName);
                            final catLogoUrl = catRow?['logo_url'] as String?;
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
                              key: key,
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
                                                        size: 14,
                                                        logoUrl:
                                                            catLogoUrl) !=
                                                    null) ...[
                                                  DepartmentLogos.avatar(
                                                      catName,
                                                      size: 14,
                                                      logoUrl: catLogoUrl)!,
                                                  const SizedBox(width: 5),
                                                ],
                                                Expanded(
                                                  child: Text(catDisplayName,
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
                                        child: Text('Revision $revisionNumber',
                                            style: TextStyle(
                                                fontSize: 10,
                                                color: Colors.grey.shade700,
                                                fontWeight: FontWeight.bold)),
                                      ),
                                      if (dragIndex != null) ...[
                                        const SizedBox(width: 6),
                                        ReorderableDragStartListener(
                                          index: dragIndex,
                                          child: Icon(
                                              Icons.drag_indicator_rounded,
                                              color: Colors.grey.shade400,
                                              size: 20),
                                        ),
                                      ],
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
      {Color? color, String? logoFor, String? logoUrl}) {
    final chipColor = color ?? const Color(0xFF003087);
    final logo = logoFor != null
        ? DepartmentLogos.avatar(logoFor, size: 16, logoUrl: logoUrl)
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
