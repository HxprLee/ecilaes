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
import '../youtube_datasource.dart';
import 'provider_registry.dart';
import 'providers/monochrome/monochrome_stream_service.dart';
import 'youtube_stream_service.dart';

/// Registers every streaming provider with [providerRegistry].
///
/// A provider is a folder plus one line here. YouTube Music is the only
/// catalog; Monochrome is registered as audio-only, so it can serve bytes
/// without ever becoming a nav tab or a search cache.
void registerProviders() {
  providerRegistry.register(
    SongSource.youtubeMusic,
    youtubeDatasource,
    youtubeStreamService,
  );
  providerRegistry.registerAudio(
    SongSource.monochrome,
    monochromeStreamService,
  );
}
