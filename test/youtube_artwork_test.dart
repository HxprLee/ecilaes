import 'package:ecilaes/models/song.dart';
import 'package:ecilaes/models/song_extensions.dart';
import 'package:ecilaes/services/youtube_datasource.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  bool isYtFrame(String? url) =>
      url != null &&
      (url.contains('img.youtube.com') || url.contains('i.ytimg.com'));

  test('mapToSong drops items without a videoId', () {
    expect(youtubeDatasource.mapToSong({'title': 'DEMON\'S SHOT'}), isNull);
    expect(youtubeDatasource.mapToSong({'title': 'DEMON\'S SHOT', 'videoId': ''}), isNull);
  });

  test('cached artwork falls back to a YT video frame on miss', () {
    expect(youtubeDatasource.getCachedArtworkUrl(''), isEmpty);
    expect(
      youtubeDatasource.getCachedArtworkUrl('uncachedVideo1'),
      'https://i.ytimg.com/vi/uncachedVideo1/sddefault.jpg',
    );
  });

  test('radio panel nested thumbnail map is resolved by mapToSong', () {
    const videoId = 'radioVideo1';
    final parsed = youtubeDatasource.parseWatchPlaylistSafeForTest([
      {
        'playlistPanelVideoRenderer': {
          'videoId': videoId,
          'title': {'runs': [{'text': 'Radio Track'}]},
          'thumbnail': {'thumbnails': [
            {'url': 'https://yt3.googleusercontent.com/art=w120-h120-l90-rj'},
          ]},
        },
      },
    ]);
    final song = youtubeDatasource.mapToSong(parsed.single);
    expect(song!.thumbnailUrl,
        'https://yt3.googleusercontent.com/art=w600-h600-l90-rj');
    expect(song.hasAlbumArt, isTrue);
    expect(youtubeDatasource.getCachedSongArtworkUrl(song), song.thumbnailUrl);
  });

  test('yt3 browse/home artwork is preserved and cached', () async {
    const videoId = 'browseVideo1';
    final song = youtubeDatasource.mapToSong({
      'videoId': videoId,
      'title': 'Song Mix',
      'durationSeconds': 116,
      'thumbnails': [
        {'url': 'https://yt3.googleusercontent.com/art=w226-h226-l90-rj'},
        {'url': 'https://yt3.googleusercontent.com/art=w544-h544-l90-rj'},
      ],
    });
    expect(song, isNotNull);
    expect(
      song!.thumbnailUrl,
      'https://yt3.googleusercontent.com/art=w600-h600-l90-rj',
    );
    expect(song.duration, const Duration(seconds: 116));
    expect(await youtubeDatasource.getArtworkUrl(videoId), song.thumbnailUrl);
    expect(
      await youtubeDatasource.getSongArtworkUrl(song),
      song.thumbnailUrl,
    );
  });

  test('yt3 search song thumbnail sizing is upgraded', () async {
    const videoId = 'searchVideo1';
    final song = youtubeDatasource.mapToSong({
      'videoId': videoId,
      'title': 'Song',
      'thumbnails': [
        {'url': 'https://yt3.googleusercontent.com/art=w60-h60-l90-rj'},
        {'url': 'https://yt3.googleusercontent.com/art=w120-h120-l90-rj'},
      ],
    });
    expect(
      song!.thumbnailUrl,
      'https://yt3.googleusercontent.com/art=w600-h600-l90-rj',
    );
    expect(await youtubeDatasource.getArtworkUrl(videoId), song.thumbnailUrl);
  });

  test('YT video frames are never used as music song artwork', () async {
    const videoId = 'ytFrameVideo1';
    final song = youtubeDatasource.mapToSong({
      'videoId': videoId,
      'title': 'Song',
      'thumbnail': [
        {'url': 'https://i.ytimg.com/vi/$videoId/hqdefault.jpg?sqp=token'},
      ],
    });
    expect(song!.isYtVideo, isFalse);
    expect(song.isYtMusic, isTrue);
    expect(isYtFrame(song.thumbnailUrl), isFalse);
    expect(song.thumbnailUrl, isNull);
    expect(
      youtubeDatasource.getCachedSongArtworkUrl(song),
      'https://i.ytimg.com/vi/$videoId/sddefault.jpg',
    );
    expect(
      youtubeDatasource.transformThumbnail(
        'https://img.youtube.com/vi/$videoId/hqdefault.jpg',
      ),
      'https://img.youtube.com/vi/$videoId/sddefault.jpg',
    );
  });

  test('YTM thumbnail lists are chosen over YT frames in the same list', () {
    const videoId = 'mixedVideo1';
    final song = youtubeDatasource.mapToSong({
      'videoId': videoId,
      'title': 'Song',
      'thumbnails': [
        {'url': 'https://i.ytimg.com/vi/$videoId/hqdefault.jpg'},
        {'url': 'https://yt3.googleusercontent.com/art=w120-h120-l90-rj'},
      ],
    });
    expect(
      song!.thumbnailUrl,
      'https://yt3.googleusercontent.com/art=w600-h600-l90-rj',
    );
  });

  test('resultType video and non-ATV videoType classify as YT videos with YT thumbnails', () async {
    const videoId = 'realVideo1';
    final song = youtubeDatasource.mapToSong({
      'videoId': videoId,
      'title': 'Official Music Video',
      'resultType': 'video',
      'videoType': 'MUSIC_VIDEO_TYPE_OMV',
      'thumbnails': [
        {'url': 'https://i.ytimg.com/vi/$videoId/hqdefault.jpg'},
      ],
    });
    expect(song!.isYtVideo, isTrue);
    expect(song.isYtMusic, isFalse);
    expect(song.thumbnailUrl, 'https://i.ytimg.com/vi/$videoId/sddefault.jpg');
    expect(youtubeDatasource.getCachedSongArtworkUrl(song), song.thumbnailUrl);
    expect(await youtubeDatasource.getSongArtworkUrl(song), song.thumbnailUrl);
    expect(youtubeDatasource.transformThumbnail(
      'https://img.youtube.com/vi/$videoId/hqdefault.jpg',
      isYtVideo: true,
    ), 'https://img.youtube.com/vi/$videoId/sddefault.jpg');
    expect(
      youtubeDatasource.getCachedArtworkUrl(videoId),
      'https://i.ytimg.com/vi/$videoId/sddefault.jpg',
    );
  });

  test('non-ATV videoType without resultType still classifies as a video', () {
    final song = youtubeDatasource.mapToSong({
      'videoId': 'realVideo2',
      'title': 'Video',
      'videoType': 'MUSIC_VIDEO_TYPE_UGC',
      'thumbnail': [
        {'url': 'https://i.ytimg.com/vi/realVideo2/hqdefault.jpg'},
      ],
    });
    expect(song!.isYtVideo, isTrue);
    expect(song.thumbnailUrl, 'https://i.ytimg.com/vi/realVideo2/sddefault.jpg');
  });

  test('video thumbnails strip sqp/rs tokens and never downgrade maxresdefault', () {
    expect(
      youtubeDatasource.transformThumbnail(
        'https://i.ytimg.com/vi/abc123/maxresdefault.jpg?sqp=token&rs=other',
      ),
      'https://i.ytimg.com/vi/abc123/maxresdefault.jpg',
    );
    expect(
      youtubeDatasource.transformThumbnail(
        '//i.ytimg.com/vi/abc123/hqdefault.jpg?sqp=token',
      ),
      'https://i.ytimg.com/vi/abc123/sddefault.jpg',
    );
  });

  test('video items without raw thumbnails get a synthesized YT frame', () {
    final song = youtubeDatasource.mapToSong({
      'videoId': 'noThumbVideo',
      'title': 'Video',
      'resultType': 'video',
    });
    expect(song!.isYtVideo, isTrue);
    expect(
      song.thumbnailUrl,
      'https://i.ytimg.com/vi/noThumbVideo/sddefault.jpg',
    );
    expect(youtubeDatasource.getCachedSongArtworkUrl(song), song.thumbnailUrl);
  });

  test('tap video round-trips through queue cached JSON with YT artwork', () {
    const videoId = 'roundTripVideo';
    final video = Song(
      path: 'yt:$videoId',
      title: 'Video',
      thumbnailUrl: 'https://i.ytimg.com/vi/$videoId/sddefault.jpg',
      isYtVideo: true,
    );
    final json = <String, dynamic>{
      'path': video.path,
      'title': video.title,
      'thumbnailUrl': video.thumbnailUrl,
      'isYtVideo': video.isYtVideo,
    };
    final restored = Song(
      path: json['path'] as String,
      title: json['title'] as String,
      thumbnailUrl: json['thumbnailUrl'] as String?,
      isYtVideo: json['isYtVideo'] as bool? ?? false,
    );
    expect(restored.isYtVideo, isTrue);
    expect(restored.thumbnailUrl, video.thumbnailUrl);
    expect(youtubeDatasource.getCachedSongArtworkUrl(restored), video.thumbnailUrl);
    expect(
      youtubeDatasource.getCachedSongArtworkUrl(Song.fromPath('yt:$videoId')),
      video.thumbnailUrl,
    );
  });

  test('video classification survives Song JSON serialization', () {
    final video = Song(path: 'yt:realVideo1', title: 'Video', isYtVideo: true);
    final music = Song(path: 'yt:song1', title: 'Song');
    expect(Song.fromJson(video.toJson()).isYtVideo, isTrue);
    expect(Song.fromJson(music.toJson()).isYtVideo, isFalse);
    expect(video.copyWith(isYtVideo: false).isYtVideo, isFalse);
  });
}
