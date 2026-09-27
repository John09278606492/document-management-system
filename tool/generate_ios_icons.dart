import 'dart:io';
import 'package:image/image.dart' as img;

void main() {
  final srcFile = File('assets/icon/icon.png');
  if (!srcFile.existsSync()) {
    stderr.writeln('ERROR: assets/icon/icon.png not found.');
    exit(1);
  }

  final original = img.decodeImage(srcFile.readAsBytesSync());
  if (original == null) {
    stderr.writeln('ERROR: could not decode assets/icon/icon.png');
    exit(1);
  }

  // Flatten onto a white background so there's no alpha channel
  // (iOS app icons are not allowed to have transparency).
  final flattened = img.Image(width: original.width, height: original.height);
  img.fill(flattened, color: img.ColorRgb8(255, 255, 255));
  img.compositeImage(flattened, original);

  final targets = <String, int>{
    'Icon-App-20x20@1x.png': 20,
    'Icon-App-20x20@2x.png': 40,
    'Icon-App-20x20@3x.png': 60,
    'Icon-App-29x29@1x.png': 29,
    'Icon-App-29x29@2x.png': 58,
    'Icon-App-29x29@3x.png': 87,
    'Icon-App-40x40@1x.png': 40,
    'Icon-App-40x40@2x.png': 80,
    'Icon-App-40x40@3x.png': 120,
    'Icon-App-60x60@2x.png': 120,
    'Icon-App-60x60@3x.png': 180,
    'Icon-App-76x76@1x.png': 76,
    'Icon-App-76x76@2x.png': 152,
    'Icon-App-83.5x83.5@2x.png': 167,
    'Icon-App-1024x1024@1x.png': 1024,
  };

  final outDir = Directory('ios/Runner/Assets.xcassets/AppIcon.appiconset');
  if (!outDir.existsSync()) {
    stderr.writeln('ERROR: ${outDir.path} not found.');
    exit(1);
  }

  targets.forEach((filename, size) {
    final resized = img.copyResize(
      flattened,
      width: size,
      height: size,
      interpolation: img.Interpolation.cubic,
    );
    final outFile = File('${outDir.path}/$filename');
    outFile.writeAsBytesSync(img.encodePng(resized));
    print('Wrote $filename (${size}x$size)');
  });

  print('Done. iOS launcher icons regenerated from assets/icon/icon.png.');
}