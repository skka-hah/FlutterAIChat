import '../../models/skill/github_skill_source.dart';

class GitHubSkillSourceFormatException implements Exception {
  final String message;

  const GitHubSkillSourceFormatException(this.message);

  @override
  String toString() => 'GitHubSkillSourceFormatException: $message';
}

class GitHubSkillSourceResolver {
  const GitHubSkillSourceResolver();

  static final _repositorySegment = RegExp(r'^[a-zA-Z0-9_.-]+$');

  GitHubSkillSource resolve(String input) {
    final uri = Uri.tryParse(input.trim());
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host != 'github.com' ||
        uri.userInfo.isNotEmpty ||
        uri.hasPort ||
        uri.pathSegments.length < 2) {
      throw const GitHubSkillSourceFormatException('Unsupported GitHub URL.');
    }

    final owner = uri.pathSegments[0];
    final repo = uri.pathSegments[1];
    if (!_repositorySegment.hasMatch(owner) ||
        !_repositorySegment.hasMatch(repo) ||
        owner == '.' ||
        owner == '..' ||
        repo == '.' ||
        repo == '..') {
      throw const GitHubSkillSourceFormatException('Unsupported GitHub URL.');
    }

    if (uri.pathSegments.length == 2) {
      return GitHubSkillSource(owner: owner, repo: repo);
    }

    if (uri.pathSegments.length >= 5 && uri.pathSegments[2] == 'tree') {
      final ref = uri.pathSegments[3];
      final directory = uri.pathSegments.sublist(4);
      if (ref.isEmpty ||
          directory.any((part) =>
              part.isEmpty ||
              part == '.' ||
              part == '..' ||
              part.contains('/'))) {
        throw const GitHubSkillSourceFormatException('Unsupported GitHub URL.');
      }
      return GitHubSkillSource(
        owner: owner,
        repo: repo,
        ref: ref,
        subdirectory: directory.join('/'),
      );
    }

    throw const GitHubSkillSourceFormatException('Unsupported GitHub URL.');
  }
}
