import 'dart:convert';
import 'package:home_widget/home_widget.dart';
import '../../features/tasks/models/task.dart';
import '../../features/projects/models/project.dart';

class WidgetBridge {
  static const _widgetName = 'PlansAppWidgetProvider';
  static const _budgetWidgetName = 'PlansBudgetWidgetProvider';

  static Future<void> notifyBudgetUpdate({
    required double balance,
    required String currencySymbol,
    double spent = 0,
    double added = 0,
  }) async {
    try {
      await HomeWidget.saveWidgetData<String>(
        'widget_budget_balance',
        balance.toStringAsFixed(2),
      );
      await HomeWidget.saveWidgetData<String>(
        'widget_budget_spent',
        spent.toStringAsFixed(2),
      );
      await HomeWidget.saveWidgetData<String>(
        'widget_budget_added',
        added.toStringAsFixed(2),
      );
      await HomeWidget.saveWidgetData<String>(
        'widget_budget_currency',
        currencySymbol,
      );
      await HomeWidget.updateWidget(
        androidName: _budgetWidgetName,
        qualifiedAndroidName: 'com.plansapp.widget.$_budgetWidgetName',
        iOSName: 'PlansBudgetWidget',
      );
    } catch (_) {}
  }

  static Future<void> notifyUpdate({
    List<Task>? allTasks,
    List<Project>? allProjects,
  }) async {
    try {
      if (allTasks != null) {
        await _saveTasks(allTasks);
      }
      if (allProjects != null) {
        await _saveProjects(allProjects);
      }
      await HomeWidget.updateWidget(
        androidName: _widgetName,
        qualifiedAndroidName: 'com.plansapp.widget.$_widgetName',
        iOSName: 'PlansWidget',
      );
    } catch (_) {}
  }

  static Map<String, dynamic> _taskToJson(Task t) {
    return {
      'id': t.id,
      'title': t.title,
      'due_date': t.dueDate?.millisecondsSinceEpoch,
      'priority': t.priority.index,
      'is_completed': t.isCompleted,
      'project_id': t.projectId,
      'subtask_total': t.subtaskTotal,
      'subtask_completed': t.subtaskCompleted,
    };
  }

  static Future<void> _saveTasks(List<Task> allTasks) async {
    final inboxTasks = allTasks
        .where((t) =>
            !t.isCompleted &&
            (t.projectId == 'default' || t.dueDate != null))
        .toList()
      ..sort((a, b) {
        if (a.dueDate == null && b.dueDate == null) return 0;
        if (a.dueDate == null) return -1;
        if (b.dueDate == null) return 1;
        return a.dueDate!.compareTo(b.dueDate!);
      });
    final timelineTasks = allTasks
        .where((t) => t.dueDate != null && !t.isCompleted)
        .toList()
      ..sort((a, b) => a.dueDate!.compareTo(b.dueDate!));
    final completedTasks = allTasks.where((t) => t.isCompleted).take(50).toList();

    await HomeWidget.saveWidgetData<String>(
      'widget_tasks_inbox',
      jsonEncode(inboxTasks.map(_taskToJson).toList()),
    );
    await HomeWidget.saveWidgetData<String>(
      'widget_tasks_timeline',
      jsonEncode(timelineTasks.map(_taskToJson).toList()),
    );
    await HomeWidget.saveWidgetData<String>(
      'widget_tasks_completed',
      jsonEncode(completedTasks.map(_taskToJson).toList()),
    );

    final projectIds = allTasks.map((t) => t.projectId).toSet();
    for (final projectId in projectIds) {
      final projectTasks =
          allTasks.where((t) => t.projectId == projectId && !t.isCompleted).toList();
      await HomeWidget.saveWidgetData<String>(
        'widget_tasks_project:$projectId',
        jsonEncode(projectTasks.map(_taskToJson).toList()),
      );
    }
  }

  static Future<void> _saveProjects(List<Project> allProjects) async {
    final filtered = allProjects.where((p) => p.id != 'default').toList();
    await HomeWidget.saveWidgetData<String>(
      'widget_projects',
      jsonEncode(filtered
          .map((p) => {
                'id': p.id,
                'name': p.name,
                'color_index': p.colorIndex,
              })
          .toList()),
    );
  }
}
