import 'package:flutter/rendering.dart';

import 'timeline_grouping.dart';

/// Attached to the actual grid cells so headers, gaps and Memories are skipped.
class GalleryCell {
  const GalleryCell(this.id);
  final String id;

  static String? at(RenderBox viewport, Offset point) {
    final hit = BoxHitTestResult();
    viewport.hitTest(hit, position: point);
    for (final entry in hit.path) {
      final target = entry.target;
      if (target is RenderMetaData && target.metaData is GalleryCell) {
        return (target.metaData as GalleryCell).id;
      }
    }
    return null;
  }

  /// Headers and the Memories strip have the same height at either density.
  /// Only the grid rows preceding the anchor contribute to the offset change.
  static double densityDelta(
    List<TimelineSection> sections,
    String id,
    double width,
    int from,
    int to,
  ) {
    double delta = 0;
    for (final section in sections) {
      final index = section.items.indexWhere((item) => item.id == id);
      double height(int columns) {
        final rows = index < 0
            ? (section.items.length / columns).ceil()
            : index ~/ columns;
        return rows * (width - 2) / columns;
      }

      delta += height(to) - height(from);
      if (index >= 0) return delta;
    }
    return 0;
  }
}

/// Recompute against the starting selection when the finger reverses direction.
class GalleryRange {
  GalleryRange(this.start, Set<String> selection)
    : before = Set.of(selection),
      end = start;

  final String start;
  final Set<String> before;
  String end;

  Set<String> extend(List<String> ids, String target) {
    final a = ids.indexOf(start);
    final b = ids.indexOf(target);
    if (a < 0 || b < 0) return before;
    end = target;
    final range = ids.getRange(a < b ? a : b, (a > b ? a : b) + 1);
    final selected = Set.of(before);
    if (before.contains(start)) {
      selected.removeAll(range);
    } else {
      selected.addAll(range);
    }
    return selected;
  }
}

/// Cumulative item counts let each pointer update find a date without
/// walking every month in the library.
class TimelineScale {
  TimelineScale(Iterable<int> counts) {
    var total = 0;
    for (final count in counts) {
      _ends.add(total += count);
    }
  }

  final List<int> _ends = [];

  int indexAt(double fraction) {
    if (_ends.isEmpty || _ends.last <= 0) return 0;
    final target = (fraction * (_ends.last - 1)).round();
    var low = 0;
    var high = _ends.length - 1;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (target < _ends[mid]) {
        high = mid;
      } else {
        low = mid + 1;
      }
    }
    return low;
  }

  double loadedShare(int firstBucket, int count) {
    if (_ends.isEmpty || _ends.last <= 1) return 1;
    final before = firstBucket <= 0 ? 0 : _ends[firstBucket - 1];
    final remaining = _ends.last - before;
    if (remaining <= 1) return 1;
    return ((count - 1) / (remaining - 1)).clamp(0.0, 1.0);
  }
}
