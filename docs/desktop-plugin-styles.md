# Herm styles for Desktop plugins

Herm applies its skin in both full pages and inspector panes. Standard HTML
buttons, ARIA tabs and tab lists, Desktop UI slots, and cards marked `.card`
receive shared styling automatically. Custom cards can declare a component
attribute. Unmarked generic layout containers and canvas drawings aren’t
treated as cards.

| Recognized components | What follows the skin |
| --- | --- |
| Buttons, cards, tabs, and tab lists | Corners, outlines, surfaces, and selection |
| Text fields, textareas, selects, and Desktop input groups | Well surface, field corners, and keyboard focus |
| Desktop menus, popovers, dialogs, and sheets | Surface and corners, plus enabled menu item highlights |
| Checkboxes, radio buttons, range inputs, switches, and meters | Control accent or shape, without changing input behavior |
| Desktop badges and separators | Capsule shape and divider paint, without replacing status colors |

The host follows standard HTML, ARIA roles, and Desktop’s `data-slot` values
where they describe the component. Plugin-defined canvases, charts, and custom
layout primitives still own their rendering.

To use Herm’s shared component styles without writing CSS, use semantic HTML with
the following attributes. Keep the usual tab keyboard behavior and ARIA states in
your plugin code. These attributes change presentation only.

```html
<button type="button" data-herm-component="button" data-herm-variant="primary">Review</button>
<article data-herm-component="card">Card contents</article>
<div role="tablist" aria-label="Feed" data-herm-component="tab-list">
  <button type="button" role="tab" aria-selected="true" data-herm-component="tab">Events</button>
</div>
```

Omit `data-herm-variant="primary"` for a secondary button. Herm includes explicit
style mappings for custom components in OSINT Map, Whiteboard, Canvas, Sheets,
and Memory without changing their installed files. Use the same tokens to size
custom components directly as shown below.

| CSS variable | Meaning |
| --- | --- |
| `--herm-button-min-height` | The compact text action’s minimum height (28px) |
| `--herm-button-padding-inline` | Horizontal label padding (10px on each side) |
| `--herm-button-padding-block` | Vertical label padding (4px on each side) |
| `--herm-button-radius` | The active skin’s control radius |
| `--herm-card-padding` | Default card inset (12px) |
| `--herm-card-radius` | The active skin’s pane radius |

Use your own classes on semantic HTML, such as a `<button type="button">` for a
command or an `<article>` for a static card. No SDK import or Herm-specific markup
is required. The fallbacks below work in hosts that don’t supply these dimensions.

```css
.example-action {
  box-sizing: border-box;
  min-height: var(--herm-button-min-height, 28px);
  padding-inline: var(--herm-button-padding-inline, 10px);
  padding-block: var(--herm-button-padding-block, 4px);
  border-radius: var(--herm-button-radius, 8px);
  border: 1px solid var(--dt-border, ButtonBorder);
  background: var(--dt-muted, ButtonFace);
  color: var(--ui-text-primary, ButtonText);
  font: inherit;
}

.example-action[data-primary] {
  border-color: transparent;
  background: var(--dt-primary-solid, Highlight);
  color: var(--dt-primary-solid-foreground, HighlightText);
}

.example-action:focus-visible {
  outline: 2px solid var(--dt-ring, Highlight);
  outline-offset: 2px;
}

.example-action:disabled {
  opacity: 0.42;
}

.example-card {
  box-sizing: border-box;
  padding: var(--herm-card-padding, 12px);
  border-radius: var(--herm-card-radius, 10px);
  background: var(--ui-bg-editor, Canvas);
  color: var(--ui-text-primary, CanvasText);
  border: 1px solid var(--dt-border, ButtonBorder);
}
```

Set a minimum height instead of a fixed height so translated labels can wrap.
Skin changes update the variables in place. The host does not infer what a card
is or reproduce native macOS materials and every native silhouette.
