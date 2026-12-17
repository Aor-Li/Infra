# Project（项目）：Env 的项目维度——一个代码仓所需的开发与工具能力的具名组合，加上该仓特有的配置。
# 一个代码仓对应一个 Project。Project 指 Infra 里的这份组合，上游那个一律叫「代码仓」。
#
# 这一层没有要 include 的东西：Project 不被任何 entity include，它经 devenv class 解析成 flake 输出
# （meta/env-class），由 Runtime 绑定到代码仓。本文件只放说明。
#
# 新建一个 Project：
#   1. 新建 <name>/<name>.nix：在 env.projects.<name> 里写它用哪个 nixpkgs input，
#      在 den.aspects.env.project.<name> 里 include 需要的能力（den.aspects.dev.lang.…），
#      devenv class 里设置 aor.env.<能力>.*，再补上该仓特有的 env、tasks 与 enterTest。
#      enterTest 按能力给出的事实（如 config.aor.env.cuda.buildable）区分模式，自己不写平台判断。
#   2. 有 Python 依赖时：同目录放 pyproject.toml（[tool.uv] package = false），把 aor.env.python.project
#      设为 toString ./.，然后在该目录执行 uv lock。
#   3. 在代码仓目录执行 infra env bind --live <name> 调试，改完即生效；
#      调好后 switch 一次，再执行 infra env bind <name> 绑回固定版本。
#
# 锁定以 Infra 为准：nixpkgs 等外部依赖是根 flake 的 input（rev 写死，锁在 flake.lock），Python 依赖锁在
# 本目录各 Project 的 uv.lock。被绑定代码仓里的 devenv.lock 与 .devenv/ 只是缓存，删掉会重新生成。
#
# 工具链按来源分三块，各自的理由写在提供它的能力里：编译器、nvcc、CUDA 头文件和 Python 解释器来自 nix
# （trait/dev/lang/…），Python 包由 uv 安装（trait/dev/lang/python.nix），libcuda 等驱动库来自宿主机
# （trait/dev/lang/cuda/cuda.nix）。Env 为什么是 den 里的一个 class 见 meta/env-class/default.nix。
{ }
