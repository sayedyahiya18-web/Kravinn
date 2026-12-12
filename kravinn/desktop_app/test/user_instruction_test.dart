import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:desktop_app/services/decision_models.dart' show SecretRedactor;
import 'package:desktop_app/services/user_instruction_service.dart';

/// The service reads the real `~/.claude/projects` tree, so this exercises it
/// against this machine's own logs rather than a fixture. It asserts the shape
/// of what comes back, not a particular count, so it stays true as work goes on.
void main() {
  test('captures the instructions given in this project', () async {
    final home = Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'];
    final claudeDir = Directory('$home${Platform.pathSeparator}.claude'
        '${Platform.pathSeparator}projects');
    final antigravityDir = Directory('$home${Platform.pathSeparator}.gemini'
        '${Platform.pathSeparator}antigravity-ide${Platform.pathSeparator}brain');
    if (!claudeDir.existsSync() && !antigravityDir.existsSync()) {
      markTestSkipped('no Claude Code or Antigravity logs on this machine');
      return;
    }

    final instructions =
        await UserInstructionService.readForProject(r'e:\kravinn whole frontend');

    expect(instructions, isNotEmpty,
        reason: 'no instructions were read out of the session logs');

    // Newest first, so the memory list opens on what was just said.
    for (var i = 1; i < instructions.length; i++) {
      expect(instructions[i - 1].at.isAfter(instructions[i].at) ||
          instructions[i - 1].at.isAtSameMomentAs(instructions[i].at), isTrue,
          reason: 'instructions are not ordered newest first');
    }

    for (final instruction in instructions) {
      expect(instruction.text.trim(), isNotEmpty);
      expect(instruction.id, isNotEmpty);
      // Tool results also arrive as user-role records; none should be here.
      expect(instruction.text.contains('"tool_use_id"'), isFalse);
      // Antigravity XML tags should be stripped
      expect(instruction.text.contains('<USER_REQUEST>'), isFalse);
      expect(instruction.text.contains('</USER_REQUEST>'), isFalse);
      expect(instruction.text.contains('<ADDITIONAL_METADATA>'), isFalse);
    }

    expect(instructions.length,
        lessThanOrEqualTo(UserInstructionService.maxInstructions));
  });

  test('captures Antigravity user instructions and labels agent correctly', () async {
    final instructions =
        await UserInstructionService.readForProject(r'e:\kravinn whole frontend');

    for (final inst in instructions) {
      expect(inst.agent, anyOf(equals('Antigravity'), equals('Claude Code'), equals('Coding Agent')));
    }
  });

  test('a project with no agent sessions reads back empty, not wrong', () async {
    final instructions = await UserInstructionService.readForProject(
        r'Z:\nothing\has\ever\happened\here');
    expect(instructions, isEmpty);
  });

  test('a second read of unchanged logs returns the same instructions', () async {
    final home = Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'];
    final claudeDir = Directory('$home${Platform.pathSeparator}.claude');
    final antigravityDir = Directory('$home${Platform.pathSeparator}.gemini');
    if (!claudeDir.existsSync() && !antigravityDir.existsSync()) {
      markTestSkipped('no agent logs on this machine');
      return;
    }

    const project = r'e:\kravinn whole frontend';
    final first = await UserInstructionService.readForProject(project);
    final second = await UserInstructionService.readForProject(project);

    // The incremental reader must not drop or duplicate on a repeat scan, which
    // happens every few seconds while a project is open.
    expect(second.length, greaterThanOrEqualTo(first.length));
    expect(second.map((i) => i.id).toSet().length, second.length,
        reason: 'the same instruction was captured twice');
  });

  test('a secret pasted into a prompt does not survive into memory', () {
    // The service scrubs every captured prompt through this same redactor
    // before it can reach a screen or a paired device.
    const leaked = 'use api_key = sk_live_ABCD1234EFGH5678 for the call';
    final scrubbed = SecretRedactor.scrub(leaked);

    expect(leaked.contains('sk_live_ABCD1234EFGH5678'), isTrue,
        reason: 'test premise: the raw prompt carries the key');
    expect(scrubbed.contains('sk_live_ABCD1234EFGH5678'), isFalse,
        reason: 'a pasted key survived into the memory entry');
    // The instruction stays readable — the name is kept, the value is not.
    expect(scrubbed.contains('api_key'), isTrue);
  });
}
