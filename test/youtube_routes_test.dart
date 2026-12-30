import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ecilaes/router.dart';
import 'package:ecilaes/router/routes.dart';
import 'package:ecilaes/utils/navigation.dart';

void main() {
  testWidgets('canonical YTM detail routes resolve and legacy /youtube/ redirects', (tester) async {
    Future<String> resolved(String location) async {
      final matches = await router.routeInformationParser
          .parseRouteInformationWithDependencies(
        RouteInformation(uri: Uri.parse(location)),
        tester.element(find.byType(MaterialApp)),
      );
      return matches.uri.toString();
    }

    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    for (final path in ['album/MPREb_ACdwzmZ0LGI', 'artist/UC123', 'playlist/PL123']) {
      final canonical = '${AppRoutes.youtubeMusic}/$path';
      expect(await resolved('/youtube/$path'), canonical);
      expect(await resolved(canonical), canonical);
      expect(pageTitleFor(canonical), isNotEmpty);
    }
    expect(pageTitleFor('${AppRoutes.youtubeMusic}/album/MPREb_ACdwzmZ0LGI'), 'Album');
  });
}
