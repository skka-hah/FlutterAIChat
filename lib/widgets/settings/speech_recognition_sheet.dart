import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/speech_recognition_providers.dart';
import '../../theme/app_control_style.dart';
import '../../theme/app_theme_context.dart';
import '../animations/action_mark.dart';
import '../shared/app_bottom_sheet.dart';
import 'settings_row.dart';

/// Shows the chosen recognizer without starting a model or permission check.
class SpeechRecognitionSettingsRow extends ConsumerWidget {
  const SpeechRecognitionSettingsRow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final apple = ref.watch(useAppleSpeechProvider);
    return SettingsRow(
      title: '语音识别',
      leading: const Icon(Icons.mic_none_rounded),
      trailing: Text(
        apple ? 'Apple 设备端' : '阿里云',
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
  bool? _savingApple;
  bool _saveFailed = false;
  bool _preparing = false;
  bool _downloadFailed = false;

  Future<void> _select(bool apple) async {
    if (_savingApple != null || apple == ref.read(useAppleSpeechProvider)) {
      return;
    }
    setState(() {
      _savingApple = apple;
      _saveFailed = false;
    });
    try {
      await selectAppleSpeech(ref, apple);
    } catch (_) {
      if (mounted) setState(() => _saveFailed = true);
    } finally {
      if (mounted) setState(() => _savingApple = null);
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
    final apple = ref.watch(useAppleSpeechProvider);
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
    final localNote = switch (status) {
      'checking' => '正在检查中文离线模型…',
      'ready' => '中文离线识别，音频留在本机。',
      'downloadable' =>
        _downloadFailed ? '下载失败，请检查网络后重试。' : '下载中文模型后即可离线识别，音频留在本机。',
      'downloading' => '正在下载中文离线模型…',
      'denied' => '请在 iPhone 设置中允许语音识别。',
      'unsupported' => '这台设备暂不支持中文离线识别。',
      _ => '无法检查中文离线模型。',
    };
    final configured = !cloud.isLoading && cloud.asData?.value == true;
    final cloudNote = cloud.isLoading
        ? '正在检查阿里云配置…'
        : cloud.hasError
            ? '无法读取阿里云配置。'
            : configured
                ? '需要联网，音频会上传至阿里云。'
                : '音频会上传至阿里云。配置不完整，暂不可用。';

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(gap.sm, 0, gap.sm, gap.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          _EngineOption(
            title: 'Apple 设备端识别',
            description: localNote,
            selected: apple,
            busy: status == 'checking' || downloading || _savingApple == true,
            onTap: _savingApple == null &&
                    (status == 'ready' || downloadable || downloading)
                ? () => _select(true)
                : null,
          ),
          if (downloadable || checkAgain)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: downloadable
                    ? _download
                    : () => ref.invalidate(appleSpeechAvailabilityProvider),
                icon: Icon(downloadable
                    ? Icons.download_rounded
                    : Icons.refresh_rounded),
                label: Text(downloadable
                    ? _downloadFailed
                        ? '重试下载'
                        : '下载中文模型'
                    : '重新检查'),
              ),
            ),
          Divider(color: spec.divider, indent: gap.sm, endIndent: gap.sm),
          _EngineOption(
            title: '阿里云识别',
            description: cloudNote,
            selected: !apple,
            busy: cloud.isLoading || _savingApple == false,
            onTap: configured && _savingApple == null
                ? () => _select(false)
                : null,
          ),
          if (cloud.hasError && !cloud.isLoading)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () => ref.invalidate(aliyunSpeechConfiguredProvider),
                child: const Text('重试读取配置'),
              ),
            ),
          if (_saveFailed)
            Semantics(
              liveRegion: true,
              child: Text('未能保存，请重新选择。',
                  style: context.uiType(13, color: spec.semantic.state.error)),
            ),
        ],
      ),
    );
  }
}

class _EngineOption extends StatelessWidget {
  const _EngineOption({
    required this.title,
    required this.description,
    required this.selected,
    required this.busy,
    required this.onTap,
  });

  final String title;
  final String description;
  final bool selected;
  final bool busy;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final spec = context.appThemeSpec;
    final gap = spec.core.spacing;
    return Semantics(
      checked: selected,
      enabled: onTap != null,
      inMutuallyExclusiveGroup: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(spec.core.radius.md),
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: gap.md, horizontal: gap.sm),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        style: context.uiType(15,
                            weight: FontWeight.w600,
                            color: selected || onTap != null
                                ? spec.primaryText
                                : spec.secondaryText)),
                    SizedBox(height: gap.xxs),
                    Semantics(
                      liveRegion: true,
                      child: Text(description,
                          style: context.uiType(13, color: spec.secondaryText)),
                    ),
                  ],
                ),
              ),
              SizedBox(width: gap.md),
              if (busy) ...[
                const ActionMark(glyph: ActionGlyph.process, running: true),
                SizedBox(width: gap.sm),
              ],
              Icon(
                selected ? Icons.check_circle_rounded : Icons.circle_outlined,
                color: selected
                    ? spec.actionInk
                    : spec.semantic.interaction.border,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
