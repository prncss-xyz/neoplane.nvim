# Docs

Work in progress, sometimes I write docs while building features, will systematize later.

## Switching terminal layouts

Change the layout for terminals at runtime with:

```lua
require("neoplane").set_layout("split")
require("neoplane").toggle_layout()
```

`set_layout()` accepts `"float"` or `"split"`; `toggle_layout()` switches between them. After `setup()`, the `:NeoplaneToggleLayout` command does the same. A visible terminal moves to the new layout without restarting its job; later terminal shows use the selected layout. The configured layout remains unchanged. A float terminal hides when focus moves to another non-floating window, such as by clicking it; a split terminal stays open.

