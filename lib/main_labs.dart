import 'bootstrap/start_app.dart';
import 'labs/labs_product.dart';
import 'services/personal_task_worker.dart';

/// Android Labs and the explicit macOS gateway integration test.
void main() => startApp(
      overrides: labsOverrides(),
      enablePersonalAssistant: true,
    );

/// Labs' cold exact-alarm execution service starts here without opening a page.
@pragma('vm:entry-point')
Future<void> personalTaskWorkerMain() => runPersonalTaskWorker();
