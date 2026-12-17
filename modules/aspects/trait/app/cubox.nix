# 关掉它你会失去：Cubox 稍后读与收藏客户端。
#
# Cubox 的 macOS 版只在 Mac App Store 发行，没有 cask 也没有官方 DMG，所以走 masApps
# （brew bundle 调 mas；mas 本身由 brew bundle 在需要时自动装上）。
# 前提是本机的 App Store 已登录 Apple 账号；该账号第一次获取这个应用时，系统可能弹一次
# Touch ID / 密码确认。账号登录与收藏内容都在应用里，不进仓库。
{
  den.aspects.app.cubox.darwin.homebrew.masApps.Cubox = 1113361350;
}
