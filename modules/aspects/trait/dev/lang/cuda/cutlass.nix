# 关掉它你会失去：Env 里的 CUTLASS / CuTe 头文件路径（给构建系统与 clangd），以及 CuTe DSL 的 editable 安装。
#
# 一个 CUDA 模板库，离开 cuda 没有意义，所以挂在 cuda 下面；只有按需的一面，选项在 aor.env.cutlass。
#
# 版本由 src 决定：vendor 了子模块的 Project（flash-attention）指向子模块，版本跟上游；
# cutlass 自己的 Project 指向 config.devenv.root。
# CuTe DSL 的 wheel（nvidia-cutlass-dsl）仍由 Project 的 pyproject 锁定；dsl 插件只负责把 src 里的 Python 层
# editable 地覆盖进去，并检查 wheel 版本与 src/python/CuTeDSL/requirements-cu13.txt 一致。
{
  den.aspects.dev.lang.cuda.cutlass.devenv =
    { config, lib, ... }:
    let
      cfg = config.aor.env.cutlass;

      includeDirs = [
        "${cfg.src}/include"
        "${cfg.src}/tools/util/include"
      ];

      dslDir = "${cfg.src}/python/CuTeDSL";
      # 必须 --no-build-isolation：_editable_backend 在构建时按当前解释器的 platlib 找 wheel 里的 cutlass._mlir，
      # 隔离构建环境里算出来的是临时目录，装完 import 会找不到 cutlass._mlir。
      dslInstall = ''
        want=$(sed -n 's/^nvidia-cutlass-dsl\[cu13\]==//p' ${lib.escapeShellArg dslDir}/requirements-cu13.txt)
        have=$(python -c 'from importlib.metadata import version; print(version("nvidia-cutlass-dsl"))')
        if [ "$want" != "$have" ]; then
          echo "cutlass: venv 里的 nvidia-cutlass-dsl 是 $have，源码要求 $want：改项目 pyproject 后 uv lock" >&2
          exit 1
        fi
        uv pip install --no-build-isolation --no-deps -e ${lib.escapeShellArg dslDir}
      '';
    in
    {
      options.aor.env.cutlass = {
        src = lib.mkOption {
          type = lib.types.str;
          description = "cutlass 源码目录，必填。vendor 了子模块的 Project 指向子模块，cutlass 自己指向 config.devenv.root。";
        };

        plugins = lib.mkOption {
          type = lib.types.listOf (lib.types.enum [ "dsl" ]);
          default = [ ];
          description = "dsl：提供 cutlass:dsl-install 任务，把 src/python/CuTeDSL 以 editable 方式装进 venv（需要 Project 同时 include dev.lang.python）。";
        };

        includeDirs = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          readOnly = true;
          default = includeDirs;
          description = "头文件目录：cutlass / cute 本体与 tools/util。";
        };

        clangArgs = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          readOnly = true;
          default = map (d: "-I${d}") includeDirs;
          description = "includeDirs 对应的 -I 参数，供 compile_commands 生成器使用；同时以 CUTLASS_CLANG_ARGS 导出。";
        };
      };

      config = lib.mkMerge [
        {
          env.CUTLASS_PATH = cfg.src; # cutlass 自己的约定：Python 接口（cutlass_cppgen）与部分示例读它
          env.CUTLASS_CLANG_ARGS = lib.concatStringsSep " " cfg.clangArgs;
        }

        (lib.mkIf (lib.elem "dsl" cfg.plugins) {
          assertions = [
            {
              assertion = config.aor.env ? python;
              message = "aor.env.cutlass.plugins 含 dsl，需要 Project 同时 include dev.lang.python";
            }
          ];
          tasks."cutlass:dsl-install" = {
            description = "以 editable 方式安装 CuTe DSL 的 Python 层（src/python/CuTeDSL，覆盖 wheel 里的 libs-core）";
            exec = dslInstall;
            # venv 的 PATH / VIRTUAL_ENV 由 devenv:python:uv 导出；单独 `devenv tasks run` 时没有它，python 会落到裸解释器
            after = [ "devenv:python:uv" ];
          };
        })
      ];
    };
}
