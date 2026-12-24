import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';

/// Archived profile picture snapshot captured when a contact or group changes DP.
/// Automatically retained for a rolling 30-day window.
@immutable
class AvatarHistoryItem {
  static const int defaultRetentionDays = 30;

  final int id;
  final String sender;
  final String app;
  final String filePath;
  final String imageHash;
  final int capturedAtMs;
  final bool isGroup;

  const AvatarHistoryItem({
    required this.id,
    required this.sender,
    required this.app,
    required this.filePath,
    required this.imageHash,
    required this.capturedAtMs,
    this.isGroup = false,
  });

  DateTime get capturedAt => DateTime.fromMillisecondsSinceEpoch(capturedAtMs);

  /// Remaining whole days before this snapshot expires from the 30-day history.
  int daysLeft({
    DateTime? now,
    int retentionDays = defaultRetentionDays,
  }) {
    final ref = now ?? DateTime.now();
    final expiresAt = capturedAt.add(Duration(days: retentionDays));
    final diff = expiresAt.difference(ref);
    if (diff.isNegative || diff == Duration.zero) return 0;
    final days = (diff.inHours / 24).ceil();
    return days.clamp(0, retentionDays);
  }

  String formatDateLabel({DateTime? now}) {
    final ref = now ?? DateTime.now();
    final date = capturedAt;
    final today = DateTime(ref.year, ref.month, ref.day);
    final itemDay = DateTime(date.year, date.month, date.day);
    final dayDiff = today.difference(itemDay).inDays;
    if (dayDiff == 0) return 'Today';
    if (dayDiff == 1) return 'Yesterday';
    if (dayDiff > 1 && dayDiff < 7) return '${dayDiff}d ago';
    return DateFormat('MMM d').format(date);
  }

  factory AvatarHistoryItem.fromMap(Map<String, dynamic> map) {
    return AvatarHistoryItem(
      id: (map['id'] as num? ?? 0).toInt(),
      sender: (map['sender'] ?? '').toString(),
      app: (map['app'] ?? '').toString(),
      filePath: (map['file_path'] ?? map['filePath'] ?? '').toString(),
      imageHash: (map['image_hash'] ?? map['imageHash'] ?? '').toString(),
      capturedAtMs: (map['captured_at'] as num? ??
              map['capturedAtMs'] as num? ??
              0)
          .toInt(),
      isGroup: (map['is_group'] as num? ?? 0).toInt() == 1 ||
          map['isGroup'] == true,
    );
  }
}
