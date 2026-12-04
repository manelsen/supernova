//// PRD-R, R-01: as regras da rajada, sem efeitos.
////
//// Um texto longo colado num canal chega como várias mensagens (o Telegram
//// corta em 4096 caracteres), e quem escreve rápido manda várias seguidas.
//// As mensagens de texto da mesma pessoa que chegam em rajada viram um turno
//// só; aqui ficam quais juntam, quanto esperar depois de cada parte e como as
//// partes viram a mensagem do turno.

import gleam/list
import gleam/string
import supernova/channel/inbound_media
import supernova/channel/port

/// Esperas de uma rajada, em milissegundos.
pub type Settings {
  Settings(
    /// Depois de uma parte comum.
    idle_ms: Int,
    /// Depois de uma parte com tamanho de corte do canal: quase certamente
    /// há continuação a caminho.
    split_ms: Int,
    /// Teto desde a primeira parte: passado ele, o turno roda com o que
    /// chegou.
    max_ms: Int,
  )
}

pub fn default_settings() -> Settings {
  Settings(idle_ms: 2000, split_ms: 5000, max_ms: 30_000)
}

/// Junta numa rajada: texto de pessoa, que não é comando nem traz mídia.
pub fn joins(message: port.ChannelMessage) -> Bool {
  let text = string.trim(message.content)
  !message.is_bot
  && text != ""
  && !string.starts_with(text, "/")
  && inbound_media.refs(message.content) == []
}

/// Quanto esperar por mais partes depois desta.
pub fn wait_ms(settings: Settings, message: port.ChannelMessage) -> Int {
  case split_threshold(message.channel) {
    Ok(threshold) ->
      case string.length(message.content) >= threshold {
        True -> settings.split_ms
        False -> settings.idle_ms
      }
    Error(Nil) -> settings.idle_ms
  }
}

/// A partir de quantos caracteres uma parte parece um pedaço cortado pelo
/// cliente. O Telegram corta em 4096 e o Discord em 2000, quase sempre num
/// espaço antes do limite; a margem cobre isso.
fn split_threshold(channel: String) -> Result(Int, Nil) {
  case channel {
    "telegram" -> Ok(3500)
    "discord" -> Ok(1800)
    _ -> Error(Nil)
  }
}

/// A mensagem do turno: a última parte, com os textos de todas na ordem de
/// chegada e a resposta citada da primeira.
pub fn merge(
  first: port.ChannelMessage,
  rest: List(port.ChannelMessage),
) -> port.ChannelMessage {
  case list.last(rest) {
    Error(Nil) -> first
    Ok(last) ->
      port.ChannelMessage(
        ..last,
        content: [first, ..rest]
          |> list.map(fn(part) { part.content })
          |> string.join("\n"),
        reply_to_id: first.reply_to_id,
      )
  }
}
