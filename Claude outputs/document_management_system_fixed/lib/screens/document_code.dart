import 'package:supabase_flutter/supabase_flutter.dart';

/// Generates and formats office-based Document Control Numbers, e.g.
/// "CCIS-2026-0001" — printed on scanned documents and stored on every
/// document so a Document Control Officer can identify, at a glance
/// and without opening the file, which office it belongs to.
class DocumentCode {
  DocumentCode._();

  /// Small connector words skipped when building initials, so real
  /// BISU office names come out as clean prefixes instead of including
  /// a letter for "and"/"of" — e.g. "Administration and Finance" -> AF
  /// (not AAF), "Research, Innovation and Extension" -> RIE (not RIAE).
  static const _fillerWords = {'and', 'of', 'the', 'for', 'in', 'on'};

  /// Turns a category/office name into a short prefix used in the
  /// code. Already-short, all-caps names (like "CCIS", "CTAS", "CCJ")
  /// are kept as-is since they're already an acronym; longer, ordinary
  /// single-word names (like "Research") are shortened to their first
  /// 4 letters; multi-word office names use initials of the
  /// significant words (e.g. "Student Affairs and Services" -> "SAS").
  static String derivePrefix(String? categoryName) {
    final trimmed = (categoryName ?? '').trim();
    if (trimmed.isEmpty || trimmed.toLowerCase() == 'uncategorized') {
      return 'GEN';
    }
    final words = trimmed.split(RegExp(r'\s+'));
    if (words.length > 1) {
      final significant = words
          .where((w) =>
              w.isNotEmpty && !_fillerWords.contains(w.toLowerCase()))
          .toList();
      final source = significant.isNotEmpty ? significant : words;
      final initials = source.map((w) => w[0]).join().toUpperCase();
      return initials.length <= 6 ? initials : initials.substring(0, 6);
    }
    final word = words[0];
    final isAlreadyAcronym = word == word.toUpperCase() && word.length <= 6;
    if (isAlreadyAcronym) return word;
    final upper = word.toUpperCase();
    return upper.length <= 4 ? upper : upper.substring(0, 4);
  }

  /// Asks the database for the next sequential control number for this
  /// office/year (e.g. "CCIS-2026-0001") via an atomic Postgres
  /// function, so two people scanning/uploading at the same time never
  /// collide. Returns null if it couldn't be generated (offline, or the
  /// migration SQL hasn't been run yet) — callers should treat that as
  /// "no code yet" and continue the upload rather than block on it.
  static Future<String?> next(String? categoryName) async {
    final prefix = derivePrefix(categoryName);
    try {
      final result = await Supabase.instance.client.rpc(
        'generate_document_code',
        params: {'p_office_prefix': prefix},
      );
      return result as String?;
    } catch (_) {
      return null;
    }
  }
}
