# 浮标多用户第 5 期：灰度部署与试运行手册

本手册用于将多用户服务端（`SHIYE_MULTI_USER=true`）部署到境内主机，先邀请 **3～5 人** 试运行两周，确认无串数据、无丢内容并测出每人每天的真实成本后，再逐步放量至 **50 人**。

---

## 1. 上线前外部准备清单

发第一个外部邀请码之前，先完成以下 5 项：

1. **主体与备案**：境内服务器、公司主体域名（HTTPS）、ICP / APP 备案（应用名「浮标」），并向接入商或属地网信办确认邀请制下已备案模型接入登记要求。
2. **补齐隐私政策占位符**：将真实信息填入 [docs/privacy-policy.md](privacy-policy.md)、[server/shiye/privacy.py](../server/shiye/privacy.py)，以及双端内置离线文案：
   - 运营公司全称
   - 联系邮箱
   - 公司办公地址
   - ICP / APP 备案号
3. **固定托管服务地址并打包客户端**：
   - macOS：设置 [AccountProtocol.swift](../macos/Sources/Shiye/AccountProtocol.swift) 中的 `HostedServiceConfig.defaultHostedServerURL` 为正式 `https://` 域名并打包签名。
   - Android：设置 [AccountLogic.kt](../android/app/src/main/java/app/fubiao/mobile/sunset/AccountLogic.kt) 中的 `DEFAULT_HOSTED_SERVER_URL` 为正式 `https://` 域名，使用持久化正式签名密钥 `~/.config/shiye/android-release.jks` 构建发版 APK（见 [docs/android-release-signing.md](android-release-signing.md)）。
4. **真实 SMTP 发信服务**：准备独立发信域名与 SMTP 账号（强制 `tls` 465 或 `starttls` 587）。
5. **境内已备案模型与单价**：确定文本提炼、识图、语音转写与可选社媒解析（TikHub）的服务商、接口地址、模型名及美元单价。

---

## 2. 服务端 Docker Compose 部署

服务端只读容器约束（`read_only: true`、`tmpfs: /tmp:size=1g`、`cap_drop: ALL`）已通过独立演练脚本 [server/scripts/drill_multi_user.py](../server/scripts/drill_multi_user.py) 验证。

### 2.1 配置 `.env`

在目标主机进入 `server/` 目录，复制 `.env.example` 为 `.env`（权限 `600`），至少填齐以下配置：

```ini
# 基础与容器（替换为你的部署主机与公网域名）
SHIYE_DB_PASSWORD=<openssl rand -hex 24>
SHIYE_BIND=127.0.0.1
SHIYE_HOST_PORT=18741
SHIYE_PUBLIC_BASE_URL=https://buoy.example.com
SHIYE_TRUSTED_PROXIES=127.0.0.1/32

# 开启多用户与全站月预算
SHIYE_MULTI_USER=true
SHIYE_SITE_MONTHLY_BUDGET_USD=20

# 邮箱验证码（SMTP 465 TLS 示例）
# 注意：SHIYE_SMTP_PASSWORD 填 SMTP 客户端授权码或应用专用密码；
#      部分邮局要求 SHIYE_SMTP_FROM 与 SHIYE_SMTP_USERNAME 完全一致，否则拒发（553）；
#      首批小范围灰度建议将 SHIYE_LOGIN_DAILY 设为 50 防触发风控。
SHIYE_SMTP_HOST=smtp.example.com
SHIYE_SMTP_PORT=465
SHIYE_SMTP_SECURITY=tls
SHIYE_SMTP_USERNAME=<你的发信邮箱>
SHIYE_SMTP_PASSWORD=<SMTP 授权码>
SHIYE_SMTP_FROM=<你的发信邮箱>
SHIYE_LOGIN_DAILY=50

# 智能体与单价（启用哪项就必须填对应美元单价，否则拒绝启动；暂不启用可先设为 none）
SHIYE_AI_PROVIDER=none
# SHIYE_AI_PROVIDER=openai_compatible
# SHIYE_AI_BASE_URL=https://<国内已备案模型接口>/v1
# SHIYE_AI_MODEL=<模型名>
# SHIYE_AI_API_KEY=<API Key>
# SHIYE_AI_INFERENCE_LOCATION=<服务商名称（境内）>
# SHIYE_AI_PRICE_INPUT=<每百万输入 token 美元单价>
# SHIYE_AI_PRICE_OUTPUT=<每百万输出 token 美元单价>

# 可选：识图不同模型、云端转写、TikHub 社媒解析
# SHIYE_VISION_PRICE_INPUT=...
# SHIYE_VISION_PRICE_OUTPUT=...
# SHIYE_STT_PROVIDER=openai_compatible
# SHIYE_STT_PRICE_PER_MINUTE=...
# SHIYE_SOCIAL_PROVIDER=tikhub
# SHIYE_SOCIAL_PRICE_PER_CALL=...
```

> 注意：不要在全新的托管库中复用你的个人单人数据库；也不要在 `SHIYE_FETCH_PROXY_HOSTS` 里写入内网主机或设置 `SHIYE_FETCH_ALLOW_PRIVATE_HOSTS`。

### 2.2 启动与上线前自检

```sh
cd server
docker compose up -d --build --wait

# 1. 上线前全量自检（含发一封真实测试邮件验证 SMTP；草稿阶段隐私占位符会产生 WARN，故先不加 --strict）
docker compose exec api shiye preflight --smtp-to <你的收件邮箱>

# 2. 若已启用模型，验证模型连通性（仅计一次运营检查费用，不涉及用户数据）
docker compose exec api shiye check-ai

# 3. 检查服务健康与公开隐私页
curl -sf https://buoy.example.com/v1/ready
curl -sfI https://buoy.example.com/privacy
```

确认 `shiye preflight` 返回 `FAIL=0` 且真实测试邮件成功送达后再发出首批邀请码（正式公开发布前补齐隐私政策占位符后改用 `--strict` 校验 `WARN=0`）。

---

## 3. TLS 反向代理配置要点

服务端默认仅监听 `127.0.0.1:18741`，前面放置 Nginx 或 Caddy 终止 TLS（DNS `A` 记录 `buoy.example.com → <YOUR_SERVER_IP>`）。关键配置如下（Nginx 示例）：

```nginx
server {
    listen 443 ssl http2;
    server_name buoy.example.com;

    # 与 200 MB 附件上限匹配
    client_max_body_size 210m;

    location / {
        proxy_pass http://127.0.0.1:18741;
        proxy_http_version 1.1;
        # 保留原始 Host（否则 /mcp 返回 421）
        proxy_set_header Host $http_host;
        # 配合 SHIYE_TRUSTED_PROXIES 让邮箱验证码限流看到真实来源 IP
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_read_timeout 300s;
    }
}
```

---

## 4. 每日备份与 30 天过期清理

在主机配置每日凌晨定时任务（例如 `03:15`），履行隐私政策中「灾备备份最长保留 30 天」的承诺：

```cron
15 3 * * * cd /srv/ai-inbox/server && ./scripts/backup.sh /srv/shiye-backups >> /var/log/shiye-backup.log 2>&1 && ./scripts/prune-backups.sh /srv/shiye-backups --days 30 >> /var/log/shiye-backup.log 2>&1
```

- 备份包含全部用户明文内容，请确保 `/srv/shiye-backups` 权限为 `0700` 且定期同步到受保护的异地存储（同样执行 30 天留存清理）。
- 若需恢复单个用户而不影响其他人，使用 `scripts/restore-user.sh <备份目录> <user_id> --yes`（默认拒绝复活已注销账号）。

---

## 5. 首批 3～5 人灰度与两周复盘

### 5.1 发放首批邀请码

建议按邮箱绑定发放，先用 `trial` 等级观察一周，再按需升级为 `standard`：

```sh
docker compose exec api shiye invite-add --plan trial --days 14 --email friend1@example.com
```

首次发给受邀人时同步告知三点：
- 仅支持 Android 手机与 Apple 芯片 Mac，且必须使用本次发出的新版安装包。
- 部分境外网站（如 X、GitHub）在境内服务器可能无法抓取正文，此时会保留链接，可手动补录正文。
- 设置页随时可一键导出完整 ZIP（支持无损导入自托管版）或自助彻底注销账号。

### 5.2 日常巡检（零正文访问）

以下运营命令只读账号状态、费用汇总和心跳，不接触任何用户收录正文：

```sh
# 1. 服务与后台队列健康
curl -sf https://api.example.com/v1/ready

# 2. 近 14 天全站费用与活跃用户人均日成本
docker compose exec api shiye site-usage --days 14

# 3. 用户状态与本月调用概况
docker compose exec api shiye user-list

# 4. 近 24 小时异常日志（不含正文与验证码）
docker compose logs --since 24h api worker | grep -E "ERROR|WARNING" || true
```

### 5.3 两周放量标准（3～5 人 → 10～50 人）

运行满 14 天后，逐项核对以下条件，全部满足再逐步放量：

1. **零串数据、零丢内容**：无跨账号数据串扰，无离线/同步/重启丢记录反馈。
2. **成本可控**：根据 `shiye site-usage --days 14` 得出的「活跃用户人均每天成本」，按 `人均日成本 × 30 × 计划人数` 对比 `SHIYE_SITE_MONTHLY_BUDGET_USD=20`：
   - 若测算值低于 20 美元且留有余量，按当前等级逐步扩容至 10 → 25 → 50 人。
   - 若偏高，用 `shiye plan-set` 即时下调 `trial`/`standard` 的每日调用或月费用上限（无需重启）。
3. **备份与恢复演练无异常**：每日备份与 30 天清理任务连续正常执行，无磁盘告警。

### 5.4 应急处置

- **单个账号异常刷量**：`docker compose exec api shiye user-set <user_id> --disable`（立即停用，正在跑的任务退回队列，不影响他人）。
- **费用达到月预算上限**：系统自动暂停全部付费智能处理，收录、全文检索、同步与提醒照常，无需人工下线服务。
- **单用户数据误损恢复**：`scripts/restore-user.sh <备份目录> <user_id> --yes`（只恢复该用户，不触碰其他用户）。
