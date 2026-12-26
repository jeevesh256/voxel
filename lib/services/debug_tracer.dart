import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:path_provider/path_provider.dart';

/// Lightweight, persistent background diagnostic tracer for playback stalls,
/// stream errors, slow UI frames, and theme-extraction timings.
/// Completely idle (zero listeners/IO) unless enabled in Settings.
class DebugTracer {
  DebugTracer._();
  static final DebugTracer instance = DebugTracer._();

  static const int _maxMemoryLines = 400;
  static const int _maxFileBytes = 256 * 1024;

  bool _enabled = false;
  bool get enabled => _enabled;

  final List<String> _lines = [];
  final List<String> _pendingFlush = [];
  Timer? _flushTimer;
  String? _logFilePath;
  TimingsCallback? _timingsCallback;

  Future<String> getLogFilePath() async {
    if (_logFilePath != null) return _logFilePath!;
    final dir = await getApplicationDocumentsDirectory();
    _logFilePath = '${dir.path}/voxel_debug_trace.log';
    return _logFilePath!;
  }

  Future<void> setEnabled(bool value) async {
    if (_enabled == value) return;
    _enabled = value;
    if (value) {
      await getLogFilePath();
      _attachFrameTimings();
      log('TRACER', 'Debug tracer enabled');
    } else {
      log('TRACER', 'Debug tracer disabled');
      await flushNow();
      _detachFrameTimings();
    }
  }

  void _attachFrameTimings() {
    if (_timingsCallback != null) return;
    _timingsCallback = (List<FrameTiming> timings) {
      if (!_enabled) return;
      for (final t in timings) {
        final totalMs = t.totalSpan.inMilliseconds;
        if (totalMs > 32) {
          final buildMs = t.buildDuration.inMilliseconds;
          final rasterMs = t.rasterDuration.inMilliseconds;
          log(
            'FRAME',
            'slow frame total=${totalMs}ms (build=${buildMs}ms, raster=${rasterMs}ms)',
          );
        }
      }
    };
    SchedulerBinding.instance.addTimingsCallback(_timingsCallback!);
  }

  void _detachFrameTimings() {
    if (_timingsCallback != null) {
      SchedulerBinding.instance.removeTimingsCallback(_timingsCallback!);
      _timingsCallback = null;
    }
  }

  void log(String category, String message) {
    if (!_enabled) return;
    final ts = DateTime.now().toIso8601String().substring(11, 23);
    final entry = '[$ts] [$category] $message';
    _lines.add(entry);
    if (_lines.length > _maxMemoryLines) {
      _lines.removeRange(0, _lines.length - _maxMemoryLines);
    }
    _pendingFlush.add(entry);
    _flushTimer ??= Timer(const Duration(seconds: 2), () {
      _flushTimer = null;
      flushNow();
    });
    if (kDebugMode) {
      debugPrint(entry);
    }
  }

  Future<void> flushNow() async {
    _flushTimer?.cancel();
    _flushTimer = null;
    if (_pendingFlush.isEmpty) return;
    final batch = List<String>.from(_pendingFlush);
    _pendingFlush.clear();
    try {
      final path = await getLogFilePath();
      final file = File(path);
      if (await file.exists()) {
        final len = await file.length();
        if (len > _maxFileBytes) {
          // Keep the newest half when rotating so disk usage stays bounded.
          final content = await file.readAsString();
          final half = content.length ~/ 2;
          final cut = content.indexOf('\n', half);
          final trimmed = cut != -1 ? content.substring(cut + 1) : '';
          await file.writeAsString(trimmed, flush: false);
        }
      }
      await file.writeAsString(
        '${batch.join('\n')}\n',
        mode: FileMode.append,
        flush: true,
      );
    } catch (_) {}
  }

  Future<String> readAllLogs() async {
    await flushNow();
    try {
      final path = await getLogFilePath();
      final file = File(path);
      if (await file.exists()) {
        final text = await file.readAsString();
        if (text.trim().isNotEmpty) return text;
      }
    } catch (_) {}
    return _lines.join('\n');
  }

  Future<void> clearLogs() async {
    _lines.clear();
    _pendingFlush.clear();
    _flushTimer?.cancel();
    _flushTimer = null;
    try {
      final path = await getLogFilePath();
      final file = File(path);
      if (await file.exists()) {
        await file.writeAsString('', flush: true);
      }
    } catch (_) {}
  }
}
