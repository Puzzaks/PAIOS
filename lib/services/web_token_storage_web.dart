import 'dart:js_interop';
import 'dart:js_interop_unsafe';

const String _kPaiosWebTokenKey = 'paios_web_session_token';

JSObject? _getLocalStorage() {
  try {
    return globalContext.getProperty<JSObject?>('localStorage'.toJS);
  } catch (_) {
    return null;
  }
}

/// Reads the persisted PAIOS web session token from browser `localStorage`.
String? readStoredWebToken() {
  try {
    final storage = _getLocalStorage();
    if (storage == null) return null;
    final raw = storage
        .callMethod<JSString?>('getItem'.toJS, _kPaiosWebTokenKey.toJS)
        ?.toDart
        .trim();
    if (raw == null || raw.isEmpty) return null;
    return raw;
  } catch (_) {
    return null;
  }
}

/// Persists `token` in browser `localStorage` (or clears it when blank).
void saveStoredWebToken(String token) {
  final trimmed = token.trim();
  if (trimmed.isEmpty) {
    clearStoredWebToken();
    return;
  }
  try {
    final storage = _getLocalStorage();
    storage?.callMethod<JSAny?>(
      'setItem'.toJS,
      _kPaiosWebTokenKey.toJS,
      trimmed.toJS,
    );
  } catch (_) {}
}

/// Removes the persisted PAIOS web session token from browser `localStorage`.
void clearStoredWebToken() {
  try {
    final storage = _getLocalStorage();
    storage?.callMethod<JSAny?>(
      'removeItem'.toJS,
      _kPaiosWebTokenKey.toJS,
    );
  } catch (_) {}
}
