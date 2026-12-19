#!/bin/bash
# 由 build/test 脚本从项目根目录载入。
SWIFT_FLAGS=(-swift-version 5 -target "$(uname -m)-apple-macosx13.0" -module-cache-path "$PWD/build/module-cache")
mkdir -p build/module-cache
SWIFT_INCLUDE="$(xcode-select -p)/usr/include/swift"
# 某些 CLT 升级残留两份 SwiftBridging 定义。仅通过本地 VFS 屏蔽旧文件。
if [[ -f "$SWIFT_INCLUDE/module.modulemap" && -f "$SWIFT_INCLUDE/bridging.modulemap" ]] && \
   diff -q <(sed '/^\/\//d; /^[[:space:]]*$/d' "$SWIFT_INCLUDE/module.modulemap") \
           <(sed '/^\/\//d; /^[[:space:]]*$/d' "$SWIFT_INCLUDE/bridging.modulemap") >/dev/null; then
  : > build/empty.modulemap
  cat > build/swift-overlay.yaml <<EOF
{
  'version': 0,
  'roots': [{ 'type': 'file', 'name': '$SWIFT_INCLUDE/module.modulemap',
              'external-contents': '$PWD/build/empty.modulemap' }]
}
EOF
  SWIFT_FLAGS+=(-vfsoverlay "$PWD/build/swift-overlay.yaml" -Xcc -ivfsoverlay -Xcc "$PWD/build/swift-overlay.yaml")
fi
