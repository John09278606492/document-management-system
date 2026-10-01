import 'package:flutter/material.dart';

/// Maps a category/office name to its department logo image, so the
/// "choose a classification" pickers (scanner + upload) can show the
/// actual department seal/logo next to CCIS, CCJ and CTAS instead of
/// just a generic folder icon.
///
/// Only these three have a logo for now. Everything else (Administration,
/// Research, Extension, any custom category, etc.) simply has no entry
/// here and the picker falls back to its normal icon — this is meant to
/// be extended with more entries later, not to require every category
/// to have one.
///
/// HOW TO ADD THE ACTUAL LOGO FILES:
/// 1. Put the image files in your project at:
///      assets/images/logos/ccis.jpg
///      assets/images/logos/ctas.jpg
///      assets/images/logos/ccj.jpg
///    (the real BISU Balilihan college seals — already sized down to
///    300x300 for a small in-app avatar)
/// 2. Make sure your pubspec.yaml's `flutter: assets:` section includes
///    that folder, e.g.:
///      flutter:
///        assets:
///          - assets/images/
///          - assets/images/logos/
///    (if `assets/images/` is already listed as its own line, Flutter
///    does NOT automatically include subfolders — you still need to
///    add `assets/images/logos/` as its own line.)
/// 3. Hot restart (capital R) — new asset files need a restart, not
///    just a reload, to be picked up.
///
/// Until you do that, the pickers show the normal folder icon (no logo)
/// for every category — nothing breaks or shows an error in the
/// meantime, because of the errorBuilder fallback in `avatar()` below.
class DepartmentLogos {
  DepartmentLogos._();

  static const Map<String, String> _assets = {
    'CCIS': 'assets/images/logos/ccis.jpg',
    'CTAS': 'assets/images/logos/ctas.jpg',
    'CCJ': 'assets/images/logos/ccj.jpg',
  };

  /// The asset path for [categoryName]'s logo, or null if this category
  /// doesn't have one.
  static String? assetFor(String? categoryName) {
    if (categoryName == null) return null;
    return _assets[categoryName.trim().toUpperCase()];
  }

  /// A small circular logo image for [categoryName], or null if this
  /// category has no logo at all. Safe to drop straight into a Row —
  /// if an image fails to load for any reason, it quietly renders as
  /// empty space instead of Flutter's red "asset not found" error box.
  ///
  /// [logoUrl] — a category's own `logo_url` column, when the caller has
  /// the category row in hand (e.g. `cat['logo_url']`) — is checked
  /// FIRST and always wins when present: an office's own uploaded logo
  /// (via the Office Categories screen) should show everywhere that
  /// office appears, not just the bundled three-college seals below.
  /// Falls back to the bundled asset (CCIS/CTAS/CCJ) when [logoUrl] is
  /// null or empty, exactly as before.
  static Widget? avatar(String? categoryName,
      {double size = 22, String? logoUrl}) {
    if (logoUrl != null && logoUrl.trim().isNotEmpty) {
      return ClipOval(
        child: Image.network(
          logoUrl,
          width: size,
          height: size,
          fit: BoxFit.cover,
          errorBuilder: (context, error, stackTrace) =>
              SizedBox(width: size, height: size),
        ),
      );
    }
    final path = assetFor(categoryName);
    if (path == null) return null;
    return ClipOval(
      child: Image.asset(
        path,
        width: size,
        height: size,
        fit: BoxFit.cover,
        errorBuilder: (context, error, stackTrace) =>
            SizedBox(width: size, height: size),
      ),
    );
  }
}
