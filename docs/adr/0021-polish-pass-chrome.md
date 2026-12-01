# ADR 0021: Polish pass, the bars, surfaces and one card look

Date: 2026-11-09. Status: accepted (the visionary approved the mock-ups:
the polish-pass mock-ups, "It looks much better. Just make sure UI
elements are consistent and logic works cohesively"). Plan: `docs/plan-polish-pass.md`.

## Context

On the phones the app felt cramped and flat: the Feed and Log titles and switchers stayed fixed
above the list, pages opened over a tab kept a pinned bar (the Training load chart was cut under
it), the floating bottom bar sat in a band of page colour that cut rows in half, and in light mode
a card was almost the page colour (1.06 to 1) with no edge. Cards were hand-made in about 30
places with five different corners and five different shadows.

## Decision

1. **Top bars get out of the way, one rule everywhere.**
   - Main tabs with a title (Feed, Log, You) use `WpTabFrame` (`design/wp_tab_frame.dart`): the
     header (title, actions, switcher) floats over the list, slides away when scrolling down,
     comes back on any scroll up, is always shown near the top, and gets a hairline edge when
     content is under it. The status-bar strip stays solid. Reduce motion: no slide.
   - Every tab uses the same one-row title (the Log's tall two-row bar is gone).
   - Pages opened over a tab (`WpPage` with children) shrink the large title, then the bar slides
     away; scrolling up brings it back, smaller at first and growing as you keep scrolling (the
     Material 3 large top app bar; not snapped, so a small scroll up shows a slim bar).
   - Fixed on purpose: Record and recording, Maps, a chat, and form pages (`WpPage` with a body).
2. **The bottom bar floats.** The tab scaffold has `extendBody`, the bar is the raised surface
   with a hairline edge and the one floating shadow, and stays visible (as in Strava). Lists on
   the tabs leave room for the header and the bar with `wpListPadding`; the Record tray and the
   Maps list sheet sit above the bar.
3. **Neutrals** (`wp_palette.dart`, all accents): light page hsl(h,10,94) with white cards,
   surface2/3 L92/L88, ink L7, grey text L32, hairline L86; dark page L4, cards L11, raised L14,
   surface3 L19, ink L95, grey text L72, hairline L21. Grey text 6.0 to 7.6 (light) and 7.2 to
   8.6 (dark); every pair in the palette test passes for all eight accents in both modes.
   `test/support/palette_reference.json` holds the new neutrals.
4. **One card look.** `context.wp.card()` (surface, hairline edge, `Rad.card` 31, or `Rad.tile`
   26 for small tiles) is used by `WpCard`, `WpGroup` rows and every hand-made card. One shadow,
   `context.wp.floatShadow`, only for things that float (bottom bar, Record tray, sheets, panels
   over a map). Cards stay flat.

## Consequences

- A new screen gets the right behaviour by using `WpTabFrame`, `WpPage`, `wpListPadding`,
  `context.wp.card()` and `floatShadow`; drawing its own card or shadow is a review failure.
- Still to do in this pass: tapping the current tab scrolls to the top, and placeholder
  skeletons instead of lone spinners.
