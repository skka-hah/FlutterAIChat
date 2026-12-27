import 'dart:async';
import 'dart:io';
import 'package:ai_chat/theme/app_control_style.dart';
import 'package:ai_chat/theme/app_theme_context.dart';
import 'package:ai_chat/widgets/animations/action_mark.dart';
import 'package:ai_chat/widgets/debug/debug_picker.dart';
import 'package:ai_chat/widgets/shared/app_surface.dart';
import 'package:ai_chat/widgets/chat_blocks/artifact_preview_surface.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

/// WebView 动态加载调试页面
class WebviewDebugPage extends StatefulWidget {
  const WebviewDebugPage({
    super.key,
    this.appSupportDirectoryProvider = getApplicationSupportDirectory,
    this.nowProvider = DateTime.now,
    this.enableLiveClock = true,
  });

  final Future<Directory> Function() appSupportDirectoryProvider;
  final DateTime Function() nowProvider;
  final bool enableLiveClock;

  @override
  State<WebviewDebugPage> createState() => _WebviewDebugPageState();
}

enum _StreamSpeed {
  slow(Duration(seconds: 24), '慢速'),
  normal(Duration(seconds: 8), '正常'),
  fast(Duration(seconds: 3), '快速');

  final Duration totalPlaybackDuration;
  final String label;
  const _StreamSpeed(this.totalPlaybackDuration, this.label);
}

class _WebviewDebugPageState extends State<WebviewDebugPage> {
  String _currentSource = '';
  bool _isStreaming = false;
  bool _streamingCompleted = false;
  Timer? _streamTimer;
  int _streamIndex = 0;
  List<WebviewDebugArtifactFile> _artifactFiles = [];
  bool _isLoading = true;
  bool _loadFailed = false;
  int _selectedFileIndex = 0;
  double _playbackDurationSeconds =
      _StreamSpeed.normal.totalPlaybackDuration.inMilliseconds / 1000;
  int _replayTargetLength = 0;
  Timer? _clockTimer;
  late final ValueNotifier<DateTime> _clockTime;

  @override
  void initState() {
    super.initState();
    _clockTime = ValueNotifier(widget.nowProvider());
    _loadArtifactFiles();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncClock();
  }

  @override
  void didUpdateWidget(WebviewDebugPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.enableLiveClock != oldWidget.enableLiveClock) _syncClock();
  }

  void _syncClock() {
    // Avoid polling while covered and isolate ticks from the embedded preview.
    if (!widget.enableLiveClock || !TickerMode.of(context)) {
      _clockTimer?.cancel();
      _clockTimer = null;
      return;
    }
    _clockTimer ??= Timer.periodic(const Duration(milliseconds: 50), (_) {
      _clockTime.value = widget.nowProvider();
    });
  }

  Future<void> _loadArtifactFiles() async {
    if (!_isLoading) setState(() => _isLoading = true);
    try {
      final appSupportDir = await widget.appSupportDirectoryProvider();
      final artifactsDir = Directory('${appSupportDir.path}/agent');
      final files = await discoverWebviewDebugArtifactFiles(artifactsDir);

      if (!mounted) return;
      setState(() {
        _loadFailed = false;
        _artifactFiles = files;
        _selectedFileIndex = 0;
        _replayTargetLength = _selectedArtifactLengthFor(files, 0);
        _isLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadFailed = true;
        _isLoading = false;
      });
    }
  }

  @override
  void dispose() {
    _streamTimer?.cancel();
    _clockTimer?.cancel();
    _clockTime.dispose();
    super.dispose();
  }

  void _startStreaming() {
    if (_isStreaming) {
      return;
    }

    final selectedArtifact = _selectedArtifactFile;
    if (selectedArtifact == null) {
      return;
    }

    final targetLength = resolveWebviewDebugReplayTargetLength(
      _replayTargetLength,
      selectedArtifact.content.length,
    );
    final fullContent = resolveWebviewDebugReplaySource(
      artifactContent: selectedArtifact.content,
      targetLength: targetLength,
    );
    if (fullContent.isEmpty) {
      setState(() {
        _currentSource = '';
        _isStreaming = false;
        _streamingCompleted = true;
      });
      return;
    }

    const chunkCount = 8;
    final chunkSize = (fullContent.length / chunkCount).ceil();
    final totalPlaybackDuration = Duration(
      milliseconds: (_playbackDurationSeconds * 1000).round(),
    );
    final interval = resolveWebviewDebugStreamingInterval(
      totalPlaybackDuration: totalPlaybackDuration,
      chunkCount: chunkCount,
    );

    _streamTimer?.cancel();
    _streamTimer = null;

    debugPrint('[WebviewDebug] Starting stream: file=${selectedArtifact.name}, '
        'contentLength=${fullContent.length}, chunkSize=$chunkSize, '
        'playbackSeconds=${_playbackDurationSeconds.toStringAsFixed(1)}, intervalMs=${interval.inMilliseconds}');

    setState(() {
      _isStreaming = true;
      _streamingCompleted = false;
      _streamIndex = chunkSize;
      _currentSource = fullContent.substring(0, chunkSize);
    });

    debugPrint(
        '[WebviewDebug] Initial chunk set: sourceLength=${_currentSource.length}');

    _streamTimer = Timer.periodic(interval, (timer) {
      if (!mounted) {
        debugPrint('[WebviewDebug] Widget unmounted, canceling timer');
        timer.cancel();
        return;
      }

      final nextIndex = _streamIndex + chunkSize;
      if (nextIndex >= fullContent.length) {
        timer.cancel();
        _streamTimer = null;
        debugPrint(
            '[WebviewDebug] Stream completed: finalLength=${fullContent.length}');
        if (mounted) {
          setState(() {
            _currentSource = fullContent;
            _isStreaming = false;
            _streamingCompleted = true;
            _streamIndex = fullContent.length;
          });
        }
        return;
      }

      if (mounted) {
        setState(() {
          _currentSource = fullContent.substring(0, nextIndex);
          _streamIndex = nextIndex;
        });
        debugPrint(
            '[WebviewDebug] Stream update: sourceLength=${_currentSource.length}, progress=${(nextIndex / fullContent.length * 100).toStringAsFixed(1)}%');
      }
    });
  }

  void _stopStreaming() {
    _streamTimer?.cancel();
    _streamTimer = null;
    if (mounted) {
      setState(() {
        _isStreaming = false;
        _streamingCompleted = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final gap = context.appThemeSpec.core.spacing;
    final file = _selectedArtifactFile;
    return Scaffold(
      appBar: AppBar(title: const Text('WebView 回放')),
      body: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 840),
            child: Column(children: [
              RepaintBoundary(
                child: ValueListenableBuilder<DateTime>(
                  valueListenable: _clockTime,
                  builder: (context, time, _) => AppBadge(
                    key: const Key('webview-debug-clock-banner'),
                    label: _formatClockTime(time),
                  ),
                ),
              ),
              Expanded(
                child: _isLoading
                    ? Center(
                        child: Semantics(
                            label: '正在读取本地文件',
                            liveRegion: true,
                            child: const ActionMark(
                                glyph: ActionGlyph.folder, running: true)))
                    : ListView(
                        padding: EdgeInsets.all(gap.lg),
                        children: [
                          if (file == null)
                            AppSurface(
                              padding: EdgeInsets.all(gap.lg),
                              child: Column(children: [
                                Text(_loadFailed ? '读取文件失败' : '暂无可回放的文件',
                                    style: context.sectionTitle),
                                SizedBox(height: gap.xs),
                                Text(
                                    _loadFailed
                                        ? '请检查本地文件是否可读。'
                                        : '对话中生成的 HTML 和 SVG 文件可在这里回放。',
                                    style: context.captionStyle),
                                SizedBox(height: gap.md),
                                OutlinedButton(
                                    onPressed: _loadArtifactFiles,
                                    child: Text(_loadFailed ? '重试' : '刷新')),
                              ]),
                            )
                          else ...[
                            _buildControlPanel(file),
                            if (_currentSource.isNotEmpty) ...[
                              SizedBox(height: gap.lg),
                              ArtifactPreviewSurface(
                                artifactId: 'debug-${file.name}',
                                source: _currentSource,
                                sourcePath: file.path,
                                isRuntimePreview: _isStreaming,
                                enableInternalScroll: false,
                              ),
                            ],
                          ],
                        ],
                      ),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _buildControlPanel(WebviewDebugArtifactFile file) {
    final gap = context.appThemeSpec.core.spacing;
    final length = file.content.length;
    final target =
        resolveWebviewDebugReplayTargetLength(_replayTargetLength, length);
    final duration = _playbackDurationSeconds.toStringAsFixed(1);
    return AppSurface(
      padding: EdgeInsets.all(gap.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DebugPicker<int>(
            label: '选择回放文件',
            value: _selectedFileIndex,
            // Show an ordinal to distinguish identically named files. The
            // original private path is still passed to the preview surface.
            options: {
              for (final (i, item) in _artifactFiles.indexed)
                i: '${i + 1} · ${item.name}'
            },
            onChanged: _isStreaming
                ? null
                : (index) {
                    if (_selectedFileIndex == index) return;
                    setState(() {
                      _selectedFileIndex = index;
                      _replayTargetLength =
                          _selectedArtifactLengthFor(_artifactFiles, index);
                      _currentSource = '';
                      _streamingCompleted = false;
                    });
                  },
          ),
          SizedBox(height: gap.lg),
          Text('回放字符数 $target / $length', style: context.uiType(14)),
          Slider(
            value: target.toDouble(),
            min: 0,
            max: length > 0 ? length.toDouble() : 1,
            divisions: length > 0 ? length : 1,
            label: '$target 字符',
            semanticFormatterCallback: (value) => '${value.round()} 字符',
            onChanged: _isStreaming || length == 0
                ? null
                : (value) {
                    setState(() => _replayTargetLength =
                        resolveWebviewDebugReplayTargetLength(
                            value.round(), length));
                  },
          ),
          SizedBox(height: gap.xs),
          Text('播放时长 $duration 秒', style: context.uiType(14)),
          Slider(
            value: _playbackDurationSeconds,
            min: 2,
            max: 60,
            divisions: 58,
            label: '$duration 秒',
            semanticFormatterCallback: (value) => '${value.round()} 秒',
            onChanged: _isStreaming
                ? null
                : (value) {
                    setState(() => _playbackDurationSeconds = value);
                  },
          ),
          Wrap(
            spacing: gap.xs,
            runSpacing: gap.xs,
            children: [
              for (final speed in _StreamSpeed.values)
                ChoiceChip(
                  shape: const StadiumBorder(),
                  materialTapTargetSize: MaterialTapTargetSize.padded,
                  label: Text(speed.label),
                  selected: speed.totalPlaybackDuration.inSeconds ==
                      _playbackDurationSeconds,
                  onSelected: _isStreaming
                      ? null
                      : (_) {
                          setState(() => _playbackDurationSeconds =
                              speed.totalPlaybackDuration.inSeconds.toDouble());
                        },
                ),
            ],
          ),
          SizedBox(height: gap.md),
          if (_isStreaming)
            Padding(
              padding: EdgeInsets.only(bottom: gap.md),
              child: LinearProgressIndicator(
                semanticsLabel: '正在回放',
                value: _currentSource.length / target,
              ),
            ),
          if (_currentSource.isNotEmpty && !_isStreaming)
            Padding(
              padding: EdgeInsets.only(bottom: gap.xs),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  _streamingCompleted ? '已完成回放' : '已停止回放',
                  style: context.captionStyle,
                ),
              ),
            ),
          if (_isStreaming)
            OutlinedButton(
              onPressed: _stopStreaming,
              child: const Text('停止回放'),
            )
          else
            FilledButton(
              onPressed: target > 0 ? _startStreaming : null,
              child: Text(_currentSource.isEmpty ? '开始回放' : '重新回放'),
            ),
        ],
      ),
    );
  }

  WebviewDebugArtifactFile? get _selectedArtifactFile {
    if (_artifactFiles.isEmpty) {
      return null;
    }
    if (_selectedFileIndex < 0 || _selectedFileIndex >= _artifactFiles.length) {
      return _artifactFiles.first;
    }
    return _artifactFiles[_selectedFileIndex];
  }

  int _selectedArtifactLengthFor(
    List<WebviewDebugArtifactFile> files,
    int index,
  ) {
    if (files.isEmpty) {
      return 0;
    }
    final safeIndex = index.clamp(0, files.length - 1);
    return files[safeIndex].content.length;
  }

  String _formatClockTime(DateTime time) {
    String twoDigits(int value) => value.toString().padLeft(2, '0');
    String threeDigits(int value) => value.toString().padLeft(3, '0');

    return '${twoDigits(time.hour)}:${twoDigits(time.minute)}:${twoDigits(time.second)}.${threeDigits(time.millisecond)}';
  }
}

@visibleForTesting
Future<List<WebviewDebugArtifactFile>> discoverWebviewDebugArtifactFiles(
  Directory rootDirectory,
) async {
  if (!await rootDirectory.exists()) {
    return const <WebviewDebugArtifactFile>[];
  }

  final files = <WebviewDebugArtifactFile>[];
  await for (final entity in rootDirectory.list(recursive: true)) {
    if (entity is! File) {
      continue;
    }
    if (!entity.path.endsWith('.html') && !entity.path.endsWith('.svg')) {
      continue;
    }
    final content = await entity.readAsString();
    files.add(WebviewDebugArtifactFile(
      name: entity.uri.pathSegments.isNotEmpty
          ? entity.uri.pathSegments.last
          : entity.path.split('/').last,
      content: content,
      path: entity.path,
    ));
  }
  files.sort((a, b) => a.name.compareTo(b.name));
  return files;
}

class WebviewDebugArtifactFile {
  final String name;
  final String content;
  final String path;

  const WebviewDebugArtifactFile({
    required this.name,
    required this.content,
    required this.path,
  });
}

@visibleForTesting
int resolveWebviewDebugReplayTargetLength(int rawValue, int sourceLength) {
  return rawValue.clamp(0, sourceLength);
}

@visibleForTesting
String resolveWebviewDebugReplaySource({
  required String artifactContent,
  required int targetLength,
}) {
  final safeLength = resolveWebviewDebugReplayTargetLength(
    targetLength,
    artifactContent.length,
  );
  if (safeLength >= artifactContent.length) {
    return artifactContent;
  }
  return artifactContent.substring(0, safeLength);
}

@visibleForTesting
Duration resolveWebviewDebugStreamingInterval({
  required Duration totalPlaybackDuration,
  required int chunkCount,
}) {
  if (chunkCount <= 0) {
    return totalPlaybackDuration;
  }
  final milliseconds =
      (totalPlaybackDuration.inMilliseconds / chunkCount).round();
  return Duration(milliseconds: milliseconds.clamp(1, 600000));
}
