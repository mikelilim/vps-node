#!/usr/bin/env bash
# vps-node: Xray VLESS + REALITY + Vision node in Docker, with Cloudflare WARP routing.
#
# Google / YouTube / Antigravity leave through WARP over IPv6: many cloud IPs (and WARP's
# IPv4 egress) are geolocated to China by Google, which hides Gemini / Antigravity features.
#
# usage: bash install.sh [install|info|update|uninstall]
# env:   NODE_PORT=443 NODE_SNI=www.cloudflare.com NODE_NAME=<client name> NODE_WARP=y NODE_BBR=y
set -euo pipefail

readonly IMAGE="teddysun/xray"
readonly CONTAINER="xray-reality"
readonly DIR="/etc/xray"
readonly CONFIG="$DIR/config.json"
readonly STATE="$DIR/node.env"
readonly INFO="$DIR/client-info.txt"
readonly WARP_API="https://api.cloudflareclient.com/v0a2158/reg"

log() { printf '\033[32m[vps-node]\033[0m %s\n' "$*"; }
warn() { printf '\033[33m[vps-node]\033[0m %s\n' "$*" >&2; }
die() {
    printf '\033[31m[vps-node]\033[0m %s\n' "$*" >&2
    exit 1
}

xray_cli() { docker run --rm "$IMAGE" xray "$@"; }

# Reads "Key: value" lines printed by `xray x25519` / `xray wg` (older builds say "Public key",
# newer ones "Password (PublicKey)").
kv() { awk -F': *' -v k="$1" 'tolower($1) ~ k { print $2; exit }'; }

public_ip() {
    curl -fsS4 --max-time 8 https://api.ipify.org || curl -fsS4 --max-time 8 https://ifconfig.me
}

load_state() {
    PORT=443 SNI=www.cloudflare.com NAME="" WARP=y
    UUID="" PRIVATE_KEY="" PUBLIC_KEY="" SHORT_ID=""
    WARP_PRIVATE_KEY="" WARP_PEER_KEY="" WARP_V4="" WARP_V6="" WARP_RESERVED=""
    if [[ -f $STATE ]]; then
        # shellcheck disable=SC1090
        . "$STATE"
    fi
    PORT=${NODE_PORT:-$PORT} SNI=${NODE_SNI:-$SNI} NAME=${NODE_NAME:-$NAME} WARP=${NODE_WARP:-$WARP}
    BBR=${NODE_BBR:-y}
}

save_state() {
    (
        umask 077
        cat >"$STATE" <<EOF
PORT='$PORT'
SNI='$SNI'
NAME='$NAME'
WARP='$WARP'
UUID='$UUID'
PRIVATE_KEY='$PRIVATE_KEY'
PUBLIC_KEY='$PUBLIC_KEY'
SHORT_ID='$SHORT_ID'
WARP_PRIVATE_KEY='$WARP_PRIVATE_KEY'
WARP_PEER_KEY='$WARP_PEER_KEY'
WARP_V4='$WARP_V4'
WARP_V6='$WARP_V6'
WARP_RESERVED='$WARP_RESERVED'
EOF
    )
}

install_pkgs() {
    local missing=() c
    for c in curl openssl jq; do
        command -v "$c" >/dev/null || missing+=("$c")
    done
    [[ ${#missing[@]} -gt 0 ]] || return 0
    log "安装依赖: ${missing[*]}"
    if command -v apt-get >/dev/null; then
        DEBIAN_FRONTEND=noninteractive apt-get update -qq
        DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${missing[@]}" >/dev/null
    elif command -v dnf >/dev/null; then
        dnf install -y -q "${missing[@]}"
    elif command -v yum >/dev/null; then
        yum install -y -q "${missing[@]}"
    else
        die "不支持的系统，请先手动安装: ${missing[*]}"
    fi
}

install_docker() {
    if ! command -v docker >/dev/null; then
        log "安装 Docker ..."
        curl -fsSL https://get.docker.com | sh
    fi
    systemctl enable --now docker >/dev/null 2>&1 || true
}

check_port() {
    local listeners
    listeners=$(ss -tlnpH "sport = :$PORT" 2>/dev/null || true)
    if [[ -n $listeners && $listeners != *xray* ]]; then
        die "端口 $PORT 已被其他程序占用: $listeners"
    fi
}

check_sni() {
    if echo | timeout 10 openssl s_client -connect "$SNI:443" -servername "$SNI" -tls1_3 -alpn h2 2>/dev/null |
        grep -q 'ALPN protocol: h2'; then
        log "伪装站 $SNI 支持 TLS 1.3 + h2"
    else
        warn "伪装站 $SNI 未通过 TLS 1.3 + h2 检测，建议换一个（NODE_SNI=...）"
    fi
}

create_keys() {
    if [[ -n $UUID && -n $PRIVATE_KEY && -n $PUBLIC_KEY && -n $SHORT_ID ]]; then
        log "沿用已有的节点密钥（客户端无需重新导入）"
        return 0
    fi
    log "生成节点密钥 ..."
    local keys
    UUID=$(xray_cli uuid)
    keys=$(xray_cli x25519)
    PRIVATE_KEY=$(kv private <<<"$keys")
    PUBLIC_KEY=$(kv 'public|password' <<<"$keys")
    SHORT_ID=$(openssl rand -hex 8)
    [[ -n $UUID && -n $PRIVATE_KEY && -n $PUBLIC_KEY ]] || die "生成节点密钥失败"
}

register_warp() {
    [[ $WARP == y ]] || return 0
    if [[ -n $WARP_PRIVATE_KEY && -n $WARP_PEER_KEY ]]; then
        log "沿用已有的 WARP 账号"
        return 0
    fi
    log "注册 Cloudflare WARP 账号 ..."
    local keys pub resp client_id
    keys=$(xray_cli wg)
    WARP_PRIVATE_KEY=$(kv private <<<"$keys")
    pub=$(kv 'public|password' <<<"$keys")
    resp=$(curl -fsS --max-time 20 -X POST "$WARP_API" \
        -H 'Content-Type: application/json' -H 'CF-Client-Version: a-6.10-2158' -H 'User-Agent: okhttp/3.12.1' \
        -d "{\"key\":\"$pub\",\"install_id\":\"\",\"fcm_token\":\"\",\"tos\":\"$(date -u +%Y-%m-%dT%H:%M:%S.000Z)\",\"model\":\"PC\",\"serial_number\":\"\",\"locale\":\"en_US\"}") || resp='{}'
    WARP_PEER_KEY=$(jq -r '.config.peers[0].public_key // empty' <<<"$resp")
    WARP_V4=$(jq -r '.config.interface.addresses.v4 // empty' <<<"$resp")
    WARP_V6=$(jq -r '.config.interface.addresses.v6 // empty' <<<"$resp")
    client_id=$(jq -r '.config.client_id // empty' <<<"$resp")
    if [[ -z $pub || -z $WARP_PEER_KEY || -z $WARP_V4 || -z $WARP_V6 ]]; then
        warn "WARP 注册失败，本次不开启 WARP 分流（Google 可能仍把本机 IP 判成中国）"
        WARP=n WARP_PRIVATE_KEY="" WARP_PEER_KEY="" WARP_V4="" WARP_V6="" WARP_RESERVED=""
        return 0
    fi
    WARP_RESERVED=""
    if [[ -n $client_id ]]; then
        WARP_RESERVED=$(base64 -d <<<"$client_id" 2>/dev/null | od -An -tu1 | xargs | tr ' ' ',')
    fi
}

validate_config() {
    local out
    out=$(docker run --rm -v "$DIR:$DIR" "$IMAGE" xray run -test -c "$1" 2>&1) && return 0
    printf '%s\n' "$out" | tail -n 3 >&2
    return 1
}

write_config() {
    # Xray picks the config format from the file extension, so the temp file must end in .json.
    local tmp="$DIR/config.new.json"
    jq -n \
        --arg uuid "$UUID" --arg priv "$PRIVATE_KEY" --arg sid "$SHORT_ID" --arg sni "$SNI" --argjson port "$PORT" \
        --arg warp "$WARP" --arg wpriv "$WARP_PRIVATE_KEY" --arg wpeer "$WARP_PEER_KEY" \
        --arg wv4 "$WARP_V4" --arg wv6 "$WARP_V6" --arg wres "$WARP_RESERVED" '
        {
          log: {loglevel: "warning"},
          inbounds: [{
            port: $port, protocol: "vless",
            settings: {clients: [{id: $uuid, flow: "xtls-rprx-vision"}], decryption: "none"},
            streamSettings: {
              network: "tcp", security: "reality",
              realitySettings: {show: false, dest: ($sni + ":443"), xver: 0, serverNames: [$sni],
                                privateKey: $priv, shortIds: [$sid]}
            },
            sniffing: {enabled: true, destOverride: ["http", "tls", "quic"]}
          }],
          outbounds: ([{protocol: "freedom", settings: {}}] + (if $warp == "y" then [
            {tag: "warp", protocol: "wireguard", targetStrategy: "ForceIPv4v6",
             streamSettings: {sockopt: {domainStrategy: "ForceIPv4"}},
             settings: ({secretKey: $wpriv, address: [($wv4 + "/32"), ($wv6 + "/128")],
                         peers: [{publicKey: $wpeer, allowedIPs: ["0.0.0.0/0", "::/0"],
                                  endpoint: "engage.cloudflareclient.com:2408"}],
                         mtu: 1280, noKernelTun: true}
                        + (if $wres != "" then {reserved: ($wres | split(",") | map(tonumber))} else {} end))},
            {tag: "warp6", protocol: "freedom", targetStrategy: "ForceIPv6v4",
             streamSettings: {sockopt: {dialerProxy: "warp"}}}
          ] else [] end)),
          routing: {rules: (if $warp == "y" then [
            {type: "field", domain: ["geosite:google", "geosite:youtube", "antigravity.google"], outboundTag: "warp6"},
            {type: "field", domain: ["geosite:category-ai-!cn", "geosite:netflix", "geosite:disney"], outboundTag: "warp"}
          ] else [] end)}
        }' >"$tmp"
    chmod 600 "$tmp"
    if ! validate_config "$tmp"; then
        rm -f "$tmp"
        die "新配置未通过 Xray 校验，已保留原配置"
    fi
    mv -f "$tmp" "$CONFIG"
}

start_container() {
    docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
    docker run -d --name "$CONTAINER" --restart always --net host \
        --log-driver json-file --log-opt max-size=10m --log-opt max-file=3 \
        -v "$DIR:$DIR" "$IMAGE" >/dev/null
    sleep 2
    if [[ $(docker inspect -f '{{.State.Status}}' "$CONTAINER" 2>/dev/null) != running ]]; then
        docker logs --tail 20 "$CONTAINER" >&2 || true
        die "Xray 容器未能正常运行"
    fi
    [[ -n $(ss -tlnH "sport = :$PORT") ]] || die "端口 $PORT 没有在监听"
}

enable_bbr() {
    [[ $BBR == y ]] || return 0
    [[ $(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null) != bbr ]] || return 0
    printf 'net.core.default_qdisc=fq\nnet.ipv4.tcp_congestion_control=bbr\n' >/etc/sysctl.d/99-vps-node-bbr.conf
    if sysctl --system >/dev/null 2>&1; then
        log "已开启 BBR"
    else
        warn "开启 BBR 失败（不影响节点使用）"
    fi
}

open_firewall() {
    if command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q 'Status: active'; then
        ufw allow "$PORT/tcp" >/dev/null && log "ufw 已放行 $PORT/tcp"
    fi
    if systemctl is-active --quiet firewalld 2>/dev/null; then
        firewall-cmd -q --permanent --add-port="$PORT/tcp" && firewall-cmd -q --reload && log "firewalld 已放行 $PORT/tcp"
    fi
    return 0
}

print_info() {
    [[ -n $UUID ]] || die "还没有安装，先运行: bash install.sh install"
    local ip name link warp_desc
    ip=$(public_ip) || die "获取公网 IP 失败"
    name=${NAME:-reality-$ip}
    link="vless://$UUID@$ip:$PORT?encryption=none&flow=xtls-rprx-vision&security=reality&sni=$SNI&fp=chrome&pbk=$PUBLIC_KEY&sid=$SHORT_ID&type=tcp#$name"
    warp_desc="未开启"
    [[ $WARP != y ]] || warp_desc="已开启（Google / YouTube / Antigravity 走 WARP IPv6，AI 服务 / Netflix / Disney+ 走 WARP IPv4）"
    (
        umask 077
        cat >"$INFO" <<EOF
================ 节点信息 ================
名称:       $name
地址:       $ip
端口:       $PORT
UUID:       $UUID
流控:       xtls-rprx-vision
SNI:        $SNI
PublicKey:  $PUBLIC_KEY
ShortId:    $SHORT_ID
WARP 分流:  $warp_desc

============ Clash / mihomo 节点 ============
（必须保留 support-x25519mlkem768，否则服务器会拒绝连接）
  - name: $name
    type: vless
    server: $ip
    port: $PORT
    uuid: $UUID
    flow: xtls-rprx-vision
    network: tcp
    tls: true
    udp: true
    client-fingerprint: chrome
    servername: $SNI
    reality-opts:
      public-key: $PUBLIC_KEY
      short-id: $SHORT_ID
      support-x25519mlkem768: true

============ Shadowrocket（小火箭）============
订阅文件里用上面的节点，但删掉 support-x25519mlkem768 这一行；
或直接导入分享链接:
$link
EOF
    )
    cat "$INFO"
}

cmd_install() {
    [[ $PORT =~ ^[0-9]+$ ]] && ((PORT >= 1 && PORT <= 65535)) || die "端口不合法: $PORT"
    [[ $WARP == y || $WARP == n ]] || die "NODE_WARP 只能是 y 或 n"
    install_pkgs
    install_docker
    log "拉取 $IMAGE ..."
    docker pull -q "$IMAGE" >/dev/null
    mkdir -p "$DIR"
    chmod 700 "$DIR"
    check_port
    check_sni
    create_keys
    register_warp
    save_state
    write_config
    start_container
    enable_bbr
    open_firewall
    log "安装完成，Xray $(docker exec "$CONTAINER" xray version 2>/dev/null | head -n1 | awk '{print $2}')"
    print_info
}

cmd_update() {
    [[ -f $CONFIG ]] || die "还没有安装"
    log "更新 $IMAGE ..."
    docker pull -q "$IMAGE" >/dev/null
    validate_config "$CONFIG" || die "新版内核不接受当前配置，未重启容器"
    start_container
    log "已更新到 Xray $(docker exec "$CONTAINER" xray version 2>/dev/null | head -n1 | awk '{print $2}')"
}

cmd_uninstall() {
    docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
    log "已删除容器 $CONTAINER。配置和密钥仍保留在 $DIR，彻底清除请手动执行: rm -rf $DIR"
}

main() {
    [[ $(id -u) -eq 0 ]] || die "请用 root 运行（先执行 sudo -i）"
    load_state
    case "${1:-install}" in
    install) cmd_install ;;
    info) print_info ;;
    update) cmd_update ;;
    uninstall) cmd_uninstall ;;
    *) die "用法: bash install.sh [install|info|update|uninstall]" ;;
    esac
}

main "$@"
