# Bed headboard local curve evidence

Read-only audit of room 1's existing automatic reference frames. No images were uploaded, and no formal scene/project assets were modified.

The visible dark headboard edge has a shallow **dipped/concave** upper contour. It must not be described or rendered as a convex arch. Its far endpoint is covered by a lamp; this evidence is sufficient for matching a curved style, but not a full measured silhouette.

## Coarse-to-fine extraction

`coarsefine.py` uses the bed's existing negative-Z end plane, 33 transverse columns, 43 coarse samples at 25 mm increments, and at most four extra samples at 6.25 mm around an observed color transition. The headboard color is derived from the projected interior, with no preferred dark/wood hue. It finds a continuous material run, followed by three coarse observations outside that material.

`coarsefine-fit.json` summarizes a PCA-rectified image line/quadratic comparison at maximum image dimension 512. Three iterations reject image residuals beyond max(1.25 pixels, 3 scaled MAD). The image comparison prevents a mistaken proxy-plane pose from turning a straight edge into a curved one: a projective transform preserves straight lines.

| Frame | Inlier columns | Span px | Line RMS px | Curve RMS px | Curve sag px | RMS improvement | Local height quadratic |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1, `3A9D8A12-81DD-4E17-85C5-2FC2663D89BC` | 27 | 162.9518 | 1.53336 | 0.48779 | 4.59156 | 68.19% | +0.04478 |
| 2, `34B70CBA-0DD3-420E-B903-588052E2E20E` | 24 | 143.7772 | 1.37796 | 0.44199 | 4.05794 | 67.92% | +0.05293 |
| 18, `7A65B2F8-B936-4B97-915B-7FCF97326C40` | 7 | 34.9409 | 1.10474 | 1.10439 | 0.07176 | 0.03% | insignificant |

Frames 1 and 2 have normalized sag 0.0281774 and 0.0282238, respectively. Frame 2 has two lamp/occluder outliers rejected. Frame 18 fails the extent, count, sag, and improvement requirements and cannot vote for a style.

Overlay images: `coarsefine1.png`, `coarsefine2.png`. `dense1.png` and `dense2.png` are the initial 65-column, fully fine-sampled experiment. `upright1.png` is a rotation solely for visual inspection.

## Production implementation

Added `Shared/BedHeadboardStyle.swift` and `Tests/BedHeadboardStyleTests.swift`. The production sampler is passed the caller's existing projection/color/occlusion closure and requires at least 20 inlier columns, image span 80 px, normalized transverse extent 0.9, sag 2.5 px, quadratic RMS <= 1 px, RMS improvement >= 55%, and local-plane height bow >= 12 mm. At least 80% of boundary observations must remain after outlier removal.

Consensus requires two distinct camera views, the same headboard end, the same curvature sign, and normalized-sag ratio <= 1.75. Conflicting concave/convex evidence is rejected. Diagnostics are revalidated (including finite values, rigid transforms and dependent metric consistency), so malformed Codable values cannot enter consensus.

The matcher outputs `.dipped` or `.arched`, never missing outline points. The root integration retains the full-width `topProfile` channel independently and may use this local curve evidence only for a labeled approximate template.

## Validation and limits

Production helper parsed and independently typechecked/linked using swiftc. Seven XCTest cases pass in `standalone-tests.log`; the standalone compile supplies only lightweight frame/enum/rigid-validation stubs. Cases cover concave/convex, straight slope, insufficient span, alternate foreground hue, bounded sampling, duplicate/same camera views, contrary curvature, occluder outlier, repeated columns, nonfinite input, Codable persistence, and invalid diagnostic claims.

No Xcode build or app deployment was run by this agent. The Python audit deliberately omits object occlusion to isolate the boundary fitting; the root must verify the entire production pipeline, which retains occlusion and can conservatively reject more columns. This is a single real-world furniture style example, not general furniture reconstruction or calibrated geometry recovery.
