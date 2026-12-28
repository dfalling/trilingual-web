//// Calls DeepInfra's OpenAI-compatible chat completions API. No vendor SDK:
//// one HTTPS POST with JSON in and JSON out.
////
//// The base URL, API key and model come from configuration, so pointing the
//// app at any other OpenAI-compatible backend is a pure config change.

import gleam/dynamic/decode
import gleam/http.{Post}
import gleam/http/request
import gleam/httpc
import gleam/json.{type Json}
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import gleam/uri
import trilingual_web/prompt

/// Everything the provider needs. [fallbacks] are alternate model ids the
/// provider tries when the primary model is at capacity.
pub type Config {
  Config(
    api_key: String,
    base_url: String,
    model: String,
    fallbacks: List(String),
  )
}

pub type Error {
  /// The API key was rejected (HTTP 401).
  KeyRejected
  /// Rate limited or at capacity (HTTP 429).
  RateLimited
  /// Any other non-200 reply from the provider.
  ApiError(status: Int, detail: String)
  /// Could not reach the provider at all.
  NetworkError(String)
  /// The model declined the content.
  Refused
  /// The reply was cut off by the token limit.
  TooLong
  /// A 200 reply we couldn't read as a completion.
  Unreadable(String)
}

/// Builds the chat-completions request body. Pure so it can be tested without
/// network access.
pub fn chat_payload(
  system: String,
  user: String,
  model: String,
  fallbacks: List(String),
) -> String {
  [
    #("model", json.string(model)),
    #("messages", messages_json(system, user)),
    #("temperature", json.float(0.2)),
    #("max_tokens", json.int(8000)),
  ]
  |> list.append(fallback_field(fallbacks))
  |> json.object
  |> json.to_string
}

fn fallback_field(fallbacks: List(String)) -> List(#(String, Json)) {
  case fallbacks {
    [] -> []
    models -> [#("models", json.array(models, json.string))]
  }
}

fn messages_json(system: String, user: String) -> Json {
  json.array([#("system", system), #("user", user)], fn(pair) {
    json.object([
      #("role", json.string(pair.0)),
      #("content", json.string(pair.1)),
    ])
  })
}

pub type Completion {
  Completion(content: String, finish_reason: String)
}

/// Extracts `choices[0].message.content` and `choices[0].finish_reason`.
/// Pure so it can be tested without network access.
pub fn parse_completion(body: String) -> Result(Completion, Error) {
  let decoder = {
    use choices <- decode.subfield(["choices"], decode.list(choice()))
    case_ok(choices)
  }
  case json.parse(from: body, using: decoder) {
    Ok(completion) -> Ok(completion)
    Error(_) -> Error(Unreadable(string.slice(body, 0, 500)))
  }
}

fn choice() -> decode.Decoder(Completion) {
  use message <- decode.field("message", {
    use content <- decode.field("content", decode.string)
    decode.success(content)
  })
  use finish <- decode.optional_field("finish_reason", "stop", decode.string)
  decode.success(Completion(content: message, finish_reason: finish))
}

fn case_ok(choices: List(Completion)) -> decode.Decoder(Completion) {
  case list.first(choices) {
    Ok(first) -> decode.success(first)
    Error(_) -> decode.failure(Completion("", "stop"), "non-empty choices")
  }
}

/// Translates [text] from [source] into every language in [targets] in one
/// request. Returns translations keyed by code in [targets] order.
pub fn translate(
  config: Config,
  text: String,
  source: String,
  targets: List(String),
) -> Result(List(#(String, String)), Error) {
  let payload =
    chat_payload(
      prompt.system,
      prompt.user_message(text, source, targets),
      config.model,
      config.fallbacks,
    )
  use reply <- result.try(send(config, payload))
  use completion <- result.try(parse_completion(reply))
  case completion.finish_reason {
    "length" -> Error(TooLong)
    "content_filter" -> Error(Refused)
    _ ->
      prompt.parse(completion.content, targets)
      |> result.map_error(fn(error) {
        case error {
          prompt.InvalidJson(detail) ->
            Unreadable(
              "the model's reply was not the expected JSON: " <> detail,
            )
          prompt.MissingTranslations(missing) ->
            Unreadable(
              "the reply had no translation for: " <> string.join(missing, ", "),
            )
        }
      })
  }
}

fn send(config: Config, payload: String) -> Result(String, Error) {
  let request =
    request.new()
    |> request.set_method(Post)
    |> request.set_host(host_of(config.base_url))
    |> request.set_path(path_of(config.base_url) <> "/chat/completions")
    |> request.set_header("authorization", "Bearer " <> config.api_key)
    |> request.set_header("content-type", "application/json")
    |> request.set_body(payload)

  case
    httpc.configure()
    |> httpc.timeout(120_000)
    |> httpc.dispatch(request)
  {
    Ok(reply) ->
      case reply.status {
        200 -> Ok(reply.body)
        401 -> Error(KeyRejected)
        429 -> Error(RateLimited)
        status -> Error(ApiError(status, string.slice(reply.body, 0, 500)))
      }
    Error(error) -> Error(NetworkError(describe_network(error)))
  }
}

fn describe_network(error: httpc.HttpError) -> String {
  case error {
    httpc.InvalidUtf8Response -> "the reply was not valid UTF-8"
    httpc.ResponseTimeout -> "the request timed out"
    httpc.FailedToConnect(..) -> "could not connect to the provider"
  }
}

fn host_of(base_url: String) -> String {
  case uri.parse(base_url) {
    Ok(parsed) ->
      case parsed.host {
        Some(host) -> host
        None -> base_url
      }
    Error(_) -> base_url
  }
}

fn path_of(base_url: String) -> String {
  let path = case uri.parse(base_url) {
    Ok(parsed) -> parsed.path
    Error(_) -> ""
  }
  let path = case string.ends_with(path, "/") {
    True -> string.drop_end(path, 1)
    False -> path
  }
  case path {
    "" -> "/v1/openai"
    _ -> path
  }
}
