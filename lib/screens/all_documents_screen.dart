import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'qr_screen.dart';
import 'document_details_screen.dart';
import 'activity_logger.dart';
import 'scanner_screen.dart';
import 'upload_screen.dart';
import 'office_clusters.dart';

class AllDocumentsScreen extends StatefulWidget {
  final VoidCallback? onBack;

  // Set together when this screen should show ONE office's documents
  // only — e.g. launched by tapping an office on the DCO's new
  // "Offices" hub — instead of every office stacked together. Null
  // (the default) keeps today's behavior: every office's documents,
  // grouped, in one scrolling list.
  final String? lockedCategoryId;
  final String? lockedCategoryName;
  final Color? lockedCategoryColor;

  // Set together (with lockedCategoryId) when this screen should show
  // ONE PERSON's uploads only, within that office. Not currently
  // launched from anywhere in the app (OfficeMembersScreen uses
  // lockedRole instead, below, to keep that screen to exactly two
  // tiles — Admin/Staff — no matter how many people an office has),
  // but left in place since AllDocumentsScreen itself already supports
  // it cleanly and it's a reasonable thing to wire up again later.
  final String? lockedUploaderId;
  final String? lockedUploaderName;

  // Set together (with lockedCategoryId) when this screen should show
  // one ROLE's uploads only, within that office — e.g. launched from
  // OfficeMembersScreen by tapping "Admin" or "Staff". Pools everyone
  // who has that role in that office into one list (all Staff members'
  // uploads together), rather than splitting person by person — the
  // office can gain more staff over time without this ever needing
  // more than two tiles to browse. lockedRole is the raw DB value
  // ('admin' or 'staff'); lockedRoleLabel is what's shown on screen.
  final String? lockedRole;
  final String? lockedRoleLabel;

  // Set alone (no lockedCategoryId) when this screen should show
  // documents ROUTED to one office, instead of documents FILED under
  // it — e.g. launched from an Admin's "Incoming" folder on their
  // Documents hub. A document the DCO sends elsewhere (see
  // _routeDocument's "Send to Office") never moves category — it stays
  // filed under whichever office originally uploaded it, only its
  // current_destination text changes — so this has to match against
  // that free-text field directly rather than reusing lockedCategoryId.
  // Matched case-insensitively against each office's bare code name
  // (categories.name), which is exactly what the Send to Office
  // suggestion chips offer the DCO to tap, so a routed document's
  // destination lines up with this office's own identity string.
  final String? lockedDestination;

  // The exact string an Admin taps to route a document back up to the
  // DCO/Super Admin (the "vice versa" direction of Send to Office).
  // Matched case-insensitively in _routeDocument below, and by every
  // "Receive" view that needs to find documents sent to the DCO
  // (dco_offices_screen.dart's Receive tile). Offices are already
  // identified by their bare category code (see categoryNames/
  // _routingSuggestions below); the DCO has no category of her own, so
  // this constant plays the same role for her. Public (on the widget,
  // not the state) so other screens can match against the same value
  // without duplicating the literal.
  static const String dcoDestination = 'DCO';

  // True when this is the currently-selected bottom nav tab. main_screen
  // keeps every tab mounted at once (IndexedStack, so switching tabs is
  // instant and each tab keeps its scroll position/filters) — which
  // means this screen's initState only ever runs ONCE, the first time
  // the app builds it, not every time the DCO switches back to this
  // tab. Without this flag, a document uploaded elsewhere (or approved/
  // archived) while she's on another tab would never show up here
  // until she force-closes and reopens the app. See didUpdateWidget
  // below, which re-fetches the moment this flips from false to true.
  // Defaults to true so a screen pushed on its own (e.g. from the
  // Offices hub) — which is always freshly created anyway — behaves
  // exactly as before.
  final bool isActive;

  const AllDocumentsScreen({
    super.key,
    this.onBack,
    this.lockedCategoryId,
    this.lockedCategoryName,
    this.lockedCategoryColor,
    this.lockedUploaderId,
    this.lockedUploaderName,
    this.lockedRole,
    this.lockedRoleLabel,
    this.lockedDestination,
    this.isActive = true,
  });

  @override
  State<AllDocumentsScreen> createState() => _AllDocumentsScreenState();
}

class _AllDocumentsScreenState extends State<AllDocumentsScreen> {
  Map<String, List<dynamic>> groupedDocuments = {};
  Map<String, List<dynamic>> cachedDocuments = {}; // Cache for offline
  Map<String, String> categoryNames = {};
  Map<String, bool> expandedCategories = {};
  bool isLoading = true;
  bool isOffline = false;
  final TextEditingController searchController = TextEditingController();
  String searchQuery = '';
  String selectedYear = 'All';
  String selectedStatus = 'All';
  List<String> availableYears = ['All'];
  // This office's Document Types (from manage_templates_screen.dart) —
  // shown as a "repository" strip above the actual filed documents
  // whenever this screen is locked to one office, so the DCO/Admin can
  // see the reference material (what a document SHOULD look like) and
  // the actual filed records together in one place, instead of having
  // to jump to the separate Types tab.
  List<Map<String, dynamic>> _officeTemplates = [];

  @override
  void initState() {
    super.initState();
    fetchDocuments();
  }

  @override
  void didUpdateWidget(covariant AllDocumentsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    // This tab just became the visible one (see the isActive doc
    // comment on the widget) — refetch so anything uploaded, approved,
    // or archived while she was elsewhere in the app actually shows up.
    if (widget.isActive && !oldWidget.isActive) {
      fetchDocuments();
    }
  }

  @override
  void dispose() {
    searchController.dispose();
    super.dispose();
  }

  // Same fix as main.dart's startup gate and SyncService.isOnline(): the
  // old dart:io InternetAddress.lookup() call doesn't exist on Flutter
  // Web, so it always threw there and this screen believed it was
  // offline forever, even with a working connection. connectivity_plus
  // checks the same way on every platform, web included.
  Future<bool> _checkInternet() async {
    try {
      final results = await Connectivity()
          .checkConnectivity()
          .timeout(const Duration(seconds: 3));
      return results.isNotEmpty &&
          !results.every((r) => r == ConnectivityResult.none);
    } catch (_) {
      return false;
    }
  }

  // Collapses a list of documents down to only the latest revision of
  // each one. "Family" = a document and every revision of it, all
  // sharing the same root: either this row's own id (if it IS the
  // root / Rev 1) or its parent_document_id (if it's a later
  // revision). Whichever row in a family has the highest
  // revision_number wins.
  List<dynamic> _latestRevisionsOnly(List<dynamic> docs) {
    final byRoot = <String, dynamic>{};
    for (final doc in docs) {
      final rootId = (doc['parent_document_id'] ?? doc['id']).toString();
      final rev = doc['revision_number'] is int
          ? doc['revision_number'] as int
          : int.tryParse(doc['revision_number']?.toString() ?? '') ?? 1;
      final existing = byRoot[rootId];
      final existingRev = existing == null
          ? -1
          : (existing['revision_number'] is int
              ? existing['revision_number'] as int
              : int.tryParse(existing['revision_number']?.toString() ?? '') ?? 1);
      if (existing == null || rev > existingRev) {
        byRoot[rootId] = doc;
      }
    }
    return byRoot.values.toList();
  }

  Future<void> fetchDocuments() async {
    // Check internet first
    final online = await _checkInternet();
    if (!online) {
      setState(() {
        isOffline = true;
        isLoading = false;
        // Show cached data if available
        if (cachedDocuments.isNotEmpty) {
          groupedDocuments = Map.from(cachedDocuments);
        }
      });
      return;
    }
    setState(() => isOffline = false);
    try {
      final catResponse = await Supabase.instance.client
          .from('categories').select();
      final cats = List<Map<String, dynamic>>.from(catResponse);
      final catMap = <String, String>{};
      for (final cat in cats) {
        catMap[cat['id']] = cat['name'];
      }

      // This office's Document Types, for the repository strip up top.
      // Only fetched when actually locked to one office — the DCO's
      // Types tab is still the place to browse templates across every
      // office at once.
      if (widget.lockedCategoryId != null) {
        try {
          final tplResponse = await Supabase.instance.client
              .from('templates')
              .select()
              .eq('category_id', widget.lockedCategoryId!)
              .order('name');
          _officeTemplates = List<Map<String, dynamic>>.from(tplResponse);
        } catch (_) {
          _officeTemplates = [];
        }
      } else {
        _officeTemplates = [];
      }

      // Joins the uploader's name + role so the Document Control
      // Officer can see, right in the list, WHO from WHICH office
      // account sent each document — not just the office/category.
      // Also joins the matched document TYPE (templates(name)) — this
      // is what actually shows the rule-based classification result
      // now that the DCO reviews rather than scans (see
      // classification_rules.dart's suggestTemplateId).
      final response = await Supabase.instance.client
          .from('documents')
          .select('*, users(name, role), templates(name)')
          .order('created_at', ascending: false);

      // Only show the LATEST revision of each document in the list —
      // older revisions are still stored (and reachable via "Version
      // History" on the latest one) but shouldn't clutter the main
      // view as if they were separate, unrelated documents.
      var docs = _latestRevisionsOnly(List<dynamic>.from(response));

      // Scoped to one office when launched from the DCO's "Offices"
      // hub — everything below (year filter, grouping, search) then
      // only ever sees that office's documents.
      if (widget.lockedCategoryId != null) {
        docs = docs
            .where((d) => d['category_id'] == widget.lockedCategoryId)
            .toList();
      }

      // Further scoped to ONE PERSON's uploads when launched from
      // OfficeMembersScreen by tapping a specific Admin/Staff account
      // — the drill-down the DCO asked for (office -> person -> their
      // documents only).
      if (widget.lockedUploaderId != null) {
        docs = docs
            .where((d) => d['uploaded_by'] == widget.lockedUploaderId)
            .toList();
      }

      // Further scoped to one ROLE's uploads when launched from
      // OfficeMembersScreen by tapping "Admin" or "Staff" — pools
      // everyone with that role in this office together (all Staff
      // members' uploads in one list, not split person by person).
      // Relies on the users(name, role) join above.
      if (widget.lockedRole != null) {
        docs = docs.where((d) {
          final u = d['users'];
          final role = (u is Map) ? u['role']?.toString() : null;
          return role == widget.lockedRole;
        }).toList();
      }

      // "Incoming" view: documents routed to this office from wherever
      // they're actually filed, so this is matched on current_destination
      // instead of category_id (see lockedDestination's doc comment).
      if (widget.lockedDestination != null &&
          widget.lockedDestination!.isNotEmpty) {
        final target = widget.lockedDestination!.trim().toLowerCase();
        docs = docs.where((d) {
          final dest = (d['current_destination'] ?? '').toString().trim();
          return dest.toLowerCase() == target;
        }).toList();
      }

      final years = <String>{'All'};
      for (final doc in docs) {
        final date = doc['upload_date'] ?? doc['created_at'];
        if (date != null) {
          try {
            final year = DateTime.parse(date).year.toString();
            years.add(year);
          } catch (_) {}
        }
      }

      final grouped = <String, List<dynamic>>{};
      for (final doc in docs) {
        final catId = doc['category_id'];
        final catName = catId != null
            ? catMap[catId] ?? 'Uncategorized'
            : 'Uncategorized';
        grouped.putIfAbsent(catName, () => []).add(doc);
      }

      final expanded = <String, bool>{};
      for (final key in grouped.keys) {
        expanded[key] = true;
      }

      final sortedYears = years.toList()
        ..sort((a, b) => b == 'All'
            ? -1
            : a == 'All'
                ? 1
                : b.compareTo(a));

      setState(() {
        categoryNames = catMap;
        groupedDocuments = grouped;
        cachedDocuments = Map.from(grouped); // Save to cache
        expandedCategories = expanded;
        availableYears = sortedYears;
        isLoading = false;
      });
    } catch (e) {
      setState(() => isLoading = false);
    }
  }

  Future<void> _deleteDocument(String id) async {
    try {
      // Log before deleting: activity_logs.document_id is a foreign key to
      // documents.id, so logging after the row is gone fails silently.
      await ActivityLogger.log('Deleted document', documentId: id);
      await Supabase.instance.client
          .from('documents').delete().eq('id', id);
      fetchDocuments();
      _showSnack('Document deleted!', Colors.green);
    } catch (e) {
      _showSnack('Error: $e', Colors.red);
    }
  }

  Future<void> _archiveDocument(String id) async {
    try {
      await Supabase.instance.client
          .from('documents')
          .update({'status': 'archived'}).eq('id', id);
      await ActivityLogger.log('Archived document', documentId: id);
      fetchDocuments();
      _showSnack('Document archived!', Colors.green);
    } catch (e) {
      _showSnack('Error: $e', Colors.red);
    }
  }

  Future<void> _restoreDocument(String id) async {
    try {
      await Supabase.instance.client
          .from('documents')
          .update({'status': 'pending'}).eq('id', id);
      await ActivityLogger.log('Restored document from archive',
          documentId: id);
      fetchDocuments();
      _showSnack('Document restored!', Colors.green);
    } catch (e) {
      _showSnack('Error: $e', Colors.red);
    }
  }

  Future<void> _copyLink(String? url) async {
    if (url == null || url.isEmpty) {
      _showSnack('No link available for this document', Colors.red);
      return;
    }
    await Clipboard.setData(ClipboardData(text: url));
    _showSnack('Link copied to clipboard', Colors.green);
  }

  Future<void> _renameDocument(Map doc) async {
    final fullName = (doc['file_name'] ?? '').toString();
    final hasExt = fullName.contains('.');
    final ext = hasExt ? '.${fullName.split('.').last}' : '';
    final cleanName = _cleanFileName(fullName);
    final baseName = (hasExt && cleanName.endsWith(ext))
        ? cleanName.substring(0, cleanName.length - ext.length)
        : cleanName;
    final controller = TextEditingController(text: baseName);

    final newBaseName = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Rename Document'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(
            border: const OutlineInputBorder(),
            suffixText: ext,
            hintText: 'Document name',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF003087),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8)),
            ),
            child: const Text('Save'),
          ),
        ],
      ),
    );

    if (newBaseName == null || newBaseName.isEmpty) return;

    try {
      await Supabase.instance.client
          .from('documents')
          .update({'file_name': '$newBaseName$ext'}).eq('id', doc['id']);
      await ActivityLogger.log('Renamed document',
          documentId: doc['id']?.toString());
      fetchDocuments();
      _showSnack('Document renamed!', Colors.green);
    } catch (e) {
      _showSnack('Error: $e', Colors.red);
    }
  }

  // Quick-pick suggestions for common routing destinations. Categories
  // (offices) already set up in the system are included automatically;
  // these two are added because they don't usually exist as a document
  // "category" but are common routing targets for a records office.
  static const List<String> _routingSuggestions = [
    'Office of the Campus Director',
    'Records Management Office',
  ];

  // Super Admin (the Document Control Officer) decides which office a
  // document should be forwarded to next. This writes one row to
  // `document_routes` (the routing history / paper trail) and updates
  // `documents.current_destination` so the list view can show at a
  // glance where a document currently stands, without needing a join.
  Future<void> _routeDocument(Map doc) async {
    final destinationController =
        TextEditingController(text: doc['current_destination'] ?? '');
    final noteController = TextEditingController();
    final suggestions = <String>{
      AllDocumentsScreen.dcoDestination,
      ..._routingSuggestions,
      ...categoryNames.values,
    }.toList();

    final result = await showDialog<bool>(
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
                  color: const Color(0xFF1565C0).withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(Icons.forward_to_inbox_rounded,
                    color: Color(0xFF1565C0), size: 20),
              ),
              const SizedBox(width: 10),
              const Expanded(
                child: Text('Send to Office', style: TextStyle(fontSize: 16)),
              ),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Destination Office',
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Colors.grey.shade600)),
                const SizedBox(height: 6),
                TextField(
                  controller: destinationController,
                  autofocus: true,
                  decoration: InputDecoration(
                    hintText: 'e.g. Registrar\'s Office',
                    filled: true,
                    fillColor: Colors.grey.shade50,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(color: Colors.grey.shade300),
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 10),
                  ),
                ),
                if (suggestions.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: suggestions.map((s) {
                      return GestureDetector(
                        onTap: () => setDialogState(
                            () => destinationController.text = s),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(
                            color: const Color(0xFF1565C0).withValues(alpha: 0.08),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text(s,
                              style: const TextStyle(
                                  fontSize: 11, color: Color(0xFF1565C0))),
                        ),
                      );
                    }).toList(),
                  ),
                ],
                const SizedBox(height: 14),
                Text('Note (optional)',
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Colors.grey.shade600)),
                const SizedBox(height: 6),
                TextField(
                  controller: noteController,
                  maxLines: 2,
                  decoration: InputDecoration(
                    hintText: 'e.g. For review and signature',
                    filled: true,
                    fillColor: Colors.grey.shade50,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide(color: Colors.grey.shade300),
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 10),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel', style: TextStyle(color: Colors.grey)),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(context, true),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF1565C0),
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8)),
              ),
              child: const Text('Send'),
            ),
          ],
        ),
      ),
    );

    if (result != true) return;
    final destination = destinationController.text.trim();
    if (destination.isEmpty) {
      _showSnack('Please enter a destination office', Colors.orange);
      return;
    }
    final note = noteController.text.trim();

    try {
      final userId = Supabase.instance.client.auth.currentUser?.id;
      await Supabase.instance.client.from('document_routes').insert({
        'document_id': doc['id'],
        'destination': destination,
        if (note.isNotEmpty) 'note': note,
        'routed_by': userId,
      });
      await Supabase.instance.client.from('documents').update({
        'current_destination': destination,
        // Reset on every (re-)route, so a document sent somewhere new
        // is "pending" again even if an earlier destination had already
        // opened it — see _markOpenedIfNeeded below.
        'destination_opened_at': null,
      }).eq('id', doc['id']);
      await ActivityLogger.log('Routed document to $destination',
          documentId: doc['id']?.toString());
      await _notifyDestination(
        destination: destination,
        fileName: (doc['file_name'] ?? 'A document').toString(),
      );
      fetchDocuments();
      _showSnack('Sent to $destination', Colors.green);
    } catch (e) {
      _showSnack('Error sending document: $e', Colors.red);
    }
  }

  // Tells whoever is actually about to receive a just-routed document —
  // every Admin in the destination office, or every Super Admin when
  // the destination is the DCO herself (see _dcoDestination) — that
  // something is waiting for them. A destination that matches neither
  // (one of the two free-text suggestions like "Office of the Campus
  // Director", or a typo) simply notifies no one, same as before this
  // feature existed — Send to Office still works as a label either way.
  Future<void> _notifyDestination({
    required String destination,
    required String fileName,
  }) async {
    try {
      final supabase = Supabase.instance.client;
      final message = 'A document was sent to $destination and is '
          'pending review: "$fileName".';
      debugPrint('[DocRouting] destination="$destination"');

      if (destination.trim().toLowerCase() == AllDocumentsScreen.dcoDestination.toLowerCase()) {
        final superAdmins = List<Map<String, dynamic>>.from(await supabase
            .from('users')
            .select('id')
            .eq('role', 'super_admin'));
        debugPrint('[DocRouting] matched DCO, super_admin count=${superAdmins.length}');
        for (final u in superAdmins) {
          try {
            await supabase.from('notifications').insert({
              'user_id': u['id'],
              'type': 'document_sent',
              'message': message,
            });
            debugPrint('[DocRouting] inserted notification for super_admin ${u['id']}');
          } catch (e) {
            debugPrint('[DocRouting] INSERT FAILED for super_admin ${u['id']}: $e');
          }
        }
        return;
      }

      final cat = await supabase
          .from('categories')
          .select('id')
          .ilike('name', destination)
          .maybeSingle();
      debugPrint('[DocRouting] category match for "$destination" -> ${cat?['id']}');
      if (cat == null) {
        debugPrint('[DocRouting] no category named "$destination" — no one notified');
        return;
      }
      final admins = List<Map<String, dynamic>>.from(await supabase
          .from('users')
          .select('id')
          .eq('role', 'admin')
          .eq('category_id', cat['id']));
      debugPrint('[DocRouting] admins in that category=${admins.length}');
      for (final u in admins) {
        try {
          await supabase.from('notifications').insert({
            'user_id': u['id'],
            'type': 'document_sent',
            'message': message,
          });
          debugPrint('[DocRouting] inserted notification for admin ${u['id']}');
        } catch (e) {
          debugPrint('[DocRouting] INSERT FAILED for admin ${u['id']}: $e');
        }
      }
    } catch (e) {
      // A failed notification should never stop the document from
      // having been sent — Send to Office already succeeded above.
      debugPrint('[DocRouting] _notifyDestination top-level error: $e');
    }
  }

  // Marks a routed document as opened the first time its actual
  // recipient views it from their Receive list, and tells whoever sent
  // it ("routed_by" on the latest document_routes row) that it's no
  // longer just sitting unopened. Only meaningful from a Receive view
  // (widget.lockedDestination != null) — browsing a document from
  // anywhere else (the sender re-opening their own sent file, the DCO's
  // general office view) shouldn't fire a "recipient opened it" event.
  Future<void> _markOpenedIfNeeded(Map doc) async {
    if (widget.lockedDestination == null) {
      debugPrint('[DocOpened] skipped — not a Receive view '
          '(lockedDestination is null)');
      return;
    }
    final dest = (doc['current_destination'] ?? '').toString().trim();
    debugPrint('[DocOpened] doc=${doc['id']} dest="$dest" '
        'already_opened_at=${doc['destination_opened_at']}');
    if (dest.isEmpty || doc['destination_opened_at'] != null) {
      debugPrint('[DocOpened] skipped — empty destination or already marked opened');
      return;
    }

    try {
      final supabase = Supabase.instance.client;
      final now = DateTime.now().toIso8601String();
      await supabase
          .from('documents')
          .update({'destination_opened_at': now}).eq('id', doc['id']);
      doc['destination_opened_at'] = now; // avoid firing twice this session
      debugPrint('[DocOpened] marked documents.destination_opened_at');

      final lastRoute = await supabase
          .from('document_routes')
          .select('routed_by')
          .eq('document_id', doc['id'])
          .order('created_at', ascending: false)
          .limit(1)
          .maybeSingle();
      debugPrint('[DocOpened] last document_routes row=$lastRoute');
      final routedBy = lastRoute?['routed_by']?.toString();
      if (routedBy == null) {
        debugPrint('[DocOpened] no routed_by found — no one to notify');
        return;
      }
      try {
        await supabase.from('notifications').insert({
          'user_id': routedBy,
          'document_id': doc['id'],
          'type': 'document_opened',
          'message':
              '"${doc['file_name'] ?? 'Your document'}" sent to $dest has '
              'now been opened.',
        });
        debugPrint('[DocOpened] inserted document_opened notification for $routedBy');
      } catch (e) {
        debugPrint('[DocOpened] INSERT FAILED for $routedBy: $e');
      }
    } catch (e) {
      // Never block opening the actual file over a read-receipt failing.
      debugPrint('[DocOpened] top-level error: $e');
    }
  }

  // Shows the full forwarding trail for one document — who sent it where,
  // and when — so a Document Control Officer can trace a document's
  // movement across offices, the same way a paper routing slip would.
  void _showRoutingHistory(Map doc) {
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (context) => DraggableScrollableSheet(
        initialChildSize: 0.6,
        minChildSize: 0.3,
        maxChildSize: 0.9,
        expand: false,
        builder: (context, scrollController) => Container(
          decoration: const BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.only(
              topLeft: Radius.circular(24),
              topRight: Radius.circular(24),
            ),
          ),
          child: Column(
            children: [
              Container(
                margin: const EdgeInsets.only(top: 12),
                width: 40, height: 4,
                decoration: BoxDecoration(
                  color: Colors.grey.shade300,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
                child: Row(
                  children: [
                    const Icon(Icons.route_rounded,
                        color: Color(0xFF1565C0), size: 20),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text('Routing History',
                          style: TextStyle(
                              fontWeight: FontWeight.bold, fontSize: 15)),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: FutureBuilder<List<dynamic>>(
                  future: Supabase.instance.client
                      .from('document_routes')
                      .select('*, users(name)')
                      .eq('document_id', doc['id'])
                      .order('created_at', ascending: false),
                  builder: (context, snapshot) {
                    if (snapshot.connectionState == ConnectionState.waiting) {
                      return const Center(
                          child: CircularProgressIndicator());
                    }
                    if (snapshot.hasError) {
                      return Center(
                        child: Text('Could not load routing history',
                            style: TextStyle(color: Colors.grey.shade500)),
                      );
                    }
                    final routes = snapshot.data ?? [];
                    if (routes.isEmpty) {
                      return Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.route_outlined,
                                  size: 40, color: Colors.grey.shade300),
                              const SizedBox(height: 10),
                              Text('This document hasn\'t been sent anywhere yet',
                                  textAlign: TextAlign.center,
                                  style:
                                      TextStyle(color: Colors.grey.shade500)),
                            ],
                          ),
                        ),
                      );
                    }
                    return ListView.builder(
                      controller: scrollController,
                      padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
                      itemCount: routes.length,
                      itemBuilder: (context, index) {
                        final r = routes[index];
                        final routedByName =
                            (r['users'] is Map ? r['users']['name'] : null) ??
                                'Someone';
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 14),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Container(
                                margin: const EdgeInsets.only(top: 2),
                                padding: const EdgeInsets.all(6),
                                decoration: BoxDecoration(
                                  color:
                                      const Color(0xFF1565C0).withValues(alpha: 0.1),
                                  shape: BoxShape.circle,
                                ),
                                child: const Icon(Icons.send_rounded,
                                    size: 12, color: Color(0xFF1565C0)),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Sent to ${r['destination'] ?? 'Unknown'}',
                                      style: const TextStyle(
                                          fontWeight: FontWeight.w700,
                                          fontSize: 13,
                                          color: Color(0xFF003087)),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      'by $routedByName · ${_formatDate(r['created_at']?.toString())}',
                                      style: TextStyle(
                                          fontSize: 11,
                                          color: Colors.grey.shade500),
                                    ),
                                    if ((r['note'] ?? '')
                                        .toString()
                                        .isNotEmpty) ...[
                                      const SizedBox(height: 4),
                                      Text('"${r['note']}"',
                                          style: TextStyle(
                                              fontSize: 11.5,
                                              fontStyle: FontStyle.italic,
                                              color: Colors.grey.shade600)),
                                    ],
                                  ],
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // Starts an "Upload New Revision" scan for the given document. Looks
  // up the whole revision family (the root document plus every later
  // revision of it) to find the root's office/control number and the
  // highest revision_number in use, then opens the scanner pre-wired
  // to reuse that office and code and stamp the result as the next
  // revision — see scanner_screen.dart's revision* constructor params.
  Future<void> _startNewRevision(Map doc) async {
    final rootId = (doc['parent_document_id'] ?? doc['id']).toString();
    try {
      final family = await Supabase.instance.client
          .from('documents')
          .select()
          .or('id.eq.$rootId,parent_document_id.eq.$rootId');
      final rows = List<Map<String, dynamic>>.from(family);
      Map<String, dynamic>? root;
      int maxRev = 1;
      for (final row in rows) {
        final rev = row['revision_number'] is int
            ? row['revision_number'] as int
            : int.tryParse(row['revision_number']?.toString() ?? '') ?? 1;
        if (rev > maxRev) maxRev = rev;
        if (row['id'].toString() == rootId) root = row;
      }
      root ??= Map<String, dynamic>.from(doc);
      final rootFileName =
          (root['file_name'] ?? doc['file_name'] ?? 'Document').toString();
      final rootDocumentCode = root['document_code']?.toString();
      final rootCategoryId = root['category_id']?.toString();
      final nextRevisionNumber = maxRev + 1;
      final ofName = _cleanFileName(rootFileName);
      if (!mounted) return;
      final method = await _pickRevisionMethod();
      if (method == null || !mounted) return;
      if (method == 'scan') {
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => ScannerScreen(
              revisionRootId: rootId,
              revisionDocumentCode: rootDocumentCode,
              revisionCategoryId: rootCategoryId,
              revisionNumber: nextRevisionNumber,
              revisionOfName: ofName,
            ),
          ),
        );
      } else {
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => UploadScreen(
              revisionRootId: rootId,
              revisionDocumentCode: rootDocumentCode,
              revisionCategoryId: rootCategoryId,
              revisionNumber: nextRevisionNumber,
              revisionOfName: ofName,
            ),
          ),
        );
      }
      fetchDocuments();
    } catch (e) {
      if (mounted) _showSnack('Could not start new revision', Colors.red);
    }
  }

  // Manual fallback for when automatic type-matching misses a document
  // (no template's keywords matched at upload time) — lets the DCO
  // assign or change the type herself, same idea as how office
  // classification can always be overridden. Only lists templates that
  // belong to THIS document's own office — its office never changes
  // here, only which type within that office it's tagged as. If the
  // picked template has its own retention override, the document's
  // retention_date is recomputed from it (this is a correction to a
  // missed classification, not a later policy change, so — unlike a
  // category's retention_years edit — it's meant to take effect now).
  Future<void> _showSetTypeDialog(Map doc) async {
    final categoryId = doc['category_id']?.toString();
    if (categoryId == null) {
      _showSnack('This document has no office to match templates against',
          Colors.orange);
      return;
    }
    List<Map<String, dynamic>> templates = [];
    try {
      final rows = await Supabase.instance.client
          .from('templates')
          .select()
          .eq('category_id', categoryId);
      templates = List<Map<String, dynamic>>.from(rows);
    } catch (e) {
      if (mounted) _showSnack('Could not load document types', Colors.red);
      return;
    }
    if (!mounted) return;
    if (templates.isEmpty) {
      _showSnack(
          'This office has no document types defined yet — add one in the DCO\'s Types tab first',
          Colors.orange);
      return;
    }

    String? selectedTemplateId = doc['template_id']?.toString();

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Set Document Type'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                RadioListTile<String?>(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('No type (untyped)'),
                  value: null,
                  groupValue: selectedTemplateId,
                  onChanged: (val) =>
                      setDialogState(() => selectedTemplateId = val),
                ),
                ...templates.map((t) => RadioListTile<String?>(
                      contentPadding: EdgeInsets.zero,
                      title: Text(t['name'] ?? 'Unnamed'),
                      subtitle: (t['retention_years'] != null)
                          ? Text('${t['retention_years']} yr retention')
                          : null,
                      value: t['id'] as String,
                      groupValue: selectedTemplateId,
                      onChanged: (val) =>
                          setDialogState(() => selectedTemplateId = val),
                    )),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel')),
            ElevatedButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Save')),
          ],
        ),
      ),
    );
    if (confirmed != true) return;

    try {
      final update = <String, dynamic>{'template_id': selectedTemplateId};
      if (selectedTemplateId != null) {
        final matched = templates.firstWhere(
            (t) => t['id'] == selectedTemplateId,
            orElse: () => const {});
        final retentionYears = matched['retention_years'];
        if (retentionYears != null) {
          final years = retentionYears is int
              ? retentionYears
              : int.tryParse(retentionYears.toString()) ?? 5;
          update['retention_date'] = DateTime.now()
              .add(Duration(days: 365 * years))
              .toIso8601String();
        }
      }
      await Supabase.instance.client
          .from('documents')
          .update(update)
          .eq('id', doc['id']);
      if (!mounted) return;
      _showSnack('Document type updated', Colors.green);
      fetchDocuments();
    } catch (e) {
      if (mounted) _showSnack('Could not update document type', Colors.red);
    }
  }

  // Lets the officer pick how the replacement page/file will arrive —
  // straight from the camera scanner, or an existing file already on
  // the device — before opening the matching screen pre-wired to this
  // document's revision info. Returns 'scan', 'file', or null if
  // dismissed.
  Future<String?> _pickRevisionMethod() {
    return showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (context) => Container(
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.only(
            topLeft: Radius.circular(24),
            topRight: Radius.circular(24),
          ),
        ),
        child: SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                margin: const EdgeInsets.only(top: 12),
                width: 40, height: 4,
                decoration: BoxDecoration(
                  color: Colors.grey.shade300,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 16, 20, 4),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text('New Revision — how will you add it?',
                      style: TextStyle(
                          fontWeight: FontWeight.bold, fontSize: 15)),
                ),
              ),
              _sheetAction(Icons.document_scanner_rounded,
                  'Scan with Camera', const Color(0xFF00695C), () {
                Navigator.pop(context, 'scan');
              }),
              _sheetAction(Icons.upload_file_rounded, 'Upload a File',
                  const Color(0xFF00695C), () {
                Navigator.pop(context, 'file');
              }),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  // Shows every revision of a document (Rev 1, Rev 2, ...) in one
  // list, newest first, each tappable to open that specific file —
  // mirrors _showRoutingHistory's bottom-sheet pattern above.
  void _showVersionHistory(Map doc) {
    final rootId = (doc['parent_document_id'] ?? doc['id']).toString();
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (context) => DraggableScrollableSheet(
        initialChildSize: 0.6,
        minChildSize: 0.3,
        maxChildSize: 0.9,
        expand: false,
        builder: (context, scrollController) => Container(
          decoration: const BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.only(
              topLeft: Radius.circular(24),
              topRight: Radius.circular(24),
            ),
          ),
          child: Column(
            children: [
              Container(
                margin: const EdgeInsets.only(top: 12),
                width: 40, height: 4,
                decoration: BoxDecoration(
                  color: Colors.grey.shade300,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
                child: Row(
                  children: [
                    const Icon(Icons.history_rounded,
                        color: Color(0xFF00695C), size: 20),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text('Version History',
                          style: TextStyle(
                              fontWeight: FontWeight.bold, fontSize: 15)),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: FutureBuilder<List<dynamic>>(
                  future: Supabase.instance.client
                      .from('documents')
                      .select('*, users(name)')
                      .or('id.eq.$rootId,parent_document_id.eq.$rootId')
                      .order('revision_number', ascending: false),
                  builder: (context, snapshot) {
                    if (snapshot.connectionState == ConnectionState.waiting) {
                      return const Center(
                          child: CircularProgressIndicator());
                    }
                    if (snapshot.hasError) {
                      return Center(
                        child: Text('Could not load version history',
                            style: TextStyle(color: Colors.grey.shade500)),
                      );
                    }
                    final revisions = snapshot.data ?? [];
                    if (revisions.isEmpty) {
                      return Center(
                        child: Text('No versions found',
                            style: TextStyle(color: Colors.grey.shade500)),
                      );
                    }
                    return ListView.builder(
                      controller: scrollController,
                      padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
                      itemCount: revisions.length,
                      itemBuilder: (context, index) {
                        final v = revisions[index];
                        final revNum = v['revision_number'] is int
                            ? v['revision_number'] as int
                            : int.tryParse(
                                    v['revision_number']?.toString() ?? '') ??
                                1;
                        final uploaderName =
                            (v['users'] is Map ? v['users']['name'] : null) ??
                                'Someone';
                        final isLatest = index == 0;
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 14),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(10),
                            onTap: () {
                              final url = v['file_url']?.toString() ?? '';
                              if (url.isNotEmpty) openFile(url);
                            },
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Container(
                                  margin: const EdgeInsets.only(top: 2),
                                  padding: const EdgeInsets.all(6),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFF00695C)
                                        .withValues(alpha: 0.1),
                                    shape: BoxShape.circle,
                                  ),
                                  child: const Icon(Icons.description_rounded,
                                      size: 12, color: Color(0xFF00695C)),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Text(
                                            'Rev $revNum',
                                            style: const TextStyle(
                                                fontWeight: FontWeight.w700,
                                                fontSize: 13,
                                                color: Color(0xFF00695C)),
                                          ),
                                          if (isLatest) ...[
                                            const SizedBox(width: 6),
                                            Container(
                                              padding: const EdgeInsets
                                                  .symmetric(
                                                  horizontal: 6, vertical: 1),
                                              decoration: BoxDecoration(
                                                color: const Color(0xFF00695C)
                                                    .withValues(alpha: 0.12),
                                                borderRadius:
                                                    BorderRadius.circular(6),
                                              ),
                                              child: const Text('Latest',
                                                  style: TextStyle(
                                                      fontSize: 9,
                                                      fontWeight:
                                                          FontWeight.w700,
                                                      color:
                                                          Color(0xFF00695C))),
                                            ),
                                          ],
                                        ],
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        'by $uploaderName · ${_formatDate(v['created_at']?.toString())}',
                                        style: TextStyle(
                                            fontSize: 11,
                                            color: Colors.grey.shade500),
                                      ),
                                    ],
                                  ),
                                ),
                                Icon(Icons.chevron_right_rounded,
                                    size: 18, color: Colors.grey.shade400),
                              ],
                            ),
                          ),
                        );
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showSnack(String msg, Color color) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: color,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10)),
    ));
  }

  Future<void> openFile(String url) async {
    final uri = Uri.parse(url);
    try {
      // Try to open directly in a matching app first (e.g. Photos for
      // images, Word for .docx).
      final opened = await launchUrl(
        uri,
        mode: LaunchMode.externalNonBrowserApplication,
      );
      if (!opened) throw Exception('no app handled it');
    } catch (_) {
      try {
        // Fall back to the browser, which can always render/download it.
        final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
        if (!opened && mounted) _showSnack('Could not open file', Colors.red);
      } catch (e) {
        if (mounted) _showSnack('Could not open file', Colors.red);
      }
    }
  }

  // Who sent this document, from which kind of account — this is what
  // lets the Document Control Officer identify a document's source at
  // a glance in the list, not just its office/category. Relies on the
  // 'users(name, role)' join added to the documents query above; falls
  // back to empty (hidden) if that data isn't available for any
  // reason, e.g. an older cached/offline copy.
  String _uploaderLabel(Map doc) {
    final userRow = doc['users'];
    if (userRow is! Map) return '';
    final name = (userRow['name'] ?? '').toString();
    if (name.isEmpty) return '';
    final role = _uploaderRoleLabel(userRow['role']?.toString());
    return role.isEmpty ? 'Uploaded by $name' : 'Uploaded by $name · $role';
  }

  // The document TYPE detected by rule-based classification against
  // the DCO's templates (e.g. "Enrollment Form") — relies on the
  // 'templates(name)' join added to the documents query above. Empty
  // when nothing matched, which just means this document is filed to
  // the right office but hasn't been typed yet.
  String _typeLabel(Map doc) {
    final tplRow = doc['templates'];
    if (tplRow is! Map) return '';
    final name = (tplRow['name'] ?? '').toString();
    return name;
  }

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

  RetentionStatus _getRetentionStatus(String? retentionDate) {
    if (retentionDate == null) return RetentionStatus.safe;
    try {
      final date = DateTime.parse(retentionDate);
      final now = DateTime.now();
      final diff = date.difference(now).inDays;
      if (diff < 0) return RetentionStatus.overdue;
      if (diff <= 30) return RetentionStatus.expiringSoon;
      return RetentionStatus.safe;
    } catch (_) {
      return RetentionStatus.safe;
    }
  }

  String _retentionLabel(String? retentionDate) {
    if (retentionDate == null) {
      return '🗓 Shelf life: per office policy (date pending)';
    }
    try {
      final date = DateTime.parse(retentionDate);
      final now = DateTime.now();
      final diff = date.difference(now).inDays;
      if (diff < 0) {
        return '⚠️ Overdue by ${diff.abs()} days — archive required';
      } else if (diff <= 30) {
        return '⚠️ Expires in $diff days — action needed';
      } else {
        final years = (diff / 365).floor();
        final months = ((diff % 365) / 30).floor();
        final days = diff % 30;
        if (years > 0) {
          return '🗓 ${years}y ${months}m ${days}d remaining';
        }
        return '🗓 ${months}m ${days}d remaining';
      }
    } catch (_) {
      return '🗓 Shelf life: per office policy (R.A. 9470)';
    }
  }

  String _archivedLabel(String? uploadDate, String? retentionDate) {
    final now = DateTime.now();
    String archivedAgo = '';
    String remainingLife = '';

    if (uploadDate != null) {
      try {
        final upload = DateTime.parse(uploadDate);
        final diff = now.difference(upload);
        final years = (diff.inDays / 365).floor();
        final months = ((diff.inDays % 365) / 30).floor();
        final days = diff.inDays % 30;
        final hours = diff.inHours % 24;
        if (years > 0) {
          archivedAgo = '${years}yr ${months}mo ${days}d ago';
        } else if (months > 0) {
          archivedAgo = '${months}mo ${days}d ${hours}h ago';
        } else if (days > 0) {
          archivedAgo = '${days}d ${hours}h ago';
        } else {
          archivedAgo = '${hours}h ago';
        }
      } catch (_) {}
    }

    if (retentionDate != null) {
      try {
        final expiry = DateTime.parse(retentionDate);
        final diff = expiry.difference(now);
        if (diff.isNegative) {
          final abs = diff.abs();
          final years = (abs.inDays / 365).floor();
          final months = ((abs.inDays % 365) / 30).floor();
          final days = abs.inDays % 30;
          remainingLife =
              'Overdue ${years > 0 ? '${years}yr ' : ''}${months}mo ${days}d';
        } else {
          final years = (diff.inDays / 365).floor();
          final months = ((diff.inDays % 365) / 30).floor();
          final days = diff.inDays % 30;
          final hours = diff.inHours % 24;
          if (years > 0) {
            remainingLife = '${years}yr ${months}mo ${days}d ${hours}h left';
          } else if (months > 0) {
            remainingLife = '${months}mo ${days}d ${hours}h left';
          } else {
            remainingLife = '${days}d ${hours}h left';
          }
        }
      } catch (_) {}
    }

    return '📁 $archivedAgo · ⏳ $remainingLife';
  }

  Color _retentionColor(RetentionStatus status) {
    switch (status) {
      case RetentionStatus.overdue:
        return const Color(0xFFC62828);
      case RetentionStatus.expiringSoon:
        return const Color(0xFFE65100);
      case RetentionStatus.safe:
        return const Color(0xFF1B7A3E);
    }
  }

  IconData _retentionIcon(RetentionStatus status) {
    switch (status) {
      case RetentionStatus.overdue:
        return Icons.warning_rounded;
      case RetentionStatus.expiringSoon:
        return Icons.access_time_rounded;
      case RetentionStatus.safe:
        return Icons.verified_rounded;
    }
  }

  String _cleanFileName(String fileName) {
    if (fileName.startsWith('SCAN_') || fileName.startsWith('DOC_')) {
      final parts = fileName.split('_');
      if (parts.length > 1) {
        final timestamp = parts[1].split('.').first;
        if (timestamp.length > 8) {
          try {
            final ts = int.parse(timestamp);
            final date = DateTime.fromMillisecondsSinceEpoch(ts);
            final ext = fileName.split('.').last;
            return 'Scan ${date.day}/${date.month}/${date.year}.$ext';
          } catch (_) {}
        }
      }
    }
    final regex = RegExp(r'^\d{10,}_(.+)$');
    final match = regex.firstMatch(fileName);
    if (match != null) return match.group(1) ?? fileName;
    return fileName;
  }

  String _formatDate(String? dateStr) {
    if (dateStr == null) return '';
    try {
      final date = DateTime.parse(dateStr);
      final months = [
        'Jan','Feb','Mar','Apr','May','Jun',
        'Jul','Aug','Sep','Oct','Nov','Dec'
      ];
      return '${months[date.month - 1]} ${date.day}, ${date.year}';
    } catch (_) {
      return dateStr.substring(0, 10);
    }
  }

  List<dynamic> _filterDocs(List<dynamic> docs) {
    return docs.where((doc) {
      final name = (doc['file_name'] ?? '').toLowerCase();
      final cleanName =
          _cleanFileName(doc['file_name'] ?? '').toLowerCase();
      final code = (doc['document_code'] ?? '').toString().toLowerCase();
      final matchesSearch = searchQuery.isEmpty ||
          name.contains(searchQuery.toLowerCase()) ||
          cleanName.contains(searchQuery.toLowerCase()) ||
          code.contains(searchQuery.toLowerCase());

      bool matchesStatus = true;
      if (selectedStatus == 'Archived') {
        matchesStatus = doc['status'] == 'archived';
      } else {
        matchesStatus = doc['status'] != 'archived';
      }

      bool matchesYear = true;
      if (selectedYear != 'All') {
        final date = doc['upload_date'] ?? doc['created_at'];
        if (date != null) {
          try {
            final year = DateTime.parse(date).year.toString();
            matchesYear = year == selectedYear;
          } catch (_) {
            matchesYear = false;
          }
        } else {
          matchesYear = false;
        }
      }

      return matchesSearch && matchesStatus && matchesYear;
    }).toList();
  }

  int get _totalFiltered {
    int count = 0;
    for (final docs in groupedDocuments.values) {
      count += _filterDocs(docs).length;
    }
    return count;
  }

  void _showOptionsSheet(Map doc, String catName, Color catColor) {
    final fileName = doc['file_name'] ?? 'Document';
    final retentionStatus = _getRetentionStatus(doc['retention_date']);
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (context) => Container(
        decoration: const BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.only(
            topLeft: Radius.circular(24),
            topRight: Radius.circular(24),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              margin: const EdgeInsets.only(top: 12),
              width: 40, height: 4,
              decoration: BoxDecoration(
                color: Colors.grey.shade300,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: 16),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: catColor.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(_getFileIcon(fileName),
                        color: catColor, size: 24),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _cleanFileName(fileName),
                          style: const TextStyle(
                              fontWeight: FontWeight.bold, fontSize: 14),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        if ((doc['document_code'] ?? '').toString().isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 2, bottom: 2),
                            child: Text(
                              doc['document_code'],
                              style: const TextStyle(
                                fontSize: 11,
                                color: Color(0xFF003087),
                                fontWeight: FontWeight.bold,
                                fontFamily: 'monospace',
                              ),
                            ),
                          ),
                        if (_uploaderLabel(doc).isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 2),
                            child: Text(
                              _uploaderLabel(doc),
                              style: TextStyle(
                                  fontSize: 11, color: Colors.grey.shade600),
                            ),
                          ),
                        if (_typeLabel(doc).isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 2),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.label_outline_rounded,
                                    size: 11, color: Colors.grey.shade500),
                                const SizedBox(width: 3),
                                Text(
                                  _typeLabel(doc),
                                  style: TextStyle(
                                      fontSize: 11,
                                      color: Colors.grey.shade600,
                                      fontStyle: FontStyle.italic),
                                ),
                              ],
                            ),
                          ),
                        Row(
                          children: [
                            Icon(_retentionIcon(retentionStatus),
                                size: 12,
                                color: _retentionColor(retentionStatus)),
                            const SizedBox(width: 4),
                            Expanded(
                              child: Text(
                                _retentionLabel(doc['retention_date']),
                                style: TextStyle(
                                  fontSize: 11,
                                  color: _retentionColor(retentionStatus),
                                  fontWeight: FontWeight.w500,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const Divider(height: 20),
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 20),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFF003087).withValues(alpha: 0.05),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                    color: const Color(0xFF003087).withValues(alpha: 0.15)),
              ),
              child: const Row(
                children: [
                  Icon(Icons.policy_rounded,
                      color: Color(0xFF003087), size: 14),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Per R.A. 9470 — Documents are retained per their office\'s retention period before archiving or disposal.',
                      style: TextStyle(
                          fontSize: 10,
                          color: Color(0xFF003087),
                          height: 1.4),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            _sheetAction(Icons.info_outline_rounded, 'View Details',
                const Color(0xFF003087), () {
              Navigator.pop(context);
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => DocumentDetailsScreen(
                    doc: doc,
                    categoryName: catName,
                    categoryColor: catColor,
                  ),
                ),
              ).then((r) {
                if (r == true) fetchDocuments();
              });
            }),
            _sheetAction(Icons.label_outline_rounded,
                _typeLabel(doc).isEmpty ? 'Set Document Type' : 'Change Document Type',
                const Color(0xFF6A1B9A), () {
              Navigator.pop(context);
              _showSetTypeDialog(doc);
            }),
            _sheetAction(Icons.forward_to_inbox_rounded, 'Send to Office',
                const Color(0xFF1565C0), () {
              Navigator.pop(context);
              _routeDocument(doc);
            }),
            _sheetAction(Icons.route_rounded, 'Routing History',
                const Color(0xFF1565C0), () {
              Navigator.pop(context);
              _showRoutingHistory(doc);
            }),
            _sheetAction(Icons.upload_file_rounded, 'Upload New Revision',
                const Color(0xFF00695C), () {
              Navigator.pop(context);
              _startNewRevision(doc);
            }),
            _sheetAction(Icons.history_rounded, 'Version History',
                const Color(0xFF00695C), () {
              Navigator.pop(context);
              _showVersionHistory(doc);
            }),
            _sheetAction(Icons.drive_file_rename_outline_rounded,
                'Rename Document', const Color(0xFF003087), () {
              Navigator.pop(context);
              _renameDocument(doc);
            }),
            _sheetAction(Icons.link_rounded, 'Copy Link',
                const Color(0xFF00838F), () {
              Navigator.pop(context);
              _copyLink(doc['file_url']);
            }),
            if (doc['status'] != 'archived')
              _sheetAction(Icons.archive_rounded, 'Archive Document',
                  Colors.grey, () {
                Navigator.pop(context);
                _archiveDocument(doc['id']);
              })
            else
              _sheetAction(Icons.unarchive_rounded, 'Restore from Archive',
                  const Color(0xFF1B7A3E), () {
                Navigator.pop(context);
                _restoreDocument(doc['id']);
              }),
            _sheetAction(Icons.qr_code_rounded, 'Generate QR Code',
                const Color(0xFF6A1B9A), () {
              Navigator.pop(context);
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => QRScreen(
                    documentId: doc['id'],
                    documentName: fileName,
                    fileUrl: doc['file_url'] ?? '',
                  ),
                ),
              );
            }),
            _sheetAction(Icons.delete_rounded, 'Delete', Colors.red, () {
              Navigator.pop(context);
              _showDeleteConfirm(doc['id'], fileName);
            }),
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }

  void _showDeleteConfirm(String id, String fileName) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.warning_rounded, color: Colors.red, size: 20),
            SizedBox(width: 8),
            Text('Delete Document'),
          ],
        ),
        content: Text(
            'Are you sure you want to delete\n"${_cleanFileName(fileName)}"?\nThis cannot be undone.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(context);
              _deleteDocument(id);
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8)),
            ),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
  }

  Widget _sheetAction(IconData icon, String label,
      Color color, VoidCallback onTap) {
    return ListTile(
      leading: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(icon, color: color, size: 20),
      ),
      title: Text(label,
          style: TextStyle(
              color: color, fontWeight: FontWeight.w600, fontSize: 14)),
      onTap: onTap,
    );
  }

  IconData _getFileIcon(String? fileName) {
    if (fileName == null) return Icons.insert_drive_file_rounded;
    final ext = fileName.split('.').last.toLowerCase();
    switch (ext) {
      case 'pdf': return Icons.picture_as_pdf_rounded;
      case 'doc': case 'docx': return Icons.description_rounded;
      case 'xls': case 'xlsx': case 'csv': return Icons.table_chart_rounded;
      case 'jpg': case 'jpeg': case 'png': return Icons.image_rounded;
      case 'txt': return Icons.text_snippet_rounded;
      default: return Icons.insert_drive_file_rounded;
    }
  }

  Color _getFileColor(String? fileName) {
    if (fileName == null) return Colors.grey;
    final ext = fileName.split('.').last.toLowerCase();
    switch (ext) {
      case 'pdf': return const Color(0xFFE53935);
      case 'doc': case 'docx': return const Color(0xFF1565C0);
      case 'xls': case 'xlsx': case 'csv': return const Color(0xFF0F9D58);
      case 'jpg': case 'jpeg': case 'png': return const Color(0xFF1B7A3E);
      case 'txt': return const Color(0xFFE65100);
      default: return Colors.grey;
    }
  }

  // Matches the real BISU Balilihan Campus office structure (4 VP
  // divisions + the 3 colleges under Academic Affairs). Any category
  // name not listed here (a custom one the Document Control Officer
  // adds later) still works fine — it just falls back to a plain
  // grey/folder look instead of a themed color and icon.
  Color _getCategoryColor(String categoryName) {
    switch (categoryName) {
      case 'Administration and Finance': return const Color(0xFF003087);
      case 'Academic Affairs': return const Color(0xFFE65100);
      case 'Research, Innovation and Extension': return const Color(0xFF6A1B9A);
      case 'Student Affairs and Services': return const Color(0xFF00838F);
      case 'CCIS': return const Color(0xFF1565C0);
      case 'CTAS': return const Color(0xFF1B7A3E);
      case 'CCJ': return const Color(0xFF8B0000);
      default: return Colors.grey;
    }
  }

  IconData _getCategoryIcon(String categoryName) {
    switch (categoryName) {
      case 'Administration and Finance': return Icons.admin_panel_settings_rounded;
      case 'Academic Affairs': return Icons.school_rounded;
      case 'Research, Innovation and Extension': return Icons.science_rounded;
      case 'Student Affairs and Services': return Icons.groups_rounded;
      case 'CCIS': return Icons.computer_rounded;
      case 'CTAS': return Icons.engineering_rounded;
      case 'CCJ': return Icons.gavel_rounded;
      default: return Icons.folder_rounded;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF5F6FA),
      body: Column(
        children: [
          // HEADER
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
                        height: 3, color: const Color(0xFFFFD700))),
                SafeArea(
                  child: Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(4, 0, 16, 0),
                        child: Row(
                          children: [
                            // Always shown: pops when pushed as its own
                            // route (how this screen is used today),
                            // otherwise falls back to onBack if a future
                            // caller ever embeds this directly as a
                            // bottom-nav tab.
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
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text('BISU Balilihan Campus',
                                      style: TextStyle(
                                          fontSize: 10,
                                          color: Color(0xFFFFD700),
                                          fontWeight: FontWeight.w700)),
                                  Text(
                                      widget.lockedUploaderName ??
                                          widget.lockedRoleLabel ??
                                          widget.lockedCategoryName ??
                                          'All Documents',
                                      style: const TextStyle(
                                          fontSize: 15,
                                          color: Colors.white,
                                          fontWeight: FontWeight.bold),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis),
                                  if ((widget.lockedUploaderName != null ||
                                          widget.lockedRoleLabel != null) &&
                                      widget.lockedCategoryName != null)
                                    Text(widget.lockedCategoryName!,
                                        style: TextStyle(
                                            fontSize: 10,
                                            color: Colors.white
                                                .withValues(alpha: 0.7)),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis),
                                ],
                              ),
                            ),
                            const Spacer(),
                            IconButton(
                              icon: const Icon(Icons.refresh_rounded,
                                  color: Colors.white70),
                              onPressed: () {
                                setState(() => isLoading = true);
                                fetchDocuments();
                              },
                            ),
                          ],
                        ),
                      ),

                      // Search
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                        child: Container(
                          height: 42,
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(21),
                            border: Border.all(
                                color: Colors.white.withValues(alpha: 0.3)),
                          ),
                          child: TextField(
                            controller: searchController,
                            style: const TextStyle(
                                color: Colors.white, fontSize: 13),
                            decoration: InputDecoration(
                              hintText: 'Search documents...',
                              hintStyle: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.6),
                                  fontSize: 13),
                              prefixIcon: const Icon(Icons.search_rounded,
                                  color: Colors.white70, size: 20),
                              suffixIcon: searchQuery.isNotEmpty
                                  ? IconButton(
                                      icon: const Icon(Icons.clear,
                                          color: Colors.white70, size: 18),
                                      onPressed: () {
                                        searchController.clear();
                                        setState(() => searchQuery = '');
                                      })
                                  : null,
                              border: InputBorder.none,
                              contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 16, vertical: 12),
                            ),
                            onChanged: (v) =>
                                setState(() => searchQuery = v),
                          ),
                        ),
                      ),

                      // Status filter
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                        child: Row(
                          children: ['All', 'Archived'].map((status) {
                            final isSelected = selectedStatus == status;
                            return GestureDetector(
                              onTap: () => setState(
                                  () => selectedStatus = status),
                              child: Container(
                                margin: const EdgeInsets.only(right: 8),
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 14, vertical: 5),
                                decoration: BoxDecoration(
                                  color: isSelected
                                      ? const Color(0xFFFFD700)
                                      : Colors.white.withValues(alpha: 0.15),
                                  borderRadius: BorderRadius.circular(20),
                                  border: Border.all(
                                    color: isSelected
                                        ? const Color(0xFFFFD700)
                                        : Colors.white.withValues(alpha: 0.3),
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      status == 'Archived'
                                          ? Icons.archive_rounded
                                          : Icons.folder_rounded,
                                      size: 12,
                                      color: isSelected
                                          ? const Color(0xFF003087)
                                          : Colors.white,
                                    ),
                                    const SizedBox(width: 4),
                                    Text(status,
                                        style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                            color: isSelected
                                                ? const Color(0xFF003087)
                                                : Colors.white)),
                                  ],
                                ),
                              ),
                            );
                          }).toList(),
                        ),
                      ),

                      // Year filter
                      SizedBox(
                        height: 36,
                        child: ListView.builder(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.only(
                              left: 16, right: 16, bottom: 4),
                          itemCount: availableYears.length,
                          itemBuilder: (context, index) {
                            final year = availableYears[index];
                            final isSelected = selectedYear == year;
                            return GestureDetector(
                              onTap: () =>
                                  setState(() => selectedYear = year),
                              child: Container(
                                margin: const EdgeInsets.only(right: 8),
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 14, vertical: 4),
                                decoration: BoxDecoration(
                                  color: isSelected
                                      ? Colors.white.withValues(alpha: 0.25)
                                      : Colors.white.withValues(alpha: 0.08),
                                  borderRadius: BorderRadius.circular(20),
                                  border: Border.all(
                                    color: isSelected
                                        ? Colors.white
                                        : Colors.white.withValues(alpha: 0.2),
                                  ),
                                ),
                                child: Text(year,
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      color: isSelected
                                          ? Colors.white
                                          : Colors.white60,
                                    )),
                              ),
                            );
                          },
                        ),
                      ),
                      const SizedBox(height: 6),
                    ],
                  ),
                ),
              ],
            ),
          ),

          // OFFLINE BANNER
          if (isOffline)
            Container(
              color: Colors.orange.shade50,
              padding: const EdgeInsets.symmetric(
                  horizontal: 16, vertical: 8),
              child: Row(
                children: [
                  const Icon(Icons.wifi_off_rounded,
                      color: Colors.orange, size: 16),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'Offline Mode — Showing last loaded documents. '
                      'Connect to internet to refresh.',
                      style: TextStyle(
                          fontSize: 11,
                          color: Colors.orange,
                          height: 1.3),
                    ),
                  ),
                  GestureDetector(
                    onTap: () {
                      setState(() => isLoading = true);
                      fetchDocuments();
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: Colors.orange,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Text('Retry',
                          style: TextStyle(
                              color: Colors.white,
                              fontSize: 11,
                              fontWeight: FontWeight.w600)),
                    ),
                  ),
                ],
              ),
            ),

          // COUNT + DISCLAIMER
          Container(
            color: Colors.white,
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
            child: Column(
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: const Color(0xFF003087).withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        '$_totalFiltered document${_totalFiltered != 1 ? 's' : ''}',
                        style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF003087)),
                      ),
                    ),
                    const Spacer(),
                    Text(
                      selectedStatus == 'Archived'
                          ? '🗄 Archived files'
                          : selectedYear == 'All'
                              ? 'All Years'
                              : '📅 Year $selectedYear',
                      style: TextStyle(
                          fontSize: 11, color: Colors.grey.shade500),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFF003087).withValues(alpha: 0.04),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                        color: const Color(0xFF003087).withValues(alpha: 0.1)),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.policy_rounded,
                          color: Color(0xFF003087), size: 13),
                      const SizedBox(width: 8),
                      Expanded(
                        child: RichText(
                          text: const TextSpan(
                            style: TextStyle(
                                fontSize: 10,
                                color: Color(0xFF003087),
                                height: 1.4),
                            children: [
                              TextSpan(
                                text: 'R.A. 9470: ',
                                style: TextStyle(
                                    fontWeight: FontWeight.bold),
                              ),
                              TextSpan(
                                text:
                                    'Documents are retained per their office\'s policy from upload. '
                                    '🔴 Overdue · 🟠 Expiring soon · 🟢 Safe',
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

          // DOCUMENT TYPES (repository strip) — this office's templates
          // shown together with its actual filed documents below, so
          // the DCO/Admin can see the reference material and the real
          // records in one place instead of only in the separate Types
          // tab. Only shown when this screen is locked to one office.
          if (widget.lockedCategoryId != null) _buildTemplatesStrip(),

          // DOCUMENT LIST
          Expanded(
            child: isLoading
                ? const Center(child: CircularProgressIndicator())
                : _totalFiltered == 0
                    ? _buildEmpty()
                    : RefreshIndicator(
                        onRefresh: fetchDocuments,
                        child: ListView.builder(
                          padding: const EdgeInsets.all(16),
                          itemCount: groupedDocuments.keys.length,
                          itemBuilder: (context, catIndex) {
                            final catName =
                                groupedDocuments.keys.elementAt(catIndex);
                            final docs =
                                _filterDocs(groupedDocuments[catName]!);
                            if (docs.isEmpty) return const SizedBox();

                            final catColor = _getCategoryColor(catName);
                            final isExpanded =
                                expandedCategories[catName] ?? true;

                            return Container(
                              margin: const EdgeInsets.only(bottom: 16),
                              decoration: BoxDecoration(
                                color: Colors.white,
                                borderRadius: BorderRadius.circular(18),
                                boxShadow: [
                                  BoxShadow(
                                    color: catColor.withValues(alpha: 0.08),
                                    blurRadius: 12,
                                    offset: const Offset(0, 4),
                                  ),
                                ],
                              ),
                              child: Column(
                                children: [
                                  // Category header
                                  GestureDetector(
                                    onTap: () => setState(() =>
                                        expandedCategories[catName] =
                                            !isExpanded),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 16, vertical: 14),
                                      decoration: BoxDecoration(
                                        gradient: LinearGradient(
                                          colors: [
                                            catColor,
                                            catColor.withValues(alpha: 0.8),
                                          ],
                                        ),
                                        borderRadius: BorderRadius.only(
                                          topLeft: const Radius.circular(18),
                                          topRight: const Radius.circular(18),
                                          bottomLeft: Radius.circular(
                                              isExpanded ? 0 : 18),
                                          bottomRight: Radius.circular(
                                              isExpanded ? 0 : 18),
                                        ),
                                      ),
                                      child: Row(
                                        children: [
                                          Container(
                                            padding: const EdgeInsets.all(8),
                                            decoration: BoxDecoration(
                                              color: Colors.white
                                                  .withValues(alpha: 0.2),
                                              borderRadius:
                                                  BorderRadius.circular(10),
                                            ),
                                            child: Icon(
                                                _getCategoryIcon(catName),
                                                color: Colors.white,
                                                size: 18),
                                          ),
                                          const SizedBox(width: 10),
                                          // Wrapped in Expanded so a long
                                          // office name ("College of
                                          // Computing and Information
                                          // Sciences") shrinks to fit and
                                          // ellipsizes instead of
                                          // overflowing past the banner's
                                          // edge — the count badge and
                                          // chevron after it need to stay
                                          // on screen no matter how long
                                          // the name is.
                                          Expanded(
                                            child: Text(
                                                OfficeClusters.displayName(
                                                    catName),
                                                overflow:
                                                    TextOverflow.ellipsis,
                                                maxLines: 1,
                                                style: const TextStyle(
                                                  color: Colors.white,
                                                  fontSize: 15,
                                                  fontWeight: FontWeight.bold,
                                                )),
                                          ),
                                          const SizedBox(width: 8),
                                          Container(
                                            padding:
                                                const EdgeInsets.symmetric(
                                                    horizontal: 8,
                                                    vertical: 2),
                                            decoration: BoxDecoration(
                                              color: Colors.white
                                                  .withValues(alpha: 0.25),
                                              borderRadius:
                                                  BorderRadius.circular(10),
                                            ),
                                            child: Text('${docs.length}',
                                                style: const TextStyle(
                                                  color: Colors.white,
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.bold,
                                                )),
                                          ),
                                          const Spacer(),
                                          Icon(
                                            isExpanded
                                                ? Icons.keyboard_arrow_up_rounded
                                                : Icons.keyboard_arrow_down_rounded,
                                            color: Colors.white,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),

                                  // Documents
                                  if (isExpanded) ...[
                                    ...docs.asMap().entries.map((entry) {
                                      final i = entry.key;
                                      final doc = entry.value;
                                      final fileName =
                                          doc['file_name'] ?? 'Unknown';
                                      final cleanName =
                                          _cleanFileName(fileName);
                                      final isLast = i == docs.length - 1;
                                      final fileColor =
                                          _getFileColor(fileName);
                                      final retStatus =
                                          _getRetentionStatus(
                                              doc['retention_date']);
                                      final retColor =
                                          _retentionColor(retStatus);
                                      final isArchived =
                                          doc['status'] == 'archived';

                                      return GestureDetector(
                                        onTap: () {
                                          final url = doc['file_url'];
                                          if (url != null && url.toString().isNotEmpty) {
                                            openFile(url);
                                            _markOpenedIfNeeded(doc);
                                          } else {
                                            _showSnack('No file attached to this document', Colors.red);
                                          }
                                        },
                                        child: Container(
                                          decoration: BoxDecoration(
                                            color: isArchived
                                                ? Colors.grey.shade50
                                                : Colors.white,
                                            border: Border(
                                              bottom: isLast
                                                  ? BorderSide.none
                                                  : BorderSide(
                                                      color: Colors
                                                          .grey.shade100),
                                            ),
                                          ),
                                          child: Padding(
                                            padding:
                                                const EdgeInsets.fromLTRB(
                                                    16, 12, 16, 0),
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Row(
                                                  children: [
                                                    Container(
                                                      width: 44,
                                                      height: 44,
                                                      decoration:
                                                          BoxDecoration(
                                                        color: fileColor
                                                            .withValues(alpha: 0.1),
                                                        borderRadius:
                                                            BorderRadius
                                                                .circular(12),
                                                      ),
                                                      child: Icon(
                                                        _getFileIcon(fileName),
                                                        color: fileColor,
                                                        size: 22,
                                                      ),
                                                    ),
                                                    const SizedBox(width: 12),
                                                    Expanded(
                                                      child: Column(
                                                        crossAxisAlignment:
                                                            CrossAxisAlignment
                                                                .start,
                                                        children: [
                                                          Row(
                                                            children: [
                                                              Expanded(
                                                                child: Text(
                                                                  cleanName,
                                                                  style: TextStyle(
                                                                    fontWeight: FontWeight.w600,
                                                                    fontSize: 13,
                                                                    color: isArchived ? Colors.grey : const Color(0xFF1A1A1A),
                                                                  ),
                                                                  maxLines: 1,
                                                                  overflow: TextOverflow.ellipsis,
                                                                ),
                                                              ),
                                                              const SizedBox(width: 6),
                                                              Container(
                                                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                                                decoration: BoxDecoration(
                                                                  color: isArchived ? Colors.grey.withValues(alpha: 0.1) : retColor.withValues(alpha: 0.12),
                                                                  borderRadius: BorderRadius.circular(8),
                                                                  border: Border.all(color: isArchived ? Colors.grey.withValues(alpha: 0.3) : retColor.withValues(alpha: 0.3)),
                                                                ),
                                                                child: Row(
                                                                  mainAxisSize: MainAxisSize.min,
                                                                  children: [
                                                                    Icon(
                                                                      isArchived ? Icons.archive_rounded : _retentionIcon(retStatus),
                                                                      size: 10,
                                                                      color: isArchived ? Colors.grey : retColor,
                                                                    ),
                                                                    const SizedBox(width: 3),
                                                                    Text(
                                                                      isArchived ? 'Archived' : retStatus == RetentionStatus.overdue ? 'Overdue' : retStatus == RetentionStatus.expiringSoon ? 'Expiring' : 'Safe',
                                                                      style: TextStyle(fontSize: 9, color: isArchived ? Colors.grey : retColor, fontWeight: FontWeight.bold),
                                                                    ),
                                                                  ],
                                                                ),
                                                              ),
                                                            ],
                                                          ),
                                                          const SizedBox(height: 3),
                                                          Row(
                                                            children: [
                                                              Text(
                                                                _formatDate(doc['upload_date']),
                                                                style: TextStyle(fontSize: 10, color: Colors.grey.shade400),
                                                              ),
                                                              if ((doc['document_code'] ?? '').toString().isNotEmpty) ...[
                                                                const SizedBox(width: 6),
                                                                Text('·', style: TextStyle(fontSize: 10, color: Colors.grey.shade400)),
                                                                const SizedBox(width: 6),
                                                                Flexible(
                                                                  child: Text(
                                                                    doc['document_code'],
                                                                    style: const TextStyle(
                                                                      fontSize: 10,
                                                                      color: Color(0xFF003087),
                                                                      fontWeight: FontWeight.bold,
                                                                      fontFamily: 'monospace',
                                                                    ),
                                                                    maxLines: 1,
                                                                    overflow: TextOverflow.ellipsis,
                                                                  ),
                                                                ),
                                                              ],
                                                              if ((doc['revision_number'] is int ? doc['revision_number'] as int : int.tryParse(doc['revision_number']?.toString() ?? '') ?? 1) > 1) ...[
                                                                const SizedBox(width: 6),
                                                                Container(
                                                                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                                                  decoration: BoxDecoration(
                                                                    color: const Color(0xFF00695C).withValues(alpha: 0.12),
                                                                    borderRadius: BorderRadius.circular(6),
                                                                  ),
                                                                  child: Text(
                                                                    'Rev ${doc['revision_number'] is int ? doc['revision_number'] as int : int.tryParse(doc['revision_number']?.toString() ?? '') ?? 1}',
                                                                    style: const TextStyle(fontSize: 9, color: Color(0xFF00695C), fontWeight: FontWeight.bold),
                                                                  ),
                                                                ),
                                                              ],
                                                            ],
                                                          ),
                                                          if (_uploaderLabel(doc).isNotEmpty) ...[
                                                            const SizedBox(height: 4),
                                                            Row(
                                                              children: [
                                                                Icon(Icons.person_outline_rounded, size: 10, color: Colors.grey.shade400),
                                                                const SizedBox(width: 4),
                                                                Expanded(
                                                                  child: Text(
                                                                    _uploaderLabel(doc),
                                                                    style: TextStyle(fontSize: 10, color: Colors.grey.shade500, fontWeight: FontWeight.w500),
                                                                    maxLines: 1,
                                                                    overflow: TextOverflow.ellipsis,
                                                                  ),
                                                                ),
                                                              ],
                                                            ),
                                                          ],
                                                          if ((doc['current_destination'] ?? '').toString().isNotEmpty) ...[
                                                            const SizedBox(height: 4),
                                                            Row(
                                                              children: [
                                                                const Icon(Icons.send_rounded, size: 10, color: Color(0xFF1565C0)),
                                                                const SizedBox(width: 4),
                                                                Expanded(
                                                                  child: Text(
                                                                    'Sent to ${doc['current_destination']}',
                                                                    style: const TextStyle(fontSize: 10, color: Color(0xFF1565C0), fontWeight: FontWeight.w600),
                                                                    maxLines: 1,
                                                                    overflow: TextOverflow.ellipsis,
                                                                  ),
                                                                ),
                                                              ],
                                                            ),
                                                          ],
                                                        ],
                                                      ),
                                                    ),
                                                    GestureDetector(
                                                      onTap: () => _showOptionsSheet(doc, OfficeClusters.displayName(catName), catColor),
                                                      child: Container(
                                                        padding: const EdgeInsets.all(8),
                                                        decoration: BoxDecoration(
                                                          color: Colors.grey.shade100,
                                                          borderRadius: BorderRadius.circular(8),
                                                        ),
                                                        child: Icon(Icons.more_vert_rounded, color: catColor, size: 18),
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                                // Retention bar
                                                Container(
                                                  margin: const EdgeInsets.only(top: 8, bottom: 12),
                                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                                  decoration: BoxDecoration(
                                                    color: isArchived ? Colors.grey.withValues(alpha: 0.06) : retColor.withValues(alpha: 0.06),
                                                    borderRadius: BorderRadius.circular(8),
                                                    border: Border.all(color: isArchived ? Colors.grey.withValues(alpha: 0.15) : retColor.withValues(alpha: 0.15)),
                                                  ),
                                                  child: Row(
                                                    children: [
                                                      Icon(
                                                        isArchived ? Icons.archive_rounded : Icons.schedule_rounded,
                                                        size: 11,
                                                        color: isArchived ? Colors.grey : retColor,
                                                      ),
                                                      const SizedBox(width: 5),
                                                      Expanded(
                                                        child: Text(
                                                          isArchived
                                                              ? _archivedLabel(doc['upload_date'], doc['retention_date'])
                                                              : _retentionLabel(doc['retention_date']),
                                                          style: TextStyle(
                                                            fontSize: 10,
                                                            color: isArchived ? Colors.grey : retColor,
                                                            fontWeight: FontWeight.w500,
                                                          ),
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      );
                                    }),
                                    // Hint
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 16, vertical: 8),
                                      decoration: BoxDecoration(
                                        color: catColor.withValues(alpha: 0.04),
                                        borderRadius: const BorderRadius.only(
                                          bottomLeft: Radius.circular(18),
                                          bottomRight: Radius.circular(18),
                                        ),
                                      ),
                                      child: Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          Icon(Icons.touch_app_rounded,
                                              size: 11,
                                              color: Colors.grey.shade400),
                                          const SizedBox(width: 4),
                                          Text('Tap to open file',
                                              style: TextStyle(
                                                  fontSize: 10,
                                                  color:
                                                      Colors.grey.shade400)),
                                          const SizedBox(width: 12),
                                          Icon(Icons.more_vert_rounded,
                                              size: 11,
                                              color: Colors.grey.shade400),
                                          const SizedBox(width: 4),
                                          Text('for details & actions',
                                              style: TextStyle(
                                                  fontSize: 10,
                                                  color:
                                                      Colors.grey.shade400)),
                                        ],
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            );
                          },
                        ),
                      ),
          ),
        ],
      ),
    );
  }

  // The "repository" strip — this office's Document Types alongside
  // its actual filed documents (see the if (widget.lockedCategoryId
  // != null) call site above). Kept visually distinct (different
  // background, horizontal scroll) from the documents list below it,
  // since a template is reference material — what a document SHOULD
  // look like — not a filed record itself.
  Widget _buildTemplatesStrip() {
    final color = widget.lockedCategoryColor ?? const Color(0xFF003087);
    return Container(
      color: color.withValues(alpha: 0.04),
      padding: const EdgeInsets.only(top: 12, bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Icon(Icons.badge_rounded, size: 14, color: color),
                const SizedBox(width: 6),
                Text('DOCUMENT TYPES',
                    style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 0.5,
                        color: color)),
                const SizedBox(width: 6),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text('${_officeTemplates.length}',
                      style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                          color: color)),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          if (_officeTemplates.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text(
                'No document types added for this office yet — the DCO can add one from the Types tab.',
                style: TextStyle(fontSize: 11, color: Colors.grey.shade500),
              ),
            )
          else
            SizedBox(
              // Was 92 — a bold 2-line name (icon + gap + 2 lines of 12pt
              // bold text + gap + bottom label, inside 12px padding on
              // both top and bottom) can render a few pixels taller than
              // that on some devices' font metrics, causing a bottom
              // overflow. 112 leaves real headroom instead of being
              // exactly the theoretical minimum.
              height: 112,
              child: ListView.builder(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                itemCount: _officeTemplates.length,
                itemBuilder: (context, index) {
                  final tpl = _officeTemplates[index];
                  final name = (tpl['name'] ?? 'Untitled').toString();
                  final retention = tpl['retention_years'];
                  final fileUrl = tpl['file_url']?.toString();
                  final hasFile = fileUrl != null && fileUrl.isNotEmpty;

                  return GestureDetector(
                    onTap: hasFile ? () => openFile(fileUrl) : null,
                    child: Container(
                      width: 160,
                      margin: const EdgeInsets.only(right: 10),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: color.withValues(alpha: 0.2)),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.grey.withValues(alpha: 0.06),
                            blurRadius: 6,
                            offset: const Offset(0, 2),
                          ),
                        ],
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                              hasFile
                                  ? Icons.description_rounded
                                  : Icons.rule_folder_rounded,
                              color: color, size: 20),
                          const SizedBox(height: 6),
                          Text(name,
                              style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                  color: Color(0xFF1A1A1A)),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis),
                          const SizedBox(height: 6),
                          Text(
                              retention != null
                                  ? '$retention yr retention'
                                  : (hasFile ? 'Tap to view' : 'No file'),
                              style: TextStyle(
                                  fontSize: 9.5,
                                  color: Colors.grey.shade500),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildEmpty() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: Colors.grey.shade100,
              shape: BoxShape.circle,
            ),
            child: Icon(Icons.folder_open_rounded,
                size: 56, color: Colors.grey.shade300),
          ),
          const SizedBox(height: 16),
          Text(
            searchQuery.isNotEmpty
                ? 'No results for "$searchQuery"'
                : selectedStatus == 'Archived'
                    ? 'No archived documents'
                    : selectedYear != 'All'
                        ? 'No documents in $selectedYear'
                        : 'No documents found',
            style: TextStyle(
                color: Colors.grey.shade500,
                fontSize: 15,
                fontWeight: FontWeight.w500),
          ),
          const SizedBox(height: 6),
          Text(
            'Documents will appear here once uploaded',
            style: TextStyle(
                color: Colors.grey.shade400, fontSize: 12),
          ),
        ],
      ),
    );
  }
}

enum RetentionStatus { overdue, expiringSoon, safe }
