import 'package:material_ui/material_ui.dart';
import 'package:mermaid_core/mermaid_core.dart' as core;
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

  /// Builds a [core.MermaidTheme] matched to the provided Atelier [AppThemeData]
  /// (defaults to the active theme in [GruvboxColors]).
  static core.MermaidTheme themeForAppTheme([AppThemeData? appTheme]) {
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
    return _mermaidThemeFromColorScheme(scheme);
  }

  /// Maps a `material_ui` [ColorScheme] directly to a [core.MermaidTheme],
  /// matching `MaterialMermaidTheme.fromColorScheme` without requiring legacy
  /// `package:flutter/material.dart` types.
  static core.MermaidTheme _mermaidThemeFromColorScheme(ColorScheme scheme) {
    final fallback = scheme.brightness == Brightness.dark
        ? core.MermaidTheme.darkTheme
        : core.MermaidTheme.defaultTheme;
    final fills = <Color>[
      scheme.primaryContainer,
      scheme.secondaryContainer,
      scheme.tertiaryContainer,
      scheme.errorContainer,
      scheme.primary,
      scheme.secondary,
      scheme.tertiary,
      scheme.error,
      scheme.surfaceContainerHighest,
      scheme.surfaceContainerHigh,
      scheme.surfaceContainer,
      scheme.surfaceContainerLow,
    ];
    final labels = <Color>[
      scheme.onPrimaryContainer,
      scheme.onSecondaryContainer,
      scheme.onTertiaryContainer,
      scheme.onErrorContainer,
      scheme.onPrimary,
      scheme.onSecondary,
      scheme.onTertiary,
      scheme.onError,
      scheme.onSurface,
      scheme.onSurface,
      scheme.onSurface,
      scheme.onSurface,
    ];
    final peers = <Color>[
      scheme.primary,
      scheme.secondary,
      scheme.tertiary,
      scheme.error,
      scheme.primaryContainer,
      scheme.secondaryContainer,
      scheme.tertiaryContainer,
      scheme.errorContainer,
      scheme.outline,
      scheme.outlineVariant,
      scheme.onSurfaceVariant,
      scheme.onSurface,
    ];
    final gitLabels = <Color>[...labels.skip(4).take(4), ...labels.take(4)];
    final pieFills = <Color>[
      ...fills.take(4),
      ...fills.skip(8),
      ...fills.take(4),
    ];

    core.Color c(Color value) => core.Color(value.toARGB32());

    return core.MermaidTheme(
      background: c(scheme.surface),
      primaryColor: c(scheme.primaryContainer),
      primaryTextColor: c(scheme.onPrimaryContainer),
      primaryBorderColor: c(scheme.primary),
      secondaryColor: c(scheme.secondaryContainer),
      lineColor: c(scheme.onSurfaceVariant),
      arrowheadColor: c(scheme.onSurfaceVariant),
      textColor: c(scheme.onSurface),
      nodeBorder: c(scheme.outline),
      mainBkg: c(scheme.primaryContainer),
      clusterBkg: c(scheme.surfaceContainerLow),
      clusterBorder: c(scheme.outlineVariant),
      titleColor: c(scheme.onSurface),
      edgeLabelBackground: c(scheme.surfaceContainerHigh),
      fontFamily: fallback.fontFamily,
      fontSize: fallback.fontSize,
      cScale0: c(fills[0]),
      cScale1: c(fills[1]),
      cScale2: c(fills[2]),
      cScale3: c(fills[3]),
      cScale4: c(fills[4]),
      cScale5: c(fills[5]),
      cScale6: c(fills[6]),
      cScale7: c(fills[7]),
      cScale8: c(fills[8]),
      cScale9: c(fills[9]),
      cScale10: c(fills[10]),
      cScale11: c(fills[11]),
      cScaleInv0: c(labels[0]),
      cScaleInv1: c(labels[1]),
      cScaleInv2: c(labels[2]),
      cScaleInv3: c(labels[3]),
      cScaleInv4: c(labels[4]),
      cScaleInv5: c(labels[5]),
      cScaleInv6: c(labels[6]),
      cScaleInv7: c(labels[7]),
      cScaleInv8: c(labels[8]),
      cScaleInv9: c(labels[9]),
      cScaleInv10: c(labels[10]),
      cScaleInv11: c(labels[11]),
      cScaleLabel0: c(labels[0]),
      cScaleLabel1: c(labels[1]),
      cScaleLabel2: c(labels[2]),
      cScaleLabel3: c(labels[3]),
      cScaleLabel4: c(labels[4]),
      cScaleLabel5: c(labels[5]),
      cScaleLabel6: c(labels[6]),
      cScaleLabel7: c(labels[7]),
      cScaleLabel8: c(labels[8]),
      cScaleLabel9: c(labels[9]),
      cScaleLabel10: c(labels[10]),
      cScaleLabel11: c(labels[11]),
      cScalePeer0: c(peers[0]),
      cScalePeer1: c(peers[1]),
      cScalePeer2: c(peers[2]),
      cScalePeer3: c(peers[3]),
      cScalePeer4: c(peers[4]),
      cScalePeer5: c(peers[5]),
      cScalePeer6: c(peers[6]),
      cScalePeer7: c(peers[7]),
      cScalePeer8: c(peers[8]),
      cScalePeer9: c(peers[9]),
      cScalePeer10: c(peers[10]),
      cScalePeer11: c(peers[11]),
      pie1: c(pieFills[0]),
      pie2: c(pieFills[1]),
      pie3: c(pieFills[2]),
      pie4: c(pieFills[3]),
      pie5: c(pieFills[4]),
      pie6: c(pieFills[5]),
      pie7: c(pieFills[6]),
      pie8: c(pieFills[7]),
      pie9: c(pieFills[8]),
      pie10: c(pieFills[9]),
      pie11: c(pieFills[10]),
      pie12: c(pieFills[11]),
      pieStrokeColor: c(scheme.outline),
      pieOuterStrokeColor: c(scheme.outline),
      pieSectionTextColor: c(scheme.onSurface),
      pieLegendTextColor: c(scheme.onSurface),
      pieTitleTextColor: c(scheme.onSurface),
      git0: c(peers[0]),
      git1: c(peers[1]),
      git2: c(peers[2]),
      git3: c(peers[3]),
      git4: c(peers[4]),
      git5: c(peers[5]),
      git6: c(peers[6]),
      git7: c(peers[7]),
      gitInv0: c(gitLabels[0]),
      gitInv1: c(gitLabels[1]),
      gitInv2: c(gitLabels[2]),
      gitInv3: c(gitLabels[3]),
      gitInv4: c(gitLabels[4]),
      gitInv5: c(gitLabels[5]),
      gitInv6: c(gitLabels[6]),
      gitInv7: c(gitLabels[7]),
      gitBranchLabel0: c(gitLabels[0]),
      gitBranchLabel1: c(gitLabels[1]),
      gitBranchLabel2: c(gitLabels[2]),
      gitBranchLabel3: c(gitLabels[3]),
      gitBranchLabel4: c(gitLabels[4]),
      gitBranchLabel5: c(gitLabels[5]),
      gitBranchLabel6: c(gitLabels[6]),
      gitBranchLabel7: c(gitLabels[7]),
      commitLabelColor: c(scheme.onSecondaryContainer),
      commitLabelBackground: c(scheme.secondaryContainer),
      tagLabelColor: c(scheme.onTertiaryContainer),
      tagLabelBackground: c(scheme.tertiaryContainer),
      tagLabelBorder: c(scheme.tertiary),
      actorBkg: c(scheme.primaryContainer),
      actorBorder: c(scheme.primary),
      actorTextColor: c(scheme.onPrimaryContainer),
      actorLineColor: c(scheme.outline),
      signalColor: c(scheme.onSurfaceVariant),
      signalTextColor: c(scheme.onSurface),
      labelBoxBkgColor: c(scheme.secondaryContainer),
      labelBoxBorderColor: c(scheme.secondary),
      labelTextColor: c(scheme.onSecondaryContainer),
      loopTextColor: c(scheme.onSurface),
      noteBkgColor: c(scheme.tertiaryContainer),
      noteBorderColor: c(scheme.tertiary),
      noteTextColor: c(scheme.onTertiaryContainer),
      activationBkgColor: c(scheme.surfaceContainerHighest),
      activationBorderColor: c(scheme.outline),
      fillType0: c(fills[0]),
      fillType1: c(fills[1]),
      fillType2: c(fills[2]),
      fillType3: c(fills[3]),
      fillType4: c(fills[8]),
      fillType5: c(fills[9]),
      fillType6: c(fills[10]),
      fillType7: c(fills[11]),
      quadrant1Fill: c(fills[0]),
      quadrant2Fill: c(fills[1]),
      quadrant3Fill: c(fills[2]),
      quadrant4Fill: c(fills[8]),
      quadrant1TextFill: c(labels[0]),
      quadrant2TextFill: c(labels[1]),
      quadrant3TextFill: c(labels[2]),
      quadrant4TextFill: c(labels[8]),
      quadrantPointFill: c(scheme.primary),
      quadrantPointTextFill: c(scheme.onSurface),
      quadrantXAxisTextFill: c(scheme.onSurface),
      quadrantYAxisTextFill: c(scheme.onSurface),
      quadrantInternalBorderStrokeFill: c(scheme.outlineVariant),
      quadrantExternalBorderStrokeFill: c(scheme.outline),
      quadrantTitleFill: c(scheme.onSurface),
      attributeBackgroundColorOdd: c(scheme.surfaceContainerLowest),
      attributeBackgroundColorEven: c(scheme.surfaceContainerLow),
      rowOdd: c(scheme.surfaceContainerLowest),
      rowEven: c(scheme.surfaceContainerLow),
      venn1: c(fills[0]),
      venn2: c(fills[1]),
      venn3: c(fills[2]),
      venn4: c(fills[3]),
      venn5: c(fills[4]),
      venn6: c(fills[5]),
      venn7: c(fills[6]),
      venn8: c(fills[7]),
      vennTitleTextColor: c(scheme.onSurface),
      vennSetTextColor: c(scheme.onSurface),
      requirementBackground: c(scheme.primaryContainer),
      requirementBorderColor: c(scheme.primary),
      requirementTextColor: c(scheme.onPrimaryContainer),
      relationColor: c(scheme.onSurfaceVariant),
      relationLabelBackground: c(scheme.surfaceContainerHigh),
      relationLabelColor: c(scheme.onSurface),
      xyChartPlotColorPalette: fills.map(c).toList(growable: false),
    );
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
