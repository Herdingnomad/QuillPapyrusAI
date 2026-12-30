import 'package:flutter/material.dart';
import 'package:mermaid_core/mermaid_core.dart' as core;
import 'package:mermaid_flutter/mermaid_flutter.dart';
import 'package:quill_papyrus_ai/models/app_theme_data.dart';
import 'package:quill_papyrus_ai/theme/gruvbox_theme.dart';

/// Curated Mermaid diagram template that adheres strictly to standard
/// `mermaid.js` syntax so exported `.md` files remain universally portable.
class MermaidDiagramTemplate {
  final String id;
  final String title;
  final String subtitle;
  final IconData icon;
  final String source;

  const MermaidDiagramTemplate({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.source,
  });

  String get fencedMarkdown => '```mermaid\n${source.trim()}\n```';
}

/// Offline Mermaid rendering & export helper backed by pure-Dart `mermaid_core`
/// and `mermaid_flutter`. Keeps `.md` files 100% standard Mermaid Markdown while
/// enabling native Flutter canvas rendering and self-contained `<svg>` exports.
class MermaidService {
  MermaidService._();

  static final RegExp _htmlMermaidBlockRegex = RegExp(
    r'<pre><code class="language-mermaid">([\s\S]*?)</code></pre>',
    caseSensitive: false,
  );

  /// Curated starter templates strictly compliant with `mermaid.js` + `mermaid_core`.
  static const List<MermaidDiagramTemplate> templates = [
    MermaidDiagramTemplate(
      id: 'flowchart',
      title: 'Flowchart',
      subtitle: 'Process steps, decisions, or scene beats',
      icon: Icons.account_tree_outlined,
      source: '''flowchart TD
    A["Opening Scene"] --> B{"Inciting Incident"}
    B -->|"Accepts Call"| C["Rising Action"]
    B -->|"Refuses"| D["Complication"]
    D --> C
    C --> E["Climax"]''',
    ),
    MermaidDiagramTemplate(
      id: 'sequence',
      title: 'Sequence Diagram',
      subtitle: 'Interactions, dialogue flow, or system calls',
      icon: Icons.swap_horiz_rounded,
      source: '''sequenceDiagram
    participant Author
    participant Editor
    participant Vault
    Author->>Editor: Draft chapter
    Editor->>Vault: Auto-save Markdown
    Vault-->>Author: Synced offline''',
    ),
    MermaidDiagramTemplate(
      id: 'timeline',
      title: 'Timeline',
      subtitle: 'Chronology, history, or plot milestones',
      icon: Icons.timeline_rounded,
      source: '''timeline
    title Story Arc Milestones
    Act I : Setup : Inciting Incident
    Act II : Rising Stakes : Midpoint Reversal
    Act III : Climax : Resolution''',
    ),
    MermaidDiagramTemplate(
      id: 'mindmap',
      title: 'Mindmap',
      subtitle: 'Brainstorming themes, ideas, or worldbuilding',
      icon: Icons.hub_outlined,
      source: '''mindmap
  root((Book Concept))
    Characters
      Protagonist
      Antagonist
    Setting
      Geography
      History
    Themes
      Memory
      Identity''',
    ),
    MermaidDiagramTemplate(
      id: 'er',
      title: 'Relationship / ER Diagram',
      subtitle: 'Characters, factions, or data schema',
      icon: Icons.schema_outlined,
      source: '''erDiagram
    CHARACTER ||--o{ SCENE : "appears in"
    CHAPTER ||--|{ SCENE : contains
    CHARACTER }o--o{ FACTION : belongs_to''',
    ),
    MermaidDiagramTemplate(
      id: 'gantt',
      title: 'Gantt Schedule',
      subtitle: 'Writing milestones, deadlines, or project plan',
      icon: Icons.view_timeline_outlined,
      source: '''gantt
    title Manuscript Schedule
    dateFormat YYYY-MM-DD
    section Drafting
    Outline & Research :a1, 2026-01-01, 14d
    First Draft        :after a1, 30d
    section Revision
    Developmental Edit :2026-02-15, 14d''',
    ),
  ];

  /// Infers a clean uppercase badge label for the diagram's first directive line.
  static String detectDiagramLabel(String source) {
    for (final rawLine in source.split('\n')) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('%%')) continue;
      final lower = line.toLowerCase();
      if (lower.startsWith('flowchart') || lower.startsWith('graph')) return 'FLOWCHART';
      if (lower.startsWith('sequencediagram')) return 'SEQUENCE';
      if (lower.startsWith('classdiagram')) return 'CLASS';
      if (lower.startsWith('statediagram')) return 'STATE';
      if (lower.startsWith('erdiagram')) return 'ER DIAGRAM';
      if (lower.startsWith('gantt')) return 'GANTT';
      if (lower.startsWith('pie')) return 'PIE CHART';
      if (lower.startsWith('mindmap')) return 'MINDMAP';
      if (lower.startsWith('timeline')) return 'TIMELINE';
      if (lower.startsWith('journey')) return 'USER JOURNEY';
      if (lower.startsWith('gitgraph')) return 'GIT GRAPH';
      if (lower.startsWith('xychart')) return 'XY CHART';
      if (lower.startsWith('quadrantchart')) return 'QUADRANT';
      if (lower.startsWith('kanban')) return 'KANBAN';
      if (lower.startsWith('sankey')) return 'SANKEY';
      if (lower.startsWith('architecture')) return 'ARCHITECTURE';
      if (lower.startsWith('c4')) return 'C4 DIAGRAM';
      if (lower.startsWith('block')) return 'BLOCK';
      break;
    }
    return 'DIAGRAM';
  }

  /// Builds a [MermaidTheme] matched to the provided Atelier [AppThemeData]
  /// (defaults to the active theme in [GruvboxColors]).
  static MermaidTheme themeForAppTheme([AppThemeData? appTheme]) {
    final t = appTheme ?? GruvboxColors.activeTheme;
    final brightness = t.isDark ? Brightness.dark : Brightness.light;
    final scheme = ColorScheme(
      brightness: brightness,
      primary: t.accent,
      onPrimary: t.isDark ? t.bgHard : Colors.white,
      primaryContainer: t.bg1,
      onPrimaryContainer: t.fg,
      secondary: t.accentSecondary,
      onSecondary: t.isDark ? t.bgHard : Colors.white,
      secondaryContainer: t.bg2,
      onSecondaryContainer: t.fg,
      tertiary: t.purple,
      onTertiary: t.isDark ? t.bgHard : Colors.white,
      tertiaryContainer: t.bg1,
      onTertiaryContainer: t.fg,
      error: t.red,
      onError: t.isDark ? t.bgHard : Colors.white,
      errorContainer: t.bg1,
      onErrorContainer: t.red,
      surface: t.bg,
      onSurface: t.fg,
      surfaceContainerLowest: t.bgHard,
      surfaceContainerLow: t.bg,
      surfaceContainer: t.bg1,
      surfaceContainerHigh: t.bg2,
      surfaceContainerHighest: t.bg3,
      onSurfaceVariant: t.fgMuted,
      outline: t.bg3,
      outlineVariant: t.bg2,
    );
    return MaterialMermaidTheme.fromColorScheme(scheme);
  }

  /// Renders [source] offline to a standalone SVG string via pure-Dart `mermaid_core`.
  /// Returns `null` if [source] is empty or cannot be parsed.
  static String? renderToSvg(String source, {AppThemeData? theme}) {
    final trimmed = source.trim();
    if (trimmed.isEmpty) return null;
    try {
      final renderer = core.Mermaid(
        measurer: const core.ApproximateTextMeasurer(),
        theme: themeForAppTheme(theme),
      );
      final scene = renderer.render(trimmed);
      return core.renderSceneToSvg(scene);
    } catch (_) {
      return null;
    }
  }

  /// Replaces `<pre><code class="language-mermaid">...</code></pre>` blocks in
  /// compiled HTML with self-contained inline `<svg>` diagrams so HTML, EPUB,
  /// and Print exports work 100% offline without external `mermaid.js` scripts.
  static String replaceMermaidCodeBlocksWithSvgHtml(
    String html, {
    AppThemeData? theme,
  }) {
    if (!html.contains('language-mermaid')) return html;

    return html.replaceAllMapped(_htmlMermaidBlockRegex, (match) {
      final rawEncoded = match.group(1) ?? '';
      final decodedSource = _decodeHtmlEntities(rawEncoded).trim();
      final svg = renderToSvg(decodedSource, theme: theme);
      if (svg == null || svg.isEmpty) {
        return match.group(0)!;
      }
      return '<div class="mermaid-diagram">$svg</div>';
    });
  }

  static String _decodeHtmlEntities(String input) {
    return input
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&#x27;', "'")
        .replaceAll('&amp;', '&');
  }
}
