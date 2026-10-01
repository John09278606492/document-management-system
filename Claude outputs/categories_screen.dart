import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'department_logos.dart';
import 'office_clusters.dart';

class CategoriesScreen extends StatefulWidget {
  const CategoriesScreen({super.key});

  @override
  State<CategoriesScreen> createState() => _CategoriesScreenState();
}

class _CategoriesScreenState extends State<CategoriesScreen> {
  final supabase = Supabase.instance.client;
  List<Map<String, dynamic>> categories = [];
  bool isLoading = true;
  final _nameController = TextEditingController();
  final _retentionController = TextEditingController(text: '5');

  // Common retention periods offices actually use — offered as quick
  // picks so the Document Control Officer doesn't have to guess a
  // number. "Custom" still allows typing any value.
  final List<int> _retentionPresets = [1, 2, 3, 5, 10];

  bool _seeding = false;

  // code -> row from Supabase's `code_clusters` table (code, name,
  // rule_label, category_id, logo_url — logo_url is only read/written
  // here if that column has been added; see _uploadClusterLogo below).
  // Kept separate from `categories` since clusters are a grouping layer
  // ABOVE the per-division categories, not categories themselves.
  Map<String, Map<String, dynamic>> _clusterRows = {};

  // Which cluster sections are currently expanded, by code — collapsed
  // (not in this set) by default, same as before, just tracked here
  // instead of left to ExpansionTile's own internal state so the header
  // can be redrawn as a custom gradient banner (see _buildClusterSection).
  final Set<String> _expandedClusters = {};

  @override
  void initState() {
    super.initState();
    _loadAll();
  }

  @override
  void dispose() {
    _nameController.dispose();
    _retentionController.dispose();
    super.dispose();
  }

  Future<void> _loadAll() async {
    setState(() => isLoading = true);
    await Future.wait([_loadCategories(silent: true), _loadClusters()]);
    if (mounted) setState(() => isLoading = false);
  }

  Future<void> _loadCategories({bool silent = false}) async {
    try {
      final response = await supabase
          .from('categories')
          .select()
          .order('created_at');
      if (!mounted) return;
      setState(() => categories = List<Map<String, dynamic>>.from(response));
    } catch (e) {
      // leave categories as-is
    } finally {
      if (!silent && mounted) setState(() => isLoading = false);
    }
  }

  // Loads the 4 (or more) real clusters from Supabase's `code_clusters`
  // table — same table "Manage Document Codes" already manages — purely
  // to pick up each cluster's display name override and uploaded logo,
  // if any. If this table isn't reachable for any reason, the screen
  // still works fine using OfficeClusters.clusterOrder's static names and no logos.
  Future<void> _loadClusters() async {
    try {
      final response = await supabase.from('code_clusters').select();
      if (!mounted) return;
      setState(() {
        _clusterRows = {
          for (final row in List<Map<String, dynamic>>.from(response))
            (row['code'] ?? '').toString().trim().toUpperCase(): row,
        };
      });
    } catch (e) {
      // code_clusters not reachable — fall back to static names only.
    }
  }

  // One-tap "add every official BISU office I don't have yet" — see
  // OfficeClusters.officeSeed above. Never touches or duplicates an existing
  // an office already present (matched by its bare code, its full name,
  // or a close variant of the full name) is simply skipped, so this is
  // safe to tap again later after adding a few more by hand.
  Future<void> _seedDefaultOffices() async {
    final existingNames = categories
        .map((c) => (c['name'] ?? '').toString().trim().toLowerCase())
        .where((n) => n.isNotEmpty)
        .toSet();

    final toAdd = OfficeClusters.officeSeed.where((office) {
      final code = office['code']!.toLowerCase();
      final fullName = office['name']!.toLowerCase();
      if (existingNames.contains(code) || existingNames.contains(fullName)) {
        return false;
      }
      // Fuzzy check against the full descriptive name only — never the
      // bare code, since a short 2-4 letter code risks a false
      // "already exists" match against an unrelated category (same
      // caution as document_code_parser.dart's own matching).
      return !existingNames
          .any((n) => n.contains(fullName) || fullName.contains(n));
    }).toList();

    if (toAdd.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content:
            Text('Every official BISU office is already in your list — nothing to add.'),
        backgroundColor: Colors.blue,
      ));
      return;
    }

    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Add Official BISU Offices'),
        content: SingleChildScrollView(
          child: Text(
            'This adds ${toAdd.length} office${toAdd.length == 1 ? '' : 's'} not yet in '
            'your list, each with a 5-year default retention (change it anytime '
            'per office afterward), grouped automatically under its cluster:\n\n'
            '${toAdd.map((o) => '${o['code']} — ${o['name']}').join('\n')}',
            style: const TextStyle(fontSize: 12.5, height: 1.5),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF003087),
              foregroundColor: Colors.white,
            ),
            child: const Text('Add All'),
          ),
        ],
      ),
    );
    if (confirm != true) return;

    setState(() => _seeding = true);
    try {
      await supabase.from('categories').insert(
        toAdd.map((o) => {'name': o['code'], 'retention_years': 5}).toList(),
      );
      await _loadCategories();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('${toAdd.length} office${toAdd.length == 1 ? '' : 's'} added!'),
        backgroundColor: Colors.green,
      ));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Error adding offices: $e'),
        backgroundColor: Colors.red,
      ));
    } finally {
      if (mounted) setState(() => _seeding = false);
    }
  }

  int _retentionYearsOf(Map<String, dynamic> cat) {
    final raw = cat['retention_years'];
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    return int.tryParse(raw?.toString() ?? '') ?? 5;
  }

  // Cluster lookup/grouping logic (the static office->cluster map, the
  // grouping itself, and the shared color/icon mapping) now lives in
  // OfficeClusters so the DCO's Offices/Documents screen groups offices
  // the exact same way — see office_clusters.dart.
  Map<String, List<Map<String, dynamic>>> _groupByCluster() {
    return OfficeClusters.groupByCluster(categories);
  }

  String _clusterDisplayName(String code) {
    final name = (_clusterRows[code]?['name'] ?? '').toString().trim();
    return name.isNotEmpty ? name : OfficeClusters.clusterFallbackName(code);
  }

  String? _clusterLogoUrl(String code) {
    final url = (_clusterRows[code]?['logo_url'] ?? '').toString().trim();
    return url.isEmpty ? null : url;
  }

  // Uploads a picked logo image to Supabase Storage (same 'documents'
  // bucket everything else in this app already uses, under its own
  // 'category-logos/' path) and returns its public URL, or null if the
  // file couldn't be read for any reason.
  Future<String?> _uploadLogo(PlatformFile file) async {
    Uint8List bytes;
    if (file.bytes != null) {
      bytes = file.bytes!;
    } else if (file.path != null) {
      bytes = await File(file.path!).readAsBytes();
    } else {
      return null;
    }
    final storagePath =
        'category-logos/${DateTime.now().millisecondsSinceEpoch}_${file.name}';
    await supabase.storage.from('documents').uploadBinary(storagePath, bytes);
    return supabase.storage.from('documents').getPublicUrl(storagePath);
  }

  // Lets the Document Control Officer set a logo for a whole cluster
  // header (e.g. the "Administration and Finance" group), not just an
  // individual office. Only WRITES to an existing `code_clusters` row —
  // it never inserts a new one, since that table's other columns
  // (rule_label, category_id) are owned by "Manage Document Codes" and
  // this screen doesn't know safe defaults for them. If the cluster
  // hasn't been set up there yet, this guides the user there instead.
  Future<void> _uploadClusterLogo(String clusterCode, String clusterName) async {
    if (!_clusterRows.containsKey(clusterCode)) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(
            'Set up the "$clusterName" cluster first in Manage Document Codes → Clusters, then come back here to add its logo.'),
        backgroundColor: Colors.orange,
      ));
      return;
    }
    final result =
        await FilePicker.platform.pickFiles(type: FileType.image, withData: true);
    if (result == null || result.files.isEmpty) return;
    final url = await _uploadLogo(result.files.first);
    if (url == null) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Could not read the picked image — try again.'),
        backgroundColor: Colors.red,
      ));
      return;
    }
    try {
      await supabase
          .from('code_clusters')
          .update({'logo_url': url}).eq('code', clusterCode);
      await _loadClusters();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Cluster logo updated!'),
        backgroundColor: Colors.green,
      ));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(
            'Error: $e\n\nIf this mentions "logo_url", run: ALTER TABLE code_clusters ADD COLUMN IF NOT EXISTS logo_url text;'),
        backgroundColor: Colors.red,
      ));
    }
  }

  // [logoUrl]: null = leave whatever logo this category already has (or
  // has none) untouched; '' = explicitly remove the logo; anything else
  // = the newly-uploaded logo's URL to save.
  //
  // [clusterCode]: only written when non-null (an explicit manual
  // cluster override was picked in the dialog below) — this keeps the
  // add-category flow working even on installs that haven't run the
  // optional `cluster_code` migration yet, since every default BISU
  // office already groups correctly via the static fallback map without
  // ever needing this column.
  Future<void> _addCategory({String? logoUrl, String? clusterCode}) async {
    if (_nameController.text.trim().isEmpty) return;
    final years = int.tryParse(_retentionController.text.trim()) ?? 5;
    try {
      await supabase.from('categories').insert({
        'name': _nameController.text.trim(),
        'retention_years': years,
        if (logoUrl != null)
          'logo_url': logoUrl.isEmpty ? null : logoUrl,
        if (clusterCode != null) 'cluster_code': clusterCode,
      });
      _nameController.clear();
      _retentionController.text = '5';
      Navigator.pop(context);
      _loadCategories();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Category added successfully!'),
          backgroundColor: Colors.green,
        ),
      );
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Error: $e'), backgroundColor: Colors.red),
      );
    }
  }

  // Updates an existing category's name, retention period, logo, and/or
  // cluster override. Note on retention: this only affects documents
  // uploaded AFTER the change — documents already uploaded keep the
  // retention_date that was already computed for them at upload time,
  // so changing this never silently moves an already-set expiry date.
  // See _addCategory above for what the [logoUrl]/[clusterCode]
  // parameters mean.
  Future<void> _updateCategory(String id,
      {String? logoUrl, String? clusterCode}) async {
    if (_nameController.text.trim().isEmpty) return;
    final years = int.tryParse(_retentionController.text.trim()) ?? 5;
    try {
      await supabase.from('categories').update({
        'name': _nameController.text.trim(),
        'retention_years': years,
        if (logoUrl != null)
          'logo_url': logoUrl.isEmpty ? null : logoUrl,
        if (clusterCode != null) 'cluster_code': clusterCode,
      }).eq('id', id);
      Navigator.pop(context);
      _loadCategories();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Category updated!'),
          backgroundColor: Colors.green,
        ),
      );
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Error: $e'), backgroundColor: Colors.red),
      );
    }
  }

  Future<void> _deleteCategory(String id) async {
    try {
      await supabase.from('categories').delete().eq('id', id);
      _loadCategories();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Category deleted!'),
          backgroundColor: Colors.green,
        ),
      );
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Error: $e'), backgroundColor: Colors.red),
      );
    }
  }

  // Shared dialog for both "Add" and "Edit" — pass an existing category
  // to edit it in place, or nothing to add a new one.
  void _showCategoryDialog({Map<String, dynamic>? existing}) {
    final isEdit = existing != null;
    _nameController.text = isEdit ? (existing['name'] ?? '') : '';
    _retentionController.text =
        isEdit ? _retentionYearsOf(existing).toString() : '5';

    // Logo state for this dialog instance only — see _addCategory's doc
    // comment for what the null / '' / real-url tri-state passed to it
    // ends up meaning.
    PlatformFile? pickedLogo;
    Uint8List? pickedLogoBytes;
    String? existingLogoUrl = isEdit ? existing['logo_url'] as String? : null;
    bool removeLogo = false;
    bool uploadingLogo = false;

    // Cluster override state — defaults to whichever cluster this
    // office is already resolving to (its own explicit cluster_code, or
    // the static fallback), so opening "Edit" on an already-correctly-
    // grouped office shows its real cluster pre-selected rather than
    // blank.
    String? selectedClusterCode =
        isEdit ? OfficeClusters.clusterCodeOf(existing) : null;

    showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) {
          final selectedYears = int.tryParse(_retentionController.text);
          return AlertDialog(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
            title: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: const Color(0xFFE65100).withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(
                    isEdit ? Icons.edit_outlined : Icons.category,
                    color: const Color(0xFFE65100),
                    size: 20,
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  isEdit ? 'Edit Category' : 'Add Category',
                  style: const TextStyle(fontSize: 16),
                ),
              ],
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Category Name',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF003087),
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _nameController,
                    autofocus: !isEdit,
                    decoration: InputDecoration(
                      hintText: 'e.g. Research, Finance, HR',
                      hintStyle: TextStyle(
                        color: Colors.grey.shade400,
                        fontSize: 13,
                      ),
                      filled: true,
                      fillColor: Colors.grey.shade50,
                      border: OutlineInputBorder(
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
                  ),
                  const SizedBox(height: 16),
                  const Text(
                    'Office Logo (optional)',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF003087),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Shown next to this office everywhere it appears in the app.',
                    style: TextStyle(fontSize: 11, color: Colors.grey.shade500),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      GestureDetector(
                        onTap: () async {
                          final result = await FilePicker.platform.pickFiles(
                            type: FileType.image,
                            withData: true,
                          );
                          if (result != null && result.files.isNotEmpty) {
                            setDialogState(() {
                              pickedLogo = result.files.first;
                              pickedLogoBytes = pickedLogo!.bytes;
                              removeLogo = false;
                            });
                          }
                        },
                        child: Container(
                          width: 56,
                          height: 56,
                          decoration: BoxDecoration(
                            color: Colors.grey.shade100,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: Colors.grey.shade300),
                          ),
                          child: (pickedLogoBytes != null && !removeLogo)
                              ? ClipRRect(
                                  borderRadius: BorderRadius.circular(11),
                                  child: Image.memory(pickedLogoBytes!,
                                      fit: BoxFit.cover),
                                )
                              : (existingLogoUrl != null &&
                                      existingLogoUrl!.isNotEmpty &&
                                      !removeLogo)
                                  ? ClipRRect(
                                      borderRadius: BorderRadius.circular(11),
                                      child: Image.network(
                                        existingLogoUrl!,
                                        fit: BoxFit.cover,
                                        errorBuilder: (_, __, ___) => Icon(
                                            Icons.add_photo_alternate_outlined,
                                            color: Colors.grey.shade400),
                                      ),
                                    )
                                  : Icon(Icons.add_photo_alternate_outlined,
                                      color: Colors.grey.shade400, size: 24),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          (pickedLogo != null && !removeLogo)
                              ? pickedLogo!.name
                              : (existingLogoUrl != null &&
                                      existingLogoUrl!.isNotEmpty &&
                                      !removeLogo)
                                  ? 'Current logo — tap the image to replace'
                                  : 'Tap to upload an image',
                          style: TextStyle(
                              fontSize: 11.5, color: Colors.grey.shade600),
                        ),
                      ),
                      if ((pickedLogo != null ||
                              (existingLogoUrl != null &&
                                  existingLogoUrl!.isNotEmpty)) &&
                          !removeLogo)
                        IconButton(
                          icon: Icon(Icons.close_rounded,
                              size: 18, color: Colors.red.shade300),
                          onPressed: () => setDialogState(() {
                            pickedLogo = null;
                            pickedLogoBytes = null;
                            removeLogo = true;
                          }),
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  const Text(
                    'Cluster (optional)',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF003087),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Which of the 4 groups this office is shown under. Leave as '
                    'Auto-detect for a real BISU office — only override this for '
                    'a custom office the auto-detect can\'t place.',
                    style: TextStyle(fontSize: 11, color: Colors.grey.shade500),
                  ),
                  const SizedBox(height: 8),
                  DropdownButtonFormField<String?>(
                    initialValue: selectedClusterCode,
                    isExpanded: true,
                    items: [
                      const DropdownMenuItem<String?>(
                        value: null,
                        child: Text('Auto-detect (recommended)'),
                      ),
                      for (final c in OfficeClusters.clusterOrder)
                        DropdownMenuItem<String?>(
                          value: c['code'],
                          child: Text(c['name']!,
                              overflow: TextOverflow.ellipsis),
                        ),
                    ],
                    onChanged: (v) =>
                        setDialogState(() => selectedClusterCode = v),
                    decoration: InputDecoration(
                      filled: true,
                      fillColor: Colors.grey.shade50,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide(color: Colors.grey.shade300),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  const Text(
                    'Retention Period',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF003087),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'How long documents under this office are kept before archiving.',
                    style: TextStyle(fontSize: 11, color: Colors.grey.shade500),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: _retentionPresets.map((y) {
                      final isSelected = selectedYears == y;
                      return GestureDetector(
                        onTap: () => setDialogState(
                            () => _retentionController.text = y.toString()),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 8),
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
                            '$y yr${y > 1 ? 's' : ''}',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: isSelected ? Colors.white : Colors.grey.shade700,
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _retentionController,
                    keyboardType: TextInputType.number,
                    onChanged: (_) => setDialogState(() {}),
                    decoration: InputDecoration(
                      labelText: 'Custom (years)',
                      labelStyle: TextStyle(
                          color: Colors.grey.shade500, fontSize: 12),
                      suffixText: 'years',
                      filled: true,
                      fillColor: Colors.grey.shade50,
                      border: OutlineInputBorder(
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
                  ),
                  if (isEdit) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.amber.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(Icons.info_outline_rounded,
                              color: Colors.amber, size: 14),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              'This only applies to documents uploaded from now on — already-uploaded documents keep their original retention date.',
                              style: TextStyle(
                                  fontSize: 10.5, color: Colors.grey.shade600, height: 1.3),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () {
                  _nameController.clear();
                  _retentionController.text = '5';
                  Navigator.pop(context);
                },
                child: const Text(
                  'Cancel',
                  style: TextStyle(color: Colors.grey),
                ),
              ),
              ElevatedButton(
                onPressed: uploadingLogo
                    ? null
                    : () async {
                        String? logoUrlToSave;
                        if (pickedLogo != null) {
                          setDialogState(() => uploadingLogo = true);
                          logoUrlToSave = await _uploadLogo(pickedLogo!);
                          setDialogState(() => uploadingLogo = false);
                          if (logoUrlToSave == null) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                    'Could not read the picked image — try again.'),
                                backgroundColor: Colors.red,
                              ),
                            );
                            return;
                          }
                        } else if (removeLogo) {
                          logoUrlToSave = '';
                        }
                        if (isEdit) {
                          await _updateCategory(existing['id'] as String,
                              logoUrl: logoUrlToSave,
                              clusterCode: selectedClusterCode);
                        } else {
                          await _addCategory(
                              logoUrl: logoUrlToSave,
                              clusterCode: selectedClusterCode);
                        }
                      },
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF003087),
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                child: uploadingLogo
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white),
                      )
                    : Text(isEdit ? 'Save' : 'Add'),
              ),
            ],
          );
        },
      ),
    );
  }

  void _confirmDelete(String id, String name) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
        ),
        title: const Text('Delete Category'),
        content: Text('Are you sure you want to delete "$name"?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(context);
              _deleteCategory(id);
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
  }

  // Office/cluster -> color and icon mapping now lives in OfficeClusters
  // (see office_clusters.dart) so it's shared with the DCO's
  // Offices/Documents screen instead of duplicated here.
  Color _colorFor(String? categoryName) => OfficeClusters.colorFor(categoryName);

  IconData _iconFor(String? name) => OfficeClusters.iconFor(name);

  // One expandable, collapsed-by-default section per cluster. The header
  // is a colored gradient banner (not a plain white row) so the 4
  // clusters read as distinct, branded bands at a glance — it shows the
  // cluster's own logo (tap to upload/replace one) and name, and
  // expanding it reveals every office category that belongs to it.
  // Returns an empty widget for a cluster with no offices in it yet
  // (e.g. before "Add Official Offices" has been tapped).
  Widget _buildClusterSection(String code) {
    final catsInCluster = _groupByCluster()[code] ?? [];
    if (catsInCluster.isEmpty) return const SizedBox.shrink();

    final isOther = code == 'OTHER';
    final displayName = isOther ? 'Other Offices' : _clusterDisplayName(code);
    final color = _colorFor(displayName);
    final logoUrl = isOther ? null : _clusterLogoUrl(code);
    final expanded = _expandedClusters.contains(code);

    return Container(
      key: PageStorageKey('cluster_$code'),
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
                    GestureDetector(
                      onTap: isOther ? null : () => _uploadClusterLogo(code, displayName),
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          Container(
                            width: 46,
                            height: 46,
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.18),
                              shape: BoxShape.circle,
                              border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.55), width: 1.5),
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
                                            _iconFor(displayName),
                                            color: Colors.white,
                                            size: 21),
                                      ),
                                    )
                                  : Icon(
                                      isOther ? Icons.folder_rounded : _iconFor(displayName),
                                      color: Colors.white,
                                      size: 21,
                                    ),
                            ),
                          ),
                          if (!isOther)
                            Positioned(
                              right: -2,
                              bottom: -2,
                              child: Container(
                                padding: const EdgeInsets.all(3),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF003087),
                                  shape: BoxShape.circle,
                                  border: Border.all(color: Colors.white, width: 1.5),
                                ),
                                child: const Icon(Icons.add_a_photo_rounded,
                                    size: 9, color: Colors.white),
                              ),
                            ),
                        ],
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
                                  size: 12, color: Colors.white.withValues(alpha: 0.85)),
                              const SizedBox(width: 4),
                              Text(
                                '${catsInCluster.length} office${catsInCluster.length == 1 ? '' : 's'}',
                                style: TextStyle(
                                    fontSize: 11, color: Colors.white.withValues(alpha: 0.85)),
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
            secondChild: Column(
              children: [
                const SizedBox(height: 4),
                ...catsInCluster.map(_buildOfficeTile),
                const SizedBox(height: 6),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // One office row inside a cluster section — the same information the
  // old flat list showed, just laid out a little tighter since it's now
  // nested one level in.
  Widget _buildOfficeTile(Map<String, dynamic> cat) {
    final color = _colorFor(cat['name'] as String?);
    final logo = DepartmentLogos.avatar(cat['name'] as String?,
        size: 32, logoUrl: cat['logo_url'] as String?);
    final years = _retentionYearsOf(cat);
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      leading: logo != null
          ? Container(
              padding: const EdgeInsets.all(2),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: color.withValues(alpha: 0.35), width: 1.5),
              ),
              child: logo,
            )
          : Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(Icons.account_balance_rounded, color: color, size: 18),
            ),
      title: Text(
        OfficeClusters.displayName(cat['name'] as String?),
        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
      ),
      subtitle: Row(
        children: [
          Icon(Icons.schedule_rounded, size: 10, color: Colors.grey.shade400),
          const SizedBox(width: 4),
          Text(
            '$years year${years > 1 ? 's' : ''} retention',
            style: TextStyle(fontSize: 10.5, color: Colors.grey.shade500),
          ),
        ],
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            icon: const Icon(Icons.edit_outlined, color: Color(0xFF003087), size: 20),
            onPressed: () => _showCategoryDialog(existing: cat),
          ),
          IconButton(
            icon: const Icon(Icons.delete_outline, color: Colors.red, size: 20),
            onPressed: () => _confirmDelete(
                cat['id'], OfficeClusters.displayName(cat['name'] as String?)),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF5F6FA),
      floatingActionButton: FloatingActionButton(
        onPressed: () => _showCategoryDialog(),
        backgroundColor: const Color(0xFF003087),
        child: const Icon(Icons.add, color: Colors.white),
      ),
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
                        IconButton(
                          icon: const Icon(Icons.arrow_back, color: Colors.white),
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
                            Text(
                              'BISU Balilihan Campus',
                              style: TextStyle(
                                fontSize: 11,
                                color: Color(0xFFFFD700),
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            Text(
                              'Categories',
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
                          onPressed: _loadAll,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),

          // Count bar
          Container(
            color: Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFF003087).withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    '${categories.length} categories',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF003087),
                    ),
                  ),
                ),
                const Spacer(),
                // One-tap way to fill in every office not yet on this
                // list — see _seedDefaultOffices above. The "+" FAB is
                // still there for adding one custom category by hand.
                TextButton.icon(
                  onPressed: _seeding ? null : _seedDefaultOffices,
                  icon: _seeding
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.playlist_add_check_rounded, size: 16),
                  label: const Text('Add Official Offices',
                      style: TextStyle(fontSize: 12)),
                  style: TextButton.styleFrom(
                    foregroundColor: const Color(0xFF003087),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                ),
              ],
            ),
          ),

          // Categories list — grouped into the 4 real BISU clusters,
          // each an expandable section with its own logo. Tap a
          // cluster's logo circle to upload/replace its logo.
          Expanded(
            child: isLoading
                ? const Center(child: CircularProgressIndicator())
                : categories.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.category_outlined,
                              size: 64,
                              color: Colors.grey.shade300,
                            ),
                            const SizedBox(height: 16),
                            Text(
                              'No categories yet',
                              style: TextStyle(
                                color: Colors.grey.shade400,
                                fontSize: 16,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              'Tap "Add Official Offices" above, or the + button, to add one',
                              style: TextStyle(
                                color: Colors.grey.shade400,
                                fontSize: 13,
                              ),
                              textAlign: TextAlign.center,
                            ),
                          ],
                        ),
                      )
                    : RefreshIndicator(
                        onRefresh: _loadAll,
                        child: Builder(builder: (context) {
                          final groups = _groupByCluster();
                          final sectionCodes = [
                            for (final c in OfficeClusters.clusterOrder) c['code']!,
                            if (groups.containsKey('OTHER')) 'OTHER',
                          ];
                          return ListView(
                            padding: const EdgeInsets.all(16),
                            children: [
                              for (final code in sectionCodes)
                                _buildClusterSection(code),
                            ],
                          );
                        }),
                      ),
          ),
        ],
      ),
    );
  }
}
