import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'department_logos.dart';
import 'office_revision_detail_screen.dart';

/// The DCO's entry point into revision management: one dedicated card
/// per office (same "office hub" look as dco_offices_screen.dart, so it
/// feels like part of the same product) instead of a horizontal row of
/// filter chips. Each card shows how many document types that office
/// already has registered, or flags it in orange when it has none yet.
///
/// Tapping a card opens OfficeRevisionDetailScreen, where the DCO can
/// both correct an EXISTING document type's revision number AND
/// register a BRAND NEW document type — name, form code, keywords, and
/// its real starting revision — for a kind of document that has no
/// entry in the system yet. That second part matters: a document type
/// only feeds into auto-classification (see classification_rules.dart)
/// once it exists as a row with a form code/keywords, so "no rev yet"
/// really means "uploads and scans of this kind of document currently
/// can't be identified at all" — this is where that gets fixed.
class OfficeRevisionsScreen extends StatefulWidget {
  const OfficeRevisionsScreen({super.key});

  @override
  State<OfficeRevisionsScreen> createState() => _OfficeRevisionsScreenState();
}

class _OfficeRevisionsScreenState extends State<OfficeRevisionsScreen> {
  final supabase = Supabase.instance.client;
  List<Map<String, dynamic>> _categories = [];
  Map<String, int> _typeCountByCategory = {};
  bool isLoading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => isLoading = true);
    try {
      final results = await Future.wait([
        supabase.from('categories').select().order('name'),
        supabase.from('templates').select('category_id'),
      ]);
      final cats = List<Map<String, dynamic>>.from(results[0]);
      final templates = List<Map<String, dynamic>>.from(results[1]);

      final countByCat = <String, int>{};
      for (final tpl in templates) {
        final catId = tpl['category_id']?.toString();
        if (catId == null) continue;
        countByCat[catId] = (countByCat[catId] ?? 0) + 1;
      }

      if (!mounted) return;
      setState(() {
        _categories = cats;
        _typeCountByCategory = countByCat;
        isLoading = false;
      });
    } catch (e) {
      if (mounted) setState(() => isLoading = false);
    }
  }

  Color _colorFor(String categoryName) {
    switch (categoryName) {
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
        return Colors.grey;
    }
  }

  IconData _iconFor(String categoryName) {
    switch (categoryName) {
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF5F6FA),
      body: Column(
        children: [
          Container(
            decoration: const BoxDecoration(color: Color(0xFF003087)),
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(4, 0, 16, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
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
                                      fontSize: 10,
                                      color: Color(0xFFFFD700),
                                      fontWeight: FontWeight.w700)),
                              Text('Document Type Revisions',
                                  style: TextStyle(
                                      fontSize: 15,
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
                    Padding(
                      padding: const EdgeInsets.only(left: 48, right: 8),
                      child: Text(
                        'Tap an office to review its document types — correct '
                        'a revision to match real paper history, or register a '
                        'new type (with its own starting revision) so uploads '
                        'and scans of it can finally be identified.',
                        style: TextStyle(
                            fontSize: 11, color: Colors.white.withValues(alpha: 0.85)),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Container(
            height: 3,
            color: const Color(0xFFFFD700),
            width: double.infinity,
          ),
          Expanded(
            child: isLoading
                ? const Center(child: CircularProgressIndicator())
                : _categories.isEmpty
                    ? Center(
                        child: Text('No offices set up yet',
                            style: TextStyle(color: Colors.grey.shade400)),
                      )
                    : RefreshIndicator(
                        onRefresh: _load,
                        child: ListView.builder(
                          padding: const EdgeInsets.all(16),
                          itemCount: _categories.length,
                          itemBuilder: (context, index) {
                            final cat = _categories[index];
                            final catId = cat['id'] as String;
                            final catName =
                                (cat['name'] as String?) ?? 'Unnamed Office';
                            final color = _colorFor(catName);
                            final count = _typeCountByCategory[catId] ?? 0;
                            final logo = DepartmentLogos.avatar(catName, size: 36);

                            return GestureDetector(
                              onTap: () async {
                                await Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => OfficeRevisionDetailScreen(
                                      categoryId: catId,
                                      categoryName: catName,
                                      categoryColor: color,
                                    ),
                                  ),
                                );
                                _load();
                              },
                              child: Container(
                                margin: const EdgeInsets.only(bottom: 12),
                                padding: const EdgeInsets.all(14),
                                decoration: BoxDecoration(
                                  color: Colors.white,
                                  borderRadius: BorderRadius.circular(16),
                                  border: Border.all(
                                      color: color.withValues(alpha: 0.2)),
                                  boxShadow: [
                                    BoxShadow(
                                      color: Colors.grey.withValues(alpha: 0.08),
                                      blurRadius: 8,
                                      offset: const Offset(0, 3),
                                    ),
                                  ],
                                ),
                                child: Row(
                                  children: [
                                    Container(
                                      width: 48,
                                      height: 48,
                                      decoration: BoxDecoration(
                                        color: color.withValues(alpha: 0.1),
                                        borderRadius: BorderRadius.circular(14),
                                      ),
                                      child: Center(
                                        child: logo ??
                                            Icon(_iconFor(catName),
                                                color: color, size: 24),
                                      ),
                                    ),
                                    const SizedBox(width: 14),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(catName,
                                              style: const TextStyle(
                                                  fontWeight: FontWeight.bold,
                                                  fontSize: 14,
                                                  color: Color(0xFF1A1A1A)),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis),
                                          const SizedBox(height: 4),
                                          Row(
                                            children: [
                                              Icon(
                                                  count == 0
                                                      ? Icons
                                                          .error_outline_rounded
                                                      : Icons
                                                          .description_outlined,
                                                  size: 12,
                                                  color: count == 0
                                                      ? Colors.orange
                                                      : Colors.grey.shade500),
                                              const SizedBox(width: 4),
                                              Expanded(
                                                child: Text(
                                                  count == 0
                                                      ? 'No document types yet'
                                                      : '$count document type${count == 1 ? '' : 's'} registered',
                                                  style: TextStyle(
                                                    fontSize: 11,
                                                    color: count == 0
                                                        ? Colors.orange.shade800
                                                        : Colors.grey.shade600,
                                                    fontWeight: count == 0
                                                        ? FontWeight.w600
                                                        : FontWeight.normal,
                                                  ),
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Icon(Icons.chevron_right_rounded,
                                        color: Colors.grey.shade400),
                                  ],
                                ),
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
}
