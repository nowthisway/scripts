#!/bin/bash

# ==========================================
# IPv6 批量配置脚本 for Debian 12
# 功能：批量添加持久化 IPv6 地址
# 特点：自动检测环境，支持 systemd-networkd/ifupdown
# 作者：https://github.com/nowthisway/scripts/
# ==========================================

set -e

# 颜色定义
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# 全局变量
NETWORK_MANAGER=""
INTERFACE=""
IPV6_PREFIX=""
IP_COUNT=0
IPV6_ADDRESSES=()

# 日志函数
log_info() {
    echo -e "${GREEN}[INFO]${NC} $1"
}
log_warn() {
    echo -e "${YELLOW}[WARN]${NC} $1"
}
log_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

# 检查 root 权限
check_root() {
    if [[ $EUID -ne 0 ]]; then
        log_error "此脚本必须使用 root 权限运行！"
        exit 1
    fi
}

# 检测网络管理方式
detect_network_manager() {
    if systemctl is-active --quiet systemd-networkd; then
        echo "systemd"
    elif [ -f /etc/network/interfaces ] || [ -n "$(ls -A /etc/network/interfaces.d/ 2>/dev/null)" ]; then
        echo "ifupdown"
    else
        log_error "无法检测到网络管理方式！"
        exit 1
    fi
}

# 尝试启用 systemd-networkd
enable_systemd_networkd() {
    log_info "正在启用 systemd-networkd..."
    systemctl enable --now systemd-networkd 2>/dev/null && return 0
    log_warn "启用 systemd-networkd 失败，回退到 ifupdown"
    return 1
}

# 检测并选择网卡
select_interface() {
    local interfaces=$(ip -o link show | awk -F': ' '{print $2}' | grep -v lo)
    if [[ -z "$interfaces" ]]; then
        log_error "未找到可用网卡！"
        exit 1
    fi

    echo -e "${BLUE}可用的网络接口：${NC}"
    PS3="请选择要配置 IPv6 的网卡 (1-${#interfaces[@]}): "
    select interface in $interfaces; do
        [[ -n "$interface" ]] && break
    done
    log_info "已选择接口: $interface"
}

# 正确的IPv6前缀验证函数
validate_ipv6_prefix() {
    if ! [[ "$1" =~ ^(([0-9a-fA-F]{1,4}:){1,7}[0-9a-fA-F]{0,4}|:)(/[0-9]{1,3})?$ ]]; then
        return 1
    fi
    [[ "$1" == */64 ]]
}

# 改进的地址生成函数
generate_ipv6_addresses() {
    local base=$(echo "$IPV6_PREFIX" | cut -d'/' -f1)
    # 确保基础地址以::结尾
    [[ "$base" != *:: ]] && base="${base%:}::"
    
    for ((i=1; i<=$IP_COUNT; i++)); do
        printf "%s%x/64\n" "$base" $i
    done
}

# 配置 systemd-networkd
configure_systemd() {
    local conf_file="/etc/systemd/network/10-${INTERFACE}.network"
    log_info "正在配置 systemd-networkd: $conf_file"

    cat > "$conf_file" <<EOF
[Match]
Name=$INTERFACE

[Network]
DHCP=no
IPv6AcceptRA=no
DNS=2001:4860:4860::8888
DNS=2001:4860:4860::8844

EOF

    for addr in "${IPV6_ADDRESSES[@]}"; do
        echo "Address=$addr" >> "$conf_file"
    done

    systemctl restart systemd-networkd
    log_info "systemd-networkd 配置完成！"
}

# 配置 ifupdown
configure_ifupdown() {
    local conf_file="/etc/network/interfaces.d/${INTERFACE}-ipv6"
    log_info "正在配置 ifupdown: $conf_file"

    cat > "$conf_file" <<EOF
auto $INTERFACE
iface $INTERFACE inet6 static
    address ${IPV6_ADDRESSES[0]}
    netmask 64
EOF

    for ((i=1; i<${#IPV6_ADDRESSES[@]}; i++)); do
        echo "    up ip -6 addr add ${IPV6_ADDRESSES[$i]} dev $INTERFACE" >> "$conf_file"
        echo "    down ip -6 addr del ${IPV6_ADDRESSES[$i]} dev $INTERFACE" >> "$conf_file"
    done

    # 应用配置
    ifdown $INTERFACE 2>/dev/null || true
    ifup $INTERFACE
    log_info "ifupdown 配置完成！"
}

# 配置 DNS
configure_dns() {
    log_info "配置 IPv6 DNS 服务器..."
    sed -i '/nameserver 2001:4860/d' /etc/resolv.conf
    echo -e "nameserver 2001:4860:4860::8888\nnameserver 2001:4860:4860::8844" >> /etc/resolv.conf
}

# 应用配置
apply_configuration() {
    case "$NETWORK_MANAGER" in
        systemd) configure_systemd ;;
        ifupdown) configure_ifupdown ;;
    esac
    configure_dns

    # 立即添加 IP（临时生效）
    for addr in "${IPV6_ADDRESSES[@]}"; do
        ip -6 addr add "$addr" dev "$INTERFACE" 2>/dev/null || true
    done
}

# 主函数
main() {
    clear
    echo -e "${BLUE}=== Debian 12 IPv6 批量配置工具 ===${NC}"
    check_root

    # 检测网络管理方式
    NETWORK_MANAGER=$(detect_network_manager)
    [[ "$NETWORK_MANAGER" == "ifupdown" ]] && {
        read -p "是否启用 systemd-networkd (推荐)? [Y/n] " yn
        [[ "$yn" =~ ^[Nn]$ ]] || {
            enable_systemd_networkd && NETWORK_MANAGER="systemd"
        }
    }

    # 选择网卡
    select_interface

    # 输入 IPv6 前缀
    while :; do
        read -p "请输入 IPv6/64 前缀 (例如 2001:db8::/64): " IPV6_PREFIX
        validate_ipv6_prefix "$IPV6_PREFIX" && break
        log_error "格式错误！请使用 'xxxx:xxxx::/64' 格式"
    done

    # 输入 IP 数量
    while :; do
        read -p "要配置的 IPv6 地址数量 (1-100): " IP_COUNT
        [[ "$IP_COUNT" =~ ^[1-9][0-9]?$|^100$ ]] && break
        log_error "请输入 1-100 之间的数字！"
    done

    # 生成地址
    mapfile -t IPV6_ADDRESSES < <(generate_ipv6_addresses)
    echo -e "${BLUE}\n将配置以下 IPv6 地址：${NC}"
    printf "  %s\n" "${IPV6_ADDRESSES[@]}"

    # 确认
    read -p "确认配置？ [Y/n] " yn
    [[ "$yn" =~ ^[Nn]$ ]] && exit

    # 执行配置
    apply_configuration

    # 验证
    echo -e "${GREEN}\n配置成功！当前 IPv6 地址：${NC}"
    ip -6 addr show dev "$INTERFACE" | grep inet6
    echo -e "${GREEN}DNS 已设置为 Google IPv6 DNS${NC}"
}

main "$@"
