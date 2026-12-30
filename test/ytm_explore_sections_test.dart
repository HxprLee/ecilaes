import 'package:flutter_test/flutter_test.dart';
import 'package:ecilaes/services/youtube_datasource.dart';

void main() {
  test('Explore Top Songs MRLIR rows are normalized with videoId', () {
    final datasource = YoutubeDatasource();
    final row = {
      'musicResponsiveListItemRenderer': {
        'flexColumns': [
          {
            'musicFlexibleMatrixColumnRenderer': {
              'text': {'runs': [{'text': 'Bad Habits', 'navigationEndpoint': {'watchEndpoint': {'videoId': 'hJWSZDJb-W4'}}}]},
            },
          },
          {
            'musicFlexibleMatrixColumnRenderer': {
              'text': {'runs': [{'text': 'Ed Sheeran'}]},
            },
          },
        ],
        'thumbnail': {
          'musicThumbnailRenderer': {
            'thumbnail': {'thumbnails': [{'url': 'https://yt3.googleusercontent.com/art=w120-h120-l90-rj'}]},
          },
        },
        'overlay': {
          'musicItemThumbnailOverlayRenderer': {
            'content': {
              'musicPlayButtonRenderer': {
                'playNavigationEndpoint': {'watchPlaylistEndpoint': {'videoId': 'hJWSZDJb-W4'}},
              },
            },
          },
        },
      },
    };
    final normalized = datasource.parseExploreSongRowsForTest([row]);
    expect(normalized, hasLength(1));
    expect(normalized.first['title'], 'Bad Habits');
    expect(normalized.first['videoId'], 'hJWSZDJb-W4');
    expect(datasource.mapToSong(normalized.first)?.path, 'yt:hJWSZDJb-W4');
  });

  test('Home continuation token resolves from FEmusic_home payload', () {
    final datasource = YoutubeDatasource();
    final response = {
      'contents': {
        'singleColumnBrowseResultsRenderer': {
          'tabs': [
            {
              'tabRenderer': {
                'content': {
                  'sectionListRenderer': {
                    'contents': [
                      {'musicShelfRenderer': {'title': {'runs': [{'text': 'Listen again'}]}}},
                    ],
                    'continuations': [
                      {
                        'nextContinuationData': {
                          'continuation': '4qmFsgI8EhpGRW11c2ljX2hvbWU%3D',
                        },
                      },
                    ],
                  },
                },
              },
            },
          ],
        },
      },
    };
    final continuation = datasource.homeContinuation(response);
    expect(continuation, isA<Map>());
    expect(
      (continuation as Map)['nextContinuationData']['continuation'],
      '4qmFsgI8EhpGRW11c2ljX2hvbWU%3D',
    );
    expect(datasource.homeContinuation({}), isNull);
  });
}
