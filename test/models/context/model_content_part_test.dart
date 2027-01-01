import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/context/model_content_part.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/services/session_token_budget_service.dart';
import 'package:flutter_test/flutter_test.dart';

ChatAttachment _image({
  String id = 'img-1',
  int? width,
  int? height,
}) {
  return ChatAttachment.image(
    localId: id,
    fileName: '$id.png',
    mimeType: 'image/png',
    status: ChatAttachmentStatus.ready,
    providerFileRefJson: {
      'data_url': 'data:image/png;base64,AAAA',
      if (width != null) 'width': width,
      if (height != null) 'height': height,
    },
  );
}

void main() {
  group('ModelContentPart', () {
    test('TextContentPart estimates tokens using length ~/ 4', () {
      expect(const TextContentPart('').estimatedTokens, 0);
      expect(const TextContentPart('abcd').estimatedTokens, 1);
      expect(TextContentPart('a' * 40).estimatedTokens, 10);
    });

    test('ImageContentPart estimates low detail as 85 tokens', () {
      final lowKnown = ImageContentPart(
        _image(),
        width: 4096,
        height: 4096,
        detail: 'low',
      );
      final lowUnknown = ImageContentPart(_image(), detail: 'LOW');

      expect(lowKnown.estimatedTokens, 85);
      expect(lowUnknown.estimatedTokens, 85);
    });

    test('ImageContentPart uses tile-based estimation for known dimensions',
        () {
      // 400x300 -> 1x1 tile -> 85 + 170 = 255
      expect(
        ImageContentPart(_image(), width: 400, height: 300).estimatedTokens,
        255,
      );
      // 1024x1024 -> shortest side scaled to 768 -> 768x768 -> 2x2 tiles -> 765
      expect(
        ImageContentPart(_image(), width: 1024, height: 1024).estimatedTokens,
        765,
      );
      // 2048x4096 -> fit 2048 => 1024x2048 -> shortest to 768 => 768x1536 -> 2x3 tiles -> 1105
      expect(
        ImageContentPart(_image(), width: 2048, height: 4096).estimatedTokens,
        1105,
      );
    });

    test('ImageContentPart reads dimensions from attachment metadata fallback',
        () {
      final smallFromMeta = ImageContentPart(_image(width: 400, height: 300));
      final unknown = ImageContentPart(_image());

      expect(smallFromMeta.estimatedTokens, 255);
      expect(unknown.estimatedTokens, 765);
    });
  });

  group('SyntheticCarrier multimodal parts & SessionTokenBudgetService', () {
    test('SyntheticCarrier.toolResult carries image parts and accounts for image tokens',
        () {
      const textOnly = SyntheticCarrier.toolResult(
        toolCallId: 'call_1',
        content: 'Read path: /workspaces/.default/chart.png',
      );
      final withImage = SyntheticCarrier.toolResult(
        toolCallId: 'call_1',
        content: 'Read path: /workspaces/.default/chart.png',
        attachments: [_image(width: 1024, height: 1024)],
      );

      expect(withImage.parts, hasLength(2));
      expect(withImage.parts.first, isA<TextContentPart>());
      expect(withImage.parts.last, isA<ImageContentPart>());
      expect(withImage.estimatedTokens, textOnly.estimatedTokens + 765);

      final budget = SessionTokenBudgetService();
      expect(
        budget.estimateCarriersTokens([withImage]),
        greaterThan(budget.estimateCarriersTokens([textOnly])),
      );
      expect(
        budget.estimateCarriersTokens([withImage]) -
            budget.estimateCarriersTokens([textOnly]),
        765,
      );
    });

    test('SyntheticCarrier.fromParts preserves text, attachments, and explicit detail',
        () {
      final lowImg = _image(id: 'low-1', width: 2048, height: 2048);
      final carrier = SyntheticCarrier.fromParts(
        role: SyntheticRole.user,
        parts: [
          const TextContentPart('Inspect this'),
          ImageContentPart(lowImg, detail: 'low'),
        ],
      );

      expect(carrier.content, 'Inspect this');
      expect(carrier.attachments, hasLength(1));
      expect(carrier.attachments.single.localId, 'low-1');
      expect(carrier.estimatedTokens, 'Inspect this'.length ~/ 4 + 85);
    });

    test('SessionTokenBudgetService.estimateMessagesTokens includes image attachments',
        () {
      final budget = SessionTokenBudgetService();
      final textOnly = ChatMessage(text: 'Describe this', role: MessageRole.user);
      final withImage = ChatMessage(
        text: 'Describe this',
        role: MessageRole.user,
        attachments: [_image(width: 400, height: 300)],
      );

      expect(
        budget.estimateMessagesTokens([withImage]) -
            budget.estimateMessagesTokens([textOnly]),
        255,
      );
    });
  });
}
