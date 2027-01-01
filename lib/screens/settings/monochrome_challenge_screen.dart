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
import '../../services/monochrome_stream_service_session.dart';
import '../../services/streaming/providers/monochrome/hifi_client.dart';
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
  bool _isLoading = true;
  bool _exchanging = false;
  String _status = 'Loading challenge…';
  String _savedSessionStatus = '';

  @override
  void initState() {
    super.initState();
    _loadCurrentSessionStatus();
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(NavigationDelegate(
        onPageStarted: (_) {
          if (mounted) {
            setState(() {
              _isLoading = true;
              _status = 'Loading challenge…';
            });
          }
        },
        onPageFinished: (_) {
          if (mounted) {
            setState(() {
              _isLoading = false;
              if (!_exchanging) {
                _status =
                    'Checking session… Cloudflare Turnstile runs automatically '
                    'and only appears if interaction is needed.';
              }
            });
          }
        },
        onWebResourceError: (error) {
          if (mounted) {
            setState(() {
              _isLoading = false;
              _status =
                  'Could not load challenge (${error.description}). '
                  'Tap reload to try again.';
            });
          }
        },
        onHttpError: (error) {
          final code = error.response?.statusCode;
          if (code != null && code >= 400 && mounted) {
            setState(() {
              _isLoading = false;
              _status = 'Challenge returned HTTP $code. Tap reload to try again.';
            });
          }
        },
      ))
      ..loadRequest(Uri.parse(monochromeChallengeUrl));
    _startPolling();
  }

  Future<void> _loadCurrentSessionStatus() async {
    try {
      final store = await monochromeHifiStateStore();
      final saved = readHifiSession(store);
      if (!mounted) return;
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      if (saved == null || saved.value.isEmpty) {
        setState(() => _savedSessionStatus = 'No active session saved.');
      } else if (!saved.isValidAt(now)) {
        setState(() => _savedSessionStatus = 'Saved session has expired.');
      } else {
        final exp = DateTime.fromMillisecondsSinceEpoch(saved.expiresAt * 1000)
            .toLocal();
        final hh = exp.hour.toString().padLeft(2, '0');
        final mm = exp.minute.toString().padLeft(2, '0');
        setState(
          () => _savedSessionStatus = 'Current session valid until $hh:$mm.',
        );
      }
    } catch (_) {
      // Non-fatal: the challenge itself still runs.
    }
  }

  void _startPolling() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(milliseconds: 500), (_) => _poll());
  }

  void _reload() {
    setState(() {
      _exchanging = false;
      _isLoading = true;
      _status = 'Reloading challenge…';
    });
    _startPolling();
    _controller.reload();
  }

  Future<void> _poll() async {
    if (_exchanging) return;
    try {
      final value = await _controller.runJavaScriptReturningResult(
        MonochromeSessionResolver.tokenScript,
      );
      final token = turnstileTokenFromJs(value);
      if (token.isEmpty || !mounted) return;
      _timer?.cancel();
      setState(() {
        _exchanging = true;
        _status = 'Exchange in progress…';
      });
      final session = await monochromeSessionService.exchange(token);
      if (!mounted) return;
      if (session != null) {
        final store = await monochromeHifiStateStore();
        await saveHifiSession(store, session);
        if (!mounted) return;
        setState(() => _status = 'Monochrome session ready.');
        Navigator.of(context).pop(true);
      } else {
        setState(() {
          _exchanging = false;
          _status = 'Could not create a session. Tap reload to try again.';
        });
      }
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
            SliverPageHeader(
              title: 'Monochrome Session',
              maxWidth: 600,
              actions: [
                IconButton(
                  icon: const Icon(Icons.refresh),
                  tooltip: 'Reload challenge',
                  onPressed: _reload,
                ),
              ],
              bottom: (_isLoading || _exchanging)
                  ? PreferredSize(
                      preferredSize: const Size.fromHeight(4),
                      child: LinearProgressIndicator(
                        backgroundColor:
                            Theme.of(context).colorScheme.surfaceContainerHighest,
                        color: Theme.of(context).colorScheme.secondary,
                      ),
                    )
                  : null,
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(_status),
                    if (_savedSessionStatus.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        _savedSessionStatus,
                        style: TextStyle(
                          fontSize: 12,
                          color: Theme.of(context)
                              .colorScheme
                              .onSurface
                              .withValues(alpha: 0.65),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            SliverFillRemaining(child: WebViewWidget(controller: _controller)),
          ],
        ),
      );
}
