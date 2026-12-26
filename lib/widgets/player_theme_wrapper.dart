import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../services/artwork_validator.dart';
import '../services/debug_tracer.dart';

class PlayerThemeWrapper extends StatefulWidget {
  final String? artPath;
  final Color? fallbackColor;
  final bool parseArtwork;
  final Duration debounceDuration;
  final Widget Function(BuildContext context, ColorScheme colorScheme, Color extractedColor) builder;

  const PlayerThemeWrapper({
    super.key,
    required this.artPath,
    this.fallbackColor,
    this.parseArtwork = true,
    this.debounceDuration = const Duration(milliseconds: 500),
    required this.builder,
  });

  @override
  State<PlayerThemeWrapper> createState() => _PlayerThemeWrapperState();
}

class _PlayerThemeWrapperState extends State<PlayerThemeWrapper> {
  static const int _maxCacheSize = 40;
  static final Map<String, _ThemeCacheEntry> _cache = {};
  static final List<String> _cacheKeyOrder = []; // tracks insertion order for LRU eviction
  static final Map<String, Future<Color?>> _inFlightSeeds = {};
  
  ColorScheme? _currentScheme;
  Color? _extractedColor;
  ColorScheme? _cachedFallbackScheme;
  Color? _cachedFallbackSeed;
  String? _lastArtPath;
  Timer? _debounceTimer;

  @override
  void dispose() {
    _debounceTimer?.cancel();
    super.dispose();
  }



  @override
  void initState() {
    super.initState();
    // Do NOT call _updateTheme() here — Theme.of(context) is not safe in initState.
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _updateTheme();
  }

  @override
  void didUpdateWidget(covariant PlayerThemeWrapper oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.artPath != oldWidget.artPath ||
        widget.fallbackColor != oldWidget.fallbackColor) {
      final art = widget.artPath;
      if (art != null && art.isNotEmpty && isValidArtwork(art) && _cache.containsKey(art)) {
        _debounceTimer?.cancel();
        _lastArtPath = art;
        final entry = _cache[art]!;
        _currentScheme = entry.scheme;
        _extractedColor = entry.color;
        _cacheKeyOrder.remove(art);
        _cacheKeyOrder.add(art);
        return;
      }
      _updateTheme();
    }
  }

  Future<void> _updateTheme() async {
    _debounceTimer?.cancel();
    final art = widget.artPath;
    _lastArtPath = art;
    if (art == null || art.isEmpty || !isValidArtwork(art)) {
      _applyFallback();
      return;
    }
    if (_cache.containsKey(art)) {
      final entry = _cache[art]!;
      _currentScheme = entry.scheme;
      _extractedColor = entry.color;
      _cacheKeyOrder.remove(art);
      _cacheKeyOrder.add(art);
      if (mounted) setState(() {});
      return;
    }
    if (widget.debounceDuration == Duration.zero) {
      await _runThemeUpdate(art);
      return;
    }
    _debounceTimer = Timer(widget.debounceDuration, () {
      if (mounted && _lastArtPath == art) {
        _runThemeUpdate(art);
      }
    });
  }

  Future<void> _runThemeUpdate(String? art) async {
    final fallbackPrimary = widget.fallbackColor ?? Theme.of(context).colorScheme.primary;

    if (art == null || art.isEmpty || !isValidArtwork(art)) {
      _applyFallback();
      return;
    }

    // Check memory cache
    if (_cache.containsKey(art)) {
      final entry = _cache[art]!;
      if (mounted && _lastArtPath == art) {
        setState(() {
          _currentScheme = entry.scheme;
          _extractedColor = entry.color;
        });
      }
      return;
    }

    if (!widget.parseArtwork) {
      _applyFallback();
      return;
    }

    try {
      ImageProvider? provider;
      if (art.startsWith('http://') || art.startsWith('https://')) {
        provider = CachedNetworkImageProvider(art);
      } else {
        String filePath = art;
        if (art.startsWith('file://')) {
          try {
            filePath = Uri.parse(art).toFilePath();
          } catch (_) {
            filePath = art.replaceFirst('file://', '');
          }
        }
        final file = File(filePath);
        if (await file.exists()) {
          provider = FileImage(file);
        }
      }

      if (!mounted || _lastArtPath != art) return;
      if (provider == null) {
        _applyFallback();
        return;
      }

      // Deduplicate concurrent extractions for the same artwork path.
      final sw = DebugTracer.instance.enabled ? (Stopwatch()..start()) : null;
      final seedFuture = _inFlightSeeds[art] ??=
          _extractSeedColor(provider, art).whenComplete(() {
        _inFlightSeeds.remove(art);
      });
      final extractedSeed = await seedFuture;
      if (sw != null && sw.elapsedMilliseconds > 30) {
        DebugTracer.instance.log(
          'THEME',
          'ThemeSeed(16x16) took ${sw.elapsedMilliseconds}ms for $art',
        );
      }

      if (!mounted || _lastArtPath != art) return;

      final Color seedColor = extractedSeed ?? fallbackPrimary;

      // Generate a refined dark M3 ColorScheme using the seed color
      final scheme = ColorScheme.fromSeed(
        seedColor: seedColor,
        brightness: Brightness.dark,
      );

      // LRU cache insertion: evict oldest entry when cap is exceeded
      if (!_cache.containsKey(art)) {
        if (_cache.length >= _maxCacheSize && _cacheKeyOrder.isNotEmpty) {
          final oldest = _cacheKeyOrder.removeAt(0);
          _cache.remove(oldest);
        }
        _cacheKeyOrder.add(art);
      }
      _cache[art] = _ThemeCacheEntry(scheme: scheme, color: seedColor);


      if (mounted && _lastArtPath == art) {
        setState(() {
          _currentScheme = scheme;
          _extractedColor = seedColor;
        });
      }
    } catch (_) {
      _applyFallback();
    }
  }

  void _applyFallback() {
    if (mounted) {
      final fb = widget.fallbackColor;
      if (fb != null) {
        final scheme = ColorScheme.fromSeed(
          seedColor: fb,
          brightness: Brightness.dark,
        );
        setState(() {
          _currentScheme = scheme;
          _extractedColor = fb;
        });
      } else {
        setState(() {
          _currentScheme = null;
          _extractedColor = null;
        });
      }
    }
  }

  ColorScheme _getFallbackScheme(BuildContext context) {
    final parentTheme = Theme.of(context);
    final seed = widget.fallbackColor ??
        (parentTheme.brightness == Brightness.dark
            ? parentTheme.colorScheme.primary
            : const Color(0xFF6750A4));
    if (widget.fallbackColor == null &&
        parentTheme.brightness == Brightness.dark) {
      return parentTheme.colorScheme;
    }
    if (_cachedFallbackScheme == null || _cachedFallbackSeed != seed) {
      _cachedFallbackSeed = seed;
      _cachedFallbackScheme = ColorScheme.fromSeed(
        seedColor: seed,
        brightness: Brightness.dark,
      );
    }
    return _cachedFallbackScheme!;
  }

  static Future<Color?> _extractSeedColor(
    ImageProvider provider,
    String art,
  ) async {
    final uiImage = await _resolveUiImage(
      ResizeImage(provider, width: 16, height: 16),
    ).timeout(const Duration(milliseconds: 1200));

    final ByteData? byteData =
        await uiImage.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (byteData == null) return null;

    final bytes = byteData.buffer.asUint8List();
    // 12-bit quantized RGB buckets: [count, sumR, sumG, sumB]
    final buckets = <int, List<int>>{};
    for (int i = 0; i + 3 < bytes.length; i += 4) {
      final a = bytes[i + 3];
      if (a < 128) continue;
      final r = bytes[i];
      final g = bytes[i + 1];
      final b = bytes[i + 2];
      final key = ((r >> 4) << 8) | ((g >> 4) << 4) | (b >> 4);
      final acc = buckets[key];
      if (acc == null) {
        buckets[key] = [1, r, g, b];
      } else {
        acc[0] += 1;
        acc[1] += r;
        acc[2] += g;
        acc[3] += b;
      }
    }
    if (buckets.isEmpty) return null;

    Color? bestVibrant;
    double bestVibrantScore = -1.0;
    Color? bestDominant;
    int bestDominantCount = -1;

    for (final acc in buckets.values) {
      final count = acc[0];
      final avgColor = Color.fromARGB(
        255,
        acc[1] ~/ count,
        acc[2] ~/ count,
        acc[3] ~/ count,
      );
      if (count > bestDominantCount) {
        bestDominantCount = count;
        bestDominant = avgColor;
      }
      final hsl = HSLColor.fromColor(avgColor);
      if (hsl.saturation >= 0.20 &&
          hsl.lightness >= 0.15 &&
          hsl.lightness <= 0.82) {
        final lightScore =
            (1.0 - (hsl.lightness - 0.45).abs()).clamp(0.0, 1.0);
        final score = hsl.saturation * hsl.saturation * lightScore * count;
        if (score > bestVibrantScore) {
          bestVibrantScore = score;
          bestVibrant = avgColor;
        }
      }
    }

    return bestVibrant ?? bestDominant;
  }

  static Future<ui.Image> _resolveUiImage(ImageProvider provider) {
    final completer = Completer<ui.Image>();
    final stream = provider.resolve(const ImageConfiguration(size: Size(16, 16)));
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (ImageInfo info, bool _) {
        stream.removeListener(listener);
        if (!completer.isCompleted) {
          completer.complete(info.image);
        }
      },
      onError: (Object error, StackTrace? stack) {
        stream.removeListener(listener);
        if (!completer.isCompleted) {
          completer.completeError(error, stack);
        }
      },
    );
    stream.addListener(listener);
    return completer.future;
  }

  @override
  Widget build(BuildContext context) {
    final defaultScheme = _getFallbackScheme(context);
    final activeScheme = _currentScheme ?? defaultScheme;
    final activeColor =
        _extractedColor ?? widget.fallbackColor ?? defaultScheme.primary;

    return widget.builder(context, activeScheme, activeColor);
  }
}

class _ThemeCacheEntry {
  final ColorScheme scheme;
  final Color color;

  const _ThemeCacheEntry({
    required this.scheme,
    required this.color,
  });
}
