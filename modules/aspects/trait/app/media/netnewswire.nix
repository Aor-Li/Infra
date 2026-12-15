# 关掉它你会失去：NetNewsWire RSS 阅读客户端。
#
# 订阅和文章状态保存在 NAS 上的 FreshRSS（见 entity/devices/ugreen-nas），这里只装客户端。
# 首次连接在客户端里手动完成：账户类型选 FreshRSS，API URL 可填
#   https://ugreen-nas.taila9b4a0.ts.net/api/greader.php（公网 HTTPS，不需要客户端运行 Tailscale）
#   http://ugreen-nas.taila9b4a0.ts.net:18080/api/greader.php（仅 Tailscale 私网，后端无 TLS）
# FreshRSS 网页端要先开启 API 访问，并在用户资料里设置独立的 API 密码。
# 连接凭据存在 Keychain，不进仓库。
{
  den.aspects.app.media.netnewswire.darwin.homebrew.casks = [ "netnewswire" ];
}
