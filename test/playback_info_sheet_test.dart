import 'package:ecilaes/models/song.dart';
import 'package:ecilaes/services/fouca/fouca_engine.dart';
import 'package:ecilaes/signals/audio_signal.dart';
import 'package:ecilaes/theme/app_theme_builder.dart';
import 'package:ecilaes/theme/app_theme_style.dart';
import 'package:ecilaes/widgets/dialogs/playback_info_dialog.dart';
import 'package:ecilaes/widgets/morphing_player.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() => audioSignal.currentSong.value = null);

  Future<void> pumpSheet(WidgetTester tester, FoucaEngineStats stats) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppThemeBuilder.buildDark(AppThemeStyle.material3),
        home: Scaffold(
          body: SizedBox(
            height: 800,
            child: PlaybackInfoSheetBody(statsOverride: stats),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('renders the decoder and output rows', (tester) async {
    audioSignal.currentSong.value = Song(
      path: 'yt:abc',
      title: 'Test song',
      artist: 'Test artist',
    );

    await pumpSheet(
      tester,
      const FoucaEngineStats(
        container: 'MP4',
        codec: 'AAC',
        sourceSampleRate: 44100,
        sourceChannels: 2,
        bitrateKbps: 128,
        outputSampleRate: 48000,
        outputChannels: 2,
        deviceName: 'Test output',
        sampleFormat: 'F32',
        ringMs: 500,
        trackGainDb: -2.5,
        dsp: DspSettings(eqEnabled: true),
      ),
    );

    expect(find.text('Playback info'), findsOneWidget);
    expect(find.text('Test song'), findsOneWidget);
    // Decoder.
    expect(find.text('AAC'), findsOneWidget);
    expect(find.text('MP4'), findsOneWidget);
    expect(find.text('44100 Hz'), findsOneWidget);
    expect(find.text('128 kbps'), findsOneWidget);
    // Resampler.
    expect(find.text('44100 Hz -> 48000 Hz'), findsOneWidget);
    // DSP.
    expect(find.text('EQ'), findsOneWidget);
    expect(find.text('-2.50 dB'), findsOneWidget);
    // Output.
    expect(find.text('Test output'), findsOneWidget);
    expect(find.text('32-bit float - 48000 Hz - Stereo'), findsOneWidget);
    expect(find.text('~500 ms'), findsOneWidget);
  });

  testWidgets('shows the empty state when no track is loaded', (tester) async {
    await pumpSheet(tester, const FoucaEngineStats(outputSampleRate: 48000));

    expect(find.text('Nothing is playing'), findsWidgets);
    expect(find.text('Decoder'), findsNothing);
    expect(find.text('Output'), findsNothing);
  });

  testWidgets('value cells do not scroll on touch', (tester) async {
    await pumpSheet(tester, const FoucaEngineStats(outputSampleRate: 48000));

    final cells = tester.widgetList<SelectableText>(find.byType(SelectableText));
    expect(cells, isNotEmpty);
    for (final cell in cells) {
      expect(cell.scrollPhysics, isA<NeverScrollableScrollPhysics>());
    }
  });

  testWidgets('a failed stats read still shows the track and real status', (
    tester,
  ) async {
    // An unreadable stats snapshot decodes to all zeros; the sheet must
    // still render, and the Engine card must reflect the actual transport
    // state instead of claiming nothing is playing.
    audioSignal.currentSong.value = Song(
      path: 'yt:abc',
      title: 'Still playing',
      artist: 'Test artist',
    );

    await pumpSheet(tester, const FoucaEngineStats());

    expect(tester.takeException(), isNull);
    expect(find.text('Still playing'), findsOneWidget);
    expect(find.text('Nothing is playing'), findsNothing);
    expect(find.text('Paused: Still playing'), findsOneWidget);
    expect(find.text('Decoder'), findsNothing);
  });

  group('codecBadgeLabel', () {
    test('uses the engine codec and bitrate when available', () {
      final song = Song(path: '/music/foo.mp3', title: 'Foo');
      expect(
        codecBadgeLabel(song, codec: 'MP3', kbps: 320),
        'MP3 | 320Kbps',
      );
    });

    test('a local file falls back to its real extension', () {
      final song = Song(path: '/music/foo.bar.flac', title: 'Foo');
      expect(codecBadgeLabel(song), 'FLAC | --Kbps');
    });

    test('a stream never prints the raw provider id', () {
      final song = Song(path: 'yt:OA-RER35IZO', title: 'Foo');
      expect(codecBadgeLabel(song), 'YouTube | --Kbps');
      expect(codecBadgeLabel(song), isNot(contains('OA-RER35IZO')));
    });

    test('an average bitrate is marked as approximate', () {
      final song = Song(path: 'monochrome:abc', title: 'Foo');
      expect(
        codecBadgeLabel(song, codec: 'FLAC', kbps: 1411, average: true),
        'FLAC | ~1411Kbps',
      );
    });
  });

  group('bitrateFor', () {
    test('a stated bitrate wins over the size', () {
      const stats = FoucaEngineStats(bitrateKbps: 320, fileSizeBytes: 9999999);
      expect(
        stats.bitrateFor(const Duration(seconds: 180)),
        (kbps: 320, average: false),
      );
    });

    test('a lossless stream derives its average from size and length', () {
      // 35,280,000 bytes over 180 s is 1568 kbps.
      const stats = FoucaEngineStats(fileSizeBytes: 35280000);
      expect(
        stats.bitrateFor(const Duration(seconds: 180)),
        (kbps: 1568, average: true),
      );
    });

    test('no size or no duration means no bitrate, never a guess', () {
      const noSize = FoucaEngineStats();
      const noDuration = FoucaEngineStats(fileSizeBytes: 35280000);
      expect(noSize.bitrateFor(const Duration(seconds: 180)), isNull);
      expect(noDuration.bitrateFor(Duration.zero), isNull);
      expect(noDuration.bitrateFor(null), isNull);
    });
  });
}
