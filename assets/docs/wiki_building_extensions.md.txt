# Building M3x Mesh Extensions

Third-party Android and Flutter apps can expose on-device tools to PAIOS (and invoke PAIOS's local Gemini Nano engine) over **M3x Mesh**—a decentralized Android `ContentProvider` IPC protocol using JSON-RPC 2.0 and MCP-compatible tool schemas.

> [!NOTE]
> **Official Flutter/Android Package**: Install **[`m3x_mesh` on pub.dev](https://pub.dev/packages/m3x_mesh)** (`m3x_mesh: ^1.1.8`). It bundles `M3xMeshContentProvider`, `M3xMeshPlugin`, manifest `<queries>` / `<provider>` auto-merging, `M3xTool`, `M3xToolRegistry`, and `M3xMeshClient`.

---

## 1. Android Manifest & Package Visibility

PAIOS discovers installed M3x Mesh nodes dynamically via Android `PackageManager` using two mechanisms:
1. `queryIntentContentProviders` for action `com.puzzak.m3x.mesh.ACTION_MESH_NODE`.
2. `queryContentProviders` matching authorities ending in `.mesh` (`<applicationId>.mesh`).

### Flutter Apps Using `m3x_mesh`
When you add `m3x_mesh` to `pubspec.yaml`, the plugin's Android manifest automatically merges the `<queries>` declaration and exported `M3xMeshContentProvider` bound to `${applicationId}.mesh`:

```xml
<!-- Automatically merged by https://pub.dev/packages/m3x_mesh -->
<queries>
    <intent>
        <action android:name="com.puzzak.m3x.mesh.ACTION_MESH_NODE" />
    </intent>
</queries>

<application>
    <provider
        android:name="com.puzzak.m3x_mesh.M3xMeshContentProvider"
        android:authorities="${applicationId}.mesh"
        android:exported="true">
        <intent-filter>
            <action android:name="com.puzzak.m3x.mesh.ACTION_MESH_NODE" />
        </intent-filter>
    </provider>
</application>
```

### Optional `<application>` Metadata for Headless & Overlay Execution

If your extension needs to answer tool calls while closed (cold start), declare one of these options in your app's `AndroidManifest.xml`:

| `<meta-data>` Key | Value Type | Behavior |
| :--- | :--- | :--- |
| `com.puzzak.m3x.mesh.HEADLESS_ENTRYPOINT` | `String` | Top-level `@pragma('vm:entry-point')` Dart function name. `M3xMeshPlugin` spins up a headless `FlutterEngine` (up to `6s` boot timeout) to answer `call_tool` without opening UI. |
| `com.puzzak.m3x.mesh.REQUIRES_FOREGROUND_OVERLAY` | `Boolean` | Set `true` if your tool requires a foreground UI activity (returns `HEADLESS_OVERLAY_REQUIRED` when closed so the caller launches your overlay). |
| `com.puzzak.m3x.mesh.OVERLAY_ACTIVITY` | `String` | Explicit activity class name (e.g., `.MeshOverlayActivity`) to launch for interactive/foreground tool calls. You can also advertise an `<intent-filter>` with action `com.puzzak.m3x.mesh.ACTION_MESH_OVERLAY`. |

> [!TIP]
> **Pure-Kotlin / Non-Flutter Apps**: Native Android apps do not need Flutter at all. Implement a standard exported `ContentProvider` with authority `${applicationId}.mesh`, the `com.puzzak.m3x.mesh.ACTION_MESH_NODE` intent filter, and handle `call("query_tools", ...)` and `call("call_tool", ...)` directly.

---

## 2. IPC Protocol & Tool Schema Registration

Every M3x Mesh `ContentProvider` (`content://<package>.mesh`) implements two `ContentProvider.call(method, arg, extras)` methods and returns a `Bundle` containing a `"response"` JSON string:

### A. Tool Discovery (`method = "query_tools"`)

PAIOS calls `query_tools` with a **`2`-second timeout per app**. `M3xMeshContentProvider` resolves schemas in priority order:
1. **Live in-memory registry** (`M3xMeshPlugin.declaredToolsJson`, synced via `meshClient.syncDeclaredTools()`).
2. **Persisted cache** (`SharedPreferences("m3x_mesh_prefs")` key `"declared_tools"`, written automatically by `syncDeclaredTools()`).
3. **Static fallback asset** (`flutter_assets/assets/mesh_tools.json`)—recommended so PAIOS can discover your tools even if the user has never opened your app yet.

Each tool follows the MCP / OpenAPI 3.0 JSON Schema format:

```json
[
  {
    "name": "get_sensor_reading",
    "description": "Reads the latest local temperature sensor value in Celsius.",
    "parameters": {
      "type": "object",
      "properties": {
        "room": {
          "type": "string",
          "description": "Room name (e.g. 'living_room', 'office')"
        }
      },
      "required": ["room"]
    }
  }
]
```

> [!IMPORTANT]
> **Keep Tool Schemas Concise**: PAIOS compacts enabled tool schemas to fit Gemini Nano's on-device context window (`3500` chars budget on Nano v4, `2200` chars on Nano v3). Use short, unambiguous tool names, minimal required parameters, and crisp 1-sentence descriptions.

### B. Tool Execution (`method = "call_tool"`)

PAIOS sends a JSON-RPC 2.0 request in `extras.getString("payload")` (and `arg`):

```json
{
  "jsonrpc": "2.0",
  "id": "1734402400123",
  "method": "get_sensor_reading",
  "params": { "room": "office" }
}
```

Your provider returns a JSON-RPC 2.0 response in `resultBundle.putString("response", ...)`:

```json
{
  "jsonrpc": "2.0",
  "id": "1734402400123",
  "result": { "room": "office", "celsius": 22.4, "unit": "C" }
}
```

### Dispatch Priority Inside `M3xMeshContentProvider`

When `call_tool` arrives, `m3x_mesh` resolves a handler in this order:
1. **Running Flutter Host**: Any active isolate that called `meshClient.startListening()`.
2. **Native Kotlin Headless Handler**: `M3xMeshContentProvider.headlessHandler` (runs immediately in Kotlin without booting Flutter—ideal for fast background queries).
3. **Headless Flutter Cold-Boot**: Starts `HEADLESS_ENTRYPOINT` (if declared in manifest) and waits up to `6s` for `startListening()`.
4. **Foreground Overlay Fallback**: If `REQUIRES_FOREGROUND_OVERLAY` is `true` or an overlay activity is resolved, returns `status = "HEADLESS_OVERLAY_REQUIRED"` (error code `-32001`), prompting the caller to launch your overlay activity via `startActivityForResult`.
5. **Not Running**: Otherwise returns `status = "APP_NOT_RUNNING"` with JSON-RPC error `-32603`.

---

## 3. Permission & Trust Gating in PAIOS

PAIOS enforces explicit user consent for third-party extensions in **Settings -> Extensions**:

- **First-Party Apps (`page.puzzak.*`, `com.puzzak.*`)**: Enabled by default once installed.
- **Third-Party Extensions**: Discovered automatically and shown under **Connected Extensions**, but **disabled by default** until the user either:
  - Toggles your extension **ON** individually, or
  - Enables **"Allow all new extensions"** in **Settings -> Extensions**.
- **Schema Inspector**: Users can tap any connected extension card in **Settings -> Extensions** to inspect every tool name, description, and JSON parameter schema your app advertises.
- **Debug Builds**: `M3xMeshClient` sets `bypassAuthInDebug = kDebugMode` so debug-signed APKs can freely test over the mesh during development.

---

## 4. Timeouts & Error Handling

- **Discovery Timeout**: `2` seconds per app in `M3xMeshClient.discoverInstalledTools()`.
- **Execution Timeout**: `15` seconds inside `M3xMeshContentProvider` (`CountDownLatch.await`) and `16` seconds end-to-end in `M3xMeshClient.execute()`. Keep tool handlers fast—ideally under `3–5` seconds.
- **Standard JSON-RPC 2.0 Error Codes (`M3xToolError`)**:

| Code | Constant | Meaning |
| :---: | :--- | :--- |
| `-32700` | `parseError` | Malformed JSON payload |
| `-32600` | `invalidRequest` | Missing or invalid JSON-RPC envelope |
| `-32601` | `methodNotFound` | Unknown tool name or unsupported provider method |
| `-32602` | `invalidParams` | Parameter validation failed (`M3xTool.validateArguments`) |
| `-32603` | `internalError` | Unhandled exception, timeout, or `APP_NOT_RUNNING` |
| `-32001` | *(overlay required)* | `HEADLESS_OVERLAY_REQUIRED` — caller should launch overlay UI |

Always return structured error messages rather than crashing the provider process; PAIOS feeds tool errors cleanly back to Gemini Nano so the model can recover or explain the issue to the user.

---

## 5. Minimal Working Examples

### Example A: Flutter Extension Using `m3x_mesh`

Add [`m3x_mesh`](https://pub.dev/packages/m3x_mesh) to `pubspec.yaml`:

```yaml
dependencies:
  m3x_mesh: ^1.1.8
```

Register your tools, sync their schemas, and mark the isolate ready to receive incoming calls:

```dart
import 'package:m3x_mesh/m3x_mesh.dart';

late final M3xMeshClient meshClient;

Future<void> initMeshExtension() async {
  final registry = M3xToolRegistry([
    M3xTool(
      name: 'get_sensor_reading',
      description: 'Reads the latest local temperature sensor value in Celsius.',
      parameters: const {
        'type': 'object',
        'properties': {
          'room': {
            'type': 'string',
            'description': 'Room name (e.g. office, living_room)',
          },
        },
        'required': ['room'],
      },
      handler: (args) async {
        final room = args['room']?.toString().trim() ?? 'office';
        return {
          'room': room,
          'celsius': 22.4,
          'unit': 'C',
        };
      },
    ),
  ]);

  meshClient = M3xMeshClient(
    localAppId: 'com.example.sensors',
    localRegistry: registry,
  );

  // Persist schemas for cold-start discovery & register incoming IPC listener
  await meshClient.syncDeclaredTools();
  await meshClient.startListening();
}
```

### Example B: Native Kotlin Headless Handler (Zero Flutter Cold-Boot)

For instant background responses even when your UI is closed, register `M3xMeshContentProvider.headlessHandler` in your `Application.onCreate()` or `MainActivity.onCreate()`:

```kotlin
import com.puzzak.m3x_mesh.M3xMeshContentProvider
import org.json.JSONObject

fun registerHeadlessTools() {
    M3xMeshContentProvider.headlessHandler = { caller, payload, callback ->
        val req = runCatching { JSONObject(payload) }.getOrNull()
        val id = req?.optString("id", "0") ?: "0"
        val method = req?.optString("method", "").orEmpty()
        val params = req?.optJSONObject("params")

        if (method == "get_sensor_reading") {
            val room = params?.optString("room", "office").orEmpty()
            val response = JSONObject().apply {
                put("jsonrpc", "2.0")
                put("id", id)
                put("result", JSONObject().apply {
                    put("room", room)
                    put("celsius", 22.4)
                    put("unit", "C")
                })
            }.toString()
            callback(response)
            true // handled natively
        } else {
            false // fall through to Flutter host or error
        }
    }
}
```

Include a matching static `assets/mesh_tools.json` in your Flutter bundle (registered in `pubspec.yaml` under `flutter: assets:`) so `query_tools` works immediately after installation.

---

## 6. Calling PAIOS from Your App

Your app can also call PAIOS's on-device Gemini Nano engine via `M3xMeshClient`:

```dart
// Check if PAIOS & Gemini Nano are ready
final status = await meshClient.checkAppStatus('paios');

// Silent/headless query
final reply = await meshClient.callTool(
  'paios',
  'query_local_ai',
  {'prompt': 'Summarize this sensor log in one sentence.'},
);

// Or open the interactive PAIOS Assistant Overlay bubble on top of your app
await meshClient.openAssistantBubble(
  targetApp: 'paios',
  prompt: 'Explain these sensor readings',
  contextData: '{"office": 22.4}',
);
```

---

**Related Pages:** [M3x Mesh Ecosystem & Extensions](M3x-Mesh-and-Extensions) · [Local AI Server & Eval Suite](Local-AI-Server-and-Eval-Suite) · [System Assistant Overlay & Screen Inspection](System-Assistant-Overlay)
