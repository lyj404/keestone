import 'dart:async';
// The window_manager 0.6 compatibility bridge preserves existing window behavior.
// ignore_for_file: deprecated_member_use

import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MethodChannel, rootBundle;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:window_manager/legacy.dart';

import 'app.dart';
import 'core/crypto/crypto_service.dart';
import 'core/providers/auto_lock_provider.dart';
import 'core/providers/global_container.dart';
import 'core/providers/locale_provider.dart';
import 'features/about/app_update_service.dart';
import 'features/autofill/services/autofill_method_handler.dart';
import 'features/autotype/providers/autotype_provider.dart';
import 'features/autotype/services/autotype_native.dart';
import 'features/autotype/widgets/autotype_picker.dart';
import 'core/utils/clipboard_utils.dart';
import 'core/utils/legacy_migration.dart';
import 'core/utils/logger.dart';
import 'core/utils/secure_store.dart';
import 'core/providers/close_behavior_provider.dart';
import 'core/router/app_router.dart';
import 'core/services/notification_service.dart';
import 'core/tray_service.dart';
import 'core/providers/theme_provider.dart';
import 'core/theme/theme_seed.dart';
import 'core/theme/theme_seed_icons.dart';
import 'core/widgets/button_label.dart';
import 'l10n/app_localizations.dart';
import 'features/database/providers/database_provider.dart';

Future<void> _logAppVersion() async {
  final String version;
  try {
    final pubspec = await rootBundle.loadString('pubspec.yaml');
    version =
        RegExp(
          r'^version:[ \t]*(\S+)',
          multiLine: true,
        ).firstMatch(pubspec)?.group(1) ??
        'unknown';
  } catch (_) {
    log.w(
      'KeeStone startup version=unknown platform=${Platform.operatingSystem}',
    );
    return;
  }
  log.i(
    'KeeStone startup version=$version platform=${Platform.operatingSystem} '
    'osVersion=${Platform.operatingSystemVersion}',
  );
}

@pragma('vm:entry-point')
Future<void> autoTypePickerMain() => runAutoTypePicker();

void main() {
  // Everything below runs in a guarded zone so uncaught async errors are
  // written to the log file instead of vanishing (e.g. the RangeError from
  // keestone#2 that left no trace in keestone-error.log).
  runZonedGuarded(() async {
    WidgetsFlutterBinding.ensureInitialized();

  initSecureStoreBackend();
  await LegacyMigration.run();

  if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
    await windowManager.ensureInitialized();

    const windowOptions = WindowOptions(
      size: Size(900, 680),
      minimumSize: Size(400, 300),
      center: true,
      title: 'KeeStone',
    );
    await windowManager.waitUntilReadyToShow(windowOptions, () async {
      await windowManager.show();
      await windowManager.focus();
      await windowManager.setPreventClose(true);
    });
  }

  // Capture the root ProviderContainer globally so headless background handlers
  // can read providers without a BuildContext. UncontrolledProviderScope exposes
  // an externally-owned container; it lives for the whole process and is
  // intentionally not disposed (no shorter owner than the app itself).
  globalContainer = ProviderContainer();

  // Wire up the autofill method channel. The handler reads the global
  // ProviderContainer, so it only needs to be registered once per process.
  AutofillMethodHandler.register();

  // Route framework and platform-dispatcher errors into the same file log.
  final originalFlutterError = FlutterError.onError;
  FlutterError.onError = (details) {
    log.e(
      'Flutter framework error',
      error: details.exception,
      stackTrace: details.stack,
    );
    originalFlutterError?.call(details);
  };
  PlatformDispatcher.instance.onError = (error, stackTrace) {
    log.e('Uncaught platform error', error: error, stackTrace: stackTrace);
    return true;
  };

  runApp(
    UncontrolledProviderScope(
      container: globalContainer,
      child: const KeeStoneAppWrapper(),
    ),
  );
  }, (error, stackTrace) {
    log.e('Uncaught error in main zone', error: error, stackTrace: stackTrace);
  });
}

class KeeStoneAppWrapper extends ConsumerStatefulWidget {
  const KeeStoneAppWrapper({super.key});

  @override
  ConsumerState<KeeStoneAppWrapper> createState() => _KeeStoneAppWrapperState();
}

class _KeeStoneAppWrapperState extends ConsumerState<KeeStoneAppWrapper>
    with WindowListener {
  static const _windowsLifecycle = MethodChannel('keestone/window_lifecycle');

  bool _trayInitialized = false;
  bool _closing = false;
  bool _quitting = false;
  bool _autoTypePickerOpen = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(log.init);
      CryptoService.initialize();
      unawaited(_logAppVersion());
    });
    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      windowManager.addListener(this);
      if (Platform.isWindows) {
        ref.listenManual(windowsInstallerOpenedProvider, (_, _) {
          if (!_quitting) unawaited(_terminateApp());
        });
      }
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        unawaited(_setupAutoType());
        await _initTray();
        if (!mounted) return;
        // Seed may have loaded after first frame; apply current seed.
        await _applySeedIcons(ref.read(themeSeedProvider));
      });
    }
  }

  Future<void> _setupAutoType() async {
    if (!autotypePlatformSupported) return;
    final service = ref.read(autoTypeServiceProvider);
    service.pickEntry = (candidates, canContinue) async {
      final context = rootNavigatorKey.currentContext;
      final l10n = context == null ? null : AppLocalizations.of(context);
      if (!mounted ||
          _closing ||
          _quitting ||
          context == null ||
          l10n == null ||
          !canContinue()) {
        return null;
      }

      void cancelIfInvalid() {
        if (!canContinue()) unawaited(_cancelAutoTypePicker());
      }

      final databaseListener = ref.listenManual(databaseProvider, (_, _) {
        cancelIfInvalid();
      });
      final statusListener = ref.listenManual(autoTypeStatusProvider, (_, _) {
        cancelIfInvalid();
      });
      _autoTypePickerOpen = true;
      final activityListener = AutoTypeNative.pickerActivity.listen((_) {
        if (mounted &&
            _autoTypePickerOpen &&
            !_closing &&
            !_quitting &&
            canContinue()) {
          ref.read(autoLockProvider.notifier).resetTimer();
        }
      });
      try {
        final index = await AutoTypeNative.showPicker(
          title: l10n.autotypePickTitle,
          search: l10n.searchEntries,
          noResults: l10n.noResults,
          hotkey: service.status.hotkey.label,
          windowsAppearance: Platform.isWindows
              ? (
                  dark: Theme.of(context).brightness == Brightness.dark,
                  seed: ref.read(themeSeedProvider),
                  locale: l10n.localeName,
                  fontLanguage: (ref.read(localeProvider) ??
                          WidgetsBinding.instance.platformDispatcher.locale)
                      .languageCode,
                )
              : null,
          entries: [
            for (final entry in candidates)
              [
                switch (entry.fields['Title']?.text.trim()) {
                  null || '' => l10n.untitled,
                  final title => title,
                },
                entry.fields['UserName']?.text ?? '',
              ],
          ],
        );
        if (_closing ||
            _quitting ||
            index == null ||
            index < 0 ||
            index >= candidates.length) {
          return null;
        }
        return candidates[index];
      } finally {
        _autoTypePickerOpen = false;
        databaseListener.close();
        statusListener.close();
        await activityListener.cancel();
      }
    };
    service.showError = (code) async {
      final navContext = rootNavigatorKey.currentContext;
      final l10n = navContext == null ? null : AppLocalizations.of(navContext);
      if (l10n == null) return;
      await NotificationService().showAutoTypeError(
        title: l10n.autotypeSettingsTitle,
        body: switch (code) {
          'input_permission' => l10n.autotypePermissionRequired,
          'target_unavailable' => l10n.autotypeTargetUnavailable,
          _ => l10n.autotypeInputFailed,
        },
      );
    };
    await service.initialize();
  }

  Future<void> _initTray() async {
    final navContext = rootNavigatorKey.currentContext;
    final l10n = navContext != null ? AppLocalizations.of(navContext) : null;
    try {
      await TrayService().init(
        showLabel: l10n?.showMainWindow ?? 'Show Main Window',
        exitLabel: l10n?.exit ?? 'Exit',
        onShowWindow: _showWindow,
        onExitApp: _exitApp,
      );
      _trayInitialized = true;
    } catch (e) {
      log.w('Tray init failed, close will exit app', error: e);
      _trayInitialized = false;
    }
  }

  /// Keep tray + window titlebar icons in sync with the active theme seed.
  Future<void> _applySeedIcons(ThemeSeed seed) async {
    await TrayService().setSeedIcon(seed);
    if (Platform.isWindows || Platform.isLinux) {
      try {
        await windowManager.setIcon(ThemeSeedIcons.assetPath(seed));
      } catch (e) {
        log.w('windowManager.setIcon failed', error: e);
      }
    }
  }

  Future<void> _showWindow() async {
    try {
      await windowManager.show();
      await windowManager.focus();
    } catch (_) {}
  }

  Future<bool> _persistDirtyDatabase() async {
    final db = ref.read(databaseProvider).value;
    if (db == null) return true;
    final notifier = ref.read(databaseProvider.notifier);

    try {
      // Local disk write happens first inside save(); the timeout mainly
      // bounds slow cloud sync retries so app exit isn't blocked for ~45s.
      // A save already in flight may have serialized before the latest edit,
      // so keep saving until the dirty flag clears (bounded) before exiting.
      for (var attempt = 0; attempt < 3 && notifier.isDirty; attempt++) {
        final success = await notifier.save().timeout(
          const Duration(seconds: 20),
        );
        if (!success) {
          log.w(
            'Database save before app exit completed locally, but cloud sync reported a conflict.',
          );
          break;
        }
      }
    } on TimeoutException {
      log.w('Save before app exit timed out; local save may have completed.');
    } catch (e, st) {
      log.e(
        'Failed to save database before app exit',
        error: e,
        stackTrace: st,
      );
    }
    return !notifier.isDirty;
  }

  Future<bool> _confirmDiscardUnsaved() async {
    final navContext = rootNavigatorKey.currentContext;
    if (navContext == null) return true;
    final l10n = AppLocalizations.of(navContext);
    final result = await showDialog<bool>(
      context: navContext,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: Text(l10n?.closeUnsavedTitle ?? 'Unsaved database changes'),
        content: Text(
          l10n?.closeUnsavedBody ?? 'Some changes could not be written to disk. Discard them and close anyway?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: ButtonLabel(l10n?.cancel ?? 'Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: ButtonLabel(l10n?.discardAndClose ?? 'Discard and close'),
          ),
        ],
      ),
    );
    return result == true;
  }

  Future<void> _cancelAutoTypePicker() async {
    if (!_autoTypePickerOpen) return;
    try {
      await AutoTypeNative.cancelPicker();
    } catch (_) {
      log.w('Could not close the AutoType picker');
    }
  }

  Future<void> _terminateApp() async {
    if (_quitting) return;
    _quitting = true;
    try {
      await _cancelAutoTypePicker();
      final saved = await _persistDirtyDatabase();
      if (!saved) {
        final discard = await _confirmDiscardUnsaved();
        if (!discard) {
          _quitting = false;
          _closing = false;
          return;
        }
      }
      await clearClipboardIfCopied();
      try {
        await TrayService().dispose();
      } catch (_) {}
      try {
        NotificationService().dispose();
      } catch (_) {}
      if (Platform.isWindows) {
        await _windowsLifecycle.invokeMethod<void>('quit');
      } else {
        await windowManager.setPreventClose(false);
        await windowManager.close();
      }
    } catch (error, stackTrace) {
      _quitting = false;
      _closing = false;
      log.e('Failed to quit KeeStone', error: error, stackTrace: stackTrace);
    }
  }

  Future<void> _exitApp() async {
    await _terminateApp();
  }

  @override
  void dispose() {
    unawaited(_cancelAutoTypePicker());
    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      windowManager.removeListener(this);
    }
    super.dispose();
  }

  @override
  void onWindowClose() async {
    // The close event can fire again while the (async) handling below is in
    // progress; without a guard the dialog and exit sequence would run twice.
    if (_closing || _quitting) return;
    _closing = true;
    await _cancelAutoTypePicker();
    try {
      // The preference loads asynchronously; never act on the default before
      // it has been read (a fast close on startup would otherwise ignore the
      // user's remembered choice).
      await ref.read(closeBehaviorProvider.notifier).ensureLoaded();
      final behavior = ref.read(closeBehaviorProvider);
      if (behavior == CloseBehavior.exit) {
        await _exitApp();
        return;
      }
      if (behavior == CloseBehavior.minimizeToTray) {
        if (_trayInitialized) {
          await windowManager.hide();
        } else {
          await _exitApp();
        }
        return;
      }
      await _showCloseDialog();
    } finally {
      // Exit paths run once; minimize paths leave the app running, so close
      // handling must be re-enabled for the next window-close event.
      if (!_quitting) _closing = false;
    }
  }

  Future<void> _showCloseDialog() async {
    final navContext = rootNavigatorKey.currentContext;
    if (navContext == null) {
      await windowManager.hide();
      return;
    }
    final l10n = AppLocalizations.of(navContext);
    bool remember = false;

    final result = await showDialog<bool>(
      context: navContext,
      barrierDismissible: false,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        final bodyStyle = theme.textTheme.bodyMedium;
        final labelStyle = theme.textTheme.labelLarge;
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            return AlertDialog(
              title: Text(
                l10n?.close ?? 'Close',
                style: theme.textTheme.titleLarge,
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n?.closeWindowMessage ?? 'What would you like to do?',
                    style: bodyStyle,
                  ),
                  const SizedBox(height: 20),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () => Navigator.of(ctx).pop(false),
                          child: Text(
                            l10n?.minimize ?? 'Minimize',
                            style: labelStyle,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: FilledButton(
                          onPressed: () => Navigator.of(ctx).pop(true),
                          child: Text(l10n?.exit ?? 'Exit', style: labelStyle),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Checkbox(
                        value: remember,
                        onChanged: (v) =>
                            setDialogState(() => remember = v ?? false),
                      ),
                      Flexible(
                        child: Text(
                          l10n?.rememberChoice ?? 'Remember my choice',
                          style: bodyStyle,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            );
          },
        );
      },
    );

    if (!mounted) return;

    if (result == true) {
      if (remember) {
        await ref
            .read(closeBehaviorProvider.notifier)
            .setCloseBehavior(CloseBehavior.exit);
      }
      await _terminateApp();
    } else {
      if (remember) {
        await ref
            .read(closeBehaviorProvider.notifier)
            .setCloseBehavior(CloseBehavior.minimizeToTray);
      }
      if (_trayInitialized) {
        await windowManager.hide();
      } else {
        await _terminateApp();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      ref.listen<ThemeSeed>(themeSeedProvider, (previous, next) {
        if (previous == next) return;
        unawaited(_applySeedIcons(next));
      });
    }
    return const KeeStoneApp();
  }
}
