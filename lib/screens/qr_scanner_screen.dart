import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'document_details_screen.dart';
import 'activity_logger.dart';
import 'document_code_parser.dart';
import 'classification_rules.dart';

class QRScannerScreen extends StatefulWidget {
  const QRScannerScreen({super.key});

  @override
  State<QRScannerScreen> createState() => _QRScannerScreenState();
}

class _QRScannerScreenState extends State<QRScannerScreen> {
  MobileScannerController cameraController = MobileScannerController();
  final supabase = Supabase.instance.client;

  // True the moment a barcode is detected, through however this scan
  // resolves (lookup in flight, matched, or errored) — the camera view
  // is replaced by _buildResultScreen() for all of that, same as before.
  bool isScanned = false;

  // True only while the scanned value is being checked against the
  // `documents` table (Test Case 10) — shown as a brief spinner so the
  // UI doesn't just freeze between "detected" and "matched"/"error".
  bool _isLookingUp = false;

  // Set when the scanned code doesn't match any saved document — e.g.
  // it's a QR code from something else entirely, or one for a document
  // that's since been deleted. Set, this blocks navigation to
  // DocumentDetailsScreen and shows an error instead (Test Case 10).
  // Null means either nothing scanned yet, or the last scan matched and
  // already navigated away.
  String? _errorMessage;

  // QRScreen (see qr_screen.dart) encodes a document's Supabase Storage
  // `file_url` directly into the QR image — not the document's id or
  // control number — so a "registered" code is one whose scanned value
  // matches some row's file_url exactly.
  Future<void> _lookupAndOpen(String scannedValue) async {
    try {
      final doc = await supabase
          .from('documents')
          .select()
          .eq('file_url', scannedValue)
          .maybeSingle();

      if (doc == null) {
        if (!mounted) return;
        setState(() {
          _isLookingUp = false;
          _errorMessage =
              'This QR code doesn\'t match any document in the system. It '
              'may be for a different app, or the document may have been '
              'deleted.';
        });
        return;
      }

      // Office lock: a scanned document only opens for the office it's
      // actually designated for, not for whoever happens to scan it.
      // The Document Control Officer (super_admin) oversees every
      // office, so this check is skipped for that role only.
      final me = await _fetchMyProfile();
      final myRole = me?['role']?.toString();
      if (myRole != 'super_admin') {
        final myCategoryId = me?['category_id']?.toString();
        final allowed =
            await _isDesignatedForMyOffice(doc, myCategoryId);
        if (!allowed) {
          if (!mounted) return;
          setState(() {
            _isLookingUp = false;
            _errorMessage =
                'This document is designated for a different office. '
                'Only that office\'s account can open it from this QR '
                'code.';
          });
          await ActivityLogger.log('Blocked QR scan — wrong office',
              documentId: doc['id']?.toString());
          return;
        }
      }

      String categoryName = 'Uncategorized';
      final categoryId = doc['category_id']?.toString();
      if (categoryId != null) {
        final category = await supabase
            .from('categories')
            .select('name')
            .eq('id', categoryId)
            .maybeSingle();
        if (category?['name'] != null) {
          categoryName = category!['name'].toString();
        }
      }

      if (!mounted) return;
      setState(() => _isLookingUp = false);

      await ActivityLogger.log('Viewed document via QR scan',
          documentId: doc['id']?.toString());

      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => DocumentDetailsScreen(
            doc: Map<String, dynamic>.from(doc),
            categoryName: categoryName,
            categoryColor: _colorForCategory(categoryName),
          ),
        ),
      );

      // Back from Document Details — ready to scan the next code.
      if (mounted) {
        setState(() {
          isScanned = false;
          _errorMessage = null;
        });
        cameraController.start();
      }
    } catch (e) {
      // Network/Supabase failure — this is "couldn't verify", not "not
      // registered", but either way it must not open Document Details
      // on a lookup we were never able to confirm.
      if (!mounted) return;
      setState(() {
        _isLookingUp = false;
        _errorMessage = 'Couldn\'t check this QR code: $e';
      });
    }
  }

  /// The logged-in user's own role and office, used to decide whether
  /// they're allowed to open a scanned document. Returns null if not
  /// signed in or the lookup fails — callers treat that the same as "no
  /// office", which the caller's own null-check handles safely.
  Future<Map<String, dynamic>?> _fetchMyProfile() async {
    final userId = supabase.auth.currentUser?.id;
    if (userId == null) return null;
    try {
      return await supabase
          .from('users')
          .select('role, category_id')
          .eq('id', userId)
          .maybeSingle();
    } catch (_) {
      return null;
    }
  }

  /// True if [doc] is designated for the office identified by
  /// [myCategoryId] — i.e. it's safe to let this scan open it.
  ///
  /// "Designated for" prefers the office printed right on the document
  /// itself: the footer code BISU already stamps on its own forms (e.g.
  /// "F-ADF-HRM-015" — see document_code_parser.dart), read off the page
  /// by OCR at scan/upload time and saved as this document's
  /// `form_code`. That's the office the paper itself claims to belong
  /// to, and it can't be changed after the fact just by re-filing the
  /// document under a different category. Only when there's no footer
  /// code to read (an informal memo with nothing printed on it) does
  /// this fall back to whichever category the document was filed under.
  ///
  /// A document currently routed to another office (`current_destination`
  /// — see AllDocumentsScreen's "Send to Office") also counts as
  /// designated for that destination, so the receiving office can still
  /// open it while it's in transit.
  ///
  /// A document with no footer code AND no filed category at all has
  /// nothing to check against, so it's left open to anyone signed in —
  /// same as today's behavior — rather than being blocked outright.
  Future<bool> _isDesignatedForMyOffice(
      Map doc, String? myCategoryId) async {
    String? designatedCategoryId;

    final formCode = (doc['form_code'] ?? '').toString().trim();
    if (formCode.isNotEmpty) {
      final parsed = DocumentCodeParser.parse(formCode);
      if (parsed != null) {
        try {
          final categories = List<Map<String, dynamic>>.from(
              await supabase.from('categories').select('id, name'));
          designatedCategoryId = DocumentCodeParser.categoryIdFor(
              parsed, categories, ClassificationRules.matchCategoryId);
        } catch (_) {
          // Offline/RLS failure — fall through to the filed category.
        }
      }
    }
    designatedCategoryId ??= doc['category_id']?.toString();

    if (designatedCategoryId != null &&
        myCategoryId != null &&
        designatedCategoryId == myCategoryId) {
      return true;
    }

    // Currently routed elsewhere? The receiving office can open it too.
    final destination =
        (doc['current_destination'] ?? '').toString().trim();
    if (destination.isNotEmpty && myCategoryId != null) {
      try {
        final myCategory = await supabase
            .from('categories')
            .select('name')
            .eq('id', myCategoryId)
            .maybeSingle();
        final myCategoryName = (myCategory?['name'] ?? '').toString().trim();
        if (myCategoryName.isNotEmpty &&
            myCategoryName.toLowerCase() == destination.toLowerCase()) {
          return true;
        }
      } catch (_) {
        // Offline/RLS failure — fall through to the final check below.
      }
    }

    // Nothing to check the scan against (no footer, no filed category,
    // not routed anywhere) — don't block on a document that was never
    // assigned to any office in the first place.
    if (designatedCategoryId == null && destination.isEmpty) return true;

    return false;
  }

  // Same office color mapping used elsewhere (see e.g.
  // all_documents_screen.dart's _getCategoryColor / dco_offices_screen
  // .dart's _colorFor) — duplicated locally rather than shared, matching
  // how each screen in this codebase already keeps its own copy.
  Color _colorForCategory(String categoryName) {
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Column(
        children: [
          // BISU Header
          Container(
            width: double.infinity,
            decoration: const BoxDecoration(color: Color(0xFF003087)),
            child: Stack(
              children: [
                Positioned(
                  bottom: 0, left: 0, right: 0,
                  child: Container(
                      height: 3, color: const Color(0xFFFFD700)),
                ),
                SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(4, 0, 16, 0),
                    child: Row(
                      children: [
                        IconButton(
                          icon: const Icon(Icons.arrow_back,
                              color: Colors.white),
                          onPressed: () => Navigator.pop(context),
                        ),
                        ClipOval(
                          child: Image.asset(
                            'assets/images/bisu_logo.webp',
                            width: 36,
                            height: 36,
                            fit: BoxFit.cover,
                          ),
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
                              'QR Code Scanner',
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
                          icon: const Icon(Icons.flash_on,
                              color: Colors.white70),
                          onPressed: () =>
                              cameraController.toggleTorch(),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),

          // Scanner area
          Expanded(
            child: isScanned
                ? _buildResultScreen()
                : Stack(
              children: [
                // Camera view
                MobileScanner(
                  controller: cameraController,
                  onDetect: (capture) {
                    if (!isScanned) {
                      final barcodes = capture.barcodes;
                      if (barcodes.isNotEmpty) {
                        final value = barcodes.first.rawValue ?? '';
                        if (value.isNotEmpty) {
                          setState(() {
                            isScanned = true;
                            _isLookingUp = true;
                            _errorMessage = null;
                          });
                          cameraController.stop();
                          // Test Case 10: never treat a scanned code as
                          // a valid document just because it decoded —
                          // it must be checked against saved documents
                          // first, and only a match opens Document
                          // Details.
                          _lookupAndOpen(value);
                        }
                      }
                    }
                  },
                ),

                // Scan overlay
                Center(
                  child: Container(
                    width: 250,
                    height: 250,
                    decoration: BoxDecoration(
                      border: Border.all(
                        color: const Color(0xFFFFD700),
                        width: 3,
                      ),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Stack(
                      children: [
                        Positioned(
                          top: -2, left: -2,
                          child: Container(
                            width: 30, height: 30,
                            decoration: const BoxDecoration(
                              border: Border(
                                top: BorderSide(color: Color(0xFFFFD700), width: 4),
                                left: BorderSide(color: Color(0xFFFFD700), width: 4),
                              ),
                            ),
                          ),
                        ),
                        Positioned(
                          top: -2, right: -2,
                          child: Container(
                            width: 30, height: 30,
                            decoration: const BoxDecoration(
                              border: Border(
                                top: BorderSide(color: Color(0xFFFFD700), width: 4),
                                right: BorderSide(color: Color(0xFFFFD700), width: 4),
                              ),
                            ),
                          ),
                        ),
                        Positioned(
                          bottom: -2, left: -2,
                          child: Container(
                            width: 30, height: 30,
                            decoration: const BoxDecoration(
                              border: Border(
                                bottom: BorderSide(color: Color(0xFFFFD700), width: 4),
                                left: BorderSide(color: Color(0xFFFFD700), width: 4),
                              ),
                            ),
                          ),
                        ),
                        Positioned(
                          bottom: -2, right: -2,
                          child: Container(
                            width: 30, height: 30,
                            decoration: const BoxDecoration(
                              border: Border(
                                bottom: BorderSide(color: Color(0xFFFFD700), width: 4),
                                right: BorderSide(color: Color(0xFFFFD700), width: 4),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                // Instructions
                Positioned(
                  bottom: 40, left: 0, right: 0,
                  child: Column(
                    children: [
                      const Icon(
                        Icons.qr_code_scanner,
                        color: Colors.white70,
                        size: 32,
                      ),
                      const SizedBox(height: 8),
                      const Text(
                        'Point camera at BISU Document QR Code',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'The document will open automatically',
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.6),
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildResultScreen() {
    if (_isLookingUp) {
      return Container(
        color: const Color(0xFFF5F6FA),
        alignment: Alignment.center,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const CircularProgressIndicator(color: Color(0xFF003087)),
            const SizedBox(height: 20),
            Text(
              'Checking this QR code...',
              style: TextStyle(fontSize: 14, color: Colors.grey.shade600),
            ),
          ],
        ),
      );
    }

    if (_errorMessage != null) {
      return Container(
        color: const Color(0xFFF5F6FA),
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: Colors.red.shade50,
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.error_outline_rounded,
                size: 64,
                color: Colors.red,
              ),
            ),
            const SizedBox(height: 24),
            const Text(
              'Unrecognized QR Code',
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.bold,
                color: Color(0xFF003087),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              _errorMessage!,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: Colors.grey.shade600, height: 1.4),
            ),
            const SizedBox(height: 32),
            SizedBox(
              width: double.infinity,
              height: 52,
              child: ElevatedButton.icon(
                onPressed: () {
                  setState(() {
                    isScanned = false;
                    _errorMessage = null;
                  });
                  cameraController.start();
                },
                icon: const Icon(Icons.qr_code_scanner),
                label: const Text(
                  'SCAN ANOTHER QR CODE',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 0.5,
                  ),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF003087),
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    // A match navigates straight to DocumentDetailsScreen (see
    // _lookupAndOpen) and resets isScanned once the user comes back, so
    // this branch is only ever hit for the one frame in between —
    // nothing meaningful to show.
    return const SizedBox.shrink();
  }

  @override
  void dispose() {
    cameraController.dispose();
    super.dispose();
  }
}
