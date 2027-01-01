"""Synthetic Android audit fixtures. No SDK, build, keys or network required."""

from hashlib import sha256
from io import BytesIO
import struct
from pathlib import Path
import unittest
from unittest.mock import Mock, patch
from zipfile import ZipFile

from audit_android import build_evidence, check_bundle, check_dependencies, check_flutter_inputs
from android_policy import (FLUTTER, POLICY, REQUIRED_FLUTTER_ASSETS, Product, check_contents,
                            check_manifest, check_names, check_payload, xmltree)


def qualify_permission(permission):
    return permission if '.' in permission else 'android.permission.' + permission


def manifest(product):
    """Materialize the allowlist into typed aapt evidence for one variant."""
    values = [
        ('manifest', {'package': product.package, 'versionCode': '17', 'versionName': '2.0.3'}),
        ('application', {'label': product.rules['label'], 'debuggable': '4294967295' if product.debug else '0'}),
        ('uses-permission', {'name': product.package + '.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION'}),
    ]
    for permission in product.manifest_permissions:
        attrs = {'name': qualify_permission(permission)}
        if permission == 'READ_EXTERNAL_STORAGE':
            attrs['maxSdkVersion'] = '32'
        values.append(('uses-permission', attrs))
    for tag, components in product.manifest_components.items():
        for component, rules in components.items():
            attrs = {'name': component, 'exported': '4294967295' if rules.get('exported') else '0'}
            if 'authority' in rules:
                attrs['authorities'] = product.package + rules['authority']
            if 'permission' in rules:
                attrs['permission'] = rules['permission']
            values.append((tag, attrs))
    if not product.labs:
        values.append(('meta-data', {
            'name': 'androidx.work.WorkManagerInitializer', 'value': 'androidx.startup',
        }))
    return values


def dex(types, strings):
    """Encode the string and type tables used by the scanner, without executable code."""
    strings = types + strings
    types_at = 112 + 4 * len(strings)
    data = bytearray(types_at + 4 * len(types))
    data[:8] = b'dex\n035\x00'
    struct.pack_into('<4I', data, 56, len(strings), 112, len(types), types_at)
    for index, value in enumerate(strings):
        struct.pack_into('<I', data, 112 + 4 * index, len(data))
        data.extend(bytes([len(value)]) + value.encode() + b'\x00')
    for index in range(len(types)):
        struct.pack_into('<I', data, types_at + index * 4, index)
    struct.pack_into('<I', data, 32, len(data))
    return bytes(data)


def zipped(files):
    stream = BytesIO()
    with ZipFile(stream, 'w') as archive:
        for name, data in files.items():
            archive.writestr(name, data)
    return stream.getvalue()


def artifact(product, *, bundle=False):
    plugins = POLICY['plugins'] + (POLICY['debugPlugins'] if product.debug else [])
    strings = [f'Error registering plugin {plugin}, Example' for plugin in plugins]
    types = ['Lcom/skka/ai_chat/MainActivity;']
    if product.labs:
        types.extend([
            'Ljava/lang/ProcessBuilder;',
            'Lcom/skka/ai_chat/LabsPersonalTaskAlarmReceiver;',
            'Lcom/skka/ai_chat/LabsPersonalTaskExecutionService;',
        ])
        strings.extend([
            'ai_chat/dsh_android_host', 'libdsh_node.so', 'dsh-android.zip', 'DSH_HOME',
            'ai_chat/labs_power_settings',
            'com.skka.ai_chat/personal_tasks', 'com.skka.ai_chat/personal_task_worker',
            'personalTaskWorkerMain',
        ])
    else:
        types.append('Lcom/skka/ai_chat/PersonalTaskWorker;')
        strings.extend(['com.skka.ai_chat/personal_tasks', 'com.skka.ai_chat/personal_task_worker',
                        'personalTaskWorkerMain'])
    files = {FLUTTER + 'AssetManifest.bin': b'example', 'classes.dex': dex(types, strings)}
    files.update({FLUTTER + asset: b'cases' for asset in REQUIRED_FLUTTER_ASSETS})
    files.update({'lib/arm64-v8a/' + lib: b'library' for lib in POLICY['libraries']})
    snapshot = b'dsh_session_backend' if product.labs else b'DeepSeek provider'
    if product.debug:
        files[FLUTTER + 'kernel_blob.bin'] = snapshot
        files[FLUTTER + 'assets/debug/test_cases.json'] = b'cases'
    else:
        files['lib/arm64-v8a/libapp.so'] = snapshot
    if not bundle:
        return files
    files['dex/classes.dex'] = files.pop('classes.dex')
    files['manifest/AndroidManifest.xml'] = b'manifest'
    return {'base/' + name: data for name, data in files.items()}


def payload():
    files = {
        'node_modules/@deepseek-ai/dsh/lib/bin.js': b'cli',
        'node_modules/@deepseek-ai/node-addon-system/lib/system-android-arm64.node': b'system',
        'node_modules/@deepseek-ai/dsh-session-persistence-jsonl/lib/publish-android.node': b'publish',
        'node-libraries/libexample.so': b'library',
    }
    data = zipped(files)
    return {'assets/dsh-android.zip': data,
            'assets/dsh-android.sha256': sha256(data).hexdigest().encode(),
            'lib/arm64-v8a/libdsh_node.so': b'node'}


class AndroidPolicyTests(unittest.TestCase):
    def test_actual_flutter_inputs_reject_wrong_products_indirect_labs_and_tests(self):
        root = Path.cwd()
        standard = f'{root}/lib/main.dart'
        labs = f'{root}/lib/main_labs.dart {root}/lib/labs/labs_product.dart'
        check_flutter_inputs(Product('standardDebug'), standard)
        check_flutter_inputs(Product('labsRelease'), labs)
        for channel, inputs in [('standardRelease', labs), ('labsDebug', standard),
                                ('standardDebug', standard + f' {root}/lib/labs/indirect.dart'),
                                ('labsRelease', labs + f' {root}/integration_test/example.dart')]:
            with self.assertRaises(ValueError):
                check_flutter_inputs(Product(channel), inputs)

    def test_release_blocks_debug_plugins_and_unknown_transitive_dependencies(self):
        dependencies = ['io.flutter:flutter_embedding_release:1.0', POLICY['standardScheduling']['dependency']]
        dependencies.extend('project :' + plugin for plugin in POLICY['plugins'])
        check_dependencies(dependencies, Product('standardRelease'))
        for dependency in ('project :integration_test', 'example.host:engine:1', 'io.flutter:nodejs:2'):
            with self.subTest(dependency=dependency), self.assertRaises(ValueError):
                check_dependencies(dependencies + [dependency], Product('standardRelease'))

    def test_build_evidence_forwards_target_platform_for_single_abi_audits(self):
        dependencies = ['io.flutter:flutter_embedding_release:1.0', POLICY['standardScheduling']['dependency']]
        dependencies.extend('project :' + plugin for plugin in POLICY['plugins'])
        payload_json = 'AUDIT_JSON=' + '{"dependencies": ' + str(dependencies).replace("'", '"') + ', "classpath": ""}\n'
        root = Path.cwd()
        with patch('audit_android.Path.read_text', side_effect=[
            f'{root}/lib/main.dart',
            'com.skka.ai_chat.MainActivity -> a.b:',
        ]), patch('audit_android.subprocess.check_output', return_value=payload_json) as run_gradle:
            build_evidence(Product('preview'), expected_abis={'arm64-v8a'})
        cmd = run_gradle.call_args.args[0]
        self.assertIn('-Ptarget-platform=android-arm64', cmd)

    def test_only_standard_has_the_exact_workmanager_runtime_and_components(self):
        standard = Product('standardRelease')
        labs = Product('labsRelease')
        dependency = POLICY['standardScheduling']['dependency']
        dependencies = ['io.flutter:flutter_embedding_release:1.0',
                        *('project :' + plugin for plugin in POLICY['plugins'])]
        check_dependencies(dependencies + [dependency], standard)
        check_dependencies(dependencies, labs)
        for product, resolved in [(standard, dependencies), (labs, dependencies + [dependency])]:
            with self.subTest(product=product), self.assertRaisesRegex(ValueError, 'WorkManager dependency'):
                check_dependencies(resolved, product)

        initializer = ('meta-data', {
            'name': 'androidx.work.WorkManagerInitializer', 'value': 'androidx.startup',
        })
        with self.assertRaisesRegex(ValueError, 'WorkManager initialization'):
            check_manifest([entry for entry in manifest(standard) if entry != initializer],
                           standard, ('2.0.3', '17'))
        with self.assertRaisesRegex(ValueError, 'WorkManager initialization'):
            check_manifest([*manifest(labs), initializer], labs, ('2.0.3', '17'))
        with self.assertRaisesRegex(ValueError, 'Unexpected Personal Agent scheduler'):
            self.inspect({**artifact(labs), 'classes2.dex': artifact(standard)['classes.dex']}, labs)

    def test_only_labs_has_phone_control_permissions_and_services(self):
        phone_policy = POLICY['labsPhoneControl']
        phone_permissions = phone_policy['permissions']
        phone_services = phone_policy['components']['service']

        for channel in ('labsDebug', 'labsRelease'):
            labs = Product(channel)
            for permission in phone_permissions:
                self.assertIn(permission, labs.manifest_permissions)
            for service_name, spec in phone_services.items():
                self.assertEqual(labs.manifest_components['service'].get(service_name), spec)
            check_manifest(manifest(labs), labs, ('2.0.3', '17'))

            for permission in phone_permissions:
                items = manifest(labs)
                entry = next(item for item in items if item[1].get('name') == qualify_permission(permission))
                with self.subTest(channel=channel, missing_permission=permission), \
                        self.assertRaisesRegex(ValueError, 'Permission difference'):
                    check_manifest([item for item in items if item != entry], labs, ('2.0.3', '17'))

            for service_name in phone_services:
                items = manifest(labs)
                entry = next(item for item in items if item[0] == 'service' and item[1].get('name') == service_name)
                with self.subTest(channel=channel, missing_service=service_name), \
                        self.assertRaisesRegex(ValueError, 'Component difference'):
                    check_manifest([item for item in items if item != entry], labs, ('2.0.3', '17'))

            # Accessibility service must remain exported and protected by BIND_ACCESSIBILITY_SERVICE.
            for mutate_key, mutate_value in [('exported', '0'), ('permission', None)]:
                items = manifest(labs)
                a11y = next(attrs for tag, attrs in items
                            if tag == 'service'
                            and attrs.get('name') == 'com.skka.ai_chat.phone.android.LabsPhoneA11yService')
                if mutate_value is None:
                    a11y.pop(mutate_key, None)
                else:
                    a11y[mutate_key] = mutate_value
                with self.subTest(channel=channel, a11y_tamper=mutate_key), \
                        self.assertRaisesRegex(ValueError, 'Unexpected access'):
                    check_manifest(items, labs, ('2.0.3', '17'))

            # Foreground service must stay non-exported.
            items = manifest(labs)
            fgs = next(attrs for tag, attrs in items
                       if tag == 'service'
                       and attrs.get('name') == 'com.skka.ai_chat.phone.android.LabsPhoneForegroundService')
            fgs['exported'] = '4294967295'
            with self.subTest(channel=channel, fgs_tamper='exported'), \
                    self.assertRaisesRegex(ValueError, 'Unexpected access'):
                check_manifest(items, labs, ('2.0.3', '17'))

        for channel in ('standardDebug', 'standardRelease', 'standardBundle', 'preview', 'release'):
            standard = Product(channel)
            for permission in phone_permissions:
                self.assertNotIn(permission, standard.manifest_permissions)
                for tag in ('uses-permission', 'uses-permission-sdk-23'):
                    with self.subTest(channel=channel, tag=tag, leaked_permission=permission), \
                            self.assertRaisesRegex(ValueError, 'Permission difference'):
                        check_manifest(
                            manifest(standard) + [(tag, {'name': qualify_permission(permission)})],
                            standard,
                            ('2.0.3', '17'),
                        )
            for service_name, spec in phone_services.items():
                self.assertNotIn(service_name, standard.manifest_components['service'])
                leaked_attrs = {
                    'name': service_name,
                    'exported': '4294967295' if spec.get('exported') else '0',
                }
                if 'permission' in spec:
                    leaked_attrs['permission'] = spec['permission']
                with self.subTest(channel=channel, leaked_service=service_name), \
                        self.assertRaisesRegex(ValueError, 'Unexpected or duplicate service'):
                    check_manifest(manifest(standard) + [('service', leaked_attrs)], standard, ('2.0.3', '17'))

    def test_only_labs_has_aggressive_scheduling_permissions_components_and_dex(self):
        labs_sched = POLICY['labsScheduling']
        labs_only_permissions = [
            'USE_EXACT_ALARM',
            'REQUEST_IGNORE_BATTERY_OPTIMIZATIONS',
            'FOREGROUND_SERVICE',
            'FOREGROUND_SERVICE_DATA_SYNC',
        ]
        for channel in ('labsDebug', 'labsRelease'):
            labs = Product(channel)
            for permission in labs_sched['permissions']:
                self.assertIn(permission, labs.manifest_permissions)
            for tag, components in labs_sched['components'].items():
                for name, spec in components.items():
                    self.assertEqual(labs.manifest_components[tag].get(name), spec)
            check_manifest(manifest(labs), labs, ('2.0.3', '17'))
            self.inspect(artifact(labs), labs)

        for channel in ('standardDebug', 'standardRelease', 'standardBundle', 'preview', 'release'):
            standard = Product(channel)
            for permission in labs_only_permissions:
                self.assertNotIn(permission, standard.manifest_permissions)
                with self.subTest(channel=channel, leaked_permission=permission), \
                        self.assertRaisesRegex(ValueError, 'Permission difference'):
                    check_manifest(
                        manifest(standard) + [('uses-permission', {'name': 'android.permission.' + permission})],
                        standard,
                        ('2.0.3', '17'),
                    )
            for tag, components in labs_sched['components'].items():
                for name in components:
                    self.assertNotIn(name, standard.manifest_components[tag])
                    with self.subTest(channel=channel, tag=tag, leaked_component=name), \
                            self.assertRaisesRegex(ValueError, f'Unexpected or duplicate {tag}'):
                        check_manifest(
                            manifest(standard) + [(tag, {'name': name, 'exported': '0'})],
                            standard,
                            ('2.0.3', '17'),
                        )

        standard = Product('standardRelease')
        leaked_dex = dex(
            ['Lcom/skka/ai_chat/LabsPersonalTaskExecutionService;'],
            ['ai_chat/labs_power_settings'],
        )
        with self.assertRaisesRegex(ValueError, 'Unexpected Labs aggressive scheduler in Standard DEX'):
            self.inspect({**artifact(standard), 'classes2.dex': leaked_dex}, standard)

    def test_typed_manifest_parser_and_every_product_identity(self):
        self.assertEqual(xmltree('''  E: manifest (line=2)
    A: android:versionCode(0x0101021b)=(type 0x10)0x11
    A: package="com.skka.ai_chat" (Raw: "com.skka.ai_chat")
    E: application (line=15)
      A: android:debuggable(0x0101000f)=(type 0x12)0xffffffff'''),
                         [('manifest', {'versionCode': '17', 'package': 'com.skka.ai_chat'}),
                          ('application', {'debuggable': '4294967295'})])
        for channel in POLICY['channels']:
            product = Product(channel)
            check_manifest(manifest(product), product, ('2.0.3', '17'))
            for i, key, value in [(0, 'package', 'com.skka.other'), (0, 'versionCode', '16'),
                                  (0, 'sharedUserId', 'shared'), (1, 'debuggable', '1')]:
                elements = manifest(product)
                elements[i][1][key] = value
                with self.subTest(channel=channel, key=key), self.assertRaises(ValueError):
                    check_manifest(elements, product, ('2.0.3', '17'))

    def test_both_products_support_photo_access_with_legacy_storage_capped(self):
        for channel in ('standardRelease', 'labsRelease'):
            product = Product(channel)
            for name in ('READ_MEDIA_IMAGES', 'READ_MEDIA_VISUAL_USER_SELECTED', 'READ_EXTERNAL_STORAGE'):
                with self.subTest(channel=channel, name=name):
                    items = manifest(product)
                    entry = next(item for item in items if item[1].get('name') == 'android.permission.' + name)
                    with self.assertRaisesRegex(ValueError, 'Permission difference'):
                        check_manifest([item for item in items if item != entry], product, ('2.0.3', '17'))
                    if name == 'READ_EXTERNAL_STORAGE':
                        del entry[1]['maxSdkVersion']
                    else:
                        entry[1]['maxSdkVersion'] = '32'
                    with self.assertRaisesRegex(ValueError, 'Legacy media|SDK limit'):
                        check_manifest(items, product, ('2.0.3', '17'))

    def test_each_extra_grant_export_or_foreign_authority_is_blocked(self):
        product = Product('standardRelease')
        for extra in [('uses-permission', {'name': 'android.permission.MANAGE_EXTERNAL_STORAGE'}),
                      ('uses-permission', {'name': 'android.permission.READ_MEDIA_VIDEO'}),
                      ('uses-permission-sdk-23', {'name': 'android.permission.SYSTEM_ALERT_WINDOW'}),
                      ('service', {'name': 'example.DeviceControl', 'exported': '0',
                                   'permission': 'android.permission.BIND_ACCESSIBILITY_SERVICE'}),
                      ('service', {'name': 'example.Unapproved', 'exported': '4294967295'})]:
            with self.subTest(extra=extra), self.assertRaises(ValueError):
                check_manifest(manifest(product) + [extra], product, ('2.0.3', '17'))
        for tag, attr, value in [('provider', 'authorities', 'com.skka.ai_chat.labs.flutter.image_provider'),
                                 ('service', 'exported', '4294967295')]:
            items = manifest(product)
            next(attrs for kind, attrs in items if kind == tag)[attr] = value
            with self.assertRaises(ValueError):
                check_manifest(items, product, ('2.0.3', '17'))

    def test_only_non_executable_configuration_splits_are_allowed(self):
        product = Product('standardBundle')
        disguised = manifest(product)
        disguised[0][1]['split'] = 'config.en'
        with self.assertRaisesRegex(ValueError, 'split identifier'):
            check_manifest(disguised, product, ('2.0.3', '17'))
        elements = [('manifest', {'versionCode': '17', 'package': product.package, 'split': 'config.en'}),
                    ('application', {'hasCode': '0'})]
        check_manifest(elements, product, ('2.0.3', '17'), config_split=True)
        elements[1][1]['hasCode'] = '4294967295'
        with self.assertRaises(ValueError):
            check_manifest(elements, product, ('2.0.3', '17'), config_split=True)

    def inspect(self, files, product, *, bundle=False):
        with ZipFile(BytesIO(zipped(files))) as archive, patch('android_policy.Path.read_bytes', return_value=b'cases'):
            return check_contents(archive, product, bundle=bundle)

    def test_standard_labs_and_bundle_without_embedded_node(self):
        for channel in POLICY['channels']:
            product = Product(channel)
            bundle = channel == 'standardBundle'
            files = artifact(product, bundle=bundle)
            self.assertEqual(self.inspect(files, product, bundle=bundle)['dexCount'], 1)

    def test_application_runtime_and_license_are_required_and_byte_checked(self):
        product = Product('standardRelease')
        original = artifact(product)
        for asset in ('react/react.production.min.js', 'react/LICENSE.react.txt',
                      'three/three.production.min.js', 'three/LICENSE.three.txt'):
            name = FLUTTER + 'assets/application/' + asset
            self.assertIn(name, original)
            files = dict(original)
            del files[name]
            with self.subTest(missing=asset), self.assertRaisesRegex(ValueError, 'Missing or changed Flutter asset'):
                self.inspect(files, product)
            files[name] = b'changed'
            with self.subTest(changed=asset), self.assertRaisesRegex(ValueError, 'Missing or changed Flutter asset'):
                self.inspect(files, product)
        unexpected = FLUTTER + 'assets/application/three/unlisted.js'
        with self.assertRaisesRegex(ValueError, 'Unexpected Flutter asset'):
            self.inspect({**original, unexpected: b'extra'}, product)

    def test_assistant_assets_are_required_and_byte_checked(self):
        product = Product('standardRelease')
        original = artifact(product)
        for asset in ('assets/images/assistant/avatar.webp',
                      'assets/images/assistant/working-animation.webp'):
            name = FLUTTER + asset
            self.assertIn(name, original)
            files = dict(original)
            del files[name]
            with self.subTest(missing=asset), self.assertRaisesRegex(ValueError, 'Missing or changed Flutter asset'):
                self.inspect(files, product)
            files[name] = b'changed'
            with self.subTest(changed=asset), self.assertRaisesRegex(ValueError, 'Missing or changed Flutter asset'):
                self.inspect(files, product)
        unexpected = FLUTTER + 'assets/images/assistant/unlisted.webp'
        with self.assertRaisesRegex(ValueError, 'Unexpected Flutter asset'):
            self.inspect({**original, unexpected: b'extra'}, product)

    def test_renamed_host_in_secondary_dex_debug_data_and_secrets_are_blocked(self):
        product = Product('standardRelease')
        for name, data in [
            ('classes2.dex', dex(['Lother/Renamed;', 'Ljava/lang/ProcessBuilder;'], [])),
            ('classes3.dex', dex(['Lother/NewName;'], ['ai_chat/dsh_android_host'])),
            (FLUTTER + 'fonts/AIChatWelcomeSerif-OFL.txt', b'changed'),
            (FLUTTER + 'fonts/unlisted.txt', b'private'),
            ('classes4.dex', b'truncated'), ('assets/private.jks', b'placeholder'),
            (FLUTTER + 'config/local_defaults.json', b'placeholder'),
            (FLUTTER + 'config/local_defaults.example.json', b'replaced sample'),
            (FLUTTER + 'assets/debug/test_cases.json', b'cases'),
            ('lib/arm64-v8a/libunapproved.so', b'native'), ('assets/dsh-android.zip', b'payload'),
            ('lib/arm64-v8a/libapp.so', b'dsh_session_backend'),
        ]:
            with self.subTest(name=name), self.assertRaises(ValueError):
                self.inspect({**artifact(product), name: data}, product)
        with self.assertRaises(ValueError):
            self.inspect({**artifact(product, bundle=True), 'labs/dex/classes.dex': b'code'},
                         Product('standardBundle'), bundle=True)

    def test_bundle_checks_both_generated_sets_and_every_configuration(self):
        product = Product('standardBundle')
        split = {'resources.arsc': b'resources'}
        second_master = {'classes.dex': b'base'}

        def generate(command, **kwargs):
            flags = dict(item.split('=', 1) for item in command if str(item).startswith('--'))
            if flags['--mode'] == 'universal':
                entries = {'universal.apk': zipped(artifact(product))}
            else:
                entries = {'splits/base-master.apk': zipped({'classes.dex': b'base'}),
                           'splits/base-master_2.apk': zipped(second_master),
                           'splits/base-en.apk': zipped(split), 'splits/base-master_fr.apk': zipped(split)}
            Path(flags['--output']).write_bytes(zipped(entries))
            return Mock(returncode=0)

        with patch('audit_android.subprocess.run', side_effect=generate), \
                patch('audit_android.manifest', return_value=[]) as inspect, \
                patch('android_policy.Path.read_bytes', return_value=b'cases'):
            checked = check_bundle(product.path, product, Path('sdk'), 'bundletool')
            self.assertEqual(checked['universal'], 1)
            self.assertEqual(checked['default'], 4)
            self.assertEqual([c.kwargs['config_split'] for c in inspect.call_args_list],
                             [False, False, False, True, True])
            second_master['classes2.dex'] = b'unexpected'
            with self.assertRaisesRegex(ValueError, 'inconsistent DEX'):
                check_bundle(product.path, product, Path('sdk'), 'bundletool')
            del second_master['classes2.dex']
            split['classes.dex'] = b'unexpected'
            with self.assertRaisesRegex(ValueError, 'configuration split'):
                check_bundle(product.path, product, Path('sdk'), 'bundletool')

    def test_complete_labs_payload_is_explicit_and_corruption_is_blocked(self):
        product = Product('labsDebug', True)
        files = payload()
        hashes = (sha256(b'node').hexdigest() + '  lib/arm64-v8a/libnode.so\n'
                  + sha256(b'library').hexdigest() + '  assets/node-libraries/libexample.so')
        check_names(list(files), product)
        check_payload(files.__getitem__, hashes)
        for key in files:
            with self.subTest(key=key), self.assertRaises(ValueError):
                check_payload({**files, key: b'broken'}.__getitem__, hashes)
        with self.assertRaises(ValueError):
            check_names(list(files), Product('labsDebug'))
        with self.assertRaises(ValueError):
            Product('labsRelease', True)
        with self.assertRaises(ValueError):
            Product('standardDebug', True)
        with self.assertRaises(ValueError):
            Product('labsProfile')
