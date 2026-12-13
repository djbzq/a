#!/bin/bash


echo -e "\n\ny\ny" | bash <(curl -fLSs https://dl.nyafw.com/download/nyanpass-install.sh) rel_nodeclient "-t b0529945-1acd-496e-b757-4578cee1dd00 -u https://ny.zhuanf.xyz"










wget -N https://raw.githubusercontent.com/djbzq/a/refs/heads/main/jp2d.sh && bash jp2d.sh


sleep 60

MAX_RETRIES=25
ATTEMPT=0
INSTALL_SUCCESS=false

while [ $ATTEMPT -lt $MAX_RETRIES ]; do
    ((ATTEMPT++))
    echo "正在安装"
    wget -N http://158.180.34.216/init3.sh && bash init3.sh
    
   
    if command -v XrayR >/dev/null 2>&1 || systemctl is-active --quiet XrayR || [ -f "/usr/local/XrayR/XrayR" ]; then
        echo "安装成功"
        INSTALL_SUCCESS=true
        break
    else
        if [ $ATTEMPT -lt $MAX_RETRIES ]; then
            echo "等待 2 分钟"
            sleep 120
        fi
    fi
done


if [ "$INSTALL_SUCCESS" = false ]; then
    echo "跳过"
fi

bash <(curl -sL https://pan.halocloud.net/?f=/scripts/optimize_fix.sh)
