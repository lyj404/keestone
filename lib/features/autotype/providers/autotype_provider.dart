import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:kpasslib/kpasslib.dart';

import '../../../core/utils/logger.dart';
import '../../../core/utils/secure_storage_helper.dart';
import '../../database/data/database_service.dart';
import '../../database/providers/database_provider.dart';
import '../data/autotype_sequence.dart';
import '../data/autotype_hotkey.dart';
import '../services/autotype_native.dart';

/// AutoType runtime state surfaced to settings and dialogs.
class AutoTypeStatus {
  final bool enabled;
  final bool hotkeyRegistered;
  final bool updating;
  final AutoTypeHotkey hotkey;

  const AutoTypeStatus({
    required this.enabled,
    required this.hotkeyRegistered,
    this.updating = false,
    this.hotkey = AutoTypeHotkey.standard,
  });
}

/// Coordinates the saved preference and the desktop AutoType session.
class AutoTypeService {
  static const _storage = SecureStorageHelper();
  static const _enabledKey = 'autotype_enabled';
  static const _hotkeyKey = 'autotype_hotkey';

  final Ref ref;
  Future<void>? _initialization;
  StreamSubscription<int>? _hotkeySub;
  bool _enabled = false;
  AutoTypeHotkey _hotkey = AutoTypeHotkey.standard;
  bool _hotkeyRegistered = false;
  bool _updating = true;
  bool _running = false;
  int _enableGeneration = 0;

  /// When set by the host app, invoked instead of the built-in dialog so the
  /// UI layer controls how entries are presented.
  Future<KdbxEntry?> Function(
    List<KdbxEntry> candidates,
    bool Function() canContinue,
  )?
  pickEntry;
  Future<void> Function(String code)? showError;

  AutoTypeService(this.ref);

  AutoTypeStatus get status => AutoTypeStatus(
    enabled: _enabled,
    hotkeyRegistered: _hotkeyRegistered,
    updating: _updating,
    hotkey: _hotkey,
  );

  void _publishStatus() {
    if (ref.mounted) ref.read(autoTypeStatusProvider.notifier).state = status;
  }

  Future<void> initialize() => _initialization ??= _load();

  Future<void> _load() async {
    try {
      final value = await _storage.read(key: _enabledKey);
      _hotkey = AutoTypeHotkey.decode(await _storage.read(key: _hotkeyKey));
      if (ref.mounted) await _applyEnabled(value == 'true');
    } finally {
      _updating = false;
      _publishStatus();
    }
  }

  /// Persist before changing the runtime state so a failed write leaves the
  /// switch and hotkey listener at their previous setting.
  Future<void> setEnabled(bool enabled) async {
    if (!autotypePlatformSupported) return;
    await initialize();
    if (!ref.mounted || _updating || _enabled == enabled) return;
    _updating = true;
    _publishStatus();
    try {
      await _storage.write(
        key: _enabledKey,
        value: enabled.toString(),
        allowDeleteOnRetry: false,
      );
      if (ref.mounted) await _applyEnabled(enabled);
    } finally {
      _updating = false;
      _publishStatus();
    }
  }

  Future<void> _applyEnabled(bool enabled) async {
    _enableGeneration++;
    _enabled = enabled && autotypePlatformSupported;
    if (_enabled && !autotypeSessionUnsupported) {
      _hotkeySub ??= AutoTypeNative.hotkeyPressed.listen(_onHotkey);
      _hotkeyRegistered = await AutoTypeNative.setHotkey(_hotkey);
    } else {
      if (_hotkeyRegistered) await AutoTypeNative.setHotkey(null);
      await _hotkeySub?.cancel();
      _hotkeySub = null;
      _hotkeyRegistered = false;
    }
  }

  /// The runner keeps the previous registration if the replacement is taken.
  Future<bool> setHotkey(AutoTypeHotkey hotkey) async {
    if (!autotypePlatformSupported) return false;
    await initialize();
    if (!ref.mounted || _updating) return false;
    if (hotkey.encode() == _hotkey.encode() &&
        (!_enabled || _hotkeyRegistered)) {
      return true;
    }
    _updating = true;
    _publishStatus();
    final wasRegistered = _hotkeyRegistered;
    try {
      if (_enabled && !await AutoTypeNative.setHotkey(hotkey)) return false;
      try {
        await _storage.write(
          key: _hotkeyKey,
          value: hotkey.encode(),
          allowDeleteOnRetry: false,
        );
      } catch (_) {
        if (_enabled) {
          final restored = await AutoTypeNative.setHotkey(
            wasRegistered ? _hotkey : null,
          );
          if (!restored) await AutoTypeNative.setHotkey(null);
          _hotkeyRegistered = wasRegistered && restored;
        }
        rethrow;
      }
      _hotkey = hotkey;
      _hotkeyRegistered = _enabled;
      _enableGeneration++;
      return true;
    } finally {
      _updating = false;
      _publishStatus();
    }
  }

  Future<void> _onHotkey(int id) async {
    if (!_enabled ||
        !_hotkeyRegistered ||
        _updating ||
        _running ||
        !ref.mounted) {
      return;
    }
    final picker = pickEntry;
    final unlocked = ref.read(databaseProvider).asData?.value;
    if (picker == null || unlocked == null) return;
    final database = ref.read(databaseProvider.notifier);
    final session = database.session;
    final enableGeneration = _enableGeneration;
    final service = ref.read(databaseServiceProvider);
    final candidates = [
      for (final entry in service.allEntries)
        if (!service.isInRecycleBin(entry)) entry,
    ];
    if (candidates.isEmpty) return;

    bool canContinue() =>
        ref.mounted &&
        _enableGeneration == enableGeneration &&
        database.session == session &&
        identical(ref.read(databaseProvider).asData?.value, unlocked);

    _running = true;
    try {
      if (!await AutoTypeNative.claimTarget(id)) {
        throw PlatformException(code: 'target_unavailable');
      }
      try {
        KdbxEntry? entry;
        try {
          if (canContinue()) entry = await picker(candidates, canContinue);
        } finally {
          await AutoTypeNative.restoreTarget();
        }
        if (entry == null || !canContinue()) return;
        final wait = Stopwatch()..start();
        while (!await AutoTypeNative.targetReady()) {
          if (!canContinue()) return;
          if (wait.elapsed >= const Duration(seconds: 1)) {
            throw PlatformException(code: 'target_unavailable');
          }
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        if (!canContinue()) return;
        final liveEntry = service.findEntryByUuid(entry.uuid);
        if (liveEntry == null || service.isInRecycleBin(liveEntry)) return;
        await _typeEntry(liveEntry, canContinue: canContinue);
      } finally {
        await AutoTypeNative.endSession();
      }
    } on PlatformException catch (error) {
      if (error.code != 'session_ended') await _reportFailure(error.code);
    } catch (_) {
      await _reportFailure('internal_error');
    } finally {
      _running = false;
    }
  }

  Future<void> _reportFailure(String code) async {
    log.w('AutoType stopped: $code');
    if (!ref.mounted) return;
    try {
      await showError?.call(code);
    } catch (_) {
      log.w('AutoType error notification failed');
    }
  }

  Future<void> _typeEntry(
    KdbxEntry entry, {
    required bool Function() canContinue,
  }) async {
    final sequence = entry.autoType.defaultSequence?.isNotEmpty == true
        ? entry.autoType.defaultSequence!
        : defaultAutoTypeSequence;
    final tokens = parseAutoTypeSequence(sequence);
    final actions = buildAutoTypeActions(
      tokens: tokens,
      username: entry.fields['UserName']?.text,
      password: entry.fields['Password']?.text,
      title: entry.fields['Title']?.text,
      url: entry.fields['URL']?.text,
      notes: entry.fields['Notes']?.text,
      totp: null,
    );
    await AutoTypeNative.performActions(actions, canContinue: canContinue);
  }

  /// Persists a custom sequence on the entry using the standard KDBX
  /// AutoType structure (defaultSequence), or clears it when equal to the
  /// built-in default.
  void saveSequence(KdbxEntry entry, String sequence, DatabaseService db) {
    final trimmed = sequence.trim();
    if (trimmed.isEmpty || trimmed == defaultAutoTypeSequence) {
      entry.autoType.defaultSequence = null;
    } else {
      entry.autoType.enabled = true;
      entry.autoType.defaultSequence = trimmed;
    }
    db.markDirty();
  }

  /// Custom sequence for the entry, or null when using the default.
  String? loadSequence(KdbxEntry entry) {
    final seq = entry.autoType.defaultSequence;
    return seq == null || seq.isEmpty ? null : seq;
  }

  void dispose() {
    _hotkeySub?.cancel();
  }
}

final autoTypeServiceProvider = Provider<AutoTypeService>((ref) {
  final service = AutoTypeService(ref);
  ref.onDispose(service.dispose);
  return service;
});

/// Reactive AutoType status for settings UI.
final autoTypeStatusProvider = StateProvider<AutoTypeStatus>(
  (ref) => const AutoTypeStatus(
    enabled: false,
    hotkeyRegistered: false,
    updating: true,
  ),
);
