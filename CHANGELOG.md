# Move FPS Counter Changelog

## Unreleased

- Fixed: opening `/movefps` before saved settings finish loading now restores a saved hidden counter when the configuration window closes.

## v2.4.1

- Fixed: changing the text size while the counter is unmoved now immediately updates its displayed game position.
- Fixed: hiding the move-mode overlay mid-drag cleanly detaches the drag, cancelling a color picker opened before `/movefps reset` no longer overwrites the default color, and `/movefps reset` stops any active configuration-window drag before re-centering.
- Fixed: opening `/movefps` before saved settings finish loading now stays in sync with the loaded placement, visibility, and layout.

## v2.4.0

- New: **Label** option to hide the `"FPS:"` prefix and show only the FPS number.
- New: **Color** option to tint the FPS text via the color picker or an `RRGGBB` hex code (for example `FFD100` for gold or `19FF19` for green).
- Redesigned the configuration window with aligned, dynamically centered rows, auto-sized dropdowns, and info-icon tooltips on every option.

## v2.3.4

- Fixed: dragging the counter can no longer push it outside the allowed coordinate range.
- Fixed: closing the configuration window, clicking outside an input box, or running `/movefps reset` now reliably releases keyboard focus from the X, Y, and size boxes.
- Fixed: using `/movefps` or `/movefps reset` very early during login now stays synced once saved settings finish loading.

## v2.3.3

- Updated for World of Warcraft: Midnight (12.1.7).

## v2.3.2
- Fixed: opening the configuration window no longer snaps an unmoved counter back to the spot it had at login. Until the counter is placed it keeps following the game's own layout, including micro menu / Edit Mode changes; `/movefps reset` likewise leaves an unmoved counter where the game put it.
- Fixed: on Classic versions, the green move-mode square now follows the counter's Strata setting instead of staying at the default level.
- Fixed: on a game version whose FPS counter layout is not recognized, loading the addon no longer errors; it stays inactive instead.
- Fixed: changing the Anchor while the counter sat at the extreme edge of the coordinate range could make a later reload put it back at the center; the spot now stays where the player put it.

## v2.3.1
- Fixed: during events with a temporary vehicle/override action bar (such as Aqir invasions), a placed FPS counter could break the action bars: only the first bar stayed visible while the override bar looped its slide animation. The counter now holds its position without interfering with action-bar transitions.
- Fixed: on the first login after installing, the X/Y boxes could show a position slightly off from where the counter actually sits, and entering a value in one box could shift the counter in the other direction. The saved position now matches the counter's real spot, including after `/movefps reset`.
- Fixed: a damaged saved setting or an unreadable mouse position during a move could make the counter disappear and stay gone. Values that are not real numbers are now ignored: the last good position is kept, and a damaged saved position, size, decimals or window spot falls back to its default (or the game's own placement).
- The X, Y and Size boxes and the Decimals slider also ignore text or values that are not real numbers, such as `nan` or `inf`.

## v2.3.0
- New: the configuration window has a Strata option (2 = lowest, 9 = highest) that controls how far in front of other interface elements the counter is drawn. It starts at the game's own level.

## v2.2.4
- The counter (in move mode) and the configuration window now move the moment you press the mouse button, with no dead zone before they start following the cursor.

## v2.2.3
- Fixed: on Classic versions, grabbing the counter for the first time with a side or corner anchor no longer makes it jump.
- Changing the anchor now keeps the counter exactly where it is on screen, even mid-drag; the X/Y boxes update to match.
- The X/Y and size boxes show the saved value again when you press Escape, click away or type something invalid, and tidy up valid input on Enter.
- `/movefps reset` also works in capitals or with extra spaces.

## v2.2.2
- Maintenance release. Nothing changes in game.

## v2.2.1
- Fixed an installation problem ahead of the next release: players on the Forever beta get the correct game version again. Nothing changes in game.
- The counter now works in World of Warcraft: Midnight (12.1.5). Nothing changes in game.

## v2.2.0
- The counter now works in World of Warcraft: Forever (beta).

## v2.1.0
- Everything now works while fighting: dragging the counter, typing coordinates, changing the size, anchor or decimals, and reset all apply instantly mid-combat and in Mythic+ / rated PvP, with no errors — nothing waits silently for the fight to end anymore.

## v2.0.1
- Fixed: on Retail the counter no longer gets stuck after reloading the UI mid-combat (or in Mythic+/rated PvP, which restrict addons even out of combat) — it now waits silently and resumes by itself once the fight is over.
- Fixed: on Retail the FPS keybind toggle keeps working in combat instead of silently breaking after the addon loads.

## v2.0.0
- New: `/movefps` now opens a config window. A "move counter" button makes the counter drag-movable while it is on, with a translucent green grab square over the counter; the X/Y boxes show exact coordinates with two decimal places.
- New: an anchor picker chooses which part of the counter stays put when its width fluctuates (single-digit FPS vs triple-digit with two decimals) — the center, any of the four sides or any corner.
- New: text size is configurable with one decimal place and starts at the game's own counter size; the number of decimal places shown for the framerate (0, 1 or 2) is a small slider.
- Unified all game versions into a single addon so every feature works everywhere.
- Fixed: on Classic versions the counter no longer shows up at the center of the screen on login or reload; out of the box it now stays exactly where the game puts it, and once moved it stays put from the very first frame.
- The counter now keeps its position on its own, including when the micro menu moves or other addons shuffle the UI.
- Fixed: the remembered shown/hidden state now stays correct in every combination of toggling the counter, changing the remember option, and using the config window's preview.
- Fixed: positions saved by v1.9 with out-of-range coordinates (its command accepted any number) no longer lock the counter to the screen center; they fall back to the game's own placement.
- Existing settings carry over automatically: players who had configured a position keep it exactly, including which part of the counter was anchored; players who never moved the counter get the game's own placement instead of the old mid-screen default.
- On the first login after installing (or after upgrading from v1.9), the addon prints a short chat note about /movefps and /movefps reset.
- `/movefps reset` restores every setting to the defaults; any other input opens the config window.
