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

/// Local replacement for `ytmusicapi_dart`'s `SearchFilterType` so the UI and
/// datasource interface no longer depend on that package.
// ignore_for_file: constant_identifier_names
enum SearchFilterType {
  songs,
  videos,
  albums,
  artists,
  playlists,
  community_playlists,
  featured_playlists,
  uploads,
  profiles,
  podcasts,
  episodes;
}
