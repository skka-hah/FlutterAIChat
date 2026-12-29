const internalModules = new Set([
  'internal/modules/cjs/loader',
  'internal/modules/esm/get_format',
  'internal/modules/esm/loader',
  'internal/modules/esm/resolve',
  'internal/modules/esm/utils',
  'internal/modules/helpers',
  'internal/modules/package_json_reader',
]);

exports.isAllowedInternalId = id => internalModules.has(id);
exports.requireBuiltin = id => {
  if (!internalModules.has(id)) throw new Error('Internal module unavailable in Android probe: ' + id);
  return require(id);
};
