import 'document_code_parser.dart';

/// The outcome of [ClassificationRules.classifyDocument] — carries not
/// just the resolved ids but HOW they were resolved, so the screen that
/// called it can tell the uploader "matched by document code" (a
/// near-certain match) apart from "matched by keywords" (a suggestion
/// to double check), instead of presenting both with the same
/// confidence.
class ClassificationResult {
  final String? categoryId;
  final String? templateId;

  /// 'code' — matched from a printed BISU footer code · 'keywords' —
  /// matched by the original keyword ruleset · 'none' — nothing matched
  /// (document stays uncategorized for manual classification).
  final String source;

  /// The canonical footer code (e.g. "F-ADF-HRM-015"), set only when
  /// source == 'code'.
  final String? matchedCode;

  /// The division's full name (e.g. "Human Resource Management"), set
  /// only when source == 'code' and that division is known.
  final String? divisionLabel;

  /// The matched office/category label, regardless of source.
  final String? label;

  /// Which keywords triggered the match, set only when source ==
  /// 'keywords' — this is what keeps keyword classification
  /// explainable rather than a black box.
  final List<String> matchedKeywords;

  const ClassificationResult({
    this.categoryId,
    this.templateId,
    required this.source,
    this.matchedCode,
    this.divisionLabel,
    this.label,
    this.matchedKeywords = const [],
  });

  bool get matched => categoryId != null;
  bool get isCodeMatch => source == 'code';
}

/// A small, transparent rule-based document classifier.
///
/// This is deliberately a plain keyword ruleset — not a black-box model —
/// so it matches the project's "Rule-Based Document Classification"
/// design: each rule is a label with a list of trigger keywords, and
/// whichever label scores the most keyword matches wins.
///
/// This only *suggests* a category automatically. The Document Control
/// Officer (or whoever uploads/scans) can always pick a category
/// manually instead — auto-classification assists, it never removes
/// human control over the final decision.
///
/// Labels match BISU Balilihan Campus's real office structure (from the
/// campus organizational chart): the 4 major divisions under the
/// University President, plus the 3 colleges that sit under Academic
/// Affairs. Labels are matched against your actual Supabase
/// `categories` by name (case-insensitive, partial match allowed), so
/// this works as long as your categories are named to match (or
/// contain) these labels — e.g. a category literally named
/// "Administration and Finance", or "CCIS".
class ClassificationRules {
  ClassificationRules._();

  /// label -> keywords that indicate a document belongs to that label.
  static const Map<String, List<String>> rules = {
    // Personnel/HR, procurement, accounting/budget, records, ICT,
    // general services, safety — everything under the VP for
    // Administration and Finance.
    'Administration and Finance': [
      'memo',
      'memorandum',
      'circular',
      'resolution',
      'minutes',
      'meeting',
      'directive',
      'notice',
      'administrative order',
      'leave',
      'appointment',
      'personnel',
      '201 file',
      'performance',
      'appraisal',
      'daily time record',
      'dtr',
      'service record',
      'resignation',
      'employment contract',
      'human resource',
      'voucher',
      'payroll',
      'budget',
      'disbursement',
      'purchase order',
      'purchase request',
      'invoice',
      'receipt',
      'financial statement',
      'liquidation',
      'reimbursement',
      'cash advance',
      'procurement',
      'bid',
      'canvass',
      'supplier',
      'delivery receipt',
      'supply',
      'property',
      'inventory',
      'records',
      'general services',
      'security',
      'safety',
      'disaster risk',
      'gender and development',
      'contract',
      'moa',
      'memorandum of agreement',
      'affidavit',
    ],

    // Institution-wide academic matters that aren't specific to one
    // college — instruction, quality assurance, NSTP, learning
    // resources, registrar/enrollment records.
    'Academic Affairs': [
      'curriculum',
      'syllabus',
      'instruction',
      'quality assurance',
      'accreditation',
      'nstp',
      'national service training',
      'learning resource',
      'institutional material',
      'enrollment',
      'enrolment',
      'class list',
      'grades',
      'academic calendar',
      'faculty evaluation',
    ],

    // Research, extension programs, innovation/tech support, the
    // fabrication laboratory.
    'Research, Innovation and Extension': [
      'research',
      'extension',
      'innovation',
      'technology support',
      'fabrication',
      'laboratory',
      'study',
      'publication',
      'community service',
      'outreach',
      'capacity building',
      'training program',
    ],

    // Admissions, registration, scholarships, housing, guidance,
    // sports/culture, student org/government/publication, discipline,
    // health services — everything under Student Affairs and Services.
    'Student Affairs and Services': [
      'admission',
      'registration',
      'registrar',
      'scholarship',
      'financial assistance',
      'housing',
      'residential',
      'guidance',
      'counseling',
      'job placement',
      'sports',
      'culture and arts',
      'student government',
      'student organization',
      'student publication',
      'discipline',
      'multi-faith',
      'economic enterprise',
      'health services',
      'special needs',
      'student id',
      'clearance',
    ],

    // College of Computing and Information Sciences.
    'CCIS': [
      'computing',
      'information sciences',
      'information technology',
      'information systems',
      'software',
      'programming',
      'capstone',
      'thesis',
    ],

    // College of Technology and Allied Sciences.
    'CTAS': [
      'technology and allied sciences',
      'industrial technology',
      'technical education',
      'trade',
      'allied sciences',
    ],

    // College of Criminal Justice.
    'CCJ': [
      'criminal justice',
      'criminology',
      'law enforcement',
      'police',
      'forensic',
      'crime',
    ],
  };

  /// Scores [text] against every rule and returns the best-matching
  /// label, or null if nothing matched (the document should stay
  /// uncategorized, for the Document Control Officer to classify
  /// manually).
  static String? classify(String text) {
    if (text.trim().isEmpty) return null;
    final lower = text.toLowerCase();

    String? bestLabel;
    var bestScore = 0;

    rules.forEach((label, keywords) {
      var score = 0;
      for (final keyword in keywords) {
        if (lower.contains(keyword)) score++;
      }
      if (score > bestScore) {
        bestScore = score;
        bestLabel = label;
      }
    });

    return bestScore > 0 ? bestLabel : null;
  }

  /// Which of [label]'s own keywords actually appear in [text] — used
  /// to show (or pre-fill) exactly why a document was classified into
  /// [label], instead of just asserting it. This is what makes the
  /// classification explainable: the DCO can see the literal matched
  /// words, not a black-box score.
  static List<String> matchedKeywords(String text, String? label) {
    if (label == null) return const [];
    final keywords = rules[label];
    if (keywords == null) return const [];
    final lower = text.toLowerCase();
    return keywords.where((k) => lower.contains(k)).toList();
  }

  /// Finds the id of the category (from [categories], each expected to
  /// have 'id' and 'name') whose name best matches [label] — an exact
  /// name match first, then a partial match either direction (so a
  /// rule label of "Academic Affairs" also matches a real category
  /// named just "Academics", for example).
  static String? matchCategoryId(
      String? label, List<Map<String, dynamic>> categories) {
    if (label == null) return null;
    final target = label.toLowerCase();

    for (final cat in categories) {
      final name = (cat['name'] ?? '').toString().toLowerCase();
      if (name == target) return cat['id'] as String?;
    }
    for (final cat in categories) {
      final name = (cat['name'] ?? '').toString().toLowerCase();
      if (name.isNotEmpty && (name.contains(target) || target.contains(name))) {
        return cat['id'] as String?;
      }
    }
    return null;
  }

  /// Convenience: classify [text] and immediately resolve it to a real
  /// category id from [categories]. Returns null if no rule matched or
  /// no matching category exists yet.
  static String? suggestCategoryId(
      String text, List<Map<String, dynamic>> categories) {
    return matchCategoryId(classify(text), categories);
  }

  /// The second stage of classification, used once the OFFICE is
  /// already known (an Admin/Staff account tied to one office, or the
  /// office the DCO picked) and doesn't need to be guessed anymore.
  /// This stage answers a narrower question: which of that office's
  /// DCO-defined document TEMPLATES does this upload match?
  ///
  /// Templates are rules too — just DCO-authored per office instead of
  /// hardcoded above — so this stays rule-based, not AI: each template
  /// carries a comma-separated `keywords` string, and whichever
  /// template scores the most keyword matches against [text] wins. A
  /// matched template can also carry its own `retention_years`,
  /// overriding the office's default — this is what lets classification
  /// feed directly into retention, not just filing.
  ///
  /// [templates] should already be scoped to one office (only that
  /// office's templates passed in) — this method doesn't filter by
  /// category itself. Returns null if nothing matched, in which case
  /// the document simply has no detected type yet (still filed to the
  /// right office, just untyped) until the DCO assigns one manually.
  static String? suggestTemplateId(
      String text, List<Map<String, dynamic>> templates) {
    if (text.trim().isEmpty || templates.isEmpty) return null;
    final lower = text.toLowerCase();

    String? bestId;
    var bestScore = 0;

    for (final tpl in templates) {
      final keywordsRaw = (tpl['keywords'] ?? '').toString();
      if (keywordsRaw.trim().isEmpty) continue;
      final keywords = keywordsRaw
          .split(',')
          .map((k) => k.trim().toLowerCase())
          .where((k) => k.isNotEmpty);
      var score = 0;
      for (final keyword in keywords) {
        if (lower.contains(keyword)) score++;
      }
      if (score > bestScore) {
        bestScore = score;
        bestId = tpl['id']?.toString();
      }
    }

    return bestScore > 0 ? bestId : null;
  }

  /// The full classification pipeline, footer-code-first:
  ///
  /// 1. Look for a printed BISU footer code (e.g. "F-ADF-HRM-015")
  ///    anywhere in [text]. BISU's own forms, system procedures, and
  ///    manuals already carry one, and the full code is matched
  ///    directly against [allTemplates]' own `form_code` field to look
  ///    for an EXACT, DCO-registered template — [allTemplates] is
  ///    deliberately NOT scoped to one office, since an exact code
  ///    match is safe to search for across every office's templates.
  ///
  ///    If an exact template is found AND it has its own `category_id`,
  ///    THAT category wins — this is more specific than just guessing
  ///    from the division/cluster segment, and it's what makes offices
  ///    that share a division code work correctly: BISU Balilihan's 3
  ///    colleges (CCIS/CTAS/CCJ) don't print their own division code at
  ///    all — their forms carry the shared "Instruction" (INS) division
  ///    like any other Academic Affairs form — so the only thing that
  ///    tells a CCIS form apart from a plain Instruction form is which
  ///    category its own template was registered under in Manage
  ///    Templates. Without this step, every college's scanned document
  ///    would silently misfile into the generic "Instruction" category
  ///    instead of the college's own.
  ///
  ///    Only when no exact template match exists (or it has no category
  ///    of its own) does the cluster segment's own division/cluster-name
  ///    guess (via [DocumentCodeParser.categoryIdFor]) get used instead —
  ///    still needed for a code that HAS been catalogued as a division
  ///    but has no specific template registered for that exact form yet.
  ///
  /// 2. If no code is found at all (or nothing above resolves a real
  ///    category — e.g. categories were renamed), fall back to the
  ///    original keyword matching this system used before: [classify]
  ///    resolves the office/category, and [suggestTemplateId] resolves
  ///    the template from [officeTemplates] — which, unlike
  ///    [allTemplates], SHOULD already be scoped to the resolved
  ///    office, exactly as callers did before this method existed.
  ///    This fallback is what keeps documents with no printed code
  ///    (informal letters, undocumented memos) working.
  static ClassificationResult classifyDocument(
    String text,
    List<Map<String, dynamic>> categories, {
    List<Map<String, dynamic>> allTemplates = const [],
    List<Map<String, dynamic>> officeTemplates = const [],
  }) {
    final parsed = DocumentCodeParser.parse(text);
    if (parsed != null) {
      final matchedTemplate =
          DocumentCodeParser.templateFor(parsed, allTemplates);
      final templateCategoryId = matchedTemplate?['category_id']?.toString();
      final templateCategoryValid = templateCategoryId != null &&
          templateCategoryId.isNotEmpty &&
          categories.any((c) => c['id']?.toString() == templateCategoryId);

      final categoryId = templateCategoryValid
          ? templateCategoryId
          : DocumentCodeParser.categoryIdFor(
              parsed, categories, matchCategoryId);

      if (categoryId != null) {
        return ClassificationResult(
          categoryId: categoryId,
          templateId: matchedTemplate?['id']?.toString(),
          source: 'code',
          matchedCode: parsed.canonical,
          divisionLabel:
              DocumentCodeParser.divisionName(parsed.cluster, parsed.division),
          label: DocumentCodeParser.clusterToRuleLabel[parsed.cluster],
        );
      }
      // A code was found but nothing above resolved any existing
      // category — fall through to keywords rather than giving up.
    }

    final label = classify(text);
    final categoryId = matchCategoryId(label, categories);
    final matched = matchedKeywords(text, label);
    final templateId = (categoryId != null && officeTemplates.isNotEmpty)
        ? suggestTemplateId(text, officeTemplates)
        : null;
    return ClassificationResult(
      categoryId: categoryId,
      templateId: templateId,
      source: categoryId != null ? 'keywords' : 'none',
      label: label,
      matchedKeywords: matched,
    );
  }
}
