import 'package:quill_papyrus_ai/models/file_node.dart';

class WikilinkMatch {
  final String fullMatch;
  final String target;
  final String? displayText;
  final int startIndex;
  final int endIndex;

  WikilinkMatch({
    required this.fullMatch,
    required this.target,
    this.displayText,
    required this.startIndex,
    required this.endIndex,
  });
}

class WikilinkService {
  // Negative lookbehind prevents matching inside ![[media]] embeds
  static final RegExp _wikilinkExp = RegExp(r'(?<!\!)\[\[(.*?)(?:\|(.*?))?\]\]');
  static final RegExp _mediaWikilinkExp = RegExp(r'!\[\[(.*?)(?:\|(.*?))?\]\]');

  static List<WikilinkMatch> findWikilinks(String content) {
    final matches = <WikilinkMatch>[];
    for (final match in _wikilinkExp.allMatches(content)) {
      matches.add(WikilinkMatch(
        fullMatch: match.group(0)!,
        target: match.group(1)!,
        displayText: match.group(2),
        startIndex: match.start,
        endIndex: match.end,
      ));
    }
    return matches;
  }

  static List<WikilinkMatch> findMediaWikilinks(String content) {
    final matches = <WikilinkMatch>[];
    for (final match in _mediaWikilinkExp.allMatches(content)) {
      matches.add(WikilinkMatch(
        fullMatch: match.group(0)!,
        target: match.group(1)!,
        displayText: match.group(2),
        startIndex: match.start,
        endIndex: match.end,
      ));
    }
    return matches;
  }

  static bool isMediaTarget(String target) {
    final lower = target.toLowerCase();
    return lower.endsWith('.png') ||
        lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.webp') ||
        lower.endsWith('.gif') ||
        lower.endsWith('.svg') ||
        lower.endsWith('.m4a') ||
        lower.endsWith('.aac') ||
        lower.endsWith('.wav') ||
        lower.endsWith('.mp3') ||
        lower.endsWith('.ogg') ||
        lower.endsWith('.flac');
  }

  static String? resolveWikilink(String target, FileNode workspaceRoot) {
    // Strip optional #heading anchor
    final withoutAnchor = target.split('#').first.trim();
    if (withoutAnchor.isEmpty) return null;

    final normalizedTarget = withoutAnchor.replaceAll(r'\', '/').toLowerCase();
    final hasSlash = normalizedTarget.contains('/');

    final candidates = <String>{
      normalizedTarget,
      if (!normalizedTarget.endsWith('.md')) '$normalizedTarget.md',
      if (!normalizedTarget.endsWith('.markdown')) '$normalizedTarget.markdown',
      if (!normalizedTarget.endsWith('.textbundle')) '$normalizedTarget.textbundle',
    };

    FileNode? findMatch(FileNode node) {
      final isDoc = !node.isDirectory || node.isTextBundle;
      if (isDoc) {
        final nodeName = node.name.toLowerCase();
        final nodePath = node.path.replaceAll(r'\', '/').toLowerCase();
        if (hasSlash) {
          if (candidates.contains(nodePath)) return node;
        } else {
          if (candidates.contains(nodeName)) return node;
        }
      }
      if (node.isDirectory && !node.isTextBundle) {
        for (final child in node.children) {
          final match = findMatch(child);
          if (match != null) return match;
        }
      }
      return null;
    }

    final match = findMatch(workspaceRoot);
    return match?.uri;
  }

  static String renderWikilinksToMarkdown(String content, FileNode workspaceRoot) {
    return content.replaceAllMapped(_wikilinkExp, (match) {
      final target = match.group(1)!;
      final display = match.group(2) ?? target;
      final resolvedUri = resolveWikilink(target, workspaceRoot);

      if (resolvedUri != null) {
        final safeUri = resolvedUri.replaceAll(r'\', '/').replaceAll(' ', '%20');
        return '[$display]($safeUri)';
      } else {
        return '<span class="unresolved-wikilink">$display</span>';
      }
    });
  }
}
