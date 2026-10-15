import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'activity_logger.dart';
import 'office_clusters.dart';

/// Two-way "ask for a document" screen between an office Admin and the
/// Super Admin (DCO) — an Admin can ask the DCO for something, and the
/// DCO can ask a specific office's Admin for something, from the same
/// screen. This only tracks the ASK itself (what's needed, who asked,
/// whether it's been fulfilled yet); the actual document still moves
/// through the existing "Send to Office" routing (see
/// all_documents_screen.dart's _routeDocument), which is what creates
/// the "pending until opened" notifications on the Receive side. This
/// screen's own notifications are just "someone is asking" and "your
/// ask was fulfilled" — the delivery + read-receipt notifications live
/// with the actual document, not the request row.
class DocumentRequestsScreen extends StatefulWidget {
  const DocumentRequestsScreen({super.key});

  @override
  State<DocumentRequestsScreen> createState() =>
      _DocumentRequestsScreenState();
}

class _DocumentRequestsScreenState extends State<DocumentRequestsScreen> {
  final supabase = Supabase.instance.client;
  bool isLoading = true;
  bool _isSuperAdmin = false;
  String? _myCategoryId;
  String? _myCategoryName;
  List<Map<String, dynamic>> _requestsToMe = [];
  List<Map<String, dynamic>> _myRequests = [];
  List<Map<String, dynamic>> _categories = [];

  static const Color _themeColor = Color(0xFF00897B);

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => isLoading = true);
    try {
      final userId = supabase.auth.currentUser?.id;
      if (userId == null) {
        if (mounted) setState(() => isLoading = false);
        return;
      }
      final me = await supabase
          .from('users')
          .select('role, category_id')
          .eq('id', userId)
          .single();
      final isSuperAdmin = me['role'] == 'super_admin';
      final categoryId = me['category_id']?.toString();

      String? categoryName;
      if (categoryId != null) {
        final cat = await supabase
            .from('categories')
            .select('name')
            .eq('id', categoryId)
            .maybeSingle();
        categoryName = OfficeClusters.displayName(cat?['name']?.toString());
      }

      List<Map<String, dynamic>> toMe = [];
      List<Map<String, dynamic>> mine = [];
      List<Map<String, dynamic>> cats = [];

      if (isSuperAdmin) {
        final results = await Future.wait([
          supabase
              .from('document_requests')
              .select('*, users(name), categories(name)')
              .eq('direction', 'to_super_admin')
              .order('created_at', ascending: false),
          supabase
              .from('document_requests')
              .select('*, categories(name)')
              .eq('direction', 'to_admin')
              .eq('requested_by', userId)
              .order('created_at', ascending: false),
          supabase.from('categories').select('id, name').order('name'),
        ]);
        toMe = List<Map<String, dynamic>>.from(results[0]);
        mine = List<Map<String, dynamic>>.from(results[1]);
        cats = List<Map<String, dynamic>>.from(results[2]);
      } else if (categoryId != null) {
        final results = await Future.wait([
          supabase
              .from('document_requests')
              .select('*')
              .eq('direction', 'to_admin')
              .eq('category_id', categoryId)
              .order('created_at', ascending: false),
          supabase
              .from('document_requests')
              .select('*')
              .eq('direction', 'to_super_admin')
              .eq('requested_by', userId)
              .order('created_at', ascending: false),
        ]);
        toMe = List<Map<String, dynamic>>.from(results[0]);
        mine = List<Map<String, dynamic>>.from(results[1]);
      }

      if (!mounted) return;
      setState(() {
        _isSuperAdmin = isSuperAdmin;
        _myCategoryId = categoryId;
        _myCategoryName = categoryName;
        _requestsToMe = toMe;
        _myRequests = mine;
        _categories = cats;
        isLoading = false;
      });
    } catch (e) {
      if (mounted) setState(() => isLoading = false);
    }
  }

  void _showSnack(String msg, Color color) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      backgroundColor: color,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    ));
  }

  // Notifies everyone who can act on a new request — every Super Admin
  // account for a 'to_super_admin' ask, or every Admin in the target
  // office for a 'to_admin' ask. Never blocks the request itself if a
  // notification insert fails (e.g. the duplicate-safe unique
  // constraint on the shared notifications table).
  Future<void> _notifyRecipients({
    required String direction,
    String? categoryId,
    required String message,
  }) async {
    try {
      List<Map<String, dynamic>> recipients;
      if (direction == 'to_super_admin') {
        recipients = List<Map<String, dynamic>>.from(await supabase
            .from('users')
            .select('id')
            .eq('role', 'super_admin'));
      } else {
        if (categoryId == null) return;
        recipients = List<Map<String, dynamic>>.from(await supabase
            .from('users')
            .select('id')
            .eq('role', 'admin')
            .eq('category_id', categoryId));
      }
      for (final r in recipients) {
        try {
          await supabase.from('notifications').insert({
            'user_id': r['id'],
            'type': 'document_requested',
            'message': message,
          });
        } catch (_) {}
      }
    } catch (_) {}
  }

  Future<void> _newRequest() async {
    final descController = TextEditingController();
    final noteController = TextEditingController();
    String? targetCategoryId;
    String? targetCategoryName;

    final result = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: _themeColor.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(Icons.mark_email_unread_rounded,
                    color: _themeColor, size: 20),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  _isSuperAdmin ? 'Request from an Office' : 'Request from DCO',
                  style: const TextStyle(fontSize: 16),
                ),
              ),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_isSuperAdmin) ...[
                  Text('Office',
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Colors.grey.shade600)),
                  const SizedBox(height: 6),
                  DropdownButtonFormField<String>(
                    initialValue: targetCategoryId,
                    isExpanded: true,
                    decoration: InputDecoration(
                      filled: true,
                      fillColor: Colors.grey.shade50,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide(color: Colors.grey.shade300),
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 10),
                    ),
                    items: _categories.map((c) {
                      final name = OfficeClusters.displayName(
                          c['name']?.toString());
                      return DropdownMenuItem<String>(
                        value: c['id'] as String,
                        child: Text(name, overflow: TextOverflow.ellipsis),
                      );
                    }).toList(),
                    onChanged: (value) => setDialogState(() {
                      targetCategoryId = value;
                      targetCategoryName = OfficeClusters.displayName(
                          _categories.firstWhere(
                              (c) => c['id'] == value)['name']?.toString());
                    }),
                  ),
                  const SizedBox(height: 14),
                ],
                Text('What document do you need?',
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Colors.grey.shade600)),
                const SizedBox(height: 6),
                TextField(
                  controller: descController,
                  autofocus: true,
                  maxLines: 2,
                  decoration: InputDecoration(
                    hintText: 'e.g. Updated Faculty Loading for AY 2026-2027',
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
                    hintText: 'e.g. Needed by Friday for the audit',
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
                backgroundColor: _themeColor,
                foregroundColor: Colors.white,
                shape:
                    RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              ),
              child: const Text('Send Request'),
            ),
          ],
        ),
      ),
    );

    if (result != true) return;
    final description = descController.text.trim();
    if (description.isEmpty) {
      _showSnack('Please describe what document you need', Colors.orange);
      return;
    }
    if (_isSuperAdmin && targetCategoryId == null) {
      _showSnack('Please pick an office', Colors.orange);
      return;
    }
    final note = noteController.text.trim();
    final userId = supabase.auth.currentUser?.id;

    try {
      final direction = _isSuperAdmin ? 'to_admin' : 'to_super_admin';
      final categoryId = _isSuperAdmin ? targetCategoryId : _myCategoryId;

      await supabase.from('document_requests').insert({
        'direction': direction,
        'category_id': categoryId,
        'requested_by': userId,
        'description': description,
        if (note.isNotEmpty) 'note': note,
      });

      final askerLabel = _isSuperAdmin
          ? 'The DCO'
          : (_myCategoryName ?? 'An office');
      await _notifyRecipients(
        direction: direction,
        categoryId: categoryId,
        message: _isSuperAdmin
            ? '$askerLabel is requesting from ${targetCategoryName ?? 'your office'}: $description'
            : '$askerLabel is requesting: $description',
      );

      await ActivityLogger.log(_isSuperAdmin
          ? 'Requested a document from $targetCategoryName'
          : 'Requested a document from the DCO');

      _showSnack('Request sent!', Colors.green);
      _load();
    } catch (e) {
      _showSnack('Error sending request: $e', Colors.red);
    }
  }

  Future<void> _markFulfilled(Map<String, dynamic> req) async {
    try {
      await supabase
          .from('document_requests')
          .update({
            'status': 'fulfilled',
            'fulfilled_at': DateTime.now().toIso8601String(),
          })
          .eq('id', req['id']);

      final requesterId = req['requested_by']?.toString();
      if (requesterId != null) {
        try {
          await supabase.from('notifications').insert({
            'user_id': requesterId,
            'type': 'request_fulfilled',
            'message':
                'Your request for "${req['description']}" has been fulfilled. '
                'Check Send to Office / your Receive folder for the document.',
          });
        } catch (_) {}
      }

      await ActivityLogger.log('Marked document request as fulfilled');
      _showSnack('Marked as fulfilled', Colors.green);
      _load();
    } catch (e) {
      _showSnack('Error: $e', Colors.red);
    }
  }

  String _timeAgo(String? createdAt) {
    final date = DateTime.tryParse(createdAt ?? '');
    if (date == null) return '';
    final diff = DateTime.now().difference(date);
    if (diff.inMinutes < 1) return 'Just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    if (diff.inDays < 30) return '${diff.inDays}d ago';
    return '${date.month}/${date.day}/${date.year}';
  }

  Widget _requestCard(Map<String, dynamic> req, {required bool canFulfill}) {
    final status = req['status'] ?? 'pending';
    final isPending = status == 'pending';
    final color = isPending ? const Color(0xFFE65100) : const Color(0xFF1B7A3E);
    final users = req['users'];
    final askerName = (users is Map) ? users['name']?.toString() : null;
    final categories = req['categories'];
    final officeName = (categories is Map)
        ? OfficeClusters.displayName(categories['name']?.toString())
        : null;

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.2)),
        boxShadow: [
          BoxShadow(
            color: Colors.grey.withValues(alpha: 0.08),
            blurRadius: 8,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  req['description'] ?? '',
                  style: const TextStyle(
                      fontWeight: FontWeight.w700, fontSize: 13.5),
                ),
              ),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  isPending ? 'PENDING' : 'FULFILLED',
                  style: TextStyle(
                      fontSize: 9.5, fontWeight: FontWeight.bold, color: color),
                ),
              ),
            ],
          ),
          if ((req['note'] ?? '').toString().isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(req['note'],
                style: TextStyle(fontSize: 11.5, color: Colors.grey.shade600)),
          ],
          const SizedBox(height: 8),
          Row(
            children: [
              if (askerName != null) ...[
                Icon(Icons.person_outline_rounded,
                    size: 11, color: Colors.grey.shade400),
                const SizedBox(width: 3),
                Text(askerName,
                    style:
                        TextStyle(fontSize: 10.5, color: Colors.grey.shade500)),
                const SizedBox(width: 10),
              ],
              if (officeName != null) ...[
                Icon(Icons.apartment_rounded,
                    size: 11, color: Colors.grey.shade400),
                const SizedBox(width: 3),
                Text(officeName,
                    style:
                        TextStyle(fontSize: 10.5, color: Colors.grey.shade500)),
                const SizedBox(width: 10),
              ],
              Icon(Icons.schedule_rounded, size: 11, color: Colors.grey.shade400),
              const SizedBox(width: 3),
              Text(_timeAgo(req['created_at']),
                  style: TextStyle(fontSize: 10.5, color: Colors.grey.shade500)),
            ],
          ),
          if (isPending && canFulfill) ...[
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: () => _markFulfilled(req),
                icon: const Icon(Icons.check_circle_outline_rounded, size: 16),
                label: const Text('Mark as Fulfilled'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFF1B7A3E),
                  side: const BorderSide(color: Color(0xFF1B7A3E)),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                  padding: const EdgeInsets.symmetric(vertical: 8),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _sectionHeader(String title, int count) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 4, 2, 8),
      child: Row(
        children: [
          Text(title,
              style: const TextStyle(
                  fontSize: 13, fontWeight: FontWeight.bold, color: Color(0xFF1A1A1A))),
          const SizedBox(width: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
            decoration: BoxDecoration(
              color: _themeColor.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text('$count',
                style: const TextStyle(
                    fontSize: 10.5, fontWeight: FontWeight.bold, color: _themeColor)),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF5F6FA),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            decoration: const BoxDecoration(color: _themeColor),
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
                        const Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('BISU Balilihan Campus',
                                  style: TextStyle(
                                      fontSize: 11,
                                      color: Color(0xFFFFD700),
                                      fontWeight: FontWeight.w700)),
                              Text('Document Requests',
                                  style: TextStyle(
                                      fontSize: 14,
                                      color: Colors.white,
                                      fontWeight: FontWeight.bold)),
                            ],
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.refresh_rounded,
                              color: Colors.white70),
                          onPressed: _load,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: isLoading
                ? const Center(child: CircularProgressIndicator())
                : RefreshIndicator(
                    onRefresh: _load,
                    child: ListView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.all(16),
                      children: [
                        _sectionHeader(
                            _isSuperAdmin
                                ? 'Requests From Offices'
                                : 'Requests From the DCO',
                            _requestsToMe.length),
                        if (_requestsToMe.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            child: Text(
                                'Nothing here yet.',
                                style: TextStyle(
                                    color: Colors.grey.shade400, fontSize: 12)),
                          )
                        else
                          ..._requestsToMe
                              .map((r) => _requestCard(r, canFulfill: true)),
                        const SizedBox(height: 18),
                        _sectionHeader('My Requests', _myRequests.length),
                        if (_myRequests.isEmpty)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            child: Text(
                                _isSuperAdmin
                                    ? 'Requests you send to an office will show up here.'
                                    : 'Requests you send to the DCO will show up here.',
                                style: TextStyle(
                                    color: Colors.grey.shade400, fontSize: 12)),
                          )
                        else
                          ..._myRequests
                              .map((r) => _requestCard(r, canFulfill: false)),
                      ],
                    ),
                  ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _newRequest,
        backgroundColor: _themeColor,
        icon: const Icon(Icons.add_rounded, color: Colors.white),
        label: const Text('New Request', style: TextStyle(color: Colors.white)),
      ),
    );
  }
}
