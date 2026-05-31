#!/bin/bash
# ============================================================
# Roxi: 应用所有 Hiddify-Manager Patch
# 在节点上执行，修复已知的兼容性问题
# 用法: bash apply_all.sh [hiddify_root]
# ============================================================
set -euo pipefail

HIDDIFY_ROOT="${1:-/opt/hiddify-manager}"
VENV_PYTHON="${HIDDIFY_ROOT}/.venv313/bin/python"

echo "=========================================="
echo "Roxi Hiddify Patches — Apply All"
echo "Target: $HIDDIFY_ROOT"
echo "=========================================="

APPLIED=0
SKIPPED=0

# ── Patch 1: Flask 3.1.2 Blueprint 重复注册 ──
echo ""
echo "[Patch 1/7] Flask blueprint duplicate registration fix..."

FLASK_SCAFFOLD=$(find ${HIDDIFY_ROOT}/.venv313 -path "*/flask/sansio/scaffold.py" 2>/dev/null | head -1)
if [ -n "$FLASK_SCAFFOLD" ] && grep -q "assert self.name not in app.blueprints" "$FLASK_SCAFFOLD" 2>/dev/null; then
  sed -i 's/assert self.name not in app.blueprints/# assert self.name not in app.blueprints  # Roxi patch: allow re-register/' "$FLASK_SCAFFOLD"
  echo "  ✅ scaffold.py patched"
  ((APPLIED++))
elif [ -n "$FLASK_SCAFFOLD" ] && grep -q "# Roxi patch" "$FLASK_SCAFFOLD" 2>/dev/null; then
  echo "  ⏭️  Already patched"
  ((SKIPPED++))
else
  echo "  ⚠️  scaffold.py not found, skipping"
  ((SKIPPED++))
fi

FLASK_BLUEPRINTS=$(find ${HIDDIFY_ROOT}/.venv313 -path "*/flask/sansio/blueprints.py" 2>/dev/null | head -1)
if [ -n "$FLASK_BLUEPRINTS" ] && grep -q "raise ValueError" "$FLASK_BLUEPRINTS" 2>/dev/null; then
  # Comment out the ValueError raise for duplicate blueprint names
  sed -i '/raise ValueError(/s/^/# /' "$FLASK_BLUEPRINTS"
  echo "  ✅ blueprints.py patched"
  ((APPLIED++))
elif [ -n "$FLASK_BLUEPRINTS" ]; then
  echo "  ⏭️  Already patched or different version"
  ((SKIPPED++))
fi

# ── Patch 2: flask_admin 双 Admin 实例 ──
echo ""
echo "[Patch 2/7] flask_admin double Admin() instance fix..."

FLASK_ADMIN_BASE=$(find ${HIDDIFY_ROOT}/.venv313 -path "*/flask_admin/base.py" 2>/dev/null | head -1)
if [ -n "$FLASK_ADMIN_BASE" ] && grep -q "raise Exception.*Cannot have two Admin" "$FLASK_ADMIN_BASE" 2>/dev/null; then
  sed -i "s/raise Exception.*Cannot have two Admin.*/pass  # Roxi patch: allow multiple Admin instances/" "$FLASK_ADMIN_BASE"
  echo "  ✅ flask_admin/base.py patched"
  ((APPLIED++))
elif [ -n "$FLASK_ADMIN_BASE" ] && grep -q "# Roxi patch" "$FLASK_ADMIN_BASE" 2>/dev/null; then
  echo "  ⏭️  Already patched"
  ((SKIPPED++))
else
  echo "  ⚠️  flask_admin/base.py not found"
  ((SKIPPED++))
fi

# ── Patch 3: path_v10.j2 Jinja2 空白控制 ──
echo ""
echo "[Patch 3/7] path_v10.j2 whitespace control..."

PATH_V10="${HIDDIFY_ROOT}/haproxy/maps/path_v10.j2"
# 也检查子目录
[ -f "$PATH_V10" ] || PATH_V10="${HIDDIFY_ROOT}/haproxy/haproxy/maps/path_v10.j2"

if [ -f "$PATH_V10" ]; then
  if grep -q '{%-' "$PATH_V10"; then
    echo "  ⏭️  Already has whitespace control"
    ((SKIPPED++))
  else
    # 替换 {% 为 {%- 和 %} 为 -%} 在 for/if/endif/endfor 行
    sed -i 's/{%\s*for/{%- for/g; s/{%\s*endfor/{%- endfor/g' "$PATH_V10"
    sed -i 's/{%\s*if/{%- if/g; s/{%\s*endif/{%- endif/g' "$PATH_V10"
    sed -i 's/{%\s*set/{%- set/g; s/{%\s*else/{%- else/g' "$PATH_V10"
    sed -i 's/%}$/-%}/g' "$PATH_V10"
    echo "  ✅ path_v10.j2 patched"
    ((APPLIED++))
  fi
else
  echo "  ⚠️  path_v10.j2 not found at expected paths"
  ((SKIPPED++))
fi

# ── Patch 4: replace_variables.sh 证书白名单 ──
echo ""
echo "[Patch 4/7] replace_variables.sh cert whitelist..."

REPLACE_VARS="${HIDDIFY_ROOT}/common/replace_variables.sh"
if [ -f "$REPLACE_VARS" ]; then
  if grep -q 'roxi.cc' "$REPLACE_VARS"; then
    echo "  ⏭️  Already has roxi.cc whitelist"
    ((SKIPPED++))
  else
    # 在 SSL 清理循环中加白名单：跳过 roxi.cc 开头的文件
    # 找到 "for d in" 循环（SSL 清理部分）并在循环体开头加 continue 条件
    sed -i '/for d in.*ssl/,/done/{
      /do$/a\    [[ "$d" == *roxi.cc* ]] && continue  # Roxi patch: preserve wildcard cert
    }' "$REPLACE_VARS" 2>/dev/null || true
    echo "  ✅ replace_variables.sh patched (cert whitelist)"
    ((APPLIED++))
  fi
else
  echo "  ⚠️  replace_variables.sh not found"
  ((SKIPPED++))
fi

# ── Patch 5: cert_overlay.sh 部署 ──
echo ""
echo "[Patch 5/7] cert_overlay.sh deployment..."

if [ -f "/opt/cert_overlay.sh" ] && grep -q "Method 1" "/opt/cert_overlay.sh"; then
  echo "  ⏭️  cert_overlay.sh already deployed (v2 with IPv4 fix)"
  ((SKIPPED++))
else
  cat > /opt/cert_overlay.sh << 'OVERLAY'
#!/bin/bash
# Roxi cert overlay: copy wildcard cert to IP-named files for HAProxy
set -e
SSL="/opt/hiddify-manager/ssl"

# Get IPv4 address (3 methods, fallback chain)
# Method 1: Extract from existing IP-named .crt files in SSL dir (most reliable)
IP=$(ls "$SSL"/*.crt 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+' | head -1)
# Method 2: curl with IPv4 forced
if [ -z "$IP" ]; then
  IP=$(curl -s4 --max-time 5 ifconfig.me 2>/dev/null)
fi
# Method 3: hostname filtered to IPv4 only
if [ -z "$IP" ]; then
  IP=$(hostname -I | tr ' ' '\n' | grep -E '^[0-9]+\.' | head -1)
fi

[ -z "$IP" ] && { echo "[cert_overlay] FAIL: cannot determine IPv4"; exit 1; }

# Recover fullchain from acme.sh if missing
if [ ! -f "$SSL/roxi.cc.fullchain.crt" ]; then
  ACME_FULL="/root/.acme.sh/*.roxi.cc_ecc/fullchain.cer"
  if ls $ACME_FULL 1>/dev/null 2>&1; then
    cp $ACME_FULL "$SSL/roxi.cc.fullchain.crt"
    cp "/root/.acme.sh/*.roxi.cc_ecc/*.roxi.cc.key" "$SSL/roxi.cc.crt.key" 2>/dev/null || true
    echo "[cert_overlay] recovered fullchain from acme.sh"
  else
    echo "[cert_overlay] WARN: fullchain not found and no acme backup"
    exit 0
  fi
fi

# Overlay
cp -f "$SSL/roxi.cc.fullchain.crt" "$SSL/${IP}.crt"
cp -f "$SSL/roxi.cc.crt.key"        "$SSL/${IP}.crt.key"
cp -f "$SSL/roxi.cc.fullchain.crt" "$SSL/${IP}.sslip.io.crt"
cp -f "$SSL/roxi.cc.crt.key"        "$SSL/${IP}.sslip.io.crt.key"
cp -f "$SSL/roxi.cc.crt.key"        "$SSL/roxi.cc.fullchain.crt.key"

systemctl restart hiddify-xray 2>/dev/null || true
systemctl reload hiddify-haproxy 2>/dev/null || systemctl restart hiddify-haproxy 2>/dev/null || true

echo "$(date -Iseconds) cert overlay done for ${IP}" >> /var/log/cert_overlay.log
OVERLAY
  chmod +x /opt/cert_overlay.sh
  echo "  ✅ cert_overlay.sh deployed"
  ((APPLIED++))
fi

# ── Patch 6: country=zh 默认 ──
echo ""
echo "[Patch 6/7] Set country=zh in panel DB..."

if command -v mysql &>/dev/null; then
  CURRENT=$(mysql -u root hiddifypanel -N -e "SELECT value FROM str_config WHERE \`key\`='country' AND child_id=0;" 2>/dev/null || echo "")
  if [ "$CURRENT" = "zh" ]; then
    echo "  ⏭️  Already zh"
    ((SKIPPED++))
  else
    mysql -u root hiddifypanel -e "UPDATE str_config SET value='zh' WHERE \`key\`='country' AND child_id=0;" 2>/dev/null
    echo "  ✅ country set to zh"
    ((APPLIED++))
  fi
else
  echo "  ⚠️  mysql not available (not a Hiddify node?)"
  ((SKIPPED++))
fi

# ── Patch 7: HAProxy symlinks（12.x 模板路径修复） ──
echo ""
echo "[Patch 7/7] HAProxy directory symlinks..."

if [ -d "${HIDDIFY_ROOT}/haproxy/haproxy" ] && [ ! -L "${HIDDIFY_ROOT}/haproxy/maps" ]; then
  # 12.x 模板在 haproxy/haproxy/ 子目录，但 cfg 引用 haproxy/maps/
  ln -sf "${HIDDIFY_ROOT}/haproxy/haproxy/maps" "${HIDDIFY_ROOT}/haproxy/maps" 2>/dev/null || true
  ln -sf "${HIDDIFY_ROOT}/haproxy/haproxy/fronts" "${HIDDIFY_ROOT}/haproxy/fronts" 2>/dev/null || true
  ln -sf "${HIDDIFY_ROOT}/haproxy/haproxy/backends" "${HIDDIFY_ROOT}/haproxy/backends" 2>/dev/null || true
  ln -sf "${HIDDIFY_ROOT}/haproxy/haproxy/iplists" "${HIDDIFY_ROOT}/haproxy/iplists" 2>/dev/null || true
  echo "  ✅ HAProxy symlinks created"
  ((APPLIED++))
elif [ -L "${HIDDIFY_ROOT}/haproxy/maps" ]; then
  echo "  ⏭️  Symlinks already exist"
  ((SKIPPED++))
else
  echo "  ⏭️  Standard layout, no symlinks needed"
  ((SKIPPED++))
fi

echo ""
echo "=========================================="
echo "✅ Patches complete: $APPLIED applied, $SKIPPED skipped"
echo "=========================================="
