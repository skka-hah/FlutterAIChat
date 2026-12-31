import 'package:ai_chat/bootstrap/bootstrap_startup_probe.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('startup probe buffers early events and flushes them once', () {
    final emitted = <_LoggedEvent>[];
    final probe = BootstrapStartupProbe(
      readElapsedMs: _FakeMonotonicClock.sequence(
        const [100, 112, 128],
      ).call,
      emit: ({required name, required elapsedMsSinceStart, Object? error}) {
        emitted.add(
          _LoggedEvent(
            name: name,
            elapsedMsSinceStart: elapsedMsSinceStart,
            error: error,
          ),
        );
      },
    );

    probe.mark('bootstrap.start');
    probe.mark('bootstrap.first_frame');

    expect(emitted, isEmpty);

    probe.attachLogger();

    expect(
      emitted,
      [
        const _LoggedEvent(name: 'bootstrap.start', elapsedMsSinceStart: 0),
        const _LoggedEvent(
          name: 'bootstrap.first_frame',
          elapsedMsSinceStart: 12,
        ),
      ],
    );

    probe.mark('bootstrap.first_frame');
    probe.mark('bootstrap.ready');

    expect(
      emitted,
      [
        const _LoggedEvent(name: 'bootstrap.start', elapsedMsSinceStart: 0),
        const _LoggedEvent(
          name: 'bootstrap.first_frame',
          elapsedMsSinceStart: 12,
        ),
        const _LoggedEvent(name: 'bootstrap.ready', elapsedMsSinceStart: 28),
      ],
    );
  });

  test('startup probe can record failed bootstrap exactly once', () {
    final emitted = <_LoggedEvent>[];
    final probe = BootstrapStartupProbe(
      readElapsedMs: _FakeMonotonicClock.sequence(
        const [50, 91, 115],
      ).call,
      emit: ({required name, required elapsedMsSinceStart, Object? error}) {
        emitted.add(
          _LoggedEvent(
            name: name,
            elapsedMsSinceStart: elapsedMsSinceStart,
            error: error,
          ),
        );
      },
    );

    probe.mark('bootstrap.start');
    probe.attachLogger();

    final error = StateError('boom');
    probe.markFailed(error);
    probe.markFailed(StateError('later failure'));

    expect(
      emitted,
      [
        const _LoggedEvent(name: 'bootstrap.start', elapsedMsSinceStart: 0),
        _LoggedEvent(
          name: 'bootstrap.failed',
          elapsedMsSinceStart: 41,
          error: error,
        ),
      ],
    );
  });

  test('startup probe uses a monotonic default clock that starts at zero', () {
    final emitted = <_LoggedEvent>[];
    final probe = BootstrapStartupProbe(
      emit: ({required name, required elapsedMsSinceStart, Object? error}) {
        emitted.add(
          _LoggedEvent(
            name: name,
            elapsedMsSinceStart: elapsedMsSinceStart,
            error: error,
          ),
        );
      },
    );

    probe.mark('bootstrap.start');
    probe.mark('bootstrap.ready');
    probe.attachLogger();

    expect(emitted, hasLength(2));
    expect(emitted.first.elapsedMsSinceStart, 0);
    expect(emitted.last.elapsedMsSinceStart, greaterThanOrEqualTo(0));
  });
}

class _FakeMonotonicClock {
  _FakeMonotonicClock.sequence(List<int> readings) : _readings = readings;

  final List<int> _readings;
  var _index = 0;

  int call() {
    final safeIndex =
        _index >= _readings.length ? _readings.length - 1 : _index;
    _index += 1;
    return _readings[safeIndex];
  }
}

class _LoggedEvent {
  const _LoggedEvent({
    required this.name,
    required this.elapsedMsSinceStart,
    this.error,
  });

  final String name;
  final int elapsedMsSinceStart;
  final Object? error;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is _LoggedEvent &&
        other.name == name &&
        other.elapsedMsSinceStart == elapsedMsSinceStart &&
        other.error == error;
  }

  @override
  int get hashCode => Object.hash(name, elapsedMsSinceStart, error);
}
