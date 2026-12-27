import 'dart:async';
import 'dart:collection';

/// FIFO slots owned by a single execution or a narrower group of requests.
class RequestLimiter {
  RequestLimiter(int capacity) : _available = capacity {
    if (capacity < 1) throw ArgumentError.value(capacity, 'capacity');
  }

  int _available;
  final _waiting = Queue<Completer<void>>();

  /// Invoke [request] only after admission, including any ownership checks it
  /// performs. Transfer the slot directly to the oldest waiter on completion.
  Future<T> run<T>(Future<T> Function() request) async {
    if (_available > 0) {
      _available--;
    } else {
      final slot = Completer<void>();
      _waiting.addLast(slot);
      await slot.future;
    }
    try {
      return await request();
    } finally {
      if (_waiting.isEmpty) {
        _available++;
      } else {
        _waiting.removeFirst().complete();
      }
    }
  }
}
