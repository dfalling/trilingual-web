//// Entry point: reads configuration from the environment, prepares the
//// database and starts the HTTP server. Refuses to start without an API key.

import envoy
import gleam/int
import gleam/io
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import mist
import trilingual_web/provider.{type Config, Config}
import trilingual_web/router.{Context}
import trilingual_web/store
import wisp
import wisp/wisp_mist

/// DeepInfra's OpenAI-compatible base URL. DEEPINFRA_BASE_URL swaps it out,
/// so the same code runs against any OpenAI-compatible backend.
pub const default_base_url = "https://api.deepinfra.com/v1/openai"

/// A solid default on DeepInfra today; MODEL overrides it.
pub const default_model = "deepseek-ai/DeepSeek-V4-Flash"

pub fn main() {
  wisp.configure_logger()

  let context = case read_config() {
    Ok(config) -> Context(database: database_path(), provider: config)
    Error(missing) -> {
      io.println(
        "trilingual-web: refusing to start, missing environment variable: "
        <> missing
        <> "\nSet DEEPINFRA_API_KEY to your DeepInfra API token.",
      )
      halt(1)
    }
  }

  let assert Ok(_) = store.with_connection(context.database, store.init)

  let secret_key_base = wisp.random_string(64)
  let assert Ok(_) =
    fn(request: wisp.Request) { router.handle_request(request, context) }
    |> wisp_mist.handler(secret_key_base)
    |> mist.new
    |> mist.bind(bind_address())
    |> mist.port(port())
    |> mist.start

  io.println(
    "trilingual-web listening on http://"
    <> bind_address()
    <> ":"
    <> int.to_string(port())
    <> " (model: "
    <> context.provider.model
    <> ")",
  )
  process_sleep_forever()
}

// --- Configuration ----------------------------------------------------------

fn read_config() -> Result(Config, String) {
  case env("DEEPINFRA_API_KEY") {
    Some(api_key) if api_key != "" ->
      Ok(Config(
        api_key: api_key,
        base_url: option.unwrap(env("DEEPINFRA_BASE_URL"), default_base_url),
        model: option.unwrap(env("MODEL"), default_model),
        fallbacks: fallbacks(),
      ))
    _ -> Error("DEEPINFRA_API_KEY")
  }
}

/// Optional comma-separated fallback models the provider tries when the
/// primary is at capacity, mirroring the Android app's server-side fallback.
fn fallbacks() -> List(String) {
  case env("DEEPINFRA_FALLBACK_MODELS") {
    Some(raw) ->
      raw
      |> string.split(",")
      |> list.map(string.trim)
      |> list.filter(fn(model) { model != "" })
    None -> []
  }
}

/// Interface the server binds. 0.0.0.0 inside a container — what stays
/// reachable is the publish address's job (the compose file publishes on
/// loopback only). Override with HOST.
fn bind_address() -> String {
  option.unwrap(env("HOST"), "0.0.0.0")
}

fn database_path() -> String {
  option.unwrap(env("DATABASE"), "trilingual.db")
}

fn port() -> Int {
  case env("PORT") {
    Some(raw) ->
      case int.parse(string.trim(raw)) {
        Ok(port) if port > 0 -> port
        _ -> 8080
      }
    None -> 8080
  }
}

fn env(name: String) -> Option(String) {
  case envoy.get(name) {
    Ok(value) -> Some(value)
    Error(_) -> None
  }
}

@external(erlang, "gleam_erlang_ffi", "sleep_forever")
fn process_sleep_forever() -> Nil

/// Never returns; typed loosely so it fits any branch.
@external(erlang, "erlang", "halt")
fn halt(code: Int) -> a
