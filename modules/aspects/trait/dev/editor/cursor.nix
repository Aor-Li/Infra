# 关掉它你会失去：Cursor 编辑器本体（设置与扩展目前在 UI 里管）。
{
  den.aspects.dev.editor.cursor.darwin = {
    # 上游把 cask `cursor` 改名为 `grok-build-app`（应用改名 Grok Build.app，bundle ID 与
    # 数据目录 ~/.cursor 不变）。写旧名时 brew bundle 认不出已装的新 token，cleanup = "zap"
    # 会把它当未声明的 cask 卸掉。
    homebrew.casks = [ "grok-build-app" ];
  };
}
