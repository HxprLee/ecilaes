import 'package:ecilaes/services/youtube_datasource.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('mapToSong drops items without a videoId', () {
    expect(youtubeDatasource.mapToSong({'title': 'DEMON\'S SHOT'}), isNull);
    expect(youtubeDatasource.mapToSong({'title': 'DEMON\'S SHOT', 'videoId': ''}), isNull);
  });

  test('getArtworkUrl never emits an empty video id URL', () {
    expect(youtubeDatasource.getArtworkUrl(''), isEmpty);
    expect(
      youtubeDatasource.getArtworkUrl('abc123'),
      'https://img.youtube.com/vi/abc123/hqdefault.jpg',
    );
  });
}
