import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

/// The MSIX tile source has to be big enough for the largest tile Windows asks
/// for, or the packager enlarges one image into all of them.
///
/// This is a real rejection, not a hypothetical. `logo_path` pointed at
/// `windows/runner/resources/app_icon.ico`, whose largest frame is 256x256.
/// The packager scales that single image up to fill every tile it generates,
/// and `LargeTile.scale-400` is 1240x1240 — a 4.84x enlargement. Microsoft
/// Store certification failed the package under technical policy 10.1.1.11,
/// On Device Tiles: "Please provide a clear tile icon (not distorted, blurry,
/// or low resolution)."
///
/// Nothing in a Flutter build catches it. The package builds, installs and runs
/// perfectly; the only symptom is a soft icon on the Start menu, which is
/// exactly the kind of thing that survives every local check and then comes
/// back from certification a week later.
void main() {
  final pubspec = File('pubspec.yaml').readAsStringSync();

  /// The width and height in a PNG's IHDR chunk, which is always first.
  (int, int) pngSize(File file) {
    final bytes = file.readAsBytesSync();
    expect(bytes.length, greaterThan(24), reason: '${file.path} is not a PNG');
    expect(bytes.sublist(1, 4), [0x50, 0x4E, 0x47],
        reason: '${file.path} does not carry a PNG signature');
    final header = ByteData.sublistView(Uint8List.fromList(bytes), 16, 24);
    return (header.getUint32(0), header.getUint32(4));
  }

  String? configuredLogoPath() {
    final match = RegExp(r'^\s*logo_path:\s*(\S+)\s*$', multiLine: true)
        .firstMatch(pubspec);
    return match?.group(1);
  }

  test('msix_config declares a logo at all', () {
    expect(configuredLogoPath(), isNotNull,
        reason: 'without logo_path the packager ships the Flutter default');
  });

  test('the tile source is a PNG, not an icon file', () {
    // An .ico is a container of small frames. Even the biggest one it is
    // reasonable to ship, 256x256, is a fifth of the largest tile.
    expect(configuredLogoPath(), endsWith('.png'),
        reason: 'logo_path must not be a .ico — that is what failed '
            'certification under 10.1.1.11');
  });

  test('the tile source is at least as large as the largest tile', () {
    // LargeTile.scale-400 is 1240x1240 and is the biggest thing generated. At
    // exactly this size nothing is ever enlarged: every other tile is a
    // downscale, which stays sharp.
    const largestTile = 1240;

    final logo = File(configuredLogoPath()!);
    expect(logo.existsSync(), isTrue,
        reason: '${logo.path} is missing — run: '
            'python brand/build_brand_assets.py');

    final (width, height) = pngSize(logo);
    expect(width, greaterThanOrEqualTo(largestTile),
        reason: 'a ${width}px source is enlarged '
            '${(largestTile / width).toStringAsFixed(2)}x for LargeTile');
    expect(height, greaterThanOrEqualTo(largestTile));
    expect(width, height,
        reason: 'the tile is square, and a non-square source is stretched — '
            'the other half of what 10.1.1.11 rejects');
  });

  test('the source artwork is still larger than the tile it produces', () {
    // The generator downscales from brand/kravinn-k-source.png. If that ever
    // shrinks below the tile size, the tile goes back to being an enlargement
    // and this whole file stops meaning anything.
    final artwork = File('../brand/kravinn-k-source.png');
    if (!artwork.existsSync()) return; // Not present in every checkout.

    final (width, height) = pngSize(artwork);
    expect(width, greaterThanOrEqualTo(1240));
    expect(height, greaterThanOrEqualTo(1240));
  });
}
