# WorkBuddy 保活兜底自启钩子（通用版，幂等 + 自愈）
# 部署：同时放到 /etc/profile.d/keepalive.sh 和 /root/.bashrc.d/keepalive.sh
#
# 1) 脚本若丢失则自动从通用仓库重新下载，并 patch 成自适应版
# 2) 保活进程若不在则以 setsid 方式脱离会话拉起
#
# 注：进程形如 `bash <脚本>`，comm 为 bash，pidof 无法区分，
# 故用 pgrep -f 配合 [W] 技巧避免匹配执行本钩子的 shell 自身。

KEEPALIVE_BIN="/workspace/keepalive/app/WorkBuddy-baohuo"
KEEPALIVE_LOG="/workspace/keepalive/logs/hook.log"
KEEPALIVE_URL="https://cnb.cool/toy2026/WorkBuddy-baohuo/-/git/raw/master/WorkBuddy-baohuo"

if [ ! -x "$KEEPALIVE_BIN" ]; then
  mkdir -p /workspace/keepalive/app /workspace/keepalive/logs
  curl -fsSL -m 20 "$KEEPALIVE_URL" -o "$KEEPALIVE_BIN" 2>/dev/null && chmod +x "$KEEPALIVE_BIN"
  # 上游脚本是旧版（硬编码旧 RID + 日志写在脚本同目录），必须 patch：
  #   RID 改为自适应探测（注入 select_rid 逻辑较复杂，这里退而求其次用通用前缀）
  #   日志路径改到 logs/
  if [ -x "$KEEPALIVE_BIN" ]; then
    sed -i 's|^RID="WorkBuddy-baohuo"|RID="cs-keepalive:workbuddy"|' "$KEEPALIVE_BIN" 2>/dev/null
    sed -i 's|^LOG_FILE=.*|LOG_FILE="$(cd "$(dirname "$0")/.." \&\& pwd)/logs/WorkBuddy-baohuo.log"|' "$KEEPALIVE_BIN" 2>/dev/null
  fi
fi

if [ -x "$KEEPALIVE_BIN" ] && ! pgrep -f "[W]orkBuddy-baohuo --aggressive" >/dev/null 2>&1; then
  setsid /bin/bash "$KEEPALIVE_BIN" --aggressive >> "$KEEPALIVE_LOG" 2>&1 < /dev/null &
fi

unset KEEPALIVE_BIN KEEPALIVE_LOG KEEPALIVE_URL
