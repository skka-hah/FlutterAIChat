import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/speech_recognition_providers.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../animations/action_mark.dart';
import '../shared/app_bottom_sheet.dart';
import '../shared/app_compact_switch.dart';
import 'settings_row.dart';

/// Show the audio privacy choice without starting a model or permission check.
class SpeechRecognitionSettingsRow extends ConsumerWidget {
  const SpeechRecognitionSettingsRow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final localOnly = ref.watch(useAppleSpeechProvider);
    return SettingsRow(
      title: '语音识别',
      leading: const Icon(Icons.mic_none_rounded),
      trailing: Text(
        localOnly ? '仅本机' : '自动',
        style: context.uiType(13, color: context.appThemeSpec.secondaryText),
      ),
      onTap: () => showAppBottomSheet<void>(
        context: context,
        title: '语音识别',
        mode: AppBottomSheetMode.adaptive,
        body: const _SpeechRecognitionSheet(),
      ),
    );
  }
}

class _SpeechRecognitionSheet extends ConsumerStatefulWidget {
  const _SpeechRecognitionSheet();

  @override
  ConsumerState<_SpeechRecognitionSheet> createState() =>
      _SpeechRecognitionSheetState();
}

class _SpeechRecognitionSheetState
    extends ConsumerState<_SpeechRecognitionSheet> {
  bool _saving = false;
  bool _saveFailed = false;
  bool _preparing = false;
  bool _downloadFailed = false;

  Future<void> _select(bool localOnly) async {
    if (_saving || localOnly == ref.read(useAppleSpeechProvider)) {
      return;
    }
    setState(() {
      _saving = true;
      _saveFailed = false;
    });
    try {
      await selectAppleSpeech(ref, localOnly);
    } catch (_) {
      if (mounted) setState(() => _saveFailed = true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _download() async {
    if (_preparing) return;
    setState(() {
      _preparing = true;
      _downloadFailed = false;
    });
    try {
      final status = await prepareAppleSpeech(ref);
      if (mounted && status == 'downloadable') {
        setState(() => _downloadFailed = true);
      }
    } catch (_) {
      if (mounted) setState(() => _downloadFailed = true);
    } finally {
      if (mounted) setState(() => _preparing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final localOnly = ref.watch(useAppleSpeechProvider);
    final local = ref.watch(appleSpeechAvailabilityProvider);
    final cloud = ref.watch(aliyunSpeechConfiguredProvider);
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    final status = _preparing
        ? 'downloading'
        : local.isLoading
            ? 'checking'
            : local.asData?.value;
    final downloading = status == 'downloading';
    final downloadable = status == 'downloadable';
    final checkAgain =
        !_preparing && (downloading || status == 'denied' || local.hasError);
    final configured = !cloud.isLoading && cloud.asData?.value == true;
    final retryCloud = cloud.hasError && !cloud.isLoading;
    final localNote = switch (status) {
      'checking' => '正在检查中文离线模型…',
      'ready' => null,
      'downloadable' when _downloadFailed => '下载失败，请检查网络后重试。',
      'downloadable' =>
        localOnly || !configured ? '请先下载中文离线模型。' : '下载中文模型后，断网时可自动切换到本机。',
      'downloading' => '正在下载中文离线模型…',
      'denied' => '请在 iPhone 设置中允许语音识别。',
      'unsupported' => '这台设备暂不支持中文离线识别。',
      _ => '无法检查中文离线模型。',
    };
    final canChange = !_saving && (!localOnly || configured);
    final note = switch (cloud) {
      _ when _saving => '正在保存…',
      _ when cloud.isLoading => '正在检查在线识别…',
      _ when cloud.hasError => '无法读取在线识别配置，音频不会上传。',
      _ when !configured => '在线识别暂不可用，音频不会上传。',
      _ when localOnly => '音频不会上传。关闭后，音频会发送给阿里云。',
      _ when status == 'ready' => '音频会发送给阿里云。网络不佳时，自动切换到本机识别。',
      _ => '在线识别时，音频会发送给阿里云。',
    };
    final busy =
        _saving || cloud.isLoading || status == 'checking' || downloading;
    final muted = context.uiType(13, color: spec.secondaryText);

    return SingleChildScrollView(
      padding: EdgeInsets.only(bottom: gap.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          SettingsRow.toggle(
            title: '仅在本机识别',
            trailing: AppCompactSwitch(
              value: localOnly,
              onChanged: canChange ? _select : null,
            ),
          ),
          Container(
            width: double.infinity,
            margin: EdgeInsets.symmetric(horizontal: gap.lg),
            padding: EdgeInsets.all(gap.md),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(spec.core.radius.lg),
              color: spec.structuredSurface.withValues(alpha: .7),
            ),
            child: Semantics(
              liveRegion: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(child: Text(note, style: muted)),
                      if (busy) ...[
                        SizedBox(width: gap.sm),
                        const ActionMark(
                            glyph: ActionGlyph.process, running: true),
                      ],
                    ],
                  ),
                  if (localNote != null) ...[
                    SizedBox(height: gap.xs),
                    Text(localNote, style: muted),
                  ],
                  if (_saveFailed)
                    Text('未能保存，请重试。',
                        style: context.uiType(13,
                            color: spec.semantic.state.error)),
                ],
              ),
            ),
          ),
          if (downloadable || checkAgain || retryCloud)
            Padding(
              padding: EdgeInsets.symmetric(horizontal: gap.xs),
              child: Wrap(
                children: [
                  if (downloadable || checkAgain)
                    TextButton(
                      onPressed: downloadable
                          ? _download
                          : () =>
                              ref.invalidate(appleSpeechAvailabilityProvider),
                      child: Text(downloadable
                          ? _downloadFailed
                              ? '重试下载'
                              : '下载中文模型'
                          : '重新检查'),
                    ),
                  if (retryCloud)
                    TextButton(
                      onPressed: () {
                        ref.invalidate(aliyunSpeechConfiguredProvider);
                        if (!localOnly) {
                          ref.invalidate(resolvedSpeechInputConfigProvider);
                        }
                      },
                      child: const Text('重试读取配置'),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
