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

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Publishes a downloaded file into the shared Android Music library.
///
/// On Android the app cannot write into the public Music folder directly, so a
/// finished download goes through MediaStore instead. Everywhere else this is a
/// no-op: the desktop has no MediaStore, and there the file is just a normal
/// file in the download folder.
///
/// The platform is read from [defaultTargetPlatform] rather than
/// `Platform.isAndroid`, so the Android branch can be exercised in a host test
/// (and because a `dart.library.io` conditional import cannot tell Android from
/// desktop at all).
class MediaStoreService {
  static const MethodChannel _channel =
      MethodChannel('org.hxprlee.ecilaes/mediastore');

  /// The relative path the app owns inside the shared Music library.
  static const String defaultRelativePath = 'Music/ecilaes/';

  /// Copies [sourcePath] into MediaStore and returns its content URI.
  ///
  /// Returns null off Android, and when the native side is unavailable (a
  /// build without the plugin) so the caller can fall back to the plain file.
  /// Throws [PlatformException] when the insert itself failed.
  Future<String?> insertAudio({
    required String sourcePath,
    required String displayName,
    required String mimeType,
    String relativePath = defaultRelativePath,
  }) async {
    if (defaultTargetPlatform != TargetPlatform.android) return null;
    try {
      return await _channel.invokeMethod<String>('insertAudio', {
        'sourcePath': sourcePath,
        'displayName': displayName,
        'mimeType': mimeType,
        'relativePath': relativePath,
      });
    } on MissingPluginException {
      debugPrint('MediaStore: the native plugin is not registered');
      return null;
    }
  }
}

final mediaStoreService = MediaStoreService();
