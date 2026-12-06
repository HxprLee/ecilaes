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
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:signals/signals_flutter.dart';
import '../../models/song.dart';
import '../../services/streaming/provider_registry.dart';
import '../../signals/audio_signal.dart';
import '../../signals/settings_signal.dart';
import '../../theme/app_theme_tokens.dart';
import '../../widgets/components/settings_section.dart';
import '../../widgets/components/sliver_page_header.dart';

FaIconData _iconForProvider(String iconName) {
  switch (iconName) {
    case 'youtube':
      return FontAwesomeIcons.youtube;
    case 'soundcloud':
      return FontAwesomeIcons.soundcloud;
    default:
      return FontAwesomeIcons.music;
  }
}

class ProvidersSection extends StatelessWidget {
  const ProvidersSection({super.key});

  @override
  Widget build(BuildContext context) {
    final providers = providerRegistry.sources;

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: CustomScrollView(
        slivers: [
          const SliverPageHeader(
            title: 'Streaming Providers',
            maxWidth: 600,
          ),
          SliverToBoxAdapter(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 600),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox(height: 24),
                    Text(
                      'Choose which streaming services are available. You can enable multiple providers — the default is used when adding songs without a specific source.',
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.onSurface
                            .withValues(alpha: 0.7),
                        fontSize: 13,
                      ),
                    ),
                    const SizedBox(height: 24),
                    const SettingsSectionLabel('Enabled Providers'),
                    SettingsSection(
                      child: SignalBuilder(builder: (context) {
                        final enabled = settingsSignal.enabledStreamingProviders.value;
                        return Column(
                          children: [
                            for (var i = 0; i < providers.length; i++) ...[
                              if (i > 0) const SettingsDivider(indent: 16),
                              _ProviderTile(
                                source: providers[i],
                                isEnabled: enabled.contains(providers[i]),
                                isDefault: settingsSignal.defaultStreamingProvider.value ==
                                    providers[i],
                                onToggle: (value) {
                                  final next = Set<SongSource>.from(enabled);
                                  if (value) {
                                    next.add(providers[i]);
                                  } else {
                                    next.remove(providers[i]);
                                  }
                                  settingsSignal.updateEnabledStreamingProviders(next);
                                },
                                onSetDefault: () {
                                  settingsSignal.updateDefaultStreamingProvider(providers[i]);
                                },
                              ),
                            ],
                          ],
                        );
                      }),
                    ),
                    const SizedBox(height: 24),
                    SignalBuilder(builder: (context) =>
                        SizedBox(height: audioSignal.reservedHeight.value)),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ProviderTile extends StatelessWidget {
  final SongSource source;
  final bool isEnabled;
  final bool isDefault;
  final ValueChanged<bool> onToggle;
  final VoidCallback onSetDefault;

  const _ProviderTile({
    required this.source,
    required this.isEnabled,
    required this.isDefault,
    required this.onToggle,
    required this.onSetDefault,
  });

  @override
  Widget build(BuildContext context) {
    final ds = providerRegistry.datasource(source);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              FaIcon(
                _iconForProvider(ds.iconName),
                size: 22,
                color: Theme.of(context).colorScheme.secondary,
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      ds.displayName,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      isEnabled ? 'Enabled' : 'Disabled',
                      style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(context).colorScheme.onSurface
                            .withValues(alpha: 0.6),
                      ),
                    ),
                  ],
                ),
              ),
              Switch(
                value: isEnabled,
                onChanged: onToggle,
                activeThumbColor: context.colorScheme.secondary,
              ),
            ],
          ),
          if (isEnabled) ...[
            const SizedBox(height: 4),
            RadioGroup<bool>(
              groupValue: isDefault,
              onChanged: (_) => onSetDefault(),
              child: Row(
                children: [
                  Radio<bool>(
                    value: true,
                    activeColor: context.colorScheme.secondary,
                  ),
                  Text(
                    'Default for new songs',
                    style: TextStyle(
                      fontSize: 13,
                      color: Theme.of(context).colorScheme.onSurface
                          .withValues(alpha: 0.8),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
