import 'package:flutter_test/flutter_test.dart';
import 'package:desktop_app/services/pairing_service.dart';

void main() {
  _deviceBindingTests();

  test('a wrong code gets nothing, and brute force is locked out', () {
    final p = PairingService()..setPairingCode('482913');

    expect(p.authenticate('000000'), isNull, reason: 'wrong code issued a token');
    expect(p.authenticate(null), isNull);
    expect(p.authenticate(''), isNull);
    expect(p.isAuthorised('made-up-token'), isFalse);

    // Remaining attempts until lockout.
    for (var i = 0; i < 3; i++) {
      p.authenticate('111111');
    }
    expect(p.isLockedOut, isTrue, reason: 'brute force was not locked out');
    expect(p.authenticate('482913'), isNull, reason: 'lockout bypassed by correct code');
  });

  test('the right code issues a working session', () {
    final p = PairingService()..setPairingCode('482913');

    final token = p.authenticate('482913');
    expect(token, isNotNull);
    expect(token!.length, greaterThan(20));
    expect(p.isAuthorised(token), isTrue);
    expect(p.hasActiveSession, isTrue);
  });

  test('accepts the code however the device sends it', () {
    for (final form in [
      '482913',
      '482 913',
      'kravinn-pairing://192.168.1.7:8080/482913-1736500000000',
      'kravinn-pairing://192.168.1.7:8080/482913-1736500000000?ips=10.0.0.2',
    ]) {
      final p = PairingService()..setPairingCode('482913');
      expect(p.authenticate(form), isNotNull, reason: 'rejected valid form: $form');
    }
  });

  test('rotating the code retires existing sessions', () {
    final p = PairingService()..setPairingCode('482913');
    final token = p.authenticate('482913');
    expect(p.isAuthorised(token), isTrue);

    p.setPairingCode('777111');
    expect(p.isAuthorised(token), isFalse, reason: 'old session survived rotation');
    expect(p.authenticate('482913'), isNull, reason: 'old code still works');
    expect(p.authenticate('777111'), isNotNull);
  });

  test('revoking ends the session', () {
    final p = PairingService()..setPairingCode('482913');
    final token = p.authenticate('482913')!;
    p.revoke(token);
    expect(p.isAuthorised(token), isFalse);
    expect(p.hasActiveSession, isFalse);
  });

  test('two tokens are never the same', () {
    final tokens = <String>{};
    for (var i = 0; i < 200; i++) {
      final p = PairingService()..setPairingCode('482913');
      tokens.add(p.authenticate('482913')!);
    }
    expect(tokens.length, 200, reason: 'token collision');
  });
}

void _deviceBindingTests() {
  test('a session belongs to the device it was issued to', () {
    final pairing = PairingService()..setPairingCode('123456');
    final token = pairing.authenticate('123456', deviceId: 'phone-a')!;

    expect(pairing.isAuthorised(token, deviceId: 'phone-a'), isTrue);

    // The whole point: a token lifted off the wire or out of a backup is
    // useless unless the thief is also the device the owner approved.
    expect(pairing.isAuthorised(token, deviceId: 'phone-b'), isFalse,
        reason: 'a token was accepted from a device it was not issued to');
    expect(pairing.isAuthorised(token, deviceId: null), isFalse,
        reason: 'a token was accepted with no device named at all');
  });

  test('a session issued without a device stays usable', () {
    // A phone mid-session when the app is upgraded has no binding yet, and
    // must not be silently unpaired by the change.
    final pairing = PairingService()..setPairingCode('123456');
    final token = pairing.authenticate('123456')!;

    expect(pairing.isAuthorised(token, deviceId: 'anything'), isTrue);
    expect(pairing.isAuthorised(token), isTrue);
  });

  test('using a session renews it, so a phone in use never expires', () {
    final pairing = PairingService()..setPairingCode('123456');
    final token = pairing.authenticate('123456', deviceId: 'phone-a')!;

    // Well inside the window, repeatedly — this is what the 2-second poll does.
    for (var i = 0; i < 5; i++) {
      expect(pairing.isAuthorised(token, deviceId: 'phone-a'), isTrue);
    }
  });

  test('revoking clears the device binding with the session', () {
    final pairing = PairingService()..setPairingCode('123456');
    final token = pairing.authenticate('123456', deviceId: 'phone-a')!;

    pairing.revoke(token);
    expect(pairing.isAuthorised(token, deviceId: 'phone-a'), isFalse);

    // A newly issued token must not inherit the old binding.
    pairing.setPairingCode('654321');
    final fresh = pairing.authenticate('654321', deviceId: 'phone-b')!;
    expect(pairing.isAuthorised(fresh, deviceId: 'phone-b'), isTrue);
    expect(pairing.isAuthorised(fresh, deviceId: 'phone-a'), isFalse);
  });

  test('the session window is short enough that a stolen token dies quickly', () {
    // Twelve hours meant a token lifted once stayed useful for half a day.
    expect(PairingService.sessionLifetime.inMinutes, lessThanOrEqualTo(60));
  });
}
