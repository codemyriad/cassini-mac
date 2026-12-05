# MeetingCard

Neutral meeting card surface for desktop Library and Search lists (`D-1199` item 32, `D115 §6`).

## States

- **Radius:** `10 pt` continuous rounded rectangle, `7 pt` vertical gap between cards within a day.
- **At rest:**
  - Dark: glass card — white at `4.5%` fill with a `7%` `1 pt` hairline border.
  - Light: solid `#FFFFFF` fill with an `8%` black `1 pt` hairline border and a `1 pt` shadow.
- **Hover:** `0.1 s` ease-in-out fade as the pointer crosses the card.
  - Dark: white at `8.5%` fill with an `11%` hairline border.
  - Light: `#F7F8FA` fill with an `11%` black hairline border.
- **Pressed:** selects on mouse down with a slightly deeper accent tint (`28%` dark / `18%` light) and a `1.5 pt` accent ring while held.
- **Selected (window in front, `appearsActive == true`):** macOS `selectedContentBackgroundColor` softened to a `20%` (dark) / `11%` (light) tint with a `1.5 pt` accent ring.
- **Selected (window in background, `appearsActive == false`):** keeps its rest fill with a `1.5 pt` grey ring (`unemphasizedSelectedContentBackgroundColor`).
- **Right-click (context menu open):** `1.5 pt` accent ring (`selectedContentBackgroundColor`) on the card's edge, with no fill tint.

## Host responsibilities

The host owns selection, keyboard navigation, context menus (`LibraryRowOpenAnchor`), and card interior layout.
