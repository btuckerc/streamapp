# Fake screens for the privacy shield

43 rendered screens full of made-up keys, with the place of every secret letter known in every frame: terminals, editors, key pages, forms and chats in several fonts, sizes and themes, scrolled, dragged, zoomed, faded, cut off and see-through, with harmless lookalikes beside them.

```sh
python3 bench/screens/screens.py                       # draw, check the boxes, score on the Mac, write the report
python3 bench/screens/screens.py --open                # leave out the unseen cases, for use while changing the shield
python3 bench/screens/screens.py --only term-dark --before old/results.json --clip
python3 bench/screens/cases.py                         # after editing a case: rewrite jobs/*.json
python3 bench/screens/test_screens.py                  # its own tests
```

- Drawing uses the film `secrets_screen` of the `films` repository (`FILMS` says where it is). Off a Mac, scoring goes over `ssh` to a folder of its own (`--mac`, `--mac-dir`), whose contents are replaced by this tree.
- Jobs hold what kind of key goes where and a seed. Keys are made at draw time and stay under `.cache/`.
- Before a case is scored, 13 frames are drawn again without every third secret letter. What differs must lie inside the letters' boxes, and every box must hold some of it.
- `PrivacyScreens.swift` runs `PrivacyEvaluation`'s scanning, timing, planning and scoring on the pictures. A small version runs in every `swift test`. With the shield off every case must leak.
- Each leaked letter gets a cause from the scans on either side of the frame: `reading` (no text read there), `pattern` (read, not called secret), `tracking` (called secret, cover elsewhere) or `timing` (on screen only between scans).
- Cases starting `u-` are for the final score only. Do not look at them while changing the shield. Once they have guided a change, write new ones.

Letter boxes here are the advance width by the real height of key letters. `PrivacyEvaluation` uses the font's ascent and descent, which is stricter above and below.

Not covered: screen capture and its scaling from a Retina display, frames arriving only on change, the real delay of the window list (two cases run it one frame ahead), covers drawn by the live compositor, and the encoder.
