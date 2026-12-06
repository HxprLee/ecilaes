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
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import '../../models/song.dart';
import '../../signals/audio_signal.dart';
import '../../theme/app_theme_tokens.dart';

/// A reusable pair of "Play" + "Shuffle" buttons used at the top of
/// every detail screen (album, artist, playlist, YT equivalents).
///
/// Replaces the duplicated `ElevatedButton.icon(Play)` +
/// `OutlinedButton.icon(Shuffle)` pair that was previously copy-pasted
/// across six screens.
class PlayShuffleActions extends StatelessWidget {
  /// Songs that will be played in order when "Play" is pressed.
  final List<Song> songs;

  /// Optional explicit "start" song for the shuffle branch.
  final Song? shuffleStart;

  /// When true the buttons render with a circular shape (used by YT
  /// detail screens). Defaults to the stadium shape used by local
  /// detail screens.
  final bool isCircular;

  const PlayShuffleActions({
    super.key,
    required this.songs,
    this.shuffleStart,
    this.isCircular = false,
  });

  @override
  Widget build(BuildContext context) {
    final cs = context.colorScheme;
    final shape = isCircular
        ? const CircleBorder()
        : const StadiumBorder();

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ElevatedButton.icon(
          onPressed: songs.isEmpty
              ? null
              : () => audioSignal.playSong(
                    songs.first,
                    fromList: songs,
                  ),
          icon: const FaIcon(FontAwesomeIcons.play, size: 16),
          label: const Text('Play'),
          style: ElevatedButton.styleFrom(
            backgroundColor: cs.secondary,
            foregroundColor: cs.onSecondary,
            padding: const EdgeInsets.symmetric(
              horizontal: 24,
              vertical: 12,
            ),
            shape: shape,
          ),
        ),
        const SizedBox(width: 12),
        OutlinedButton.icon(
          onPressed: songs.isEmpty
              ? null
              : () => audioSignal.playShuffledFromList(
                    songs,
                    start: shuffleStart,
                  ),
          icon: const FaIcon(FontAwesomeIcons.shuffle, size: 16),
          label: const Text('Shuffle'),
          style: OutlinedButton.styleFrom(
            side: BorderSide(
              color: cs.secondary.withValues(alpha: 0.2),
            ),
            foregroundColor: cs.secondary,
            padding: const EdgeInsets.symmetric(
              horizontal: 24,
              vertical: 12,
            ),
            shape: shape,
          ),
        ),
      ],
    );
  }
}