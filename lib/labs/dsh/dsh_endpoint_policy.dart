/// Gateway credentials may travel over HTTP only on the device loopback.
bool isAllowedDshOrigin(Uri uri) =>
    uri.host.isNotEmpty &&
    (uri.scheme == 'https' ||
        (uri.scheme == 'http' &&
            const {'127.0.0.1', '::1', 'localhost'}
                .contains(uri.host.toLowerCase())));
