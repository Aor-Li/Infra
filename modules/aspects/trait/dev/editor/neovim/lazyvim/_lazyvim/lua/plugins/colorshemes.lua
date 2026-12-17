return {
  {
    "catppuccin/nvim",
    name = "catppuccin",
    priority = 1000,
    opts = {
      flavour = "mocha",
      auto_integrations = true,
    }
  },
  {
    "ellisonleao/gruvbox.nvim"
  },
  {
    "LazyVim/LazyVim",
    opts = {
      -- 不能写 "catppuccin"：Neovim 0.12 的 runtime 自带同名的简化版配色，会抢在插件前面被加载，
      -- 而它不定义任何 treesitter 颜色组。"catppuccin-nvim" 是插件为避开冲突提供的入口。
      colorscheme = "catppuccin-nvim",
    }
  },
}
