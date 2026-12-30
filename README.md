# mdcat.yazi

使用 [`mdcat`](https://github.com/swsnr/mdcat) 渲染 Markdown 预览的 Yazi 插件，纯 Lua 实现，适配 Yazi 26.9+。

## 特性

- 按预览栏宽度渲染（`--columns`）并输出 ANSI 颜色（`--ansi`）
- `--local` 模式：不联网加载远程图片等资源，避免预览卡住
- 按可视高度流式读取，读完立即终止子进程，大文件也不会耗尽资源
- 支持 `J` / `K` 预览滚动与到底边界修正
- `mdcat` 不可执行时自动回退到内置代码预览

## 依赖

- `mdcat`（已加入 `PATH`）
- Yazi ≥ 26.9.1

## 安装

通过 `ya pkg`（发布到 GitHub 后）：

```sh
ya pkg add lhongyan/mdcat
```

或本地软链接开发目录：

```sh
ln -s /path/to/mdcat.yazi ~/.config/yazi/plugins/mdcat.yazi
```

## 配置

在 `~/.config/yazi/yazi.toml` 中加入（放在其它通用 `mime` 规则之前）：

```toml
[plugin]
prepend_previewers = [
    { url = "*.md", run = "mdcat" },
    { url = "*.markdown", run = "mdcat" },
    { mime = "text/markdown", run = "mdcat" },
]
```
