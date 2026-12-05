import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:kpasslib/kpasslib.dart';
import 'package:file_picker/file_picker.dart';

import '../theme/app_theme.dart';
import '../utils/format_utils.dart';
import '../utils/logger.dart';
import '../../l10n/app_localizations.dart';
import '../../features/database/data/database_service.dart';
import 'button_label.dart';
import 'toast.dart';

/// Displays entry attachments with optional add/delete/download actions.
class AttachmentsSection extends StatelessWidget {
  final KdbxEntry? entry;
  final DatabaseService? service;
  final Map<String, Uint8List>? _draft;
  final bool _isAdding;
  final bool Function()? _onAddStarted;
  final VoidCallback? _onAddFinished;
  final bool readOnly;
  final VoidCallback? onChanged;

  const AttachmentsSection({
    super.key,
    required KdbxEntry this.entry,
    required DatabaseService this.service,
    this.readOnly = false,
    this.onChanged,
  }) : _draft = null,
       _isAdding = false,
       _onAddStarted = null,
       _onAddFinished = null;

  const AttachmentsSection.draft({
    super.key,
    required Map<String, Uint8List> files,
    required this.onChanged,
    required this._isAdding,
    required this._onAddStarted,
    required this._onAddFinished,
  }) : _draft = files,
       entry = null,
       service = null,
       readOnly = false;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final brightness = Theme.of(context).brightness;
    final colorScheme = Theme.of(context).colorScheme;
    final binaries = service?.db?.binaries;
    final attachments = _draft?.keys.toList() ?? entry!.binaries.keys.toList();

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      decoration: ClayDecoration.card(brightness: brightness, radius: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                l10n.attachments,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                  fontSize: 11,
                  letterSpacing: 0.3,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (attachments.isNotEmpty)
            for (int i = 0; i < attachments.length; i++) ...[
              if (i > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Divider(
                    height: 1,
                    color: colorScheme.outlineVariant.withValues(alpha: 0.15),
                  ),
                ),
              _AttachmentTile(
                name: attachments[i],
                size:
                    (_draft?[attachments[i]] ??
                            binaries
                                ?.getByRef(entry!.binaries[attachments[i]]!)
                                ?.data)
                        ?.length ??
                    0,
                onDownload: () => _downloadAttachment(context, attachments[i]),
                onDelete: readOnly
                    ? null
                    : () => _deleteAttachment(context, attachments[i]),
              ),
            ],
          if (!readOnly) ...[
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _isAdding ? null : () => _addAttachment(context),
                icon: _isAdding
                    ? const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.attach_file_rounded, size: 18),
                label: ButtonLabel(l10n.addAttachment),
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
              ),
            ),
          ],
          if (attachments.isEmpty && readOnly)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                l10n.noAttachments,
                style: TextStyle(
                  fontSize: 12,
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _addAttachment(BuildContext context) async {
    if (_onAddStarted?.call() == false) return;
    final l10n = AppLocalizations.of(context)!;
    final db = service?.db;
    final route = _draft == null ? null : ModalRoute.of(context);
    try {
      final file = await FilePicker.pickFile();
      if (file == null || (route != null && !route.isActive)) return;
      final bytes = await file.readAsBytes();
      if (!context.mounted || (route != null && !route.isActive)) return;

      final draft = _draft;
      if (draft != null) {
        draft[file.name] = bytes;
      } else {
        if (db == null || !identical(service?.db, db)) return;
        final binary = PlainBinary(data: bytes, compressed: true);
        entry!.binaries[file.name] = db.binaries.add(binary);
        service!.markDirty();
      }
      showToast(context, l10n.attachmentAdded);
      onChanged?.call();
    } catch (e) {
      log.e('Add attachment failed', error: e);
    } finally {
      if (context.mounted && (route == null || route.isActive)) {
        _onAddFinished?.call();
      }
    }
  }

  Future<void> _downloadAttachment(BuildContext context, String name) async {
    final l10n = AppLocalizations.of(context)!;
    final binaryRef = entry?.binaries[name];
    final bytes =
        _draft?[name] ??
        (binaryRef == null
            ? null
            : service?.db?.binaries.getByRef(binaryRef)?.data);
    if (bytes == null) return;

    try {
      final savePath = await FilePicker.saveFile(
        fileName: name,
        bytes: Uint8List.fromList(bytes),
      );
      if (savePath == null) return;
      if (context.mounted) showToast(context, l10n.attachmentSaved);
    } catch (e) {
      log.e('Save attachment failed', error: e);
    }
  }

  void _deleteAttachment(BuildContext context, String name) {
    final l10n = AppLocalizations.of(context)!;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.deleteAttachment),
        content: Text(l10n.deleteAttachmentConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: ButtonLabel(l10n.cancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
              visualDensity: VisualDensity.compact,
            ),
            onPressed: () {
              final draft = _draft;
              if (draft != null) {
                draft.remove(name);
              } else {
                entry!.binaries.remove(name);
                service!.markDirty();
              }
              Navigator.pop(ctx);
              if (context.mounted) {
                showToast(context, l10n.attachmentDeleted);
                onChanged?.call();
              }
            },
            child: ButtonLabel(l10n.delete),
          ),
        ],
      ),
    );
  }
}

class _AttachmentTile extends StatelessWidget {
  final String name;
  final int size;
  final VoidCallback? onDownload;
  final VoidCallback? onDelete;

  const _AttachmentTile({
    required this.name,
    required this.size,
    this.onDownload,
    this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Icon(
            Icons.attach_file_rounded,
            size: 16,
            color: colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: colorScheme.onSurface,
                  ),
                ),
                Text(
                  _formatSize(size),
                  style: TextStyle(
                    fontSize: 11,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          if (onDownload != null)
            SizedBox(
              width: 30,
              height: 30,
              child: IconButton(
                icon: Icon(
                  Icons.download_rounded,
                  size: 15,
                  color: colorScheme.primary,
                ),
                padding: EdgeInsets.zero,
                onPressed: onDownload,
              ),
            ),
          if (onDelete != null)
            SizedBox(
              width: 30,
              height: 30,
              child: IconButton(
                icon: Icon(
                  Icons.close_rounded,
                  size: 15,
                  color: colorScheme.error,
                ),
                padding: EdgeInsets.zero,
                onPressed: onDelete,
              ),
            ),
        ],
      ),
    );
  }

  String _formatSize(int bytes) => FormatUtils.formatSize(bytes);
}
