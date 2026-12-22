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
import '../../router/routes.dart';
import '../../services/provider_priority_service.dart';
import '../../services/streaming/provider_registry.dart';
import '../../services/streaming/providers/monochrome/default_instances.dart';
import '../../services/streaming/providers/monochrome/tidal_manifest.dart';
import '../../signals/audio_signal.dart';
import '../../signals/settings_signal.dart';
import '../../theme/app_theme_tokens.dart';
import '../../utils/navigation.dart';
import '../../widgets/components/settings_section.dart';
import '../../widgets/components/sliver_page_header.dart';

FaIconData _iconForProvider(String iconName) {
  switch (iconName) {
    case 'youtube':
      return FontAwesomeIcons.youtube;
    case 'monochrome':
      return FontAwesomeIcons.compactDisc;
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

                    const SizedBox(height: 32),
                    const SettingsSectionLabel('Audio Priority — Streaming'),
                    Text(
                      'Higher providers are tried first. An unmatched or failed provider is skipped.',
                      style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(context).colorScheme.onSurface
                            .withValues(alpha: 0.6),
                      ),
                    ),
                    const SizedBox(height: 8),
                    _PriorityList(
                      intent: AudioIntent.stream,
                      signal: settingsSignal.providerPriorityStream,
                    ),

                    const SizedBox(height: 24),
                    const SettingsSectionLabel('Audio Priority — Downloads'),
                    _PriorityList(
                      intent: AudioIntent.download,
                      signal: settingsSignal.providerPriorityDownload,
                    ),

                    const SizedBox(height: 32),
                    const SettingsSectionLabel('Monochrome Servers'),
                    Text(
                      'Conductor-compatible Monochrome servers, tried in '
                      'order. A server with a traffic cooldown or a dead mark '
                      'is skipped until it recovers.',
                      style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(context).colorScheme.onSurface
                            .withValues(alpha: 0.6),
                      ),
                    ),
                    const SizedBox(height: 8),
                    const _InstanceList(),
                    const SizedBox(height: 12),
                    FilledButton.tonalIcon(
                      onPressed: () => navigatePush(
                        context,
                        AppRoutes.settingsMonochromeChallenge,
                      ),
                      icon: const Icon(Icons.verified_user_outlined),
                      label: const Text('Check Monochrome session'),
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

/// One reorderable priority list.
///
/// Uses the same `LongPressDraggable` + drop zones as the player-bar layout.
class _PriorityList extends StatelessWidget {
  final AudioIntent intent;
  final ListSignal<SongSource> signal;

  const _PriorityList({required this.intent, required this.signal});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: SignalBuilder(builder: (context) {
        final order = signal.value;
        return DragTarget<_SourceDrag>(
          onWillAcceptWithDetails: (d) => true,
          onAcceptWithDetails: (d) => _move(d.data, order.length),
          builder: (context, candidates, _) {
            return Container(
              decoration: BoxDecoration(
                color: context.tokens.sidebarBackground,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: candidates.isNotEmpty
                      ? context.colorScheme.secondary
                      : context.accentBorder(0.1),
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < order.length; i++) ...[
                    _dropZone(i),
                    _tile(context, order[i], i),
                  ],
                  if (order.isEmpty)
                    const Padding(
                      padding: EdgeInsets.all(16),
                      child: Text(
                        'No audio providers — drag one here',
                        style: TextStyle(fontSize: 12, color: Colors.grey),
                      ),
                    )
                  else
                    _dropZone(order.length),
                ],
              ),
            );
          },
        );
      }),
    );
  }

  Widget _dropZone(int index) => DragTarget<_SourceDrag>(
        onWillAcceptWithDetails: (_) => true,
        onAcceptWithDetails: (d) => _move(d.data, index),
        builder: (context, candidates, _) => AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          height: candidates.isNotEmpty ? 32 : 4,
          margin: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: candidates.isNotEmpty
                ? context.colorScheme.secondary.withValues(alpha: 0.2)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(4),
          ),
          child: candidates.isNotEmpty
              ? const Center(child: Icon(Icons.add, size: 16))
              : null,
        ),
      );

  Widget _tile(BuildContext context, SongSource source, int index) {
    final data = _SourceDrag(source, index);
    final tile = ListTile(
      leading: FaIcon(
        _iconForProvider(source == SongSource.monochrome
            ? 'monochrome'
            : providerRegistry.has(source)
                ? providerRegistry.datasource(source).iconName
                : 'music'),
        size: 20,
        color: context.colorScheme.secondary,
      ),
      title: Text(
        providerRegistry.displayName(source),
        style: const TextStyle(fontSize: 14),
      ),
      trailing: const Icon(Icons.drag_handle, size: 20),
    );
    return LongPressDraggable<_SourceDrag>(
      data: data,
      feedback: Material(
        elevation: 4,
        borderRadius: BorderRadius.circular(8),
        color: context.colorScheme.surface,
        child: SizedBox(width: 300, child: tile),
      ),
      childWhenDragging: Opacity(opacity: 0.3, child: tile),
      child: tile,
    );
  }

  void _move(_SourceDrag data, int target) {
    final order = List<SongSource>.from(signal.value);
    final from = order.indexOf(data.source);
    if (from == -1) return;
    order.removeAt(from);
    final insertAt = target > from ? target - 1 : target;
    order.insert(insertAt.clamp(0, order.length), data.source);
    settingsSignal.updateProviderPriority(intent, order);
  }
}

class _SourceDrag {
  final SongSource source;
  final int index;
  const _SourceDrag(this.source, this.index);
}

/// The user's Monochrome server list, with a small add field and remove buttons.
class _InstanceList extends StatefulWidget {
  const _InstanceList();

  @override
  State<_InstanceList> createState() => _InstanceListState();
}

class _InstanceListState extends State<_InstanceList> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _add() {
    final value = _controller.text.trim();
    if (!isUsableInstance(value)) return;
    final next = [...settingsSignal.hifiInstances.value];
    if (!next.contains(value)) next.add(value);
    settingsSignal.updateHifiInstances(next);
    _controller.clear();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: SignalBuilder(builder: (context) {
        final instances = settingsSignal.hifiInstances.value;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ...instances.map(
              (instance) => ListTile(
                dense: true,
                title: Text(instance, style: const TextStyle(fontSize: 13)),
                trailing: IconButton(
                  icon: const Icon(Icons.close, size: 18),
                    tooltip: 'Remove server',
                  onPressed: () => settingsSignal.updateHifiInstances(
                    instances.where((i) => i != instance).toList(),
                  ),
                ),
              ),
            ),
            if (instances.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  'No servers — Monochrome cannot serve audio',
                  style: TextStyle(fontSize: 12, color: Colors.grey),
                ),
              ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _controller,
                    decoration: const InputDecoration(
                      hintText: 'https://conductor.monochrome.st',
                      isDense: true,
                    ),
                    onSubmitted: (_) => _add(),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _add,
                  child: const Text('Add'),
                ),
              ],
            ),
            if (instances.isEmpty) ...[
              const SizedBox(height: 12),
              TextButton(
                onPressed: () => settingsSignal.updateHifiInstances(
                  List<String>.from(defaultHifiInstances),
                ),
                child: const Text('Restore defaults'),
              ),
            ],
          ],
        );
      }),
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
