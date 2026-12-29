# Working on Tern

## Versions and releases

Before finishing a change to the app, decide how big it is, and say which you chose and why.

| Change | Version in `Support/Info.plist` | Release |
| --- | --- | --- |
| Fix, polish, or a minor feature: something added to what Tern already does (tab groups, a share button) | last number: 1.7.0 → 1.7.1 | none |
| Major feature: a whole new kind of thing Tern can do (notebooks, the grapher, the PDF view) | middle number: 1.7.1 → 1.8.0 | yes |
| A new generation of Tern, or a change that breaks existing files or settings | first number: 1.8.0 → 2.0.0 | yes |

- When in doubt, it is minor.
- Raise the version with every change to the app, however small, before building or installing it. Raise `CFBundleVersion` by one each time and never reset it. Version numbers never go down.
- The iPad app has the same version and build: `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `iPad/Tern.xcodeproj`, each in two places.
- Changes to documentation alone need no new version.
- A release is a `v1.8.0` tag on `prod` and a GitHub release with `Tern.zip`. Never make either for a minor change; the next major one brings it along, and its notes cover everything since the last release.
- A major change is worth a release, but publishing is public: ask before making it.
- With several dev branches open, take a version and build above the highest on any branch. If `main` has caught up with it by the time of merging, raise it again.

## Branches

| Branch | Holds | Changes when |
| --- | --- | --- |
| `prod` | the stable version, for daily use and releases | Alexander says to move it |
| `main` | everything Alexander tested and approved | Alexander approves a dev branch |
| dev branches, such as `tab-groups` | one piece of work, perhaps unstable | any time |

1. **Develop.** Start a dev branch from an up-to-date `main`, one per piece of work, in a worktree of its own under `.claude/worktrees/`. Commit and push to it freely. Never commit work straight to `main` or `prod`.
2. **Test.** Run `swift test`, and build the Mac app (`./build.sh`) and the iPad app. GitHub does the same on every push (`.github/workflows/test.yml`); all of it must pass.
3. **Hand it over.** Give Alexander the version, where its `Tern.app` is, what to try by hand, and what was not tested. Then leave that branch and its build alone, so what Alexander tries does not change meanwhile.
4. **Go on.** While Alexander tests, build the next piece on another branch and worktree. Start it from `main`; only when it needs work that is still being tested, start it from that branch, and say that it has to wait for it.
5. **Merge into `main`** only after Alexander tested that branch and approved it by name or without doubt about which one is meant. Passing tests are not an approval, and neither is approval of another branch. If it changed after Alexander tried it, or `main` moved on and the two had to be fitted together, run the tests again, say what changed, and ask again if it affects what Alexander tried.
6. **Move `prod`** only when Alexander says so: fast-forward it to a commit of `main`. After a fix made on `prod` itself, merge `main` into it instead. Ask separately about a release.

- A fix that `prod` needs before the rest of `main` is ready: a dev branch from `prod`, tested and approved in the same way, merged into `prod` and then into `main`.
- Never force-push or delete `main` or `prod`.
- Name a branch after what is in it, in a few plain words: `tab-groups`, `fix-graph-completion`. No version numbers, and no `release`, `final` or `new`. Do not pile new work onto a finished branch.
- When asked what is waiting, list the branches that are not in `main` with their version, whether the tests pass, and what Alexander still has to try; and what is in `main` but not in `prod`.
