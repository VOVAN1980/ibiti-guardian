// Known layout failures: '<screen>@<size>@x<scale>' -> what fails and where
// (file:line). Their tests are skipped (the reason shows in the test name)
// until the screen is fixed; run with --dart-define=LAYOUT_SURVEY=true to
// re-check them all. Remove an entry once its screen is fixed.
//
// Empty since 2026-12-13: every screen passes at every size and text scale.

const Map<String, String> kKnownLayoutIssues = {};
