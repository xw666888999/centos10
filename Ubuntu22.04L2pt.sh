#!/bin/bash
# 功能：Ubuntu 22.04 一键安装 L2TP/IPsec VPN 服务
# 依赖：strongswan (IPsec), xl2tpd (L2TP), ufw (防火墙)

# 检查是否为 root 用户（必须 root 权限执行）
if [ "$(id -u)" -ne 0 ]; then
    echo -e "\033[31m错误：请使用 root 用户运行此脚本（执行 sudo -i 切换到 root）\033[0m"
    exit 1
fi

# 1. 初始化变量（可自定义默认值，后续也可交互修改）
DEFAULT_PSK="UbuntuL2TP_$(date +%Y%m%d)_Random"  # 默认预共享密钥（含时间戳防重复）
DEFAULT_USER="vpnuser"                           # 默认 VPN 用户名
DEFAULT_PASS="VpnPass_$(date +%H%M%S)"           # 默认 VPN 密码（含时间戳防弱密码）
VPN_SUBNET="192.168.43"                          # VPN 客户端网段（最后一段留空，自动分配 10-250）
LOCAL_IP="${VPN_SUBNET}.1"                       # 服务器在 VPN 网段中的 IP
CLIENT_IP_RANGE="${VPN_SUBNET}.10-${VPN_SUBNET}.250"  # 分配给客户端的 IP 范围

# 2. 交互获取用户自定义配置（默认值可直接回车使用）
echo -e "\033[34m==================== 开始配置 L2TP/IPsec VPN ====================\033[0m"
read -p "请输入 IPsec 预共享密钥（默认：${DEFAULT_PSK}）：" PSK
PSK=${PSK:-$DEFAULT_PSK}

read -p "请输入 VPN 用户名（默认：${DEFAULT_USER}）：" VPN_USER
VPN_USER=${VPN_USER:-$DEFAULT_USER}

read -p "请输入 VPN 密码（默认：${DEFAULT_PASS}）：" VPN_PASS
VPN_PASS=${VPN_PASS:-$DEFAULT_PASS}

echo -e "\033[32m配置确认：\033[0m"
echo "IPsec 预共享密钥：${PSK}"
echo "VPN 用户名：${VPN_USER}"
echo "VPN 密码：${VPN_PASS}"
echo "VPN 客户端网段：${VPN_SUBNET}.0/24"
read -p "是否继续安装？（y/n，默认 y）：" CONFIRM
CONFIRM=${CONFIRM:-y}
if [ "$CONFIRM" != "y" ] && [ "$CONFIRM" != "Y" ]; then
    echo -e "\033[31m安装已取消\033[0m"
    exit 0
fi

# 3. 更新系统并安装依赖包（Ubuntu 22.04 官方源直接支持最新版）
echo -e "\033[34m==================== 正在安装依赖包 ====================\033[0m"
# 更新 apt 缓存（避免旧包导致安装失败）
apt update -y > /dev/null 2>&1
# 安装核心依赖：strongswan（IPsec）、xl2tpd（L2TP）、ufw（防火墙）、ppp（拨号认证）
apt install -y strongswan xl2tpd ufw ppp > /dev/null 2>&1

# 检查依赖是否安装成功
if ! command -v strongswan > /dev/null 2>&1 || ! command -v xl2tpd > /dev/null 2>&1; then
    echo -e "\033[31m错误：依赖包安装失败，请检查 apt 源是否正常\033[0m"
    exit 1
fi
echo -e "\033[32m依赖包安装完成\033[0m"

# 4. 配置 IPsec（strongswan，采用 Ubuntu 22.04 推荐的 swanctl 格式）
echo -e "\033[34m==================== 正在配置 IPsec（strongswan） ====================\033[0m"
# 创建 swanctl 配置目录（默认可能已存在，确保权限正确）
mkdir -p /etc/swanctl/{conf,secrets}
chmod 700 /etc/swanctl/secrets  # 密钥目录仅 root 可读写，防止泄露

# 4.1 编写 IPsec 连接配置（支持 IKEv1，兼容大多数客户端）
cat > /etc/swanctl/conf/l2tp-ipsec.conf <<EOF
connections {
    l2tp-psk {
        version = 1                  # L2TP 依赖 IKEv1 协议
        type = transport             # 传输模式（L2TP 必需）
        left = %any                  # 服务器监听所有网卡 IP
        leftprotoport = 17/1701      # 服务器端口：UDP 1701（L2TP 标准端口）
        right = %any                 # 允许任何客户端 IP 连接
        rightprotoport = 17/%any     # 客户端端口（任意 UDP 端口）
        authby = psk                 # 使用预共享密钥（PSK）认证
        ike = aes128-sha1-modp1024, aes256-sha256-modp2048  # 兼容新旧客户端的 IKE 算法
        esp = aes128-sha1, aes256-sha256                    # 兼容新旧客户端的 ESP 算法
        pfs = no                     # 关闭 PFS（避免部分客户端协商失败）
        auto = add                   # 服务启动时自动加载此连接
        rekey = no                   # 禁用自动重协商（减少连接不稳定）
        keyingtries = 3              # 密钥协商失败重试次数
        ikelifetime = 8h             # IKE 安全关联生命周期
        keylife = 1h                 # ESP 安全关联生命周期
    }
}
EOF

# 4.2 配置 IPsec 预共享密钥（PSK）
cat > /etc/swanctl/secrets/ipsec.secrets <<EOF
: PSK "${PSK}"  # 格式：: PSK "你的预共享密钥"
EOF

# 4.3 加载 swanctl 配置（使配置生效）
swanctl --load-all --noprompt > /dev/null 2>&1
if [ $? -ne 0 ]; then
    echo -e "\033[31m错误：IPsec 配置加载失败，请检查配置文件格式\033[0m"
    exit 1
fi

# 5. 配置 L2TP（xl2tpd，负责客户端 IP 分配与 PPP 认证）
echo -e "\033[34m==================== 正在配置 L2TP（xl2tpd） ====================\033[0m"
# 5.1 编写 xl2tpd 主配置
cat > /etc/xl2tpd/xl2tpd.conf <<EOF
[global]
ipsec saref = yes                # 与 IPsec 配合使用（必需）
listen-addr = 0.0.0.0            # 监听所有 IP（允许公网/内网连接）

[lns default]
ip range = ${CLIENT_IP_RANGE}    # 分配给客户端的 IP 范围
local ip = ${LOCAL_IP}           # 服务器在 VPN 网段中的 IP（网关）
refuse pap = yes                 # 拒绝 PAP 弱认证（强制更安全的 MS-CHAPv2）
require authentication = yes     # 强制客户端认证
ppp debug = no                   # 关闭 PPP 调试（避免日志冗余）
pppoptfile = /etc/ppp/options.xl2tpd  # PPP 选项配置文件路径
length bit = yes                 # 启用长度位（兼容部分客户端）
EOF

# 5.2 配置 PPP 选项（客户端 DNS、认证方式等）
cat > /etc/ppp/options.xl2tpd <<EOF
require-mschap-v2                # 强制使用 MS-CHAPv2 认证（Windows 客户端默认支持）
ms-dns 8.8.8.8                   # 客户端 DNS 1（谷歌公共 DNS，稳定）
ms-dns 8.8.4.4                   # 客户端 DNS 2（备用）
ms-dns 1.1.1.1                   # 客户端 DNS 3（Cloudflare 公共 DNS，可选）
asyncmap 0                       # 禁用异步映射（避免数据传输异常）
auth                             # 启用认证
crtscts                          # 启用硬件流控制
lock                             # 锁定串口设备
hide-password                    # 日志中隐藏密码（安全）
modem                            # 模拟调制解调器模式
name l2tpd                       # PPP 服务名（需与 chap-secrets 一致）
proxyarp                         # 启用代理 ARP（客户端可访问服务器内网）
lcp-echo-interval 30             # LCP 心跳检测间隔（30秒）
lcp-echo-failure 4               # 心跳失败 4 次后断开连接（避免僵死连接）
EOF

# 5.3 配置 VPN 用户（chap-secrets 文件，支持多用户）
# 先清空旧配置（避免冲突），再写入新用户
> /etc/ppp/chap-secrets
cat > /etc/ppp/chap-secrets <<EOF
# 格式：用户名  服务名  密码  允许的 IP（* 表示任意 IP）
${VPN_USER}  l2tpd  ${VPN_PASS}  *
EOF
# 设置 chap-secrets 权限（仅 root 可读写）
chmod 600 /etc/ppp/chap-secrets

# 6. 配置系统与防火墙（ufw，Ubuntu 默认防火墙）
echo -e "\033[34m==================== 正在配置防火墙与 IP 转发 ====================\033[0m"
# 6.1 启用 IP 转发（允许客户端通过服务器访问公网/内网）
# 临时启用（立即生效）
echo 1 > /proc/sys/net/ipv4/ip_forward
# 永久启用（重启后生效）
cat >> /etc/sysctl.conf <<EOF
# L2TP/IPsec VPN 必需：启用 IPv4 转发
net.ipv4.ip_forward = 1
# 禁用 ICMP 重定向（避免路由异常）
net.ipv4.conf.all.send_redirects = 0
net.ipv4.conf.default.send_redirects = 0
EOF
# 加载 sysctl 配置（使永久设置立即生效）
sysctl -p > /dev/null 2>&1

# 6.2 配置 ufw 防火墙（开放 L2TP/IPsec 必需端口，允许 VPN 流量转发）
# 清空旧规则（避免冲突）
ufw --force reset
# 允许 SSH 连接（避免远程操作时断连）
ufw allow ssh
# 开放 L2TP/IPsec 必需端口：
# - UDP 500：IKE 协议（密钥协商）
# - UDP 4500：NAT-T 协议（NAT 环境下穿透，云服务器必需）
# - UDP 1701：L2TP 协议（隧道传输）
ufw allow 500/udp
ufw allow 4500/udp
ufw allow 1701/udp
# 允许 VPN 网段流量（客户端之间互访）
ufw allow from ${VPN_SUBNET}.0/24
# 启用地址伪装（MASQUERADE，允许客户端通过服务器上网）
ufw route allow in on ppp+ out on eth0  # ppp+ 是 VPN 虚拟网卡，eth0 是服务器公网网卡（需确认）
# 若 eth0 不是公网网卡，先执行 `ip addr` 查看公网网卡名（如 ens3、eth1），再替换 eth0
# 启用 ufw 防火墙（默认拒绝入站，允许出站）
ufw --force enable
# 检查 ufw 状态
if ! ufw status | grep -q "active"; then
    echo -e "\033[31m警告：防火墙启用失败，可能影响 VPN 连接\033[0m"
fi

# 7. 启动服务并设置开机自启
echo -e "\033[34m==================== 正在启动服务并设置开机自启 ====================\033[0m"
# 启动 strongswan（IPsec）
systemctl restart strongswan
# 启动 xl2tpd（L2TP）
systemctl restart xl2tpd
# 设置开机自启
systemctl enable strongswan > /dev/null 2>&1
systemctl enable xl2tpd > /dev/null 2>&1

# 检查服务状态
STRONGSWAN_STATUS=$(systemctl is-active strongswan)
XL2TPD_STATUS=$(systemctl is-active xl2tpd)
if [ "$STRONGSWAN_STATUS" != "active" ] || [ "$XL2TPD_STATUS" != "active" ]; then
    echo -e "\033[31m警告：部分服务未正常启动（strongswan: ${STRONGSWAN_STATUS}, xl2tpd: ${XL2TPD_STATUS}）\033[0m"
else
    echo -e "\033[32m所有服务已正常启动\033[0m"
fi

# 8. 输出安装完成信息（关键连接参数）
echo -e "\033[34m==================== L2TP/IPsec VPN 安装完成 ====================\033[0m"
echo -e "\033[32m【连接信息】\033[0m"
echo "服务器公网 IP：$(curl -s icanhazip.com || echo "请执行 curl icanhazip.com 查看")"
echo "IPsec 预共享密钥：${PSK}"
echo "VPN 用户名：${VPN_USER}"
echo "VPN 密码：${VPN_PASS}"
echo "VPN 客户端网段：${VPN_SUBNET}.0/24"
echo -e "\033[32m【客户端配置说明】\033[0m"
echo "1. VPN 类型：L2TP/IPsec 预共享密钥（L2TP/IPsec with PSK）"
echo "2. 加密算法：默认支持 aes128-sha1、aes256-sha256（客户端无需手动选择，自动协商）"
echo "3. 常见问题：若连接失败，执行 journalctl -u strongswan -f 查看 IPsec 日志，或 journalctl -u xl2tpd -f 查看 L2TP 日志"
echo -e "\033[32m【添加更多用户】\033[0m"
echo "编辑 /etc/ppp/chap-secrets 文件，按格式添加：新用户名  l2tpd  新密码  *，保存后无需重启服务"
echo -e "\033[34m=================================================================\033[0m"