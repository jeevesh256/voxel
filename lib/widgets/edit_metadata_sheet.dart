import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:http/http.dart' as http;
import 'package:material3_expressive_loading_indicator/material3_expressive_loading_indicator.dart';

import '../models/song.dart';
import '../services/metadata_service.dart';
import '../services/song_metadata_cache.dart';
import '../widgets/voxel_toast.dart';
import 'applyable_metadata_item.dart';
import 'player_theme_wrapper.dart';
import 'squishy_action_button.dart';

class EditMetadataSheet extends StatefulWidget {
  final Song song;
  final File file;
  final Color accentColor;
  final Future<Map<String, dynamic>?> Function(
      String currentTitle, String currentArtist)? onAdvancedSearch;

  const EditMetadataSheet({
    super.key,
    required this.song,
    required this.file,
    required this.accentColor,
    this.onAdvancedSearch,
  });

  static Future<Map<String, dynamic>?> show(
    BuildContext context,
    Song song,
    File file,
    Color accentColor, {
    Future<Map<String, dynamic>?> Function(
            String currentTitle, String currentArtist)?
        onAdvancedSearch,
  }) {
    return showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      useRootNavigator: true,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black54,
      sheetAnimationStyle: const AnimationStyle(
        duration: Duration(milliseconds: 300),
        reverseDuration: Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      ),
      builder: (context) => EditMetadataSheet(
        song: song,
        file: file,
        accentColor: accentColor,
        onAdvancedSearch: onAdvancedSearch,
      ),
    );
  }

  @override
  State<EditMetadataSheet> createState() => _EditMetadataSheetState();
}

class _EditMetadataSheetState extends State<EditMetadataSheet> {
  late TextEditingController _titleController;
  late TextEditingController _artistController;
  late TextEditingController _albumController;
  String? _selectedAlbumArt;
  bool _isAutoUpdating = false;
  bool _shouldClearCache = false;
  final _metadataService = MetadataService();

  @override
  void initState() {
    super.initState();
    _titleController = TextEditingController(text: widget.song.title);
    _artistController = TextEditingController(text: widget.song.artist);
    _albumController = TextEditingController(
      text: widget.song.album.isEmpty ? 'Unknown' : widget.song.album,
    );
    _selectedAlbumArt =
        widget.song.albumArt.isNotEmpty ? widget.song.albumArt : null;
  }

  @override
  void dispose() {
    _titleController.dispose();
    _artistController.dispose();
    _albumController.dispose();
    super.dispose();
  }

  InputDecoration _metadataFieldDecoration(
    ColorScheme scheme,
    String hint,
    IconData icon,
  ) {
    return InputDecoration(
      hintText: hint,
      prefixIcon: Padding(
        padding: const EdgeInsets.only(left: 14, right: 10),
        child: Icon(
          icon,
          size: 20,
          color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
        ),
      ),
      prefixIconConstraints: const BoxConstraints(minWidth: 44, minHeight: 44),
      hintStyle: TextStyle(
        color: scheme.onSurfaceVariant.withValues(alpha: 0.55),
        fontSize: 14.5,
      ),
      filled: true,
      fillColor: scheme.surfaceContainerHighest,
      contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 15),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(20),
        borderSide: BorderSide.none,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(20),
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(20),
        borderSide: BorderSide(color: scheme.primary, width: 1.5),
      ),
    );
  }

  Future<void> _pickImage() async {
    HapticFeedback.selectionClick();
    final ImagePicker picker = ImagePicker();
    final XFile? image = await picker.pickImage(source: ImageSource.gallery);

    if (image != null) {
      final appDir = await getApplicationDocumentsDirectory();
      final fileName =
          'album_art_${DateTime.now().millisecondsSinceEpoch}.jpg';
      final savedImage =
          await File(image.path).copy('${appDir.path}/$fileName');

      if (!mounted) return;
      setState(() {
        _shouldClearCache = false;
        _selectedAlbumArt = savedImage.path;
      });
    }
  }

  Future<void> _autoUpdate() async {
    FocusScope.of(context).unfocus();
    setState(() => _isAutoUpdating = true);
    try {
      final seedSong = widget.song.copyWith(
        title: _titleController.text.trim().isEmpty
            ? widget.song.title
            : _titleController.text.trim(),
        artist: _artistController.text.trim().isEmpty
            ? widget.song.artist
            : _artistController.text.trim(),
        album: _albumController.text.trim(),
        albumArt: _selectedAlbumArt ?? widget.song.albumArt,
      );

      final metadataService = MetadataService();
      final updated = await metadataService
          .updateSongMetadata(seedSong)
          .timeout(
            const Duration(seconds: 15),
            onTimeout: () => seedSong,
          );

      if (!mounted) return;
      setState(() {
        _shouldClearCache = false;
        _titleController.text = updated.title;
        _artistController.text = updated.artist;
        _albumController.text =
            updated.album.isNotEmpty ? updated.album : 'Unknown';
        if (updated.albumArt.isNotEmpty) {
          _selectedAlbumArt = updated.albumArt;
        }
      });
    } catch (e) {
      if (!mounted) return;
      VoxelToast.show(context, 'Auto update failed: $e');
    } finally {
      if (mounted) {
        setState(() => _isAutoUpdating = false);
      }
    }
  }

  Future<void> _revertMetadata() async {
    HapticFeedback.lightImpact();
    final revertedSong = Song.fromFile(widget.file);
    setState(() {
      _shouldClearCache = true;
      _titleController.text = revertedSong.title;
      _artistController.text = revertedSong.artist;
      _albumController.text =
          revertedSong.album.isNotEmpty ? revertedSong.album : 'Unknown';
      _selectedAlbumArt = '';
    });
    if (mounted) {
      VoxelToast.show(
        context,
        'Original metadata loaded. Tap Save Changes to apply.',
      );
    }
  }

  Future<void> _saveChanges() async {
    HapticFeedback.mediumImpact();
    final cache = SongMetadataCache();
    await cache.initialize();
    if (_shouldClearCache) {
      await cache.removeMetadata(widget.song.filePath);
      cache.notifyArtworkUpdated(widget.song.albumArt);
    } else {
      final safeTitle = _titleController.text.trim().isNotEmpty
          ? _titleController.text.trim()
          : widget.song.title;
      final safeArtist = _artistController.text.trim().isNotEmpty
          ? _artistController.text.trim()
          : widget.song.artist;
      final updatedSong = Song(
        id: widget.song.id,
        filePath: widget.song.filePath,
        title: safeTitle,
        artist: safeArtist,
        album: _albumController.text.trim(),
        albumArt: _selectedAlbumArt ?? '',
        duration: widget.song.duration,
      );
      final wroteFile = await cache.saveMetadata(updatedSong);
      cache.notifyArtworkUpdated(updatedSong.albumArt);
      if (mounted) {
        VoxelToast.show(
          context,
          wroteFile
              ? 'Updated metadata in file'
              : 'Saved in app (could not write file tags)',
        );
      }
    }
    if (mounted) {
      Navigator.of(context).pop({
        'title': _titleController.text.trim(),
        'artist': _artistController.text.trim(),
        'album': _albumController.text.trim(),
        'albumArt': _selectedAlbumArt ?? '',
      });
    }
  }

  Widget _buildHeaderArtwork(ColorScheme scheme, Color sheetBg) {
    final hasArt =
        _selectedAlbumArt != null && _selectedAlbumArt!.isNotEmpty;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        GestureDetector(
          onTap: _pickImage,
          child: Container(
            width: 54,
            height: 54,
            decoration: BoxDecoration(
              color: scheme.primaryContainer,
              borderRadius: BorderRadius.circular(12),
            ),
            clipBehavior: Clip.antiAlias,
            child: hasArt
                ? Image.file(
                    File(_selectedAlbumArt!),
                    width: 54,
                    height: 54,
                    cacheWidth: 168,
                    cacheHeight: 168,
                    filterQuality: FilterQuality.low,
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) => Icon(
                      Icons.add_photo_alternate_rounded,
                      size: 26,
                      color: scheme.onPrimaryContainer,
                    ),
                  )
                : Icon(
                    Icons.add_photo_alternate_rounded,
                    size: 26,
                    color: scheme.onPrimaryContainer,
                  ),
          ),
        ),
        Positioned(
          bottom: -4,
          right: -4,
          child: GestureDetector(
            onTap: _pickImage,
            child: Container(
              padding: const EdgeInsets.all(4.5),
              decoration: BoxDecoration(
                color: scheme.primary,
                shape: BoxShape.circle,
                border: Border.all(
                  color: sheetBg,
                  width: 2,
                ),
              ),
              child: Icon(
                Icons.photo_camera_rounded,
                size: 11,
                color: scheme.onPrimary,
              ),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final mediaQuery = MediaQuery.of(context);
    final maxHeight = mediaQuery.size.height * 0.9;
    final viewInsetsBottom = mediaQuery.viewInsets.bottom;
    final bottomPadding = viewInsetsBottom > 0 ? 12.0 : mediaQuery.padding.bottom + 16.0;

    return PlayerThemeWrapper(
      artPath: _selectedAlbumArt ?? '',
      fallbackColor: widget.accentColor,
      builder: (context, dynamicScheme, extractedColor) {
        return AnimatedTheme(
          data: Theme.of(context).copyWith(
            colorScheme: dynamicScheme,
            primaryColor: extractedColor,
          ),
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeInOutCubic,
          child: Builder(
            builder: (context) {
              final scheme = Theme.of(context).colorScheme;
              final backgroundColor =
                  Color.lerp(extractedColor, scheme.surfaceContainerHigh, 0.85) ??
                      scheme.surfaceContainerHigh;
              final hasArt =
                  _selectedAlbumArt != null && _selectedAlbumArt!.isNotEmpty;

              return AnimatedPadding(
                duration: const Duration(milliseconds: 140),
                curve: Curves.easeOutCubic,
                padding: EdgeInsets.only(bottom: viewInsetsBottom),
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: maxHeight),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeInOutCubic,
                    decoration: BoxDecoration(
                      color: backgroundColor,
                      borderRadius: const BorderRadius.vertical(
                        top: Radius.circular(28),
                      ),
                    ),
                    padding: EdgeInsets.only(top: 12, bottom: bottomPadding),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // Drag Handle
                        Container(
                          width: 38,
                          height: 4.5,
                          decoration: BoxDecoration(
                            color:
                                scheme.onSurfaceVariant.withValues(alpha: 0.4),
                            borderRadius: BorderRadius.circular(2.25),
                          ),
                        ),
                        const SizedBox(height: 22),

                        // SongMenu-style Header with live artwork & title
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 24),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              _buildHeaderArtwork(scheme, backgroundColor),
                              const SizedBox(width: 16),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      'Edit Metadata',
                                      style: TextStyle(
                                        color: scheme.onSurface,
                                        fontSize: 18,
                                        fontWeight: FontWeight.bold,
                                        letterSpacing: -0.2,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    ValueListenableBuilder<TextEditingValue>(
                                      valueListenable: _titleController,
                                      builder: (_, titleVal, __) {
                                        final t = titleVal.text.trim();
                                        return Text(
                                          t.isEmpty ? widget.song.title : t,
                                          style: TextStyle(
                                            color: scheme.onSurfaceVariant
                                                .withValues(alpha: 0.7),
                                            fontSize: 14,
                                            fontWeight: FontWeight.w500,
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        );
                                      },
                                    ),
                                  ],
                                ),
                              ),
                              if (hasArt)
                                IconButton(
                                  tooltip: 'Remove album art',
                                  onPressed: () {
                                    HapticFeedback.lightImpact();
                                    setState(() => _selectedAlbumArt = '');
                                  },
                                  style: IconButton.styleFrom(
                                    backgroundColor:
                                        scheme.surfaceContainerHighest,
                                    foregroundColor: scheme.onSurfaceVariant,
                                  ),
                                  icon: const Icon(
                                    Icons.hide_image_outlined,
                                    size: 18,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 20),

                        // Scrollable Form & Expressive Actions
                        Flexible(
                          child: SingleChildScrollView(
                            keyboardDismissBehavior:
                                ScrollViewKeyboardDismissBehavior.onDrag,
                            padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                TextField(
                                  controller: _titleController,
                                  textInputAction: TextInputAction.next,
                                  style: TextStyle(
                                    color: scheme.onSurface,
                                    fontSize: 15,
                                    fontWeight: FontWeight.w500,
                                  ),
                                  decoration: _metadataFieldDecoration(
                                    scheme,
                                    'Song title',
                                    Icons.music_note_rounded,
                                  ),
                                ),
                                const SizedBox(height: 10),
                                TextField(
                                  controller: _artistController,
                                  textInputAction: TextInputAction.next,
                                  style: TextStyle(
                                    color: scheme.onSurface,
                                    fontSize: 15,
                                    fontWeight: FontWeight.w500,
                                  ),
                                  decoration: _metadataFieldDecoration(
                                    scheme,
                                    'Artist',
                                    Icons.person_rounded,
                                  ),
                                ),
                                const SizedBox(height: 10),
                                TextField(
                                  controller: _albumController,
                                  textInputAction: TextInputAction.done,
                                  onSubmitted: (_) =>
                                      FocusScope.of(context).unfocus(),
                                  style: TextStyle(
                                    color: scheme.onSurface,
                                    fontSize: 15,
                                    fontWeight: FontWeight.w500,
                                  ),
                                  decoration: _metadataFieldDecoration(
                                    scheme,
                                    'Album',
                                    Icons.album_rounded,
                                  ),
                                ),
                                const SizedBox(height: 16),

                                // Expressive Action Buttons matching SongMenuSheet color roles
                                ExpressiveButtonRow(
                                  leftFlex: 1.0,
                                  rightFlex: 1.0,
                                  left: SquishyButtonParams(
                                    icon: _isAutoUpdating
                                        ? SizedBox(
                                            width: 18,
                                            height: 18,
                                            child: ExpressiveLoadingIndicator(
                                              color: scheme.onTertiaryContainer,
                                            ),
                                          )
                                        : Icon(
                                            Icons.auto_fix_high_rounded,
                                            color: scheme.onTertiaryContainer,
                                          ),
                                    label: Text(
                                      _isAutoUpdating
                                          ? 'Updating...'
                                          : 'Auto update',
                                    ),
                                    backgroundColor: scheme.tertiaryContainer,
                                    foregroundColor: scheme.onTertiaryContainer,
                                    onTap: _isAutoUpdating ? null : _autoUpdate,
                                  ),
                                  right: SquishyButtonParams(
                                    icon: Icon(
                                      Icons.travel_explore_rounded,
                                      color: scheme.onPrimaryContainer,
                                    ),
                                    label: const Text('Search'),
                                    backgroundColor: scheme.primaryContainer,
                                    foregroundColor: scheme.onPrimaryContainer,
                                    onTap: () async {
                                      FocusScope.of(context).unfocus();
                                      final result =
                                          widget.onAdvancedSearch != null
                                              ? await widget.onAdvancedSearch!(
                                                  _titleController.text.trim(),
                                                  _artistController.text.trim(),
                                                )
                                              : await _showBuiltInSearch(
                                                  context,
                                                  scheme,
                                                  backgroundColor,
                                                );
                                      if (result != null && mounted) {
                                        setState(() {
                                          _shouldClearCache = false;
                                          _titleController.text =
                                              result['title'] ?? '';
                                          _artistController.text =
                                              result['artist'] ?? '';
                                          _albumController.text =
                                              result['album'] ?? '';
                                          _selectedAlbumArt =
                                              result['albumArt'];
                                        });
                                      }
                                    },
                                  ),
                                ),
                                const SizedBox(height: 10),
                                SquishyActionButton(
                                  icon: Icon(
                                    Icons.restore_rounded,
                                    color: scheme.onErrorContainer,
                                  ),
                                  label: const Text('Revert to Original'),
                                  backgroundColor: scheme.errorContainer,
                                  foregroundColor: scheme.onErrorContainer,
                                  onTap: _revertMetadata,
                                ),
                              ],
                            ),
                          ),
                        ),

                        // Seamless M3E Footer
                        Padding(
                          padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
                          child: ExpressiveButtonRow(
                            leftFlex: 1.0,
                            rightFlex: 2.0,
                            left: SquishyButtonParams(
                              label: const Text('Cancel'),
                              backgroundColor: scheme.surfaceContainerHighest,
                              foregroundColor: scheme.onSurface,
                              onTap: () => Navigator.of(context).pop(),
                            ),
                            right: SquishyButtonParams(
                              label: const Text('Save Changes'),
                              backgroundColor: scheme.primary,
                              foregroundColor: scheme.onPrimary,
                              onTap: _saveChanges,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }

  Future<Map<String, dynamic>?> _showBuiltInSearch(
    BuildContext context,
    ColorScheme parentScheme,
    Color parentBg,
  ) async {
    final rawArtist = _artistController.text.trim();
    final lowerArtist = rawArtist.toLowerCase();
    final isGenericArtist = lowerArtist == 'unknown artist' ||
        lowerArtist == 'untitled artist' ||
        lowerArtist == 'unknown' ||
        lowerArtist == 'untitled';
    final titleController = TextEditingController(text: _titleController.text);
    final artistController =
        TextEditingController(text: isGenericArtist ? '' : rawArtist);
    Future<List<MetadataResult>>? futureResults;
    if (titleController.text.trim().isNotEmpty ||
        artistController.text.trim().isNotEmpty) {
      futureResults = _metadataService.searchMetadataOptions(
        title: titleController.text.trim(),
        artist: artistController.text.trim(),
        limit: 12,
      );
    }
    final Map<String, Future<Uint8List?>> artPreviewCache = {};

    InputDecoration searchFieldDecoration(
      ColorScheme scheme,
      String hint,
      IconData icon,
    ) {
      return InputDecoration(
        hintText: hint,
        prefixIcon: Icon(
          icon,
          size: 20,
          color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
        ),
        hintStyle: TextStyle(
          color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
          fontSize: 14,
        ),
        filled: true,
        fillColor: scheme.surfaceContainerHighest,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(
            color: scheme.onSurface.withValues(alpha: 0.06),
            width: 1,
          ),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: scheme.primary, width: 1.5),
        ),
      );
    }

    return showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      useRootNavigator: true,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black54,
      sheetAnimationStyle: const AnimationStyle(
        duration: Duration(milliseconds: 300),
        reverseDuration: Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (context, setState) {
          void triggerSearch() {
            FocusScope.of(context).unfocus();
            HapticFeedback.selectionClick();
            setState(() {
              futureResults = _metadataService.searchMetadataOptions(
                title: titleController.text.trim(),
                artist: artistController.text.trim(),
                limit: 12,
              );
            });
          }

          Future<Uint8List?> fetchCoverArtPreview(String? url) async {
            if (url == null || url.isEmpty) return null;
            final candidates = <String>{
              url,
              url.replaceAll('1000x1000', '600x600'),
              url.replaceAll('1000x1000', '300x300'),
              url.replaceFirst('front-500', 'front-250'),
            }.where((e) => e.isNotEmpty).toList();

            for (final candidate in candidates) {
              try {
                final uri = Uri.parse(candidate);
                final response =
                    await http.get(uri).timeout(const Duration(seconds: 3));
                if (response.statusCode >= 200 &&
                    response.statusCode < 300 &&
                    response.bodyBytes.isNotEmpty) {
                  return response.bodyBytes;
                }
              } catch (_) {}
            }
            return null;
          }

          Future<Uint8List?> getPreviewFuture(String? url) {
            if (url == null || url.isEmpty) return Future.value(null);
            if (artPreviewCache.containsKey(url)) {
              return artPreviewCache[url]!;
            }
            final future = fetchCoverArtPreview(url);
            artPreviewCache[url] = future;
            return future;
          }

          final mq = MediaQuery.of(context);
          final bottomInset = mq.viewInsets.bottom;
          final bottomPadding = bottomInset > 0 ? 10.0 : mq.padding.bottom + 14.0;

          return AnimatedPadding(
            duration: const Duration(milliseconds: 140),
            curve: Curves.easeOutCubic,
            padding: EdgeInsets.only(bottom: bottomInset),
            child: FractionallySizedBox(
              heightFactor: 0.86,
              child: Container(
                decoration: BoxDecoration(
                  color: parentBg,
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(28),
                  ),
                ),
                padding: EdgeInsets.only(top: 12, bottom: bottomPadding),
                child: Column(
                  children: [
                    Container(
                      width: 38,
                      height: 4.5,
                      decoration: BoxDecoration(
                        color: parentScheme.onSurfaceVariant
                            .withValues(alpha: 0.4),
                        borderRadius: BorderRadius.circular(2.25),
                      ),
                    ),
                    const SizedBox(height: 22),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 24),
                      child: Row(
                        children: [
                          Container(
                            width: 44,
                            height: 44,
                            decoration: BoxDecoration(
                              color: parentScheme.primaryContainer,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Icon(
                              Icons.travel_explore_rounded,
                              color: parentScheme.onPrimaryContainer,
                              size: 22,
                            ),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  'Find Metadata',
                                  style: TextStyle(
                                    color: parentScheme.onSurface,
                                    fontSize: 18,
                                    fontWeight: FontWeight.bold,
                                    letterSpacing: -0.2,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  'Tap a match to apply',
                                  style: TextStyle(
                                    color: parentScheme.onSurfaceVariant
                                        .withValues(alpha: 0.7),
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            onPressed: () => Navigator.of(ctx).pop(),
                            style: IconButton.styleFrom(
                              backgroundColor:
                                  parentScheme.surfaceContainerHighest,
                              foregroundColor: parentScheme.onSurfaceVariant,
                            ),
                            icon: const Icon(Icons.close_rounded, size: 18),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 18),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      child: Column(
                        children: [
                          TextField(
                            controller: titleController,
                            style: TextStyle(
                              color: parentScheme.onSurface,
                              fontSize: 15,
                              fontWeight: FontWeight.w500,
                            ),
                            decoration: searchFieldDecoration(
                              parentScheme,
                              'Song title',
                              Icons.music_note_rounded,
                            ),
                            textInputAction: TextInputAction.next,
                          ),
                          const SizedBox(height: 10),
                          TextField(
                            controller: artistController,
                            style: TextStyle(
                              color: parentScheme.onSurface,
                              fontSize: 15,
                              fontWeight: FontWeight.w500,
                            ),
                            decoration: searchFieldDecoration(
                              parentScheme,
                              'Artist (optional)',
                              Icons.person_rounded,
                            ),
                            textInputAction: TextInputAction.search,
                            onSubmitted: (_) => triggerSearch(),
                          ),
                          const SizedBox(height: 12),
                          SquishyActionButton(
                            icon: Icon(
                              Icons.search_rounded,
                              color: parentScheme.onPrimary,
                            ),
                            label: const Text('Search Metadata'),
                            backgroundColor: parentScheme.primary,
                            foregroundColor: parentScheme.onPrimary,
                            onTap: triggerSearch,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    Expanded(
                      child: FutureBuilder<List<MetadataResult>>(
                        future: futureResults,
                        builder: (context, snapshot) {
                          if (snapshot.connectionState ==
                              ConnectionState.waiting) {
                            return Center(
                              child: SizedBox(
                                width: 38,
                                height: 38,
                                child: ExpressiveLoadingIndicator(
                                  color: parentScheme.primary,
                                ),
                              ),
                            );
                          }

                          if (futureResults == null) {
                            return Center(
                              child: Padding(
                                padding: const EdgeInsets.all(24),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.manage_search_rounded,
                                      size: 36,
                                      color: parentScheme.onSurfaceVariant
                                          .withValues(alpha: 0.45),
                                    ),
                                    const SizedBox(height: 10),
                                    Text(
                                      'Search by title and artist to find matches',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        color: parentScheme.onSurfaceVariant
                                            .withValues(alpha: 0.7),
                                        fontSize: 13.5,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          }

                          if (snapshot.hasError) {
                            return Center(
                              child: Padding(
                                padding: const EdgeInsets.all(20),
                                child: Text(
                                  'Search failed: ${snapshot.error}',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(color: parentScheme.error),
                                ),
                              ),
                            );
                          }

                          final results = snapshot.data ?? [];
                          if (results.isEmpty) {
                            return Center(
                              child: Text(
                                'No matches found. Try different keywords.',
                                style: TextStyle(
                                  color: parentScheme.onSurfaceVariant
                                      .withValues(alpha: 0.7),
                                  fontSize: 13.5,
                                ),
                              ),
                            );
                          }

                          return ListView.separated(
                            keyboardDismissBehavior:
                                ScrollViewKeyboardDismissBehavior.onDrag,
                            padding: const EdgeInsets.fromLTRB(14, 4, 14, 8),
                            itemCount: results.length,
                            separatorBuilder: (_, __) => Divider(
                              color: parentScheme.onSurface
                                  .withValues(alpha: 0.08),
                              height: 1,
                              indent: 14,
                              endIndent: 14,
                            ),
                            itemBuilder: (context, index) {
                              final result = results[index];
                              final isITunes =
                                  (result.source ?? '').toLowerCase() ==
                                      'itunes';

                              return RepaintBoundary(
                                child: ApplyableMetadataItem(
                                  result: result,
                                  isITunes: isITunes,
                                  metadataService: _metadataService,
                                  onApply: (artPath) {
                                    final finalResult = {
                                      'title': result.title,
                                      'artist': result.artist,
                                      'album': result.album.isNotEmpty
                                          ? result.album
                                          : 'Unknown',
                                      'albumArt':
                                          artPath ?? widget.song.albumArt,
                                    };
                                    Navigator.of(ctx).pop(finalResult);
                                  },
                                  getPreviewFuture: getPreviewFuture,
                                ),
                              );
                            },
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
