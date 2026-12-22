//! **The capability probe** — the engine's surface, checked against answers.
//!
//! Two modes, one program:
//!
//! - `--answers <list>` — runs the queries and writes what it answered.
//!   That is how the answers in the list were written: with an engine built
//!   from source, in the same DuckDB version.
//! - `--check <list>` — runs the queries and compares the answers with the
//!   ones in the list. **This is the test**: the packaged engine has to
//!   answer exactly what the engine it claims to be answers.
//!
//! **What it covers**: the types, the functions, the joins, the windows, the
//! CTEs, the transactions, the indexes, the views, the files (Parquet, JSON,
//! CSV), the extensions that are inside the library, and the errors.

use std::error::Error;
use std::fs;
use std::path::PathBuf;

use duckdb::{Connection, ToSql};

/// **One assertion** — the query, and what it has to answer.
struct Assertion {
    query: String,
    expected: String,
}

/// **The list** — pairs of a query and an answer, divided by a line of three
/// dashes.
fn read_list(path: &str) -> Vec<Assertion> {
    let text = fs::read_to_string(path).expect("the capability list");
    let mut assertions = Vec::new();
    let mut query: Vec<String> = Vec::new();
    let mut expected: Vec<String> = Vec::new();
    let mut in_answer = false;
    for line in text.lines() {
        let trimmed = line.trim();
        if trimmed == "---" {
            in_answer = true;
            continue;
        }
        if trimmed == "===" {
            assertions.push(Assertion {
                query: query.join("\n").trim().to_string(),
                expected: expected.join("\n").trim_end().to_string(),
            });
            query.clear();
            expected.clear();
            in_answer = false;
            continue;
        }
        if in_answer {
            expected.push(line.to_string());
        } else if trimmed.is_empty() || trimmed.starts_with('#') {
            // **A blank line and a comment between the blocks** — they are
            // not part of a query.
            if !query.is_empty() {
                query.clear();
            }
        } else {
            query.push(line.to_string());
        }
    }
    assertions
}

/// **The files the assertions write** — Parquet, CSV and JSON, in a
/// directory of their own.
fn make_files(dir: &PathBuf) -> Result<(), Box<dyn Error>> {
    fs::create_dir_all(dir)?;
    fs::write(
        dir.join("out.json"),
        "{\"kind\": \"q\", \"answer\": 42}\n{\"kind\": \"e\", \"answer\": 7}\n",
    )?;
    Ok(())
}

/// **The answer of one query** — the rows, or the error.
fn answer(connection: &Connection, query: &str) -> String {
    let mut statement = match connection.prepare(query) {
        Ok(statement) => statement,
        Err(error) => return format!("ERROR: {error}"),
    };
    // **The columns** — before the rows, because the rows borrow the
    // statement.
    let columns = statement.column_count();
    let mut rows = match statement.query([]) {
        Ok(rows) => rows,
        Err(error) => return format!("ERROR: {error}"),
    };
    let mut lines: Vec<String> = Vec::new();
    loop {
        match rows.next() {
            Ok(Some(row)) => {
                let mut cells: Vec<String> = Vec::with_capacity(columns);
                for index in 0..columns {
                    let value: duckdb::types::Value =
                        row.get(index).unwrap_or(duckdb::types::Value::Null);
                    cells.push(text_of(connection, &value));
                }
                lines.push(cells.join("\t"));
            }
            Ok(None) => break,
            Err(error) => return format!("ERROR: {error}"),
        }
    }
    lines.join("\n")
}

/// **The text of a value** — **the engine's own text**, asked of the engine
/// (`CAST(? AS VARCHAR)`), so that a list is "[1, 2]" and a timestamp is
/// "2023-03-10 00:00:00" ⇒ ⇒ ⇒ the same text everywhere, on every
/// platform ⇒ ⇒ ⇒ and the list is readable.
fn text_of(connection: &Connection, value: &duckdb::types::Value) -> String {
    if matches!(value, duckdb::types::Value::Null) {
        return "NULL".to_string();
    }
    let mut statement = match connection.prepare("SELECT CAST(? AS VARCHAR)") {
        Ok(statement) => statement,
        Err(_) => return "?".to_string(),
    };
    match statement.query_row([value], |row| row.get::<_, Option<String>>(0)) {
        Ok(Some(text)) => text,
        Ok(None) => "NULL".to_string(),
        Err(_) => "?".to_string(),
    }
}

fn main() -> Result<(), Box<dyn Error>> {
    let args: Vec<String> = std::env::args().collect();
    let mode = args.get(1).map(String::as_str).unwrap_or("");
    let list = args.get(2).cloned().unwrap_or_default();

    let dir = std::env::temp_dir().join(format!("duckdbx-capabilities-{}", std::process::id()));
    let _ = fs::remove_dir_all(&dir);
    make_files(&dir)?;

    let connection = Connection::open_in_memory()?;
    // **Nothing is downloaded** — the extensions that are inside the library
    // have to be inside it, and the ones that are not must not be fetched.
    connection.execute_batch(
        "SET autoinstall_known_extensions=false;\
         SET autoload_known_extensions=false;",
    )?;

    // **The crate has to be used** — the link instructions travel with its
    // rlib, and a library that is not linked carries nothing ⇒ ⇒ ⇒ so a
    // probe that does not mention it links nothing ⇒ ⇒ ⇒ and the engine's
    // symbols are missing at the link.
    #[cfg(feature = "prebuilt")]
    println!("the package is {}", duckdbx::version());

    let assertions = read_list(&list);
    if assertions.is_empty() {
        return Err("the capability list is empty".into());
    }

    match mode {
        "--answers" => {
            let mut out = String::new();
            for assertion in &assertions {
                let query = assertion.query.replace("{dir}", &dir.display().to_string());
                let answered = answer(&connection, &query);
                // **The query as it is written** — the directory is a
                // placeholder, not this machine's path.
                out.push_str(&assertion.query);
                out.push_str("\n---\n");
                out.push_str(&answered);
                out.push_str("\n===\n");
            }
            print!("{out}");
        }
        "--check" => {
            let mut failed = 0;
            for assertion in &assertions {
                let query = assertion.query.replace("{dir}", &dir.display().to_string());
                let answered = answer(&connection, &query);
                let expected = assertion.expected.trim_end();
                if answered.trim_end() != expected {
                    failed += 1;
                    println!("FAIL {}", assertion.query);
                    println!("  the engine answered: {}", answered.replace('\n', " / "));
                    println!("  the list says:       {}", expected.replace('\n', " / "));
                }
            }
            println!(
                "{} of {} capabilities answered as they should",
                assertions.len() - failed,
                assertions.len()
            );
            if failed > 0 {
                return Err(format!("{failed} capabilities did not answer as they should").into());
            }
        }
        other => return Err(format!("unknown mode: {other}").into()),
    }

    let _ = fs::remove_dir_all(&dir);
    Ok(())
}
