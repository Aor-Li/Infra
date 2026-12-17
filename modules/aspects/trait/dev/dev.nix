# 提供：开发能力——交互 shell、编辑器、语言工具链、版本控制与独立 CLI。
#
# 问：你与代码交互的哪一环？
#   shell/   交互环境：拿到提示符之后改变你敲命令方式的东西（prompt/ terminal/ multiplexer/ util/）
#   editor/  写代码的地方（EDITOR / VISUAL 在 editor/editor.nix 统一定义）
#   lang/    一个语言或工具链一个叶子：工具链 + LSP + formatter + debugger
#   vcs/     git / lazygit / gh / delta / 签名
#   tool/    独立 CLI：调用完就结束、不与上面任何一环耦合
#
# shell/util/ 与 tool/ 的分界：安装 shell 集成（init hook / 补全 / 别名 / keybind）的归 util
# （yazi 带 `y` 函数），其余归 tool（jq）。
# 开发容器归这里，托管常驻服务的容器归 service/。
{ den, ... }:
{
  den.aspects.dev.includes = [
    den.aspects.dev.shell
    den.aspects.dev.editor
    den.aspects.dev.lang
    den.aspects.dev.vcs
    den.aspects.dev.tool
  ];
}
