import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class AutoTypeHotkey {
  static const standard = AutoTypeHotkey._('A', 3);
  static const _keys = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ1234567890';
  static const _functions = [
    LogicalKeyboardKey.f1,
    LogicalKeyboardKey.f2,
    LogicalKeyboardKey.f3,
    LogicalKeyboardKey.f4,
    LogicalKeyboardKey.f5,
    LogicalKeyboardKey.f6,
    LogicalKeyboardKey.f7,
    LogicalKeyboardKey.f8,
    LogicalKeyboardKey.f9,
    LogicalKeyboardKey.f10,
    LogicalKeyboardKey.f11,
    LogicalKeyboardKey.f12,
  ];

  final String key;
  // Native channel bits are Ctrl, Alt/Option, Shift and Meta respectively.
  final int modifiers;
  final String? _macPosition;

  const AutoTypeHotkey._(this.key, this.modifiers, [this._macPosition]);

  static bool _validKey(String key) =>
      (key.length == 1 && _keys.contains(key)) ||
      _functions.any((function) => function.keyLabel == key);

  static bool _validModifiers(int mask) =>
      mask >= 0 && mask <= 15 && (mask & 11) != 0;

  static AutoTypeHotkey? fromEvent(KeyDownEvent event) {
    final keyboard = HardwareKeyboard.instance;
    final mask =
        (keyboard.isControlPressed ? 1 : 0) |
        (keyboard.isAltPressed ? 2 : 0) |
        (keyboard.isShiftPressed ? 4 : 0) |
        (keyboard.isMetaPressed ? 8 : 0);
    final position = event.physicalKey.usbHidUsage - 0x70004;
    final label = event.logicalKey.keyLabel.toUpperCase();
    // Some layouts report the symbol printed by a shifted number key.
    final key = !_validKey(label) && position >= 26 && position < _keys.length
        ? _keys[position]
        : label;
    if (!_validModifiers(mask) || !_validKey(key)) return null;
    final isMac = defaultTargetPlatform == TargetPlatform.macOS;
    if (isMac &&
        key.length == 1 &&
        (position < 0 || position >= _keys.length)) {
      return null;
    }
    return AutoTypeHotkey._(
      key,
      mask,
      isMac && key.length == 1 ? _keys[position] : null,
    );
  }

  String get label {
    final mac = defaultTargetPlatform == TargetPlatform.macOS;
    return [
      if (modifiers & 1 != 0) 'Ctrl',
      if (modifiers & 2 != 0) mac ? 'Option' : 'Alt',
      if (modifiers & 4 != 0) 'Shift',
      if (modifiers & 8 != 0)
        switch (defaultTargetPlatform) {
          TargetPlatform.macOS => 'Cmd',
          TargetPlatform.windows => 'Win',
          _ => 'Super',
        },
      key,
    ].join('+');
  }

  List<Object> get nativeArguments => [
    if (defaultTargetPlatform == TargetPlatform.macOS)
      _macPosition ?? key
    else
      key,
    modifiers,
  ];

  String encode() => jsonEncode([key, modifiers, _macPosition]);

  static AutoTypeHotkey decode(String? value) {
    if (value == null) return standard;
    try {
      final data = jsonDecode(value);
      if (data case [String key, int mask, String? position]
          when _validKey(key) &&
              _validModifiers(mask) &&
              (position == null || _validKey(position))) {
        return AutoTypeHotkey._(key, mask, position);
      }
    } on FormatException {
      return standard;
    }
    return standard;
  }
}
