import 'dart:typed_data';

import 'package:derminal/protocol.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('decodes the output frame UUID and offset in network byte order', () {
    final frame = OutputFrame.decode(
      Uint8List.fromList([
        1,
        0,
        17,
        34,
        51,
        68,
        85,
        70,
        119,
        136,
        153,
        170,
        187,
        204,
        221,
        238,
        255,
        0,
        0,
        0,
        1,
        0,
        0,
        0,
        2,
        195,
        169,
      ]),
    );
    expect(frame.sid, '00112233-4455-4677-8899-aabbccddeeff');
    expect(frame.offset, 4294967298);
    expect(frame.bytes, [195, 169]);
  });

  test('rejects truncated frames and invalid text envelopes', () {
    expect(() => OutputFrame.decode([1, 0]), throwsFormatException);
    expect(() => decodeFrame('{"t":false}'), throwsFormatException);
    expect(() => decodeFrame('[]'), throwsFormatException);
    expect(decodeFrame('{"t":"pong","ts":42}'), {'t': 'pong', 'ts': 42});
  });

  test('backoff doubles with jitter, caps at 30s, and resets after 60s', () {
    final delays = ReconnectBackoff(sample: () => 0.5);
    expect(delays.next(), const Duration(milliseconds: 500));
    expect(delays.next(), const Duration(seconds: 1));
    delays.disconnectedAfter(const Duration(seconds: 59));
    expect(delays.next(), const Duration(seconds: 2));
    for (var i = 0; i < 10; i++) {
      delays.next();
    }
    expect(delays.next(), const Duration(seconds: 30));
    delays.disconnectedAfter(const Duration(seconds: 60));
    expect(delays.next(), const Duration(milliseconds: 500));
    expect(
      ReconnectBackoff(sample: () => 0).next(),
      const Duration(milliseconds: 400),
    );
    expect(
      ReconnectBackoff(sample: () => 1).next(),
      const Duration(milliseconds: 600),
    );
  });

  test(
    'only outstanding inputs are unconfirmed and no payload is retained',
    () {
      final tracker = InputTracker();
      tracker.sent('first', 'one');
      tracker.sent('second', 'two');
      tracker.sent('third', 'three');
      expect(tracker.answered('first'), 'one');
      expect(tracker.answered('second'), 'two');
      expect(tracker.disconnect(), ['three']);
      expect(tracker.disconnect(), isEmpty);
      expect(tracker.answered('third'), isNull);
    },
  );

  test('ring reset and overlap use byte counts, not decoded characters', () {
    final state = OutputOffset();
    expect(state.accept(4, [65]), isNull);
    expect(state.next, 0);
    state.reset(4);
    expect(state.accept(4, [195]), [195]);
    expect(state.accept(4, [195, 169, 10]), [169, 10]);
    expect(state.accept(4, [195]), isEmpty);
    expect(state.next, 7);
    state.reset(19);
    expect(state.next, 19);
  });

  test('pairing URI accepts only a well-formed tailnet offer', () {
    final fingerprint = 'ab' * 32;
    final uri =
        'derminal://pair?h=100.64.0.12&p=47821&fp=$fingerprint'
        '&c=ABCDEFGHIJKLMNOPQRSTUVWXYZ&n=My%20PC';
    final offer = PairOffer.parse(uri);
    expect(offer.endpoint, Uri.parse('wss://100.64.0.12:47821/v1'));
    expect(offer.hostName, 'My PC');
    expect(
      () => PairOffer.parse(uri.replaceFirst('100.64.', '100.63.')),
      throwsFormatException,
    );
    expect(
      () => PairOffer.parse(uri.replaceFirst('100.64.', '100.128.')),
      throwsFormatException,
    );
    expect(() => PairOffer.parse('$uri&h=100.64.0.13'), throwsFormatException);
    expect(
      () => PairOffer.parse(uri.replaceFirst(fingerprint, 'z' * 64)),
      throwsFormatException,
    );
    expect(
      () => PairOffer.parse(uri.replaceFirst('47821', '70000')),
      throwsFormatException,
    );
  });

  test('fingerprint is exact SHA-256 of DER bytes', () {
    const expected =
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';
    expect(matchesFingerprint([97, 98, 99], expected), isTrue);
    expect(matchesFingerprint([97, 98, 99], expected.toUpperCase()), isTrue);
    expect(matchesFingerprint([97, 98, 100], expected), isFalse);
    expect(
      matchesFingerprint([97, 98, 99], expected.substring(0, 63)),
      isFalse,
    );
  });

  test('remote auth MAC signs the wire transcript and returns hex', () {
    expect(
      authMac(List<int>.filled(32, 0), 'phone', 'nonce'),
      '83a80b0afbb8005ddc6a867cc7a75ec645580182550a805a7ea7cdcb09570b6c',
    );
  });

  test('groups sessions by explicit group or full working directory', () {
    final sessions = [
      Session.fromJson({'sid': '1', 'title': 'Alpha', 'cwd': r'C:\code\app'}),
      Session.fromJson({'sid': '2', 'title': 'Beta', 'cwd': r'D:\code\app'}),
      Session.fromJson({
        'sid': '3',
        'title': 'Gamma',
        'cwd': r'C:\code\lib',
        'group': 'Other',
        'pinned': true,
      }),
      Session.fromJson({
        'sid': '4',
        'title': 'Zeta',
        'cwd': r'C:\code\app',
        'pinned': true,
      }),
    ];
    final groups = groupSessions(sessions);
    expect(groups.map((g) => g.label), ['app', 'app', 'Other']);
    expect(groups.first.sessions.map((s) => s.sid), ['4', '1']);
    expect(groupSessions(sessions, 'beta').single.sessions.single.sid, '2');
    expect(groupSessions(sessions, 'C:\\code').length, 2);
  });
}
