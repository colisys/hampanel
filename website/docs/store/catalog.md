---
title: 应用目录
description: 应用商店内置的 38 个 Compose 应用与参数说明。
outline: [2, 3]
---

# 应用目录

当前内置 38 个 Compose 应用，按登记的 `category` 分组。参数列的是部署时需要填写的项，留空的密码类参数会自动生成。

## Web

| 应用 | 说明 | 主要参数 |
| --- | --- | --- |
| **Nginx** | 轻量 Web 服务器与反向代理，预置默认站点 | HTTP 端口 |
| **Caddy** | Web 服务器，站点配置与证书存于持久化卷；HTTPS 需配置站点 | HTTP、HTTPS 端口 |

## 数据库

| 应用 | 说明 | 主要参数 |
| --- | --- | --- |
| **PostgreSQL** | 关系型数据库，自动创建用户与数据库 | 端口、用户名、库名、密码 |
| **MariaDB** | MySQL 兼容数据库，初始化库与 root 密码 | 端口、库名、root 密码 |
| **MongoDB** | 文档型数据库，初始化管理员账号并持久化数据 | 服务端口、管理员用户、管理员密码 |
| **Redis** | 内存键值数据库，启用密码保护与持久化 | 端口、访问密码 |

## 存储

| 应用 | 说明 | 主要参数 |
| --- | --- | --- |
| **MinIO** | S3 兼容对象存储，含 API 与控制台 | API 端口、控制台端口、用户、密钥 |
| **RustFS** | Rust 编写的 S3 兼容对象存储，含控制台 | S3 API 端口、控制台端口、访问密钥、密钥密码 |
| **JuiceFS S3 网关** | Redis 作元数据、本地卷作对象存储的 JuiceFS，经 S3 网关访问 | S3 网关端口、S3 密钥、Redis 密码 |
| **JuiceFS FUSE 挂载** | 把 JuiceFS 以 POSIX 方式挂载到宿主目录 | 宿主挂载目录、Redis 密码 |
| **Nextcloud** | 文件同步与协作平台，附带私有 MariaDB | Web 端口、受信任域名、管理员账号与密码、数据库密码 |
| **ownCloud** | 文件共享平台，附带私有 MariaDB 与 Redis | Web 端口、访问域名、管理员账号与密码、数据库密码 |

RustFS 的访问密钥与密码同时用于控制台和 S3 客户端。JuiceFS 网关首次启动会自动格式化文件系统，元数据保存在 Redis 卷、对象数据保存在本地卷；需要 POSIX 挂载请使用下面的 FUSE 模板。Nextcloud 与 ownCloud 的 `domain` 要填浏览器实际访问的域名或地址，否则登录页会提示不受信任的域；两者默认 Web 端口不同（8080 / 8081），可以同时部署。

JuiceFS FUSE 模板会格式化文件系统并挂载到宿主的 `host_path`，需要宿主已安装 FUSE、存在 `/dev/fuse`，并允许容器使用 `SYS_ADMIN`；绑定挂载使用 `rshared` 传播，宿主根挂载点需要是 shared（多数 systemd 发行版默认如此）。挂载目录必须事先存在，卸载容器不会删除宿主目录中的文件。

## 消息队列

| 应用 | 说明 | 主要参数 |
| --- | --- | --- |
| **EMQX** | MQTT 消息代理 | MQTT 端口、Dashboard 端口 |
| **Kafka** | 单节点 KRaft 模式；明文连接，适合可信网络 | 客户端可达主机地址、端口 |
| **RabbitMQ** | AMQP 消息队列，附带管理界面 | AMQP 端口、管理端口、用户、密码 |
| **RocketMQ** | 单节点 NameServer 与 Broker | NameServer 端口、Broker 端口、Broker 公布主机 |

EMQX 部署后需在 Dashboard 设置管理员密码并配置客户端认证。Kafka 的 `advertised_host` 要填客户端实际能访问到的主机地址，填 `localhost` 只适合同机访问。RabbitMQ 管理界面使用同一组用户名密码。RocketMQ 的 `broker_host` 会写入 Broker 配置并公布给客户端，填 `localhost` 只适合本机使用；模板启用了自动创建 Topic，仅适合单节点或测试环境。

## 开发

| 应用 | 说明 | 主要参数 |
| --- | --- | --- |
| **Gitea** | 自托管 Git 服务，含 Web 与 SSH | Web 端口、SSH 端口 |
| **Hasura GraphQL Engine** | 私有 PostgreSQL 支撑的 GraphQL API，仅本机开放管理端口 | 本机 API 端口、管理员密钥、数据库密码 |
| **Act Runner** | Gitea Actions 运行器 | Gitea 主机、Web 端口、注册令牌 |
| **code-server** | 浏览器中的 VS Code | Web 端口、访问密码 |
| **Nacos** | 单节点服务发现与配置中心，内嵌数据库 | API 端口、gRPC 端口、认证密钥、身份密钥 |

Hasura 使用独立的 PostgreSQL 容器和持久化卷，数据库没有宿主机端口；GraphQL API 与 Console 只绑定 `127.0.0.1:8086`（可修改本机 API 端口），本机访问 `http://127.0.0.1:8086/console`。从远程访问请配置受保护的反向代理，不要直接暴露管理端口。`admin_secret` 用于 Hasura 管理员认证；`db_password` 会原样写入 PostgreSQL 连接 URI，**手动填写时仅使用字母、数字、`-_.~`**，不要包含 `@`、`:`、`/`、`?`、`#`、`%` 等 URI 特殊字符；留空时生成的十六进制密码符合此要求。Compose 文件含明文密钥，须限制读取权限。重新部署时务必复用原数据库密码（以及原管理员密钥）：应用商店留空密码会重新生成，持久化 PostgreSQL 卷不会因此更改已有数据库用户密码，导致 Hasura 无法连接；忘记旧密码时应先手动重置数据库凭据。

Act Runner 会挂载 `/var/run/docker.sock`。容器内因此获得宿主引擎控制权，等同于把宿主机交给该运行器。只在可信的 Gitea 实例上使用。

Nacos 使用内嵌数据库，适合单节点。多节点集群需要改用外部数据库，当前模板未包含。

## 监控与工具

| 应用 | 说明 | 主要参数 |
| --- | --- | --- |
| **Uptime Kuma** | 可用性监控与状态页 | Web 端口 |
| **Adminer** | 单文件数据库管理界面 | Web 端口 |
| **Bark** | 自托管 iOS 推送，只监听本机 HTTP | 本机 HTTP 端口 |
| **Certbot** | Let's Encrypt 签发与续期（standalone） | 域名、邮箱、HTTP 验证端口 |

Bark 不支持 mTLS，对外提供访问需经 WAF 域名路由或自建反向代理。Certbot 的 standalone 模式要求 80 端口空闲。

## AI

| 应用 | 说明 | 主要参数 |
| --- | --- | --- |
| **vLLM** | OpenAI 兼容推理服务 | API 端口、API 密钥 |
| **ComfyUI** | CPU 版图像工作流 | 本机 Web 端口 |
| **NewAPI** | AI 网关，持久化 SQLite | Web 端口、会话密钥 |
| **Sub2API** | AI 网关，附带私有 PostgreSQL 与 Redis | Web 端口、数据库密码、Redis 密码、管理员邮箱与密码、JWT 密钥、TOTP 加密密钥 |

vLLM 需要 NVIDIA GPU、驱动与容器工具包，模板默认加载 `Qwen/Qwen2.5-0.5B-Instruct`。ComfyUI 首次部署从官方源码构建，耗时取决于机器与网络，模型需要自行导入 `models` 卷。

Sub2API 的 TOTP 加密密钥要求 64 位十六进制字符串。

## 游戏

| 应用 | 说明 | 主要参数 |
| --- | --- | --- |
| **MCSManager** | 游戏服务管理面板与守护进程 | 面板端口、守护进程端口 |
| **MCSManager 面板** | 仅前端面板；守护进程需另行部署 | 面板端口 |
| **Pterodactyl 面板** | 游戏服务器管理面板，附带私有 MariaDB 与 Redis | 面板端口与主机、管理员邮箱、账号与密码、数据库密码与 root 密码 |

部署 MCSManager 后需要在 Web 界面添加节点。面板不向容器提供宿主引擎权限。仅面板版适合把守护进程放在其他机器：先在面板中添加节点，再在节点上安装守护进程。

Pterodactyl 模板只运行面板，Wings 与游戏服务器需要单独安装到节点。首次启动会执行数据库迁移并创建管理员账号；`panel_host` 用于生成面板访问地址，填客户端实际可访问的主机名或 IP。`MAIL_DRIVER` 设为 `log`，邮件通知写入容器日志，需要发信时再改配置。面板不向容器提供 Docker 权限。

## 网络

| 应用 | 说明 | 主要参数 |
| --- | --- | --- |
| **FRPS** | frp 服务端 | 控制端口、映射端口、共享令牌 |
| **FRPD (frpc)** | frp 客户端常驻服务 | 服务端地址与端口、本地地址与端口、映射端口、令牌 |
| **EasyTier** | 组网节点 | 网络名称、网络密钥、对等节点主机与端口 |
| **WireGuard** | WireGuard VPN 服务端 | 监听端口、客户端连接地址、客户端数量、客户端 DNS、内部子网、可访问网段 |
| **OpenVPN Access Server** | 带 Web 管理界面的 OpenVPN 服务端 | 管理界面端口、HTTPS 端口、VPN UDP 端口 |
| **nnDesk Server** | 开源远程桌面 nnDesk 的自托管服务端，内置账号同步、加密中继与 UDP 打洞 | HTTP 端口、QAD/STUN UDP 端口、注册模式、邀请码、客户端可达地址 |

FRPD 的令牌必须与 FRPS 一致；本地地址要能从容器网络访问到目标服务。EasyTier 使用宿主网络、TUN 设备与 `NET_ADMIN` 能力，会参与宿主机路由，节点的网络配置变化会影响整机连通性；默认监听端口 `11010`（TCP/UDP）会被自动放行，其他节点可通过 `tcp://本机地址:11010` 接入。

nnDesk Server 的客户端需要能访问 HTTP 端口与 UDP `7842`（QAD）、`3478`/`3479`（STUN），普通 HTTPS 反向代理无法转发 UDP。`public_url` 填客户端实际访问的地址（如 `http://192.168.1.10:21116`），用于健康接口通告和 QAD 证书 SAN；修改 HTTP 端口时要同步修改。默认注册模式为 `invite`，邀请码留空会自动生成并显示在部署结果中；桌面端或移动端客户端填写该地址即可注册连接。

WireGuard 需要 `/dev/net/tun`、`NET_ADMIN` 与 `SYS_MODULE`，并挂载宿主 `/lib/modules`；初始客户端的二维码与配置在容器日志和 `/config/peer*` 中，`server_url` 填客户端实际可访问的地址（`auto` 会尝试自动探测）。OpenVPN Access Server 同样需要 TUN 与 `NET_ADMIN`，默认管理员用户是 `openvpn`，初始密码在容器日志中；未安装许可证时最多 2 个并发连接。两者的管理界面都应经受保护的反向代理或 WAF 访问。

## 扩展目录

新增应用：在 `daemon/src/store/catalog/` 放一份 Compose 模板，并在 `daemon/src/store/catalog.zig` 登记 slug、名称、描述、分类、图标与参数。

模板用 `{{key}}` 占位，`params` 里每个 `key` 都要在模板中出现；模板里出现的占位符也必须已在 `params` 声明。构建时有测试校验这两点，并检查 slug 唯一、分类非空。

部署前需要预置文件或执行准备命令的应用可在 `steps` 中声明 `mkdir` / `write_file` / `run` 步骤，路径限定在应用目录内，命令以 argv 直接执行且默认工作目录为应用目录，内容与参数同样支持 `{{param}}` 渲染。模板 `ports:` 中发布到宿主机的 TCP/UDP 端口会在部署后自动加入防火墙，卸载时收回；仅绑定回环地址的端口除外，因此模板请使用短语法端口映射。使用宿主网络、没有 `ports:` 映射的应用可用 `firewall_ports` 显式声明需要放行的端口。