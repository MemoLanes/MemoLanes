/// Only the most recent load may publish its result.
class AsyncLoadToken {
  Object? _activeToken;

  bool get hasActiveLoad => _activeToken != null;

  Object begin() {
    final token = Object();
    _activeToken = token;
    return token;
  }

  void invalidate() {
    _activeToken = null;
  }

  bool isActive(Object token) => identical(token, _activeToken);

  /// A stale completion must leave any newer load active.
  bool finish(Object token) {
    if (!isActive(token)) return false;
    invalidate();
    return true;
  }
}
