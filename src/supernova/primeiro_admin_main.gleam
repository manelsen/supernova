//// The first admin's access code (PRD-W, W-06, W10), made on the host by
//// instalar.sh inside the running container:
////
////   docker compose exec -T supernova sh -c "exec erl -pa build/dev/erlang/*/ebin \
////     -noshell -eval 'supernova@@main:run(supernova@primeiro_admin_main)'"
////
//// It prints the code and exits 0. Once the instance has an admin it
//// prints why not and exits 2: from then on, codes come only from an
//// admin's /acesso codigo. Only someone with Docker on the host gets here.

import gleam/io
import supernova/config
import supernova/core/access/codigo
import supernova/core/closed_group/pure

@external(erlang, "supernova_ledger_ffi", "current_timestamp")
fn now_ms() -> Int

@external(erlang, "supernova_instalacao_ffi", "halt")
fn halt(code: Int) -> Nil

pub fn main() -> Nil {
  case config.load_from_file("/config/supernova.yaml") {
    Error(_) -> {
      io.println("Não consegui ler /config/supernova.yaml.")
      halt(1)
    }
    Ok(cfg) ->
      case
        codigo.primeiro_admin(
          pure.access_config(cfg.access),
          cfg.data_dir,
          now_ms(),
        )
      {
        Ok(code) -> {
          io.println(code)
          halt(0)
        }
        Error(motivo) -> {
          io.println(motivo)
          halt(2)
        }
      }
  }
}
