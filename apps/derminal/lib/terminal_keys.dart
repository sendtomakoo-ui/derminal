enum VtModifier {
  shift('Shift', 1),
  alt('Alt', 2),
  control('Control', 4),
  meta('Meta', 8);

  const VtModifier(this.label, this.bit);
  final String label;
  final int bit;
}

enum VtKey {
  escape('Esc', 'Escape'),
  tab('Tab'),
  shiftTab('Shift+Tab', 'Shift plus Tab'),
  interrupt('Ctrl+C', 'Control plus C'),
  enter('Enter'),
  backspace('Bksp', 'Backspace'),
  insert('Ins', 'Insert'),
  delete('Del', 'Delete'),
  pageUp('PgUp', 'Page Up'),
  pageDown('PgDn', 'Page Down'),
  home('Home'),
  end('End'),
  up('↑', 'Up arrow'),
  down('↓', 'Down arrow'),
  right('→', 'Right arrow'),
  left('←', 'Left arrow'),
  f1('F1'),
  f2('F2'),
  f3('F3'),
  f4('F4'),
  f5('F5'),
  f6('F6'),
  f7('F7'),
  f8('F8'),
  f9('F9'),
  f10('F10'),
  f11('F11'),
  f12('F12'),
  control('Ctrl', 'Control'),
  alt('Alt'),
  shift('Shift'),
  meta('Meta'),
  capsLock('Caps', 'Caps Lock'),
  printScreen('PrtSc', 'Print Screen'),
  pause('Pause'),
  windows('Win', 'Windows key'),
  a('a'),
  b('b'),
  c('c'),
  d('d'),
  e('e'),
  f('f'),
  g('g'),
  h('h'),
  i('i'),
  j('j'),
  k('k'),
  l('l'),
  m('m'),
  n('n'),
  o('o'),
  p('p'),
  q('q'),
  r('r'),
  s('s'),
  t('t'),
  u('u'),
  v('v'),
  w('w'),
  x('x'),
  y('y'),
  z('z'),
  zero('0'),
  one('1'),
  two('2'),
  three('3'),
  four('4'),
  five('5'),
  six('6'),
  seven('7'),
  eight('8'),
  nine('9'),
  space('Space'),
  minus('-', 'Minus'),
  equal('=', 'Equals'),
  leftBracket('[', 'Left bracket'),
  rightBracket(']', 'Right bracket'),
  backslash('\\', 'Backslash'),
  semicolon(';', 'Semicolon'),
  quote("'", 'Apostrophe'),
  comma(',', 'Comma'),
  period('.', 'Period'),
  slash('/', 'Slash'),
  grave('`', 'Backtick'),
  exclamation('!', 'Exclamation mark'),
  at('@', 'At sign'),
  hash('#', 'Number sign'),
  dollar(r'$', 'Dollar sign'),
  percent('%', 'Percent sign'),
  caret('^', 'Caret'),
  ampersand('&', 'Ampersand'),
  star('*', 'Asterisk'),
  leftParen('(', 'Left parenthesis'),
  rightParen(')', 'Right parenthesis'),
  underscore('_', 'Underscore'),
  plus('+', 'Plus'),
  leftBrace('{', 'Left brace'),
  rightBrace('}', 'Right brace'),
  pipe('|', 'Vertical bar'),
  colon(':', 'Colon'),
  doubleQuote('"', 'Quotation mark'),
  less('<', 'Less than'),
  greater('>', 'Greater than'),
  question('?', 'Question mark'),
  tilde('~', 'Tilde'),
  pad0('0', 'Number pad 0'),
  pad1('1', 'Number pad 1'),
  pad2('2', 'Number pad 2'),
  pad3('3', 'Number pad 3'),
  pad4('4', 'Number pad 4'),
  pad5('5', 'Number pad 5'),
  pad6('6', 'Number pad 6'),
  pad7('7', 'Number pad 7'),
  pad8('8', 'Number pad 8'),
  pad9('9', 'Number pad 9'),
  padAdd('+', 'Number pad Add'),
  padSubtract('-', 'Number pad Subtract'),
  padMultiply('*', 'Number pad Multiply'),
  padDivide('/', 'Number pad Divide'),
  padDecimal('.', 'Number pad Decimal'),
  padComma(',', 'Number pad Comma'),
  padEnter('Enter', 'Number pad Enter');

  const VtKey(this.label, [String? spokenName])
    : spokenName = spokenName ?? label;
  final String label;
  final String spokenName;

  bool get isLetter => index >= a.index && index <= z.index;
  bool get isUnsupported =>
      this == printScreen || this == pause || this == windows;
  bool get repeats => switch (this) {
    up || down || left || right || backspace || delete => true,
    _ => false,
  };
  VtModifier? get modifier => switch (this) {
    shift => VtModifier.shift,
    alt => VtModifier.alt,
    control => VtModifier.control,
    meta => VtModifier.meta,
    _ => null,
  };
}

const _esc = '\x1b';
const _csi = '$_esc[';
const _ss3 = '${_esc}O';

const _cursor = {
  VtKey.up: 'A',
  VtKey.down: 'B',
  VtKey.right: 'C',
  VtKey.left: 'D',
  VtKey.home: 'H',
  VtKey.end: 'F',
};
const _tilde = {
  VtKey.insert: 2,
  VtKey.delete: 3,
  VtKey.pageUp: 5,
  VtKey.pageDown: 6,
  VtKey.f5: 15,
  VtKey.f6: 17,
  VtKey.f7: 18,
  VtKey.f8: 19,
  VtKey.f9: 20,
  VtKey.f10: 21,
  VtKey.f11: 23,
  VtKey.f12: 24,
};
const _shifted = {
  VtKey.zero: ')',
  VtKey.one: '!',
  VtKey.two: '@',
  VtKey.three: '#',
  VtKey.four: r'$',
  VtKey.five: '%',
  VtKey.six: '^',
  VtKey.seven: '&',
  VtKey.eight: '*',
  VtKey.nine: '(',
  VtKey.minus: '_',
  VtKey.equal: '+',
  VtKey.leftBracket: '{',
  VtKey.rightBracket: '}',
  VtKey.backslash: '|',
  VtKey.semicolon: ':',
  VtKey.quote: '"',
  VtKey.comma: '<',
  VtKey.period: '>',
  VtKey.slash: '?',
  VtKey.grave: '~',
};

/// Encodes one PTY key. A null result means no VT sequence is defined here.
String? encodeVtKey(
  VtKey key, {
  Set<VtModifier> modifiers = const {},
  bool capsLock = false,
  bool applicationCursor = false,
  bool applicationKeypad = false,
  bool backspaceIsBs = false,
}) {
  final m = modifiers.fold(1, (sum, modifier) => sum + modifier.bit);
  final shift = modifiers.contains(VtModifier.shift);
  if (_cursor[key] case final String end) {
    return m == 1
        ? '${applicationCursor ? _ss3 : _csi}$end'
        : '${_csi}1;$m$end';
  }
  if (key.index >= VtKey.f1.index && key.index <= VtKey.f4.index) {
    final end = 'PQRS'[key.index - VtKey.f1.index];
    return m == 1 ? '$_ss3$end' : '${_csi}1;$m$end';
  }
  if (_tilde[key] case final int number) {
    return '$_csi$number${m == 1 ? '' : ';$m'}~';
  }

  switch (key) {
    case VtKey.escape:
      return _esc;
    case VtKey.tab:
      return shift ? '${_csi}Z' : '\t';
    case VtKey.shiftTab:
      return '${_csi}Z';
    case VtKey.enter:
      return '\r';
    case VtKey.interrupt:
      return '\x03';
    case VtKey.backspace:
      return backspaceIsBs ? '\x08' : '\x7f';
    default:
      break;
  }
  if (key.index >= VtKey.pad0.index) {
    if (applicationKeypad) {
      return '$_ss3${'pqrstuvwxykmjonlM'[key.index - VtKey.pad0.index]}';
    }
    if (key == VtKey.padEnter) return '\r';
  }
  // Meta has no distinct printable encoding in this mapping. Do not silently
  // turn a Meta chord into a plain keystroke.
  if (modifiers.contains(VtModifier.meta)) return null;
  var char = key == VtKey.space
      ? ' '
      : key.isLetter
      ? (shift != capsLock ? key.label.toUpperCase() : key.label)
      : (shift ? _shifted[key] : null) ?? key.label;
  if (char.length != 1) return null;
  if (modifiers.contains(VtModifier.control)) {
    final code = char.toUpperCase().codeUnitAt(0);
    if (code == 32) {
      char = '\x00';
    } else if (code >= 65 && code <= 95) {
      char = String.fromCharCode(code & 31);
    } else {
      return null;
    }
  }
  return modifiers.contains(VtModifier.alt) ? '$_esc$char' : char;
}
