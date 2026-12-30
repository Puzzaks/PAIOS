## Summary
<!-- Describe what this PR changes and why. Link issues with "Fixes #123". -->

## Checklist
- [ ] Zero hardcoded user-facing strings — all UI text uses `dict.value(...)` and is added to all 6 `assets/translations/*.json` files (`en`, `uk`, `de`, `tr`, `zh`, `zh-Hans`).
- [ ] `flutter analyze --no-fatal-infos` passes with 0 errors and 0 warnings.
- [ ] `flutter test` passes locally.
- [ ] `./gradlew :app:testDebugUnitTest -PnoFirebase=true` passes (if Kotlin/Gradle files changed).
- [ ] `CHANGELOG.md` updated, and relevant user-facing docs (`README.md`, `SECURITY.md`, `CONTRIBUTING.md`, and [GitHub Wiki](https://github.com/Puzzaks/PAIOS/wiki) for major/public releases) updated if behavior changed.
- [ ] No secrets, keystores, or `google-services.json` included.
