#!/bin/bash
# ============================================================
#  New-API 一键部署脚本 v1.0
#  适用系统: OpenCloudOS 9 / RHEL 9 / CentOS 9 / Rocky 9 / Ubuntu / Debian
#  功能: 环境预检 → 安装Docker → 部署New-API → 配置防火墙
# ============================================================

set -euo pipefail

SCRIPT_VERSION="1.0"
LOG_FILE="/var/log/new-api-deploy.log"
INSTALL_DIR="/opt/new-api"
SERVICE_NAME="new-api"
PORT=3000
DB_TYPE="sqlite"  # 可选: sqlite, mysql, postgres
SQLITE_PATH="/data/new-api.db"

# 颜色
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; NC='\033[0m'

# ─────────────────────── 日志 ───────────────────────

_log() {
    local level="$1" icon="$2" msg="$3"
    local ts; ts=$(date '+%H:%M:%S')
    local color="${NC}"
    case "$level" in
        INFO)  color="${GREEN}" ;;
        WARN)  color="${YELLOW}" ;;
        ERROR) color="${RED}" ;;
        STEP)  color="${CYAN}" ;;
    esac
    echo -e "${color}[${ts}] ${icon} ${msg}${NC}"
    echo "[${ts}] [${level}] ${msg}" >> "${LOG_FILE}" 2>/dev/null || true
}

log_info()  { _log INFO  "✓" "$1"; }
log_warn()  { _log WARN  "⚠" "$1"; }
log_error() { _log ERROR "✗" "$1"; }
log_step()  { _log STEP  "→" "$1"; }

die() { log_error "$1"; exit 1; }

cleanup() {
    local exit_code=$?
    if [ $exit_code -ne 0 ]; then
        echo ""
        log_error "部署出错 (退出码: ${exit_code})"
        log_error "详细日志: ${LOG_FILE}"
        echo -e "${YELLOW}排查: tail -50 ${LOG_FILE}${NC}"
    fi
}
trap cleanup EXIT

# ─────────────────────── 工具函数 ───────────────────────

retry() {
    local max=$1 delay=$2 desc="$3"; shift 3
    local attempt=1
    while [ $attempt -le $max ]; do
        if "$@" >> "${LOG_FILE}" 2>&1; then return 0; fi
        log_warn "${desc}: 第 ${attempt}/${max} 次失败，${delay}s 后重试..."
        sleep "$delay"; attempt=$((attempt + 1))
    done
    return 1
}

check_port() {
    ! ss -tlnp 2>/dev/null | grep -q ":${1} "
}

# ─────────────────────── 参数解析 ───────────────────────

usage() {
    echo "用法: sudo bash deploy.sh [选项]"
    echo ""
    echo "选项:"
    echo "  --port PORT          服务端口 (默认: 3000)"
    echo "  --install-dir DIR    安装目录 (默认: /opt/new-api)"
    echo "  --db-type TYPE       数据库类型: sqlite|mysql|postgres (默认: sqlite)"
    echo "  --mysql-url URL      MySQL 连接地址 (如: mysql://user:pass@host:3306/db)"
    echo "  -h, --help           显示帮助"
    exit 0
}

MYSQL_URL=""

while [[ $# -gt 0 ]]; do
    case $1 in
        --port)         PORT="$2"; shift 2 ;;
        --install-dir)  INSTALL_DIR="$2"; shift 2 ;;
        --db-type)      DB_TYPE="$2"; shift 2 ;;
        --mysql-url)    MYSQL_URL="$2"; shift 2 ;;
        -h|--help)      usage ;;
        *)              log_warn "未知参数: $1"; shift ;;
    esac
done

# ─────────────────────── 环境预检 ───────────────────────

preflight() {
    log_step "环境预检..."

    [ "$EUID" -ne 0 ] && die "请使用 root 运行"

    source /etc/os-release 2>/dev/null || die "无法检测系统"
    log_info "系统: ${PRETTY_NAME}"

    local arch; arch=$(uname -m)
    [[ "$arch" != "x86_64" && "$arch" != "aarch64" ]] && die "不支持: ${arch}"
    log_info "架构: ${arch}"

    local mem_avail; mem_avail=$(($(grep MemAvailable /proc/meminfo | awk '{print $2}') / 1024))
    [ $mem_avail -lt 256 ] && die "内存不足: ${mem_avail}MB (需要 256MB+)"
    log_info "内存: ${mem_avail}MB 可用"

    local disk_avail; disk_avail=$(($(df -k "${INSTALL_DIR%/*}" 2>/dev/null | tail -1 | awk '{print $4}') / 1024))
    [ $disk_avail -lt 512 ] && die "磁盘不足: ${disk_avail}MB (需要 512MB+)"
    log_info "磁盘: ${disk_avail}MB 可用"

    if ! check_port "$PORT"; then
        die "端口 ${PORT} 已被占用，使用 --port 指定其他端口"
    fi

    log_info "预检通过"
}

# ─────────────────────── 安装 Docker ───────────────────────

install_docker() {
    if command -v docker &>/dev/null && command -v docker-compose &>/dev/null; then
        log_info "Docker 已安装: $(docker --version | head -1)"
        return 0
    fi

    log_step "安装 Docker..."

    if command -v dnf &>/dev/null; then
        # RHEL/CentOS/OpenCloudOS 系列
        dnf remove -y podman-docker runc 2>/dev/null || true
        dnf config-manager --add-repo https://download.docker.com/linux/centos/docker-ce.repo >> "${LOG_FILE}" 2>&1 || \
        dnf config-manager --add-repo https://mirrors.aliyun.com/docker-ce/linux/centos/docker-ce.repo >> "${LOG_FILE}" 2>&1
        retry 3 5 "Docker 安装" dnf install -y docker-ce docker-ce-cli containerd.io docker-compose-plugin
    elif command -v apt-get &>/dev/null; then
        # Ubuntu/Debian 系列
        apt-get update >> "${LOG_FILE}" 2>&1
        apt-get install -y ca-certificates curl gnupg >> "${LOG_FILE}" 2>&1
        install -m 0755 -d /etc/apt/keyrings
        curl -fsSL https://download.docker.com/linux/${ID}/gpg | gpg --dearmor -o /etc/apt/keyrings/docker.gpg 2>/dev/null || \
        curl -fsSL https://mirrors.aliyun.com/docker-ce/linux/${ID}/gpg | gpg --dearmor -o /etc/apt/keyrings/docker.gpg 2>/dev/null
        chmod a+r /etc/apt/keyrings/docker.gpg
        echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/${ID} $(. /etc/os-release && echo "$VERSION_CODENAME") stable" > /etc/apt/sources.list.d/docker.list || \
        echo "deb [arch=$(dpkg --print-architecture)] https://mirrors.aliyun.com/docker-ce/linux/${ID} $(. /etc/os-release && echo "$VERSION_CODENAME") stable" > /etc/apt/sources.list.d/docker.list
        apt-get update >> "${LOG_FILE}" 2>&1
        retry 3 5 "Docker 安装" apt-get install -y docker-ce docker-ce-cli containerd.io docker-compose-plugin
    else
        die "不支持的包管理器"
    fi

    # 安装 docker-compose (独立版本，兼容性更好)
    if ! command -v docker-compose &>/dev/null; then
        local compose_version="v2.24.0"
        local compose_url="https://github.com/docker/compose/releases/download/${compose_version}/docker-compose-$(uname -s)-$(uname -m)"
        curl -sfL "${compose_url}" -o /usr/local/bin/docker-compose 2>/dev/null || \
        curl -sfL "https://ghfast.top/${compose_url}" -o /usr/local/bin/docker-compose
        chmod +x /usr/local/bin/docker-compose
    fi

    # 启动 Docker
    systemctl enable docker >> "${LOG_FILE}" 2>&1
    systemctl start docker || die "Docker 启动失败"

    log_info "Docker 安装完成"
}

# ─────────────────────── 部署 New-API ───────────────────────

deploy_newapi() {
    log_step "部署 New-API..."

    mkdir -p "${INSTALL_DIR}/data"
    cd "${INSTALL_DIR}"

    # 生成 docker-compose.yml
    local db_env=""
    if [ "$DB_TYPE" = "mysql" ] && [ -n "$MYSQL_URL" ]; then
        db_env="SQL_DSN=${MYSQL_URL}"
    elif [ "$DB_TYPE" = "sqlite" ]; then
        db_env="SQLITE_PATH=${SQLITE_PATH}"
    fi

    cat > docker-compose.yml <<EOF
services:
  new-api:
    image: calciumion/new-api:latest
    container_name: new-api
    restart: always
    network_mode: host
    volumes:
      - ./data:/data
    environment:
      - TZ=Asia/Shanghai
      - ${db_env}
      # 如需 MySQL，取消下面注释并修改连接信息
      # - SQL_DSN=mysql://user:password@host:3306/newapi
      # 如需自定义端口（非 host 模式），使用下面配置
      # - PORT=3000
EOF

    # 生成环境变量文件（可选的高级配置）
    cat > .env <<EOF
# New-API 配置
# 更多环境变量参考: https://github.com/Calcium-Ion/new-api

# 基础配置
PORT=${PORT}
TZ=Asia/Shanghai

# 数据库配置 (sqlite 无需额外配置)
SQLITE_PATH=${SQLITE_PATH}
# SQL_DSN=mysql://user:password@host:3306/newapi

# 会话密钥（自动生成的随机密钥）
SESSION_SECRET=$(tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 32)

# 其他可选配置
# NODE_TYPE=master
# SYNC_FREQUENCY=60
# LOG_LEVEL=info
EOF

    # 拉取镜像并启动
    log_step "拉取镜像..."
    docker pull calciumion/new-api:latest >> "${LOG_FILE}" 2>&1 || \
    die "镜像拉取失败，检查网络或 Docker 配置"

    log_step "启动服务..."
    docker-compose down 2>/dev/null || true
    docker-compose up -d || die "服务启动失败"

    # 等待服务就绪
    log_info "等待服务就绪..."
    local ready=false
    for i in $(seq 1 30); do
        if curl -sf "http://localhost:${PORT}/api/status" >/dev/null 2>&1 || \
           curl -sf "http://localhost:${PORT}/" >/dev/null 2>&1; then
            ready=true
            break
        fi
        sleep 2
    done

    $ready && log_info "服务启动成功" || log_warn "服务在 60s 内未就绪"
}

# ─────────────────────── 防火墙配置 ───────────────────────

setup_firewall() {
    log_step "配置防火墙..."

    if command -v firewall-cmd &>/dev/null && firewall-cmd --state &>/dev/null; then
        firewall-cmd --permanent --add-port=${PORT}/tcp >> "${LOG_FILE}" 2>&1 || true
        firewall-cmd --reload >> "${LOG_FILE}" 2>&1 || true
        log_info "firewalld 已放行端口 ${PORT}"
    elif command -v ufw &>/dev/null; then
        ufw allow ${PORT}/tcp >> "${LOG_FILE}" 2>&1 || true
        log_info "ufw 已放行端口 ${PORT}"
    else
        log_warn "未检测到防火墙，请手动放行端口 ${PORT}"
    fi

    log_warn "如使用云服务器，请确认安全组已放行端口 ${PORT}"
}

# ─────────────────────── 管理脚本 ───────────────────────

create_scripts() {
    log_step "创建管理脚本..."

    # 状态查看脚本
    cat > "${INSTALL_DIR}/status.sh" <<'SCRIPT'
#!/bin/bash
echo ""
echo "═══════════════════════════════════════════"
echo "  New-API 服务状态"
echo "═══════════════════════════════════════════"
echo ""

cd "$(dirname "$0")"

# Docker 状态
if docker ps --format '{{.Names}}' | grep -q '^new-api$'; then
    echo "  Docker 容器:   运行中"
    echo "  容器 ID:      $(docker ps -q -f name=new-api | cut -c1-12)"
else
    echo "  Docker 容器:   未运行"
fi

# 端口监听
echo -n "  端口 ${PORT}:     "
if ss -tlnp 2>/dev/null | grep -q ":${PORT} "; then
    echo "监听中"
else
    echo "未监听"
fi

# 健康检查
echo -n "  健康检查:      "
if curl -sf "http://localhost:${PORT}/api/status" >/dev/null 2>&1; then
    echo "OK"
else
    echo "不可用"
fi

# 资源使用
if docker ps --format '{{.Names}}' | grep -q '^new-api$'; then
    echo ""
    echo "  资源使用:"
    docker stats --no-stream --format '    CPU: {{.CPUPerc}}  内存: {{.MemUsage}}' new-api 2>/dev/null || true
fi

echo ""
echo "  日志查看:  docker logs -f new-api"
echo "  重启服务:  docker-compose restart"
echo "  停止服务:  docker-compose down"
echo "  升级:      docker-compose pull && docker-compose up -d"
echo ""
SCRIPT
    chmod +x "${INSTALL_DIR}/status.sh"

    # 备份脚本
    cat > "${INSTALL_DIR}/backup.sh" <<'SCRIPT'
#!/bin/bash
BACKUP_DIR="/backup/new-api"
DATE=$(date +%Y%m%d_%H%M%S)
mkdir -p "${BACKUP_DIR}"

cd "$(dirname "$0")"

# 备份数据
tar czf "${BACKUP_DIR}/new-api_${DATE}.tar.gz" data/ .env docker-compose.yml 2>/dev/null

# 保留最近 10 个备份
ls -t "${BACKUP_DIR}"/new-api_*.tar.gz 2>/dev/null | tail -n +11 | xargs rm -f 2>/dev/null

echo "备份完成: ${BACKUP_DIR}/new-api_${DATE}.tar.gz"
SCRIPT
    chmod +x "${INSTALL_DIR}/backup.sh"

    # 升级脚本
    cat > "${INSTALL_DIR}/update.sh" <<'SCRIPT'
#!/bin/bash
cd "$(dirname "$0")"
echo "正在升级 New-API..."
docker-compose pull
docker-compose up -d
echo "升级完成"
./status.sh
SCRIPT
    chmod +x "${INSTALL_DIR}/update.sh"

    log_info "管理脚本已创建"
}

# ─────────────────────── 打印结果 ───────────────────────

print_result() {
    local ip
    ip=$(curl -sf --max-time 5 http://ipinfo.io/ip 2>/dev/null || \
         curl -sf --max-time 5 http://ifconfig.me 2>/dev/null || \
         hostname -I 2>/dev/null | awk '{print $1}' || \
         echo "YOUR_IP")

    echo ""
    echo -e "${GREEN}═══════════════════════════════════════════════════════════${NC}"
    echo -e "${GREEN}  New-API 部署完成 v${SCRIPT_VERSION}${NC}"
    echo -e "${GREEN}═══════════════════════════════════════════════════════════${NC}"
    echo ""
    echo "  访问地址:  http://${ip}:${PORT}"
    echo "  安装目录:  ${INSTALL_DIR}"
    echo "  数据目录:  ${INSTALL_DIR}/data"
    echo ""
    echo -e "${CYAN}  首次使用:${NC}"
    echo "    1. 访问 http://${ip}:${PORT}"
    echo "    2. 设置初始管理员账号"
    echo "    3. 在设置中配置渠道"
    echo ""
    echo -e "${CYAN}  常用命令:${NC}"
    echo "    查看状态:  ${INSTALL_DIR}/status.sh"
    echo "    查看日志:  docker logs -f new-api"
    echo "    重启服务:  docker-compose -C ${INSTALL_DIR} restart"
    echo "    备份数据:  ${INSTALL_DIR}/backup.sh"
    echo "    升级:      ${INSTALL_DIR}/update.sh"
    echo ""
    echo -e "${CYAN}  文件说明:${NC}"
    echo "    docker-compose.yml  - Docker 配置"
    echo "    .env               - 环境变量"
    echo "    data/              - 数据库文件"
    echo ""
    echo -e "${YELLOW}  注意: 默认使用 SQLite，如需 MySQL 请修改 .env${NC}"
    echo -e "${GREEN}═══════════════════════════════════════════════════════════${NC}"
    echo ""
}

# ─────────────────────── 主流程 ───────────────────────

main() {
    mkdir -p "$(dirname "${LOG_FILE}")"
    echo "=== 部署开始: $(date) | v${SCRIPT_VERSION} ===" >> "${LOG_FILE}"

    echo ""
    echo -e "${CYAN}═══════════════════════════════════════════════════════${NC}"
    echo -e "${CYAN}  New-API 一键部署 v${SCRIPT_VERSION}${NC}"
    echo -e "${CYAN}  全自动 · Docker · SQLite${NC}"
    echo -e "${CYAN}═══════════════════════════════════════════════════════${NC}"
    echo ""
    echo "  安装目录:  ${INSTALL_DIR}"
    echo "  服务端口:  ${PORT}"
    echo "  数据库:    ${DB_TYPE}"
    echo ""

    preflight
    install_docker
    deploy_newapi
    setup_firewall
    create_scripts
    print_result
}

main "$@"
