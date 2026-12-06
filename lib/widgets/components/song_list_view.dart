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
import '../../models/song.dart';
import 'song_tile.dart';
import 'standard_sliver_list.dart';

class SongListView extends StatelessWidget {
  final List<Song> songs;
  final bool showIndex;
  final Widget Function(BuildContext, Song, int)? trailingBuilder;
  final String emptyMessage;
  final String? playlistId;
  final bool addBottomPadding;

  const SongListView({
    super.key,
    required this.songs,
    this.showIndex = false,
    this.trailingBuilder,
    this.emptyMessage = 'No songs found',
    this.playlistId,
    this.addBottomPadding = true,
  });

  @override
  Widget build(BuildContext context) {
    return StandardSliverList<Song>(
      items: songs,
      emptyMessage: emptyMessage,
      addBottomPadding: addBottomPadding,
      itemBuilder: (context, song, index) => SongTile(
        song: song,
        index: showIndex ? index : null,
        trailing: trailingBuilder?.call(context, song, index),
        playlistId: playlistId,
        fromList: songs,
      ),
    );
  }
}
