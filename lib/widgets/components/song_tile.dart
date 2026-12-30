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
import 'package:signals/signals_flutter.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import '../../models/song.dart';
import '../../signals/audio_signal.dart';
import '../../theme/app_theme_tokens.dart';
import '../../models/song_extensions.dart';
import '../../services/youtube_datasource.dart';
import '../../services/song_cache.dart';
import '../song_actions_sheet.dart';
import 'tile_constants.dart';

class SongTile extends StatelessWidget {
  final Song song;
  final int? index;
  final Widget? trailing;
  final VoidCallback? onTap;
  final String? playlistId;
  final List<Song>? fromList;
  /// Override the art directory path (used by callers that don't have access to
  /// audioSignal.albumArtDir, e.g. search tabs).
  final String? artDirPath;

  const SongTile({
    super.key,
    required this.song,
    this.index,
    this.trailing,
    this.onTap,
    this.playlistId,
    this.fromList,
    this.artDirPath,
  });

  static String getArtPath(String songPath, String? artDirPath) {
    if (artDirPath == null) return '';
    final fileName = SongCache.artFileName(songPath);
    return '$artDirPath/$fileName';
  }


  String _formatDuration(Duration duration) {
    if (duration == Duration.zero) return '--:--';
    String twoDigits(int n) => n.toString().padLeft(2, '0');
    final minutes = duration.inMinutes.remainder(60);
    final seconds = duration.inSeconds.remainder(60);
    return '$minutes:${twoDigits(seconds)}';
  }

  @override
  Widget build(BuildContext context) {
    return SignalBuilder(builder: (context) {
      final isCurrent = audioSignal.currentSong.value?.path == song.path;
      final artDir = artDirPath ?? audioSignal.albumArtDir.value;
      final isYoutube = song.isYt;
      final hasArt = song.hasAlbumArt && (artDir != null || isYoutube);
      final artPath = hasArt && !isYoutube ? SongTile.getArtPath(song.path, artDir) : '';
      final String? ytThumbnailUrl = isYoutube
          ? youtubeDatasource.getCachedSongArtworkUrl(song)
          : null;

      return ListTile(
        contentPadding: TileConstants.tileContentPadding,
        leading: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (index != null)
              SizedBox(
                width: 32,
                child: Text(
                  '${index! + 1}',
                  style: TextStyle(
                    color: context.mutedText(),
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            _SongTileArt(
              artPath: artPath,
              ytThumbnailUrl: ytThumbnailUrl,
              isYoutube: isYoutube,
              hasArt: hasArt,
            ),
          ],
        ),
        title: Text(
          song.title,
          style: TextStyle(
            color: context.colorScheme.secondary,
            fontWeight: isCurrent ? FontWeight.bold : FontWeight.w600,
            fontSize: 14,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: Text(
          song.artist,
          style: TextStyle(
            color: context.subtitleText(),
            fontSize: 12,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        trailing:
            trailing ??
            Text(
              _formatDuration(song.duration ?? Duration.zero),
              style: TextStyle(
                color: context.mutedText(),
                fontSize: 12,
              ),
            ),
        onTap: onTap ??
            () {
              if (playlistId != null) {
                final playlist = audioSignal.playlists.value
                    .firstWhere((p) => p.id == playlistId);
                final resolvedSongs =
                    playlist.songPaths.map(audioSignal.resolveSong).toList();
                audioSignal.playSong(song, fromList: resolvedSongs);
              } else {
                audioSignal.playSong(song, fromList: fromList);
              }
            },
        onLongPress: () {
          showSongMoreActionsSheet(
            context: context,
            song: song,
            playlistId: playlistId,
          );
        },
      );
    });
  }
}

/// Internal helper for [SongTile] leading-art rendering.
class _SongTileArt extends StatelessWidget {
  final String artPath;
  final String? ytThumbnailUrl;
  final bool isYoutube;
  final bool hasArt;

  const _SongTileArt({
    required this.artPath,
    required this.ytThumbnailUrl,
    required this.isYoutube,
    required this.hasArt,
  });

  @override
  Widget build(BuildContext context) {
    final url = ytThumbnailUrl;
    if (hasArt && isYoutube) {
      if (url == null || url.isEmpty) {
        return _box(
          context,
          child: Center(
            child: FaIcon(
              FontAwesomeIcons.music,
              size: 18,
              color: context.disabledIcon(0.24),
            ),
          ),
        );
      }
      return _box(
        context,
        image: DecorationImage(
          image: ResizeImage(
            NetworkImage(url),
            width: TileConstants.tileLeadingSize.round(),
          ),
          fit: BoxFit.cover,
        ),
      );
    }
    if (hasArt) {
      return _box(
        context,
        image: DecorationImage(
          image: ResizeImage(
            FileImage(File(artPath)),
            width: TileConstants.tileLeadingSize.round(),
          ),
          fit: BoxFit.cover,
        ),
      );
    }
    return _box(
      context,
      child: Center(
        child: FaIcon(
          FontAwesomeIcons.music,
          size: 18,
          color: context.disabledIcon(0.24),
        ),
      ),
    );
  }

  Widget _box(BuildContext context, {DecorationImage? image, Widget? child}) {
    return Container(
      width: TileConstants.tileLeadingSize,
      height: TileConstants.tileLeadingSize,
      decoration: BoxDecoration(
        color: context.placeholderBg(),
        borderRadius: BorderRadius.circular(8),
        image: image,
      ),
      child: child,
    );
  }
}