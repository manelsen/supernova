//// PRD-R, R-02: segura a rajada de cada chat e a solta como um turno só.
////
//// As regras (quais mensagens juntam, quanto esperar, como juntar) ficam em
//// `coalescer/pure`; aqui fica o processo, que vive em
//// `supernova_coalescer_ffi`, ao lado das filas por chat.

import gleam/option.{type Option, None, Some}
import supernova/channel/coalescer/pure
import supernova/channel/port

/// Solta uma rajada: a mensagem do turno e as partes, na ordem de chegada.
pub type Flush =
  fn(port.ChannelMessage, List(port.ChannelMessage)) -> Nil

@external(erlang, "supernova_coalescer_ffi", "add")
fn add_ffi(
  key: String,
  user: String,
  message: port.ChannelMessage,
  wait_ms: Int,
  max_ms: Int,
  flush: fn(List(port.ChannelMessage)) -> Nil,
) -> Nil

@external(erlang, "supernova_coalescer_ffi", "flush_now")
fn flush_now_ffi(key: String) -> Nil

/// Junta a mensagem à rajada da chave, ou abre uma. Uma parte de outra
/// pessoa solta a rajada anterior antes de abrir a sua. A rajada sai quando
/// passa a espera sem parte nova, ou o teto desde a primeira parte.
pub fn add(
  key: String,
  message: port.ChannelMessage,
  settings: pure.Settings,
  flush: Flush,
) -> Nil {
  add_ffi(
    key,
    message.user_id,
    message,
    pure.wait_ms(settings, message),
    settings.max_ms,
    fn(parts) {
      case parts {
        [first, ..rest] -> flush(pure.merge(first, rest), parts)
        [] -> Nil
      }
    },
  )
}

/// Solta já a rajada da chave, se houver; volta depois de soltá-la.
pub fn flush_now(key: String) -> Nil {
  flush_now_ffi(key)
}

const settings_key = "supernova_coalescer_settings"

@external(erlang, "supernova_global_ffi", "global_put")
fn put(key: String, settings: Option(pure.Settings)) -> Nil

@external(erlang, "supernova_tool_limits_ffi", "get")
fn get(key: String) -> Result(Option(pure.Settings), Nil)

/// As esperas que os canais usam (testes).
pub fn configure(settings: pure.Settings) -> Nil {
  put(settings_key, Some(settings))
}

/// Volta às esperas padrão.
pub fn reset() -> Nil {
  put(settings_key, None)
}

pub fn settings() -> pure.Settings {
  case get(settings_key) {
    Ok(Some(settings)) -> settings
    _ -> pure.default_settings()
  }
}
