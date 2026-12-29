import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:quill_papyrus_ai/models/ai_skill.dart';
import 'package:yaml/yaml.dart';

/// Parses, discovers, and formats Markdown-based AI skills (`SKILL.md`).
class SkillService {
  static const List<AiSkill> builtInSkills = [
    AiSkill(
      id: 'meeting-notes',
      name: 'Meeting Notes',
      description: 'Turns rough notes or voice transcripts into structured decisions and action items.',
      isBuiltIn: true,
      instructions: '''# Meeting Notes Skill

When the user provides rough notes, bullet points, or a voice transcript:
1. Organize the output into clean Markdown with these sections:
   - `## Summary` (2–3 sentences)
   - `## Key Decisions` (bulleted list)
   - `## Action Items` (Markdown checkboxes `- [ ] Owner — Task (Due if mentioned)`)
   - `## Open Questions` (only if unresolved questions exist)
2. Preserve facts, dates, and names accurately without inventing details.
3. Keep formatting concise and scannable.''',
    ),
    AiSkill(
      id: 'action-items',
      name: 'Action Extractor',
      description: 'Extracts concrete tasks, owners, and deadlines into a prioritized checklist.',
      isBuiltIn: true,
      instructions: '''# Action Extractor Skill

Extract every actionable task from the user's message, active note, or transcript:
1. Output a clean Markdown checklist grouped by priority (`### High Priority`, `### Next Up`, `### Later`) only when multiple priorities exist.
2. Start each task with an action verb using `- [ ] `.
3. Include owners (`@name`) or deadlines if mentioned.
4. Omit fluff or commentary outside the checklist unless clarification is needed.''',
    ),
    AiSkill(
      id: 'daily-review',
      name: 'Daily Log',
      description: 'Organizes thoughts, wins, blockers, and tomorrow\'s priorities into a daily entry.',
      isBuiltIn: true,
      instructions: '''# Daily Log Skill

Turn the user's update or voice memo into a clean daily log entry:
1. Structure with:
   - `## Highlights & Completed`
   - `## Notes & Observations`
   - `## Blockers / Follow-ups`
   - `## Top Priorities Next` (`- [ ]` checkboxes, max 3–5 items)
2. Keep the tone practical, clear, and faithful to the user's own phrasing.''',
    ),
    AiSkill(
      id: 'research-brief',
      name: 'Research Brief',
      description: 'Distills notes, documents, or attached images into key findings and next steps.',
      isBuiltIn: true,
      instructions: '''# Research Brief Skill

Synthesize the provided material (notes, workspace context, or attached image/audio) into a structured brief:
1. Start with a 2-sentence `## TL;DR`.
2. Follow with `## Key Findings` (concise bullets citing specific details).
3. Add `## Trade-offs & Risks` if comparing options.
4. End with `## Recommended Next Steps` as checkboxes (`- [ ]`).''',
    ),
  ];

  /// Loads built-in example skills merged with any custom workspace skills found under
  /// `<workspaceRoot>/.skills/` or `<workspaceRoot>/skills/`.
  /// Workspace skills with the same `id` override built-in skills.
  Future<List<AiSkill>> loadSkills({String? workspaceRoot}) async {
    final Map<String, AiSkill> byId = {
      for (final skill in builtInSkills) skill.id: skill,
    };

    if (workspaceRoot != null && workspaceRoot.isNotEmpty) {
      // Load skills/ first, then .skills/ so UI-edited .skills/ entries take precedence
      final candidateDirs = [
        Directory(p.join(workspaceRoot, 'skills')),
        Directory(p.join(workspaceRoot, '.skills')),
      ];

      for (final dir in candidateDirs) {
        try {
          if (!await dir.exists()) continue;
          await for (final entity in dir.list(followLinks: false)) {
            if (entity is Directory) {
              File? skillFile;
              final exactFile = File(p.join(entity.path, 'SKILL.md'));
              if (await exactFile.exists()) {
                skillFile = exactFile;
              } else {
                // Case-insensitive lookup for skill.md / skill.markdown on Android/Linux
                await for (final child in entity.list(followLinks: false)) {
                  if (child is File) {
                    final lower = p.basename(child.path).toLowerCase();
                    if (lower == 'skill.md' || lower == 'skill.markdown') {
                      skillFile = child;
                      break;
                    }
                  }
                }
              }
              if (skillFile != null) {
                final parsed = await _parseSkillFile(skillFile, fallbackSlug: p.basename(entity.path));
                if (parsed != null) {
                  byId[parsed.id] = parsed;
                }
              }
            } else if (entity is File) {
              final lowerPath = entity.path.toLowerCase();
              if (!lowerPath.endsWith('.md') && !lowerPath.endsWith('.markdown')) continue;
              final base = p.basenameWithoutExtension(entity.path);
              if (base.toLowerCase() == 'readme') continue;
              final parsed = await _parseSkillFile(entity, fallbackSlug: base);
              if (parsed != null) {
                byId[parsed.id] = parsed;
              }
            }
          }
        } catch (_) {}
      }
    }

    final list = byId.values.toList();
    list.sort((a, b) {
      if (a.isBuiltIn != b.isBuiltIn) {
        return a.isBuiltIn ? 1 : -1; // Custom workspace skills first
      }
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return list;
  }

  /// Writes the built-in example skills to `<workspaceRoot>/.skills/<id>/SKILL.md`
  /// without overwriting any skill file the user has already customized.
  /// Returns the number of files newly created.
  Future<int> installExampleSkillsToWorkspace(String workspaceRoot) async {
    int created = 0;
    final skillsRoot = Directory(p.join(workspaceRoot, '.skills'));
    if (!await skillsRoot.exists()) {
      await skillsRoot.create(recursive: true);
    }

    for (final skill in builtInSkills) {
      final skillDir = Directory(p.join(skillsRoot.path, skill.id));
      if (!await skillDir.exists()) {
        await skillDir.create(recursive: true);
      }
      final skillFile = File(p.join(skillDir.path, 'SKILL.md'));
      if (!await skillFile.exists()) {
        await skillFile.writeAsString(skill.toSkillMarkdown());
        created++;
      }
    }
    return created;
  }

  /// Creates a new custom skill at `<workspaceRoot>/.skills/<slug>/SKILL.md`.
  /// Throws a [StateError] if a skill with the same slug already exists on disk.
  Future<File> createSkill({
    required String workspaceRoot,
    required String name,
    String? slug,
    String? description,
    String? instructions,
  }) async {
    final trimmedName = name.trim();
    if (trimmedName.isEmpty) {
      throw ArgumentError('Skill name cannot be empty.');
    }

    final normalizedSlug = normalizeSlug(
      (slug != null && slug.trim().isNotEmpty) ? slug : trimmedName,
    );
    final skillDir = Directory(p.join(workspaceRoot, '.skills', normalizedSlug));
    final skillFile = File(p.join(skillDir.path, 'SKILL.md'));

    if (await skillFile.exists()) {
      throw StateError('A skill with command "/$normalizedSlug" already exists.');
    }

    await skillDir.create(recursive: true);

    final effectiveDesc = (description != null && description.trim().isNotEmpty)
        ? description.trim()
        : 'Custom instructions for $trimmedName.';
    final effectiveInstructions = (instructions != null && instructions.trim().isNotEmpty)
        ? instructions.trim()
        : '''# $trimmedName

Describe how the AI should respond when `/$normalizedSlug` is active:
1. Follow a clear, consistent structure.
2. Preserve all factual details from the user's notes.
3. Keep the output concise and actionable.''';

    final skill = AiSkill(
      id: normalizedSlug,
      name: trimmedName,
      description: effectiveDesc,
      instructions: effectiveInstructions,
      filePath: skillFile.path,
      isBuiltIn: false,
    );

    await skillFile.writeAsString(skill.toSkillMarkdown());
    return skillFile;
  }

  /// Ensures a skill has an editable `SKILL.md` file in `<workspaceRoot>/.skills/`.
  /// For custom workspace skills, returns the existing file.
  /// For built-in example skills, copies the template into `.skills/<id>/SKILL.md` if needed.
  Future<File> ensureEditableSkillFile({
    required String workspaceRoot,
    required AiSkill skill,
  }) async {
    if (skill.filePath != null && skill.filePath!.isNotEmpty) {
      final existing = File(skill.filePath!);
      if (await existing.exists()) {
        return existing;
      }
    }

    final skillDir = Directory(p.join(workspaceRoot, '.skills', skill.id));
    await skillDir.create(recursive: true);
    final skillFile = File(p.join(skillDir.path, 'SKILL.md'));
    if (!await skillFile.exists()) {
      await skillFile.writeAsString(skill.toSkillMarkdown());
    }
    return skillFile;
  }

  /// Deletes a custom workspace skill file (and its parent directory if empty).
  /// Built-in skills without a workspace file cannot be deleted.
  Future<bool> deleteWorkspaceSkill(AiSkill skill) async {
    if (skill.isBuiltIn || skill.filePath == null || skill.filePath!.isEmpty) {
      return false;
    }
    final file = File(skill.filePath!);
    if (!await file.exists()) return false;

    final parentDir = file.parent;
    await file.delete();

    try {
      final parentName = p.basename(parentDir.path).toLowerCase();
      if (parentName != '.skills' && parentName != 'skills') {
        final remaining = await parentDir.list(followLinks: false).toList();
        if (remaining.isEmpty) {
          await parentDir.delete();
        }
      }
    } catch (_) {}

    return true;
  }

  /// Returns true if [filePath] points to a Markdown skill file inside `.skills/` or `skills/`.
  static bool isSkillFilePath(String filePath) {
    final normalized = filePath.replaceAll('\\', '/').toLowerCase();
    if (!normalized.endsWith('.md') && !normalized.endsWith('.markdown')) return false;
    return normalized.contains('/.skills/') ||
        normalized.startsWith('.skills/') ||
        normalized.contains('/skills/') ||
        normalized.startsWith('skills/');
  }

  /// Parses an optional leading `/skill-id` command from user chat input.
  /// Returns `(matchedSkill, remainingPrompt)`.
  static ({AiSkill? skill, String cleanedPrompt}) extractSlashSkill(
    String rawInput,
    List<AiSkill> availableSkills,
  ) {
    final trimmed = rawInput.trim();
    if (!trimmed.startsWith('/')) {
      return (skill: null, cleanedPrompt: trimmed);
    }

    final match = RegExp(r'^/([a-zA-Z0-9_-]+)(?:\s+(.*))?$', dotAll: true).firstMatch(trimmed);
    if (match == null) {
      return (skill: null, cleanedPrompt: trimmed);
    }

    final slug = match.group(1)!.toLowerCase();
    final rest = (match.group(2) ?? '').trim();

    for (final s in availableSkills) {
      if (s.id.toLowerCase() == slug) {
        return (skill: s, cleanedPrompt: rest);
      }
    }
    return (skill: null, cleanedPrompt: trimmed);
  }

  /// Combines one or more active skills into a single system prompt block.
  static String buildSkillsSystemBlock(List<AiSkill> activeSkills) {
    if (activeSkills.isEmpty) return '';
    final buf = StringBuffer();
    buf.writeln('Active Skills (follow these instructions carefully):');
    for (final skill in activeSkills) {
      buf.writeln('\n--- Skill: ${skill.name} (/${skill.id}) ---');
      buf.writeln(skill.instructions.trim());
    }
    return buf.toString().trim();
  }

  /// Parses a Markdown `SKILL.md` file with optional YAML frontmatter.
  static AiSkill? parseSkillMarkdown(
    String rawContent, {
    required String fallbackSlug,
    String? filePath,
  }) {
    String id = normalizeSlug(fallbackSlug);
    String name = _titleCaseFromSlug(id);
    String description = 'Custom workspace skill';
    String body = rawContent.trim();

    final fmMatch = RegExp(r'^---\s*\r?\n([\s\S]*?)\r?\n---\s*\r?\n?([\s\S]*)$').firstMatch(rawContent.trimLeft());
    if (fmMatch != null) {
      final yamlText = fmMatch.group(1) ?? '';
      body = (fmMatch.group(2) ?? '').trim();
      try {
        final doc = loadYaml(yamlText);
        if (doc is YamlMap) {
          final yamlName = doc['name']?.toString().trim();
          final yamlTitle = doc['title']?.toString().trim();
          final yamlDesc = doc['description']?.toString().trim();

          if (yamlName != null && yamlName.isNotEmpty) {
            id = normalizeSlug(yamlName);
            name = yamlTitle != null && yamlTitle.isNotEmpty
                ? yamlTitle
                : _titleCaseFromSlug(id);
          } else if (yamlTitle != null && yamlTitle.isNotEmpty) {
            name = yamlTitle;
          }
          if (yamlDesc != null && yamlDesc.isNotEmpty) {
            description = yamlDesc;
          }
        }
      } catch (_) {}
    }

    if (body.isEmpty) return null;

    return AiSkill(
      id: id,
      name: name,
      description: description,
      instructions: body,
      filePath: filePath,
      isBuiltIn: false,
    );
  }

  Future<AiSkill?> _parseSkillFile(File file, {required String fallbackSlug}) async {
    try {
      final raw = await file.readAsString();
      return parseSkillMarkdown(raw, fallbackSlug: fallbackSlug, filePath: file.path);
    } catch (_) {
      return null;
    }
  }

  static String normalizeSlug(String input) {
    final cleaned = input
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9_-]+'), '-')
        .replaceAll(RegExp(r'-+'), '-')
        .replaceAll(RegExp(r'^-|-$'), '');
    return cleaned.isEmpty ? 'custom-skill' : cleaned;
  }

  static String _titleCaseFromSlug(String slug) {
    return slug
        .split(RegExp(r'[-_]+'))
        .where((part) => part.isNotEmpty)
        .map((part) => '${part[0].toUpperCase()}${part.substring(1)}')
        .join(' ');
  }
}
