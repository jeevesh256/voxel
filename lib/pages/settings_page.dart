import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../models/settings_model.dart';
import '../services/audio_service.dart';
import '../services/debug_tracer.dart';
import '../widgets/voxel_toast.dart';
import '../services/audio_tag_writer.dart';
import '../services/services.dart';
import 'music_sources_page.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).padding.bottom + 16.0;

    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings'),
      ),
      body: ListView(
        padding: EdgeInsets.only(bottom: bottomInset),
        children: [
          _buildSection(
            context,
            'Playback',
            [
              Builder(
                builder: (context) {
                  final settings = Provider.of<SettingsModel>(context);
                  return SwitchListTile(
                    title: const Text('Gapless Playback'),
                    subtitle: const Text('Smooth fade between tracks'),
                    value: settings.gaplessPlayback,
                    onChanged: (value) {
                      settings.setGaplessPlayback(value);
                      context.read<AudioPlayerService>().setGaplessPlayback(value);
                    },
                  );
                },
              ),
              Builder(
                builder: (context) {
                  final settings = Provider.of<SettingsModel>(context);
                  return SwitchListTile(
                    title: const Text('Expressive Play Button'),
                    subtitle: const Text('Morph and spin the button when active'),
                    value: settings.cookiePlayPauseEnabled,
                    onChanged: (value) {
                      settings.setCookiePlayPauseEnabled(value);
                    },
                  );
                },
              ),
            ],
          ),
          _buildSectionDivider(),
          _buildSection(
            context,
            'Preferences',
            [
              Builder(
                builder: (context) {
                  final settings = Provider.of<SettingsModel>(context);
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                        child: Text(
                          'Accent Color',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w500,
                            color: scheme.onSurface,
                          ),
                        ),
                      ),
                      SizedBox(
                        height: 52,
                        child: ListView.builder(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          itemCount: SettingsModel.accentPresets.length + 1,
                          itemBuilder: (context, index) {
                            if (index == SettingsModel.accentPresets.length) {
                              // Custom Color Picker Button
                              final isCustom = !SettingsModel.accentPresets.contains(settings.accentColor);
                              return GestureDetector(
                                onTap: () async {
                                  Color selectedColor = settings.accentColor;
                                  final newColor = await showDialog<Color>(
                                    context: context,
                                    builder: (context) => AlertDialog(
                                      title: const Text('Choose Accent Color'),
                                      content: Container(
                                        width: 280,
                                        child: GridView.count(
                                          shrinkWrap: true,
                                          physics: const NeverScrollableScrollPhysics(),
                                          crossAxisCount: 4,
                                          mainAxisSpacing: 8,
                                          crossAxisSpacing: 8,
                                          children: [
                                            Colors.red, Colors.pink, Colors.purple, Colors.deepPurple,
                                            Colors.indigo, Colors.blue, Colors.lightBlue, Colors.cyan,
                                            Colors.teal, Colors.green, Colors.lightGreen, Colors.lime,
                                            Colors.yellow, Colors.amber, Colors.orange, Colors.deepOrange,
                                            Colors.brown, Colors.grey, Colors.blueGrey, const Color(0xFF7C5CBF),
                                          ].map((color) {
                                            return GestureDetector(
                                              onTap: () => Navigator.of(context).pop(color),
                                              child: Container(
                                                decoration: BoxDecoration(
                                                  color: color,
                                                  shape: BoxShape.circle,
                                                  border: settings.accentColor.value == color.value
                                                      ? Border.all(color: scheme.onSurface, width: 3)
                                                      : null,
                                                ),
                                              ),
                                            );
                                          }).toList(),
                                        ),
                                      ),
                                      actions: [
                                        TextButton(
                                          onPressed: () => Navigator.of(context).pop(),
                                          child: const Text('Cancel'),
                                        ),
                                      ],
                                    ),
                                  );
                                  if (newColor != null) {
                                    settings.setAccentColor(newColor);
                                  }
                                },
                                child: Container(
                                  margin: const EdgeInsets.only(right: 16),
                                  width: 36,
                                  height: 36,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: isCustom ? settings.accentColor : scheme.surfaceContainerHigh,
                                    border: Border.all(
                                      color: isCustom ? scheme.onSurface : scheme.outline,
                                      width: isCustom ? 3 : 1.5,
                                    ),
                                  ),
                                  child: Icon(
                                    Icons.colorize_rounded,
                                    color: isCustom ? Colors.white : scheme.onSurfaceVariant,
                                    size: 18,
                                  ),
                                ),
                              );
                            }

                            final preset = SettingsModel.accentPresets[index];
                            final isSelected = settings.accentColor.value == preset.value;
                            return GestureDetector(
                              onTap: () => settings.setAccentColor(preset),
                              child: Container(
                                margin: const EdgeInsets.only(right: 16),
                                width: 36,
                                height: 36,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: preset,
                                  border: isSelected
                                      ? Border.all(color: scheme.onSurface, width: 3)
                                      : null,
                                  boxShadow: isSelected
                                      ? [
                                          BoxShadow(
                                            color: preset.withOpacity(0.5),
                                            blurRadius: 8,
                                            spreadRadius: 2,
                                          )
                                        ]
                                      : null,
                                ),
                                child: isSelected
                                    ? const Icon(Icons.check, color: Colors.white, size: 20)
                                    : null,
                              ),
                            );
                          },
                        ),
                      ),
                      SwitchListTile(
                        title: const Text('Dynamic App Theme from Song'),
                        subtitle: const Text(
                          'Extract color scheme from playing song art to dynamically theme the entire app interface',
                          style: TextStyle(fontSize: 12),
                        ),
                        value: settings.dynamicThemeFromSong,
                        onChanged: (val) => settings.setDynamicThemeFromSong(val),
                      ),
                      const SizedBox(height: 12),
                    ],
                  );
                },
              ),
            ],
          ),
          _buildSectionDivider(),
          _buildSection(
            context,
            'Haptics',
            [
              Builder(
                builder: (context) {
                  return ListTile(
                    title: const Text('Haptics Settings'),
                    trailing: const Icon(Icons.arrow_forward_ios_rounded, size: 16),
                    onTap: () {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (context) => const HapticsSettingsPage(),
                        ),
                      );
                    },
                  );
                },
              ),
            ],
          ),
          _buildSectionDivider(),
          _buildSection(
            context,
            'Music Sources',
            [
              ListTile(
                title: const Text('Manage Source Folders'),
                subtitle: Builder(
                  builder: (context) {
                    final settings = Provider.of<SettingsModel>(context);
                    final n = settings.sourcePaths.length;
                    return Text('$n folder${n == 1 ? '' : 's'} configured');
                  },
                ),
                trailing: const Icon(Icons.arrow_forward_ios_rounded, size: 16),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const MusicSourcesPage(),
                  ),
                ),
              ),
            ],
          ),
          _buildSectionDivider(),
          _buildSection(
            context,
            'Maintenance',
            [
              ListTile(
                title: const Text('Clear App Cache'),
                trailing: Icon(Icons.cleaning_services_outlined, color: scheme.onSurfaceVariant),
                onTap: () async {
                  final confirm = await _showConfirmDialog(
                    context,
                    'Clear Cache',
                    'Are you sure you want to clear the app cache? This will reset all cached radio stations and song metadata.',
                  );
                  if (!confirm) return;

                  final bottomPad = MediaQuery.of(context).padding.bottom + 8.0;
                  VoxelToast.show(
                    context,
                    'Clearing app cache...',
                  );
                  final settings = context.read<SettingsModel>();
                  final removed = await settings.clearAppCache();
                   if (context.mounted) {
                    final audio = context.read<AudioPlayerService>();
                    await audio.clearRecentlyPlayed();
                    await audio.clearHiddenRadiosAndTracks();
                  }
                  if (!context.mounted) return;
                  VoxelToast.show(
                    context,
                    'Cleared $removed cached entries and all song metadata',
                  );
                },
              ),
              _UpdateAllMetadataTile(
                confirmDialog: _showConfirmDialog,
              ),
            ],
          ),
          _buildSectionDivider(),
          _buildSection(
            context,
            'Experimental',
            [
              ListTile(
                title: const Text('Experimental Features'),
                subtitle: const Text('Silence trimming, normalization, and tweaks'),
                trailing: const Icon(Icons.arrow_forward_ios_rounded, size: 16),
                onTap: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (context) => const ExperimentalSettingsPage(),
                    ),
                  );
                },
              ),
            ],
          ),
          _buildSectionDivider(),
          _buildSection(
            context,
            'Diagnostics',
            [
              Builder(
                builder: (context) {
                  final settings = Provider.of<SettingsModel>(context);
                  return SwitchListTile(
                    title: const Text('Playback Debug Tracer'),
                    subtitle: const Text(
                      'Captures stalls, player errors, and slow frames in background',
                    ),
                    value: settings.debugTracerEnabled,
                    onChanged: (value) {
                      settings.setDebugTracerEnabled(value);
                    },
                  );
                },
              ),
              ListTile(
                title: const Text('View Debug Trace Logs'),
                subtitle: const Text('Inspect, copy, or clear stored trace data'),
                trailing: const Icon(Icons.arrow_forward_ios, size: 16),
                onTap: () {
                  showModalBottomSheet(
                    context: context,
                    isScrollControlled: true,
                    useRootNavigator: true,
                    builder: (_) => const _DebugTraceViewerSheet(),
                  );
                },
              ),
            ],
          ),
          _buildSectionDivider(),
          _buildSection(
            context,
            'About',
            [
              const ListTile(
                title: Text('App Version'),
                subtitle: Text('1.0.0'),
              ),
              ListTile(
                title: const Text('Open Source Licenses'),
                trailing: const Icon(Icons.arrow_forward_ios, size: 16),
                onTap: () {
                  showLicensePage(
                    context: context,
                    applicationName: 'Voxel',
                  );
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<bool> _showConfirmDialog(
      BuildContext context, String title, String content) async {
    return await showModalBottomSheet<bool>(
          context: context,
          isScrollControlled: true,
          useRootNavigator: true,
          builder: (context) => VoxelConfirmationSheet(
            title: title,
            content: content,
          ),
        ) ??
        false;
  }

  Widget _buildSection(BuildContext context, String title, List<Widget> children) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
          child: Text(
            title,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: scheme.primary,
              letterSpacing: 0.8,
            ),
          ),
        ),
        ...children,
      ],
    );
  }

  Widget _buildSectionDivider() {
    return const Divider(height: 24, indent: 16, endIndent: 16);
  }
}

class ExperimentalSettingsPage extends StatelessWidget {
  const ExperimentalSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).padding.bottom + 16.0;
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Experimental'),
      ),
      body: ListView(
        padding: EdgeInsets.only(bottom: bottomInset),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Text(
              'Audio',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: scheme.primary,
                letterSpacing: 0.8,
              ),
            ),
          ),
          Builder(
            builder: (context) {
              final settings = Provider.of<SettingsModel>(context);
              final audioService = context.watch<AudioPlayerService>();
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SwitchListTile(
                    title: const Text('Trim Silence'),
                    subtitle: const Text(
                      'Skips silent gaps at the start and end of tracks',
                    ),
                    value: settings.trimSilence,
                    onChanged: (value) {
                      settings.setTrimSilence(value);
                      audioService.setTrimSilence(value);
                    },
                  ),
                  if (audioService.isScanningSilence)
                    _ScanProgressBar(
                      done: audioService.silenceScanDone,
                      total: audioService.silenceScanTotal,
                    ),
                ],
              );
            },
          ),
          Builder(
            builder: (context) {
              final settings = Provider.of<SettingsModel>(context);
              final audioService = context.watch<AudioPlayerService>();
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SwitchListTile(
                    title: const Text('Normalize Volume'),
                    subtitle: const Text('May take a moment on new tracks'),
                    value: settings.normalizeVolume,
                    onChanged: (value) {
                      settings.setNormalizeVolume(value);
                      audioService.setNormalizeVolume(value);
                    },
                  ),
                  if (audioService.isScanningLoudness)
                    _ScanProgressBar(
                      done: audioService.loudnessScanDone,
                      total: audioService.loudnessScanTotal,
                    ),
                ],
              );
            },
          ),
          const Divider(height: 24, indent: 16, endIndent: 16),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Text(
              'Interface',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: scheme.primary,
                letterSpacing: 0.8,
              ),
            ),
          ),
          Builder(
            builder: (context) {
              final settings = Provider.of<SettingsModel>(context);
              return SwitchListTile(
                title: const Text('Hide Nav Bar Pill When Active'),
                subtitle: const Text(
                  'Only show navigation pill while dragging between bottom bar tabs',
                ),
                value: settings.hideNavBarPillWhenActive,
                onChanged: (val) => settings.setHideNavBarPillWhenActive(val),
              );
            },
          ),
          Builder(
            builder: (context) {
              final settings = Provider.of<SettingsModel>(context);
              return SwitchListTile(
                title: const Text('Swipe on Nav Bar'),
                subtitle: const Text(
                  'Drag across bottom bar tabs to switch pages',
                ),
                value: settings.navBarSwipeEnabled,
                onChanged: (val) => settings.setNavBarSwipeEnabled(val),
              );
            },
          ),
        ],
      ),
    );
  }
}

class _UpdateAllMetadataTile extends StatelessWidget {
  final Future<bool> Function(BuildContext, String, String) confirmDialog;

  static final ValueNotifier<({bool active, int done, int total})> _progress =
      ValueNotifier((active: false, done: 0, total: 0));

  const _UpdateAllMetadataTile({required this.confirmDialog});

  Future<void> _runUpdate(BuildContext context) async {
    if (_progress.value.active) return;
    final confirm = await confirmDialog(
      context,
      'Update Metadata',
      'Are you sure you want to update metadata for all songs? This fetches details from iTunes and may take a moment.',
    );
    if (!confirm || !context.mounted) return;

    final audioService = context.read<AudioPlayerService>();
    final metadataService = MetadataService();
    final cache = SongMetadataCache();
    await cache.initialize();
    final files = audioService.getPlaylistSongs('offline');
    if (files.isEmpty) {
      if (context.mounted) {
        VoxelToast.show(context, 'No offline songs to update');
      }
      return;
    }

    final allowFileWrite = await AudioTagWriter.requestWritePermission(
      files.map((f) => f.path).toList(),
    );
    if (context.mounted) {
      VoxelToast.show(
        context,
        'Updating all song metadata... (this may take a while)',
      );
    }

    _progress.value = (active: true, done: 0, total: files.length);
    int updated = 0;
    int filesWritten = 0;
    try {
      for (final file in files) {
        final oldSong = cache.createSongFromFile(file);
        final newSong = await metadataService.updateSongMetadata(oldSong);
        final wrote = await cache.saveMetadata(
          newSong,
          writeToFile: allowFileWrite,
        );
        if (wrote) filesWritten++;
        updated++;
        _progress.value = (active: true, done: updated, total: files.length);
      }
      cache.notifyArtworkUpdated();
      if (context.mounted) {
        VoxelToast.show(
          context,
          'Updated metadata for $updated songs ($filesWritten files)',
        );
      }
    } finally {
      _progress.value = (active: false, done: 0, total: 0);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ValueListenableBuilder<({bool active, int done, int total})>(
      valueListenable: _progress,
      builder: (context, state, _) {
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: const Text('Update All Song Metadata'),
              trailing: Icon(
                Icons.library_music_outlined,
                color: scheme.onSurfaceVariant,
              ),
              enabled: !state.active,
              onTap: state.active ? null : () => _runUpdate(context),
            ),
            if (state.active && state.total > 0)
              _ScanProgressBar(
                done: state.done,
                total: state.total,
                labelPrefix: 'Updating',
              ),
          ],
        );
      },
    );
  }
}

class _ScanProgressBar extends StatelessWidget {
  final int done;
  final int total;
  final String labelPrefix;

  const _ScanProgressBar({
    required this.done,
    required this.total,
    this.labelPrefix = 'Scanning',
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final progress = total > 0 ? (done / total).clamp(0.0, 1.0) : 0.0;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      child: Row(
        children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 3,
                backgroundColor: scheme.primary.withValues(alpha: 0.16),
                valueColor: AlwaysStoppedAnimation(scheme.primary),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Text(
            '$labelPrefix $done/$total',
            style: TextStyle(
              fontSize: 11,
              color: scheme.onSurfaceVariant,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class HapticsSettingsPage extends StatelessWidget {
  const HapticsSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Haptics Settings'),
      ),
      body: ListView(
        children: [
          Builder(
            builder: (context) {
              final settings = Provider.of<SettingsModel>(context);
              return SwitchListTile(
                title: const Text('Haptic Feedback'),
                value: settings.hapticsEnabled,
                onChanged: (value) {
                  settings.setHapticsEnabled(value);
                },
              );
            },
          ),
          const Divider(height: 24, indent: 16, endIndent: 16),
          Builder(
            builder: (context) {
              final settings = Provider.of<SettingsModel>(context);
              return SwitchListTile(
                title: const Text('Button Taps'),
                value: settings.hapticsOnButtonTaps,
                onChanged: settings.hapticsEnabled
                    ? (value) {
                        settings.setHapticsOnButtonTaps(value);
                      }
                    : null,
              );
            },
          ),
          Builder(
            builder: (context) {
              final settings = Provider.of<SettingsModel>(context);
              return SwitchListTile(
                title: const Text('Likes'),
                value: settings.hapticsOnLikes,
                onChanged: settings.hapticsEnabled
                    ? (value) {
                        settings.setHapticsOnLikes(value);
                      }
                    : null,
              );
            },
          ),
          Builder(
            builder: (context) {
              final settings = Provider.of<SettingsModel>(context);
              return SwitchListTile(
                title: const Text('Long Press'),
                value: settings.hapticsOnLongPress,
                onChanged: settings.hapticsEnabled
                    ? (value) {
                        settings.setHapticsOnLongPress(value);
                      }
                    : null,
              );
            },
          ),
          Builder(
            builder: (context) {
              final settings = Provider.of<SettingsModel>(context);
              return SwitchListTile(
                title: const Text('Slider Scrubbing'),
                value: settings.hapticsOnSliderScrubbing,
                onChanged: settings.hapticsEnabled
                    ? (value) {
                        settings.setHapticsOnSliderScrubbing(value);
                      }
                    : null,
              );
            },
          ),
        ],
      ),
    );
  }
}

class VoxelConfirmationSheet extends StatelessWidget {
  final String title;
  final String content;
  final String confirmLabel;

  const VoxelConfirmationSheet({
    super.key,
    required this.title,
    required this.content,
    this.confirmLabel = 'Confirm',
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // M3 drag handle
            Container(
              margin: const EdgeInsets.only(bottom: 24),
              width: 32,
              height: 4,
              decoration: BoxDecoration(
                color: scheme.onSurfaceVariant.withOpacity(0.4),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Text(
              title,
              style: TextStyle(
                color: scheme.onSurface,
                fontSize: 20,
                fontWeight: FontWeight.bold,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            Text(
              content,
              style: TextStyle(
                color: scheme.onSurfaceVariant,
                fontSize: 14.5,
                height: 1.4,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 28),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: () => Navigator.of(context).pop(false),
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      side: BorderSide(color: scheme.outlineVariant),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    child: Text('Cancel',
                        style: TextStyle(
                            color: scheme.onSurface,
                            fontSize: 15,
                            fontWeight: FontWeight.w600)),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: FilledButton(
                    onPressed: () => Navigator.of(context).pop(true),
                    style: FilledButton.styleFrom(
                      backgroundColor: scheme.primary,
                      foregroundColor: scheme.onPrimary,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      elevation: 0,
                    ),
                    child: Text(
                      confirmLabel,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _DebugTraceViewerSheet extends StatefulWidget {
  const _DebugTraceViewerSheet();

  @override
  State<_DebugTraceViewerSheet> createState() => _DebugTraceViewerSheetState();
}

class _DebugTraceViewerSheetState extends State<_DebugTraceViewerSheet> {
  String _logs = '';
  String _filePath = '';
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final path = await DebugTracer.instance.getLogFilePath();
    final logs = await DebugTracer.instance.readAllLogs();
    if (!mounted) return;
    setState(() {
      _filePath = path;
      _logs = logs;
      _loading = false;
    });
  }

  Future<void> _copyAll() async {
    if (_logs.isEmpty) {
      VoxelToast.show(context, 'No trace logs to copy');
      return;
    }
    await Clipboard.setData(ClipboardData(text: _logs));
    if (!mounted) return;
    VoxelToast.show(context, 'Copied debug trace logs');
  }

  Future<void> _clear() async {
    await DebugTracer.instance.clearLogs();
    await _load();
    if (!mounted) return;
    VoxelToast.show(context, 'Cleared debug trace logs');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final bottomPadding = MediaQuery.of(context).padding.bottom;

    return Container(
      height: MediaQuery.of(context).size.height * 0.82,
      padding: EdgeInsets.fromLTRB(16, 12, 16, bottomPadding + 16),
      decoration: BoxDecoration(
        color: colorScheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(
            child: Container(
              width: 36,
              height: 4,
              margin: const EdgeInsets.only(bottom: 12),
              decoration: BoxDecoration(
                color: colorScheme.onSurfaceVariant.withValues(alpha: 0.4),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          Row(
            children: [
              Expanded(
                child: Text(
                  'Playback Debug Trace',
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Refresh',
                onPressed: _load,
                icon: const Icon(Icons.refresh),
              ),
              IconButton(
                tooltip: 'Copy all',
                onPressed: _copyAll,
                icon: const Icon(Icons.copy_all),
              ),
              IconButton(
                tooltip: 'Clear logs',
                onPressed: _clear,
                icon: const Icon(Icons.delete_outline),
              ),
            ],
          ),
          if (_filePath.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              _filePath,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ],
          const SizedBox(height: 12),
          Expanded(
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(16),
              ),
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _logs.isEmpty
                      ? Center(
                          child: Text(
                            DebugTracer.instance.enabled
                                ? 'No events captured yet. Play or skip tracks to record.'
                                : 'Debug Tracer is OFF. Enable it in Settings to record.',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        )
                      : SingleChildScrollView(
                          reverse: true,
                          child: SelectableText(
                            _logs,
                            style: const TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 11.5,
                              height: 1.35,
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

