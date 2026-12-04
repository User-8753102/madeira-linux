# Ball Hop (standalone)

The loading-screen mini-game on its own, without Madeira, to try and review it first.

- `BallHop.swift`: the whole game. Rules (Foundation only), the view (UIKit, one CADisplayLink at
  30 fps, 15 when hot or in Low Power Mode, stopped outside a run), the drawing (Core Graphics into a
  192x72 bitmap) and the pixel art (two cars, the ball, a 3x5 digit font), all drawn in code.
- `App.swift`: a test app around it (title, best score, "Tap to play").
- `run.sh`: builds `build/BallHop.app` for the iOS Simulator; `./run.sh --run` installs and opens it
  on the booted simulator. No Xcode project, no signing.

Rules test: `python3 tests/host/check-ball-hop.py`.

Not in Madeira yet. The starting-screen integration (panel after 6 s, settings, close when the game
is ready) waits on the local branch `local/ball-hop-integration`.
