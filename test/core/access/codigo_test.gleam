//// PRD-W, W-06 (W10): access codes. The first admin comes in with a code
//// the installer shows; later codes come from an admin's /acesso codigo.
//// A code is good for 30 minutes and one use, and only its hash is kept.

import gleam/string
import gleeunit/should
import supernova/core/access/actor as access_actor
import supernova/core/access/codigo
import supernova/core/access/types as access_types
import test_workspace

@external(erlang, "supernova_file_system_ffi", "read_file")
fn read(path: String) -> Result(String, String)

const now = 1_700_000_000_000

const thirty_minutes = 1_800_000

pub fn a_code_looks_like_a_code_test() {
  codigo.parece_codigo("SN-ABCD-EF23") |> should.be_true
  codigo.parece_codigo("  sn-abcd-ef23 ") |> should.be_true
  codigo.parece_codigo("SN-ABCD-EF2") |> should.be_false
  codigo.parece_codigo("oi, tudo bem?") |> should.be_false
  codigo.parece_codigo("SN-ABCD-EF23 e mais") |> should.be_false
}

pub fn issuing_keeps_only_the_hash_test() {
  test_workspace.with_isolated_workspace("codigo", fn(dir) {
    let assert Ok(code) = codigo.emitir(dir, access_types.Admin, now)
    codigo.parece_codigo(code) |> should.be_true
    let assert Ok(file) = read(dir <> "/codigos.json")
    file |> string.contains(code) |> should.be_false
    file |> string.contains("admin") |> should.be_true
  })
}

pub fn a_code_is_good_once_test() {
  test_workspace.with_isolated_workspace("codigo", fn(dir) {
    let assert Ok(code) = codigo.emitir(dir, access_types.Member, now)
    codigo.resgatar(dir, string.lowercase(code), now + 1000)
    |> should.equal(Ok(access_types.Member))
    codigo.resgatar(dir, code, now + 2000) |> should.equal(Error(Nil))
  })
}

pub fn a_code_is_good_for_thirty_minutes_test() {
  test_workspace.with_isolated_workspace("codigo", fn(dir) {
    let assert Ok(code) = codigo.emitir(dir, access_types.Admin, now)
    codigo.resgatar(dir, code, now + thirty_minutes + 1)
    |> should.equal(Error(Nil))
    let assert Ok(code) = codigo.emitir(dir, access_types.Admin, now)
    codigo.resgatar(dir, code, now + thirty_minutes - 1)
    |> should.equal(Ok(access_types.Admin))
  })
}

pub fn a_wrong_code_takes_nothing_test() {
  test_workspace.with_isolated_workspace("codigo", fn(dir) {
    let assert Ok(code) = codigo.emitir(dir, access_types.Admin, now)
    codigo.resgatar(dir, "SN-AAAA-AAAA", now) |> should.equal(Error(Nil))
    codigo.resgatar(dir, code, now) |> should.equal(Ok(access_types.Admin))
  })
}

pub fn no_file_no_code_test() {
  test_workspace.with_isolated_workspace("codigo", fn(dir) {
    codigo.resgatar(dir, "SN-ABCD-EF23", now) |> should.equal(Error(Nil))
  })
}

pub fn the_access_actor_redeems_and_grants_test() {
  test_workspace.with_isolated_workspace("codigo", fn(dir) {
    let assert Ok(access) =
      access_actor.start_with_clock(access_types.default_config(), dir, fn() {
        now
      })
    let assert Ok(code) = codigo.emitir(dir, access_types.Admin, now)
    access_actor.check(access, "telegram:42")
    |> should.equal(access_types.Denied)
    access_actor.redeem_code(access, "telegram:42", code)
    |> should.equal(Ok(access_types.Admin))
    access_actor.check(access, "telegram:42")
    |> should.equal(access_types.Allowed(access_types.Admin))
    // Granted for good: a restart reads it back.
    access_actor.stop(access)
    let assert Ok(again) =
      access_actor.start_with_clock(access_types.default_config(), dir, fn() {
        now
      })
    access_actor.check(again, "telegram:42")
    |> should.equal(access_types.Allowed(access_types.Admin))
    access_actor.redeem_code(again, "discord:7", code)
    |> should.equal(Error(Nil))
  })
}

pub fn the_access_actor_issues_codes_test() {
  test_workspace.with_isolated_workspace("codigo", fn(dir) {
    let assert Ok(access) =
      access_actor.start_with_clock(access_types.default_config(), dir, fn() {
        now
      })
    let assert Ok(code) = access_actor.issue_code(access, access_types.Member)
    access_actor.redeem_code(access, "discord:7", code)
    |> should.equal(Ok(access_types.Member))
  })
}

pub fn the_first_admin_code_only_without_an_admin_test() {
  test_workspace.with_isolated_workspace("codigo", fn(dir) {
    let config = access_types.default_config()
    let assert Ok(_) = codigo.primeiro_admin(config, dir, now)
    let with_admin = access_types.AccessConfig(..config, admins: ["telegram:1"])
    codigo.primeiro_admin(with_admin, dir, now) |> should.be_error
  })
}

pub fn an_admin_added_by_command_also_counts_test() {
  test_workspace.with_isolated_workspace("codigo", fn(dir) {
    let config = access_types.default_config()
    let assert Ok(access) =
      access_actor.start_with_clock(config, dir, fn() { now })
    let assert Ok(_) =
      access_actor.add_member(access, "telegram:9", access_types.Admin)
    codigo.primeiro_admin(config, dir, now) |> should.be_error
  })
}
