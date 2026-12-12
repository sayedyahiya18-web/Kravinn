import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Guards the rule that every displayed value comes from a real source.
///
/// Three separate features shipped with invented figures: an agent cost matrix
/// whose tokens were the file count times 420, a process list with a hardcoded
/// pid of 4912 and "184 MB" of memory, and a project summary written from the
/// folder's name. Each looked like real telemetry on screen.
void main() {
  final dartFiles = Directory('lib')
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'))
      .toList();

  /// Lines of [file] that are code rather than comment.
  List<({int number, String text})> codeLines(File file) {
    final out = <({int number, String text})>[];
    var inBlock = false;
    final lines = file.readAsLinesSync();

    for (var i = 0; i < lines.length; i++) {
      final trimmed = lines[i].trim();
      if (inBlock) {
        if (trimmed.contains('*/')) inBlock = false;
        continue;
      }
      if (trimmed.startsWith('/*')) {
        if (!trimmed.contains('*/')) inBlock = true;
        continue;
      }
      // Doc comments describing what was removed must stay allowed to name it.
      if (trimmed.startsWith('///') || trimmed.startsWith('//')) continue;
      out.add((number: i + 1, text: lines[i]));
    }
    return out;
  }

  void forbid(RegExp pattern, String why) {
    final offenders = <String>[];
    for (final file in dartFiles) {
      for (final line in codeLines(file)) {
        if (pattern.hasMatch(line.text)) {
          offenders.add('${file.path}:${line.number}  ${line.text.trim()}');
        }
      }
    }
    expect(offenders, isEmpty, reason: '$why\n${offenders.join('\n')}');
  }

  test('no metric is derived from a made-up formula', () {
    // tokensUsed was totalFiles * 420 + 8500, priced at 0.000012 each.
    forbid(
      RegExp(r'\*\s*420\b|\*\s*1250\b|\+\s*8500\b|\+\s*32700\b|0\.00001[02]\b'),
      'a token count or price must come from the agent transcripts',
    );
  });

  test('no process figure is hardcoded', () {
    forbid(
      RegExp(r"'\d+ MB'|cpuUsage"),
      'memory and cpu must be read from the system or left out',
    );
  });

  test('no invented agent or product name is asserted', () {
    forbid(
      RegExp(r'Gemini 3|Neural Code Inspector|Neural Memory Index'),
      'an agent is named only when it was actually detected',
    );
  });

  test('no billing concept the app cannot measure', () {
    forbid(
      RegExp(r"'creditsSpent'|'Credits'|'retries'|'aiRatio'|'humanRatio'"),
      'credits, retries and an AI-to-human split are not measurable here',
    );
  });

  test('no completion score is invented', () {
    forbid(
      RegExp(r'completionScore|scorePercentage|Verified Complete'),
      'nothing in the app verifies completion, so it must not report a score',
    );
  });

  test('no LAN address is baked in', () {
    // A default of 192.168.1.7 went into QR codes minted before interface
    // detection finished, pointing the phone at whatever machine held it.
    forbid(
      RegExp(r"""'(?:10|172|192)\.\d{1,3}\.\d{1,3}\.\d{1,3}'"""),
      'an address must be read from a network interface',
    );
  });

  test('no device model is baked in', () {
    forbid(
      RegExp(r'CPH\d{4}|SM-[A-Z]\d{3}'),
      'a device label arrives with the pairing request',
    );
  });
}
