# Multimodal Tool Loop, CapabilityRouter, On-Demand Assets, and Lightweight Video Inspection

## Overview

This specification documents the Wave 1 and Wave 2 multimodal and capability-routing architecture in Flutter AI Chat. It defines stable module boundaries, cross-platform compliance rules, and verification commands across Standard and host-native bridges.

## Wave 1 Foundation: Multimodal Context & Deferred Tool Discovery

1. **Typed Multimodal Content Parts**:
   - [model_content_part.dart](../../../lib/models/context/model_content_part.dart) defines the sealed `ModelContentPart` hierarchy (`TextContentPart`, `ImageContentPart`) with tile-based vision token estimation for context budgeting.
   - [image_payload_normalizer.dart](../../../lib/services/attachments/image_payload_normalizer.dart) inspects PNG/JPEG/WebP headers in pure Dart, enforces the inline byte ceiling (4 MiB) and edge limit, and prepares normalized `data_url` payloads.
   - [chat_attachment_host_file_resolver.dart](../../../lib/services/attachments/chat_attachment_host_file_resolver.dart) resolves ephemeral outbound image payloads for both user attachments and multimodal tool results while enforcing canonical sandbox containment.
   - All three protocol adapters (`SdkAnthropicMessagesAdapter`, `SdkResponsesAdapter`, `SdkChatCompletionsAdapter`) emit multimodal tool results without leaking host filesystem paths or persisting inline base64 blobs into storage.
2. **Deferred Tool Discovery (`tool_search` & `call_tool`)**:
   - [tool_definition.dart](../../../lib/models/tool/tool_definition.dart) adds `deferLoading`, `deferredCategory`, and `searchKeywords`.
   - [tool_search_tool_handler.dart](../../../lib/tools/handlers/tool_search_tool_handler.dart), [call_tool_handler.dart](../../../lib/tools/handlers/call_tool_handler.dart), and [tool_search_result_formatter.dart](../../../lib/services/tool_search_result_formatter.dart) keep the eager wire tool schema list compact and prompt-cache-stable while allowing on-demand discovery and policy-checked invocation of deferred built-in and `mcp__*` tools.

## Wave 2 Architecture: CapabilityRouter, On-Demand Assets & Multimodal Inspection

```mermaid
flowchart TD
    Agent["TurnHarness / call_tool"] --> DocTool["inspect_document (Track C)"]
    Agent --> VidTool["inspect_video (Track D)"]
    VidTool --> VidSvc["VideoInspectionService"]
    VidSvc --> Router["CapabilityRouter"]
    Router --> Native["NativePlatform (MediaHostBridge)"]
    Router --> Pure["PureDart"]
    Router --> Ext["DynamicExtension (OnDemandAssetManager)"]
    Router --> Mcp["RemoteMcp"]
    VidSvc --> Norm["ImagePayloadNormalizer (Wave 1)"]
    VidSvc --> STT["Optional VideoAudioTranscriber"]
    VidTool --> Fmt["VideoInspectionResultFormatter"]
```

### 1. Unified `CapabilityRouter`

- Defined in [host_capability.dart](../../../lib/services/capabilities/host_capability.dart).
- Backend tiers are evaluated in deterministic priority order:
  1. `CapabilityBackendKind.nativePlatform`
  2. `CapabilityBackendKind.pureDart`
  3. `CapabilityBackendKind.dynamicExtension`
  4. `CapabilityBackendKind.remoteMcp`
- Within the same tier, higher `CapabilityProvider.priority` runs first, with registration order as the tie-breaker.
- Each provider probes `CapabilityAvailability` (`CapabilityReady`, `CapabilityInstallable`, `CapabilityRemoteAvailable`, `CapabilityUnsupported`).
- `CapabilityRouter.execute` runs the highest-priority `CapabilityReady` provider; if none is ready, it surfaces the best actionable status (`installable` > `remoteAvailable` > `unsupported`) with honest host limitation details.

### 2. On-Demand Non-Executable Asset Manager

- Defined in [on_demand_asset_manager.dart](../../../lib/services/capabilities/on_demand_asset_manager.dart).
- Manages verifiable, **non-executable** data and model assets (`model`, `font`, `template`, `data`) such as offline OCR/ASR weights, CJK font packs, and document templates.
- Storage layout: `<appPrivateRoot>/extensions/assets/<id>/<version>/`, strictly outside agent `/workspaces/` so model file tools cannot read, overwrite, or exfiltrate installed extensions.
- Safety invariants:
  - Refuses unconfirmed installs (`confirmation_required`).
  - Validates semantic `minAppVersion` (`incompatible_app_version`).
  - Streams into a staging file, verifies exact `sizeBytes` and `SHA-256` digest, and rolls back staging files on mismatch or cancellation.
  - Commits payload and `receipt.json` atomically; `listInstalled()` and `uninstall(assetId)` support Settings storage management.

### 3. Document & Video Inspection Capabilities

- **Document Inspection (`inspect_document`, Track C)**: Deferred tool (`lib/tools/handlers/inspect_document_tool_handler.dart`, `lib/services/documents/`) for structured text/page/render inspection of local sandbox documents reusing shared document extraction and `ImagePayloadNormalizer`.
- **Lightweight Video Inspection (`inspect_video`, Track D)**:
  - Host bridge contract: [video_media_host_bridge.dart](../../../lib/services/media/video_media_host_bridge.dart) over MethodChannel `ai_chat/media_host`.
  - Native platform bridges (zero third-party FFmpeg/GPL binaries, hardware accelerated, background queues):
    - Android: [MediaHostBridge.kt](../../../android/app/src/main/kotlin/com/skka/ai_chat/MediaHostBridge.kt) (`MediaMetadataRetriever`, `MediaExtractor`, `MediaCodec`).
    - iOS: [MediaHostBridge.swift](../../../ios/Runner/MediaHostBridge.swift) (`AVURLAsset`, `AVAssetImageGenerator`, `AVAssetReader` -> 16 kHz mono PCM16).
  - Shared service: [video_inspection_service.dart](../../../lib/services/media/video_inspection_service.dart) enforces `FileToolPathPolicy` + canonical symlink verification, 50 MiB file ceiling (`video_too_large`), 180 s duration ceiling (`video_too_long`), supported container extensions (`.mp4`, `.mov`, `.m4v`, `.webm`, `.mkv`), two-stage sampling:
    - `overview`: up to 6 (default 4) evenly distributed interior keyframes normalized to `maxDimension: 1024`, plus optional bounded audio transcript (`<= 4000` runes) via injectable `VideoAudioTranscriber`.
    - `segment`: validated `0 <= start_sec < end_sec <= duration` with window `<= 30 s`, up to 4 (default 3) higher-resolution frames (`maxDimension: 1536`).
  - Deferred tool & formatter: [inspect_video_tool_handler.dart](../../../lib/tools/handlers/inspect_video_tool_handler.dart) and [video_inspection_result_formatter.dart](../../../lib/services/media/video_inspection_result_formatter.dart) (`deferLoading: true`, `deferredCategory: 'media'`, `isConcurrencySafe: true`, `canReadAlongsideQuestion: true`, `supportedPlatforms: ['android', 'ios', 'macos']`).

## Platform Compliance & Extension Boundaries

| Extension Surface | Android | iOS | Web / Desktop | Policy / Store Boundary |
| --- | --- | --- | --- | --- |
| Built-in OS Frameworks (`nativePlatform`) | `MediaMetadataRetriever` / `MediaCodec`, ML Kit, Event/Calendar | `AVFoundation`, `Vision`, `EventKit` | macOS `AVFoundation` (where wired); Web unsupported | Zero third-party binary bloat; must degrade honestly when unavailable |
| On-Demand Data Assets (`dynamicExtension` / `OnDemandAssetManager`) | Allowed (models, fonts, templates) | Allowed (non-executable data/models only) | Supported where private FS exists | **iOS App Store Guideline 2.5.2**: never download executable code, bytecode, or native `.dylib`/`.framework`; data/model files only |
| Dynamic Code Modules | Android Dynamic Feature Modules (Play Feature Delivery) only via store channel | Prohibited (must bundle statically at build time) | N/A | Never side-load executable DEX/SO outside Play Delivery; keep Standard free of Labs |
| Heavy / Cloud Compute (`remoteMcp`) | Supported via user-configured Remote MCP | Supported via user-configured Remote MCP | Supported via user-configured Remote MCP | Untrusted external data; subject to [remote-mcp-boundary.md](../../architecture/remote-mcp-boundary.md) and explicit approval policies |

## Verification Commands

```bash
fvm dart analyze analysis_options.yaml lib test integration_test scripts tool
fvm dart run tool/check_product_imports.dart
fvm flutter test --no-pub test/services/capabilities/host_capability_router_test.dart \
  test/services/media/video_inspection_service_test.dart \
  test/tools/handlers/inspect_video_tool_handler_test.dart \
  test/services/wave1_multimodal_deferred_integration_test.dart \
  test/scripts/documentation_test.dart
python3 scripts/lint_private_paths.py --all
```

## Related Documentation

- [AI-Native Host Capability Reuse](../../architecture/host-capabilities-and-ai-native-reuse.md)
- [Remote MCP Boundary](../../architecture/remote-mcp-boundary.md)
- [File Sandbox Architecture](../../architecture/file-sandbox-architecture.md)
