//// Wisp router: maps routes onto the store, provider and pages.
////
//// Everything goes through Post/Redirect/Get: reads are GET, every mutation
//// is a POST that redirects back to `/` (anchored at the new entry when one
//// was created). Failures re-render the page directly with a banner, so the
//// user's text is never lost.

import gleam/http.{Get, Post}
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import gleam/uri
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
    Get, "" -> home(request, context, None, None)
    Get, "history/clear" -> confirm_clear()
    Post, "translate" -> translate(request, context)
    Post, "languages/source" -> set_source(request, context)
    Post, "languages/add" -> add_language(request, context)
    Post, "languages/remove" -> remove_language(request, context)
    Post, "entries/" <> _ -> delete_entry(context, path)
    Post, "history/clear" -> clear_history(context)
    _, _ -> wisp.not_found()
  }
}

// --- Routes -----------------------------------------------------------------

/// Query parameters of the request as key-value pairs.
fn request_query(request: Request) -> List(#(String, String)) {
  case request.query {
    None -> []
    Some(query) -> uri.parse_query(query) |> result.unwrap([])
  }
}

fn home(
  request: Request,
  context: Context,
  error: Option(String),
  draft: Option(String),
) -> Response {
  // `/?reuse=<id>` puts a past entry's source text back in the composer.
  let draft = case draft {
    Some(_) -> draft
    None -> reuse_draft(request, context)
  }
  page(context, error, draft)
}

/// The composer's prefill: a past entry's source text when `?reuse=` is given.
fn reuse_draft(request: Request, context: Context) -> Option(String) {
  case request_query(request) |> list.key_find("reuse") |> option.from_result {
    Some(raw) ->
      case int.parse(raw) {
        Ok(id) ->
          case
            store.with_connection(context.database, fn(connection) {
              store.get_entry(connection, id)
            })
          {
            Ok(Some(entry)) -> Some(entry.source_text)
            _ -> None
          }
        Error(_) -> None
      }
    None -> None
  }
}

fn translate(request: Request, context: Context) -> Response {
  use form <- wisp.require_form(request)
  let text = form_value(form, "text") |> string.trim
  case text {
    "" -> home(request, context, Some("Write something first."), None)
    _ ->
      store.with_connection(context.database, fn(connection) {
        let assert Ok(settings) = store.get_settings(connection)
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
            redirect_to("/#e" <> int.to_string(entry.id))
          }
          Error(error) ->
            // Re-render with the banner and the text back in the composer:
            // nothing the user typed is lost, as in the Android app.
            error_page(context, describe(error), Some(text))
        }
      })
  }
}

fn set_source(request: Request, context: Context) -> Response {
  use form <- wisp.require_form(request)
  let code = form_value(form, "code")
  update_settings(context, code, fn(settings) {
    case list.contains(settings.languages, code) {
      True -> Ok(store.Settings(languages: settings.languages, source: code))
      False -> Ok(settings)
    }
  })
}

fn add_language(request: Request, context: Context) -> Response {
  use form <- wisp.require_form(request)
  let code = form_value(form, "code")
  update_settings(context, code, fn(settings) {
    case list.contains(settings.languages, code) {
      True -> Ok(settings)
      False ->
        Ok(store.Settings(
          languages: list.append(settings.languages, [code]),
          source: settings.source,
        ))
    }
  })
}

fn remove_language(request: Request, context: Context) -> Response {
  use form <- wisp.require_form(request)
  let code = form_value(form, "code")
  update_settings(context, code, fn(settings) {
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
        Ok(store.Settings(languages: remaining, source: source))
      }
    }
  })
}

fn delete_entry(context: Context, path: String) -> Response {
  // path looks like "entries/<id>/delete"
  let id =
    path
    |> string.split("/")
    |> list.drop(1)
    |> list.first
    |> result.try(int.parse)
  case id {
    Error(_) -> redirect_to("/")
    Ok(id) -> {
      let assert Ok(_) =
        store.with_connection(context.database, fn(connection) {
          store.delete_entry(connection, id)
        })
      redirect_to("/")
    }
  }
}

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

// --- Settings mutation ------------------------------------------------------

/// Applies [update] to the stored settings and redirects home. A [code] that
/// isn't in the catalog (stale UI, hand-crafted POST) is ignored silently;
/// the catalog is also the guard against SQL/logic surprises, since codes
/// never reach SQL as anything but parameters anyway.
fn update_settings(
  context: Context,
  code: String,
  update: fn(store.Settings) -> Result(store.Settings, String),
) -> Response {
  case languages.by_code(code) {
    option.None -> redirect_to("/")
    option.Some(_) ->
      store.with_connection(context.database, fn(connection) {
        let assert Ok(settings) = store.get_settings(connection)
        case update(settings) {
          Ok(next) if next == settings -> redirect_to("/")
          Ok(next) -> {
            let assert Ok(_) = store.set_settings(connection, next)
            redirect_to("/")
          }
          Error(message) -> error_page(context, message, None)
        }
      })
  }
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
