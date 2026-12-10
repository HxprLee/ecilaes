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

import 'dart:io';
import 'package:material_ui/material_ui.dart';
import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import '../../models/song.dart';
import '../../models/song_extensions.dart';
import '../../signals/overlay_signal.dart';
import '../components/flyout_sheet.dart';
import 'edit_metadata_dialog.dart';

void showSongInfoDialog(BuildContext context, Song song) {
  overlaySignal.push(ActiveOverlay.songInfo);

  showModalBottomSheet(
    context: context,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.3),
    isScrollControlled: true,
    useRootNavigator: true,
    sheetAnimationStyle: AnimationStyle(
      curve: const Cubic(0.68, 0.01, 0.55, 0.99),
      duration: const Duration(milliseconds: 500),
    ),
    builder: (context) => _SongInfoSheet(song: song, hostContext: context),
  ).whenComplete(() => overlaySignal.pop(ActiveOverlay.songInfo));
}

class _SongInfoSheet extends StatelessWidget {
  final Song song;

  /// The context that opened the sheet, still alive after the sheet pops.
  final BuildContext hostContext;

  const _SongInfoSheet({required this.song, required this.hostContext});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return FlyoutSheet(
      mainAxisSize: MainAxisSize.max,
      safeAreaTop: true,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 8, 16, 12),
            child: Row(
              children: [
                Text(
                  'Song info',
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.bold,
                    color: colorScheme.secondary,
                  ),
                ),
                const Spacer(),
                if (!song.isYt)
                  IconButton(
                    icon: Icon(
                      Icons.edit_outlined,
                      color: colorScheme.secondary.withValues(alpha: 0.6),
                      size: 18,
                    ),
                    tooltip: 'Edit info',
                    onPressed: () {
                      Navigator.pop(context);
                      EditMetadataDialog.show(hostContext, song: song);
                    },
                  ),
              ],
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
              child: _SongInfoContent(song: song),
            ),
          ),
        ],
      ),
    );
  }
}

class _SongInfoContent extends StatelessWidget {
  final Song song;

  const _SongInfoContent({required this.song});

  Future<Map<String, String>> _fetchInfo() async {
    final info = <String, String>{};

    info['Title'] = song.title;
    info['Artist'] = song.artist;
    if (song.album != null) info['Album'] = song.album!;

    if (song.isYt) {
      info['Source'] = 'YouTube';
      info['Video ID'] = song.path.substring(3);
    } else {
      info['Source'] = 'Local File';
      final file = File(song.path);
      info['File Path'] = song.path;
      if (file.existsSync()) {
        final sizeBytes = file.lengthSync();
        final sizeMb = sizeBytes / (1024 * 1024);
        info['File Size'] = '${sizeMb.toStringAsFixed(2)} MB';

        try {
          final metadata = readMetadata(file, getImage: false);

          if (metadata.title != null) info['Title'] = metadata.title!;
          if (metadata.artist != null) info['Artist'] = metadata.artist!;
          if (metadata.album != null) info['Album'] = metadata.album!;

          if (metadata.year != null) info['Year'] = metadata.year.toString();

          if (metadata.genres.isNotEmpty) {
            info['Genre'] = metadata.genres.join(', ');
          }
          if (metadata.trackNumber != null) {
            info['Track Number'] = metadata.trackNumber.toString();
          }
          if (metadata.discNumber != null) {
            info['Disc Number'] = metadata.discNumber.toString();
          }
          if (metadata.duration != null) {
            final d = metadata.duration!;
            final mins = d.inMinutes;
            final secs = (d.inSeconds % 60).toString().padLeft(2, '0');
            info['Duration'] = '$mins:$secs';
          }
        } catch (e) {
          info['Error'] = 'Could not read detailed metadata';
        }
      }

      // The library scan's bitrate, from lofty via fouca. The reader above
      // derives FLAC's from bit depth × sample rate (one uncompressed
      // channel), which disagrees with the real stream bitrate.
      if (song.bitrate != null) {
        info['Bitrate'] = '${song.bitrate} kbps';
      }
    }

    return info;
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Map<String, String>>(
      future: _fetchInfo(),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Padding(
            padding: EdgeInsets.symmetric(vertical: 48),
            child: Center(child: CircularProgressIndicator()),
          );
        }
        if (snapshot.hasError || !snapshot.hasData) {
          return Padding(
            padding: const EdgeInsets.all(24.0),
            child: Text(
              'Error loading info',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          );
        }

        final theme = Theme.of(context);
        final colorScheme = theme.colorScheme;
        final entries = snapshot.data!.entries.toList();

        return Container(
          decoration: BoxDecoration(
            color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: colorScheme.secondary.withValues(alpha: 0.1),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < entries.length; i++) ...[
                if (i > 0)
                  Divider(
                    height: 1,
                    color: colorScheme.secondary.withValues(alpha: 0.07),
                  ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 10,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 110,
                        child: Text(
                          entries[i].key,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colorScheme.secondary.withValues(alpha: 0.5),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: SelectableText(
                          entries[i].value,
                          scrollPhysics: const NeverScrollableScrollPhysics(),
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colorScheme.secondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}
