# 关掉它你会失去：Goodnotes 手写笔记与 PDF 批注客户端。
#
# 和 Cubox 一样只在 Mac App Store 发行（没有 cask），走 masApps；前提与首次获取的确认见 cubox.nix。
# 笔记靠应用自己的 iCloud 同步，不进仓库。
{
  den.aspects.app.goodnotes.darwin.homebrew.masApps.Goodnotes = 1444383602;
}
