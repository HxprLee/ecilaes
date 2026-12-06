// Ecilaes - Cross-platform music player
// Copyright (C) 2024  hxprlee
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with this program.  If not, see <https://www.gnu.org/licenses/>.

import 'package:material_ui/material_ui.dart';
import '../../theme/app_theme_tokens.dart';
import 'app_dialog.dart';

/// Canonical "are you sure you want to delete X?" dialog.
///
/// Wraps `AppDialog` with the standard Cancel + Delete pair used by
/// playlist, library, and history delete actions.
class DeleteConfirmDialog extends StatelessWidget {
  final String title;
  final String message;
  final VoidCallback onConfirm;
  final String confirmLabel;
  final String cancelLabel;

  const DeleteConfirmDialog({
    super.key,
    required this.title,
    required this.message,
    required this.onConfirm,
    this.confirmLabel = 'Delete',
    this.cancelLabel = 'Cancel',
  });

  /// Shows the dialog. Returns whether the user confirmed.
  static Future<bool> show({
    required BuildContext context,
    required String title,
    required String message,
    required VoidCallback onConfirm,
    String confirmLabel = 'Delete',
    String cancelLabel = 'Cancel',
  }) async {
    bool confirmed = false;
    await showDialog(
      context: context,
      useRootNavigator: true,
      builder: (dialogContext) {
        return DeleteConfirmDialog(
          title: title,
          message: message,
          confirmLabel: confirmLabel,
          cancelLabel: cancelLabel,
          onConfirm: () {
            confirmed = true;
            onConfirm();
          },
        );
      },
    );
    return confirmed;
  }

  @override
  Widget build(BuildContext context) {
    final cs = context.colorScheme;

    return AppDialog(
      titleIcon: const Icon(
        Icons.delete_outline,
        color: Colors.red,
      ),
      title: title,
      content: Text(
        message,
        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: cs.secondary,
            ),
      ),
      actions: [
        OutlinedButton(
          onPressed: () => Navigator.pop(context),
          style: OutlinedButton.styleFrom(
            side: BorderSide(color: cs.secondary.withValues(alpha: 0.2)),
            shape: const StadiumBorder(),
          ),
          child: Text(
            cancelLabel,
            style: Theme.of(context).textTheme.labelLarge?.copyWith(
                  color: cs.secondary,
                ),
          ),
        ),
        FilledButton(
          onPressed: () {
            Navigator.pop(context);
            onConfirm();
          },
          style: FilledButton.styleFrom(
            backgroundColor: cs.error,
            foregroundColor: cs.onError,
            shape: const StadiumBorder(),
          ),
          child: Text(confirmLabel),
        ),
      ],
    );
  }
}