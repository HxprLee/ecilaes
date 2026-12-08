import 'package:ecilaes/models/song.dart';
import 'package:ecilaes/screens/search/search_result_screen.dart';
import 'package:ecilaes/services/streaming/provider_registry.dart';
import 'package:ecilaes/services/streaming/youtube_stream_service.dart';
import 'package:ecilaes/services/youtube_datasource.dart';
import 'package:ecilaes/signals/search_signal.dart';
import 'package:ecilaes/signals/settings_signal.dart';
import 'package:ecilaes/theme/app_theme_builder.dart';
import 'package:ecilaes/theme/app_theme_style.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'YouTube songs use populated results and other filters use raw results',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => '/tmp/ecilaes-search-test',
      );
      addTearDown(() {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
        searchSignal.cancelSearches();
        searchSignal.youtubeSearchResults.value = [];
        searchSignal.ytSearchResults.value = [];
        searchSignal.ytSearchFilter.value = SearchFilterType.songs;
      });
      providerRegistry.register(
        SongSource.youtubeMusic,
        youtubeDatasource,
        youtubeStreamService,
      );
      settingsSignal.defaultStreamingProvider.value = SongSource.youtubeMusic;
      searchSignal.searchQuery.value = '';
      searchSignal.ytSearchFilter.value = SearchFilterType.songs;
      searchSignal.streamingSearchResults[SongSource.youtubeMusic]!.value = [];
      searchSignal.youtubeSearchResults.value = [
        Song(
          path: 'yt:regression',
          title: 'Visible song result',
          artist: 'Test artist',
        ),
      ];
      searchSignal.ytSearchResults.value = [
        {'title': 'Visible raw result', 'videoId': 'raw-result'},
      ];
      searchSignal.isSearchingYoutube.value = false;
      searchSignal.hasMoreYtResults.value = false;
      searchSignal.cancelSearches();

      await tester.pumpWidget(
        MaterialApp(
          theme: AppThemeBuilder.buildDark(AppThemeStyle.material3),
          home: const SearchResultScreen(),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('YouTube Music'), findsOneWidget);
      expect(find.text('youtubeMusic'), findsNothing);
      await tester.tap(find.text('YouTube Music'));
      await tester.pumpAndSettle();
      expect(find.text('Visible song result'), findsOneWidget);
      expect(find.text('No YouTube songs found'), findsNothing);

      // The same binding must update as pagination appends songs.
      searchSignal.youtubeSearchResults.value = [
        ...searchSignal.youtubeSearchResults.value,
        Song(path: 'yt:page2', title: 'Second page song'),
      ];
      await tester.pumpAndSettle();
      expect(find.text('Second page song'), findsOneWidget);

      await tester.tap(find.text('Videos'));
      await tester.pumpAndSettle();
      // An empty query clears results when the filter changes. Seed the
      // response afterward, as the real asynchronous search would do.
      searchSignal.ytSearchResults.value = [
        {'title': 'Visible raw result', 'videoId': 'raw-result'},
      ];
      await tester.pumpAndSettle();
      expect(find.text('Visible raw result'), findsOneWidget);
      expect(find.text('Visible song result'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
