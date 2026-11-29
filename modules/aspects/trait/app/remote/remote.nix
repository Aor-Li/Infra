# 问：从这台机器远程操作别的机器，用哪种客户端？
#
# 被控端在 service/remote/；这里只放控制端。entity 按需 include 叶子。
{ den, ... }:
{
  den.aspects.app.remote.includes = [
    den.aspects.app.remote.moonlight
  ];
}
