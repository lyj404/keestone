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
import 'autofill_app_association.dart';

/// Coordinates a pending Android fill request with the existing vault UI.
class AutofillMethodHandler with WidgetsBindingObserver {
  static const _channel = MethodChannel('com.keestone.keestone/autofill');
  static AutofillMethodHandler? _instance;

  String? _token;
  bool _preparing = false;
  bool _completing = false;
  DialogRoute<AutofillEntrySelection>? _picker;
  DialogRoute<void>? _notice;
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
              request?['associationPackage'] as String?,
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
    String? associationPackage,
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
    final route = DialogRoute<AutofillEntrySelection>(
      context: navigator.context,
      builder: (_) => AutofillEntryPicker(
        target: target,
        entries: entries,
        associationPackage: associationPackage,
      ),
    );
    _picker = route;
    final selection = await navigator.push(route);
    if (_token != token) return;
    _picker = null;
    if (selection == null ||
        !identical(
          globalContainer.read(databaseProvider).asData?.value,
          database,
        )) {
      await _complete(token, false);
    } else {
      final result = await AutofillAppAssociation.remember(
        remember: selection.rememberApp,
        packageName: associationPackage,
        entryUuid: selection.uuid,
        service: service,
        database: database,
        isCurrent: () =>
            _token == token &&
            identical(
              globalContainer.read(databaseProvider).asData?.value,
              database,
            ),
        save: (mutate, onLocalCommitted) => globalContainer
            .read(databaseProvider.notifier)
            .saveWithLocalCommit(
              database: database,
              mutate: mutate,
              onLocalCommitted: onLocalCommitted,
            ),
      );
      if (_token != token) return;
      if (result == AutofillAssociationResult.unavailable) {
        await _complete(token, false);
        return;
      }
      if (result == AutofillAssociationResult.failed ||
          result == AutofillAssociationResult.savedLocally) {
        if (!navigator.mounted) {
          await _complete(token, false);
          return;
        }
        final l10n = AppLocalizations.of(navigator.context)!;
        final notice = DialogRoute<void>(
          context: navigator.context,
          builder: (context) => AlertDialog(
            content: Text(
              result == AutofillAssociationResult.failed
                  ? l10n.autofillRememberAppFailed
                  : l10n.autofillRememberAppSyncFailed,
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: Text(l10n.confirm),
              ),
            ],
          ),
        );
        _notice = notice;
        await navigator.push(notice);
        if (_token != token) return;
        _notice = null;
      }
      if (!identical(
        globalContainer.read(databaseProvider).asData?.value,
        database,
      )) {
        await _complete(token, false);
        return;
      }
      _preparing = false;
      await _publish(token, uuid: selection.uuid);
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
    final notice = _notice;
    _notice = null;
    if (notice != null && notice.isActive) {
      notice.navigator?.removeRoute(notice);
    }
    _database?.close();
    _enabled?.close();
    _database = null;
    _enabled = null;
  }
}

typedef AutofillPickerEntry = ({String uuid, String title, String username});
typedef AutofillEntrySelection = ({String uuid, bool rememberApp});

class AutofillEntryPicker extends StatefulWidget {
  const AutofillEntryPicker({
    super.key,
    required this.target,
    required this.entries,
    this.associationPackage,
  });

  final String target;
  final List<AutofillPickerEntry> entries;
  final String? associationPackage;

  @override
  State<AutofillEntryPicker> createState() => _AutofillEntryPickerState();
}

class _AutofillEntryPickerState extends State<AutofillEntryPicker> {
  String _search = '';
  bool _rememberApp = false;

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
            if (AutofillAppAssociation.isValidPackage(
              widget.associationPackage,
            ))
              CheckboxListTile(
                title: Text(l10n.autofillRememberApp),
                subtitle: Text(widget.associationPackage!),
                value: _rememberApp,
                onChanged: (value) =>
                    setState(() => _rememberApp = value ?? false),
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
              ),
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
                          onTap: () => Navigator.of(
                            context,
                          ).pop((uuid: entry.uuid, rememberApp: _rememberApp)),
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
