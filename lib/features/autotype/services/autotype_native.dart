import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;

import '../../../core/theme/theme_seed.dart';
import '../data/autotype_sequence.dart';
import '../data/autotype_hotkey.dart';

/// Whether the current platform supports the native side of AutoType.
/// Windows uses SendInput and Linux supports X11 sessions.
/// macOS AutoType is paused while focus validation moves to a helper process.
bool get autotypePlatformSupported =>
    defaultTargetPlatform == TargetPlatform.windows ||
    defaultTargetPlatform == TargetPlatform.linux;

/// Whether the current Linux session runs Wayland, which cannot support
/// AutoType (no input injection / global hotkeys). Always false on other
/// platforms.
bool get autotypeSessionUnsupported {
  if (defaultTargetPlatform != TargetPlatform.linux) return false;
  // Prefer the explicit session-type variable; fall back to the presence
  // of a Wayland socket when it is unset.
  final sessionType = Platform.environment['XDG_SESSION_TYPE'];
  if (sessionType != null && sessionType.isNotEmpty) {
    return sessionType.toLowerCase() == 'wayland';
  }
  return Platform.environment['WAYLAND_DISPLAY']?.isNotEmpty == true;
}

/// Thin wrapper over the native "keestone/autotype" method channel.
class AutoTypeNative {
  static const _channel = MethodChannel('keestone/autotype');

  /// Fires when the configured global hotkey is pressed.
  static final _hotkeyStream = StreamController<int>.broadcast();
  static final _pickerActivityStream = StreamController<void>.broadcast();

  static bool _listening = false;

  static Stream<int> get hotkeyPressed {
    _listen();
    return _hotkeyStream.stream;
  }

  static Stream<void> get pickerActivity {
    _listen();
    return _pickerActivityStream.stream;
  }

  static void _listen() {
    if (!_listening) {
      _listening = true;
      _channel.setMethodCallHandler((call) async {
        final id = call.arguments;
        if (call.method == 'hotkeyPressed' && id is int) {
          _hotkeyStream.add(id);
        } else if (call.method == 'pickerActivity') {
          _pickerActivityStream.add(null);
        }
        return null;
      });
    }
  }

  /// Whether the native side successfully registered the global hotkey.
  /// Returns false on Wayland sessions (X11-only on Linux), when the hotkey
  /// is taken by another app, or when the native handler is missing (e.g.
  /// platform without the channel).
  static Future<bool> setHotkey(AutoTypeHotkey? hotkey) async {
    if (!autotypePlatformSupported) return false;
    try {
      return await _channel.invokeMethod<bool>(
            'setHotkey',
            hotkey?.nativeArguments,
          ) ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Claims the window snapshot taken by the native hotkey callback.
  static Future<bool> claimTarget(int id) => _flag('claimTarget', id);

  static Future<int?> showPicker({
    required String title,
    required String search,
    required String noResults,
    required String cancel,
    required String hotkey,
    required List<List<String>> entries,
    ({bool dark, ThemeSeed seed, String locale, String fontLanguage})?
    windowsAppearance,
  }) => _channel.invokeMethod<int>('showPicker', {
    'title': title,
    'search': search,
    'noResults': noResults,
    'cancel': cancel,
    'hotkey': hotkey,
    'entries': entries,
    if (windowsAppearance case final appearance?) ...{
      'dark': appearance.dark,
      'seed': appearance.seed.name,
      'locale': appearance.locale,
      'fontLanguage': appearance.fontLanguage,
    },
  });

  static Future<void> cancelPicker() => _channel.invokeMethod('cancelPicker');

  static Future<void> restoreTarget() => _channel.invokeMethod('restoreTarget');

  static Future<bool> targetReady() => _flag('targetReady');

  static Future<void> endSession() => _channel.invokeMethod('endSession');

  static Future<bool> _flag(String method, [int? id]) async =>
      await _channel.invokeMethod<bool>(method, id) ?? false;

  /// Executes a full parsed action list against the native typer.
  static Future<void> performActions(
    List<AutoTypeAction> actions, {
    required bool Function() canContinue,
  }) => runAutoTypeActions(actions, (action) async {
    if (!canContinue()) throw PlatformException(code: 'session_ended');
    switch (action) {
      case TypeText(:final text):
        await _channel.invokeMethod<void>('typeText', text);
      case PressKey(:final key):
        await _channel.invokeMethod<void>('pressKey', key);
      case Pause():
        break; // handled inside runAutoTypeActions
      case ClearCurrentField():
        await _channel.invokeMethod<void>('clearField');
    }
  });
}
