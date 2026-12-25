import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/key_file_picker.dart';
import '../../../core/widgets/password_text_field.dart';
import '../../../core/widgets/button_label.dart';
import '../../../core/providers/biometric_provider.dart';
import '../../../core/services/biometric_service.dart';
import '../../../core/utils/logger.dart';
import '../../../core/widgets/keyboard_aware_scaffold.dart';
import '../../../l10n/app_localizations.dart';
import '../../backup/data/backup_service.dart';
import '../data/atomic_file_store.dart';
import '../data/cloud_key_file_store.dart';
import '../data/database_service.dart';
import '../providers/database_provider.dart';

class UnlockScreen extends ConsumerStatefulWidget {
  final String filePath;
  final bool isCloud;
  final String? webDavProfileId;
  final String? syncedETag;
  const UnlockScreen({
    super.key,
    required this.filePath,
    this.isCloud = false,
    this.webDavProfileId,
    this.syncedETag,
  });

  @override
  ConsumerState<UnlockScreen> createState() => _UnlockScreenState();
}

class _UnlockScreenState extends ConsumerState<UnlockScreen> {
  static const _cloudKeyFiles = CloudKeyFileStore();
  final _passwordController = TextEditingController();
  final _formKey = GlobalKey<FormState>();
  String? _error;
  Uint8List? _keyData;
  String? _keyFileName;
  bool _rememberKeyFile = false;
  bool _hasRememberedKeyFile = false;
  bool _updatingKeyFile = false;
  ({Uint8List bytes, String? name})? _keyFileToRemember;

  bool _biometricTriggered = false;
  bool _lastUnlockUsedBiometric = false;

  /// Resolved target for deep-link entry (keestone://unlock from the iOS
  /// Credential Provider extension arrives with no path). Null resolution
  /// means nothing was opened before and we bounce to /welcome.
  String _filePath = '';
  bool _isCloud = false;
  String? _webDavProfileId;
  String? _syncedETag;
  bool _deepLinkResolved = false;

  @override
  void initState() {
    super.initState();
    unawaited(_prepareUnlock());
  }

  Future<void> _prepareUnlock() async {
    _filePath = widget.filePath;
    _isCloud = widget.isCloud;
    _webDavProfileId = widget.webDavProfileId;
    _syncedETag = widget.syncedETag;
    if (_filePath.isEmpty) {
      final lastOpened = await ref
          .read(recentFilesServiceProvider)
          .getLastOpenedFile();
      if (!mounted) return;
      if (lastOpened == null) {
        context.go('/welcome');
        return;
      }
      _filePath = lastOpened.path;
      _isCloud = lastOpened.isCloud;
      _webDavProfileId = lastOpened.webDavProfileId;
      _syncedETag = lastOpened.lastSyncedETag;
    }
    // Fire-and-forget preload: a missing/unreadable file must not surface as
    // an unhandled async exception here — openFile reports it properly.
    unawaited(
      ref.read(databaseProvider.notifier).preloadFile(_filePath).catchError((
        Object e,
      ) {
        log.w('Preload failed for $_filePath', error: e);
      }),
    );
    final remembered = _isCloud
        ? await _cloudKeyFiles.load(_filePath, profileId: _webDavProfileId)
        : null;
    if (!mounted) return;
    setState(() {
      _keyData = remembered?.bytes;
      _keyFileName = remembered?.name;
      _rememberKeyFile = remembered != null;
      _hasRememberedKeyFile = remembered != null;
      _deepLinkResolved = true;
    });
  }

  @override
  void dispose() {
    _passwordController.dispose();
    super.dispose();
  }

  String get _fileName => _filePath.split(Platform.pathSeparator).last;

  @override
  Widget build(BuildContext context) {
    final dbState = ref.watch(databaseProvider);
    final bioEnabled = ref.watch(biometricEnabledProvider);
    final colorScheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;

    // Auto-trigger biometric when provider finishes loading
    if (_deepLinkResolved && bioEnabled && !_biometricTriggered) {
      _biometricTriggered = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _biometricUnlock());
    }

    ref.listen(databaseProvider, (prev, next) {
      if (next.isLoading) {
        setState(() => _error = null);
      } else if (next.hasValue) {
        if (next.value != null) {
          // Store credentials only after successful manual unlock.
          if ((Platform.isAndroid || Platform.isIOS) &&
              ref.read(biometricEnabledProvider) &&
              !_lastUnlockUsedBiometric &&
              _passwordController.text.isNotEmpty) {
            BiometricService().storeCredentials(
              _filePath,
              _passwordController.text,
              keyData: _keyData,
              keyFileName: _keyFileName,
            );
          }
          unawaited(_finishUnlock());
        }
      } else if (next.hasError) {
        _keyFileToRemember = null;
        final error = next.error!;
        log.e(
          'Unlock failed for $_filePath',
          error: error,
          stackTrace: next.stackTrace,
        );
        if (error is DatabaseCorruptedException) {
          setState(() => _error = l10n.databaseCorrupted);
          _offerBackupRestore();
        } else {
          setState(() => _error = _friendlyError(error, l10n));
        }
      }
    });

    // Deep-link (keestone://unlock) resolution is async: show nothing until
    // the target vault is known (resolution itself redirects when none).
    if (!_deepLinkResolved) {
      return const Scaffold(
        resizeToAvoidBottomInset: false,
        body: Center(child: CircularProgressIndicator()),
      );
    }

    return KeyboardAwareScaffold(
      appBar: AppBar(
        title: Text(l10n.unlockDatabase),
        actions: [
          GestureDetector(
            onTap: () => context.push('/settings'),
            child: Container(
              width: 38,
              height: 38,
              decoration: ClayDecoration.iconContainer(
                brightness: Theme.of(context).brightness,
                radius: 12,
              ),
              child: Icon(
                Icons.settings_rounded,
                size: 20,
                color: Theme.of(context).colorScheme.primary,
              ),
            ),
          ),
          const SizedBox(width: 16),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 400),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: SingleChildScrollView(
                child: Form(
                  key: _formKey,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Image.asset(
                        'assets/icons/app_icon.png',
                        width: 72,
                        height: 72,
                        fit: BoxFit.contain,
                        excludeFromSemantics: true,
                      ),
                      const SizedBox(height: 20),
                      Text(
                        _fileName,
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w700),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _isCloud ? l10n.cloudDatabase : _filePath,
                        style: Theme.of(context).textTheme.bodySmall
                            ?.copyWith(color: colorScheme.onSurfaceVariant),
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 32),
                      PasswordTextField(
                        controller: _passwordController,
                        labelText: l10n.masterPassword,
                        autofocus: true,
                        validator: (v) => (v == null || v.isEmpty)
                            ? l10n.pleaseEnterPassword
                            : null,
                        onFieldSubmitted: (_) => _unlock(),
                      ),
                      const SizedBox(height: 14),
                      _buildKeyFilePicker(),
                      if (_isCloud && _keyData != null)
                        CheckboxListTile(
                          value: _rememberKeyFile,
                          onChanged: dbState.isLoading || _updatingKeyFile
                              ? null
                              : _changeRememberKeyFile,
                          controlAffinity: ListTileControlAffinity.leading,
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          title: Text(l10n.rememberCloudKeyFile),
                          subtitle: Text(l10n.rememberCloudKeyFileDescription),
                        ),
                      if (_error != null) ...[
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: colorScheme.errorContainer.withValues(
                              alpha: 0.6,
                            ),
                            borderRadius: BorderRadius.circular(14),
                            boxShadow: [
                              BoxShadow(
                                color: ClayColors.error.withValues(alpha: 0.1),
                                blurRadius: 8,
                                offset: const Offset(0, 2),
                              ),
                            ],
                          ),
                          child: Row(
                            children: [
                              Icon(
                                Icons.error_outline_rounded,
                                size: 18,
                                color: colorScheme.error,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  _error!,
                                  style: TextStyle(
                                    color: colorScheme.onErrorContainer,
                                    fontSize: 13,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      const SizedBox(height: 24),
                      dbState.isLoading
                          ? Column(
                              children: [
                                SizedBox(
                                  width: 28,
                                  height: 28,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.5,
                                    color: colorScheme.primary,
                                  ),
                                ),
                                const SizedBox(height: 12),
                                Text(
                                  l10n.decryptingFirstTimeSlow,
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            )
                          : Column(
                              children: [
                                Container(
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(18),
                                    boxShadow: [
                                      BoxShadow(
                                        color: colorScheme.primary.withValues(
                                          alpha: 0.3,
                                        ),
                                        blurRadius: 16,
                                        offset: const Offset(0, 6),
                                      ),
                                    ],
                                  ),
                                  child: FilledButton(
                                    onPressed: _updatingKeyFile
                                        ? null
                                        : _unlock,
                                    style: FilledButton.styleFrom(
                                      minimumSize: const Size.fromHeight(50),
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(18),
                                      ),
                                    ),
                                    child: ButtonLabel(l10n.unlock),
                                  ),
                                ),
                                if ((Platform.isAndroid || Platform.isIOS) &&
                                    ref.watch(biometricEnabledProvider)) ...[
                                  const SizedBox(height: 12),
                                  OutlinedButton.icon(
                                    onPressed: _updatingKeyFile
                                        ? null
                                        : _biometricUnlock,
                                    icon: const Icon(
                                      Icons.fingerprint_rounded,
                                      size: 24,
                                    ),
                                    label: ButtonLabel(
                                      l10n.unlockWithBiometric,
                                    ),
                                    style: OutlinedButton.styleFrom(
                                      minimumSize: const Size.fromHeight(50),
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(18),
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _unlock() {
    if (_unlockBusy) return;
    if (!_formKey.currentState!.validate()) return;
    final keyData = _keyData;
    _keyFileToRemember =
        _isCloud &&
            _rememberKeyFile &&
            !_hasRememberedKeyFile &&
            keyData != null
        ? (bytes: keyData, name: _keyFileName)
        : null;
    _lastUnlockUsedBiometric = false;
    setState(() => _error = null);
    log.i('[KDBX] unlock method=manual cloud=$_isCloud');

    // Password will be stored after successful unlock in the ref.listen callback
    ref
        .read(databaseProvider.notifier)
        .openFile(
          _filePath,
          _passwordController.text,
          isCloud: _isCloud,
          webDavProfileId: _webDavProfileId,
          syncedETag: _syncedETag,
          keyData: keyData,
        );
  }

  Future<void> _biometricUnlock() async {
    if (!mounted || _unlockBusy) return;
    final l10n = AppLocalizations.of(context)!;
    final biometricService = BiometricService();

    final authenticated = await biometricService.authenticate(
      l10n.authenticateToUnlock,
    );
    if (!authenticated || !mounted || _unlockBusy) return;

    final storedCredentials = await biometricService.getStoredCredentials(
      _filePath,
    );
    if (storedCredentials == null) {
      // No stored password, need to unlock with password first
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(l10n.noStoredPassword)));
      }
      return;
    }

    if (!mounted || _unlockBusy) return;
    _lastUnlockUsedBiometric = true;
    log.i('[KDBX] unlock method=biometric cloud=$_isCloud');
    setState(() {
      _error = null;
      if (!_isCloud) {
        _keyData = storedCredentials.keyData;
        _keyFileName = storedCredentials.keyFileName;
      }
    });
    unawaited(
      ref
          .read(databaseProvider.notifier)
          .openFile(
            _filePath,
            storedCredentials.password,
            isCloud: _isCloud,
            webDavProfileId: _webDavProfileId,
            syncedETag: _syncedETag,
            keyData: storedCredentials.keyData,
          ),
    );
  }

  bool get _unlockBusy =>
      !_deepLinkResolved ||
      _updatingKeyFile ||
      ref.read(databaseProvider).isLoading;

  Future<void> _finishUnlock() async {
    if (_updatingKeyFile) return;
    final selected = _keyFileToRemember;
    _keyFileToRemember = null;
    if (selected != null) {
      setState(() => _updatingKeyFile = true);
      try {
        await _cloudKeyFiles.save(
          _filePath,
          selected.bytes,
          selected.name,
          profileId:
              _webDavProfileId ??
              ref.read(databaseProvider.notifier).syncProfileId,
        );
      } catch (_) {
        if (mounted) _showKeyFileSaveError();
      }
    }
    if (mounted) context.go('/explorer');
  }

  void _changeRememberKeyFile(bool? remember) {
    if (remember != true && _hasRememberedKeyFile) {
      unawaited(_forgetKeyFile(clearSelection: false));
    } else {
      setState(() => _rememberKeyFile = remember == true);
    }
  }

  Future<void> _forgetKeyFile({required bool clearSelection}) async {
    setState(() => _updatingKeyFile = true);
    var forgotten = false;
    try {
      await _cloudKeyFiles.forget(_filePath, profileId: _webDavProfileId);
      forgotten = true;
    } catch (_) {
      if (mounted) _showKeyFileSaveError();
    } finally {
      if (mounted) {
        setState(() {
          _updatingKeyFile = false;
          if (forgotten || clearSelection) {
            _hasRememberedKeyFile = false;
            _rememberKeyFile = false;
          }
          if (clearSelection) {
            _keyData = null;
            _keyFileName = null;
          }
        });
      }
    }
  }

  void _showKeyFileSaveError() {
    final l10n = AppLocalizations.of(context)!;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(l10n.rememberCloudKeyFileSaveFailed)),
    );
  }

  Widget _buildKeyFilePicker() {
    return KeyFilePicker(
      keyData: _keyData,
      keyFileName: _keyFileName,
      enabled: !_unlockBusy,
      onKeyDataChanged: (data) {
        if (_unlockBusy) return;
        if (data == null && _hasRememberedKeyFile) {
          unawaited(_forgetKeyFile(clearSelection: true));
          return;
        }
        setState(() {
          _keyData = data;
          if (data == null) _rememberKeyFile = false;
        });
      },
      onKeyNameChanged: (name) {
        if (!_unlockBusy) setState(() => _keyFileName = name);
      },
    );
  }

  String _friendlyError(Object e, AppLocalizations l10n) {
    final msg = e.toString();
    if (msg.contains('InvalidCredentials') || msg.contains('invalid key')) {
      return l10n.passwordError;
    }
    if (msg.contains('corrupt') || msg.contains('bad version')) {
      return l10n.fileFormatIncorrect;
    }
    return l10n.openFailed(msg);
  }

  Future<void> _offerBackupRestore() async {
    final l10n = AppLocalizations.of(context)!;
    final backupService = BackupService();
    final backups = await backupService.listBackupsFor(_filePath);
    if (!mounted || backups.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(l10n.noBackupAvailable)));
      }
      return;
    }

    final restore = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.restoreFromBackup),
        content: Text(l10n.restoreFromBackupDescription),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: ButtonLabel(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: ButtonLabel(l10n.restoreFromBackup),
          ),
        ],
      ),
    );

    if (restore == true && mounted) {
      try {
        final backupPath = await backupService.getBackupPath(
          backups.first.filename,
        );
        if (backupPath == null) {
          if (mounted) {
            ScaffoldMessenger.of(context)
                .showSnackBar(SnackBar(content: Text(l10n.backupNotFound)));
          }
          return;
        }
        final backupBytes = await File(backupPath).readAsBytes();
        // Validate the selected backup with the credentials entered on this
        // screen before replacing the current database.
        await DatabaseService.validateBytes(
          backupBytes,
          _passwordController.text,
          keyData: _keyData,
        );
        await const AtomicFileStore().commit(
          _filePath,
          backupBytes,
          backup: () async {
            if (!await File(_filePath).exists()) return;
            final currentBackup = await backupService.createBackup(_filePath);
            if (currentBackup == null) {
              throw const FileSystemException(
                'Unable to back up current database',
              );
            }
          },
        );
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(l10n.backupRestored)));
          // Re-trigger unlock with the restored file
          _unlock();
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(l10n.backupRestoreFailed)));
        }
      }
    }
  }
}
