# Letter embeddings

How `Resources/LetterEmbedding.mlpackage` is trained: the Core ML model used alongside `LetterMeasurements` for Similar Fonts and automatic classification (see `LetterEmbedding` and [Architecture](../../docs/ARCHITECTURE.md#coverage-and-similarity)).

It trains on open-license fonts read straight from disk: Google Fonts under OFL, Apache and UFL, plus optional MIT/OFL/Apache repositories via `--extra`. Nothing is installed or activated, and no font files go into this repository or the exported model.

## Setup

Keep the font clones, Python virtual environment and work folder outside this repository, and run Python with `-I` (isolated mode):

```sh
T=~/Downloads/cicero-training
git clone --depth 1 https://github.com/google/fonts "$T/google-fonts"
python3 -m venv "$T/venv" && "$T/venv/bin/pip" install torch numpy coremltools
```

## Train and export

```sh
# 1. Build the font manifest and families list from Google Fonts.
"$T/venv/bin/python" -I scripts/embedding/prepare.py "$T/google-fonts" "$T/work"

# 2. Render the 19 training letters with Cicero’s own LetterImages.swift.
swiftc -O -parse-as-library scripts/embedding/render-letters.swift \
    Sources/CiceroCore/Similarity/LetterImages.swift -o /tmp/render-letters
/tmp/render-letters "$T/work/manifest.json" "$T/work/letters"

# 3. Train the shipping architecture (ResNet + cross-letter attention) on all families,
#    fit the classification head, and export to Core ML.
"$T/venv/bin/python" -I scripts/embedding/train.py train "$T/work" \
    --arch resnet --epochs 60 --fold -1 --soft 2 --instance 0.3
"$T/venv/bin/python" -I scripts/embedding/train.py classify "$T/work"
"$T/venv/bin/python" -I scripts/embedding/train.py export "$T/work" Resources/LetterEmbedding.mlpackage
```

Two optional inputs:

- **Extra repositories (`--extra`):** to include additional verified OFL/Apache/MIT font repositories in `$T/extra-fonts`, compile the font inspector first and pass `--extra`:
  ```sh
  swiftc -O -parse-as-library scripts/embedding/inspect-fonts.swift -o /tmp/inspect-fonts
  "$T/venv/bin/python" -I scripts/embedding/prepare.py "$T/google-fonts" "$T/work" --extra "$T/extra-fonts"
  ```
- **Letter measurements (`--measurements`):** if you have the private test suite, generate `$T/work/measurements.tsv` with `CICERO_EMBEDDING_WORK="$T/work" swift test --filter EmbeddingEvaluation` and pass `--measurements "$T/work/measurements.tsv"` to `train.py train`. The model in `Resources` learned from them, so train with them to match it.

## After exporting

A new model changes every family’s embedding vector. Raise `MeasurementIndex.version` in `Sources/CiceroCore/Similarity/MeasurementIndex.swift` whenever you replace `Resources/LetterEmbedding.mlpackage`, so existing caches recompute.

## How training works

- **Designs:** a family’s uprights at a given width and optical size (including condensed/expanded and small/large variable instances) or its italics each form one design. Sibling families named for a width, size or style (like DM Serif Display and Text, or Roboto and Roboto Mono) share batches, so that slant, width and optical size count.
- **Inputs:** 19 rendered letters (each centered by its ink in a 64×64 square) plus their horizontal advances (`letters-advances.f32`), so the model can see letter width and monospaced spacing.
- **Objectives:** `--soft 2` pulls designs with similar Google style tags together while `--instance 0.3` keeps each design distinct.
- **Classification head (`classify`):** trains a small classifier on the frozen embedding for Serif, Sans Serif, Script and Ornamental from Google’s metadata (see `label` in `train.py`). It says how often it’s right on the held-out families, and how often when it’s sure: `ClassificationGuesses.letterLikelihood` goes by that.
- **Other flags:** `train.py` also documents experimental flags (`--stretch`, `--invariant`, `--mix`, `--together small`, `--ema`, `--strips`, `--details`) that are off, as they did no better. Note that `--strips` and `--details` add extra Core ML inputs, which `LetterEmbedding` detects automatically.

## Evaluating

Training takes about 15 minutes on an M1 Pro. Every 10 epochs, `train.py` evaluates on the held-out 10% of families (`--fold 0` through `9`; `--fold -1` trains on all families with no holdout). Because a single fold’s scores vary more than small model tweaks, compare across several folds. Reported metrics:

- How often a style’s nearest neighbor belongs to the same design.
- How closely the 10 nearest upright designs share Google tags and category.
- Upright/italic purity among the 10 nearest neighbors.
- Mean width difference among the 10 nearest neighbors, in `SimilarFonts` steps.
