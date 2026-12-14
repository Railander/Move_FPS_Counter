# Move FPS Counter

Super lightweight addon that moves the default FPS counter and remembers its state, on every version of the game. Type `/movefps` in chat to open the configuration window.

## Commands

- `/movefps` — open or close the configuration window
- `/movefps reset` — restore every setting to the game's defaults

Any other input does the same.

## The config window

- **move counter** — turn on move mode, then drag the counter anywhere; a green square marks its exact spot. Closing the window leaves move mode.
- **X / Y** — move the counter, with boxes for exact values (or drag it in move mode)
- **Size** — change the counter's text size, starting at the game's own size
- **Decimals** — choose how many decimal places the framerate shows (0, 1 or 2)
- **Anchor** — which part of the counter stays put (center, any side or any corner) when its width fluctuates between single-digit and triple-digit FPS
- **Strata** — how far in front of the rest of the interface the counter is drawn: 2 is the lowest, 9 the highest. It starts at the game's own level.
- **Color** — tint the FPS text using the color picker swatch or an `RRGGBB` hex code (defaults to stock white `FFFFFF`)
- **Label** — show or hide the `"FPS:"` prefix before the number
- **Remember** — remember the counter's shown/hidden state between sessions, so it comes back exactly as you left it when you login/reload

## Compatibility

- World of Warcraft: Forever (1.60.1)
- World of Warcraft: Midnight (12.1.7)
- World of Warcraft: Mists of Pandaria (5.5.4)
- World of Warcraft: Cataclysm (4.4.2)
- World of Warcraft: Wrath of the Lich King (3.4.3)
- World of Warcraft: The Burning Crusade (2.5.6)
- World of Warcraft: Classic Era (1.15.9)

## Links

- [Changelog](CHANGELOG.md)
