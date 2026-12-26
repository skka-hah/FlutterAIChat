#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <node_api.h>
#include <stdio.h>
#include <stdlib.h>

static char *read_path(napi_env env, napi_value value) {
  size_t length;
  if (napi_get_value_string_utf8(env, value, NULL, 0, &length) != napi_ok) {
    return NULL;
  }
  char *path = malloc(length + 1);
  if (path == NULL) return NULL;
  if (napi_get_value_string_utf8(env, value, path, length + 1, &length) != napi_ok) {
    free(path);
    return NULL;
  }
  return path;
}

static napi_value publish(napi_env env, napi_callback_info info) {
  size_t argc = 2;
  napi_value argv[2];
  if (napi_get_cb_info(env, info, &argc, argv, NULL, NULL) != napi_ok || argc != 2) {
    napi_throw_type_error(env, NULL, "Expected source and destination paths");
    return NULL;
  }
  char *source = read_path(env, argv[0]);
  char *destination = read_path(env, argv[1]);
  int result = EINVAL;
  if (source != NULL && destination != NULL) {
    result = renameat2(AT_FDCWD, source, AT_FDCWD, destination, RENAME_NOREPLACE) == 0
        ? 0 : errno;
  }
  free(source);
  free(destination);
  napi_value error_number;
  if (napi_create_int32(env, result, &error_number) != napi_ok) return NULL;
  return error_number;
}

NAPI_MODULE_INIT() {
  napi_value fn;
  if (napi_create_function(env, "publish", NAPI_AUTO_LENGTH, publish, NULL, &fn) != napi_ok ||
      napi_set_named_property(env, exports, "publish", fn) != napi_ok) return NULL;
  return exports;
}
