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
