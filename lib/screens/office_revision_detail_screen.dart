import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'activity_logger.dart';

/// One office's document types, opened from OfficeRevisionsScreen. Two
/// things happen here:
///
/// 1. EXISTING document types show their current Rev with an inline
///    number field + Save button, so the DCO can correct it to match
///    the real, printed document's revision — a pure counter fix, it
///    does not touch the type's name/keywords/form code/file and does
///    not snapshot template_versions (nothing about the type's content
///    changed, only the number).
///
/// 2. "Add Document Type" registers a document type that has NO entry
///    yet — this is the case the DCO flagged: some real documents (e.g.
///    an HRM form already on Rev 2) have no row in `templates` at all,
///    so ClassificationRules.classifyDocument (see classification_rules
///    .dart) has nothing to match them against and Upload/Scan can't
///    identify them. Filling in name + form code + keywords + starting
///    revision here creates that row, wired to this office
///    (category_id), so future uploads/scans of it are auto-detected
///    from then on — same effect as manage_templates_screen.dart's own
///    "Add Type", just reachable from this office-first, revision-first
///    view instead.
class OfficeRevisionDetailScreen extends StatefulWidget {
  final String categoryId;
  final String categoryName;
  final Color categoryColor;

  const OfficeRevisionDetailScreen({
    super.key,
    required this.categoryId,
    required this.categoryName,
    required this.categoryColor,
  });

  @override
  State<OfficeRevisionDetailScreen> createState() =>
      _OfficeRevisionDetailScreenState();
}

class _OfficeRevisionDetailScreenState
    extends State<OfficeRevisionDetailScreen> {
  final supabase = Supabase.instance.client;
  List<Map<String, dynamic>> _templates = [];
  bool isLoading = true;

  final Map<String, TextEditingController> _revControllers = {};
  final Set<String> _savingIds = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final c in _revControllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => isLoading = true);
    try {
      final rows = await supabase
          .from('templates')
          .select()
          .eq('category_id', widget.categoryId)
          .order('name');
      final templates = List<Map<String, dynamic>>.from(rows);
      if (!mounted) return;
      setState(() {
        _templates = templates;
        isLoading = false;
      });
      for (final tpl in _templates) {
        final id = tpl['id'] as String;
        if (!_revControllers.containsKey(id)) {
          final rev = (tpl['revision_number'] as int?) ?? 1;
          _revControllers[id] = TextEditingController(text: rev.toString());
        }
      }
    } catch (e) {
      if (mounted) setState(() => isLoading = false);
    }
  }

  Future<void> _saveRevision(Map<String, dynamic> tpl) async {
    final id = tpl['id'] as String;
    final controller = _revControllers[id];
    if (controller == null) return;
    final name = (tpl['name'] as String?) ?? 'Unnamed';
    final newRev = int.tryParse(controller.text.trim());
    if (newRev == null || newRev < 1) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('"$name": enter a valid revision number (e.g. 1, 2, 3).'),
        backgroundColor: Colors.orange,
      ));
      return;
    }
    final currentRev = (tpl['revision_number'] as int?) ?? 1;
    if (newRev == currentRev) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('"$name" is already Rev $currentRev — nothing to save.'),
        backgroundColor: Colors.grey,
      ));
      return;
    }

    setState(() => _savingIds.add(id));
    try {
      await supabase.from('templates').update({
        'revision_number': newRev,
        'updated_at': DateTime.now().toIso8601String(),
      }).eq('id', id);

      await ActivityLogger.log(
          'Set revision for document type "$name" to Rev $newRev (office revision correction)');

      if (!mounted) return;
      setState(() {
        tpl['revision_number'] = newRev;
        _savingIds.remove(id);
      });
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('"$name" set to Rev $newRev'),
        backgroundColor: Colors.green,
      ));
    } catch (e) {
      if (!mounted) return;
      setState(() => _savingIds.remove(id));
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Error saving "$name": $e'),
        backgroundColor: Colors.red,
      ));
    }
  }

  // Shared "office look" field label, matching manage_templates_screen
  // and manage_document_codes_screen so this dialog feels like the same
  // product.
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

  Future<void> _showAddDialog() async {
    final nameController = TextEditingController();
    final formCodeController = TextEditingController();
    final keywordsController = TextEditingController();
    final revisionController = TextEditingController(text: '1');

    await showDialog(
      context: context,
      builder: (context) {
        // Declared once per dialog open, not inside StatefulBuilder's own
        // builder (which reruns on every setDialogState) — see the same
        // note in manage_templates_screen.dart. A SnackBar shown while
        // this dialog is open renders behind its modal barrier and is
        // invisible, so validation errors show inline instead.
        String? dialogError;
        return StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16)),
            title: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: widget.categoryColor.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(Icons.note_add_rounded,
                      color: widget.categoryColor, size: 20),
                ),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text('Add Document Type',
                      style: TextStyle(fontSize: 16)),
                ),
              ],
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (dialogError != null) ...[
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      margin: const EdgeInsets.only(bottom: 12),
                      decoration: BoxDecoration(
                        color: Colors.red.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(10),
                        border:
                            Border.all(color: Colors.red.withValues(alpha: 0.3)),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(Icons.error_outline_rounded,
                              color: Colors.red, size: 16),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              dialogError!,
                              style: const TextStyle(
                                  fontSize: 12,
                                  color: Colors.red,
                                  fontWeight: FontWeight.w600),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    margin: const EdgeInsets.only(bottom: 12),
                    decoration: BoxDecoration(
                      color: widget.categoryColor.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.business_rounded,
                            size: 16, color: widget.categoryColor),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text('For: ${widget.categoryName}',
                              style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: widget.categoryColor)),
                        ),
                      ],
                    ),
                  ),
                  _fieldLabel('Document Type Name'),
                  _inputField(
                    controller: nameController,
                    hint: 'e.g. Training Activity Design',
                    icon: Icons.description_outlined,
                  ),
                  const SizedBox(height: 12),
                  _fieldLabel('Form Code (recommended)'),
                  _inputField(
                    controller: formCodeController,
                    hint: 'e.g. F-ADF-HRM-015',
                    icon: Icons.tag_rounded,
                  ),
                  const Padding(
                    padding: EdgeInsets.only(top: 6, left: 2),
                    child: Text(
                      'The printed footer code, if it has one — this is what '
                      'the system matches first, before falling back to '
                      'keywords.',
                      style: TextStyle(fontSize: 11, color: Colors.grey),
                    ),
                  ),
                  const SizedBox(height: 12),
                  _fieldLabel('Keywords (comma-separated)'),
                  _inputField(
                    controller: keywordsController,
                    hint: 'training activity design, training design',
                    icon: Icons.sell_outlined,
                    maxLines: 2,
                  ),
                  const SizedBox(height: 12),
                  _fieldLabel('Starting Revision'),
                  _inputField(
                    controller: revisionController,
                    hint: 'e.g. 1, 2, 3',
                    icon: Icons.numbers_rounded,
                    keyboardType: TextInputType.number,
                  ),
                  const Padding(
                    padding: EdgeInsets.only(top: 6, left: 2),
                    child: Text(
                      'Match whatever revision the real, printed document is '
                      'already on — it does not have to start at 1.',
                      style: TextStyle(fontSize: 11, color: Colors.grey),
                    ),
                  ),
                ],
              ),
            ),
            actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancel',
                    style: TextStyle(color: Colors.grey)),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: widget.categoryColor,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8)),
                ),
                onPressed: () async {
                  final name = nameController.text.trim();
                  if (name.isEmpty) {
                    setDialogState(() =>
                        dialogError = 'Please enter a document type name.');
                    return;
                  }
                  final revisionText = revisionController.text.trim();
                  final startingRevision =
                      revisionText.isEmpty ? 1 : int.tryParse(revisionText);
                  if (startingRevision == null || startingRevision < 1) {
                    setDialogState(() => dialogError =
                        'Please enter a valid starting revision (e.g. 1, 2, 3).');
                    return;
                  }
                  Navigator.pop(context);
                  await _addType(
                    name: name,
                    formCode: formCodeController.text.trim(),
                    keywords: keywordsController.text.trim(),
                    startingRevision: startingRevision,
                  );
                },
                child: const Text('Add'),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _addType({
    required String name,
    required String formCode,
    required String keywords,
    required int startingRevision,
  }) async {
    try {
      await supabase.from('templates').insert({
        'category_id': widget.categoryId,
        'name': name,
        'keywords': keywords,
        if (formCode.isNotEmpty) 'form_code': formCode,
        'revision_number': startingRevision,
        'created_by': supabase.auth.currentUser?.id,
      });

      await ActivityLogger.log(
          'Added document type "$name" for ${widget.categoryName} (starting at Rev $startingRevision)');

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('"$name" added at Rev $startingRevision'),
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

  Widget _buildRevisionCard(Map<String, dynamic> tpl) {
    final id = tpl['id'] as String;
    final name = (tpl['name'] as String?) ?? 'Unnamed';
    final formCode = ((tpl['form_code'] as String?) ?? '').trim();
    final currentRev = (tpl['revision_number'] as int?) ?? 1;
    final controller = _revControllers[id] ??=
        TextEditingController(text: currentRev.toString());
    final isSaving = _savingIds.contains(id);

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.grey.shade200),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.03),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(name,
                    style:
                        const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis),
                const SizedBox(height: 3),
                Text(
                  formCode.isNotEmpty
                      ? '$formCode  ·  currently Rev $currentRev'
                      : 'currently Rev $currentRev  ·  no form code set',
                  style: TextStyle(fontSize: 11.5, color: Colors.grey.shade600),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          SizedBox(
            width: 56,
            child: TextField(
              controller: controller,
              keyboardType: TextInputType.number,
              textAlign: TextAlign.center,
              decoration: InputDecoration(
                isDense: true,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                filled: true,
                fillColor: Colors.grey.shade50,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: Colors.grey.shade300),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: Colors.grey.shade300),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: const BorderSide(color: Color(0xFF003087), width: 2),
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          SizedBox(
            width: 40,
            height: 40,
            child: isSaving
                ? const Padding(
                    padding: EdgeInsets.all(10),
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : IconButton(
                    icon: const Icon(Icons.save_rounded,
                        color: Color(0xFF003087)),
                    tooltip: 'Save revision',
                    onPressed: () => _saveRevision(tpl),
                  ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF5F6FA),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: widget.categoryColor,
        onPressed: _showAddDialog,
        icon: const Icon(Icons.add, color: Colors.white),
        label:
            const Text('Add Document Type', style: TextStyle(color: Colors.white)),
      ),
      body: Column(
        children: [
          Container(
            color: widget.categoryColor,
            child: SafeArea(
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
                          const Text('Document Type Revisions',
                              style: TextStyle(
                                  fontSize: 10,
                                  color: Color(0xFFFFD700),
                                  fontWeight: FontWeight.w700)),
                          Text(widget.categoryName,
                              style: const TextStyle(
                                  fontSize: 15,
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis),
                        ],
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
          Expanded(
            child: isLoading
                ? const Center(child: CircularProgressIndicator())
                : RefreshIndicator(
                    onRefresh: _load,
                    child: _templates.isEmpty
                        ? ListView(
                            padding: const EdgeInsets.all(24),
                            children: [
                              const SizedBox(height: 40),
                              Icon(Icons.description_outlined,
                                  size: 48, color: Colors.grey.shade300),
                              const SizedBox(height: 12),
                              Text(
                                'No document types yet for ${widget.categoryName}.\n'
                                'Tap "Add Document Type" below to register the '
                                'first one — including its real revision — so '
                                'uploads and scans of it can be identified.',
                                textAlign: TextAlign.center,
                                style: TextStyle(color: Colors.grey.shade500),
                              ),
                            ],
                          )
                        : ListView(
                            padding: const EdgeInsets.fromLTRB(16, 16, 16, 90),
                            children:
                                _templates.map(_buildRevisionCard).toList(),
                          ),
                  ),
          ),
        ],
      ),
    );
  }
}
