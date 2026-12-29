//// Wisp router: maps routes onto the store, provider and pages.
////
//// The whole main page is one form; every submit button carries an `intent`
//// value (see [parse_intent]) and the composer text is a form field, so any
//// click — language chip, reuse, delete — submits the typed text along with
//// the action. The dispatcher saves that text as the composer draft before
//// doing anything else, then redirects home (Post/Redirect/Get), where the
//// draft is rendered back into the textarea. Nothing typed is ever lost,
//// matching the Android app's guarantee.

import gleam/http.{Get, Post}
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import trilingual_web/html
import trilingual_web/languages
import trilingual_web/prompt
import trilingual_web/provider
import trilingual_web/store
import wisp.{type Request, type Response}

pub type Context {
  Context(
    /// Path to the SQLite file.
    database: String,
    provider: provider.Config,
  )
}

pub fn handle_request(request: Request, context: Context) -> Response {
  use <- wisp.log_request(request)
  use <- wisp.rescue_crashes
  // POST bodies are just textarea content; generous but bounded.
  let request = wisp.set_max_body_size(request, 100_000)
  let path = string.drop_start(request.path, 1)
  case request.method, path {
    Get, "" -> home(context, None)
    Get, "history/clear" -> confirm_clear()
    Post, "translate" -> handle_form(request, context)
    Post, "history/clear" -> clear_history(context)
    _, _ -> wisp.not_found()
  }
}

// --- Intents ----------------------------------------------------------------

/// What the clicked submit button asked for. The composer textarea is always
/// submitted too, as field `text`.
pub type Intent {
  /// Default: translate the composer text into every target language.
  Translate
  /// Make this active language the one being written in.
  Source(String)
  /// Add the language named in the `add-code` select.
  Add
  /// Remove this language from the active set.
  Remove(String)
  /// Delete one history entry.
  DeleteEntry(Int)
  /// Put a past entry's source text back in the composer.
  Reuse(Int)
  /// Go to the clear-history confirmation page.
  ClearHistory
}

/// Reads the `intent` field of the clicked submit button. Unrecognised values
/// (stale pages, hand-crafted POSTs) fall back to the default action.
pub fn parse_intent(raw: String) -> Intent {
  case string.split(raw, ":") {
    ["translate"] | [""] -> Translate
    ["source", ""] | ["remove", ""] -> Translate
    ["source", code] -> Source(code)
    ["add"] -> Add
    ["remove", code] -> Remove(code)
    ["clear-history"] -> ClearHistory
    ["delete", id] -> id_intent(id, DeleteEntry)
    ["reuse", id] -> id_intent(id, Reuse)
    _ -> Translate
  }
}

fn id_intent(raw: String, wrap: fn(Int) -> Intent) -> Intent {
  case int.parse(raw) {
    Ok(id) -> wrap(id)
    Error(_) -> Translate
  }
}

// --- Main page --------------------------------------------------------------

fn home(context: Context, error: Option(String)) -> Response {
  page(context, error, None)
}

/// The one endpoint every main-page button submits to.
fn handle_form(request: Request, context: Context) -> Response {
  use form <- wisp.require_form(request)
  let text = form_value(form, "text") |> string.trim
  let intent = parse_intent(form_value(form, "intent"))
  store.with_connection(context.database, fn(connection) {
    let assert Ok(settings) = store.get_settings(connection)
    // First thing, always: the composer text becomes the draft, so no click
    // path can drop it. A successful translation clears it afterwards.
    let assert Ok(_) = store.set_draft(connection, text)
    case intent {
      Translate -> translate(context, connection, settings, text)
      Source(code) ->
        mutate_settings(
          context,
          connection,
          settings,
          code,
          source_change(settings, code),
        )
      Add -> {
        let code = added_code(form)
        mutate_settings(
          context,
          connection,
          settings,
          code,
          add_change(settings, code),
        )
      }
      Remove(code) ->
        mutate_settings(
          context,
          connection,
          settings,
          code,
          remove_change(settings, code),
        )
      DeleteEntry(id) -> {
        let assert Ok(_) = store.delete_entry(connection, id)
        redirect_to("/")
      }
      Reuse(id) -> {
        // Replacement, as on Android: the entry's source text becomes the
        // composer contents.
        let _ = store.set_draft(connection, reused_text(connection, id))
        redirect_to("/")
      }
      ClearHistory -> redirect_to("/history/clear")
    }
  })
}

/// The code selected in the add-language dropdown.
fn added_code(form: wisp.FormData) -> String {
  form_value(form, "add-code")
}

fn translate(
  context: Context,
  connection,
  settings: store.Settings,
  text: String,
) -> Response {
  case text {
    "" -> error_page(context, "Write something first.", None)
    _ ->
      case
        provider.translate(
          context.provider,
          text,
          settings.source,
          store.targets(settings),
        )
      {
        Ok(translations) -> {
          let assert Ok(entry) =
            store.insert_entry(
              connection,
              settings.source,
              text,
              prompt.encode_stored(translations),
            )
          let assert Ok(_) = store.set_draft(connection, "")
          redirect_to("/#e" <> int.to_string(entry.id))
        }
        Error(error) ->
          // Re-render with the banner; the draft (just saved) puts the text
          // back in the composer.
          error_page(context, describe(error), None)
      }
  }
}

/// The composer text a "reuse" click should leave behind: the entry's source
/// text, or nothing if the entry is gone.
fn reused_text(connection, id: Int) -> String {
  case store.get_entry(connection, id) {
    Ok(Some(entry)) -> entry.source_text
    _ -> ""
  }
}

// --- Language mutations -----------------------------------------------------

/// Applies [change] to the settings and redirects home. A [code] that isn't
/// in the catalog (stale UI, hand-crafted POST) is ignored silently; codes
/// never reach SQL as anything but parameters anyway.
fn mutate_settings(
  context: Context,
  connection,
  settings: store.Settings,
  code: String,
  change: Result(store.Settings, String),
) -> Response {
  case languages.by_code(code) {
    option.None -> redirect_to("/")
    option.Some(_) ->
      case change {
        Ok(next) if next == settings -> redirect_to("/")
        Ok(next) -> {
          let assert Ok(_) = store.set_settings(connection, next)
          redirect_to("/")
        }
        Error(message) -> error_page(context, message, None)
      }
  }
}

/// Keeps the language set, makes [code] the writing language when it's active.
fn source_change(
  settings: store.Settings,
  code: String,
) -> Result(store.Settings, String) {
  case list.contains(settings.languages, code) {
    True ->
      Ok(store.Settings(
        languages: settings.languages,
        source: code,
        draft: settings.draft,
      ))
    False -> Ok(settings)
  }
}

fn add_change(
  settings: store.Settings,
  code: String,
) -> Result(store.Settings, String) {
  case list.contains(settings.languages, code) || code == "" {
    True -> Ok(settings)
    False ->
      Ok(store.Settings(
        languages: list.append(settings.languages, [code]),
        source: settings.source,
        draft: settings.draft,
      ))
  }
}

/// Removal keeps at least two languages, promoting the first remaining one to
/// the writing language if the removed one was active.
fn remove_change(
  settings: store.Settings,
  code: String,
) -> Result(store.Settings, String) {
  let remaining =
    settings.languages
    |> list.filter(fn(other) { other != code })
  case list.length(remaining) >= 2 {
    False -> Error("At least two languages stay active.")
    True -> {
      let source = case settings.source == code {
        True ->
          case remaining {
            [first, ..] -> first
            [] -> settings.source
          }
        False -> settings.source
      }
      Ok(store.Settings(
        languages: remaining,
        source: source,
        draft: settings.draft,
      ))
    }
  }
}

// --- History ----------------------------------------------------------------

fn clear_history(context: Context) -> Response {
  let assert Ok(_) =
    store.with_connection(context.database, fn(connection) {
      store.clear_entries(connection)
    })
  redirect_to("/")
}

fn confirm_clear() -> Response {
  wisp.response(200) |> wisp.string_body(html.confirm_clear())
}

// --- Shared plumbing --------------------------------------------------------

fn page(
  context: Context,
  error: Option(String),
  draft: Option(String),
) -> Response {
  store.with_connection(context.database, fn(connection) {
    let assert Ok(settings) = store.get_settings(connection)
    let assert Ok(entries) = store.list_entries(connection, 200)
    wisp.response(200)
    |> wisp.string_body(html.page(settings, entries, error, draft))
  })
}

/// Renders the page with a banner. The composer shows the saved draft, which
/// every submit keeps up to date.
fn error_page(
  context: Context,
  message: String,
  draft: Option(String),
) -> Response {
  wisp.response(200) |> wisp.string_body(page_body(context, message, draft))
}

fn page_body(
  context: Context,
  message: String,
  draft: Option(String),
) -> String {
  store.with_connection(context.database, fn(connection) {
    let assert Ok(settings) = store.get_settings(connection)
    let assert Ok(entries) = store.list_entries(connection, 200)
    html.page(settings, entries, Some(message), draft)
  })
}

fn form_value(form: wisp.FormData, name: String) -> String {
  case list.key_find(form.values, name) {
    Ok(value) -> value
    Error(_) -> ""
  }
}

fn redirect_to(path: String) -> Response {
  wisp.redirect(path)
}

/// User-facing text for a provider failure, in the spirit of the Android
/// app's error strings: say what happened, keep it short.
fn describe(error: provider.Error) -> String {
  case error {
    provider.KeyRejected ->
      "The API key was rejected. Check DEEPINFRA_API_KEY on the server."
    provider.RateLimited ->
      "Rate limited or at capacity. Wait a moment and try again."
    provider.ApiError(status, detail) ->
      "The translation service returned an error ("
      <> int.to_string(status)
      <> ")."
      <> detail_suffix(detail)
    provider.NetworkError(reason) ->
      "Could not reach the translation service: " <> reason <> "."
    provider.Refused -> "The model refused to translate this text."
    provider.TooLong -> "The text is too long to translate in one go."
    provider.Unreadable(detail) ->
      "The model's reply couldn't be read." <> detail_suffix(detail)
  }
}

fn detail_suffix(detail: String) -> String {
  case string.trim(detail) {
    "" -> ""
    trimmed -> " (" <> trimmed <> ")"
  }
}
