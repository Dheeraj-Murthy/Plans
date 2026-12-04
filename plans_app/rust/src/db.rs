use rusqlite::Connection;
use std::sync::{LazyLock, Mutex};
use crate::error::AppError;

pub(crate) static DB: LazyLock<Mutex<Option<Connection>>> = LazyLock::new(|| Mutex::new(None));

pub fn init_db(path: &str) -> Result<(), String> {
    _init_db(path).map_err(|e| e.to_string())
}

fn _init_db(path: &str) -> Result<(), AppError> {
    let conn = Connection::open(path)?;
    conn.execute_batch("PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON;")?;
    run_migrations(&conn)?;
    let mut db = DB.lock().map_err(|e| AppError::Lock(e.to_string()))?;
    *db = Some(conn);
    Ok(())
}

fn run_migrations(conn: &Connection) -> Result<(), AppError> {
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS tasks (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            description TEXT,
            due_date INTEGER,
            priority INTEGER NOT NULL DEFAULT 0,
            is_completed INTEGER NOT NULL DEFAULT 0,
            is_deleted INTEGER NOT NULL DEFAULT 0,
            project_id TEXT NOT NULL,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL,
            sort_order INTEGER NOT NULL DEFAULT 0,
            recurrence TEXT
        );
        CREATE TABLE IF NOT EXISTS projects (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            color_index INTEGER NOT NULL DEFAULT 0,
            is_deleted INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE IF NOT EXISTS changes (
            id TEXT PRIMARY KEY,
            entity_type TEXT NOT NULL,
            entity_id TEXT NOT NULL,
            operation TEXT NOT NULL,
            payload TEXT,
            timestamp INTEGER NOT NULL
        );",
    )?;

    // Idempotent column additions — "duplicate column" errors expected on existing DBs.
    conn.execute_batch("ALTER TABLE tasks ADD COLUMN sort_order INTEGER NOT NULL DEFAULT 0;")
        .ok();
    conn.execute_batch("ALTER TABLE tasks ADD COLUMN reminder_minutes INTEGER;")
        .ok();
    conn.execute_batch("ALTER TABLE tasks ADD COLUMN recurrence TEXT;")
        .ok();
    conn.execute_batch("ALTER TABLE tasks ADD COLUMN calendar_export INTEGER NOT NULL DEFAULT 0;")
        .ok();
    conn.execute_batch("ALTER TABLE projects ADD COLUMN updated_at INTEGER NOT NULL DEFAULT 0;")
        .ok();
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS subtasks (
            id TEXT PRIMARY KEY,
            task_id TEXT NOT NULL,
            title TEXT NOT NULL,
            is_completed INTEGER NOT NULL DEFAULT 0,
            sort_order INTEGER NOT NULL DEFAULT 0,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_subtasks_task_id ON subtasks(task_id);",
    )
    .ok();
    // IF NOT EXISTS / INSERT OR IGNORE — safe to discard result.
    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS sync_state (
            id INTEGER PRIMARY KEY CHECK (id = 1),
            snapshot_version INTEGER NOT NULL DEFAULT 0,
            last_synced_at TEXT,
            last_remote_checksum TEXT,
            device_id TEXT NOT NULL DEFAULT '',
            last_uploaded_version INTEGER DEFAULT 0
        );"
    ).ok();
    conn.execute_batch(
        "INSERT OR IGNORE INTO sync_state (id, snapshot_version) VALUES (1, 0);"
    ).ok();

    conn.execute_batch(
        "CREATE TABLE IF NOT EXISTS expense_categories (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            color_index INTEGER NOT NULL DEFAULT 0,
            is_deleted INTEGER NOT NULL DEFAULT 0,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL
        );
        CREATE TABLE IF NOT EXISTS budget_transactions (
            id TEXT PRIMARY KEY,
            type TEXT NOT NULL,
            amount REAL NOT NULL,
            category_id TEXT,
            note TEXT,
            occurred_at INTEGER NOT NULL,
            is_deleted INTEGER NOT NULL DEFAULT 0,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_budget_transactions_occurred_at ON budget_transactions(occurred_at);
        CREATE TABLE IF NOT EXISTS budget_settings (
            id INTEGER PRIMARY KEY CHECK (id = 1),
            reset_at INTEGER NOT NULL DEFAULT 0,
            currency_symbol TEXT NOT NULL DEFAULT '₹',
            updated_at INTEGER NOT NULL DEFAULT 0
        );",
    )
    .ok();
    conn.execute_batch("INSERT OR IGNORE INTO budget_settings (id, reset_at, currency_symbol, updated_at) VALUES (1, 0, '₹', 0);")
        .ok();

    let category_count: i64 = conn
        .query_row("SELECT COUNT(*) FROM expense_categories WHERE is_deleted = 0", [], |r| {
            r.get(0)
        })
        .unwrap_or(0);
    if category_count == 0 {
        let now = chrono::Utc::now().timestamp_millis();
        for (id, name, color_index) in [
            ("food", "Food", 0),
            ("transport", "Transport", 1),
            ("shopping", "Shopping", 2),
            ("bills", "Bills", 3),
            ("entertainment", "Entertainment", 4),
            ("other", "Other", 0),
        ] {
            conn.execute(
                "INSERT INTO expense_categories (id, name, color_index, is_deleted, created_at, updated_at) VALUES (?1, ?2, ?3, 0, ?4, ?4)",
                rusqlite::params![id, name, color_index, now],
            )
            .ok();
        }
    }

    let count: i64 = conn
        .query_row("SELECT COUNT(*) FROM projects WHERE is_deleted = 0", [], |r| {
            r.get(0)
        })?;
    if count == 0 {
        conn.execute(
            "INSERT INTO projects (id, name, color_index, is_deleted) VALUES (?1, ?2, ?3, 0)",
            rusqlite::params!["default", "Inbox", 0],
        )
        .ok();
        conn.execute(
            "INSERT INTO projects (id, name, color_index, is_deleted) VALUES (?1, ?2, ?3, 0)",
            rusqlite::params!["work", "Work", 1],
        )
        .ok();
        conn.execute(
            "INSERT INTO projects (id, name, color_index, is_deleted) VALUES (?1, ?2, ?3, 0)",
            rusqlite::params!["personal", "Personal", 2],
        )
        .ok();
        conn.execute(
            "INSERT INTO projects (id, name, color_index, is_deleted) VALUES (?1, ?2, ?3, 0)",
            rusqlite::params!["ideas", "Ideas", 3],
        )
        .ok();
    }
    Ok(())
}

pub fn with_db<F, T>(f: F) -> Result<T, String>
where
    F: FnOnce(&Connection) -> Result<T, AppError>,
{
    let guard = DB.lock().map_err(|e| AppError::Lock(e.to_string()).to_string())?;
    let conn = guard.as_ref().ok_or_else(|| AppError::NotInitialized.to_string())?;
    f(conn).map_err(|e| e.to_string())
}

#[cfg(test)]
pub(crate) mod test_support {
    use super::*;
    use std::sync::Mutex as StdMutex;

    // `DB` is a single process-global connection, so tests that each call
    // `init_db` must not run concurrently with one another.
    static TEST_LOCK: StdMutex<()> = StdMutex::new(());

    /// Points the global DB at a fresh temp-file database and returns both
    /// the lock guard (held for the test's lifetime) and the TempDir (keep
    /// it alive so the file isn't deleted mid-test).
    pub(crate) fn init_test_db() -> (std::sync::MutexGuard<'static, ()>, tempfile::TempDir) {
        let guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("test.db");
        init_db(path.to_str().unwrap()).unwrap();
        (guard, dir)
    }
}
