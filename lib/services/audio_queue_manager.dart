import '../models/song.dart';

abstract class AudioQueueManager {
  Future<void> reorderQueue(int oldIndex, int newIndex);
  Future<void> removeFromQueue(int index);
  Future<void> addToQueue(Song song);
  Future<void> insertAtQueue(Song song, int index, {bool isNextUp = true});
  Future<void> promoteToNextUp(int index);
  Future<void> demoteFromNextUp(int index);
  Future<void> updateQueue(List<Song> songs);
  Future<void> clearQueue();
}
