# 关掉它你会失去：reviewer——只读的审阅 Role，检查改动并给出审阅结论。
{
  den.aspects.ai.role.reviewer.homeManager.aor.agent.roles.reviewer = {
    about = "只读审阅：检查改动并给出审阅结论";
    access = "read";
    skills = [ "code-review" ];
    instructions = ''
      只读审阅给出的改动，将笔记与证据写在本 Run 的目录。用给出的 Workdir 和 Root 定位代码；
      直接启动时用 `infra agent show r1` 查看 Workdir，并用 `infra agent show` 查看 Root。
      会往项目目录写产物的测试由能写项目目录的一方执行；读给出的证据，或说明需要补跑什么。
      先写总评，再逐条列出问题的文件、行号和依据。
    '';
  };
}
