# 关掉它你会失去：受管 Run 可以点名使用的几个 Codex 订阅账号。
#
# 都是「登录」形态（见 ./account.nix）：每份账号目录执行一次 `infra agent login <名字>`，用对应的 ChatGPT 账号登录。
# 名字沿用 caam 里保存这几个账号时用的名字，两边各自登录、互不影响。
{
  den.aspects.ai.account.codex.homeManager.aor.agent.accounts = {
    codex-personal = {
      harness = "codex";
      about = "个人的 ChatGPT 订阅";
      login = true;
    };
    codex-philoai-com = {
      harness = "codex";
      about = "公司的 ChatGPT 订阅（philoai.com）";
      login = true;
    };
    codex-philoai-xyz = {
      harness = "codex";
      about = "公司的 ChatGPT 订阅（philoai.xyz）";
      login = true;
    };
  };
}
