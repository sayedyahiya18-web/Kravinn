import 'package:flutter/material.dart';

import 'tokens.dart';

/// One type scale for the whole app, after Apple's text styles, set in Inter.
///
/// Sizes and line heights follow Apple's defaults (body 17/22 and so on).
/// Inter runs a little wider than SF, so display sizes take Inter Display and
/// slightly tighter tracking. Weight and size carry hierarchy; color only
/// steps between label and secondary label.
class KType {
  KType._();

  static const _text = 'Inter';
  static const _display = 'Inter Display';

  /// Home's hero line.
  static const hero = TextStyle(
    fontFamily: _display,
    fontSize: 36,
    height: 42 / 36,
    fontWeight: FontWeight.w700,
    letterSpacing: -0.9,
    color: KTokens.label,
  );

  /// The line under the hero: same family and the same white-then-grey
  /// rhythm, one step smaller, so it reads as the headline's second beat.
  static const heroSubtitle = TextStyle(
    fontFamily: _display,
    fontSize: 19,
    height: 27 / 19,
    fontWeight: FontWeight.w600,
    letterSpacing: -0.3,
    color: KTokens.secondaryLabel,
  );

  /// Section titles at the top of each tab.
  static const largeTitle = TextStyle(
    fontFamily: _display,
    fontSize: 34,
    height: 41 / 34,
    fontWeight: FontWeight.w700,
    letterSpacing: -0.6,
    color: KTokens.label,
  );

  static const title3 = TextStyle(
    fontFamily: _display,
    fontSize: 20,
    height: 25 / 20,
    fontWeight: FontWeight.w600,
    letterSpacing: -0.3,
    color: KTokens.label,
  );

  static const headline = TextStyle(
    fontFamily: _text,
    fontSize: 17,
    height: 22 / 17,
    fontWeight: FontWeight.w600,
    letterSpacing: -0.25,
    color: KTokens.label,
  );

  static const body = TextStyle(
    fontFamily: _text,
    fontSize: 17,
    height: 24 / 17,
    fontWeight: FontWeight.w400,
    letterSpacing: -0.25,
    color: KTokens.secondaryLabel,
  );

  static const subheadline = TextStyle(
    fontFamily: _text,
    fontSize: 15,
    height: 20 / 15,
    fontWeight: FontWeight.w400,
    letterSpacing: -0.15,
    color: KTokens.secondaryLabel,
  );

  /// Tab bar labels. Apple's minimum readable size on phones is 11 pt.
  static const tabLabel = TextStyle(
    fontFamily: _text,
    fontSize: 11.5,
    height: 14 / 11.5,
    fontWeight: FontWeight.w500,
    letterSpacing: 0,
  );
}

/// The 8-point spacing grid. Every gap in the app is one of these.
class KSpace {
  KSpace._();

  static const xs = 4.0;
  static const s = 8.0;
  static const m = 12.0;
  static const l = 16.0;
  static const xl = 24.0;
  static const xxl = 32.0;
  static const xxxl = 48.0;

  /// Side margin for content on phones.
  static const margin = 20.0;
}
