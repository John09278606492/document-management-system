import 'package:supabase_flutter/supabase_flutter.dart';

/// Writes one row to the `activity_logs` table so the Audit Trail screen
/// has real data to show. Call this right after a meaningful action
/// succeeds (login, logout, upload, delete, archive, restore, rename...).
///
/// Logging failures are swallowed on purpose — a hiccup writing an audit
/// log must never block or break the actual feature it's attached to.
class ActivityLogger {
  static Future<void> log(String action, {String? documentId}) async {
    try {
      final userId = Supabase.instance.client.auth.currentUser?.id;
      if (userId == null) return;

      await Supabase.instance.client.from('activity_logs').insert({
        'user_id': userId,
        'action': action,
        'document_id': ?documentId,
        'timestamp': DateTime.now().toIso8601String(),
      });
    } catch (_) {
      // Intentionally ignored — see class doc comment above.
    }
  }
}
