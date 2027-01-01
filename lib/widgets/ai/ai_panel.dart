import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:quill_papyrus_ai/models/ai_model_config.dart';
import 'package:quill_papyrus_ai/models/ai_skill.dart';
import 'package:quill_papyrus_ai/models/chat.dart';
import 'package:quill_papyrus_ai/models/file_node.dart';
import 'package:quill_papyrus_ai/providers/ai_provider.dart';
import 'package:quill_papyrus_ai/providers/diff_provider.dart';
import 'package:quill_papyrus_ai/providers/editor_provider.dart';
import 'package:quill_papyrus_ai/providers/layout_provider.dart';
import 'package:quill_papyrus_ai/providers/skill_provider.dart';
import 'package:quill_papyrus_ai/providers/theme_provider.dart';
import 'package:quill_papyrus_ai/providers/workspace_provider.dart';
import 'package:quill_papyrus_ai/services/ai_service.dart';
import 'package:quill_papyrus_ai/services/asset_resolver_service.dart';
import 'package:quill_papyrus_ai/services/audio_recording_service.dart';
import 'package:quill_papyrus_ai/services/diff_service.dart';
import 'package:quill_papyrus_ai/services/external_link_service.dart';
import 'package:quill_papyrus_ai/services/frontmatter_service.dart';
import 'package:quill_papyrus_ai/services/pdf_service.dart';
import 'package:quill_papyrus_ai/services/skill_service.dart';
import 'package:quill_papyrus_ai/services/textbundle_service.dart';
import 'package:quill_papyrus_ai/services/workspace_tool_executor.dart';
import 'package:quill_papyrus_ai/theme/app_typography.dart';
import 'package:quill_papyrus_ai/theme/gruvbox_theme.dart';
import 'package:quill_papyrus_ai/widgets/common/atelier_marks.dart';
import 'package:quill_papyrus_ai/widgets/dialogs/backup_restore_dialog.dart';
import 'package:quill_papyrus_ai/widgets/dialogs/native_picker_launcher_dialog.dart';
import 'package:quill_papyrus_ai/widgets/dialogs/windows_camera_scan_dialog.dart';

void _showGruvboxToast(
  BuildContext context,
  String message, {
  Color? color,
  Duration duration = const Duration(seconds: 4),
  SnackBarAction? action,
}) {
  try {
    final messenger = ScaffoldMessenger.of(context);
    messenger.clearSnackBars();
    messenger.showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        duration: duration,
        showCloseIcon: true,
        closeIconColor: GruvboxColors.fg4,
        backgroundColor: GruvboxColors.bg1,
        content: Text(
          message,
          style: TextStyle(color: color ?? GruvboxColors.green),
        ),
        action: action,
      ),
    );
  } catch (_) {}
}

class AiPanel extends ConsumerStatefulWidget {
  const AiPanel({super.key});

  @override
  ConsumerState<AiPanel> createState() => _AiPanelState();
}

class _AiPanelState extends ConsumerState<AiPanel> {
  final TextEditingController _inputController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final FocusNode _inputFocusNode = FocusNode();
  final FocusNode _sendFocusNode = FocusNode();
  final List<String> _attachedImagePaths = [];
  final List<String> _attachedPdfPaths = [];
  String? _attachedAudioPath;
  Duration? _attachedAudioDuration;
  String? _lastContextSignature;

  @override
  void initState() {
    super.initState();
    _inputFocusNode.onKeyEvent = _handleInputKey;
    _sendFocusNode.onKeyEvent = _handleSendKey;
    _sendFocusNode.addListener(_onSendFocusChanged);
    _inputController.addListener(_onInputChanged);
  }

  void _onInputChanged() {
    if (mounted) setState(() {});
  }

  void _onSendFocusChanged() {
    if (mounted) setState(() {});
  }

  KeyEventResult _handleInputKey(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent) {
      final isEnter = event.logicalKey == LogicalKeyboardKey.enter ||
          event.logicalKey == LogicalKeyboardKey.numpadEnter;
      if (isEnter) {
        final isShift = HardwareKeyboard.instance.isShiftPressed;
        final isCtrlOrMeta =
            HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed;
        final isDesktop = !Platform.isAndroid && !Platform.isIOS;
        // Desktop: Enter sends (Shift+Enter inserts newline); Ctrl/Cmd+Enter always sends
        if (isCtrlOrMeta || (isDesktop && !isShift)) {
          final activeTab = ref.read(editorProvider).activeTab;
          _handleSend(activeTab);
          return KeyEventResult.handled;
        }
      }
    }
    return KeyEventResult.ignored;
  }

  KeyEventResult _handleSendKey(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent) {
      if (event.logicalKey == LogicalKeyboardKey.enter ||
          event.logicalKey == LogicalKeyboardKey.numpadEnter ||
          event.logicalKey == LogicalKeyboardKey.space) {
        final activeTab = ref.read(editorProvider).activeTab;
        _handleSend(activeTab);
        _inputFocusNode.requestFocus();
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  @override
  void dispose() {
    _sendFocusNode.removeListener(_onSendFocusChanged);
    _inputFocusNode.dispose();
    _sendFocusNode.dispose();
    _inputController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _scrollToBottom({bool immediate = false}) {
    try {
      if (_scrollController.hasClients && _scrollController.position.hasContentDimensions) {
        final target = _scrollController.position.maxScrollExtent;
        if (immediate) {
          _scrollController.jumpTo(target);
        } else {
          _scrollController.animateTo(
            target,
            duration: const Duration(milliseconds: 150),
            curve: Curves.easeOut,
          );
        }
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AiState>(aiProvider, (previous, next) {
      if (next.messages.length != (previous?.messages.length ?? 0)) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom(immediate: false));
      } else if (next.isStreaming && next.streamingBuffer != previous?.streamingBuffer) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom(immediate: true));
      }
      if (next.backendNoticeVersion != (previous?.backendNoticeVersion ?? 0) &&
          next.backendNotice != null &&
          next.backendNotice!.isNotEmpty) {
        _showGruvboxToast(
          context,
          next.backendNotice!,
          color: GruvboxColors.yellow,
          duration: const Duration(seconds: 4),
        );
      }
    });

    ref.watch(themeProvider);
    final aiState = ref.watch(aiProvider);
    final editorState = ref.watch(editorProvider);
    final activeTab = editorState.activeTab;

    return Material(
      color: GruvboxColors.bgHard,
      child: Column(
        children: [
          // Header Bar
          LayoutBuilder(
            builder: (context, headerConstraints) {
              final isVeryNarrow = headerConstraints.maxWidth < 225;
              final isUltraNarrow = headerConstraints.maxWidth < 190;

              return Container(
                height: 34,
                decoration: BoxDecoration(
                  color: GruvboxColors.bgHard,
                  border: Border(
                    bottom: BorderSide(color: GruvboxColors.subtleDivider, width: 0.75),
                  ),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 6.0),
                child: Row(
                  children: [
                    InkQuillSparkMark(color: GruvboxColors.accent, size: 14),
                    const SizedBox(width: 5),
                    // Model Badge / Switcher (Flexible so it shrinks if pane is narrow)
                    Flexible(
                      child: InkWell(
                        borderRadius: BorderRadius.circular(5),
                        onTap: () => _showModelConfigSheet(context),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2.5),
                          decoration: BoxDecoration(
                            color: GruvboxColors.bg.withValues(alpha: 0.7),
                            borderRadius: BorderRadius.circular(5.0),
                            border: Border.all(color: GruvboxColors.subtleDivider, width: 0.75),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(
                                  aiState.config.useLmStudio
                                      ? () {
                                          final normalized = AiModelConfig.normalizeLmStudioUrl(
                                            aiState.config.lmStudioBaseUrl,
                                          );
                                          final matched = aiState.savedEndpoints
                                              .where((p) => p.baseUrl == normalized)
                                              .firstOrNull;
                                          final label = matched?.name ?? 'OpenAI API';
                                          return aiState.isModelLoaded
                                              ? '$label • Active'
                                              : '$label • Standby';
                                        }()
                                      : (aiState.isModelLoaded
                                          ? '${aiState.config.modelType.shortName} • Active'
                                          : (aiState.config.customModelPath != null &&
                                                  aiState.config.customModelPath!.isNotEmpty)
                                              ? '${aiState.config.modelType.shortName} • Standby'
                                              : 'Offline Basic'),
                                  style: AppTypography.uiLabel(
                                    aiState.isModelLoaded ? GruvboxColors.green : GruvboxColors.fg2,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              Icon(Icons.keyboard_arrow_down_rounded,
                                  color: GruvboxColors.fgMuted, size: 12),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const Spacer(),
                    // RAM / Memory Unload Button
                    if (!isUltraNarrow)
                      IconButton(
                        icon: Icon(
                          aiState.isModelLoaded ? Icons.memory_rounded : Icons.memory_outlined,
                          color: aiState.isModelLoaded ? GruvboxColors.green : GruvboxColors.fgMuted,
                          size: 15,
                        ),
                        tooltip: aiState.isModelLoaded
                            ? 'Model in RAM (Active) — Tap to Unload & Save Battery'
                            : 'Model Unloaded (0% Battery) — Tap to Preload',
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
                        onPressed: () async {
                          if (aiState.isModelLoaded) {
                            ref.read(aiProvider.notifier).unloadModel();
                            _showGruvboxToast(
                              context,
                              'Unloaded model from RAM — 0% background battery draw',
                              color: GruvboxColors.green,
                              duration: const Duration(seconds: 2),
                            );
                          } else {
                            _showGruvboxToast(
                              context,
                              'Loading model into RAM...',
                              color: GruvboxColors.accent,
                              duration: const Duration(seconds: 2),
                            );
                            final success = await ref.read(aiProvider.notifier).loadModel();
                            if (context.mounted) {
                              if (success) {
                                _showGruvboxToast(
                                  context,
                                  'Model loaded into RAM successfully',
                                  color: GruvboxColors.green,
                                  duration: const Duration(seconds: 2),
                                );
                              } else {
                                final err = ref.read(aiServiceProvider).lastLoadError;
                                _showGruvboxToast(
                                  context,
                                  err ??
                                      (Platform.isAndroid
                                          ? 'No local .litertlm model found. Running in offline assistant mode.'
                                          : 'No local .gguf model found. Running in offline assistant mode.'),
                                  color: GruvboxColors.yellow,
                                  duration: const Duration(seconds: 4),
                                );
                              }
                            }
                          }
                        },
                      ),
                    // New Chat Button
                    IconButton(
                      icon: Icon(Icons.add_comment_outlined, color: GruvboxColors.fgMuted, size: 15),
                      tooltip: 'New Chat',
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
                      onPressed: () {
                        ref.read(aiProvider.notifier).startNewChat();
                      },
                    ),
                    // Chat History Button
                    if (!isVeryNarrow)
                      IconButton(
                        icon: Icon(Icons.history_rounded, color: GruvboxColors.fgMuted, size: 15),
                        tooltip: 'Conversation History',
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
                        onPressed: () => _showChatHistorySheet(context, activeTab),
                      ),
                    // Collapse / Hide Studio Panel Button (hidden on phone SinglePaneNav)
                    if (MediaQuery.sizeOf(context).width >= 650)
                      IconButton(
                        icon: Icon(Icons.last_page_rounded, color: GruvboxColors.fgMuted, size: 16),
                        tooltip: 'Hide Studio Panel (Ctrl+J)',
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                        onPressed: () => ref.read(layoutProvider.notifier).setRightPaneVisible(false),
                      ),
                  ],
                ),
              );
            },
          ),

          // Context & Scope Status Strip
          Builder(
            builder: (context) {
              final workspaceState = ref.watch(workspaceProvider);
              final selectedFolderUri = workspaceState.selectedFolderUri;
              final selectedFolderNode = selectedFolderUri != null
                  ? workspaceState.fileTree?.findByUri(selectedFolderUri)
                  : null;
              final isSingleDocFocus = aiState.singleDocumentFocus && activeTab != null;
              final isFolderScoped = !isSingleDocFocus && selectedFolderNode != null && selectedFolderNode.isDirectory;
              final folderDisplayName = isSingleDocFocus
                  ? '1 Doc Only'
                  : (isFolderScoped ? selectedFolderNode.name : 'All Folders');

              return Container(
                color: GruvboxColors.bg2,
                padding: const EdgeInsets.symmetric(horizontal: 6.0, vertical: 3.0),
                child: Row(
                  children: [
                    // Active Document indicator (tap to toggle 1-Document Full Context Focus)
                    if (activeTab != null) ...[
                      InkWell(
                        onTap: aiState.ragEnabled
                            ? () {
                                final next = !aiState.singleDocumentFocus;
                                ref.read(aiProvider.notifier).setSingleDocumentFocus(next);
                                _showGruvboxToast(
                                  context,
                                  next
                                      ? 'Focused RAG on "${activeTab.fileName}" only (full document context)'
                                      : 'Expanded RAG scope back to ${isFolderScoped ? selectedFolderNode.name : "workspace"}',
                                  color: next ? GruvboxColors.aqua : GruvboxColors.fg,
                                  duration: const Duration(seconds: 2),
                                );
                              }
                            : null,
                        borderRadius: BorderRadius.circular(4.0),
                        child: Opacity(
                          opacity: aiState.ragEnabled ? 1.0 : 0.45,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 4.0, vertical: 2.0),
                            decoration: isSingleDocFocus && aiState.ragEnabled
                                ? BoxDecoration(
                                    color: GruvboxColors.aqua.withValues(alpha: 0.16),
                                    borderRadius: BorderRadius.circular(4.0),
                                    border: Border.all(color: GruvboxColors.aqua, width: 0.9),
                                  )
                                : null,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  isSingleDocFocus ? Icons.center_focus_strong : Icons.description,
                                  color: aiState.ragEnabled
                                      ? (isSingleDocFocus ? GruvboxColors.aqua : GruvboxColors.blue)
                                      : GruvboxColors.gray,
                                  size: 12,
                                ),
                                const SizedBox(width: 3),
                                ConstrainedBox(
                                  constraints: const BoxConstraints(maxWidth: 115),
                                  child: Text(
                                    activeTab.fileName,
                                    style: TextStyle(
                                      color: aiState.ragEnabled
                                          ? (isSingleDocFocus ? GruvboxColors.aqua : GruvboxColors.fg)
                                          : GruvboxColors.gray,
                                      fontSize: 11,
                                      fontWeight: isSingleDocFocus ? FontWeight.bold : FontWeight.w500,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                    ],

                    // Interactive Folder Scope Pill
                    Flexible(
                      child: InkWell(
                        onTap: aiState.ragEnabled ? () => _showFolderScopePicker(context, ref) : null,
                        borderRadius: BorderRadius.circular(4.0),
                        child: Opacity(
                          opacity: aiState.ragEnabled ? 1.0 : 0.45,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 5.0, vertical: 2.0),
                            decoration: BoxDecoration(
                              color: isFolderScoped && aiState.ragEnabled
                                  ? GruvboxColors.yellow.withValues(alpha: 0.15)
                                  : GruvboxColors.bgHard,
                              borderRadius: BorderRadius.circular(4.0),
                              border: Border.all(
                                color: isFolderScoped && aiState.ragEnabled
                                    ? GruvboxColors.yellow
                                    : GruvboxColors.bg3,
                                width: isFolderScoped && aiState.ragEnabled ? 1.0 : 0.8,
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  isFolderScoped ? Icons.folder : Icons.folder_copy_outlined,
                                  color: isFolderScoped && aiState.ragEnabled
                                      ? GruvboxColors.yellow
                                      : GruvboxColors.gray,
                                  size: 11,
                                ),
                                const SizedBox(width: 4),
                                Flexible(
                                  child: Text(
                                    !aiState.ragEnabled
                                        ? 'Scope: Disabled'
                                        : (activeTab != null ? folderDisplayName : 'Scope: $folderDisplayName'),
                                    style: TextStyle(
                                      color: isFolderScoped && aiState.ragEnabled
                                          ? GruvboxColors.yellow
                                          : (activeTab != null ? GruvboxColors.gray : GruvboxColors.fg),
                                      fontSize: 10,
                                      fontWeight: isFolderScoped && aiState.ragEnabled
                                          ? FontWeight.bold
                                          : FontWeight.normal,
                                    ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                if (aiState.ragEnabled) ...[
                                  const SizedBox(width: 2),
                                  Icon(
                                    Icons.arrow_drop_down,
                                    color: isFolderScoped ? GruvboxColors.yellow : GruvboxColors.gray,
                                    size: 12,
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),

                    if (isFolderScoped && aiState.ragEnabled) ...[
                      const SizedBox(width: 2),
                      InkWell(
                        onTap: () {
                          ref.read(workspaceProvider.notifier).clearSelectedFolder();
                          _showGruvboxToast(
                            context,
                            'Switched AI scope to Entire Workspace (All Folders)',
                            color: GruvboxColors.fg,
                            duration: const Duration(seconds: 1),
                          );
                        },
                        child: Padding(
                          padding: const EdgeInsets.all(2.0),
                          child: Icon(Icons.close, size: 12, color: GruvboxColors.gray),
                        ),
                      ),
                    ],

                    const Spacer(),

                    // RAG Toggle
                    InkWell(
                      onTap: () {
                        final willBeEnabled = !aiState.ragEnabled;
                        ref.read(aiProvider.notifier).toggleRag();
                        _showGruvboxToast(
                          context,
                          willBeEnabled
                              ? 'RAG Enabled: AI will use workspace notes and folder scope'
                              : 'RAG Disabled: AI will not access workspace files',
                          color: GruvboxColors.fg,
                          duration: const Duration(seconds: 1),
                        );
                      },
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 6,
                            height: 6,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: aiState.ragEnabled ? GruvboxColors.green : GruvboxColors.gray,
                            ),
                          ),
                          const SizedBox(width: 4),
                          Text(
                            aiState.ragEnabled ? 'RAG' : 'Off',
                            style: TextStyle(
                              color: aiState.ragEnabled ? GruvboxColors.green : GruvboxColors.gray,
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              );
            },
          ),

          // Chat Messages List
          Expanded(
            child: Container(
              color: GruvboxColors.bg,
              child: aiState.messages.isEmpty && !aiState.isStreaming
                  ? Center(
                      child: SingleChildScrollView(
                        physics: const BouncingScrollPhysics(),
                        padding: const EdgeInsets.all(20.0),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            InkQuillSparkMark(color: GruvboxColors.accent, size: 34),
                            const SizedBox(height: 12),
                            Text(
                              'AI Assistant',
                              style: AppTypography.sectionTitle(GruvboxColors.fg, fontSize: 16.5),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '100% On-Device • Vault Context • Air-Gapped & Private',
                              textAlign: TextAlign.center,
                              style: AppTypography.uiLabel(GruvboxColors.fgMuted, fontSize: 11.5),
                            ),
                            const SizedBox(height: 16),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              alignment: WrapAlignment.center,
                              children: activeTab != null
                                  ? [
                                      _quickPromptChip('🏷️ AI Frontmatter', 'Generate full YAML frontmatter for this active document with title, date, mood, tags, topics, and status.'),
                                      _quickPromptChip('📝 Summarize Note', 'Summarize this active document into key bullet points.'),
                                      _quickPromptChip('✨ Polish & Phrasing', 'Review and polish the phrasing, grammar, and markdown formatting of this note.'),
                                      _quickPromptChip('⚡ Action Checklist', 'Extract an actionable checklist (- [ ] task) with clear steps from this document.'),
                                      _quickPromptChip('📊 Format as Table', 'Format the key data and points in this note into a clean Markdown table.'),
                                      _quickPromptChip('🔗 Link Connections', 'Suggest [[Wikilinks]] and frontmatter tags to connect this note with other workspace ideas.'),
                                    ]
                                  : [
                                      _samplePromptChip('☕ Daily journal entry template'),
                                      _samplePromptChip('📋 Create a project plan template'),
                                      _samplePromptChip('📖 Outline a chapter or essay'),
                                      _samplePromptChip('🔗 How do [[Wikilinks]] work?'),
                                    ],
                            ),
                          ],
                        ),
                      ),
                    )
                  : SelectionArea(
                      child: LayoutBuilder(
                        builder: (context, listConstraints) {
                          final maxBubbleWidth = (listConstraints.maxWidth * 0.88).clamp(180.0, 560.0);
                          return ListView.builder(
                            controller: _scrollController,
                            physics: const ClampingScrollPhysics(),
                            padding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 8.0),
                            itemCount: aiState.messages.length + (aiState.isStreaming ? 1 : 0),
                            itemBuilder: (context, index) {
                              if (index < aiState.messages.length) {
                                final msg = aiState.messages[index];
                                return _buildMessageBubble(msg, activeTab, maxWidth: maxBubbleWidth);
                              } else {
                                // Streaming partial bubble
                                return _buildStreamingBubble(aiState.streamingBuffer, maxWidth: maxBubbleWidth);
                              }
                            },
                          );
                        },
                      ),
                    ),
            ),
          ),

          // Live Context Window Remaining Bar
          _buildContextUsageBar(context, aiState, activeTab),

          // Antigravity-style Slash-Command Skills Popup when typing `/`
          _buildSlashCommandPopup(context),

          // Active Skills & Multimodal Attachments Strip
          _buildSkillsAndAttachmentsStrip(context),

          // Input Bar
          Container(
            color: GruvboxColors.bg1,
            padding: const EdgeInsets.symmetric(horizontal: 6.0, vertical: 6.0),
            child: Row(
              children: [
                // Skills Picker Button
                Consumer(
                  builder: (context, ref, _) {
                    final activeCount = ref.watch(skillProvider).activeSkillIds.length;
                    return IconButton(
                      icon: Badge(
                        isLabelVisible: activeCount > 0,
                        label: Text('$activeCount', style: const TextStyle(fontSize: 9)),
                        backgroundColor: GruvboxColors.accent,
                        child: Icon(
                          Icons.auto_awesome_mosaic_outlined,
                          color: activeCount > 0 ? GruvboxColors.accent : GruvboxColors.fgMuted,
                          size: 19,
                        ),
                      ),
                      tooltip: 'AI Skills (/meeting-notes, /action-items, ...)',
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                      onPressed: () => _showSkillsSheet(context),
                    );
                  },
                ),
                // Attach Image or PDF Button
                IconButton(
                  icon: Icon(
                    Icons.image_outlined,
                    color: (_attachedImagePaths.isNotEmpty || _attachedPdfPaths.isNotEmpty)
                        ? GruvboxColors.aqua
                        : GruvboxColors.fgMuted,
                    size: 19,
                  ),
                  tooltip: 'Attach image, PDF, or voice memo for AI analysis',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                  onPressed: aiState.isStreaming ? null : () => _pickImageAttachment(context),
                ),
                // Voice-to-Chat / Speech-to-Text Mic Button
                Consumer(
                  builder: (context, ref, _) {
                    final recState = ref.watch(audioRecordingProvider);
                    final isRec = recState.isRecording;
                    return IconButton(
                      icon: Icon(
                        isRec ? Icons.stop_circle_rounded : Icons.mic_none_rounded,
                        color: isRec
                            ? GruvboxColors.red
                            : (_attachedAudioPath != null ? GruvboxColors.green : GruvboxColors.fgMuted),
                        size: 20,
                      ),
                      tooltip: isRec
                          ? 'Stop recording (${_formatDuration(recState.elapsed)})'
                          : 'Record voice message (Speech-to-Text)',
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                      onPressed: aiState.isStreaming ? null : () => _toggleVoiceChatRecording(context),
                    );
                  },
                ),
                const SizedBox(width: 2),
                Expanded(
                  child: TextField(
                    controller: _inputController,
                    focusNode: _inputFocusNode,
                    minLines: 1,
                    maxLines: 4,
                    textInputAction: TextInputAction.send,
                    style: TextStyle(color: GruvboxColors.fg, fontSize: 13),
                    decoration: InputDecoration(
                      hintText: _attachedAudioPath != null
                          ? 'Add context or tap Send to run voice prompt...'
                          : (_attachedPdfPaths.isNotEmpty
                              ? 'Ask about attached PDF or tap Send...'
                              : (_attachedImagePaths.isNotEmpty
                                  ? 'Ask about attached image or tap Send...'
                                  : 'Ask AI or type /skill...')),
                      hintStyle: TextStyle(color: GruvboxColors.gray, fontSize: 12),
                      filled: true,
                      fillColor: GruvboxColors.bgHard,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(16.0),
                        borderSide: BorderSide.none,
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(16.0),
                        borderSide: BorderSide(color: GruvboxColors.aqua, width: 1.5),
                      ),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    ),
                    onSubmitted: (val) {
                      _handleSend(activeTab);
                      _inputFocusNode.requestFocus();
                    },
                  ),
                ),
                const SizedBox(width: 4),
                Focus(
                  focusNode: _sendFocusNode,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 150),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: _sendFocusNode.hasFocus
                          ? GruvboxColors.aqua.withValues(alpha: 0.25)
                          : Colors.transparent,
                      border: _sendFocusNode.hasFocus
                          ? Border.all(color: GruvboxColors.aqua, width: 2.0)
                          : Border.all(color: Colors.transparent, width: 2.0),
                    ),
                    child: IconButton(
                      icon: Icon(
                        aiState.isStreaming ? Icons.stop_circle_outlined : Icons.send,
                        color: aiState.isStreaming
                            ? GruvboxColors.red
                            : (_sendFocusNode.hasFocus ? GruvboxColors.aqua : GruvboxColors.aqua),
                        size: 20,
                      ),
                      tooltip: aiState.isStreaming
                          ? 'Stop generating'
                          : 'Send (Tab to focus, Enter/Space to send)',
                      onPressed: aiState.isStreaming
                          ? () => ref.read(aiProvider.notifier).stopGeneration()
                          : () {
                              _handleSend(activeTab);
                              _inputFocusNode.requestFocus();
                            },
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMessageBubble(ChatMessage msg, dynamic activeTab, {double? maxWidth}) {
    final isUser = msg.sender == MessageSender.user;
    final cleanMsg = DiffService.repairMissingSpaces(
      DiffService.cleanSpecialTokens(msg.content),
    );

    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4.0),
        constraints: BoxConstraints(
          maxWidth: maxWidth ?? MediaQuery.of(context).size.width * 0.75,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 8.0),
        decoration: BoxDecoration(
          color: isUser ? GruvboxColors.bg2 : GruvboxColors.bg1,
          borderRadius: BorderRadius.circular(8.0),
          border: Border.all(
            color: isUser ? GruvboxColors.blue.withValues(alpha: 0.4) : GruvboxColors.bg3,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (isUser)
                  Icon(Icons.person_outline_rounded, size: 13, color: GruvboxColors.fg2)
                else
                  InkQuillSparkMark(size: 13, color: GruvboxColors.accent),
                const SizedBox(width: 5),
                Text(
                  isUser ? 'You' : 'AI Assistant',
                  style: AppTypography.uiLabel(
                    isUser ? GruvboxColors.fg2 : GruvboxColors.accent,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            MarkdownBody(
              data: cleanMsg,
              selectable: false,
              extensionSet: md.ExtensionSet.gitHubFlavored,
              onTapLink: (text, href, title) async {
                if (href == null || href.trim().isEmpty) return;
                if (ExternalLinkService.parseWebUrl(href) != null && context.mounted) {
                  await ExternalLinkService.confirmAndOpenUrl(
                    context,
                    href,
                    linkLabel: text,
                  );
                }
              },
              styleSheet: MarkdownStyleSheet(
                p: TextStyle(color: GruvboxColors.fg, fontSize: 12, height: 1.4),
                a: TextStyle(
                  color: GruvboxColors.aqua,
                  decoration: TextDecoration.underline,
                  decorationColor: GruvboxColors.aqua.withValues(alpha: 0.6),
                ),
                code: TextStyle(color: GruvboxColors.orange, backgroundColor: GruvboxColors.bgHard, fontSize: 11),
                codeblockDecoration: BoxDecoration(
                  color: GruvboxColors.bgHard,
                  borderRadius: BorderRadius.circular(4.0),
                ),
              ),
            ),
            if (!isUser) ...[
              const SizedBox(height: 6),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Copy button
                  InkWell(
                    onTap: () {
                      Clipboard.setData(ClipboardData(text: cleanMsg));
                      _showGruvboxToast(
                        context,
                        'Copied response to clipboard',
                        color: GruvboxColors.green,
                        duration: const Duration(seconds: 1),
                      );
                    },
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.copy, size: 12, color: GruvboxColors.gray),
                        SizedBox(width: 2),
                        Text('Copy', style: TextStyle(color: GruvboxColors.gray, fontSize: 10)),
                      ],
                    ),
                  ),
                  if (activeTab != null) ...[
                    const SizedBox(width: 12),
                    // Apply as Inline Diff
                    InkWell(
                      onTap: () => _applyAsInlineDiff(cleanMsg, activeTab),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.auto_fix_high, size: 12, color: GruvboxColors.aqua),
                          SizedBox(width: 2),
                          Text('Inline Diff', style: TextStyle(color: GruvboxColors.aqua, fontSize: 10, fontWeight: FontWeight.bold)),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    // Insert into document (or update YAML frontmatter at line 1)
                    InkWell(
                      onTap: () => _insertIntoDoc(cleanMsg, activeTab),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            DiffService.extractFrontMatterBlock(cleanMsg) != null
                                ? Icons.vertical_align_top_rounded
                                : Icons.input,
                            size: 12,
                            color: GruvboxColors.yellow,
                          ),
                          const SizedBox(width: 2),
                          Text(
                            DiffService.extractFrontMatterBlock(cleanMsg) != null
                                ? 'Update Frontmatter'
                                : 'Insert',
                            style: TextStyle(color: GruvboxColors.yellow, fontSize: 10),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildStreamingBubble(String buffer, {double? maxWidth}) {
    final cleanBuffer = DiffService.repairMissingSpaces(
      DiffService.cleanSpecialTokens(buffer),
    );
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4.0),
        constraints: BoxConstraints(maxWidth: maxWidth ?? MediaQuery.of(context).size.width * 0.75),
        padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 8.0),
        decoration: BoxDecoration(
          color: GruvboxColors.bg1,
          borderRadius: BorderRadius.circular(8.0),
          border: Border.all(color: GruvboxColors.aqua.withValues(alpha: 0.5)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                InkQuillSparkMark(size: 13, color: GruvboxColors.accent),
                const SizedBox(width: 5),
                Text(
                  'AI Assistant (thinking...)',
                  style: AppTypography.uiLabel(
                    GruvboxColors.accent,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              cleanBuffer.isEmpty ? '...' : cleanBuffer,
              style: TextStyle(color: GruvboxColors.fg, fontSize: 12, height: 1.4),
            ),
          ],
        ),
      ),
    );
  }

  Widget _quickPromptChip(String label, String prompt) {
    return Padding(
      padding: const EdgeInsets.only(right: 6.0),
      child: ActionChip(
        visualDensity: VisualDensity.compact,
        labelPadding: const EdgeInsets.symmetric(horizontal: 4),
        padding: EdgeInsets.zero,
        label: Text(label, style: TextStyle(color: GruvboxColors.aqua, fontSize: 11)),
        backgroundColor: GruvboxColors.bg1,
        side: BorderSide(color: GruvboxColors.bg3),
        onPressed: () {
          final activeTab = ref.read(editorProvider).activeTab;
          _inputController.text = prompt;
          _handleSend(activeTab);
        },
      ),
    );
  }

  Widget _samplePromptChip(String prompt) {
    return ActionChip(
      visualDensity: VisualDensity.compact,
      label: Text(prompt, style: TextStyle(color: GruvboxColors.fg, fontSize: 11)),
      backgroundColor: GruvboxColors.bg1,
      side: BorderSide(color: GruvboxColors.bg3),
      onPressed: () {
        final activeTab = ref.read(editorProvider).activeTab;
        _inputController.text = prompt;
        _handleSend(activeTab);
      },
    );
  }

  void _handleSend(dynamic activeTab) async {
    final rawText = _inputController.text.trim();
    final imagePaths = List<String>.from(_attachedImagePaths);
    final pdfPaths = List<String>.from(_attachedPdfPaths);
    var audioPath = _attachedAudioPath;
    var audioDuration = _attachedAudioDuration;

    // If the user is actively recording a voice clip and taps Send, stop & attach automatically
    final recState = ref.read(audioRecordingProvider);
    if (recState.isRecording && audioPath == null) {
      final elapsed = recState.elapsed;
      final savedPath = await ref.read(audioRecordingProvider.notifier).stopRecording();
      if (savedPath != null) {
        audioPath = savedPath;
        audioDuration = elapsed;
      } else if (mounted) {
        final err = ref.read(audioRecordingProvider).errorMessage ?? 'Could not save recording';
        _showGruvboxToast(context, err, color: GruvboxColors.red);
      }
    }

    if (rawText.isEmpty && imagePaths.isEmpty && pdfPaths.isEmpty && audioPath == null) return;

    _inputController.clear();
    if (imagePaths.isNotEmpty || pdfPaths.isNotEmpty || audioPath != null) {
      setState(() {
        _attachedImagePaths.clear();
        _attachedPdfPaths.clear();
        _attachedAudioPath = null;
        _attachedAudioDuration = null;
      });
    }
    if (audioPath != null) {
      ref.read(audioRecordingProvider.notifier).reset();
    }

    // Resolve active skills + any explicit leading `/skill-id` slash command
    final skillState = ref.read(skillProvider);
    final parsed = SkillService.extractSlashSkill(rawText, skillState.skills);
    final effectiveSkills = <AiSkill>[...skillState.activeSkills];
    if (parsed.skill != null && !effectiveSkills.any((s) => s.id == parsed.skill!.id)) {
      effectiveSkills.add(parsed.skill!);
    }
    final skillsSystemPrompt = SkillService.buildSkillsSystemBlock(effectiveSkills);
    var promptText = parsed.cleanedPrompt;
    if (promptText.isEmpty && pdfPaths.isNotEmpty) {
      promptText = 'Summarize and explain the attached PDF document.';
    }

    // Build clean display message for chat history bubble (including attachment & skill tags)
    final displayParts = <String>[];
    if (parsed.skill != null) {
      displayParts.add('`/${parsed.skill!.id}`');
    }
    for (final pdf in pdfPaths) {
      displayParts.add('📄 `${p.basename(pdf)}`');
    }
    for (final img in imagePaths) {
      displayParts.add('🖼️ `${p.basename(img)}`');
    }
    if (audioPath != null) {
      final durLabel = audioDuration != null ? ' (${_formatDuration(audioDuration)})' : '';
      displayParts.add('🎙️ Voice clip$durLabel');
    }
    if (promptText.isNotEmpty) {
      displayParts.add(promptText);
    }
    final displayMessage = displayParts.join('\n');

    final aiState = ref.read(aiProvider);
    final isRag = aiState.ragEnabled;

    final workspaceState = ref.read(workspaceProvider);

    List<String>? directoryFiles;
    String? scopedFolderName;
    String? docContent;
    String? docUri;

    if (isRag) {
      final selectedFolderUri = workspaceState.selectedFolderUri;
      FileNode? targetScopeNode;

      if (selectedFolderUri != null && workspaceState.fileTree != null) {
        targetScopeNode = workspaceState.fileTree!.findByUri(selectedFolderUri);
        if (targetScopeNode != null && targetScopeNode.isDirectory) {
          scopedFolderName = targetScopeNode.name;
        }
      }

      final rootScope = targetScopeNode ?? workspaceState.fileTree;
      List<FileNode> scopedMarkdownFiles = [];

      if (rootScope != null) {
        directoryFiles = [];
        void collectFiles(FileNode node) {
          final nameLower = node.name.toLowerCase();
          if (nameLower == 'models' || node.name.startsWith('.')) {
            return; // Skip models folder & hidden folders
          }
          if (node.isTextBundle) {
            directoryFiles!.add(node.path.isNotEmpty ? node.path : node.name);
            scopedMarkdownFiles.add(node);
            return;
          }
          if (!node.isDirectory) {
            final isIgnored = nameLower.startsWith('.') ||
                nameLower.endsWith('.gguf') ||
                nameLower.endsWith('.litertlm') ||
                nameLower.endsWith('.task') ||
                nameLower.endsWith('.bin') ||
                nameLower.endsWith('.apk') ||
                nameLower.endsWith('.db') ||
                nameLower.endsWith('.zip') ||
                nameLower.endsWith('.tar');
            if (!isIgnored) {
              directoryFiles!.add(node.path.isNotEmpty ? node.path : node.name);
              if (nameLower.endsWith('.md') || nameLower.endsWith('.txt') || nameLower.endsWith('.markdown')) {
                scopedMarkdownFiles.add(node);
              }
            }
          }
          for (final child in node.children) {
            collectFiles(child);
          }
        }
        collectFiles(rootScope);
      }

      // On Android with workspace tools enabled, OR when 1-Document Focus is active,
      // keep prompt focused on the active tab so the full document is ingested without
      // splitting its character budget across sibling folder files.
      docUri = activeTab?.uri;

      final bool isSingleDocFocus = aiState.singleDocumentFocus && activeTab != null;
      final bool preloadFolderFiles = !isSingleDocFocus && (!Platform.isAndroid || workspaceState.rootUri == null);
      final int maxChars = aiState.config.contextSize >= 16384
          ? 24000
          : (aiState.config.contextSize >= 8192
              ? 14000
              : (aiState.config.contextSize >= 4096 ? 6500 : 3000));

      if (activeTab != null && activeTab.isPdf == true) {
        final pdfRes = await PdfService.instance.preparePdfForAi(
          activeTab.uri,
          maxChars: maxChars,
          maxVisionPages: 2,
        );
        if (pdfRes.usedVisionFallback && pdfRes.fallbackImagePaths.isNotEmpty) {
          imagePaths.addAll(pdfRes.fallbackImagePaths);
          docContent = '--- Active PDF: ${activeTab.fileName} ---\n'
              '[Scanned/image-based PDF: ${pdfRes.fallbackImagePaths.length} page(s) attached as images for visual reading.]'
              '${pdfRes.text.isNotEmpty ? '\n${pdfRes.text}' : ''}';
        } else if (pdfRes.text.isNotEmpty) {
          docContent = '--- Active PDF: ${activeTab.fileName} ---\n${pdfRes.text}';
        } else {
          docContent = '--- Active PDF: ${activeTab.fileName} ---\n[Unable to extract text from this PDF.]';
        }
      } else if (activeTab != null && activeTab.isArchive == true) {
        docContent = null;
      } else if (activeTab != null && activeTab.isAudio == true) {
        docContent = '--- Active Audio File: ${activeTab.fileName} ---\nPath: ${activeTab.uri}';
      } else {
        docContent = activeTab?.content;
      }

      if (preloadFolderFiles &&
          activeTab?.isPdf != true &&
          scopedMarkdownFiles.isNotEmpty &&
          (docContent == null || selectedFolderUri != null)) {
        final storage = ref.read(safStorageServiceProvider);
        final notesBuffer = StringBuffer();
        int charsUsed = 0;

        if (docContent != null && docContent.trim().isNotEmpty) {
          final activeBudget = (maxChars * 0.45).round();
          final activeSnippet = docContent.length > activeBudget
              ? '${docContent.substring(0, activeBudget)}\n...[truncated]'
              : docContent;
          notesBuffer.writeln('--- Active File: ${activeTab.fileName} ---');
          notesBuffer.writeln(activeSnippet);
          notesBuffer.writeln();
          charsUsed += activeSnippet.length;
        }

        final activeBundleRoot = docUri != null ? TextBundleService.bundleRootForFile(docUri) : null;
        final remainingFiles = scopedMarkdownFiles
            .where((f) =>
                docUri == null ||
                (f.uri != docUri &&
                    (activeBundleRoot == null || !p.equals(f.uri, activeBundleRoot))))
            .toList();
        if (remainingFiles.isNotEmpty && charsUsed < maxChars) {
          final perFileCap = ((maxChars - charsUsed) / remainingFiles.length)
              .floor()
              .clamp(350, 2200);
          for (final fileNode in remainingFiles) {
            if (charsUsed >= maxChars) break;
            try {
              String readTargetUri = fileNode.uri;
              if (fileNode.isTextBundle) {
                final mdFile = await TextBundleService.findMarkdownFile(fileNode.uri);
                if (mdFile == null) continue;
                readTargetUri = mdFile.path;
              }
              final content = await storage.readFile(readTargetUri);
              final clean = FrontMatterService.stripFrontMatter(content).trim();
              if (clean.isNotEmpty) {
                final budgetRemaining = maxChars - charsUsed;
                final allowed = perFileCap < budgetRemaining ? perFileCap : budgetRemaining;
                final snippet = clean.length > allowed
                    ? '${clean.substring(0, allowed)}\n...[truncated]'
                    : clean;
                final relName = fileNode.path.isNotEmpty ? fileNode.path : fileNode.name;
                notesBuffer.writeln('--- Note: $relName ---');
                notesBuffer.writeln(snippet);
                notesBuffer.writeln();
                charsUsed += snippet.length;
              }
            } catch (_) {}
          }
        }
        if (notesBuffer.isNotEmpty) {
          docContent = notesBuffer.toString();
        }
      }
    }

    // Extract text (or rasterized page images for scanned PDFs) from any explicitly attached PDFs
    if (pdfPaths.isNotEmpty) {
      final attachedBuf = StringBuffer();
      if (docContent != null && docContent.trim().isNotEmpty) {
        attachedBuf.writeln(docContent.trim());
        attachedBuf.writeln();
      }
      for (final pdfPath in pdfPaths) {
        final pdfName = p.basename(pdfPath);
        final pdfRes = await PdfService.instance.preparePdfForAi(
          pdfPath,
          maxChars: 12000,
          maxVisionPages: 2,
        );
        if (pdfRes.usedVisionFallback && pdfRes.fallbackImagePaths.isNotEmpty) {
          imagePaths.addAll(pdfRes.fallbackImagePaths);
          attachedBuf.writeln('--- Attached PDF: $pdfName ---');
          attachedBuf.writeln('[Scanned/image-based PDF: ${pdfRes.fallbackImagePaths.length} page(s) attached as images for visual reading.]');
          if (pdfRes.text.isNotEmpty) {
            attachedBuf.writeln(pdfRes.text);
          }
          attachedBuf.writeln();
        } else if (pdfRes.text.isNotEmpty) {
          attachedBuf.writeln('--- Attached PDF: $pdfName ---');
          attachedBuf.writeln(pdfRes.text);
          attachedBuf.writeln();
        } else {
          attachedBuf.writeln('--- Attached PDF: $pdfName ---');
          attachedBuf.writeln('[No selectable text could be extracted from this PDF.]');
          attachedBuf.writeln();
        }
      }
      docContent = attachedBuf.toString().trim();
    }

    final effectiveDocContent = (isRag || pdfPaths.isNotEmpty) ? docContent : null;

    ref.read(aiProvider.notifier).sendMessage(
      text: promptText,
      displayMessage: displayMessage,
      systemPrompt: skillsSystemPrompt.isNotEmpty ? skillsSystemPrompt : null,
      currentDocUri: isRag ? docUri : null,
      currentDocContent: effectiveDocContent,
      parentFolder: isRag ? scopedFolderName : null,
      directoryFiles: isRag ? directoryFiles : null,
      imagePaths: imagePaths.isNotEmpty ? imagePaths : null,
      audioPath: audioPath,
      workspaceRoot: workspaceState.rootUri,
      scopedFolderPath: isRag ? workspaceState.selectedFolderUri : null,
      onWorkspaceModified: () {
        if (mounted) {
          ref.read(workspaceProvider.notifier).refreshWorkspace();
          ref.read(editorProvider.notifier).reloadModifiedTabsFromDisk();
        }
      },
      onProposedEdit: (edit) async {
        if (!mounted) return;
        final currentEditor = ref.read(editorProvider);
        final activeUri = currentEditor.activeTab?.uri;
        if (activeUri == null || (activeUri != edit.filePath && !p.equals(activeUri, edit.filePath))) {
          await ref.read(editorProvider.notifier).openFile(edit.filePath, edit.fileName);
        }
        if (!mounted) return;
        final tabContent = ref.read(editorProvider).activeTab?.content ?? edit.originalFullText;
        final start = edit.start.clamp(0, tabContent.length);
        final end = edit.end.clamp(start, tabContent.length);
        final proposal = DiffService.createProposal(
          originalFullText: tabContent,
          proposedReplacement: edit.replacementText,
          selectionStart: start,
          selectionEnd: end,
          actionTitle: edit.actionTitle,
        );
        ref.read(diffProvider.notifier).showProposal(proposal);
        if (tabContent.isNotEmpty && start < tabContent.length) {
          final remainingLen = tabContent.length - start;
          ref.read(editorProvider.notifier).highlightRange(
            offset: start,
            length: (end - start).clamp(1, remainingLen),
            color: GruvboxColors.yellow,
          );
        }
        _showGruvboxToast(
          context,
          'Review proposed edit to ${edit.fileName} (Accept / Reject)',
          color: GruvboxColors.aqua,
          duration: const Duration(seconds: 2),
        );
      },
      onConfirmWrite: _confirmWriteToolAction,
      onFileCreated: (filePath, fileName) {
        if (mounted) {
          ref.read(workspaceProvider.notifier).selectFile(filePath);
          ref.read(editorProvider.notifier).openFile(filePath, fileName);
        }
      },
    );
  }

  Future<bool> _confirmWriteToolAction(PendingWriteToolAction action) async {
    if (!mounted) return false;
    final isCreate = action.isCreate;
    final title = isCreate ? 'Create New Note?' : 'Append to Note?';
    final confirmLabel = isCreate ? 'Create Note' : 'Append';
    final previewText = action.content.length > 2000
        ? '${action.content.substring(0, 2000)}\n… (${action.content.length} chars total)'
        : action.content;

    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: GruvboxColors.bg1,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: GruvboxColors.bg3.withValues(alpha: 0.7)),
        ),
        title: Row(
          children: [
            Icon(
              isCreate ? Icons.note_add_outlined : Icons.post_add_outlined,
              size: 18,
              color: GruvboxColors.aqua,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                title,
                style: TextStyle(
                  color: GruvboxColors.fg0,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 440,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: GruvboxColors.bgHard,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: GruvboxColors.bg3.withValues(alpha: 0.6)),
                ),
                child: Text(
                  action.displayPath,
                  style: TextStyle(
                    color: GruvboxColors.yellow,
                    fontSize: 12,
                    fontFamily: 'monospace',
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 240),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: GruvboxColors.bgHard,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: GruvboxColors.bg2),
                  ),
                  child: SingleChildScrollView(
                    child: SelectableText(
                      previewText,
                      style: TextStyle(
                        color: GruvboxColors.fg1,
                        fontSize: 12,
                        height: 1.4,
                        fontFamily: 'monospace',
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, false),
            child: Text('Cancel', style: TextStyle(color: GruvboxColors.fgMuted)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: GruvboxColors.aqua,
              foregroundColor: GruvboxColors.bgHard,
            ),
            onPressed: () => Navigator.pop(dialogCtx, true),
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
    return confirmed ?? false;
  }

  void _applyAsInlineDiff(String aiText, dynamic activeTab) {
    if (activeTab == null) return;
    try {
      final content = activeTab.content.toString();
      final extractedFm = DiffService.extractFrontMatterBlock(aiText);
      final cleanContent = extractedFm ?? DiffService.extractCleanAiContent(aiText);
      final target = DiffService.findTargetRange(
        documentContent: content,
        replacementText: cleanContent,
      );

      String proposedText = cleanContent;
      if (extractedFm != null) {
        proposedText = target.end > 0
            ? '${extractedFm.trim()}\n'
            : (content.trimLeft().isEmpty ? '${extractedFm.trim()}\n' : '${extractedFm.trim()}\n\n');
      }

      final proposal = DiffService.createProposal(
        originalFullText: content,
        proposedReplacement: proposedText,
        selectionStart: target.start,
        selectionEnd: target.end,
        actionTitle: target.title,
        targetDocUri: activeTab.uri?.toString(),
      );

      ref.read(diffProvider.notifier).showProposal(proposal);
      _showGruvboxToast(
        context,
        'Created inline diff: ${target.title}',
        color: GruvboxColors.aqua,
        duration: const Duration(seconds: 1),
      );
    } catch (_) {}
  }

  void _insertIntoDoc(String aiText, dynamic activeTab) {
    if (activeTab == null) return;
    try {
      final content = activeTab.content.toString();
      final extractedFm = DiffService.extractFrontMatterBlock(aiText);
      if (extractedFm != null) {
        final updated = DiffService.applyFrontMatterToDocument(
          documentContent: content,
          frontMatterBlock: extractedFm,
        );
        ref.read(editorProvider.notifier).updateContent(updated);
        _showGruvboxToast(
          context,
          'Updated YAML frontmatter at line 1',
          color: GruvboxColors.green,
          duration: const Duration(seconds: 2),
        );
        return;
      }

      final cleanAi = DiffService.repairMissingSpaces(
        DiffService.cleanSpecialTokens(aiText),
      );
      final updated = '$content\n\n$cleanAi';
      ref.read(editorProvider.notifier).updateContent(updated);
      _showGruvboxToast(
        context,
        'Inserted into active document',
        color: GruvboxColors.green,
        duration: const Duration(seconds: 1),
      );
    } catch (_) {}
  }

  void _showFolderScopePicker(BuildContext context, WidgetRef ref) {
    final workspaceState = ref.read(workspaceProvider);
    final root = workspaceState.fileTree;
    if (root == null) return;

    final folders = <FileNode>[];
    void collectDirs(FileNode node) {
      if (node.isDirectory) {
        final lower = node.name.toLowerCase();
        if (lower != 'models' && !node.name.startsWith('.')) {
          if (node.uri != root.uri) {
            folders.add(node);
          }
          for (final c in node.children) {
            collectDirs(c);
          }
        }
      }
    }
    collectDirs(root);

    final selectedFolderUri = workspaceState.selectedFolderUri;
    final editorState = ref.read(editorProvider);
    final activeTab = editorState.activeTab;
    final aiState = ref.read(aiProvider);
    final isSingleDocFocus = aiState.singleDocumentFocus && activeTab != null;

    showModalBottomSheet(
      context: context,
      useSafeArea: true,
      backgroundColor: GruvboxColors.bg1,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(12.0)),
      ),
      builder: (sheetCtx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 12.0),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.folder_shared, color: GruvboxColors.yellow, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Select AI Working Scope',
                            style: TextStyle(color: GruvboxColors.fg, fontSize: 14, fontWeight: FontWeight.bold),
                          ),
                          Text(
                            'Focus on 1 document for full ingestion, or pick a folder / entire workspace',
                            style: TextStyle(color: GruvboxColors.gray, fontSize: 10),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      icon: Icon(Icons.close, color: GruvboxColors.gray, size: 16),
                      onPressed: () => Navigator.pop(sheetCtx),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Divider(color: GruvboxColors.bg3),
                const SizedBox(height: 4),

                // Option 0: Active Document Only (Full Context Ingestion)
                if (activeTab != null)
                  ListTile(
                    dense: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 8.0),
                    leading: Icon(
                      Icons.center_focus_strong,
                      color: isSingleDocFocus ? GruvboxColors.aqua : GruvboxColors.gray,
                      size: 20,
                    ),
                    title: Text(
                      'Active Document Only: ${activeTab.fileName}',
                      style: TextStyle(
                        color: isSingleDocFocus ? GruvboxColors.aqua : GruvboxColors.fg,
                        fontSize: 12,
                        fontWeight: isSingleDocFocus ? FontWeight.bold : FontWeight.normal,
                      ),
                    ),
                    subtitle: Text(
                      'Dedicates 100% of RAG context to this single file without folder splitting',
                      style: TextStyle(color: GruvboxColors.gray, fontSize: 10),
                    ),
                    trailing: isSingleDocFocus
                        ? Icon(Icons.check, color: GruvboxColors.aqua, size: 18)
                        : null,
                    onTap: () {
                      ref.read(aiProvider.notifier).setSingleDocumentFocus(true);
                      Navigator.pop(sheetCtx);
                      _showGruvboxToast(
                        context,
                        'Focused AI on "${activeTab.fileName}" only (full context)',
                        color: GruvboxColors.aqua,
                        duration: const Duration(seconds: 2),
                      );
                    },
                  ),

                // Option 1: Entire Workspace (All Folders)
                ListTile(
                  dense: true,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 8.0),
                  leading: Icon(
                    Icons.folder_copy,
                    color: (!isSingleDocFocus && selectedFolderUri == null) ? GruvboxColors.yellow : GruvboxColors.gray,
                    size: 20,
                  ),
                  title: Text(
                    'Entire Workspace (All Folders)',
                    style: TextStyle(
                      color: (!isSingleDocFocus && selectedFolderUri == null) ? GruvboxColors.yellow : GruvboxColors.fg,
                      fontSize: 12,
                      fontWeight: (!isSingleDocFocus && selectedFolderUri == null) ? FontWeight.bold : FontWeight.normal,
                    ),
                  ),
                  subtitle: Text(
                    'AI references notes across all folders in the workspace',
                    style: TextStyle(color: GruvboxColors.gray, fontSize: 10),
                  ),
                  trailing: (!isSingleDocFocus && selectedFolderUri == null)
                      ? Icon(Icons.check, color: GruvboxColors.yellow, size: 18)
                      : null,
                  onTap: () {
                    ref.read(aiProvider.notifier).setSingleDocumentFocus(false);
                    ref.read(workspaceProvider.notifier).clearSelectedFolder();
                    Navigator.pop(sheetCtx);
                    _showGruvboxToast(
                      context,
                      'Switched AI scope to Entire Workspace (All Folders)',
                      color: GruvboxColors.green,
                      duration: const Duration(seconds: 1),
                    );
                  },
                ),

                // Option 2..N: Individual folders
                if (folders.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 4.0),
                    child: Text(
                      'Specific Folders:',
                      style: TextStyle(color: GruvboxColors.gray, fontSize: 11, fontWeight: FontWeight.bold),
                    ),
                  ),
                  Flexible(
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: folders.length,
                      itemBuilder: (context, index) {
                        final dir = folders[index];
                        final isSelected = selectedFolderUri == dir.uri;
                        final noteCount = dir.children.where((c) => !c.isDirectory && (c.name.endsWith('.md') || c.name.endsWith('.txt'))).length;

                        return ListTile(
                          dense: true,
                          contentPadding: const EdgeInsets.symmetric(horizontal: 8.0),
                          leading: Icon(
                            Icons.folder,
                            color: isSelected ? GruvboxColors.yellow : GruvboxColors.gray,
                            size: 20,
                          ),
                          title: Text(
                            dir.path.isNotEmpty ? dir.path : dir.name,
                            style: TextStyle(
                              color: isSelected ? GruvboxColors.yellow : GruvboxColors.fg,
                              fontSize: 12,
                              fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                            ),
                          ),
                          subtitle: Text(
                            '$noteCount markdown note${noteCount == 1 ? '' : 's'}',
                            style: TextStyle(color: GruvboxColors.gray, fontSize: 10),
                          ),
                          trailing: isSelected
                              ? Icon(Icons.check, color: GruvboxColors.yellow, size: 18)
                              : null,
                          onTap: () {
                            ref.read(aiProvider.notifier).setSingleDocumentFocus(false);
                            ref.read(workspaceProvider.notifier).selectFolder(dir.uri);
                            Navigator.pop(sheetCtx);
                            _showGruvboxToast(
                              context,
                              'Switched AI scope to "${dir.name}"',
                              color: GruvboxColors.green,
                              duration: const Duration(seconds: 1),
                            );
                          },
                        );
                      },
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  void _showChatHistorySheet(BuildContext context, dynamic activeTab) {
    final aiState = ref.read(aiProvider);
    final allChats = aiState.conversations;
    final currentDocUri = activeTab?.uri;

    // Filter chats for this document vs all other workspace chats
    final docChats = currentDocUri != null
        ? allChats.where((c) => c.linkedDocUri == currentDocUri).toList()
        : <Chat>[];
    final otherChats = currentDocUri != null
        ? allChats.where((c) => c.linkedDocUri != currentDocUri).toList()
        : allChats;

    showModalBottomSheet(
      context: context,
      useSafeArea: true,
      backgroundColor: GruvboxColors.bg1,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(14.0)),
      ),
      builder: (sheetCtx) => SafeArea(
        child: Container(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.7,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 12.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Icon(Icons.history, color: GruvboxColors.aqua, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Conversation History',
                      style: TextStyle(
                        color: GruvboxColors.fg,
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: GruvboxColors.fg2,
                      side: BorderSide(color: GruvboxColors.bg3),
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    ),
                    icon: Icon(Icons.settings_backup_restore_rounded, size: 14, color: GruvboxColors.aqua),
                    label: const Text('Backup', style: TextStyle(fontSize: 11)),
                    onPressed: () {
                      Navigator.pop(sheetCtx);
                      BackupRestoreDialog.show(context);
                    },
                  ),
                  const SizedBox(width: 6),
                  ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: GruvboxColors.bg2,
                      foregroundColor: GruvboxColors.aqua,
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    ),
                    icon: const Icon(Icons.add, size: 14),
                    label: const Text('New Chat', style: TextStyle(fontSize: 11)),
                    onPressed: () {
                      Navigator.pop(sheetCtx);
                      ref.read(aiProvider.notifier).startNewChat(linkedDocUri: currentDocUri);
                    },
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Divider(color: GruvboxColors.bg3, height: 1),
              Expanded(
                child: allChats.isEmpty
                    ? Center(
                        child: Text(
                          'No saved conversations yet.',
                          style: TextStyle(color: GruvboxColors.gray, fontSize: 13),
                        ),
                      )
                    : ListView(
                        physics: const BouncingScrollPhysics(),
                        children: [
                          if (docChats.isNotEmpty) ...[
                            Padding(
                              padding: const EdgeInsets.only(top: 10.0, bottom: 4.0),
                              child: Row(
                                children: [
                                  Icon(Icons.description, size: 13, color: GruvboxColors.blue),
                                  const SizedBox(width: 4),
                                  Text(
                                    'Chats for ${activeTab?.fileName ?? "Document"} (${docChats.length})',
                                    style: TextStyle(
                                      color: GruvboxColors.blue,
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            ...docChats.map((c) => _buildChatHistoryTile(sheetCtx, c, aiState.activeChatId)),
                            const SizedBox(height: 8),
                          ],
                          if (otherChats.isNotEmpty) ...[
                            Padding(
                              padding: const EdgeInsets.only(top: 10.0, bottom: 4.0),
                              child: Row(
                                children: [
                                  Icon(Icons.folder_shared, size: 13, color: GruvboxColors.gray),
                                  const SizedBox(width: 4),
                                  Text(
                                    'All Other Conversations (${otherChats.length})',
                                    style: TextStyle(
                                      color: GruvboxColors.gray,
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            ...otherChats.map((c) => _buildChatHistoryTile(sheetCtx, c, aiState.activeChatId)),
                          ],
                        ],
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildChatHistoryTile(BuildContext sheetCtx, Chat chat, String? activeChatId) {
    final isActive = chat.id == activeChatId;

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 3.0),
      decoration: BoxDecoration(
        color: isActive ? GruvboxColors.bg2 : GruvboxColors.bgHard,
        borderRadius: BorderRadius.circular(6.0),
        border: Border.all(
          color: isActive ? GruvboxColors.aqua : GruvboxColors.bg3,
          width: isActive ? 1.5 : 1.0,
        ),
      ),
      child: ListTile(
        dense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 0.0),
        leading: Icon(
          isActive ? Icons.chat : Icons.chat_bubble_outline,
          color: isActive ? GruvboxColors.aqua : GruvboxColors.gray,
          size: 16,
        ),
        title: Text(
          chat.title,
          style: TextStyle(
            color: isActive ? GruvboxColors.aqua : GruvboxColors.fg,
            fontSize: 13,
            fontWeight: isActive ? FontWeight.bold : FontWeight.normal,
          ),
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: Text(
          'Updated: ${_formatDate(chat.updatedAt)}',
          style: TextStyle(color: GruvboxColors.gray, fontSize: 10),
        ),
        trailing: IconButton(
          icon: Icon(Icons.delete_outline, color: GruvboxColors.red, size: 16),
          tooltip: 'Delete Chat',
          onPressed: () async {
            final confirm = await showDialog<bool>(
              context: sheetCtx,
              builder: (dCtx) => AlertDialog(
                backgroundColor: GruvboxColors.bg1,
                title: Text('Delete Conversation?', style: TextStyle(color: GruvboxColors.fg, fontSize: 15)),
                content: Text('Delete "${chat.title}" permanently?', style: TextStyle(color: GruvboxColors.fgMuted, fontSize: 13)),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(dCtx, false), child: Text('Cancel', style: TextStyle(color: GruvboxColors.fgMuted))),
                  ElevatedButton(
                    style: ElevatedButton.styleFrom(backgroundColor: GruvboxColors.red, foregroundColor: GruvboxColors.bgHard),
                    onPressed: () => Navigator.pop(dCtx, true),
                    child: const Text('Delete'),
                  ),
                ],
              ),
            );
            if (confirm == true) {
              ref.read(aiProvider.notifier).deleteChat(chat.id);
            }
          },
        ),
        onTap: () {
          ref.read(aiProvider.notifier).switchChat(chat.id);
          Navigator.pop(sheetCtx);
        },
      ),
    );
  }

  String _formatDate(DateTime dt) {
    return '${dt.month}/${dt.day} ${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
  }

  void _showModelConfigSheet(BuildContext context) {
    showModalBottomSheet(
      context: context,
      useSafeArea: true,
      backgroundColor: GruvboxColors.bg1,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(14.0)),
      ),
      builder: (sheetCtx) => SafeArea(
        child: Consumer(
          builder: (context, ref, _) {
            ref.watch(themeProvider);
    final aiState = ref.watch(aiProvider);
            final currentConfig = aiState.config;
            final defaultType = aiState.defaultModelType;
            final defaultPath = aiState.defaultModelPath;

            String defaultDisplayName;
            if (defaultPath != null && defaultPath.isNotEmpty) {
              final lp = defaultPath.toLowerCase();
              final base = p.basename(defaultPath);
              if (defaultType == GemmaModelType.gemma4E4B || lp.contains('4b') || lp.contains('4-e4b')) {
                defaultDisplayName = '${GemmaModelType.gemma4E4B.displayName} ($base)';
              } else if (defaultType == GemmaModelType.gemma4E2B || lp.contains('2b') || lp.contains('4-e2b')) {
                defaultDisplayName = '${GemmaModelType.gemma4E2B.displayName} ($base)';
              } else {
                defaultDisplayName = base;
              }
            } else {
              defaultDisplayName = defaultType.displayName;
            }

            return SingleChildScrollView(
              padding: const EdgeInsets.all(16.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Icon(Icons.tune, color: GruvboxColors.aqua),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'AI Model Configuration',
                          style: TextStyle(color: GruvboxColors.fg, fontSize: 16, fontWeight: FontWeight.bold),
                        ),
                      ),
                      IconButton(
                        icon: Icon(Icons.close, color: GruvboxColors.gray, size: 18),
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        onPressed: () => Navigator.pop(sheetCtx),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),

                  // RAM & Battery Control Card
                  Container(
                    padding: const EdgeInsets.all(10.0),
                    decoration: BoxDecoration(
                      color: GruvboxColors.bgHard,
                      borderRadius: BorderRadius.circular(6.0),
                      border: Border.all(
                        color: aiState.isModelLoaded ? GruvboxColors.green : GruvboxColors.bg3,
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          aiState.isModelLoaded ? Icons.check_circle : Icons.power_settings_new,
                          color: aiState.isModelLoaded ? GruvboxColors.green : GruvboxColors.gray,
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                aiState.isModelLoaded ? 'Model in RAM (Active)' : 'Model Unloaded (0% Battery Draw)',
                                style: TextStyle(
                                  color: aiState.isModelLoaded ? GruvboxColors.green : GruvboxColors.fg,
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              Text(
                                aiState.isModelLoaded
                                    ? (ref.read(aiServiceProvider).loadedBackendLabel != null
                                        ? 'Backend: ${ref.read(aiServiceProvider).loadedBackendLabel} • Unload to save battery.'
                                        : 'Unload when not in use to keep phone cool and save battery.')
                                    : 'Loads automatically when chatting or tap to preload.',
                                style: TextStyle(color: GruvboxColors.gray, fontSize: 10),
                              ),
                            ],
                          ),
                        ),
                        ElevatedButton(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: aiState.isModelLoaded ? GruvboxColors.bg2 : GruvboxColors.aqua,
                            foregroundColor: aiState.isModelLoaded ? GruvboxColors.red : GruvboxColors.bgHard,
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          ),
                          onPressed: () async {
                            if (ref.read(aiProvider).isModelLoaded) {
                              ref.read(aiProvider.notifier).unloadModel();
                              Navigator.pop(sheetCtx);
                              _showGruvboxToast(
                                context,
                                'Unloaded model from RAM — 0% background battery draw',
                                color: GruvboxColors.green,
                                duration: const Duration(seconds: 2),
                              );
                            } else {
                              Navigator.pop(sheetCtx);
                              _showGruvboxToast(
                                context,
                                'Loading model into RAM...',
                                color: GruvboxColors.aqua,
                                duration: const Duration(seconds: 2),
                              );
                              final success = await ref.read(aiProvider.notifier).loadModel();
                              if (context.mounted) {
                                if (success) {
                                  _showGruvboxToast(
                                    context,
                                    'Model loaded into RAM successfully',
                                    color: GruvboxColors.green,
                                    duration: const Duration(seconds: 2),
                                  );
                                } else {
                                  final err = ref.read(aiServiceProvider).lastLoadError;
                                  _showGruvboxToast(
                                    context,
                                    err ??
                                        (Platform.isAndroid
                                            ? 'No local .litertlm model found. Running in offline assistant mode.'
                                            : 'No local .gguf model found. Running in offline assistant mode.'),
                                    color: GruvboxColors.yellow,
                                    duration: const Duration(seconds: 4),
                                  );
                                }
                              }
                            }
                          },
                          child: Text(
                            aiState.isModelLoaded ? 'Unload' : 'Load',
                            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),

                  // OpenAI-Compatible API Endpoint Card (LM Studio, llama-server, Ollama over Tailscale / LAN / localhost)
                  const _OpenAiEndpointConfigCard(),
                  const SizedBox(height: 12),

                  // Current Default Model Banner Card
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 10.0),
                    decoration: BoxDecoration(
                      color: GruvboxColors.bg2,
                      borderRadius: BorderRadius.circular(6.0),
                      border: Border.all(color: GruvboxColors.yellow.withValues(alpha: 0.6), width: 1.2),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.star, color: GruvboxColors.yellow, size: 20),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'DEFAULT MODEL (LOADED ON LAUNCH)',
                                style: TextStyle(
                                  color: GruvboxColors.yellow,
                                  fontSize: 10,
                                  fontWeight: FontWeight.bold,
                                  letterSpacing: 0.5,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                defaultDisplayName,
                                style: TextStyle(
                                  color: GruvboxColors.fg0,
                                  fontSize: 13,
                                  fontWeight: FontWeight.bold,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'Tap "★" on any model below to select it as your default.',
                                style: TextStyle(color: GruvboxColors.gray, fontSize: 10),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  // Context Window Size Card
                  Container(
                    padding: const EdgeInsets.all(10.0),
                    decoration: BoxDecoration(
                      color: GruvboxColors.bgHard,
                      borderRadius: BorderRadius.circular(6.0),
                      border: Border.all(color: GruvboxColors.bg3),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(Icons.layers, color: GruvboxColors.purple, size: 16),
                            const SizedBox(width: 6),
                            Text(
                              'Context Window (Memory & File Capacity)',
                              style: TextStyle(color: GruvboxColors.fg, fontSize: 12, fontWeight: FontWeight.bold),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Controls how many tokens (notes, folder file listings, conversation history) the on-device AI can process at once.',
                          style: TextStyle(color: GruvboxColors.gray, fontSize: 10),
                        ),
                        const SizedBox(height: 8),
                        if (currentConfig.useLmStudio &&
                            ref.read(aiServiceProvider).lmStudioContextLength != null)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Text(
                              'Desktop server auto-detected: ${_formatTokenCount(ref.read(aiServiceProvider).lmStudioContextLength!)} tokens',
                              style: TextStyle(
                                color: GruvboxColors.aqua,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        Row(
                          children: [
                            _contextSizeChip(sheetCtx, ref, currentConfig.contextSize, 4096, '4K', 'Compact'),
                            const SizedBox(width: 6),
                            _contextSizeChip(sheetCtx, ref, currentConfig.contextSize, 8192, '8K ★', 'Standard (4B/2B)'),
                            const SizedBox(width: 6),
                            _contextSizeChip(sheetCtx, ref, currentConfig.contextSize, 16384, '16K', 'Extended (2B)'),
                          ],
                        ),
                        if (currentConfig.useLmStudio) ...[
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              _contextSizeChip(sheetCtx, ref, currentConfig.contextSize, 32768, '32K', 'Desktop'),
                              const SizedBox(width: 6),
                              _contextSizeChip(sheetCtx, ref, currentConfig.contextSize, 65536, '64K', 'Desktop XL'),
                              const SizedBox(width: 6),
                              _contextSizeChip(sheetCtx, ref, currentConfig.contextSize, 131072, '128K', 'Full Gemma 4'),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),

                  // Sampling Precision Preset Card (Gemma 4: topK=64, topP=0.95)
                  Container(
                    padding: const EdgeInsets.all(10.0),
                    decoration: BoxDecoration(
                      color: GruvboxColors.bgHard,
                      borderRadius: BorderRadius.circular(6.0),
                      border: Border.all(color: GruvboxColors.bg3),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(Icons.tune_rounded, color: GruvboxColors.aqua, size: 16),
                            const SizedBox(width: 6),
                            Text(
                              'Response Precision (Temperature)',
                              style: TextStyle(color: GruvboxColors.fg, fontSize: 12, fontWeight: FontWeight.bold),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Lower values reduce typos and keep numbered lists accurate on E2B/E4B (topK: ${currentConfig.topK}, topP: ${currentConfig.topP}).',
                          style: TextStyle(color: GruvboxColors.gray, fontSize: 10),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            _temperatureChip(sheetCtx, ref, currentConfig.temperature, 0.30, 'Precise', '0.30'),
                            const SizedBox(width: 6),
                            _temperatureChip(sheetCtx, ref, currentConfig.temperature, 0.55, 'Balanced ★', '0.55'),
                            const SizedBox(width: 6),
                            _temperatureChip(sheetCtx, ref, currentConfig.temperature, 1.00, 'Creative', '1.00'),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),

                  if (Platform.isAndroid && !currentConfig.useLmStudio) ...[
                    // Android On-Device Backend Mode Card (does not affect OpenAI API endpoints)
                    Container(
                      padding: const EdgeInsets.all(10.0),
                      decoration: BoxDecoration(
                        color: GruvboxColors.bgHard,
                        borderRadius: BorderRadius.circular(6.0),
                        border: Border.all(color: GruvboxColors.bg3),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(Icons.memory_rounded, color: GruvboxColors.orange, size: 16),
                              const SizedBox(width: 6),
                              Text(
                                'On-Device Execution Backend',
                                style: TextStyle(color: GruvboxColors.fg, fontSize: 12, fontWeight: FontWeight.bold),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Auto starts on fast GPU and upgrades to CPU when context exceeds ~1.7K tokens to avoid GPU FP16 digit/typo drift.',
                            style: TextStyle(color: GruvboxColors.gray, fontSize: 10),
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              _backendModeChip(
                                sheetCtx,
                                ref,
                                currentConfig.androidBackendMode,
                                AndroidBackendMode.auto,
                                'Auto ★',
                                'GPU → CPU',
                              ),
                              const SizedBox(width: 6),
                              _backendModeChip(
                                sheetCtx,
                                ref,
                                currentConfig.androidBackendMode,
                                AndroidBackendMode.forceGpu,
                                'Force GPU',
                                'Fast ≤2K',
                              ),
                              const SizedBox(width: 6),
                              _backendModeChip(
                                sheetCtx,
                                ref,
                                currentConfig.androidBackendMode,
                                AndroidBackendMode.forceCpu,
                                'Force CPU',
                                'Full Ctx',
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],
                  Divider(color: GruvboxColors.bg3),
                  const SizedBox(height: 8),

                  // Unified Models Section (Deduplicated)
                  FutureBuilder<List<File>>(
                    future: ref.read(aiServiceProvider).findLocalModelFiles(),
                    builder: (context, snapshot) {
                      final detected = snapshot.data ?? [];

                      // Correlate detected files with presets
                      File? file4B;
                      File? file2B;
                      final otherFiles = <File>[];

                      for (final f in detected) {
                        final lp = f.path.toLowerCase();
                        if (file4B == null && (lp.contains('4b') || lp.contains('4-e4b'))) {
                          file4B = f;
                        } else if (file2B == null && (lp.contains('2b') || lp.contains('4-e2b'))) {
                          file2B = f;
                        } else {
                          otherFiles.add(f);
                        }
                      }

                      // Include any custom model path manually browsed if not already in list
                      if (currentConfig.customModelPath != null && currentConfig.customModelPath!.isNotEmpty) {
                        final customPath = currentConfig.customModelPath!;
                        final isAlreadyInList = detected.any((f) =>
                            AiService.canonicalizePath(f.path) == AiService.canonicalizePath(customPath));
                        if (!isAlreadyInList) {
                          final f = File(customPath);
                          if (f.existsSync()) {
                            otherFiles.add(f);
                          }
                        }
                      }

                      final totalDetected = (file4B != null ? 1 : 0) + (file2B != null ? 1 : 0) + otherFiles.length;

                      bool isModelActive({required GemmaModelType modelType, String? customPath}) {
                        if (customPath != null &&
                            currentConfig.customModelPath != null &&
                            currentConfig.customModelPath!.isNotEmpty) {
                          if (AiService.canonicalizePath(currentConfig.customModelPath!) ==
                              AiService.canonicalizePath(customPath)) {
                            return true;
                          }
                        }
                        if (currentConfig.modelType == modelType) {
                          if (customPath == null ||
                              currentConfig.customModelPath == null ||
                              currentConfig.customModelPath!.isEmpty) {
                            return true;
                          }
                        }
                        return false;
                      }

                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(
                                totalDetected > 0 ? Icons.check_circle : Icons.info_outline,
                                color: totalDetected > 0 ? GruvboxColors.green : GruvboxColors.gray,
                                size: 15,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                totalDetected > 0 ? 'Available Models ($totalDetected):' : 'Available Models:',
                                style: TextStyle(
                                  color: totalDetected > 0 ? GruvboxColors.green : GruvboxColors.fg,
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),

                          // 1. Standard Model (4B Balanced)
                          _buildModelOptionTile(
                            context: context,
                            ref: ref,
                            title: GemmaModelType.gemma4E4B.displayName,
                            subtitle: file4B != null
                                ? '${p.basename(file4B.path)} • ${(file4B.lengthSync() / (1024 * 1024)).toStringAsFixed(0)}MB • ${GemmaModelType.gemma4E4B.contextLabel}'
                                : Platform.isAndroid
                                    ? '4B parameters • ${GemmaModelType.gemma4E4B.contextLabel} (Requires .litertlm file)'
                                    : '4B parameters • ${GemmaModelType.gemma4E4B.contextLabel} (Requires .gguf file)',
                            isActive: isModelActive(
                              modelType: GemmaModelType.gemma4E4B,
                              customPath: file4B?.path,
                            ),
                            isDefault: ref.read(aiProvider.notifier).isDefaultModel(
                              GemmaModelType.gemma4E4B,
                              customPath: file4B?.path,
                            ),
                            onActivate: () {
                              ref.read(aiProvider.notifier).setModelConfig(
                                    currentConfig.copyWith(
                                      modelType: GemmaModelType.gemma4E4B,
                                      customModelPath: file4B?.path ?? '',
                                    ),
                                  );
                              Navigator.pop(sheetCtx);
                              _showGruvboxToast(
                                context,
                                'Activated: ${GemmaModelType.gemma4E4B.displayName}',
                                color: GruvboxColors.green,
                              );
                            },
                            onSetDefault: () async {
                              await ref.read(aiProvider.notifier).setDefaultModel(
                                    modelType: GemmaModelType.gemma4E4B,
                                    customModelPath: file4B?.path,
                                  );
                              if (context.mounted) {
                                _showGruvboxToast(
                                  context,
                                  'Set "${GemmaModelType.gemma4E4B.displayName}" as default model',
                                  color: GruvboxColors.yellow,
                                );
                              }
                            },
                          ),

                          // 2. Lightweight Model (2B Fast)
                          _buildModelOptionTile(
                            context: context,
                            ref: ref,
                            title: GemmaModelType.gemma4E2B.displayName,
                            subtitle: file2B != null
                                ? '${p.basename(file2B.path)} • ${(file2B.lengthSync() / (1024 * 1024)).toStringAsFixed(0)}MB • ${GemmaModelType.gemma4E2B.contextLabel}'
                                : Platform.isAndroid
                                    ? '2B parameters • ${GemmaModelType.gemma4E2B.contextLabel} (Requires .litertlm file)'
                                    : '2B parameters • ${GemmaModelType.gemma4E2B.contextLabel} (Requires .gguf file)',
                            isActive: isModelActive(
                              modelType: GemmaModelType.gemma4E2B,
                              customPath: file2B?.path,
                            ),
                            isDefault: ref.read(aiProvider.notifier).isDefaultModel(
                              GemmaModelType.gemma4E2B,
                              customPath: file2B?.path,
                            ),
                            onActivate: () {
                              ref.read(aiProvider.notifier).setModelConfig(
                                    currentConfig.copyWith(
                                      modelType: GemmaModelType.gemma4E2B,
                                      customModelPath: file2B?.path ?? '',
                                    ),
                                  );
                              Navigator.pop(sheetCtx);
                              _showGruvboxToast(
                                context,
                                'Activated: ${GemmaModelType.gemma4E2B.displayName}',
                                color: GruvboxColors.green,
                              );
                            },
                            onSetDefault: () async {
                              await ref.read(aiProvider.notifier).setDefaultModel(
                                    modelType: GemmaModelType.gemma4E2B,
                                    customModelPath: file2B?.path,
                                  );
                              if (context.mounted) {
                                _showGruvboxToast(
                                  context,
                                  'Set "${GemmaModelType.gemma4E2B.displayName}" as default model',
                                  color: GruvboxColors.yellow,
                                );
                              }
                            },
                          ),

                          // 3. Other custom local .gguf files
                          ...otherFiles.map((file) {
                            final fileName = p.basename(file.path);
                            final isCurrentlyActive = isModelActive(
                              modelType: GemmaModelType.customGGUF,
                              customPath: file.path,
                            );
                            final isDefault = ref.read(aiProvider.notifier).isDefaultModel(
                                  GemmaModelType.customGGUF,
                                  customPath: file.path,
                                );
                            String fileSizeMB = '0';
                            try {
                              fileSizeMB = (file.lengthSync() / (1024 * 1024)).toStringAsFixed(0);
                            } catch (_) {}

                            return _buildModelOptionTile(
                              context: context,
                              ref: ref,
                              title: fileName,
                              subtitle: '${fileSizeMB}MB • ${file.path}',
                              isActive: isCurrentlyActive,
                              isDefault: isDefault,
                              onActivate: () {
                                ref.read(aiProvider.notifier).setModelConfig(
                                      currentConfig.copyWith(
                                        modelType: GemmaModelType.customGGUF,
                                        customModelPath: file.path,
                                      ),
                                    );
                                Navigator.pop(sheetCtx);
                                _showGruvboxToast(
                                  context,
                                  'Activated model: $fileName',
                                  color: GruvboxColors.green,
                                );
                              },
                              onSetDefault: () async {
                                await ref.read(aiProvider.notifier).setDefaultModel(
                                      modelType: GemmaModelType.customGGUF,
                                      customModelPath: file.path,
                                    );
                                if (context.mounted) {
                                  _showGruvboxToast(
                                    context,
                                    'Set "$fileName" as default model',
                                    color: GruvboxColors.yellow,
                                  );
                                }
                              },
                            );
                          }),
                          const SizedBox(height: 8),
                        ],
                      );
                    },
                  ),

                  // Button to pick a local model file from device
                  ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: GruvboxColors.bg2,
                      foregroundColor: GruvboxColors.aqua,
                      minimumSize: const Size(double.infinity, 38),
                    ),
                    icon: const Icon(Icons.file_open, size: 16),
                    label: Text(
                      Platform.isAndroid
                          ? 'Browse / Select LiteRT-LM Model File...'
                          : 'Browse / Select Custom GGUF File...',
                    ),
                    onPressed: () async {
                      try {
                        final pickedPaths = await NativePickerLauncherDialog.showFilePicker(
                          context,
                          title: Platform.isAndroid
                              ? 'Select LiteRT-LM Model File'
                              : 'Select GGUF Model File',
                          subtitle: Platform.isAndroid
                              ? 'Browse local storage for a Gemma .litertlm model file.'
                              : 'Browse local storage for a Gemma .gguf model file.',
                          icon: Icons.file_open_outlined,
                          iconColor: GruvboxColors.aqua,
                          actionButtonLabel: 'Open System File Picker',
                          onLaunchPicker: () async {
                            final result = await FilePickerPlatform.instance.pickFiles(
                              dialogTitle: Platform.isAndroid
                                  ? 'Select LiteRT-LM Model File'
                                  : 'Select GGUF Model File',
                              type: FileType.custom,
                              allowedExtensions: Platform.isAndroid
                                  ? ['litertlm', 'task']
                                  : ['gguf', 'bin', 'task'],
                            );
                            if (result.isNotEmpty && result.first.path != null) {
                              return [result.first.path!];
                            }
                            return null;
                          },
                        );

                        if (pickedPaths != null && pickedPaths.isNotEmpty) {
                          final persistentPath = await ref
                              .read(aiServiceProvider)
                              .resolvePersistentModelPath(pickedPaths.first);
                          final fileName = p.basename(persistentPath);
                          final lowerName = fileName.toLowerCase();
                          final inferredType = (lowerName.contains('e4b') || lowerName.contains('4b'))
                              ? GemmaModelType.gemma4E4B
                              : ((lowerName.contains('e2b') || lowerName.contains('2b'))
                                  ? GemmaModelType.gemma4E2B
                                  : GemmaModelType.customGGUF);

                          await ref.read(aiProvider.notifier).setDefaultModel(
                                modelType: inferredType,
                                customModelPath: persistentPath,
                              );
                          if (context.mounted) {
                            Navigator.pop(sheetCtx);
                            _showGruvboxToast(
                              context,
                              'Loading $fileName...',
                              color: GruvboxColors.aqua,
                              duration: const Duration(seconds: 2),
                            );
                          }
                          final loaded = await ref.read(aiProvider.notifier).loadModel();
                          if (context.mounted) {
                            if (loaded) {
                              _showGruvboxToast(
                                context,
                                'Saved & loaded: $fileName',
                                color: GruvboxColors.green,
                                duration: const Duration(seconds: 3),
                              );
                            } else {
                              final err = ref.read(aiServiceProvider).lastLoadError;
                              _showGruvboxToast(
                                context,
                                err ?? 'Saved path, but failed to load $fileName',
                                color: GruvboxColors.red,
                                duration: const Duration(seconds: 4),
                              );
                            }
                          }
                        }
                      } catch (_) {}
                    },
                  ),
                  const SizedBox(height: 10),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildModelOptionTile({
    required BuildContext context,
    required WidgetRef ref,
    required String title,
    required String subtitle,
    required bool isActive,
    required bool isDefault,
    required VoidCallback onActivate,
    required VoidCallback onSetDefault,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 6.0),
      decoration: BoxDecoration(
        color: isActive ? GruvboxColors.bg2 : GruvboxColors.bgHard,
        borderRadius: BorderRadius.circular(6.0),
        border: Border.all(
          color: isActive
              ? GruvboxColors.aqua
              : (isDefault ? GruvboxColors.yellow.withValues(alpha: 0.6) : GruvboxColors.bg3),
          width: (isActive || isDefault) ? 1.4 : 1.0,
        ),
      ),
      child: ListTile(
        dense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 2.0),
        leading: Icon(
          isActive
              ? Icons.radio_button_checked
              : (isDefault ? Icons.star : Icons.radio_button_unchecked),
          color: isActive
              ? GruvboxColors.aqua
              : (isDefault ? GruvboxColors.yellow : GruvboxColors.gray),
          size: 18,
        ),
        title: Text(
          title,
          style: TextStyle(
            color: isActive ? GruvboxColors.aqua : (isDefault ? GruvboxColors.yellow : GruvboxColors.fg),
            fontSize: 13,
            fontWeight: (isActive || isDefault) ? FontWeight.bold : FontWeight.normal,
          ),
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: Text(
          subtitle,
          style: TextStyle(color: GruvboxColors.gray, fontSize: 10),
          overflow: TextOverflow.ellipsis,
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isActive)
              Container(
                margin: const EdgeInsets.only(right: 6),
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                decoration: BoxDecoration(
                  color: GruvboxColors.aqua.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(3),
                  border: Border.all(color: GruvboxColors.aqua),
                ),
                child: Text(
                  'ACTIVE',
                  style: TextStyle(color: GruvboxColors.aqua, fontSize: 9, fontWeight: FontWeight.bold),
                ),
              ),
            if (isDefault)
              Container(
                margin: const EdgeInsets.only(right: 4),
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                decoration: BoxDecoration(
                  color: GruvboxColors.yellow.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(3),
                  border: Border.all(color: GruvboxColors.yellow),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.star, size: 10, color: GruvboxColors.yellow),
                    const SizedBox(width: 2),
                    Text(
                      'DEFAULT',
                      style: TextStyle(color: GruvboxColors.yellow, fontSize: 9, fontWeight: FontWeight.bold),
                    ),
                  ],
                ),
              ),
            IconButton(
              icon: Icon(
                isDefault ? Icons.star : Icons.star_border,
                size: 18,
                color: isDefault ? GruvboxColors.yellow : GruvboxColors.gray,
              ),
              tooltip: isDefault ? 'Current Default Model' : 'Set as Default Model',
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
              onPressed: onSetDefault,
            ),
          ],
        ),
        onTap: onActivate,
      ),
    );
  }

  Widget _contextSizeChip(BuildContext ctx, WidgetRef ref, int currentSize, int targetSize, String label, String subtitle) {
    final isSelected = currentSize == targetSize;
    return Expanded(
      child: InkWell(
        onTap: () async {
          await ref.read(aiProvider.notifier).setContextSize(targetSize);
          if (ctx.mounted) {
            _showGruvboxToast(
              ctx,
              'Context window set to $targetSize tokens (KV cache reallocated)',
              color: GruvboxColors.green,
              duration: const Duration(seconds: 2),
            );
          }
        },
        borderRadius: BorderRadius.circular(4.0),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 6.0, horizontal: 4.0),
          decoration: BoxDecoration(
            color: isSelected ? GruvboxColors.purple.withValues(alpha: 0.2) : GruvboxColors.bg2,
            borderRadius: BorderRadius.circular(4.0),
            border: Border.all(
              color: isSelected ? GruvboxColors.purple : GruvboxColors.bg3,
              width: isSelected ? 1.4 : 0.8,
            ),
          ),
          child: Column(
            children: [
              Text(
                label,
                style: TextStyle(
                  color: isSelected ? GruvboxColors.purple : GruvboxColors.fg,
                  fontSize: 10,
                  fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: TextStyle(
                  color: isSelected ? GruvboxColors.fg : GruvboxColors.gray,
                  fontSize: 8,
                ),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _temperatureChip(BuildContext ctx, WidgetRef ref, double currentTemp, double targetTemp, String label, String subtitle) {
    final isSelected = (currentTemp - targetTemp).abs() < 0.05;
    return Expanded(
      child: InkWell(
        onTap: () async {
          await ref.read(aiProvider.notifier).setTemperature(targetTemp);
          if (ctx.mounted) {
            _showGruvboxToast(
              ctx,
              'Sampling set to $label (temp $subtitle)',
              color: GruvboxColors.aqua,
              duration: const Duration(seconds: 2),
            );
          }
        },
        borderRadius: BorderRadius.circular(4.0),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 6.0, horizontal: 4.0),
          decoration: BoxDecoration(
            color: isSelected ? GruvboxColors.aqua.withValues(alpha: 0.2) : GruvboxColors.bg2,
            borderRadius: BorderRadius.circular(4.0),
            border: Border.all(
              color: isSelected ? GruvboxColors.aqua : GruvboxColors.bg3,
              width: isSelected ? 1.4 : 0.8,
            ),
          ),
          child: Column(
            children: [
              Text(
                label,
                style: TextStyle(
                  color: isSelected ? GruvboxColors.aqua : GruvboxColors.fg,
                  fontSize: 10,
                  fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: TextStyle(
                  color: isSelected ? GruvboxColors.fg : GruvboxColors.gray,
                  fontSize: 8,
                ),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _backendModeChip(
    BuildContext ctx,
    WidgetRef ref,
    AndroidBackendMode currentMode,
    AndroidBackendMode targetMode,
    String label,
    String subtitle,
  ) {
    final isSelected = currentMode == targetMode;
    return Expanded(
      child: InkWell(
        onTap: () async {
          await ref.read(aiProvider.notifier).setAndroidBackendMode(targetMode);
          if (ctx.mounted) {
            _showGruvboxToast(
              ctx,
              'Backend set to $label ($subtitle)',
              color: GruvboxColors.orange,
              duration: const Duration(seconds: 2),
            );
          }
        },
        borderRadius: BorderRadius.circular(4.0),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 6.0, horizontal: 4.0),
          decoration: BoxDecoration(
            color: isSelected ? GruvboxColors.orange.withValues(alpha: 0.2) : GruvboxColors.bg2,
            borderRadius: BorderRadius.circular(4.0),
            border: Border.all(
              color: isSelected ? GruvboxColors.orange : GruvboxColors.bg3,
              width: isSelected ? 1.4 : 0.8,
            ),
          ),
          child: Column(
            children: [
              Text(
                label,
                style: TextStyle(
                  color: isSelected ? GruvboxColors.orange : GruvboxColors.fg,
                  fontSize: 10,
                  fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: TextStyle(
                  color: isSelected ? GruvboxColors.fg : GruvboxColors.gray,
                  fontSize: 8,
                ),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _formatDuration(Duration d) {
    final mins = d.inMinutes.toString().padLeft(1, '0');
    final secs = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$mins:$secs';
  }

  String _formatTokenCount(int n) {
    final s = n.toString();
    if (s.length <= 3) return s;
    final buf = StringBuffer();
    for (int i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) buf.write(',');
      buf.write(s[i]);
    }
    return buf.toString();
  }

  /// Slim progress bar above the composer displaying context window usage & remaining %.
  Widget _buildContextUsageBar(BuildContext context, AiState aiState, dynamic activeTab) {
    final skillState = ref.watch(skillProvider);
    final workspaceState = ref.watch(workspaceProvider);
    final aiService = ref.read(aiServiceProvider);
    final skillsPrompt = SkillService.buildSkillsSystemBlock(skillState.activeSkills);
    final docContent = activeTab?.content as String?;
    final lastRagLen = aiService.lastRagContext.length;
    final signature =
        '${aiState.activeChatId}|${aiState.messages.length}|${aiState.ragEnabled}|${aiState.singleDocumentFocus}|${aiState.config.contextSize}|${aiState.config.useLmStudio}|${aiState.config.lmStudioModelId}|${aiService.lmStudioContextLength}|${aiService.lastServerTotalTokens}|${aiState.isModelLoaded}|${skillState.activeSkillIds.join(",")}|${workspaceState.selectedFolderUri}|${docContent?.length ?? 0}|$lastRagLen';
    if (_lastContextSignature != signature && !aiState.isStreaming) {
      _lastContextSignature = signature;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          ref.read(aiProvider.notifier).refreshContextUsage(
                skillsSystemPrompt: skillsPrompt,
                activeDocContent: docContent,
                ragContextOverride: aiService.lastRagContext.isNotEmpty
                    ? aiService.lastRagContext
                    : null,
              );
        }
      });
    }

    final usage = aiState.contextUsage;
    final fraction = usage.usedFraction;
    final barColor = fraction >= 0.85
        ? GruvboxColors.red
        : (fraction >= 0.65 ? GruvboxColors.yellow : GruvboxColors.green);
    final prefix = usage.isExact ? '' : '~';

    return InkWell(
      onTap: () => _showContextBreakdownSheet(context, usage),
      child: Container(
        color: GruvboxColors.bgHard,
        padding: const EdgeInsets.symmetric(horizontal: 10.0, vertical: 4.0),
        child: Row(
          children: [
            Icon(Icons.data_usage_rounded, size: 12, color: barColor),
            const SizedBox(width: 6),
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(3),
                child: LinearProgressIndicator(
                  value: fraction,
                  minHeight: 4,
                  backgroundColor: GruvboxColors.bg2,
                  valueColor: AlwaysStoppedAnimation<Color>(barColor),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '$prefix${_formatTokenCount(usage.usedTokens)} / ${_formatTokenCount(usage.maxTokens)} • ${usage.remainingPercent}% left',
              style: AppTypography.tabularMetric(
                fraction >= 0.85 ? GruvboxColors.red : GruvboxColors.fgMuted,
                fontSize: 10,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Antigravity-style slash-command popup shown directly above the input when typing `/...`.
  Widget _buildSlashCommandPopup(BuildContext context) {
    final raw = _inputController.text;
    // Show popup only while typing a leading `/query` without a trailing space yet
    if (!raw.startsWith('/') || raw.contains(' ') || raw.contains('\n')) {
      return const SizedBox.shrink();
    }

    final query = raw.substring(1).toLowerCase();
    final skillState = ref.watch(skillProvider);
    final matches = skillState.skills.where((s) {
      if (query.isEmpty) return true;
      return s.id.toLowerCase().contains(query) ||
          s.name.toLowerCase().contains(query) ||
          s.description.toLowerCase().contains(query);
    }).toList();

    if (matches.isEmpty) return const SizedBox.shrink();

    return Container(
      margin: const EdgeInsets.fromLTRB(8.0, 4.0, 8.0, 2.0),
      constraints: const BoxConstraints(maxHeight: 200),
      decoration: BoxDecoration(
        color: GruvboxColors.bg1,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: GruvboxColors.accent.withValues(alpha: 0.45)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.25),
            blurRadius: 10,
            offset: const Offset(0, -3),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 6, 10, 4),
            child: Row(
              children: [
                Icon(Icons.auto_awesome_mosaic_outlined, size: 12, color: GruvboxColors.accent),
                const SizedBox(width: 6),
                Text(
                  'SKILLS — Tap to insert',
                  style: TextStyle(
                    color: GruvboxColors.fgMuted,
                    fontSize: 9.5,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 0.6,
                  ),
                ),
              ],
            ),
          ),
          Divider(height: 1, color: GruvboxColors.bg3),
          Flexible(
            child: ListView.separated(
              shrinkWrap: true,
              padding: const EdgeInsets.symmetric(vertical: 2),
              itemCount: matches.length,
              separatorBuilder: (_, _) => Divider(height: 1, color: GruvboxColors.bg2),
              itemBuilder: (context, index) {
                final skill = matches[index];
                return InkWell(
                  onTap: () {
                    final inserted = '/${skill.id} ';
                    _inputController.value = TextEditingValue(
                      text: inserted,
                      selection: TextSelection.collapsed(offset: inserted.length),
                    );
                    _inputFocusNode.requestFocus();
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                    child: Row(
                      children: [
                        Text(
                          '/${skill.id}',
                          style: TextStyle(
                            color: GruvboxColors.aqua,
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            fontFamily: 'JetBrainsMono',
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            skill.description,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: GruvboxColors.fgMuted, fontSize: 11),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  /// Displays active skills, recording status, and pending image/audio attachments above the input.
  Widget _buildSkillsAndAttachmentsStrip(BuildContext context) {
    final skillState = ref.watch(skillProvider);
    final recState = ref.watch(audioRecordingProvider);
    final activeSkills = skillState.activeSkills;

    if (activeSkills.isEmpty &&
        _attachedImagePaths.isEmpty &&
        _attachedPdfPaths.isEmpty &&
        _attachedAudioPath == null &&
        !recState.isRecording) {
      return const SizedBox.shrink();
    }

    return Container(
      width: double.infinity,
      color: GruvboxColors.bg1,
      padding: const EdgeInsets.fromLTRB(8.0, 5.0, 8.0, 0.0),
      child: Wrap(
        spacing: 6,
        runSpacing: 4,
        children: [
          if (recState.isRecording)
            Chip(
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              backgroundColor: GruvboxColors.red.withValues(alpha: 0.18),
              side: BorderSide(color: GruvboxColors.red.withValues(alpha: 0.6)),
              avatar: Icon(Icons.fiber_manual_record, size: 12, color: GruvboxColors.red),
              label: Text(
                'Recording ${_formatDuration(recState.elapsed)} — tap mic to stop',
                style: TextStyle(color: GruvboxColors.red, fontSize: 10.5, fontWeight: FontWeight.w600),
              ),
            ),
          for (final skill in activeSkills)
            InputChip(
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              backgroundColor: GruvboxColors.accent.withValues(alpha: 0.14),
              side: BorderSide(color: GruvboxColors.accent.withValues(alpha: 0.5)),
              label: Text(
                '/${skill.id}',
                style: TextStyle(color: GruvboxColors.accent, fontSize: 10.5, fontWeight: FontWeight.w600),
              ),
              deleteIcon: Icon(Icons.close, size: 12, color: GruvboxColors.accent),
              onDeleted: () => ref.read(skillProvider.notifier).toggleSkill(skill.id),
            ),
          for (final pdfPath in _attachedPdfPaths)
            InputChip(
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              backgroundColor: GruvboxColors.orange.withValues(alpha: 0.14),
              side: BorderSide(color: GruvboxColors.orange.withValues(alpha: 0.5)),
              avatar: Icon(Icons.picture_as_pdf_outlined, size: 13, color: GruvboxColors.orange),
              label: Text(
                p.basename(pdfPath),
                style: TextStyle(color: GruvboxColors.orange, fontSize: 10.5),
              ),
              deleteIcon: Icon(Icons.close, size: 12, color: GruvboxColors.orange),
              onDeleted: () => setState(() => _attachedPdfPaths.remove(pdfPath)),
            ),
          for (final imgPath in _attachedImagePaths)
            InputChip(
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              backgroundColor: GruvboxColors.aqua.withValues(alpha: 0.14),
              side: BorderSide(color: GruvboxColors.aqua.withValues(alpha: 0.5)),
              avatar: Icon(Icons.image_outlined, size: 13, color: GruvboxColors.aqua),
              label: Text(
                p.basename(imgPath),
                style: TextStyle(color: GruvboxColors.aqua, fontSize: 10.5),
              ),
              deleteIcon: Icon(Icons.close, size: 12, color: GruvboxColors.aqua),
              onDeleted: () => setState(() => _attachedImagePaths.remove(imgPath)),
            ),
          if (_attachedAudioPath != null)
            InputChip(
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              backgroundColor: GruvboxColors.green.withValues(alpha: 0.14),
              side: BorderSide(color: GruvboxColors.green.withValues(alpha: 0.5)),
              avatar: Icon(Icons.graphic_eq_rounded, size: 13, color: GruvboxColors.green),
              label: Text(
                'Voice clip${_attachedAudioDuration != null ? " (${_formatDuration(_attachedAudioDuration!)})" : ""}',
                style: TextStyle(color: GruvboxColors.green, fontSize: 10.5),
              ),
              deleteIcon: Icon(Icons.close, size: 12, color: GruvboxColors.green),
              onDeleted: () => setState(() {
                _attachedAudioPath = null;
                _attachedAudioDuration = null;
              }),
            ),
        ],
      ),
    );
  }

  Future<void> _pickImageAttachment(BuildContext context) async {
    if (Platform.isAndroid || Platform.isWindows) {
      final choice = await showModalBottomSheet<String>(
        context: context,
        useSafeArea: true,
        backgroundColor: GruvboxColors.bg1,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(14)),
        ),
        builder: (sheetCtx) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8.0),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  leading: Icon(Icons.photo_camera_outlined, color: GruvboxColors.aqua),
                  title: Text('Take Photo with Camera', style: TextStyle(color: GruvboxColors.fg, fontSize: 14)),
                  subtitle: Text('Snap a photo to analyze or transcribe in chat', style: TextStyle(color: GruvboxColors.gray, fontSize: 11)),
                  onTap: () => Navigator.pop(sheetCtx, 'camera'),
                ),
                ListTile(
                  leading: Icon(Icons.photo_library_outlined, color: GruvboxColors.yellow),
                  title: Text('Choose Image, PDF, or Audio', style: TextStyle(color: GruvboxColors.fg, fontSize: 14)),
                  subtitle: Text('Select an existing file from your device', style: TextStyle(color: GruvboxColors.gray, fontSize: 11)),
                  onTap: () => Navigator.pop(sheetCtx, 'file'),
                ),
              ],
            ),
          ),
        ),
      );
      if (choice == null || !mounted) return;
      if (choice == 'camera') {
        await _capturePhotoAttachment();
        return;
      }
    }
    await _pickFileAttachment();
  }

  Future<void> _capturePhotoAttachment() async {
    try {
      String? photoPath;
      if (Platform.isWindows) {
        photoPath = await WindowsCameraScanDialog.captureSinglePhoto(context);
      } else {
        const channel = MethodChannel('com.jessiejensen.quill_papyrus_ai/document_scanner');
        photoPath = await channel.invokeMethod<String>('capturePhoto');
      }
      if (photoPath != null && photoPath.isNotEmpty && mounted) {
        setState(() {
          if (!_attachedImagePaths.contains(photoPath!)) {
            _attachedImagePaths.add(photoPath);
          }
        });
      }
    } catch (e) {
      if (mounted) {
        _showGruvboxToast(
          context,
          'Camera capture failed: $e',
          color: GruvboxColors.red,
          duration: const Duration(seconds: 3),
        );
      }
    }
  }

  Future<void> _pickFileAttachment() async {
    try {
      final result = await FilePickerPlatform.instance.pickFiles(
        dialogTitle: 'Select Image, PDF, or Audio for AI Analysis',
        type: FileType.custom,
        allowedExtensions: ['png', 'jpg', 'jpeg', 'webp', 'pdf', 'wav', 'm4a', 'mp3', 'aac', 'ogg', 'flac'],
      );
      if (result.isNotEmpty && result.first.path != null && mounted) {
        final path = result.first.path!;
        final isPdf = path.toLowerCase().endsWith('.pdf');
        final isAud = AssetResolverService.isAudio(path);
        setState(() {
          if (isAud) {
            _attachedAudioPath = path;
            _attachedAudioDuration = null;
          } else if (isPdf) {
            if (!_attachedPdfPaths.contains(path)) {
              _attachedPdfPaths.add(path);
            }
          } else if (!_attachedImagePaths.contains(path)) {
            _attachedImagePaths.add(path);
          }
        });
      }
    } catch (_) {}
  }

  Future<void> _toggleVoiceChatRecording(BuildContext context) async {
    final notifier = ref.read(audioRecordingProvider.notifier);
    final recState = ref.read(audioRecordingProvider);

    if (recState.isRecording) {
      final elapsed = recState.elapsed;
      final savedPath = await notifier.stopRecording();
      if (savedPath != null && mounted) {
        setState(() {
          _attachedAudioPath = savedPath;
          _attachedAudioDuration = elapsed;
        });
        if (context.mounted) {
          _showGruvboxToast(
            context,
            'Voice prompt ready (${_formatDuration(elapsed)}) — tap Send',
            color: GruvboxColors.green,
            duration: const Duration(seconds: 2),
          );
        }
      } else if (context.mounted) {
        final err = ref.read(audioRecordingProvider).errorMessage ?? 'Could not save voice recording';
        _showGruvboxToast(context, err, color: GruvboxColors.red);
      }
    } else {
      try {
        notifier.reset();
        final tempDir = await getTemporaryDirectory();
        final ts = DateTime.now().millisecondsSinceEpoch;
        final dest = p.join(tempDir.path, 'quill_voice_chat_$ts.wav');
        final started = await notifier.startRecording(dest, forSpeechToText: true);
        if (!started && context.mounted) {
          final err = ref.read(audioRecordingProvider).errorMessage ?? 'Could not start recording';
          _showGruvboxToast(context, err, color: GruvboxColors.red);
        }
      } catch (e) {
        if (context.mounted) {
          _showGruvboxToast(context, 'Microphone error: $e', color: GruvboxColors.red);
        }
      }
    }
  }

  void _showContextBreakdownSheet(BuildContext context, ContextUsage usage) {
    final prefix = usage.isExact ? '' : '~';
    showModalBottomSheet(
      context: context,
      useSafeArea: true,
      backgroundColor: GruvboxColors.bg1,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(14)),
      ),
      builder: (sheetCtx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16.0),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(Icons.data_usage_rounded, color: GruvboxColors.accent, size: 18),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Chat Context Usage (${usage.remainingPercent}% remaining)',
                        style: TextStyle(color: GruvboxColors.fg, fontSize: 14, fontWeight: FontWeight.bold),
                      ),
                    ),
                    IconButton(
                      icon: Icon(Icons.close, size: 18, color: GruvboxColors.fgMuted),
                      onPressed: () => Navigator.pop(sheetCtx),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                _contextMetricRow('System & Active Skills', '$prefix${_formatTokenCount(usage.systemAndSkillsTokens)} tokens'),
                _contextMetricRow('Workspace RAG Context', '$prefix${_formatTokenCount(usage.ragTokens)} tokens'),
                _contextMetricRow('Chat History (last 8 msgs)', '$prefix${_formatTokenCount(usage.historyTokens)} tokens'),
                Divider(color: GruvboxColors.bg3, height: 18),
                _contextMetricRow(
                  'Remaining Capacity',
                  '$prefix${_formatTokenCount(usage.remainingTokens)} / ${_formatTokenCount(usage.maxTokens)} tokens',
                  highlight: true,
                ),
                const SizedBox(height: 6),
                Text(
                  usage.isExact
                      ? (ref.read(aiProvider).config.useLmStudio
                          ? 'Measured directly by the connected desktop server tokenizer.'
                          : 'Measured directly with LiteRT-LM tokenizer.')
                      : (ref.read(aiProvider).config.useLmStudio
                          ? 'Estimated (~4 chars/token) against desktop server context window (${_formatTokenCount(usage.maxTokens)}). Exact token count updates after your next message.'
                          : 'Estimated (~4 chars/token). Exact count activates when a desktop server or on-device tokenizer reports usage.'),
                  style: TextStyle(color: GruvboxColors.gray, fontSize: 10.5),
                ),
                const SizedBox(height: 12),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: GruvboxColors.bg2,
                    foregroundColor: GruvboxColors.aqua,
                  ),
                  icon: const Icon(Icons.refresh_rounded, size: 16),
                  label: const Text('Start Fresh Chat (Reclaim Context)'),
                  onPressed: () {
                    Navigator.pop(sheetCtx);
                    ref.read(aiProvider.notifier).startNewChat();
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _contextMetricRow(String label, String value, {bool highlight = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3.0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: TextStyle(
              color: highlight ? GruvboxColors.fg0 : GruvboxColors.fg2,
              fontSize: 12,
              fontWeight: highlight ? FontWeight.bold : FontWeight.normal,
            ),
          ),
          Text(
            value,
            style: AppTypography.tabularMetric(
              highlight ? GruvboxColors.accent : GruvboxColors.fgMuted,
              fontSize: 12,
              fontWeight: highlight ? FontWeight.bold : FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }

  void _showSkillsSheet(BuildContext context) {
    showModalBottomSheet(
      context: context,
      useSafeArea: true,
      backgroundColor: GruvboxColors.bg1,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(14)),
      ),
      builder: (sheetCtx) {
        return Consumer(
          builder: (context, ref, _) {
            final skillState = ref.watch(skillProvider);
            final workspaceRoot = ref.watch(workspaceProvider).rootUri;
            final hasWorkspace = workspaceRoot != null && workspaceRoot.isNotEmpty;

            return SafeArea(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.of(context).size.height * 0.78,
                ),
                child: Padding(
                  padding: const EdgeInsets.all(16.0),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.auto_awesome_mosaic_outlined, color: GruvboxColors.accent, size: 19),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'AI Skills',
                                  style: TextStyle(color: GruvboxColors.fg0, fontSize: 15, fontWeight: FontWeight.bold),
                                ),
                                Text(
                                  'Toggle skills on, edit in .skills/, or type /skill-name',
                                  style: TextStyle(color: GruvboxColors.gray, fontSize: 10.5),
                                ),
                              ],
                            ),
                          ),
                          if (skillState.activeSkillIds.isNotEmpty)
                            TextButton(
                              onPressed: () => ref.read(skillProvider.notifier).clearActiveSkills(),
                              child: Text('Clear', style: TextStyle(color: GruvboxColors.orange, fontSize: 11.5)),
                            ),
                          IconButton(
                            tooltip: 'Reload skills from .skills/',
                            icon: Icon(Icons.refresh_rounded, size: 18, color: GruvboxColors.fgMuted),
                            onPressed: () => ref.read(skillProvider.notifier).refreshSkills(),
                          ),
                          IconButton(
                            icon: Icon(Icons.close, size: 18, color: GruvboxColors.fgMuted),
                            onPressed: () => Navigator.pop(sheetCtx),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Divider(color: GruvboxColors.bg3, height: 1),
                      const SizedBox(height: 8),
                      Flexible(
                        child: ListView.separated(
                          shrinkWrap: true,
                          itemCount: skillState.skills.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 6),
                          itemBuilder: (context, index) {
                            final skill = skillState.skills[index];
                            final isActive = skillState.activeSkillIds.contains(skill.id);
                            return InkWell(
                              borderRadius: BorderRadius.circular(8),
                              onTap: () => ref.read(skillProvider.notifier).toggleSkill(skill.id),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                decoration: BoxDecoration(
                                  color: isActive
                                      ? GruvboxColors.accent.withValues(alpha: 0.12)
                                      : GruvboxColors.bgHard,
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                    color: isActive ? GruvboxColors.accent : GruvboxColors.bg3,
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Wrap(
                                            spacing: 6,
                                            runSpacing: 2,
                                            crossAxisAlignment: WrapCrossAlignment.center,
                                            children: [
                                              Text(
                                                skill.name,
                                                style: TextStyle(
                                                  color: GruvboxColors.fg0,
                                                  fontSize: 12.5,
                                                  fontWeight: FontWeight.bold,
                                                ),
                                              ),
                                              Text(
                                                '/${skill.id}',
                                                style: TextStyle(
                                                  color: GruvboxColors.aqua,
                                                  fontSize: 10.5,
                                                  fontFamily: 'JetBrainsMono',
                                                ),
                                              ),
                                              Container(
                                                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                                decoration: BoxDecoration(
                                                  color: GruvboxColors.bg2,
                                                  borderRadius: BorderRadius.circular(4),
                                                ),
                                                child: Text(
                                                  skill.isBuiltIn ? 'Example' : 'Workspace',
                                                  style: TextStyle(color: GruvboxColors.fgMuted, fontSize: 9),
                                                ),
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 3),
                                          Text(
                                            skill.description,
                                            style: TextStyle(color: GruvboxColors.fgMuted, fontSize: 11),
                                          ),
                                        ],
                                      ),
                                    ),
                                    if (hasWorkspace)
                                      IconButton(
                                        tooltip: skill.isBuiltIn
                                            ? 'Customize in .skills/${skill.id}/SKILL.md'
                                            : 'Edit SKILL.md',
                                        constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                                        padding: const EdgeInsets.all(4),
                                        icon: Icon(
                                          Icons.edit_outlined,
                                          size: 16,
                                          color: GruvboxColors.fgMuted,
                                        ),
                                        onPressed: () => _openSkillInEditor(context, sheetCtx, skill),
                                      ),
                                    if (hasWorkspace && !skill.isBuiltIn && skill.filePath != null)
                                      IconButton(
                                        tooltip: 'Delete workspace skill',
                                        constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                                        padding: const EdgeInsets.all(4),
                                        icon: Icon(
                                          Icons.delete_outline,
                                          size: 16,
                                          color: GruvboxColors.red.withValues(alpha: 0.85),
                                        ),
                                        onPressed: () => _confirmDeleteSkill(context, skill),
                                      ),
                                    Switch(
                                      value: isActive,
                                      activeThumbColor: GruvboxColors.accent,
                                      onChanged: (_) => ref.read(skillProvider.notifier).toggleSkill(skill.id),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                      if (hasWorkspace) ...[
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: ElevatedButton.icon(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: GruvboxColors.accent,
                                  foregroundColor: GruvboxColors.bgHard,
                                  padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
                                ),
                                icon: const Icon(Icons.add, size: 16),
                                label: const Text('New Skill', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                                onPressed: () => _showCreateSkillDialog(context, sheetCtx),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: GruvboxColors.aqua,
                                  side: BorderSide(color: GruvboxColors.aqua.withValues(alpha: 0.5)),
                                  padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
                                ),
                                icon: const Icon(Icons.create_new_folder_outlined, size: 16),
                                label: const Text('Save Examples', style: TextStyle(fontSize: 12.5)),
                                onPressed: () async {
                                  final count = await ref.read(skillProvider.notifier).installExampleSkills();
                                  await ref.read(workspaceProvider.notifier).refreshWorkspace();
                                  if (context.mounted) {
                                    _showGruvboxToast(
                                      context,
                                      count > 0
                                          ? 'Created $count example SKILL.md files in .skills/'
                                          : 'Example skills already exist in .skills/',
                                      color: GruvboxColors.green,
                                      duration: const Duration(seconds: 3),
                                    );
                                  }
                                },
                              ),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _openSkillInEditor(
    BuildContext context,
    BuildContext sheetCtx,
    AiSkill skill,
  ) async {
    final filePath = await ref.read(skillProvider.notifier).ensureEditableSkillFile(skill);
    if (filePath == null) return;
    await ref.read(workspaceProvider.notifier).refreshWorkspace();
    await ref.read(editorProvider.notifier).openFile(filePath, '${skill.id}/SKILL.md');
    if (sheetCtx.mounted) {
      Navigator.pop(sheetCtx);
    }
    if (context.mounted) {
      _showGruvboxToast(
        context,
        'Opened .skills/${skill.id}/SKILL.md in editor',
        color: GruvboxColors.aqua,
        duration: const Duration(seconds: 3),
      );
    }
  }

  Future<void> _confirmDeleteSkill(BuildContext context, AiSkill skill) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: GruvboxColors.bg1,
        title: Text('Delete /${skill.id}?', style: TextStyle(color: GruvboxColors.fg0, fontSize: 15)),
        content: Text(
          'This removes ${p.basename(skill.filePath ?? 'SKILL.md')} from your workspace. Built-in example defaults will reappear if this overrode one.',
          style: TextStyle(color: GruvboxColors.fgMuted, fontSize: 12.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, false),
            child: Text('Cancel', style: TextStyle(color: GruvboxColors.fgMuted)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, true),
            child: Text('Delete', style: TextStyle(color: GruvboxColors.red, fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    final filePath = skill.filePath;
    final deleted = await ref.read(skillProvider.notifier).deleteSkill(skill);
    if (deleted) {
      if (filePath != null) {
        await ref.read(editorProvider.notifier).closeTab(filePath);
      }
      await ref.read(workspaceProvider.notifier).refreshWorkspace();
      if (context.mounted) {
        _showGruvboxToast(
          context,
          'Deleted workspace skill /${skill.id}',
          color: GruvboxColors.orange,
          duration: const Duration(seconds: 3),
        );
      }
    }
  }

  Future<void> _showCreateSkillDialog(BuildContext context, BuildContext sheetCtx) async {
    final nameController = TextEditingController();
    final slugController = TextEditingController();
    final descController = TextEditingController();
    bool slugManuallyEdited = false;
    String? errorText;

    final createdPath = await showDialog<String>(
      context: context,
      builder: (dialogCtx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            final previewSlug = SkillService.normalizeSlug(
              slugController.text.trim().isNotEmpty
                  ? slugController.text
                  : nameController.text,
            );
            return AlertDialog(
              backgroundColor: GruvboxColors.bg1,
              title: Row(
                children: [
                  Icon(Icons.auto_awesome_mosaic_outlined, color: GruvboxColors.accent, size: 18),
                  const SizedBox(width: 8),
                  Text('New AI Skill', style: TextStyle(color: GruvboxColors.fg0, fontSize: 15)),
                ],
              ),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      controller: nameController,
                      autofocus: true,
                      style: TextStyle(color: GruvboxColors.fg0, fontSize: 13),
                      decoration: InputDecoration(
                        labelText: 'Skill Name',
                        hintText: 'e.g. Character Voice',
                        labelStyle: TextStyle(color: GruvboxColors.fgMuted, fontSize: 12),
                        hintStyle: TextStyle(color: GruvboxColors.gray, fontSize: 12),
                        isDense: true,
                      ),
                      onChanged: (val) {
                        setDialogState(() {
                          errorText = null;
                          if (!slugManuallyEdited) {
                            slugController.text = val.trim().isEmpty
                                ? ''
                                : SkillService.normalizeSlug(val);
                          }
                        });
                      },
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: slugController,
                      style: TextStyle(
                        color: GruvboxColors.aqua,
                        fontSize: 12.5,
                        fontFamily: 'JetBrainsMono',
                      ),
                      decoration: InputDecoration(
                        labelText: 'Slash Command',
                        prefixText: '/',
                        prefixStyle: TextStyle(color: GruvboxColors.aqua, fontFamily: 'JetBrainsMono'),
                        hintText: 'character-voice',
                        labelStyle: TextStyle(color: GruvboxColors.fgMuted, fontSize: 12),
                        hintStyle: TextStyle(color: GruvboxColors.gray, fontSize: 12),
                        isDense: true,
                      ),
                      onChanged: (val) {
                        slugManuallyEdited = val.trim().isNotEmpty;
                        setDialogState(() => errorText = null);
                      },
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: descController,
                      maxLines: 2,
                      style: TextStyle(color: GruvboxColors.fg0, fontSize: 12.5),
                      decoration: InputDecoration(
                        labelText: 'Short Description',
                        hintText: 'When should the AI use this skill?',
                        labelStyle: TextStyle(color: GruvboxColors.fgMuted, fontSize: 12),
                        hintStyle: TextStyle(color: GruvboxColors.gray, fontSize: 12),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Saves to .skills/$previewSlug/SKILL.md',
                      style: TextStyle(
                        color: GruvboxColors.gray,
                        fontSize: 10.5,
                        fontFamily: 'JetBrainsMono',
                      ),
                    ),
                    if (errorText != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        errorText!,
                        style: TextStyle(color: GruvboxColors.red, fontSize: 11.5),
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogCtx),
                  child: Text('Cancel', style: TextStyle(color: GruvboxColors.fgMuted)),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: GruvboxColors.accent,
                    foregroundColor: GruvboxColors.bgHard,
                  ),
                  onPressed: () async {
                    final name = nameController.text.trim();
                    if (name.isEmpty) {
                      setDialogState(() => errorText = 'Please enter a skill name.');
                      return;
                    }
                    try {
                      final path = await ref.read(skillProvider.notifier).createSkill(
                            name: name,
                            slug: slugController.text.trim(),
                            description: descController.text.trim(),
                          );
                      if (dialogCtx.mounted) {
                        Navigator.pop(dialogCtx, path);
                      }
                    } catch (e) {
                      setDialogState(() => errorText = e.toString().replaceFirst('Bad state: ', ''));
                    }
                  },
                  child: const Text('Create & Edit'),
                ),
              ],
            );
          },
        );
      },
    );

    nameController.dispose();
    slugController.dispose();
    descController.dispose();

    if (createdPath != null && createdPath.isNotEmpty) {
      final slug = p.basename(p.dirname(createdPath));
      await ref.read(workspaceProvider.notifier).refreshWorkspace();
      await ref.read(editorProvider.notifier).openFile(createdPath, '$slug/SKILL.md');
      if (sheetCtx.mounted) {
        Navigator.pop(sheetCtx);
      }
      if (context.mounted) {
        _showGruvboxToast(
          context,
          'Created .skills/$slug/SKILL.md',
          color: GruvboxColors.green,
          duration: const Duration(seconds: 3),
        );
      }
    }
  }
}

/// Cross-platform configuration card for linking to an OpenAI-compatible model server
/// (LM Studio, llama-server, Ollama, etc.) over Tailscale, LAN, or localhost, with saved server profiles.
class _OpenAiEndpointConfigCard extends ConsumerStatefulWidget {
  const _OpenAiEndpointConfigCard();

  @override
  ConsumerState<_OpenAiEndpointConfigCard> createState() => _OpenAiEndpointConfigCardState();
}

class _OpenAiEndpointConfigCardState extends ConsumerState<_OpenAiEndpointConfigCard> {
  late TextEditingController _urlCtrl;
  late TextEditingController _apiKeyCtrl;
  late TextEditingController _modelIdCtrl;
  late bool _enabled;
  bool _obscureApiKey = true;
  bool _isTesting = false;
  String? _statusMessage;
  bool _statusIsError = false;
  List<String> _discoveredModels = const [];

  @override
  void initState() {
    super.initState();
    final cfg = ref.read(aiProvider).config;
    _enabled = cfg.useLmStudio;
    _urlCtrl = TextEditingController(text: cfg.lmStudioBaseUrl);
    _apiKeyCtrl = TextEditingController(text: cfg.lmStudioApiKey);
    _modelIdCtrl = TextEditingController(text: cfg.lmStudioModelId);
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _apiKeyCtrl.dispose();
    _modelIdCtrl.dispose();
    super.dispose();
  }

  Future<void> _promptSaveProfile() async {
    final normalized = AiModelConfig.normalizeLmStudioUrl(_urlCtrl.text);
    final existing = ref
        .read(aiProvider)
        .savedEndpoints
        .where((p) => p.baseUrl == normalized)
        .firstOrNull;
    final nameCtrl = TextEditingController(text: existing?.name ?? '');

    final chosenName = await showDialog<String>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: GruvboxColors.bg1,
        title: Text(
          'Save Server Profile',
          style: TextStyle(color: GruvboxColors.fg, fontSize: 15, fontWeight: FontWeight.bold),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Give this endpoint a short name (e.g., Desktop PC, Laptop) for 1-tap switching:',
              style: TextStyle(color: GruvboxColors.fgMuted, fontSize: 12),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: nameCtrl,
              autofocus: true,
              style: TextStyle(color: GruvboxColors.fg, fontSize: 13),
              decoration: InputDecoration(
                isDense: true,
                filled: true,
                fillColor: GruvboxColors.bgHard,
                hintText: 'e.g. Desktop PC',
                hintStyle: TextStyle(color: GruvboxColors.fgMuted, fontSize: 12),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(6),
                  borderSide: BorderSide(color: GruvboxColors.bg3),
                ),
              ),
              onSubmitted: (val) => Navigator.pop(dialogCtx, val.trim()),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx),
            child: Text('Cancel', style: TextStyle(color: GruvboxColors.fgMuted)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: GruvboxColors.accent,
              foregroundColor: GruvboxColors.bgHard,
            ),
            onPressed: () => Navigator.pop(dialogCtx, nameCtrl.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    nameCtrl.dispose();

    if (chosenName == null || chosenName.isEmpty || !mounted) return;
    final saved = await ref.read(aiProvider.notifier).saveEndpointProfile(
          name: chosenName,
          baseUrl: _urlCtrl.text,
          apiKey: _apiKeyCtrl.text,
          modelId: _modelIdCtrl.text,
        );
    if (!mounted) return;
    setState(() {
      _urlCtrl.text = saved.baseUrl;
      _statusMessage = 'Saved server profile "${saved.name}" (${saved.baseUrl})';
      _statusIsError = false;
    });
  }

  Future<void> _selectProfile(SavedEndpointProfile profile) async {
    setState(() {
      _enabled = true;
      _urlCtrl.text = profile.baseUrl;
      _apiKeyCtrl.text = profile.apiKey;
      _modelIdCtrl.text = profile.modelId;
    });
    await _saveAndTest(forceEnable: true);
  }

  Future<void> _saveAndTest({bool forceEnable = false}) async {
    final nextEnabled = forceEnable ? true : _enabled;
    setState(() {
      _enabled = nextEnabled;
      _isTesting = true;
      _statusMessage = null;
      _statusIsError = false;
    });

    final result = await ref.read(aiProvider.notifier).configureAndConnectLmStudio(
          enabled: nextEnabled,
          baseUrl: _urlCtrl.text,
          apiKey: _apiKeyCtrl.text,
          modelId: _modelIdCtrl.text,
        );

    if (!mounted) return;
    final normalized = AiModelConfig.normalizeLmStudioUrl(_urlCtrl.text);
    _urlCtrl.text = normalized;
    if (result.ok && _modelIdCtrl.text.trim().isEmpty && result.models.isNotEmpty) {
      _modelIdCtrl.text = result.models.first;
    }

    setState(() {
      _isTesting = false;
      _discoveredModels = result.models;
      if (!nextEnabled) {
        _statusMessage = Platform.isAndroid
            ? 'Remote endpoint disabled. Using on-device LiteRT-LM engine.'
            : 'Remote endpoint disabled. Using local GGUF engine.';
        _statusIsError = false;
      } else if (result.ok) {
        final modelCount = result.models.length;
        _statusMessage = modelCount > 0
            ? 'Connected to $normalized ($modelCount model${modelCount == 1 ? '' : 's'} available)'
            : 'Connected to $normalized (Load a model on the server to chat)';
        _statusIsError = false;
      } else {
        _statusMessage = result.error ?? 'Failed to connect to OpenAI-compatible server.';
        _statusIsError = true;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final isConnected = ref.watch(aiProvider.select((s) => s.config.useLmStudio && s.isModelLoaded));
    final savedEndpoints = ref.watch(aiProvider.select((s) => s.savedEndpoints));
    final currentNormalizedUrl = AiModelConfig.normalizeLmStudioUrl(_urlCtrl.text);

    return Container(
      padding: const EdgeInsets.all(12.0),
      decoration: BoxDecoration(
        color: GruvboxColors.bgHard,
        borderRadius: BorderRadius.circular(8.0),
        border: Border.all(
          color: isConnected
              ? GruvboxColors.green.withValues(alpha: 0.7)
              : (_enabled ? GruvboxColors.accent.withValues(alpha: 0.5) : GruvboxColors.bg3),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.lan_outlined,
                size: 18,
                color: isConnected ? GruvboxColors.green : GruvboxColors.accent,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'OpenAI-Compatible Endpoint',
                      style: TextStyle(
                        color: GruvboxColors.fg,
                        fontSize: 13,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    Text(
                      'LM Studio, llama-server, or Ollama over Tailscale / LAN',
                      style: TextStyle(color: GruvboxColors.fgMuted, fontSize: 11),
                    ),
                  ],
                ),
              ),
              Switch(
                value: _enabled,
                activeThumbColor: GruvboxColors.accent,
                onChanged: (val) async {
                  setState(() => _enabled = val);
                  if (!val) {
                    await _saveAndTest();
                  }
                },
              ),
            ],
          ),
          if (_enabled) ...[
            if (savedEndpoints.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(
                'Saved Servers (Tap to Switch)',
                style: TextStyle(color: GruvboxColors.fgMuted, fontSize: 11, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: savedEndpoints.map((profile) {
                  final selected = profile.baseUrl == currentNormalizedUrl;
                  return InputChip(
                    visualDensity: VisualDensity.compact,
                    label: Text(
                      profile.name,
                      style: TextStyle(
                        fontSize: 11,
                        color: selected ? GruvboxColors.bgHard : GruvboxColors.fg,
                        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      ),
                    ),
                    selected: selected,
                    selectedColor: GruvboxColors.accent,
                    backgroundColor: GruvboxColors.bg1,
                    side: BorderSide(color: selected ? GruvboxColors.accent : GruvboxColors.bg3),
                    deleteIconColor: selected ? GruvboxColors.bgHard : GruvboxColors.fgMuted,
                    onPressed: _isTesting ? null : () => _selectProfile(profile),
                    onDeleted: _isTesting
                        ? null
                        : () => ref.read(aiProvider.notifier).deleteEndpointProfile(profile.id),
                  );
                }).toList(),
              ),
            ],
            const SizedBox(height: 10),
            Text(
              'Server IP Address or URL',
              style: TextStyle(color: GruvboxColors.fgMuted, fontSize: 11, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 4),
            TextField(
              controller: _urlCtrl,
              style: TextStyle(color: GruvboxColors.fg, fontSize: 12.5, fontFamily: 'monospace'),
              decoration: InputDecoration(
                isDense: true,
                filled: true,
                fillColor: GruvboxColors.bg,
                hintText: '100.x.y.z:1234 or 192.168.1.50:1234',
                hintStyle: TextStyle(color: GruvboxColors.fgMuted, fontSize: 12),
                contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(6),
                  borderSide: BorderSide(color: GruvboxColors.bg3),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(6),
                  borderSide: BorderSide(color: GruvboxColors.accent),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'API Key (Optional — Bearer Token)',
              style: TextStyle(color: GruvboxColors.fgMuted, fontSize: 11, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 4),
            TextField(
              controller: _apiKeyCtrl,
              obscureText: _obscureApiKey,
              style: TextStyle(color: GruvboxColors.fg, fontSize: 12.5, fontFamily: 'monospace'),
              decoration: InputDecoration(
                isDense: true,
                filled: true,
                fillColor: GruvboxColors.bg,
                hintText: 'lm-studio (leave blank if auth is disabled)',
                hintStyle: TextStyle(color: GruvboxColors.fgMuted, fontSize: 12),
                contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                suffixIcon: IconButton(
                  tooltip: _obscureApiKey ? 'Show API key' : 'Hide API key',
                  icon: Icon(
                    _obscureApiKey ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                    size: 16,
                    color: GruvboxColors.fgMuted,
                  ),
                  onPressed: () => setState(() => _obscureApiKey = !_obscureApiKey),
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(6),
                  borderSide: BorderSide(color: GruvboxColors.bg3),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(6),
                  borderSide: BorderSide(color: GruvboxColors.accent),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Model ID (Optional — Auto-detects loaded model if blank)',
              style: TextStyle(color: GruvboxColors.fgMuted, fontSize: 11, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 4),
            TextField(
              controller: _modelIdCtrl,
              style: TextStyle(color: GruvboxColors.fg, fontSize: 12.5, fontFamily: 'monospace'),
              decoration: InputDecoration(
                isDense: true,
                filled: true,
                fillColor: GruvboxColors.bg,
                hintText: 'e.g. google/gemma-4-e4b',
                hintStyle: TextStyle(color: GruvboxColors.fgMuted, fontSize: 12),
                contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(6),
                  borderSide: BorderSide(color: GruvboxColors.bg3),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(6),
                  borderSide: BorderSide(color: GruvboxColors.accent),
                ),
              ),
            ),
            if (_discoveredModels.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: _discoveredModels.map((id) {
                  final selected = _modelIdCtrl.text.trim() == id;
                  return ChoiceChip(
                    visualDensity: VisualDensity.compact,
                    label: Text(
                      id,
                      style: TextStyle(
                        fontSize: 11,
                        color: selected ? GruvboxColors.bgHard : GruvboxColors.fg,
                        fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      ),
                    ),
                    selected: selected,
                    selectedColor: GruvboxColors.accent,
                    backgroundColor: GruvboxColors.bg1,
                    side: BorderSide(color: selected ? GruvboxColors.accent : GruvboxColors.bg3),
                    onSelected: (_) {
                      setState(() => _modelIdCtrl.text = id);
                      _saveAndTest(forceEnable: true);
                    },
                  );
                }).toList(),
              ),
            ],
            if (_statusMessage != null) ...[
              const SizedBox(height: 8),
              Text(
                _statusMessage!,
                style: TextStyle(
                  color: _statusIsError ? GruvboxColors.red : GruvboxColors.green,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: GruvboxColors.fg,
                    side: BorderSide(color: GruvboxColors.bg3),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  ),
                  onPressed: _isTesting ? null : _promptSaveProfile,
                  icon: const Icon(Icons.bookmark_add_outlined, size: 15),
                  label: const Text('Save Server', style: TextStyle(fontSize: 12)),
                ),
                const SizedBox(width: 8),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: GruvboxColors.accent,
                    foregroundColor: GruvboxColors.bgHard,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  ),
                  onPressed: _isTesting ? null : () => _saveAndTest(forceEnable: true),
                  icon: _isTesting
                      ? SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2, color: GruvboxColors.bgHard),
                        )
                      : const Icon(Icons.link_rounded, size: 16),
                  label: Text(
                    _isTesting ? 'Connecting...' : 'Test & Connect',
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
