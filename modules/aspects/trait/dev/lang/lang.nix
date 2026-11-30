# 关掉它你会失去：所有语言与工具链的常驻工具（Global Toolchain）。
#
# 一个语言或工具链一个叶子。Global Toolchain 指 home 层常驻的开发工具集合，不随目录变化；
# 它不是 Env。同一个叶子可以另有按需的一面（devenv class），被 Project include 时才生效，
# 两面互不依赖取值——见 clang.nix 开头与 trait/env/env.nix。
# 只有按需一面的叶子（cuda/）不在下面的列表里：没有常驻内容可 include。
{ den, ... }:
{
  den.aspects.dev.lang.includes = [
    den.aspects.dev.lang.clang
    den.aspects.dev.lang.python
    den.aspects.dev.lang.nix
    den.aspects.dev.lang.node
    den.aspects.dev.lang.rust
  ];
}
