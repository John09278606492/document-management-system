import 'package:supabase_flutter/supabase_flutter.dart';

/// Turns the passive Retention Alerts screen into something that
/// actually notifies the Document Control Officer, instead of
/// requiring her to remember to open it.
///
/// This is an IN-APP notification: every time the app opens (for a
/// user with retention permission), it scans all non-archived
/// documents for ones that have newly crossed into "expiring soon"
/// (within 30 days) or "overdue", and creates one notification row
/// per document per threshold. A unique constraint in the database
/// (see notifications_migration.sql) means this is safe to call every
/// single time the app opens — a document only ever generates ONE
/// "expiring_soon" notification and ONE "overdue" notification, so
/// re-checking daily never creates duplicate spam.
///
/// This does NOT push a notification to the phone while the app is
/// closed — that needs a separate Firebase/FCM setup. This is the
/// "checked on app open" version.
class RetentionNotifier {
  RetentionNotifier._();

  static const _expiringSoonWindowDays = 30;

  /// Scans documents and creates any new notifications for the
  /// currently signed-in user. Safe to call on every app open — never
  /// throws, so it can't block startup if offline or the migration
  /// hasn't been run yet.
  static Future<void> checkAndCreateNotifications() async {
    final supabase = Supabase.instance.client;
    final userId = supabase.auth.currentUser?.id;
    if (userId == null) return;

    try {
      // Same office-scoping rule as Retention Alerts and Recent
      // Activity: a Super Admin gets system-wide notifications, but an
      // admin/staff account granted retention permission should only
      // ever be notified about their OWN office's documents — not have
      // every other office's file names and codes surfaced in their
      // notification bell.
      String? categoryId;
      final profile = await supabase
          .from('users')
          .select('role, category_id')
          .eq('id', userId)
          .maybeSingle();
      final isSuperAdmin = profile != null && profile['role'] == 'super_admin';
      if (!isSuperAdmin) {
        categoryId = profile?['category_id'] as String?;
      }

      // No office assigned yet means no notifications, not every
      // office's — same reasoning as Retention Alerts: never fall back
      // to system-wide for an account this rule is meant to restrict.
      if (!isSuperAdmin && categoryId == null) return;

      var docsQuery = supabase
          .from('documents')
          .select('id, file_name, document_code, retention_date, status')
          .neq('status', 'archived');
      if (categoryId != null) {
        docsQuery = docsQuery.eq('category_id', categoryId);
      }
      final response = await docsQuery;

      final docs = List<Map<String, dynamic>>.from(response);
      final now = DateTime.now();
      final soonCutoff = now.add(const Duration(days: _expiringSoonWindowDays));

      final rows = <Map<String, dynamic>>[];
      for (final doc in docs) {
        final retentionDate = DateTime.tryParse(doc['retention_date']?.toString() ?? '');
        if (retentionDate == null) continue;

        final label = ((doc['document_code'] ?? '').toString().isNotEmpty
                ? doc['document_code']
                : (doc['file_name'] ?? 'A document'))
            .toString();

        if (retentionDate.isBefore(now)) {
          rows.add({
            'user_id': userId,
            'document_id': doc['id'],
            'type': 'overdue',
            'message': '$label is past its retention date and needs to be archived.',
          });
        } else if (retentionDate.isBefore(soonCutoff)) {
          rows.add({
            'user_id': userId,
            'document_id': doc['id'],
            'type': 'expiring_soon',
            'message': '$label will reach its retention date within 30 days.',
          });
        }
      }

      if (rows.isEmpty) return;

      // ignoreDuplicates: true means a document that already has a
      // notification of this type (per the unique constraint) is
      // silently skipped instead of erroring or overwriting it — so
      // this stays a one-time alert per document per threshold, not a
      // running duplicate every time the app opens.
      await supabase.from('notifications').upsert(
            rows,
            onConflict: 'user_id,document_id,type',
            ignoreDuplicates: true,
          );
    } catch (_) {
      // Never blocks app startup over this — worst case, notifications
      // just don't update this session.
    }
  }

  /// How many unread notifications the current user has — shown as
  /// the badge count on the bell icon.
  static Future<int> unreadCount() async {
    final supabase = Supabase.instance.client;
    final userId = supabase.auth.currentUser?.id;
    if (userId == null) return 0;
    try {
      final result = await supabase
          .from('notifications')
          .select('id')
          .eq('user_id', userId)
          .eq('is_read', false);
      return List.from(result).length;
    } catch (_) {
      return 0;
    }
  }
}
