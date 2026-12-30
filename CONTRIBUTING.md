# Contributing to Cicero

Thank you for helping! You don’t have to write code.

## Without code

- **[Report a bug or suggest a feature](https://github.com/opr-inzn/cicero/issues/new/choose).** The [roadmap](docs/ROADMAP.md) shows what’s already planned.
- **[Try the nightly](README.md#try-new-features-first)** and report what breaks before it reaches everyone.
- **[Test fonts beyond Latin](README.md#help-wanted-fonts-beyond-latin).** Only share font files if their license allows it.
- **[Review translations](https://cicero.maximilianinzinger.com/translations/)** in your browser.

## With code

1. **Agree on larger changes first.** [Open an issue](https://github.com/opr-inzn/cicero/issues/new/choose) before you put time into one. Small fixes don’t need it.
2. **Find your way around.** [ARCHITECTURE.md](docs/ARCHITECTURE.md) explains the code, and [SPEC.md](docs/SPEC.md) how each part of the app behaves.
3. **Build and try it.** See below.
4. **Open a pull request** against `main`, with one change in each.

### Build

You need a Mac with Apple silicon, macOS 15 or later and Xcode 26 or later.

```sh
./scripts/build-app.sh --debug     # quick to build, slower to run
./scripts/build-app.sh             # as it ships, for checking speed
```

Both make `build/Cicero.app`. Add `--install` to copy it to your Applications folder too.

> [!WARNING]
> Your build uses the same library and settings as the Cicero you have installed. Before you test a change that moves, deletes or activates fonts, choose **File → Back Up Library** and check **Include font files**.

### Test

The test suite isn’t in this repository, so try your change in the app. The full suite runs before a pull request is merged.

### Pull request

Please say:

- **What changes for users**, in a sentence or two. The release note is written from it, so leave [CHANGELOG.md](CHANGELOG.md) as it is.
- **What you tested**, with your macOS version and roughly how many fonts you have, and what you didn’t test.

Add a screenshot if the change is visible. AI tools are fine, but read and test the change yourself before you send it.

## License

Your contribution is released under the [MIT License](LICENSE), like the rest of Cicero.
