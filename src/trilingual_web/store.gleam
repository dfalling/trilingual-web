//// SQLite persistence for settings and history, via `sqlight`.
////
//// The app is single-user, so settings are one shared row (as the Android
//// app's DataStore was) and history is one shared feed. Connections are
//// opened per call, which keeps concurrent requests from sharing SQLite
//// handles; WAL mode keeps that cheap.

import gleam/dynamic/decode
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import sqlight
import trilingual_web/languages

pub type Settings {
  Settings(
    /// Active languages in the order the user added them; at least two.
    languages: List(String),
    /// The language the user is currently writing in; always in [languages].
    source: String,
    /// The composer's in-progress text, kept so button clicks elsewhere on
    /// the page (language chips, reuse, delete) never lose what was typed.
    draft: String,
  )
}

pub type Entry {
  Entry(
    id: Int,
    created_at: Int,
    source_language: String,
    source_text: String,
    /// JSON object keyed by language code, target order preserved.
    translations_json: String,
  )
}

pub fn targets(settings: Settings) -> List(String) {
  settings.languages
  |> list.filter(fn(code) { code != settings.source })
}

/// Creates tables and the default settings row if they don't exist yet.
pub fn init(connection: sqlight.Connection) -> Result(Nil, sqlight.Error) {
  use _ <- result.try(sqlight.exec(
    "
    PRAGMA journal_mode=WAL;
    PRAGMA busy_timeout=5000;
    CREATE TABLE IF NOT EXISTS settings (
      id INTEGER PRIMARY KEY CHECK (id = 1),
      languages TEXT NOT NULL,
      source TEXT NOT NULL,
      draft TEXT NOT NULL DEFAULT ''
    );
    CREATE TABLE IF NOT EXISTS entries (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      created_at INTEGER NOT NULL,
      source_language TEXT NOT NULL,
      source_text TEXT NOT NULL,
      translations TEXT NOT NULL
    );
    ",
    on: connection,
  ))
  migrate(connection)
  let assert [default_source, ..] = languages.default_codes
  sqlight.query(
    "INSERT OR IGNORE INTO settings (id, languages, source, draft) VALUES (?, ?, ?, '')",
    on: connection,
    with: [
      sqlight.int(1),
      sqlight.text(string.join(languages.default_codes, ",")),
      sqlight.text(default_source),
    ],
    expecting: decode.success(Nil),
  )
  |> result.replace(Nil)
}

/// Older databases predate the draft column; add it if missing.
fn migrate(connection: sqlight.Connection) -> Nil {
  let decoder = {
    use name <- decode.field(0, decode.string)
    decode.success(name)
  }
  let has_draft =
    sqlight.query(
      "SELECT name FROM pragma_table_info('settings') WHERE name = 'draft'",
      on: connection,
      with: [],
      expecting: decoder,
    )
  case has_draft {
    Ok([]) -> {
      // Fresh databases already have the column from CREATE TABLE; this only
      // runs for ones created before it existed.
      let assert Ok(_) =
        sqlight.exec(
          "ALTER TABLE settings ADD COLUMN draft TEXT NOT NULL DEFAULT ''",
          on: connection,
        )
      Nil
    }
    _ -> Nil
  }
}

/// Runs [do] with a fresh connection, as every store call should.
pub fn with_connection(path: String, do: fn(sqlight.Connection) -> a) -> a {
  sqlight.with_connection(path, do)
}

// --- Settings ---------------------------------------------------------------

/// Reads settings, falling back the same way the Android app's DataStore did:
/// a stored list needs at least two languages, and the stored source must be
/// one of them.
pub fn get_settings(
  connection: sqlight.Connection,
) -> Result(Settings, sqlight.Error) {
  let decoder = {
    use stored <- decode.field(0, decode.string)
    use source <- decode.field(1, decode.string)
    use draft <- decode.field(2, decode.string)
    decode.success(#(stored, source, draft))
  }
  use rows <- result.try(sqlight.query(
    "SELECT languages, source, draft FROM settings WHERE id = 1",
    on: connection,
    with: [],
    expecting: decoder,
  ))
  let #(stored, stored_source, draft) = case rows {
    [row, ..] -> row
    [] -> #("", "en", "")
  }
  let parsed =
    stored
    |> string.split(",")
    |> list.map(string.trim)
    |> list.filter(fn(code) { code != "" })
  let validated_languages = case list.length(parsed) >= 2 {
    True -> parsed
    False -> languages.default_codes
  }
  let source = case list.contains(validated_languages, stored_source) {
    True -> stored_source
    False ->
      case validated_languages {
        [first, ..] -> first
        [] -> "en"
      }
  }
  Ok(Settings(languages: validated_languages, source: source, draft: draft))
}

pub fn set_settings(
  connection: sqlight.Connection,
  settings: Settings,
) -> Result(Nil, sqlight.Error) {
  sqlight.query(
    "UPDATE settings SET languages = ?, source = ? WHERE id = 1",
    on: connection,
    with: [
      sqlight.text(string.join(settings.languages, ",")),
      sqlight.text(settings.source),
    ],
    expecting: decode.success(Nil),
  )
  |> result.replace(Nil)
}

/// Saves the composer's in-progress text. Called with the text from every
/// page submit (so button clicks never lose it) and with "" once a
/// translation has landed.
pub fn set_draft(
  connection: sqlight.Connection,
  draft: String,
) -> Result(Nil, sqlight.Error) {
  sqlight.query(
    "UPDATE settings SET draft = ? WHERE id = 1",
    on: connection,
    with: [sqlight.text(draft)],
    expecting: decode.success(Nil),
  )
  |> result.replace(Nil)
}

// --- Entries ----------------------------------------------------------------

pub fn insert_entry(
  connection: sqlight.Connection,
  source_language: String,
  source_text: String,
  translations_json: String,
) -> Result(Entry, sqlight.Error) {
  use _ <- result.try(sqlight.query(
    "INSERT INTO entries (created_at, source_language, source_text, translations)
     VALUES (?, ?, ?, ?)",
    on: connection,
    with: [
      sqlight.int(now_ms()),
      sqlight.text(source_language),
      sqlight.text(source_text),
      sqlight.text(translations_json),
    ],
    expecting: decode.success(Nil),
  ))
  case
    sqlight.query(
      "SELECT id, created_at, source_language, source_text, translations
       FROM entries ORDER BY id DESC LIMIT 1",
      on: connection,
      with: [],
      expecting: entry_decoder(),
    )
  {
    Ok([entry, ..]) -> Ok(entry)
    Ok([]) ->
      Error(sqlight.SqlightError(
        code: sqlight.GenericError,
        message: "inserted entry not found",
        offset: -1,
      ))
    Error(error) -> Error(error)
  }
}

/// The feed newest-first, the most recent [limit] entries.
pub fn list_entries(
  connection: sqlight.Connection,
  limit: Int,
) -> Result(List(Entry), sqlight.Error) {
  sqlight.query(
    "SELECT id, created_at, source_language, source_text, translations
     FROM entries ORDER BY id DESC LIMIT ?",
    on: connection,
    with: [sqlight.int(limit)],
    expecting: entry_decoder(),
  )
}

/// The one entry with [id], if it still exists.
pub fn get_entry(
  connection: sqlight.Connection,
  id: Int,
) -> Result(Option(Entry), sqlight.Error) {
  sqlight.query(
    "SELECT id, created_at, source_language, source_text, translations
     FROM entries WHERE id = ?",
    on: connection,
    with: [sqlight.int(id)],
    expecting: entry_decoder(),
  )
  |> result.map(fn(rows) {
    case rows {
      [entry, ..] -> Some(entry)
      [] -> None
    }
  })
}

pub fn delete_entry(
  connection: sqlight.Connection,
  id: Int,
) -> Result(Nil, sqlight.Error) {
  sqlight.query(
    "DELETE FROM entries WHERE id = ?",
    on: connection,
    with: [sqlight.int(id)],
    expecting: decode.success(Nil),
  )
  |> result.replace(Nil)
}

pub fn clear_entries(
  connection: sqlight.Connection,
) -> Result(Nil, sqlight.Error) {
  sqlight.exec("DELETE FROM entries", on: connection)
}

fn entry_decoder() -> decode.Decoder(Entry) {
  use id <- decode.field(0, decode.int)
  use created_at <- decode.field(1, decode.int)
  use source_language <- decode.field(2, decode.string)
  use source_text <- decode.field(3, decode.string)
  use translations <- decode.field(4, decode.string)
  decode.success(Entry(
    id: id,
    created_at: created_at,
    source_language: source_language,
    source_text: source_text,
    translations_json: translations,
  ))
}

/// Milliseconds since the Unix epoch. Exposed for tests via int parsing of
/// nothing — just the FFI call.
@external(erlang, "trilingual_web_ffi", "now_ms")
fn now_ms() -> Int

/// Formats an epoch-ms timestamp for display, e.g. `2026-12-28T20:15:04Z`.
pub fn format_time(created_at: Int) -> String {
  format_utc(created_at)
}

@external(erlang, "trilingual_web_ffi", "format_utc")
fn format_utc(ms: Int) -> String

/// Convenience for parsing ids out of URLs.
pub fn parse_id(raw: String) -> Result(Int, Nil) {
  int.parse(raw)
}
