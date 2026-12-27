import 'bootstrap/start_app.dart';

export 'bootstrap/start_app.dart'
    show
        debugResolveInitialRouteForTest,
        debugResolveInitialRouteFromUriForTest;

/// Standard uses the shared App Agent with no optional backends.
void main() => startApp();
