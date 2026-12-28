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
- A release is a `v1.8.0` tag and a GitHub release with `Tern.zip`. Never make either for a minor change; the next major one brings it along, and its notes cover everything since the last release.
- A major change is worth a release, but publishing is public: ask before making it.

## Branches

- Name a branch after what is in it, in a few plain words: `tab-groups`, `fix-graph-completion`. No version numbers, and no `release`, `final` or `new`.
- One branch per piece of work, started from an up-to-date `main` and merged back into it when done. Do not pile new work onto a finished branch.
