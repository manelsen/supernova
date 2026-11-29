//// A fake host for instalar.sh (PRD-W). Its PATH holds only the fake
//// commands written here and a few read-only tools, so nothing the script
//// runs can reach the real host.

import gleam/int
import gleam/list
import gleam/string
import gleeunit/should

pub type Host {
  Host(
    os_release: String,
    arch: String,
    docker: Bool,
    daemon: Bool,
    engine: String,
    compose: String,
    runsc: Bool,
    kvm: Bool,
    mem_kb: Int,
    disk_kb: Int,
    busy_ports: List(String),
    open_ports: List(String),
    gvisor_works: Bool,
    firewall: Bool,
    host_reachable: Bool,
  )
}

pub fn good_host() -> Host {
  Host(
    os_release: "ID=ubuntu\nNAME=\"Ubuntu\"\nVERSION_ID=\"24.04\"\n"
      <> "PRETTY_NAME=\"Ubuntu 24.04.3 LTS\"\nID_LIKE=debian\n",
    arch: "x86_64",
    docker: True,
    daemon: True,
    engine: "28.5.1",
    compose: "2.40.3",
    runsc: True,
    kvm: True,
    mem_kb: 8_000_000,
    disk_kb: 50_000_000,
    busy_ports: [],
    open_ports: [],
    gvisor_works: True,
    firewall: False,
    host_reachable: False,
  )
}

@external(erlang, "instalar_test_ffi", "sandbox")
pub fn new_dir() -> String

@external(erlang, "instalar_test_ffi", "cleanup")
pub fn cleanup(dir: String) -> Nil

@external(erlang, "instalar_test_ffi", "write_exec")
pub fn write_exec(dir: String, name: String, body: String) -> Nil

@external(erlang, "instalar_test_ffi", "write_file")
pub fn write_file(dir: String, name: String, body: String) -> String

@external(erlang, "instalar_test_ffi", "link_tools")
fn link_tools(dir: String, tools: List(String)) -> Nil

@external(erlang, "instalar_test_ffi", "run")
fn run_ffi(
  dir: String,
  args: List(String),
  env: List(#(String, String)),
  input: String,
) -> #(Int, String)

/// The read-only tools the script may use for real.
const tools = [
  "awk", "grep", "sed", "cat", "head", "tail", "tr", "cut", "sort", "wc",
  "dirname", "basename", "id", "date", "sleep", "mktemp", "seq", "bash",
]

fn bool(value: Bool) -> String {
  case value {
    True -> "1"
    False -> "0"
  }
}

const fake_docker =
  "
need_daemon() {
  if [ \"$FAKE_DAEMON\" != 1 ]; then
    echo 'permission denied while trying to connect to the Docker daemon socket' >&2
    exit 1
  fi
}
case \"$1 $2\" in
  'compose version') echo \"$FAKE_COMPOSE\" ;;
  'version --format') need_daemon; echo \"$FAKE_ENGINE\" ;;
  'info --format')
    need_daemon
    case \"$3\" in
      *Runtimes*) echo \"$FAKE_RUNTIMES\" ;;
      *DockerRootDir*) echo /var/lib/docker ;;
    esac ;;
  'network inspect') echo 172.30.0.1 ;;
  *)
    echo \"docker $*\" >> \"$FAKE_LOG\"
    case \"$*\" in
      *dmesg*)
        if [ \"$FAKE_GVISOR\" = 1 ]; then echo '[   0.000000] Starting gVisor...'
        else echo '[    0.000000] Linux version 6.8.0'; fi ;;
      *dev/tcp*) [ \"$FAKE_REACH\" = 1 ] ;;
      *instalacao_main*) exit \"${FAKE_WIZARD:-0}\" ;;
      *health/ready*)
        [ \"$FAKE_READY\" = 1 ] || exit 1
        if [ -n \"$FAKE_QUEBRADA\" ] && grep -q \":$FAKE_QUEBRADA\" docker-compose.yml 2>/dev/null; then
          exit 1
        fi ;;
      *'volume ls'*label=com.docker.compose.project*) echo supernova_supernova_data ;;
      *'volume ls'*label=supernova.despachante*) echo computador-abc ;;
      *'tar -C /backup -cf'*) echo 'dados do backup' ;;
      *'tar -C /backup -xf'*) cat > /dev/null ;;
      *primeiro_admin_main*)
        if [ \"${FAKE_ADMIN:-0}\" = 1 ]; then
          echo 'esta instância já tem admin'; exit 2
        fi
        echo SN-ABCD-EF23 ;;
    esac ;;
esac
"

const fake_runsc = "echo \"runsc $*\" >> \"$FAKE_LOG\""

/// mkdir makes directories only inside the sandbox.
const fake_mkdir =
  "
echo \"mkdir $*\" >> \"$FAKE_LOG\"
for a in \"$@\"; do
  case \"$a\" in
    \"$FAKE_ROOT\"/*) /bin/mkdir -p \"$a\" ;;
  esac
done
"

/// Unpacking a release writes the compose of its version.
const fake_tar =
  "
echo \"tar $*\" >> \"$FAKE_LOG\"
if [ \"$1\" = -xzf ]; then
  versao=\"${2##*/}\"
  versao=\"${versao#supernova-}\"
  versao=\"${versao%.tar.gz}\"
  echo \"image: supernova:$versao\" > docker-compose.yml
fi
"

/// zstd -q -o FILE keeps what it reads; zstd -dc FILE gives it back.
const fake_zstd =
  "
echo \"zstd $*\" >> \"$FAKE_LOG\"
case \"$1\" in
  -q) cat > \"$3\" ;;
  -dc) cat \"$2\" ;;
esac
"

/// Downloads write a sums file that names the release's package.
const fake_curl =
  "
echo \"curl $*\" >> \"$FAKE_LOG\"
case \"$*\" in
  *releases/latest*) echo '{\"tag_name\": \"v1.2.4\", \"name\": \"x\"}' ;;
esac
while [ \"$#\" -gt 0 ]; do
  if [ \"$1\" = -o ]; then
    echo \"0000  supernova-${FAKE_VERSAO_NOVA:-1.2.3}.tar.gz\" > \"$2\"
    shift
  fi
  shift
done
"

/// Turning the firewall unit on puts the rules in place.
const fake_systemctl =
  "
echo \"systemctl $*\" >> \"$FAKE_LOG\"
case \"$*\" in
  *enable*supernova-firewall*) : > \"$FAKE_LOG.firewall\" ;;
esac
"

/// Installing the runsc package brings the (fake) runsc command.
const fake_apt =
  "
echo \"apt-get $*\" >> \"$FAKE_LOG\"
case \"$*\" in
  *install*runsc*)
    printf '#!/bin/bash\\necho \"runsc $*\" >> \"$FAKE_LOG\"\\n' > \"$FAKE_BIN/runsc\"
    /bin/chmod +x \"$FAKE_BIN/runsc\" ;;
esac
"

/// Commands that would change the host. Each one only writes what it was
/// asked into the log; sudo runs the (fake) command after it.
const fake_logging = [
  #(
    "sudo",
    "[ \"$1\" != -n ] || shift; echo \"sudo $*\" >> \"$FAKE_LOG\"; exec \"$@\"",
  ),
  #("apt-get", fake_apt),
  #("curl", fake_curl),
  #("gpg", "echo \"gpg $*\" >> \"$FAKE_LOG\""),
  #("tee", "cat > /dev/null; echo \"tee $*\" >> \"$FAKE_LOG\""),
  #("chmod", "echo \"chmod $*\" >> \"$FAKE_LOG\""),
  #(
    "sha256sum",
    "echo \"sha256sum $*\" >> \"$FAKE_LOG\"; [ \"${FAKE_SHA_RUIM:-0}\" != 1 ]",
  ),
  #("tar", fake_tar),
  #("zstd", fake_zstd),
  #("ls", "/bin/ls \"$@\""),
  #("mkdir", fake_mkdir),
  #("chown", "echo \"chown $*\" >> \"$FAKE_LOG\""),
  #("rm", "echo \"rm $*\" >> \"$FAKE_LOG\""),
  #("systemctl", fake_systemctl),
  #(
    "iptables",
    "echo \"iptables $*\" >> \"$FAKE_LOG\"; [ \"$1\" != -C ] || [ \"$FAKE_FIREWALL\" = 1 ] || [ -e \"$FAKE_LOG.firewall\" ]",
  ),
]

const fake_uname = "[ \"$1\" = -m ] && echo \"$FAKE_ARCH\""

const fake_df =
  "
echo 'Filesystem 1024-blocks Used Available Capacity Mounted on'
echo \"/dev/sda1 100000000 1 $FAKE_DISK_KB 1% /\""

const fake_ss =
  "
for port in $FAKE_PORTS; do
  echo \"LISTEN 0 4096 127.0.0.1:$port 0.0.0.0:*\"
done
for port in $FAKE_OPEN_PORTS; do
  echo \"LISTEN 0 4096 0.0.0.0:$port 0.0.0.0:*\"
done"

/// A sandbox with the host's fake commands and files, and the environment
/// instalar.sh reads them from.
pub fn prepare(host: Host) -> #(String, List(#(String, String))) {
  let dir = new_dir()
  link_tools(dir, tools)
  case host.docker {
    True -> write_exec(dir, "docker", fake_docker)
    False -> Nil
  }
  list.each(fake_logging, fn(fake) { write_exec(dir, fake.0, fake.1) })
  case host.runsc {
    True -> write_exec(dir, "runsc", fake_runsc)
    False -> Nil
  }
  write_exec(dir, "uname", fake_uname)
  write_exec(dir, "df", fake_df)
  write_exec(dir, "ss", fake_ss)
  let os_release = write_file(dir, "os-release", host.os_release)
  let meminfo =
    write_file(
      dir,
      "meminfo",
      "MemTotal:       " <> int.to_string(host.mem_kb) <> " kB\n",
    )
  let kvm = case host.kvm {
    True -> write_file(dir, "kvm", "")
    False -> dir <> "/files/sem-kvm"
  }
  let log = dir <> "/files/log"
  let runtimes = case host.runsc {
    True -> "{\"io.containerd.runc.v2\":{},\"runc\":{},\"runsc\":{}}"
    False -> "{\"io.containerd.runc.v2\":{},\"runc\":{}}"
  }
  #(dir, [
    #("INSTALAR_OS_RELEASE", os_release),
    #("INSTALAR_MEMINFO", meminfo),
    #("INSTALAR_KVM", kvm),
    #("FAKE_LOG", log),
    #("FAKE_BIN", dir <> "/bin"),
    #("FAKE_ROOT", dir),
    #("FAKE_ARCH", host.arch),
    #("FAKE_DAEMON", bool(host.daemon)),
    #("FAKE_ENGINE", host.engine),
    #("FAKE_COMPOSE", host.compose),
    #("FAKE_RUNTIMES", runtimes),
    #("FAKE_DISK_KB", int.to_string(host.disk_kb)),
    #("FAKE_PORTS", string.join(host.busy_ports, " ")),
    #("FAKE_OPEN_PORTS", string.join(host.open_ports, " ")),
    #("FAKE_GVISOR", bool(host.gvisor_works)),
    #("FAKE_FIREWALL", bool(host.firewall)),
    #("FAKE_REACH", bool(host.host_reachable)),
  ])
}

pub fn run(
  dir: String,
  args: List(String),
  env: List(#(String, String)),
  input: String,
) -> #(Int, String) {
  run_ffi(dir, args, env, input)
}

/// `instalar.sh preparar` on the host, with the answers typed, and what
/// the fake commands were asked to do.
pub fn prepare_host(host: Host, answers: String) -> #(Int, String, String) {
  command(host, "preparar", [], answers)
}

/// Any command of instalar.sh, with extra environment.
pub fn command(
  host: Host,
  name: String,
  extra: List(#(String, String)),
  answers: String,
) -> #(Int, String, String) {
  command_args(host, [name], extra, answers)
}

/// instalar.sh with these arguments.
pub fn command_args(
  host: Host,
  args: List(String),
  extra: List(#(String, String)),
  answers: String,
) -> #(Int, String, String) {
  let #(status, out, log, _) = installed(host, args, extra, answers, [], [])
  #(status, out, log)
}

/// instalar.sh on an installation directory that already holds these
/// files; gives back the named files as they are afterwards.
pub fn installed(
  host: Host,
  args: List(String),
  extra: List(#(String, String)),
  answers: String,
  files: List(#(String, String)),
  read_back: List(String),
) -> #(Int, String, String, List(#(String, String))) {
  let #(dir, env) = prepare(host)
  let _ = write_file(dir, "opt/.mantem", "")
  list.each(files, fn(file) {
    let _ = write_file(dir, "opt/" <> file.0, file.1)
    Nil
  })
  let env =
    list.append(env, [
      #("INSTALAR_DIR", dir <> "/files/opt"),
      #("INSTALAR_VERSAO", "1.2.3"),
      #("INSTALAR_REPOSITORIO", "dono/supernova"),
      #(
        "INSTALAR_IMAGEM",
        "ghcr.io/dono/supernova:1.2.3@sha256:" <> string.repeat("a", 64),
      ),
      #("INSTALAR_ESPERA", "2"),
      ..extra
    ])
  let #(status, out) = run(dir, args, env, answers)
  let log = read_log(dir <> "/files/log")
  let back =
    list.map(read_back, fn(name) {
      #(name, read_log(dir <> "/files/opt/" <> name))
    })
  cleanup(dir)
  #(status, out, log, back)
}

@external(erlang, "instalar_test_ffi", "read_log")
fn read_log(path: String) -> String

/// `instalar.sh detectar` on the host.
pub fn detect(host: Host) -> #(Int, String) {
  let #(dir, env) = prepare(host)
  let result = run(dir, ["detectar"], env, "")
  cleanup(dir)
  result
}

/// W2: plain text a screen reader reads well. No box drawing, no terminal
/// control sequences, no line longer than 100 columns.
pub fn assert_accessible(out: String) -> Nil {
  string.contains(out, "\u{1b}") |> should.be_false
  out
  |> string.to_utf_codepoints
  |> list.any(fn(cp) {
    let code = string.utf_codepoint_to_int(cp)
    code >= 0x2500 && code <= 0x259F
  })
  |> should.be_false
  out
  |> string.split("\n")
  |> list.filter(fn(line) { string.length(line) > 100 })
  |> should.equal([])
}
