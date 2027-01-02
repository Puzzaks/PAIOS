import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

// ── Win32 Kernel32 / ComDlg32 Helpers (Zero-Dependency Allocator & Host Info) ──

const int _heapZeroMemory = 0x00000008;
const int _ofnPathMustExist = 0x00000800;
const int _ofnFileMustExist = 0x00001000;
const int _ofnNoChangeDir = 0x00000008;
const int _cfDib = 8;
const int _cfHDrop = 15;
const int _biBitfields = 3;
const int _biAlphaBitfields = 6;
const int _maxSessionStateFiles = 3;

final class _MemoryStatusEx extends Struct {
  @Uint32()
  external int dwLength;

  @Uint32()
  external int dwMemoryLoad;

  @Uint64()
  external int ullTotalPhys;

  @Uint64()
  external int ullAvailPhys;

  @Uint64()
  external int ullTotalPageFile;

  @Uint64()
  external int ullAvailPageFile;

  @Uint64()
  external int ullTotalVirtual;

  @Uint64()
  external int ullAvailVirtual;

  @Uint64()
  external int ullAvailExtendedVirtual;
}

final class _OpenFileNameW extends Struct {
  @Uint32()
  external int lStructSize;

  @IntPtr()
  external int hwndOwner;

  @IntPtr()
  external int hInstance;

  external Pointer<Uint16> lpstrFilter;
  external Pointer<Uint16> lpstrCustomFilter;

  @Uint32()
  external int nMaxCustFilter;

  @Uint32()
  external int nFilterIndex;

  external Pointer<Uint16> lpstrFile;

  @Uint32()
  external int nMaxFile;

  external Pointer<Uint16> lpstrFileTitle;

  @Uint32()
  external int nMaxFileTitle;

  external Pointer<Uint16> lpstrInitialDir;
  external Pointer<Uint16> lpstrTitle;

  @Uint32()
  external int flags;

  @Uint16()
  external int nFileOffset;

  @Uint16()
  external int nFileExtension;

  external Pointer<Uint16> lpstrDefExt;

  @IntPtr()
  external int lCustData;

  @IntPtr()
  external int lpfnHook;

  external Pointer<Uint16> lpTemplateName;

  external Pointer<Void> pvReserved;

  @Uint32()
  external int dwReserved;

  @Uint32()
  external int flagsEx;
}

class _Win32Heap {
  static DynamicLibrary? _kernel32;
  static int Function()? _getProcessHeap;
  static Pointer<Void> Function(int hHeap, int dwFlags, int dwBytes)? _heapAlloc;
  static int Function(int hHeap, int dwFlags, Pointer<Void> lpMem)? _heapFree;
  static int Function(Pointer<_MemoryStatusEx> lpBuffer)? _globalMemoryStatusEx;
  static int Function(
    Pointer<Uint16> lpDirectoryName,
    Pointer<Uint64> lpFreeBytesAvailableToCaller,
    Pointer<Uint64> lpTotalNumberOfBytes,
    Pointer<Uint64> lpTotalNumberOfFreeBytes,
  )? _getDiskFreeSpaceExW;

  static void _ensureLoaded() {
    if (_kernel32 != null) return;
    final lib = DynamicLibrary.open('kernel32.dll');
    _kernel32 = lib;
    _getProcessHeap =
        lib.lookupFunction<IntPtr Function(), int Function()>('GetProcessHeap');
    _heapAlloc = lib.lookupFunction<
        Pointer<Void> Function(IntPtr hHeap, Uint32 dwFlags, IntPtr dwBytes),
        Pointer<Void> Function(int hHeap, int dwFlags, int dwBytes)>('HeapAlloc');
    _heapFree = lib.lookupFunction<
        Int32 Function(IntPtr hHeap, Uint32 dwFlags, Pointer<Void> lpMem),
        int Function(int hHeap, int dwFlags, Pointer<Void> lpMem)>('HeapFree');
    _globalMemoryStatusEx = lib.lookupFunction<
        Int32 Function(Pointer<_MemoryStatusEx> lpBuffer),
        int Function(Pointer<_MemoryStatusEx> lpBuffer)>('GlobalMemoryStatusEx');
    _getDiskFreeSpaceExW = lib.lookupFunction<
        Int32 Function(
          Pointer<Uint16> lpDirectoryName,
          Pointer<Uint64> lpFreeBytesAvailableToCaller,
          Pointer<Uint64> lpTotalNumberOfBytes,
          Pointer<Uint64> lpTotalNumberOfFreeBytes,
        ),
        int Function(
          Pointer<Uint16> lpDirectoryName,
          Pointer<Uint64> lpFreeBytesAvailableToCaller,
          Pointer<Uint64> lpTotalNumberOfBytes,
          Pointer<Uint64> lpTotalNumberOfFreeBytes,
        )>('GetDiskFreeSpaceExW');
  }

  static Pointer<Void> allocZeroed(int byteCount) {
    _ensureLoaded();
    final heap = _getProcessHeap!();
    final size = byteCount <= 0 ? 1 : byteCount;
    final ptr = _heapAlloc!(heap, _heapZeroMemory, size);
    if (ptr.address == 0) {
      throw StateError('HeapAlloc failed for $size bytes');
    }
    return ptr;
  }

  static void free(Pointer<NativeType> ptr) {
    if (ptr.address == 0) return;
    _ensureLoaded();
    final heap = _getProcessHeap!();
    _heapFree!(heap, 0, ptr.cast<Void>());
  }

  static Pointer<Uint8> toNativeUtf8(String value) {
    final encoded = utf8.encode(value);
    final ptr = allocZeroed(encoded.length + 1).cast<Uint8>();
    final view = ptr.asTypedList(encoded.length + 1);
    view.setAll(0, encoded);
    view[encoded.length] = 0;
    return ptr;
  }

  static String fromNativeUtf8(Pointer<Uint8> ptr) {
    if (ptr.address == 0) return '';
    int length = 0;
    while (ptr[length] != 0) {
      length++;
    }
    if (length == 0) return '';
    return utf8.decode(ptr.asTypedList(length), allowMalformed: true);
  }

  static Pointer<Uint16> toNativeUtf16(String value) {
    final units = value.codeUnits;
    final ptr = allocZeroed((units.length + 1) * 2).cast<Uint16>();
    final view = ptr.asTypedList(units.length + 1);
    view.setAll(0, units);
    view[units.length] = 0;
    return ptr;
  }

  static String fromNativeUtf16(Pointer<Uint16> ptr) {
    if (ptr.address == 0) return '';
    int length = 0;
    while (ptr[length] != 0) {
      length++;
    }
    if (length == 0) return '';
    return String.fromCharCodes(ptr.asTypedList(length));
  }

  static ({int totalRamBytes, int availRamBytes, int swapFreeBytes, bool lowMemory})
      queryMemoryStatus() {
    try {
      _ensureLoaded();
      final buf = allocZeroed(sizeOf<_MemoryStatusEx>()).cast<_MemoryStatusEx>();
      try {
        buf.ref.dwLength = sizeOf<_MemoryStatusEx>();
        final ok = _globalMemoryStatusEx!(buf);
        if (ok == 0) {
          return (
            totalRamBytes: 0,
            availRamBytes: 0,
            swapFreeBytes: 0,
            lowMemory: false,
          );
        }
        final total = buf.ref.ullTotalPhys;
        final avail = buf.ref.ullAvailPhys;
        final swapFree = buf.ref.ullAvailPageFile;
        final lowMem = buf.ref.dwMemoryLoad >= 92 ||
            (total > 0 && avail < (total * 0.08).round());
        return (
          totalRamBytes: total,
          availRamBytes: avail,
          swapFreeBytes: swapFree,
          lowMemory: lowMem,
        );
      } finally {
        free(buf);
      }
    } catch (_) {
      return (
        totalRamBytes: 0,
        availRamBytes: 0,
        swapFreeBytes: 0,
        lowMemory: false,
      );
    }
  }

  static ({int freeBytes, int totalBytes}) queryDiskSpace(String directoryPath) {
    try {
      _ensureLoaded();
      final dirPtr = toNativeUtf16(directoryPath);
      final freeAvailPtr = allocZeroed(sizeOf<Uint64>()).cast<Uint64>();
      final totalPtr = allocZeroed(sizeOf<Uint64>()).cast<Uint64>();
      final totalFreePtr = allocZeroed(sizeOf<Uint64>()).cast<Uint64>();
      try {
        final ok = _getDiskFreeSpaceExW!(
          dirPtr,
          freeAvailPtr,
          totalPtr,
          totalFreePtr,
        );
        if (ok == 0) {
          return (freeBytes: 0, totalBytes: 0);
        }
        return (
          freeBytes: freeAvailPtr.value,
          totalBytes: totalPtr.value,
        );
      } finally {
        free(dirPtr);
        free(freeAvailPtr);
        free(totalPtr);
        free(totalFreePtr);
      }
    } catch (_) {
      return (freeBytes: 0, totalBytes: 0);
    }
  }
}

String? _pickGgufFileOnWindowsSync(String initialDir) {
  try {
    final comdlg32 = DynamicLibrary.open('comdlg32.dll');
    final getOpenFileNameW = comdlg32.lookupFunction<
        Int32 Function(Pointer<_OpenFileNameW>),
        int Function(Pointer<_OpenFileNameW>)>('GetOpenFileNameW');

    const int maxFileChars = 4096;
    final ofn = _Win32Heap.allocZeroed(sizeOf<_OpenFileNameW>()).cast<_OpenFileNameW>();
    final fileBuf = _Win32Heap.allocZeroed(maxFileChars * 2).cast<Uint16>();
    final filterPtr = _Win32Heap.toNativeUtf16(
      'GGUF Models (*.gguf)\u0000*.gguf\u0000All Files (*.*)\u0000*.*\u0000\u0000',
    );
    final titlePtr = _Win32Heap.toNativeUtf16('Select GGUF Model');
    final defExtPtr = _Win32Heap.toNativeUtf16('gguf');
    final initialDirPtr = initialDir.isNotEmpty
        ? _Win32Heap.toNativeUtf16(initialDir)
        : Pointer<Uint16>.fromAddress(0);
    try {
      ofn.ref.lStructSize = sizeOf<_OpenFileNameW>();
      ofn.ref.lpstrFilter = filterPtr;
      ofn.ref.nFilterIndex = 1;
      ofn.ref.lpstrFile = fileBuf;
      ofn.ref.nMaxFile = maxFileChars;
      ofn.ref.lpstrInitialDir = initialDirPtr;
      ofn.ref.lpstrTitle = titlePtr;
      ofn.ref.lpstrDefExt = defExtPtr;
      ofn.ref.flags = _ofnPathMustExist | _ofnFileMustExist | _ofnNoChangeDir;

      final ok = getOpenFileNameW(ofn);
      if (ok == 0) return null;
      final selected = _Win32Heap.fromNativeUtf16(fileBuf).trim();
      return selected.isNotEmpty ? selected : null;
    } finally {
      _Win32Heap.free(ofn);
      _Win32Heap.free(fileBuf);
      _Win32Heap.free(filterPtr);
      _Win32Heap.free(titlePtr);
      _Win32Heap.free(defExtPtr);
      if (initialDirPtr.address != 0) {
        _Win32Heap.free(initialDirPtr);
      }
    }
  } catch (_) {
    return null;
  }
}

String? _pickImageFileOnWindowsSync() {
  try {
    final comdlg32 = DynamicLibrary.open('comdlg32.dll');
    final getOpenFileNameW = comdlg32.lookupFunction<
        Int32 Function(Pointer<_OpenFileNameW>),
        int Function(Pointer<_OpenFileNameW>)>('GetOpenFileNameW');

    const int maxFileChars = 4096;
    final ofn =
        _Win32Heap.allocZeroed(sizeOf<_OpenFileNameW>()).cast<_OpenFileNameW>();
    final fileBuf = _Win32Heap.allocZeroed(maxFileChars * 2).cast<Uint16>();
    final filterPtr = _Win32Heap.toNativeUtf16(
      'Images (*.png;*.jpg;*.jpeg;*.webp;*.bmp)\u0000*.png;*.jpg;*.jpeg;*.webp;*.bmp\u0000All Files (*.*)\u0000*.*\u0000\u0000',
    );
    final titlePtr = _Win32Heap.toNativeUtf16('Select Image');
    try {
      ofn.ref.lStructSize = sizeOf<_OpenFileNameW>();
      ofn.ref.lpstrFilter = filterPtr;
      ofn.ref.nFilterIndex = 1;
      ofn.ref.lpstrFile = fileBuf;
      ofn.ref.nMaxFile = maxFileChars;
      ofn.ref.lpstrInitialDir = Pointer<Uint16>.fromAddress(0);
      ofn.ref.lpstrTitle = titlePtr;
      ofn.ref.lpstrDefExt = Pointer<Uint16>.fromAddress(0);
      ofn.ref.flags = _ofnPathMustExist | _ofnFileMustExist | _ofnNoChangeDir;

      final ok = getOpenFileNameW(ofn);
      if (ok == 0) return null;
      final selected = _Win32Heap.fromNativeUtf16(fileBuf).trim();
      return selected.isNotEmpty ? selected : null;
    } finally {
      _Win32Heap.free(ofn);
      _Win32Heap.free(fileBuf);
      _Win32Heap.free(filterPtr);
      _Win32Heap.free(titlePtr);
    }
  } catch (_) {
    return null;
  }
}

const Set<String> _clipboardImageExtensions = <String>{
  '.png',
  '.jpg',
  '.jpeg',
  '.webp',
  '.bmp',
  '.gif',
};

({Uint8List? dibBmpBytes, String? droppedImagePath})
    _readClipboardImageOnWindowsSync() {
  try {
    final user32 = DynamicLibrary.open('user32.dll');
    final isFormatAvailable = user32.lookupFunction<
        Int32 Function(Uint32),
        int Function(int)>('IsClipboardFormatAvailable');

    final bool hasDib = isFormatAvailable(_cfDib) != 0;
    final bool hasHDrop = isFormatAvailable(_cfHDrop) != 0;
    if (!hasDib && !hasHDrop) {
      return (dibBmpBytes: null, droppedImagePath: null);
    }

    final openClipboard = user32.lookupFunction<
        Int32 Function(IntPtr),
        int Function(int)>('OpenClipboard');
    final closeClipboard = user32.lookupFunction<
        Int32 Function(),
        int Function()>('CloseClipboard');
    final getClipboardData = user32.lookupFunction<
        IntPtr Function(Uint32),
        int Function(int)>('GetClipboardData');

    if (openClipboard(0) == 0) {
      return (dibBmpBytes: null, droppedImagePath: null);
    }

    try {
      // Priority 1: CF_DIB (8) -> wrap in 14-byte BITMAPFILEHEADER
      if (hasDib) {
        final hMem = getClipboardData(_cfDib);
        if (hMem != 0) {
          final kernel32 = DynamicLibrary.open('kernel32.dll');
          final globalLock = kernel32.lookupFunction<
              Pointer<Void> Function(IntPtr),
              Pointer<Void> Function(int)>('GlobalLock');
          final globalUnlock = kernel32.lookupFunction<
              Int32 Function(IntPtr),
              int Function(int)>('GlobalUnlock');
          final globalSize = kernel32.lookupFunction<
              IntPtr Function(IntPtr),
              int Function(int)>('GlobalSize');

          final dibSize = globalSize(hMem);
          final ptr = globalLock(hMem);
          if (ptr.address != 0) {
            try {
              if (dibSize >= 40) {
                final dibView = ptr.cast<Uint8>().asTypedList(dibSize);
                final infoData = ByteData.sublistView(dibView, 0, 40);
                final int biSize = infoData.getUint32(0, Endian.little);
                final int biBitCount = infoData.getUint16(14, Endian.little);
                final int biCompression = infoData.getUint32(16, Endian.little);
                final int biClrUsed = infoData.getUint32(32, Endian.little);

                if (biSize >= 40 && biSize <= dibSize) {
                  int colorTableBytes = 0;
                  if (biBitCount <= 8) {
                    final int entries =
                        biClrUsed != 0 ? biClrUsed : (1 << biBitCount);
                    colorTableBytes = entries * 4;
                  } else if (biCompression == _biBitfields && biSize == 40) {
                    colorTableBytes = 12;
                  } else if (biCompression == _biAlphaBitfields &&
                      biSize == 40) {
                    colorTableBytes = 16;
                  } else if (biClrUsed != 0) {
                    colorTableBytes = biClrUsed * 4;
                  }

                  final int fileSize = 14 + dibSize;
                  final int bfOffBits = 14 + biSize + colorTableBytes;
                  final bmpBytes = Uint8List(fileSize);
                  bmpBytes[0] = 0x42; // 'B'
                  bmpBytes[1] = 0x4D; // 'M'
                  final headerData = ByteData.sublistView(bmpBytes, 0, 14);
                  headerData.setUint32(2, fileSize, Endian.little);
                  headerData.setUint16(6, 0, Endian.little);
                  headerData.setUint16(8, 0, Endian.little);
                  headerData.setUint32(10, bfOffBits, Endian.little);
                  bmpBytes.setRange(14, fileSize, dibView);
                  return (dibBmpBytes: bmpBytes, droppedImagePath: null);
                }
              }
            } finally {
              globalUnlock(hMem);
            }
          }
        }
      }

      // Priority 2: CF_HDROP (15) -> copied image file from Explorer
      if (hasHDrop) {
        final hDrop = getClipboardData(_cfHDrop);
        if (hDrop != 0) {
          final shell32 = DynamicLibrary.open('shell32.dll');
          final dragQueryFileW = shell32.lookupFunction<
              Uint32 Function(IntPtr, Uint32, Pointer<Uint16>, Uint32),
              int Function(int, int, Pointer<Uint16>, int)>('DragQueryFileW');
          final int count = dragQueryFileW(
            hDrop,
            0xFFFFFFFF,
            Pointer<Uint16>.fromAddress(0),
            0,
          );
          for (int i = 0; i < count; i++) {
            final int charLen = dragQueryFileW(
              hDrop,
              i,
              Pointer<Uint16>.fromAddress(0),
              0,
            );
            if (charLen <= 0) continue;
            final buf =
                _Win32Heap.allocZeroed((charLen + 1) * 2).cast<Uint16>();
            try {
              final int copied = dragQueryFileW(hDrop, i, buf, charLen + 1);
              if (copied > 0) {
                final candidate = _Win32Heap.fromNativeUtf16(buf).trim();
                final lower = candidate.toLowerCase();
                final int dotIdx = lower.lastIndexOf('.');
                if (dotIdx >= 0 &&
                    _clipboardImageExtensions
                        .contains(lower.substring(dotIdx))) {
                  return (dibBmpBytes: null, droppedImagePath: candidate);
                }
              }
            } finally {
              _Win32Heap.free(buf);
            }
          }
        }
      }
    } finally {
      closeClipboard();
    }
  } catch (_) {}
  return (dibBmpBytes: null, droppedImagePath: null);
}

// ── Shared C API Contract (paios_llama.dll) ────────────────────────────────────

typedef _PaiosOnTokenNative = Void Function(
  Pointer<Uint8> piece,
  Int32 tokenCount,
  Pointer<Void> userData,
);
typedef _PaiosOnPrefillNative = Void Function(
  Int32 done,
  Int32 total,
  Pointer<Void> userData,
);
typedef _PaiosOnDoneNative = Void Function(
  Pointer<Uint8> finishReason,
  Int32 totalTokens,
  Int64 ttftMs,
  Double decodeTps,
  Pointer<Void> userData,
);
typedef _PaiosOnErrorNative = Void Function(
  Pointer<Uint8> message,
  Pointer<Void> userData,
);

typedef _PaiosFreeStringNative = Void Function(Pointer<Uint8> ptr);
typedef _PaiosFreeStringDart = void Function(Pointer<Uint8> ptr);

typedef _PaiosInitBackendNative = Pointer<Uint8> Function(
  Pointer<Uint8> kernelDir,
  Pointer<Uint8> packCacheDir,
  Int32 enableG6Npu,
);
typedef _PaiosInitBackendDart = Pointer<Uint8> Function(
  Pointer<Uint8> kernelDir,
  Pointer<Uint8> packCacheDir,
  int enableG6Npu,
);

typedef _PaiosLoadModelNative = Pointer<Uint8> Function(
  Pointer<Uint8> modelPath,
  Int32 nCtx,
  Int32 nThreads,
  Int32 nThreadsBatch,
  Int32 useNpu,
  Int32 useGpu,
  Int32 kvCacheType,
  Int32 gpuLayerPercent,
  Pointer<Uint8> mmprojPath,
);
typedef _PaiosLoadModelDart = Pointer<Uint8> Function(
  Pointer<Uint8> modelPath,
  int nCtx,
  int nThreads,
  int nThreadsBatch,
  int useNpu,
  int useGpu,
  int kvCacheType,
  int gpuLayerPercent,
  Pointer<Uint8> mmprojPath,
);

typedef _PaiosUnloadModelNative = Void Function();
typedef _PaiosUnloadModelDart = void Function();

typedef _PaiosCancelNative = Void Function();
typedef _PaiosCancelDart = void Function();

typedef _PaiosFormatChatNative = Pointer<Uint8> Function(
  Pointer<Pointer<Uint8>> roles,
  Pointer<Pointer<Uint8>> contents,
  Int32 count,
  Int32 addAssistant,
  Int32 enableThinking,
);
typedef _PaiosFormatChatDart = Pointer<Uint8> Function(
  Pointer<Pointer<Uint8>> roles,
  Pointer<Pointer<Uint8>> contents,
  int count,
  int addAssistant,
  int enableThinking,
);

typedef _PaiosGenerateStreamNative = Void Function(
  Pointer<Uint8> prompt,
  Int32 maxTokens,
  Float temperature,
  Float topP,
  Int32 topK,
  Pointer<Uint8> stopSequencesJoined,
  Int32 nKeep,
  Int32 seqId,
  Pointer<Uint8> grammar,
  Pointer<Uint8> imagePath,
  Pointer<NativeFunction<_PaiosOnTokenNative>> onToken,
  Pointer<NativeFunction<_PaiosOnPrefillNative>> onPrefill,
  Pointer<NativeFunction<_PaiosOnDoneNative>> onDone,
  Pointer<NativeFunction<_PaiosOnErrorNative>> onError,
  Pointer<Void> userData,
);
typedef _PaiosGenerateStreamDart = void Function(
  Pointer<Uint8> prompt,
  int maxTokens,
  double temperature,
  double topP,
  int topK,
  Pointer<Uint8> stopSequencesJoined,
  int nKeep,
  int seqId,
  Pointer<Uint8> grammar,
  Pointer<Uint8> imagePath,
  Pointer<NativeFunction<_PaiosOnTokenNative>> onToken,
  Pointer<NativeFunction<_PaiosOnPrefillNative>> onPrefill,
  Pointer<NativeFunction<_PaiosOnDoneNative>> onDone,
  Pointer<NativeFunction<_PaiosOnErrorNative>> onError,
  Pointer<Void> userData,
);

typedef _PaiosSaveSessionStateNative = Pointer<Uint8> Function(
  Pointer<Uint8> statePath,
  Int32 seqId,
);
typedef _PaiosSaveSessionStateDart = Pointer<Uint8> Function(
  Pointer<Uint8> statePath,
  int seqId,
);

typedef _PaiosLoadSessionStateNative = Pointer<Uint8> Function(
  Pointer<Uint8> statePath,
  Int32 seqId,
);
typedef _PaiosLoadSessionStateDart = Pointer<Uint8> Function(
  Pointer<Uint8> statePath,
  int seqId,
);

class _PaiosLlamaBindings {
  final DynamicLibrary library;
  final _PaiosFreeStringDart freeString;
  final _PaiosInitBackendDart initBackend;
  final _PaiosLoadModelDart loadModel;
  final _PaiosUnloadModelDart unloadModel;
  final _PaiosCancelDart cancel;
  final _PaiosFormatChatDart formatChat;
  final _PaiosGenerateStreamDart generateStream;
  final _PaiosSaveSessionStateDart saveSessionState;
  final _PaiosLoadSessionStateDart loadSessionState;

  _PaiosLlamaBindings._(
    this.library,
    this.freeString,
    this.initBackend,
    this.loadModel,
    this.unloadModel,
    this.cancel,
    this.formatChat,
    this.generateStream,
    this.saveSessionState,
    this.loadSessionState,
  );

  factory _PaiosLlamaBindings.fromLibrary(DynamicLibrary lib) {
    return _PaiosLlamaBindings._(
      lib,
      lib.lookupFunction<_PaiosFreeStringNative, _PaiosFreeStringDart>(
        'paios_free_string',
      ),
      lib.lookupFunction<_PaiosInitBackendNative, _PaiosInitBackendDart>(
        'paios_init_backend',
      ),
      lib.lookupFunction<_PaiosLoadModelNative, _PaiosLoadModelDart>(
        'paios_load_model',
      ),
      lib.lookupFunction<_PaiosUnloadModelNative, _PaiosUnloadModelDart>(
        'paios_unload_model',
      ),
      lib.lookupFunction<_PaiosCancelNative, _PaiosCancelDart>(
        'paios_cancel',
      ),
      lib.lookupFunction<_PaiosFormatChatNative, _PaiosFormatChatDart>(
        'paios_format_chat',
      ),
      lib.lookupFunction<_PaiosGenerateStreamNative, _PaiosGenerateStreamDart>(
        'paios_generate_stream',
      ),
      lib.lookupFunction<_PaiosSaveSessionStateNative,
          _PaiosSaveSessionStateDart>('paios_save_session_state'),
      lib.lookupFunction<_PaiosLoadSessionStateNative,
          _PaiosLoadSessionStateDart>('paios_load_session_state'),
    );
  }

  String consumeString(Pointer<Uint8> ptr) {
    if (ptr.address == 0) return '';
    try {
      return _Win32Heap.fromNativeUtf8(ptr);
    } finally {
      freeString(ptr);
    }
  }
}

({DynamicLibrary? library, String? resolvedPath, String? error})
    _openPaiosLlamaDll() {
  final sep = Platform.pathSeparator;
  final exeDir = File(Platform.resolvedExecutable).parent.path;
  final cwdDir = Directory.current.path;

  final candidates = <String>[
    '$exeDir${sep}paios_llama.dll',
    '$cwdDir${sep}paios_llama.dll',
    'paios_llama.dll',
  ];

  String? existingLoadError;
  for (final candidate in candidates) {
    final isBareName = candidate == 'paios_llama.dll';
    final existsOnDisk = !isBareName && File(candidate).existsSync();
    if (!isBareName && !existsOnDisk) {
      continue;
    }
    try {
      final lib = DynamicLibrary.open(candidate);
      return (library: lib, resolvedPath: candidate, error: null);
    } catch (e) {
      if (existsOnDisk) {
        existingLoadError = 'Failed to load $candidate: $e';
      }
    }
  }

  return (
    library: null,
    resolvedPath: null,
    error: existingLoadError ?? 'paios_llama.dll not found next to executable',
  );
}

Map<String, dynamic> _parseJsonMap(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return <String, dynamic>{};
  try {
    final decoded = jsonDecode(trimmed);
    if (decoded is Map) {
      return Map<String, dynamic>.from(decoded);
    }
  } catch (_) {}
  return <String, dynamic>{};
}

// ── Background Worker Isolate ──────────────────────────────────────────────────

void _llamaWorkerEntry(SendPort mainSendPort) {
  final workerPort = ReceivePort();
  mainSendPort.send(workerPort.sendPort);

  _PaiosLlamaBindings? bindings;
  String? loadError;

  _PaiosLlamaBindings? ensureBindings() {
    if (bindings != null) return bindings;
    final opened = _openPaiosLlamaDll();
    if (opened.library == null) {
      loadError = opened.error ?? 'paios_llama.dll not found next to executable';
      return null;
    }
    try {
      bindings = _PaiosLlamaBindings.fromLibrary(opened.library!);
      loadError = null;
      return bindings;
    } catch (e) {
      loadError = 'Failed to bind paios_llama.dll symbols: $e';
      return null;
    }
  }

  workerPort.listen((dynamic message) {
    if (message is! Map) return;
    final cmd = message['cmd']?.toString() ?? '';
    final replyPort = message['replyPort'] as SendPort?;
    final args = message['args'] is Map
        ? Map<String, dynamic>.from(message['args'] as Map)
        : const <String, dynamic>{};

    if (cmd == 'shutdown') {
      workerPort.close();
      return;
    }

    if (replyPort == null) return;

    final b = ensureBindings();
    if (b == null) {
      final err = loadError ?? 'paios_llama.dll not found next to executable';
      if (cmd == 'generateStream') {
        replyPort.send(<String, dynamic>{'type': 'error', 'message': err});
        replyPort.send(<String, dynamic>{'type': 'end'});
      } else {
        replyPort.send(<String, dynamic>{
          'ok': false,
          'libraryLoaded': false,
          'error': err,
        });
      }
      return;
    }

    try {
      switch (cmd) {
        case 'initBackend':
          final kernelDir = (args['kernelDir'] ?? '').toString();
          final packCacheDir = (args['packCacheDir'] ?? '').toString();
          final enableG6Npu = args['enableG6Npu'] == true ? 1 : 0;
          final kernelPtr = _Win32Heap.toNativeUtf8(kernelDir);
          final packPtr = _Win32Heap.toNativeUtf8(packCacheDir);
          try {
            final raw = b.consumeString(
              b.initBackend(kernelPtr, packPtr, enableG6Npu),
            );
            final parsed = _parseJsonMap(raw);
            parsed['libraryLoaded'] = true;
            parsed.putIfAbsent('ok', () => true);
            replyPort.send(parsed);
          } finally {
            _Win32Heap.free(kernelPtr);
            _Win32Heap.free(packPtr);
          }
          break;

        case 'loadModel':
          final modelPath = (args['modelPath'] ?? '').toString();
          final nCtx = (args['nCtx'] as int?) ?? 4096;
          final nThreads = (args['nThreads'] as int?) ?? 0;
          final nThreadsBatch = (args['nThreadsBatch'] as int?) ?? 0;
          final useNpu = args['useNpu'] == true ? 1 : 0;
          final useGpu = args['useGpu'] == true ? 1 : 0;
          final kvCacheType = (args['kvCacheType'] as int?) ?? 0;
          final gpuLayerPercent = (args['gpuLayerPercent'] as int?) ?? 100;
          final mmprojPath = (args['mmprojPath'] ?? '').toString().trim();
          final pathPtr = _Win32Heap.toNativeUtf8(modelPath);
          final mmprojPtr = mmprojPath.isNotEmpty
              ? _Win32Heap.toNativeUtf8(mmprojPath)
              : Pointer<Uint8>.fromAddress(0);
          try {
            final raw = b.consumeString(
              b.loadModel(
                pathPtr,
                nCtx,
                nThreads,
                nThreadsBatch,
                useNpu,
                useGpu,
                kvCacheType,
                gpuLayerPercent,
                mmprojPtr,
              ),
            );
            final parsed = _parseJsonMap(raw);
            parsed['libraryLoaded'] = true;
            replyPort.send(parsed);
          } finally {
            _Win32Heap.free(pathPtr);
            _Win32Heap.free(mmprojPtr);
          }
          break;

        case 'unloadModel':
          b.unloadModel();
          replyPort.send(<String, dynamic>{'ok': true, 'libraryLoaded': true});
          break;

        case 'formatChat':
          final roles = (args['roles'] as List?)
                  ?.map((e) => e.toString())
                  .toList(growable: false) ??
              const <String>[];
          final contents = (args['contents'] as List?)
                  ?.map((e) => e.toString())
                  .toList(growable: false) ??
              const <String>[];
          final addAssistant = args['addAssistant'] == false ? 0 : 1;
          final enableThinking = args['enableThinking'] == true ? 1 : 0;
          final count =
              roles.length < contents.length ? roles.length : contents.length;
          if (count <= 0) {
            replyPort.send(<String, dynamic>{'ok': true, 'formatted': ''});
            break;
          }
          final rolePtrs = <Pointer<Uint8>>[];
          final contentPtrs = <Pointer<Uint8>>[];
          final rolesArr = _Win32Heap.allocZeroed(count * sizeOf<Pointer<Uint8>>())
              .cast<Pointer<Uint8>>();
          final contentsArr =
              _Win32Heap.allocZeroed(count * sizeOf<Pointer<Uint8>>())
                  .cast<Pointer<Uint8>>();
          try {
            for (int i = 0; i < count; i++) {
              final rPtr = _Win32Heap.toNativeUtf8(roles[i]);
              final cPtr = _Win32Heap.toNativeUtf8(contents[i]);
              rolePtrs.add(rPtr);
              contentPtrs.add(cPtr);
              rolesArr[i] = rPtr;
              contentsArr[i] = cPtr;
            }
            final raw = b.consumeString(
              b.formatChat(
                rolesArr,
                contentsArr,
                count,
                addAssistant,
                enableThinking,
              ),
            );
            replyPort.send(<String, dynamic>{
              'ok': true,
              'formatted': raw,
              'libraryLoaded': true,
            });
          } finally {
            for (final p in rolePtrs) {
              _Win32Heap.free(p);
            }
            for (final p in contentPtrs) {
              _Win32Heap.free(p);
            }
            _Win32Heap.free(rolesArr);
            _Win32Heap.free(contentsArr);
          }
          break;

        case 'saveSessionState':
          final statePath = (args['statePath'] ?? '').toString();
          final seqId = (args['seqId'] as int?) ?? 0;
          final pathPtr = _Win32Heap.toNativeUtf8(statePath);
          try {
            final raw = b.consumeString(b.saveSessionState(pathPtr, seqId));
            final parsed = _parseJsonMap(raw);
            parsed['libraryLoaded'] = true;
            replyPort.send(parsed);
          } finally {
            _Win32Heap.free(pathPtr);
          }
          break;

        case 'loadSessionState':
          final statePath = (args['statePath'] ?? '').toString();
          final seqId = (args['seqId'] as int?) ?? 0;
          final pathPtr = _Win32Heap.toNativeUtf8(statePath);
          try {
            final raw = b.consumeString(b.loadSessionState(pathPtr, seqId));
            final parsed = _parseJsonMap(raw);
            parsed['libraryLoaded'] = true;
            replyPort.send(parsed);
          } finally {
            _Win32Heap.free(pathPtr);
          }
          break;

        case 'generateStream':
          final prompt = (args['prompt'] ?? '').toString();
          final maxTokens = (args['maxTokens'] as int?) ?? 1024;
          final temperature = (args['temperature'] as num?)?.toDouble() ?? 0.7;
          final topP = (args['topP'] as num?)?.toDouble() ?? 0.90;
          final topK = (args['topK'] as int?) ?? 40;
          final stopJoined = (args['stopSequencesJoined'] ?? '').toString();
          final nKeep = (args['nKeep'] as int?) ?? 0;
          final seqId = (args['seqId'] as int?) ?? 0;
          final grammar = (args['grammar'] ?? '').toString();
          final imagePath = (args['imagePath'] ?? '').toString().trim();

          final promptPtr = _Win32Heap.toNativeUtf8(prompt);
          final stopPtr = _Win32Heap.toNativeUtf8(stopJoined);
          final grammarPtr = _Win32Heap.toNativeUtf8(grammar);
          final imagePathPtr = imagePath.isNotEmpty
              ? _Win32Heap.toNativeUtf8(imagePath)
              : Pointer<Uint8>.fromAddress(0);

          final onTokenCb = NativeCallable<_PaiosOnTokenNative>.isolateLocal(
            (Pointer<Uint8> piece, int tokenCount, Pointer<Void> _) {
              replyPort.send(<String, dynamic>{
                'type': 'token',
                'piece': _Win32Heap.fromNativeUtf8(piece),
                'tokenCount': tokenCount,
              });
            },
          );
          final onPrefillCb = NativeCallable<_PaiosOnPrefillNative>.isolateLocal(
            (int done, int total, Pointer<Void> _) {
              replyPort.send(<String, dynamic>{
                'type': 'prefill',
                'done': done,
                'total': total,
              });
            },
          );
          final onDoneCb = NativeCallable<_PaiosOnDoneNative>.isolateLocal(
            (
              Pointer<Uint8> finishReason,
              int totalTokens,
              int ttftMs,
              double decodeTps,
              Pointer<Void> _,
            ) {
              replyPort.send(<String, dynamic>{
                'type': 'done',
                'finishReason': _Win32Heap.fromNativeUtf8(finishReason),
                'totalTokens': totalTokens,
                'ttftMs': ttftMs,
                'decodeTps': decodeTps,
              });
            },
          );
          final onErrorCb = NativeCallable<_PaiosOnErrorNative>.isolateLocal(
            (Pointer<Uint8> errMsg, Pointer<Void> _) {
              replyPort.send(<String, dynamic>{
                'type': 'error',
                'message': _Win32Heap.fromNativeUtf8(errMsg),
              });
            },
          );

          try {
            b.generateStream(
              promptPtr,
              maxTokens,
              temperature,
              topP,
              topK,
              stopPtr,
              nKeep,
              seqId,
              grammarPtr,
              imagePathPtr,
              onTokenCb.nativeFunction,
              onPrefillCb.nativeFunction,
              onDoneCb.nativeFunction,
              onErrorCb.nativeFunction,
              Pointer<Void>.fromAddress(0),
            );
          } finally {
            onTokenCb.close();
            onPrefillCb.close();
            onDoneCb.close();
            onErrorCb.close();
            _Win32Heap.free(promptPtr);
            _Win32Heap.free(stopPtr);
            _Win32Heap.free(grammarPtr);
            _Win32Heap.free(imagePathPtr);
            replyPort.send(<String, dynamic>{'type': 'end'});
          }
          break;

        default:
          replyPort.send(<String, dynamic>{
            'ok': false,
            'error': 'Unknown worker command: $cmd',
          });
      }
    } catch (e) {
      if (cmd == 'generateStream') {
        replyPort.send(<String, dynamic>{
          'type': 'error',
          'message': e.toString(),
        });
        replyPort.send(<String, dynamic>{'type': 'end'});
      } else {
        replyPort.send(<String, dynamic>{
          'ok': false,
          'error': e.toString(),
        });
      }
    }
  });
}

// ── Public Windows FFI Bridge Singleton ────────────────────────────────────────

class LlamaFfiBridge {
  LlamaFfiBridge._();

  static final LlamaFfiBridge instance = LlamaFfiBridge._();

  static final RegExp _thinkingModelRegex = RegExp(
    r'(rwkv7-g1|qwen3|qwq|deepseek-r1|\br1\b|thinking|reasoning|openthinker|smollm3|phi-4-reasoning|exaone-deep|magistral|cogito|sky-t1|gemma-4|gemma4)',
    caseSensitive: false,
  );

  static final RegExp _nonThinkingModelRegex = RegExp(
    r'qwen3.*instruct[-_ ]?25',
    caseSensitive: false,
  );

  static final RegExp _explicitThinkingRegex = RegExp(
    r'(thinking|reasoning)',
    caseSensitive: false,
  );

  SendPort? _workerSendPort;
  Future<SendPort>? _workerStarting;

  _PaiosCancelDart? _mainCancelFn;
  bool _cancelLookupAttempted = false;

  bool _libraryLoaded = false;
  String? _loadError;
  bool _backendInitialized = false;
  String _backends = '';
  bool _vulkanAvailable = false;
  bool _gpuActive = false;
  int _vramFreeBytes = 0;
  int _vramTotalBytes = 0;
  String? _loadedModelPath;
  String? _loadedModelDesc;
  int _loadedNCtxTrain = 0;
  bool _loadedSupportsThinking = false;
  bool _loadedSupportsVision = false;
  String? _loadedMmprojPath;
  String? _cachedModelsDir;
  String? _cachedStateDir;

  bool get isSupportedPlatform => !kIsWeb && Platform.isWindows;

  static bool _isNonThinkingVariant(String text) {
    return _nonThinkingModelRegex.hasMatch(text) &&
        !_explicitThinkingRegex.hasMatch(text);
  }

  static bool _detectSupportsThinking(String modelPath, String? modelDesc) {
    if (_isNonThinkingVariant(modelPath) ||
        (modelDesc != null && _isNonThinkingVariant(modelDesc))) {
      return false;
    }
    return _thinkingModelRegex.hasMatch(modelPath) ||
        (modelDesc != null && _thinkingModelRegex.hasMatch(modelDesc));
  }

  void _probeDllPresenceIfNeeded() {
    if (_libraryLoaded || _loadError != null) return;
    final opened = _openPaiosLlamaDll();
    if (opened.library != null) {
      _libraryLoaded = true;
      _loadError = null;
      try {
        _mainCancelFn = opened.library!
            .lookupFunction<_PaiosCancelNative, _PaiosCancelDart>('paios_cancel');
        _cancelLookupAttempted = true;
      } catch (_) {}
    } else {
      _libraryLoaded = false;
      _loadError = opened.error ?? 'paios_llama.dll not found next to executable';
    }
  }

  Future<SendPort> _ensureWorker() async {
    if (_workerSendPort != null) return _workerSendPort!;
    if (_workerStarting != null) return _workerStarting!;
    final completer = Completer<SendPort>();
    _workerStarting = completer.future;
    final handshakePort = ReceivePort();
    try {
      await Isolate.spawn(
        _llamaWorkerEntry,
        handshakePort.sendPort,
        debugName: 'paios-llama-ffi-worker',
      );
      final sendPort = await handshakePort.first as SendPort;
      _workerSendPort = sendPort;
      completer.complete(sendPort);
      return sendPort;
    } catch (e, st) {
      completer.completeError(e, st);
      rethrow;
    } finally {
      handshakePort.close();
      _workerStarting = null;
    }
  }

  Future<Map<String, dynamic>> _callWorker(
    String cmd, [
    Map<String, dynamic> args = const <String, dynamic>{},
  ]) async {
    final workerPort = await _ensureWorker();
    final replyPort = ReceivePort();
    try {
      workerPort.send(<String, dynamic>{
        'cmd': cmd,
        'args': args,
        'replyPort': replyPort.sendPort,
      });
      final raw = await replyPort.first;
      if (raw is Map) {
        final map = Map<String, dynamic>.from(raw);
        if (map['libraryLoaded'] == true) {
          _libraryLoaded = true;
          _loadError = null;
        } else if (map['libraryLoaded'] == false) {
          _libraryLoaded = false;
          final err = map['error']?.toString();
          if (err != null && err.isNotEmpty) {
            _loadError = err;
          }
        }
        return map;
      }
      return <String, dynamic>{'ok': false, 'error': 'Invalid worker response'};
    } finally {
      replyPort.close();
    }
  }

  /// Cancels an active generation immediately on the main isolate.
  /// `paios_cancel()` only sets an atomic flag in C++ so it interrupts the
  /// worker isolate without waiting for the worker queue.
  void cancelGeneration() {
    if (!isSupportedPlatform) return;
    if (!_cancelLookupAttempted) {
      _cancelLookupAttempted = true;
      final opened = _openPaiosLlamaDll();
      if (opened.library != null) {
        try {
          _mainCancelFn = opened.library!
              .lookupFunction<_PaiosCancelNative, _PaiosCancelDart>(
            'paios_cancel',
          );
          _libraryLoaded = true;
          _loadError = null;
        } catch (_) {}
      }
    }
    try {
      _mainCancelFn?.call();
    } catch (e) {
      debugPrint('[LlamaFfiBridge] paios_cancel failed: $e');
    }
  }

  Future<String> getModelsDirectory() async {
    if (_cachedModelsDir != null && _cachedModelsDir!.isNotEmpty) {
      final dir = Directory(_cachedModelsDir!);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      return _cachedModelsDir!;
    }
    final supportDir = await getApplicationSupportDirectory();
    final sep = Platform.pathSeparator;
    final dir = Directory('${supportDir.path}${sep}models${sep}gguf');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    _cachedModelsDir = dir.path;
    return dir.path;
  }

  Future<String> _getStateCacheDirectory() async {
    if (_cachedStateDir != null && _cachedStateDir!.isNotEmpty) {
      final dir = Directory(_cachedStateDir!);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      return _cachedStateDir!;
    }
    final supportDir = await getApplicationSupportDirectory();
    final sep = Platform.pathSeparator;
    final dir = Directory('${supportDir.path}${sep}cache${sep}llama_state');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    _cachedStateDir = dir.path;
    return dir.path;
  }

  Future<Map<String, dynamic>> getDeviceInfo() async {
    _probeDllPresenceIfNeeded();
    final modelsDir = await getModelsDirectory();
    final mem = _Win32Heap.queryMemoryStatus();
    final disk = _Win32Heap.queryDiskSpace(modelsDir);

    int rssBytes = 0;
    try {
      rssBytes = ProcessInfo.currentRss;
    } catch (_) {}

    String hostname = 'Windows PC';
    try {
      final h = Platform.localHostname.trim();
      if (h.isNotEmpty) hostname = h;
    } catch (_) {}

    final isArm64 = Platform.version.toLowerCase().contains('arm64');
    return <String, dynamic>{
      'abi': isArm64 ? 'arm64' : 'x86_64',
      'socModel': isArm64 ? 'Windows ARM64' : 'Windows x64',
      'deviceModel': hostname,
      'board': 'Desktop',
      'kernelsDir': '',
      'modelsDir': modelsDir,
      'backends': _backends,
      'isTensorG6': false,
      'isTensorG4': false,
      'hasEdgeTpuLib': false,
      'kernelsInstalled': false,
      'g4KernelsInstalled': false,
      'g4KernelsDir': '',
      'libraryLoaded': _libraryLoaded,
      'npuActive': false,
      'loadedModelPath': _loadedModelPath,
      'loadedModelDesc': _loadedModelDesc,
      'loadError': _loadError,
      'totalRamBytes': mem.totalRamBytes,
      'availRamBytes': mem.availRamBytes,
      'lowMemory': mem.lowMemory,
      'freeStorageBytes': disk.freeBytes,
      'totalStorageBytes': disk.totalBytes,
      'thermalStatus': 0,
      'gpuActive': _gpuActive,
      'vulkanAvailable': _vulkanAvailable,
      'cpuCores': Platform.numberOfProcessors,
      'nCtxTrain': _loadedNCtxTrain,
      'supportsThinking': _loadedSupportsThinking,
      'supportsVision': _loadedSupportsVision,
      'loadedMmprojPath': _loadedMmprojPath,
      'appPssBytes': rssBytes,
      'appNativePssBytes': 0,
      'ramThresholdBytes': 0,
      'swapFreeBytes': mem.swapFreeBytes,
      'vramFreeBytes': _vramFreeBytes,
      'vramTotalBytes': _vramTotalBytes,
    };
  }

  void _updateVramFromResponse(Map<String, dynamic> res) {
    final vramTotal = (res['vramTotalBytes'] as num?)?.toInt() ?? 0;
    final vramFree = (res['vramFreeBytes'] as num?)?.toInt() ?? 0;
    if (vramTotal > 0) {
      _vramTotalBytes = vramTotal;
      _vramFreeBytes = vramFree >= 0 ? vramFree : 0;
    }
  }

  Future<Map<String, dynamic>> initBackend({bool enableG6Npu = false}) async {
    if (!isSupportedPlatform) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Windows FFI bridge is only available on Windows.',
      };
    }
    final res = await _callWorker('initBackend', <String, dynamic>{
      'kernelDir': '',
      'packCacheDir': '',
      'enableG6Npu': false,
    });
    if (res['ok'] == true) {
      _backendInitialized = true;
      _vulkanAvailable = res['vulkan_available'] == true;
      _gpuActive = res['gpu_active'] == true;
      final bStr = res['backends']?.toString();
      if (bStr != null) {
        _backends = bStr;
      }
      _updateVramFromResponse(res);
    }
    return res;
  }

  Future<Map<String, dynamic>> loadModel({
    required String modelPath,
    int nCtx = 4096,
    int nThreads = 0,
    int nThreadsBatch = 0,
    bool useNpu = false,
    bool useGpu = false,
    int kvCacheType = 0,
    int gpuLayerPercent = 100,
    String mmprojPath = '',
  }) async {
    if (!isSupportedPlatform) {
      return <String, dynamic>{
        'ok': false,
        'error': 'Windows FFI bridge is only available on Windows.',
      };
    }
    if (!_backendInitialized) {
      await initBackend(enableG6Npu: false);
    }

    _clearLoadedState();

    final res = await _callWorker('loadModel', <String, dynamic>{
      'modelPath': modelPath,
      'nCtx': nCtx,
      'nThreads': nThreads,
      'nThreadsBatch': nThreadsBatch,
      'useNpu': false,
      'useGpu': useGpu,
      'kvCacheType': kvCacheType,
      'gpuLayerPercent': gpuLayerPercent,
      'mmprojPath': mmprojPath,
    });

    if (res['ok'] == true) {
      _loadedModelPath = modelPath;
      _loadedModelDesc = res['model_desc']?.toString();
      _loadedNCtxTrain = (res['n_ctx_train'] as num?)?.toInt() ?? 0;
      _loadedSupportsThinking =
          _detectSupportsThinking(modelPath, _loadedModelDesc);
      _loadedSupportsVision = res['supports_vision'] == true;
      final rawMmproj = res['mmproj_path']?.toString().trim();
      _loadedMmprojPath =
          (rawMmproj != null && rawMmproj.isNotEmpty && rawMmproj != 'null')
              ? rawMmproj
              : (_loadedSupportsVision && mmprojPath.trim().isNotEmpty
                  ? mmprojPath.trim()
                  : null);
      _gpuActive = res['gpu_active'] == true;
      if (res.containsKey('vulkan_available')) {
        _vulkanAvailable = res['vulkan_available'] == true;
      }
      final bStr = res['backends']?.toString();
      if (bStr != null && bStr.isNotEmpty) {
        _backends = bStr;
      }
      _updateVramFromResponse(res);
      _loadError = null;
    } else {
      _clearLoadedState();
      final err = res['error']?.toString();
      if (err != null && err.isNotEmpty) {
        _loadError = err;
      }
    }
    return res;
  }

  Future<void> unloadModel() async {
    if (!isSupportedPlatform) return;
    cancelGeneration();
    await _callWorker('unloadModel');
    _clearLoadedState();
    try {
      final res = await _callWorker('initBackend', <String, dynamic>{
        'kernelDir': '',
        'packCacheDir': '',
        'enableG6Npu': false,
      });
      if (res['ok'] == true) {
        _updateVramFromResponse(res);
      }
    } catch (_) {}
  }

  void _clearLoadedState() {
    _loadedModelPath = null;
    _loadedModelDesc = null;
    _loadedNCtxTrain = 0;
    _loadedSupportsThinking = false;
    _loadedSupportsVision = false;
    _loadedMmprojPath = null;
    _gpuActive = false;
  }

  Future<String> formatChat({
    required List<String> roles,
    required List<String> contents,
    bool addAssistant = true,
    bool enableThinking = false,
  }) async {
    if (!isSupportedPlatform) return '';
    final res = await _callWorker('formatChat', <String, dynamic>{
      'roles': roles,
      'contents': contents,
      'addAssistant': addAssistant,
      'enableThinking': enableThinking,
    });
    if (res['ok'] == true) {
      return res['formatted']?.toString() ?? '';
    }
    return '';
  }

  Stream<Map<String, dynamic>> generateStream({
    required String prompt,
    int maxTokens = 1024,
    double temperature = 0.7,
    double topP = 0.90,
    int topK = 40,
    String stopSequencesJoined = '',
    int nKeep = 0,
    int seqId = 0,
    String grammar = '',
    String imagePath = '',
  }) {
    late final StreamController<Map<String, dynamic>> controller;
    ReceivePort? streamPort;
    bool closed = false;

    void finish() {
      if (closed) return;
      closed = true;
      streamPort?.close();
      streamPort = null;
      if (!controller.isClosed) {
        controller.close();
      }
    }

    controller = StreamController<Map<String, dynamic>>(
      onListen: () async {
        if (!isSupportedPlatform) {
          controller.add(<String, dynamic>{
            'type': 'error',
            'message': 'Windows FFI bridge is only available on Windows.',
          });
          finish();
          return;
        }
        try {
          final workerPort = await _ensureWorker();
          if (closed) return;
          final port = ReceivePort();
          streamPort = port;
          port.listen((dynamic raw) {
            if (closed) return;
            if (raw is Map) {
              final event = Map<String, dynamic>.from(raw);
              if (event['type'] == 'end') {
                finish();
                return;
              }
              if (!controller.isClosed) {
                controller.add(event);
              }
            }
          });
          workerPort.send(<String, dynamic>{
            'cmd': 'generateStream',
            'args': <String, dynamic>{
              'prompt': prompt,
              'maxTokens': maxTokens,
              'temperature': temperature,
              'topP': topP,
              'topK': topK,
              'stopSequencesJoined': stopSequencesJoined,
              'nKeep': nKeep,
              'seqId': seqId,
              'grammar': grammar,
              'imagePath': imagePath,
            },
            'replyPort': port.sendPort,
          });
        } catch (e) {
          if (!closed && !controller.isClosed) {
            controller.add(<String, dynamic>{
              'type': 'error',
              'message': e.toString(),
            });
          }
          finish();
        }
      },
      onCancel: () {
        cancelGeneration();
        finish();
      },
    );

    return controller.stream;
  }

  String _sanitizeSessionId(String chatId) {
    final cleaned = chatId.trim().replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    return cleaned.isEmpty ? 'default' : cleaned;
  }

  Future<void> _pruneSessionStateCache(Directory dir) async {
    try {
      final files = <File>[];
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is File && entity.path.toLowerCase().endsWith('.bin')) {
          files.add(entity);
        }
      }
      if (files.length <= _maxSessionStateFiles) return;
      final entries = <({File file, DateTime modified})>[];
      for (final f in files) {
        try {
          final stat = await f.stat();
          entries.add((file: f, modified: stat.modified));
        } catch (_) {}
      }
      entries.sort((a, b) => b.modified.compareTo(a.modified));
      for (final extra in entries.skip(_maxSessionStateFiles)) {
        try {
          await extra.file.delete();
        } catch (_) {}
      }
    } catch (_) {}
  }

  Future<bool> saveSessionState(String chatId, {int seqId = 0}) async {
    if (!isSupportedPlatform || chatId.trim().isEmpty) return false;
    final dirPath = await _getStateCacheDirectory();
    final safeId = _sanitizeSessionId(chatId);
    final statePath = '$dirPath${Platform.pathSeparator}$safeId.bin';
    final res = await _callWorker('saveSessionState', <String, dynamic>{
      'statePath': statePath,
      'seqId': seqId,
    });
    final ok = res['ok'] == true;
    if (ok) {
      unawaited(_pruneSessionStateCache(Directory(dirPath)));
    }
    return ok;
  }

  Future<bool> loadSessionState(String chatId, {int seqId = 0}) async {
    if (!isSupportedPlatform || chatId.trim().isEmpty) return false;
    final dirPath = await _getStateCacheDirectory();
    final safeId = _sanitizeSessionId(chatId);
    final statePath = '$dirPath${Platform.pathSeparator}$safeId.bin';
    final file = File(statePath);
    if (!await file.exists()) return false;
    final res = await _callWorker('loadSessionState', <String, dynamic>{
      'statePath': statePath,
      'seqId': seqId,
    });
    return res['ok'] == true;
  }

  Future<List<Map<String, dynamic>>> listLocalModels() async {
    final modelsDirPath = await getModelsDirectory();
    final dir = Directory(modelsDirPath);
    if (!await dir.exists()) return const <Map<String, dynamic>>[];
    final results = <Map<String, dynamic>>[];
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File) continue;
      final lowerPath = entity.path.toLowerCase();
      if (!lowerPath.endsWith('.gguf')) continue;
      try {
        final stat = await entity.stat();
        final name = entity.path.replaceAll('\\', '/').split('/').last;
        results.add(<String, dynamic>{
          'name': name,
          'path': entity.path,
          'sizeBytes': stat.size,
        });
      } catch (_) {}
    }
    results.sort(
      (a, b) => (a['name'] as String)
          .toLowerCase()
          .compareTo((b['name'] as String).toLowerCase()),
    );
    return results;
  }

  Future<bool> deleteLocalModel(String path) async {
    if (path.trim().isEmpty) return false;
    try {
      if (_loadedModelPath != null &&
          _loadedModelPath!.toLowerCase() == path.toLowerCase()) {
        await unloadModel();
      }
      final file = File(path);
      if (await file.exists()) {
        await file.delete();
        return true;
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  Future<Map<String, dynamic>> getStorageBreakdown() async {
    final modelsDirPath = await getModelsDirectory();
    int ggufBytes = 0;
    int ggufCount = 0;
    try {
      final dir = Directory(modelsDirPath);
      if (await dir.exists()) {
        await for (final entity in dir.list(followLinks: false)) {
          if (entity is File && entity.path.toLowerCase().endsWith('.gguf')) {
            try {
              ggufBytes += await entity.length();
              ggufCount++;
            } catch (_) {}
          }
        }
      }
    } catch (_) {}

    final mem = _Win32Heap.queryMemoryStatus();
    final disk = _Win32Heap.queryDiskSpace(modelsDirPath);

    return <String, dynamic>{
      'ggufModelsBytes': ggufBytes,
      'ggufModelsCount': ggufCount,
      'npuKernelsBytes': 0,
      'npuPackCacheBytes': 0,
      'chatImagesBytes': 0,
      'chatImagesCount': 0,
      'hiveDbBytes': 0,
      'freeStorageBytes': disk.freeBytes,
      'totalStorageBytes': disk.totalBytes,
      'totalRamBytes': mem.totalRamBytes,
      'availRamBytes': mem.availRamBytes,
    };
  }

  Future<bool> _hasValidGgufMagic(File file) async {
    RandomAccessFile? raf;
    try {
      raf = await file.open();
      final header = await raf.read(4);
      return header.length == 4 &&
          header[0] == 0x47 &&
          header[1] == 0x47 &&
          header[2] == 0x55 &&
          header[3] == 0x46;
    } catch (_) {
      return false;
    } finally {
      await raf?.close();
    }
  }

  /// Opens a native Win32 file picker for `.gguf` models and imports the
  /// selected file into the app's models directory (or returns its path
  /// directly if it already resides inside the models directory).
  Future<String?> pickGgufFile() async {
    if (!isSupportedPlatform) return null;
    final modelsDirPath = await getModelsDirectory();
    final selectedPath = await Isolate.run<String?>(
      () => _pickGgufFileOnWindowsSync(modelsDirPath),
    );
    if (selectedPath == null || selectedPath.isEmpty) return null;

    final sourceFile = File(selectedPath);
    if (!await sourceFile.exists()) return null;

    final validMagic = await _hasValidGgufMagic(sourceFile);
    if (!validMagic) {
      throw const FormatException('Selected file is not a valid GGUF model.');
    }

    final normalizedModelsDir =
        modelsDirPath.replaceAll('\\', '/').toLowerCase();
    final normalizedSourceParent =
        sourceFile.parent.path.replaceAll('\\', '/').toLowerCase();
    if (normalizedSourceParent == normalizedModelsDir) {
      return sourceFile.path;
    }

    final baseName = sourceFile.path.replaceAll('\\', '/').split('/').last;
    final targetPath = '$modelsDirPath${Platform.pathSeparator}$baseName';
    final targetFile = File(targetPath);
    if (await targetFile.exists()) {
      await targetFile.delete();
    }
    await sourceFile.copy(targetPath);
    return targetPath;
  }

  /// Opens a native Win32 file picker for image attachments and returns
  /// `{'bytes': Uint8List, 'name': String}` (or `null` if cancelled/unreadable).
  Future<Map<String, dynamic>?> pickImageFile() async {
    if (!isSupportedPlatform) return null;
    final selectedPath = await Isolate.run<String?>(
      _pickImageFileOnWindowsSync,
    );
    if (selectedPath == null || selectedPath.isEmpty) return null;
    try {
      final file = File(selectedPath);
      if (!await file.exists()) return null;
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) return null;
      final baseName = selectedPath.replaceAll('\\', '/').split('/').last;
      return <String, dynamic>{
        'bytes': bytes,
        'name': baseName.isNotEmpty ? baseName : 'image.png',
      };
    } catch (_) {
      return null;
    }
  }

  /// Reads an image from the Windows clipboard (`CF_DIB` wrapped as BMP, or
  /// `CF_HDROP` copied image file) and returns `{'bytes': Uint8List, 'name': String}`,
  /// or `null` when the clipboard does not contain an image.
  Future<Map<String, dynamic>?> readClipboardImage() async {
    if (!isSupportedPlatform) return null;
    final result = _readClipboardImageOnWindowsSync();
    if (result.dibBmpBytes != null && result.dibBmpBytes!.isNotEmpty) {
      return <String, dynamic>{
        'bytes': result.dibBmpBytes!,
        'name': 'clipboard_${DateTime.now().millisecondsSinceEpoch}.bmp',
      };
    }
    final droppedPath = result.droppedImagePath;
    if (droppedPath != null && droppedPath.isNotEmpty) {
      try {
        final file = File(droppedPath);
        if (!await file.exists()) return null;
        final bytes = await file.readAsBytes();
        if (bytes.isEmpty) return null;
        final baseName = droppedPath.replaceAll('\\', '/').split('/').last;
        return <String, dynamic>{
          'bytes': bytes,
          'name': baseName.isNotEmpty ? baseName : 'clipboard_image.png',
        };
      } catch (_) {
        return null;
      }
    }
    return null;
  }
}
