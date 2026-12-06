// Ecilaes - Cross-platform music player
// Copyright (C) 2024  hxprlee
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with this program.  If not, see <https://www.gnu.org/licenses/>.

import '../../models/song.dart';
export 'streaming_datasource.dart';
export 'streaming_stream_service.dart';
import 'streaming_datasource.dart';
import 'streaming_stream_service.dart';

/// Central registry for streaming providers.
///
/// Call [register] once per [SongSource] at startup (in [main.dart]).
/// After registration, use [datasource] and [streamService] to access
/// the active implementations.
final providerRegistry = ProviderRegistry();

class ProviderRegistry {
  final Map<SongSource, StreamingDatasource> _datasources = {};
  final Map<SongSource, StreamingStreamService> _streamServices = {};

  /// Registers a [StreamingDatasource] + [StreamingStreamService] pair for [source].
  /// Each [SongSource] may only be registered once.
  void register(SongSource source, StreamingDatasource ds, StreamingStreamService ss) {
    _datasources[source] = ds;
    _streamServices[source] = ss;
  }

  /// Returns the [StreamingDatasource] for [source].
  /// Throws if [source] is not registered.
  StreamingDatasource datasource(SongSource source) {
    final ds = _datasources[source];
    if (ds == null) {
      throw StateError('No datasource registered for $source. '
          'Register it in main.dart with providerRegistry.register().');
    }
    return ds;
  }

  /// Returns the [StreamingStreamService] for [source].
  /// Throws if [source] is not registered.
  StreamingStreamService streamService(SongSource source) {
    final ss = _streamServices[source];
    if (ss == null) {
      throw StateError('No stream service registered for $source. '
          'Register it in main.dart with providerRegistry.register().');
    }
    return ss;
  }

  /// All registered [SongSource]s.
  List<SongSource> get sources => _datasources.keys.toList();

  /// Whether [source] is registered.
  bool has(SongSource source) => _datasources.containsKey(source);

  /// Returns the display name for [source].
  String displayName(SongSource source) => datasource(source).displayName;
}
