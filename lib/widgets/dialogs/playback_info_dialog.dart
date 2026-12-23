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
import 'package:signals/signals_flutter.dart';
import '../../models/song_extensions.dart';
import '../../services/fouca/fouca_engine.dart';
import '../../services/streaming/provider_registry.dart';
import '../../signals/audio_signal.dart';
import '../../signals/overlay_signal.dart';
import '../../theme/app_theme_tokens.dart';
import '../components/flyout_sheet.dart';

/// Shows the live engine configuration for the playing track.
void showPlaybackInfoSheet(BuildContext context) {
  overlaySignal.push(ActiveOverlay.playbackInfo);

  showModalBottomSheet(
    context: context,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.3),
    isScrollControlled: true,
    useRootNavigator: true,
    sheetAnimationStyle: AnimationStyle(
      curve: const Cubic(0.68, 0.01, 0.55, 0.99),
      duration: const Duration(milliseconds: 500),
    ),
    builder: (context) => const PlaybackInfoSheetBody(),
  ).whenComplete(() => overlaySignal.pop(ActiveOverlay.playbackInfo));
}

/// The sheet's body.
///
/// The stats are a snapshot read once when the sheet opens: they only change
/// on a track load, an output rebuild or a DSP push, none of which happen
/// while a sheet is open for long.
class PlaybackInfoSheetBody extends StatefulWidget {
  /// Overrides the engine stats, for tests.
  final FoucaEngineStats? statsOverride;

  const PlaybackInfoSheetBody({super.key, this.statsOverride});

  @override
  State<PlaybackInfoSheetBody> createState() => _PlaybackInfoSheetBodyState();
}

class _PlaybackInfoSheetBodyState extends State<PlaybackInfoSheetBody> {
  late final Future<FoucaEngineStats> _stats = _loadStats();

  Future<FoucaEngineStats> _loadStats() async {
    if (widget.statsOverride != null) return widget.statsOverride!;

    final engine = audioSignal.audioHandler.engine;
    if (engine == null) return const FoucaEngineStats();
    try {
      return await engine.stats();
    } catch (e) {
      // A stats read is a snapshot for display only; a decode failure must
      // not take the sheet down. The Track card still comes from the
      // audio signal, and the Engine card reports the real transport state.
      debugPrint('Playback info: could not read engine stats: $e');
      return const FoucaEngineStats();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return FlyoutSheet(
      mainAxisSize: MainAxisSize.max,
      safeAreaTop: true,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 8, 16, 12),
            child: Row(
              children: [
                Text(
                  'Playback info',
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.bold,
                    color: colorScheme.secondary,
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: FutureBuilder<FoucaEngineStats>(
              future: _stats,
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator());
                }
                final stats = snapshot.data ?? const FoucaEngineStats();
                return _PlaybackInfoContent(stats: stats);
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _PlaybackInfoContent extends StatelessWidget {
  final FoucaEngineStats stats;

  const _PlaybackInfoContent({required this.stats});

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SignalBuilder(
            builder: (context) => _InfoCard(
              title: 'Track',
              rows: _trackRows(),
            ),
          ),
          if (!stats.hasTrack)
            SignalBuilder(
              builder: (context) => _InfoCard(
                title: 'Engine',
                rows: [_InfoEntry('Status', _engineStatusLabel())],
              ),
            )
          else ...[
            _InfoCard(title: 'Decoder', rows: _decoderRows()),
            _InfoCard(title: 'Resampler', rows: _resamplerRows()),
            _InfoCard(title: 'DSP', rows: _dspRows()),
            _InfoCard(title: 'Output', rows: _outputRows()),
          ],
        ],
      ),
    );
  }

  List<_InfoEntry> _trackRows() {
    final song = audioSignal.currentSong.value;
    if (song == null) {
      return const [_InfoEntry('Track', 'Nothing is playing')];
    }

    final duration = audioSignal.duration.value;
    final position = audioSignal.position.value;

    final serving = audioSignal.servingAudioAsset.value;
    final provenance = serving == null
        ? song.isYt
            ? 'YouTube'
            : 'Local file'
        : '${providerRegistry.displayName(serving.source)} · ${serving.path}';

    return [
      _InfoEntry('Title', song.title),
      _InfoEntry('Artist', song.artist),
      if (song.album != null) _InfoEntry('Album', song.album!),
      _InfoEntry('Source', provenance),
      if (audioSignal.servingQualityLabel.value != null)
        _InfoEntry('Quality', audioSignal.servingQualityLabel.value!),
      if (song.isStreaming && song.streamingId != null)
        _InfoEntry('Media ID', song.streamingId!),
      if (duration > Duration.zero)
        _InfoEntry(
          'Playhead',
          '${_formatDuration(position)} / ${_formatDuration(duration)}',
        ),
      if (!song.isStreaming && song.size != null)
        _InfoEntry('File size', _formatBytes(song.size!)),
    ];
  }

  List<_InfoEntry> _decoderRows() {
    final bitrate = stats.bitrateFor(audioSignal.duration.value);
    return [
      _InfoEntry('Decoder', 'Symphonia'),
      _InfoEntry('Codec', stats.codec ?? 'Unknown'),
      if (stats.container != null) _InfoEntry('Container', stats.container!),
      _InfoEntry('Decoded rate', '${stats.sourceSampleRate} Hz'),
      _InfoEntry('Channels', _channelLabel(stats.sourceChannels)),
      if (bitrate != null)
        _InfoEntry(
          'Bitrate',
          bitrate.average
              ? '~${bitrate.kbps} kbps average'
              : '${bitrate.kbps} kbps',
        ),
      if (stats.lossless) const _InfoEntry('Quality', 'Lossless'),
    ];
  }

  List<_InfoEntry> _resamplerRows() {
    final source = stats.sourceSampleRate;
    final output = stats.outputSampleRate;
    if (source == 0 || output == 0 || source == output) {
      return const [
        _InfoEntry('Type', 'None'),
        _InfoEntry('Rate', 'No resampling needed'),
      ];
    }

    final cutoff = (source < output ? source : output) / 2;
    return [
      _InfoEntry('Type', 'Rubato FFT'),
      _InfoEntry('Rate', '$source Hz -> $output Hz'),
      _InfoEntry('Cutoff', '~${cutoff.toStringAsFixed(2)} Hz'),
    ];
  }

  List<_InfoEntry> _dspRows() {
    final dsp = stats.dsp;
    final effects = <String>[
      if (dsp.eqEnabled) 'EQ',
      if (dsp.reverbEnabled) 'Reverb',
      if (dsp.dseeEnabled) 'DSEE HX',
    ];

    return [
      _InfoEntry('PCM format', '32-bit float'),
      _InfoEntry('Sample rate', '${stats.outputSampleRate} Hz'),
      _InfoEntry('Effects', effects.isEmpty ? 'None' : effects.join(', ')),
      // Restoration only has something to do on a lossy source, so the
      // engine bypasses it for a lossless one. Say so, otherwise the
      // setting looks like it silently did nothing.
      if (stats.lossless)
        const _InfoEntry('DSEE HX', 'Bypassed (lossless source)'),
      _InfoEntry('Volume', '${(dsp.volume * 100).round()}%'),
      _InfoEntry(
        'Normalization',
        stats.trackGainDb == 0
            ? 'No track correction'
            : '${stats.trackGainDb.toStringAsFixed(2)} dB',
      ),
      if (dsp.speed != 1.0 || dsp.pitchCents != 0)
        _InfoEntry(
          'Speed / pitch',
          '${dsp.speed.toStringAsFixed(2)}x / ${dsp.pitchCents.toStringAsFixed(0)}c',
        ),
    ];
  }

  List<_InfoEntry> _outputRows() {
    return [
      _InfoEntry('Device', stats.deviceName ?? 'Default audio device'),
      _InfoEntry(
        'Stream',
        [
          if (stats.sampleFormat != null) _sampleFormatLabel(stats.sampleFormat!),
          '${stats.outputSampleRate} Hz',
          _channelLabel(stats.outputChannels),
        ].join(' - '),
      ),
      // The engine queues half a second ahead of the device. cpal's own
      // buffer size is not reported back, so this is the ring, not the
      // device buffer.
      _InfoEntry('Ring buffer', '~${stats.ringMs} ms'),
    ];
  }
}

/// One label/value pair inside an [_InfoCard].
class _InfoEntry {
  final String label;
  final String value;

  const _InfoEntry(this.label, this.value);
}

/// A titled card of label/value rows, matching the settings surface.
class _InfoCard extends StatelessWidget {
  final String title;
  final List<_InfoEntry> rows;

  const _InfoCard({required this.title, required this.rows});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Container(
        decoration: BoxDecoration(
          color: context.tokens.sidebarBackground.withValues(alpha: 0.6),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: context.accentBorder(0.1)),
        ),
        clipBehavior: Clip.antiAlias,
        child: Material(
          type: MaterialType.transparency,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                child: Text(
                  title,
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: theme.colorScheme.secondary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              for (var i = 0; i < rows.length; i++) ...[
                if (i > 0) Divider(height: 1, color: context.accentBorder(0.07)),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 9,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 110,
                        child: Text(
                          rows[i].label,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.secondary.withValues(
                              alpha: 0.6,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: SelectableText(
                          rows[i].value,
                          scrollPhysics: const NeverScrollableScrollPhysics(),
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.secondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 4),
            ],
          ),
        ),
      ),
    );
  }
}

/// The transport state as the audio handler sees it, so a failed stats read
/// is distinguishable from real idleness.
String _engineStatusLabel() {
  final song = audioSignal.currentSong.value;
  if (song == null) return 'Nothing is playing';
  final state = audioSignal.isPlaying.value ? 'Playing' : 'Paused';
  return '$state: ${song.title}';
}

/// Names a channel count the way a listener reads it.
String _channelLabel(int channels) {
  return switch (channels) {
    0 => 'Unknown',
    1 => 'Mono',
    2 => 'Stereo',
    _ => '$channels ch',
  };
}

/// Names a cpal sample format the way the device reports it.
String _sampleFormatLabel(String format) {
  return switch (format) {
    'F32' => '32-bit float',
    'I16' => '16-bit int',
    'U16' => '16-bit unsigned',
    _ => format,
  };
}

String _formatDuration(Duration d) {
  final minutes = d.inMinutes;
  final seconds = (d.inSeconds % 60).toString().padLeft(2, '0');
  return '$minutes:$seconds';
}

String _formatBytes(int bytes) {
  const mb = 1024 * 1024;
  if (bytes >= mb) return '${(bytes / mb).toStringAsFixed(2)} MB';
  return '${(bytes / 1024).toStringAsFixed(0)} KB';
}
