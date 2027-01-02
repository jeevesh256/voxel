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
    this.debounceDuration = Duration.zero,
    required this.builder,
  });

  @override
  State<PlayerThemeWrapper> createState() => _PlayerThemeWrapperState();
}

class _PlayerThemeWrapperState extends State<PlayerThemeWrapper> {
  static const int _maxCacheSize = 120;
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
    if (_lastArtPath == widget.artPath && _currentScheme != null) return;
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
    // Group colorful pixels into 24 hue bins (15° each) so gradients of the
    // same color combine cleanly instead of fragmenting across RGB cubes.
    const int hueBins = 24;
    final binCount = List<int>.filled(hueBins, 0);
    final binWeight = List<double>.filled(hueBins, 0.0);
    final binSumR = List<double>.filled(hueBins, 0.0);
    final binSumG = List<double>.filled(hueBins, 0.0);
    final binSumB = List<double>.filled(hueBins, 0.0);

    // Fallback: 12-bit quantized buckets for neutral/monochrome covers.
    final neutralBuckets = <int, List<int>>{};
    int totalValid = 0;

    for (int i = 0; i + 3 < bytes.length; i += 4) {
      final a = bytes[i + 3];
      if (a < 128) continue;
      final r = bytes[i];
      final g = bytes[i + 1];
      final b = bytes[i + 2];
      totalValid++;

      final color = Color.fromARGB(255, r, g, b);
      final hsl = HSLColor.fromColor(color);

      if (hsl.lightness >= 0.08 && hsl.lightness <= 0.92) {
        final key = ((r >> 4) << 8) | ((g >> 4) << 4) | (b >> 4);
        final acc = neutralBuckets[key];
        if (acc == null) {
          neutralBuckets[key] = [1, r, g, b];
        } else {
          acc[0] += 1;
          acc[1] += r;
          acc[2] += g;
          acc[3] += b;
        }
      }

      if (hsl.saturation >= 0.18 &&
          hsl.lightness >= 0.10 &&
          hsl.lightness <= 0.88) {
        final bin = (hsl.hue / (360.0 / hueBins)).floor().clamp(0, hueBins - 1);
        final lightScore =
            (1.0 - (hsl.lightness - 0.48).abs()).clamp(0.2, 1.0);
        final w = hsl.saturation * lightScore;
        binCount[bin] += 1;
        binWeight[bin] += w;
        binSumR[bin] += r * w;
        binSumG[bin] += g * w;
        binSumB[bin] += b * w;
      }
    }
    if (totalValid == 0) return null;

    // Require the winning hue family to cover at least ~6% of valid pixels
    // so tiny warm specks (e.g. skin tones on a cool cover) don't hijack it.
    final minBinPixels = (totalValid * 0.06).ceil().clamp(1, totalValid);
    int bestBin = -1;
    double bestBinScore = -1.0;

    for (int i = 0; i < hueBins; i++) {
      if (binCount[i] < minBinPixels || binWeight[i] <= 0.0) continue;
      // Combine coverage (count) and vibrance (binWeight) — rich, real colors
      // win even on covers with large dark/black backgrounds.
      final score = binWeight[i] * (0.5 + 0.5 * (binCount[i] / totalValid));
      if (score > bestBinScore) {
        bestBinScore = score;
        bestBin = i;
      }
    }

    if (bestBin >= 0) {
      final w = binWeight[bestBin];
      return Color.fromARGB(
        255,
        (binSumR[bestBin] / w).round().clamp(0, 255),
        (binSumG[bestBin] / w).round().clamp(0, 255),
        (binSumB[bestBin] / w).round().clamp(0, 255),
      );
    }

    // Monochrome / very low saturation cover: use the dominant non-extreme tone.
    if (neutralBuckets.isNotEmpty) {
      List<int>? best;
      for (final acc in neutralBuckets.values) {
        if (best == null || acc[0] > best[0]) {
          best = acc;
        }
      }
      if (best != null) {
        return Color.fromARGB(
          255,
          best[1] ~/ best[0],
          best[2] ~/ best[0],
          best[3] ~/ best[0],
        );
      }
    }

    return null;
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
