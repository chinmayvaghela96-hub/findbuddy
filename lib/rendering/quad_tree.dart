// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V12 — QuadTree Spatial Index for Viewport Culling                   ║
// ║  Pure Dart, zero dependencies                                        ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'dart:ui' show Rect, Offset;

/// Generic QuadTree for 2D spatial indexing.
///
/// Used by the radar painter to cull off-screen particles.
/// Max depth: 6, max items per node: 8.
class QuadTree<T> {
  static const int _maxItems = 8;
  static const int _maxDepth = 6;

  final Rect bounds;
  final int _depth;
  final List<QuadTreeEntry<T>> _items = [];
  List<QuadTree<T>>? _children;

  QuadTree(this.bounds, [this._depth = 0]);

  /// Insert an item at the given position.
  void insert(T item, Offset position) {
    if (!bounds.contains(position)) return;

    if (_children != null) {
      _getChild(position)?.insert(item, position);
      return;
    }

    _items.add(QuadTreeEntry(item, position));

    if (_items.length > _maxItems && _depth < _maxDepth) {
      _subdivide();
    }
  }

  /// Query all items within the given rectangle (viewport culling).
  List<QuadTreeEntry<T>> queryRect(Rect rect) {
    final result = <QuadTreeEntry<T>>[];
    if (!bounds.overlaps(rect)) return result;

    for (final entry in _items) {
      if (rect.contains(entry.position)) {
        result.add(entry);
      }
    }

    if (_children != null) {
      for (final child in _children!) {
        result.addAll(child.queryRect(rect));
      }
    }
    return result;
  }

  /// Clear all items.
  void clear() {
    _items.clear();
    _children = null;
  }

  /// Total item count (recursive).
  int get count {
    int c = _items.length;
    if (_children != null) {
      for (final child in _children!) c += child.count;
    }
    return c;
  }

  void _subdivide() {
    final cx = bounds.center.dx;
    final cy = bounds.center.dy;
    _children = [
      QuadTree(Rect.fromLTRB(bounds.left, bounds.top, cx, cy), _depth + 1),
      QuadTree(Rect.fromLTRB(cx, bounds.top, bounds.right, cy), _depth + 1),
      QuadTree(Rect.fromLTRB(bounds.left, cy, cx, bounds.bottom), _depth + 1),
      QuadTree(Rect.fromLTRB(cx, cy, bounds.right, bounds.bottom), _depth + 1),
    ];
    final oldItems = List<QuadTreeEntry<T>>.from(_items);
    _items.clear();
    for (final entry in oldItems) {
      _getChild(entry.position)?.insert(entry.item, entry.position);
    }
  }

  QuadTree<T>? _getChild(Offset pos) {
    if (_children == null) return null;
    final cx = bounds.center.dx;
    final cy = bounds.center.dy;
    if (pos.dx < cx) {
      return pos.dy < cy ? _children![0] : _children![2];
    } else {
      return pos.dy < cy ? _children![1] : _children![3];
    }
  }
}

class QuadTreeEntry<T> {
  final T item;
  final Offset position;
  const QuadTreeEntry(this.item, this.position);
}
