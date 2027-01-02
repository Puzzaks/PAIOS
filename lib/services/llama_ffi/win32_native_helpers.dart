import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

// ── Win32 Kernel32 / ComDlg32 / User32 / Shell32 Helpers ───────────────────────

const int _heapZeroMemory = 0x00000008;
const int _ofnPathMustExist = 0x00000800;
const int _ofnFileMustExist = 0x00001000;
const int _ofnNoChangeDir = 0x00000008;
const int _cfDib = 8;
const int _cfHDrop = 15;
const int _biBitfields = 3;
const int _biAlphaBitfields = 6;

const Set<String> _clipboardImageExtensions = <String>{
  '.png',
  '.jpg',
  '.jpeg',
  '.webp',
  '.bmp',
  '.gif',
};

/// Win32 `MEMORYSTATUSEX` struct layout for `GlobalMemoryStatusEx`.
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

/// Win32 `OPENFILENAMEW` struct layout for `comdlg32.dll` `GetOpenFileNameW`.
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

/// Zero-dependency Win32 heap allocator, UTF-8/UTF-16 string marshaller, and
/// host memory/disk query helper backed by `kernel32.dll`.
class Win32Heap {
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

  /// Allocates zero-initialized memory on the Windows process heap; caller must call `free`.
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

  /// Releases a pointer allocated by `allocZeroed`, `toNativeUtf8`, or `toNativeUtf16`.
  static void free(Pointer<NativeType> ptr) {
    if (ptr.address == 0) return;
    _ensureLoaded();
    final heap = _getProcessHeap!();
    _heapFree!(heap, 0, ptr.cast<Void>());
  }

  /// Marshals a Dart string to a null-terminated UTF-8 buffer on the process heap.
  static Pointer<Uint8> toNativeUtf8(String value) {
    final encoded = utf8.encode(value);
    final ptr = allocZeroed(encoded.length + 1).cast<Uint8>();
    final view = ptr.asTypedList(encoded.length + 1);
    view.setAll(0, encoded);
    view[encoded.length] = 0;
    return ptr;
  }

  /// Decodes a null-terminated native UTF-8 pointer without freeing it.
  static String fromNativeUtf8(Pointer<Uint8> ptr) {
    if (ptr.address == 0) return '';
    int length = 0;
    while (ptr[length] != 0) {
      length++;
    }
    if (length == 0) return '';
    return utf8.decode(ptr.asTypedList(length), allowMalformed: true);
  }

  /// Marshals a Dart string to a null-terminated UTF-16LE buffer on the process heap.
  static Pointer<Uint16> toNativeUtf16(String value) {
    final units = value.codeUnits;
    final ptr = allocZeroed((units.length + 1) * 2).cast<Uint16>();
    final view = ptr.asTypedList(units.length + 1);
    view.setAll(0, units);
    view[units.length] = 0;
    return ptr;
  }

  /// Decodes a null-terminated native UTF-16LE pointer without freeing it.
  static String fromNativeUtf16(Pointer<Uint16> ptr) {
    if (ptr.address == 0) return '';
    int length = 0;
    while (ptr[length] != 0) {
      length++;
    }
    if (length == 0) return '';
    return String.fromCharCodes(ptr.asTypedList(length));
  }

  /// Queries physical RAM, pagefile availability, and low-memory threshold via `GlobalMemoryStatusEx`.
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

  /// Queries caller-available and total volume bytes for `directoryPath` via `GetDiskFreeSpaceExW`.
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

/// Opens a native Win32 `GetOpenFileNameW` dialog filtered to `.gguf` models.
String? pickGgufFileOnWindowsSync(String initialDir) {
  try {
    final comdlg32 = DynamicLibrary.open('comdlg32.dll');
    final getOpenFileNameW = comdlg32.lookupFunction<
        Int32 Function(Pointer<_OpenFileNameW>),
        int Function(Pointer<_OpenFileNameW>)>('GetOpenFileNameW');

    const int maxFileChars = 4096;
    final ofn =
        Win32Heap.allocZeroed(sizeOf<_OpenFileNameW>()).cast<_OpenFileNameW>();
    final fileBuf = Win32Heap.allocZeroed(maxFileChars * 2).cast<Uint16>();
    final filterPtr = Win32Heap.toNativeUtf16(
      'GGUF Models (*.gguf)\u0000*.gguf\u0000All Files (*.*)\u0000*.*\u0000\u0000',
    );
    final titlePtr = Win32Heap.toNativeUtf16('Select GGUF Model');
    final defExtPtr = Win32Heap.toNativeUtf16('gguf');
    final initialDirPtr = initialDir.isNotEmpty
        ? Win32Heap.toNativeUtf16(initialDir)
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
      final selected = Win32Heap.fromNativeUtf16(fileBuf).trim();
      return selected.isNotEmpty ? selected : null;
    } finally {
      Win32Heap.free(ofn);
      Win32Heap.free(fileBuf);
      Win32Heap.free(filterPtr);
      Win32Heap.free(titlePtr);
      Win32Heap.free(defExtPtr);
      if (initialDirPtr.address != 0) {
        Win32Heap.free(initialDirPtr);
      }
    }
  } catch (_) {
    return null;
  }
}

/// Opens a native Win32 `GetOpenFileNameW` dialog filtered to image files.
String? pickImageFileOnWindowsSync() {
  try {
    final comdlg32 = DynamicLibrary.open('comdlg32.dll');
    final getOpenFileNameW = comdlg32.lookupFunction<
        Int32 Function(Pointer<_OpenFileNameW>),
        int Function(Pointer<_OpenFileNameW>)>('GetOpenFileNameW');

    const int maxFileChars = 4096;
    final ofn =
        Win32Heap.allocZeroed(sizeOf<_OpenFileNameW>()).cast<_OpenFileNameW>();
    final fileBuf = Win32Heap.allocZeroed(maxFileChars * 2).cast<Uint16>();
    final filterPtr = Win32Heap.toNativeUtf16(
      'Images (*.png;*.jpg;*.jpeg;*.webp;*.bmp)\u0000*.png;*.jpg;*.jpeg;*.webp;*.bmp\u0000All Files (*.*)\u0000*.*\u0000\u0000',
    );
    final titlePtr = Win32Heap.toNativeUtf16('Select Image');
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
      final selected = Win32Heap.fromNativeUtf16(fileBuf).trim();
      return selected.isNotEmpty ? selected : null;
    } finally {
      Win32Heap.free(ofn);
      Win32Heap.free(fileBuf);
      Win32Heap.free(filterPtr);
      Win32Heap.free(titlePtr);
    }
  } catch (_) {
    return null;
  }
}

/// Reads an image from the Windows clipboard (`CF_DIB` wrapped as BMP, or
/// `CF_HDROP` copied image file from Explorer).
({Uint8List? dibBmpBytes, String? droppedImagePath})
    readClipboardImageOnWindowsSync() {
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
            final buf = Win32Heap.allocZeroed((charLen + 1) * 2).cast<Uint16>();
            try {
              final int copied = dragQueryFileW(hDrop, i, buf, charLen + 1);
              if (copied > 0) {
                final candidate = Win32Heap.fromNativeUtf16(buf).trim();
                final lower = candidate.toLowerCase();
                final int dotIdx = lower.lastIndexOf('.');
                if (dotIdx >= 0 &&
                    _clipboardImageExtensions
                        .contains(lower.substring(dotIdx))) {
                  return (dibBmpBytes: null, droppedImagePath: candidate);
                }
              }
            } finally {
              Win32Heap.free(buf);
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

/// Resolves and loads `paios_llama.dll` from next to the executable, the
/// current working directory, or the default DLL search path.
({DynamicLibrary? library, String? resolvedPath, String? error})
    openPaiosLlamaDll() {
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
