import 'dart:convert';
import 'dart:io';

import 'project_data_store.dart';

import 'package:flutter/foundation.dart';

import 'senior_review_service.dart';

/// Whether a review agent is deployed against a project, and since when.
///
/// The phone deploys the agent; the desktop is where that fact has to survive
/// the app being closed, so the record is a file inside the project itself.
/// It lives under `.kravinn/`, which the scanner already treats as Kravinn's
/// own output and keeps out of the project's recent activity.
///
/// Nothing here holds review results. The review is recomputed from the live
/// project on every scan, so a stale report can never be served as a current
/// one — if the code changed, the next scan says so.
class AgentDeploymentService {
  static const String _fileName = 'agent_deployment.json';

  /// What the deployed agent is asked to do. One task today; the field exists
  /// because the record has to say what was deployed, not just that something
  /// was.
  static const String taskFullReview = 'full_project_review';
  static const String taskFullReviewLabel = 'Full project review';

  static File _file(String projectPath) =>
      ProjectDataStore.migratedFile(projectPath, _fileName);

  /// The stored record, or null when nothing was ever deployed here.
  static Future<Map<String, dynamic>?> read(String projectPath) async {
    try {
      final file = _file(projectPath);
      if (!await file.exists()) return null;

      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return null;

      return Map<String, dynamic>.from(decoded);
    } catch (e) {
      debugPrint('Kravinn: could not read the agent deployment record: $e');
      return null;
    }
  }

  /// Deploys the review agent against [projectPath] and returns the record.
  ///
  /// Deploying again over a live deployment is a redeploy: the count goes up and
  /// the timestamp moves, so the phone can show when this report was last asked
  /// for rather than when the agent first arrived.
  static Future<Map<String, dynamic>> deploy({
    required String projectPath,
    String requestedFrom = 'paired mobile device',
  }) async {
    final existing = await read(projectPath);
    final now = DateTime.now();

    final record = <String, dynamic>{
      'deployed': true,
      'deploymentId': _deploymentId(projectPath, now),
      'agentName': SeniorReviewService.agentName,
      'agentRole': SeniorReviewService.agentRole,
      'engine': SeniorReviewService.reviewEngine,
      'task': taskFullReview,
      'taskLabel': taskFullReviewLabel,
      'deployedAt': now.toIso8601String(),
      'firstDeployedAt':
          existing?['firstDeployedAt']?.toString() ?? now.toIso8601String(),
      'requestedFrom': requestedFrom,
      'deploymentCount': _asInt(existing?['deploymentCount']) + 1,
    };

    await _write(projectPath, record);
    return record;
  }

  /// Stands the agent down. The record is kept so the phone can still say when
  /// the last review ran, rather than pretending the agent never existed.
  static Future<Map<String, dynamic>> retire(String projectPath) async {
    final existing = await read(projectPath);
    final record = <String, dynamic>{
      ...?existing,
      'deployed': false,
      'retiredAt': DateTime.now().toIso8601String(),
    };

    await _write(projectPath, record);
    return record;
  }

  /// The deployment half of the payload the phone reads, with no review
  /// attached. Used when no agent is deployed against this project.
  static Map<String, dynamic> idleState({Map<String, dynamic>? record}) => {
        'deployed': false,
        'status': 'not_deployed',
        'agentName': SeniorReviewService.agentName,
        'agentRole': SeniorReviewService.agentRole,
        'engine': SeniorReviewService.reviewEngine,
        'taskLabel': taskFullReviewLabel,
        'deploymentCount': _asInt(record?['deploymentCount']),
        if (record?['retiredAt'] != null) 'retiredAt': record!['retiredAt'],
        if (record?['deployedAt'] != null)
          'lastDeployedAt': record!['deployedAt'],
        'review': SeniorReviewService.idleReview(),
      };

  static Future<void> _write(
    String projectPath,
    Map<String, dynamic> record,
  ) async {
    try {
      final file = _file(projectPath);
      await file.parent.create(recursive: true);
      await file.writeAsString(
        const JsonEncoder.withIndent('  ').convert(record),
      );
    } catch (e) {
      debugPrint('Kravinn: could not write the agent deployment record: $e');
    }
  }

  /// A short handle for one deployment, stable for the project and the moment
  /// it happened.
  static String _deploymentId(String projectPath, DateTime when) {
    final seed = '$projectPath|${when.microsecondsSinceEpoch}';
    return 'dep_${seed.hashCode.toUnsigned(32).toRadixString(16)}';
  }

  static int _asInt(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '') ?? 0;
  }
}
