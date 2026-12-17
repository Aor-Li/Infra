# 提供：Python——常驻的解释器与 uv，以及 Env 里锁定版本的 Python 和按锁文件同步的 venv。
#
# 两面的关系见 clang.nix 开头。devenv 一面包装 devenv 内置的 languages.python：解释器来自
# nixpkgs 的 python3XX，包一律由 uv 按 `project` 目录里的 pyproject.toml + uv.lock 同步进
# $DEVENV_STATE/venv；选项在 aor.env.python。
#
# 包交给 uv 而不是 nixpkgs：torch 等按 PyTorch index 安装，和上游 CI 用的是同一批 wheel（例如
# flash-attention 用 torch 的 cu130 wheel）；同一份通用锁在 Linux 上解析成 CUDA 版，在 macOS 上解析成
# CPU 版。否掉的做法是 torch 也从 nixpkgs 拿（cudaSupport）：版本很难对齐上游 CI 的矩阵，还要依赖
# CUDA cache 或者自己编译 torch。
{
  den.aspects.dev.lang.python.homeManager =
    { pkgs, ... }:
    let
      python = pkgs.python3.withPackages (
        ps: with ps; [
          pip
        ]
      );
    in
    {
      home.packages = [
        python
        pkgs.uv # 项目/工具级的包与解释器管理
      ];
    };

  den.aspects.dev.lang.python.devenv =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.aor.env.python;

      attr = "python" + lib.replaceStrings [ "." ] [ "" ] cfg.version;

      plugins = {
        ruff = pkgs.ruff;
        basedpyright = pkgs.basedpyright;
        pyright = pkgs.pyright;
      };
    in
    {
      options.aor.env.python = {
        version = lib.mkOption {
          type = lib.types.str;
          default = "3.12";
          description = "Python 主.次版本，映射到 nixpkgs 的 python3XX。";
        };

        project = lib.mkOption {
          type = lib.types.str;
          default = config.devenv.root;
          defaultText = lib.literalExpression "config.devenv.root";
          description = ''
            pyproject.toml 与 uv.lock 所在目录。Project 把它指向自己在 Infra 里的目录，
            锁文件因此跟着 Infra 提交，而不是落在上游仓库里。
          '';
        };

        syncArgs = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ "--locked" ];
          description = "附加给 uv sync 的参数。默认 --locked：锁文件与 pyproject 不一致时直接报错，不静默改锁。";
        };

        plugins = lib.mkOption {
          type = lib.types.listOf (lib.types.enum (lib.attrNames plugins));
          default = [ ];
          description = "附加的独立工具（不进 venv）。需要在 venv 里运行的工具（pytest / ipython）写进 pyproject。";
        };
      };

      config = {
        languages.python = {
          enable = true;
          package =
            pkgs.${attr} or (throw "aor.env.python.version = \"${cfg.version}\"：当前 nixpkgs 没有 ${attr}");
          directory = cfg.project;
          venv.enable = true;
          uv = {
            enable = true;
            sync.enable = true;
            sync.arguments = cfg.syncArgs;
          };
          # PyPI 上 manylinux wheel（torch 等）需要的系统库，只给这几个。不用内置的 manylinux.enable，
          # 也不用默认的整个 profile：前者带了一份老 glibc，后者会把 nix 版 libcudart/libcublas 等排到
          # wheel 自带的 CUDA 库前面。它们都会被加到 python 包装器 LD_LIBRARY_PATH 的最前面，并传给子进程。
          libraries = lib.optionals pkgs.stdenv.hostPlatform.isLinux [
            config.stdenv.cc.cc.lib # libstdc++，与本环境的编译器同一版本
            pkgs.zlib
          ];
          # LSP 由 plugins 决定，不用内置的默认 pyright。
          lsp.enable = false;
        };

        packages = map (n: plugins.${n}) cfg.plugins;

        # 内置的 uv sync 只按 pyproject.toml 的哈希决定要不要重跑；只改了 uv.lock（如 uv lock --upgrade）时补跑一次。
        tasks."aor:python:lock-sync" = {
          description = "uv.lock 变化后重新同步 venv";
          after = [ "devenv:python:uv" ];
          before = [ "devenv:enterShell" ];
          exec = ''
            cd ${lib.escapeShellArg cfg.project}
            uv sync -p ${config.languages.python.package.interpreter} ${lib.escapeShellArgs cfg.syncArgs}
            sha256sum uv.lock > "$DEVENV_STATE/uv.lock.sha256"
          '';
          status = ''cd ${lib.escapeShellArg cfg.project} && sha256sum -c --status "$DEVENV_STATE/uv.lock.sha256" 2>/dev/null'';
        };
      };
    };
}
