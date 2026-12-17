# 提供：外接显示器的任意缩放、亮度与 HiDPI 控制。
{
  den.aspects.system.hardware.display = {

    darwin = {
      homebrew.casks = [ "betterdisplay" ];
    };

    # todo: 设置目前在 GUI 里配。BetterDisplay 的 per-display 键按 EDID/序列号拼，
    # 声明化收益不如可读性损失，等真有多机共用的配置再上 targets.darwin.defaults。
  };
}
