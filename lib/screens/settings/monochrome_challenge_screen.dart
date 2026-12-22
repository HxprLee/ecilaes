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

import '../../services/monochrome_session_resolver.dart';
import '../../services/monochrome_session_service.dart';
import '../../widgets/components/sliver_page_header.dart';

/// Runs the Conductor Turnstile challenge and stores the resulting session.
class MonochromeChallengeScreen extends StatefulWidget {
  const MonochromeChallengeScreen({super.key});

  @override
  State<MonochromeChallengeScreen> createState() =>
      _MonochromeChallengeScreenState();
}

class _MonochromeChallengeScreenState extends State<MonochromeChallengeScreen> {
  late final WebViewController _controller;
  Timer? _timer;
  String _status = 'Waiting for the challenge…';

  @override
  void initState() {
    super.initState();
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..loadRequest(Uri.parse(monochromeChallengeUrl));
    _timer = Timer.periodic(const Duration(milliseconds: 500), (_) => _poll());
  }

  Future<void> _poll() async {
    try {
      final value = await _controller.runJavaScriptReturningResult(
        MonochromeSessionResolver.tokenScript,
      );
      final token = turnstileTokenFromJs(value);
      if (token.isEmpty || !mounted) return;
      _timer?.cancel();
      setState(() => _status = 'Exchange in progress…');
      final session = await monochromeSessionService.exchange(token);
      if (!mounted) return;
      setState(() => _status = session == null
          ? 'Could not create a session. Please try again.'
          : 'Monochrome session ready.');
      if (session != null) Navigator.of(context).pop(true);
    } catch (_) {
      // The challenge page may still be loading; poll again.
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: CustomScrollView(
          slivers: [
            const SliverPageHeader(title: 'Monochrome Session', maxWidth: 600),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(_status),
              ),
            ),
            SliverFillRemaining(child: WebViewWidget(controller: _controller)),
          ],
        ),
      );
}
