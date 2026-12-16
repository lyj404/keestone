import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/services/external_url_service.dart';
import '../../../core/widgets/button_label.dart';
import '../../../l10n/app_localizations.dart';
import '../../database/providers/database_provider.dart';
import '../app_update_service.dart';

class AboutScreen extends ConsumerStatefulWidget {
  const AboutScreen({super.key});

  @override
  ConsumerState<AboutScreen> createState() => _AboutScreenState();
}

class _AboutScreenState extends ConsumerState<AboutScreen> {
  static const String _appName = 'KeeStone';
  static const String _githubUrl = 'https://github.com/lyj404/keestone';
  static const String _issuesUrl = 'https://github.com/lyj404/keestone/issues';
  static const String _licenseUrl =
      'https://github.com/lyj404/keestone/blob/main/LICENSE';
  bool _installing = false;
  double? _progress;

  Future<void> _install(AppUpdate update) async {
    final l10n = AppLocalizations.of(context)!;
    setState(() {
      _installing = true;
      _progress = null;
    });
    try {
      final result = await ref
          .read(appUpdateServiceProvider)
          .install(
            update,
            onProgress: (received, total) {
              if (mounted && total > 0) {
                setState(() => _progress = (received / total).clamp(0.0, 1.0));
              }
            },
            confirmInstall: () async {
              if (!mounted) return false;
              final confirmed = await showDialog<bool>(
                context: context,
                builder: (context) => AlertDialog(
                  title: Text(l10n.installAppUpdate),
                  content: Text(
                    Platform.isWindows
                        ? l10n.installWindowsAppUpdateBody
                        : l10n.installAppUpdateBody,
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.of(context).pop(false),
                      child: Text(l10n.cancel),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.of(context).pop(true),
                      child: Text(l10n.installAppUpdate),
                    ),
                  ],
                ),
              );
              if (!mounted || confirmed != true) return false;
              if (ref.read(isDirtyProvider)) {
                _showMessage(l10n.saveBeforeAppUpdate);
                return false;
              }
              return true;
            },
          );
      if (mounted && result == InstallResult.permissionRequired) {
        _showMessage(l10n.appUpdatePermissionRequired);
      }
      if (mounted && Platform.isWindows && result == InstallResult.launched) {
        ref.read(windowsInstallerOpenedProvider.notifier).state++;
      }
    } catch (_) {
      if (mounted) _showMessage(l10n.appUpdateFailed);
    } finally {
      if (mounted) setState(() => _installing = false);
    }
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _openUrl(BuildContext context, String url) async {
    final l10n = AppLocalizations.of(context)!;
    final opened = await ExternalUrlService.openUrl(Uri.tryParse(url) ?? Uri());
    if (!opened) {
      await Clipboard.setData(ClipboardData(text: url));
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${l10n.linkCopied}: $url'),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final installed = ref.watch(installedVersionProvider).value;
    final updateState = supportsAppUpdates
        ? ref.watch(appUpdateProvider)
        : null;
    final update = updateState?.value;

    return Scaffold(
      appBar: AppBar(title: Text(l10n.about)),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24.0),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                // App Icon
                Container(
                  width: 100,
                  height: 100,
                  decoration: BoxDecoration(
                    color: colorScheme.primaryContainer,
                    borderRadius: BorderRadius.circular(24),
                  ),
                  child: Icon(
                    Icons.lock_rounded,
                    size: 48,
                    color: colorScheme.primary,
                  ),
                ),
                const SizedBox(height: 24),
                // App Name
                Text(
                  _appName,
                  style: textTheme.headlineMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),
                // Version
                Text(
                  '${l10n.version}: ${installed?.version ?? ''}',
                  style: textTheme.bodyLarge?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 4),
                // Build Number
                Text(
                  '${l10n.build}: ${installed?.build ?? ''}',
                  style: textTheme.bodyMedium?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 16),
                if (updateState != null) ...[
                  if (updateState.isLoading)
                    const CircularProgressIndicator()
                  else if (updateState.hasError)
                    Text(l10n.appUpdateCheckFailed)
                  else if (update != null) ...[
                    Text(
                      '${l10n.newVersionAvailable} · ${update.version}',
                      style: textTheme.titleMedium,
                    ),
                    const SizedBox(height: 12),
                    if (_installing) ...[
                      LinearProgressIndicator(value: _progress),
                      const SizedBox(height: 12),
                    ],
                    if (update.installer != null)
                      FilledButton.icon(
                        onPressed: _installing ? null : () => _install(update),
                        icon: const Icon(Icons.system_update_rounded),
                        label: ButtonLabel(l10n.downloadAppUpdate),
                      ),
                    TextButton(
                      onPressed: () =>
                          _openUrl(context, update.releasePage.toString()),
                      child: ButtonLabel(l10n.appUpdateReleasePage),
                    ),
                  ] else
                    Text(l10n.alreadyLatest),
                  TextButton(
                    onPressed: updateState.isLoading || _installing
                        ? null
                        : () => ref.invalidate(appUpdateProvider),
                    child: ButtonLabel(l10n.checkAppUpdate),
                  ),
                ],
                const SizedBox(height: 32),
                // Description
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16.0),
                    child: Column(
                      children: [
                        Text(
                          l10n.appSubtitle,
                          textAlign: TextAlign.center,
                          style: textTheme.bodyLarge,
                        ),
                        const SizedBox(height: 16),
                        Text(
                          l10n.aboutDescription,
                          textAlign: TextAlign.center,
                          style: textTheme.bodyMedium?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                // Links
                _InfoTile(
                  icon: Icons.code_rounded,
                  title: l10n.sourceCode,
                  subtitle: 'GitHub',
                  onTap: () => _openUrl(context, _githubUrl),
                ),
                _InfoTile(
                  icon: Icons.bug_report_rounded,
                  title: l10n.reportIssue,
                  subtitle: l10n.reportIssueDescription,
                  onTap: () => _openUrl(context, _issuesUrl),
                ),
                _InfoTile(
                  icon: Icons.favorite_rounded,
                  title: l10n.licenses,
                  subtitle: 'Apache License 2.0',
                  onTap: () => _openUrl(context, _licenseUrl),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _InfoTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback? onTap;

  const _InfoTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: Icon(icon),
      title: Text(title),
      subtitle: Text(subtitle),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: onTap,
    );
  }
}
