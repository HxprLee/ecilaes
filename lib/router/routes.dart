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

/// Typed route path constants used across the codebase.
/// Replace all string literal route paths with these constants.
abstract class AppRoutes {
  // Home
  static const String home = '/';

  // Library
  static const String songs = '/songs';
  static const String library = '/library';
  static const String explorer = '/explorer';
  static const String playlists = '/playlists';
  static const String playlist = '/playlist';
  static const String artists = '/artists';
  static const String albums = '/albums';
  static const String recentlyPlayed = '/recently-played';
  static const String recentlyAdded = '/recently-added';
  static const String mostPlayed = '/most-played';

  // Search
  static const String search = '/search';
  static const String searchResult = '/search-result';
  static const String seeMore = '/see-more';
  static const String mood = '/mood';

  // Streaming providers
  /// Canonical path for the YouTube Music provider home tab. Dynamic per
  /// provider: `<source.name>` (e.g. `/youtubeMusic`).
  static const String youtubeMusic = '/youtubeMusic';
  static const String streamingHome = '/streaming';

  // Back-compat: legacy path still resolves to the YouTube Music screen.
  static const String youtube = youtubeMusic;

  // Provider library routes
  static const String ytLibraryPlaylists = '/yt-library/playlists';
  static const String ytLibraryAlbums = '/yt-library/albums';
  static const String ytLibraryArtists = '/yt-library/artists';
  static const String ytPlaylistLM = '/youtubeMusic/playlist/LM';

  // Settings
  static const String settings = '/settings';
  static const String settingsCustomization = '/settings/customization';
  static const String settingsPlayback = '/settings/playback';
  static const String settingsLibrary = '/settings/library';
  static const String settingsIntegrations = '/settings/integrations';
  static const String settingsAbout = '/settings/about';
  static const String settingsExperimentals = '/settings/experimentals';
  static const String settingsCustomizationActionsLayout =
      '/settings/customization/actions-layout';
  static const String settingsCustomizationPlayerLayout =
      '/settings/customization/player-layout';
  static const String settingsCustomizationLyricsLayout =
      '/settings/customization/lyrics-layout';
  static const String settingsCustomizationSidebarLayout =
      '/settings/customization/sidebar-layout';
  static const String settingsIntegrationsDiscordPresence =
      '/settings/integrations/discord-presence';
  static const String settingsLibraryManageCache =
      '/settings/library/manage_cache';
  static const String settingsIntegrationsYoutubeLogin =
      '/settings/integrations/youtube-login';
  static const String settingsMonochromeChallenge =
      '/settings/integrations/monochrome-session';
  static const String settingsProviders = '/settings/providers';
}
