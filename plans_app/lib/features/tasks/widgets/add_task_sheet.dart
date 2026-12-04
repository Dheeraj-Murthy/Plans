import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/task.dart';
import '../../projects/models/project.dart';
import '../providers/task_provider.dart';
import '../providers/subtask_provider.dart';
import '../../../shared/widgets/app_chip.dart';
import '../../../theme/app_spacing.dart';
import '../../../theme/app_theme.dart';
import '../../../theme/app_typography.dart';
import '../../../shared/helpers/recurrence.dart';
import '../../../shared/helpers/task_helpers.dart';
import '../../../shared/helpers/task_parser.dart';
import '../../../shared/widgets/highlighted_task_controller.dart';
import '../../projects/providers/project_provider.dart';
import '../../../theme/app_animations.dart';
import 'subtasks_section.dart';

/// The add/edit task composer. Shown as a bottom sheet (mobile), a floating
/// dialog (editing an existing task on any platform), or hosted directly by
/// QuickAddApp (the homescreen-widget quick-add flow).
class AddTaskSheet extends ConsumerStatefulWidget {
  final Task? existingTask;

  const AddTaskSheet({super.key, this.existingTask});

  @override
  ConsumerState<AddTaskSheet> createState() => _AddTaskSheetState();
}

class _AddTaskSheetState extends ConsumerState<AddTaskSheet> {
  late final TextEditingController _titleController;
  late final TextEditingController _descriptionController;
  late DateTime? _dueDate;
  late TaskPriority _priority;
  late int _localProjectIndex;
  late int? _reminderMinutes;
  String? _recurrence;
  late bool _calendarExport;
  final _priorityKey = GlobalKey();
  final _projectKey = GlobalKey();
  final _reminderKey = GlobalKey();
  final _titleFocusNode = FocusNode();
  // Staged subtask titles for a task that doesn't exist yet — flushed to
  // real subtasks in _submit() once addTask() returns the new task's id.
  List<String> _stagedSubtasks = [];
  // Whether the dedicated subtasks block is mounted at all. Stays false (no
  // space taken from the description below) until the task actually has
  // subtasks, or the user asks for one via the "Subtask" chip.
  late bool _showSubtasks;
  // True only when the chip (not pre-existing subtasks) revealed the block,
  // so the input autofocuses for that case but doesn't steal focus from the
  // title field when a task with subtasks is simply opened for editing.
  bool _subtasksRevealedByChip = false;

  @override
  void initState() {
    super.initState();
    final task = widget.existingTask;
    _titleController = HighlightedTaskController(text: task?.title ?? '');
    _descriptionController = TextEditingController(
      text: task?.description ?? '',
    );
    _dueDate = task?.dueDate;
    _priority = task?.priority ?? TaskPriority.none;
    _reminderMinutes = task?.reminderMinutes;
    _recurrence = task?.recurrence;
    _calendarExport = task?.calendarExport ?? false;
    _showSubtasks = (task?.subtaskTotal ?? 0) > 0;

    if (task != null) {
      final projects = ref.read(projectsProvider);
      _localProjectIndex = projects.indexWhere((p) => p.id == task.projectId);
      if (_localProjectIndex < 0) _localProjectIndex = 0;
    } else {
      _localProjectIndex = 0;
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _titleFocusNode.requestFocus();
      _titleController.selection = TextSelection.fromPosition(
        TextPosition(offset: _titleController.text.length),
      );
    });
  }

  @override
  void dispose() {
    _titleController.dispose();
    _descriptionController.dispose();
    _titleFocusNode.dispose();
    super.dispose();
  }

  bool get _isEditing => widget.existingTask != null;

  @override
  Widget build(BuildContext context) {
    final projects = ref.watch(projectsProvider);
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    final currentProjectId = projects.isNotEmpty
        ? projects[_localProjectIndex % projects.length].id
        : 'default';

    return SingleChildScrollView(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          AppSpacing.xl,
          AppSpacing.xl,
          AppSpacing.xl,
          AppSpacing.xl + bottomInset,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildTitleRow(),
            const SizedBox(height: AppSpacing.md),
            _buildChipsAndActionsRow(projects, currentProjectId),
            const SizedBox(height: AppSpacing.md),
            const Divider(color: AppColors.border, height: 1, thickness: 1),
            const SizedBox(height: AppSpacing.md),
            _buildDescriptionField(),
            if (_showSubtasks) ...[
              const SizedBox(height: AppSpacing.md),
              const Divider(color: AppColors.border, height: 1, thickness: 1),
              const SizedBox(height: AppSpacing.md),
              SubtasksSection(
                taskId: widget.existingTask?.id,
                stagedTitles: _stagedSubtasks,
                onStagedTitlesChanged: (titles) =>
                    setState(() => _stagedSubtasks = titles),
                autofocusInput: _subtasksRevealedByChip,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildTitleRow() {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Icon(
          Icons.radio_button_unchecked_rounded,
          size: 20,
          color: switch (_priority) {
            TaskPriority.critical => AppColors.priorityCritical,
            TaskPriority.high => AppColors.priorityHigh,
            TaskPriority.medium => AppColors.priorityMedium,
            TaskPriority.low => AppColors.priorityLow,
            TaskPriority.none => AppColors.textMuted,
          }.withValues(alpha: 0.4),
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: TextField(
            controller: _titleController,
            focusNode: _titleFocusNode,
            autofocus: true,
            style: AppTypography.bodyLarge.copyWith(
              color: AppColors.textPrimary,
            ),
            decoration: InputDecoration(
              hintText: 'What needs to be done?',
              hintStyle: AppTypography.bodyLarge.copyWith(
                color: AppColors.textMuted,
              ),
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              isDense: true,
              contentPadding: EdgeInsets.zero,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildChipsAndActionsRow(
    List<Project> projects,
    String currentProjectId,
  ) {
    return Row(
      children: [
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              spacing: AppSpacing.sm,
              children: [
                AppChip(
                  key: _priorityKey,
                  icon: Icons.flag_outlined,
                  label: _priority == TaskPriority.none
                      ? 'Priority'
                      : _priority.name,
                  color: _priority == TaskPriority.critical
                      ? AppColors.priorityCritical
                      : _priority == TaskPriority.high
                      ? AppColors.priorityHigh
                      : _priority == TaskPriority.medium
                      ? AppColors.priorityMedium
                      : null,
                  onTap: _showPriorityMenu,
                ),
                AppChip(
                  icon: Icons.calendar_today_outlined,
                  label: _dueDate != null
                      ? formatDueDateTime(_dueDate!)
                      : 'Due date',
                  onTap: _pickDate,
                ),
                AppChip(
                  key: _reminderKey,
                  icon: Icons.notifications_outlined,
                  label: reminderLabel(_reminderMinutes),
                  color: _reminderMinutes != null ? AppColors.accent : null,
                  onTap: _showReminderMenu,
                ),
                AppChip(
                  icon: Icons.repeat_outlined,
                  label: _recurrence != null
                      ? Recurrence.fromStorage(_recurrence!).label
                      : 'Repeat',
                  color: _recurrence != null ? AppColors.accent : null,
                  onTap: _showRecurrenceMenu,
                ),
                AppChip(
                  icon: _calendarExport
                      ? Icons.event_available_outlined
                      : Icons.event_outlined,
                  label: 'Calendar',
                  color: _calendarExport ? AppColors.accent : null,
                  onTap: () =>
                      setState(() => _calendarExport = !_calendarExport),
                ),
                AppChip(
                  key: _projectKey,
                  icon: Icons.folder_outlined,
                  label:
                      projects
                          .where((p) => p.id == currentProjectId)
                          .firstOrNull
                          ?.name ??
                      'Project',
                  onTap: _showProjectMenu,
                ),
                if (!_showSubtasks)
                  AppChip(
                    icon: Icons.checklist_rounded,
                    label: 'Subtask',
                    onTap: () => setState(() {
                      _showSubtasks = true;
                      _subtasksRevealedByChip = true;
                    }),
                  ),
              ],
            ),
          ),
        ),
        if (_isEditing) ...[
          const SizedBox(width: AppSpacing.sm),
          GestureDetector(
            onTap: _deleteTask,
            child: Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: AppColors.danger.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Icon(
                Icons.delete_outline_rounded,
                size: 18,
                color: AppColors.danger,
              ),
            ),
          ),
        ],
        const SizedBox(width: AppSpacing.sm),
        GestureDetector(
          onTap: _submit,
          child: AnimatedContainer(
            duration: AppAnimations.fast,
            curve: AppAnimations.easeOut,
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: AppColors.accent,
              borderRadius: BorderRadius.circular(8),
            ),
            child: const Icon(
              Icons.arrow_upward_rounded,
              size: 18,
              color: Colors.white,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildDescriptionField() {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.short_text_rounded, size: 20, color: AppColors.textMuted),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: TextField(
            controller: _descriptionController,
            style: AppTypography.bodySmall.copyWith(
              color: AppColors.textSecondary,
            ),
            decoration: InputDecoration(
              hintText: 'Add description...',
              hintStyle: AppTypography.bodySmall.copyWith(
                color: AppColors.textMuted,
              ),
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              isDense: true,
              contentPadding: EdgeInsets.zero,
            ),
            maxLines: null,
            minLines: 1,
          ),
        ),
      ],
    );
  }

  void _deleteTask() {
    final deleted = ref
        .read(tasksProvider.notifier)
        .deleteTask(widget.existingTask!.id);
    if (deleted != null) {
      final action = TaskDeleted(deleted);
      ref.read(undoStackProvider.notifier).push(action);
      ref.read(lastUndoActionProvider.notifier).set(action);
    }
    Navigator.of(context).pop();
  }

  Future<void> _showReminderMenu() async {
    final result = await showReminderMenu(
      context,
      _reminderKey,
      _reminderMinutes,
    );
    if (result != null) {
      setState(() => _reminderMinutes = result == noReminder ? null : result);
    }
  }

  Future<void> _showPriorityMenu() async {
    final picked = await showPriorityMenu(context, _priorityKey);
    if (picked != null) setState(() => _priority = picked);
  }

  Future<void> _showProjectMenu() async {
    final projects = ref.read(projectsProvider);
    if (projects.isEmpty) return;
    final picked = await showProjectMenu(context, _projectKey, ref);
    if (picked != null) {
      final idx = projects.indexWhere((p) => p.id == picked);
      if (idx >= 0) setState(() => _localProjectIndex = idx);
    }
  }

  Future<void> _pickDate() async {
    final date = await pickDate(context, _dueDate);
    if (date != null) setState(() => _dueDate = date);
  }

  Future<void> _showRecurrenceMenu() async {
    final result = await showRecurrenceMenu(context, _recurrence);
    if (result != null) {
      setState(() => _recurrence = result.isEmpty ? null : result);
    }
  }

  Future<void> _submit() async {
    final raw = _titleController.text.trim();
    if (raw.isEmpty) return;
    final desc = _descriptionController.text.trim();
    final projects = ref.read(projectsProvider);

    final parsed = TaskParser.parse(raw, projects);
    final effectiveTitle = parsed.title.isNotEmpty ? parsed.title : raw;
    final effectiveProjectId =
        parsed.projectId ??
        (projects.isNotEmpty
            ? projects[_localProjectIndex % projects.length].id
            : 'default');
    final effectiveDueDate = parsed.dueDate ?? _dueDate;
    final effectivePriority = parsed.priority ?? _priority;
    final effectiveReminder = parsed.hasDueDate && _reminderMinutes == null
        ? parsed.defaultReminderMinutes
        : _reminderMinutes;

    final notifier = ref.read(tasksProvider.notifier);

    if (_isEditing) {
      notifier.updateTask(
        widget.existingTask!.id,
        widget.existingTask!.copyWith(
          title: effectiveTitle,
          description: desc.isNotEmpty ? desc : null,
          dueDate: effectiveDueDate,
          priority: effectivePriority,
          projectId: effectiveProjectId,
          reminderMinutes: effectiveReminder,
          recurrence: parsed.recurrence ?? _recurrence,
          calendarExport: parsed.calendarExport || _calendarExport,
        ),
      );
    } else {
      final newTask = await notifier.addTask(
        title: effectiveTitle,
        description: desc.isNotEmpty ? desc : null,
        dueDate: effectiveDueDate,
        priority: effectivePriority,
        projectId: effectiveProjectId,
        reminderMinutes: effectiveReminder,
        recurrence: parsed.recurrence ?? _recurrence,
        calendarExport: parsed.calendarExport || _calendarExport,
      );
      for (final title in _stagedSubtasks) {
        await ref.read(subtasksProvider(newTask.id).notifier).add(title);
      }
    }

    if (mounted) Navigator.of(context).pop();
  }
}
