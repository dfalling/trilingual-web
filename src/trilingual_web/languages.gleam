//// A language the app can translate between. Ported from the Android app's
//// `data/Language.kt`; `code` is a BCP 47 tag and the stable storage key.

import gleam/option.{type Option, None, Some}

pub type Language {
  Language(code: String, name: String, native_name: String)
}

/// Catalog in catalog order; the picker shows languages the user hasn't
/// activated yet in this order.
pub const all: List(Language) = [
  Language("en", "English", "English"),
  Language("es-419", "Spanish (Latin America)", "Español (Latinoamérica)"),
  Language("es-ES", "Spanish (Spain)", "Español (España)"),
  Language("pt-BR", "Portuguese (Brazil)", "Português (Brasil)"),
  Language("pt-PT", "Portuguese (Portugal)", "Português (Portugal)"),
  Language("fr", "French", "Français"),
  Language("de", "German", "Deutsch"),
  Language("it", "Italian", "Italiano"),
  Language("nl", "Dutch", "Nederlands"),
  Language("ca", "Catalan", "Català"),
  Language("sv", "Swedish", "Svenska"),
  Language("nb", "Norwegian", "Norsk bokmål"),
  Language("da", "Danish", "Dansk"),
  Language("fi", "Finnish", "Suomi"),
  Language("pl", "Polish", "Polski"),
  Language("cs", "Czech", "Čeština"),
  Language("hu", "Hungarian", "Magyar"),
  Language("ro", "Romanian", "Română"),
  Language("el", "Greek", "Ελληνικά"),
  Language("tr", "Turkish", "Türkçe"),
  Language("uk", "Ukrainian", "Українська"),
  Language("ru", "Russian", "Русский"),
  Language("ar", "Arabic", "العربية"),
  Language("he", "Hebrew", "עברית"),
  Language("hi", "Hindi", "हिन्दी"),
  Language("bn", "Bengali", "বাংলা"),
  Language("ja", "Japanese", "日本語"),
  Language("ko", "Korean", "한국어"),
  Language("zh-Hans", "Chinese (Simplified)", "简体中文"),
  Language("zh-Hant", "Chinese (Traditional)", "繁體中文"),
  Language("th", "Thai", "ไทย"),
  Language("vi", "Vietnamese", "Tiếng Việt"),
  Language("id", "Indonesian", "Bahasa Indonesia"),
  Language("ms", "Malay", "Bahasa Melayu"),
  Language("tl", "Filipino", "Filipino"),
  Language("sw", "Swahili", "Kiswahili"),
]

pub const default_codes: List(String) = ["en", "es-419"]

pub fn by_code(code: String) -> Option(Language) {
  case find(all, code) {
    Ok(language) -> Some(language)
    Error(_) -> None
  }
}

/// English name for a code (used in prompts and labels), falling back to the
/// raw code for languages no longer in the catalog.
pub fn name_of(code: String) -> String {
  case by_code(code) {
    Some(language) -> language.name
    None -> code
  }
}

fn find(codes: List(Language), code: String) -> Result(Language, Nil) {
  case codes {
    [] -> Error(Nil)
    [first, ..rest] ->
      case first.code == code {
        True -> Ok(first)
        False -> find(rest, code)
      }
  }
}
