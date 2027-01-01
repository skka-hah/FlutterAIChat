class ChatTimelineOrderAnchorStore {
  final Map<String, ChatTimelineOrderAnchor> _anchors =
      <String, ChatTimelineOrderAnchor>{};

  ChatTimelineOrderAnchor remember({
    required String logicalId,
    required int anchorMicros,
    required int sequence,
  }) {
    return _anchors.putIfAbsent(
      logicalId,
      () => ChatTimelineOrderAnchor(
        anchorMicros: anchorMicros,
        sequence: sequence,
      ),
    );
  }

  void retainLogicalIds(Set<String> logicalIds) {
    _anchors.removeWhere((key, _) => !logicalIds.contains(key));
  }
}

class ChatTimelineOrderAnchor {
  const ChatTimelineOrderAnchor({
    required this.anchorMicros,
    required this.sequence,
  });

  final int anchorMicros;
  final int sequence;
}
