/// Every security and privacy decision Kravinn makes, in one place.
///
/// Scattering these choices through widgets and services is how a product ends
/// up with an unaudited data path. Anything that governs what may leave the
/// desktop belongs here, so the whole policy can be read in one sitting.
///
/// Defaults are deliberately restrictive: a feature has to be switched on, not
/// switched off.
class SecurityConfig {
  const SecurityConfig({
    this.allowSourceExport = false,
    this.allowMemoryExport = true,
    this.allowAiExport = false,
    this.allowAuthorExport = false,
    this.anonymiseAuthors = true,
    this.allowRemoteAgentControl = false,
    this.allowProcessMonitoring = true,
    this.allowArbitraryCommands = false,
    this.followSymlinks = false,
    this.requirePairing = true,
    this.requireExpiringTokens = true,
    this.telemetryRetentionDays = 30,
    this.maxRequestBytes = 256 * 1024,
    this.maxResponseBytes = 8 * 1024 * 1024,
    this.maxScanFileBytes = 2 * 1024 * 1024,
    this.maxScanFiles = 20000,
    this.maxScanDepth = 24,
    this.maxScanDuration = const Duration(seconds: 45),
  });

  /// Whether file contents may ever be sent to a paired device.
  ///
  /// Off: the mobile dashboard is built from metadata — names, counts, commit
  /// hashes — and never needs the code itself.
  final bool allowSourceExport;

  /// Whether project memory may be sent to a paired device.
  final bool allowMemoryExport;

  /// Whether anything may be sent to an external AI provider.
  final bool allowAiExport;

  /// Whether git author names may leave the desktop unaltered.
  final bool allowAuthorExport;

  /// Replace author names with a stable pseudonym when they are exported.
  final bool anonymiseAuthors;

  /// Whether a paired device may control agent processes at all.
  final bool allowRemoteAgentControl;

  /// Whether process inspection runs. Visible to the user either way.
  final bool allowProcessMonitoring;

  /// Must stay false. Kravinn has no remote execution surface by design.
  final bool allowArbitraryCommands;

  /// Whether the scanner may traverse links out of the project root.
  final bool followSymlinks;

  final bool requirePairing;
  final bool requireExpiringTokens;

  final int telemetryRetentionDays;

  // Resource ceilings: a hostile or merely enormous project must not be able
  // to exhaust memory or stall the scan loop.
  final int maxRequestBytes;
  final int maxResponseBytes;
  final int maxScanFileBytes;
  final int maxScanFiles;
  final int maxScanDepth;
  final Duration maxScanDuration;

  /// The policy in force. Replaced only through [apply].
  static SecurityConfig current = const SecurityConfig();

  static void apply(SecurityConfig config) => current = config;

  SecurityConfig copyWith({
    bool? allowSourceExport,
    bool? allowMemoryExport,
    bool? allowAiExport,
    bool? allowAuthorExport,
    bool? anonymiseAuthors,
    bool? allowRemoteAgentControl,
    bool? allowProcessMonitoring,
    bool? followSymlinks,
    int? telemetryRetentionDays,
  }) {
    return SecurityConfig(
      allowSourceExport: allowSourceExport ?? this.allowSourceExport,
      allowMemoryExport: allowMemoryExport ?? this.allowMemoryExport,
      allowAiExport: allowAiExport ?? this.allowAiExport,
      allowAuthorExport: allowAuthorExport ?? this.allowAuthorExport,
      anonymiseAuthors: anonymiseAuthors ?? this.anonymiseAuthors,
      allowRemoteAgentControl:
          allowRemoteAgentControl ?? this.allowRemoteAgentControl,
      allowProcessMonitoring:
          allowProcessMonitoring ?? this.allowProcessMonitoring,
      // Deliberately not exposed: arbitrary execution stays off permanently.
      allowArbitraryCommands: false,
      followSymlinks: followSymlinks ?? this.followSymlinks,
      requirePairing: requirePairing,
      requireExpiringTokens: requireExpiringTokens,
      telemetryRetentionDays:
          telemetryRetentionDays ?? this.telemetryRetentionDays,
      maxRequestBytes: maxRequestBytes,
      maxResponseBytes: maxResponseBytes,
      maxScanFileBytes: maxScanFileBytes,
      maxScanFiles: maxScanFiles,
      maxScanDepth: maxScanDepth,
      maxScanDuration: maxScanDuration,
    );
  }
}
