# Contributing to Cicero

Thank you for helping. Bug reports, ideas, sample fonts, sample texts, translations and pull requests are all welcome.

## Ways to help

- **Report a bug.** [Open an issue](https://github.com/opr-inzn/cicero/issues/new/choose) and say what happened, what you expected and how to repeat it.
- **Suggest a feature.** Look at the [roadmap](docs/ROADMAP.md) first, then [open an issue](https://github.com/opr-inzn/cicero/issues/new/choose) and say what it would help you with.
- **Try the nightly.** [Nightly versions](README.md#try-new-features-first) have new features and fixes first, so your reports help before everyone gets them.
- **Test fonts beyond Latin.** If you work with Arabic, Devanagari, Thai, Japanese or any other script, [say what looks wrong or is missing](README.md#help-wanted-fonts-beyond-latin). Only share font files if their license allows it.
- **Review translations.** You can do it [in your browser](https://cicero.maximilianinzinger.com/translations/), without an account.

## Before you write code

Small fixes don’t need an issue. For anything larger, please [open an issue](https://github.com/opr-inzn/cicero/issues/new/choose) first, so we can agree on the approach before you put time into it.

To find your way around the code, read [ARCHITECTURE.md](docs/ARCHITECTURE.md). [SPEC.md](docs/SPEC.md) describes how each part of the app behaves.

## Building

You need a Mac with Apple silicon, macOS 15 or later and Xcode 26 or later. The Command Line Tools alone can compile the code, but not build the app.

```sh
swift build                        # compile the code
./scripts/build-app.sh --debug     # build build/Cicero.app, quick to build and slower to run
./scripts/build-app.sh             # build it as it ships, for checking speed
./scripts/build-app.sh --install   # the same, and copy it to /Applications
```

Your build uses the same library and settings as the Cicero you have installed. Before you test a change that moves, deletes or activates fonts, make a backup with **File → Back Up Library**, with **Include font files** checked.

## Testing

The test suite isn’t in the public repository, so you can’t run it from a clone. Try your change in the app instead, and describe that in the pull request. I run the full suite before I merge.

## Pull requests

Open pull requests against **`main`**, with one change in each. Please include:

- **What changed for users**, in a sentence or two. I write the release note from it, so you don’t need to edit [CHANGELOG.md](CHANGELOG.md).
- **What you tested:** the steps, the fonts, your macOS version and roughly how many fonts your library has.
- **What you didn’t test**, and anything you’re unsure about, like the effect on speed.
- **A screenshot**, if the change is visible.

You can use AI tools, and you don’t need to say so. You’re responsible for the change either way, so please read and test it before you send it.

## Versions

- **Nightly versions** are built from `main`, most days when something changed. They’re named after the next version and the date and time of the build in UTC, like `0.14.1-nightly.20261210.1832`.
- **Stable versions** are made from the latest nightly and have a plain number, like `0.14.0`.
- **The build number** is the date and time of the build, like `20261210.1832`. Cicero uses it to tell which version is newer.

## License

By contributing, you agree that your contribution is released under the [MIT License](LICENSE), like the rest of Cicero.
