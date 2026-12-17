# Web · Semantic HTML and WCAG 2.2

Use named landmarks, real links for navigation and native buttons for actions. A modal dialog owns focus while it is open. A nonmodal popover leaves the page interactive. Return focus to the invoking control when a task closes.

## Source review

Run `faber audit . --platform web --static --json`. Preserve visible keyboard focus, text selection and paste. Label fields explicitly and defer keyboard shortcuts while `event.isComposing` is true. Let grid tracks shrink to their container and preserve a usable layout when browser bars change the visual viewport.

## Measured review

Faber checks the 24 by 24 CSS pixel size branch of [WCAG 2.2 target size](https://www.w3.org/TR/WCAG22/#target-size-minimum) and skips inline text links. Review the other WCAG exceptions separately, including adequate spacing and equivalent controls. Aim for 44 by 44 CSS px for touch-first interactions.

Measure normal text at 4.5:1 and large text and essential graphics at 3:1. Faber also checks APCA absolute Lc at 60 and 45 respectively and a CJK line-height ratio of 1.35. These additional thresholds are Faber policy. A varied background can make contrast unverifiable. Inspect the cited region before interpreting an unmeasured result.

Use `faber audit . --platform web --assets --json` for the favicon. Check installed app artwork under both ordinary and maskable presentation.

## Advisory review

Use `--rubric` for page hierarchy and dialog focus. Include narrow and wide views, a scrolled collection and an active keyboard interaction. Cite the region supporting each observation. See the [patterns](patterns.yaml) and [source notes](citations.json).
