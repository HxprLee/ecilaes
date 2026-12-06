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
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:signals/signals_flutter.dart';
import '../../models/playlist.dart';
import '../../models/song.dart';
import '../../models/song_extensions.dart';
import '../../signals/audio_signal.dart';
import '../../services/youtube_datasource.dart';
import '../../theme/app_theme_tokens.dart';
import 'song_tile.dart';

class PlaylistCover extends StatelessWidget {
  final Playlist playlist;
  final double? width;
  final double? height;
  final double borderRadius;
  final FaIconData? iconOverride;
  final Color? iconColor;

  const PlaylistCover({
    super.key,
    required this.playlist,
    this.width,
    this.height,
    this.borderRadius = 12,
    this.iconOverride,
    this.iconColor,
  });

  @override
  Widget build(BuildContext context) {
    return SignalBuilder(builder: (context) {
      if (playlist.imagePath != null) {
        return _buildImage(FileImage(File(playlist.imagePath!)));
      }

      // If it's a special playlist or has no songs, use the icon placeholder.
      if (playlist.id == 'favorites' || 
          playlist.id == 'recently-played' || 
          playlist.id == 'recently-added' ||
          playlist.songPaths.isEmpty) {
        return _buildPlaceholder(context);
      }

      final allSongs = audioSignal.allSongs.value;
      final artDir = audioSignal.albumArtDir.value;

      // Find unique songs with artwork
      final songsWithArt = <Song>[];
      final seenArtKeys = <String>{};

      for (final path in playlist.songPaths) {
        final song = allSongs.firstWhere(
          (s) => s.path == path,
          orElse: () => Song.fromPath(path),
        );
        if (song.hasAlbumArt) {
          // Deduplicate by a semantic key.
          // We include file size because many songs (e.g. singles) might have 
          // different album tags but identical artwork files.
          String artKey;
          if (song.isStreaming) {
            artKey = song.path;
          } else {
            int? size;
            try {
              final artPath = SongTile.getArtPath(song.path, artDir);
              final file = File(artPath);
              if (file.existsSync()) {
                size = file.lengthSync();
              }
            } catch (_) {}
            
            artKey = '${song.artist}_$size';
          }
          
          if (!seenArtKeys.contains(artKey)) {
            songsWithArt.add(song);
            seenArtKeys.add(artKey);
            if (songsWithArt.length >= 4) break;
          }
        }
      }

      if (songsWithArt.isEmpty) {
        return _buildPlaceholder(context);
      }

      if (songsWithArt.length == 1) {
        return _buildSongArt(songsWithArt[0], artDir);
      }

      // Grid of 2, 3, or 4
      return _buildGrid(context, songsWithArt, artDir);
    });
  }

  Widget _buildImage(ImageProvider image) {
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(borderRadius),
        image: DecorationImage(image: image, fit: BoxFit.cover),
      ),
    );
  }

  Widget _buildSongArt(Song song, String? artDir) {
    if (song.isYt) {
      final videoId = song.path.substring(3);
      return _buildImage(
        NetworkImage(youtubeDatasource.getArtworkUrl(videoId)),
      );
    }
    final path = SongTile.getArtPath(song.path, artDir);
    return _buildImage(FileImage(File(path)));
  }

  Widget _buildPlaceholder(BuildContext context) {
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: _buildPlaceholderBackground(context),
        borderRadius: BorderRadius.circular(borderRadius),
      ),
      child: Center(
child: FaIcon(
          iconOverride ??
              (playlist.id == 'favorites'
                  ? FontAwesomeIcons.solidHeart
                  : FontAwesomeIcons.list),
          color: iconColor ?? Theme.of(context).colorScheme.secondary,
          size: (width != null && width! < 30)
              ? width! * 0.7
              : (width ?? 100) / 3,
        ),
      ),
    );
  }

  static Color _buildPlaceholderBackground(BuildContext context) {
    if (context.isMaterial3) {
      return context.colorScheme.surfaceContainerHighest.withValues(alpha: 0.7);
    }
    return Color.lerp(
      context.colorScheme.surface,
      Colors.white,
      0.05,
    )!.withValues(alpha: 0.7);
  }

  Widget _buildGrid(BuildContext context, List<Song> songs, String? artDir) {
    return Container(
      width: width,
      height: height,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(borderRadius)),
      child: Column(
        children: [
          Expanded(
            child: Row(
              children: [
                Expanded(child: _buildGridItem(songs[0], artDir)),
                Expanded(
                  child:
                      songs.length > 1
                          ? _buildGridItem(songs[1], artDir)
                          : Container(color: Colors.black.withValues(alpha: 0.1)),
                ),
              ],
            ),
          ),
          Expanded(
            child: Row(
              children: [
                Expanded(
                  child:
                      songs.length > 2
                          ? _buildGridItem(songs[2], artDir)
                          : Container(color: Colors.black.withValues(alpha: 0.1)),
                ),
                Expanded(
                  child:
                      songs.length > 3
                          ? _buildGridItem(songs[3], artDir)
                          : Container(color: Colors.black.withValues(alpha: 0.1)),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGridItem(Song song, String? artDir) {
    ImageProvider image;
    if (song.isYt) {
      final videoId = song.path.substring(3);
      image = NetworkImage(youtubeDatasource.getArtworkUrl(videoId));
    } else {
      image = FileImage(File(SongTile.getArtPath(song.path, artDir)));
    }
    return Container(
      decoration: BoxDecoration(
        image: DecorationImage(image: image, fit: BoxFit.cover),
      ),
    );
  }
}
