import 'dart:io';

import 'package:flutter/services.dart';

/// Writes updated ID3 / MP4 / FLAC / OGG metadata tags directly into local
/// audio files via the native Android JAudioTagger channel.
class AudioTagWriter {
  static const MethodChannel _channel =
      MethodChannel('com.example.voxel/audio_tags');

  /// Requests batch write permission upfront on Android 11+ for all
  /// shared-storage [filePaths] so bulk tag updates only prompt once.
  static Future<bool> requestWritePermission(List<String> filePaths) async {
    if (!Platform.isAndroid) return true;
    final localPaths = filePaths
        .where((p) =>
            p.isNotEmpty &&
            !p.startsWith('http://') &&
            !p.startsWith('https://'))
        .toList();
    if (localPaths.isEmpty) return true;
    try {
      final result = await _channel.invokeMethod<bool>(
        'requestWritePermission',
        {'filePaths': localPaths},
      );
      return result ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<List<Map<String, dynamic>>> readTagsBatch(
    List<String> filePaths,
    String artworkDir,
  ) async {
    if (!Platform.isAndroid || filePaths.isEmpty) return const [];
    final localPaths = filePaths
        .where((p) =>
            p.isNotEmpty &&
            !p.startsWith('http://') &&
            !p.startsWith('https://'))
        .toList();
    if (localPaths.isEmpty) return const [];
    try {
      final result = await _channel.invokeMethod<List<dynamic>>(
        'readTagsBatch',
        {
          'filePaths': localPaths,
          'artworkDir': artworkDir,
        },
      );
      if (result == null) return const [];
      return result
          .whereType<Map>()
          .map((m) => Map<String, dynamic>.from(m))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  static Future<bool> writeTags({
    required String filePath,
    required String title,
    required String artist,
    required String album,
    String? artworkPath,
  }) async {
    if (!Platform.isAndroid || filePath.isEmpty) return false;
    if (filePath.startsWith('http://') || filePath.startsWith('https://')) {
      return false;
    }
    try {
      final result = await _channel.invokeMethod<bool>('writeTags', {
        'filePath': filePath,
        'title': title,
        'artist': artist,
        'album': album,
        'artworkPath': artworkPath ?? '',
      });
      return result ?? false;
    } catch (_) {
      return false;
    }
  }
}
