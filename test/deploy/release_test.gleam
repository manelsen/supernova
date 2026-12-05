//// PRD-W, W-01: every service docker-compose.yml builds is published by
//// the release workflow and pinned by scripts/release/montar.sh, so an
//// installation never builds anything on the host (W4).

import gleam/list
import gleam/string
import gleeunit/should
import yay

@external(erlang, "isolation_test_ffi", "read_file")
fn read_file(path: String) -> String

fn built_services() -> List(String) {
  let assert Ok([yay.Document(root)]) = yay.parse_file("docker-compose.yml")
  let assert Ok(yay.NodeMap(pairs)) = yay.select_sugar(root, "services")
  list.filter_map(pairs, fn(pair) {
    case pair {
      #(yay.NodeStr(name), node) ->
        case yay.select_sugar(node, "build") {
          Ok(_) -> Ok(name)
          Error(_) -> Error(Nil)
        }
      _ -> Error(Nil)
    }
  })
  |> list.sort(string.compare)
}

fn image(service: String) -> String {
  case service {
    "supernova" -> "supernova"
    other -> "supernova-" <> other
  }
}

fn published_images() -> List(String) {
  let assert Ok([yay.Document(root)]) =
    yay.parse_file(".github/workflows/release.yml")
  let assert Ok(yay.NodeSeq(items)) =
    yay.select_sugar(root, "jobs.imagens.strategy.matrix.include")
  list.filter_map(items, fn(item) {
    case yay.select_sugar(item, "imagem") {
      Ok(yay.NodeStr(name)) -> Ok(name)
      _ -> Error(Nil)
    }
  })
  |> list.sort(string.compare)
}

pub fn every_built_service_is_published_test() {
  built_services()
  |> list.map(image)
  |> list.sort(string.compare)
  |> should.equal(published_images())
}

pub fn the_assembly_pins_every_built_service_test() {
  let script = read_file("scripts/release/montar.sh")
  let assert Ok(line) =
    string.split(script, "\n")
    |> list.find(fn(line) { string.starts_with(line, "servicos=(") })
  let pinned =
    line
    |> string.replace("servicos=(", "")
    |> string.replace(")", "")
    |> string.split(" ")
    |> list.sort(string.compare)
  pinned |> should.equal(built_services())
}
