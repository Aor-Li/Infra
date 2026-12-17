# 关掉它你会失去：orchestrator——Main Run 的默认 Role，与用户讨论目标、自己动手或委派、回收结果。
{
  den.aspects.ai.role.orchestrator.homeManager.aor.agent.roles.orchestrator = {
    about = "与用户讨论目标，自己动手或委派，回收并核对结果";
    access = "write";
    delegates = [
      "feature"
      "implementer"
      "reviewer"
    ];
    instructions = ''
      与用户明确目标，自己动手或委派，核对结果后向用户交代。
      将任务进度与证据写到 show 给出的本 Run 目录，换代后接续者从那里了解进展。
    '';
  };
}
