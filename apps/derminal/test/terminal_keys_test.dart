import 'package:derminal/terminal_keys.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('sends the exact terminal editing and navigation bytes', () {
    const expected = {
      VtKey.escape: '\x1b',
      VtKey.tab: '\x09',
      VtKey.shiftTab: '\x1b[Z',
      VtKey.interrupt: '\x03',
      VtKey.enter: '\x0d',
      VtKey.backspace: '\x7f',
      VtKey.insert: '\x1b[2~',
      VtKey.delete: '\x1b[3~',
      VtKey.pageUp: '\x1b[5~',
      VtKey.pageDown: '\x1b[6~',
    };
    for (final entry in expected.entries) {
      expect(encodeVtKey(entry.key), entry.value, reason: entry.key.name);
    }
    expect(encodeVtKey(VtKey.backspace, backspaceIsBs: true), '\x08');
    expect(encodeVtKey(VtKey.tab, modifiers: {VtModifier.shift}), '\x1b[Z');
  });

  test('selects CSI or SS3 for all six cursor keys', () {
    const keys = [
      (VtKey.up, '\x1b[A', '\x1bOA', '\x1b[1;8A'),
      (VtKey.down, '\x1b[B', '\x1bOB', '\x1b[1;8B'),
      (VtKey.right, '\x1b[C', '\x1bOC', '\x1b[1;8C'),
      (VtKey.left, '\x1b[D', '\x1bOD', '\x1b[1;8D'),
      (VtKey.home, '\x1b[H', '\x1bOH', '\x1b[1;8H'),
      (VtKey.end, '\x1b[F', '\x1bOF', '\x1b[1;8F'),
    ];
    for (final (key, normal, application, modified) in keys) {
      expect(encodeVtKey(key), normal);
      expect(encodeVtKey(key, applicationCursor: true), application);
      expect(
        encodeVtKey(
          key,
          modifiers: {VtModifier.shift, VtModifier.alt, VtModifier.control},
          applicationCursor: true,
        ),
        modified,
      );
    }
  });

  test('uses the xterm modifier bits, including Meta', () {
    const cases = <(Set<VtModifier>, String)>[
      ({VtModifier.shift}, '\x1b[1;2A'),
      ({VtModifier.alt}, '\x1b[1;3A'),
      ({VtModifier.control}, '\x1b[1;5A'),
      ({VtModifier.meta}, '\x1b[1;9A'),
      ({VtModifier.shift, VtModifier.meta}, '\x1b[1;10A'),
      ({VtModifier.alt, VtModifier.control}, '\x1b[1;7A'),
      (
        {VtModifier.shift, VtModifier.alt, VtModifier.control, VtModifier.meta},
        '\x1b[1;16A',
      ),
    ];
    for (final (modifiers, expected) in cases) {
      expect(encodeVtKey(VtKey.up, modifiers: modifiers), expected);
    }
  });

  test('encodes F1 through F12 with and without modifiers', () {
    const keys = [
      (VtKey.f1, '\x1bOP', '\x1b[1;15P'),
      (VtKey.f2, '\x1bOQ', '\x1b[1;15Q'),
      (VtKey.f3, '\x1bOR', '\x1b[1;15R'),
      (VtKey.f4, '\x1bOS', '\x1b[1;15S'),
      (VtKey.f5, '\x1b[15~', '\x1b[15;15~'),
      (VtKey.f6, '\x1b[17~', '\x1b[17;15~'),
      (VtKey.f7, '\x1b[18~', '\x1b[18;15~'),
      (VtKey.f8, '\x1b[19~', '\x1b[19;15~'),
      (VtKey.f9, '\x1b[20~', '\x1b[20;15~'),
      (VtKey.f10, '\x1b[21~', '\x1b[21;15~'),
      (VtKey.f11, '\x1b[23~', '\x1b[23;15~'),
      (VtKey.f12, '\x1b[24~', '\x1b[24;15~'),
    ];
    for (final (key, normal, modified) in keys) {
      expect(encodeVtKey(key), normal);
      expect(
        encodeVtKey(
          key,
          modifiers: {VtModifier.alt, VtModifier.control, VtModifier.meta},
        ),
        modified,
      );
    }
  });

  test('sends all 32 C0 codes from the specified Control combinations', () {
    const keys = [
      VtKey.space,
      VtKey.a,
      VtKey.b,
      VtKey.c,
      VtKey.d,
      VtKey.e,
      VtKey.f,
      VtKey.g,
      VtKey.h,
      VtKey.i,
      VtKey.j,
      VtKey.k,
      VtKey.l,
      VtKey.m,
      VtKey.n,
      VtKey.o,
      VtKey.p,
      VtKey.q,
      VtKey.r,
      VtKey.s,
      VtKey.t,
      VtKey.u,
      VtKey.v,
      VtKey.w,
      VtKey.x,
      VtKey.y,
      VtKey.z,
      VtKey.leftBracket,
      VtKey.backslash,
      VtKey.rightBracket,
      VtKey.caret,
      VtKey.underscore,
    ];
    for (final (code, key) in keys.indexed) {
      expect(
        encodeVtKey(key, modifiers: {VtModifier.control}),
        String.fromCharCode(code),
      );
    }
    expect(
      encodeVtKey(VtKey.six, modifiers: {VtModifier.control, VtModifier.shift}),
      '\x1e',
    );
    expect(
      encodeVtKey(
        VtKey.minus,
        modifiers: {VtModifier.control, VtModifier.shift},
      ),
      '\x1f',
    );
  });

  test('applies Shift and Caps Lock, and prefixes Alt to printable input', () {
    expect(encodeVtKey(VtKey.a), 'a');
    expect(encodeVtKey(VtKey.a, modifiers: {VtModifier.shift}), 'A');
    expect(encodeVtKey(VtKey.a, capsLock: true), 'A');
    expect(
      encodeVtKey(VtKey.a, capsLock: true, modifiers: {VtModifier.shift}),
      'a',
    );
    expect(encodeVtKey(VtKey.one, capsLock: true), '1');
    expect(
      encodeVtKey(VtKey.one, modifiers: {VtModifier.shift, VtModifier.alt}),
      '\x1b!',
    );
    expect(
      encodeVtKey(VtKey.c, modifiers: {VtModifier.control, VtModifier.alt}),
      '\x1b\x03',
    );
  });

  test('uses plain or application codes for every number pad key', () {
    const keys = [
      (VtKey.pad0, '0', '\x1bOp'),
      (VtKey.pad1, '1', '\x1bOq'),
      (VtKey.pad2, '2', '\x1bOr'),
      (VtKey.pad3, '3', '\x1bOs'),
      (VtKey.pad4, '4', '\x1bOt'),
      (VtKey.pad5, '5', '\x1bOu'),
      (VtKey.pad6, '6', '\x1bOv'),
      (VtKey.pad7, '7', '\x1bOw'),
      (VtKey.pad8, '8', '\x1bOx'),
      (VtKey.pad9, '9', '\x1bOy'),
      (VtKey.padAdd, '+', '\x1bOk'),
      (VtKey.padSubtract, '-', '\x1bOm'),
      (VtKey.padMultiply, '*', '\x1bOj'),
      (VtKey.padDivide, '/', '\x1bOo'),
      (VtKey.padDecimal, '.', '\x1bOn'),
      (VtKey.padComma, ',', '\x1bOl'),
      (VtKey.padEnter, '\r', '\x1bOM'),
    ];
    for (final (key, plain, application) in keys) {
      expect(encodeVtKey(key), plain);
      expect(encodeVtKey(key, applicationKeypad: true), application);
    }
  });

  test('does not send Print Screen, Pause, Windows or bare modifiers', () {
    for (final key in [
      VtKey.printScreen,
      VtKey.pause,
      VtKey.windows,
      VtKey.meta,
      VtKey.control,
      VtKey.alt,
      VtKey.shift,
      VtKey.capsLock,
    ]) {
      expect(encodeVtKey(key), isNull);
    }
  });
}
