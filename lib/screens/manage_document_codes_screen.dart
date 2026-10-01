import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'document_code_parser.dart';
import 'office_clusters.dart';

/// Lets the Super Admin (DCO) add, rename, or retire the codes the
/// rule-based classifier reads off a document's footer — WITHOUT
/// touching Dart code or redeploying the app.
///
/// This is the direct answer to "the classifier is rule-based, not
/// machine learning, so it can never learn a brand-new code by
/// itself": before this screen existed, DocType letters (F/SP/M),
/// Office Cluster codes (ADF/SAS/RIE/AQA), and Division codes (HRM/
/// FIN/DCO/etc.) were all hardcoded inside document_code_parser.dart.
/// Now they live in three small Supabase tables (code_doc_types,
/// code_clusters, code_divisions — see document_codes_migration.sql)
/// that this screen manages, and every change here calls
/// DocumentCodeParser.loadFromSupabase() immediately afterward, so a
/// newly added code starts being recognized right away — no restart.
class ManageDocumentCodesScreen extends StatefulWidget {
  const ManageDocumentCodesScreen({super.key});

  @override
  State<ManageDocumentCodesScreen> createState() =>
      _ManageDocumentCodesScreenState();
}

class _ManageDocumentCodesScreenState extends State<ManageDocumentCodesScreen>
    with SingleTickerProviderStateMixin {
  final supabase = Supabase.instance.client;
  late final TabController _tabController;

  bool isLoading = true;
  List<Map<String, dynamic>> docTypes = [];
  List<Map<String, dynamic>> clusters = [];
  List<Map<String, dynamic>> divisions = [];
  List<Map<String, dynamic>> categories = [];

  final _codeController = TextEditingController();
  final _nameController = TextEditingController();
  final _labelController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
    _loadAll();
  }

  @override
  void dispose() {
    _tabController.dispose();
    _codeController.dispose();
    _nameController.dispose();
    _labelController.dispose();
    super.dispose();
  }

  Future<void> _loadAll() async {
    setState(() => isLoading = true);
    try {
      final results = await Future.wait([
        supabase.from('code_doc_types').select().order('code'),
        supabase.from('code_clusters').select().order('code'),
        supabase.from('code_divisions').select().order('code'),
        supabase.from('categories').select().order('name'),
      ]);
      setState(() {
        docTypes = List<Map<String, dynamic>>.from(results[0]);
        clusters = List<Map<String, dynamic>>.from(results[1]);
        divisions = List<Map<String, dynamic>>.from(results[2]);
        categories = List<Map<String, dynamic>>.from(results[3]);
        isLoading = false;
      });
    } catch (e) {
      setState(() => isLoading = false);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
                'Could not load document codes — have you run document_codes_migration.sql yet? ($e)'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  // Refreshes both this screen's lists AND the classifier's live
  // in-memory copy, so an add/edit/delete here takes effect on the
  // NEXT document scanned or uploaded, without restarting the app.
  Future<void> _refreshEverything() async {
    await DocumentCodeParser.loadFromSupabase(supabase);
    await _loadAll();
  }

  String? _categoryNameOf(String? id) {
    if (id == null) return null;
    for (final cat in categories) {
      if (cat['id']?.toString() == id) {
        return OfficeClusters.displayName(cat['name']?.toString());
      }
    }
    return null;
  }

  // ---------------------------------------------------------------
  // Doc Types CRUD
  // ---------------------------------------------------------------

  Future<void> _saveDocType({String? existingCode}) async {
    final code = _codeController.text.trim().toUpperCase();
    final name = _nameController.text.trim();
    if (code.isEmpty || name.isEmpty) return;
    try {
      if (existingCode != null) {
        await supabase
            .from('code_doc_types')
            .update({'name': name}).eq('code', existingCode);
      } else {
        await supabase.from('code_doc_types').insert({
          'code': code,
          'name': name,
        });
      }
      if (mounted) Navigator.pop(context);
      await _refreshEverything();
      _showSnack(existingCode != null ? 'Document type updated!' : 'Document type added!');
    } catch (e) {
      _showSnack('Error: $e', isError: true);
    }
  }

  Future<void> _deleteDocType(String code) async {
    try {
      await supabase.from('code_doc_types').delete().eq('code', code);
      await _refreshEverything();
      _showSnack('Document type deleted!');
    } catch (e) {
      _showSnack('Error: $e', isError: true);
    }
  }

  // ---------------------------------------------------------------
  // Clusters CRUD
  // ---------------------------------------------------------------

  Future<void> _saveCluster({
    String? existingCode,
    required String? selectedCategoryId,
  }) async {
    final code = _codeController.text.trim().toUpperCase();
    final name = _nameController.text.trim();
    final label = _labelController.text.trim();
    if (code.isEmpty || name.isEmpty) return;
    try {
      final data = {
        'name': name,
        'rule_label': label.isEmpty ? null : label,
        'category_id': selectedCategoryId,
      };
      if (existingCode != null) {
        await supabase.from('code_clusters').update(data).eq('code', existingCode);
      } else {
        await supabase.from('code_clusters').insert({'code': code, ...data});
      }
      if (mounted) Navigator.pop(context);
      await _refreshEverything();
      _showSnack(existingCode != null ? 'Office cluster updated!' : 'Office cluster added!');
    } catch (e) {
      _showSnack('Error: $e', isError: true);
    }
  }

  Future<void> _deleteCluster(String code) async {
    try {
      await supabase.from('code_clusters').delete().eq('code', code);
      await _refreshEverything();
      _showSnack('Office cluster deleted (its divisions were removed too)!');
    } catch (e) {
      _showSnack('Error: $e', isError: true);
    }
  }

  // ---------------------------------------------------------------
  // Divisions CRUD
  // ---------------------------------------------------------------

  Future<void> _saveDivision({
    String? existingId,
    required String clusterCode,
  }) async {
    final code = _codeController.text.trim().toUpperCase();
    final name = _nameController.text.trim();
    if (code.isEmpty || name.isEmpty || clusterCode.isEmpty) return;
    try {
      if (existingId != null) {
        await supabase.from('code_divisions').update({
          'cluster_code': clusterCode,
          'code': code,
          'name': name,
        }).eq('id', existingId);
      } else {
        await supabase.from('code_divisions').insert({
          'cluster_code': clusterCode,
          'code': code,
          'name': name,
        });
      }
      if (mounted) Navigator.pop(context);
      await _refreshEverything();
      _showSnack(existingId != null ? 'Division updated!' : 'Division added!');
    } catch (e) {
      _showSnack('Error: $e', isError: true);
    }
  }

  Future<void> _deleteDivision(String id) async {
    try {
      await supabase.from('code_divisions').delete().eq('id', id);
      await _refreshEverything();
      _showSnack('Division deleted!');
    } catch (e) {
      _showSnack('Error: $e', isError: true);
    }
  }

  void _showSnack(String message, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: isError ? Colors.red : Colors.green,
      ),
    );
  }

  // ---------------------------------------------------------------
  // Dialogs
  // ---------------------------------------------------------------

  void _showDocTypeDialog({Map<String, dynamic>? existing}) {
    final isEdit = existing != null;
    _codeController.text = isEdit ? (existing['code'] ?? '') : '';
    _nameController.text = isEdit ? (existing['name'] ?? '') : '';

    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(isEdit ? 'Edit Document Type' : 'Add Document Type'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _fieldLabel('Code'),
              _textField(
                _codeController,
                hint: 'e.g. SP',
                enabled: !isEdit,
                textCapitalization: TextCapitalization.characters,
              ),
              const SizedBox(height: 14),
              _fieldLabel('Full Name'),
              _textField(_nameController, hint: 'e.g. System Procedures'),
              const SizedBox(height: 4),
              Text(
                'This is the FIRST segment of a footer code, e.g. the "F" in F-ADF-HRM-015.',
                style: TextStyle(fontSize: 11, color: Colors.grey.shade500),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel', style: TextStyle(color: Colors.grey)),
          ),
          ElevatedButton(
            onPressed: () =>
                _saveDocType(existingCode: isEdit ? existing['code'] as String : null),
            style: _primaryButtonStyle,
            child: Text(isEdit ? 'Save' : 'Add'),
          ),
        ],
      ),
    );
  }

  void _showClusterDialog({Map<String, dynamic>? existing}) {
    final isEdit = existing != null;
    _codeController.text = isEdit ? (existing['code'] ?? '') : '';
    _nameController.text = isEdit ? (existing['name'] ?? '') : '';
    _labelController.text = isEdit ? (existing['rule_label'] ?? '') : '';
    String? selectedCategoryId =
        isEdit ? existing['category_id']?.toString() : null;

    showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Text(isEdit ? 'Edit Office Cluster' : 'Add Office Cluster'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _fieldLabel('Code'),
                _textField(
                  _codeController,
                  hint: 'e.g. AQA',
                  enabled: !isEdit,
                  textCapitalization: TextCapitalization.characters,
                ),
                const SizedBox(height: 14),
                _fieldLabel('Full Name'),
                _textField(_nameController,
                    hint: 'e.g. Academics and Quality Assurance'),
                const SizedBox(height: 14),
                _fieldLabel('Linked Office (optional)'),
                const SizedBox(height: 4),
                Text(
                  'Which of your existing offices a scanned code under this cluster should file into.',
                  style: TextStyle(fontSize: 11, color: Colors.grey.shade500),
                ),
                const SizedBox(height: 8),
                Container(
                  decoration: BoxDecoration(
                    color: Colors.grey.shade50,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Colors.grey.shade300),
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String?>(
                      isExpanded: true,
                      value: selectedCategoryId,
                      hint: const Text('No office linked yet',
                          style: TextStyle(fontSize: 13)),
                      items: [
                        const DropdownMenuItem<String?>(
                          value: null,
                          child: Text('— None —', style: TextStyle(fontSize: 13)),
                        ),
                        ...categories.map((cat) => DropdownMenuItem<String?>(
                              value: cat['id']?.toString(),
                              child: Text(
                                  OfficeClusters.displayName(
                                      cat['name'] as String?),
                                  style: const TextStyle(fontSize: 13)),
                            )),
                      ],
                      onChanged: (val) =>
                          setDialogState(() => selectedCategoryId = val),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                _fieldLabel('Fallback Match Label (optional)'),
                const SizedBox(height: 4),
                Text(
                  'Only used if no office is linked above — matched against office names the same way the old keyword rules do.',
                  style: TextStyle(fontSize: 11, color: Colors.grey.shade500),
                ),
                const SizedBox(height: 8),
                _textField(_labelController, hint: 'e.g. Academic Affairs'),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel', style: TextStyle(color: Colors.grey)),
            ),
            ElevatedButton(
              onPressed: () => _saveCluster(
                existingCode: isEdit ? existing['code'] as String : null,
                selectedCategoryId: selectedCategoryId,
              ),
              style: _primaryButtonStyle,
              child: Text(isEdit ? 'Save' : 'Add'),
            ),
          ],
        ),
      ),
    );
  }

  void _showDivisionDialog({Map<String, dynamic>? existing}) {
    final isEdit = existing != null;
    _codeController.text = isEdit ? (existing['code'] ?? '') : '';
    _nameController.text = isEdit ? (existing['name'] ?? '') : '';
    String? selectedCluster =
        isEdit ? existing['cluster_code']?.toString() : (clusters.isNotEmpty ? clusters.first['code']?.toString() : null);

    if (clusters.isEmpty) {
      _showSnack('Add an office cluster first before adding a division.', isError: true);
      return;
    }

    showDialog(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Text(isEdit ? 'Edit Division' : 'Add Division'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _fieldLabel('Office Cluster'),
                const SizedBox(height: 8),
                Container(
                  decoration: BoxDecoration(
                    color: Colors.grey.shade50,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Colors.grey.shade300),
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      isExpanded: true,
                      value: selectedCluster,
                      items: clusters
                          .map((cl) => DropdownMenuItem<String>(
                                value: cl['code']?.toString(),
                                child: Text(
                                    '${cl['code']} — ${cl['name'] ?? ''}',
                                    style: const TextStyle(fontSize: 13)),
                              ))
                          .toList(),
                      onChanged: (val) =>
                          setDialogState(() => selectedCluster = val),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                _fieldLabel('Code'),
                _textField(
                  _codeController,
                  hint: 'e.g. IRL',
                  textCapitalization: TextCapitalization.characters,
                ),
                const SizedBox(height: 14),
                _fieldLabel('Full Name'),
                _textField(_nameController, hint: 'e.g. International Relations'),
                const SizedBox(height: 4),
                Text(
                  'This is the THIRD segment of a footer code, e.g. the "HRM" in F-ADF-HRM-015.',
                  style: TextStyle(fontSize: 11, color: Colors.grey.shade500),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel', style: TextStyle(color: Colors.grey)),
            ),
            ElevatedButton(
              onPressed: () => _saveDivision(
                existingId: isEdit ? existing['id'] as String : null,
                clusterCode: selectedCluster ?? '',
              ),
              style: _primaryButtonStyle,
              child: Text(isEdit ? 'Save' : 'Add'),
            ),
          ],
        ),
      ),
    );
  }

  void _confirmDelete(String title, String message, VoidCallback onConfirm) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(context);
              onConfirm();
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
  }

  static final _primaryButtonStyle = ElevatedButton.styleFrom(
    backgroundColor: const Color(0xFF003087),
    foregroundColor: Colors.white,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
  );

  Widget _fieldLabel(String text) => Text(
        text,
        style: const TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: Color(0xFF003087),
        ),
      );

  Widget _textField(
    TextEditingController controller, {
    required String hint,
    bool enabled = true,
    TextCapitalization textCapitalization = TextCapitalization.none,
  }) {
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: TextField(
        controller: controller,
        enabled: enabled,
        textCapitalization: textCapitalization,
        decoration: InputDecoration(
          hintText: hint,
          hintStyle: TextStyle(color: Colors.grey.shade400, fontSize: 13),
          filled: true,
          fillColor: enabled ? Colors.grey.shade50 : Colors.grey.shade200,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: BorderSide(color: Colors.grey.shade300),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: const BorderSide(color: Color(0xFF003087), width: 2),
          ),
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF5F6FA),
      floatingActionButton: FloatingActionButton(
        onPressed: () {
          switch (_tabController.index) {
            case 0:
              _showDocTypeDialog();
              break;
            case 1:
              _showClusterDialog();
              break;
            default:
              _showDivisionDialog();
          }
        },
        backgroundColor: const Color(0xFF003087),
        child: const Icon(Icons.add, color: Colors.white),
      ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            decoration: const BoxDecoration(color: Color(0xFF003087)),
            child: Stack(
              children: [
                Positioned.fill(
                  child: Opacity(
                    opacity: 0.15,
                    child: Image.asset('assets/images/bisubal.jpg', fit: BoxFit.cover),
                  ),
                ),
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SafeArea(
                      bottom: false,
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
                                  width: 36, height: 36, fit: BoxFit.cover),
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
                                  'Manage Document Codes',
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
                              onPressed: _refreshEverything,
                            ),
                          ],
                        ),
                      ),
                    ),
                    TabBar(
                      controller: _tabController,
                      indicatorColor: const Color(0xFFFFD700),
                      indicatorWeight: 3,
                      labelColor: Colors.white,
                      unselectedLabelColor: Colors.white60,
                      labelStyle:
                          const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                      onTap: (_) => setState(() {}),
                      tabs: const [
                        Tab(text: 'Doc Types'),
                        Tab(text: 'Clusters'),
                        Tab(text: 'Divisions'),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          ),
          Container(
            width: double.infinity,
            color: Colors.amber.withValues(alpha: 0.12),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Row(
              children: [
                const Icon(Icons.info_outline_rounded, color: Colors.amber, size: 16),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Rule-based classification only recognizes codes you\'ve told it about. Add a new one here any time — no app update needed.',
                    style: TextStyle(fontSize: 11, color: Colors.grey.shade700, height: 1.3),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: isLoading
                ? const Center(child: CircularProgressIndicator())
                : TabBarView(
                    controller: _tabController,
                    children: [
                      _docTypesTab(),
                      _clustersTab(),
                      _divisionsTab(),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _emptyState(String message) => Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.inbox_outlined, size: 56, color: Colors.grey.shade300),
            const SizedBox(height: 12),
            Text(message,
                style: TextStyle(color: Colors.grey.shade400, fontSize: 14)),
          ],
        ),
      );

  Widget _card({required Widget child}) => Container(
        margin: const EdgeInsets.only(bottom: 10),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          boxShadow: [
            BoxShadow(
              color: Colors.grey.withValues(alpha: 0.08),
              blurRadius: 8,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: child,
      );

  Widget _docTypesTab() {
    if (docTypes.isEmpty) {
      return _emptyState('No document types yet — tap + to add one\n(e.g. F, SP, M)');
    }
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: docTypes.length,
      itemBuilder: (context, index) {
        final dt = docTypes[index];
        return _card(
          child: ListTile(
            leading: Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFF003087).withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                (dt['code'] ?? '').toString(),
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF003087),
                  fontSize: 12,
                ),
              ),
            ),
            title: Text(dt['name'] ?? '',
                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
            subtitle: Text('Code: ${dt['code']}',
                style: TextStyle(fontSize: 11, color: Colors.grey.shade500)),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: const Icon(Icons.edit_outlined, color: Color(0xFF003087)),
                  onPressed: () => _showDocTypeDialog(existing: dt),
                ),
                IconButton(
                  icon: const Icon(Icons.delete_outline, color: Colors.red),
                  onPressed: () => _confirmDelete(
                    'Delete Document Type',
                    'Delete "${dt['name']}" (${dt['code']})? Codes already printed on documents keep working for lookup, but new documents with this letter will stop being recognized.',
                    () => _deleteDocType(dt['code']),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _clustersTab() {
    if (clusters.isEmpty) {
      return _emptyState('No office clusters yet — tap + to add one\n(e.g. ADF, SAS, RIE, AQA)');
    }
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: clusters.length,
      itemBuilder: (context, index) {
        final cl = clusters[index];
        final linkedOffice = _categoryNameOf(cl['category_id']?.toString());
        final divisionCount =
            divisions.where((d) => d['cluster_code'] == cl['code']).length;
        return _card(
          child: ListTile(
            leading: Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFFE65100).withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                (cl['code'] ?? '').toString(),
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  color: Color(0xFFE65100),
                  fontSize: 12,
                ),
              ),
            ),
            title: Text(cl['name'] ?? '',
                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
            subtitle: Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Row(
                children: [
                  Icon(
                    linkedOffice != null ? Icons.link : Icons.link_off,
                    size: 11,
                    color: linkedOffice != null ? Colors.green : Colors.grey.shade400,
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      linkedOffice != null
                          ? 'Linked to $linkedOffice · $divisionCount division(s)'
                          : 'Not linked to an office yet · $divisionCount division(s)',
                      style: TextStyle(fontSize: 11, color: Colors.grey.shade500),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: const Icon(Icons.edit_outlined, color: Color(0xFF003087)),
                  onPressed: () => _showClusterDialog(existing: cl),
                ),
                IconButton(
                  icon: const Icon(Icons.delete_outline, color: Colors.red),
                  onPressed: () => _confirmDelete(
                    'Delete Office Cluster',
                    'Delete "${cl['name']}" (${cl['code']})? This also deletes its $divisionCount division(s).',
                    () => _deleteCluster(cl['code']),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _divisionsTab() {
    if (divisions.isEmpty) {
      return _emptyState('No divisions yet — tap + to add one\n(e.g. HRM under ADF)');
    }
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: divisions.length,
      itemBuilder: (context, index) {
        final dv = divisions[index];
        return _card(
          child: ListTile(
            leading: Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFF00838F).withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                (dv['code'] ?? '').toString(),
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF00838F),
                  fontSize: 11,
                ),
              ),
            ),
            title: Text(dv['name'] ?? '',
                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
            subtitle: Text('${dv['cluster_code']} : ${dv['code']}',
                style: TextStyle(fontSize: 11, color: Colors.grey.shade500)),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: const Icon(Icons.edit_outlined, color: Color(0xFF003087)),
                  onPressed: () => _showDivisionDialog(existing: dv),
                ),
                IconButton(
                  icon: const Icon(Icons.delete_outline, color: Colors.red),
                  onPressed: () => _confirmDelete(
                    'Delete Division',
                    'Delete "${dv['name']}" (${dv['cluster_code']}:${dv['code']})?',
                    () => _deleteDivision(dv['id'] as String),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
