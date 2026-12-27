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

# ---------- 决定 8：easytier 版本自动跟随最新 release ----------
# easytier/Makefile 无 PKG_SOURCE_URL（Build/Prepare 里写死 wget），UPDATE_VERSION 解析不了；
# 故直接改 version.mk（EASYTIER_VERSION 为核心包与 UI 的唯一版本源）。
# 任一环节失败都保留仓库自带版本，不中断构建。
if [ -f package/luci-app-easytier/version.mk ]; then
	ET_TAG=$(curl -sL --max-time 30 https://api.github.com/repos/EasyTier/EasyTier/releases/latest | jq -r '.tag_name // empty' 2>/dev/null || true)
	ET_VER=${ET_TAG#v}
	if echo "$ET_VER" | grep -qE '^[0-9]+(\.[0-9]+)*$'; then
		# 按 Makefile 的下载命名校验 aarch64 附件存在，防止构建期 wget 失败
		ET_CODE=$(curl -sL --max-time 30 -o /dev/null -w '%{http_code}' "https://github.com/EasyTier/EasyTier/releases/download/${ET_TAG}/easytier-linux-aarch64-v${ET_VER}.zip" || true)
		if [ "$ET_CODE" = '200' ]; then
			sed -i "s/^EASYTIER_VERSION=.*/EASYTIER_VERSION=${ET_VER}/" package/luci-app-easytier/version.mk
			echo "easytier: version.mk -> ${ET_VER} (${ET_TAG})"
		else
			echo "easytier: ${ET_TAG} 的 aarch64 附件检查未通过（HTTP ${ET_CODE:-无响应}），保留 version.mk"
		fi
	else
		echo "easytier: 最新 tag 查询失败（${ET_TAG:-空}），保留 version.mk"
	fi
fi