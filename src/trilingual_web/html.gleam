//// Server-rendered HTML for the single page. No templating library and no
//// JavaScript: every dynamic string goes through `esc` (wisp.escape_html)
//// before being concatenated, so user text can never become markup.

import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/string
import trilingual_web/languages.{type Language}
import trilingual_web/prompt
import trilingual_web/store.{type Entry, type Settings}
import wisp

pub fn page(
  settings: Settings,
  entries: List(Entry),
  error: Option(String),
  draft: Option(String),
) -> String {
  "<!DOCTYPE html>
<html lang=\"en\">
<head>
<meta charset=\"utf-8\">
<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">
<title>Trilingual</title>
<style>" <> style <> "</style>
</head>
<body>
<main>
<h1>Trilingual</h1>
<p class=\"hint\">Write in one language, read it back in all the others.</p>" <> error_banner(
    error,
  ) <> composer(settings, draft) <> language_picker(settings) <> feed(
    settings,
    entries,
  ) <> "</main>
<footer><form class=\"danger-zone\" action=\"/history/clear\" method=\"post\"><button type=\"submit\">Clear history</button></form></footer>
</body>
</html>"
}

pub fn confirm_clear() -> String {
  layout(
    "Clear history?",
    "
<h1>Clear history?</h1>
<p>This deletes every saved translation. There is no undo.</p>
<form action=\"/history/clear\" method=\"post\" class=\"inline\">
  <button type=\"submit\" class=\"danger\">Delete everything</button>
</form>
<form action=\"/\" method=\"get\" class=\"inline\">
  <button type=\"submit\">Cancel</button>
</form>",
  )
}

fn error_banner(error: Option(String)) -> String {
  case error {
    None -> ""
    Some(message) ->
      "<p class=\"error\" role=\"alert\">" <> esc(message) <> "</p>"
  }
}

fn composer(settings: Settings, draft: Option(String)) -> String {
  let text = case draft {
    Some(content) -> content
    None -> ""
  }
  "<section class=\"composer\">
<form action=\"/translate\" method=\"post\">
<textarea name=\"text\" rows=\"5\" required placeholder=\"Write something in " <> esc(
    languages.name_of(settings.source),
  ) <> "…\">" <> esc(text) <> "</textarea>
<button type=\"submit\">Translate</button>
</form>
</section>"
}

/// Active language chips: tapping the name switches the writing language, the
/// ✕ removes it. Two sibling forms per chip (HTML forbids nesting forms).
fn chips(settings: Settings) -> String {
  settings.languages
  |> list.map(fn(code) {
    let name = esc(languages.name_of(code))
    let active = code == settings.source
    let class = case active {
      True -> "chip active"
      False -> "chip"
    }
    "<span class=\""
    <> class
    <> "\"><form action=\"/languages/source\" method=\"post\">"
    <> hidden("code", code)
    <> "<button type=\"submit\" title=\"Write in "
    <> name
    <> "\">"
    <> name
    <> "</button></form>"
    <> "<form action=\"/languages/remove\" method=\"post\">"
    <> hidden("code", code)
    <> "<button type=\"submit\" class=\"remove\" title=\"Remove "
    <> name
    <> "\" aria-label=\"Remove "
    <> name
    <> "\">×</button></form></span>"
  })
  |> string.join("")
}

fn language_picker(settings: Settings) -> String {
  let available =
    languages.all
    |> list.filter(fn(language: Language) {
      !list.contains(settings.languages, language.code)
    })
  let options =
    available
    |> list.map(fn(language: Language) {
      "<option value=\""
      <> esc(language.code)
      <> "\">"
      <> esc(language.native_name)
      <> " · "
      <> esc(language.name)
      <> "</option>"
    })
    |> string.join("")
  "<section class=\"languages\">
<h2>Languages</h2>
<div class=\"chips\">" <> chips(settings) <> "</div>
<details><summary>+ Language</summary>
<form action=\"/languages/add\" method=\"post\" class=\"add-language\">
<label for=\"add-code\">Add a language</label>
<select name=\"code\" id=\"add-code\" required>" <> options <> "</select>
<button type=\"submit\">Add</button>
</form>
</details>
<p class=\"hint\">The language you tap is the one you write in; everything is
translated into the rest. At least two stay active.</p>
</section>"
}

fn feed(settings: Settings, entries: List(Entry)) -> String {
  let rendered =
    entries
    |> list.map(fn(entry) { article(settings, entry) })
    |> string.join("\n")
  "<section class=\"feed\">
<h2>History</h2>" <> case rendered {
    "" -> "<p class=\"hint empty\">Nothing yet. Translations land here.</p>"
    _ -> rendered
  } <> "</section>"
}

fn article(settings: Settings, entry: Entry) -> String {
  let translations =
    prompt.decode_stored(entry.translations_json, settings.languages)
  let source_name = esc(languages.name_of(entry.source_language))
  let translations_html =
    translations
    |> list.map(fn(pair) {
      "<div class=\"translation\"><h3>"
      <> esc(languages.name_of(pair.0))
      <> "</h3><p class=\"t-text\">"
      <> esc(pair.1)
      <> "</p></div>"
    })
    |> string.join("")
  "<article id=\"e" <> int.to_string(entry.id) <> "\">
<header>
<time datetime=\"" <> esc(store.format_time(entry.created_at)) <> "\">" <> esc(
    store.format_time(entry.created_at),
  ) <> "</time>
<span class=\"from\">from " <> source_name <> "</span>
<span class=\"actions\">
<a href=\"/?reuse=" <> int.to_string(entry.id) <> "\" title=\"Put this text back in the composer\">reuse</a>
<form action=\"/entries/" <> int.to_string(entry.id) <> "/delete\" method=\"post\" class=\"inline\"><button type=\"submit\" class=\"link danger-text\">delete</button></form>
</span>
</header>
<p class=\"source-text\">" <> esc(entry.source_text) <> "</p>" <> translations_html <> "</article>"
}

fn hidden(name: String, value: String) -> String {
  "<input type=\"hidden\" name=\""
  <> esc(name)
  <> "\" value=\""
  <> esc(value)
  <> "\">"
}

fn layout(title: String, body: String) -> String {
  "<!DOCTYPE html>
<html lang=\"en\">
<head>
<meta charset=\"utf-8\">
<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">
<title>" <> esc(title) <> "</title>
<style>" <> style <> "</style>
</head>
<body><main>" <> body <> "</main></body>
</html>"
}

/// HTML-escapes text destined for markup. Everything user-shaped goes through
/// this; there is no other way to put a string into a page.
fn esc(text: String) -> String {
  wisp.escape_html(text)
}

const style =
  "
:root { color-scheme: light dark; --line: #d8d4cc; --accent: #b45309; }
* { box-sizing: border-box; }
body { font: 16px/1.5 system-ui, sans-serif; margin: 0; background: #faf9f7; color: #1c1917; }
main { max-width: 46rem; margin: 0 auto; padding: 1.5rem 1rem 4rem; }
h1 { font-size: 1.4rem; margin: 0; }
h2 { font-size: 1.05rem; margin: 2rem 0 .5rem; }
h3 { font-size: .8rem; margin: 0 0 .15rem; text-transform: uppercase; letter-spacing: .05em; color: #78716c; }
.hint { color: #78716c; font-size: .85rem; }
.error { background: #fee2e2; color: #7f1d1d; border: 1px solid #fca5a5; border-radius: .5rem; padding: .6rem .8rem; }
textarea, select { width: 100%; font: inherit; padding: .6rem; border: 1px solid var(--line); border-radius: .5rem; background: #fff; color: inherit; }
button { font: inherit; padding: .45rem .9rem; border: 1px solid var(--line); border-radius: .5rem; background: #fff; cursor: pointer; }
button[type=submit].danger { background: #7f1d1d; border-color: #7f1d1d; color: #fff; }
form.inline, .inline { display: inline; }
.chips { display: flex; flex-wrap: wrap; gap: .4rem; }
.chip { display: inline-flex; border: 1px solid var(--line); border-radius: 999px; overflow: hidden; background: #fff; }
.chip form { display: inline-flex; margin: 0; }
.chip button { border: 0; border-radius: 0; background: none; padding: .3rem .7rem; }
.chip.active button { background: var(--accent); color: #fff; font-weight: 600; }
.chip .remove { padding: .3rem .5rem; color: #78716c; border-left: 1px solid var(--line); }
.chip .remove:hover { color: #7f1d1d; }
details { margin: .6rem 0; }
summary { cursor: pointer; color: var(--accent); }
.add-language { display: flex; gap: .5rem; margin-top: .5rem; }
.add-language select { flex: 1; }
article { border: 1px solid var(--line); border-radius: .6rem; background: #fff; padding: .8rem 1rem; margin: .7rem 0; }
article header { display: flex; gap: .6rem; align-items: baseline; font-size: .8rem; color: #78716c; margin-bottom: .3rem; }
article time { font-family: ui-monospace, monospace; }
article .actions { margin-left: auto; display: inline-flex; gap: .6rem; align-items: baseline; }
article .actions a, article .actions button { font-size: .8rem; color: var(--accent); text-decoration: none; }
article .actions button { border: 0; background: none; padding: 0; cursor: pointer; }
article .source-text { margin: .4rem 0; color: #57534e; }
.translation { border-top: 1px solid var(--line); margin-top: .5rem; padding-top: .5rem; }
.translation .t-text { margin: 0; white-space: pre-wrap; }
.source-text { white-space: pre-wrap; }
.danger-zone { margin-top: 2rem; }
footer button { color: #7f1d1d; }
@media (prefers-color-scheme: dark) {
  :root { --line: #44403c; --accent: #f59e0b; }
  body { background: #1c1917; color: #e7e5e4; }
  textarea, select, button, article, .chip { background: #292524; border-color: var(--line); }
  .hint, h3, article header, article .source-text { color: #a8a29e; }
  .error { background: #450a0a; color: #fecaca; border-color: #7f1d1d; }
}
"
