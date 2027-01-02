import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'labs_phone_channel.dart';
import 'labs_phone_models.dart';

/// Platform channel provider for Android Labs phone control.
final labsPhoneChannelProvider = Provider<LabsPhoneChannel>(
  (ref) => MethodChannelLabsPhoneChannel(),
);

/// Reactive UI and runtime state for Labs Phone Control.
@immutable
class LabsPhoneState {
  const LabsPhoneState({
    this.status = const LabsPhoneStatus.unsupported(),
    this.hasLoaded = false,
    this.isRefreshing = false,
    this.isBusy = false,
    this.isRunningSelfCheck = false,
    this.selfCheckReport,
    this.errorMessage,
  });

  final LabsPhoneStatus status;
  final bool hasLoaded;
  final bool isRefreshing;
  final bool isBusy;
  final bool isRunningSelfCheck;
  final LabsPhoneSelfCheckReport? selfCheckReport;
  final String? errorMessage;

  LabsPhoneState copyWith({
    LabsPhoneStatus? status,
    bool? hasLoaded,
    bool? isRefreshing,
    bool? isBusy,
    bool? isRunningSelfCheck,
    LabsPhoneSelfCheckReport? selfCheckReport,
    bool clearSelfCheckReport = false,
    String? errorMessage,
    bool clearErrorMessage = false,
  }) {
    return LabsPhoneState(
      status: status ?? this.status,
      hasLoaded: hasLoaded ?? this.hasLoaded,
      isRefreshing: isRefreshing ?? this.isRefreshing,
      isBusy: isBusy ?? this.isBusy,
      isRunningSelfCheck: isRunningSelfCheck ?? this.isRunningSelfCheck,
      selfCheckReport: clearSelfCheckReport
          ? null
          : (selfCheckReport ?? this.selfCheckReport),
      errorMessage:
          clearErrorMessage ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

/// Manages Labs phone control status, event subscription, self-check, and policies.
class LabsPhoneStatusNotifier extends StateNotifier<LabsPhoneState> {
  LabsPhoneStatusNotifier(this._channel) : super(const LabsPhoneState()) {
    unawaited(refresh());
  }

  final LabsPhoneChannel _channel;
  StreamSubscription<Map<String, dynamic>>? _eventSubscription;

  void _ensureEventSubscription() {
    if (_eventSubscription != null || !mounted) return;
    _eventSubscription = _channel.events().listen(
      (event) {
        if (!mounted) return;
        final nestedStatus = event['status'];
        if (nestedStatus is Map<Object?, Object?>) {
          state = state.copyWith(
            status: LabsPhoneStatus.fromMap(nestedStatus),
            hasLoaded: true,
            clearErrorMessage: true,
          );
          return;
        }
        if (event.containsKey('enabled') && event.containsKey('a11yState')) {
          state = state.copyWith(
            status: LabsPhoneStatus.fromMap(event),
            hasLoaded: true,
            clearErrorMessage: true,
          );
          return;
        }
        unawaited(refresh());
      },
      onError: (Object _) {
        // Ignore transient event channel errors; manual/resume refresh recovers.
      },
    );
  }

  Future<void> refresh() async {
    if (!mounted) return;
    state = state.copyWith(isRefreshing: true);
    try {
      final status = await _channel.getStatus();
      if (!mounted) return;
      state = state.copyWith(
        status: status,
        hasLoaded: true,
        isRefreshing: false,
        clearErrorMessage: true,
      );
      if (status.supported) {
        _ensureEventSubscription();
      }
    } catch (_) {
      if (!mounted) return;
      state = state.copyWith(
        hasLoaded: true,
        isRefreshing: false,
        errorMessage: '无法读取手机操控状态，请重试。',
      );
    }
  }

  Future<bool> setEnabled(bool enabled) async {
    if (!mounted || state.isBusy) return false;
    state = state.copyWith(isBusy: true, clearErrorMessage: true);
    try {
      final updated = await _channel.setEnabled(enabled);
      if (!mounted) return false;
      state = state.copyWith(
        status: updated,
        hasLoaded: true,
        isBusy: false,
      );
      return updated.enabled == enabled;
    } catch (_) {
      if (!mounted) return false;
      state = state.copyWith(
        isBusy: false,
        errorMessage: enabled ? '未能开启手机操控，请稍后重试。' : '未能关闭手机操控，请稍后重试。',
      );
      return false;
    }
  }

  Future<bool> setMode(LabsPhoneMode mode) async {
    if (!mounted || state.isBusy) return false;
    state = state.copyWith(isBusy: true, clearErrorMessage: true);
    try {
      final updated = await _channel.setMode(mode);
      if (!mounted) return false;
      state = state.copyWith(
        status: updated,
        hasLoaded: true,
        isBusy: false,
      );
      return updated.mode == mode;
    } catch (_) {
      if (!mounted) return false;
      state = state.copyWith(
        isBusy: false,
        errorMessage: '协作模式切换失败，请稍后重试。',
      );
      return false;
    }
  }

  Future<bool> setGuidePreferences({
    LabsGuideStyle? guideStyle,
    bool? ttsEnabled,
    bool? autoReturnAfterQuery,
  }) async {
    if (!mounted || state.isBusy) return false;
    state = state.copyWith(isBusy: true, clearErrorMessage: true);
    try {
      final updated = autoReturnAfterQuery != null
          ? await _channel.updateSettings(
              guideStyle: guideStyle,
              ttsEnabled: ttsEnabled,
              autoReturnAfterQuery: autoReturnAfterQuery,
            )
          : await _channel.setGuidePreferences(
              guideStyle: guideStyle,
              ttsEnabled: ttsEnabled,
            );
      if (!mounted) return false;
      state = state.copyWith(
        status: updated,
        hasLoaded: true,
        isBusy: false,
      );
      final styleMatches =
          guideStyle == null || updated.guideStyle == guideStyle;
      final ttsMatches =
          ttsEnabled == null || updated.ttsEnabled == ttsEnabled;
      final autoReturnMatches = autoReturnAfterQuery == null ||
          updated.autoReturnAfterQuery == autoReturnAfterQuery;
      return styleMatches && ttsMatches && autoReturnMatches;
    } catch (_) {
      if (!mounted) return false;
      state = state.copyWith(
        isBusy: false,
        errorMessage: '指引偏好保存失败，请稍后重试。',
      );
      return false;
    }
  }

  Future<bool> updateSettings({
    LabsGuideStyle? guideStyle,
    bool? ttsEnabled,
    bool? autoReturnAfterQuery,
  }) {
    return setGuidePreferences(
      guideStyle: guideStyle,
      ttsEnabled: ttsEnabled,
      autoReturnAfterQuery: autoReturnAfterQuery,
    );
  }

  Future<List<LabsInstalledApp>> listInstalledApps({String? query}) {
    return _channel.listInstalledApps(query: query);
  }

  Future<bool> clearGuide() async {
    try {
      return await _channel.clearGuide();
    } catch (_) {
      return false;
    }
  }

  Future<LabsPhonePolicyUpdateResult> updatePolicies(
    LabsPhonePolicies policies,
  ) async {
    if (!mounted) {
      return const LabsPhonePolicyUpdateResult(ok: false, error: 'disposed');
    }
    state = state.copyWith(isBusy: true, clearErrorMessage: true);
    try {
      final result = await _channel.setPolicies(policies);
      if (!mounted) return result;
      if (result.ok) {
        state = state.copyWith(
          status: result.status ?? state.status.copyWith(policies: policies),
          isBusy: false,
          clearErrorMessage: true,
        );
      } else {
        state = state.copyWith(
          status: result.status ?? state.status,
          isBusy: false,
          errorMessage: result.error ?? '安全策略更新失败。',
        );
      }
      return result;
    } catch (_) {
      if (!mounted) {
        return const LabsPhonePolicyUpdateResult(
          ok: false,
          error: 'policy_update_failed',
        );
      }
      state = state.copyWith(
        isBusy: false,
        errorMessage: '安全策略更新失败，请重试。',
      );
      return const LabsPhonePolicyUpdateResult(
        ok: false,
        error: 'policy_update_failed',
      );
    }
  }

  Future<bool> openSettings(LabsPhoneSettingsTarget target) async {
    try {
      return await _channel.openSettings(target);
    } catch (_) {
      return false;
    }
  }

  Future<LabsPhoneSelfCheckReport?> runSelfCheck() async {
    if (!mounted || state.isRunningSelfCheck) return null;
    state = state.copyWith(isRunningSelfCheck: true, clearErrorMessage: true);
    try {
      final report = await _channel.runSelfCheck();
      if (!mounted) return null;
      state = state.copyWith(
        isRunningSelfCheck: false,
        selfCheckReport: report,
      );
      // Also refresh permission status after running self-check.
      unawaited(refresh());
      return report;
    } catch (_) {
      if (!mounted) return null;
      state = state.copyWith(
        isRunningSelfCheck: false,
        errorMessage: '本机自检执行失败，请重试。',
      );
      return null;
    }
  }

  Future<bool> stopActiveTask() async {
    if (!mounted || state.isBusy) return false;
    state = state.copyWith(isBusy: true, clearErrorMessage: true);
    try {
      final stopped = await _channel.stopActiveTask();
      if (!mounted) return false;
      state = state.copyWith(isBusy: false);
      await refresh();
      return stopped;
    } catch (_) {
      if (!mounted) return false;
      state = state.copyWith(
        isBusy: false,
        errorMessage: '急停指令发送失败，请重试。',
      );
      return false;
    }
  }

  Future<bool> resumeHandoff() => _channel.resumeHandoff();

  Future<bool> submitInterjection(String text) =>
      _channel.submitInterjection(text);

  @override
  void dispose() {
    unawaited(_eventSubscription?.cancel());
    _eventSubscription = null;
    super.dispose();
  }
}

/// Primary provider exposing Labs phone control status and actions.
final labsPhoneStatusProvider =
    StateNotifierProvider<LabsPhoneStatusNotifier, LabsPhoneState>(
  (ref) => LabsPhoneStatusNotifier(ref.watch(labsPhoneChannelProvider)),
);

/// Whether the user has enabled Labs Phone Control.
final labsPhoneEnabledProvider = Provider<bool>(
  (ref) => ref.watch(labsPhoneStatusProvider).status.enabled,
);

/// Latest self-check diagnostic report, if run in this session.
final labsPhoneSelfCheckProvider = Provider<LabsPhoneSelfCheckReport?>(
  (ref) => ref.watch(labsPhoneStatusProvider).selfCheckReport,
);
