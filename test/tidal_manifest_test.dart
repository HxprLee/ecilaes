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

//! The manifest parser: base64 -> MPD | urls[] | direct URL, and the URL
//! validation that keeps a hostile instance from aiming the fetcher inward.

import 'dart:convert';

import 'package:ecilaes/services/streaming/providers/monochrome/tidal_manifest.dart';
import 'package:flutter_test/flutter_test.dart';

final _instance = Uri.parse('https://hifi.example.test');

String _b64(String text) => base64.encode(utf8.encode(text));

/// A minimal but realistic MPD: two representations, one FLAC and one AAC,
/// with a SegmentTemplate and a repeat in the timeline.
const _mpd = '''
<?xml version="1.0" encoding="UTF-8"?>
<MPD xmlns="urn:mpeg:dash:schema:mpd:2011"
     mediaPresentationDuration="PT0H0M10.000S" type="static">
  <Period>
    <AdaptationSet mimeType="audio/mp4" segmentAlignment="true">
      <Representation id="aac-low" bandwidth="128000" codecs="mp4a.40.2">
        <BaseURL>https://sp-pr-fa.example.test/aac/</BaseURL>
        <SegmentTemplate initialization="init-\$RepresentationID\$.mp4"
                         media="seg-\$Number%05d\$-\$Bandwidth\$.m4s"
                         startNumber="1" duration="5" />
      </Representation>
      <Representation id="flac-hi" bandwidth="921600" codecs="flac">
        <BaseURL>https://sp-pr-fa.example.test/flac/</BaseURL>
        <SegmentTemplate initialization="init-\$RepresentationID\$.mp4"
                         media="seg-\$Number%05d\$-\$Bandwidth\$.m4s"
                         startNumber="1">
          <SegmentTimeline>
            <S t="0" d="4" r="2" />
          </SegmentTimeline>
        </SegmentTemplate>
      </Representation>
    </AdaptationSet>
  </Period>
</MPD>
''';

void main() {
  group('direct forms', () {
    test('OriginalTrackUrl wins over the manifest', () {
      final m = parseTidalManifest(
        base64Manifest: _b64('<MPD></MPD>'),
        mimeType: 'application/dash+xml',
        instanceBase: _instance,
        originalTrackUrl: 'https://cdn.example.test/track.flac',
      );
      expect(m, isA<TidalDirect>());
      expect((m as TidalDirect).url.host, 'cdn.example.test');
      expect(m.proxyPrefix, 'https://hifi.example.test');
    });

    test('a JSON urls[] array prefers flac, then lossless, then hi-res', () {
      final m = parseTidalManifest(
        base64Manifest: _b64(jsonEncode({
          'urls': [
            'https://cdn.example.test/track-low.m4a',
            'https://cdn.example.test/track-losless.flac',
            'https://cdn.example.test/track.m4a',
          ],
        })),
        mimeType: 'application/vnd.tidal.bts',
        instanceBase: _instance,
      );
      expect(m, isA<TidalDirect>());
      expect((m as TidalDirect).url.toString(),
          'https://cdn.example.test/track-losless.flac');
    });

    test('a bare URL string is direct', () {
      final m = parseTidalManifest(
        base64Manifest: _b64('https://cdn.example.test/whole.flac'),
        mimeType: 'application/octet-stream',
        instanceBase: _instance,
      );
      expect((m as TidalDirect).url.path, '/whole.flac');
    });

    test('a bts payload without urls[] is an error, not a URL', () {
      expect(
        () => parseTidalManifest(
          base64Manifest: _b64('not a url at all'),
          mimeType: 'application/vnd.tidal.bts',
          instanceBase: _instance,
        ),
        throwsA(isA<TidalManifestError>()),
      );
    });

    test('garbage base64 is a typed error', () {
      expect(
        () => parseTidalManifest(
          base64Manifest: '%%%not-base64%%%',
          mimeType: 'application/dash+xml',
          instanceBase: _instance,
        ),
        throwsA(isA<TidalManifestError>()),
      );
    });
  });

  group('DASH', () {
    TidalDash parse(String mpd) => parseTidalManifest(
          base64Manifest: _b64(mpd),
          mimeType: 'application/dash+xml',
          instanceBase: _instance,
        ) as TidalDash;

    test('picks the highest-bandwidth decodable representation', () {
      final m = parse(_mpd);
      expect(m.codecs, 'flac');
      expect(m.urls.first.path, contains('/flac/init-flac-hi.mp4'));
    });

    test('expands the init segment then the timeline media entries', () {
      final m = parse(_mpd);
      // init + (1 + r) = 3 timeline entries.
      expect(m.urls.length, 4);
      expect(m.urls[1].path, contains('seg-00001-921600.m4s'));
      expect(m.urls[2].path, contains('seg-00002-921600.m4s'));
      expect(m.urls[3].path, contains('seg-00003-921600.m4s'));
    });

    test('a duration-based template expands to the whole track', () {
      const mpd = '''
<MPD mediaPresentationDuration="PT0H0M10.000S">
  <Period>
    <AdaptationSet mimeType="audio/mp4">
      <Representation id="r" bandwidth="1000" codecs="mp4a.40.2">
        <BaseURL>https://cdn.example.test/a/</BaseURL>
        <SegmentTemplate initialization="i.mp4" media="s-\$Number\$.m4s"
                         startNumber="1" duration="5" />
      </Representation>
    </AdaptationSet>
  </Period>
</MPD>''';
      final m = parse(mpd);
      // init + ceil(10s / 5s) = 3.
      expect(m.urls.length, 3);
      expect(m.urls.last.path, contains('s-2.m4s'));
    });

    test('ContentProtection is reported as DRM', () {
      const mpd = '''
<MPD><Period><AdaptationSet mimeType="audio/mp4">
  <ContentProtection schemeIdUri="urn:mpeg:dash:mp4protection:2011" value="cenc" />
  <Representation id="r" codecs="mp4a.40.2" bandwidth="1">
    <BaseURL>https://cdn.example.test/a/</BaseURL>
    <SegmentTemplate media="s-\$Number\$.m4s" duration="5" />
  </Representation>
</AdaptationSet></Period></MPD>''';
      final m = parseTidalManifest(
        base64Manifest: _b64(mpd),
        mimeType: 'application/dash+xml',
        instanceBase: _instance,
      );
      expect(m, isA<TidalDrm>());
      expect((m as TidalDrm).reason, contains('DRM'));
    });

    test('a manifest with no decodable audio is an error', () {
      const mpd = '''
<MPD><Period><AdaptationSet mimeType="video/mp4">
  <Representation id="v" codecs="avc1.4d401f" bandwidth="1">
    <SegmentTemplate media="v-\$Number\$.m4s" duration="5" />
  </Representation>
</AdaptationSet></Period></MPD>''';
      expect(() => parse(mpd), throwsA(isA<TidalManifestError>()));
    });
  });

  group('URL validation', () {
    test('a hostile loopback manifest is refused', () {
      expect(
        () => parseTidalManifest(
          base64Manifest: _b64(jsonEncode({
            'urls': ['http://127.0.0.1:22/steal'],
          })),
          mimeType: 'application/vnd.tidal.bts',
          instanceBase: _instance,
        ),
        throwsA(isA<TidalManifestError>()),
      );
    });

    test('a private address is refused even over https', () {
      expect(
        () => parseTidalManifest(
          base64Manifest: _b64('https://192.168.1.1/admin'),
          mimeType: 'application/octet-stream',
          instanceBase: _instance,
        ),
        throwsA(isA<TidalManifestError>()),
      );
    });

    test('a file: URL is refused', () {
      expect(
        () => parseTidalManifest(
          base64Manifest: _b64('file:///etc/passwd'),
          mimeType: 'application/octet-stream',
          instanceBase: _instance,
        ),
        throwsA(isA<TidalManifestError>()),
      );
    });

    test('http is allowed only for the instance host', () {
      final ok = parseTidalManifest(
        base64Manifest: _b64('http://hifi.example.test/audio.flac'),
        mimeType: 'application/octet-stream',
        instanceBase: Uri.parse('http://hifi.example.test'),
      );
      expect(ok, isA<TidalDirect>());

      expect(
        () => parseTidalManifest(
          base64Manifest: _b64('http://other.example.test/audio.flac'),
          mimeType: 'application/octet-stream',
          instanceBase: _instance,
        ),
        throwsA(isA<TidalManifestError>()),
      );
    });

    test('the unsafe-host check covers the standard private ranges', () {
      for (final host in [
        'localhost',
        '127.0.0.1',
        '10.0.0.1',
        '172.16.0.1',
        '192.168.0.1',
        '169.254.1.1',
        '::1',
        'fd00::1',
        'fe80::1',
      ]) {
        expect(isPrivateHost(host), isTrue, reason: host);
      }
      for (final host in ['hifi.example.test', '1.1.1.1', '8.8.8.8']) {
        expect(isPrivateHost(host), isFalse, reason: host);
      }
    });

    test('isUsableInstance gates the settings field', () {
      expect(isUsableInstance('https://hifi.example.test'), isTrue);
      expect(isUsableInstance('https://127.0.0.1'), isFalse);
      expect(isUsableInstance('ftp://hifi.example.test'), isFalse);
      expect(isUsableInstance('not a url'), isFalse);
    });
  });
}
