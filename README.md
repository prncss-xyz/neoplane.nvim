# neoplane.nvim

A Neovim plugin for managing terminals, agents, and task panels from inside the editor.

It has no dependency on any terminal plugin: terminals are implemented by the plugin's own terminal module under `lua/neoplane/terms`.

## Switching terminal layouts

Change the layout for terminals at runtime with:

```lua
require("neoplane").set_layout("split")
require("neoplane").toggle_layout()
```

`set_layout()` accepts `"float"` or `"split"`; `toggle_layout()` switches between them. After `setup()`, the `:NeoplaneToggleLayout` command does the same. A visible terminal moves to the new layout without restarting its job; later terminal shows use the selected layout. The configured layout remains unchanged. A float terminal hides when focus moves to another non-floating window, such as by clicking it; a split terminal stays open.

## Testing

See [tests/README.md](tests/README.md).

## Credits

The terminal module is inspired by [toggleterm.nvim](https://github.com/akinsho/toggleterm.nvim).

## License

MIT, see [LICENSE](LICENSE).
