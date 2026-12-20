# 验收包一致性检查

结果只说明验收包本身是否自洽。产品验收状态仍是未验证。

通过。

## 计数
- matrix_rows: 127
- artboards: 15
- android: 18
- mac: 5
- stages: 7
- reminders: 20
- conversations: 5
- articles: 20
- grounded: 10
- ungrounded: 5
- source_fixtures: 20
- trial_days: 7

## 观察
- plan-v1.html 与来源 HTML 哈希一致。
- contracts/v1.md 存在，sha256=acfdf004ff5abd1a42bb946e6d43df9e683ca62900ab371e889e4b87d42965c6。
- v1.md 提到 openapi.json，但 contracts/openapi.json 不存在。
- 127.0.0.1:18741 接受了 TCP 连接。只说明有进程在听，不是契约或联调通过。
- GET /v1/health 返回 200。service=shiye，contract_version=1.0，status=ok。这不是联调通过。 GET /v1/ready 返回 503。service=None，contract_version=None，status=degraded。这不是联调通过。
- 矩阵已点名 11 个契约夹具。夹具是录制，不是本轮重放。
- 没有 12_processed_article 及后续处理结果夹具。提炼、对话、问答、回顾和精选还没有录制文件。

## 问题
- 无。
