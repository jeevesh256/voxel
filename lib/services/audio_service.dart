import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';
import '../models/song.dart';
import '../services/playlist_handler.dart';
import '../services/radio_playback_guard.dart';
import '../utils/artist_utils.dart';
import '../models/radio_station.dart';
import '../models/custom_playlist.dart';
import '../models/recently_played_item.dart';
import 'dart:io';
import 'audio_queue_manager.dart';
import 'package:rxdart/rxdart.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'dart:convert';
import 'song_metadata_cache.dart';
import 'storage_service.dart';
import 'debug_tracer.dart';
import 'package:path_provider/path_provider.dart';


class AudioPlayerService extends ChangeNotifier implements AudioQueueManager {

  /// Returns the type of current media: 'radio', 'song', or null
  String? getCurrentMediaType() {
    final current = currentTrack;
    if (current == null) return null;
    
    // Use isRadioPlaying which checks _currentRadioStation instead of allRadios
    if (isRadioPlaying || _currentRadioStation != null) return 'radio';
    return 'song';
  }
  /// Add the current radio to favourite radios (if not already there)
  void likeCurrentRadio() {
    final current = currentTrack;
    if (current == null) return;
    final allRadios = getPlaylistRadios('all_radios');
    final emptyRadio = RadioStation(id: '', name: '', streamUrl: '', genre: '', artworkUrl: '', country: '');
    final matchedRadio = allRadios.firstWhere(
      (r) => r.id == current.id || r.streamUrl == current.id || r.streamUrl == current.title,
      orElse: () => emptyRadio,
    );
    if (matchedRadio.id.isNotEmpty && !isRadioLiked(matchedRadio)) {
      addRadioToPlaylist('favourite_radios', matchedRadio);
    }
  }
  // Global list of all radios in the app
  List<RadioStation> allRadios = [];
  final AndroidLoudnessEnhancer _loudnessEnhancer = AndroidLoudnessEnhancer();
  late final AudioPlayer _player = AudioPlayer(
    audioPipeline: AudioPipeline(
      androidAudioEffects: [_loudnessEnhancer],
    ),
    audioLoadConfiguration: const AudioLoadConfiguration(
      androidLoadControl: AndroidLoadControl(
        // Balanced for low wasted bandwidth on live radio while keeping a
        // steady startup and rebuffer cushion so jittery streams don't stutter.
        minBufferDuration: Duration(seconds: 20),
        maxBufferDuration: Duration(seconds: 45),
        bufferForPlaybackDuration: Duration(milliseconds: 1500),
        bufferForPlaybackAfterRebufferDuration: Duration(seconds: 3),
        prioritizeTimeOverSizeThresholds: true,
      ),
    ),
  );

  static const MethodChannel _audioTagsChannel =
      MethodChannel('com.example.voxel/audio_tags');
  static const String _loudnessCacheKey = 'track_loudness_dbfs_v1';
  static const String _silenceBoundsCacheKey = 'track_silence_bounds_v2';
  static const double _targetLoudnessDbfs = -14.0;
  final Map<String, double> _loudnessCache = {};
  final Set<String> _measuringLoudness = {};
  final Map<String, ({int lead, int trail})> _silenceBoundsCache = {};
  final Set<String> _measuringSilence = {};
  bool _normalizeVolumeEnabled = false;
  bool _appInForeground = true;
  bool _isPrescanningLoudness = false;
  int _loudnessScanDone = 0;
  int _loudnessScanTotal = 0;
  bool _trimSilenceEnabled = false;
  bool _isPrescanningSilence = false;
  int _silenceScanDone = 0;
  int _silenceScanTotal = 0;
  int? _trimmedTrackIndex;
  int? _leadingTrimmedTrackIndex;
  Timer? _trimSilenceTimer;
  Timer? _fadeOutTimer;
  bool _gaplessEnabled = true;

  bool get isScanningLoudness =>
      _isPrescanningLoudness && _loudnessScanTotal > 0;
  int get loudnessScanDone => _loudnessScanDone;
  int get loudnessScanTotal => _loudnessScanTotal;
  bool get isScanningSilence =>
      _isPrescanningSilence && _silenceScanTotal > 0;
  int get silenceScanDone => _silenceScanDone;
  int get silenceScanTotal => _silenceScanTotal;
  double _targetLinearVolume = 1.0;
  double _currentAppliedVolume = 1.0;
  int _fadeToken = 0;
  bool _isFadingOut = false;
  bool _isFadingIn = false;
  int? _lastFadeTrackIndex;
  int _normApplyToken = 0;

  void _cancelEndOfTrackTimers() {
    _trimSilenceTimer?.cancel();
    _trimSilenceTimer = null;
    _fadeOutTimer?.cancel();
    _fadeOutTimer = null;
  }

  Duration leadingOffset([String? trackId]) {
    if (!_trimSilenceEnabled || isRadioPlaying) return Duration.zero;
    final id = trackId ?? currentTrack?.id;
    if (id == null) return Duration.zero;
    final leadMs = _silenceBoundsCache[id]?.lead ?? 0;
    return leadMs >= 300 ? Duration(milliseconds: leadMs) : Duration.zero;
  }

  Duration _trailingOffset(Duration rawDuration, [String? trackId]) {
    if (!_trimSilenceEnabled || isRadioPlaying) return Duration.zero;
    final id = trackId ?? currentTrack?.id;
    if (id == null || rawDuration.inMilliseconds <= 10000) return Duration.zero;
    final trailMs = _silenceBoundsCache[id]?.trail ?? 0;
    if (trailMs >= 400 && trailMs < rawDuration.inMilliseconds - 4000) {
      return Duration(milliseconds: trailMs);
    }
    return Duration.zero;
  }

  Duration effectiveDuration(Duration rawDuration, [String? trackId]) {
    if (!_trimSilenceEnabled || isRadioPlaying) return rawDuration;
    final id = trackId ?? currentTrack?.id;
    if (id == null || rawDuration.inMilliseconds <= 10000) return rawDuration;
    final lead = leadingOffset(id);
    final trail = _trailingOffset(rawDuration, id);
    final totalTrim = lead + trail;
    if (totalTrim.inMilliseconds > 0 &&
        totalTrim.inMilliseconds < rawDuration.inMilliseconds - 4000) {
      return rawDuration - totalTrim;
    }
    return rawDuration;
  }

  Duration displayPosition(Duration rawPosition, Duration rawDuration, [String? trackId]) {
    final eff = effectiveDuration(rawDuration, trackId);
    if (eff == Duration.zero) return rawPosition;
    final lead = leadingOffset(trackId);
    final adjusted = rawPosition - lead;
    if (adjusted < Duration.zero) return Duration.zero;
    if (adjusted > eff) return eff;
    return adjusted;
  }

  Duration seekPositionFromDisplay(Duration displayPos, [String? trackId]) {
    final lead = leadingOffset(trackId);
    final target = displayPos + lead;
    return target < Duration.zero ? Duration.zero : target;
  }

  void _maybeSkipLeadingSilence({Duration? knownPosition, int? trackIndex}) {
    if (!_trimSilenceEnabled || _currentRadioStation != null) return;
    final idx = trackIndex ?? _player.currentIndex;
    final trackId = currentTrack?.id;
    if (idx == null || trackId == null) return;
    if (_leadingTrimmedTrackIndex == idx) return;

    final lead = leadingOffset(trackId);
    if (lead <= Duration.zero) return;

    final pos = knownPosition ?? _player.position;
    if (pos < lead - const Duration(milliseconds: 150)) {
      _leadingTrimmedTrackIndex = idx;
      if (DebugTracer.instance.enabled) {
        DebugTracer.instance.log(
          'TRIM',
          'skipping ${lead.inMilliseconds}ms leading silence on "${currentTrack?.title ?? ""}"',
        );
      }
      unawaited(_player.seek(lead).catchError((_) {}));
    } else {
      _leadingTrimmedTrackIndex = idx;
    }
  }

  void _scheduleEndOfTrackTimers({Duration? knownPosition}) {
    _cancelEndOfTrackTimers();
    if (_currentRadioStation != null || !_player.playing) return;
    if (!_trimSilenceEnabled && !_gaplessEnabled) return;

    final dur = _player.duration;
    final idx = _player.currentIndex;
    final trackId = currentTrack?.id;
    if (dur == null || idx == null || trackId == null || dur.inMilliseconds <= 10000) {
      return;
    }

    final currentPos = knownPosition ?? _player.position;
    final trail = _trailingOffset(dur, trackId);
    final effectiveEnd = dur - trail;
    final hasValidTrim = trail > Duration.zero;
    // Re-arm trim if the user seeked back before the silent tail.
    if (currentPos < effectiveEnd && _trimmedTrackIndex == idx) {
      _trimmedTrackIndex = null;
    }
    final remaining = effectiveEnd - currentPos;
    if (remaining <= Duration.zero) {
      if (hasValidTrim && _trimmedTrackIndex != idx) {
        _trimmedTrackIndex = idx;
        if (DebugTracer.instance.enabled) {
          DebugTracer.instance.log(
            'TRIM',
            'immediate skip ${trail.inMilliseconds}ms on "${currentTrack?.title ?? ""}" pos=${currentPos.inMilliseconds}ms end=${effectiveEnd.inMilliseconds}ms hasNext=${_player.hasNext}',
          );
        }
        if (_player.loopMode == LoopMode.one) {
          unawaited(_player.seek(leadingOffset(trackId)).catchError((_) {}));
        } else if (_player.hasNext) {
          unawaited(skipToNext().catchError((_) {}));
        }
      }
      return;
    }

    if (_gaplessEnabled && _player.loopMode != LoopMode.one) {
      const fadeLead = Duration(milliseconds: 1200);
      final fadeDelay = remaining > fadeLead ? remaining - fadeLead : Duration.zero;
      final fadeDur = remaining > fadeLead ? fadeLead : remaining;
      _fadeOutTimer = Timer(fadeDelay, () {
        if (_currentRadioStation != null ||
            !_player.playing ||
            _player.currentIndex != idx ||
            !_gaplessEnabled) {
          return;
        }
        _isFadingOut = true;
        _fadeVolumeTo(0.0, fadeDur);
      });
    }

    if (hasValidTrim) {
      if (DebugTracer.instance.enabled) {
        DebugTracer.instance.log(
          'TRIM',
          'scheduled skip in ${remaining.inMilliseconds}ms on "${currentTrack?.title ?? ""}" (pos=${currentPos.inMilliseconds}ms, end=${effectiveEnd.inMilliseconds}ms, trail=${trail.inMilliseconds}ms, hasNext=${_player.hasNext})',
        );
      }
      _trimSilenceTimer = Timer(remaining, () {
        if (_currentRadioStation != null ||
            !_player.playing ||
            _player.currentIndex != idx ||
            !_trimSilenceEnabled ||
            _trimmedTrackIndex == idx) {
          return;
        }
        _trimmedTrackIndex = idx;
        if (DebugTracer.instance.enabled) {
          DebugTracer.instance.log(
            'TRIM',
            'skipped ${trail.inMilliseconds}ms trailing silence on "${currentTrack?.title ?? ""}" at ${_player.position.inMilliseconds}ms / ${dur.inMilliseconds}ms',
          );
        }
        if (_player.loopMode == LoopMode.one) {
          unawaited(_player.seek(leadingOffset(trackId)).catchError((_) {}));
        } else if (_player.hasNext) {
          unawaited(skipToNext().catchError((_) {}));
        }
      });
    }
  }

  Future<void> setTrimSilence(bool enabled) async {
    _trimSilenceEnabled = enabled;
    _trimmedTrackIndex = null;
    _leadingTrimmedTrackIndex = null;
    if (enabled) {
      final offline = _playlists['offline'];
      if (offline != null && offline.isNotEmpty) {
        unawaited(_prescanSilenceBoundsInBackground(offline));
      }
      final current = currentTrack;
      if (current != null &&
          !current.id.startsWith('http://') &&
          !current.id.startsWith('https://')) {
        unawaited(_ensureSilenceBoundsMeasured(current.id));
      }
    }
    _scheduleEndOfTrackTimers();
    notifyListeners();
  }

  Future<({int lead, int trail})?> _invokeMeasureSilenceBounds(String path) async {
    try {
      final raw = await _audioTagsChannel.invokeMapMethod<String, dynamic>(
        'measureSilenceBounds',
        {'filePath': path},
      );
      if (raw == null) return null;
      final lead = (raw['lead'] is num) ? (raw['lead'] as num).toInt() : 0;
      final trail = (raw['trail'] is num) ? (raw['trail'] as num).toInt() : 0;
      return (lead: lead < 0 ? 0 : lead, trail: trail < 0 ? 0 : trail);
    } catch (_) {
      return null;
    }
  }

  Future<void> _ensureSilenceBoundsMeasured(String path) async {
    if (_silenceBoundsCache.containsKey(path) ||
        _measuringSilence.contains(path)) {
      return;
    }
    _measuringSilence.add(path);
    try {
      final bounds = await _invokeMeasureSilenceBounds(path);
      if (bounds != null) {
        _silenceBoundsCache[path] = bounds;
        unawaited(_saveSilenceBoundsCache());
        if (DebugTracer.instance.enabled) {
          DebugTracer.instance.log(
            'TRIM',
            'measured lead=${bounds.lead}ms trail=${bounds.trail}ms for $path',
          );
        }
        if (currentTrack?.id == path && _trimSilenceEnabled) {
          _scheduleEndOfTrackTimers();
          notifyListeners();
        }
      }
    } catch (_) {
    } finally {
      _measuringSilence.remove(path);
    }
  }

  Future<void> _saveSilenceBoundsCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final serialized = <String, dynamic>{};
      _silenceBoundsCache.forEach((k, v) {
        serialized[k] = {'l': v.lead, 't': v.trail};
      });
      await prefs.setString(_silenceBoundsCacheKey, json.encode(serialized));
    } catch (_) {}
  }

  void setAppInForeground(bool inForeground) {
    if (_appInForeground == inForeground) return;
    _appInForeground = inForeground;
    // Resume paused background prescans once the user returns to the app.
    if (inForeground) {
      final offline = _playlists['offline'];
      if (offline != null && offline.isNotEmpty) {
        if (_normalizeVolumeEnabled) {
          unawaited(_prescanLoudnessInBackground(offline));
        }
        if (_trimSilenceEnabled) {
          unawaited(_prescanSilenceBoundsInBackground(offline));
        }
      }
    }
  }

  Future<void> _prescanSilenceBoundsInBackground(List<File> files) async {
    if (!_trimSilenceEnabled || _isPrescanningSilence || !_appInForeground) return;
    final pending = files
        .where((f) =>
            !_silenceBoundsCache.containsKey(f.path) &&
            !_measuringSilence.contains(f.path))
        .toList();
    if (pending.isEmpty) return;

    _isPrescanningSilence = true;
    _silenceScanDone = 0;
    _silenceScanTotal = pending.length;
    notifyListeners();

    var newlyMeasured = 0;
    try {
      for (final file in pending) {
        if (!_trimSilenceEnabled || !_appInForeground) break;
        final path = file.path;
        if (!_silenceBoundsCache.containsKey(path) &&
            !_measuringSilence.contains(path)) {
          _measuringSilence.add(path);
          try {
            final bounds = await _invokeMeasureSilenceBounds(path);
            if (bounds != null) {
              _silenceBoundsCache[path] = bounds;
              newlyMeasured++;
            }
          } catch (_) {
          } finally {
            _measuringSilence.remove(path);
          }
        }
        _silenceScanDone++;
        // Throttle UI notifications so scanning doesn't spam full-tree rebuilds.
        if (_silenceScanDone == 1 ||
            _silenceScanDone == _silenceScanTotal ||
            _silenceScanDone % 3 == 0) {
          notifyListeners();
        }
        await Future<void>.delayed(const Duration(milliseconds: 280));
      }
      if (newlyMeasured > 0) {
        await _saveSilenceBoundsCache();
      }
    } finally {
      _isPrescanningSilence = false;
      _silenceScanDone = 0;
      _silenceScanTotal = 0;
      notifyListeners();
    }
  }

  Future<void> setGaplessPlayback(bool enabled) async {
    _gaplessEnabled = enabled;
    if (!enabled) {
      _fadeToken++;
      _isFadingOut = false;
      try {
        await _setPlayerVolumeTracked(_targetLinearVolume);
      } catch (_) {}
    }
    _scheduleEndOfTrackTimers();
  }

  Future<void> _setPlayerVolumeTracked(double v) async {
    final clamped = v.clamp(0.0, 1.0);
    _currentAppliedVolume = clamped;
    await _player.setVolume(clamped);
  }

  /// Smooth perceptual volume ramp driven by a Stopwatch so dropped frames
  /// never stretch the fade. Uses a logarithmic-feeling power curve similar
  /// to Android's audio focus fade/duck transitions.
  void _fadeVolumeTo(
    double target,
    Duration duration, {
    double? from,
    bool followTargetVolume = false,
  }) {
    final token = ++_fadeToken;
    final startVol = (from ?? _currentAppliedVolume).clamp(0.0, 1.0);
    final initialEndVol = target.clamp(0.0, 1.0);
    final totalMs = duration.inMilliseconds;
    _isFadingIn = initialEndVol > startVol;
    if (totalMs <= 30 || (initialEndVol - startVol).abs() < 0.005) {
      _isFadingIn = false;
      if (initialEndVol > 0.0) _isFadingOut = false;
      unawaited(_setPlayerVolumeTracked(initialEndVol).catchError((_) {}));
      return;
    }

    const tick = Duration(milliseconds: 35);
    final sw = Stopwatch()..start();
    unawaited(() async {
      while (true) {
        if (token != _fadeToken) return;
        final t = (sw.elapsedMilliseconds / totalMs).clamp(0.0, 1.0);
        // When fading in, dynamically track _targetLinearVolume so async
        // loudness normalization never snaps or jumps mid-fade.
        final endVol = (followTargetVolume ? _targetLinearVolume : initialEndVol)
            .clamp(0.0, 1.0);
        final double v;
        if (endVol >= startVol) {
          final shaped = 1.0 - math.pow(1.0 - t, 2.2).toDouble();
          v = startVol + (endVol - startVol) * shaped;
        } else {
          final shaped = math.pow(1.0 - t, 2.2).toDouble();
          v = endVol + (startVol - endVol) * shaped;
        }
        try {
          await _setPlayerVolumeTracked(v);
        } catch (_) {
          if (token == _fadeToken) _isFadingIn = false;
          return;
        }
        if (t >= 1.0) break;
        await Future<void>.delayed(tick);
      }
      if (token == _fadeToken) {
        _isFadingIn = false;
        if (target > 0.0) _isFadingOut = false;
      }
    }());
  }

  Future<void> setNormalizeVolume(bool enabled) async {
    _normalizeVolumeEnabled = enabled;
    await _applyNormalizationForCurrentTrack();
    if (enabled) {
      final offline = _playlists['offline'];
      if (offline != null && offline.isNotEmpty) {
        unawaited(_prescanLoudnessInBackground(offline));
      }
    }
  }

  /// Quietly pre-measures uncached local tracks one at a time in the background
  /// so per-track volume normalization applies instantly on first play.
  Future<void> _prescanLoudnessInBackground(List<File> files) async {
    if (!_normalizeVolumeEnabled || _isPrescanningLoudness || !_appInForeground) return;
    final pending = files
        .where((f) =>
            !_loudnessCache.containsKey(f.path) &&
            !_measuringLoudness.contains(f.path))
        .toList();
    if (pending.isEmpty) return;

    _isPrescanningLoudness = true;
    _loudnessScanDone = 0;
    _loudnessScanTotal = pending.length;
    notifyListeners();

    var newlyMeasured = 0;
    try {
      for (final file in pending) {
        if (!_normalizeVolumeEnabled || !_appInForeground) break;
        final path = file.path;
        if (!_loudnessCache.containsKey(path) &&
            !_measuringLoudness.contains(path)) {
          _measuringLoudness.add(path);
          try {
            final dbfs = await _audioTagsChannel.invokeMethod<double>(
              'measureLoudness',
              {'filePath': path},
            );
            if (dbfs != null) {
              _loudnessCache[path] = dbfs;
              newlyMeasured++;
              if (currentTrack?.id == path && _normalizeVolumeEnabled) {
                unawaited(_applyNormalizationForCurrentTrack());
              }
            }
          } catch (_) {
          } finally {
            _measuringLoudness.remove(path);
          }
        }
        _loudnessScanDone++;
        if (_loudnessScanDone == 1 ||
            _loudnessScanDone == _loudnessScanTotal ||
            _loudnessScanDone % 3 == 0) {
          notifyListeners();
        }
        // Longer yield between tracks keeps background CPU & battery usage low.
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
      if (newlyMeasured > 0) {
        await _saveLoudnessCache();
      }
    } finally {
      _isPrescanningLoudness = false;
      _loudnessScanDone = 0;
      _loudnessScanTotal = 0;
      notifyListeners();
    }
  }

  Future<void> _initNormalizeVolume() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_loudnessCacheKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = json.decode(raw) as Map<String, dynamic>;
        decoded.forEach((k, v) {
          if (v is num) _loudnessCache[k] = v.toDouble();
        });
      }
      final rawSilence = prefs.getString(_silenceBoundsCacheKey);
      if (rawSilence != null && rawSilence.isNotEmpty) {
        final decoded = json.decode(rawSilence) as Map<String, dynamic>;
        decoded.forEach((k, v) {
          if (v is Map) {
            final l = v['l'] is num ? (v['l'] as num).toInt() : 0;
            final t = v['t'] is num ? (v['t'] as num).toInt() : 0;
            _silenceBoundsCache[k] = (
              lead: l < 0 ? 0 : l,
              trail: t < 0 ? 0 : t,
            );
          }
        });
      }
      _normalizeVolumeEnabled = prefs.getBool('normalize_volume') ?? false;
      _trimSilenceEnabled = prefs.getBool('trim_silence') ?? false;
      _gaplessEnabled = prefs.getBool('gapless_playback') ?? true;
      await _applyNormalizationForCurrentTrack();
    } catch (_) {}
  }

  Future<void> _saveLoudnessCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_loudnessCacheKey, json.encode(_loudnessCache));
    } catch (_) {}
  }

  Future<void> _applyNormalizationForCurrentTrack() async {
    final token = ++_normApplyToken;
    try {
      if (!_normalizeVolumeEnabled || isRadioPlaying) {
        _targetLinearVolume = 1.0;
        if (!_isFadingOut && !_isFadingIn) await _setPlayerVolumeTracked(1.0);
        await _loudnessEnhancer.setTargetGain(0.0);
        await _loudnessEnhancer.setEnabled(false);
        return;
      }

      final track = currentTrack;
      if (track == null || track.id.startsWith('http://') || track.id.startsWith('https://')) {
        _targetLinearVolume = 1.0;
        if (!_isFadingOut && !_isFadingIn) await _setPlayerVolumeTracked(1.0);
        await _loudnessEnhancer.setTargetGain(0.0);
        await _loudnessEnhancer.setEnabled(false);
        return;
      }

      final filePath = track.id;
      double? dbfs = _loudnessCache[filePath];
      if (dbfs == null) {
        if (_measuringLoudness.contains(filePath)) return;
        _measuringLoudness.add(filePath);
        try {
          dbfs = await _audioTagsChannel.invokeMethod<double>(
            'measureLoudness',
            {'filePath': filePath},
          );
          if (dbfs != null) {
            _loudnessCache[filePath] = dbfs;
            unawaited(_saveLoudnessCache());
          }
        } catch (e) {
          debugPrint('Loudness measure error for $filePath: $e');
        } finally {
          _measuringLoudness.remove(filePath);
        }
      }

      if (token != _normApplyToken || !_normalizeVolumeEnabled || currentTrack?.id != filePath) {
        return;
      }
      if (dbfs == null) {
        _targetLinearVolume = 1.0;
        if (!_isFadingOut && !_isFadingIn) await _setPlayerVolumeTracked(1.0);
        await _loudnessEnhancer.setTargetGain(0.0);
        await _loudnessEnhancer.setEnabled(false);
        return;
      }

      final gainDb = (_targetLoudnessDbfs - dbfs).clamp(-12.0, 4.0);
      if (gainDb < 0) {
        // Loud track: attenuate cleanly via linear player volume (zero distortion).
        final linearVol = math.pow(10.0, gainDb / 20.0).toDouble().clamp(0.15, 1.0);
        _targetLinearVolume = linearVol;
        await _loudnessEnhancer.setTargetGain(0.0);
        await _loudnessEnhancer.setEnabled(false);
        if (!_isFadingOut && !_isFadingIn) await _setPlayerVolumeTracked(linearVol);
        if (DebugTracer.instance.enabled) {
          DebugTracer.instance.log(
            'NORM',
            'track="${track.title}" dbfs=${dbfs.toStringAsFixed(1)} gain=${gainDb.toStringAsFixed(1)}dB vol=${linearVol.toStringAsFixed(2)}',
          );
        }
      } else {
        // Quiet track: gently boost via Android LoudnessEnhancer (just_audio multiplies by 1000).
        _targetLinearVolume = 1.0;
        if (!_isFadingOut && !_isFadingIn) await _setPlayerVolumeTracked(1.0);
        await _loudnessEnhancer.setTargetGain(gainDb / 10.0);
        await _loudnessEnhancer.setEnabled(gainDb > 0.1);
        if (DebugTracer.instance.enabled) {
          DebugTracer.instance.log(
            'NORM',
            'track="${track.title}" dbfs=${dbfs.toStringAsFixed(1)} boost=+${gainDb.toStringAsFixed(1)}dB',
          );
        }
      }
    } catch (e) {
      debugPrint('Normalize volume update skipped: $e');
    }
  }
  final Map<String, List<File>> _playlists = {
    'liked': [],
    'offline': [],
  };
  final Map<String, List<RadioStation>> _radioPlaylists = {
    'favourite_radios': [],
  };
  final PlaylistHandler _playlistHandler;
  final List<String> _likedTracks = [];
  final List<String> _hiddenTracks = [];
  final Set<String> _likedRadios = {};
  final List<String> _hiddenRadios = [];
  final Map<String, CustomPlaylist> _customPlaylists = {};
  static const String _likedTracksKey = 'liked_tracks';
  static const String _hiddenTracksKey = 'hidden_tracks';
  static const String _likedRadiosKey = 'liked_radios';
  static const String _hiddenRadiosKey = 'hidden_radios';
  static const String _customPlaylistsKey = 'custom_playlists';
  static const String _recentlyPlayedKey = 'recently_played_playlists';
  SharedPreferences? _prefs;  // nullable — safe before async init completes
  bool _recentlyPlayedDirty = false; // true when in-memory data needs persisting
  DateTime? _lastSaveTime;           // throttle: save at most every 10 seconds
  final SongMetadataCache _metadataCache = SongMetadataCache();

  int _playSessionId = 0;
  late ConcatenatingAudioSource _playlist;
  
  // BehaviorSubject that caches the last known valid duration.
  // Unlike a stream getter, BehaviorSubject replays the last value to new
  // subscribers immediately — so widget rebuilds after queue changes always
  // receive the correct duration without waiting for durationStream to re-emit.
  final BehaviorSubject<Duration> _durationSubject = BehaviorSubject.seeded(Duration.zero);

  // BehaviorSubject that caches the last known current media track/station.
  // Replays the current media instantly to new subscribers.
  final BehaviorSubject<MediaItem?> _currentMediaSubject = BehaviorSubject.seeded(null);

  // PublishSubject for radio playback errors — fires once per failure, no replay.
  final PublishSubject<String> _radioErrorSubject = PublishSubject<String>();

  /// Stream of user-facing radio error messages.
  /// Listen to this at the top-level scaffold to show toasts.
  Stream<String> get radioErrorStream => _radioErrorSubject.stream;

  /// Tracks whether ExoPlayer has emitted a real (file-parsed) duration for
  /// the current song. Resets when the song changes. Used to reject
  /// 180000ms tag re-emissions that occur after queue structural changes.
  bool _durationConfirmedReal = false;

  /// Tracks whether radio was actively playing, used to detect stream drops.
  bool _radioWasPlaying = false;

  /// A stable duration stream. Always emits the last known good duration;
  /// never regresses to Duration.zero or null during queue modifications.
  Stream<Duration> get stableDurationStream => _durationSubject.stream;
  
  // Dual queue system
  final List<Song> _nextUpQueue = []; // Manually added songs (higher priority)
  bool _isCustomShuffling = false; // Our custom shuffle state
  List<String> _unshuffledTrackIds = [];
  int? _pendingSkipTargetIndex;
  DateTime? _pendingSkipTimestamp;
  Timer? _notifyDebounceTimer;
  Timer? _registerPlayTimer;
  Timer? _passiveTraceTimer;
  Timer? _radioRetryTimer;
  int _radioRetryCount = 0;
  static const int _maxRadioRetries = 2;
  Duration? _traceLastPos;
  int? _traceLastIdx;

  void _scheduleNotifyListeners([Duration delay = const Duration(milliseconds: 250)]) {
    _notifyDebounceTimer?.cancel();
    _notifyDebounceTimer = Timer(delay, () {
      notifyListeners();
    });
  }
  
  // Getters for queue system
  List<Song> get nextUpQueue => List.unmodifiable(_nextUpQueue);
  int? get currentIndex => _player.currentIndex;
  
  // Custom shuffle getter (replaces just_audio's shuffle)
  bool get isShuffling => _isCustomShuffling;
  
  // Clean up played next up songs
  void _cleanupPlayedNextUpSongs() {
    if (_nextUpQueue.isEmpty) return;
    
    final currentIndex = _player.currentIndex ?? 0;
    final sequence = _player.sequence;
    if (sequence == null || sequence.isEmpty) return;
    
    // Remove songs from next up queue that have already been played
    // (songs before current index that were marked as "Next Up")
    for (int i = 0; i < currentIndex && i < sequence.length; i++) {
      final mediaItem = sequence[i].tag as MediaItem?;
      if (mediaItem?.album == 'Next Up') {
        // Find and remove this song from the next up queue
        _nextUpQueue.removeWhere((song) => song.id == mediaItem!.id);
      }
    }
  }

  AudioPlayerService(this._playlistHandler) {
    _playlist = ConcatenatingAudioSource(children: []);
    _player.setAudioSource(_playlist);

    JustAudioBackground.isLikedGetter = () {
      if (isRadioPlaying) {
        final r = _currentRadioStation;
        if (r == null) return false;
        return _likedRadios.contains(r.id);
      }
      return isLiked;
    };
    JustAudioBackground.onToggleLike = () async {
      if (isRadioPlaying) {
        final r = _currentRadioStation;
        if (r == null) return;
        if (_likedRadios.contains(r.id)) {
          removeRadioFromPlaylist('favourite_radios', r);
        } else {
          addRadioToPlaylist('favourite_radios', r);
        }
      } else {
        await toggleLike();
      }
    };

    _playlistHandler.setQueueManager(this);
    _metadataCache.initialize();
    initOfflineFiles();
    _loadLikedTracks();
    _loadRecentlyPlayed();
    _initNormalizeVolume();

    // Track active song when index changes
    // Also reset the position tracker so the new track starts accumulating from zero
    Duration lastPos = Duration.zero;
    _player.currentIndexStream.listen((index) {
      if (index != null) {
        _durationConfirmedReal = false; // New song — treat next 180000ms as tag estimate, not rejection target
        // Reset position so we don't carry over stale lastPos from previous track
        lastPos = Duration.zero;

        // Log individual song item if playing a song track (debounced so rapid
        // skipping doesn't JSON-flush SharedPreferences or rebuild listeners
        // for intermediate songs).
        final media = _player.sequence != null && index < _player.sequence!.length
            ? _player.sequence![index].tag as MediaItem?
            : null;
        if (media != null && _currentRadioStation == null) {
          _registerPlayTimer?.cancel();
          _registerPlayTimer = Timer(const Duration(milliseconds: 350), () {
            String artString = '';
            if (media.artUri != null) {
              artString = media.artUri!.scheme == 'file'
                  ? media.artUri!.toFilePath()
                  : media.artUri!.toString();
            }
            _registerSongPlay(media.id, media.title, media.artist ?? '', artString);
          });
        }

        final prevFadeIdx = _lastFadeTrackIndex;
        _lastFadeTrackIndex = index;
        _trimmedTrackIndex = null;
        _leadingTrimmedTrackIndex = null;
        _isFadingOut = false;

        _scheduleNotifyListeners();
        JustAudioBackground.refreshNotificationState();
        if (_normalizeVolumeEnabled) {
          unawaited(_applyNormalizationForCurrentTrack());
        }
        if (_trimSilenceEnabled &&
            media != null &&
            _currentRadioStation == null &&
            !media.id.startsWith('http://') &&
            !media.id.startsWith('https://')) {
          if (DebugTracer.instance.enabled) {
            final cached = _silenceBoundsCache[media.id];
            DebugTracer.instance.log(
              'TRIM',
              'track="${media.title}" enabled=true cached=${cached != null ? "lead=${cached.lead}ms,trail=${cached.trail}ms" : "unmeasured"}',
            );
          }
          unawaited(_ensureSilenceBoundsMeasured(media.id));
        } else if (DebugTracer.instance.enabled && media != null && _currentRadioStation == null) {
          DebugTracer.instance.log(
            'TRIM',
            'track="${media.title}" enabled=$_trimSilenceEnabled',
          );
        }
        final lead = (_trimSilenceEnabled && _currentRadioStation == null)
            ? leadingOffset(media?.id)
            : Duration.zero;
        if (_currentRadioStation == null && _player.playing) {
          _maybeSkipLeadingSilence(knownPosition: Duration.zero, trackIndex: index);
          _scheduleEndOfTrackTimers(knownPosition: lead);
        }
        if (_gaplessEnabled &&
            prevFadeIdx != null &&
            prevFadeIdx != index &&
            _currentRadioStation == null &&
            _player.playing) {
          // Smooth Android-style fade-in from 0.0 up to the normalized target volume.
          _fadeVolumeTo(
            _targetLinearVolume,
            const Duration(milliseconds: 600),
            from: 0.0,
            followTargetVolume: true,
          );
        } else if (!_gaplessEnabled) {
          _fadeToken++;
          unawaited(_setPlayerVolumeTracked(_targetLinearVolume).catchError((_) {}));
        }
      }
    });

    _player.shuffleModeEnabledStream.listen((enabled) {
      notifyListeners();
    });

    // Reset radio retry counter once a live stream is playing steadily again,
    // and keep end-of-track trim/fade timers synced on play/pause/ready/seek.
    _player.playerStateStream.listen((state) {
      if (_currentRadioStation != null &&
          state.playing &&
          state.processingState == ProcessingState.ready) {
        _radioWasPlaying = true;
        _radioRetryCount = 0;
        _radioRetryTimer?.cancel();
      }
      if (_currentRadioStation == null &&
          state.playing &&
          state.processingState == ProcessingState.ready) {
        _maybeSkipLeadingSilence();
        _scheduleEndOfTrackTimers();
      } else if (!state.playing ||
          state.processingState == ProcessingState.idle ||
          state.processingState == ProcessingState.completed) {
        _cancelEndOfTrackTimers();
        if (_isFadingOut) {
          _fadeToken++;
          _isFadingOut = false;
          unawaited(_setPlayerVolumeTracked(_targetLinearVolume).catchError((_) {}));
        }
      }
    });

    // Gentle auto-reconnect when a live radio stream drops mid-playback.
    _player.playbackEventStream.listen(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {
        final station = _currentRadioStation;
        if (station == null || !_radioWasPlaying) return;
        debugPrint('Radio stream error for ${station.name}: $error');
        _scheduleRadioReconnect(station);
      },
    );

    // Accumulate actual listening duration for the active song or radio station.
    // lastPos is declared above so currentIndexStream can reset it on track change.
    // KEY: we track in milliseconds internally and only advance lastPos when we
    // successfully accumulate >= 1 full second. This prevents sub-second ticks from
    // eating fractional time (the root cause of "0 mins" showing despite listening).
    _player.positionStream.listen((pos) {
      if (_player.playing) {
        // Re-sync end-of-track trim/fade timers on seek/jump or if not yet scheduled.
        if (_currentRadioStation == null) {
          final jumped = (pos - lastPos).abs().inMilliseconds > 1500;
          if (jumped || (_trimSilenceTimer == null && _fadeOutTimer == null)) {
            _scheduleEndOfTrackTimers(knownPosition: pos);
          }
        }
        if (pos > lastPos) {
          final deltaMs = (pos - lastPos).inMilliseconds;
          final deltaSeconds = deltaMs ~/ 1000; // whole seconds only

          if (deltaSeconds > 0 && deltaSeconds <= 10) {
            // We have at least 1 full second to record
            final activeMedia = currentTrack;
            final activeRadio = _currentRadioStation;
            final activeId = activeRadio != null ? activeRadio.id : activeMedia?.id;
            final activeType = activeRadio != null ? 'radio' : 'song';

            if (activeId != null && activeId.isNotEmpty) {
              int targetIdx = _recentlyPlayedItems.indexWhere((i) => i.type == activeType && i.id == activeId);

              // If item not yet in list, auto-insert with durationSeconds = 0
              if (targetIdx == -1) {
                final newTitle = activeRadio != null ? activeRadio.name : (activeMedia?.title ?? 'Unknown Track');
                final newSubtitle = activeRadio != null ? activeRadio.genre : (activeMedia?.artist ?? '');
                final newArt = activeRadio != null
                    ? activeRadio.artworkUrl
                    : (activeMedia?.artUri?.scheme == 'file'
                        ? activeMedia!.artUri!.toFilePath()
                        : (activeMedia?.artUri?.toString() ?? ''));
                _recentlyPlayedItems.insert(
                  0,
                  RecentlyPlayedItem(
                    type: activeType,
                    id: activeId,
                    title: newTitle,
                    subtitle: newSubtitle,
                    artwork: newArt,
                    timestamp: DateTime.now().millisecondsSinceEpoch,
                    radioStation: activeRadio,
                    playCount: 1,
                    durationSeconds: 0,
                  ),
                );
                targetIdx = 0;
              }

              // Accumulate whole seconds; carry over remaining ms via lastPos
              final target = _recentlyPlayedItems[targetIdx];
              _recentlyPlayedItems[targetIdx] = RecentlyPlayedItem(
                type: target.type,
                id: target.id,
                title: target.title,
                subtitle: target.subtitle,
                artwork: target.artwork,
                timestamp: target.timestamp,
                radioStation: target.radioStation,
                playCount: target.playCount,
                durationSeconds: (target.durationSeconds ?? 0) + deltaSeconds,
              );
              _saveRecentlyPlayed();
              // NOTE: notifyListeners() is intentionally NOT called here.
              // The positionStream fires every ~200ms; triggering a full Provider
              // rebuild each second causes UI jank. The recently-played counter
              // is an internal accumulator — widgets that need the updated count
              // will receive it on the next natural rebuild (e.g. track change).

              // Advance lastPos by exactly the whole seconds we consumed,
              // leaving sub-second remainder for the next tick to pick up
              lastPos = lastPos + Duration(seconds: deltaSeconds);
            } else {
              // No active track to log yet — just sync lastPos
              lastPos = pos;
            }
          } else if (deltaSeconds > 10) {
            // Big jump (seek forward) — just sync without counting
            lastPos = pos;
          }
          // If deltaSeconds == 0 (sub-second tick), do NOT advance lastPos so
          // the milliseconds accumulate until we cross a full second boundary
        } else {
          // pos <= lastPos means seek backward or reset — resync
          lastPos = pos;
        }
      } else {
        // Paused — sync lastPos so resuming picks up from exactly where we stopped
        lastPos = pos;
      }
    });

    bool? lastPlaying;
    ProcessingState? lastTerminalState;
    _player.playerStateStream.listen((state) {
      if (state.processingState == ProcessingState.idle && !state.playing) {
        if (_currentRadioStation != null) {
          _currentRadioStation = null;
          _currentMedia = null;
          _updateCurrentMediaSubject(force: true);
        }
      }

      if (DebugTracer.instance.enabled) {
        DebugTracer.instance.log(
          'PLAYER',
          'state=${state.processingState.name} playing=${state.playing} idx=${_player.currentIndex} pos=${_player.position.inMilliseconds}ms dur=${_player.duration?.inMilliseconds ?? 0}ms track="${currentTrack?.title ?? "none"}"',
        );
        if (state.playing && _currentRadioStation == null) {
          _passiveTraceTimer ??= _startPassiveStallTrace();
        } else {
          _passiveTraceTimer?.cancel();
          _passiveTraceTimer = null;
        }
      } else {
        _passiveTraceTimer?.cancel();
        _passiveTraceTimer = null;
      }

      final terminalState = (state.processingState == ProcessingState.idle ||
              state.processingState == ProcessingState.completed)
          ? state.processingState
          : null;
      if (lastPlaying != state.playing || lastTerminalState != terminalState) {
        lastPlaying = state.playing;
        lastTerminalState = terminalState;
        notifyListeners();
      }
    });

    _player.playbackEventStream.listen(
      (_) {},
      onError: (Object e, StackTrace st) {
        debugPrint('Playback stream error caught: $e');
        DebugTracer.instance.log(
          'ERROR',
          'playbackEventStream error="$e" idx=${_player.currentIndex} track="${currentTrack?.title ?? "none"}"',
        );
        if (_currentRadioStation == null && _player.hasNext) {
          _player.seekToNext().then((_) {
            if (!_player.playing) unawaited(_player.play());
          }).catchError((_) {});
          return;
        }
        _currentRadioStation = null;
        _currentMedia = null;
        _player.stop();
        _updateCurrentMediaSubject(force: true);
        notifyListeners();
      },
    );

    // Feed valid durations into the BehaviorSubject.
    // ExoPlayer emits the MediaItem tag duration (180000ms default) as a pre-estimate
    // before parsing the actual file. On queue changes (move/insert), it re-emits
    // 180000ms, overwriting the real duration. We reject those re-emissions once
    // a real (non-180000ms) duration has been confirmed for the current song.
    _player.durationStream.listen((d) {
      if (d != null && d != Duration.zero) {
        final isTagDefault = d.inMilliseconds == 180000;
        if (!isTagDefault) {
          // Real file-parsed duration — accept and mark confirmed
          _durationConfirmedReal = true;
          _durationSubject.add(d);
        } else if (!_durationConfirmedReal) {
          // Still waiting for real duration — accept tag estimate temporarily
          _durationSubject.add(d);
        }
        // else: 180000ms after a real duration → queue change artifact, silently ignored
      } else {
        // null/zero (e.g. brief during structural queue change) → hold last good value
        final current = _durationSubject.valueOrNull;
        if (current != null && current != Duration.zero) {
          _durationSubject.add(current);
        }
      }
    });

    // Listen to changes that affect the currently playing track metadata and update subject.
    // NOTE: positionStream is intentionally NOT subscribed here — position changes
    // every ~200ms but never change the MediaItem metadata. Subscribing it caused
    // _updateCurrentMediaSubject (and thus a BehaviorSubject emit) on every tick.
    _player.currentIndexStream.listen((_) => _updateCurrentMediaSubject());
    _player.sequenceStream.listen((_) => _updateCurrentMediaSubject());
    _player.durationStream.listen((_) => _updateCurrentMediaSubject());
  }

  Timer _startPassiveStallTrace() {
    _traceLastPos = _player.position;
    _traceLastIdx = _player.currentIndex;
    return Timer.periodic(const Duration(milliseconds: 1800), (timer) {
      if (!DebugTracer.instance.enabled || !_player.playing) {
        timer.cancel();
        _passiveTraceTimer = null;
        return;
      }
      final curPos = _player.position;
      final curIdx = _player.currentIndex;
      if (curIdx == _traceLastIdx && curPos == _traceLastPos) {
        DebugTracer.instance.log(
          'STALL',
          'position frozen at ${curPos.inMilliseconds}ms idx=$curIdx state=${_player.processingState.name} track="${currentTrack?.title ?? "none"}"',
        );
      }
      _traceLastPos = curPos;
      _traceLastIdx = curIdx;
    });
  }

  void _updateCurrentMediaSubject({bool force = false}) {
    final track = currentTrack;
    if (force || _currentMediaSubject.value != track) {
      _currentMediaSubject.add(track);
    }
  }
  Future<void> _loadRecentlyPlayed() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      _appDocsPath = dir.path;
    } catch (_) {}
    _prefs = await SharedPreferences.getInstance();
    final cached = _prefs!.getStringList(_recentlyPlayedKey) ?? [];
    _recentlyPlayedItems.clear();
    for (final itemJson in cached) {
      try {
        _recentlyPlayedItems.add(RecentlyPlayedItem.fromJson(jsonDecode(itemJson)));
      } catch (e) {
        debugPrint('Error loading recently played item: $e');
      }
    }
    // Flush any writes that arrived before init completed
    if (_recentlyPlayedDirty) {
      await _flushRecentlyPlayed();
    }
    notifyListeners();
  }

  Future<void> _saveRecentlyPlayed() async {
    // Mark data as dirty; actual write is throttled to avoid per-second I/O hammering
    _recentlyPlayedDirty = true;
    final now = DateTime.now();
    if (_prefs == null) return; // not yet initialized — dirty flag ensures flush after init
    if (_lastSaveTime != null && now.difference(_lastSaveTime!).inSeconds < 10) {
      return; // throttle: skip if we saved within the last 10 seconds
    }
    await _flushRecentlyPlayed();
  }

  /// Unconditionally writes current in-memory state to SharedPreferences.
  /// Call this on significant events (play count change, track start, app pause).
  Future<void> _flushRecentlyPlayed() async {
    if (_prefs == null) return;
    final encoded = _recentlyPlayedItems.map((item) => jsonEncode(item.toJson())).toList();
    await _prefs!.setStringList(_recentlyPlayedKey, encoded);
    _recentlyPlayedDirty = false;
    _lastSaveTime = DateTime.now();
  }

  String? _currentPlaylistId;
  String? _currentArtistName;
  String? get currentArtistName => _currentArtistName;

  MediaItem? _currentMedia;

  RadioStation? _currentRadioStation;
  RadioStation? get currentRadioStation => _currentRadioStation;

  AudioPlayer get player => _player;
  MediaItem? get currentMedia => _currentMedia;
  bool get isPlaying => _player.playing;
  bool _hasPlayedOnce = false;
  bool get isMiniPlayerVisible {
    if (_player.processingState == ProcessingState.idle && !_player.playing) {
      return false;
    }
    return (currentMedia ?? currentTrack) != null || _currentRadioStation != null;
  }

  // Add missing getters
  Stream<Duration?> get durationStream => _player.durationStream;
  Duration? get duration => _player.duration;

  List<MapEntry<String, List<File>>> get allPlaylists {
    final allPlaylistEntries = <MapEntry<String, List<File>>>[];
    allPlaylistEntries.addAll(_playlists.entries);
    return allPlaylistEntries;
  }

  int get activeQueueIndex => _player.currentIndex ?? 0;

  // Get current track metadata
  MediaItem? get currentTrack {
    final sequence = player.sequence;
    if (sequence == null || sequence.isEmpty) {
      if (_currentMedia != null) {
        final activeDur = player.duration ?? _currentMedia!.duration;
        if (activeDur != null && activeDur != Duration.zero) {
          return _currentMedia!.copyWith(duration: activeDur);
        }
      }
      return _currentMedia;
    }

    final currentIndex = player.currentIndex;
    if (currentIndex == null || currentIndex < 0 || currentIndex >= sequence.length) {
      if (_currentMedia != null) {
        final activeDur = player.duration ?? _currentMedia!.duration;
        if (activeDur != null && activeDur != Duration.zero) {
          return _currentMedia!.copyWith(duration: activeDur);
        }
      }
      return _currentMedia;
    }

    return trackAtIndex(currentIndex) ?? _currentMedia;
  }

  /// Resolve the metadata-cache-enriched [MediaItem] at [index] in the active
  /// player sequence so UI artwork, titles, and audio share one source of truth.
  MediaItem? trackAtIndex(int index) {
    final sequence = player.sequence;
    if (sequence == null || index < 0 || index >= sequence.length) {
      return null;
    }
    final item = sequence[index].tag as MediaItem?;
    if (item == null) return null;

    // Cross-reference with metadata cache for any edited tags
    final cached = _metadataCache.getMetadata(item.id);
    var displayItem = item;
    if (cached != null) {
      final cachedTitle = cached['title'] as String?;
      final cachedArtist = cached['artist'] as String?;
      final cachedAlbum = cached['album'] as String?;
      final cachedAlbumArt = cached['albumArt'] as String?;

      Uri? artUri;
      if (cachedAlbumArt != null && cachedAlbumArt.isNotEmpty) {
        if (cachedAlbumArt.startsWith('http://') || cachedAlbumArt.startsWith('https://')) {
          artUri = Uri.parse(cachedAlbumArt);
        } else {
          final artFile = File(cachedAlbumArt);
          if (artFile.existsSync()) {
            artUri = Uri.file(cachedAlbumArt);
          }
        }
      }
      displayItem = item.copyWith(
        title: cachedTitle ?? item.title,
        artist: cachedArtist ?? item.artist,
        album: (cachedAlbum != null && cachedAlbum.isNotEmpty) ? cachedAlbum : item.album,
        artUri: artUri ?? item.artUri,
      );
    }

    // Only apply player.duration when [index] is the actually loaded track.
    if (index == player.currentIndex) {
      final itemDurationMs = displayItem.duration?.inMilliseconds ?? 0;
      final needsOverride = itemDurationMs == 0 || itemDurationMs == 180000;
      final activeDuration = needsOverride ? (player.duration ?? displayItem.duration) : (displayItem.duration ?? player.duration);
      if (activeDuration != null && activeDuration != Duration.zero) {
        return displayItem.copyWith(duration: activeDuration);
      }
    }
    return displayItem;
  }

  // Check if current track is liked
  bool get isLiked {
    final current = currentTrack;
    if (current == null) return false;
    final type = getCurrentMediaType();
    if (type != 'song') return false;
    return _likedTracks.contains(current.id);
  }

  /// Check if any file path is in the liked playlist.
  bool isFileLiked(String path) => _likedTracks.contains(path);


  Future<void> initOfflineFiles() async {
    try {
      final storageService = StorageService();
      final entities = await storageService.getAudioFiles();
      
      _prefs = await SharedPreferences.getInstance();
      final hiddenList = _prefs!.getStringList(_hiddenTracksKey) ?? [];
      _hiddenTracks.clear();
      _hiddenTracks.addAll(hiddenList);

      final files = entities
          .whereType<File>()
          .where((file) => !_hiddenTracks.contains(file.path))
          .toList();
      
      // Pre-fetch modification times asynchronously once per file instead of
      // calling statSync() O(N log N) times inside List.sort on the UI thread.
      final modifiedTimes = <String, DateTime>{};
      await Future.wait(
        files.map((file) async {
          try {
            final stat = await file.stat();
            modifiedTimes[file.path] = stat.modified;
          } catch (_) {
            modifiedTimes[file.path] = DateTime.fromMillisecondsSinceEpoch(0);
          }
        }),
      );
      files.sort((a, b) {
        final modA = modifiedTimes[a.path];
        final modB = modifiedTimes[b.path];
        if (modA == null || modB == null) return 0;
        return modB.compareTo(modA);
      });
      
      _playlists['offline'] = files;
      notifyListeners();
      _hydrateFilesInBackground(files);
    } catch (e) {
      debugPrint('Error loading offline files: $e');
    }
  }

  Future<void> _hydrateFilesInBackground(List<File> files) async {
    try {
      final count = await _metadataCache.hydrateMissingFromFiles(files);
      if (count > 0) {
        notifyListeners();
      }
    } catch (_) {}
  }

  Future<void> _loadLikedTracks() async {
    _prefs = await SharedPreferences.getInstance();
    final likedTracks = _prefs!.getStringList(_likedTracksKey) ?? [];
    _likedTracks.clear();
    final validLikedTracks = likedTracks.where((path) {
      final lower = path.toLowerCase();
      return !lower.endsWith('.jpg') && !lower.endsWith('.jpeg') && !lower.endsWith('.png') && !lower.endsWith('.webp');
    }).toList();
    _likedTracks.addAll(validLikedTracks);
    _playlists['liked'] = validLikedTracks.map((path) => File(path)).toList();

    final hiddenTracks = _prefs!.getStringList(_hiddenTracksKey) ?? [];
    _hiddenTracks.clear();
    _hiddenTracks.addAll(hiddenTracks);

    final hiddenRadios = _prefs!.getStringList(_hiddenRadiosKey) ?? [];
    _hiddenRadios.clear();
    _hiddenRadios.addAll(hiddenRadios);

    // Load liked radios (persisted as JSON)
    final likedRadiosJson = _prefs!.getStringList(_likedRadiosKey) ?? [];
    _radioPlaylists['favourite_radios'] = likedRadiosJson
        .map((jsonStr) {
          try {
            return RadioStation.fromJson(Map<String, dynamic>.from(
              jsonDecode(jsonStr),
            ));
          } catch (_) {
            return null;
          }
        })
        .whereType<RadioStation>()
        .toList();
    
    // Update liked radios set
    _likedRadios.clear();
    _likedRadios.addAll(_radioPlaylists['favourite_radios']?.map((r) => r.id) ?? []);
    
    // Load custom playlists
    await _loadCustomPlaylists();
    
    notifyListeners();
  }


  Future<void> _saveLikedTracks() async {
    await _prefs!.setStringList(_likedTracksKey, _likedTracks);
  }

  Future<void> _saveLikedRadios() async {
    // Save as JSON
    final radios = _radioPlaylists['favourite_radios'] ?? [];
    final jsonList = radios.map((r) => jsonEncode(r.toJson())).toList();
    await _prefs!.setStringList(_likedRadiosKey, jsonList);
  }
  // RadioStation playlist logic
  List<RadioStation> getPlaylistRadios(String playlistId) {
    if (playlistId == 'all_radios') {
      // Return the global list of all radios excluding hidden ones
      return allRadios.where((r) => !_hiddenRadios.contains(r.id)).toList();
    }
    final list = _radioPlaylists[playlistId] ?? [];
    return list.where((r) => !_hiddenRadios.contains(r.id)).toList();
  }

  void hideRadioStation(RadioStation station) async {
    if (!_hiddenRadios.contains(station.id)) {
      _hiddenRadios.add(station.id);
      await _prefs!.setStringList(_hiddenRadiosKey, _hiddenRadios);
      // Remove from favorites if hidden
      removeRadioFromPlaylist('favourite_radios', station);
      notifyListeners();
    }
  }

  void unhideRadioStation(RadioStation station) async {
    if (_hiddenRadios.remove(station.id)) {
      await _prefs!.setStringList(_hiddenRadiosKey, _hiddenRadios);
      notifyListeners();
    }
  }

  bool isRadioHidden(String stationId) {
    return _hiddenRadios.contains(stationId);
  }

  void addRadioToPlaylist(String playlistId, RadioStation station) {
    debugPrint('Adding radio ${station.name} (${station.id}) to playlist $playlistId');
    final radios = _radioPlaylists.putIfAbsent(playlistId, () => []);
    if (!radios.any((r) => r.id == station.id)) {
      radios.add(station);
      _likedRadios.add(station.id);
      debugPrint('Radio added successfully. Total favourite radios: ${radios.length}');
      _saveLikedRadios();
      notifyListeners();
      JustAudioBackground.refreshNotificationState();
    } else {
      debugPrint('Radio already exists in playlist');
    }
  }

  void removeRadioFromPlaylist(String playlistId, RadioStation station) {
    debugPrint('Removing radio ${station.name} (${station.id}) from playlist $playlistId');
    final radios = _radioPlaylists[playlistId];
    if (radios != null) {
      radios.removeWhere((r) => r.id == station.id);
      _likedRadios.remove(station.id);
      debugPrint('Radio removed successfully. Total favourite radios: ${radios.length}');
      _saveLikedRadios();
      notifyListeners();
      JustAudioBackground.refreshNotificationState();
    }
  }

  bool isRadioLiked(RadioStation station) {
    return _likedRadios.contains(station.id);
  }

  // Toggle like status for current track
  /// Toggle liked state for any file by path (not just currently playing).
  Future<void> toggleLikeFile(String path) async {
    final lower = path.toLowerCase();
    if (lower.endsWith('.jpg') || lower.endsWith('.jpeg') || lower.endsWith('.png') || lower.endsWith('.webp')) {
      return;
    }
    if (_likedTracks.contains(path)) {
      _likedTracks.remove(path);
      _playlists['liked']?.removeWhere((f) => f.path == path);
    } else {
      _likedTracks.insert(0, path);
      _playlists['liked']?.insert(0, File(path));
    }
    await _saveLikedTracks();
    notifyListeners();
    JustAudioBackground.refreshNotificationState();
  }

  Future<void> toggleLike() async {
    final current = currentTrack;
    if (current == null) return;
    final type = getCurrentMediaType();
    if (type != 'song') {
      // Only handle songs here
      return;
    }
    // Song logic only
    final currentFile = File(current.id);
    if (isLiked) {
      _likedTracks.remove(current.id);
      _playlists['liked']?.removeWhere((file) => file.path == current.id);
    } else {
      if (!(_playlists['liked']?.any((file) => file.path == current.id) ?? false)) {
        _likedTracks.insert(0, current.id); // Insert at start for stack order
        _playlists['liked']?.insert(0, currentFile); // Insert at start for stack order
      }
    }
    await _saveLikedTracks();
    notifyListeners();
    JustAudioBackground.refreshNotificationState();
  }

  Future<void> initialize() async {
    try {
      await _player.setVolume(1.0);
      _setupPlayerListeners();
      _playlistHandler.initializePlaylists();
      notifyListeners();
    } catch (e) {
      debugPrint('Error initializing: $e');
      rethrow;
    }
  }

  void _setupPlayerListeners() {
    _player.playbackEventStream.listen((event) {
      if (event.processingState == ProcessingState.completed) {
        // Only pause+seek when the entire queue is done (last item) and
        // loop mode is off.
        final index = _player.currentIndex ?? 0;
        final length = _player.sequence?.length ?? 1;
        final isLastTrack = (index >= length - 1);
        if (isLastTrack && _player.loopMode == LoopMode.off) {
          _player.pause();
          _player.seek(Duration.zero, index: 0);
        }
      }
    });

    _player.sequenceStateStream.listen((state) {
      if (state?.currentSource?.tag != null) {
        final tag = state!.currentSource!.tag as MediaItem;
        _currentMedia = tag;
        _updateCurrentMediaSubject();

        // Only clear _currentRadioStation if the album is not 'Radio'
        if (_currentMedia?.album != 'Radio') {
          _currentRadioStation = null;
        }
        _cleanupPlayedNextUpSongs();
        _scheduleNotifyListeners();
        JustAudioBackground.refreshNotificationState();
        if (_normalizeVolumeEnabled) {
          unawaited(_applyNormalizationForCurrentTrack());
        }
      }
    });
  }

  AudioSource _buildAudioSource(String path, MediaItem tag) {
    final trimmedPath = path.trim();
    if (trimmedPath.startsWith('http://') || trimmedPath.startsWith('https://')) {
      return AudioSource.uri(Uri.parse(trimmedPath), tag: tag);
    }
    return AudioSource.file(trimmedPath, tag: tag);
  }

  Future<void> playFile(File file) async {
    try {
      // Clear radio station when playing a song
      _currentRadioStation = null;
      _isCustomShuffling = false;
      
      final name = file.path.split('/').last;
      final title = name.replaceAll(RegExp(r'\.(mp3|m4a|wav|aac|flac)$'), '');
      final isRemote = file.path.startsWith('http://') || file.path.startsWith('https://');
      
      final audioSource = _buildAudioSource(
        file.path,
        MediaItem(
          id: file.path, // Use file path as ID for consistent like tracking
          title: title,
          album: isRemote ? 'Network Stream' : 'Local Music',
        ),
      );

      await _player.setAudioSource(audioSource, initialPosition: Duration.zero);
      // Wait for duration to be loaded
      await _player.load();
      notifyListeners();
      unawaited(_player.play());
    } catch (e) {
      debugPrint('Error playing file: $e');
    }
  }

  Future<void> seekToPosition(Duration position) async {
    try {
      await _player.seek(position);
    } catch (e) {
      debugPrint('Error seeking: $e');
    }
  }

  // Add missing methods
  Future<void> loadOfflineFiles(List<File> files) async {
    final filtered = files.where((f) => !_hiddenTracks.contains(f.path)).toList();
    // Sort files by modification time (recently added first)
    final sortedFiles = List<File>.from(filtered);
    sortedFiles.sort((a, b) {
      try {
        return b.statSync().modified.compareTo(a.statSync().modified);
      } catch (e) {
        // If we can't get modification time, maintain original order
        return 0;
      }
    });
    
    _playlists['offline'] = sortedFiles;
    _hydrateFilesInBackground(sortedFiles);
    if (_normalizeVolumeEnabled) {
      unawaited(_prescanLoudnessInBackground(sortedFiles));
    }
    if (_trimSilenceEnabled) {
      unawaited(_prescanSilenceBoundsInBackground(sortedFiles));
    }
    
    // If currently playing offline, update the queue
    if (_currentPlaylistId == 'offline') {
      final songsList = sortedFiles.map((file) => _metadataCache.createSongFromFile(file)).toList();
      _playlistHandler.updateQueue(songsList, playlistContext: 'offline');
    }
    
    notifyListeners();
  }

  List<File> getPlaylistSongs(String playlistId) {
    return _playlists[playlistId] ?? [];
  }

  String _normalizeArtistToken(String raw) {
    var cleaned = raw.trim();
    cleaned = cleaned.replaceAll(
      RegExp(r'\s*[\(\[]\s*(?:official\s+)?(?:lyric\s+|music\s+)?(?:video|audio|visualizer)\s*[\)\]]', caseSensitive: false),
      '',
    ).trim();
    cleaned = cleaned.replaceAll(
      RegExp(r'\b(?:official\s+)?(?:lyric\s+|music\s+)?(?:video|audio|visualizer)\b', caseSensitive: false),
      '',
    ).trim();
    cleaned = cleaned.replaceAll(
      RegExp(r'^[\s\(\[\{]+|[\s\)\]\}\.,;:!]+$'),
      '',
    );
    cleaned = cleaned.replaceAll(RegExp(r'[\)\]\}]?\s*\[.*|[\)\]\}]?\s*\(.*'), '');
    cleaned = cleaned.replaceAll(RegExp(r'\s*\(.*?\) $'), '');
    cleaned = cleaned.replaceAll(RegExp(r'\s*\[.*?\] $'), '');
    cleaned = cleaned.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (cleaned.isEmpty || cleaned.toLowerCase() == 'unknown artist') {
      return '';
    }
    return cleaned;
  }

  List<String> _splitCompoundArtists(String rawArtist) {
    return ArtistUtils.splitArtists(rawArtist)
        .map(_normalizeArtistToken)
        .where((a) => a.isNotEmpty)
        .toList();
  }

  List<String> _extractFeaturedArtistsFromTitle(String title) {
    final featured = <String>[];
    final bracketedFeat = RegExp(
      r'\((?:feat\.?|ft\.?)\s+([^\)]+)\)|\[(?:feat\.?|ft\.?)\s+([^\]]+)\]',
      caseSensitive: false,
    );
    for (final match in bracketedFeat.allMatches(title)) {
      final names = (match.group(1) ?? match.group(2) ?? '').trim();
      if (names.isEmpty) continue;
      featured.addAll(_splitCompoundArtists(names));
    }
    final inlineFeat = RegExp(r'\b(?:feat\.?|ft\.?)\s+(.+)$', caseSensitive: false)
        .firstMatch(title)
        ?.group(1)
        ?.trim();
    if (inlineFeat != null && inlineFeat.isNotEmpty) {
      featured.addAll(_splitCompoundArtists(inlineFeat));
    }
    final unique = <String, String>{};
    for (final name in featured) {
      final normalized = _normalizeArtistToken(name);
      if (normalized.isEmpty) continue;
      unique.putIfAbsent(normalized.toLowerCase(), () => normalized);
    }
    return unique.values.toList();
  }

  List<File> getSongsByArtist(String artistName) {
    final audioFiles = getPlaylistSongs('offline');
    final result = <File>[];
    final targetTokens = _splitCompoundArtists(artistName).map((s) => s.toLowerCase()).toSet();
    if (targetTokens.isEmpty) return [];

    for (var file in audioFiles) {
      final song = _metadataCache.createSongFromFile(file);
      final rawArtist = song.artist;
      if (rawArtist == 'Unknown Artist' || rawArtist.isEmpty) continue;

      final songArtists = [
        ..._splitCompoundArtists(rawArtist),
        ..._extractFeaturedArtistsFromTitle(song.title),
      ].map((s) => s.toLowerCase()).toSet();

      if (songArtists.intersection(targetTokens).isNotEmpty) {
        result.add(file);
      }
    }
    return result;
  }

  String? _appDocsPath;

  String? getArtistArtwork(String artistName) {
    if (_appDocsPath != null) {
      final safeName = artistName.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_');
      for (final ext in ['jpg', 'png', 'jpeg', 'webp']) {
        final path = '$_appDocsPath/artist_img_$safeName.$ext';
        if (File(path).existsSync()) {
          return path;
        }
      }
    }

    final songs = getSongsByArtist(artistName);
    for (var file in songs) {
      final song = _metadataCache.createSongFromFile(file);
      if (song.albumArt.isNotEmpty) {
        if (song.albumArt.startsWith('http') || File(song.albumArt).existsSync()) {
          return song.albumArt;
        }
      }
    }
    return null;
  }

  Future<void> playPlaylist(String playlistId) async {
    final songs = _playlists[playlistId];
    if (songs == null || songs.isEmpty) return;
    await _playPlaylistFiles(playlistId, songs, shuffled: false);
  }

  /// Shuffles all tracks in [playlistId] before starting playback so the first
  /// song and full queue are genuinely randomized.
  Future<void> playPlaylistShuffled(String playlistId) async {
    final songs = _playlists[playlistId];
    if (songs == null || songs.isEmpty) return;
    _unshuffledTrackIds = songs.map((f) => f.path).toList();
    final shuffledSongs = List<File>.from(songs)..shuffle();
    await _playPlaylistFiles(playlistId, shuffledSongs, shuffled: true);
  }

  Future<void> _playPlaylistFiles(
    String playlistId,
    List<File> songs, {
    required bool shuffled,
  }) async {
    // Clear radio station when playing a playlist
    _currentRadioStation = null;
    _currentArtistName = null;
    _currentPlaylistId = playlistId;
    _isCustomShuffling = shuffled;
    if (!shuffled) {
      _unshuffledTrackIds = songs.map((f) => f.path).toList();
    }

    try {
      final songsList =
          songs.map((file) => _metadataCache.createSongFromFile(file)).toList();
      _playlistHandler.updateQueue(songsList, playlistContext: playlistId);

      _playlist = ConcatenatingAudioSource(
        children: songsList.map((song) {
          return _buildAudioSource(
            song.filePath,
            MediaItem(
              id: song.id,
              title: song.title,
              artist: song.artist,
              album: playlistId,
              artUri: song.albumArt.isNotEmpty
                  ? (song.albumArt.startsWith('http')
                      ? Uri.parse(song.albumArt)
                      : Uri.file(song.albumArt))
                  : null,
              duration: song.duration,
            ),
          );
        }).toList(),
      );

      // Native shuffle stays off; queue order is already set.
      await _player.setShuffleModeEnabled(false);
      notifyListeners();
      await _player.setAudioSource(_playlist,
          initialIndex: 0, initialPosition: Duration.zero);
      addRecentlyPlayedPlaylist(playlistId);
      notifyListeners();
      unawaited(_player.play());
    } catch (e) {
      debugPrint('Error playing playlist: $e');
    }
  }

  Future<void> playFilteredPlaylist(
    String playlistId,
    List<File> filteredSongs, {
    int initialIndex = 0,
    bool shuffled = false,
    List<File>? unshuffledOrder,
  }) async {
    if (filteredSongs.isEmpty) return;
    
    try {
      // Clear radio station when playing a playlist
      _currentRadioStation = null;
      _currentPlaylistId = playlistId;
      _isCustomShuffling = shuffled;
      if (unshuffledOrder != null) {
        _unshuffledTrackIds = unshuffledOrder.map((f) => f.path).toList();
      } else if (!shuffled) {
        _unshuffledTrackIds = filteredSongs.map((f) => f.path).toList();
      }

      final songsList = filteredSongs.map((f) => _metadataCache.createSongFromFile(f)).toList();
      _playlistHandler.updateQueue(songsList, playlistContext: playlistId);
      
      _playlist = ConcatenatingAudioSource(
        children: songsList.map((song) {
          final isRemote = song.filePath.startsWith('http://') || song.filePath.startsWith('https://');
          return _buildAudioSource(
            song.filePath,
            MediaItem(
              id: song.id,
              title: song.title,
              artist: song.artist,
              album: playlistId,
              artUri: song.albumArt.isNotEmpty
                  ? (song.albumArt.startsWith('http') ? Uri.parse(song.albumArt) : Uri.file(song.albumArt))
                  : null,
              duration: song.duration,
            ),
          );
        }).toList(),
      );

      // Ensure shuffle is disabled when playing playlist in order
      await _player.setShuffleModeEnabled(false);
      await _player.setAudioSource(_playlist, initialIndex: initialIndex, initialPosition: Duration.zero);
      addRecentlyPlayedPlaylist(playlistId);
      notifyListeners();
      unawaited(_player.play());
    } catch (e) {
      debugPrint('Error playing filtered playlist: $e');
    }
  }

  Future<void> playFiles(
    List<File> files, {
    String? artistName,
    bool shuffled = false,
    List<File>? unshuffledOrder,
  }) async {
    if (files.isEmpty) return;
    try {
      // Clear radio station when playing files
      _currentRadioStation = null;
      _currentArtistName = artistName;
      _isCustomShuffling = shuffled;
      if (unshuffledOrder != null) {
        _unshuffledTrackIds = unshuffledOrder.map((f) => f.path).toList();
      } else if (!shuffled) {
        _unshuffledTrackIds = files.map((f) => f.path).toList();
      }
      if (artistName != null) {
        _currentPlaylistId = 'artist-$artistName';
        addRecentlyPlayedPlaylist(_currentPlaylistId!, songCount: files.length, titleOverride: artistName);
      } else {
        _currentPlaylistId = 'offline';
      }

      final songsList = files.map((f) => _metadataCache.createSongFromFile(f)).toList();
      _playlistHandler.updateQueue(songsList, playlistContext: _currentPlaylistId);

      final playlist = ConcatenatingAudioSource(
        children: songsList.map((song) {
          final isRemote = song.filePath.startsWith('http://') || song.filePath.startsWith('https://');
          return _buildAudioSource(
            song.filePath,
            MediaItem(
              id: song.id,
              title: song.title,
              artist: song.artist,
              album: song.album,
              artUri: song.albumArt.isNotEmpty
                  ? (song.albumArt.startsWith('http') ? Uri.parse(song.albumArt) : Uri.file(song.albumArt))
                  : null,
              duration: song.duration,
            ),
          );
        }).toList(),
      );

      await _player.setAudioSource(playlist, initialPosition: Duration.zero);
      await _player.play();
      notifyListeners();
    } catch (e) {
      debugPrint('Error playing files: $e');
    }
  }

  Future<void> playPause() async {
    if (player.playing) {
      await player.pause();
    } else {
      await player.play();
    }
    notifyListeners();
  }

  Future<void> seekTo(Duration position) async {
    try {
      if (_player.duration != null) {
        await _player.seek(position);
        notifyListeners();
      }
    } catch (e) {
      debugPrint('Error seeking: $e');
    }
  }

  Future<void> skipToNext() {
    if (DebugTracer.instance.enabled) {
      DebugTracer.instance.log('SKIP', 'skipToNext from idx=${_player.currentIndex}');
    }
    return _player.seekToNext();
  }

  Future<void> skipToPrevious() async {
    if (DebugTracer.instance.enabled) {
      DebugTracer.instance.log(
        'SKIP',
        'skipToPrevious from idx=${_player.currentIndex} pos=${_player.position.inMilliseconds}ms',
      );
    }
    if (_player.position.inSeconds > 3 || !_player.hasPrevious) {
      await _player.seek(leadingOffset());
    } else {
      await _player.seekToPrevious();
    }
  }

  Future<void> skipBy(int offset) async {
    final seq = _player.sequence;
    if (seq == null || seq.isEmpty || offset == 0) return;
    final len = seq.length;
    final loopMode = _player.loopMode;
    if (loopMode == LoopMode.one) {
      if (DebugTracer.instance.enabled) {
        DebugTracer.instance.log('SKIP', 'skipBy($offset) loopOne -> restart');
      }
      await _player.seek(leadingOffset());
      return;
    }

    final now = DateTime.now();
    final hasRecentPending = _pendingSkipTargetIndex != null &&
        _pendingSkipTimestamp != null &&
        now.difference(_pendingSkipTimestamp!).inMilliseconds < 600;
    final baseIndex = hasRecentPending
        ? _pendingSkipTargetIndex!
        : (_player.currentIndex ?? 0);

    int target = baseIndex + offset;
    if (loopMode == LoopMode.all) {
      target = (target % len + len) % len;
    } else {
      target = target.clamp(0, len - 1);
    }

    _pendingSkipTargetIndex = target;
    _pendingSkipTimestamp = now;
    if (DebugTracer.instance.enabled) {
      DebugTracer.instance.log(
        'SKIP',
        'skipBy($offset) base=$baseIndex -> target=$target',
      );
    }
    await _player.seek(Duration.zero, index: target);
  }

  Future<void> playQueueItem(int index) async {
    try {
      if (index >= 0 && index < _playlist.length) {
        await _player.seek(Duration.zero, index: index);
        if (!_player.playing) {
          unawaited(_player.play());
        }
      }
    } catch (e) {
      debugPrint('Error playing queue item: $e');
    }
  }

  Future<void> playFileInContext(File file, List<File> playlistFiles, {String? artistName}) async {
    if (playlistFiles.isEmpty) return;
    
    // Update context even if currentTrack is already active
    _currentArtistName = artistName;
    if (artistName != null) {
      _currentPlaylistId = 'artist-$artistName';
    }

    if (currentTrack?.id == file.path) {
      await _player.seek(Duration.zero);
      if (!_player.playing) {
        await _player.play();
      }
      notifyListeners();
      return;
    }

    final currentSessionId = ++_playSessionId;
    _isCustomShuffling = false;
    _unshuffledTrackIds = playlistFiles.map((f) => f.path).toList();
    try {
      // Cleanly stop and reset player to terminate any pending operations
      await _player.stop();
      if (_playSessionId != currentSessionId) return;

      // Clear radio station when playing songs
      _currentRadioStation = null;
      _currentArtistName = artistName;
      
      if (artistName != null) {
        _currentPlaylistId = 'artist-$artistName';
        addRecentlyPlayedPlaylist(_currentPlaylistId!, songCount: playlistFiles.length, titleOverride: artistName);
      } else {
        _currentPlaylistId = null;
        // Set current playlist by comparing contents exactly
        for (var entry in _playlists.entries) {
          if (listEquals(entry.value, playlistFiles)) {
            _currentPlaylistId = entry.key;
            addRecentlyPlayedPlaylist(_currentPlaylistId!, songCount: playlistFiles.length);
            break;
          }
        }
        // If playlist not found, assume it's the offline playlist
        _currentPlaylistId ??= 'offline';
      }

      final songsList = playlistFiles.map((f) => _metadataCache.createSongFromFile(f)).toList();
      _playlistHandler.updateQueue(songsList, playlistContext: _currentPlaylistId);
      
      _playlist = ConcatenatingAudioSource(
        children: songsList.map((song) {
          final isRemote = song.filePath.startsWith('http://') || song.filePath.startsWith('https://');
          return _buildAudioSource(
            song.filePath,
            MediaItem(
              id: song.id,
              title: song.title,
              artist: song.artist,
              album: isRemote ? 'Network Stream' : _currentPlaylistId,
              artUri: song.albumArt.isNotEmpty
                  ? (song.albumArt.startsWith('http://') || song.albumArt.startsWith('https://') ? Uri.parse(song.albumArt) : Uri.file(song.albumArt))
                  : null,
              duration: song.duration,
            ),
          );
        }).toList(),
      );

      final selectedIndex = playlistFiles.indexWhere((f) => f.path == file.path);
      // Ensure shuffle is disabled when playing from playlist
      await _player.setShuffleModeEnabled(false);
      if (_playSessionId != currentSessionId) return;

      await _player.setAudioSource(_playlist, initialIndex: selectedIndex, initialPosition: Duration.zero);
      if (_playSessionId != currentSessionId) return;

      notifyListeners();
      unawaited(_player.play());
    } catch (e) {
      if (_playSessionId == currentSessionId) {
        debugPrint('Error playing file in context: $e');
      }
    }
  }

  Future<void> playFileInContextWithPlaylistId(File file, List<File> playlistFiles, String playlistId) async {
    if (playlistFiles.isEmpty) return;
 
    // If the clicked song is already the active track, just seek to beginning and play
    if (currentTrack?.id == file.path) {
      await _player.seek(Duration.zero);
      if (!_player.playing) {
        await _player.play();
      }
      return;
    }
 
    final currentSessionId = ++_playSessionId;
    _isCustomShuffling = false;
    _unshuffledTrackIds = playlistFiles.map((f) => f.path).toList();
    try {
      // Cleanly stop and reset player to terminate any pending operations
      await _player.stop();
      if (_playSessionId != currentSessionId) return;

      // Clear radio station when playing songs
      _currentRadioStation = null;
      _currentArtistName = null;
      _currentPlaylistId = playlistId;
      addRecentlyPlayedPlaylist(_currentPlaylistId!);

      final songsList = playlistFiles.map((f) => _metadataCache.createSongFromFile(f)).toList();
      _playlistHandler.updateQueue(songsList, playlistContext: _currentPlaylistId);
      
      _playlist = ConcatenatingAudioSource(
        children: songsList.map((song) {
          final isRemote = song.filePath.startsWith('http://') || song.filePath.startsWith('https://');
          return _buildAudioSource(
            song.filePath,
            MediaItem(
              id: song.id,
              title: song.title,
              artist: song.artist,
              album: _currentPlaylistId,
              artUri: song.albumArt.isNotEmpty
                  ? (song.albumArt.startsWith('http://') || song.albumArt.startsWith('https://') ? Uri.parse(song.albumArt) : Uri.file(song.albumArt))
                  : null,
              duration: song.duration,
            ),
          );
        }).toList(),
      );

      final selectedIndex = playlistFiles.indexWhere((f) => f.path == file.path);
      // Ensure shuffle is disabled when playing from playlist
      await _player.setShuffleModeEnabled(false);
      if (_playSessionId != currentSessionId) return;

      await _player.setAudioSource(_playlist, initialIndex: selectedIndex, initialPosition: Duration.zero);
      if (_playSessionId != currentSessionId) return;

      notifyListeners();
      unawaited(_player.play());
    } catch (e) {
      if (_playSessionId == currentSessionId) {
        debugPrint('Error playing file in context: $e');
      }
    }
  }

  @override
  Future<void> removeFromQueue(int index) async {
    try {
      // Remove from the concatenated source
      await _playlist.removeAt(index);
      
      // Also remove from next up queue if it's a manually added song
      final currentIndex = _player.currentIndex ?? 0;
      if (index > currentIndex && index <= currentIndex + _nextUpQueue.length) {
        final nextUpIndex = index - currentIndex - 1;
        if (nextUpIndex >= 0 && nextUpIndex < _nextUpQueue.length) {
          _nextUpQueue.removeAt(nextUpIndex);
        }
      }
      
      notifyListeners();
    } catch (e) {
      debugPrint('Error removing from queue: $e');
    }
  }

  @override
  Future<void> addToQueue(Song song) async {
    try {
      final audioSource = _buildAudioSource(
        song.filePath,
        MediaItem(
          id: song.id,
          title: song.title,
          artist: song.artist,
          album: 'Next Up', // Special marker for manually added songs
          artUri: song.albumArt.isNotEmpty
              ? (song.albumArt.startsWith('http') ? Uri.parse(song.albumArt) : Uri.file(song.albumArt))
              : null,
          duration: song.duration,
        ),
      );

      if (_currentRadioStation != null) {
        // If a radio station was active, stop it, clear the queue, and start playing the queued song immediately
        _radioRetryTimer?.cancel();
        _radioRetryCount = 0;
        _radioWasPlaying = false;
        await _player.stop();
        _currentRadioStation = null;
        _isCustomShuffling = false;
        _unshuffledTrackIds.clear();
        _nextUpQueue.clear();

        _playlist = ConcatenatingAudioSource(children: [audioSource]);
        await _player.setAudioSource(
          _playlist,
          initialIndex: 0,
          initialPosition: Duration.zero,
        );
        await _player.play();
        notifyListeners();
        JustAudioBackground.refreshNotificationState();
        return;
      }

      // Standard queue insertion
      // Safety net: ensure _playlist is the active ConcatenatingAudioSource on _player.
      if (_player.audioSource != _playlist) {
        final existing = _player.sequence
                ?.map((s) => s)
                .toList() ??
            <IndexedAudioSource>[];
        _playlist = ConcatenatingAudioSource(children: existing);
        await _player.setAudioSource(
          _playlist,
          initialIndex: (_player.currentIndex ?? 0).clamp(
            0,
            existing.isEmpty ? 0 : existing.length - 1,
          ),
          initialPosition: _player.position,
        );
      }

      _nextUpQueue.add(song);

      // Get current index to insert after current song
      final currentIndex = _player.currentIndex ?? 0;
      final insertIndex = currentIndex + 1;
      final clampedInsertIndex = insertIndex.clamp(0, _playlist.length);

      // Insert the song right after the current song in the audio player
      await _playlist.insert(clampedInsertIndex, audioSource);

      notifyListeners();
    } catch (e) {
      debugPrint('Error adding to queue: $e');
    }
  }

  /// Get a [Song] model from a local [File] using the metadata cache
  Song getSongFromFile(File file) {
    return _metadataCache.createSongFromFile(file);
  }

  /// Add a list of songs to the end of the queue
  Future<void> addSongsToQueue(List<Song> songs) async {
    for (final song in songs) {
      await addToQueue(song);
    }
  }

  /// Insert a list of songs to play next in the queue
  Future<void> insertSongsNext(List<Song> songs) async {
    int insertIndex = (_player.currentIndex ?? 0) + 1;
    for (final song in songs) {
      await insertAtQueue(song, insertIndex, isNextUp: true);
      insertIndex++;
    }
  }

  @override
  Future<void> insertAtQueue(Song song, int index, {bool isNextUp = true}) async {
    try {
      final audioSource = _buildAudioSource(
        song.filePath,
        MediaItem(
          id: song.id,
          title: song.title,
          artist: song.artist,
          album: isNextUp ? 'Next Up' : '', // Tag as Next Up only if requested
          artUri: song.albumArt.isNotEmpty
              ? (song.albumArt.startsWith('http') ? Uri.parse(song.albumArt) : Uri.file(song.albumArt))
              : null,
          duration: song.duration,
        ),
      );

      if (_currentRadioStation != null) {
        // If a radio station was active, stop it, clear the queue, and start playing the queued song immediately
        _radioRetryTimer?.cancel();
        _radioRetryCount = 0;
        _radioWasPlaying = false;
        await _player.stop();
        _currentRadioStation = null;
        _isCustomShuffling = false;
        _unshuffledTrackIds.clear();
        _nextUpQueue.clear();

        _playlist = ConcatenatingAudioSource(children: [audioSource]);
        await _player.setAudioSource(
          _playlist,
          initialIndex: 0,
          initialPosition: Duration.zero,
        );
        await _player.play();
        notifyListeners();
        JustAudioBackground.refreshNotificationState();
        return;
      }

      if (_player.audioSource != _playlist) {
        final existing = _player.sequence
                ?.map((s) => s)
                .toList() ??
            <IndexedAudioSource>[];
        _playlist = ConcatenatingAudioSource(children: existing);
        await _player.setAudioSource(
          _playlist,
          initialIndex: (_player.currentIndex ?? 0).clamp(
            0,
            existing.isEmpty ? 0 : existing.length - 1,
          ),
          initialPosition: _player.position,
        );
      }

      final currentIdx = _player.currentIndex ?? -1;
      final clampedInsertIndex = index.clamp(0, _playlist.length);

      if (isNextUp) {
        final relativeNextUpIndex = (index - currentIdx - 1).clamp(0, _nextUpQueue.length);
        _nextUpQueue.insert(relativeNextUpIndex, song);
      }

      await _playlist.insert(clampedInsertIndex, audioSource);
      notifyListeners();
    } catch (e) {
      debugPrint('Error inserting to queue: $e');
    }
  }

  Future<void> promoteToNextUp(int index) async {
    try {
      final currentIdx = _player.currentIndex ?? -1;
      if (index < 0 || index >= _playlist.length) return;

      final source = _playlist.sequence[index];
      final mediaItem = source.tag as MediaItem?;
      if (mediaItem == null) return;

      // Find insertion index at the end of current Next Up items
      int targetIdx = (currentIdx >= 0) ? currentIdx + 1 : 0;
      for (int i = (currentIdx >= 0 ? currentIdx + 1 : 0); i < _playlist.length; i++) {
        final item = _playlist.sequence[i].tag as MediaItem?;
        if (item?.album == 'Next Up') {
          targetIdx = i + 1;
        } else {
          break;
        }
      }

      // Rebuild audio source tagged with 'Next Up'
      final newSource = _buildAudioSource(
        mediaItem.id,
        MediaItem(
          id: mediaItem.id,
          title: mediaItem.title,
          artist: mediaItem.artist,
          album: 'Next Up',
          artUri: mediaItem.artUri,
          duration: mediaItem.duration,
        ),
      );

      if (index == targetIdx || index == targetIdx - 1) {
        // Just replace at index
        await _playlist.removeAt(index);
        await _playlist.insert(index, newSource);
      } else {
        await _playlist.removeAt(index);
        final finalIdx = (index < targetIdx) ? targetIdx - 1 : targetIdx;
        await _playlist.insert(finalIdx.clamp(0, _playlist.length), newSource);
      }

      final song = Song(
        id: mediaItem.id,
        title: mediaItem.title,
        artist: mediaItem.artist ?? 'Unknown Artist',
        filePath: mediaItem.id,
        albumArt: mediaItem.artUri?.scheme == 'file' ? mediaItem.artUri!.toFilePath() : '',
      );
      if (!_nextUpQueue.any((s) => s.id == song.id)) {
        _nextUpQueue.add(song);
      }

      final currentQueueSongs = _playlist.sequence.map((src) {
        final item = src.tag as MediaItem?;
        return Song(
          id: item?.id ?? '',
          title: item?.title ?? '',
          artist: item?.artist ?? '',
          filePath: item?.id ?? '',
          albumArt: (item != null && item.artUri != null)
              ? (item.artUri!.scheme == 'file' ? item.artUri!.toFilePath() : item.artUri!.toString())
              : '',
        );
      }).toList();
      _playlistHandler.updateQueue(currentQueueSongs, playlistContext: _currentPlaylistId);

      notifyListeners();
    } catch (e) {
      debugPrint('Error promoting song to Next Up: $e');
    }
  }

  @override
  Future<void> demoteFromNextUp(int index) async {
    try {
      if (index < 0 || index >= _playlist.length) return;

      final source = _playlist.sequence[index];
      final mediaItem = source.tag as MediaItem?;
      if (mediaItem == null) return;

      final newSource = _buildAudioSource(
        mediaItem.id,
        MediaItem(
          id: mediaItem.id,
          title: mediaItem.title,
          artist: mediaItem.artist,
          album: '',
          artUri: mediaItem.artUri,
          duration: mediaItem.duration,
        ),
      );

      await _playlist.removeAt(index);
      await _playlist.insert(index, newSource);

      _nextUpQueue.removeWhere((s) => s.id == mediaItem.id);

      final currentQueueSongs = _playlist.sequence.map((src) {
        final item = src.tag as MediaItem?;
        return Song(
          id: item?.id ?? '',
          title: item?.title ?? '',
          artist: item?.artist ?? '',
          filePath: item?.id ?? '',
          albumArt: (item != null && item.artUri != null)
              ? (item.artUri!.scheme == 'file' ? item.artUri!.toFilePath() : item.artUri!.toString())
              : '',
        );
      }).toList();
      _playlistHandler.updateQueue(currentQueueSongs, playlistContext: _currentPlaylistId);

      notifyListeners();
    } catch (e) {
      debugPrint('Error demoting from Next Up: $e');
    }
  }

  @override
  Future<void> updateQueue(List<Song> songs) async {
    try {
      final sources = songs.map((song) => 
        _buildAudioSource(
          song.filePath,
          MediaItem(
            id: song.id,
            title: song.title,
            artist: song.artist,
            album: _currentPlaylistId, // Preserve playlist context
            artUri: song.albumArt.isNotEmpty
                ? (song.albumArt.startsWith('http') ? Uri.parse(song.albumArt) : Uri.file(song.albumArt))
                : null,
            duration: song.duration,
          ),
        ),
      ).toList();

      await _playlist.clear();
      await _playlist.addAll(sources);
      notifyListeners();
    } catch (e) {
      debugPrint('Error updating queue: $e');
    }
  }

  void _syncPlaylistHandlerFromLiveSequence() {
    final currentQueueSongs = _playlist.sequence.map((src) {
      final item = src.tag as MediaItem?;
      return Song(
        id: item?.id ?? '',
        title: item?.title ?? 'Unknown',
        artist: item?.artist ?? 'Unknown Artist',
        album: item?.album ?? '',
        filePath: item?.id ?? '',
        duration: item?.duration ?? Duration.zero,
        albumArt: (item != null && item.artUri != null)
            ? (item.artUri!.scheme == 'file'
                ? item.artUri!.toFilePath()
                : item.artUri!.toString())
            : '',
      );
    }).toList();
    _playlistHandler.updateQueue(
      currentQueueSongs,
      playlistContext: _currentPlaylistId,
    );
  }

  AudioSource _cloneAudioSource(IndexedAudioSource src) {
    final item = src.tag as MediaItem?;
    if (item == null || item.id.isEmpty) return src;
    return _buildAudioSource(item.id, item);
  }

  @override
  Future<void> clearQueue() async {
    try {
      _nextUpQueue.clear();

      final currentIndex = _player.currentIndex ?? 0;
      // Remove all items after currentIndex in a single atomic timeline op.
      if (currentIndex + 1 < _playlist.length) {
        await _playlist.removeRange(currentIndex + 1, _playlist.length);
      }

      _syncPlaylistHandlerFromLiveSequence();
      notifyListeners();
    } catch (e) {
      debugPrint('Error clearing queue: $e');
    }
  }

  @override
  Future<void> reorderQueue(int oldIndex, int newIndex) async {
    try {
      if (oldIndex == newIndex || oldIndex < 0 || oldIndex >= _playlist.length) return;
      int targetIndex = newIndex > oldIndex ? newIndex - 1 : newIndex;
      targetIndex = targetIndex.clamp(0, _playlist.length - 1);
      if (oldIndex == targetIndex) return;

      final currentIndex = _player.currentIndex ?? 0;
      final nextUpStartIndex = currentIndex + 1;
      final nextUpEndIndex = nextUpStartIndex + _nextUpQueue.length;

      final wasInNextUp = oldIndex >= nextUpStartIndex && oldIndex < nextUpEndIndex;
      final isNowInNextUp = targetIndex >= nextUpStartIndex && targetIndex <= nextUpEndIndex;

      Song? movedSong;
      if (wasInNextUp) {
        final relIdx = oldIndex - nextUpStartIndex;
        if (relIdx >= 0 && relIdx < _nextUpQueue.length) {
          movedSong = _nextUpQueue.removeAt(relIdx);
        }
      }

      await _playlist.move(oldIndex, targetIndex);

      if (isNowInNextUp) {
        final relTargetIdx = (targetIndex - nextUpStartIndex).clamp(0, _nextUpQueue.length);
        final item = _playlist.sequence[targetIndex].tag as MediaItem?;
        final songToInsert = movedSong ?? (item != null ? Song(
          id: item.id,
          title: item.title,
          artist: item.artist ?? 'Unknown Artist',
          filePath: item.id,
          albumArt: (item.artUri?.scheme == 'file') ? item.artUri!.toFilePath() : (item.artUri?.toString() ?? ''),
        ) : null);

        if (songToInsert != null) {
          _nextUpQueue.insert(relTargetIdx, songToInsert);
        }
      }

      final currentQueueSongs = _playlist.sequence.map((src) {
        final item = src.tag as MediaItem?;
        return Song(
          id: item?.id ?? '',
          filePath: item?.id ?? '',
          title: item?.title ?? 'Unknown',
          artist: item?.artist ?? 'Unknown Artist',
          album: item?.album ?? '',
          duration: item?.duration ?? Duration.zero,
        );
      }).toList();

      _playlistHandler.updateQueue(currentQueueSongs, playlistContext: _currentPlaylistId);
      notifyListeners();
    } catch (e) {
      debugPrint('Error reordering queue: $e');
    }
  }

  String? get currentPlaylistName {
    if (_currentArtistName != null) return _currentArtistName;
    if (_currentPlaylistId == null) return null;
    
    // Check custom playlists
    if (_customPlaylists.containsKey(_currentPlaylistId)) {
      return _customPlaylists[_currentPlaylistId]!.name;
    }

    // Map special playlist IDs to display names
    final playlistNames = {
      'liked': 'Liked Songs',
      'offline': 'Offline',
    };
    
    return playlistNames[_currentPlaylistId] ?? _currentPlaylistId;
  }

  String? get currentPlaylistId => _currentPlaylistId;

  Stream<MediaItem?> get currentMediaStream => _currentMediaSubject.stream;

  bool _isTogglingShuffle = false;

  Future<void> toggleShuffle() async {
    if (_isTogglingShuffle) return;
    _isTogglingShuffle = true;
    try {
      _isCustomShuffling = !_isCustomShuffling;
      notifyListeners();

      // Avoid redundant platform call when native shuffle is already disabled.
      if (_player.shuffleModeEnabled) {
        await _player.setShuffleModeEnabled(false);
      }

      final sequence = _playlist.sequence;
      final currentIndex = _player.currentIndex ?? 0;
      if (currentIndex < 0 || currentIndex >= sequence.length) return;

      if (_isCustomShuffling && sequence.length > 2) {
        if (_unshuffledTrackIds.isEmpty) {
          _unshuffledTrackIds = sequence
              .map((s) => (s.tag as MediaItem?)?.id ?? '')
              .where((id) => id.isNotEmpty)
              .toList();
        }
        // Shuffle all songs AFTER the current playing song in memory, then
        // apply in a single removeRange + addAll batch (2 ExoPlayer ops total
        // instead of N individual move() calls that cause playback stutters).
        final afterStart = currentIndex + 1;
        if (sequence.length - afterStart > 1) {
          final tail = sequence
              .sublist(afterStart)
              .map(_cloneAudioSource)
              .toList()
            ..shuffle(math.Random());
          await _playlist.removeRange(afterStart, sequence.length);
          await _playlist.addAll(tail);
        }
      } else if (!_isCustomShuffling &&
          _unshuffledTrackIds.isNotEmpty &&
          sequence.length > 1) {
        // Restore full playlist order across the entire queue (before & after
        // the current track) while keeping manual "Next Up" items right after
        // the current track, using at most 2 atomic batch updates.
        final currentItemId =
            (sequence[currentIndex].tag as MediaItem?)?.id ?? '';
        final currentOrigPos = _unshuffledTrackIds.indexOf(currentItemId);
        final origLen = _unshuffledTrackIds.length;

        final manualNextUp = <IndexedAudioSource>[];
        final beforeItems = <(int rank, IndexedAudioSource source)>[];
        final afterItems = <(int rank, IndexedAudioSource source)>[];

        for (int i = 0; i < sequence.length; i++) {
          if (i == currentIndex) continue;
          final source = sequence[i];
          final tag = source.tag as MediaItem?;
          final id = tag?.id ?? '';
          if (tag?.album == 'Next Up') {
            manualNextUp.add(source);
            continue;
          }
          final rawPos = _unshuffledTrackIds.indexOf(id);
          if (rawPos == -1) {
            afterItems.add((origLen + i, source));
          } else if (currentOrigPos != -1 && rawPos < currentOrigPos) {
            beforeItems.add((rawPos, source));
          } else {
            afterItems.add((rawPos, source));
          }
        }

        beforeItems.sort((a, b) => a.$1.compareTo(b.$1));
        afterItems.sort((a, b) => a.$1.compareTo(b.$1));

        final desiredBefore = [for (final item in beforeItems) item.$2];
        final desiredAfter = [
          ...manualNextUp,
          for (final item in afterItems) item.$2,
        ];

        final afterStart = currentIndex + 1;
        bool afterChanged = desiredAfter.length != (sequence.length - afterStart);
        if (!afterChanged) {
          for (int i = 0; i < desiredAfter.length; i++) {
            if (!identical(desiredAfter[i], sequence[afterStart + i])) {
              afterChanged = true;
              break;
            }
          }
        }
        if (afterChanged) {
          final clonedAfter = desiredAfter.map(_cloneAudioSource).toList();
          if (afterStart < sequence.length) {
            await _playlist.removeRange(afterStart, sequence.length);
          }
          if (clonedAfter.isNotEmpty) {
            await _playlist.addAll(clonedAfter);
          }
        }

        bool beforeChanged = desiredBefore.length != currentIndex;
        if (!beforeChanged) {
          for (int i = 0; i < desiredBefore.length; i++) {
            if (!identical(desiredBefore[i], sequence[i])) {
              beforeChanged = true;
              break;
            }
          }
        }
        if (beforeChanged) {
          final clonedBefore = desiredBefore.map(_cloneAudioSource).toList();
          if (currentIndex > 0) {
            await _playlist.removeRange(0, currentIndex);
          }
          if (clonedBefore.isNotEmpty) {
            await _playlist.insertAll(0, clonedBefore);
          }
        }
      }

      _syncPlaylistHandlerFromLiveSequence();
      notifyListeners();
    } catch (e) {
      debugPrint('Error toggling shuffle: $e');
    } finally {
      _isTogglingShuffle = false;
    }
  }

  Future<void> cycleRepeatMode() async {
    try {
      final modes = [LoopMode.off, LoopMode.all, LoopMode.one];
      final currentIndex = modes.indexOf(_player.loopMode);
      final nextMode = modes[(currentIndex + 1) % modes.length];
      await _player.setLoopMode(nextMode);
      _scheduleEndOfTrackTimers();
      _updateQueueDisplay();
      notifyListeners();
    } catch (e) {
      debugPrint('Error cycling repeat mode: $e');
    }
  }

  void _updateQueueDisplay() {
    // No need to do anything special for now, as the UI automatically
    // updates based on player state changes. This method is kept as a
    // placeholder for future queue display logic if needed.
  }

  // Add getters for current states
  LoopMode get loopMode => _player.loopMode;

  Future<bool> _hasNetworkConnection() async {
    try {
      final results = await Connectivity().checkConnectivity();
      return results.any((r) => r != ConnectivityResult.none);
    } catch (_) {
      // If check fails, don't hard-block here.
      return true;
    }
  }

  MediaItem _buildRadioMediaItem(RadioStation station) {
    final artUri = Uri.tryParse(station.artworkUrl);
    return MediaItem(
      id: station.id,
      title: station.name,
      artist: station.genre,
      artUri: artUri,
      album: 'Radio',
      // Non-zero sentinel duration tells Android System UI to show the
      // flat horizontal line in the media notification for live radio.
      duration: const Duration(hours: 24),
    );
  }

  void _scheduleRadioReconnect(RadioStation station) {
    _radioRetryTimer?.cancel();
    if (_radioRetryCount >= _maxRadioRetries) {
      _radioWasPlaying = false;
      _radioErrorSubject.add(
        'Connection lost to \'${station.name}\'.',
      );
      return;
    }
    final attempt = _radioRetryCount;
    _radioRetryCount++;
    final delay = Duration(seconds: attempt == 0 ? 2 : 5);
    _radioRetryTimer = Timer(delay, () async {
      if (_currentRadioStation?.id != station.id) return;
      if (!await _hasNetworkConnection()) {
        _radioWasPlaying = false;
        _radioErrorSubject.add(
          'No internet connection — paused \'${station.name}\'.',
        );
        return;
      }
      if (_currentRadioStation?.id != station.id) return;
      try {
        await _player.setAudioSource(
          AudioSource.uri(
            Uri.parse(station.streamUrl),
            tag: _buildRadioMediaItem(station),
          ),
        );
        await _player.play();
      } catch (e) {
        debugPrint('Radio reconnect attempt $_radioRetryCount failed: $e');
        if (_currentRadioStation?.id == station.id) {
          _scheduleRadioReconnect(station);
        }
      }
    });
  }

  Future<void> playRadioStation(RadioStation station) async {
    try {
      _radioRetryTimer?.cancel();
      _radioRetryCount = 0;
      if (!await _hasNetworkConnection()) {
        debugPrint('Radio playback blocked: no network connection');
        _radioErrorSubject.add('No internet connection — cannot play \'${station.name}\'.');
        return;
      }

      // Clear previous radio state BEFORE stopping to avoid race with playerStateStream
      _radioWasPlaying = false;
      _currentRadioStation = null;
      await _player.stop();

      _currentRadioStation = station;
      _currentPlaylistId = null;
      _isCustomShuffling = false;
      _currentMedia = _buildRadioMediaItem(station);
      
      // Track recently played radio station
      _addRecentlyPlayedItem(RecentlyPlayedItem(
        type: 'radio',
        id: station.id,
        title: station.name,
        subtitle: station.genre,
        artwork: station.artworkUrl,
        timestamp: DateTime.now().millisecondsSinceEpoch,
        radioStation: station,
      ));
      
      notifyListeners();

      try {
        await _player.setAudioSource(
          AudioSource.uri(
            Uri.parse(station.streamUrl),
            tag: _buildRadioMediaItem(station),
          ),
        );
      } catch (e) {
        debugPrint('Error setting radio audio source: $e');
        _radioErrorSubject.add(
          'Cannot connect to \'${station.name}\' — stream may be offline.',
        );
        _currentRadioStation = null;
        _currentMedia = null;
        await _player.stop();
        _updateCurrentMediaSubject(force: true);
        notifyListeners();
        return;
      }
      _updateCurrentMediaSubject(force: true);
      try {
        await _player.play();
      } catch (e) {
        debugPrint('Error starting radio playback: $e');
        _radioErrorSubject.add('\'${station.name}\' failed to start.');
        _currentRadioStation = null;
        _currentMedia = null;
        await _player.stop();
        _updateCurrentMediaSubject(force: true);
        notifyListeners();
        return;
      }
      _updateCurrentMediaSubject(force: true);
      notifyListeners();
    } catch (e) {
      debugPrint('Error playing radio: $e');
      _radioErrorSubject.add('Radio playback failed. Please try again.');
    }
  }

  // isRadioPlaying now checks if currentRadioStation is set
  bool get isRadioPlaying {
    return _currentRadioStation != null;
  }

  // Custom Playlist Management
  List<CustomPlaylist> get customPlaylists => _customPlaylists.values.toList();

  Future<CustomPlaylist> createCustomPlaylist(String name, {String? artworkPath, int? artworkColor}) async {
    final id = DateTime.now().millisecondsSinceEpoch.toString();
    final playlist = CustomPlaylist(
      id: id,
      name: name,
      artworkPath: artworkPath,
      artworkColor: artworkColor,
      songPaths: [],
      createdAt: DateTime.now(),
      modifiedAt: DateTime.now(),
    );
    
    _customPlaylists[id] = playlist;
    await _saveCustomPlaylists();
    notifyListeners();
    return playlist;
  }

  Future<void> deleteCustomPlaylist(String playlistId) async {
    _customPlaylists.remove(playlistId);
    _playlists.remove(playlistId);
    await _saveCustomPlaylists();
    notifyListeners();
  }

  Future<void> updateCustomPlaylist(String playlistId, {String? name, String? artworkPath, bool clearArtwork = false, int? artworkColor}) async {
    final playlist = _customPlaylists[playlistId];
    if (playlist != null) {
      final updatedPlaylist = playlist.copyWith(
        name: name,
        artworkPath: artworkPath,
        clearArtwork: clearArtwork,
        artworkColor: artworkColor,
        modifiedAt: DateTime.now(),
      );
      _customPlaylists[playlistId] = updatedPlaylist;

      // Update matching RecentlyPlayedItem if it exists in history
      final recentIndex = _recentlyPlayedItems.indexWhere((i) => i.type == 'playlist' && i.id == playlistId);
      if (recentIndex != -1) {
        final currentItem = _recentlyPlayedItems[recentIndex];
        _recentlyPlayedItems[recentIndex] = RecentlyPlayedItem(
          type: 'playlist',
          id: playlistId,
          title: name ?? currentItem.title,
          subtitle: '${getPlaylistSongs(playlistId).length} songs',
          artwork: clearArtwork ? '' : (artworkPath ?? currentItem.artwork),
          timestamp: currentItem.timestamp,
          radioStation: currentItem.radioStation,
        );
        await _saveRecentlyPlayed();
      }

      await _saveCustomPlaylists();
      notifyListeners();
    }
  }

  Future<void> addSongToCustomPlaylist(String playlistId, File song) async {
    final playlist = _customPlaylists[playlistId];
    if (playlist != null) {
      final updatedSongPaths = List<String>.from(playlist.songPaths);
      if (!updatedSongPaths.contains(song.path)) {
        updatedSongPaths.insert(0, song.path); // Insert at start for recently added order
        _customPlaylists[playlistId] = playlist.copyWith(
          songPaths: updatedSongPaths,
          modifiedAt: DateTime.now(),
        );
        
        // Update the runtime playlist
        _playlists[playlistId] = updatedSongPaths.map((path) => File(path)).toList();
        
        await _saveCustomPlaylists();
        notifyListeners();
      }
    }
  }

  Future<void> removeSongFromCustomPlaylist(String playlistId, File song) async {
    final playlist = _customPlaylists[playlistId];
    if (playlist != null) {
      final updatedSongPaths = List<String>.from(playlist.songPaths);
      updatedSongPaths.remove(song.path);
      _customPlaylists[playlistId] = playlist.copyWith(
        songPaths: updatedSongPaths,
        modifiedAt: DateTime.now(),
      );
      
      // Update the runtime playlist
      _playlists[playlistId] = updatedSongPaths.map((path) => File(path)).toList();
      
      await _saveCustomPlaylists();
      notifyListeners();
    }
  }

  /// Generic removal that handles custom, liked, and system playlists.
  Future<void> removeSongFromPlaylist(String playlistId, File song) async {
    if (playlistId == 'liked') {
      _likedTracks.remove(song.path);
      _playlists['liked']?.removeWhere((f) => f.path == song.path);
      await _saveLikedTracks();

      if (_currentPlaylistId == 'liked') {
        final songsList = (_playlists['liked'] ?? []).map((f) => _metadataCache.createSongFromFile(f)).toList();
        _playlistHandler.updateQueue(songsList, playlistContext: 'liked');
      }

      notifyListeners();
      return;
    }

    if (_customPlaylists.containsKey(playlistId)) {
      await removeSongFromCustomPlaylist(playlistId, song);

      if (_currentPlaylistId == playlistId) {
        final songsList = (_playlists[playlistId] ?? []).map((f) => _metadataCache.createSongFromFile(f)).toList();
        _playlistHandler.updateQueue(songsList, playlistContext: playlistId);
      }
      return;
    }

    // Handling for the offline system playlist (hide/blocklist from library view)
    if (playlistId == 'offline') {
      if (!_hiddenTracks.contains(song.path)) {
        _hiddenTracks.add(song.path);
        await _prefs!.setStringList(_hiddenTracksKey, _hiddenTracks);
      }

      // Also clean up from liked tracks
      if (_likedTracks.contains(song.path)) {
        _likedTracks.remove(song.path);
        _playlists['liked']?.removeWhere((f) => f.path == song.path);
        await _saveLikedTracks();
      }

      // Clean up from all custom playlists
      for (final pid in _customPlaylists.keys.toList()) {
        final playlist = _customPlaylists[pid]!;
        if (playlist.songPaths.contains(song.path)) {
          final updatedPaths = List<String>.from(playlist.songPaths)..remove(song.path);
          _customPlaylists[pid] = playlist.copyWith(
            songPaths: updatedPaths,
            modifiedAt: DateTime.now(),
          );
          _playlists[pid]?.removeWhere((f) => f.path == song.path);
        }
      }
      await _saveCustomPlaylists();
    }

    // Fallback for other system playlists
    final list = _playlists[playlistId];
    if (list != null) {
      list.removeWhere((f) => f.path == song.path);
      _playlists[playlistId] = list;

      if (_currentPlaylistId == playlistId) {
        final songsList = list.map((f) => _metadataCache.createSongFromFile(f)).toList();
        _playlistHandler.updateQueue(songsList, playlistContext: playlistId);
      }

      notifyListeners();
    }
  }

  CustomPlaylist? getCustomPlaylist(String playlistId) {
    return _customPlaylists[playlistId];
  }

  Future<void> _loadCustomPlaylists() async {
    final playlistsJson = _prefs!.getStringList(_customPlaylistsKey) ?? [];
    _customPlaylists.clear();
    
    for (final json in playlistsJson) {
      try {
        final playlist = CustomPlaylist.fromJson(jsonDecode(json));
        _customPlaylists[playlist.id] = playlist;
        // Load songs into runtime playlists
        _playlists[playlist.id] = playlist.songPaths.map((path) => File(path)).toList();
      } catch (e) {
        debugPrint('Error loading custom playlist: $e');
      }
    }
  }

  Future<void> _saveCustomPlaylists() async {
    final playlistsJson = _customPlaylists.values
        .map((playlist) => jsonEncode(playlist.toJson()))
        .toList();
    await _prefs!.setStringList(_customPlaylistsKey, playlistsJson);
  }

  /// Refresh metadata for currently playing song and entire queue from cache
  /// Always notifies listeners, even if player/queue is empty, so UI using cached
  /// metadata can rebuild immediately after edits.
  Future<void> refreshCurrentMetadata() async {
    try {
      final sequence = _player.sequence;
      if (sequence != null && sequence.isNotEmpty) {
        final updatedQueueSongs = <Song>[];
        for (final source in sequence) {
          final mediaItem = source.tag as MediaItem?;
          if (mediaItem == null) continue;

          if (mediaItem.id.startsWith('http://') || mediaItem.id.startsWith('https://')) {
            final cached = _metadataCache.getMetadata(mediaItem.id);
            final song = Song(
              id: mediaItem.id,
              filePath: mediaItem.id,
              title: cached?['title'] ?? mediaItem.title,
              artist: cached?['artist'] ?? mediaItem.artist ?? 'Network Artist',
              album: cached?['album'] ?? mediaItem.album ?? '',
              albumArt: cached?['albumArt'] ?? mediaItem.artUri?.toString() ?? '',
              duration: mediaItem.duration ?? Duration.zero,
            );
            updatedQueueSongs.add(song);
          } else {
            final file = File(mediaItem.id);
            if (await file.exists()) {
              final song = _metadataCache.createSongFromFile(file);
              updatedQueueSongs.add(song);
            }
          }
        }

        // Keep the queue model in sync with refreshed metadata
        if (updatedQueueSongs.isNotEmpty) {
          _playlistHandler.updateQueue(updatedQueueSongs, playlistContext: _currentPlaylistId);
        }
      }

      // Explicitly update the cached media reference from currentTrack
      _currentMedia = currentTrack;
      _updateCurrentMediaSubject(force: true);
      notifyListeners();
    } catch (e) {
      debugPrint('Error refreshing metadata: $e');
    }
  }

  // --- Recently Played State ---
  final List<RecentlyPlayedItem> _recentlyPlayedItems = [];

  void _addRecentlyPlayedItem(RecentlyPlayedItem item) {
    final existingIndex = _recentlyPlayedItems.indexWhere((i) => i.type == item.type && i.id == item.id);
    int currentCount = 1;
    // Preserve any accumulated durationSeconds — never drop them
    int? currentDuration = item.durationSeconds;
    RecentlyPlayedItem? existing;
    if (existingIndex != -1) {
      existing = _recentlyPlayedItems.removeAt(existingIndex);
      currentCount = existing.playCount + 1;
      // Keep the higher/non-null duration between existing and incoming
      final existDur = existing.durationSeconds ?? 0;
      final incomingDur = item.durationSeconds ?? 0;
      currentDuration = existDur > incomingDur ? existDur : (incomingDur > 0 ? incomingDur : (existDur > 0 ? existDur : null));
    }
    final updatedItem = RecentlyPlayedItem(
      type: item.type,
      id: item.id,
      title: item.title,
      subtitle: item.subtitle,
      artwork: item.artwork.isNotEmpty ? item.artwork : (existing?.artwork ?? ''),
      timestamp: item.timestamp,
      radioStation: item.radioStation,
      playCount: currentCount,
      durationSeconds: currentDuration,
    );
    _recentlyPlayedItems.insert(0, updatedItem);
    if (_recentlyPlayedItems.length > 50) {
      _recentlyPlayedItems.removeLast();
    }
    _saveRecentlyPlayed();
    _scheduleNotifyListeners();
  }
  /// Used by currentIndexStream so we get play-count bumps but keep existing timing data.
  void _registerSongPlay(String id, String title, String artist, String artwork) {
    final existingIndex = _recentlyPlayedItems.indexWhere((i) => i.type == 'song' && i.id == id);
    if (existingIndex != -1) {
      // Item already tracked — bump playCount and move to top, keep durationSeconds intact
      final existing = _recentlyPlayedItems.removeAt(existingIndex);
      _recentlyPlayedItems.insert(0, RecentlyPlayedItem(
        type: existing.type,
        id: existing.id,
        title: existing.title,
        subtitle: existing.subtitle,
        artwork: existing.artwork.isNotEmpty ? existing.artwork : artwork,
        timestamp: DateTime.now().millisecondsSinceEpoch,
        radioStation: existing.radioStation,
        playCount: existing.playCount + 1,
        durationSeconds: existing.durationSeconds, // preserve accumulated seconds
      ));
    } else {
      // First time seeing this song — insert with no accumulated duration yet
      _recentlyPlayedItems.insert(0, RecentlyPlayedItem(
        type: 'song',
        id: id,
        title: title,
        subtitle: artist,
        artwork: artwork,
        timestamp: DateTime.now().millisecondsSinceEpoch,
        playCount: 1,
        durationSeconds: 0,
      ));
    }
    if (_recentlyPlayedItems.length > 50) {
      _recentlyPlayedItems.removeLast();
    }
    _saveRecentlyPlayed();
    _scheduleNotifyListeners();
  }

  /// Register a song play without clobbering accumulated durationSeconds.
  /// Used by currentIndexStream so we get play-count bumps but keep existing timing data.
  void addRecentlyPlayedPlaylist(String playlistId, {int songCount = 0, String? titleOverride}) {
    String type = 'playlist';
    String playlistTitle = playlistId == 'liked' ? 'Liked Songs' : (playlistId == 'offline' ? 'Offline' : playlistId);
    String subtitle = '';
    String artwork = '';

    if (playlistId.startsWith('artist-')) {
      type = 'artist';
      final artistName = titleOverride ?? playlistId.replaceFirst('artist-', '');
      playlistTitle = artistName;
      final artistSongs = getSongsByArtist(artistName);
      final count = songCount > 0 ? songCount : artistSongs.length;
      subtitle = '$count ${count == 1 ? 'song' : 'songs'}';
      artwork = getArtistArtwork(artistName) ?? '';
    } else {
      final customPlaylist = _customPlaylists[playlistId];
      if (customPlaylist != null) {
        playlistTitle = customPlaylist.name;
        artwork = customPlaylist.artworkPath ?? '';
      }
      final count = songCount > 0 ? songCount : getPlaylistSongs(playlistId).length;
      subtitle = '$count ${count == 1 ? 'song' : 'songs'}';
    }

    _addRecentlyPlayedItem(RecentlyPlayedItem(
      type: type,
      id: playlistId,
      title: playlistTitle,
      subtitle: subtitle,
      artwork: artwork,
      timestamp: DateTime.now().millisecondsSinceEpoch,
    ));
  }

  List<RecentlyPlayedItem> get recentlyPlayedItems {
    return List.unmodifiable(_recentlyPlayedItems.where((item) {
      if (item.type == 'radio') {
        return !_hiddenRadios.contains(item.id);
      }
      if (item.type == 'song') {
        return !_hiddenTracks.contains(item.id);
      }
      return true;
    }).map((item) {
      if (item.id.startsWith('artist-') || item.title.startsWith('artist-')) {
        final artistName = item.title.startsWith('artist-')
            ? item.title.replaceFirst('artist-', '')
            : item.id.replaceFirst('artist-', '');
        final artistSongs = getSongsByArtist(artistName);
        final count = artistSongs.length;
        return RecentlyPlayedItem(
          type: 'artist',
          id: item.id,
          title: artistName,
          subtitle: count > 0 ? '$count ${count == 1 ? 'song' : 'songs'}' : (item.subtitle.contains('songs') ? item.subtitle : 'Artist'),
          artwork: item.artwork.isNotEmpty ? item.artwork : (getArtistArtwork(artistName) ?? ''),
          timestamp: item.timestamp,
          radioStation: item.radioStation,
          durationSeconds: item.durationSeconds,
        );
      }
      return item;
    }));
  }

  Future<void> clearRecentlyPlayed() async {
    _recentlyPlayedItems.clear();
    await _prefs!.remove(_recentlyPlayedKey);
    notifyListeners();
  }

  Future<void> clearHiddenRadiosAndTracks() async {
    _hiddenRadios.clear();
    _hiddenTracks.clear();
    await _prefs!.remove(_hiddenRadiosKey);
    await _prefs!.remove(_hiddenTracksKey);
    notifyListeners();
  }

  @override
  void dispose() {
    _notifyDebounceTimer?.cancel();
    _registerPlayTimer?.cancel();
    _passiveTraceTimer?.cancel();
    _currentRadioStation = null;
    _flushRecentlyPlayed(); // ensure final state is always persisted
    _durationSubject.close();
    _currentMediaSubject.close();
    _player.dispose();
    super.dispose();
  }
}
