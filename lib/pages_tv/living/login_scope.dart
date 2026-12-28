/// Older Android WebViews share a temporary sign-in store inside this app.
/// Never let a second login start while that store is open or being cleared.
abstract final class LoginScope {
  static Object? _owner;

  static bool acquire(Object owner) {
    if (_owner != null) return false;
    _owner = owner;
    return true;
  }

  static void release(Object owner) {
    if (identical(_owner, owner)) _owner = null;
  }
}
