//// How a person connects the Google Calendar (PRD-G, fase 1), answered by
//// the code and never by the model:
////
//// - `/conectar agenda` explains where the secret iCal address is;
//// - the address, pasted in the private chat (alone or after
////   `/conectar agenda`), is kept sealed;
//// - `/desconectar agenda` forgets it.
////
//// The address gives whoever has it the calendar: it is answered before
//// anything else reads the message, and never reaches the model.

import gleam/option.{type Option, None, Some}
import gleam/string
import supernova/self/agenda_google

pub type Comando {
  /// `/conectar agenda` without an address, or with one that is not it.
  Explicar(errado: Bool)
  Guardar(endereco: String)
  Desconectar
}

pub fn parse(content: String) -> Option(Comando) {
  let texto = string.trim(content)
  let palavras =
    string.lowercase(texto)
    |> string.split(" ")
    |> list_sem_vazias
  case palavras, agenda_google.reconhecer(texto) {
    ["/desconectar", "agenda", ..], _ -> Some(Desconectar)
    ["/conectar", "agenda"], _ -> Some(Explicar(errado: False))
    ["/conectar", "agenda", ..], Some(endereco) -> Some(Guardar(endereco))
    ["/conectar", "agenda", ..], None -> Some(Explicar(errado: True))
    ["/conectar"], _ | ["/desconectar"], _ -> Some(Explicar(errado: False))
    _, Some(endereco) -> Some(Guardar(endereco))
    // Something like the address, but not it: answered by the code, so a
    // secret in it does not reach the model.
    _, None ->
      case agenda_google.parece_endereco(texto) {
        True -> Some(Explicar(errado: True))
        False -> None
      }
  }
}

fn list_sem_vazias(palavras: List(String)) -> List(String) {
  case palavras {
    [] -> []
    ["", ..resto] -> list_sem_vazias(resto)
    [p, ..resto] -> [p, ..list_sem_vazias(resto)]
  }
}

pub const como_conectar =
  "Para eu ler a sua Agenda Google, só para ver os eventos:
1. No navegador, abra calendar.google.com e entre nas Configurações. No aplicativo do celular essa opção não aparece.
2. Em Configurações das minhas agendas, escolha a sua agenda.
3. Em Integrar agenda, copie o Endereço secreto no formato iCal.
4. Cole o endereço aqui, nesta conversa privada.
Eu não crio nem mudo eventos. Para desconectar: /desconectar agenda."

pub const endereco_errado =
  "Esse não é o endereço secreto da agenda. Ele começa com https://calendar.google.com/calendar/ical/ e termina com basic.ics."

pub const so_no_privado =
  "Esse endereço dá acesso à sua agenda: mande só na nossa conversa privada. Como ele apareceu aqui, redefina o endereço secreto nas configurações da agenda e mande o novo no privado."

pub const sem_cofre =
  "A Agenda Google precisa do cofre, que não está ligado nesta instalação. Nada foi guardado; apague a mensagem com o endereço."

pub fn guardada(apagou: Bool) -> String {
  "Agenda Google conectada, só para leitura. Pergunte, por exemplo: o que eu tenho amanhã?"
  <> case apagou {
    True -> " Apaguei a sua mensagem com o endereço."
    False -> " Apague agora a sua mensagem com o endereço deste chat."
  }
  <> " Para desconectar: /desconectar agenda."
}

pub fn desconectada(havia: Bool) -> String {
  case havia {
    True ->
      "Agenda Google desconectada: esqueci o endereço. Para que ele não valha mais para ninguém, redefina o endereço secreto nas configurações da agenda."
    False -> "A sua Agenda Google não estava conectada."
  }
}
