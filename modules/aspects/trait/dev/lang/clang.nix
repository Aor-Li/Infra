# 关掉它你会失去：C/C++ 工具链——常驻的 clang / gcc / 调试器，以及 Env 里锁定版本的编译器与 clangd。
#
# 同一个能力的两面：
#   homeManager  Global Toolchain：home 层常驻，不随目录变化，跟随机器的 nixpkgs。
#   devenv       Env 里按需的一面：被某个 Project include 才生效，版本跟随该 Project 的 nixpkgs，
#                选项在 aor.env.cpp。两面互不依赖取值；Env 激活后覆盖 CC / CXX / CLANGD_FLAGS。
{
  den.aspects.dev.lang.clang.homeManager =
    { lib, pkgs, ... }:
    let
      llvm = pkgs.llvmPackages_latest;
      codelldb-wrapper = pkgs.writeShellScriptBin "codelldb" ''
        # 指向 nixpkgs 中 vscode-lldb 插件安装目录下的 adapter 二进制文件
        exec ${pkgs.vscode-extensions.vadimcn.vscode-lldb}/share/vscode/extensions/vadimcn.vscode-lldb/adapter/codelldb "$@"
      '';
      queryDrivers = "/nix/store/*-gcc-*/bin/g++,/nix/store/*-gcc-*/bin/gcc,/nix/store/*-clang-wrapper-*/bin/clang++,/nix/store/*-clang-wrapper-*/bin/clang";
    in
    {
      home.packages = [
        (pkgs.lib.hiPrio llvm.clang)
        (pkgs.lib.lowPrio pkgs.gcc)

        llvm.clang-tools
        llvm.llvm
        llvm.lld

        # build tools
        pkgs.cmake
        pkgs.ninja
        pkgs.gnumake
        pkgs.pkg-config
        pkgs.ccache

        # debug tools
        codelldb-wrapper
        pkgs.gdb
        pkgs.lldb

        # others
        pkgs.binutils
      ]
      # rr 实际只能用于 x86_64-linux，故按平台门控：
      #   - darwin：nixpkgs 直接拒绝求值（not available on hostPlatform）；
      #   - aarch64-linux：meta.platforms 虽列了它，但其 derivation 无条件引用
      #     pkgsi686Linux，求值即报 "i686 Linux package set can only be used
      #     with the x86 family"（nixpkgs 的 meta 不准）。
      # 源仓库未暴露此问题：那边的 dev 特性没落到 darwin / aarch64 主机上。
      ++ lib.optionals (pkgs.stdenv.hostPlatform.system == "x86_64-linux") [
        pkgs.rr
      ];

      home.sessionVariables = {
        # use llvm tools by default
        CC = "${llvm.clang}/bin/clang";
        CXX = "${llvm.clang}/bin/clang++";
        AR = "${llvm.llvm}/bin/llvm-ar";
        AS = "${llvm.llvm}/bin/llvm-as";
        NM = "${llvm.llvm}/bin/llvm-nm";
        RANLIB = "${llvm.llvm}/bin/llvm-ranlib";
        STRIP = "${llvm.llvm}/bin/llvm-strip";
        OBJCOPY = "${llvm.llvm}/bin/llvm-objcopy";
        OBJDUMP = "${llvm.llvm}/bin/llvm-objdump";
        LD = "${llvm.lld}/bin/ld.lld";

        CLANGD_FLAGS = "--query-driver=${queryDrivers} --background-index";
      };

      xdg.configFile."clangd/config.yaml".text = ''
        CompileFlags:
          Compiler: ${llvm.clang}/bin/clang++
          CompilationDatabase: Ancestors

          # 可选：如果你想让 builtin headers 也来自 query-driver（有风险，clangd 文档有警告）
          # BuiltinHeaders: QueryDriver
      '';
    };

  den.aspects.dev.lang.clang.devenv =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.aor.env.cpp;
      inherit (pkgs.stdenv) hostPlatform;

      llvm =
        if cfg.compiler == "clang" && cfg.version != null then
          pkgs."llvmPackages_${cfg.version}"
        else
          pkgs.llvmPackages_latest;

      cc =
        if cfg.compiler == "clang" then
          llvm.clang
        else if cfg.version != null then
          pkgs."gcc${cfg.version}"
        else
          pkgs.gcc;

      stdenv =
        if cfg.compiler == "clang" then
          llvm.stdenv
        else if cfg.version != null then
          pkgs."gcc${cfg.version}Stdenv"
        else
          pkgs.gccStdenv;

      buildTools = {
        cmake = pkgs.cmake;
        ninja = pkgs.ninja;
        meson = pkgs.meson;
        make = pkgs.gnumake;
      };

      plugins = {
        ccache = pkgs.ccache;
        bear = pkgs.bear;
        valgrind = pkgs.valgrind;
        rr = pkgs.rr;
        gdb = pkgs.gdb;
        lldb = llvm.lldb;
      };

      # 插件在当前平台不可用时静默跳过。rr 的 meta.platforms 不准（见上面常驻的那一面），单独按平台判断。
      available =
        name: pkg:
        if name == "rr" then
          hostPlatform.system == "x86_64-linux"
        else
          lib.meta.availableOn hostPlatform pkg;
    in
    {
      options.aor.env.cpp = {
        compiler = lib.mkOption {
          type = lib.types.enum [
            "clang"
            "gcc"
          ];
          default = "clang";
          description = "CC / CXX 使用的编译器。";
        };

        version = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          example = "19";
          description = "编译器主版本（映射到 llvmPackages_N / gccN）；null 取 nixpkgs 默认。";
        };

        buildTools = lib.mkOption {
          type = lib.types.listOf (lib.types.enum (lib.attrNames buildTools));
          default = [
            "cmake"
            "ninja"
          ];
          description = "要装的构建工具。";
        };

        plugins = lib.mkOption {
          type = lib.types.listOf (lib.types.enum (lib.attrNames plugins));
          default = [ ];
          description = "附加工具组；当前平台不支持的会被跳过。";
        };

        clangdSystemHeaders = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = ''
            是否让 nixpkgs 的 clangd 包装器自动补上本机 cc-wrapper 的系统头文件（CPATH）。
            compile commands 自带完整的标准库头文件路径时（例如 cuda 模块的 clangArgs）关掉，否则两套头文件会打架。
          '';
        };

        compileCommandsDir = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "compile_commands.json 所在目录；非 null 时通过 CLANGD_FLAGS 告诉 clangd。";
        };
      };

      config = {
        packages = [
          cc
          llvm.clang-tools # clangd / clang-format / clang-tidy
        ]
        ++ lib.optional (!cfg.clangdSystemHeaders) (
          lib.hiPrio (
            pkgs.writeShellScriptBin "clangd" ''exec ${llvm.clang-tools}/bin/clangd-unwrapped "$@"''
          )
        )
        ++ map (n: buildTools.${n}) cfg.buildTools
        ++ lib.filter (p: p != null) (
          map (n: if available n plugins.${n} then plugins.${n} else null) cfg.plugins
        );

        # CC / CXX 由 devenv 的 stdenv 决定（它在 shell 运行期导出，直接写 env.CC 会被覆盖）。
        # mkDefault：cuda 模块在构建平台上会换成 nvcc 的宿主 gcc。
        stdenv = lib.mkDefault stdenv;

        # 覆盖 Global Toolchain 的 --query-driver 设置：项目内的编译参数以本环境为准。
        env.CLANGD_FLAGS = lib.concatStringsSep " " (
          [ "--background-index" ]
          ++ lib.optional (cfg.compileCommandsDir != null) "--compile-commands-dir=${cfg.compileCommandsDir}"
        );
      };
    };
}
