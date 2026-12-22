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

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:signals_flutter/signals_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_all/webview_all.dart';

import '../../router/routes.dart';
import '../../services/yt_login_coordinator.dart';
import '../../signals/audio_signal.dart';
import '../../signals/overlay_signal.dart';
import '../../utils/navigation.dart';
import '../../widgets/components/app_dialog.dart';
import '../../widgets/components/app_toast.dart';
import '../../widgets/components/sliver_page_header.dart';

class YtLoginWebViewScreen extends StatefulWidget {
  const YtLoginWebViewScreen({super.key});

  @override
  State<YtLoginWebViewScreen> createState() => _YtLoginWebViewScreenState();
}

class _YtLoginWebViewScreenState extends State<YtLoginWebViewScreen> {
  final _manualCookieController = TextEditingController();
  late final WebViewController _controller;

  bool _isLoading = true;
  String _statusMessage = '';

  @override
  void initState() {
    super.initState();
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(NavigationDelegate(
        onPageStarted: (_) {
          if (mounted) setState(() => _isLoading = true);
        },
        onPageFinished: (_) async {
          if (!mounted) return;
          setState(() => _isLoading = false);
          // Only report what the jar holds. Acting on it here would pop the
          // screen on any page that happens to carry a cookie, halfway
          // through the sign-in (a password page, a consent page). The
          // session is verified when the user taps the check button.
          final cookie = await ytLoginCoordinator.readCookies();
          if (cookie != null && mounted) {
            setState(() {
              _statusMessage =
                  'Sign-in cookies detected. Tap the check button to verify.';
            });
          }
        },
        onWebResourceError: (error) {
          if (!mounted) return;
          setState(() {
            _isLoading = false;
            _statusMessage =
                'Page failed to load (${error.description}). Try again or paste a cookie manually.';
          });
        },
      ))
      ..loadRequest(YtLoginCoordinator.signInUri);
  }

  @override
  void dispose() {
    _manualCookieController.dispose();
    super.dispose();
  }

  Future<void> _handleResult(YtLoginResult result) async {
    if (!mounted) return;
    if (result.success) {
      final username = result.username;
      ToastService.show(
        username != null && username.isNotEmpty
            ? 'YouTube Music connected as $username'
            : 'YouTube Music Account connected successfully!',
        variant: AppToastVariant.success,
      );
      if (context.mounted && context.canPop()) {
        context.pop();
      } else if (context.mounted) {
        navigateTab(context, AppRoutes.settingsIntegrations);
      }
      return;
    }
    setState(() {
      _isLoading = false;
      _statusMessage = result.error ?? 'Sign-in failed. Please try again.';
    });
  }

  Future<void> _verifyNow() async {
    setState(() => _isLoading = true);
    final result = await ytLoginCoordinator.verifyAndFinalize();
    if (!mounted) return;
    setState(() => _isLoading = false);
    await _handleResult(result);
  }

  Future<void> _pasteFromClipboard() async {
    final clipboardData = await Clipboard.getData(Clipboard.kTextPlain);
    final text = clipboardData?.text ?? '';
    if (text.isEmpty) {
      _showInstructions();
      return;
    }
    final result = await ytLoginCoordinator.acceptManualCookie(text);
    if (!mounted) return;
    if (result.success) {
      await _handleResult(result);
    } else {
      ToastService.show(
        result.error ?? 'Clipboard does not contain a YouTube cookie.',
        variant: AppToastVariant.error,
      );
    }
  }

  Future<void> _submitManualEntry() async {
    final result =
        await ytLoginCoordinator.acceptManualCookie(_manualCookieController.text);
    if (!mounted) return;
    if (result.success) {
      await _handleResult(result);
    } else {
      ToastService.show(
        result.error ?? 'Cookie string invalid.',
        variant: AppToastVariant.error,
      );
    }
  }

  Future<void> _openYtmInBrowser() async {
    final uri = YtLoginCoordinator.signInUri;
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!ok && mounted) {
      ToastService.show(
        'Could not open the system browser.',
        variant: AppToastVariant.error,
      );
    }
  }

  void _showInstructions() {
    overlaySignal.push(ActiveOverlay.ytLoginInstructions);
    showDialog(
      context: context,
      useRootNavigator: true,
      barrierColor: Colors.black.withValues(alpha: 0.5),
      builder: (dialogContext) => AppDialog(
        titleIcon: Icon(Icons.help_outline,
            color: Theme.of(dialogContext).colorScheme.secondary),
        title: 'How to get your YouTube Music cookie',
        maxWidth: 480,
        content: const Text(
          'Sign in in the embedded browser, then tap the check button. '
          'Alternatively open music.youtube.com in your browser, copy the '
          'cookie request header, and paste it below.',
        ),
        actions: [
          FilledButton(
            onPressed: () {
              overlaySignal.pop(ActiveOverlay.ytLoginInstructions);
              Navigator.of(dialogContext).pop();
            },
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: CustomScrollView(
        slivers: [
          SliverPageHeader(
            title: 'YouTube Music Login',
            maxWidth: 600,
            actions: [
              IconButton(
                icon: const Icon(Icons.help_outline),
                tooltip: 'How to get cookie',
                onPressed: _showInstructions,
              ),
              IconButton(
                icon: const Icon(Icons.content_paste),
                tooltip: 'Paste cookie string',
                onPressed: _pasteFromClipboard,
              ),
              IconButton(
                icon: const Icon(Icons.refresh),
                tooltip: 'Reload',
                onPressed: () => _controller.reload(),
              ),
              IconButton(
                icon: const Icon(Icons.check),
                tooltip: 'I have signed in',
                onPressed: _verifyNow,
              ),
            ],
            bottom: _StatusBanner(
              isLoading: _isLoading,
              statusMessage: _statusMessage,
            ),
          ),
          SliverFillRemaining(
            child: WebViewWidget(controller: _controller),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: _manualCookieController,
                    minLines: 2,
                    maxLines: 4,
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                      isDense: true,
                      hintText:
                          'SAPISID=…; __Secure-1PAPISID=…; __Secure-3PAPISID=…',
                    ),
                    style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _openYtmInBrowser,
                          icon: const Icon(Icons.open_in_browser),
                          label: const Text('Open in browser'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: _submitManualEntry,
                          icon: const Icon(Icons.check),
                          label: const Text('Save cookie'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: SignalBuilder(
              builder: (context) => SizedBox(height: audioSignal.reservedHeight.value),
            ),
          ),
        ],
      ),
    );
  }
}

class _StatusBanner extends StatelessWidget implements PreferredSizeWidget {
  const _StatusBanner({required this.isLoading, required this.statusMessage});

  final bool isLoading;
  final String statusMessage;

  @override
  Size get preferredSize {
    if (isLoading) return const Size.fromHeight(4);
    if (statusMessage.isNotEmpty) return const Size.fromHeight(40);
    return Size.zero;
  }

  @override
  Widget build(BuildContext context) {
    if (isLoading) {
      return LinearProgressIndicator(
        backgroundColor: Theme.of(context).colorScheme.surfaceContainerHighest,
        color: Theme.of(context).colorScheme.secondary,
      );
    }
    if (statusMessage.isNotEmpty) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        color: Theme.of(context).colorScheme.errorContainer.withValues(alpha: 0.4),
        child: Text(
          statusMessage,
          style: TextStyle(
            fontSize: 12,
            color: Theme.of(context).colorScheme.onErrorContainer,
          ),
        ),
      );
    }
    return const SizedBox.shrink();
  }
}
