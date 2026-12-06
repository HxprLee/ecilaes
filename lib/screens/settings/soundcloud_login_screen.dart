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
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:go_router/go_router.dart';
import 'package:signals_flutter/signals_flutter.dart';

import '../../router/routes.dart';
import '../../services/streaming/sc_oauth_coordinator.dart';
import '../../services/streaming/soundcloud_service.dart';
import '../../signals/settings_signal.dart';
import '../../utils/navigation.dart';
import '../../widgets/components/app_dialog.dart';
import '../../widgets/components/app_toast.dart';
import '../../widgets/components/sliver_page_header.dart';

class SoundcloudLoginScreen extends StatefulWidget {
  const SoundcloudLoginScreen({super.key});

  @override
  State<SoundcloudLoginScreen> createState() => _SoundcloudLoginScreenState();
}

class _SoundcloudLoginScreenState extends State<SoundcloudLoginScreen> {
  final TextEditingController _tokenController = TextEditingController();
  bool _oauthInFlight = false;

  @override
  void initState() {
    super.initState();
    final existing = settingsSignal.scAccessToken.value;
    if (existing != null) {
      _tokenController.text = existing;
    }
  }

  @override
  void dispose() {
    _tokenController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final raw = _tokenController.text.trim();
    if (raw.isEmpty) {
      _showError('Access token cannot be empty.');
      return;
    }
    // Strip leading "Bearer " if user pasted it from DevTools.
    final token = raw.startsWith('OAuth ')
        ? raw.substring(6).trim()
        : raw.startsWith('Bearer ')
            ? raw.substring(7).trim()
            : raw;

    await settingsSignal.updateScCredentials(
      enabled: true,
      accessToken: token,
    );

    // Hot-apply the token so the user doesn't need to restart the app.
    soundcloudDatasource.setAccessToken(token);

    if (!mounted) return;
    ToastService.show(
      'SoundCloud connected',
      variant: AppToastVariant.success,
    );
    if (context.mounted && context.canPop()) {
      context.pop();
    } else if (context.mounted) {
      navigateTab(context, AppRoutes.settingsIntegrations);
    }
  }

  Future<void> _pasteFromClipboard() async {
    final clipboardData = await Clipboard.getData(Clipboard.kTextPlain);
    final text = clipboardData?.text ?? '';
    if (text.isEmpty) {
      _showError('Clipboard is empty.');
      return;
    }
    setState(() => _tokenController.text = text.trim());
  }

  Future<void> _signInWithBrowser() async {
    if (_oauthInFlight) return;
    setState(() => _oauthInFlight = true);
    // After the browser opens, show a one-shot hint so the user knows the
    // SC consent page has loaded — SC's UI often hides the Authorize button
    // below the fold.
    Future.delayed(const Duration(seconds: 2), () {
      if (!mounted || !_oauthInFlight) return;
      ToastService.show(
        'Scroll down on the SoundCloud page and tap "Authorize".',
        variant: AppToastVariant.info,
      );
    });
    try {
      final result = await scOAuthCoordinator.signIn();
      if (!mounted) return;
      if (!result.success || result.accessToken == null) {
        _showError(result.error ?? 'Browser sign-in failed.');
        return;
      }
      await settingsSignal.updateScCredentials(
        enabled: true,
        accessToken: result.accessToken!,
      );
      soundcloudDatasource.setAccessToken(result.accessToken!);
      if (!mounted) return;
      ToastService.show(
        'SoundCloud connected',
        variant: AppToastVariant.success,
      );
      if (context.mounted && context.canPop()) {
        context.pop();
      } else if (context.mounted) {
        navigateTab(context, AppRoutes.settingsIntegrations);
      }
    } finally {
      if (mounted) setState(() => _oauthInFlight = false);
    }
  }

  Future<void> _disconnect() async {
    await settingsSignal.updateScCredentials(
      enabled: false,
      accessToken: '',
    );
    soundcloudDatasource.setAccessToken(null);

    if (!mounted) return;
    ToastService.show(
      'SoundCloud disconnected',
      variant: AppToastVariant.success,
    );
    if (context.mounted && context.canPop()) {
      context.pop();
    }
  }

  void _showError(String msg) {
    if (!mounted) return;
    ToastService.show(msg, variant: AppToastVariant.error);
  }

  void _showInstructions() {
    showDialog(
      context: context,
      useRootNavigator: true,
      barrierColor: Colors.black.withValues(alpha: 0.5),
      builder: (dialogContext) => AppDialog(
        titleIcon: FaIcon(
          FontAwesomeIcons.soundcloud,
          color: Theme.of(dialogContext).colorScheme.secondary,
        ),
        title: 'How to get your SoundCloud access token',
        maxWidth: 480,
        content: const SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('1. Open soundcloud.com in your browser and sign in.'),
              SizedBox(height: 8),
              Text('2. Open Developer Tools (F12) -> Application tab -> Cookies.'),
              SizedBox(height: 8),
              Text('3. Select "https://soundcloud.com" and copy the value of '
                  'the cookie named "oauth_token".'),
              SizedBox(height: 12),
              Text(
                'Alternative: Network tab -> click any api.soundcloud.com '
                'request -> copy the value after "OAuth " in the '
                '"Authorization" request header.',
                style: TextStyle(fontSize: 12),
              ),
              SizedBox(height: 16),
              Text(
                'Paste either value below. A non-expiring token can last for '
                'years; if it expires you can paste a new one here.',
                style: TextStyle(fontSize: 12),
              ),
            ],
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(dialogContext)
                  .colorScheme
                  .secondary
                  .withValues(alpha: 0.8),
              foregroundColor: Theme.of(dialogContext).colorScheme.surface,
              shape: const StadiumBorder(),
            ),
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
            title: 'SoundCloud Account',
            maxWidth: 600,
            actions: [
              IconButton(
                icon: const Icon(Icons.help_outline),
                tooltip: 'How to get token',
                onPressed: _showInstructions,
              ),
              IconButton(
                icon: const Icon(Icons.content_paste),
                tooltip: 'Paste from clipboard',
                onPressed: _pasteFromClipboard,
              ),
              IconButton(
                icon: const Icon(Icons.check),
                tooltip: 'Save',
                onPressed: _save,
              ),
            ],
          ),
          SliverToBoxAdapter(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 600),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      FaIcon(
                        FontAwesomeIcons.soundcloud,
                        size: 56,
                        color: Theme.of(context).colorScheme.secondary,
                      ),
                      const SizedBox(height: 16),
                      Text(
                        'Manual sign-in',
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'Sign in to SoundCloud in your browser — Ecilaes '
                        'opens the SC consent page, captures the redirect, '
                        'and stores a long-lived access token.',
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                      const SizedBox(height: 16),
                      FilledButton.icon(
                        onPressed: _oauthInFlight ? null : _signInWithBrowser,
                        style: FilledButton.styleFrom(
                          backgroundColor: Theme.of(context)
                              .colorScheme
                              .secondary
                              .withValues(alpha: 0.8),
                          foregroundColor:
                              Theme.of(context).colorScheme.surface,
                          shape: const StadiumBorder(),
                        ),
                        icon: _oauthInFlight
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.open_in_browser),
                        label: Text(_oauthInFlight
                            ? 'Waiting for browser…'
                            : 'Sign in with browser'),
                      ),
                      const SizedBox(height: 24),
                      Center(
                        child: Text(
                          '— or paste a token manually —',
                          style: TextStyle(
                            fontSize: 12,
                            color: Theme.of(context)
                                .colorScheme
                                .onSurface
                                .withValues(alpha: 0.5),
                          ),
                        ),
                      ),
                      const SizedBox(height: 24),
                      const Text(
                        'Access token:',
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: _tokenController,
                        minLines: 1,
                        maxLines: 3,
                        decoration: const InputDecoration(
                          border: OutlineInputBorder(),
                          isDense: true,
                          hintText: '2-294xxx-xxxxx...',
                        ),
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 12,
                        ),
                      ),
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: _pasteFromClipboard,
                              style: OutlinedButton.styleFrom(
                                side: BorderSide(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .secondary
                                      .withValues(alpha: 0.2),
                                ),
                                foregroundColor:
                                    Theme.of(context).colorScheme.secondary,
                                shape: const StadiumBorder(),
                              ),
                              icon: const Icon(Icons.content_paste),
                              label: const Text('Paste'),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: FilledButton.icon(
                              onPressed: _save,
                              style: FilledButton.styleFrom(
                                backgroundColor: Theme.of(context)
                                    .colorScheme
                                    .secondary
                                    .withValues(alpha: 0.8),
                                foregroundColor:
                                    Theme.of(context).colorScheme.surface,
                                shape: const StadiumBorder(),
                              ),
                              icon: const Icon(Icons.check),
                              label: const Text('Save'),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      SignalBuilder(builder: (context) {
                        final isConnected =
                            settingsSignal.scAccessToken.value != null &&
                                settingsSignal.scAccessToken.value!.isNotEmpty;
                        if (!isConnected) {
                          return const SizedBox.shrink();
                        }
                        return TextButton.icon(
                          onPressed: _disconnect,
                          style: TextButton.styleFrom(
                            foregroundColor:
                                Theme.of(context).colorScheme.error,
                          ),
                          icon: const Icon(Icons.link_off, size: 16),
                          label: const Text('Disconnect'),
                        );
                      }),
                      const SizedBox(height: 16),
                      Center(
                        child: TextButton.icon(
                          onPressed: _showInstructions,
                          style: TextButton.styleFrom(
                            foregroundColor:
                                Theme.of(context).colorScheme.secondary,
                          ),
                          icon: const Icon(Icons.help_outline, size: 16),
                          label: const Text('How do I get the token?'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
