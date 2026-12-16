# vps-node

一键在 VPS 上部署 Xray 节点（VLESS + REALITY + xtls-rprx-vision，Docker 运行），不需要域名和证书，并自带 Cloudflare WARP 分流：

- **Google / YouTube / Antigravity 走 WARP IPv6 出口**。很多云服务器的 IP（以及 WARP 的 IPv4 出口）会被 Google 判成中国，导致 Gemini、Antigravity 不可用或功能受限，走 WARP IPv6 可以避开。
- **AI 服务 / Netflix / Disney+ 走 WARP IPv4 出口**。
- 其他流量直接从服务器出去。

## 安装

用 root 登录服务器（或先 `sudo -i`），执行：

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/mikelilim/vps-node/main/install.sh)
```

装完会打印 Clash 节点配置和小火箭分享链接，同时保存在 `/etc/xray/client-info.txt`。

再次运行会沿用已有的密钥，已经导入客户端的节点不会失效。

### 可选参数

在命令前加环境变量即可，例如 `NODE_NAME=tencent-sv bash <(curl -fsSL ...)`：

| 变量 | 说明 | 默认 |
|---|---|---|
| `NODE_NAME` | 客户端里显示的节点名称 | `reality-<服务器IP>` |
| `NODE_PORT` | 监听端口 | `443` |
| `NODE_SNI` | REALITY 伪装站，需支持 TLS 1.3 + h2 | `www.cloudflare.com` |
| `NODE_WARP` | 是否开启 WARP 分流，`y` / `n` | `y` |
| `NODE_BBR` | 是否开启 BBR 加速，`y` / `n` | `y` |

## 其他命令

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/mikelilim/vps-node/main/install.sh) info       # 重新打印客户端配置
bash <(curl -fsSL https://raw.githubusercontent.com/mikelilim/vps-node/main/install.sh) update     # 更新 Xray 内核
bash <(curl -fsSL https://raw.githubusercontent.com/mikelilim/vps-node/main/install.sh) uninstall  # 删除容器（保留密钥）
```

## 客户端注意事项

- **Clash / mihomo**：节点的 `reality-opts` 里必须有 `support-x25519mlkem768: true`，否则服务器会拒绝连接。
- **Shadowrocket（小火箭）**：不认识这一行。订阅文件里用同一个节点、删掉这一行即可，或直接导入安装时输出的分享链接。

## 服务器上的文件

| 路径 | 内容 |
|---|---|
| `/etc/xray/config.json` | Xray 配置 |
| `/etc/xray/node.env` | 节点和 WARP 密钥（仅 root 可读，重装时沿用） |
| `/etc/xray/client-info.txt` | 客户端配置（仅 root 可读） |

Xray 运行在名为 `xray-reality` 的容器里（`teddysun/xray` 镜像，host 网络）。
