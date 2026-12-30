import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:ecilaes/services/fouca/frb_generated/api.dart';
import 'package:ecilaes/services/fouca/frb_generated/frb_generated.dart';

void main() {
  test('searchPage returns first page and continuation; next page loads', () async {
    await FoucaCore.init();
    final bridge = const YtCatalogBridge();
    final p1 = jsonDecode(await bridge.searchPage(
      query: 'bad habits',
      filter: 'songs',
    )) as Map<String, dynamic>;
    final items = (p1['items'] as List?) ?? [];
    final token = p1['continuation']?.toString();
    expect(items, isNotEmpty);
    expect(token, isNotNull, reason: 'songs filter should expose a continuation token');

    final p2 = jsonDecode(await bridge.searchContinuation(
      token: token!,
      filter: 'songs',
    )) as Map<String, dynamic>;
    expect((p2['items'] as List?) ?? [], isNotEmpty);
  });
}
