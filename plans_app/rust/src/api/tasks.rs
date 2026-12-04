use crate::db;
use crate::error::AppError;
use crate::models::Task;
use uuid::Uuid;

pub fn get_all_tasks() -> Result<Vec<Task>, String> {
    db::with_db(|conn| {
        let mut stmt = conn.prepare(
            "SELECT id, title, description, due_date, priority, is_completed, is_deleted, project_id, created_at, updated_at, sort_order, reminder_minutes, recurrence, calendar_export \
             FROM tasks WHERE is_deleted = 0 ORDER BY sort_order ASC",
        )?;
        let rows = stmt.query_map([], |row| {
            Ok(Task {
                id: row.get(0)?,
                title: row.get(1)?,
                description: row.get(2)?,
                due_date: row.get(3)?,
                priority: row.get(4)?,
                is_completed: row.get::<_, i64>(5)? == 1,
                is_deleted: row.get::<_, i64>(6)? == 1,
                project_id: row.get(7)?,
                created_at: row.get(8)?,
                updated_at: row.get(9)?,
                sort_order: row.get(10)?,
                reminder_minutes: row.get(11)?,
                recurrence: row.get(12)?,
                calendar_export: row.get::<_, i64>(13)? == 1,
            })
        })?;
        Ok(rows.collect::<Result<Vec<_>, _>>()?)
    })
}

pub fn create_task(
    title: String,
    description: Option<String>,
    due_date: Option<i64>,
    priority: i64,
    project_id: String,
    reminder_minutes: Option<i64>,
    recurrence: Option<String>,
    id: Option<String>,
    calendar_export: bool,
) -> Result<Task, String> {
    // Callers rolling a recurring task forward (toggleTask/
    // advanceMissedRecurringTasks) pass a deterministic id derived from
    // (source task id, next due date) instead of leaving this random. Two
    // devices independently advancing the same recurring task compute the
    // same next-due date and therefore the same id, so the id-keyed sync
    // merge (upsert_task) collapses their two local inserts into one row
    // instead of both surviving as distinct "next occurrence" duplicates.
    let id = id.unwrap_or_else(|| Uuid::new_v4().to_string());
    let now = chrono::Utc::now().timestamp_millis();
    db::with_db(|conn| {
        let max_order: i64 = conn
            .query_row("SELECT COALESCE(MAX(sort_order), -1) FROM tasks WHERE is_deleted = 0", [], |r| r.get(0))?;
        let sort_order = max_order + 1;
        let task = Task {
            id,
            title,
            description,
            due_date,
            priority,
            is_completed: false,
            is_deleted: false,
            project_id,
            created_at: now,
            updated_at: now,
            sort_order,
            reminder_minutes,
            recurrence,
            calendar_export,
        };
        // ON CONFLICT(id) DO NOTHING — a caller-supplied deterministic id
        // (see above) can legitimately already exist if another device won
        // the race to create this same logical next-occurrence first (via a
        // sync merge landing before this local insert ran). Rather than
        // erroring, re-fetch and return whichever row actually won so the
        // caller always gets a valid Task back instead of a thrown
        // constraint-violation that would otherwise trigger a full reload.
        conn.execute(
            "INSERT INTO tasks (id, title, description, due_date, priority, is_completed, project_id, created_at, updated_at, sort_order, reminder_minutes, recurrence, calendar_export) \
             VALUES (?1, ?2, ?3, ?4, ?5, 0, ?6, ?7, ?8, ?9, ?10, ?11, ?12) \
             ON CONFLICT(id) DO NOTHING",
            rusqlite::params![task.id, task.title, task.description, task.due_date, task.priority, task.project_id, task.created_at, task.updated_at, task.sort_order, task.reminder_minutes, task.recurrence, task.calendar_export as i64],
        )?;
        let saved = conn.query_row(
            "SELECT id, title, description, due_date, priority, is_completed, is_deleted, project_id, created_at, updated_at, sort_order, reminder_minutes, recurrence, calendar_export \
             FROM tasks WHERE id = ?1",
            rusqlite::params![task.id],
            |row| {
                Ok(Task {
                    id: row.get(0)?,
                    title: row.get(1)?,
                    description: row.get(2)?,
                    due_date: row.get(3)?,
                    priority: row.get(4)?,
                    is_completed: row.get::<_, i64>(5)? == 1,
                    is_deleted: row.get::<_, i64>(6)? == 1,
                    project_id: row.get(7)?,
                    created_at: row.get(8)?,
                    updated_at: row.get(9)?,
                    sort_order: row.get(10)?,
                    reminder_minutes: row.get(11)?,
                    recurrence: row.get(12)?,
                    calendar_export: row.get::<_, i64>(13)? == 1,
                })
            },
        )?;
        Ok(saved)
    })
}

pub fn update_task(task_json: String) -> Result<Task, String> {
    let task: Task = serde_json::from_str(&task_json).map_err(|e| AppError::Json(e).to_string())?;
    db::with_db(|conn| {
        conn.execute(
            "UPDATE tasks SET title=?1, description=?2, due_date=?3, priority=?4, is_completed=?5, project_id=?6, updated_at=?7, sort_order=?9, reminder_minutes=?10, recurrence=?11, calendar_export=?12 WHERE id=?8",
            rusqlite::params![task.title, task.description, task.due_date, task.priority, task.is_completed as i64, task.project_id, chrono::Utc::now().timestamp_millis(), task.id, task.sort_order, task.reminder_minutes, task.recurrence, task.calendar_export as i64],
        )?;
        Ok(task)
    })
}

pub fn reorder_tasks(task_ids: Vec<String>) -> Result<(), String> {
    db::with_db(|conn| {
        let tx = conn.unchecked_transaction()?;
        let now = chrono::Utc::now().timestamp_millis();
        for (i, id) in task_ids.iter().enumerate() {
            tx.execute(
                "UPDATE tasks SET sort_order=?1, updated_at=?2 WHERE id=?3",
                rusqlite::params![i as i64, now, id],
            )?;
        }
        tx.commit()?;
        Ok(())
    })
}

pub fn delete_task(id: String) -> Result<(), String> {
    db::with_db(|conn| {
        conn.execute(
            "UPDATE tasks SET is_deleted=1, updated_at=?1 WHERE id=?2",
            rusqlite::params![chrono::Utc::now().timestamp_millis(), id],
        )?;
        Ok(())
    })
}

pub fn clear_completed() -> Result<(), String> {
    db::with_db(|conn| {
        conn.execute(
            "UPDATE tasks SET is_deleted=1, updated_at=?1 WHERE is_deleted=0 AND is_completed=1",
            rusqlite::params![chrono::Utc::now().timestamp_millis()],
        )?;
        Ok(())
    })
}

pub fn restore_task(id: String) -> Result<(), String> {
    db::with_db(|conn| {
        conn.execute(
            "UPDATE tasks SET is_deleted=0, updated_at=?1 WHERE id=?2",
            rusqlite::params![chrono::Utc::now().timestamp_millis(), id],
        )?;
        Ok(())
    })
}

/// Last-write-wins upsert by updated_at. Used when merging local data after
/// installing a remote snapshot — preserves whichever version is newer.
pub fn upsert_task(task_json: String) -> Result<(), String> {
    let task: Task = serde_json::from_str(&task_json).map_err(|e| AppError::Json(e).to_string())?;
    db::with_db(|conn| {
        conn.execute(
            "INSERT INTO tasks (id, title, description, due_date, priority, is_completed, is_deleted, project_id, created_at, updated_at, sort_order, reminder_minutes, recurrence, calendar_export)
             VALUES (?1,?2,?3,?4,?5,?6,?13,?7,?8,?9,?10,?11,?12,?14)
             ON CONFLICT(id) DO UPDATE SET
               title            = CASE WHEN excluded.updated_at > tasks.updated_at THEN excluded.title            ELSE tasks.title            END,
               description      = CASE WHEN excluded.updated_at > tasks.updated_at THEN excluded.description      ELSE tasks.description      END,
               due_date         = CASE WHEN excluded.updated_at > tasks.updated_at THEN excluded.due_date         ELSE tasks.due_date         END,
               priority         = CASE WHEN excluded.updated_at > tasks.updated_at THEN excluded.priority         ELSE tasks.priority         END,
               is_completed     = CASE WHEN excluded.updated_at > tasks.updated_at THEN excluded.is_completed     ELSE tasks.is_completed     END,
               is_deleted       = CASE WHEN excluded.updated_at > tasks.updated_at THEN excluded.is_deleted       ELSE tasks.is_deleted       END,
               project_id       = CASE WHEN excluded.updated_at > tasks.updated_at THEN excluded.project_id       ELSE tasks.project_id       END,
               updated_at       = MAX(excluded.updated_at, tasks.updated_at),
               sort_order       = CASE WHEN excluded.updated_at > tasks.updated_at THEN excluded.sort_order       ELSE tasks.sort_order       END,
               reminder_minutes = CASE WHEN excluded.updated_at > tasks.updated_at THEN excluded.reminder_minutes ELSE tasks.reminder_minutes END,
               recurrence       = CASE WHEN excluded.updated_at > tasks.updated_at THEN excluded.recurrence       ELSE tasks.recurrence       END,
               calendar_export  = CASE WHEN excluded.updated_at > tasks.updated_at THEN excluded.calendar_export  ELSE tasks.calendar_export  END",
            rusqlite::params![
                task.id, task.title, task.description, task.due_date,
                task.priority, task.is_completed as i64,
                task.project_id, task.created_at, task.updated_at,
                task.sort_order, task.reminder_minutes, task.recurrence,
                task.is_deleted as i64, task.calendar_export as i64
            ],
        )?;
        Ok(())
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::db::test_support::init_test_db;

    #[test]
    fn reorder_tasks_applies_requested_order() {
        let _db = init_test_db();
        let a = create_task("A".to_string(), None, None, 0, "default".to_string(), None, None, None, false).unwrap();
        let b = create_task("B".to_string(), None, None, 0, "default".to_string(), None, None, None, false).unwrap();
        let c = create_task("C".to_string(), None, None, 0, "default".to_string(), None, None, None, false).unwrap();

        reorder_tasks(vec![c.id.clone(), a.id.clone(), b.id.clone()]).unwrap();

        let tasks = get_all_tasks().unwrap();
        let ids: Vec<&str> = tasks.iter().map(|t| t.id.as_str()).collect();
        assert_eq!(ids, vec![c.id.as_str(), a.id.as_str(), b.id.as_str()]);
    }

    #[test]
    fn upsert_task_is_last_write_wins() {
        let _db = init_test_db();
        let created = create_task("Original".to_string(), None, None, 0, "default".to_string(), None, None, None, false).unwrap();

        let stale = serde_json::json!({
            "id": created.id, "title": "Stale", "description": null, "due_date": null,
            "priority": 0, "is_completed": false, "is_deleted": false,
            "project_id": "default", "created_at": created.created_at,
            "updated_at": created.updated_at - 10_000, "sort_order": 0,
            "reminder_minutes": null, "recurrence": null,
        });
        upsert_task(stale.to_string()).unwrap();
        let after_stale = get_all_tasks().unwrap().into_iter().find(|t| t.id == created.id).unwrap();
        assert_eq!(after_stale.title, "Original");

        let fresh = serde_json::json!({
            "id": created.id, "title": "Fresh", "description": null, "due_date": null,
            "priority": 0, "is_completed": false, "is_deleted": false,
            "project_id": "default", "created_at": created.created_at,
            "updated_at": created.updated_at + 10_000, "sort_order": 0,
            "reminder_minutes": null, "recurrence": null,
        });
        upsert_task(fresh.to_string()).unwrap();
        let after_fresh = get_all_tasks().unwrap().into_iter().find(|t| t.id == created.id).unwrap();
        assert_eq!(after_fresh.title, "Fresh");
    }

    // Two devices rolling the same recurring task forward independently
    // compute the same deterministic id and both call create_task with it —
    // this must collapse into one row, not error or duplicate.
    #[test]
    fn create_task_with_existing_id_returns_existing_row_instead_of_duplicating() {
        let _db = init_test_db();
        let first = create_task(
            "Next occurrence".to_string(), None, None, 0, "default".to_string(), None, None,
            Some("deterministic-id-1".to_string()), false,
        ).unwrap();

        let second = create_task(
            "Next occurrence (other device)".to_string(), None, None, 0, "default".to_string(), None, None,
            Some("deterministic-id-1".to_string()), false,
        ).unwrap();

        assert_eq!(first.id, second.id);
        assert_eq!(second.title, "Next occurrence");
        let all = get_all_tasks().unwrap();
        assert_eq!(all.iter().filter(|t| t.id == "deterministic-id-1").count(), 1);
    }

    #[test]
    fn calendar_export_round_trips_and_merges_last_write_wins() {
        let _db = init_test_db();
        let off = create_task("Wake up".to_string(), None, None, 0, "default".to_string(), None, None, None, false).unwrap();
        let on = create_task("Presentation".to_string(), None, None, 0, "default".to_string(), None, None, None, true).unwrap();
        assert!(!off.calendar_export);
        assert!(on.calendar_export);

        // update_task flips it.
        let mut flipped = off.clone();
        flipped.calendar_export = true;
        update_task(serde_json::to_string(&flipped).unwrap()).unwrap();
        let after = get_all_tasks().unwrap().into_iter().find(|t| t.id == off.id).unwrap();
        assert!(after.calendar_export);

        // A stale remote copy must not turn it back off.
        let stale = serde_json::json!({
            "id": off.id, "title": "Wake up", "description": null, "due_date": null,
            "priority": 0, "is_completed": false, "is_deleted": false,
            "project_id": "default", "created_at": off.created_at,
            "updated_at": after.updated_at - 10_000, "sort_order": 0,
            "reminder_minutes": null, "recurrence": null, "calendar_export": false,
        });
        upsert_task(stale.to_string()).unwrap();
        let merged = get_all_tasks().unwrap().into_iter().find(|t| t.id == off.id).unwrap();
        assert!(merged.calendar_export);

        // JSON from an older client without the field deserializes as false.
        let legacy = serde_json::json!({
            "id": "legacy-1", "title": "Old", "description": null, "due_date": null,
            "priority": 0, "is_completed": false, "is_deleted": false,
            "project_id": "default", "created_at": 1, "updated_at": 1, "sort_order": 0,
        });
        upsert_task(legacy.to_string()).unwrap();
        let old = get_all_tasks().unwrap().into_iter().find(|t| t.id == "legacy-1").unwrap();
        assert!(!old.calendar_export);
    }
}
