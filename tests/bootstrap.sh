#!/usr/bin/env bash
# Isolated regression checks: privileged/network commands are mocks only.
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SANDBOX="$(mktemp -d)"
trap 'rm -rf -- "$SANDBOX"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
mkdir -p "$SANDBOX/bin" "$SANDBOX/home" "$SANDBOX/tmp"
export HOME="$SANDBOX/home" TMPDIR="$SANDBOX/tmp"
export XDG_CONFIG_HOME="$HOME/.config"
unset DOCKER_HOST DOCKER_CONTEXT
export MOCK_LOG="$SANDBOX/commands" MOCK_UID=1000
export PATH="$SANDBOX/bin:$PATH"
cat > "$SANDBOX/bin/mock" <<'EOF'
#!/usr/bin/env bash
set -eu
name="${0##*/}"
case "$name" in
  id)
    case "$1" in
      -u) printf '%s\n' "${MOCK_UID:-1000}" ;;
      -un) printf 'tester\n' ;;
      -nG) printf 'tester\n' ;;
      *) exit 99 ;;
    esac ;;
  getent) printf 'tester:x:1000:1000:Test:%s:/bin/bash\n' "${MOCK_HOME:-$HOME}" ;;
  sudo) printf 'sudo %s\n' "$*" >> "$MOCK_LOG" ;;
  nvim|node|npm|npx|tree-sitter)
    # Simulate missing tools; dry-run may only inspect versions.
    [ "$*" = --version ] || { printf 'UNEXPECTED %s %s\n' "$name" "$*" >> "$MOCK_LOG"; }
    exit 1 ;;
  docker)
    printf 'docker %s\n' "$*" >> "$MOCK_LOG"
    case "$*" in
      'context show') printf 'default\n' ;;
      'context inspect default --format {{.Endpoints.docker.Host}}') printf 'unix:///var/run/docker.sock\n' ;;
      *) exit 99 ;;
    esac ;;
  *) printf 'UNEXPECTED %s %s\n' "$name" "$*" >> "$MOCK_LOG"; exit 99 ;;
esac
EOF
chmod +x "$SANDBOX/bin/mock"
for cmd in id getent sudo docker curl crontab pacman apt-get chsh usermod systemctl locale-gen nvim node npm npx tree-sitter; do
  ln -s mock "$SANDBOX/bin/$cmd"
done
: > "$MOCK_LOG"
OUT="$SANDBOX/output"
trap 'cat "$OUT" >&2' ERR
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
contains() { grep -Fq -- "$1" "$OUT" || fail "missing output: $1"; }
no_commands() { [ ! -s "$MOCK_LOG" ] || fail 'unexpected command execution'; }
install() { bash "$ROOT/bootstrap/install.sh" "$@" > "$OUT" 2>&1; }

for args in '--only gti' '--only git,' '--skip git,,zsh' '--distro unknown' '--only' '--wat'; do
  # Intentional word splitting for this fixed argument table.
  if install $args; then fail "accepted $args"; fi
  no_commands
done
if install --only $'git\nzsh'; then fail 'accepted multiline CSV'; fi
if MOCK_UID=0 install --only git; then fail 'accepted root'; fi
contains 'normal login user'
if MOCK_HOME=/other install --only git; then fail 'accepted mismatched home'; fi
contains 'HOME must match'
no_commands
install --help
contains 'Run only selected modules (git,zsh,starship,nvim,docker,opencode,antigravity)'
contains 'Without --only, run default modules: git,zsh,starship,nvim,docker,opencode,antigravity'
contains 'Optional modules require --only; --skip never enables them.'
no_commands
ROOT="$ROOT" bash -c '
  source "$ROOT/bootstrap/lib/common.sh"
  [ "$(bootstrap_module_names)" = git,zsh,starship,nvim,docker,opencode,antigravity ]
  [ "$(bootstrap_default_module_names)" = git,zsh,starship,nvim,docker,opencode,antigravity ]
  [ "${#BOOTSTRAP_OPTIONAL_MODULES[@]}" = 0 ]
  validate_module_csv "$(bootstrap_module_names)"
' > "$OUT" 2>&1
printf 'ok: arguments and account validation precede mutation\n'

# Exercise future optional modules with the real parser, registry and dispatch,
# but only inert fixture adapters/modules. No unfinished installer is registered
# in production and no real bootstrap runs against the development host.
(
  fixture="$SANDBOX/optional fixture"
  mkdir -p "$fixture/bootstrap/lib" "$fixture/bootstrap/distros" "$fixture/bootstrap/modules" "$fixture/tmp"
  cp "$ROOT/bootstrap/install.sh" "$fixture/bootstrap/install.sh"
  cp "$ROOT/bootstrap/lib/"{distro_detect,packages}.sh "$fixture/bootstrap/lib/"
  sed 's/^BOOTSTRAP_OPTIONAL_MODULES=()$/BOOTSTRAP_OPTIONAL_MODULES=(opttool llamacpp)/' \
    "$ROOT/bootstrap/lib/common.sh" > "$fixture/bootstrap/lib/common.sh"
  printf ':\n' > "$fixture/bootstrap/distros/arch.sh"
  for module in git zsh starship nvim docker opencode antigravity opttool llamacpp; do
    printf 'module_%s() { run_cmd touch "$HOME/ran-%s"; }\n' "$module" "$module" \
      > "$fixture/bootstrap/modules/$module.sh"
  done
  export TMPDIR="$fixture/tmp"
  case_number=0
  fixture_install() {
    case_number=$((case_number + 1))
    export HOME="$fixture/home-$case_number"
    mkdir -p "$HOME"
    bash "$fixture/bootstrap/install.sh" --distro arch "$@" > "$OUT" 2>&1
  }
  fixture_install --help
  contains 'Run only selected modules (git,zsh,starship,nvim,docker,opencode,antigravity,opttool,llamacpp)'
  contains 'Without --only, run default modules: git,zsh,starship,nvim,docker,opencode,antigravity'
  no_commands

  fixture_install --config-only
  for module in git zsh starship nvim docker opencode antigravity; do
    [ -f "$HOME/ran-$module" ] || fail "default module not selected: $module"
  done
  [ ! -e "$HOME/ran-opttool" ] && [ ! -e "$HOME/ran-llamacpp" ] || fail 'default enabled optional modules'
  no_commands

  fixture_install --skip git --config-only
  [ ! -e "$HOME/ran-git" ] && [ -f "$HOME/ran-zsh" ] || fail 'skip changed default selection'
  [ ! -e "$HOME/ran-opttool" ] && [ ! -e "$HOME/ran-llamacpp" ] || fail 'skip enabled optional modules'
  no_commands

  fixture_install --only opttool,llamacpp --config-only
  [ -f "$HOME/ran-opttool" ] && [ -f "$HOME/ran-llamacpp" ] || fail 'explicit optional selection failed'
  [ "$(find "$HOME" -type f | wc -l)" -eq 2 ] || fail 'optional-only ran defaults'
  no_commands

  fixture_install --only git,llamacpp --skip llamacpp --config-only
  [ -f "$HOME/ran-git" ] && [ ! -e "$HOME/ran-llamacpp" ] || fail 'mixed selection lost skip precedence'
  [ "$(find "$HOME" -type f | wc -l)" -eq 1 ] || fail 'mixed selection ran extra modules'
  no_commands

  fixture_install --only opttool --skip opttool
  [ -z "$(ls -A "$HOME")" ] || fail 'empty optional selection ran a module'
  no_commands

  fixture_install --skip git,zsh,starship,nvim,docker,opencode,antigravity
  [ -z "$(ls -A "$HOME")" ] || fail 'skipping all defaults enabled an optional module'
  no_commands

  for args in '--dry-run' '--only llamacpp --dry-run' '--only opttool --config-only --dry-run'; do
    # Intentional word splitting for this fixed argument table.
    fixture_install $args
    [ -z "$(ls -A "$HOME")" ] || fail 'optional fixture dry-run changed HOME'
    [ -z "$(ls -A "$TMPDIR")" ] || fail 'optional fixture dry-run created temporary files'
    no_commands
  done
  contains 'Running module: opttool'
  contains '[dry-run] touch'

  fixture_install
  [ ! -e "$HOME/ran-opttool" ] && [ ! -e "$HOME/ran-llamacpp" ] || fail 'real-mode default enabled optional modules'
  [ "$(find "$HOME" -type f | wc -l)" -eq 7 ] || fail 'real-mode defaults changed'
  grep -Fxq 'sudo -v' "$MOCK_LOG" || fail 'default fixture missed sudo preflight'
  [ "$(wc -l < "$MOCK_LOG")" -eq 1 ] || fail 'default fixture ran unexpected commands'
  : > "$MOCK_LOG"

  fixture_install --only llamacpp
  [ -f "$HOME/ran-llamacpp" ] || fail 'optional real-mode dispatch failed'
  grep -Fxq 'sudo -v' "$MOCK_LOG" || fail 'optional module missed sudo preflight'
  [ "$(wc -l < "$MOCK_LOG")" -eq 1 ] || fail 'fixture ran unexpected commands'
  : > "$MOCK_LOG"

  for args in '--only unknown --config-only' '--only llamacpp, --dry-run' '--skip opttool,,llamacpp'; do
    if fixture_install $args; then fail "optional fixture accepted $args"; fi
    [ -z "$(ls -A "$HOME")" ] || fail 'invalid optional selection changed HOME'
    no_commands
  done
)
printf 'ok: optional modules require explicit selection in all modes, skip wins, preflight stays safe\n'

for distro in arch debian ubuntu; do
  install --distro "$distro" --dry-run --enable-docker-prune
  contains 'Running module: git'
  contains 'Running module: zsh'
  contains 'Running module: starship'
  contains 'Running module: nvim'
  contains 'Running module: docker'
  contains 'Running module: opencode'
  contains 'Running module: antigravity'
  contains 'ensure user crontab contains'
  contains 'DOTFILES_NVIM_PROVISION=1'
  if grep -Eq 'locale-gen|LANG=' "$OUT"; then fail 'bootstrap alters locale'; fi
  if [ "$distro" = arch ]; then
    contains 'pacman -Syu --noconfirm'
    contains 'docker docker-compose docker-buildx'
    contains 'pacman -S --noconfirm --needed opencode'
  else
    contains 'docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin'
    contains 'build-essential nodejs npm python3 python3-pip python3-venv python3-pynvim'
  fi
  # Only read-only Docker context queries may run during dry-run.
  if grep -Ev '^docker context (show|inspect )' "$MOCK_LOG"; then fail 'dry-run executed a mutating command'; fi
  : > "$MOCK_LOG"
  [ -z "$(ls -A "$HOME")" ] || fail 'dry-run changed HOME'
  [ -z "$(ls -A "$TMPDIR")" ] || fail 'dry-run created a temporary file'
done
printf 'ok: three distro dry-runs, package plans, no files or mutations\n'

cat > "$SANDBOX/debian-release" <<'EOF'
ID=debian
VERSION_CODENAME=bookworm
EOF
cat > "$SANDBOX/debian-cross-release" <<'EOF'
ID=ubuntu
VERSION_CODENAME=noble
EOF
cat > "$SANDBOX/ubuntu-fallback-release" <<'EOF'
ID=ubuntu
VERSION_CODENAME=noble
EOF
cat > "$SANDBOX/ubuntu-base-release" <<'EOF'
ID=ubuntu
VERSION_CODENAME=bookworm
UBUNTU_CODENAME=jammy
EOF
cat > "$SANDBOX/ubuntu-cross-release" <<'EOF'
ID=debian
VERSION_CODENAME=bookworm
EOF
cat > "$SANDBOX/ubuntu-cross-base-release" <<'EOF'
ID=debian
VERSION_CODENAME=bookworm
UBUNTU_CODENAME=jammy
EOF
for case_spec in \
  'debian debian-release bookworm' \
  'debian debian-cross-release <debian-codename>' \
  'ubuntu ubuntu-fallback-release noble' \
  'ubuntu ubuntu-base-release jammy' \
  'ubuntu ubuntu-cross-release <ubuntu-codename>' \
  'ubuntu ubuntu-cross-base-release jammy'; do
  read -r distro release expected <<< "$case_spec"
  ROOT="$ROOT" DISTRO="$distro" RELEASE="$SANDBOX/$release" EXPECTED="$expected" bash -c '
    source "$ROOT/bootstrap/lib/common.sh"
    source "$ROOT/bootstrap/distros/$DISTRO.sh"
    DRY_RUN=1 APT_FAMILY_OS_RELEASE_FILE="$RELEASE"
    [ "$(distro_docker_codename)" = "$EXPECTED" ]
  ' > "$OUT" 2>&1
done
printf 'ok: Debian and Ubuntu native, fallback and cross-distro codename policies\n'

install --distro arch --config-only --enable-docker-prune
no_commands
[ "$(readlink "$HOME/.gitconfig")" = "$ROOT/git/gitconfig" ] || fail 'git link'
[ "$(readlink "$HOME/.zshrc")" = "$ROOT/zsh/zshrc" ] || fail 'zsh link'
[ "$(readlink "$HOME/.local/bin/llama-background")" = "$ROOT/llama/launcher.py" ] || fail 'llama launcher link'
[ -x "$HOME/.local/bin/llama-background" ] || fail 'llama launcher not executable'
[ "$(readlink "$HOME/.config/starship.toml")" = "$ROOT/starship/starship.toml" ] || fail 'starship link'
[ "$(readlink "$HOME/.config/nvim")" = "$ROOT/nvim" ] || fail 'nvim link'
[ "$(readlink "$HOME/.config/opencode/opencode.json")" = "$ROOT/opencode/opencode.json" ] || fail 'opencode link'
[ "$(readlink "$HOME/.config/opencode/cli.json")" = "$ROOT/opencode/cli.json" ] || fail 'OpenCode CLI link'
[ ! -e "$HOME/.local/state/llama-background" ] || fail 'config-only created llama runtime state'
[ ! -e "$HOME/.cache/llama.cpp" ] || fail 'config-only downloaded a model'
[ ! -e "$HOME/.opencode" ] || fail 'config-only installed OpenCode'
[ ! -e "$HOME/.oh-my-zsh" ] || fail 'config-only installed Oh My Zsh'
for distro in debian ubuntu; do
  install --distro "$distro" --config-only --enable-docker-prune
  no_commands
  contains 'Symlink already correct'
done
install --distro arch --config-only
no_commands
contains 'Symlink already correct'
printf 'ok: three distro config-only links and idempotence without sudo\n'

rm -f "$HOME/.gitconfig.local"
[ "$(env -u GIT_EDITOR -u GIT_CONFIG_GLOBAL -u GIT_CONFIG_SYSTEM GIT_CONFIG_COUNT=0 GIT_CONFIG_NOSYSTEM=1 VISUAL=/bin/echo EDITOR=/bin/echo git -C "$SANDBOX" var GIT_EDITOR)" = /bin/echo ] || fail 'Git ignored environment editor fallback'
cat > "$HOME/.gitconfig.local" <<'EOF'
[core]
  editor = /bin/true
EOF
[ "$(env -u GIT_EDITOR -u GIT_CONFIG_GLOBAL -u GIT_CONFIG_SYSTEM GIT_CONFIG_COUNT=0 GIT_CONFIG_NOSYSTEM=1 VISUAL=/bin/echo EDITOR=/bin/echo git -C "$SANDBOX" var GIT_EDITOR)" = /bin/true ] || fail 'local Git editor did not override environment'
rm -f "$HOME/.gitconfig.local"
if grep -Eq '^[[:space:]]*editor[[:space:]]*=' "$ROOT/git/gitconfig"; then fail 'shared Git config forces an editor'; fi
printf 'ok: Git editor follows the environment and local override\n'

install --distro arch --only git,zsh --skip git --config-only
no_commands
contains 'Skipping module: git'
contains 'Running module: zsh'
printf 'ok: registry-driven selection keeps skip precedence\n'

XDG_CONFIG_HOME="$HOME/custom config" install --distro debian --only nvim,starship,opencode --config-only
no_commands
[ "$(readlink "$HOME/custom config/nvim")" = "$ROOT/nvim" ] || fail 'nvim XDG link'
[ "$(readlink "$HOME/custom config/starship.toml")" = "$ROOT/starship/starship.toml" ] || fail 'starship XDG link'
[ "$(readlink "$HOME/custom config/opencode/opencode.json")" = "$ROOT/opencode/opencode.json" ] || fail 'opencode XDG link'
[ "$(readlink "$HOME/custom config/opencode/cli.json")" = "$ROOT/opencode/cli.json" ] || fail 'OpenCode CLI XDG link'
printf 'ok: config links respect XDG_CONFIG_HOME with spaces\n'

mkdir -p "$HOME/existing config/opencode"
printf '{"model":"provider/model"}\n' > "$HOME/existing config/opencode/opencode.json"
printf '{"session":{"permissions":"autoaccept"}}\n' > "$HOME/existing config/opencode/cli.json"
printf 'retain\n' > "$HOME/existing config/opencode/other"
XDG_CONFIG_HOME="$HOME/existing config" install --distro debian --only opencode --config-only
no_commands
contains 'Preserving existing OpenCode config'
[ ! -L "$HOME/existing config/opencode/opencode.json" ] || fail 'existing OpenCode JSON replaced'
[ "$(<"$HOME/existing config/opencode/opencode.json")" = '{"model":"provider/model"}' ] || fail 'OpenCode JSON changed'
[ "$(<"$HOME/existing config/opencode/cli.json")" = '{"session":{"permissions":"autoaccept"}}' ] || fail 'OpenCode CLI preferences changed'
[ "$(<"$HOME/existing config/opencode/other")" = retain ] || fail 'OpenCode sibling config changed'
for mode in jsonc-only both dangling; do
  config="$HOME/$mode config/opencode"
  mkdir -p "$config"
  if [ "$mode" = dangling ]; then
    ln -s "$HOME/missing-jsonc" "$config/opencode.jsonc"
    ln -s "$HOME/missing-cli" "$config/cli.json"
  else
    printf '// local settings\n{"providers":{"local":{"name":"retain"}}}\n' > "$config/opencode.jsonc"
    cp "$config/opencode.jsonc" "$SANDBOX/expected-jsonc"
  fi
  if [ "$mode" = both ]; then
    printf '{"model":"keep/both"}\n' > "$config/opencode.json"
  fi
  XDG_CONFIG_HOME="${config%/opencode}" install --distro arch --only opencode --config-only --dry-run
  no_commands
  [ ! -L "$config/opencode.json" ] || fail 'OpenCode dry-run created a JSON link'
  XDG_CONFIG_HOME="${config%/opencode}" install --distro arch --only opencode --config-only
  no_commands
  contains 'Preserving existing OpenCode JSONC config'
  if [ "$mode" = both ]; then
    [ "$(<"$config/opencode.json")" = '{"model":"keep/both"}' ] || fail 'JSON/JSONC coexistence changed'
  else
    [ ! -e "$config/opencode.json" ] && [ ! -L "$config/opencode.json" ] || fail 'JSONC config shadowed by new JSON'
  fi
  if [ "$mode" = dangling ]; then
    [ "$(readlink "$config/opencode.jsonc")" = "$HOME/missing-jsonc" ] || fail 'dangling JSONC replaced'
    [ "$(readlink "$config/cli.json")" = "$HOME/missing-cli" ] || fail 'dangling CLI config replaced'
  else
    cmp "$config/opencode.jsonc" "$SANDBOX/expected-jsonc" || fail 'JSONC content changed'
    [ "$(readlink "$config/cli.json")" = "$ROOT/opencode/cli.json" ] || fail 'JSONC prevented missing CLI defaults'
  fi
done
printf 'ok: OpenCode JSON/JSONC, CLI preferences, dangling links and sibling files preserved\n'

# Repeat within a fixed timestamp: files, directories and dangling links must
# each survive, and a missing source or failed move must not publish a new link.
ROOT="$ROOT" bash -c '
  source "$ROOT/bootstrap/lib/common.sh"
  date() { printf "fixed\n"; }
  dest="$HOME/backup target"
  source_file="$ROOT/git/gitconfig"
  printf "original\n" > "$dest"
  link_with_backup "$source_file" "$dest"
  [ "$(<"$dest.backup.fixed")" = original ]
  rm "$dest"
  mkdir "$dest"
  printf "nested\n" > "$dest/keep"
  link_with_backup "$source_file" "$dest"
  [ "$(<"$dest.backup.fixed.1/keep")" = nested ]
  rm "$dest"
  ln -s /missing/old/config "$dest"
  link_with_backup "$source_file" "$dest"
  [ "$(readlink "$dest.backup.fixed.2")" = /missing/old/config ]
  if link_with_backup "$HOME/missing/source" "$dest"; then exit 1; fi
  [ "$(readlink "$dest")" = "$source_file" ]
  rm "$dest"
  printf "retain\n" > "$dest"
  mv() { return 1; }
  if link_with_backup "$source_file" "$dest"; then exit 1; fi
  [ ! -L "$dest" ] && [ "$(<"$dest")" = retain ]
' > "$OUT" 2>&1
printf 'ok: collision-safe backups, missing-source and failed-move preservation\n'

install --distro arch --only git
grep -Fxq 'sudo -v' "$MOCK_LOG" || fail 'no sudo preflight'
grep -Fxq 'sudo pacman -Syu --noconfirm' "$MOCK_LOG" || fail 'no full upgrade'
grep -Fxq 'sudo pacman -S --noconfirm --needed git' "$MOCK_LOG" || fail 'git missing own package'
: > "$MOCK_LOG"
install --distro arch --skip git,zsh,starship,nvim,docker,opencode,antigravity
no_commands
printf 'ok: real install preflight and independent git package, empty selection skips sudo\n'

install --distro arch --only opencode
grep -Fxq 'sudo pacman -S --noconfirm --needed opencode' "$MOCK_LOG" || fail 'OpenCode package missing'
: > "$MOCK_LOG"
printf 'ok: standalone Arch OpenCode package installation\n'

# Exercise upstream installation without contacting the network or executing the
# real installer. The downloaded stub checks arguments and writes a fake binary.
for distro in debian ubuntu; do
  ROOT="$ROOT" DISTRO_FAMILY="$distro" bash -c '
    source "$ROOT/bootstrap/lib/common.sh"
    source "$ROOT/bootstrap/lib/packages.sh"
    source "$ROOT/bootstrap/distros/$DISTRO_FAMILY.sh"
    source "$ROOT/bootstrap/modules/opencode.sh"
    DOTFILES_ROOT="$ROOT" DRY_RUN=0 CONFIG_ONLY=0
    command_exists() { return 1; }
    curl() {
      [ "$*" = "-fsSL -o $TEMP_FILE https://opencode.ai/v2/install" ] || return 1
      printf "%s\n" \
        "set -eu" \
        "[ \"\$*\" = --no-modify-path ]" \
        "mkdir -p \"\$HOME/.opencode/bin\"" \
        "touch \"\$HOME/.opencode/bin/opencode\"" \
        "chmod +x \"\$HOME/.opencode/bin/opencode\"" > "$TEMP_FILE"
    }
    module_opencode
    [ -x "$HOME/.opencode/bin/opencode" ]
    # A second invocation finds the binary even before a new shell updates PATH.
    pkg_install() { exit 91; }
    curl() { exit 92; }
    module_opencode
    # An existing V1 binary is reported and preserved, never silently migrated.
    printf "%s\n" "#!/bin/sh" "echo 1.18.32" > "$HOME/.opencode/bin/opencode"
    module_opencode
    [ "$("$HOME/.opencode/bin/opencode" --version)" = 1.18.32 ]
    rm "$HOME/.opencode/bin/opencode"
    # An installation elsewhere on PATH is reused too.
    command_exists() { [ "$1" = opencode ]; }
    opencode() { printf "opencode v2.0.18\n"; }
    module_opencode
  ' > "$OUT" 2>&1
  grep -Fxq 'sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y curl ca-certificates tar gzip' "$MOCK_LOG" || fail 'OpenCode upstream dependencies missing'
  contains 'OpenCode already installed'
  contains 'Existing OpenCode V1 is retained'
  [ -z "$(ls -A "$TMPDIR")" ] || fail 'OpenCode installer leaked temp'
  : > "$MOCK_LOG"
done
printf 'ok: Debian/Ubuntu upstream installer arguments, dependencies, reuse and cleanup\n'

# Exercise Antigravity CLI installation with mocked manifest, SHA-512 check,
# tar.gz extraction, checksum rejection, and existing-binary reuse.
for distro in arch debian ubuntu; do
  agy_home="$SANDBOX/agy-home-$distro"
  agy_stage="$SANDBOX/agy-stage-$distro"
  mkdir -p "$agy_home" "$agy_stage"
  printf 'keep-zshrc\n' > "$agy_home/.zshrc"
  HOME="$agy_home" STAGE="$agy_stage" ROOT="$ROOT" DISTRO_FAMILY="$distro" bash -c '
    source "$ROOT/bootstrap/lib/common.sh"
    source "$ROOT/bootstrap/lib/packages.sh"
    source "$ROOT/bootstrap/distros/$DISTRO_FAMILY.sh"
    source "$ROOT/bootstrap/lib/antigravity.sh"
    source "$ROOT/bootstrap/modules/antigravity.sh"
    DOTFILES_ROOT="$ROOT" DRY_RUN=0 CONFIG_ONLY=0
    ANTIGRAVITY_DOWNLOAD_BASE_URL="https://example.invalid"

    # Config-only must not install anything.
    CONFIG_ONLY=1 module_antigravity
    [ ! -e "$HOME/.local/bin/agy" ]
    CONFIG_ONLY=0

    # Build a fake antigravity tar.gz payload and compute its real SHA-512.
    printf "#!/bin/sh\necho agy 1.9.9\n" > "$STAGE/antigravity"
    chmod +x "$STAGE/antigravity"
    tar -czf "$STAGE/agy.tar.gz" -C "$STAGE" antigravity
    good_sha="$(sha512sum "$STAGE/agy.tar.gz" | awk "{print \$1}")"
    platform="$(antigravity_platform)"

    command_exists() {
      case "$1" in
        agy) return 1 ;;
        *) command -v "$1" >/dev/null 2>&1 ;;
      esac
    }

    # Checksum mismatch must fail without installing or leaking temp files.
    curl() {
      if [ "$1" = -fsSL ] && [ "$2" = "https://example.invalid/manifests/${platform}.json" ]; then
        printf "{\"version\":\"1.9.9\",\"url\":\"https://example.invalid/agy.tar.gz\",\"sha512\":\"0000bad\"}\n"
      elif [ "$1" = -fsSL ] && [ "$2" = -o ] && [ "$4" = "https://example.invalid/agy.tar.gz" ]; then
        cp "$STAGE/agy.tar.gz" "$3"
      else
        return 1
      fi
    }
    if module_antigravity; then exit 90; fi
    [ ! -e "$HOME/.local/bin/agy" ]

    # Valid manifest + SHA-512 installs executable ~/.local/bin/agy without touching ~/.zshrc or ~/.gemini.
    curl() {
      if [ "$1" = -fsSL ] && [ "$2" = "https://example.invalid/manifests/${platform}.json" ]; then
        printf "{\"version\":\"1.9.9\",\"url\":\"https://example.invalid/agy.tar.gz\",\"sha512\":\"%s\"}\n" "$good_sha"
      elif [ "$1" = -fsSL ] && [ "$2" = -o ] && [ "$4" = "https://example.invalid/agy.tar.gz" ]; then
        cp "$STAGE/agy.tar.gz" "$3"
      else
        return 1
      fi
    }
    module_antigravity
    [ -x "$HOME/.local/bin/agy" ]
    [ "$("$HOME/.local/bin/agy" --version)" = "agy 1.9.9" ]
    [ "$(<"$HOME/.zshrc")" = "keep-zshrc" ]
    [ ! -e "$HOME/.gemini" ]

    # Second run reuses existing ~/.local/bin/agy without package installs or network calls.
    pkg_install() { exit 91; }
    curl() { exit 92; }
    module_antigravity

    rm -f "$HOME/.local/bin/agy"

    # Existing agy on PATH is reused too.
    command_exists() { [ "$1" = agy ]; }
    module_antigravity
  ' > "$OUT" 2>&1
  if [ "$distro" = arch ]; then
    grep -Fxq 'sudo pacman -S --noconfirm --needed curl ca-certificates tar gzip' "$MOCK_LOG" || fail 'Antigravity Arch dependencies missing'
  else
    grep -Fxq 'sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y curl ca-certificates tar gzip' "$MOCK_LOG" || fail 'Antigravity apt dependencies missing'
  fi
  contains 'SHA-512 mismatch'
  contains 'Antigravity CLI already installed'
  [ -z "$(ls -A "$TMPDIR")" ] || fail 'Antigravity installer leaked temp'
  : > "$MOCK_LOG"
done
printf 'ok: Antigravity CLI manifest verification, extraction, reuse and cleanup\n'

DOCKER_HOST=ssh://remote install --distro arch --only docker --dry-run --enable-docker-prune
contains 'Skipping local engine, group and prune setup'
no_commands
if grep -Eq 'usermod|pacman|ensure user crontab' "$OUT"; then fail 'remote engine altered'; fi
printf 'ok: remote Docker skips local system setup\n'

install --distro arch --only docker
grep -Fxq 'sudo pacman -S --noconfirm --needed docker docker-compose docker-buildx' "$MOCK_LOG" || fail 'existing CLI skipped engine components'
grep -Fxq 'sudo usermod -aG docker tester' "$MOCK_LOG" || fail 'wrong Docker group target'
if grep -q crontab "$MOCK_LOG"; then fail 'prune was not opt-in'; fi
: > "$MOCK_LOG"
ROOT="$ROOT" bash -c '
  source "$ROOT/bootstrap/lib/common.sh"
  source "$ROOT/bootstrap/modules/docker.sh"
  distro_install_docker() { :; }
  docker_uses_local_engine() { return 0; }
  # Simulate running systemd independently of the test host.
  [() {
    if [[ "$*" == "-d /run/systemd/system ]" ]]; then return 0; fi
    builtin [ "$@"
  }
  TARGET_USER=tester DRY_RUN=1
  module_docker
' > "$OUT" 2>&1
contains 'systemctl enable --now docker.service'
contains 'Docker prune cron disabled by default'
printf 'ok: existing Docker CLI still ensures components, local group, systemd and opt-in prune\n'

ROOT="$ROOT" CRON_WRITES="$SANDBOX/cron-writes" CRON_INSTALLED="$SANDBOX/cron-installed" bash -c '
  source "$ROOT/bootstrap/lib/common.sh"
  source "$ROOT/bootstrap/modules/docker.sh"
  TARGET_USER=tester DRY_RUN=0
  entry="0 3 * * * /usr/bin/docker system prune -f"
  : > "$CRON_WRITES"

  crontab() {
    if [ "$1" = -l ]; then
      [ "${LC_ALL:-}" = C ] || return 90
      case "$CRON_READ" in
        absent) printf "no crontab for tester\n" >&2; return 1 ;;
        failed) printf "permission denied\n" >&2; return 2 ;;
        present)
          if [ "${CRON_NO_NEWLINE:-0}" = 1 ]; then
            printf "%s" "$CRON_CONTENT"
          else
            printf "%s\n" "$CRON_CONTENT"
          fi ;;
        *) return 91 ;;
      esac
      return 0
    fi
    printf "write\n" >> "$CRON_WRITES"
    [ "${CRON_WRITE_FAIL:-0}" = 0 ] || return 7
    cp "$1" "$CRON_INSTALLED"
  }

  CRON_READ=absent setup_docker_prune_cron
  [ "$(grep -c ^write "$CRON_WRITES")" = 1 ]
  grep -Fxq -- "$entry" "$CRON_INSTALLED"

  CRON_READ=present CRON_CONTENT="15 4 * * * /usr/bin/backup" setup_docker_prune_cron
  grep -Fxq -- "15 4 * * * /usr/bin/backup" "$CRON_INSTALLED"
  grep -Fxq -- "$entry" "$CRON_INSTALLED"

  CRON_READ=present CRON_CONTENT="45 1 * * * /usr/bin/no-final-newline" CRON_NO_NEWLINE=1 setup_docker_prune_cron
  grep -Fxq -- "45 1 * * * /usr/bin/no-final-newline" "$CRON_INSTALLED"
  grep -Fxq -- "$entry" "$CRON_INSTALLED"

  before="$(grep -c ^write "$CRON_WRITES")"
  CRON_READ=present CRON_CONTENT="$entry" setup_docker_prune_cron
  [ "$(grep -c ^write "$CRON_WRITES")" = "$before" ]

  CRON_READ=present CRON_CONTENT="# $entry" setup_docker_prune_cron
  [ "$(grep -c ^write "$CRON_WRITES")" = $((before + 1)) ]

  before="$(grep -c ^write "$CRON_WRITES")"
  CRON_READ=present CRON_CONTENT="$entry && echo misleading-substring" setup_docker_prune_cron
  [ "$(grep -c ^write "$CRON_WRITES")" = $((before + 1)) ]

  before="$(grep -c ^write "$CRON_WRITES")"
  if CRON_READ=failed setup_docker_prune_cron; then exit 92; fi
  [ "$(grep -c ^write "$CRON_WRITES")" = "$before" ]

  CRON_READ=present CRON_CONTENT="30 2 * * * /usr/bin/retain" CRON_WRITE_FAIL=1
  if setup_docker_prune_cron; then exit 93; fi
' > "$OUT" 2>&1
contains 'refusing to replace it: permission denied'
printf 'ok: prune cron distinguishes absence and failures, matches exact active jobs, and preserves entries\n'

# A failed network download must still clean the registered installer file.
if ROOT="$ROOT" bash -c '
  source "$ROOT/bootstrap/lib/common.sh"
  make_temp
  [ -f "$TEMP_FILE" ]
  curl --fail https://example.invalid
' > "$OUT" 2>&1; then fail 'mock network unexpectedly succeeded'; fi
[ -z "$(ls -A "$TMPDIR")" ] || fail 'failed install leaked a temporary file'
printf 'ok: EXIT cleanup after failure\n'

if ROOT="$ROOT" bash -c '
  source "$ROOT/bootstrap/lib/common.sh"
  make_temp
  kill -TERM "$$"
' > "$OUT" 2>&1; then fail 'TERM unexpectedly succeeded'; fi
[ -z "$(ls -A "$TMPDIR")" ] || fail 'TERM leaked a temporary file'
printf 'ok: cleanup after TERM\n'

# Exercise missing binaries without relying on what the test host has installed.
ROOT="$ROOT" bash -c '
  source "$ROOT/bootstrap/lib/common.sh"
  source "$ROOT/bootstrap/lib/packages.sh"
  source "$ROOT/bootstrap/modules/zsh.sh"
  source "$ROOT/bootstrap/modules/starship.sh"
  source "$ROOT/bootstrap/distros/debian.sh"
  source "$ROOT/bootstrap/modules/opencode.sh"
  source "$ROOT/bootstrap/modules/antigravity.sh"
  command_exists() { return 1; }
  DRY_RUN=1 CONFIG_ONLY=0 DISTRO_FAMILY=debian TARGET_USER=tester TARGET_SHELL=/bin/bash
  DOTFILES_ROOT="$ROOT"
  module_zsh
  module_starship
  module_opencode
  module_antigravity
' > "$OUT" 2>&1
contains 'apt-get install -y zsh git curl ca-certificates'
contains 'apt-get install -y curl ca-certificates'
contains 'sudo sh'
contains 'https://opencode.ai/v2/install'
contains '--no-modify-path'
contains 'verify SHA-512 from manifest and install agy'
[ -z "$(ls -A "$TMPDIR")" ] || fail 'missing-binary dry-run leaked temp'
printf 'ok: dry-run works with missing zsh/starship/opencode/antigravity/curl binaries\n'
printf 'All bootstrap checks passed.\n'
