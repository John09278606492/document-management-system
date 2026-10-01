import 'package:flutter/material.dart';

/// Shared cluster-grouping data and helpers for BISU Balilihan's 4 real
/// clusters (the broad VP-level divisions every office reports up
/// through). Used by both the Office Categories screen (Super Admin's
/// management view) and the Offices/Documents screen (the DCO's
/// browse-by-office view) so every office groups the same way, in the
/// same order, and reads with the same colors and icons no matter which
/// screen it's shown from.
class OfficeClusters {
  OfficeClusters._();

  /// The 4 real BISU Balilihan clusters, in the fixed display order the
  /// user asked for. Used both as the fallback display name for a
  /// cluster before any `code_clusters` row exists for it, and as the
  /// section order for every grouped office list in the app.
  static const List<Map<String, String>> clusterOrder = [
    {'code': 'ADF', 'name': 'Administration and Finance'},
    {'code': 'AQA', 'name': 'Academic Affairs'},
    {'code': 'RIE', 'name': 'Research, Innovation and Extension'},
    {'code': 'SAS', 'name': 'Student Affairs and Services'},
  ];

  /// The complete, real BISU Balilihan office/division list — the exact
  /// same divisions and colleges printed on real footer codes (see
  /// document_code_parser.dart's own division table). Seeded categories
  /// are named by their bare CODE ("HRM", not "Human Resource
  /// Management"), matching the "DCO"/"CCIS"/"CTAS"/"CCJ" naming already
  /// used in this system — that's also what lets footer-code
  /// classification match a scanned form to its office on the fastest,
  /// most exact path.
  ///
  /// Each entry's 'cluster' is which of the 4 clusters above it belongs
  /// under — this is what lets any screen group offices correctly
  /// without needing a database migration at all (see [officeClusterCode]
  /// and [clusterCodeOf] below).
  static const List<Map<String, String>> officeSeed = [
    // Administration and Finance
    {'code': 'PDMO', 'name': 'Project Development and Management', 'cluster': 'ADF'},
    {'code': 'HRM', 'name': 'Human Resource Management', 'cluster': 'ADF'},
    {'code': 'FIN', 'name': 'Finance Management', 'cluster': 'ADF'},
    {'code': 'SPM', 'name': 'Supply and Property Management', 'cluster': 'ADF'},
    {'code': 'PRO', 'name': 'Procurement', 'cluster': 'ADF'},
    {'code': 'PBS', 'name': 'Production and Business Services', 'cluster': 'ADF'},
    {'code': 'DRM', 'name': 'Disaster Risk Reduction and Management', 'cluster': 'ADF'},
    {'code': 'GES', 'name': 'General Services', 'cluster': 'ADF'},
    {'code': 'DCO', 'name': 'Document Control', 'cluster': 'ADF'},
    {'code': 'REC', 'name': 'Records Management', 'cluster': 'ADF'},
    {'code': 'MIS', 'name': 'Management Information System', 'cluster': 'ADF'},
    {'code': 'SES', 'name': 'Security and Safety', 'cluster': 'ADF'},
    {'code': 'GAD', 'name': 'Gender and Development', 'cluster': 'ADF'},
    {'code': 'ADM', 'name': 'Administrative Services', 'cluster': 'ADF'},
    {'code': 'PSF', 'name': 'Planning and Strategic Foresight', 'cluster': 'ADF'},
    // Student Affairs and Services
    {'code': 'ADS', 'name': 'Admission', 'cluster': 'SAS'},
    {'code': 'GDC', 'name': 'Guidance and Counseling Services', 'cluster': 'SAS'},
    {'code': 'SDS', 'name': 'Students Development Services', 'cluster': 'SAS'},
    {'code': 'REG', 'name': 'Registration Services', 'cluster': 'SAS'},
    {'code': 'HWS', 'name': 'Health and Wellness Services', 'cluster': 'SAS'},
    {'code': 'LRC', 'name': 'Learning Resource Center', 'cluster': 'SAS'},
    {'code': 'ALU', 'name': 'Alumni Relations', 'cluster': 'SAS'},
    // Research, Innovation and Extension
    {'code': 'RES', 'name': 'Research', 'cluster': 'RIE'},
    {'code': 'EXT', 'name': 'Extension', 'cluster': 'RIE'},
    {'code': 'ITS', 'name': 'Innovation and Technology Support', 'cluster': 'RIE'},
    {'code': 'PUB', 'name': 'Publication', 'cluster': 'RIE'},
    {'code': 'DMA', 'name': 'Data Management and Analytics', 'cluster': 'RIE'},
    {'code': 'FAB', 'name': 'Fabrication Laboratory (FABLAB)', 'cluster': 'RIE'},
    // Academic Affairs
    {'code': 'INS', 'name': 'Instruction', 'cluster': 'AQA'},
    {'code': 'IMD', 'name': 'Instructional Material Development Center', 'cluster': 'AQA'},
    {'code': 'LMS', 'name': 'Learning Management System', 'cluster': 'AQA'},
    {'code': 'QAS', 'name': 'Quality Assurance', 'cluster': 'AQA'},
    {'code': 'IRL', 'name': 'International Relations', 'cluster': 'AQA'},
    {'code': 'CSF', 'name': 'Customer Satisfaction Feedback', 'cluster': 'AQA'},
    // Colleges (report up through Academic Affairs)
    {'code': 'CCIS', 'name': 'College of Computing and Information Sciences', 'cluster': 'AQA'},
    {'code': 'CTAS', 'name': 'College of Technology and Allied Sciences', 'cluster': 'AQA'},
    {'code': 'CCJ', 'name': 'College of Criminal Justice', 'cluster': 'AQA'},
  ];

  /// Bare office code -> its cluster code, derived once from [officeSeed]
  /// above. This is what makes every seeded office group correctly under
  /// its cluster with ZERO database migration required — a category
  /// named "DCO" is recognized as Administration and Finance purely from
  /// this static map. A category's own `cluster_code` column (if the
  /// optional migration has been run) always takes priority over this
  /// fallback — see [clusterCodeOf].
  static final Map<String, String> officeClusterCode = {
    for (final o in officeSeed) o['code']!: o['cluster']!,
  };

  /// Which cluster a category belongs under. A category's own explicit
  /// `cluster_code` (only settable once the optional migration has been
  /// run) always wins; otherwise falls back to the static code->cluster
  /// map derived from the official office seed list, so every default
  /// BISU office groups correctly with no migration at all. Returns null
  /// for a custom category that matches neither.
  static String? clusterCodeOf(Map<String, dynamic> cat) {
    final explicit =
        (cat['cluster_code'] ?? '').toString().trim().toUpperCase();
    if (explicit.isNotEmpty) return explicit;
    final code = (cat['name'] ?? '').toString().trim().toUpperCase();
    return officeClusterCode[code];
  }

  /// Groups a flat list of category rows by their cluster code (see
  /// [clusterCodeOf]), with anything that doesn't resolve to one of the
  /// 4 real clusters bucketed under 'OTHER'.
  static Map<String, List<Map<String, dynamic>>> groupByCluster(
      List<Map<String, dynamic>> categories) {
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final cat in categories) {
      final code = clusterCodeOf(cat) ?? 'OTHER';
      groups.putIfAbsent(code, () => []).add(cat);
    }
    return groups;
  }

  /// The complete, spelled-out name for a category/office, for showing
  /// to a person — e.g. "PDMO" -> "Project Development and Management",
  /// "CCIS" -> "College of Computing and Information Sciences". Looks up
  /// [officeSeed] by its bare CODE (case-insensitive) and returns that
  /// entry's full 'name'; anything not found (a custom office, or a
  /// cluster name that's already spelled out) is returned unchanged.
  ///
  /// This ONLY affects what text is shown. The category's stored `name`
  /// column keeps holding the bare code ("PDMO") everywhere else — that's
  /// still what scanning/classification matches a document's footer code
  /// against (see officeSeed's doc comment) and still what colorFor(),
  /// iconFor() and DepartmentLogos.avatar() key on, so ALWAYS pass those
  /// three the raw code, and reserve displayName() for Text widgets only.
  static String displayName(String? nameOrCode) {
    if (nameOrCode == null || nameOrCode.trim().isEmpty) {
      return nameOrCode ?? '';
    }
    final code = nameOrCode.trim().toUpperCase();
    final match = officeSeed.firstWhere(
      (o) => o['code'] == code,
      orElse: () => const {},
    );
    return match['name'] ?? nameOrCode;
  }

  /// The static fallback display name for a cluster code (used until a
  /// `code_clusters` row overrides it, or when that table isn't
  /// reachable at all).
  static String clusterFallbackName(String code) {
    final match = clusterOrder.firstWhere(
      (c) => c['code'] == code,
      orElse: () => const {'name': 'Other Offices'},
    );
    return match['name']!;
  }

  /// Same office/cluster -> color mapping used everywhere in the app
  /// (Categories, Offices/Documents, Templates, Upload, Scanner, Manage
  /// Users) so an office or cluster reads as the same color no matter
  /// which screen you're looking at it from. Anything outside the real
  /// BISU Balilihan list (a custom category someone adds later) falls
  /// back to a neutral blue-grey instead of a rotating color, since it
  /// isn't one of the branded offices.
  static Color colorFor(String? name) {
    switch (name) {
      case 'Administration and Finance':
        return const Color(0xFF003087);
      case 'Academic Affairs':
        return const Color(0xFFE65100);
      case 'Research, Innovation and Extension':
        return const Color(0xFF6A1B9A);
      case 'Student Affairs and Services':
        return const Color(0xFF00838F);
      case 'CCIS':
        return const Color(0xFF1565C0);
      case 'CTAS':
        return const Color(0xFF1B7A3E);
      case 'CCJ':
        return const Color(0xFF8B0000);
      default:
        return const Color(0xFF546E7A);
    }
  }

  /// Icon shown behind a cluster's or office's logo (until one is
  /// uploaded) or as its fallback if the logo fails to load — one
  /// consistent icon per cluster/office, matching the icon language used
  /// everywhere else in the app.
  static IconData iconFor(String? name) {
    switch (name) {
      case 'Administration and Finance':
        return Icons.admin_panel_settings_rounded;
      case 'Academic Affairs':
        return Icons.school_rounded;
      case 'Research, Innovation and Extension':
        return Icons.science_rounded;
      case 'Student Affairs and Services':
        return Icons.groups_rounded;
      case 'CCIS':
        return Icons.computer_rounded;
      case 'CTAS':
        return Icons.engineering_rounded;
      case 'CCJ':
        return Icons.gavel_rounded;
      default:
        return Icons.folder_rounded;
    }
  }

  /// A subtle diagonal gradient (lighter top-left -> deeper bottom-right)
  /// derived from a single cluster/office color, used to give each
  /// cluster's header banner some depth instead of a flat fill — shared
  /// so every cluster banner in the app (Office Categories, the DCO's
  /// Offices/Documents screen) is shaded the exact same way.
  static List<Color> gradientFor(Color base) => [
        Color.lerp(base, Colors.white, 0.12) ?? base,
        Color.lerp(base, Colors.black, 0.22) ?? base,
      ];
}
