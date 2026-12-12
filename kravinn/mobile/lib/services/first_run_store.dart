import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// Remembers whether the Setup tip has been seen, so it shows on the first
/// visit and never again once it is opened or closed.
class FirstRunStore {
  static const _fileName = 'setup_tip_seen';

  /// Read once before the first frame, so the tip never flashes for someone
  /// who has already seen it.
  static bool setupTipSeen = false;

  static Future<File> _file() async {
    final dir = await getApplicationSupportDirectory();
    if (!await dir.exists()) await dir.create(recursive: true);
    return File('${dir.path}/$_fileName');
  }

  static Future<void> load() async {
    try {
      setupTipSeen = await (await _file()).exists();
    } catch (e) {
      // Showing a tip twice is harmless; never showing it is not.
      debugPrint('Kravinn: could not read first-run state: $e');
      setupTipSeen = false;
    }
  }

  static Future<void> markSetupTipSeen() async {
    setupTipSeen = true;
    try {
      await (await _file()).writeAsString('1');
    } catch (e) {
      debugPrint('Kravinn: could not save first-run state: $e');
    }
  }
}
