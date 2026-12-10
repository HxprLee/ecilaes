import 'package:ecilaes/models/song.dart';
import 'package:ecilaes/services/fouca/fouca_engine.dart';
import 'package:ecilaes/signals/audio_signal.dart';
import 'package:ecilaes/theme/app_theme_builder.dart';
import 'package:ecilaes/theme/app_theme_style.dart';
import 'package:ecilaes/widgets/dialogs/playback_info_dialog.dart';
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
}
