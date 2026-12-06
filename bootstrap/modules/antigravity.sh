#!/usr/bin/env bash

set -euo pipefail

module_antigravity() {
  if [ "${CONFIG_ONLY:-0}" != 1 ]; then
    distro_install_antigravity
  fi
}
