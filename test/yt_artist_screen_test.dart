import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ecilaes/screens/yt_artist_screen.dart';
import 'package:ecilaes/theme/app_theme_builder.dart';
import 'package:ecilaes/theme/app_theme_style.dart';

void main() {
  testWidgets('artist detail screen renders without cast errors', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: AppThemeBuilder.buildDark(AppThemeStyle.signature),
      home: const YtArtistScreen(channelId: 'UC1', name: 'Artist'),
    ));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}
