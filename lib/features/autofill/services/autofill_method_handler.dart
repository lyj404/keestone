import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kpasslib/kpasslib.dart';

import '../../../core/providers/global_container.dart';
import '../../../core/utils/logger.dart';
import '../../database/providers/database_provider.dart';
import '../providers/autofill_provider.dart';

/// Coordinates a pending Android fill request with the existing vault UI.
class AutofillMethodHandler with WidgetsBindingObserver {
  static const _channel = MethodChannel('com.keestone.keestone/autofill');
  static AutofillMethodHandler? _instance;

  String? _token;
  bool _preparing = false;
  ProviderSubscription<AsyncValue<KdbxDatabase?>>? _database;
  ProviderSubscription<bool>? _enabled;

  AutofillMethodHandler._() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'vaultUnlockRequested') {
        unawaited(_checkRequest());
      }
    });
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => unawaited(_checkRequest()),
    );
  }

  static void register() {
    if (Platform.isAndroid) _instance ??= AutofillMethodHandler._();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_checkRequest());
  }

  Future<void> _checkRequest() async {
    try {
      final token = await _channel.invokeMethod<String>('pendingVaultUnlock');
      if (token == _token) return;
      _clear();
      if (token == null) return;
      _token = token;
      await globalContainer.read(autofillEnabledProvider.notifier).ready;
      if (token != _token) return;
      if (!globalContainer.read(autofillEnabledProvider)) {
        await _complete(token, false);
        return;
      }
      _enabled = globalContainer.listen(autofillEnabledProvider, (_, enabled) {
        if (!enabled) unawaited(_complete(token, false));
      });
      _database = globalContainer.listen(databaseProvider, (_, state) {
        if (state.asData?.value != null) unawaited(_publish(token));
      });
      if (globalContainer.read(databaseProvider).asData?.value != null) {
        await _publish(token);
      }
    } on MissingPluginException {
      // The cached engine can start before the Android activity attaches.
    } catch (error, stackTrace) {
      log.w(
        'Autofill unlock request failed',
        error: error,
        stackTrace: stackTrace,
      );
      final token = _token;
      if (token != null) await _complete(token, false);
    }
  }

  Future<void> _publish(String token) async {
    if (_preparing || _token != token) return;
    _preparing = true;
    var ready = false;
    try {
      ready = await globalContainer
          .read(databaseProvider.notifier)
          .prepareAutofillSnapshot();
    } catch (error, stackTrace) {
      log.w(
        'Autofill snapshot preparation failed',
        error: error,
        stackTrace: stackTrace,
      );
    }
    await _complete(token, ready);
  }

  Future<void> _complete(String token, bool ready) async {
    if (token != _token) return;
    _clear();
    try {
      await _channel.invokeMethod<void>('completeVaultUnlock', {
        'token': token,
        'ready': ready,
      });
    } on PlatformException catch (error) {
      log.w('Autofill unlock response failed', error: error);
    } on MissingPluginException {
      // The Android activity already detached from the engine.
    }
  }

  void _clear() {
    _token = null;
    _preparing = false;
    _database?.close();
    _enabled?.close();
    _database = null;
    _enabled = null;
  }
}
