import 'package:flutter/material.dart';

/// Colors by role. Kravinn is dark only, by the owner's decision.
///
/// Monochrome on purpose: the brand is the silver K, and it lives in the
/// content layer where the glass picks it up, not on the controls.
///
/// Contrast against [background] #0B0B0D:
///   label #F5F5F7 18.5:1 · secondaryLabel #A1A1A6 7.9:1
class KTokens {
  KTokens._();

  static const background = Color(0xFF0B0B0D);
  static const label = Color(0xFFF5F5F7);
  static const secondaryLabel = Color(0xFFA1A1A6);

  /// Glass: an almost clear base so the blurred content shows through, a
  /// sheen from the top, and a rim that catches light at the top edge.
  static const glassBase = Color(0x1F16161C);
  static const glassSheenTop = Color(0x1FFFFFFF);
  static const glassSheenBottom = Color(0x05FFFFFF);
  static const glassEdgeTop = Color(0x8CFFFFFF);
  static const glassEdgeBottom = Color(0x1AFFFFFF);
  static const glassHighlight = Color(0x14FFFFFF);
  static const glassSelected = Color(0x29FFFFFF);

  /// Used in place of the blurred glass when Increase Contrast is on, since
  /// Flutter exposes no Reduce Transparency signal.
  static const opaqueBar = Color(0xFF1C1C1F);
}

/// The face of the original "kravinn" wordmark.
const kWordmarkFont = 'Space Grotesk';
