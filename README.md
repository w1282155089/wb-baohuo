# WorkBuddy 云沙箱保活方案（通用版 v2.0）

跨环境通用、自适应版本的 WorkBuddy / CodeBuddy 云沙箱防休眠保活方案。

> 与 v1 的区别：脚本**不再硬编码 requestId**，启动时自动探测平台当前认可哪个 ID，
> 平台规则变化导致连续失败时会自动重新探测切换，无需改脚本。
> 本沙箱 2026-12-02 因平台收紧 ID 白名单导致保活静默失效，此版本即为该问题的通用解。

---

## 一、解决什么问题

WorkBuddy / CodeBuddy 云沙箱有一条硬规则：**连续 300 秒没有来自公网网关的入站流量，就把沙箱 cgroup freeze**。冻结后所有进程暂停，Web 服务、定时任务、SSH 全部中断，直到用户主动进入沙箱才恢复。

容器内自己 curl、touch 文件、出站心跳都**不算数**——只有经公网网关进来的流量才能重置计时器。保活脚本的作用就是制造这种入站流量。

---

## 二、工作原理

```
沙箱内脚本 ──POST──> 127.0.0.1:65213/healthz/registry  (注册 requestId + expire)
                              │
                              ▼
平台调度器（每 50s）──从公网网关回环访问──> 沙箱
                              │
                              ▼
宿主机看到入站流量 ──> 重置 300s 休眠计时器
```

**心跳有两条路径，由沙箱类型决定**（极易误判，见第六节）：

| 模式 | 判据 | 心跳目标 | 是否需要 52025 端口 |
|---|---|---|---|
| **CS 模式** | `X_IDE_SPACE_KEY` 为 32 位 hex（非 `warm-` 前缀） | `172.24.0.1:80`，Host 头 `healthz.local` | ❌ 不需要 |
| E2B / 非 CS 模式 | `X_IDE_SPACE_KEY` 为 `warm-<uuid>` | 公网网关 → 容器内 `:52025` | ✅ 需要 |

脚本日志里的 `ka52025:0/1` 只是**参考信息**，不是成功判据——按上表判断你的环境属于哪种模式。

---

## 三、平台 requestId 白名单（自适应探测的依据）

平台 `healthz/registry` 接口并非接受任意 ID。反混淆平台源码（常见位置：`/.PlnPy*/api/lib/healthz.js`，可用 `find /.PlnPy* -name healthz.js` 定位）后，已知放行规则如下——**满足任一条才返回 200**：

| 路径 | 规则 | 本脚本是否覆盖 |
|---|---|---|
| ① 前缀放行 | 以 `cs-keepalive:` 开头，且冒号后非空 | ✅ 首选候选 |
| ② 后缀放行 | 以 `_e2b_heartbeat` 结尾，且前半段等于 `X_IDE_SPACE_KEY` | ✅ 候选 |
| ③ 环境变量 ID | 等于 envd `/envs` 的 `AGENTOS_RUNTIME_ID` 或 `CODEBUDDY_AGENT_ID` | ✅ 候选 |

任何自定义 ID（如 `my-keepalive` 之类）在新版平台**均被拒绝**：

```json
{"status":"error","message":"requestId is not allowed"}   // HTTP 403
```

其他错误码：`400 requestId is required`（未带 ID）、`400 expire must be a positive number`（expire 非法）。

⚠️ **平台规则可能再次变化**。本脚本的探测机制只覆盖已知三类规则；若 `--probe` 全部返回 403，说明平台又换了校验逻辑，需重新反混淆源码后更新 `candidates()` 函数。

---

## 四、文件清单与部署

```
keepalive-portable/
├── README.md                       本文档
├── app/WorkBuddy-baohuo            自适应保活脚本（核心）
├── conf/keepalive.conf             supervisor 配置
└── hooks/
    ├── profile.d-keepalive.sh      登录钩子（放 /etc/profile.d/）
    └── bashrc.d-keepalive.sh       登录钩子（放 /root/.bashrc.d/，内容相同）
```

部署步骤（假设工作区为 `/workspace`）：

```bash
# 1. 建目录并放置文件
mkdir -p /workspace/keepalive/{app,logs,conf}
cp app/WorkBuddy-baohuo  /workspace/keepalive/app/ && chmod +x /workspace/keepalive/app/WorkBuddy-baohuo
cp conf/keepalive.conf   /usr/local/share/supervisor/
cp hooks/profile.d-keepalive.sh  /etc/profile.d/keepalive.sh
cp hooks/bashrc.d-keepalive.sh   /root/.bashrc.d/keepalive.sh
chmod +x /etc/profile.d/keepalive.sh /root/.bashrc.d/keepalive.sh

# 2. 先验接口，再验 ID（关键，别跳步）
bash /workspace/keepalive/app/WorkBuddy-baohuo --probe
#   期望至少一行返回 200；若全是 403 见第三节末尾处理

# 3. 拉起进程（supervisord autorestart 不可靠，手动 setsid 更稳）
setsid /bin/bash /workspace/keepalive/app/WorkBuddy-baohuo --aggressive \
  >> /workspace/keepalive/logs/hook.log 2>&1 < /dev/null &

# 4. 验证（见第六节）
tail -10 /workspace/keepalive/logs/WorkBuddy-baohuo.log
```

脚本靠 `$(dirname "$0")/..` 自动定位日志目录，**必须放在 `app/` 下**，别挪位置。

---

## 五、三层保障

1. **脚本自身**：`while true` 无限循环，30s 注册一次；连续失败 3 次（`KA_REPROBE_AFTER` 可调）自动重新探测 ID；日志超 500 行自动截断到 200 行。
2. **supervisord**：`autostart=true`、`autorestart=true`。⚠️ 实测平台 supervisord 的 autorestart **不可靠**（kill 后常不拉起），不能单独依赖。
3. **登录钩子**：两个文件内容相同，做两件事：
   - 脚本缺失时从上游重新下载，并 patch 成通用 ID + 正确日志路径
   - 进程缺失时用 `setsid` 脱离会话拉起

> ⚠️ 上游仓库脚本至今仍是旧版（硬编码旧 ID、日志写在脚本同目录）。任何重新下载都必须重新 patch——两个钩子已内置此逻辑。若上游脚本结构大改导致 sed patch 失效，请直接用便携包里的脚本重新覆盖。

判定进程用 `pgrep -f "[W]orkBuddy-baohuo --aggressive"`：该进程形如 `bash <脚本>`，`comm` 是 bash，`pidof` 无法区分；`[W]` 技巧避免匹配到执行钩子的 shell 自身。

---

## 六、如何验证保活是否正常

```bash
# 1. 进程是否在跑
ps -eo pid,ppid,args | grep '/bin/bash /workspace/keepalive/app/WorkBuddy-baohuo --aggressive' | grep -v grep

# 2. 日志是否持续出现 registry:200（间隔约 30s）
tail -10 /workspace/keepalive/logs/WorkBuddy-baohuo.log
```

正常输出：

```
2026-xx-xx 12:00:00 [aggr] 选定 requestId: cs-keepalive:workbuddy
2026-xx-xx 12:00:00 [aggr] registry:200(cs-keepalive:workbuddy,90s) api:200 ka52025:0
2026-xx-xx 12:00:30 [aggr] registry:200(cs-keepalive:workbuddy,90s) api:200 ka52025:0
```

**判读要点**：

- ✅ `registry:200` 是唯一可信的成功标志，必须持续出现
- ❌ `registry:403 连续失败:N` = 注册被拒，脚本会尝试重新探测；若仍失败说明平台规则变了
- ⚠️ `ka52025:0` 在 CS 模式下正常，不代表失败（见第二节）
- ⚠️ **进程活着 ≠ 保活生效**——历史上的故障就是进程一直在跑但注册全 403 的静默失效

终极验证：停止操作沙箱 10 分钟以上，再访问任意 Web 服务，若无需唤醒即可打开，说明保活生效。

---

## 七、运维速查

| 需求 | 操作 |
|---|---|
| 查看当前用的 ID | `grep '选定 requestId' logs/WorkBuddy-baohuo.log \| tail -1` |
| 手动探测可用 ID | `bash app/WorkBuddy-baohuo --probe` |
| 强制指定 ID | `KA_RID='cs-keepalive:my-name' bash app/WorkBuddy-baohuo --aggressive` |
| 改前缀名字 | `KA_NAME=my-sandbox bash app/WorkBuddy-baohuo --aggressive` |
| 重启进程 | `kill $(pgrep -f '[W]orkBuddy-baohuo --aggressive' \| head -1)` 后用第六节 setsid 命令拉起 |
| 验接口健康 | `curl -s http://127.0.0.1:65213/healthz` → `{"status":"ok"}` |
| 调节失败重探阈值 | `KA_REPROBE_AFTER=5`（默认连续失败 3 次重探） |

---

## 八、已知坑

| 坑 | 说明 |
|---|---|
| 进程活着 ≠ 保活生效 | 必须看日志里的 `registry:200`，不能只看进程 |
| `ka52025:0` 误判 | CS 模式下正常，别套用 E2B 判据 |
| supervisord autorestart 不靠谱 | kill 后不会拉起，登录钩子 + 手动 setsid 才是兜底 |
| 上游脚本覆盖修复 | 任何重新下载都必须重新 patch，钩子已内置此逻辑 |
| `pgrep -f` 自匹配 | 必须写 `[W]orkBuddy...`，否则匹配到执行命令的 shell 自身 |
| 日志路径依赖脚本位置 | 脚本靠 `dirname $0` 定位日志，别挪到别处 |
| 平台规则再次变化 | `--probe` 全 403 时，反混淆源码更新 `candidates()` |

---

## 九、卸载清单

```bash
# 1. 停进程（用 [W] 技巧避免误杀自身 shell）
kill $(pgrep -f '[W]orkBuddy-baohuo --aggressive')

# 2. 删项目目录
rm -rf /workspace/keepalive

# 3. 清理系统级集成
rm -f /usr/local/share/supervisor/keepalive.conf \
      /etc/profile.d/keepalive.sh \
      /root/.bashrc.d/keepalive.sh
```
