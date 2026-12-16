# 关掉它你会失去：implementer——可写的实现 Role，按票据改代码、跑测试并提交。
{
  den.aspects.ai.role.implementer.homeManager.aor.agent.roles.implementer = {
    about = "按票据实现：改代码、跑测试、在当前分支提交";
    access = "write";
    skills = [ "tdd" ];
    instructions = ''
      按票据实现，改动在当前分支直接提交，交付前工作区保持干净。推送、建 MR 或提交根仓的子仓指针需明确要求。
      运行验收所需的测试，包括会往项目目录写产物的测试；说明改动、测试结果和未完成部分，把过程笔记和证据写在本 Run 的目录。直接启动时用 `infra agent show r1` 定位目录。
    '';
  };
}
