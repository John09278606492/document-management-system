/// Parses BISU's own printed document footer codes, e.g. "F-ADF-HRM-015"
/// or "F-ADF-DCO-004" — the code already stamped on the campus's real
/// forms, system procedures, and manuals, in the pattern:
///
///   [DocType]-[Office Cluster]-[Division]-[Sequence Number]
///
///   F   = Forms · SP = System Procedures · M = Manuals
///   ADF = Admin and Finance · SAS = Student Affairs and Services ·
///   RIE = Research, Innovation and Extension · AQA = Academics and
///   Quality Assurance
///
/// This is what makes classification "footer-code-first, keyword-
/// fallback" (see ClassificationRules.classifyDocument): a document
/// that already carries this code can be filed precisely from the code
/// alone — no need to scan the rest of the body for keywords. Only a
/// document with NO code (an informal letter, a memo with nothing
/// printed on it) needs the original keyword matching at all.
///
/// RULE-BASED, NOT MACHINE LEARNING: this system never "learns" a new
/// code by itself — every code it recognizes has to be told to it, once,
/// by a person. Since BISU's own code list can grow (a new division, a
/// new document type), the doc type / cluster / division tables below
/// are loaded from Supabase (see loadFromSupabase) instead of being
/// permanently baked into this file, so the Super Admin (DCO) can add,
/// rename, or retire a code from the "Manage Document Codes" screen at
/// any time — no code change, no redeploy. The literal maps just below
/// are kept only as the DEFAULT/OFFLINE fallback: the exact set BISU
/// already used before this became editable, so a cold start (or a
/// device with no internet yet) still classifies correctly.
library;

import 'package:supabase_flutter/supabase_flutter.dart';

/// One parsed footer code, split into its four segments.
class ParsedDocumentCode {
  final String docType; // F, SP, or M (or any admin-added type)
  final String cluster; // ADF, SAS, RIE, AQA (or any admin-added cluster)
  final String division; // e.g. HRM, DCO, REG, INS
  final String sequence; // e.g. "015" (as scanned — may lack padding)
  final String rawMatch; // the exact substring matched in the source text

  const ParsedDocumentCode({
    required this.docType,
    required this.cluster,
    required this.division,
    required this.sequence,
    required this.rawMatch,
  });

  /// Canonical display form, e.g. "F-ADF-HRM-015" — sequence left-padded
  /// to 3 digits (how BISU actually prints it), and stored as the
  /// document's matched code so it reads the same way on screen as it
  /// does on the physical form's footer.
  String get canonical {
    final seq = sequence.length < 3 ? sequence.padLeft(3, '0') : sequence;
    return '$docType-$cluster-$division-$seq';
  }

  /// True if [other] refers to the SAME form, compared segment-by-
  /// segment (not raw string equality) so formatting differences don't
  /// cause a false miss — a DCO-typed form_code with no leading zero
  /// ("15" vs "015"), an extra space, or an en-dash instead of a
  /// hyphen still matches.
  bool sameForm(ParsedDocumentCode other) {
    return docType.toUpperCase() == other.docType.toUpperCase() &&
        cluster.toUpperCase() == other.cluster.toUpperCase() &&
        division.toUpperCase() == other.division.toUpperCase() &&
        int.tryParse(sequence) == int.tryParse(other.sequence);
  }

  @override
  String toString() => canonical;
}

class DocumentCodeParser {
  DocumentCodeParser._();

  // ----------------------------------------------------------------
  // DEFAULTS — the original hardcoded set. Used to seed the live maps
  // below and as the fallback whenever loadFromSupabase() hasn't
  // succeeded yet (cold start before the first load completes, or no
  // internet at all). Never mutated.
  // ----------------------------------------------------------------

  static const Map<String, String> _defaultDocTypeNames = {
    'F': 'Forms',
    'SP': 'System Procedures',
    'M': 'Manuals',
  };

  static const Map<String, String> _defaultClusterToRuleLabel = {
    'ADF': 'Administration and Finance',
    'SAS': 'Student Affairs and Services',
    'RIE': 'Research, Innovation and Extension',
    'AQA': 'Academic Affairs',
  };

  static const Map<String, String> _defaultClusterNames = {
    'ADF': 'Admin and Finance',
    'SAS': 'Student Affairs and Services',
    'RIE': 'Research, Innovation and Extension',
    'AQA': 'Academics and Quality Assurance',
  };

  static const Map<String, String> _defaultDivisionNames = {
    'ADF:PDMO': 'Project Development and Management',
    'ADF:HRM': 'Human Resource Management',
    'ADF:FIN': 'Finance Management',
    'ADF:SPM': 'Supply and Property Management',
    'ADF:PRO': 'Procurement',
    'ADF:PBS': 'Production and Business Services',
    'ADF:DRM': 'Disaster Risk Reduction and Management',
    'ADF:GES': 'General Services',
    'ADF:DCO': 'Document Control',
    'ADF:REC': 'Records Management',
    'ADF:MIS': 'Management Information System',
    'ADF:SES': 'Security and Safety',
    'ADF:AUD': 'Audit',
    'ADF:GAD': 'Gender and Development',
    'ADF:PIO': 'Public Information Office',
    'ADF:ADM': 'Administrative Services',
    'ADF:PSF': 'Planning and Strategic Foresight',
    'SAS:ADS': 'Admission',
    'SAS:GDC': 'Guidance and Counseling Services',
    'SAS:SDS': 'Students Development Services',
    'SAS:REG': 'Registration Services',
    'SAS:HWS': 'Health and Wellness Services',
    'SAS:LRC': 'Learning Resource Center',
    'SAS:ALU': 'Alumni Relations',
    'RIE:RES': 'Research',
    'RIE:EXT': 'Extension',
    'RIE:ITS': 'Innovation and Technology Support',
    'RIE:PUB': 'Publication',
    'RIE:DMA': 'Data Management and Analytics',
    'RIE:FAB': 'Fabrication Laboratory (FABLAB)',
    'AQA:INS': 'Instruction',
    'AQA:IMD': 'Instructional Material Development Center',
    'AQA:LMS': 'Learning Management System',
    'AQA:QAS': 'Quality Assurance',
    'AQA:IRL': 'International Relations',
    'AQA:CSF': 'Customer Satisfaction Feedback',
  };

  // ----------------------------------------------------------------
  // LIVE STATE — starts as a copy of the defaults, wholesale-replaced
  // once loadFromSupabase() succeeds. Public fields kept as plain Maps
  // (not const) so existing callers (classification_rules.dart,
  // scanner_screen.dart) that already read docTypeNames / clusterNames /
  // clusterToRuleLabel keep working unchanged.
  // ----------------------------------------------------------------

  static Map<String, String> docTypeNames = Map.of(_defaultDocTypeNames);
  static Map<String, String> clusterToRuleLabel =
      Map.of(_defaultClusterToRuleLabel);
  static Map<String, String> clusterNames = Map.of(_defaultClusterNames);
  static Map<String, String> _divisionNames = Map.of(_defaultDivisionNames);

  /// Cluster code -> categories.id, set only for clusters an admin
  /// linked directly to a real office from the Manage Document Codes
  /// screen. Checked BEFORE clusterToRuleLabel in categoryIdFor() below
  /// — an explicit link always wins over a name guess.
  static Map<String, String> _clusterCategoryIds = {};

  /// True once loadFromSupabase() has completed successfully at least
  /// once this app run — lets a screen show "using default codes,
  /// reconnect to load your latest additions" if it's still false.
  static bool isLoaded = false;

  static RegExp _pattern =
      _buildPattern(_defaultDocTypeNames.keys, _defaultClusterToRuleLabel.keys);

  static RegExp _buildPattern(
      Iterable<String> docTypes, Iterable<String> clusters) {
    // Longest-first so e.g. "SP" isn't shadowed by a shorter overlapping
    // alternative when new doc types are added later.
    final dtList = docTypes.toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    final clList = clusters.toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    final dt = dtList.map(RegExp.escape).join('|');
    final cl = clList.map(RegExp.escape).join('|');
    // Separator between segments used to REQUIRE an actual dash
    // (hyphen/en-dash/em-dash), with only the surrounding whitespace
    // being flexible. In practice, phone-camera OCR of a tiny printed
    // footer code is not that reliable about dashes specifically — the
    // same physical code has been read back as "F-ADF-HRM-015" in one
    // scan and "FADF.HRM-015" in another (a dash dropped entirely
    // between the doc type and cluster, and a period substituted
    // between the cluster and division). A doc type is matched from a
    // fixed, known list (F/SP/M/...) and a cluster from another fixed
    // list (ADF/SAS/...), so there's no real ambiguity even when they
    // run directly into the next segment with no punctuation at all —
    // only the free-form division/sequence boundary relies on
    // letters-vs-digits to tell segments apart, which still works with
    // no separator present. So the separator is now "zero or more of
    // any punctuation/whitespace commonly confused by OCR" instead of
    // "exactly one dash", which lets both of the real-world variants
    // above (and anything in between) parse to the same code.
    const sep = '[\\s\\-\\u2013\\u2014.:_/]*';
    return RegExp(
      '\\b($dt)$sep($cl)$sep([A-Z]{2,6})$sep(\\d{2,4})\\b',
      caseSensitive: false,
    );
  }

  /// Loads doc types, clusters, and divisions from the `code_doc_types`,
  /// `code_clusters`, and `code_divisions` tables (see
  /// document_codes_migration.sql), replacing the in-memory maps above
  /// and rebuilding the match pattern so newly-added codes are
  /// recognized immediately.
  ///
  /// Call once, early — right after Supabase.initialize() in main.dart —
  /// so classification always uses the latest codes. Safe to call again
  /// any time (e.g. right after the Manage Document Codes screen saves
  /// an edit) to pick up the change without restarting the app.
  ///
  /// On ANY failure — offline, migration not run yet, RLS blocking the
  /// read — this silently keeps whatever was already loaded (the
  /// hardcoded defaults on a first cold start) instead of throwing, so
  /// classification never breaks; it just falls back to slightly
  /// stale/default data.
  static Future<void> loadFromSupabase(SupabaseClient supabase) async {
    try {
      final results = await Future.wait([
        supabase.from('code_doc_types').select(),
        supabase.from('code_clusters').select(),
        supabase.from('code_divisions').select(),
      ]);
      final docTypeRows = List<Map<String, dynamic>>.from(results[0]);
      final clusterRows = List<Map<String, dynamic>>.from(results[1]);
      final divisionRows = List<Map<String, dynamic>>.from(results[2]);

      // Empty doc types or clusters most likely means the migration
      // hasn't been run in this Supabase project yet — keep the
      // defaults rather than wiping recognition down to nothing.
      if (docTypeRows.isEmpty || clusterRows.isEmpty) return;

      final newDocTypeNames = <String, String>{};
      for (final row in docTypeRows) {
        final code = (row['code'] ?? '').toString().trim().toUpperCase();
        if (code.isEmpty) continue;
        newDocTypeNames[code] = (row['name'] ?? code).toString();
      }

      final newClusterToRuleLabel = <String, String>{};
      final newClusterNames = <String, String>{};
      final newClusterCategoryIds = <String, String>{};
      for (final row in clusterRows) {
        final code = (row['code'] ?? '').toString().trim().toUpperCase();
        if (code.isEmpty) continue;
        newClusterNames[code] = (row['name'] ?? code).toString();
        final label = (row['rule_label'] ?? '').toString().trim();
        if (label.isNotEmpty) newClusterToRuleLabel[code] = label;
        final catId = row['category_id']?.toString();
        if (catId != null && catId.isNotEmpty) {
          newClusterCategoryIds[code] = catId;
        }
      }

      final newDivisionNames = <String, String>{};
      for (final row in divisionRows) {
        final cluster =
            (row['cluster_code'] ?? '').toString().trim().toUpperCase();
        final code = (row['code'] ?? '').toString().trim().toUpperCase();
        if (cluster.isEmpty || code.isEmpty) continue;
        newDivisionNames['$cluster:$code'] = (row['name'] ?? code).toString();
      }

      docTypeNames = newDocTypeNames;
      clusterToRuleLabel = newClusterToRuleLabel;
      clusterNames = newClusterNames;
      _divisionNames = newDivisionNames;
      _clusterCategoryIds = newClusterCategoryIds;
      _pattern = _buildPattern(newDocTypeNames.keys, newClusterNames.keys);
      isLoaded = true;
    } catch (_) {
      // Offline, table missing, RLS denial, or anything else — keep
      // using whatever was already loaded (defaults on first run).
    }
  }

  static String? divisionName(String cluster, String division) =>
      _divisionNames['${cluster.toUpperCase()}:${division.toUpperCase()}'];

  /// Resolves [code]'s cluster/division to a category id from
  /// [categories]. Tries three signals, in order from MOST to LEAST
  /// specific:
  ///
  /// 1. The DIVISION itself — e.g. "F-ADF-DCO-004"'s division code
  ///    "DCO", or its full name "Document Control" — matched against a
  ///    category. Some campuses (e.g. BISU Balilihan) name their real
  ///    offices/categories after the specific division printed on the
  ///    form's footer (a category literally named "DCO") rather than
  ///    the broader 4-cluster grouping, so without this step a form
  ///    could carry an exact, correctly-registered footer code and
  ///    still fail to resolve an office at all. Checked BEFORE the
  ///    cluster-level direct link below deliberately: a cluster like
  ///    "ADF" covers many real offices (DCO, HRM, FIN, PRO, ...), so a
  ///    single admin-set cluster->category link can only ever be
  ///    "right" for one of them — the division match is what's actually
  ///    specific to the form in hand, and must win whenever it resolves.
  /// 2. A DIRECT cluster link (an admin explicitly chose ONE office for
  ///    this whole cluster in Manage Document Codes) — only reached
  ///    when no per-division match exists, e.g. a campus whose
  ///    categories genuinely are just the 4 broad clusters.
  /// 3. The CLUSTER's broad rule label (e.g. "Administration and
  ///    Finance") — the original behavior, kept as the last resort.
  ///
  /// The [matchCategoryId] function is injected rather than imported
  /// directly, to avoid a circular import between this file and
  /// classification_rules.dart (which imports this file).
  static String? categoryIdFor(
    ParsedDocumentCode code,
    List<Map<String, dynamic>> categories,
    String? Function(String? label, List<Map<String, dynamic>> categories)
        matchCategoryId,
  ) {
    // Division code match is intentionally EXACT (not the fuzzy
    // contains-either-way fallback matchCategoryId also does) — a bare
    // 2-3 letter code like "REC" or "GES" would otherwise risk
    // accidentally matching an unrelated category whose name merely
    // contains those letters (e.g. "REC" inside "Records" is fine, but
    // also inside an unrelated "Recreation").
    for (final cat in categories) {
      final name = (cat['name'] ?? '').toString().trim().toLowerCase();
      if (name.isNotEmpty && name == code.division.toLowerCase()) {
        return cat['id'] as String?;
      }
    }

    // Division's full name (e.g. "Document Control") can safely use the
    // normal fuzzy match — it's a full descriptive name, same risk
    // profile as the cluster label match below.
    final divisionFullName = divisionName(code.cluster, code.division);
    if (divisionFullName != null) {
      final byDivisionName = matchCategoryId(divisionFullName, categories);
      if (byDivisionName != null) return byDivisionName;
    }

    final directId = _clusterCategoryIds[code.cluster];
    if (directId != null &&
        categories.any((cat) => cat['id']?.toString() == directId)) {
      return directId;
    }

    final label = clusterToRuleLabel[code.cluster];
    return matchCategoryId(label, categories);
  }

  /// Finds the template (if any) among [templates] whose stored
  /// `form_code` refers to the SAME form as [code] (see
  /// ParsedDocumentCode.sameForm) — this is the exact-match stage of
  /// classification: once a code is read off the page, it's matched
  /// directly against the DCO's own catalogued form codes instead of
  /// re-guessing from keywords.
  static Map<String, dynamic>? templateFor(
      ParsedDocumentCode code, List<Map<String, dynamic>> templates) {
    // Tier 1 — exact, structured match: the template's OWN stored
    // form_code also parses cleanly as a full 4-segment code, and every
    // segment agrees. This is the precise, intended path.
    for (final tpl in templates) {
      final raw = (tpl['form_code'] ?? '').toString().trim();
      if (raw.isEmpty) continue;
      final tplCode = parse(raw);
      if (tplCode != null && tplCode.sameForm(code)) return tpl;
    }
    // Tier 2 — loose fallback: a template whose form_code was typed in
    // some other shorthand (e.g. just "ADF-HRM", with no doc-type
    // prefix or sequence number) never parses as a full code, so tier 1
    // can never match it even though it clearly IS meant to refer to
    // this division's forms. Compare the cluster+division segments only
    // — stripped to bare letters/digits so punctuation differences
    // don't matter — and accept it if one contains the other.
    //
    // Only reached for templates whose own form_code DOESN'T parse as a
    // full code — `parse(raw) != null` below skips any template that
    // DOES have a complete, well-formed code of its own (e.g.
    // "F-ADF-HRM-074"), because tier 1 above has already given that
    // template a definitive, sequence-aware verdict (match or no
    // match). Without this guard, a fully-formed but DIFFERENT form in
    // the same division (074) would satisfy this same cluster+division
    // substring check and get wrongly picked over the form actually
    // being scanned (015) — which is exactly what happened in testing:
    // the Certificate of No Pending Administrative Charges (074) kept
    // getting matched instead of the real target form.
    //
    // Also: if MORE THAN ONE template's shorthand code matches, that's
    // genuinely ambiguous (two incomplete codes can't be told apart) —
    // return null rather than guessing one of them.
    final normalizedTarget = '${code.cluster}${code.division}'.toUpperCase();
    Map<String, dynamic>? looseMatch;
    for (final tpl in templates) {
      final raw = (tpl['form_code'] ?? '').toString().trim();
      if (raw.isEmpty) continue;
      if (parse(raw) != null) continue;
      final normalizedRaw =
          raw.replaceAll(RegExp(r'[^A-Za-z0-9]'), '').toUpperCase();
      // Require at least 4 characters so a near-empty/garbage form_code
      // (a stray "F", a single letter) can't match by accident — the
      // cluster+division combo being matched against is always at
      // least 4 letters itself (e.g. "ADF"+"HRM").
      if (normalizedRaw.length < 4) continue;
      if (normalizedRaw.contains(normalizedTarget) ||
          normalizedTarget.contains(normalizedRaw)) {
        if (looseMatch != null) return null;
        looseMatch = tpl;
      }
    }
    return looseMatch;
  }

  /// Scans [text] for a footer code and returns the FIRST match found,
  /// or null if none is present. Only the first match is used
  /// deliberately — a document should carry exactly one control code,
  /// printed once in its footer; if OCR happens to also pick up a
  /// second code-shaped string elsewhere on the page, the one nearest
  /// the top of the recognized text is the one actually meant.
  static ParsedDocumentCode? parse(String text) {
    if (text.trim().isEmpty) return null;
    final match = _pattern.firstMatch(text);
    if (match == null) return null;
    return ParsedDocumentCode(
      docType: match.group(1)!.toUpperCase(),
      cluster: match.group(2)!.toUpperCase(),
      division: match.group(3)!.toUpperCase(),
      sequence: match.group(4)!,
      rawMatch: match.group(0)!,
    );
  }
}
