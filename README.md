# Trilingual (web)

Write in one language and read it back in several others at once — type in
English, see Spanish and Portuguese together. The web version of
[Trilingual](https://github.com/dfalling/trilingual): one server-rendered
page, no JavaScript, no accounts. Translations come from [DeepInfra](https://deepinfra.com)
using your own API token.

Built for a homelab: `docker compose up`, give it an API key, done.

```
┌──────────────────────────────────────────────┐
│  Trilingual                                  │
│  Write in one language, read it back in all  │
│  the others.                                 │
│                                              │
│  ┌────────────────────────────────────────┐  │
│  │ Good morning! Are we still on for      │  │
│  │ lunch tomorrow?                        │  │
│  └────────────────────────────────────────┘  │
│  [ Translate ]                               │
│                                              │
│  Languages: (English) (Español) [+]          │
│                                              │
│  History                                     │
│  ┌────────────────────────────────────────┐  │
│  │ 10:42 from English            reuse ✕  │  │
│  │ See you at eight!                      │  │
│  │ SPANISH (LATIN AMERICA)                │  │
│  │ ¡Nos vemos a las ocho!                 │  │
│  └────────────────────────────────────────┘  │
└──────────────────────────────────────────────┘
```

## Deploying (Docker)

1. Get a DeepInfra API token from the [API keys page](https://deepinfra.com/dash/api_keys).
2. Run it:

```sh
DEEPINFRA_API_KEY=your-token docker compose up -d
# or, without compose:
docker run -d --name trilingual \
  -e DEEPINFRA_API_KEY=your-token \
  -v ./data:/data \
  -p 127.0.0.1:8080:8080 \
  ghcr.io/dfalling/trilingual-web:latest
```

3. Open http://127.0.0.1:8080. History persists in `./data/trilingual.db`.

Prebuilt images are published to `ghcr.io/dfalling/trilingual-web` on every
push to `main` (tagged `latest`) and on `v*` tags.

### Configuration

| Variable | Default | Meaning |
| --- | --- | --- |
| `DEEPINFRA_API_KEY` | — | **Required.** DeepInfra token. |
| `MODEL` | `deepseek-ai/DeepSeek-V4-Flash` | Any model id on DeepInfra. |
| `DEEPINFRA_FALLBACK_MODELS` | *(none)* | Comma-separated fallback model ids tried when the primary is at capacity. |
| `DEEPINFRA_BASE_URL` | `https://api.deepinfra.com/v1/openai` | Any OpenAI-compatible chat-completions backend works. |
| `PORT` | `8080` | HTTP port. |
| `HOST` | `0.0.0.0` | Interface to bind. Inside a container keep the default — what stays reachable is the publish address's job (`127.0.0.1:8080:8080` in the compose file). |
| `DATABASE` | `/data/trilingual.db` | SQLite file; mount a volume for it. |

### Exposure and trust

There is **no authentication** — the app is meant to sit behind a network you
control. The compose file publishes on `127.0.0.1` only; put it on your LAN,
your tailnet (`tailscale serve 8080`), or an SSH tunnel. Don't point it at the
public internet.

## Using it

- **Languages:** the chips are your active languages (English and Latin
  American Spanish by default). Tap one to write in it; your text is
  translated into all the others. **+ Language** adds one; the × removes it
  (minimum two). Choices are remembered server-side, so they survive reloads.
- **History:** every translation is saved in SQLite. Newest at the top.
  *reuse* puts the original text back in the composer to edit and resend;
  ✕ deletes one entry; *Clear history* (with a confirmation page) empties it.
- **Your text follows you:** the whole page is one form, so switching
  languages, adding one, reusing or deleting an entry all submit whatever is
  in the composer; the server keeps it as a draft and renders it back. Close
  the tab mid-thought and it's still there when you come back.
- **Errors:** if a translation fails — rejected key, rate limit, refusal,
  overly long text — the page says so and puts your text back in the composer,
  so nothing you typed is lost.

## How translation works

One request covers every target language. The provider call is a plain
POST to DeepInfra's OpenAI-compatible `chat/completions` endpoint (no SDK):
system prompt + one user message, low temperature, and a strict instruction to
reply as JSON of the shape `{"translations": [{"language": code, "text": …}]}`.
The reply is parsed tolerantly (markdown fences are unwrapped), every target
language is verified present, and duplicates keep the first occurrence. The
prompt, schema handling and parser are ports of the Android app's
`TranslationPrompt.kt`, and the unit tests mirror its `TranslationPromptTest`.

## Developing

```sh
mise install        # gleam + erlang, pinned in mise.toml
gleam test          # unit tests (prompt, parser, provider payload)
gleam run           # serve on :8080 (needs DEEPINFRA_API_KEY set)
```

```
src/trilingual_web.gleam            config from env, server startup
src/trilingual_web/
  languages.gleam                   the 36-language catalog
  prompt.gleam                      prompt building, reply parsing, storage format
  provider.gleam                    DeepInfra (OpenAI-compatible) HTTP call
  store.gleam                       SQLite settings + history
  html.gleam                        server-rendered page (all input escaped)
  router.gleam                      routes: translate, languages, entries
src/trilingual_web_ffi.erl          timestamps (epoch ms, RFC 3339)
```

## License

MIT — see [LICENSE](LICENSE).
