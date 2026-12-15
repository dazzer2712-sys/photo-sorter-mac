# Photo Sorter (Mac app)

A small SwiftUI app that tidies a folder or drive of photos and videos into Sorted/YYYY/YYYY-MM, keeps edited pictures (_Edited) apart from exact duplicates (_Duplicates), never deletes anything, and has a one-click undo.

- Sources/SorterCore: all the sorting rules (no windows; tested on Linux and macOS)
- Sources/PhotoSorter: the SwiftUI window
- Sources/sorter-cli: tiny command-line wrapper used by the tests
- Tests and scripts/e2e_test.py: unit tests and a fake-library end-to-end test
- .github/workflows/build-app.yml: builds the unsigned .app on a GitHub macOS runner

No secrets and no network use: everything happens on the user's own Mac.
