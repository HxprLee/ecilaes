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
import '../models/history_entry.dart';
import '../models/song.dart';
import '../signals/audio_signal.dart';
import '../widgets/components/empty_sliver.dart';
import '../widgets/components/sliver_page_header.dart';
import '../widgets/components/song_grid_card.dart';
import '../widgets/components/song_list_view.dart';
import '../widgets/components/song_tile.dart';
import '../widgets/components/standard_sliver_grid.dart';
import '../widgets/components/view_toggle_button.dart';
import '../theme/app_theme_tokens.dart';

class RecentlyPlayedScreen extends StatelessWidget {
  const RecentlyPlayedScreen({super.key});

  String _formatRelativeTime(DateTime dateTime) {
    final diff = DateTime.now().difference(dateTime);
    if (diff.inDays > 7) {
      return '${dateTime.day}/${dateTime.month}/${dateTime.year}';
    } else if (diff.inDays >= 1) {
      return '${diff.inDays}d ago';
    } else if (diff.inHours >= 1) {
      return '${diff.inHours}h ago';
    } else if (diff.inMinutes >= 1) {
      return '${diff.inMinutes}m ago';
    } else {
      return 'Just now';
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SignalBuilder(builder: (context) {
        final historyEntries = audioSignal.historySongs.value;
        final songMap = audioSignal.songMap.value;
        final artDir = audioSignal.albumArtDir.value;
        final isGrid = audioSignal.isHistoryGridView.value;

        return CustomScrollView(
          slivers: [
            SliverPageHeader(
              title: 'Recently Played',
              actions: [
                ViewToggleButton(isGrid: audioSignal.isHistoryGridView),
              ],
            ),
            if (historyEntries.isEmpty)
              const EmptySliver(message: 'No songs played yet')
            else if (isGrid)
              StandardSliverGrid<HistoryEntry>(
                items: historyEntries,
                childAspectRatio: 0.75,
                itemBuilder: (context, entry, index) {
                  final song =
                      songMap[entry.songPath] ?? Song.fromPath(entry.songPath);
                  return SongGridCard(
                    song: song,
                    subtitle: '${entry.playCount} plays',
                    artPath: SongTile.getArtPath(song.path, artDir),
                    onTap: () => audioSignal.playSong(song),
                  );
                },
              )
            else
              SongListView(
                songs: historyEntries
                    .map(
                      (e) => songMap[e.songPath] ?? Song.fromPath(e.songPath),
                    )
                    .toList(),
                emptyMessage: 'No songs played yet',
                trailingBuilder: (context, song, index) {
                  final entry = historyEntries[index];
                  return Text(
                    _formatRelativeTime(entry.lastPlayed),
                    style: TextStyle(
                      color: context.mutedText(),
                      fontSize: 12,
                    ),
                  );
                },
              ),
          ],
        );
      }),
    );
  }
}