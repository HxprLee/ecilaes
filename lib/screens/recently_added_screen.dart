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
import '../signals/audio_signal.dart';
import '../widgets/components/empty_sliver.dart';
import '../widgets/components/sliver_page_header.dart';
import '../widgets/components/song_grid_card.dart';
import '../widgets/components/song_list_view.dart';
import '../widgets/components/song_tile.dart';
import '../widgets/components/standard_sliver_grid.dart';
import '../widgets/components/view_toggle_button.dart';

class RecentlyAddedScreen extends StatelessWidget {
  const RecentlyAddedScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SignalBuilder(builder: (context) {
        final recentAdded = audioSignal.recentlyAdded.value;
        final artDir = audioSignal.albumArtDir.value;
        final isGrid = audioSignal.isHistoryGridView.value;

        return CustomScrollView(
          slivers: [
            SliverPageHeader(
              title: 'Recently Added',
              actions: [
                ViewToggleButton(isGrid: audioSignal.isHistoryGridView),
              ],
            ),
            if (recentAdded.isEmpty)
              const EmptySliver(message: 'No recently added songs')
            else if (isGrid)
              StandardSliverGrid(
                items: recentAdded,
                childAspectRatio: 0.75,
                itemBuilder: (context, song, index) => SongGridCard(
                  song: song,
                  artPath: SongTile.getArtPath(song.path, artDir),
                  onTap: () => audioSignal.playSong(song),
                ),
              )
            else
              SongListView(
                songs: recentAdded,
                emptyMessage: 'No recently added songs',
              ),
          ],
        );
      }),
    );
  }
}