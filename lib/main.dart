import 'bootstrap/start_app.dart';
import 'services/personal_task_worker.dart';

export 'bootstrap/start_app.dart'
    show
        debugResolveInitialRouteForTest,
        debugResolveInitialRouteFromUriForTest;

/// Standard uses the shared App Agent with no optional backends.
void main() => startApp(enablePersonalAssistant: true);

/// Android's cold WorkManager engine starts here without opening a page.
@pragma('vm:entry-point')
Future<void> personalTaskWorkerMain() => runPersonalTaskWorker();
