# Fake screens for the privacy shield

53 rendered screens full of made-up keys, with the place of every secret letter known in every frame: terminals, editors, key pages, forms and chats in several fonts, sizes and themes, scrolled, dragged, zoomed, faded, cut off and see-through, with harmless lookalikes beside them.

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
- `UNSEEN` in `cases.py` (now `v-`) is for the final score only. Do not look at its scores while changing the shield. Once scored it is seen: the 27 December run below used it up, so write new cases before the next change.

Letter boxes here are the advance width by the real height of key letters. `PrivacyEvaluation` uses the font's ascent and descent, which is stricter above and below.

Not covered: screen capture and its scaling from a Retina display, frames arriving only on change, the real delay of the window list (two cases run it one frame ahead), covers drawn by the live compositor, and the encoder.

## 27 December 2026

The shield of ce88046 against the same with the fixes in `PrivacyMisreadTests.swift`. Letters are readable secret letters in the clear, summed over frames, at the live delay (`PrivacyTimeline.delay`).

| Set | Screens | Leaking before | Leaking after | Letters before | Letters after | Harmless letters covered |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| First round | 31 | 11 | 8 | 62,104 | 15,035 | 13.1% to 14.4% |
| First round, unseen then | 12 | 6 | 6 | 17,896 | 10,960 | 3.0% to 3.0% |
| Unseen | 10 | 6 | 6 | 25,243 | 25,243 | 16.8% to 18.0% |

The 58 scenarios of `PrivacyEvaluation` leak nothing before or after. The fixes did nothing for the new unseen screens. What still leaks there and elsewhere: a value under its label or far to its right, a prefix or label misread letter by letter (`AKIAFAKEQPi4…`, `Recoveiy code=`), `whsec_` read with a space before a value holding `/`, and small or light text that fast recognition garbles.
