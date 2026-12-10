import 'package:ecilaes/models/song.dart';
import 'package:ecilaes/theme/app_theme_builder.dart';
import 'package:ecilaes/theme/app_theme_style.dart';
import 'package:ecilaes/widgets/dialogs/song_info_dialog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('bitrate comes from the scanned song', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppThemeBuilder.buildDark(AppThemeStyle.material3),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showSongInfoDialog(
                context,
                Song(
                  path: '/nonexistent/track.flac',
                  title: 'Scanned',
                  artist: 'Artist',
                  bitrate: 1082,
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('Song info'), findsOneWidget);
    expect(find.text('1082 kbps'), findsOneWidget);
  });
}
