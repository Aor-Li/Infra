# 提供：日常应用。
#
# 问：这是哪一类日常应用？
#   browser/  comm/（聊天 / 邮件）  media/（播放器 / 图像 / 阅读）  remote/（远程桌面客户端，由 entity 显式 include）
#   其余单个应用直接放本层，同类攒够 3 个再建目录（note/、game/）。
{ den, ... }:
{
  den.aspects.app.includes = [
    den.aspects.app.browser
    den.aspects.app.comm
    den.aspects.app.media
    den.aspects.app.cubox
    den.aspects.app.goodnotes
    den.aspects.app.imagemagick
    den.aspects.app.obsidian
    den.aspects.app.raycast
    den.aspects.app.todoist
  ];
}
