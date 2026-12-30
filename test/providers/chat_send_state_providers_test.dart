import 'package:ai_chat/providers/chat_send_state_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('chatSendStateProvider', () {
    test('默认处于 idle 且未生成', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      expect(container.read(sendPhaseProvider), ChatSendPhase.idle);
      expect(container.read(isGeneratingProvider), isFalse);
    });

    test('更新统一状态后派生 provider 同步变化', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      container.read(selectedChatSendNotifierProvider).update(
            phase: ChatSendPhase.streamingResponse,
            isGenerating: true,
          );

      expect(
          container.read(sendPhaseProvider), ChatSendPhase.streamingResponse);
      expect(container.read(isGeneratingProvider), isTrue);
    });

    test('进入流式回复阶段会清理 transient 重试文案', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final notifier = container.read(selectedChatSendNotifierProvider);
      notifier.update(
        phase: ChatSendPhase.preparing,
        isGenerating: false,
        statusText: '请求失败，正在重试 1/5',
      );

      notifier.update(
        phase: ChatSendPhase.streamingResponse,
        isGenerating: true,
      );

      final state = container.read(chatSendStateProvider);
      expect(state.phase, ChatSendPhase.streamingResponse);
      expect(state.isGenerating, isTrue);
      expect(state.statusText, isNull);
    });

    test('完成信号按会话保留，并在下次排队或准备时清除', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final owner = chatSendStateForGroupProvider(1);
      final notifier = container.read(owner.notifier);
      expect(container.read(owner).completedTurnId, isNull);

      notifier.recordCompletedTurn(17);
      notifier.update(phase: ChatSendPhase.idle, isGenerating: false);
      expect(container.read(owner).completedTurnId, 17);
      expect(container.read(chatSendStateForGroupProvider(2)).completedTurnId,
          isNull);

      notifier.setPhase(ChatSendPhase.queued);
      expect(container.read(owner).completedTurnId, isNull);
      notifier.recordCompletedTurn(18);
      notifier.update(phase: ChatSendPhase.preparing);
      expect(container.read(owner).completedTurnId, isNull);
    });
  });
}
