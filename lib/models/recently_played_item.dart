import 'radio_station.dart';

class RecentlyPlayedItem {
  final String type; // 'song' | 'radio' | 'playlist'
  final String id;
  final String title;
  final String subtitle;
  final String artwork;
  final int timestamp;
  final RadioStation? radioStation;

  final int playCount;
  final int? durationSeconds;

  RecentlyPlayedItem({
    required this.type,
    required this.id,
    required this.title,
    required this.subtitle,
    required this.artwork,
    required this.timestamp,
    this.radioStation,
    this.playCount = 1,
    this.durationSeconds,
  });

  Map<String, dynamic> toJson() => {
        'type': type,
        'id': id,
        'title': title,
        'subtitle': subtitle,
        'artwork': artwork,
        'timestamp': timestamp,
        'playCount': playCount,
        if (radioStation != null) 'radioStation': radioStation!.toJson(),
        if (durationSeconds != null) 'durationSeconds': durationSeconds,
      };

  factory RecentlyPlayedItem.fromJson(Map<String, dynamic> json) => RecentlyPlayedItem(
        type: json['type'] ?? '',
        id: json['id'] ?? '',
        title: json['title'] ?? '',
        subtitle: json['subtitle'] ?? '',
        artwork: json['artwork'] ?? '',
        timestamp: json['timestamp'] ?? 0,
        playCount: (json['playCount'] as int?) ?? 1,
        radioStation: json['radioStation'] != null
            ? RadioStation.fromJson(json['radioStation'])
            : null,
        durationSeconds: json['durationSeconds'] as int?,
      );
}
