/// Decides whether the open project needs rescanning.
///
/// A full scan runs git, re-derives every panel, republishes the memory file
/// and repaints the window. Running it on a timer regardless of whether
/// anything changed cost about a second of the UI thread every three seconds.
/// Running it *never* would be worse: the app would look healthy and quietly
/// stop reflecting reality.
///
/// This holds the one piece of state that decision turns on, so both halves can
/// be tested: that a changed folder is always rescanned, and that an unchanged
/// one is not.
class LiveScanGate {
  String? _lastFingerprint;

  /// The fingerprint of the last folder state that was actually scanned.
  String? get lastFingerprint => _lastFingerprint;

  /// Whether a scan should run, given the folder's current [fingerprint].
  ///
  /// Records [fingerprint] as scanned when it returns true, so the same state
  /// is not scanned twice. A null or empty fingerprint means the cheap check
  /// could not be taken, and the answer is yes — failing towards a scan keeps
  /// the app correct at the cost of some work, which is the right way round.
  bool shouldScan(String? fingerprint) {
    if (fingerprint == null || fingerprint.isEmpty) return true;
    if (fingerprint == _lastFingerprint) return false;

    _lastFingerprint = fingerprint;
    return true;
  }

  /// Forgets what was last scanned, so the next check rescans.
  ///
  /// Used when the open project changes: the new folder's fingerprint could
  /// coincide with the old one's, and a project switch must never be skipped.
  void reset() => _lastFingerprint = null;
}
