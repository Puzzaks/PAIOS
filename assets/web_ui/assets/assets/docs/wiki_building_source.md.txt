# Building from Source

PAIOS targets **Android 13+ (`minSdk = 33`, `targetSdk = 36`)** using Flutter (`Dart ^3.9.2`), Kotlin (`JVM 11`), C++/CMake (`libpaios_llama.so` for Local GGUF), and the published `m3x` packages (`m3x`, `m3x_ui`, `m3x_dict`, `m3x_core`, `m3x_chat`, `m3x_mesh`).

---

## Prerequisites

- **Flutter SDK** (supporting Dart `^3.9.2`)
- **Android SDK** (`compileSdk` / `targetSdk 36`, `minSdk 33`), **NDK / CMake** (for native `llama.cpp` / `libpaios_llama.so`), & **JDK 11+**
- **Git**
- **Physical Android Device**: Any **ARM64 Android 13+** device can run the optional **Local GGUF Engine (`llama.cpp`)**. For live **Google AI Core (Gemini Nano)** testing, use a device on the [Supported Devices list](Supported-Devices-and-AICore-Errors) with Android 14+, **Google AICore** installed, and a **locked bootloader**.

---

## Setup & Dependencies

```bash
git clone https://github.com/Puzzaks/PAIOS.git
cd PAIOS
flutter pub get
```

---

## Running Unit & Widget Tests

### Flutter / Dart Test Suite
Run all Dart unit and widget tests sequentially (`-j 1` prevents concurrent Hive/temp file contention):

```bash
flutter test -j 1
```

Covers engine hardening (`hardening_184_test.dart`), translator parity & mojibake immunity (`bugfix_v3_translator_test.dart`, `translation_parity_and_refs_test.dart`), storage migration (`storage_and_migration_test.dart`), viewport layout (`viewport_scroll_test.dart`), docs/tools (`doc_service_test.dart`, `internal_tools_service_test.dart`), onboarding (`intro_test.dart`), and M3x Mesh (`mesh_test.dart`).

### Android Kotlin JVM Unit Tests
Run native Kotlin unit tests (covering `PaiosModelHelperTest.kt` and `InternalToolsHelperTest.kt`):

```powershell
cd android
.\gradlew.bat :app:testDebugUnitTest
```
*(On Linux/macOS, use `./gradlew :app:testDebugUnitTest`.)*

---

## Building APKs, FOSS Builds & Release Signing

```bash
# Standard release build (requires android/key.properties)
flutter build apk --release

# Contributor / local release build without release keystore or google-services.json (FOSS / F-Droid mode)
flutter build apk --release --dart-define=NO_FIREBASE=true \
  -PnoFirebase=true -PallowDebugSigning=true
```

### Gradle Build Flags (`android/app/build.gradle.kts`)
- **`-PnoFirebase=true`**: Strips Firebase Analytics, Crashlytics, and Remote Config plugins/dependencies so **FOSS / F-Droid** and contributor builds compile cleanly without `android/app/google-services.json`.
- **`-PallowDebugSigning=true`**: Explicitly opts into debug signing for `release` builds when `android/key.properties` is absent (e.g., contributor local builds and CI PR checks), preventing accidental unsigned or debug-signed production releases.

---

## Contributing Guidelines

- Please check [CONTRIBUTING.md](https://github.com/Puzzaks/PAIOS/blob/main/CONTRIBUTING.md) and [SECURITY.md](https://github.com/Puzzaks/PAIOS/blob/main/SECURITY.md) before opening a PR.
- When reporting device/AICore bugs on [GitHub Issues](https://github.com/Puzzaks/PAIOS/issues), include your **device model**, **Android OS version**, **AICore version**, and any surfaced `GenAiException.ErrorCode` (`-101`, `9`, `601`, `606`, etc.).

---

**Related Pages:** [Architecture & Model Variants](Architecture-and-Model-Variants) · [Supported Devices & AICore Error Taxonomy](Supported-Devices-and-AICore-Errors) · [Roadmap & Changelog](Roadmap-and-Changelog)
