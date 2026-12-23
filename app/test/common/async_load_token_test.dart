import 'package:flutter_test/flutter_test.dart';
import 'package:memolanes/common/async_load_token.dart';

void main() {
  test('finishing an older load leaves the latest one active', () {
    final guard = AsyncLoadToken();
    final first = guard.begin();
    final second = guard.begin();

    expect(guard.finish(first), isFalse);
    expect(guard.isActive(second), isTrue);
    expect(guard.finish(second), isTrue);
    expect(guard.hasActiveLoad, isFalse);
  });

  test('an invalidated load cannot finish', () {
    final guard = AsyncLoadToken();
    final token = guard.begin();

    guard.invalidate();
    expect(guard.finish(token), isFalse);
    expect(guard.hasActiveLoad, isFalse);
  });
}
