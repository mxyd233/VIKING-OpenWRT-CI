#!/bin/bash
# 私有扩展脚本：被 Scripts/Packages.sh 在末尾 source（工作目录为源码树根 ./wrt/）。
# 承载与本仓库定制相关、与上游无关的逻辑，避免与上游文件冲突。
# 注意：GitHub Actions 的 run 步骤默认 bash -e -o pipefail，以下命令均防御式写法。

# ---------- 决定 7：fake-flow 源码编译集成 ----------
# 官方预编译包仅 x86_64，本仓库目标为 aarch64（IPQ60XX），故从源码编译。
# 源码放在 wrt/ 之外（避免被 OpenWrt 当作包目录扫描到其中的 Makefile），
# 并把 package/fakeflow/Makefile 的 Build/Prepare 改为从 FAKEFLOW_SRC 取源码。
FF_SRC="$GITHUB_WORKSPACE/fakeflow-src"
rm -rf "$FF_SRC" package/fakeflow package/luci-app-fakeflow
git clone --depth=1 --single-branch --branch main https://github.com/lilu0826/fake-flow.git "$FF_SRC"
mkdir -p package/fakeflow
cp "$FF_SRC/packaging/openwrt/Makefile" package/fakeflow/Makefile
cp -r "$FF_SRC/packaging/luci" package/luci-app-fakeflow
# Build/Prepare 源码路径指向 FAKEFLOW_SRC（未设置时回退 ./src，便于本地调试）
sed -i 's#\$(CP) \./src/\*#$(CP) $(if $(FAKEFLOW_SRC),$(FAKEFLOW_SRC),./src)/*#' package/fakeflow/Makefile
grep -q 'FAKEFLOW_SRC' package/fakeflow/Makefile || { echo 'fake-flow Makefile 补丁失败'; exit 1; }
if [ -n "$GITHUB_ENV" ]; then
	echo "FAKEFLOW_SRC=$FF_SRC" >> "$GITHUB_ENV"
fi

# ---------- 决定 8：easytier 版本自动跟随最新 release（下限 2.7.2） ----------
# 源已换成 dong50252409/luci-app-easytier（version.mk 钉 2.7.2，下载源仍为官方 release）；
# 本块继续做自动跟随 + 下限兜底双保险。easytier/Makefile 无 PKG_SOURCE_URL（Build/Prepare
# 里写死 wget），UPDATE_VERSION 解析不了，故直接改 version.mk（核心包与 UI 的唯一版本源）。
# 2026-12-29 二次修订：首次兜底后固件仍是 2.7.0 且日志无从排查（守卫失败时静默跳过），
# 现打印克隆 HEAD、version.mk 改前/改后值，守卫失败也显式报一行。
ET_REPO_DIR="package/luci-app-easytier"
ET_FLOOR=2.7.2
ET_TARGET=$ET_FLOOR
ET_REASON=''
if [ -f "$ET_REPO_DIR/version.mk" ]; then
	echo "easytier: 克隆 HEAD=$(git -C "$ET_REPO_DIR" rev-parse --short HEAD 2>/dev/null || echo '?')，version.mk 改前: $(grep -E '^EASYTIER_VERSION=' "$ET_REPO_DIR/version.mk" 2>/dev/null || echo '无')"
	ET_TAG=$(curl -sL --max-time 30 https://api.github.com/repos/EasyTier/EasyTier/releases/latest | jq -r '.tag_name // empty' 2>/dev/null || true)
	ET_VER=${ET_TAG#v}
	if echo "$ET_VER" | grep -qE '^[0-9]+(\.[0-9]+)*$'; then
		# 按 Makefile 的下载命名校验 aarch64 附件存在，防止构建期 wget 失败
		ET_CODE=$(curl -sL --max-time 30 -o /dev/null -w '%{http_code}' "https://github.com/EasyTier/EasyTier/releases/download/${ET_TAG}/easytier-linux-aarch64-v${ET_VER}.zip" || true)
		if [ "$ET_CODE" = '200' ]; then
			ET_TARGET=$ET_VER
		else
			ET_REASON="${ET_TAG} 的 aarch64 附件检查未通过（HTTP ${ET_CODE:-无响应}）"
		fi
	else
		ET_REASON="最新 tag 查询失败（返回 '${ET_TAG:-空}'）"
	fi
	sed -i "s/^EASYTIER_VERSION=.*/EASYTIER_VERSION=${ET_TARGET}/" "$ET_REPO_DIR/version.mk"
	if [ -n "$ET_REASON" ]; then
		echo "easytier: ${ET_REASON}，回退钉定版本 ${ET_TARGET}"
	else
		echo "easytier: 跟随最新 release ${ET_TAG}"
	fi
	echo "easytier: version.mk 改后: $(grep -E '^EASYTIER_VERSION=' "$ET_REPO_DIR/version.mk" 2>/dev/null || echo '无')"
else
	echo "easytier: 未找到 $ET_REPO_DIR/version.mk，跳过版本改写（请检查 UPDATE_PACKAGE easytier 克隆）"
fi

# ---------- xray-core 版本下限兜底（2026-12-29） ----------
# passwall main 分支生成新形态 freedom 配置，要求 Xray >= 26.12.22；feed 钉 26.11.9，
# UPDATE_VERSION "xray-core" 在 runner 上可能因 API 限流静默失败（同 easytier 的教训）。
# 此处校验：若构建时 xray-core 仍低于 XR_FLOOR，强制升到 XR_FLOOR 并重算源码包哈希。
XR_FILE="./feeds/packages/net/xray-core/Makefile"
XR_FLOOR=26.12.22
if [ -f "$XR_FILE" ]; then
	XR_CUR=$(grep -Po 'PKG_VERSION:=\K.*' "$XR_FILE" 2>/dev/null || echo 0)
	if ! printf '%s\n%s\n' "$XR_FLOOR" "$XR_CUR" | sort -V -C 2>/dev/null; then
		# 先落盘再算哈希：runner 为 bash -e -o pipefail，裸管道失败会中断构建；
		# 下载失败时保留 XR_HASH 为空，走下面的「保留当前版本」分支。
		XR_HASH=''
		XR_TMP="${TMPDIR:-/tmp}/xray-core-${XR_FLOOR}-floor-check.tar.gz"
		if curl -sL --max-time 120 -o "$XR_TMP" "https://codeload.github.com/XTLS/Xray-core/tar.gz/v${XR_FLOOR}?" 2>/dev/null && [ -s "$XR_TMP" ]; then
			XR_HASH=$(sha256sum "$XR_TMP" | cut -d ' ' -f 1)
		fi
		rm -f "$XR_TMP"
		if [ ${#XR_HASH} -eq 64 ]; then
			sed -i "s/^PKG_VERSION:=.*/PKG_VERSION:=${XR_FLOOR}/" "$XR_FILE"
			sed -i "s/^PKG_HASH:=.*/PKG_HASH:=${XR_HASH}/" "$XR_FILE"
			echo "xray-core: ${XR_CUR} 低于下限，强制升至 ${XR_FLOOR}（哈希已重算）"
		else
			echo "xray-core: 下限版本源码包下载失败，保留 ${XR_CUR}（passwall 可能报版本错误）"
		fi
	else
		echo "xray-core: 当前版本 ${XR_CUR} >= 下限 ${XR_FLOOR}，无需处理"
	fi
fi
