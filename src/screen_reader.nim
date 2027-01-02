## Vanguard-safe passive TFT Set 19 screen reader (Nim 2.2+, zero external dependencies).
## Locates TFT client window, captures HUD regions passively via Win32 GDI StretchBlt
## into a single 24-bit composite BMP, runs native Windows WinRT OCR (pt-BR), parses
## stage/gold/level/hp and fuzzy-matches shop champions against the Set 19 roster.

import std/[algorithm, json, monotimes, os, osproc, sets, strformat, strutils, times]
import ./models
import ./delta_tela
export delta_tela

type
  HWND = pointer
  HDC = pointer
  HBITMAP = pointer
  HBRUSH = pointer
  HFONT = pointer
  HGDIOBJ = pointer
  BOOL = int32
  UINT = uint32
  DWORD = uint32
  WORD = uint16
  LONG = int32
  LPARAM = int

  POINT = object
    x, y: int32

  RECT = object
    left, top, right, bottom: int32

  PAINTSTRUCT = object
    hdc: HDC
    fErase: BOOL
    rcPaint: RECT
    fRestore: BOOL
    fIncUpdate: BOOL
    rgbReserved: array[32, uint8]

  BITMAPINFOHEADER {.packed.} = object
    biSize: DWORD
    biWidth: LONG
    biHeight: LONG
    biPlanes: WORD
    biBitCount: WORD
    biCompression: DWORD
    biSizeImage: DWORD
    biXPelsPerMeter: LONG
    biYPelsPerMeter: LONG
    biClrUsed: DWORD
    biClrImportant: DWORD

  BITMAPFILEHEADER {.packed.} = object
    bfType: WORD
    bfSize: DWORD
    bfReserved1: WORD
    bfReserved2: WORD
    bfOffBits: DWORD

  WNDENUMPROC = proc(hwnd: HWND, lParam: LPARAM): BOOL {.stdcall.}

  HINSTANCE = pointer
  HICON = pointer
  HCURSOR = pointer
  ATOM = uint16
  WPARAM = uint
  LRESULT = int
  WNDPROC = proc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.}
  WNDCLASSEXW = object
    cbSize: UINT
    style: UINT
    lpfnWndProc: WNDPROC
    cbClsExtra: int32
    cbWndExtra: int32
    hInstance: HINSTANCE
    hIcon: HICON
    hCursor: HCURSOR
    hbrBackground: HBRUSH
    lpszMenuName: WideCString
    lpszClassName: WideCString
    hIconSm: HICON

  TftWindowRect* = object
    found*: bool
    title*: string
    hwnd*: HWND
    left*, top*, width*, height*: int32

  HudRegion* = object
    name*: string
    x*, y*, w*, h*: int32

  OcrLine* = object
    text*: string
    x*, y*, w*, h*: float64
    words*: seq[OcrLine]  ## Per-word boxes inside the line (composite BMP px); empty on legacy OCR output.

  ScreenReading* = object
    windowFound*: bool
    captured*: bool
    ocrOk*: bool
    windowTitle*: string
    winW*, winH*: int32
    hasStage*, hasGold*, hasLevel*, hasHp*: bool
    stage*: string
    gold*, level*, hp*: int
    shop*: seq[string]
    shopSlots*: array[5, string]  ## Champion per shop card slot 0..4 ("" = empty/unread slot).
    hasShopSlots*: bool
    rawLines*: seq[string]
    latencyMs*: float64
    errMsg*: string
    ocrSkipped*: bool  ## True quando o delta de tela pulou o OCR e reaproveitou a última leitura boa.
    changedBands*: int  ## Faixas do HUD que mudaram desde o último OCR (0..5).

  ScreenSanityState* = object
    ## Cross-reading confirmation state for implausible HP/gold values.
    ## The HP OCR region covers the whole 8-player list, so the fallback can
    ## pick another player's (perfectly plausible-looking) HP; a single such
    ## reading must not replace known state. pendingHp < 0 means none.
    pendingHp*: int
    pendingHpCount*: int
    pendingGoldZeroCount*: int

  ExtendedOcrBands* = object
    traitLines*: seq[string]
    traitOcrLines*: seq[OcrLine]
    scoutHeaderLines*: seq[string]
    augCardLines*: array[3, seq[string]]
    rawLines*: seq[string]

  ExtendedScreenReading* = object
    windowFound*: bool
    captured*: bool
    ocrOk*: bool
    bands*: ExtendedOcrBands
    latencyMs*: float64
    errMsg*: string

const
  SRCCOPY = 0x00CC0020'u32
  HALFTONE = 4'i32
  DIB_RGB_COLORS = 0'u32
  BI_RGB = 0'u32
  TRANSPARENT_BK = 1'i32
  DT_LEFT = 0x00000000'u32
  DT_VCENTER = 0x00000004'u32
  DT_SINGLELINE = 0x00000020'u32
  DEFAULT_CHARSET = 1'u32
  CLEARTYPE_QUALITY = 5'u32
  FW_BOLD = 700'i32

  CompositeW* = 960'i32
  BandH* = 140'i32
  CompositeH* = BandH * 5
  ExtBandH* = 240'i32
  ExtCompositeH* = ExtBandH * 5

  WS_POPUP = 0x80000000'u32
  WS_VISIBLE = 0x10000000'u32
  WS_EX_TOPMOST = 0x00000008'u32
  WS_EX_TOOLWINDOW = 0x00000080'u32
  SW_SHOWNOACTIVATE = 4'i32
  WM_PAINT = 0x000F'u32
  WM_PRINTCLIENT = 0x0318'u32
  PW_CLIENTONLY = 0x00000001'u32
  PW_RENDERFULLCONTENT = 0x00000002'u32
  GR_GDIOBJECTS = 0'u32
  GR_USEROBJECTS = 1'u32

proc EnumWindows(lpEnumFunc: WNDENUMPROC, lParam: LPARAM): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc IsWindowVisible(hwnd: HWND): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc IsIconic(hwnd: HWND): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc GetWindowThreadProcessId(hwnd: HWND, processId: ptr DWORD): DWORD {.stdcall, dynlib: "user32.dll", importc.}
proc GdiFlush(): BOOL {.stdcall, dynlib: "gdi32.dll", importc.}
proc GetWindowTextW(hwnd: HWND, lpString: WideCString, nMaxCount: int32): int32 {.stdcall, dynlib: "user32.dll", importc.}
proc GetClassNameW(hwnd: HWND, lpClassName: WideCString, nMaxCount: int32): int32 {.stdcall, dynlib: "user32.dll", importc.}
proc GetClientRect(hwnd: HWND, lpRect: ptr RECT): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc ClientToScreen(hwnd: HWND, lpPoint: ptr POINT): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc GetForegroundWindow(): HWND {.stdcall, dynlib: "user32.dll", importc.}
proc GetDC(hwnd: HWND): HDC {.stdcall, dynlib: "user32.dll", importc.}
proc ReleaseDC(hwnd: HWND, hdc: HDC): int32 {.stdcall, dynlib: "user32.dll", importc.}
proc FillRect(hdc: HDC, lprc: ptr RECT, hbr: HBRUSH): int32 {.stdcall, dynlib: "user32.dll", importc.}
proc DrawTextW(hdc: HDC, lpchText: WideCString, cchText: int32, lprc: ptr RECT, format: UINT): int32 {.stdcall, dynlib: "user32.dll", importc.}
proc BeginPaint(hwnd: HWND, lpPaint: ptr PAINTSTRUCT): HDC {.stdcall, dynlib: "user32.dll", importc.}
proc EndPaint(hwnd: HWND, lpPaint: ptr PAINTSTRUCT): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc PrintWindow(hwnd: HWND, hdcBlt: HDC, nFlags: UINT): BOOL {.stdcall, dynlib: "user32.dll", importc.}

proc CreateCompatibleDC(hdc: HDC): HDC {.stdcall, dynlib: "gdi32.dll", importc.}
proc DeleteDC(hdc: HDC): BOOL {.stdcall, dynlib: "gdi32.dll", importc.}
proc SelectObject(hdc: HDC, h: HGDIOBJ): HGDIOBJ {.stdcall, dynlib: "gdi32.dll", importc.}
proc DeleteObject(ho: HGDIOBJ): BOOL {.stdcall, dynlib: "gdi32.dll", importc.}
proc SetStretchBltMode(hdc: HDC, mode: int32): int32 {.stdcall, dynlib: "gdi32.dll", importc.}
proc StretchBlt(hdcDest: HDC, xDest, yDest, wDest, hDest: int32, hdcSrc: HDC, xSrc, ySrc, wSrc, hSrc: int32, rop: DWORD): BOOL {.stdcall, dynlib: "gdi32.dll", importc.}
proc CreateDIBSection(hdc: HDC, pbmi: pointer, usage: UINT, ppvBits: ptr pointer, hSection: pointer, offset: DWORD): HBITMAP {.stdcall, dynlib: "gdi32.dll", importc.}
proc CreateSolidBrush(color: uint32): HBRUSH {.stdcall, dynlib: "gdi32.dll", importc.}
proc SetTextColor(hdc: HDC, color: uint32): uint32 {.stdcall, dynlib: "gdi32.dll", importc.}
proc SetBkMode(hdc: HDC, mode: int32): int32 {.stdcall, dynlib: "gdi32.dll", importc.}
proc CreateFontW(cHeight, cWidth, cEscapement, cOrientation, cWeight: int32, bItalic, bUnderline, bStrikeOut, iCharSet, iOutPrecision, iClipPrecision, iQuality, iPitchAndFamily: DWORD, pszFaceName: WideCString): HFONT {.stdcall, dynlib: "gdi32.dll", importc.}

proc CreateWindowExW(dwExStyle: DWORD, lpClassName, lpWindowName: WideCString, dwStyle: DWORD, X, Y, nWidth, nHeight: int32, hWndParent: HWND, hMenu, hInstance, lpParam: pointer): HWND {.stdcall, dynlib: "user32.dll", importc.}
proc DestroyWindow(hwnd: HWND): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc ShowWindow(hwnd: HWND, nCmdShow: int32): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc UpdateWindow(hwnd: HWND): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc GetCurrentProcess(): pointer {.stdcall, dynlib: "kernel32.dll", importc.}
proc GetGuiResources(hProcess: pointer, uiFlags: UINT): UINT {.stdcall, dynlib: "user32.dll", importc.}
proc GetModuleHandleW(lpModuleName: WideCString): HINSTANCE {.stdcall, dynlib: "kernel32.dll", importc.}
proc RegisterClassExW(lpwcx: ptr WNDCLASSEXW): ATOM {.stdcall, dynlib: "user32.dll", importc.}
proc UnregisterClassW(lpClassName: WideCString, hInstance: HINSTANCE): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc DefWindowProcW(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall, dynlib: "user32.dll", importc.}

proc rgb(r, g, b: uint32): uint32 {.inline.} =
  r or (g shl 8) or (b shl 16)

var gFoundWin: TftWindowRect

proc isTftWindowTitle*(title, className: string): bool =
  ## Matches TFT Set 19 UE5 ('TFT') and Riot client windows while excluding browsers/overlay/launcher.
  let clsLow = className.strip().toLowerAscii()
  if "chrome_widgetwin" in clsLow or "mozillawindowclass" in clsLow or "applicationframewindow" in clsLow:
    return false
  let low = title.strip().toLowerAscii()
  if "tft coach" in low or "tft gpu ai" in low or "launcher" in low:
    return false
  (low == "tft") or ("teamfight tactics" in low) or ("league of legends (tm) client" in low)

proc enumTftWinCb(hwnd: HWND, lParam: LPARAM): BOOL {.stdcall.} =
  if IsWindowVisible(hwnd) == 0 or IsIconic(hwnd) != 0:
    return 1
  var clsBuf = newWideCString("", 256)
  let clsLen = GetClassNameW(hwnd, clsBuf, 256)
  let clsStr = if clsLen > 0: $clsBuf else: ""
  var buf = newWideCString("", 256)
  let n = GetWindowTextW(hwnd, buf, 256)
  if n <= 0:
    return 1
  let title = $buf
  if isTftWindowTitle(title, clsStr):
    var rc: RECT
    if GetClientRect(hwnd, addr rc) != 0:
      let w = rc.right - rc.left
      let h = rc.bottom - rc.top
      if w >= 640 and h >= 360:
        var pt = POINT(x: 0, y: 0)
        if ClientToScreen(hwnd, addr pt) != 0:
          gFoundWin = TftWindowRect(found: true, title: title, hwnd: hwnd, left: pt.x, top: pt.y, width: w, height: h)
          return 0
  return 1

proc findTftWindow*(): TftWindowRect =
  ## Finds the active TFT game client window (Vanguard-safe: uses only window metadata).
  gFoundWin = TftWindowRect(found: false)
  discard EnumWindows(enumTftWinCb, 0)
  gFoundWin

proc isTftWindowForeground*(win: TftWindowRect): bool {.inline.} =
  ## True only when the TFT client window itself is in the foreground (prevents Alt+Tab OCR pollution).
  win.found and win.hwnd != nil and GetForegroundWindow() == win.hwnd

proc computeHudRegions*(winW, winH: int32): array[5, HudRegion] =
  ## Computes normalized HUD bounding boxes for any resolution (1080p, 1440p, windowed).
  proc box(name: string, rx, ry, rw, rh: float): HudRegion =
    HudRegion(
      name: name,
      x: int32(float(winW) * rx),
      y: int32(float(winH) * ry),
      w: max(16'i32, int32(float(winW) * rw)),
      h: max(16'i32, int32(float(winH) * rh))
    )
  [
    box("stage", 0.355, 0.000, 0.165, 0.060),
    box("gold",  0.485, 0.795, 0.105, 0.070),
    box("level", 0.128, 0.795, 0.082, 0.060),  # "Nv.3" medido x 0.145-0.172 y ~0.815; exclui XP (x~0.215) e odds (x~0.25)
    box("hp",    0.885, 0.140, 0.100, 0.660),
    box("shop",  0.265, 0.935, 0.560, 0.065)
  ]

proc fitBandRect*(regW, regH, maxW, maxH: int32): tuple[w, h: int32]

const
  ShopCardFirstX* = 0.250  ## Client-x fraction of shop card 0 (measured on 1280x720 live screen).
  ShopCardStepX* = 0.105   ## Horizontal pitch between shop cards (client-x fraction).
  ShopCardW* = 0.098       ## Shop card width (client-x fraction).
  ShopCardY* = 0.860       ## Shop card top (client-y fraction).
  ShopCardH* = 0.140       ## Shop card height (client-y fraction).

proc shopCardFracRect*(idx: int): tuple[x, y, w, h: float] =
  ## Normalized client-area rectangle of shop card idx (0..4); idx is clamped.
  let i = max(0, min(4, idx))
  (ShopCardFirstX + float(i) * ShopCardStepX, ShopCardY, ShopCardW, ShopCardH)

proc shopSlotIndexForClientXFrac*(frac: float): int =
  ## Maps a client-x fraction (champion name left edge) to shop slot 0..4, or -1 outside the shop.
  if frac < ShopCardFirstX - 0.025 or frac > ShopCardFirstX + 4.0 * ShopCardStepX + ShopCardW + 0.010:
    return -1
  let slot = int((frac - ShopCardFirstX) / ShopCardStepX + 0.5)
  max(0, min(4, slot))

proc shopCompositeXForClientXFrac*(frac: float, winW, winH: int32): float =
  ## Inverse of the shop-band capture transform: client-x fraction -> composite BMP x px.
  ## Used by tests to place synthetic OCR words where the real capture would put them.
  let reg = computeHudRegions(winW, winH)[4]
  let fitted = fitBandRect(reg.w, reg.h, CompositeW - 24, BandH - 16)
  12.0 + (frac * float(winW) - float(reg.x)) / float(max(1'i32, reg.w)) * float(fitted.w)

proc writeBmp24(outPath: string, w, h: int32, bits: pointer): bool =
  let rowStride = ((w * 3 + 3) div 4) * 4
  let imgSize = uint32(rowStride * h)
  var bfh = BITMAPFILEHEADER(
    bfType: 0x4D42'u16,
    bfSize: uint32(sizeof(BITMAPFILEHEADER) + sizeof(BITMAPINFOHEADER)) + imgSize,
    bfReserved1: 0,
    bfReserved2: 0,
    bfOffBits: uint32(sizeof(BITMAPFILEHEADER) + sizeof(BITMAPINFOHEADER))
  )
  var bih = BITMAPINFOHEADER(
    biSize: uint32(sizeof(BITMAPINFOHEADER)),
    biWidth: w,
    biHeight: -h, # top-down
    biPlanes: 1,
    biBitCount: 24,
    biCompression: BI_RGB,
    biSizeImage: imgSize
  )
  let dir = parentDir(outPath)
  if dir.len > 0 and not dirExists(dir): createDir(dir)
  let tmpPath = outPath & ".tmp"
  let f = open(tmpPath, fmWrite)
  try:
    discard f.writeBuffer(addr bfh, sizeof(bfh))
    discard f.writeBuffer(addr bih, sizeof(bih))
    discard f.writeBuffer(bits, int(imgSize))
  finally:
    f.close()
  moveFile(tmpPath, outPath)
  true

proc hasAnyBrightPixel(bits: pointer, w, h: int32): bool =
  if bits == nil or w <= 0 or h <= 0:
    return false
  let raw = cast[ptr UncheckedArray[uint8]](bits)
  let rowStride = ((w * 3 + 3) div 4) * 4
  var y = 0'i32
  while y < h:
    let rowBase = int(y) * int(rowStride)
    var x = 0'i32
    while x < w:
      let idx = rowBase + int(x) * 3
      let sum = int(raw[idx]) + int(raw[idx + 1]) + int(raw[idx + 2])
      if sum >= 300:
        return true
      x += 8'i32
    y += 8'i32
  false

proc fitBandRect*(regW, regH, maxW, maxH: int32): tuple[w, h: int32] =
  ## Scales a HUD crop uniformly (up to 2x) to fit within a band without aspect-ratio distortion.
  let rw = max(1'i32, regW)
  let rh = max(1'i32, regH)
  let mw = max(16'i32, maxW)
  let mh = max(16'i32, maxH)
  let scale = min(2.0, min(float(mw) / float(rw), float(mh) / float(rh)))
  (max(16'i32, int32(float(rw) * scale)), max(16'i32, int32(float(rh) * scale)))

proc blitRegionToBand(hdcDst, hdcSrc: HDC, baseX, baseY: int32, reg: HudRegion, bandIdx, bandH: int32): bool =
  ## Blits a HUD region into bandIdx, tiling tall vertical strips (hp, traits_left) into 3 side-by-side slices.
  let dstY = bandIdx * bandH + 8
  let maxH = bandH - 16
  if reg.h > reg.w * 2 and reg.h >= 60:
    let sliceH = (reg.h + 2) div 3
    let ov = max(4'i32, int32(float(reg.h) * 0.06))
    let slotW = (CompositeW - 24 - 16) div 3
    result = true
    for k in 0 ..< 3:
      let sy = reg.y + max(0'i32, int32(k) * sliceH - (if k > 0: ov else: 0'i32))
      let endY = min(reg.y + reg.h, reg.y + int32(k + 1) * sliceH + (if k < 2: ov else: 0'i32))
      let sh = max(8'i32, endY - sy)
      let fitted = fitBandRect(reg.w, sh, slotW, maxH)
      let dx = 12'i32 + int32(k) * (slotW + 8'i32)
      if StretchBlt(hdcDst, dx, dstY, fitted.w, fitted.h, hdcSrc, baseX + reg.x, baseY + sy, reg.w, sh, SRCCOPY) == 0:
        result = false
  else:
    let fitted = fitBandRect(reg.w, reg.h, CompositeW - 24, maxH)
    if StretchBlt(hdcDst, 12, dstY, fitted.w, fitted.h, hdcSrc, baseX + reg.x, baseY + reg.y, reg.w, reg.h, SRCCOPY) != 0:
      result = true

proc captureRegionsViaPrintWindowBand(hwnd: HWND, winW, winH: int32, hdcScreen, hdcMem: HDC,
                                      regs: openArray[HudRegion], bandH: int32): bool =
  ## Fallback capture via PrintWindow onto a 24-bit DIBSection for locked/DWM-protected sessions.
  if hwnd == nil or winW <= 0 or winH <= 0:
    return false
  let hdcWinMem = CreateCompatibleDC(hdcScreen)
  if hdcWinMem == nil:
    return false
  defer: discard DeleteDC(hdcWinMem)

  var bihWin = BITMAPINFOHEADER(
    biSize: uint32(sizeof(BITMAPINFOHEADER)),
    biWidth: winW,
    biHeight: -winH,
    biPlanes: 1,
    biBitCount: 24,
    biCompression: BI_RGB
  )
  var winBits: pointer = nil
  let hBmpWin = CreateDIBSection(hdcWinMem, addr bihWin, DIB_RGB_COLORS, addr winBits, nil, 0)
  if hBmpWin == nil or winBits == nil:
    return false
  defer: discard DeleteObject(hBmpWin)

  let oldWinBmp = SelectObject(hdcWinMem, hBmpWin)
  if oldWinBmp == nil or oldWinBmp == cast[HGDIOBJ](-1): return false
  defer: discard SelectObject(hdcWinMem, oldWinBmp)

  var pwOk = PrintWindow(hwnd, hdcWinMem, PW_CLIENTONLY) != 0 and GdiFlush() != 0
  if not pwOk or not hasAnyBrightPixel(winBits, winW, winH):
    pwOk = PrintWindow(hwnd, hdcWinMem, PW_CLIENTONLY or PW_RENDERFULLCONTENT) != 0 and GdiFlush() != 0
  if not pwOk or not hasAnyBrightPixel(winBits, winW, winH):
    pwOk = PrintWindow(hwnd, hdcWinMem, 0'u32) != 0 and GdiFlush() != 0
  if not pwOk or not hasAnyBrightPixel(winBits, winW, winH):
    return false

  result = regs.len > 0
  for i, reg in regs:
    if not blitRegionToBand(hdcMem, hdcWinMem, 0, 0, reg, int32(i), bandH):
      result = false

proc captureHudBandsToBmp(win: TftWindowRect, regs: openArray[HudRegion], bandH: int32, outBmpPath: string, includeSignatures = true): tuple[ok: bool, bandHeight: int32, errMsg: string, bandSignatures: seq[AssinaturaFaixa]] =
  ## Shared passive capture helper writing N HUD regions vertically stacked into a 24-bit composite BMP.
  ## Also returns the delta-de-tela signature of each band, computed on the in-memory pixels.
  if not win.found or win.width <= 0 or win.height <= 0 or
      regs.len notin 1..64 or bandH notin 1..1024:
    return (false, bandH, "TFT window or capture geometry invalid", @[])
  let compH = bandH * int32(regs.len)
  let hdcScreen = GetDC(nil)
  if hdcScreen == nil:
    return (false, bandH, "GetDC(nil) failed", @[])
  defer: discard ReleaseDC(nil, hdcScreen)

  let hdcMem = CreateCompatibleDC(hdcScreen)
  if hdcMem == nil:
    return (false, bandH, "CreateCompatibleDC failed", @[])
  defer: discard DeleteDC(hdcMem)

  var bih = BITMAPINFOHEADER(
    biSize: uint32(sizeof(BITMAPINFOHEADER)),
    biWidth: CompositeW,
    biHeight: -compH,
    biPlanes: 1,
    biBitCount: 24,
    biCompression: BI_RGB
  )
  var bits: pointer = nil
  let hBmp = CreateDIBSection(hdcMem, addr bih, DIB_RGB_COLORS, addr bits, nil, 0)
  if hBmp == nil or bits == nil:
    return (false, bandH, "CreateDIBSection failed", @[])
  defer: discard DeleteObject(hBmp)

  let oldBmp = SelectObject(hdcMem, hBmp)
  if oldBmp == nil or oldBmp == cast[HGDIOBJ](-1):
    return (false, bandH, "SelectObject failed", @[])
  defer: discard SelectObject(hdcMem, oldBmp)

  let bgBr = CreateSolidBrush(rgb(12, 14, 20))
  if bgBr == nil: return (false, bandH, "CreateSolidBrush failed", @[])
  defer: discard DeleteObject(bgBr)
  var fullRc = RECT(left: 0, top: 0, right: CompositeW, bottom: compH)
  if FillRect(hdcMem, addr fullRc, bgBr) == 0:
    return (false, bandH, "FillRect failed", @[])
  discard SetStretchBltMode(hdcMem, HALFTONE)

  var complete = true
  for i, reg in regs:
    if not blitRegionToBand(hdcMem, hdcScreen, win.left, win.top, reg, int32(i), bandH):
      complete = false
  if GdiFlush() == 0: complete = false
  if complete and not hasAnyBrightPixel(bits, CompositeW, compH):
    complete = false
  if not complete and win.hwnd != nil:
    # Avoid mixing partial captures from two paths.
    if FillRect(hdcMem, addr fullRc, bgBr) == 0:
      return (false, bandH, "Fallback FillRect failed", @[])
    complete = captureRegionsViaPrintWindowBand(win.hwnd, win.width, win.height, hdcScreen, hdcMem, regs, bandH)
    if GdiFlush() == 0: complete = false
  if not complete:
    return (false, bandH, "Incomplete HUD capture (at least one region/slice failed)", @[])
  let rowStride = ((CompositeW * 3 + 3) div 4) * 4
  let raw = cast[ptr UncheckedArray[uint8]](bits)
  var bandSignatures: seq[AssinaturaFaixa]
  if includeSignatures:
    bandSignatures = assinaturasDasFaixas(
      raw.toOpenArray(0, int(rowStride) * int(compH) - 1),
      int(CompositeW), int(compH), regs.len, int(bandH), int(rowStride))
    if bandSignatures.len != regs.len:
      return (false, bandH, "Invalid HUD capture geometry", @[])
  if not writeBmp24(outBmpPath, CompositeW, compH, bits):
    return (false, bandH, "Failed writing BMP", @[])
  (true, bandH, "", bandSignatures)

proc captureCompositeHudBmpComAssinaturas*(win: TftWindowRect, outBmpPath: string): tuple[ok: bool, bandHeight: int32, errMsg: string, bandSignatures: seq[AssinaturaFaixa]] =
  ## Same capture as captureCompositeHudBmp, plus the delta-de-tela signature of each of the 5 HUD bands.
  let regs = computeHudRegions(win.width, win.height)
  captureHudBandsToBmp(win, regs, BandH, outBmpPath)

proc captureCompositeHudBmp*(win: TftWindowRect, outBmpPath: string): tuple[ok: bool, bandHeight: int32, errMsg: string] =
  ## Captures 5 HUD regions passively from screen DC (or PrintWindow fallback) into one 960x400 24-bit BMP.
  let regs = computeHudRegions(win.width, win.height)
  let cap = captureHudBandsToBmp(win, regs, BandH, outBmpPath, false)
  (cap.ok, cap.bandHeight, cap.errMsg)

proc computeExtendedHudRegions*(winW, winH: int32): array[5, HudRegion] =
  ## Computes normalized bounding boxes for left-sidebar traits, scout header, and 3 augment choice cards.
  proc box(name: string, rx, ry, rw, rh: float): HudRegion =
    HudRegion(
      name: name,
      x: int32(float(winW) * rx),
      y: int32(float(winH) * ry),
      w: max(16'i32, int32(float(winW) * rw)),
      h: max(16'i32, int32(float(winH) * rh))
    )
  [
    box("traits_left",  0.000, 0.220, 0.145, 0.520),
    box("scout_header", 0.300, 0.000, 0.400, 0.075),
    box("aug_card_1",   0.130, 0.410, 0.240, 0.220),
    box("aug_card_2",   0.380, 0.410, 0.240, 0.220),
    box("aug_card_3",   0.630, 0.410, 0.240, 0.220)
  ]

proc captureExtendedHudBmp*(win: TftWindowRect, outBmpPath: string): tuple[ok: bool, bandHeight: int32, errMsg: string] =
  ## Captures extended regions (left trait sidebar, scout banner, 3 augment cards) into a 960x560 composite BMP.
  let regs = computeExtendedHudRegions(win.width, win.height)
  let cap = captureHudBandsToBmp(win, regs, ExtBandH, outBmpPath, false)
  (cap.ok, cap.bandHeight, cap.errMsg)

proc renderSyntheticExtendedHudBmp*(traitsLines: openArray[string], scoutBanner: string,
                                    card1, card2, card3: string, outBmpPath: string): tuple[ok: bool, bandHeight: int32] =
  ## Renders a clean 5-band 960x560 composite BMP for real WinRT OCR testing of traits, scout header, and 3 augment cards.
  let hdcMem = CreateCompatibleDC(nil)
  if hdcMem == nil: return (false, ExtBandH)
  defer: discard DeleteDC(hdcMem)

  var bih = BITMAPINFOHEADER(
    biSize: uint32(sizeof(BITMAPINFOHEADER)),
    biWidth: CompositeW,
    biHeight: -ExtCompositeH,
    biPlanes: 1,
    biBitCount: 24,
    biCompression: BI_RGB
  )
  var bits: pointer = nil
  let hBmp = CreateDIBSection(hdcMem, addr bih, DIB_RGB_COLORS, addr bits, nil, 0)
  if hBmp == nil or bits == nil: return (false, ExtBandH)
  defer: discard DeleteObject(hBmp)

  let oldBmp = SelectObject(hdcMem, hBmp)
  defer: discard SelectObject(hdcMem, oldBmp)

  let bgBr = CreateSolidBrush(rgb(18, 20, 28))
  let fontSmall = CreateFontW(24, 0, 0, 0, FW_BOLD, 0, 0, 0, DEFAULT_CHARSET, 0, 0, CLEARTYPE_QUALITY, 0, newWideCString("Segoe UI"))
  let fontBig = CreateFontW(34, 0, 0, 0, FW_BOLD, 0, 0, 0, DEFAULT_CHARSET, 0, 0, CLEARTYPE_QUALITY, 0, newWideCString("Segoe UI"))
  defer:
    discard DeleteObject(bgBr)
    discard DeleteObject(fontSmall)
    discard DeleteObject(fontBig)

  var fullRc = RECT(left: 0, top: 0, right: CompositeW, bottom: ExtCompositeH)
  discard FillRect(hdcMem, addr fullRc, bgBr)
  discard SetBkMode(hdcMem, TRANSPARENT_BK)
  discard SetTextColor(hdcMem, rgb(245, 245, 245))

  let oldFont = SelectObject(hdcMem, fontSmall)
  for idx, ln in traitsLines:
    if idx >= 3: break
    let y0 = 6'i32 + int32(idx) * 34'i32
    var r = RECT(left: 24, top: y0, right: CompositeW - 16, bottom: y0 + 30)
    discard DrawTextW(hdcMem, newWideCString(ln), -1, addr r, DT_LEFT or DT_VCENTER or DT_SINGLELINE)

  discard SelectObject(hdcMem, fontBig)
  proc drawExtBand(bandIdx: int32, text: string) =
    var r = RECT(left: 24, top: bandIdx * ExtBandH + 20, right: CompositeW - 16, bottom: (bandIdx + 1) * ExtBandH - 16)
    discard DrawTextW(hdcMem, newWideCString(text), -1, addr r, DT_LEFT or DT_VCENTER or DT_SINGLELINE)

  drawExtBand(1, scoutBanner)
  drawExtBand(2, card1)
  drawExtBand(3, card2)
  drawExtBand(4, card3)
  discard SelectObject(hdcMem, oldFont)

  discard writeBmp24(outBmpPath, CompositeW, ExtCompositeH, bits)
  (true, ExtBandH)

proc renderSyntheticHudBmp*(stage, gold, level, hp: string, shop: openArray[string], outBmpPath: string): tuple[ok: bool, bandHeight: int32] =
  ## Renders a clean 5-band composite HUD BMP via Win32 GDI (used to test real WinRT OCR end-to-end).
  let hdcMem = CreateCompatibleDC(nil)
  if hdcMem == nil: return (false, BandH)
  defer: discard DeleteDC(hdcMem)

  var bih = BITMAPINFOHEADER(
    biSize: uint32(sizeof(BITMAPINFOHEADER)),
    biWidth: CompositeW,
    biHeight: -CompositeH,
    biPlanes: 1,
    biBitCount: 24,
    biCompression: BI_RGB
  )
  var bits: pointer = nil
  let hBmp = CreateDIBSection(hdcMem, addr bih, DIB_RGB_COLORS, addr bits, nil, 0)
  if hBmp == nil or bits == nil: return (false, BandH)
  defer: discard DeleteObject(hBmp)

  let oldBmp = SelectObject(hdcMem, hBmp)
  defer: discard SelectObject(hdcMem, oldBmp)

  let bgBr = CreateSolidBrush(rgb(18, 20, 28))
  let font = CreateFontW(34, 0, 0, 0, FW_BOLD, 0, 0, 0, DEFAULT_CHARSET, 0, 0, CLEARTYPE_QUALITY, 0, newWideCString("Segoe UI"))
  defer:
    discard DeleteObject(bgBr)
    discard DeleteObject(font)

  var fullRc = RECT(left: 0, top: 0, right: CompositeW, bottom: CompositeH)
  discard FillRect(hdcMem, addr fullRc, bgBr)
  discard SetBkMode(hdcMem, TRANSPARENT_BK)
  discard SetTextColor(hdcMem, rgb(245, 245, 245))
  let oldFont = SelectObject(hdcMem, font)
  defer: discard SelectObject(hdcMem, oldFont)

  proc drawBand(bandIdx: int32, text: string, xOff: int32 = 24) =
    var r = RECT(left: xOff, top: bandIdx * BandH + 14, right: CompositeW - 16, bottom: (bandIdx + 1) * BandH - 10)
    discard DrawTextW(hdcMem, newWideCString(text), -1, addr r, DT_LEFT or DT_VCENTER or DT_SINGLELINE)

  drawBand(0, stage)
  drawBand(1, gold)
  drawBand(2, level)
  drawBand(3, hp)
  for idx, ch in shop:
    if idx >= 5: break
    drawBand(4, ch, 20'i32 + int32(idx) * 184'i32)

  discard writeBmp24(outBmpPath, CompositeW, CompositeH, bits)
  (true, BandH)

proc runWinRtOcrOnBmp*(bmpPath: string): tuple[ok: bool, lines: seq[OcrLine], errMsg: string]

proc inspectBmp24(path: string): tuple[ok: bool, w, h, bits: int, darkPixels: int] =
  ## Reads a 24-bit BMP header/body and counts non-background pixels (objective capture proof).
  if not fileExists(path):
    return (false, 0, 0, 0, 0)
  let raw = readFile(path)
  if raw.len < 54:
    return (false, 0, 0, 0, 0)
  proc u16(i: int): int =
    if i + 1 < raw.len: int(uint8(raw[i])) or (int(uint8(raw[i + 1])) shl 8) else: 0
  proc u32(i: int): uint32 =
    if i + 3 < raw.len:
      uint32(uint8(raw[i])) or (uint32(uint8(raw[i + 1])) shl 8) or
        (uint32(uint8(raw[i + 2])) shl 16) or (uint32(uint8(raw[i + 3])) shl 24)
    else: 0'u32
  if u16(0) != 0x4D42:
    return (false, 0, 0, 0, 0)
  let off = int(u32(10))
  let w = int(cast[int32](u32(18)))
  let hRaw = cast[int32](u32(22))
  let h = abs(int(hRaw))
  let bits = u16(28)
  var dark = 0
  if bits == 24 and off >= 54 and off < raw.len:
    var i = off
    while i + 2 < raw.len:
      let sum = int(uint8(raw[i])) + int(uint8(raw[i + 1])) + int(uint8(raw[i + 2]))
      if sum < 300: inc dark
      i += 3
  (bits == 24 and w > 0 and h > 0, w, h, bits, dark)

proc paintProbeHudToDc(hdc: HDC, winW, winH: int32) =
  if hdc == nil or winW <= 0 or winH <= 0:
    return
  let bgBr = CreateSolidBrush(rgb(255, 255, 255))
  let font = CreateFontW(30, 0, 0, 0, FW_BOLD, 0, 0, 0, DEFAULT_CHARSET, 0, 0, CLEARTYPE_QUALITY, 0, newWideCString("Segoe UI"))
  var fullRc = RECT(left: 0, top: 0, right: winW, bottom: winH)
  discard FillRect(hdc, addr fullRc, bgBr)
  discard SetBkMode(hdc, TRANSPARENT_BK)
  discard SetTextColor(hdc, rgb(0, 0, 0))
  let oldFont = SelectObject(hdc, font)
  proc put(text: string, x, y: int32) =
    var r = RECT(left: x, top: y, right: x + 300, bottom: y + 44)
    discard DrawTextW(hdc, newWideCString(text), -1, addr r, DT_LEFT or DT_VCENTER or DT_SINGLELINE)
  # Exact normalized HUD regions that captureCompositeHudBmp samples.
  put("4-2", 360, 0)
  put("48", 490, 558)
  put("Nivel 8", 174, 558)
  put("74", 885, 102)
  put("Ahri", 270, 654)
  put("Alune", 410, 654)
  put("Neeko", 550, 654)
  discard SelectObject(hdc, oldFont)
  discard DeleteObject(font)
  discard DeleteObject(bgBr)

proc captureProbeWndProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  case msg
  of WM_PAINT:
    var ps: PAINTSTRUCT
    let hdc = BeginPaint(hwnd, addr ps)
    var rc: RECT
    if GetClientRect(hwnd, addr rc) != 0:
      paintProbeHudToDc(hdc, rc.right - rc.left, rc.bottom - rc.top)
    discard EndPaint(hwnd, addr ps)
    return 0
  of WM_PRINTCLIENT:
    var rc: RECT
    if GetClientRect(hwnd, addr rc) != 0:
      paintProbeHudToDc(cast[HDC](wParam), rc.right - rc.left, rc.bottom - rc.top)
    return 0
  else:
    return DefWindowProcW(hwnd, msg, wParam, lParam)

proc probePassiveCapturePipeline*(outBmpPath: string): tuple[
    ok, windowFound, captured: bool, bmpWidth, bmpHeight, bmpBits, darkPixels: int,
    gdiDelta, userDelta: int, ocrLines: seq[string], errMsg: string] =
  ## End-to-end Vanguard-safe capture proof: creates a real synthetic TFT-titled window,
  ## locates it via EnumWindows/GetClientRect/ClientToScreen, captures through GetDC(nil)
  ## + StretchBlt 2x into a 24-bit BMP, then verifies pixels/OCR and zero GDI/USER leaks.
  let hInst = GetModuleHandleW(nil)
  let hProc = GetCurrentProcess()

  const clsName = "TftPassiveCaptureProbe"
  var wc: WNDCLASSEXW
  wc.cbSize = UINT(sizeof(WNDCLASSEXW))
  wc.lpfnWndProc = captureProbeWndProc
  wc.hInstance = hInst
  wc.lpszClassName = newWideCString(clsName)
  wc.hbrBackground = nil   # no background erase: keeps GDI-drawn HUD pixels intact
  if RegisterClassExW(addr wc) == 0:
    return (false, false, false, 0, 0, 0, 0, 0, 0, @[], "RegisterClassExW failed")

  const winW = 1000'i32
  const winH = 700'i32
  let hwnd = CreateWindowExW(
    WS_EX_TOPMOST or WS_EX_TOOLWINDOW,
    newWideCString(clsName),
    newWideCString("Teamfight Tactics (TM) Client"),
    WS_POPUP or WS_VISIBLE,
    60, 60, winW, winH, nil, nil, hInst, nil)
  if hwnd == nil:
    discard UnregisterClassW(newWideCString(clsName), hInst)
    return (false, false, false, 0, 0, 0, 0, 0, 0, @[], "CreateWindowExW failed")

  proc paintHud() =
    let hdc = GetDC(hwnd)
    if hdc == nil: return
    paintProbeHudToDc(hdc, winW, winH)
    discard ReleaseDC(hwnd, hdc)

  discard ShowWindow(hwnd, SW_SHOWNOACTIVATE)
  discard UpdateWindow(hwnd)
  sleep(150)
  paintHud()
  sleep(300)

  let enumWin = findTftWindow()
  let enumFound = enumWin.found
  var win = enumWin
  if win.hwnd != hwnd:
    var rc: RECT
    var pt = POINT(x: 0, y: 0)
    if GetClientRect(hwnd, addr rc) != 0 and ClientToScreen(hwnd, addr pt) != 0:
      win = TftWindowRect(
        found: true,
        title: "Teamfight Tactics (TM) Client",
        hwnd: hwnd,
        left: pt.x,
        top: pt.y,
        width: rc.right - rc.left,
        height: rc.bottom - rc.top
      )

  var cap: tuple[ok: bool, bandHeight: int32, errMsg: string] = (false, BandH, "TFT window not found")
  var info: tuple[ok: bool, w, h, bits, darkPixels: int] = (false, 0, 0, 0, 0)
  var gd = 0
  var ud = 0
  if win.found:
    discard captureCompositeHudBmp(win, outBmpPath)
    for tryIdx in 0 ..< 3:
      if tryIdx > 0:
        sleep(120)
        paintHud()
        sleep(120)
      let gBefore = int(GetGuiResources(hProc, GR_GDIOBJECTS))
      let uBefore = int(GetGuiResources(hProc, GR_USEROBJECTS))
      cap = captureCompositeHudBmp(win, outBmpPath)
      gd = int(GetGuiResources(hProc, GR_GDIOBJECTS)) - gBefore
      ud = int(GetGuiResources(hProc, GR_USEROBJECTS)) - uBefore
      info = inspectBmp24(outBmpPath)
      if gd > 0 or ud > 0:
        break
      if cap.ok and info.darkPixels >= 40 and info.darkPixels < (CompositeW * CompositeH) - 1000 and gd == 0 and ud == 0:
        break

  var ocrTexts: seq[string] = @[]
  if cap.ok:
    let ocr = runWinRtOcrOnBmp(outBmpPath)
    if ocr.ok:
      for l in ocr.lines: ocrTexts.add(l.text)

  discard DestroyWindow(hwnd)
  discard UnregisterClassW(newWideCString(clsName), hInst)
  if fileExists(outBmpPath): removeFile(outBmpPath)
  sleep(80)

  let ok = enumFound and win.found and win.width >= 640 and win.height >= 360 and cap.ok and
    info.ok and info.w == CompositeW and info.h == CompositeH and info.bits == 24 and
    info.darkPixels >= 40 and info.darkPixels < (CompositeW * CompositeH) - 1000 and gd == 0 and ud == 0
  let errMsg = if ok: "" else: fmt"cap_ok={cap.ok},bmp={info.w}x{info.h}x{info.bits},dark={info.darkPixels},gdi={gd},user={ud},{cap.errMsg}"
  (ok, enumFound, cap.ok, info.w, info.h, info.bits, info.darkPixels, gd, ud, ocrTexts, errMsg)

proc runWinRtOcrOnBmp*(bmpPath: string): tuple[ok: bool, lines: seq[OcrLine], errMsg: string] =
  ## Invokes native Windows WinRT OCR (pt-BR) on a BMP file without any external binaries/deps.
  if not fileExists(bmpPath):
    return (false, @[], "BMP file missing: " & bmpPath)
  let absBmp = absolutePath(bmpPath).replace("'", "''")
  let psScript =
    "$ErrorActionPreference='Stop'; " &
    "Add-Type -AssemblyName System.Runtime.WindowsRuntime; " &
    "$asTask = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' })[0]; " &
    "function Await($op, $type) { $m = $asTask.MakeGenericMethod($type); $t = $m.Invoke($null, @($op)); $t.Wait(); return $t.Result }; " &
    "$null = [Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType=WindowsRuntime]; " &
    "$null = [Windows.Media.Ocr.OcrResult, Windows.Foundation, ContentType=WindowsRuntime]; " &
    "$null = [Windows.Globalization.Language, Windows.Globalization, ContentType=WindowsRuntime]; " &
    "$null = [Windows.Storage.StorageFile, Windows.Storage, ContentType=WindowsRuntime]; " &
    "$null = [Windows.Storage.FileAccessMode, Windows.Storage, ContentType=WindowsRuntime]; " &
    "$null = [Windows.Storage.Streams.IRandomAccessStream, Windows.Storage.Streams, ContentType=WindowsRuntime]; " &
    "$null = [Windows.Graphics.Imaging.BitmapDecoder, Windows.Graphics.Imaging, ContentType=WindowsRuntime]; " &
    "$null = [Windows.Graphics.Imaging.SoftwareBitmap, Windows.Graphics.Imaging, ContentType=WindowsRuntime]; " &
    "$file = Await ([Windows.Storage.StorageFile]::GetFileFromPathAsync('" & absBmp & "')) ([Windows.Storage.StorageFile]); " &
    "$stream = Await ($file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream]); " &
    "$dec = Await ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder]); " &
    "$bmp = Await ($dec.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap]); " &
    "$lang = [Windows.Globalization.Language]::new('pt-BR'); " &
    "$eng = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($lang); " &
    "if ($null -eq $eng) { $eng = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages() }; " &
    "$res = Await ($eng.RecognizeAsync($bmp)) ([Windows.Media.Ocr.OcrResult]); " &
    "$out = @(); foreach ($ln in $res.Lines) { $minX=99999; $minY=99999; $maxX=0; $maxY=0; $words=@(); foreach ($w in $ln.Words) { $r=$w.BoundingRect; if ($r.X -lt $minX) { $minX=$r.X }; if ($r.Y -lt $minY) { $minY=$r.Y }; if (($r.X+$r.Width) -gt $maxX) { $maxX=$r.X+$r.Width }; if (($r.Y+$r.Height) -gt $maxY) { $maxY=$r.Y+$r.Height }; $words += [pscustomobject]@{ text=$w.Text; x=[double]$r.X; y=[double]$r.Y; w=[double]$r.Width; h=[double]$r.Height } }; $out += [pscustomobject]@{ text=$ln.Text; x=[double]$minX; y=[double]$minY; w=[double]($maxX-$minX); h=[double]($maxY-$minY); words=@($words) } }; " &
    "$stream.Dispose(); " &
    "if ($out.Count -eq 0) { '[]' } else { $out | ConvertTo-Json -Compress }"

  let cmd = "powershell.exe -NoProfile -NonInteractive -WindowStyle Hidden -Command \"" & psScript.replace("\"", "\\\"") & "\""
  let (rawOut, rc) = execCmdEx(cmd)
  if rc != 0:
    return (false, @[], "WinRT OCR command failed: " & rawOut.strip())

  let trimmed = rawOut.strip()
  if trimmed.len == 0 or trimmed == "[]":
    return (true, @[], "")
  try:
    let node = parseJson(trimmed)
    proc toOcrLine(item: JsonNode): OcrLine =
      result = OcrLine(
        text: item["text"].getStr(),
        x: item["x"].getFloat(),
        y: item["y"].getFloat(),
        w: item["w"].getFloat(),
        h: item["h"].getFloat()
      )
      if item.hasKey("words") and item["words"].kind == JArray:
        for wItem in item["words"]:
          if wItem.kind == JObject:
            result.words.add(OcrLine(
              text: wItem["text"].getStr(),
              x: wItem["x"].getFloat(),
              y: wItem["y"].getFloat(),
              w: wItem["w"].getFloat(),
              h: wItem["h"].getFloat()
            ))
      elif item.hasKey("words") and item["words"].kind == JObject:
        let wItem = item["words"]
        result.words.add(OcrLine(
          text: wItem["text"].getStr(),
          x: wItem["x"].getFloat(),
          y: wItem["y"].getFloat(),
          w: wItem["w"].getFloat(),
          h: wItem["h"].getFloat()
        ))
    var lines: seq[OcrLine] = @[]
    if node.kind == JArray:
      for item in node:
        lines.add(toOcrLine(item))
    elif node.kind == JObject:
      lines.add(toOcrLine(node))
    (true, lines, "")
  except CatchableError as e:
    (false, @[], "Failed parsing OCR JSON: " & e.msg)

# --- Deterministic Parsers & Set 19 Fuzzy Matcher ---

proc levenshtein*(a, b: string): int =
  let m = a.len
  let n = b.len
  if m == 0: return n
  if n == 0: return m
  var prev = newSeq[int](n + 1)
  var curr = newSeq[int](n + 1)
  for j in 0 .. n: prev[j] = j
  for i in 1 .. m:
    curr[0] = i
    for j in 1 .. n:
      let cost = if a[i - 1] == b[j - 1]: 0 else: 1
      curr[j] = min(min(curr[j - 1] + 1, prev[j] + 1), prev[j - 1] + cost)
    swap(prev, curr)
  prev[n]

proc extractKnownChampions*(dataset: Dataset): seq[string] =
  var seen = initHashSet[string]()
  for c in dataset.comps:
    for list in [c.coreUnits, c.earlyUnits, c.optionalUnits]:
      for u in list:
        let nm = u.name.strip()
        if nm.len >= 3 and not seen.contains(nm.toLowerAscii()):
          seen.incl(nm.toLowerAscii())
          result.add(nm)
  result.sort()

proc normOcrChamp(s: string): string =
  for ch in s:
    let lc = if ch in {'A'..'Z'}: chr(ord(ch) + 32) else: ch
    case lc
    of 'a'..'z': result.add(lc)
    of '0': result.add('o')
    of '1': result.add('i')
    of '3': result.add('e')
    of '5': result.add('s')
    else: discard

proc matchChampionName*(rawText: string, knownChamps: openArray[string]): tuple[matched: bool, name: string, distance: int] =
  let query = normOcrChamp(rawText)
  if query.len < 3:
    return (false, "", 999)
  var bestName = ""
  var bestDist = 999
  for champ in knownChamps:
    let target = normOcrChamp(champ)
    if target.len == 0: continue
    if query == target:
      return (true, champ, 0)
    let d = levenshtein(query, target)
    if d < bestDist:
      bestDist = d
      bestName = champ
  let maxAllowed = if query.len <= 3: 1 else: 2
  if bestDist <= maxAllowed and abs(query.len - normOcrChamp(bestName).len) <= 2:
    return (true, bestName, bestDist)
  (false, "", bestDist)

proc normDigitChars(raw: string): string =
  for ch in raw:
    case ch
    of '0'..'9': result.add(ch)
    of 'O', 'o', 'D': result.add('0')
    of 'I', 'l', '|': result.add('1')
    of 'S', 's': result.add('5')
    else: discard

proc parseStageFromOcr*(raw: string): tuple[ok: bool, stage: string] =
  var cleaned = ""
  for ch in raw:
    case ch
    of '0'..'9': cleaned.add(ch)
    of 'O', 'o': cleaned.add('0')
    of 'I', 'l': cleaned.add('1')
    of 'S', 's': cleaned.add('5')
    of '-', '_', '.', ':': cleaned.add('-')
    else: discard
  for i in 0 ..< cleaned.len:
    if cleaned[i] in {'1'..'8'} and i + 2 < cleaned.len and cleaned[i + 1] == '-' and cleaned[i + 2] in {'1'..'7'}:
      return (true, cleaned[i] & "-" & cleaned[i + 2])
  (false, "")

proc extractPureIntTokens(raw: string): seq[int] =
  var i = 0
  while i < raw.len:
    if raw[i] in {'0'..'9'}:
      var j = i
      while j < raw.len and raw[j] in {'0'..'9'}:
        inc j
      if j - i <= 4:
        try:
          result.add(parseInt(raw[i ..< j]))
        except ValueError:
          discard
      i = j
    else:
      inc i

proc parseGoldFromOcr*(raw: string): tuple[ok: bool, gold: int] =
  if "-" in raw: return (false, 0)
  let pureNums = extractPureIntTokens(raw)
  if pureNums.len > 0:
    for v in pureNums:
      if v >= 0 and v <= 250: return (true, v)
    return (false, 0)
  let d = normDigitChars(raw)
  if d.len == 0 or d.len > 3: return (false, 0)
  try:
    let v = parseInt(d)
    if v >= 0 and v <= 250: return (true, v)
  except ValueError: discard
  (false, 0)

proc foldAccentsLower*(raw: string): string =
  ## Lowercases and folds PT-BR accents to ASCII (nivel with accent -> "nivel"),
  ## so prefix matching works on the real client text. Digits are untouched.
  var i = 0
  while i < raw.len:
    let b = uint8(raw[i])
    if b == 0xC3'u8 and i + 1 < raw.len:
      let b2 = uint8(raw[i + 1])
      let folded =
        case b2
        of 0xA0'u8..0xA5'u8, 0x80'u8..0x85'u8: 'a'  # a-grave..a-ring, both cases
        of 0xA8'u8..0xAB'u8, 0x88'u8..0x8B'u8: 'e'
        of 0xAC'u8..0xAF'u8, 0x8C'u8..0x8F'u8: 'i'
        of 0xB2'u8..0xB6'u8, 0x92'u8..0x96'u8: 'o'
        of 0xB9'u8..0xBC'u8, 0x99'u8..0x9C'u8: 'u'
        of 0xA7'u8, 0x87'u8: 'c'
        of 0xB1'u8, 0x91'u8: 'n'
        else: '\0'
      if folded != '\0':
        result.add(folded)
        i += 2
        continue
    if raw[i] in {'A'..'Z'}:
      result.add(chr(ord(raw[i]) + 32))
    else:
      result.add(raw[i])
    inc i

type NumToken = tuple[value: int, startIdx: int, endIdx: int, nextChar: char]

proc extractNumTokens(raw: string): seq[NumToken] =
  var i = 0
  while i < raw.len:
    if raw[i] in {'0'..'9'}:
      var j = i
      while j < raw.len and raw[j] in {'0'..'9'}:
        inc j
      if j - i <= 4:
        try:
          result.add((parseInt(raw[i ..< j]), i, j, if j < raw.len: raw[j] else: '\0'))
        except ValueError:
          discard
      i = j
    else:
      inc i

proc parseLevelFromOcr*(raw: string): tuple[ok: bool, level: int] =
  ## Accepts "Nv.3", "Nivel 5" (accented in client), "Nv. 8 2/10" and merged
  ## HUD lines like "3 0/6 75% 25% 0%" (XP fraction and odds are ignored).
  ## Fail-closed: an XP fraction alone, odds alone, or button text never parse.
  let folded = foldAccentsLower(raw).strip()
  for pref in ["nivel", "lvl", "nv", "lv"]:
    let pIdx = folded.find(pref)
    if pIdx >= 0:
      let tail = folded[pIdx + pref.len .. ^1]
      let nums = extractNumTokens(tail)
      if nums.len == 0:
        # OCR garbled the digit itself (e.g. "Nv.S"): single-char digit fold.
        let d = normDigitChars(tail)
        if d.len in 1..2:
          try:
            let v = parseInt(d)
            if v >= 1 and v <= 10:
              return (true, v)
          except ValueError: discard
        return (false, 0)
      let first = nums[0]
      if first.nextChar == '/' or first.nextChar == '%':
        return (false, 0)  # level digit missed; this is XP/odds, not level
      if first.value >= 1 and first.value <= 10:
        return (true, first.value)
      return (false, 0)

  if "exp" in folded or "comprar" in folded or "atualizar" in folded:
    return (false, 0)
  # Fallback (prefix cut off by capture): drop XP fractions (a/b) and odds (n%),
  # then require exactly one remaining number in 1..10.
  let nums = extractNumTokens(folded)
  var kept: seq[int] = @[]
  var k = 0
  while k < nums.len:
    let t = nums[k]
    if t.nextChar == '%':
      inc k
      continue
    if t.nextChar == '/' and k + 1 < nums.len:
      k += 2  # skip both sides of the XP fraction
      continue
    kept.add(t.value)
    inc k
  if kept.len == 1 and kept[0] >= 1 and kept[0] <= 10:
    return (true, kept[0])
  if nums.len == 0:
    let d = normDigitChars(folded)
    if d.len in 1..2:
      try:
        let v = parseInt(d)
        if v >= 1 and v <= 10:
          return (true, v)
      except ValueError: discard
  (false, 0)

proc parseHpFromOcr*(raw: string): tuple[ok: bool, hp: int] =
  ## Strict fallback: only an exact pure number line in 10..100.
  ## Single digits (badges/trait counts) and labelled/damage text are rejected;
  ## real HP below 10 is left to the Live Client API / manual state (tradeoff).
  let t = raw.strip()
  if t.len < 2 or t.len > 3:
    return (false, 0)
  for ch in t:
    if ch notin {'0'..'9'}:
      return (false, 0)
  try:
    let v = parseInt(t)
    if v >= 10 and v <= 100:
      return (true, v)
  except ValueError:
    discard
  (false, 0)

proc pickHpFromOcrLines*(hpLines: openArray[OcrLine]): tuple[ok: bool, hp: int] =
  ## Chooses the candidate whose line height is closest to the median height of
  ## all pure-number HP candidates (typical player-list row), instead of the
  ## tallest line, which used to grab other players' HP / damage numbers.
  var cands: seq[tuple[hp: int, h: float64]] = @[]
  for ln in hpLines:
    let parsed = parseHpFromOcr(ln.text)
    if parsed.ok:
      cands.add((parsed.hp, ln.h))
  if cands.len == 0:
    return (false, 0)
  var heights: seq[float64] = @[]
  for c in cands: heights.add(c.h)
  heights.sort()
  let mid = heights.len div 2
  let medianH = if heights.len mod 2 == 1: heights[mid]
                else: (heights[mid - 1] + heights[mid]) / 2.0
  var best = cands[0]
  var bestDist = abs(cands[0].h - medianH)
  for c in cands[1 .. ^1]:
    let d = abs(c.h - medianH)
    if d < bestDist:
      bestDist = d
      best = c
  (true, best.hp)

proc parseShopFromOcrLines*(shopLines: openArray[OcrLine], knownChamps: openArray[string]): seq[string] =
  var sorted = @shopLines
  sorted.sort(proc(a, b: OcrLine): int = cmp(a.x, b.x))
  var tokens: seq[string] = @[]
  for ln in sorted:
    for tok in ln.text.splitWhitespace():
      let t = tok.strip(chars = {',', '.', ':', ';', '!', '?', '[', ']', '(', ')'})
      if t.len >= 2: tokens.add(t)

  var i = 0
  while i < tokens.len and result.len < 5:
    if i + 1 < tokens.len:
      let pairMatch = matchChampionName(tokens[i] & " " & tokens[i + 1], knownChamps)
      if pairMatch.matched and pairMatch.distance <= 1:
        result.add(pairMatch.name)
        i += 2
        continue
    let singleMatch = matchChampionName(tokens[i], knownChamps)
    if singleMatch.matched:
      result.add(singleMatch.name)
    inc i

proc compositeShopXToClientXFrac*(compositeX: float, winW, winH: int32): float =
  ## Maps a composite-BMP x px inside the shop band back to a client-x fraction,
  ## inverting blitRegionToBand's fit (dst x=12, fitted width) for the shop region.
  let reg = computeHudRegions(winW, winH)[4]
  let fitted = fitBandRect(reg.w, reg.h, CompositeW - 24, BandH - 16)
  if winW <= 0 or fitted.w <= 0:
    return -1.0
  (float(reg.x) + (compositeX - 12.0) / float(fitted.w) * float(reg.w)) / float(winW)

proc parseShopSlotsFromOcrLines*(shopLines: openArray[OcrLine], knownChamps: openArray[string],
                                  winW, winH: int32): array[5, string] =
  ## Champion per shop card slot 0..4 using OCR word x positions, so empty cards
  ## stay empty instead of compacting the list. Falls back to sequential slots
  ## when the OCR output has no per-word boxes (legacy).
  var words: seq[OcrLine] = @[]
  for ln in shopLines:
    for w in ln.words:
      let t = w.text.strip(chars = {',', '.', ':', ';', '!', '?', '[', ']', '(', ')'})
      if t.len >= 2:
        words.add(OcrLine(text: t, x: w.x, y: w.y, w: w.w, h: w.h))
  if words.len == 0:
    let compact = parseShopFromOcrLines(shopLines, knownChamps)
    for i, name in compact:
      if i < 5:
        result[i] = name
    return result
  words.sort(proc(a, b: OcrLine): int = cmp(a.x, b.x))
  var i = 0
  while i < words.len:
    var matchedName = ""
    var consumed = 1
    if i + 1 < words.len:
      let pairMatch = matchChampionName(words[i].text & " " & words[i + 1].text, knownChamps)
      if pairMatch.matched and pairMatch.distance <= 1:
        matchedName = pairMatch.name
        consumed = 2
    if matchedName.len == 0:
      let singleMatch = matchChampionName(words[i].text, knownChamps)
      if singleMatch.matched:
        matchedName = singleMatch.name
    if matchedName.len > 0:
      let slot = shopSlotIndexForClientXFrac(compositeShopXToClientXFrac(words[i].x, winW, winH))
      if slot >= 0 and result[slot].len == 0:
        result[slot] = matchedName
    i += consumed

proc parseCompositeOcr*(lines: openArray[OcrLine], bandHeight: int32, knownChamps: openArray[string],
                        winW: int32 = 1280, winH: int32 = 720): ScreenReading =
  result.ocrOk = true
  var bandTexts: array[5, seq[string]]
  var hpLines: seq[OcrLine] = @[]
  var shopLines: seq[OcrLine] = @[]
  for ln in lines:
    result.rawLines.add(ln.text)
    let band = max(0, min(4, int(ln.y) div int(bandHeight)))
    bandTexts[band].add(ln.text)
    if band == 3:
      hpLines.add(ln)
    elif band == 4:
      shopLines.add(ln)

  for t in bandTexts[0]:
    let st = parseStageFromOcr(t)
    if st.ok:
      result.hasStage = true
      result.stage = st.stage
      break
  for t in bandTexts[1]:
    let gd = parseGoldFromOcr(t)
    if gd.ok:
      result.hasGold = true
      result.gold = gd.gold
      break
  for t in bandTexts[2]:
    let lv = parseLevelFromOcr(t)
    if lv.ok:
      result.hasLevel = true
      result.level = lv.level
      break
  let hpPick = pickHpFromOcrLines(hpLines)
  if hpPick.ok:
    result.hasHp = true
    result.hp = hpPick.hp
  result.shop = parseShopFromOcrLines(shopLines, knownChamps)
  result.shopSlots = parseShopSlotsFromOcrLines(shopLines, knownChamps, winW, winH)
  for slotName in result.shopSlots:
    if slotName.len > 0:
      result.hasShopSlots = true
      break

var gDeltaGate: DeltaGate
var gDeltaUltimaLeitura: ScreenReading
var gDeltaGeneration = 1'u64
var gDeltaKnown: seq[string]
var gDeltaPatch: string
var gDeltaSet: int64

proc invalidateScreenDelta*() =
  gDeltaGate.invalidar()
  gDeltaUltimaLeitura = ScreenReading()
  gDeltaKnown = @[]
  gDeltaPatch = ""
  gDeltaSet = 0
  if gDeltaGeneration == high(uint64): gDeltaGeneration = 1
  else: inc gDeltaGeneration

proc cacheableHudReading*(r: ScreenReading): bool =
  ## An incomplete or empty OCR must not suppress a retry.
  if not (r.ocrOk and not r.ocrSkipped and r.hasStage and r.hasGold and
          r.hasLevel and r.hasHp and r.hasShopSlots and r.rawLines.len in 1..256):
    return false
  var total = 0
  for line in r.rawLines:
    if line.len > 65536-total: return false
    total += line.len
  true

proc scanTftScreen*(dataset: Dataset, forceFresh = false): ScreenReading =
  ## Cache only exact complete pixels and use cached data for display only.
  if forceFresh: invalidateScreenDelta()
  var finished = false
  defer:
    if not finished: invalidateScreenDelta()
  let t0 = getMonoTime()
  defer:
    result.latencyMs = float64((getMonoTime() - t0).inMicroseconds) / 1000.0

  let win = findTftWindow()
  if not win.found:
    result.errMsg = "Janela do TFT nao encontrada (abra uma partida em Janela Sem Bordas)."
    return result

  result.windowFound = true
  result.windowTitle = win.title
  result.winW = win.width
  result.winH = win.height

  let tmpBmp = getTempDir() / fmt"tft_hud_scan_{getCurrentProcessId()}.bmp"
  defer:
    if fileExists(tmpBmp): removeFile(tmpBmp)

  let cap = captureCompositeHudBmpComAssinaturas(win, tmpBmp)
  if not cap.ok:
    result.errMsg = cap.errMsg
    return result
  result.captured = true

  let known = extractKnownChampions(dataset)
  if known != gDeltaKnown or dataset.patch != gDeltaPatch or dataset.setNumber != gDeltaSet:
    invalidateScreenDelta()
  var pid: DWORD
  discard GetWindowThreadProcessId(win.hwnd, addr pid)
  let identity = DeltaIdentity(windowId: uint64(cast[uint](win.hwnd)),
    processId: pid, generation: gDeltaGeneration, winW: win.width, winH: win.height)
  let decisao = gDeltaGate.decidir(cap.bandSignatures, identity)
  result.changedBands = decisao.faixasMudadas
  if decisao.pularOcr:
    result = gDeltaUltimaLeitura
    result.windowTitle = win.title
    result.winW = win.width
    result.winH = win.height
    result.ocrSkipped = true
    result.changedBands = 0
    finished = true
    return result

  let ocr = runWinRtOcrOnBmp(tmpBmp)
  if not ocr.ok:
    result.errMsg = ocr.errMsg
    return result

  let parsed = parseCompositeOcr(ocr.lines, cap.bandHeight, known, win.width, win.height)
  result.ocrOk = true
  result.hasStage = parsed.hasStage
  result.stage = parsed.stage
  result.hasGold = parsed.hasGold
  result.gold = parsed.gold
  result.hasLevel = parsed.hasLevel
  result.level = parsed.level
  result.hasHp = parsed.hasHp
  result.hp = parsed.hp
  result.shop = parsed.shop
  result.shopSlots = parsed.shopSlots
  result.hasShopSlots = parsed.hasShopSlots
  result.rawLines = parsed.rawLines
  if cacheableHudReading(result):
    gDeltaGate.registrarLeituraBoa(cap.bandSignatures, identity)
    if gDeltaGate.temCache:
      gDeltaUltimaLeitura = result
      gDeltaKnown = known
      gDeltaPatch = dataset.patch
      gDeltaSet = dataset.setNumber
  else:
    invalidateScreenDelta()
  finished = true

proc stageMajorOf*(stage: string): int =
  ## Major stage number ("2-2" -> 2); 0 when unparseable.
  let dash = stage.find('-')
  if dash <= 0: return 0
  try: parseInt(stage[0 ..< dash].strip())
  except ValueError: 0

proc maxPlausibleHpDrop*(stageMajor: int): int =
  ## Ceiling for HP lost between two readings (~4s apart, at most one combat
  ## round). Early rounds deal single-digit damage; late rounds can burst.
  ## 100 -> 30 at stage 2 (drop 70) is impossible and must be rejected.
  case stageMajor
  of 0, 1: 8
  of 2: 15
  of 3: 20
  of 4: 25
  of 5: 30
  else: 40

const SanityConfirmReadings* = 3
  ## Consistent implausible readings required before accepting the new value
  ## (covers opening the overlay mid-match with a fresh HP 100 base).

proc mergeScreenState*(base: PracticeInput, reading: ScreenReading,
                       sanity: var ScreenSanityState): tuple[merged: PracticeInput, updatedFields: int] =
  ## Fail-closed merge: preserves existing valid fields whenever OCR could not
  ## confidently read a region, and rejects implausible HP drops / gold-zero
  ## readings until repeated consistent readings confirm them.
  result.merged = base
  if reading.ocrSkipped: return # cached display is not a new observation
  let isStageOneReset = reading.hasStage and reading.stage.startsWith("1-")
  if isStageOneReset:
    sanity = ScreenSanityState(pendingHp: -1)
  if reading.hasStage:
    result.merged.stage = reading.stage
    inc result.updatedFields
  if reading.hasGold:
    if reading.gold > 0 or base.gold <= 0 or isStageOneReset:
      result.merged.gold = reading.gold
      sanity.pendingGoldZeroCount = 0
      inc result.updatedFields
    elif reading.hasLevel and reading.level > base.level:
      # Level rose in the same reading: gold was really spent on XP.
      result.merged.gold = 0
      sanity.pendingGoldZeroCount = 0
      inc result.updatedFields
    else:
      # A lone "0" is usually a failed gold-band read, not real zero after
      # buying/rolling; keep known gold until zero repeats consistently.
      inc sanity.pendingGoldZeroCount
      if sanity.pendingGoldZeroCount >= SanityConfirmReadings:
        result.merged.gold = 0
        sanity.pendingGoldZeroCount = 0
        inc result.updatedFields
  if reading.hasLevel:
    if reading.level >= base.level or isStageOneReset or base.level <= 1:
      result.merged.level = reading.level
      inc result.updatedFields
  if reading.hasHp:
    let stageMajor = stageMajorOf(if reading.hasStage: reading.stage else: base.stage)
    if isStageOneReset or base.hp <= 0:
      result.merged.hp = reading.hp
      sanity.pendingHp = -1
      sanity.pendingHpCount = 0
      inc result.updatedFields
    elif reading.hp >= base.hp:
      # Rise stays capped (healing augments exist, +70 does not).
      if reading.hp <= base.hp + 15:
        result.merged.hp = reading.hp
        sanity.pendingHp = -1
        sanity.pendingHpCount = 0
        inc result.updatedFields
    elif base.hp - reading.hp <= maxPlausibleHpDrop(stageMajor):
      result.merged.hp = reading.hp
      sanity.pendingHp = -1
      sanity.pendingHpCount = 0
      inc result.updatedFields
    else:
      # Implausible drop: likely another player's HP from the list region.
      # Keep known HP; accept only after consistent repeats near the value.
      if sanity.pendingHp >= 0 and abs(reading.hp - sanity.pendingHp) <= 3:
        inc sanity.pendingHpCount
        sanity.pendingHp = reading.hp
      else:
        sanity.pendingHp = reading.hp
        sanity.pendingHpCount = 1
      if sanity.pendingHpCount >= SanityConfirmReadings:
        result.merged.hp = reading.hp
        sanity.pendingHp = -1
        sanity.pendingHpCount = 0
        inc result.updatedFields
  if reading.hasShopSlots:
    var slotShop: seq[string] = @[]
    for slotName in reading.shopSlots:
      if slotName.len > 0:
        slotShop.add(slotName)
    if slotShop.len > 0:
      result.merged.shop = slotShop
      inc result.updatedFields
  elif reading.shop.len > 0:
    result.merged.shop = reading.shop
    inc result.updatedFields

proc mergeScreenState*(base: PracticeInput, reading: ScreenReading): tuple[merged: PracticeInput, updatedFields: int] =
  ## Stateless convenience wrapper (single reading, no confirmation memory).
  var sanity = ScreenSanityState(pendingHp: -1)
  mergeScreenState(base, reading, sanity)

proc parseExtendedCompositeOcr*(lines: openArray[OcrLine], bandHeight: int32): ExtendedOcrBands =
  ## Routes WinRT OCR lines across the 5 extended bands (left traits, scout banner, 3 augment cards).
  let bh = max(1, int(bandHeight))
  for ln in lines:
    result.rawLines.add(ln.text)
    let band = max(0, min(4, int(ln.y) div bh))
    case band
    of 0:
      result.traitLines.add(ln.text)
      result.traitOcrLines.add(ln)
    of 1: result.scoutHeaderLines.add(ln.text)
    of 2: result.augCardLines[0].add(ln.text)
    of 3: result.augCardLines[1].add(ln.text)
    of 4: result.augCardLines[2].add(ln.text)
    else: discard

proc parseScoutTargetName*(headerLines: openArray[string], knownLobbyNames: openArray[string],
                           selfName: string): tuple[isEnemy: bool, ownerName: string] =
  ## Identifies whether the scout header reflects a manual enemy board scout or own board.
  let selfLow = selfName.strip().toLowerAscii()
  for raw in headerLines:
    let t = raw.strip()
    let low = t.toLowerAscii()
    for pref in ["oponente:", "inimigo:", "scout:", "enemy:"]:
      let idx = low.find(pref)
      if idx >= 0:
        let candidate = t[idx + pref.len .. ^1].strip()
        if candidate.len >= 2:
          if selfLow.len > 0 and candidate.toLowerAscii() == selfLow:
            return (false, selfName)
          return (true, candidate)
    for kn in knownLobbyNames:
      let kTrim = kn.strip()
      if kTrim.len < 2: continue
      let kLow = kTrim.toLowerAscii()
      if selfLow.len > 0 and kLow == selfLow: continue
      if kLow in low:
        return (true, kTrim)
  (false, selfName)

proc scanTftExtended*(win: TftWindowRect): ExtendedScreenReading =
  ## Performs passive GDI capture + WinRT OCR on left traits sidebar, scout header, and 3 augment cards.
  let t0 = getMonoTime()
  defer:
    result.latencyMs = float64((getMonoTime() - t0).inMicroseconds) / 1000.0

  if not win.found:
    result.errMsg = "Janela do TFT nao encontrada (abra uma partida em Janela Sem Bordas)."
    return result
  result.windowFound = true

  let tmpBmp = getTempDir() / fmt"tft_ext_scan_{getCurrentProcessId()}.bmp"
  defer:
    if fileExists(tmpBmp): removeFile(tmpBmp)

  let cap = captureExtendedHudBmp(win, tmpBmp)
  if not cap.ok:
    result.errMsg = cap.errMsg
    return result
  result.captured = true

  let ocr = runWinRtOcrOnBmp(tmpBmp)
  if not ocr.ok:
    result.errMsg = ocr.errMsg
    return result
  result.ocrOk = true
  result.bands = parseExtendedCompositeOcr(ocr.lines, cap.bandHeight)

proc scanTftExtended*(): ExtendedScreenReading =
  let win = findTftWindow()
  scanTftExtended(win)
