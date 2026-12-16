{ den, ... }:
{
  # 网易云音乐不在这里：官方 DMG 挂载时会弹「此磁盘映像可能有问题」的确认框，
  # brew 非交互的 hdiutil attach 直接被取消，cask 装不上也升级不了（会拖垮 switch），
  # 因此保持手动安装。上游修好后再加回 neteasemusic cask。
  #
  # 小红书也不在这里：它没有 macOS 原生版，也没有 cask，只有 App Store 里的 iOS 版
  # （id 741292507，Apple 芯片可装）。mas 装不了 iOS 应用，所以无法声明，保持在 App Store 手动安装。
  den.aspects.app.media.includes = [
    den.aspects.app.media.bilibili
    den.aspects.app.media.shottr
  ];
}
