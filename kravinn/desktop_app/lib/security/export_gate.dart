import 'dart:convert';

import '../services/decision_models.dart' show SecretRedactor;
import 'audit_log.dart';
import 'security_config.dart';

/// How sensitive a piece of telemetry is.
///
/// Ordered from least to most restricted; the gate compares by index, so the
/// order here is part of the policy.
enum Classification { public, internal, personal, sensitive, secret }

extension ClassificationId on Classification {
  String get id => toString().split('.').last;
}

/// Decides what a piece of telemetry is before anyone asks to export it.
class DataClassifier {
  /// Field names whose values are credentials wherever they appear.
  static const Set<String> _secretFields = {
    'pubspec_raw',
    'package',
    'env',
    'environment',
    'credentials',
    'token',
    'secret',
    'password',
    'apikey',
    'api_key',
    'privatekey',
    'private_key',
  };

  /// Field names carrying information about a person.
  static const Set<String> _personalFields = {
    'author',
    'authors',
    'email',
    'committer',
    'username',
    'user',
  };

  /// Field names that carry file contents rather than metadata.
  static const Set<String> _sourceFields = {
    'content',
    'contents',
    'source',
    'body',
    'raw',
    'diff',
    'patch',
    'snippet',
  };

  static Classification classifyField(String fieldName, Object? value) {
    final name = fieldName.toLowerCase();

    // Explicitly classify Agent Control telemetry as internal so it is never withheld by ExportGate
    if (name == 'pendingcommands' ||
        name == 'command' ||
        name == 'rawcommand' ||
        name == 'commandhash' ||
        name == 'risklevel' ||
        name == 'decision' ||
        name == 'reasons' ||
        name == 'proposedat' ||
        name == 'automemories' ||
        name == 'lastobserved' ||
        name == 'details' ||
        name == 'plainlanguageexplanation' ||
        name == 'iscapturedinstruction' ||
        name == 'isuserinstruction' ||
        name == 'isdshmemory' ||
        name == 'isagentmemory' ||
        name == 'agent' ||
        name == 'category' ||
        name == 'icon' ||
        name == 'heading') {
      return Classification.internal;
    }

    // A token *count* is a metric, not a credential. Every figure on the Token
    // Utilization tab is named "...Tokens" and so matched the 'token' secret
    // rule below by substring, which withheld all nine of them at every level
    // — root, currentRun, bySection, byModel, byAgent, byProject — while the
    // dollar total went through untouched, because a cost is called
    // estimatedCostUsd and matches nothing. The tab showed a price and no
    // tokens.
    //
    // The distinction that holds: a credential in this codebase is always a
    // String (the session token served at pairing is one). A count is a num and
    // a capability flag is a bool, so neither can be a secret. Strings, maps and
    // lists whose names mention a token still fall through to the rule below.
    if (name.contains('token') && (value is num || value is bool)) {
      return Classification.internal;
    }

    if (_secretFields.any(name.contains)) return Classification.secret;
    if (_sourceFields.any((f) => name == f || name.endsWith('_$f'))) {
      return Classification.sensitive;
    }
    if (_personalFields.any(name.contains)) return Classification.personal;

    if (value is String && SecretRedactor.looksSensitive(value)) {
      return Classification.secret;
    }

    return Classification.internal;
  }
}

/// The outcome of asking to export something.
class ExportDecision {
  final bool allowed;
  final String reason;
  final Classification classification;

  const ExportDecision({
    required this.allowed,
    required this.reason,
    required this.classification,
  });
}

/// The single point through which project data may leave the desktop.
///
/// Every response served to a paired device is built by passing a map through
/// [sanitiseMap]. There is deliberately no second path: a field that has not
/// been through the gate has not been cleared to leave, and adding a bypass is
/// the one change that would undo the whole model.
class ExportGate {
  /// Applies the classification policy to a whole telemetry map.
  ///
  /// Secret values are dropped outright. Sensitive ones are dropped unless the
  /// matching feature flag is on. Personal ones are minimised or pseudonymised.
  static Map<String, dynamic> sanitiseMap(
    Map<String, dynamic> input, {
    String context = 'telemetry',
    SecurityConfig? config,
  }) {
    // A caller may pass a policy for this one response — the lessons route
    // does, with source export switched on by the user — but never a looser
    // treatment of secrets: those are dropped under every config.
    final policy = config ?? SecurityConfig.current;
    final output = <String, dynamic>{};
    var blocked = 0;

    input.forEach((key, value) {
      final classification = DataClassifier.classifyField(key, value);

      switch (classification) {
        case Classification.secret:
          blocked++;
          return; // never leaves, under any setting

        case Classification.sensitive:
          if (!policy.allowSourceExport) {
            blocked++;
            return;
          }
          break;

        case Classification.personal:
          if (!policy.allowAuthorExport) {
            blocked++;
            return;
          }
          if (policy.anonymiseAuthors && value is String) {
            output[key] = pseudonym(value);
            return;
          }
          break;

        case Classification.internal:
        case Classification.public:
          break;
      }

      output[key] = _sanitiseValue(key, value, policy);
    });

    if (blocked > 0 && context != 'autoMemories') {
      AuditLog.instance.record(
        AuditEvent.exportFiltered,
        'Withheld $blocked field${blocked == 1 ? '' : 's'} from $context',
      );
    }

    return output;
  }

  static Object? _sanitiseValue(String key, Object? value, SecurityConfig config) {
    if (value is String) return SecretRedactor.scrub(value);

    if (value is Map) {
      return sanitiseMap(
        value.map((k, v) => MapEntry(k.toString(), v)),
        context: key,
        config: config,
      );
    }

    if (value is List) {
      return value.map((item) {
        if (item is Map) {
          return sanitiseMap(
            item.map((k, v) => MapEntry(k.toString(), v)),
            context: key,
            config: config,
          );
        }
        if (item is String) return SecretRedactor.scrub(item);
        return item;
      }).toList();
    }

    return value;
  }

  /// A stable pseudonym for a person, so activity can still be grouped by
  /// contributor without carrying their name off the machine.
  ///
  /// Same input always gives the same label within a session; the mapping is
  /// not reversible from the output alone.
  static String pseudonym(String value) {
    if (value.trim().isEmpty) return 'Contributor';
    final hash = value.trim().toLowerCase().hashCode.toUnsigned(16);
    return 'Contributor ${(hash % 900) + 100}';
  }

  /// Guards a single value, used where a whole map is not involved.
  static ExportDecision evaluate(String fieldName, Object? value) {
    final classification = DataClassifier.classifyField(fieldName, value);
    final config = SecurityConfig.current;

    switch (classification) {
      case Classification.secret:
        return ExportDecision(
          allowed: false,
          reason: 'Credential-shaped data never leaves the desktop.',
          classification: classification,
        );
      case Classification.sensitive:
        return ExportDecision(
          allowed: config.allowSourceExport,
          reason: config.allowSourceExport
              ? 'Source export is enabled for this feature.'
              : 'Source content export is off.',
          classification: classification,
        );
      case Classification.personal:
        return ExportDecision(
          allowed: config.allowAuthorExport,
          reason: config.allowAuthorExport
              ? 'Author export is enabled.'
              : 'Personal data export is off.',
          classification: classification,
        );
      case Classification.internal:
      case Classification.public:
        return ExportDecision(
          allowed: true,
          reason: 'Metadata.',
          classification: classification,
        );
    }
  }

  /// Refuses to serialise a response larger than the configured ceiling.
  static String encodeResponse(Map<String, dynamic> payload) {
    final encoded = jsonEncode(payload);
    final limit = SecurityConfig.current.maxResponseBytes;

    if (encoded.length > limit) {
      AuditLog.instance.record(
        AuditEvent.exportRejected,
        'Response exceeded ${limit ~/ 1024}KB and was withheld',
      );
      return jsonEncode({
        'status': 'error',
        'reason': 'response too large',
      });
    }

    return encoded;
  }
}
