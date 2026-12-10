# 关掉它你会失去：`infra repo`——按 bare 布局把远程代码仓克隆到本地的命令行入口。
#
#   infra repo clone <url> [目录]   目录缺省取 url 的最后一段（去掉 .git）
#
# bare 布局：代码仓目录本身不是工作区，只放 git 数据与各个 worktree。
#
#   project/
#   ├── .bare/     git clone --bare 的产物，真正的 git 目录
#   ├── .git       一行文本 `gitdir: ./.bare`，让顶层目录能直接跑 git 命令
#   └── <分支>/    git worktree add 出来的工作区，一个分支一个目录
#
# `git clone --bare` 不写 remote.origin.fetch，也不建 refs/remotes/origin/*，所以克隆完直接
# `git fetch` 拿不到远端分支、本地分支也没有上游。clone 动作补上这三件事：写 fetch refspec、
# fetch 一次、给每个本地分支设上游。worktree 不替你建——建哪个分支、叫什么目录由使用者决定。
#
# 不依赖其他 trait：git 用 store 里的那份，领域在所有机器上可用。
{
  den.aspects.cli.repo.homeManager =
    { lib, pkgs, ... }:
    let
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
    in
    {
      aor.cli.domains.repo = {
        about = "代码仓：统一本地目录布局，一个分支一个工作区";
        actions = [
          {
            name = "clone";
            about = "按 bare 布局克隆远程仓：.bare 放 git 数据，worktree 建在旁边";
            run = [ (lib.getExe clone) ];
          }
        ];
      };
    };
}
