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

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:webview_all/webview_all.dart';

/// Browser surface used by the WebView login flows.
abstract class WebViewPlatform {
  Widget view(WebViewController controller);
  WebViewController controller();
  Future<List<WebViewCookie>> cookies(Uri url);
}

class WebViewAllPlatform implements WebViewPlatform {
  @override
  Widget view(WebViewController controller) => WebViewWidget(controller: controller);

  @override
  WebViewController controller() => WebViewController()
    ..setJavaScriptMode(JavaScriptMode.unrestricted);

  @override
  Future<List<WebViewCookie>> cookies(Uri url) =>
      WebViewCookieManager().getCookies(domain: url);
}

WebViewPlatform webViewPlatform = WebViewAllPlatform();
