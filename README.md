# New-API 一键部署脚本

针对 OpenCloudOS 9 / RHEL 9 / CentOS 9 / Rocky 9 / Ubuntu / Debian 的 New-API 全自动部署方案。

## 特性

- ✅ 全自动部署，无需交互
- ✅ 自动安装 Docker 和 Docker Compose
- ✅ 默认使用 SQLite（无需额外数据库）
- ✅ 自动配置防火墙
- ✅ 内置备份/升级脚本
- ✅ 支持 MySQL（可选）

## 快速开始

```bash
# 下载并运行
curl -fsSL https://raw.githubusercontent.com/zorazeroyzz/new-api-deploy/main/deploy.sh | sudo bash

# 或使用 wget
wget -qO- https://raw.githubusercontent.com/zorazeroyzz/new-api-deploy/main/deploy.sh | sudo bash
```

## 手动部署

```bash
# 1. 克隆仓库
git clone https://github.com/zorazeroyzz/new-api-deploy.git
cd new-api-deploy

# 2. 运行部署脚本
sudo bash deploy.sh
```

## 自定义配置

```bash
# 自定义端口
sudo bash deploy.sh --port 8080

# 使用 MySQL
sudo bash deploy.sh --db-type mysql --mysql-url "mysql://user:pass@host:3306/newapi"

# 自定义安装目录
sudo bash deploy.sh --install-dir /data/new-api
```

## 部署后管理

```bash
# 查看状态
/opt/new-api/status.sh

# 查看日志
docker logs -f new-api

# 备份数据
/opt/new-api/backup.sh

# 升级版本
/opt/new-api/update.sh

# 停止服务
cd /opt/new-api && docker-compose down

# 启动服务
cd /opt/new-api && docker-compose up -d
```

## 目录结构

```
/opt/new-api/
├── docker-compose.yml    # Docker 配置
├── .env                 # 环境变量
├── data/                # SQLite 数据库
├── status.sh            # 状态查看
├── backup.sh            # 数据备份
└── update.sh            # 版本升级
```

## 配置文件

如需修改配置，编辑 `.env` 文件后重启：

```bash
cd /opt/new-api
docker-compose restart
```

## 系统要求

- 内存: 256MB+
- 磁盘: 512MB+
- 系统: OpenCloudOS 9 / RHEL 9 / CentOS 9 / Rocky 9 / Ubuntu 18+ / Debian 10+

## 开源协议

MIT
