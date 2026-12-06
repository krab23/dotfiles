#!/usr/bin/env bash

set -euo pipefail

antigravity_platform() {
  local os arch
  case "$(uname -s)" in
    Darwin) os="darwin" ;;
    Linux)
      if [ "$(uname -o 2>/dev/null || true)" = "Android" ]; then
        os="android"
      else
        os="linux"
      fi
      ;;
    *)
      log_error "Unsupported operating system for Antigravity CLI: $(uname -s)"
      return 1
      ;;
  esac

  case "$(uname -m)" in
    x86_64|amd64) arch="amd64" ;;
    arm64|aarch64) arch="arm64" ;;
    *)
      log_error "Unsupported architecture for Antigravity CLI: $(uname -m)"
      return 1
      ;;
  esac

  if [ "$os" = "linux" ]; then
    if [ -f /lib/libc.musl-x86_64.so.1 ] || [ -f /lib/libc.musl-aarch64.so.1 ] ||
       (command_exists ldd && ldd /bin/ls 2>&1 | grep -q musl); then
      printf 'linux_%s_musl\n' "$arch"
    else
      printf 'linux_%s\n' "$arch"
    fi
  else
    printf '%s_%s\n' "$os" "$arch"
  fi
}

antigravity_parse_json_key() {
  local payload="$1" key="$2"
  printf '%s\n' "$payload" |
    sed -n 's/.*"'"$key"'"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' |
    head -n 1
}

antigravity_sha512() {
  local path="$1"
  if command_exists sha512sum; then
    sha512sum "$path" | awk '{print $1}'
  elif command_exists shasum; then
    shasum -a 512 "$path" | awk '{print $1}'
  else
    log_error "Neither sha512sum nor shasum is available to verify Antigravity CLI."
    return 1
  fi
}

antigravity_install_upstream() {
  [ "${CONFIG_ONLY:-0}" != 1 ] || return 0
  if command_exists agy || [ -x "$HOME/.local/bin/agy" ]; then
    log_info "Antigravity CLI already installed; skipping binary install."
    return 0
  fi

  local platform base_url manifest_url target_dir target_bin
  platform="$(antigravity_platform)"
  base_url="${ANTIGRAVITY_DOWNLOAD_BASE_URL:-https://antigravity-cli-auto-updater-974169037036.us-central1.run.app}"
  manifest_url="${base_url}/manifests/${platform}.json"
  target_dir="$HOME/.local/bin"
  target_bin="$target_dir/agy"

  log_info "Installing Antigravity CLI into $target_dir."
  if [ "${DRY_RUN:-0}" = 1 ]; then
    run_cmd curl -fsSL "$manifest_url"
    ensure_dir "$target_dir"
    printf '[dry-run] verify SHA-512 from manifest and install agy to %s\n' "$target_bin"
    return 0
  fi

  local manifest_json version url expected_sha512 payload extracted actual_sha512
  if ! manifest_json="$(curl -fsSL "$manifest_url")" || [ -z "$manifest_json" ]; then
    log_error "Failed to fetch Antigravity CLI manifest: $manifest_url"
    return 1
  fi

  version="$(antigravity_parse_json_key "$manifest_json" "version")"
  url="$(antigravity_parse_json_key "$manifest_json" "url")"
  expected_sha512="$(antigravity_parse_json_key "$manifest_json" "sha512")"
  if [ -z "$url" ] || [ -z "$expected_sha512" ]; then
    log_error "Invalid Antigravity CLI manifest from $manifest_url"
    return 1
  fi

  if [ -n "$version" ]; then
    log_info "Downloading Antigravity CLI $version ($platform)."
  fi

  make_temp
  payload="$TEMP_FILE"
  curl -fsSL -o "$payload" "$url"

  actual_sha512="$(antigravity_sha512 "$payload")"
  if [ "$actual_sha512" != "$expected_sha512" ]; then
    log_error "SHA-512 mismatch for $url"
    return 1
  fi

  ensure_dir "$target_dir"
  case "$url" in
    *.tar.gz*)
      make_temp
      extracted="$TEMP_FILE"
      if ! tar -xzf "$payload" -O antigravity > "$extracted"; then
        log_error "Failed to extract antigravity binary from $url"
        return 1
      fi
      install -m 0755 "$extracted" "$target_bin"
      ;;
    *)
      install -m 0755 "$payload" "$target_bin"
      ;;
  esac
}
