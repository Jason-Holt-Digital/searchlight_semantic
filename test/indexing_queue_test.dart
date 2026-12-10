import 'package:searchlight_semantic/searchlight_semantic.dart';
import 'package:test/test.dart';

void main() {
  test('orders the open book, its Set, recent books, then the rest', () {
    final queue = IndexingQueue()
      ..order(
        open: 'open',
        set: ['set-a', 'open', 'set-b'],
        recent: ['recent', 'set-a'],
        rest: ['rest', 'recent'],
      );
    expect(queue.books, ['open', 'set-a', 'set-b', 'recent', 'rest']);
    expect(queue.next, 'open');
  });

  test('bump moves a group to the front in its order', () {
    final queue = IndexingQueue()
      ..order(open: 'open', recent: ['a', 'b', 'c'])
      ..bump(['c', 'new', 'a']);
    expect(queue.books, ['c', 'new', 'a', 'open', 'b']);
  });

  test('remove takes a finished book out and next moves on', () {
    final queue = IndexingQueue()..order(open: 'open', rest: ['a']);
    queue.remove('open');
    expect(queue.next, 'a');
    queue.remove('a');
    expect(queue.next, isNull);
  });

  test('order replaces the earlier order and bumps', () {
    final queue = IndexingQueue()
      ..order(rest: ['a', 'b'])
      ..bump(['b'])
      ..order(open: 'c', rest: ['a', 'b']);
    expect(queue.books, ['c', 'a', 'b']);
  });
}
