import 'dart:io';

/// Positive entries only. In-flight probes cannot put an invalidated file back.
class ThumbnailIndex {
  ThumbnailIndex({this.capacity = 2048}) : assert(capacity > 0);

  final int capacity;
  final _ready = <String, File>{};
  final _probes = <String, Future<File?>>{};
  final _listeners = <String, Set<void Function()>>{};

  File? lookup(String id) {
    final file = _ready.remove(id);
    if (file != null) _ready[id] = file;
    return file;
  }

  Future<File?> probe(String id, File file) {
    final cached = lookup(id);
    if (cached != null) return Future.value(cached);
    return _probes.putIfAbsent(id, () {
      late final Future<File?> pending;
      pending = file
          .exists()
          .then((exists) {
            if (_probes[id] != pending) return lookup(id);
            if (exists) _remember(id, file);
            return exists ? file : null;
          })
          .whenComplete(() {
            if (_probes[id] == pending) _probes.remove(id);
          });
      return pending;
    });
  }

  void _remember(String id, File file) {
    _ready.remove(id);
    _ready[id] = file;
    if (_ready.length > capacity) _ready.remove(_ready.keys.first);
  }

  void publish(String id, File file) {
    _probes.remove(id);
    _remember(id, file);
    _notify(id);
  }

  void invalidate(String id) {
    _ready.remove(id);
    _probes.remove(id);
    _notify(id);
  }

  void clear() {
    _ready.clear();
    _probes.clear();
    for (final id in _listeners.keys.toList()) {
      _notify(id);
    }
  }

  bool isObserved(String id) => _listeners.containsKey(id);

  void Function() listen(String id, void Function() callback) {
    final listeners = _listeners.putIfAbsent(id, () => {});
    listeners.add(callback);
    return () {
      listeners.remove(callback);
      if (listeners.isEmpty) _listeners.remove(id);
    };
  }

  void _notify(String id) {
    final callbacks = _listeners[id];
    if (callbacks == null) return;
    for (final callback in callbacks.toList()) {
      callback();
    }
  }
}
