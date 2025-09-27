#!/bin/bash
# L2TP/IPsec 一键安装脚本 for CentOS10


# 检查是否为root用户
if [ "$(id -u)" != "0" ]; then
    echo "错误：请使用root用户运行此脚本" 1>&2
    exit 1
fi

# 检查操作系统版本
if [ -f /etc/redhat-release ]; then
    OS_VERSION=$(cat /etc/redhat-release | grep -oE '[0-9]+\.[0-9]+' | cut -d '.' -f1)
    echo "检测到CentOS $OS_VERSION"
else
    echo "错误：未检测到CentOS系统"
    exit 1
fi

# 安装必要的依赖
echo "正在安装依赖包..."
if [ $OS_VERSION -ge 8 ]; then
    dnf update -y
    dnf install -y epel-release
    dnf install -y strongswan xl2tpd firewalld
else
    yum update -y
    yum install -y epel-release
    yum install -y strongswan xl2tpd firewalld
fi

# 配置IPsec
echo "正在配置IPsec..."
cat > /etc/strongswan/ipsec.conf <<EOF
config setup
    uniqueids=never

conn L2TP-PSK
    authby=secret
    pfs=no
    auto=add
    keyingtries=3
    rekey=no
    ikelifetime=8h
    keylife=1h
    type=transport
    left=%any
    leftprotoport=17/1701
    right=%any
    rightprotoport=17/%any
EOF

# 设置预共享密钥
read -p "请输入IPsec预共享密钥(默认: 123456): " PSK
PSK=${PSK:-123456}

cat > /etc/strongswan/ipsec.secrets <<EOF
: PSK "$PSK"
EOF

# 配置xl2tpd
echo "正在配置xl2tpd..."
cat > /etc/xl2tpd/xl2tpd.conf <<EOF
[global]
ipsec saref = yes

[lns default]
ip range = 192.168.42.10-192.168.42.250
local ip = 192.168.42.1
refuse pap = yes
require authentication = yes
ppp debug = no
pppoptfile = /etc/ppp/options.xl2tpd
length bit = yes
EOF

# 配置PPP
cat > /etc/ppp/options.xl2tpd <<EOF
require-mschap-v2
ms-dns 8.8.8.8
ms-dns 8.8.4.4
asyncmap 0
auth
crtscts
lock
hide-password
modem
debug
name l2tpd
proxyarp
lcp-echo-interval 30
lcp-echo-failure 4
EOF

# 添加VPN用户
read -p "请输入VPN用户名(默认: vpnuser): " VPN_USER
VPN_USER=${VPN_USER:-vpnuser}

read -p "请输入VPN密码(默认: vpnpass): " VPN_PASS
VPN_PASS=${VPN_PASS:-vpnpass}

cat > /etc/ppp/chap-secrets <<EOF
$VPN_USER l2tpd $VPN_PASS *
EOF

# 配置防火墙
echo "正在配置防火墙..."
systemctl start firewalld
systemctl enable firewalld

firewall-cmd --permanent --add-service=ipsec
firewall-cmd --permanent --add-port=1701/udp
firewall-cmd --permanent --add-port=500/udp
firewall-cmd --permanent --add-port=4500/udp
firewall-cmd --permanent --add-masquerade

# 允许转发
echo "net.ipv4.ip_forward = 1" >> /etc/sysctl.conf
sysctl -p

# 重启防火墙
firewall-cmd --reload

# 启动服务并设置开机启动
echo "正在启动服务..."
systemctl start strongswan
systemctl start xl2tpd
systemctl enable strongswan
systemctl enable xl2tpd

# 显示信息
echo "=============================================="
echo "L2TP/IPsec VPN 安装完成!"
echo "服务器IP: $(curl -s http://icanhazip.com || echo "请手动查看公网IP")"
echo "IPsec预共享密钥: $PSK"
echo "VPN用户名: $VPN_USER"
echo "VPN密码: $VPN_PASS"
echo "=============================================="
    
