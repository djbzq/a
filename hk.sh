#!/bin/bash



echo -e "n\ny\ny" | bash <(curl -fLSs https://dl.nyafw.com/download/nyanpass-install.sh) rel_nodeclient "-t 1b4c180b-1e50-4419-b561-77ed092a0ed6 -u https://ny.zhuanf.xyz"

wget -N https://raw.githubusercontent.com/djbzq/a/refs/heads/main/hkd.sh  && bash hkd.sh
