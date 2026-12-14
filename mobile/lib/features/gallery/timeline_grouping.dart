import 'package:intl/intl.dart';

import '../../core/database/app_database.dart';

class TimelineSection {
  const TimelineSection({
    required this.dateKey,
    required this.label,
    required this.items,
  });

  final String dateKey;
  final String label;
  final List<MediaItem> items;
}

class TimelineGrouping {
  static final DateFormat _sameYearFormat = DateFormat('EEE, MMM d');
  static final DateFormat _otherYearFormat = DateFormat('MMM d, y');

  static List<TimelineSection> groupByCaptureDate(
    List<MediaItem> items, {
    DateTime? now,
  }) {
    final reference = (now ?? DateTime.now()).toLocal();
    final today = DateTime(reference.year, reference.month, reference.day);
    final yesterday = today.subtract(const Duration(days: 1));

    final groups = <String, List<MediaItem>>{};
    final labels = <String, String>{};

    for (final item in items) {
      final parsed = DateTime.tryParse(item.captureTime)?.toLocal();
      final day = parsed == null
          ? today
          : DateTime(parsed.year, parsed.month, parsed.day);
      final key =
          '${day.year.toString().padLeft(4, '0')}-${day.month.toString().padLeft(2, '0')}-${day.day.toString().padLeft(2, '0')}';

      groups.putIfAbsent(key, () => []).add(item);
      labels.putIfAbsent(key, () {
        if (parsed == null) return 'Unknown date';
        if (day == today) return 'Today';
        if (day == yesterday) return 'Yesterday';
        if (day.year == today.year) return _sameYearFormat.format(day);
        return _otherYearFormat.format(day);
      });
    }

    return groups.entries
        .map(
          (entry) => TimelineSection(
            dateKey: entry.key,
            label: labels[entry.key]!,
            items: entry.value,
          ),
        )
        .toList();
  }
}
