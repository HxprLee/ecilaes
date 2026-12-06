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
import 'package:signals/signals_flutter.dart';
import '../../signals/audio_signal.dart';
import '../../signals/overlay_signal.dart';
import '../../models/song.dart';
import '../components/app_dialog.dart';
import '../components/app_toast.dart';

class PlaylistPickerDialog extends StatelessWidget {
  final Song? song;
  final String? folderPath;

  const PlaylistPickerDialog({super.key, this.song, this.folderPath})
    : assert(song != null || folderPath != null);

  static void show(BuildContext context, {Song? song, String? folderPath}) {
    overlaySignal.push(ActiveOverlay.playlistPicker);

    showDialog(
      context: context,
      useRootNavigator: true,
      builder: (dialogContext) =>
          PlaylistPickerDialog(song: song, folderPath: folderPath),
    ).whenComplete(() => overlaySignal.pop(ActiveOverlay.playlistPicker));
  }

  @override
  Widget build(BuildContext context) {
    return AppDialog(
      titleIcon: Icon(
        Icons.playlist_add,
        color: Theme.of(context).colorScheme.secondary,
        size: 24,
      ),
      title: 'Add to playlist',
      maxHeight: 450,
      content: SignalBuilder(builder: (context) {
        final playlists = audioSignal.playlists.value;
        if (playlists.isEmpty) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(20.0),
              child: Text(
                'No playlists found',
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(
                    context,
                  ).colorScheme.secondary.withValues(alpha: 0.5),
                ),
              ),
            ),
          );
        }
        return ListView.builder(
          shrinkWrap: true,
          itemCount: playlists.length,
          itemBuilder: (context, index) {
            final playlist = playlists[index];
            return ListTile(
              dense: true,
              leading: Icon(
                Icons.playlist_play,
                color: Theme.of(
                  context,
                ).colorScheme.secondary.withValues(alpha: 0.7),
              ),
              title: Text(
                playlist.name,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.secondary,
                ),
              ),
              subtitle: Text(
                '${playlist.songPaths.length} songs',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(
                    context,
                  ).colorScheme.secondary.withValues(alpha: 0.5),
                  fontSize: 12,
                ),
              ),
              onTap: () async {
                if (song != null) {
                  await audioSignal.addSongToPlaylist(playlist.id, song!.path);
                } else if (folderPath != null) {
                  await audioSignal.addFolderToPlaylist(
                    playlist.id,
                    folderPath!,
                  );
                }
                if (context.mounted) {
                  Navigator.pop(context);
                  ToastService.show(
                    'Added to ${playlist.name}',
                    variant: AppToastVariant.success,
                  );
                }
              },
            );
          },
        );
      }),
      actions: [
        FilledButton.icon(
          onPressed: () {
            CreatePlaylistDialog.show(
              context,
              song: song,
              folderPath: folderPath,
            );
          },
          icon: const Icon(Icons.add, size: 18),
          label: const Text('New playlist'),
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(
              context,
            ).colorScheme.secondary.withValues(alpha: 0.8),
            foregroundColor: Theme.of(context).colorScheme.surface,
            shape: const StadiumBorder(),
          ),
        ),
      ],
    );
  }
}

class CreatePlaylistDialog extends StatefulWidget {
  final Song? song;
  final String? folderPath;

  const CreatePlaylistDialog({super.key, this.song, this.folderPath});

  static void show(BuildContext context, {Song? song, String? folderPath}) {
    overlaySignal.push(ActiveOverlay.createPlaylist);

    showDialog(
      context: context,
      useRootNavigator: true,
      builder: (dialogContext) =>
          CreatePlaylistDialog(song: song, folderPath: folderPath),
    ).whenComplete(() => overlaySignal.pop(ActiveOverlay.createPlaylist));
  }

  @override
  State<CreatePlaylistDialog> createState() => _CreatePlaylistDialogState();
}

class _CreatePlaylistDialogState extends State<CreatePlaylistDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AppDialog(
      titleIcon: Icon(
        Icons.add_box_outlined,
        color: Theme.of(context).colorScheme.secondary,
        size: 24,
      ),
      title: 'New playlist',
      content: TextField(
        controller: _controller,
        autofocus: true,
        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
          color: Theme.of(context).colorScheme.secondary,
        ),
        decoration: InputDecoration(
          hintText: 'Playlist name',
          hintStyle: Theme.of(context).textTheme.bodyMedium?.copyWith(
            color: Theme.of(
              context,
            ).colorScheme.secondary.withValues(alpha: 0.4),
          ),
          filled: true,
          fillColor: Theme.of(
            context,
          ).colorScheme.secondary.withValues(alpha: 0.05),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: BorderSide.none,
          ),
        ),
      ),
      actions: [
        OutlinedButton(
          onPressed: () {
            overlaySignal.pop(ActiveOverlay.createPlaylist);
            Navigator.pop(context);
          },
          style: OutlinedButton.styleFrom(
            side: BorderSide(
              color: Theme.of(
                context,
              ).colorScheme.secondary.withValues(alpha: 0.2),
            ),
            shape: const StadiumBorder(),
          ),
          child: Text(
            'Cancel',
            style: Theme.of(context).textTheme.labelLarge?.copyWith(
              color: Theme.of(context).colorScheme.secondary,
            ),
          ),
        ),
        FilledButton(
          onPressed: () async {
            final name = _controller.text.trim();
            if (name.isEmpty) return;
            try {
              final newPlaylist = await audioSignal.createPlaylist(name);
              if (widget.song != null) {
                await audioSignal.addSongToPlaylist(
                  newPlaylist.id,
                  widget.song!.path,
                );
              } else if (widget.folderPath != null) {
                await audioSignal.addFolderToPlaylist(
                  newPlaylist.id,
                  widget.folderPath!,
                );
              }
              if (!context.mounted) return;
              final navigator = Navigator.of(context);
              navigator.pop(); // Close create dialog.
              if (widget.song != null || widget.folderPath != null) {
                navigator.pop(); // Close the picker underneath.
              }
              ToastService.show(
                'Created and added to $name',
                variant: AppToastVariant.success,
              );
            } catch (e) {
              debugPrint('Error creating playlist: $e');
            }
          },
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(
              context,
            ).colorScheme.secondary.withValues(alpha: 0.8),
            foregroundColor: Theme.of(context).colorScheme.surface,
            shape: const StadiumBorder(),
          ),
          child: const Text('Create'),
        ),
      ],
    );
  }
}
