import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kpasslib/kpasslib.dart';

import '../../../core/providers/global_container.dart';
import '../../../core/router/app_router.dart';
import '../../../l10n/app_localizations.dart';
import '../../../core/utils/logger.dart';
import '../../database/providers/database_provider.dart';
import '../providers/autofill_provider.dart';

/// Coordinates a pending Android fill request with the existing vault UI.
class AutofillMethodHandler with WidgetsBindingObserver {
  static const _channel = MethodChannel('com.keestone.keestone/autofill');
  static AutofillMethodHandler? _instance;

  String? _token;
  bool _preparing = false;
  bool _completing = false;
  DialogRoute<String>? _picker;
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
      final request = await _channel.invokeMapMethod<String, Object?>(
        'pendingVaultUnlock',
      );
      final token = request?['token'] as String?;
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
      final target = request?['target'] as String?;
      Future<void> advance(KdbxDatabase database) => target == null
          ? _publish(token)
          : _pick(
              token,
              database,
              target,
              request?['username'] == true,
              request?['password'] == true,
            );
      _database = globalContainer.listen(databaseProvider, (previous, state) {
        final database = state.asData?.value;
        if (database != null) {
          unawaited(advance(database));
        } else if (previous?.asData?.value != null && target != null) {
          unawaited(_complete(token, false));
        }
      });
      final database = globalContainer.read(databaseProvider).asData?.value;
      if (database != null) await advance(database);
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

  Future<void> _pick(
    String token,
    KdbxDatabase database,
    String target,
    bool username,
    bool password,
  ) async {
    if (_preparing || _token != token) return;
    _preparing = true;
    await WidgetsBinding.instance.endOfFrame;
    if (_token != token) return;
    final navigator = rootNavigatorKey.currentState;
    if (navigator == null ||
        !navigator.mounted ||
        !identical(
          globalContainer.read(databaseProvider).asData?.value,
          database,
        )) {
      await _complete(token, false);
      return;
    }
    final service = globalContainer.read(databaseServiceProvider);
    final entries = service.allEntries
        .where(
          (entry) =>
              !service.isInRecycleBin(entry) &&
              ((username &&
                      (entry.fields['UserName']?.text.isNotEmpty ?? false)) ||
                  (password &&
                      (entry.fields['Password']?.text.isNotEmpty ?? false))),
        )
        .map(
          (entry) => (
            uuid: entry.uuid.string,
            title: entry.fields['Title']?.text ?? '',
            username: entry.fields['UserName']?.text ?? '',
          ),
        )
        .toList();
    final route = DialogRoute<String>(
      context: navigator.context,
      builder: (_) => _AutofillEntryPicker(target: target, entries: entries),
    );
    _picker = route;
    final uuid = await navigator.push(route);
    if (_token != token) return;
    _picker = null;
    _preparing = false;
    if (uuid == null ||
        !identical(
          globalContainer.read(databaseProvider).asData?.value,
          database,
        )) {
      await _complete(token, false);
    } else {
      await _publish(token, uuid: uuid);
    }
  }

  Future<void> _publish(String token, {String? uuid}) async {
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
    await _complete(token, ready, uuid: uuid);
  }

  Future<void> _complete(String token, bool ready, {String? uuid}) async {
    if (token != _token || _completing) return;
    _completing = true;
    try {
      await _channel.invokeMethod<void>('completeVaultUnlock', {
        'token': token,
        'ready': ready,
        'uuid': uuid,
      });
    } on PlatformException catch (error) {
      log.w('Autofill unlock response failed', error: error);
    } on MissingPluginException {
      // The Android activity already detached from the engine.
    } finally {
      if (_token == token) _clear();
    }
  }

  void _clear() {
    _token = null;
    _preparing = false;
    _completing = false;
    final picker = _picker;
    _picker = null;
    if (picker != null && picker.isActive) {
      picker.navigator?.removeRoute(picker);
    }
    _database?.close();
    _enabled?.close();
    _database = null;
    _enabled = null;
  }
}

typedef _PickerEntry = ({String uuid, String title, String username});

class _AutofillEntryPicker extends StatefulWidget {
  const _AutofillEntryPicker({required this.target, required this.entries});

  final String target;
  final List<_PickerEntry> entries;

  @override
  State<_AutofillEntryPicker> createState() => _AutofillEntryPickerState();
}

class _AutofillEntryPickerState extends State<_AutofillEntryPicker> {
  String _search = '';

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final entries = widget.entries
        .where(
          (entry) =>
              entry.title.toLowerCase().contains(_search) ||
              entry.username.toLowerCase().contains(_search),
        )
        .toList();
    return AlertDialog(
      title: Text(l10n.autofillChooseEntry),
      content: SizedBox(
        width: 400,
        height: 350,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.target),
            const SizedBox(height: 8),
            TextField(
              decoration: InputDecoration(hintText: l10n.searchEntries),
              onChanged: (value) =>
                  setState(() => _search = value.trim().toLowerCase()),
            ),
            Expanded(
              child: entries.isEmpty
                  ? Center(child: Text(l10n.noResults))
                  : ListView.builder(
                      itemCount: entries.length,
                      itemBuilder: (context, index) {
                        final entry = entries[index];
                        return ListTile(
                          title: Text(
                            entry.title.isEmpty ? entry.username : entry.title,
                          ),
                          subtitle:
                              entry.title.isEmpty || entry.username.isEmpty
                              ? null
                              : Text(entry.username),
                          onTap: () => Navigator.of(context).pop(entry.uuid),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
      ],
    );
  }
}
