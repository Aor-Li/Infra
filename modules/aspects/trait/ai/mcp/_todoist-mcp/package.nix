# Todoist 官方 MCP server 本地版（npm 包 @todoist/mcp）打成的 nix 包；由 ../todoist.nix 用
# `pkgs.callPackage ./_todoist-mcp/package.nix { }` 引用。产物只有 bin/todoist-mcp（stdio，读环境变量
# TODOIST_API_KEY，没有就以「TODOIST_API_KEY is not set」退出）。
#
# 打包方式：本目录是一个只依赖 @todoist/mcp 的空壳 npm 项目，package-lock.json 锁住它和全部运行时依赖
# （含 peerDependencies：npm 会自动装上 @modelcontextprotocol/server、/node）；importNpmLock 按锁文件
# 把每个 tarball 当作一个 fetchurl 取回并装出 node_modules，再包一层用 nix 的 Node 24 启动 dist/main.js。
#   - 发布包自带构建好的 dist（main.js 就在里面），所以不构建；但 dist 没有把依赖打进去，运行时仍要
#     node_modules，光取 tarball 不够。
#   - 依赖全是纯 JS（对齐时 105 个包，没有安装脚本、没有按平台区分的包），所以装的时候不跑脚本，各平台
#     得到的是同一份内容。升级后如果出现带安装脚本或原生二进制的依赖，这条要重新看。
#   - 上游要求 Node ≥ 24（package.json 的 engines），所以钉 nodejs_24 而不是跟 pkgs.nodejs。
#
# 升级：改 package.json 里 @todoist/mcp 的版本，在本目录跑 `npm install --package-lock-only
# --ignore-scripts`，两个文件一起提交；版本号从锁文件读，这里不用改。peerDependencies 上游写的是范围
# （^），实际版本也由锁文件定住，只在重新生成锁文件时才会变。
#
# 被否：
#   - buildNpmPackage 从 GitHub 源码构建。要拉全部 devDependencies 跑 vite，换来的 dist 与发布包里的相同。
#   - 以 npm tarball 为 src 的 buildNpmPackage + npmDepsHash。发布包不带锁文件，一样要在仓里放一份，
#     还要把 tarball 里的 devDependencies 删掉才能与锁文件对上，并且多维护一个 hash。
#   - 上游的另一个命令 todoist-mcp-http（HTTP 传输）不导出：这里只用 stdio。
#
# NOTE: main.js 启动时会用 dotenv 读当前目录的 .env（不覆盖已有的环境变量），它读的 TODOIST_API_KEY 与
#   TODOIST_BASE_URL 没设时会被工作目录里的 .env 填上。所以 ../todoist.nix 登记时两个都设了（理由在那里）；
#   直接运行本包则不受保护。
{
  lib,
  stdenvNoCC,
  importNpmLock,
  makeBinaryWrapper,
  nodejs_24,
}:
let
  lock = lib.importJSON ./package-lock.json;
  version = lock.packages."node_modules/@todoist/mcp".version;

  nodeModules = importNpmLock.buildNodeModules {
    npmRoot = ./.;
    nodejs = nodejs_24;
  };
in
stdenvNoCC.mkDerivation {
  pname = "todoist-mcp";
  inherit version;

  dontUnpack = true;
  nativeBuildInputs = [ makeBinaryWrapper ];

  installPhase = ''
    runHook preInstall
    makeBinaryWrapper ${lib.getExe nodejs_24} "$out/bin/todoist-mcp" \
      --add-flags ${nodeModules}/node_modules/@todoist/mcp/dist/main.js
    runHook postInstall
  '';

  # 真的起一次：依赖缺了或 Node 不合要求，在这里就失败，不用等到 harness 连不上才发现。握手与列工具都
  # 不联网，server 答完后读到 stdin 结束会自己退出。
  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    if "$out/bin/todoist-mcp" </dev/null 2>no-key.log; then
      echo "没有 TODOIST_API_KEY 时应当失败" >&2; exit 1
    fi
    grep -q "TODOIST_API_KEY is not set" no-key.log
    printf '%s\n' \
      '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"installCheck","version":"0"}}}' \
      '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
      '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' \
      | TODOIST_API_KEY=installCheck "$out/bin/todoist-mcp" >replies.log
    grep -q '"serverInfo":{"name":"todoist-mcp-server"' replies.log
    grep -q '"name":"find-tasks"' replies.log
    runHook postInstallCheck
  '';

  meta = {
    description = "Official Todoist MCP server (local, stdio)";
    homepage = "https://github.com/todoist/todoist-mcp";
    license = lib.licenses.mit;
    mainProgram = "todoist-mcp";
    platforms = nodejs_24.meta.platforms;
  };
}
