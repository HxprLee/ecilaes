import 'dart:io';

import 'package:ecilaes/services/share_intent_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('desktop incoming shares never activate Android channels', (
    tester,
  ) async {
    final service = ShareIntentService();
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    const channels = [
      MethodChannel('ecilaes/share'),
      MethodChannel('ecilaes/share/updates'),
    ];
    for (final channel in channels) {
      // Model an absent native implementation while recording any invocation.
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        throw MissingPluginException();
      });
    }
    addTearDown(() async {
      await service.dispose();
      for (final channel in channels) {
        messenger.setMockMethodCallHandler(channel, null);
      }
    });

    expect(await service.incomingShares.toList(), isEmpty);
    final subscription = service.incomingShares.listen(
      (_) => fail('Unexpected share'),
    );
    await subscription.cancel();
    await tester.pump();
    expect(calls, isEmpty);
    expect(tester.takeException(), isNull);
  }, skip: Platform.isAndroid);

  testWidgets('desktop outgoing shares still copy text and file paths', (
    tester,
  ) async {
    final service = ShareIntentService();
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    addTearDown(() async {
      await service.dispose();
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
    });
    await service.shareText('https://music.youtube.com/watch?v=test');
    await service.shareFile('/music/test.flac');
    expect(copied, [
      'https://music.youtube.com/watch?v=test',
      '/music/test.flac',
    ]);
    expect(tester.takeException(), isNull);
  }, skip: Platform.isAndroid);
}
