#!/usr/bin/env bash
# ============================================================
# 全宇宙恒等系统 · 真实多节点分发（智能自动接入实际分发接口）
# ------------------------------------------------------------
# 作用：
#   1) 自动检测工作站上可用的真实分发凭据 / CLI
#   2) 按可用接口真实分发（Surge CLI / GitHub / Cloudflare Worker /
#      Cloudflare Pages / doubaoapps / Render / 阿里云 OSS）
#   3) 分发后对每个节点做真实 HTTP 探测（状态码 / 延迟 / 指纹 / 版本）
#   4) 输出 nodes.json 报告 + 控制台矩阵
# 用法：
#   ./multinode.sh            # 检测 + 真实分发 + 探测 + 报告
#   ./multinode.sh --check    # 只检测接口与探测，不分发
#   ./multinode.sh --probe    # 只探测并生成报告
# ============================================================
set -u

APP_DIR="$(cd "$(dirname "$0")" && pwd)"
PUBLISH_DIR="/tmp/uv2_publish"
REPORT="$APP_DIR/nodes.json"
BACKEND="https://universal-pay-alipay.onrender.com"
MODE="deploy"
[ "${1:-}" = "--check" ] && MODE="check"
[ "${1:-}" = "--probe" ] && MODE="probe"

G(){ echo -e "\033[32m[OK]\033[0m $*"; }
Y(){ echo -e "\033[33m[..]\033[0m $*"; }
R(){ echo -e "\033[31m[FAIL]\033[0m $*"; }

CF_TOKEN="${CF_TOKEN:-$(cat "$HOME/.ues_cf_token" 2>/dev/null)}"
CF_ACCOUNT="46d9f2f07b15e133ac141b593d60f241"
APP_ID="app_17f4htz1kfy"

# ---------- 1. 接口自动检测 ----------
declare -a OK_IFACES=() MISS_IFACES=()
chk(){ # chk <名称> <命令...>
  local name="$1"; shift
  if "$@" >/dev/null 2>&1; then OK_IFACES+=("$name"); else MISS_IFACES+=("$name"); fi
}
Y "扫描本机真实分发接口…"
have_surge=0; command -v surge >/dev/null 2>&1 && have_surge=1
have_git=0;   command -v git >/dev/null 2>&1 && have_git=1
have_wrangler=0; command -v wrangler >/dev/null 2>&1 && have_wrangler=1
have_lark=0;  command -v lark-cli >/dev/null 2>&1 && have_lark=1

echo "  接口矩阵:"
printf "   %-26s %s\n" "Surge CLI (5 节点)"  "$([ $have_surge = 1 ] && echo '已接入' || echo '未安装')"
printf "   %-26s %s\n" "GitHub git push (2)"  "$([ $have_git = 1 ] && echo '已接入' || echo '未安装')"
printf "   %-26s %s\n" "Cloudflare wrangler (2)" "$([ $have_wrangler = 1 ] && [ -n "$CF_TOKEN" ] && echo '已接入' || echo '缺 wrangler/token')"
printf "   %-26s %s\n" "doubaoapps lark-cli (1)" "$([ $have_lark = 1 ] && echo '已接入' || echo '未安装')"
printf "   %-26s %s\n" "Render auto-build (2)"   "已接入（git push 触发）"
printf "   %-26s %s\n" "阿里云 OSS (1)"          "$([ -n "${ALIYUN_BUCKET:-}" ] && echo '已接入' || echo '可选')"

# ---------- 2. 真实分发 ----------
if [ "$MODE" = "deploy" ]; then
  Y "开始真实分发（复用 deploy_stable.sh 的全部真实接口）…"
  bash "$APP_DIR/deploy_stable.sh" || R "deploy_stable.sh 存在失败项"
  Y "补发 Cloudflare Pages（wrangler pages deploy）…"
  if [ -d "$PUBLISH_DIR" ] && [ $have_wrangler = 1 ] && [ -n "$CF_TOKEN" ]; then
    cp "$APP_DIR"/index.html "$APP_DIR"/sw.js "$APP_DIR"/build-stamp.html "$APP_DIR"/remote.html "$PUBLISH_DIR"/ 2>/dev/null
    ( cd "$PUBLISH_DIR" && CLOUDFLARE_API_TOKEN="$CF_TOKEN" CLOUDFLARE_ACCOUNT_ID="$CF_ACCOUNT" \
      wrangler pages deploy . --project-name universal-system --branch main --commit-dirty=true ) >/dev/null 2>&1 \
      && G "Cloudflare Pages 已发布" || R "Cloudflare Pages 发布失败"
  else
    Y "跳过 Pages（缺 wrangler 或 token）"
  fi
fi

# ---------- 3. 真实节点探测 ----------
Y "探测各节点（真实 HTTP + 指纹）…"
if command -v python3 >/dev/null 2>&1; then
  python3 - "$REPORT" "$BACKEND" "$APP_DIR/index.html" <<'PY'
import sys, json, hashlib, time, urllib.request, socket
report_path, backend, local_html = sys.argv[1], sys.argv[2], sys.argv[3]
NODES = [
 ("surge-final","Surge · final","Surge CLI","surge ./deploy universal-system-final.surge.sh","https://universal-system-final.surge.sh/index.html"),
 ("surge-latest","Surge · latest","Surge CLI","surge ./deploy universal-system-latest.surge.sh","https://universal-system-latest.surge.sh/index.html"),
 ("surge-main","Surge · main","Surge CLI","surge ./deploy universal-system.surge.sh","https://universal-system.surge.sh/index.html"),
 ("surge-deploy","Surge · deploy","Surge CLI","surge ./deploy universal-system-deploy.surge.sh","https://universal-system-deploy.surge.sh/index.html"),
 ("surge-equality","Surge · equality","Surge CLI","surge ./deploy universal-equality.surge.sh","https://universal-equality.surge.sh/index.html"),
 ("cf-pages","Cloudflare Pages","CF Pages","wrangler pages deploy","https://universal-system.pages.dev/index.html"),
 ("cf-worker","Cloudflare Worker","CF Workers","wrangler deploy","https://universal-equality.universal-equality.workers.dev/index.html"),
 ("render-static","Render Static","Render","git push → auto build","https://universal-system-v3.onrender.com/index.html"),
 ("github-pages","GitHub Pages（入口）","GitHub","git push gh-pages","https://littlezombie241314.github.io/universal-system-v2/"),
 ("doubaoapps","doubaoapps","doubaoapps","lark-cli apps +deploy","https://xb4r414nb9.doubaoapps.com/app/app_17f4htz1kfy/"),
]
try:
    raw = open(local_html,"rb").read()
    target_md5 = hashlib.md5(raw).hexdigest()[:8]
    import re
    m = re.search(rb"v1\.\d+\.\d+", raw)
    target_ver = m.group(0).decode() if m else "—"
    target_size = len(raw)
except Exception:
    target_md5, target_ver, target_size = "", "—", 0

rows = []
for nid, name, plat, iface, url in NODES:
    rec = dict(id=nid, name=name, platform=plat, iface=iface, url=url)
    t0 = time.time()
    try:
        req = urllib.request.Request(url + ("&" if "?" in url else "?") + "_t=%d" % time.time(),
                                     headers={"User-Agent":"UES-NodeProbe/1.0","Cache-Control":"no-cache"})
        with urllib.request.urlopen(req, timeout=20) as r:
            body = r.read()
            rec.update(status=r.status, online=True, ms=int((time.time()-t0)*1000),
                       bytes=len(body), md5=hashlib.md5(body).hexdigest()[:8])
            if nid in ("doubaoapps","github-pages"):
                rec["md5Match"] = None
            else:
                rec["md5Match"] = (rec["md5"] == target_md5) if target_md5 else None
            import re
            mm = re.search(r"v1\.\d+\.\d+", body.decode("utf8","ignore"))
            rec["version"] = mm.group(0) if mm else "—"
    except Exception as e:
        rec.update(status=0, online=False, ms=int((time.time()-t0)*1000), bytes=0,
                   md5="—", version="—", md5Match=False, error=str(e)[:60])
    rows.append(rec)

online = sum(1 for r in rows if r["online"])
cmp_rows = [r for r in rows if r["md5Match"] is not None]
matched = sum(1 for r in cmp_rows if r["md5Match"])
data = {
  "success": True, "mode": "multinode-report",
  "target": {"version": target_ver, "md5": target_md5, "size": target_size, "source": "local-build"},
  "summary": {"total": len(rows), "online": online, "md5Match": matched,
              "comparable": len(cmp_rows), "consistent": len(cmp_rows)>0 and matched==len(cmp_rows),
              "avgMs": int(sum(r["ms"] for r in rows)/len(rows))},
  "nodes": rows,
  "interfaces": ["Surge CLI","GitHub git push","Cloudflare Workers","Cloudflare Pages","doubaoapps lark-cli","Render auto-build"],
  "ts": int(time.time()*1000)
}
open(report_path,"w",encoding="utf-8").write(json.dumps(data, ensure_ascii=False, indent=2))
print("  目标: %s · %s · %d 字节" % (target_ver, target_md5, target_size))
for r in rows:
    flag = "✅" if r["online"] and r["md5Match"] is not False else ("⚠️" if r["online"] else "✕")
    print("  %s %-16s %-20s %5dms  %s  %s" % (flag, r["name"], r["platform"], r["ms"], r.get("md5","—"), r.get("version","—")))
s = data["summary"]
print("  节点 %d/%d 在线 · 指纹 %d/%d 一致 · %s" % (s["online"], s["total"], s["md5Match"], s["comparable"], "全部一致" if s["consistent"] else "存在差异"))
PY
  G "报告已写入 $REPORT"
else
  Y "本机无 python3，跳过探测"
fi

# ---------- 4. 后端实时探针交叉核对 ----------
Y "核对后端实时探针 $BACKEND/api/deploy/nodes …"
curl -s -m 60 "$BACKEND/api/deploy/nodes?refresh=1" -o /tmp/backend_nodes.json 2>/dev/null
if [ -s /tmp/backend_nodes.json ]; then
  head -c 320 /tmp/backend_nodes.json; echo
  G "后端探针可用（页面「真实多节点分发」面板即读此接口）"
else
  R "后端探针不可达（页面会显示探测失败，可稍后重试）"
fi

Y "完成。真实分发接口：" "${OK_IFACES[*]:-见上方矩阵}"