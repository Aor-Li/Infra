---
name: feature
description: 实现一个功能：明确目标，实现，委派审阅，按审阅结论收尾。
disable-model-invocation: true
---

# /infra:feature

1. **登记 Task。** 执行 `infra agent begin feature`。被拒绝时把原因告诉用户并停下。
2. **明确目标。** 与用户确认要做什么、范围和验收标准；用户已经说清楚的直接采用。
   把结论写进 `infra agent show` 给出的记录目录下的 `spec.md`。完成标志：`spec.md` 里每条验收标准都能判断是否满足。
3. **实现。** 按 `spec.md` 完成改动并提交；提交之外的推送、建 MR 等动作等用户明确要求。
   小改动自己做。范围清楚、能独立完成的部分可以委派：先提交自己的改动，再
   `infra agent spawn --role implementer "<票据>"`，票据写明范围、验收标准和 `spec.md` 的路径；
   用后台命令 `infra agent wait <run 编号>` 等它回报，然后 `infra agent show <run 编号>` 核对它实际改了哪些仓。
   完成标志：每条验收标准都有对应的改动或测试，工作区没有未提交的修改。
4. **委派审阅。** `infra agent spawn --role reviewer "<票据>"`，票据写明审阅范围（哪些提交或文件）和
   `spec.md` 的路径；随后用后台命令执行 `infra agent wait <run 编号>`。
5. **对账。** 收到通知后执行 `infra agent show <run 编号>`，读证据文件。把审阅结论如实告诉用户：
   每条问题是采纳并修复，还是不采纳及理由。交给 implementer 做的部分，返工用
   `infra agent send <run 编号> "<要改什么>"` 发回原来的 Run。修复后这次审阅即过期，需要复审就回到第 4 步。
6. **收尾。** `infra agent close <run 编号>` 关掉用完的 Run，再执行 `infra agent finish`；
   用户决定放弃时用 `infra agent finish --abandon`。
