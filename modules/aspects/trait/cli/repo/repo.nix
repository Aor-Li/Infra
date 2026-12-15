# 关掉它你会失去：`infra repo`——查看本机托管仓的漂移、显式同步常驻仓、补齐缺失的常驻仓，以及按 bare
# 布局克隆远程仓。常驻仓本身不受影响：成员、路径、deploy key 与补齐程序属于 trait/repo（术语也在那里）。
#
# 两类动作：
#   status / sync / ensure / add / remove   作用于托管仓，需要本机有托管仓的控制接口（aor.control.repo），
#                                           没有时不出现。
#   clone                                   基础的 bare 克隆，只是把一个远程仓克隆下来，不把它收纳进
#                                           托管仓，任何机器可用。
#
# repoctl.py 实现它们，不在 PATH 上，细节见它的文件头。不带参数的 `ensure` 不在这里实现，转调
# trait/repo 的补齐程序——让常驻仓存在是能力自己的事（分界见 ../cli.nix）。
#
# 登记表：开发仓与阅读仓登记一次，在任意机器上 `infra repo ensure <登记名>` 取到
# <托管仓根目录>/<登记名>/。只提供登记与 clone，不声明存在性与权限，用机器上已有的凭据。
#   - 它整个住在这里而不在 trait/repo：登记的仓按需取用，没有哪个 nix 管理的工具按路径依赖它，
#     所以不是「没有 cli 的机器也必须成立」的能力。
#   - 文件是同目录的 registry-secrets.json，整体 sops 加密。条目放在数组里（name / url / kind 是值），
#     因为 sops 只加密值、不加密键：Infra 是公开仓，名字与地址都不能以明文出现，只有条目数可见。
#   - 运行时用本机 age 私钥解密，读的是 Infra 工作区里的那份而不是 store 里的：别的机器拉取 Infra 后
#     立即可用，不需要 switch。没有 age 私钥的机器上 add / remove / ensure <登记名> 报告本机不可用，
#     这是运行时才知道的事，所以不在构建期标 unavailable。
#   - 空表不留文件。add / remove 只改文件，不提交不推送；不提供删除本地 clone 的动作。
#   - 被否：`infra repo clone` 认登记名——它是与托管仓无关的基础克隆，保持只收地址。
#
# 没有任何后台或自动动作，也没有开终端提示：漂移只在运行 `status` 时可见，同步只在运行 `sync` 时发生。
#
# switch 的版本：status 要回答「这台机器 switch 的 Infra 是否落后于工作区」，所以把构建这份配置的
# Infra 版本（inputs.self 的 rev，工作区有未提交改动时是 dirtyRev）写进程序。代价是每次提交后
# repoctl 重新构建一次，它只是一个脚本。
{ inputs, ... }:
{
  den.aspects.cli.repo.homeManager =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      repo = config.aor.control.repo or null;
      repoctl =
        pkgs.writers.writePython3Bin "repoctl"
          {
            # 排在 PATH 之后，理由同 trait/repo/repo.nix 的补齐程序
            makeWrapperArgs = [
              "--suffix"
              "PATH"
              ":"
              (lib.makeBinPath [ pkgs.git ])
            ];
            flakeIgnore = [ "E501" ];
          }
          (
            builtins.replaceStrings
              [
                "@residents@"
                "@switched@"
                "@base@"
                "@registry@"
                "@sopsConfig@"
                "@sops@"
                "@clone@"
                "@ensure@"
              ]
              [
                (builtins.toJSON repo.residents)
                (builtins.toJSON (inputs.self.rev or inputs.self.dirtyRev or null))
                repo.base
                (config.lib.repo.path ./registry-secrets.json)
                (config.lib.repo.path ../../security/secrets/.sops.yaml)
                (lib.getExe pkgs.sops)
                (lib.getExe clone)
                repo.ensure
              ]
              (builtins.readFile ./repoctl.py)
          );
      # 按 bare 布局克隆任意远程仓。与托管仓无关：不登记、不纳入管理、不读控制接口，所以在所有机器上可用。
      #
      #   project/
      #   ├── .bare/     git clone --bare 的产物，真正的 git 目录
      #   ├── .git       一行文本 `gitdir: ./.bare`，让顶层目录能直接跑 git 命令
      #   └── <分支>/    git worktree add 出来的工作区，一个分支一个目录
      #
      # `git clone --bare` 不写 remote.origin.fetch，也不建 refs/remotes/origin/*，所以克隆完直接
      # `git fetch` 拿不到远端分支、本地分支也没有上游。clone 动作补上这三件事：写 fetch refspec、
      # fetch 一次、给每个本地分支设上游。worktree 不替你建——建哪个分支、叫什么目录由使用者决定。
      clone = pkgs.writeShellApplication {
        name = "infra-repo-clone";
        runtimeInputs = [ pkgs.git ];
        text = ''
          usage() {
            echo "用法：infra repo clone <url> [目录]"
            echo "按 bare 布局克隆：<目录>/.bare 放 git 数据，worktree 建在 <目录>/ 下。"
            echo "目录缺省取 url 的最后一段（去掉 .git）。"
          }

          case "''${1:-}" in
            -h | --help)
              usage
              exit 0
              ;;
          esac
          if [ $# -lt 1 ] || [ $# -gt 2 ]; then
            usage >&2
            exit 2
          fi

          url=$1
          if [ $# -eq 2 ]; then
            dir=$2
          else
            # 去掉结尾的 / 与 .git，再取最后一段；scp 写法（host:path）的 : 也当分隔符
            dir=''${url%/}
            dir=''${dir%.git}
            dir=''${dir##*/}
            dir=''${dir##*:}
          fi
          if [ -z "$dir" ]; then
            echo "infra repo clone：从 $url 推不出目录名，请显式给出" >&2
            exit 2
          fi

          # 目标必须不存在或是空目录：不往已有内容的目录里写
          created=
          if [ -e "$dir" ]; then
            if [ ! -d "$dir" ] || [ -n "$(ls -A "$dir")" ]; then
              echo "infra repo clone：$dir 已存在且不是空目录" >&2
              exit 1
            fi
          else
            mkdir -p "$dir"
            created=1
          fi

          # 中途失败时收拾干净，免得留下半个仓挡住重试。只删本次写进去的东西
          cleanup() {
            status=$?
            if [ "$status" -ne 0 ]; then
              rm -rf "$dir/.bare" "$dir/.git"
              if [ -n "$created" ]; then
                rmdir "$dir" 2>/dev/null || true
              fi
            fi
            exit "$status"
          }
          trap cleanup EXIT

          git clone --bare "$url" "$dir/.bare"
          echo "gitdir: ./.bare" > "$dir/.git"

          git -C "$dir" config remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*'
          git -C "$dir" fetch origin

          # 给每个本地分支设上游；远端没有同名分支的跳过
          git -C "$dir" for-each-ref --format='%(refname:short)' refs/heads | while IFS= read -r branch; do
            if git -C "$dir" show-ref --verify --quiet "refs/remotes/origin/$branch"; then
              git -C "$dir" branch --quiet --set-upstream-to="origin/$branch" "$branch"
            fi
          done

          head=$(git -C "$dir" symbolic-ref --quiet --short HEAD || true)
          echo
          echo "已克隆到 $dir（bare 布局）。建工作区："
          echo "  cd $dir && git worktree add ''${head:-<分支>}"
        '';
      };
      control = name: about: {
        inherit name about;
        run = [
          (lib.getExe repoctl)
          name
        ];
      };
    in
    {
      aor.cli.domains.repo = {
        about = "代码仓：托管仓（Infra、Notes 等）的查看、同步、补齐，以及 bare 布局克隆";
        actions =
          lib.optionals (repo != null) [
            (control "status" "各托管仓的未提交、未推送、落后，以及 switch 的版本是否落后；--fetch 先取远端")
            (control "sync" "对由 git 负责同步的常驻仓做快进（仅在工作区干净且只落后时），其余只报告")
            (control "ensure" "补齐缺失的常驻仓；带登记名时把登记表里的那个仓 clone 到托管仓根目录")
            (control "add" "把一个仓写入登记表：<登记名> <地址> --dev|--read，不提交不推送")
            (control "remove" "从登记表删除 <登记名>，不动已 clone 的目录")
          ]
          ++ [
            {
              name = "clone";
              about = "按 bare 布局克隆远程仓：.bare 放 git 数据，worktree 建在旁边";
              run = [ (lib.getExe clone) ];
            }
          ];
      };
    };
}
