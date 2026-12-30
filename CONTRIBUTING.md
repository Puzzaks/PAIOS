# Contributing to PAIOS

Thank you for your interest in contributing! PAIOS is a Flutter application designed for local, private AI interaction. I welcome contributions that improve stability, add new features, or enhance the user experience.

## Quick Start

### Project Structure
To help you navigate the codebase, here are the key components:
- **Core Logic**: `lib/engine.dart` (`AIEngine`) is the central state management provider. It handles initialization, AI generation streams (Google AICore default + optional local GGUF `llama.cpp` backend), and app-wide state.
- **AI Interaction**: `lib/parts/gemini.dart` wraps Google AICore (`Gemini Nano`), alongside the native `llama.cpp` GGUF engine (`libpaios_llama.so`, ARMv8.2+ SIMD CPU, opt-in Vulkan GPU `GGML_VULKAN`, and experimental Pixel 11 Tensor G6 NPU `GGML_G6NPU`), HuggingFace GGUF Explorer, and `Settings -> Storage` management.
- **Documentation & Knowledge Base**: All deep-dive technical guides, engine architecture notes, and user FAQs live in the [GitHub Wiki](https://github.com/Puzzaks/PAIOS/wiki).
- **Prompt Engineering**: `lib/parts/prompt.dart` constructs the prompts sent to the model (system prompt + user history + context). The **Master Prompt** itself is located at `assets/prompts/system_default.md`.
- **UI**: All screens are located in `lib/pages/`. `chat.dart` manages the individual chat interface.

### Running Locally
1.  **Prerequisites**: [Flutter SDK](https://flutter.dev/docs/get-started/install) installed and Android SDK (`minSdk 33`, `targetSdk 36`).
2.  **Clone**: Clone the repository `git clone https://github.com/Puzzaks/PAIOS.git`
3.  **Dependencies**: Run `flutter pub get` to install packages.
4.  **Building a Clean Clone Without Firebase Credentials**:
    - Production `android/app/google-services.json` and `lib/firebase_options.dart` are not committed to the repository.
    - Pass `-PnoFirebase=true` when building without Firebase credentials (e.g., `flutter build apk --debug --android-project-arg=-PnoFirebase=true` or `./gradlew -PnoFirebase=true assembleDebug`), or provide a local stub `lib/firebase_options.dart`.
    - If building a local release APK/AAB without a release keystore (`android/key.properties`), pass `-PallowDebugSigning=true` (e.g., `--android-project-arg=-PallowDebugSigning=true`) so Gradle signs with the debug keystore instead of failing.
5.  **Run**: `flutter run` (Android is the primary targeted platform; a bundled offline Flutter Web UI is also built via `scripts/build_web_ui.ps1`).

## Golden Rule: Zero Hardcoded User-Facing Strings
All user-facing UI text **MUST** be localized:
- Always resolve visible strings through `dict.value('<key>', ...)` rather than hardcoding English literals in widgets or dialogs.
- Whenever you add or rename a localization key, add it to **all 6** bundled translation files in `assets/translations/` (`en.json`, `uk.json`, `zh.json`, `zh-Hans.json`, `de.json`, `tr.json`) so every locale stays 100% in sync with matching keys and valid UTF-8.

## Helping with Translations
I need your help to make PAIOS available to everyone!
1.  **Navigate** to `assets/translations/`.
2.  **Create** a new file for your language or regional code (e.g., `es.json` for Spanish or `pt-BR.json` for Brazilian Portuguese), copying the structure from `en.json`.
    -   **Locale Support**: Both standard two-letter language codes (e.g., `en`, `uk`, `de`, `tr`, `es`) **and** regional/script codes (such as `zh-Hans`, `pt-BR`) **are supported**. Match the file name (`<id>.json`) to the `id` in `assets/translations/languages.json` and register the asset in `pubspec.yaml`.
    -   You are also technically "welcome" to submit a Russian translation (`ru`). Please do so if you want to give me the satisfaction of declining your PR immediately.
3.  **Translate** the values (leave keys unchanged).
4.  **Register** your new language in `assets/translations/languages.json` and under `flutter.assets` in `pubspec.yaml`. Example:
    ```json
    {
      "origin": "Español",
      "name": "Spanish",
      "id": "es"
    }
    ```
5.  **Test** (optionally) by running the app and selecting the language in settings.
      - PAIOS always ships with bundled offline translation files in `assets/translations/` and uses them by default (and whenever offline).
      - Online translation/resource updates from GitHub are strictly opt-in in release builds.
6.  **Submit** a pull request.
7.  **Availability**: Once your PR is merged, your translation will be bundled in the next app release and available immediately to users who have opted in to online resource sync once GitHub's CDN propagates the changes.

## Submitting Changes

### Pull Requests
- **Focus**: Keep PRs focused on a single issue or feature.
- **Testing**: If you modify the engine, please ensure you test the "Happy Path" (sending a message, getting a response) on a supported device if possible.
- **Changelog**: The `CHANGELOG.md` will be updated with update notes after the release, I will do my best to include all the changes from the maintainers with due attribution.

### Release & Pre-Release Distribution Policy
- **Pre-Releases (`alpha` / `beta`)**: Distributed to the **Telegram Testing Group**, **GitHub Pre-Releases**, and **Google Play Internal Testing**.
- **Stable Releases**: Published across all channels including **Google Play**, **GitHub Releases**, and the self-hosted **F-Droid** repository (`Puzzaks/fdroid`, which receives **stable releases only**).

### Issues
- **Bug Reports**: Please include your device model, Android version, and active backend/model (**Gemini Nano via AI Core** vs. **Local GGUF** on CPU / Vulkan GPU / Tensor G6 NPU). For Gemini Nano issues, check the [Supported Devices & AICore Errors Wiki](https://github.com/Puzzaks/PAIOS/wiki/Supported-Devices-and-AICore-Errors) and make sure your device is in Google's [supported devices list](https://developers.google.com/ml-kit/genai#prompt-device) with a locked bootloader. Local GGUF inference runs on any ARM64 Android 13+ device without AI Core.
- **Feature Requests**: I love new ideas! Please check the [Roadmap](https://github.com/orgs/Puzzaks/projects/4) to see if it's already planned.
- **Technical Docs & FAQ**: See the [GitHub Wiki](https://github.com/Puzzaks/PAIOS/wiki) for architecture details and troubleshooting.

Thank you for helping make local AI better!
