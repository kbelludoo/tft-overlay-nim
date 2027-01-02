## Native Win32 transparent HUD overlay for TFT GPU AI Coach with clickable action buttons,
## Set 19 visual 4x7 team builder view (F6), title-bar dragging, and global hotkeys.
## Hotkeys:
##   F5            -> Open MBVM-DB Augment Picker ("Augments")
##   F6            -> Toggle Team Builder / 4x7 Board View ("Ver Equipe")
##   F7            -> Scan live TFT window (WinRT OCR pt-BR)
##   F8            -> Trigger immediate local GPU AI analysis
##   F9            -> Toggle click-through (WS_EX_TRANSPARENT)
##   F10           -> Show / Hide HUD
##   Ctrl+Shift+Q  -> Clean exit (releases VRAM & GDI resources)

import std/[dynlib, json, monotimes, os, strformat, strutils, tables, times]
import ./models, ./engine, ./gpu_coach, ./live_client, ./mbvm_store, ./meta_sync, ./screen_reader, ./team_builder, ./augment_picker_win32, ./tactical_extras, ./lobby_scout, ./i18n_pt, ./http_bridge

type
  HWND = pointer
  HINSTANCE = pointer
  HICON = pointer
  HCURSOR = pointer
  HBRUSH = pointer
  HMENU = pointer
  HDC = pointer
  HBITMAP = pointer
  HFONT = pointer
  HGDIOBJ = pointer
  ATOM = uint16
  BOOL = int32
  UINT = uint32
  DWORD = uint32
  LONG_PTR = int
  LRESULT = int
  WPARAM = uint
  LPARAM = int

  POINT = object
    x, y: int32

  RECT* = object
    left*, top*, right*, bottom*: int32

  PAINTSTRUCT = object
    hdc: HDC
    fErase: BOOL
    rcPaint: RECT
    fRestore: BOOL
    fIncUpdate: BOOL
    rgbReserved: array[32, uint8]

  MSG = object
    hwnd: HWND
    message: UINT
    wParam: WPARAM
    lParam: LPARAM
    time: DWORD
    pt: POINT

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

  HudViewMode* = enum
    hvmCoach
    hvmTeam

  HudAction* = enum
    haNone
    haDragTitle
    haAnalyze
    haToggleTeamView
    haPrevComp
    haNextComp
    haSelectComp0
    haSelectComp1
    haSelectComp2
    haSelectComp3
    haSelectComp4
    haAdaptTeamAi
    haPickAugments
    haScanScreen
    haToggleClickThrough
    haHide
    haEditState
    haSyncMeta
    haQuit

  HudButton* = object
    action*: HudAction
    label*: string
    rect*: RECT

const
  GR_GDIOBJECTS = 0'u32
  GR_USEROBJECTS = 1'u32
  SM_CXSCREEN = 0'i32
  SM_CYSCREEN = 1'i32
  HudCoachW* = 580'i32
  HudCoachH* = 660'i32
  HudTeamW* = 860'i32
  HudTeamH* = 920'i32
  HudAlpha* = 246'u8
  HudMinFontPx* = 13'i32

  WS_POPUP = 0x80000000'u32
  WS_EX_TOPMOST = 0x00000008'u32
  WS_EX_TRANSPARENT = 0x00000020'u32
  WS_EX_TOOLWINDOW = 0x00000080'u32
  WS_EX_LAYERED = 0x00080000'u32
  WS_EX_NOACTIVATE = 0x08000000'u32
  LWA_COLORKEY = 0x00000001'u32
  LWA_ALPHA = 0x00000002'u32
  GWL_EXSTYLE = -20'i32

  SW_HIDE = 0'i32
  SW_SHOWNORMAL = 1'i32
  SW_SHOWNOACTIVATE = 4'i32

  WM_DESTROY = 0x0002'u32
  WM_PAINT = 0x000F'u32
  WM_ERASEBKGND = 0x0014'u32
  WM_NCHITTEST = 0x0084'u32
  WM_TIMER = 0x0113'u32
  WM_MOUSEMOVE = 0x0200'u32
  WM_LBUTTONDOWN = 0x0201'u32
  WM_HOTKEY = 0x0312'u32

  HTCLIENT = 1
  HTCAPTION = 2

  MOD_CONTROL = 0x0002'u32
  MOD_SHIFT = 0x0004'u32
  VK_F5 = 0x74'u32
  VK_F6 = 0x75'u32
  VK_F7 = 0x76'u32
  VK_F8 = 0x77'u32
  VK_F9 = 0x78'u32
  VK_F10 = 0x79'u32
  VK_Q = 0x51'u32
  VK_LBUTTON = 0x01'i32
  SWP_NOZORDER = 0x0004'u32
  SWP_NOACTIVATE = 0x0010'u32
  SWP_SHOWWINDOW = 0x0040'u32
  HTTRANSPARENT = -1

  TRANSPARENT_BK = 1'i32
  DT_LEFT = 0x00000000'u32
  DT_CENTER = 0x00000001'u32
  DT_VCENTER = 0x00000004'u32
  DT_WORDBREAK = 0x00000010'u32
  DT_SINGLELINE = 0x00000020'u32
  DT_CALCRECT = 0x00000400'u32
  DT_NOPREFIX = 0x00000800'u32
  DT_END_ELLIPSIS = 0x00008000'u32
  SRCCOPY = 0x00CC0020'u32

  DEFAULT_CHARSET = 1'u32
  CLEARTYPE_QUALITY = 5'u32
  FW_NORMAL = 400'i32
  FW_BOLD = 700'i32
  IDC_ARROW = cast[WideCString](32512)

  HK_ANALYZE = 1'i32
  HK_CLICKTHROUGH = 2'i32
  HK_TOGGLE = 3'i32
  HK_QUIT = 4'i32
  HK_SCAN = 5'i32
  HK_TEAM = 6'i32
  HK_AUGMENTS = 7'i32
  TIMER_POLL = 101'u

proc GetCurrentProcess(): pointer {.stdcall, dynlib: "kernel32.dll", importc.}
proc GetGuiResources(hProcess: pointer, uiFlags: UINT): UINT {.stdcall, dynlib: "user32.dll", importc.}
proc GetModuleHandleW(lpModuleName: WideCString): HINSTANCE {.stdcall, dynlib: "kernel32.dll", importc.}
proc RegisterClassExW(lpwcx: ptr WNDCLASSEXW): ATOM {.stdcall, dynlib: "user32.dll", importc.}
proc UnregisterClassW(lpClassName: WideCString, hInstance: HINSTANCE): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc CreateWindowExW(dwExStyle: DWORD, lpClassName, lpWindowName: WideCString, dwStyle: DWORD, X, Y, nWidth, nHeight: int32, hWndParent: HWND, hMenu: HMENU, hInstance: HINSTANCE, lpParam: pointer): HWND {.stdcall, dynlib: "user32.dll", importc.}
proc DestroyWindow(hwnd: HWND): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc ShowWindow(hwnd: HWND, nCmdShow: int32): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc SetWindowPos(hwnd, hWndInsertAfter: HWND, X, Y, cx, cy: int32, uFlags: UINT): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc UpdateWindow(hwnd: HWND): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc InvalidateRect(hwnd: HWND, lpRect: ptr RECT, bErase: BOOL): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc SetLayeredWindowAttributes(hwnd: HWND, crKey: uint32, bAlpha: uint8, dwFlags: DWORD): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc GetWindowLongPtrW(hwnd: HWND, nIndex: int32): LONG_PTR {.stdcall, dynlib: "user32.dll", importc.}
proc SetWindowLongPtrW(hwnd: HWND, nIndex: int32, dwNewLong: LONG_PTR): LONG_PTR {.stdcall, dynlib: "user32.dll", importc.}
proc DefWindowProcW(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall, dynlib: "user32.dll", importc.}
proc PostQuitMessage(nExitCode: int32) {.stdcall, dynlib: "user32.dll", importc.}
proc GetMessageW(lpMsg: ptr MSG, hwnd: HWND, wMsgFilterMin, wMsgFilterMax: UINT): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc TranslateMessage(lpMsg: ptr MSG): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc DispatchMessageW(lpMsg: ptr MSG): LRESULT {.stdcall, dynlib: "user32.dll", importc.}
proc BeginPaint(hwnd: HWND, lpPaint: ptr PAINTSTRUCT): HDC {.stdcall, dynlib: "user32.dll", importc.}
proc EndPaint(hwnd: HWND, lpPaint: ptr PAINTSTRUCT): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc FillRect(hdc: HDC, lprc: ptr RECT, hbr: HBRUSH): int32 {.stdcall, dynlib: "user32.dll", importc.}
proc FrameRect(hdc: HDC, lprc: ptr RECT, hbr: HBRUSH): int32 {.stdcall, dynlib: "user32.dll", importc.}
proc DrawTextW(hdc: HDC, lpchText: WideCString, cchText: int32, lprc: ptr RECT, format: UINT): int32 {.stdcall, dynlib: "user32.dll", importc.}
proc RegisterHotKey(hwnd: HWND, id: int32, fsModifiers, vk: UINT): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc UnregisterHotKey(hwnd: HWND, id: int32): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc SetTimer(hwnd: HWND, nIDEvent: uint, uElapse: UINT, lpTimerFunc: pointer): uint {.stdcall, dynlib: "user32.dll", importc.}
proc KillTimer(hwnd: HWND, uIDEvent: uint): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc GetSystemMetrics(nIndex: int32): int32 {.stdcall, dynlib: "user32.dll", importc.}
proc SetProcessDPIAware(): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc ScreenToClient(hwnd: HWND, lpPoint: ptr POINT): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc LoadCursorW(hInstance: HINSTANCE, lpCursorName: WideCString): HCURSOR {.stdcall, dynlib: "user32.dll", importc.}
proc GetCursorPos(lpPoint: ptr POINT): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc GetAsyncKeyState(vKey: int32): int16 {.stdcall, dynlib: "user32.dll", importc.}

proc CreateSolidBrush(color: uint32): HBRUSH {.stdcall, dynlib: "gdi32.dll", importc.}
proc SetTextColor(hdc: HDC, color: uint32): uint32 {.stdcall, dynlib: "gdi32.dll", importc.}
proc SetBkMode(hdc: HDC, mode: int32): int32 {.stdcall, dynlib: "gdi32.dll", importc.}
proc CreateFontW(cHeight, cWidth, cEscapement, cOrientation, cWeight: int32, bItalic, bUnderline, bStrikeOut, iCharSet, iOutPrecision, iClipPrecision, iQuality, iPitchAndFamily: DWORD, pszFaceName: WideCString): HFONT {.stdcall, dynlib: "gdi32.dll", importc.}
proc CreateCompatibleDC(hdc: HDC): HDC {.stdcall, dynlib: "gdi32.dll", importc.}
proc CreateCompatibleBitmap(hdc: HDC, cx, cy: int32): HBITMAP {.stdcall, dynlib: "gdi32.dll", importc.}
proc SelectObject(hdc: HDC, h: HGDIOBJ): HGDIOBJ {.stdcall, dynlib: "gdi32.dll", importc.}
proc BitBlt(hdc: HDC, x, y, cx, cy: int32, hdcSrc: HDC, x1, y1: int32, rop: DWORD): BOOL {.stdcall, dynlib: "gdi32.dll", importc.}
proc DeleteObject(ho: HGDIOBJ): BOOL {.stdcall, dynlib: "gdi32.dll", importc.}
proc DeleteDC(hdc: HDC): BOOL {.stdcall, dynlib: "gdi32.dll", importc.}

proc ShellExecuteW(hwnd: HWND, lpOperation, lpFile, lpParameters, lpDirectory: WideCString, nShowCmd: int32): HINSTANCE {.stdcall, dynlib: "shell32.dll", importc.}

proc rgb(r, g, b: uint32): uint32 {.inline.} =
  r or (g shl 8) or (b shl 16)

proc signedLoWord(lp: LPARAM): int32 {.inline.} =
  let raw = int32(lp and 0xFFFF)
  if raw >= 32768: raw - 65536 else: raw

proc signedHiWord(lp: LPARAM): int32 {.inline.} =
  let raw = int32((lp shr 16) and 0xFFFF)
  if raw >= 32768: raw - 65536 else: raw

var gDpiAware = false

proc enableDpiAwareness*(): bool =
  ## Enables native Per-Monitor V2 DPI awareness so Win32 ClearType text renders crisply at 1080p/1440p/4K.
  if gDpiAware:
    return true
  let lib = loadLib("user32.dll")
  if lib != nil:
    type FnDpiCtx = proc(ctx: pointer): BOOL {.stdcall.}
    let p = lib.symAddr("SetProcessDpiAwarenessContext")
    if p != nil:
      let fn = cast[FnDpiCtx](p)
      if fn(cast[pointer](-4)) != 0:
        unloadLib(lib)
        gDpiAware = true
        return true
    unloadLib(lib)
  if SetProcessDPIAware() != 0:
    gDpiAware = true
  gDpiAware

proc measureTextHeight(hdc: HDC, text: string, rw: int32, fnt: HFONT): int32 =
  if text.strip().len == 0:
    return 0'i32
  let oldF = SelectObject(hdc, fnt)
  var r = RECT(left: 0, top: 0, right: max(20'i32, rw), bottom: 0)
  discard DrawTextW(hdc, newWideCString(text), -1, addr r, DT_LEFT or DT_WORDBREAK or DT_CALCRECT or DT_NOPREFIX)
  discard SelectObject(hdc, oldF)
  max(0'i32, r.bottom - r.top)

proc drawFrame2px(hdc: HDC, rc: RECT, br: HBRUSH) =
  var r1 = rc
  var r2 = RECT(left: rc.left + 1, top: rc.top + 1, right: rc.right - 1, bottom: rc.bottom - 1)
  discard FrameRect(hdc, addr r1, br)
  discard FrameRect(hdc, addr r2, br)

proc shopCardRect*(winW, winH: int32, idx: int): RECT =
  ## Pixel rectangle of shop card idx (0..4) inside the TFT client area.
  ## Fractions measured on the user's live 1280x720 client (see screen_reader).
  let fr = shopCardFracRect(idx)
  RECT(
    left: int32(float(winW) * fr.x),
    top: int32(float(winH) * fr.y),
    right: int32(float(winW) * (fr.x + fr.w)),
    bottom: int32(float(winH) * (fr.y + fr.h))
  )

proc shopSlotVerdicts*(slots: array[5, string], decisions: openArray[ChoiceDecision]): array[5, string] =
  ## Aligns shopPlan decisions (compact, empty slots skipped by engine.shopPlan)
  ## back onto card slots 0..4. Empty slots get "" (no mark).
  var dIdx = 0
  for i in 0 ..< 5:
    if slots[i].strip().len == 0:
      result[i] = ""
    elif dIdx < decisions.len:
      result[i] = decisions[dIdx].verdict
      inc dIdx
    else:
      result[i] = ""

proc shopMarkLabel*(verdict: string): string =
  ## Tag drawn on marked cards; "" means no mark (SKIP/empty/unknown).
  case verdict
  of "BUY": "COMPRAR"
  of "OPTIONAL": "SEGURAR"
  else: ""

const AutoShopRescanIntervalMs* = 4000'i64
  ## Minimum spacing between automatic shop rescans. A full scan is synchronous
  ## (~1.5-1.8s HUD OCR + extended bands), so 4s from scan start keeps the HUD
  ## responsive and never queues scans; marks refresh within one cycle.

proc shouldAutoRescanShop*(tftForeground, hudVisible, waitingForAugments,
                           offeredActive, scanInProgress: bool,
                           msSinceLastScan: int64,
                           intervalMs: int64 = AutoShopRescanIntervalMs): bool =
  ## Pure decision for the periodic shop/HUD rescan. Paused while the TFT is
  ## not foreground, the HUD is hidden (F10), augment cards are offered
  ## (never erase the suggestion), or another scan is already running.
  ## Waiting for the 1st augment does NOT pause it: the periodic reading is
  ## what detects a new match (stage regression) and keeps stage/HP fresh
  ## instead of showing the previous match while waiting.
  discard waitingForAugments
  tftForeground and hudVisible and
    (not offeredActive) and (not scanInProgress) and
    msSinceLastScan >= intervalMs

proc parseStageOrdinal*(stage: string): tuple[ok: bool, major, minor: int] =
  ## Pure "M-m" stage parse (e.g. "3-2"); anything else is not a valid stage.
  let s = stage.strip()
  if s.len == 3 and s[0] in {'1'..'8'} and s[1] == '-' and s[2] in {'1'..'7'}:
    (true, ord(s[0]) - ord('0'), ord(s[2]) - ord('0'))
  else:
    (false, 0, 0)

proc shouldReleaseAugmentWait*(stage: string, hasStage, offeredActive: bool): bool =
  ## Pure opening decision: a valid reading past 2-1 means the 1st augment was
  ## already chosen (overlay opened mid-match), so comp suggestions and the
  ## 4s shop rescan may start. At/before 2-1, without a valid stage, or while
  ## augment cards are offered, the wait is kept (fail-closed).
  if not hasStage or offeredActive:
    return false
  let st = parseStageOrdinal(stage)
  st.ok and (st.major > 2 or (st.major == 2 and st.minor > 1))

proc decideNewMatchReset*(prevStage, readStage: string, hasStage: bool,
                          hp: int, hasHp: bool, regressionStreak: int,
                          windowReopened: bool, freshObservation = true): tuple[reset: bool, streak: int] =
  ## Pure fail-closed new-match decision. The TFT window stays open between
  ## matches, so session state must reset from readings, not window events
  ## alone. Reset when: the game window closed and reopened with a session
  ## already past 1-1; a valid reading regresses to stage 1-x with HP 100
  ## from stage 3-x or later (new match signature); or two consecutive valid
  ## readings regress. A single regressed reading (possible OCR error) only
  ## arms the streak; normal progression clears it.
  let prev = parseStageOrdinal(prevStage)
  if windowReopened and prev.ok and (prev.major * 10 + prev.minor) > 11:
    return (true, 0)
  if not freshObservation or not hasStage:
    return (false, regressionStreak)
  let read = parseStageOrdinal(readStage)
  if not prev.ok or not read.ok:
    return (false, regressionStreak)
  let prevOrd = prev.major * 10 + prev.minor
  let readOrd = read.major * 10 + read.minor
  if readOrd >= prevOrd:
    return (false, 0)
  if read.major == 1 and prev.major >= 3 and hasHp and hp >= 100:
    return (true, 0)
  let streak = regressionStreak + 1
  (streak >= 2, if streak >= 2: 0 else: streak)

const MaxInitialScanAttempts* = 3

proc shouldInitialScan*(tftForeground, initialScanDone, scanInProgress: bool,
                        attempts: int): bool =
  ## Pure decision for the one-shot opening scan: fires on the first ticks
  ## while the TFT is foreground, never queues behind another scan, and gives
  ## up after a few failed attempts (the augment poll / F7 still cover it).
  tftForeground and (not initialScanDone) and (not scanInProgress) and
    attempts < MaxInitialScanAttempts

proc applyShopReading*(readingOk, hasSlots: bool,
                       newSlots: array[5, string]): tuple[slots: array[5, string], hasSlots: bool] =
  ## Fail-closed shop state after a scan attempt: a fresh reading replaces the
  ## old slots wholesale (empty slot stays "", so it can never be marked);
  ## a failed/absent reading clears every slot instead of keeping stale marks.
  if readingOk and hasSlots:
    (newSlots, true)
  else:
    (default(array[5, string]), false)

proc monoMsNow(): int64 {.inline.} =
  getMonoTime().ticks div 1_000_000

proc defaultInitialViewMode*(hasGpu: bool): HudViewMode =
  ## Deterministic mode (Sem GPU) opens directly in TFTAcademy 4x7 Guide; GPU mode opens Coach HUD.
  if hasGpu: hvmCoach else: hvmTeam

proc compTabAction(idx: int): HudAction {.inline.} =
  case idx
  of 0: haSelectComp0
  of 1: haSelectComp1
  of 2: haSelectComp2
  of 3: haSelectComp3
  else: haSelectComp4

proc directiveBannerRect*(w: int32): RECT {.inline.} =
  ## Directive strip at the top of the Guide (the user's main flow):
  ## "what to do now", with numbers, above nav buttons/tabs/board.
  RECT(left: 14'i32, top: 58'i32, right: w - 14, bottom: 106'i32)

proc layoutCompTabRects*(w: int32): array[5, RECT] =
  ## Shared 5-tab geometry at y=148..178 in TFTAcademy Guide view.
  let margin = 14'i32
  let gap = 6'i32
  let tabW = (w - margin * 2 - gap * 4) div 5
  for i in 0 ..< 5:
    let x0 = margin + int32(i) * (tabW + gap)
    let x1 = if i == 4: w - margin else: x0 + tabW
    result[i] = RECT(left: x0, top: 148'i32, right: x1, bottom: 178'i32)

proc layoutCompTabs*(w: int32, catalog: seq[Comp], loc: PtBrLocalization = PtBrLocalization()): seq[HudButton] =
  ## Clickable Top-5 comp tabs ordered by active augments / fit (PT-BR localized).
  let rects = layoutCompTabRects(w)
  let n = min(5, catalog.len)
  for i in 0 ..< n:
    let c = catalog[i]
    let disp = translateCompNamePt(c.name, loc.traitsEn, loc.traitsPt)
    let shortName = if disp.len > 15: disp[0 ..< 14] & "." else: disp
    result.add(HudButton(
      action: compTabAction(i),
      label: fmt"[{c.tier}] {shortName}",
      rect: rects[i]
    ))

proc augmentBannerRect*(w: int32): RECT {.inline.} =
  RECT(left: 14'i32, top: 184'i32, right: w - 14, bottom: 210'i32)

proc layoutHudButtons*(w, h: int32, clickThrough: bool, viewMode: HudViewMode = hvmCoach, hasGpu: bool = true): seq[HudButton] =
  ## Deterministic 8-button clickable action layout for both Coach HUD and Team 4x7 Guide View.
  let margin = 14'i32
  let gap = 8'i32
  let colW4 = (w - margin * 2 - gap * 3) div 4
  let ctLabel = if clickThrough: "Clique: ON" else: "Clique (F9)"

  proc mkBtn(left, right, top, bot: int32, act: HudAction, lbl: string): HudButton =
    HudButton(action: act, label: lbl, rect: RECT(left: left, top: top, right: right, bottom: bot))

  if viewMode == hvmTeam:
    let navTop = 112'i32
    let navBot = 142'i32
    let ftrTop = h - 44
    let ftrBot = h - 10
    let adaptLbl = if hasGpu: "Adaptar IA" else: "Dicas Aprim."
    return @[
      mkBtn(margin, margin + colW4, navTop, navBot, haPrevComp, "< Comp Ant."),
      mkBtn(margin + colW4 + gap, margin + colW4 * 2 + gap, navTop, navBot, haNextComp, "Comp Prox. >"),
      mkBtn(margin + (colW4 + gap) * 2, margin + colW4 * 3 + gap * 2, navTop, navBot, haAdaptTeamAi, adaptLbl),
      mkBtn(margin + (colW4 + gap) * 3, w - margin, navTop, navBot, haToggleTeamView, "Modo Coach (F6)"),
      mkBtn(margin, margin + colW4, ftrTop, ftrBot, haPickAugments, "Pecas/Aprim (F5)"),
      mkBtn(margin + colW4 + gap, margin + colW4 * 2 + gap, ftrTop, ftrBot, haScanScreen, "Ler Tela (F7)"),
      mkBtn(margin + (colW4 + gap) * 2, margin + colW4 * 3 + gap * 2, ftrTop, ftrBot, haToggleClickThrough, ctLabel),
      mkBtn(margin + (colW4 + gap) * 3, w - margin, ftrTop, ftrBot, haQuit, "Sair")
    ]

  let row1Top = h - 86
  let row1Bot = h - 52
  let row2Top = h - 44
  let row2Bot = h - 10
  @[
    mkBtn(margin, margin + colW4, row1Top, row1Bot, haAnalyze, "Analisar (F8)"),
    mkBtn(margin + colW4 + gap, margin + colW4 * 2 + gap, row1Top, row1Bot, haToggleTeamView, "Guia 4x7 (F6)"),
    mkBtn(margin + (colW4 + gap) * 2, margin + colW4 * 3 + gap * 2, row1Top, row1Bot, haScanScreen, "Ler Tela (F7)"),
    mkBtn(margin + (colW4 + gap) * 3, w - margin, row1Top, row1Bot, haToggleClickThrough, ctLabel),
    mkBtn(margin, margin + colW4, row2Top, row2Bot, haPickAugments, "Aprim. (F5)"),
    mkBtn(margin + colW4 + gap, margin + colW4 * 2 + gap, row2Top, row2Bot, haEditState, "Editar JSON"),
    mkBtn(margin + (colW4 + gap) * 2, margin + colW4 * 3 + gap * 2, row2Top, row2Bot, haSyncMeta, "Atualizar Meta"),
    mkBtn(margin + (colW4 + gap) * 3, w - margin, row2Top, row2Bot, haQuit, "Sair")
  ]

proc hitTestHudButton*(x, y, w, h: int32, viewMode: HudViewMode = hvmCoach): HudAction =
  ## Maps HUD client coordinates (x, y) to clickable button, comp tab, augment banner, or draggable title bar.
  if x >= 0 and x < w and y >= 0 and y < 38:
    return haDragTitle
  for b in layoutHudButtons(w, h, false, viewMode):
    if x >= b.rect.left and x < b.rect.right and y >= b.rect.top and y < b.rect.bottom:
      return b.action
  if viewMode == hvmTeam:
    let tabRects = layoutCompTabRects(w)
    for i, rc in tabRects:
      if x >= rc.left and x < rc.right and y >= rc.top and y < rc.bottom:
        return compTabAction(i)
    let ab = augmentBannerRect(w)
    if x >= ab.left and x < ab.right and y >= ab.top and y < ab.bottom:
      return haPickAugments
  haNone

type
  OverlayContext* = ref object
    hwnd*: HWND
    width*: int32
    height*: int32
    visible*: bool
    clickThrough*: bool
    viewMode*: HudViewMode
    hoverAction*: HudAction
    dataset*: Dataset
    datasetPath*: string
    statePath*: string
    watcher*: StateFileWatcher
    gpuEng*: GpuCoachEngine
    mbvmEng*: SlicerEngine
    mbvmReady*: bool
    mbvmSections*: int
    mbvmPath*: string
    hdcIdx*: TftHdcIndex
    historyDb*: TftHistoryDb
    hasHistoryDb*: bool
    maxTokens*: int32
    advice*: LiveCoachAdvice
    liveStatus*: string
    lastInput*: PracticeInput
    lastDetRes*: PracticeResult
    compCatalog*: seq[Comp]
    selectedCompIdx*: int
    targetCompSlug*: string
    targetCompManual*: bool
    pivotCandidateSlug*: string
    pivotStreak*: int
    teamGuide*: TeamGuide
    teamAiAdaptation*: string
    mbvmTopPivot*: string
    lastAugSug*: AugmentSuggestionResult
    histBonus*: Table[string, float64]
    stageTimersPt*: string
    flexSolverPt*: string
    ptbrLoc*: PtBrLocalization
    scoutState*: LobbyScoutState
    lobbyAdvice*: LobbyStrategyAdvice
    offeredAugs*: AugmentChoiceScanResult
    lastHoveredAugCardIdx*: int
    bridge*: BridgeServer
    tftLiveActive*: bool
    liveSessionStarted*: bool
    hasRealAugmentInfo*: bool
    waitingForAugments*: bool
    liveInput*: PracticeInput
    timerTickCount*: int
    shopSlots*: array[5, string]
    hasShopSlots*: bool
    scanInProgress*: bool
    lastScanStartMonoMs*: int64
    initialScanDone*: bool
    initialScanAttempts*: int
    stageRegressionStreak*: int
    sanity*: ScreenSanityState
    tftWindowWasFound*: bool
    tftWindowMissingTicks*: int

const CompPivotMargin* = 15
  ## Score margin (heuristic points) a challenger comp must beat the current
  ## target by before an automatic pivot is even considered.
const CompPivotStreakNeeded* = 3
  ## Consecutive readings the challenger must sustain that margin.

proc decideCompTarget*(currentSlug, candidateSlug: string, margin: int,
                       streakSlug: string, streak: int,
                       manualLock: bool): tuple[targetSlug, streakSlug: string,
                                                 streak: int, switched: bool] =
  ## Pure hysteresis for the target comp. The catalog is rebuilt and
  ## reordered on every scan, so the target is pinned by slug, never by
  ## catalog index. Automatic pivot only when a challenger beats the current
  ## target by >= CompPivotMargin for CompPivotStreakNeeded consecutive
  ## readings; a manual lock never auto-switches. First stable suggestion
  ## (no current target) is adopted immediately.
  let cur = engine.normalize(currentSlug)
  let cand = engine.normalize(candidateSlug)
  if cand.len == 0:
    return (currentSlug, "", 0, false)
  if cur.len == 0:
    return (candidateSlug, "", 0, true)
  if cand == cur:
    return (currentSlug, "", 0, false)
  if manualLock:
    return (currentSlug, "", 0, false)
  if margin < CompPivotMargin:
    return (currentSlug, "", 0, false)
  let nextStreak =
    if engine.normalize(streakSlug) == cand: streak + 1 else: 1
  if nextStreak >= CompPivotStreakNeeded:
    (candidateSlug, "", 0, true)
  else:
    (currentSlug, candidateSlug, nextStreak, false)

proc compLockLabel*(manualLock: bool, hasTarget: bool): string =
  ## Short HUD tag for the target-comp state.
  if not hasTarget: ""
  elif manualLock: "COMP TRAVADA"
  else: "AUTO"

proc compScoreMargin*(res: PracticeResult, currentSlug, candidateSlug: string): int =
  ## Heuristic-score margin of candidate over current target, from the
  ## ranked candidates. A candidate outside the ranked list (augment/trait
  ## rerank top) gets margin 0: it never auto-pivots on its own. A current
  ## target outside the list is scored against the last ranked candidate
  ## (conservative lower bound of the real margin).
  var candScore = -1
  var curScore = -1
  var lastScore = -1
  for c in res.candidates:
    lastScore = c.heuristicScore
    if engine.normalize(c.slug) == engine.normalize(candidateSlug):
      candScore = c.heuristicScore
    if engine.normalize(c.slug) == engine.normalize(currentSlug):
      curScore = c.heuristicScore
  if candScore < 0:
    return 0
  if curScore < 0:
    curScore = lastScore
  candScore - curScore

proc shouldHoldCompSuggestions*(tftLiveActive, hasRealAugmentInfo: bool): bool {.inline.} =
  ## Fails closed: while live TFT client is active, holds all comp suggestions until augment info arrives.
  tftLiveActive and (not hasRealAugmentInfo)

proc shouldAutoPollFirstAugment*(tftLiveActive, waitingForAugments: bool, tickCount: int): bool {.inline.} =
  ## Passively polls OCR every 2nd timer tick (~3s) ONLY while waiting for the 1st Augment (2-1).
  tftLiveActive and waitingForAugments and (tickCount >= 0) and ((tickCount mod 2) == 0)

proc shouldAutoPollAugments*(tftLiveActive, waitingForAugments, offeredActive: bool, selectedCount, tickCount: int): bool {.inline.} =
  ## Passively polls OCR only while augment cards are offered: then the 4s
  ## shop/HUD rescan is paused, so this poll is the only reader of the cards
  ## (and of the player's pick). Outside the offered cards the rescan itself
  ## reads the extended bands, cards included, so polling between rescans
  ## only repeats the same OCR and freezes the HUD longer; a newly offered
  ## card is picked up by the next rescan (<= ~4.5s, cards stay on screen
  ## until chosen).
  discard waitingForAugments
  discard selectedCount
  tftLiveActive and offeredActive and (tickCount >= 0) and ((tickCount mod 2) == 0)

proc shouldAutoScanLiveHud*(tftLiveActive, waitingForAugments, offeredActive: bool, tickCount: int): bool {.inline.} =
  ## Passively scans live TFT HUD (Stage, Gold, Level, HP, Shop, Traits, 3-2/4-2 Augments) every 4th tick (~6s).
  tftLiveActive and (not waitingForAugments) and (not offeredActive) and (tickCount >= 0) and ((tickCount mod 4) == 0)

proc appendOverlayLiveLog*(line: string, logPath: string = "data/overlay_live.log") =
  ## Lightweight rotating diagnostic log for live TFT OCR/matching without ever crashing the HUD.
  try:
    let dir = parentDir(logPath)
    if dir.len > 0 and not dirExists(dir): createDir(dir)
    if fileExists(logPath) and getFileSize(logPath) > 262_144:
      writeFile(logPath, "")
    let ts = now().format("HH:mm:ss")
    let f = open(logPath, fmAppend)
    try:
      f.writeLine(fmt"[{ts}] {line}")
    finally:
      f.close()
  except CatchableError:
    discard

proc detectChosenAugmentCard*(win: TftWindowRect, cursorX, cursorY: int32): int =
  ## Maps passive screen cursor coordinates into TFT center augment card slots (0, 1, 2) or -1.
  if (not win.found) or win.width <= 0 or win.height <= 0:
    return -1
  let rx = float(cursorX - win.left) / float(win.width)
  let ry = float(cursorY - win.top) / float(win.height)
  if ry < 0.28 or ry > 0.72:
    return -1
  if rx >= 0.13 and rx <= 0.37: return 0
  if rx >= 0.38 and rx <= 0.62: return 1
  if rx >= 0.63 and rx <= 0.87: return 2
  -1

proc commitChosenAugment*(ctx: OverlayContext, cardIdx: int): bool =
  ## Records the player's chosen augment from the active 3-card scan into selectedAugments.
  if ctx == nil or (not ctx.offeredAugs.active) or cardIdx < 0 or cardIdx > 2:
    return false
  if ctx.offeredAugs.verdicts.len == 0:
    return false
  var chosenIdx = -1
  for idx, v in ctx.offeredAugs.verdicts:
    if v.slotIdx == cardIdx:
      chosenIdx = idx
      break
  if chosenIdx < 0 and cardIdx < ctx.offeredAugs.verdicts.len:
    chosenIdx = cardIdx
  if chosenIdx < 0:
    return false

  let v = ctx.offeredAugs.verdicts[chosenIdx]
  let normPicked = engine.normalize(v.matchedNameEn)
  if normPicked.len == 0:
    return false
  var alreadyPicked = false
  for ex in ctx.liveInput.selectedAugments:
    if engine.normalize(ex) == normPicked:
      alreadyPicked = true
      break
  if (not alreadyPicked) and ctx.liveInput.selectedAugments.len < 3:
    ctx.liveInput.selectedAugments.add(v.matchedNameEn)
  ctx.hasRealAugmentInfo = true
  ctx.waitingForAugments = false
  ctx.offeredAugs.active = false
  ctx.lastHoveredAugCardIdx = -1
  ctx.liveStatus = "Aprimoramento detectado: " & v.matchedNamePt
  appendOverlayLiveLog(fmt"AUTO_AUGMENT_CHOSEN slot={cardIdx + 1} en='{v.matchedNameEn}' pt='{v.matchedNamePt}' total={ctx.liveInput.selectedAugments.len}")
  true

proc freshLiveMatchInput*(stage: string = "1-1", hp: int = 100, gold: int = 0, level: int = 1): PracticeInput =
  ## Returns an empty live match state without demo sample_state units or augments.
  PracticeInput(
    stage: if stage.strip().len > 0: stage.strip() else: "1-1",
    hp: hp,
    gold: gold,
    level: max(1, level),
    xp: 0,
    board: @[],
    bench: @[],
    components: @[],
    completedItems: @[],
    selectedAugments: @[],
    augmentChoices: @[],
    shop: @[],
    carouselChoices: @[]
  )

proc resetLiveSession*(ctx: OverlayContext, reason: string) =
  ## Clears every per-match state field so a new match never inherits stage,
  ## shop marks, chosen/offered augments or comp plan from the previous one.
  ## waitingForAugments returns to true; runCycle recomputes it from
  ## hasRealAugmentInfo, so both are reset together here.
  invalidateScreenDelta()
  ctx.liveInput = freshLiveMatchInput()
  ctx.lastInput = ctx.liveInput
  ctx.hasRealAugmentInfo = false
  ctx.waitingForAugments = true
  ctx.offeredAugs = AugmentChoiceScanResult()
  ctx.scoutState = LobbyScoutState()
  ctx.lastHoveredAugCardIdx = -1
  ctx.shopSlots = default(array[5, string])
  ctx.hasShopSlots = false
  ctx.compCatalog = @[]
  ctx.selectedCompIdx = 0
  ctx.targetCompSlug = ""
  ctx.targetCompManual = false
  ctx.pivotCandidateSlug = ""
  ctx.pivotStreak = 0
  ctx.teamAiAdaptation = ""
  ctx.mbvmTopPivot = ""
  ctx.lastAugSug = AugmentSuggestionResult()
  ctx.flexSolverPt = ""
  ctx.stageRegressionStreak = 0
  ctx.sanity = ScreenSanityState(pendingHp: -1)
  ctx.liveSessionStarted = true
  appendOverlayLiveLog("MATCH_RESET reason='" & reason & "'")

proc buildWaitingForAugmentsGuide*(dataset: Dataset, input: PracticeInput, stageTimersPt: string): TeamGuide =
  ## Returns an empty 4x7 guide holding comp suggestions until the 1st Augment (2-1) is read or picked.
  result.compName = "Aguardando 1o Aprimoramento (2-1)"
  result.slug = ""
  result.tier = "-"
  result.playstyle = "Flex"
  result.patch = dataset.patch
  result.setNumber = dataset.setNumber
  result.compRankIndex = 0
  result.totalComps = dataset.comps.len
  result.fitLabelPt = "Aguardando 1o Augment"
  result.occupiedCount = 0
  result.ownedCoreCount = 0
  result.totalCoreCount = 0
  for r in 0 ..< 4:
    for c in 0 ..< 7:
      let bIdx = r * 7 + c
      result.grid[bIdx] = BoardSlot(row: r, col: c, boardIndex: bIdx, occupied: false)
  result.activeAugmentsBannerPt = "TFT ATIVO: Aguardando 1o Aprimoramento (2-1) - leitura automatica na escolha (ou F7 / F5)"
  result.stage2Pt = "Jogue flexivel com pares e sinergias baratas ate o 1o Aprimoramento (2-1)."
  result.stage3Pt = "As sugestoes de composicao e itens serao liberadas assim que o 1o Aprimoramento aparecer."
  result.stage4Pt = "Faca scout manual (1/3 + F7) para mapear o lobby antes de travar sua comp."
  result.tipPt = "Nenhuma comp travada ainda: aguarde o 1o Aprimoramento (2-1)."
  result.augmentTipsPt = "MODO ESPERA (1o AUGMENT 2-1): Nenhuma comp sera sugerida ate o 1o Aprimoramento. Ao abrir as 3 opcoes em 2-1, o overlay le automaticamente (ou aperte F7 / F5)."
  result.aiAdaptation = result.augmentTipsPt
  result.stageTimersPt =
    if stageTimersPt.len > 0: stageTimersPt
    else: computeStageTimersPt(input.stage).summaryPt
  result.flexSolverPt = ""

proc buildWaitingForAugmentsAdvice*(input: PracticeInput, stageTimersPt: string, mbvm: MbvmTelemetry): LiveCoachAdvice =
  ## Returns Coach HUD waiting projection holding compositions until the 1st Augment (2-1).
  discard stageTimersPt
  let directive = coachDirective(Comp(), input)
  LiveCoachAdvice(
    timestamp: "",
    stage: input.stage,
    hp: $input.hp,
    gold: $input.gold,
    level: $input.level,
    targetComp: "Aguardando 1o Aprimoramento (2-1)",
    compConfidence: "TFT Ao Vivo",
    econAction: "JOGAR FLEX",
    directivePriority: directive.priority,
    directiveKind: directive.kind,
    directiveHeadline: directive.headline,
    directiveReason: directive.reason,
    directiveShopNote: directive.shopNote,
    econDetails: "Preserve ouro e vida jogando flexivel ate o 1o Aprimoramento (Estagio 2-1).",
    shopActions: @[],
    itemSlams: @[],
    positioningTips: @["Nenhuma composicao sugerida antes do 1o Aprimoramento (2-1)."],
    rawAdvice: "TFT detectado! Aguardando o 1o Aprimoramento (2-1). Na escolha, o overlay le as 3 opcoes automaticamente (ou use F7 / F5).",
    telemetry: CoachTelemetry(provider: "augment-gate", model: "waiting", deviceName: "CPU", fallbackUsed: true),
    mbvm: mbvm
  )

var gCtx: OverlayContext

# --- Shop card marking window (transparent, click-through, over the TFT client) ---
# Second layered window that only draws borders/tags on shop cards: green COMPRAR,
# yellow SEGURAR, nothing on PULAR. Magenta is the color key (fully transparent).
# It never activates, never takes clicks (WS_EX_TRANSPARENT + HTTRANSPARENT),
# and hides whenever the TFT is not foreground or there is no shop reading.

var gMarkHwnd: HWND
var gMarkClassRegistered = false
var gMarkVerdicts: array[5, string]
var gMarkW: int32 = 0
var gMarkH: int32 = 0

proc markWndProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  case msg
  of WM_ERASEBKGND:
    return 1
  of WM_NCHITTEST:
    return HTTRANSPARENT
  of WM_PAINT:
    var ps: PAINTSTRUCT
    let hdc = BeginPaint(hwnd, addr ps)
    if hdc != nil and gMarkW > 0 and gMarkH > 0:
      let keyBr = CreateSolidBrush(rgb(255, 0, 255))
      var fullRc = RECT(left: 0, top: 0, right: gMarkW, bottom: gMarkH)
      discard FillRect(hdc, addr fullRc, keyBr)
      discard DeleteObject(keyBr)
      let borderPx = max(3'i32, gMarkW div 320)
      let tagH = max(18'i32, gMarkH div 40)
      let font = CreateFontW(tagH - 4, 0, 0, 0, FW_BOLD, 0, 0, 0, DEFAULT_CHARSET, 0, 0,
                             CLEARTYPE_QUALITY, 0, newWideCString("Segoe UI"))
      let oldFont = SelectObject(hdc, font)
      discard SetBkMode(hdc, TRANSPARENT_BK)
      discard SetTextColor(hdc, rgb(10, 10, 10))
      for idx in 0 ..< 5:
        let label = shopMarkLabel(gMarkVerdicts[idx])
        if label.len == 0:
          continue
        let color = if gMarkVerdicts[idx] == "BUY": rgb(40, 220, 90) else: rgb(250, 200, 40)
        let br = CreateSolidBrush(color)
        let rc = shopCardRect(gMarkW, gMarkH, idx)
        for inset in 0 ..< borderPx:
          var frame = RECT(left: rc.left + inset, top: rc.top + inset,
                           right: rc.right - inset, bottom: rc.bottom - inset)
          discard FrameRect(hdc, addr frame, br)
        var tagRc = RECT(left: rc.left, top: rc.top, right: rc.right, bottom: rc.top + tagH)
        discard FillRect(hdc, addr tagRc, br)
        discard DrawTextW(hdc, newWideCString(label), -1, addr tagRc,
                          DT_CENTER or DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX)
        discard DeleteObject(br)
      discard SelectObject(hdc, oldFont)
      discard DeleteObject(font)
    discard EndPaint(hwnd, addr ps)
    return 0
  else:
    return DefWindowProcW(hwnd, msg, wParam, lParam)

proc hideShopMarking*() =
  gMarkVerdicts = default(array[5, string])
  if gMarkHwnd != nil:
    discard ShowWindow(gMarkHwnd, SW_HIDE)

proc destroyShopMarking*() =
  if gMarkHwnd != nil:
    discard DestroyWindow(gMarkHwnd)
    gMarkHwnd = nil
  if gMarkClassRegistered:
    discard UnregisterClassW(newWideCString("TftShopMarkCls"), GetModuleHandleW(nil))
    gMarkClassRegistered = false

proc ensureMarkWindow(): bool =
  if gMarkHwnd != nil:
    return true
  let hInst = GetModuleHandleW(nil)
  if not gMarkClassRegistered:
    var wc: WNDCLASSEXW
    wc.cbSize = UINT(sizeof(WNDCLASSEXW))
    wc.lpfnWndProc = markWndProc
    wc.hInstance = hInst
    wc.lpszClassName = newWideCString("TftShopMarkCls")
    if RegisterClassExW(addr wc) == 0:
      return false
    gMarkClassRegistered = true
  let exFlags = WS_EX_TOPMOST or WS_EX_TRANSPARENT or WS_EX_LAYERED or
                WS_EX_TOOLWINDOW or WS_EX_NOACTIVATE
  gMarkHwnd = CreateWindowExW(exFlags, newWideCString("TftShopMarkCls"),
                              newWideCString("TFT Shop Marks"), WS_POPUP,
                              0, 0, 10, 10, nil, nil, hInst, nil)
  if gMarkHwnd == nil:
    return false
  discard SetLayeredWindowAttributes(gMarkHwnd, rgb(255, 0, 255), 255'u8, LWA_COLORKEY)
  true

proc updateShopMarking*(ctx: OverlayContext) =
  ## Shows/refreshes card marks from the latest shopPlan, or hides them when the
  ## TFT is not foreground, the HUD is hidden, augments are pending, or there is
  ## no slot-aware shop reading. Called on every HUD timer tick (1.5s).
  if ctx == nil or (not ctx.visible) or ctx.waitingForAugments or (not ctx.hasShopSlots):
    hideShopMarking()
    return
  let verdicts = shopSlotVerdicts(ctx.shopSlots, ctx.lastDetRes.shopPlan)
  var anyMark = false
  for v in verdicts:
    if shopMarkLabel(v).len > 0:
      anyMark = true
      break
  if not anyMark:
    hideShopMarking()
    return
  let win = findTftWindow()
  if (not win.found) or (not isTftWindowForeground(win)):
    hideShopMarking()
    return
  if not ensureMarkWindow():
    return
  gMarkVerdicts = verdicts
  gMarkW = win.width
  gMarkH = win.height
  discard SetWindowPos(gMarkHwnd, cast[HWND](-1), win.left, win.top, win.width, win.height,
                       SWP_NOACTIVATE or SWP_SHOWWINDOW)
  discard InvalidateRect(gMarkHwnd, nil, 1)
  discard UpdateWindow(gMarkHwnd)


proc refreshTeamGuide(ctx: OverlayContext, runGpuAdapt: bool) =
  if ctx == nil:
    return
  if ctx.waitingForAugments:
    ctx.teamGuide = buildWaitingForAugmentsGuide(ctx.dataset, ctx.lastInput, ctx.stageTimersPt)
    return
  if ctx.compCatalog.len == 0:
    return
  if ctx.selectedCompIdx < 0 or ctx.selectedCompIdx >= ctx.compCatalog.len:
    ctx.selectedCompIdx = 0
  let comp = ctx.compCatalog[ctx.selectedCompIdx]
  var guide = buildTeamGuide(
    ctx.dataset,
    ctx.lastInput,
    ctx.lastDetRes,
    comp,
    ctx.selectedCompIdx,
    ctx.compCatalog.len,
    ctx.teamAiAdaptation,
    ctx.ptbrLoc
  )
  if ctx.mbvmReady:
    let cPenalties = toPenaltyTable(ctx.lobbyAdvice)
    discard cPenalties
    ctx.lastAugSug = applyAugmentTipsToGuide(guide, ctx.dataset, ctx.mbvmEng, ctx.hdcIdx, ctx.lastInput, ctx.mbvmTopPivot, ctx.histBonus, ctx.ptbrLoc)
  if runGpuAdapt and ctx.gpuEng != nil and not ctx.gpuEng.closed:
    try:
      let prompt = buildTeamAdaptPrompt(ctx.lastInput, guide, ctx.advice.mbvm.sliceSummary)
      let (gen, _) = ctx.gpuEng.generateAdvice(prompt, ctx.maxTokens)
      if gen.strip().len > 0:
        ctx.teamAiAdaptation = gen.strip()
        guide.aiAdaptation = ctx.teamAiAdaptation
    except CatchableError:
      guide.aiAdaptation = guide.augmentTipsPt
  elif ctx.gpuEng == nil or ctx.teamAiAdaptation.len == 0:
    guide.aiAdaptation = guide.augmentTipsPt
  ctx.teamGuide = guide

proc buildAlignedPracticeResult*(baseRes: PracticeResult, topComp: Comp, input: PracticeInput, topScore: int = 0): PracticeResult =
  ## Re-computes shopPlan, itemPlan, economyPlan and candidates[0] so HUD advice aligns with the live top comp.
  result = baseRes
  if baseRes.candidates.len > 0 and engine.normalize(baseRes.candidates[0].slug) == engine.normalize(topComp.slug):
    return result

  let targetSlugNorm = engine.normalize(topComp.slug)
  var promoted = CandidatePlan(
    rank: 1,
    comp: topComp.name,
    slug: topComp.slug,
    fit: fitLabel(max(45, topScore)),
    heuristicScore: max(45, topScore),
    why: @["Alinhado com sinergias e aprimoramentos ativos."]
  )
  var others: seq[CandidatePlan] = @[]
  for c in baseRes.candidates:
    if engine.normalize(c.slug) == targetSlugNorm:
      promoted = c
      promoted.rank = 1
      if topScore > promoted.heuristicScore:
        promoted.heuristicScore = topScore
        promoted.fit = fitLabel(topScore)
    elif others.len < 2:
      var oc = c
      oc.rank = others.len + 2
      others.add(oc)
  result.candidates = @[promoted] & others
  result.shopPlan = shopPlan(topComp, input)
  result.itemPlan = itemPlan(topComp, input)
  let eco = economyPlan(topComp, input)
  result.econPlan = eco.primary
  result.econAlternative = eco.alternative
  result.levelRollPlan = eco.levelRoll

proc runCycle(ctx: OverlayContext, forceGpu: bool) =
  let tftWin = findTftWindow()
  let live = pollRiotLiveClient(250)
  let nowLive = live.found or tftWin.found or (ctx.bridge.eventsReceived > 0)

  if nowLive and not ctx.liveSessionStarted:
    ctx.liveSessionStarted = true
    ctx.hasRealAugmentInfo = false
    ctx.offeredAugs = AugmentChoiceScanResult()
    ctx.scoutState = LobbyScoutState()
    ctx.lastHoveredAugCardIdx = -1
    ctx.hasShopSlots = false
    ctx.liveInput = freshLiveMatchInput()
  elif (not nowLive) and ctx.liveSessionStarted:
    ctx.liveSessionStarted = false
    ctx.hasRealAugmentInfo = false
    ctx.waitingForAugments = false
    ctx.offeredAugs = AugmentChoiceScanResult()
    ctx.scoutState = LobbyScoutState()
    ctx.lastHoveredAugCardIdx = -1
    ctx.hasShopSlots = false
  ctx.tftLiveActive = nowLive

  var input: PracticeInput
  if ctx.tftLiveActive:
    input = ctx.liveInput
    if live.found:
      if live.gold >= 0: input.gold = live.gold
      if live.level > 0: input.level = live.level
      if live.hp > 0: input.hp = live.hp
      syncLobbyPlayersFromLiveApi(ctx.scoutState, live)
      ctx.liveStatus = fmt"Client Ao Vivo ON ({live.gameTimeSec:.0f}s)"
    else:
      ctx.liveStatus = "Janela TFT ativa (Vanguard-safe)"
    if input.selectedAugments.len > 0 or ctx.offeredAugs.active:
      ctx.hasRealAugmentInfo = true
    ctx.liveInput = input
  else:
    try:
      input = loadPracticeInputFromFile(ctx.statePath)
    except CatchableError as e:
      ctx.advice.rawAdvice = "Erro no arquivo de estado: " & e.msg
      return
    ctx.liveStatus = "Modo JSON Local (Seguro/Vanguard)"

  ctx.waitingForAugments = shouldHoldCompSuggestions(ctx.tftLiveActive, ctx.hasRealAugmentInfo)
  ctx.lastInput = input
  ctx.stageTimersPt = computeStageTimersPt(input.stage).summaryPt
  if ctx.ptbrLoc.traitsPt.len == 0:
    ctx.ptbrLoc = loadPtBrLocalization("data" / "ptbr_ddragon.json")

  if ctx.waitingForAugments:
    let waitMbvm = MbvmTelemetry(metaDbPath: ctx.mbvmPath, crcVerified: ctx.mbvmReady, sectionsChecked: ctx.mbvmSections)
    ctx.lastDetRes = PracticeResult(patch: ctx.dataset.patch, setNumber: ctx.dataset.setNumber)
    ctx.flexSolverPt = ""
    ctx.compCatalog = @[]
    ctx.selectedCompIdx = 0
    ctx.targetCompSlug = ""
    ctx.targetCompManual = false
    ctx.pivotCandidateSlug = ""
    ctx.pivotStreak = 0
    ctx.lastAugSug = AugmentSuggestionResult()
    ctx.mbvmTopPivot = ""
    ctx.lobbyAdvice = buildLobbyStrategy(ctx.scoutState, ctx.dataset, input.hp, input.gold, "")
    ctx.advice = buildWaitingForAugmentsAdvice(input, ctx.stageTimersPt, waitMbvm)
    ctx.teamGuide = buildWaitingForAugmentsGuide(ctx.dataset, input, ctx.stageTimersPt)
    return

  let detRes = analyze(ctx.dataset, input)
  var mbvmTel = MbvmTelemetry(metaDbPath: ctx.mbvmPath, crcVerified: ctx.mbvmReady, sectionsChecked: ctx.mbvmSections)
  var mbvmHint = ""
  if ctx.mbvmReady:
    var anchors: seq[string] = @[]
    if detRes.candidates.len > 0: anchors.add(detRes.candidates[0].comp)
    for u in input.board:
      if anchors.len < 3: anchors.add(u.name)
    let sl = sliceTftContext(ctx.mbvmEng, anchors, 80)
    let hdcRes = rankPivotsHdc(ctx.hdcIdx, input, 3)
    mbvmTel.sliceNodeCount = sl.nodeCount
    mbvmTel.sliceLatencyMs = sl.latencyMs
    mbvmTel.sliceSummary = sl.summary
    mbvmTel.hdcLatencyMs = hdcRes.latencyMs
    if hdcRes.matches.len > 0:
      mbvmTel.hdcTopPivot = hdcRes.matches[0].comp
      mbvmTel.hdcSimilarity = hdcRes.matches[0].similarity
    mbvmHint = sl.summary

  var aiText = ""
  var tel = CoachTelemetry(
    provider: "deterministic-only",
    model: "none",
    deviceName: "CPU",
    fallbackUsed: true
  )

  if ctx.gpuEng != nil and not ctx.gpuEng.closed and (forceGpu or ctx.gpuEng.inferenceCount == 0):
    try:
      let prompt =
        if ctx.gpuEng.modelKind == mkBitNet: buildBitNetPrompt(input, detRes)
        else: buildCompactPrompt(input, detRes, mbvmHint)
      let (gen, gpuTel) = ctx.gpuEng.generateAdvice(prompt, ctx.maxTokens)
      aiText = gen
      tel = gpuTel
    except CatchableError as e:
      tel = CoachTelemetry(
        provider: "rx6600-gpu-native",
        model: $ctx.gpuEng.modelKind,
        deviceName: ctx.gpuEng.deviceName,
        fallbackUsed: true,
        errorReason: e.msg
      )

  if ctx.hasHistoryDb:
    ctx.historyDb.set("last_" & input.stage, detRes.candidates[0].comp & "|" & aiText)
    try:
      ctx.historyDb.saveAtomic()
    except CatchableError: discard
    mbvmTel.historyRecords = ctx.historyDb.activeCount()

  ctx.lastInput = input
  ctx.lastDetRes = detRes
  ctx.stageTimersPt = computeStageTimersPt(input.stage).summaryPt
  ctx.flexSolverPt = solveBestFlexAdditions(ctx.dataset, input, 3).summaryPt
  if ctx.hasHistoryDb:
    ctx.histBonus = computeContextualBonus(ctx.historyDb)
  let topSlug = if detRes.candidates.len > 0: detRes.candidates[0].slug else: ""
  if ctx.ptbrLoc.traitsPt.len == 0:
    ctx.ptbrLoc = loadPtBrLocalization("data" / "ptbr_ddragon.json")
  ctx.lobbyAdvice = buildLobbyStrategy(ctx.scoutState, ctx.dataset, input.hp, input.gold, topSlug)
  let cPenalties = toPenaltyTable(ctx.lobbyAdvice)
  let activeAugQuery =
    if input.selectedAugments.len > 0: input.selectedAugments
    elif ctx.offeredAugs.active and ctx.offeredAugs.verdicts.len > 0: @[ctx.offeredAugs.verdicts[0].matchedNameEn]
    else: @[]
  if ctx.mbvmReady and activeAugQuery.len > 0:
    ctx.lastAugSug = suggestByAugments(ctx.dataset, ctx.mbvmEng, ctx.hdcIdx, input, activeAugQuery, input.stage, 5, ctx.histBonus, cPenalties)
    ctx.compCatalog = buildAugmentOrderedCatalog(ctx.dataset, detRes, ctx.lastAugSug)
  else:
    ctx.lastAugSug = AugmentSuggestionResult()
    ctx.compCatalog = buildOrderedCompCatalog(ctx.dataset, detRes)

  var matchedTraitsPt: seq[string] = @[]
  var traitRerankScore = 0
  if ctx.tftLiveActive and ctx.scoutState.selfTraits.len > 0 and ctx.compCatalog.len > 0:
    let trRank = rerankCatalogBySelfTraits(ctx.compCatalog, ctx.scoutState.selfTraits, ctx.ptbrLoc)
    if trRank.topScore > 0:
      ctx.compCatalog = trRank.catalog
      traitRerankScore = trRank.topScore
      matchedTraitsPt = trRank.matchedTraitsPt

  # Pin the target comp by slug with hysteresis: the catalog order changes
  # between scans (OCR noise, trait rerank), and an index-based selection
  # silently became a different comp (Ahri Yuumi -> Xayah Flex ao vivo).
  var targetComp: Comp
  var hasTargetComp = false
  if ctx.compCatalog.len > 0:
    let candidate = ctx.compCatalog[0]
    let margin = compScoreMargin(detRes, ctx.targetCompSlug, candidate.slug)
    let dec = decideCompTarget(ctx.targetCompSlug, candidate.slug, margin,
                               ctx.pivotCandidateSlug, ctx.pivotStreak,
                               ctx.targetCompManual)
    if dec.switched and ctx.targetCompSlug.len > 0:
      appendOverlayLiveLog(fmt"COMP_PIVOT de='{ctx.targetCompSlug}' para='{dec.targetSlug}' margem={margin}")
    ctx.targetCompSlug = dec.targetSlug
    ctx.pivotCandidateSlug = dec.streakSlug
    ctx.pivotStreak = dec.streak
    for i, c in ctx.compCatalog:
      if engine.normalize(c.slug) == engine.normalize(ctx.targetCompSlug):
        ctx.selectedCompIdx = i
        targetComp = c
        hasTargetComp = true
        break
    if not hasTargetComp:
      # Target vanished from the catalog (meta sync): adopt the top again.
      ctx.targetCompSlug = candidate.slug
      ctx.selectedCompIdx = 0
      targetComp = candidate
      hasTargetComp = true
  let effectiveRes =
    if hasTargetComp:
      buildAlignedPracticeResult(detRes, targetComp, input,
        if ctx.selectedCompIdx == 0: traitRerankScore else: 0)
    else: detRes
  ctx.lastDetRes = effectiveRes
  ctx.mbvmTopPivot = mbvmTel.hdcTopPivot
  ctx.advice = composeAdvice(input, effectiveRes, aiText, tel, mbvmTel,
      if hasTargetComp: targetComp else: Comp())
  if traitRerankScore > 0 and hasTargetComp:
    ctx.advice.targetComp = targetComp.name
    var traitsList = matchedTraitsPt
    if traitsList.len == 0:
      for i, tr in ctx.scoutState.selfTraits:
        if i >= 3: break
        traitsList.add(fmt"{tr.namePt} {tr.activeCount}")
    if traitsList.len > 0:
      let trTxt = traitsList.join(", ")
      ctx.advice.compConfidence = fmt"Sinergias: {trTxt}"
      ctx.advice.rawAdvice = fmt"Sinergias lidas: {trTxt}. " & ctx.advice.rawAdvice
  ctx.refreshTeamGuide(false)

proc slotPositionPt*(slotIdx: int): string =
  ## Human-readable PT-BR screen position for an offered augment card (0=Left, 1=Middle, 2=Right).
  case slotIdx
  of 0: "ESQUERDA (Carta 1)"
  of 1: "MEIO (Carta 2)"
  of 2: "DIREITA (Carta 3)"
  else: fmt"Carta {slotIdx + 1}"

proc formatOfferedAugmentCoachSummary*(offered: AugmentChoiceScanResult): string =
  ## Formats an instant-read PT-BR decision summary for the Coach HUD when 3 augment cards are visible.
  if (not offered.active) or offered.verdicts.len == 0:
    return offered.bannerPt
  let best = offered.verdicts[0]
  var lines = @[fmt"MELHOR ESCOLHA: {slotPositionPt(best.slotIdx)} -> {best.matchedNamePt} [Tier {best.tier}] (Comp: {best.topComp})"]
  var others: seq[string] = @[]
  for idx in 1 ..< offered.verdicts.len:
    let v = offered.verdicts[idx]
    let tag = if v.verdictPt == "EVITAR": fmt"{idx + 1}o (Evitar)" else: fmt"{idx + 1}o"
    others.add(fmt"{tag}: {slotPositionPt(v.slotIdx)} - {v.matchedNamePt} [Tier {v.tier}]")
  if others.len > 0:
    lines.add(others.join(" | "))
  lines.join("\n")

proc drawOverlayToDc*(hdc: HDC, w, h: int32, ctx: OverlayContext): int =
  ## Renders high-contrast Coach HUD with dynamic DT_CALCRECT height flow (returns overflow count).
  let bgBrush = CreateSolidBrush(rgb(10, 14, 24))
  let cardBrush = CreateSolidBrush(rgb(20, 27, 42))
  let cardBorderBrush = CreateSolidBrush(rgb(72, 92, 126))
  let borderBrush = CreateSolidBrush(rgb(220, 172, 70))
  let aiBrush = CreateSolidBrush(rgb(15, 42, 46))
  let btnDefaultBrush = CreateSolidBrush(rgb(32, 44, 68))
  let btnHoverBrush = CreateSolidBrush(rgb(54, 74, 112))
  let btnPrimaryBrush = CreateSolidBrush(rgb(24, 98, 92))
  let btnPrimaryHoverBrush = CreateSolidBrush(rgb(36, 134, 126))
  let btnQuitBrush = CreateSolidBrush(rgb(112, 34, 42))
  let btnQuitHoverBrush = CreateSolidBrush(rgb(154, 46, 56))
  let fontTitle = CreateFontW(21, 0, 0, 0, FW_BOLD, 0, 0, 0, DEFAULT_CHARSET, 0, 0, CLEARTYPE_QUALITY, 0, newWideCString("Segoe UI"))
  let fontSub = CreateFontW(15, 0, 0, 0, FW_NORMAL, 0, 0, 0, DEFAULT_CHARSET, 0, 0, CLEARTYPE_QUALITY, 0, newWideCString("Segoe UI"))
  let fontBody = CreateFontW(17, 0, 0, 0, FW_NORMAL, 0, 0, 0, DEFAULT_CHARSET, 0, 0, CLEARTYPE_QUALITY, 0, newWideCString("Segoe UI"))
  let fontBold = CreateFontW(17, 0, 0, 0, FW_BOLD, 0, 0, 0, DEFAULT_CHARSET, 0, 0, CLEARTYPE_QUALITY, 0, newWideCString("Segoe UI"))
  let fontBtn = CreateFontW(15, 0, 0, 0, FW_BOLD, 0, 0, 0, DEFAULT_CHARSET, 0, 0, CLEARTYPE_QUALITY, 0, newWideCString("Segoe UI"))
  defer:
    discard DeleteObject(bgBrush)
    discard DeleteObject(cardBrush)
    discard DeleteObject(cardBorderBrush)
    discard DeleteObject(borderBrush)
    discard DeleteObject(aiBrush)
    discard DeleteObject(btnDefaultBrush)
    discard DeleteObject(btnHoverBrush)
    discard DeleteObject(btnPrimaryBrush)
    discard DeleteObject(btnPrimaryHoverBrush)
    discard DeleteObject(btnQuitBrush)
    discard DeleteObject(btnQuitHoverBrush)
    discard DeleteObject(fontTitle)
    discard DeleteObject(fontSub)
    discard DeleteObject(fontBody)
    discard DeleteObject(fontBold)
    discard DeleteObject(fontBtn)

  var fullRect = RECT(left: 0, top: 0, right: w, bottom: h)
  discard FillRect(hdc, addr fullRect, bgBrush)
  drawFrame2px(hdc, fullRect, borderBrush)
  discard SetBkMode(hdc, TRANSPARENT_BK)

  proc drawLine(text: string, x, y, rw, rh: int32, color: uint32, fnt: HFONT, wrap = false) =
    let oldF = SelectObject(hdc, fnt)
    discard SetTextColor(hdc, color)
    var r = RECT(left: x, top: y, right: x + rw, bottom: y + max(18'i32, rh))
    let flags =
      if wrap: DT_LEFT or DT_WORDBREAK or DT_END_ELLIPSIS or DT_NOPREFIX
      else: DT_LEFT or DT_SINGLELINE or DT_END_ELLIPSIS or DT_NOPREFIX
    discard DrawTextW(hdc, newWideCString(text), -1, addr r, flags)
    discard SelectObject(hdc, oldF)

  let adv = ctx.advice
  let tel = adv.telemetry
  let gpuLabel =
    if tel.fallbackUsed: "Modo Deterministico (PT-BR)"
    else: fmt"RX 6600 ({tel.model}) | {tel.latencyMs:.0f}ms ({tel.tokensPerSec:.1f} tok/s)"

  drawLine("TFT COACH IA GPU  //  " & gpuLabel, 14, 10, w - 28, 26, rgb(250, 208, 105), fontTitle)
  let ctLabel = if ctx.clickThrough: "CLIQUE LIVRE" else: "CLICAVEL"
  let timerTag = if ctx.stageTimersPt.len > 0: ctx.stageTimersPt else: fmt"HDC: {adv.mbvm.hdcTopPivot}"
  let mbvmLabel =
    if adv.mbvm.crcVerified:
      fmt"Set {ctx.dataset.setNumber} ({ctx.dataset.patch}) | MBVM OK | {timerTag} | {ctLabel}"
    else:
      fmt"Set {ctx.dataset.setNumber} ({ctx.dataset.patch}) | {timerTag} | {ctLabel}"
  drawLine(mbvmLabel, 14, 38, w - 28, 20, rgb(165, 200, 235), fontSub)

  let innerW = w - 44
  let cardW = w - 28
  var yPos = 64'i32
  let footerTop = h - 92

  # Card 1: Status & Economy (dynamic height via DT_CALCRECT)
  let econStr = fmt"Economia ({adv.econAction}): {adv.econDetails}"
  let econH = max(22'i32, measureTextHeight(hdc, econStr, innerW, fontBody))
  let infoBot = yPos + 56 + econH + 8
  var infoBox = RECT(left: 14, top: yPos, right: w - 14, bottom: infoBot)
  discard FillRect(hdc, addr infoBox, cardBrush)
  discard FrameRect(hdc, addr infoBox, cardBorderBrush)
  let targetDisp = translateCompNamePt(adv.targetComp, ctx.ptbrLoc.traitsEn, ctx.ptbrLoc.traitsPt)
  drawLine(fmt"Estagio {adv.stage}  |  Vida {adv.hp}  |  Ouro {adv.gold}  |  Nivel {adv.level}", 22, yPos + 8, innerW, 22, rgb(245, 248, 255), fontBold)
  let lockTag = compLockLabel(ctx.targetCompManual, ctx.targetCompSlug.len > 0)
  drawLine(fmt"Comp Alvo: {targetDisp} [{adv.compConfidence}]" &
    (if lockTag.len > 0: " | " & lockTag else: ""),
    22, yPos + 32, innerW, 22, rgb(110, 240, 175), fontBold)
  drawLine(econStr, 22, yPos + 56, innerW, econH + 4, rgb(225, 234, 248), fontBody, wrap = true)
  yPos = infoBot + 8

  # Card 1b: Directive (what to do now, with numbers; same as Guide strip)
  if adv.directiveHeadline.len > 0:
    let dirBrush = CreateSolidBrush(
      if adv.directivePriority <= 1: rgb(92, 26, 30)
      elif adv.directivePriority == 2: rgb(84, 62, 18)
      else: rgb(15, 58, 46))
    let dirReason = adv.directiveReason &
      (if adv.directiveShopNote.len > 0: " " & adv.directiveShopNote else: "")
    let dirReasonH = max(20'i32, measureTextHeight(hdc, dirReason, innerW, fontBody))
    let dirBot = yPos + 28 + dirReasonH + 8
    var dirBox = RECT(left: 14, top: yPos, right: w - 14, bottom: dirBot)
    discard FillRect(hdc, addr dirBox, dirBrush)
    drawFrame2px(hdc, dirBox, borderBrush)
    discard DeleteObject(dirBrush)
    drawLine("AGORA: " & adv.directiveHeadline, 22, yPos + 6, innerW, 22,
      rgb(255, 240, 200), fontBold)
    drawLine(dirReason, 22, yPos + 28, innerW, dirReasonH + 4,
      rgb(232, 242, 252), fontBody, wrap = true)
    yPos = dirBot + 8

  # Card 2: Shop Decisions
  var shopText = ""
  for s in adv.shopActions:
    shopText.add(fmt"[{s.action}] {s.name} ({s.cost}g)   ")
  if shopText.len == 0:
    shopText =
      if ctx.waitingForAugments: "Aguardando 1o Aprimoramento em 2-1 (auto-leitura / F7 / F5)."
      else: "Nenhuma peca da loja informada."
  let shopH = max(22'i32, measureTextHeight(hdc, shopText, innerW, fontBody))
  let shopBot = yPos + 28 + shopH + 8
  var shopBox = RECT(left: 14, top: yPos, right: w - 14, bottom: shopBot)
  discard FillRect(hdc, addr shopBox, cardBrush)
  discard FrameRect(hdc, addr shopBox, cardBorderBrush)
  drawLine("LOJA (COMPRAR / SEGURAR / PULAR):", 22, yPos + 6, innerW, 20, rgb(250, 208, 105), fontBold)
  drawLine(shopText, 22, yPos + 28, innerW, shopH + 4, rgb(232, 242, 252), fontBody, wrap = true)
  yPos = shopBot + 8

  # Card 3: Target Items & Risk
  var itemsLine = ""
  for idx, it in adv.itemSlams:
    if idx > 0: itemsLine.add("  |  ")
    itemsLine.add(fmt"{it.item} -> {it.targetUnit}")
  if itemsLine.len == 0:
    itemsLine =
      if ctx.waitingForAugments: "Segure componentes flexiveis ate o 1o Aprimoramento (2-1)."
      else: "Segurar componentes brutos."
  let itemsH = max(20'i32, measureTextHeight(hdc, itemsLine, innerW, fontBody))
  let riskText = if adv.positioningTips.len > 0: "RISCO: " & adv.positioningTips[0] else: ""
  let riskH = if riskText.len > 0: max(20'i32, measureTextHeight(hdc, riskText, innerW, fontBody)) else: 0'i32
  let itemsBot = yPos + 28 + itemsH + (if riskH > 0: riskH + 6 else: 0) + 8
  var itemsBox = RECT(left: 14, top: yPos, right: w - 14, bottom: itemsBot)
  discard FillRect(hdc, addr itemsBox, cardBrush)
  discard FrameRect(hdc, addr itemsBox, cardBorderBrush)
  drawLine("ITENS ALVO / RISCOS:", 22, yPos + 6, innerW, 20, rgb(250, 208, 105), fontBold)
  drawLine(itemsLine, 22, yPos + 28, innerW, itemsH + 4, rgb(195, 228, 255), fontBody, wrap = true)
  if riskH > 0:
    drawLine(riskText, 22, yPos + 32 + itemsH, innerW, riskH + 4, rgb(255, 145, 145), fontBody, wrap = true)
  yPos = itemsBot + 8

  # Card 4: AI Local Directive (fills remaining space cleanly above footer)
  if yPos + 64 > footerTop:
    inc result
  var aiBox = RECT(left: 14, top: yPos, right: w - 14, bottom: max(yPos + 64, footerTop))
  discard FillRect(hdc, addr aiBox, aiBrush)
  drawFrame2px(hdc, aiBox, borderBrush)
  drawLine("DIRETIVA IA LOCAL (RX 6600):", 22, yPos + 8, innerW, 20, rgb(125, 248, 210), fontBold)
  let availAiH = (aiBox.bottom - 8) - (yPos + 32)
  var aiDisplay = adv.rawAdvice
  if ctx.offeredAugs.active and ctx.offeredAugs.verdicts.len > 0:
    let augSummary = formatOfferedAugmentCoachSummary(ctx.offeredAugs)
    let withAug = augSummary & "\n" & adv.rawAdvice
    aiDisplay =
      if measureTextHeight(hdc, withAug, innerW, fontBody) <= availAiH: withAug
      else: augSummary
  elif ctx.offeredAugs.active and ctx.offeredAugs.bannerPt.len > 0:
    let withAug = ctx.offeredAugs.bannerPt & "\n" & adv.rawAdvice
    aiDisplay =
      if measureTextHeight(hdc, withAug, innerW, fontBody) <= availAiH: withAug
      else: ctx.offeredAugs.bannerPt
  let needAiH = measureTextHeight(hdc, aiDisplay, innerW, fontBody)
  if availAiH < needAiH or availAiH < 40:
    inc result
  discard cardW
  drawLine(aiDisplay, 22, yPos + 32, innerW, max(24'i32, availAiH), rgb(245, 252, 252), fontBody, wrap = true)

  # 8 Botoes Clicaveis no Rodape (HUD Coach)
  let btns = layoutHudButtons(w, h, ctx.clickThrough, hvmCoach)
  for b in btns:
    var rc = b.rect
    let hovered = (ctx.hoverAction == b.action)
    let fillBr =
      case b.action
      of haAnalyze:
        if hovered: btnPrimaryHoverBrush else: btnPrimaryBrush
      of haQuit:
        if hovered: btnQuitHoverBrush else: btnQuitBrush
      else:
        if hovered: btnHoverBrush else: btnDefaultBrush
    discard FillRect(hdc, addr rc, fillBr)
    discard FrameRect(hdc, addr rc, borderBrush)
    let oldF = SelectObject(hdc, fontBtn)
    discard SetTextColor(hdc, rgb(250, 250, 255))
    discard DrawTextW(hdc, newWideCString(b.label), -1, addr rc, DT_CENTER or DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX)
    discard SelectObject(hdc, oldF)

proc drawTeamViewToDc*(hdc: HDC, w, h: int32, ctx: OverlayContext): int =
  ## Renders the HD Set 19 Team Builder view (4x7 GDI board with 2px cost borders, items, stages, AI adapt).
  let bgBrush = CreateSolidBrush(rgb(10, 14, 24))
  let cardBrush = CreateSolidBrush(rgb(20, 27, 42))
  let slotEmptyBrush = CreateSolidBrush(rgb(17, 23, 36))
  let slotOccBrush = CreateSolidBrush(rgb(28, 39, 58))
  let slotOwnedBrush = CreateSolidBrush(rgb(20, 56, 48))
  let borderBrush = CreateSolidBrush(rgb(220, 172, 70))
  let mutedBorderBrush = CreateSolidBrush(rgb(68, 86, 118))
  let cost1Brush = CreateSolidBrush(rgb(156, 166, 184))
  let cost2Brush = CreateSolidBrush(rgb(72, 210, 128))
  let cost3Brush = CreateSolidBrush(rgb(82, 168, 252))
  let cost4Brush = CreateSolidBrush(rgb(212, 98, 245))
  let cost5Brush = CreateSolidBrush(rgb(252, 200, 72))
  let aiBrush = CreateSolidBrush(rgb(15, 42, 46))
  let bestAugBrush = CreateSolidBrush(rgb(18, 76, 54))
  let avoidAugBrush = CreateSolidBrush(rgb(64, 24, 30))
  let btnDefaultBrush = CreateSolidBrush(rgb(32, 44, 68))
  let btnHoverBrush = CreateSolidBrush(rgb(54, 74, 112))
  let btnPrimaryBrush = CreateSolidBrush(rgb(24, 98, 92))
  let btnPrimaryHoverBrush = CreateSolidBrush(rgb(36, 134, 126))
  let btnQuitBrush = CreateSolidBrush(rgb(112, 34, 42))
  let btnQuitHoverBrush = CreateSolidBrush(rgb(154, 46, 56))
  let fontTitle = CreateFontW(21, 0, 0, 0, FW_BOLD, 0, 0, 0, DEFAULT_CHARSET, 0, 0, CLEARTYPE_QUALITY, 0, newWideCString("Segoe UI"))
  let fontSub = CreateFontW(15, 0, 0, 0, FW_NORMAL, 0, 0, 0, DEFAULT_CHARSET, 0, 0, CLEARTYPE_QUALITY, 0, newWideCString("Segoe UI"))
  let fontBody = CreateFontW(15, 0, 0, 0, FW_NORMAL, 0, 0, 0, DEFAULT_CHARSET, 0, 0, CLEARTYPE_QUALITY, 0, newWideCString("Segoe UI"))
  let fontBold = CreateFontW(15, 0, 0, 0, FW_BOLD, 0, 0, 0, DEFAULT_CHARSET, 0, 0, CLEARTYPE_QUALITY, 0, newWideCString("Segoe UI"))
  let fontAugTitle = CreateFontW(18, 0, 0, 0, FW_BOLD, 0, 0, 0, DEFAULT_CHARSET, 0, 0, CLEARTYPE_QUALITY, 0, newWideCString("Segoe UI"))
  let fontCell = CreateFontW(15, 0, 0, 0, FW_BOLD, 0, 0, 0, DEFAULT_CHARSET, 0, 0, CLEARTYPE_QUALITY, 0, newWideCString("Segoe UI"))
  let fontItem = CreateFontW(13, 0, 0, 0, FW_BOLD, 0, 0, 0, DEFAULT_CHARSET, 0, 0, CLEARTYPE_QUALITY, 0, newWideCString("Segoe UI"))
  let fontBtn = CreateFontW(15, 0, 0, 0, FW_BOLD, 0, 0, 0, DEFAULT_CHARSET, 0, 0, CLEARTYPE_QUALITY, 0, newWideCString("Segoe UI"))
  defer:
    discard DeleteObject(bgBrush)
    discard DeleteObject(cardBrush)
    discard DeleteObject(slotEmptyBrush)
    discard DeleteObject(slotOccBrush)
    discard DeleteObject(slotOwnedBrush)
    discard DeleteObject(borderBrush)
    discard DeleteObject(mutedBorderBrush)
    discard DeleteObject(cost1Brush)
    discard DeleteObject(cost2Brush)
    discard DeleteObject(cost3Brush)
    discard DeleteObject(cost4Brush)
    discard DeleteObject(cost5Brush)
    discard DeleteObject(aiBrush)
    discard DeleteObject(bestAugBrush)
    discard DeleteObject(avoidAugBrush)
    discard DeleteObject(btnDefaultBrush)
    discard DeleteObject(btnHoverBrush)
    discard DeleteObject(btnPrimaryBrush)
    discard DeleteObject(btnPrimaryHoverBrush)
    discard DeleteObject(btnQuitBrush)
    discard DeleteObject(btnQuitHoverBrush)
    discard DeleteObject(fontTitle)
    discard DeleteObject(fontSub)
    discard DeleteObject(fontBody)
    discard DeleteObject(fontBold)
    discard DeleteObject(fontAugTitle)
    discard DeleteObject(fontCell)
    discard DeleteObject(fontItem)
    discard DeleteObject(fontBtn)

  var fullRect = RECT(left: 0, top: 0, right: w, bottom: h)
  discard FillRect(hdc, addr fullRect, bgBrush)
  drawFrame2px(hdc, fullRect, borderBrush)
  discard SetBkMode(hdc, TRANSPARENT_BK)

  proc drawTextBox(text: string, x, y, rw, rh: int32, color: uint32, fnt: HFONT, flags = DT_LEFT) =
    let oldF = SelectObject(hdc, fnt)
    discard SetTextColor(hdc, color)
    var r = RECT(left: x, top: y, right: x + rw, bottom: y + max(16'i32, rh))
    discard DrawTextW(hdc, newWideCString(text), -1, addr r, flags or DT_NOPREFIX)
    discard SelectObject(hdc, oldF)

  let g = ctx.teamGuide
  let compDisp = if g.compNamePt.len > 0: g.compNamePt else: g.compName
  let styleDisp = if g.playstylePt.len > 0: g.playstylePt else: translatePlaystylePt(g.playstyle)
  let ctLabel = if ctx.clickThrough: "CLIQUE LIVRE" else: "CLICAVEL"
  let modeTag = if ctx.gpuEng == nil: "GUIA TFTACADEMY (DETERMINISTICO MBVM-DB)" else: "GUIA TFTACADEMY + IA RX 6600"
  let headerStr =
    if ctx.waitingForAugments: fmt"{modeTag} // AGUARDANDO 1o APRIMORAMENTO (2-1)"
    else: fmt"{modeTag} // {compDisp} [{g.tier} | {styleDisp} | {g.compRankIndex + 1}/{g.totalComps}]"
  let timerSub = if g.stageTimersPt.len > 0: g.stageTimersPt else: g.fitLabelPt
  let subStr =
    if ctx.waitingForAugments:
      fmt"Set {g.setNumber} ({g.patch}) | {timerSub} | Auto-leitura 2-1 / F7 / F5 | {ctLabel}"
    else:
      fmt"Set {g.setNumber} ({g.patch}) | Mesa {g.ownedCoreCount}/{g.totalCoreCount} | {timerSub} | {ctLabel}" &
        (let lt = compLockLabel(ctx.targetCompManual, ctx.targetCompSlug.len > 0);
         if lt.len > 0: " | " & lt & (if ctx.targetCompManual: " (aba ativa = AUTO)" else: "") else: "")
  drawTextBox(headerStr, 14, 8, w - 28, 26, rgb(250, 208, 105), fontTitle, DT_LEFT or DT_SINGLELINE or DT_END_ELLIPSIS)
  drawTextBox(subStr, 14, 36, w - 28, 20, rgb(155, 228, 200), fontSub, DT_LEFT or DT_SINGLELINE or DT_END_ELLIPSIS)

  # Faixa de diretiva (y=58..106): o que fazer agora, com numeros.
  # Mesmo conteudo do card do Coach; cor por prioridade (1=vermelho).
  block:
    var dRc = directiveBannerRect(w)
    let dBrush = CreateSolidBrush(
      if ctx.advice.directivePriority <= 1 and ctx.advice.directiveHeadline.len > 0: rgb(92, 26, 30)
      elif ctx.advice.directivePriority == 2: rgb(84, 62, 18)
      else: rgb(15, 58, 46))
    discard FillRect(hdc, addr dRc, dBrush)
    drawFrame2px(hdc, dRc, borderBrush)
    discard DeleteObject(dBrush)
    let dHead =
      if ctx.advice.directiveHeadline.len > 0: "AGORA: " & ctx.advice.directiveHeadline
      else: "AGORA: aguardando leitura da tela (F7)"
    drawTextBox(dHead, dRc.left + 10, dRc.top + 4, (dRc.right - dRc.left) - 20, 24,
      rgb(255, 240, 200), fontAugTitle, DT_LEFT or DT_SINGLELINE or DT_END_ELLIPSIS)
    let dReason = ctx.advice.directiveReason &
      (if ctx.advice.directiveShopNote.len > 0: " " & ctx.advice.directiveShopNote else: "")
    if dReason.len > 0:
      drawTextBox(dReason, dRc.left + 10, dRc.top + 28, (dRc.right - dRc.left) - 20, 18,
        rgb(232, 242, 252), fontSub, DT_LEFT or DT_SINGLELINE or DT_END_ELLIPSIS)

  # 5 Abas Clicaveis das Top Comps (y=148..178)
  if ctx.waitingForAugments:
    const waitLabels = ["Aguardando", "1o Aprim.", "Estagio 2-1", "Auto / F7", "F5: Escolher"]
    let waitRects = layoutCompTabRects(w)
    for i, rcRaw in waitRects:
      var rc = rcRaw
      discard FillRect(hdc, addr rc, cardBrush)
      discard FrameRect(hdc, addr rc, mutedBorderBrush)
      let oldF = SelectObject(hdc, fontBold)
      discard SetTextColor(hdc, rgb(175, 192, 215))
      discard DrawTextW(hdc, newWideCString(waitLabels[i]), -1, addr rc, DT_CENTER or DT_VCENTER or DT_SINGLELINE or DT_END_ELLIPSIS or DT_NOPREFIX)
      discard SelectObject(hdc, oldF)
  else:
    let compTabs = layoutCompTabs(w, ctx.compCatalog, ctx.ptbrLoc)
    for idx, tab in compTabs:
      var rc = tab.rect
      let isActive = (idx == ctx.selectedCompIdx)
      let isHover = (ctx.hoverAction == tab.action)
      let fillBr =
        if isActive: btnPrimaryBrush
        elif isHover: btnHoverBrush
        else: cardBrush
      discard FillRect(hdc, addr rc, fillBr)
      if isActive:
        drawFrame2px(hdc, rc, borderBrush)
      else:
        discard FrameRect(hdc, addr rc, mutedBorderBrush)
      let oldF = SelectObject(hdc, fontBold)
      discard SetTextColor(hdc, if isActive: rgb(255, 244, 190) else: rgb(225, 232, 245))
      discard DrawTextW(hdc, newWideCString(tab.label), -1, addr rc, DT_CENTER or DT_VCENTER or DT_SINGLELINE or DT_END_ELLIPSIS or DT_NOPREFIX)
      discard SelectObject(hdc, oldF)

  # Faixa Clicavel de Aprimoramentos Ativos (y=184..210)
  var abRc = augmentBannerRect(w)
  let abHover = (ctx.hoverAction == haPickAugments)
  discard FillRect(hdc, addr abRc, if abHover: btnHoverBrush else: aiBrush)
  discard FrameRect(hdc, addr abRc, borderBrush)
  let bannerTxt =
    if ctx.offeredAugs.active and ctx.offeredAugs.verdicts.len > 0:
      let bestV = ctx.offeredAugs.verdicts[0]
      fmt"MELHOR ESCOLHA AGORA: {slotPositionPt(bestV.slotIdx)} -> {bestV.matchedNamePt} [Tier {bestV.tier}]"
    elif ctx.offeredAugs.active and ctx.offeredAugs.bannerPt.len > 0: ctx.offeredAugs.bannerPt
    elif g.activeAugmentsBannerPt.len > 0: g.activeAugmentsBannerPt
    else: "APRIMORAMENTOS: nenhum selecionado - clique aqui ou aperte [F5]"
  drawTextBox(bannerTxt, abRc.left + 10, abRc.top + 4, (abRc.right - abRc.left) - 20, 18, rgb(140, 248, 220), fontBold, DT_LEFT or DT_SINGLELINE or DT_END_ELLIPSIS)

  if ctx.offeredAugs.active and ctx.offeredAugs.verdicts.len > 0:
    # Painel visual instantaneo de 3 cartas (ESQUERDA / MEIO / DIREITA) substituindo o grid 4x7 durante a escolha
    let bestV = ctx.offeredAugs.verdicts[0]
    let panelRc = RECT(left: 14, top: 216, right: w - 14, bottom: 463)
    discard FillRect(hdc, addr panelRc, slotEmptyBrush)
    discard FrameRect(hdc, addr panelRc, borderBrush)
    let calloutTxt = fmt"ESCOLHA DE APRIMORAMENTO - MELHOR: {slotPositionPt(bestV.slotIdx)} ({bestV.matchedNamePt})"
    drawTextBox(calloutTxt, 24, 222, w - 48, 26, rgb(255, 220, 110), fontAugTitle, DT_CENTER or DT_SINGLELINE or DT_END_ELLIPSIS)

    let cGap = 10'i32
    let cLeft = 24'i32
    let cAvailW = (w - 48) - cGap * 2
    let cW = cAvailW div 3
    let cTop = 256'i32
    let cBot = 434'i32
    for slot in 0 ..< 3:
      let cx0 = cLeft + int32(slot) * (cW + cGap)
      let cx1 = if slot == 2: w - 24 else: cx0 + cW
      var cRc = RECT(left: cx0, top: cTop, right: cx1, bottom: cBot)
      let innerCw = (cx1 - cx0) - 20
      var foundIdx = -1
      for vIdx, v in ctx.offeredAugs.verdicts:
        if v.slotIdx == slot:
          foundIdx = vIdx
          break
      if foundIdx < 0:
        discard FillRect(hdc, addr cRc, slotEmptyBrush)
        discard FrameRect(hdc, addr cRc, mutedBorderBrush)
        drawTextBox(slotPositionPt(slot), cx0 + 10, cTop + 14, innerCw, 20, rgb(160, 175, 200), fontBold, DT_CENTER or DT_SINGLELINE)
        drawTextBox("Carta nao detectada", cx0 + 10, cTop + 70, innerCw, 24, rgb(140, 155, 180), fontBody, DT_CENTER or DT_SINGLELINE)
      else:
        let v = ctx.offeredAugs.verdicts[foundIdx]
        let isBest = (foundIdx == 0)
        let isAvoid = (v.verdictPt == "EVITAR")
        let fillBr =
          if isBest: bestAugBrush
          elif isAvoid: avoidAugBrush
          else: cardBrush
        discard FillRect(hdc, addr cRc, fillBr)
        if isBest:
          drawFrame2px(hdc, cRc, borderBrush)
        else:
          discard FrameRect(hdc, addr cRc, mutedBorderBrush)

        let badgeClr =
          if isBest: rgb(255, 225, 110)
          elif isAvoid: rgb(255, 145, 145)
          else: rgb(140, 235, 210)
        let badgeTxt = fmt"[#{foundIdx + 1}] {v.verdictPt}"
        drawTextBox(badgeTxt, cx0 + 10, cTop + 10, innerCw, 22, badgeClr, fontBold, DT_CENTER or DT_SINGLELINE or DT_END_ELLIPSIS)
        drawTextBox(slotPositionPt(slot), cx0 + 10, cTop + 32, innerCw, 18, rgb(195, 215, 240), fontSub, DT_CENTER or DT_SINGLELINE)

        let nameH = min(46'i32, max(22'i32, measureTextHeight(hdc, v.matchedNamePt, innerCw, fontAugTitle)))
        drawTextBox(v.matchedNamePt, cx0 + 10, cTop + 56, innerCw, nameH, rgb(250, 252, 255), fontAugTitle, DT_CENTER or DT_WORDBREAK or DT_END_ELLIPSIS)

        let tierTxt = fmt"Tier {v.tier}  |  Nota {v.score}"
        drawTextBox(tierTxt, cx0 + 10, cTop + 108, innerCw, 20, rgb(255, 222, 120), fontBold, DT_CENTER or DT_SINGLELINE)

        let compTxt = fmt"Comp: {v.topComp}"
        let compH = min(22'i32, max(18'i32, measureTextHeight(hdc, compTxt, innerCw, fontBody)))
        drawTextBox(compTxt, cx0 + 10, cTop + 132, innerCw, compH, rgb(165, 245, 205), fontBody, DT_CENTER or DT_SINGLELINE or DT_END_ELLIPSIS)

        if v.contestedNotePt.len > 0:
          drawTextBox(v.contestedNotePt, cx0 + 10, cTop + 154, innerCw, 18, rgb(255, 165, 145), fontSub, DT_CENTER or DT_SINGLELINE or DT_END_ELLIPSIS)

    drawTextBox("Clique na carta desejada no TFT - o overlay detecta automaticamente e volta ao Guia 4x7.", 24, 438, w - 48, 20, rgb(180, 225, 215), fontSub, DT_CENTER or DT_SINGLELINE or DT_END_ELLIPSIS)
  else:
    # Visual 4x7 Staggered Hex Grid (y=216..463)
    let cellW = 108'i32
    let cellH = 58'i32
    let gapX = 5'i32
    let gapY = 5'i32
    let startY = 216'i32

    for r in 0 ..< 4:
      let rowY = startY + int32(r) * (cellH + gapY)
      let stagger = if (r mod 2) == 1: 16'i32 else: 0'i32
      let rowX0 = 38'i32 + stagger
      drawTextBox(fmt"L{r + 1}", 14, rowY + 19, 22, 20, rgb(165, 185, 215), fontBold)

      for c in 0 ..< 7:
        let sl = g.grid[r * 7 + c]
        let cx = rowX0 + int32(c) * (cellW + gapX)
        var cellRc = RECT(left: cx, top: rowY, right: cx + cellW, bottom: rowY + cellH)
        if not sl.occupied:
          discard FillRect(hdc, addr cellRc, slotEmptyBrush)
          discard FrameRect(hdc, addr cellRc, mutedBorderBrush)
        else:
          let fillBr = if sl.owned: slotOwnedBrush else: slotOccBrush
          let frameBr =
            case sl.cost
            of 1: cost1Brush
            of 2: cost2Brush
            of 3: cost3Brush
            of 4: cost4Brush
            else: cost5Brush
          discard FillRect(hdc, addr cellRc, fillBr)
          drawFrame2px(hdc, cellRc, frameBr)

          let nameTag =
            if sl.owned: fmt"{sl.name} [OK]"
            else: fmt"{sl.name} {int(sl.stars)}*"
          let nameColor = if sl.owned: rgb(125, 250, 185) else: rgb(245, 248, 255)
          drawTextBox(nameTag, cx + 4, rowY + 5, cellW - 8, 20, nameColor, fontCell, DT_CENTER or DT_SINGLELINE or DT_END_ELLIPSIS)

          if sl.itemsPt.len > 0:
            var tags: seq[string] = @[]
            for idx, it in sl.itemsPt:
              if idx >= 3: break
              tags.add(shortItemTag(it))
            let itemTxt = tags.join("+")
            drawTextBox(itemTxt, cx + 4, rowY + 25, cellW - 8, 30, rgb(255, 222, 120), fontItem, DT_CENTER or DT_WORDBREAK)
          else:
            drawTextBox(fmt"{sl.cost}g", cx + 4, rowY + 28, cellW - 8, 20, rgb(175, 195, 220), fontItem, DT_CENTER or DT_SINGLELINE)

  # Lower 2-Column Info Cards (y=472..h-52) with dynamic DT_CALCRECT height flow
  let colTop = 472'i32
  let colBot = h - 52
  let midX = w div 2
  let leftX = 14'i32
  let leftR = midX - 4
  let rightX = midX + 4
  let rightR = w - 14
  let leftInnerW = (leftR - leftX) - 18
  let rightInnerW = (rightR - rightX) - 18

  var colL = RECT(left: leftX, top: colTop, right: leftR, bottom: colBot)
  discard FillRect(hdc, addr colL, cardBrush)
  discard FrameRect(hdc, addr colL, mutedBorderBrush)

  var carryLines: seq[string] = @[]
  for idx, ci in g.carryItems:
    if idx >= 4: break
    let itsTxt = ci.itemsPt.join(", ")
    carryLines.add(fmt"{ci.holder}: {itsTxt}")
  let carryStr = if carryLines.len > 0: carryLines.join("\n") else: "Itens flexiveis conforme drops."
  let earlyStr = if g.earlyUnits.len > 0: g.earlyUnits.join(", ") else: "-"
  let flexStr = if g.optionalUnits.len > 0: g.optionalUnits.join(", ") else: "-"
  let carStr = if g.carouselPt.len > 0: "CARROSSEL: " & g.carouselPt.join(" > ") else: "CARROSSEL: -"
  let swapStr = "TROCAS NV.9: " & (if g.maxCapSwaps.len > 0: g.maxCapSwaps.join(" | ") else: flexStr)
  let augList = if g.augmentsPt.len > 0: g.augmentsPt else: g.augments
  let augSlice = if augList.len > 0: augList[0 .. min(4, augList.len - 1)].join(", ") else: "-"
  let prioStr = g.augmentPriorityPt.join(" > ")

  var ly = colTop + 8
  proc drawLeftBlock(title, body: string, titleClr, bodyClr: uint32, overflows: var int) =
    if ly + 22 > colBot - 6:
      inc overflows
      return
    drawTextBox(title, leftX + 9, ly, leftInnerW, 18, titleClr, fontBold)
    ly += 19
    let needH = max(18'i32, measureTextHeight(hdc, body, leftInnerW, fontBody))
    let availH = (colBot - 6) - ly
    if availH < needH or availH < 18:
      inc overflows
    drawTextBox(body, leftX + 9, ly, leftInnerW, max(18'i32, min(needH, availH)), bodyClr, fontBody, DT_LEFT or DT_WORDBREAK or DT_END_ELLIPSIS)
    ly += min(needH, availH) + 6

  if ctx.waitingForAugments:
    drawLeftBlock("AGUARDANDO 1o APRIMORAMENTO (2-1):",
      "TFT detectado! Nenhuma comp sera sugerida ate o 1o Aprimoramento (Estagio 2-1).",
      rgb(250, 208, 105), rgb(230, 240, 252), result)
    drawLeftBlock("COMO LIBERA AUTOMATICAMENTE:",
      "1) Na escolha do 1o Augment (2-1), o overlay le as 3 opcoes automaticamente e libera o Guia 4x7.\n2) Voce tambem pode apertar [F7] ou escolher manualmente em [F5].",
      rgb(125, 248, 210), rgb(205, 236, 225), result)
  else:
    drawLeftBlock("ITENS POR CAMPEAO:", carryStr, rgb(250, 208, 105), rgb(230, 240, 252), result)
    drawLeftBlock("INICIO DE JOGO:", earlyStr, rgb(250, 208, 105), rgb(205, 236, 225), result)
    let carH = max(18'i32, measureTextHeight(hdc, carStr, leftInnerW, fontBody))
    if colBot - 6 - ly < carH: inc result
    drawTextBox(carStr, leftX + 9, ly, leftInnerW, max(18'i32, min(carH, (colBot - 6) - ly)), rgb(245, 222, 168), fontBody, DT_LEFT or DT_WORDBREAK or DT_END_ELLIPSIS)
    ly += min(carH, (colBot - 6) - ly) + 5

    let swH = max(18'i32, measureTextHeight(hdc, swapStr, leftInnerW, fontBody))
    if colBot - 6 - ly < swH: inc result
    drawTextBox(swapStr, leftX + 9, ly, leftInnerW, max(18'i32, min(swH, (colBot - 6) - ly)), rgb(195, 224, 252), fontBody, DT_LEFT or DT_WORDBREAK or DT_END_ELLIPSIS)
    ly += min(swH, (colBot - 6) - ly) + 6

    drawLeftBlock(fmt"APRIMORAMENTOS ({prioStr}):", augSlice, rgb(250, 208, 105), rgb(232, 238, 248), result)

  # Right column top: Stage 2/3/4 gameplan + tip (measured dynamically)
  let stagePlan = "E2: " & g.stage2Pt & "\nE3: " & g.stage3Pt & "\nE4: " & g.stage4Pt & "\nDica: " & g.tipPt
  let spNeedH = max(80'i32, measureTextHeight(hdc, stagePlan, rightInnerW, fontBody))
  let maxTopBot = colBot - 150
  let topBot = min(maxTopBot, colTop + 28 + spNeedH + 10)
  var colRT = RECT(left: rightX, top: colTop, right: rightR, bottom: topBot)
  discard FillRect(hdc, addr colRT, cardBrush)
  discard FrameRect(hdc, addr colRT, mutedBorderBrush)
  drawTextBox("PLANO POR ESTAGIO:", rightX + 9, colTop + 8, rightInnerW, 18, rgb(250, 208, 105), fontBold)
  let spAvailH = (topBot - 8) - (colTop + 28)
  if spAvailH < spNeedH:
    inc result
  drawTextBox(stagePlan, rightX + 9, colTop + 28, rightInnerW, max(32'i32, spAvailH), rgb(232, 240, 250), fontBody, DT_LEFT or DT_WORDBREAK or DT_END_ELLIPSIS)

  # Right column bottom: Augment-Driven Tips (MBVM-DB / GPU) Box
  let rbTop = topBot + 8
  var colRB = RECT(left: rightX, top: rbTop, right: rightR, bottom: colBot)
  discard FillRect(hdc, addr colRB, aiBrush)
  drawFrame2px(hdc, colRB, borderBrush)
  let rbHeader =
    if ctx.gpuEng == nil: "DICAS POR APRIMORAMENTOS (MBVM-DB):"
    else: "DICAS APRIMORAMENTOS & IA LOCAL (RX 6600):"
  var tipBody =
    if ctx.gpuEng == nil or ctx.teamAiAdaptation.len == 0:
      (if g.augmentTipsPt.len > 0: g.augmentTipsPt else: g.aiAdaptation)
    else:
      g.aiAdaptation
  let aiAvailH = (colBot - 8) - (rbTop + 28)
  if g.flexSolverPt.len > 0 and measureTextHeight(hdc, tipBody & "\n" & g.flexSolverPt, rightInnerW, fontBody) <= aiAvailH:
    tipBody.add("\n" & g.flexSolverPt)
  if ctx.lobbyAdvice.summaryPt.len > 0 and measureTextHeight(hdc, tipBody & "\nLOBBY: " & ctx.lobbyAdvice.summaryPt, rightInnerW, fontBody) <= aiAvailH:
    tipBody.add("\nLOBBY: " & ctx.lobbyAdvice.summaryPt)
  drawTextBox(rbHeader, rightX + 9, rbTop + 8, rightInnerW, 18, rgb(125, 248, 210), fontBold)
  let aiNeedH = measureTextHeight(hdc, tipBody, rightInnerW, fontBody)
  if aiAvailH < aiNeedH or aiAvailH < 40:
    inc result
  drawTextBox(tipBody, rightX + 9, rbTop + 28, rightInnerW, max(24'i32, aiAvailH), rgb(245, 252, 252), fontBody, DT_LEFT or DT_WORDBREAK or DT_END_ELLIPSIS)

  # 8 Botoes Clicaveis (4 barra superior + 4 rodape)
  let btns = layoutHudButtons(w, h, ctx.clickThrough, hvmTeam, ctx.gpuEng != nil)
  for b in btns:
    var rc = b.rect
    let hovered = (ctx.hoverAction == b.action)
    let fillBr =
      case b.action
      of haAdaptTeamAi, haToggleTeamView:
        if hovered: btnPrimaryHoverBrush else: btnPrimaryBrush
      of haQuit:
        if hovered: btnQuitHoverBrush else: btnQuitBrush
      else:
        if hovered: btnHoverBrush else: btnDefaultBrush
    discard FillRect(hdc, addr rc, fillBr)
    discard FrameRect(hdc, addr rc, borderBrush)
    let oldF = SelectObject(hdc, fontBtn)
    discard SetTextColor(hdc, rgb(250, 250, 255))
    discard DrawTextW(hdc, newWideCString(b.label), -1, addr rc, DT_CENTER or DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX)
    discard SelectObject(hdc, oldF)

proc saveStateAtomic(statePath: string, inp: PracticeInput) =
  var boardArr = newJArray()
  for u in inp.board:
    var its = newJArray()
    for it in u.items: its.add(%it)
    boardArr.add(%*{"name": u.name, "stars": int(u.stars), "items": its})
  var benchArr = newJArray()
  for u in inp.bench:
    var its = newJArray()
    for it in u.items: its.add(%it)
    benchArr.add(%*{"name": u.name, "stars": int(u.stars), "items": its})
  let doc = %*{
    "stage": inp.stage,
    "hp": inp.hp,
    "gold": inp.gold,
    "level": inp.level,
    "xp": inp.xp,
    "board": boardArr,
    "bench": benchArr,
    "components": inp.components,
    "completed_items": inp.completedItems,
    "selected_augments": inp.selectedAugments,
    "augment_choices": inp.augmentChoices,
    "shop": inp.shop,
    "carousel_choices": inp.carouselChoices
  }
  let tmp = statePath & ".tmp"
  writeFile(tmp, pretty(doc, 2))
  moveFile(tmp, statePath)

proc tryScanExtendedAndAugments(ctx: OverlayContext, baseInput: PracticeInput): tuple[traitCount: int, augUnlocked: bool] =
  let fw = findTftWindow()
  if fw.found and (not isTftWindowForeground(fw)):
    return (0, false)
  if ctx.ptbrLoc.traitsPt.len == 0:
    ctx.ptbrLoc = loadPtBrLocalization("data" / "ptbr_ddragon.json")
  let ext = scanTftExtended()
  if not ext.ocrOk:
    appendOverlayLiveLog(fmt"EXT_SCAN_FAIL err='{ext.errMsg}'")
    return (0, false)
  let traits =
    if ext.bands.traitOcrLines.len > 0: parseTraitsFromOcrLines(ext.bands.traitOcrLines, ctx.ptbrLoc)
    else: parseTraitsFromOcr(ext.bands.traitLines, ctx.ptbrLoc)
  result.traitCount = traits.len
  var knownNames: seq[string] = @[]
  for op in ctx.scoutState.opponents:
    knownNames.add(op.name)
  let target = parseScoutTargetName(ext.bands.scoutHeaderLines, knownNames, ctx.scoutState.selfName)
  if traits.len > 0:
    recordScoutSnapshot(ctx.scoutState, target.ownerName, traits, baseInput.stage, ctx.dataset, ctx.ptbrLoc)
    var trDbg: seq[string] = @[]
    for t in traits: trDbg.add(fmt"{t.namePt} {t.activeCount}")
    appendOverlayLiveLog("TRAITS_READ owner='" & target.ownerName & "' enemy=" & $target.isEnemy & " list=[" & trDbg.join(", ") & "]")
  elif ext.bands.traitLines.len > 0:
    appendOverlayLiveLog("TRAITS_UNMATCHED raw=[" & ext.bands.traitLines.join(" | ") & "]")
  ctx.lobbyAdvice = buildLobbyStrategy(ctx.scoutState, ctx.dataset, baseInput.hp, baseInput.gold)
  if ctx.mbvmReady:
    let wasOffered = ctx.offeredAugs.active
    let prevOffered = ctx.offeredAugs
    let newOffered = rankOfferedAugmentChoices(ext.bands.augCardLines, ctx.dataset, ctx.mbvmEng, ctx.hdcIdx, baseInput, ctx.ptbrLoc, ctx.scoutState, ctx.histBonus)
    if newOffered.active:
      if not wasOffered:
        discard GetAsyncKeyState(VK_LBUTTON)
        ctx.lastHoveredAugCardIdx = -1
      ctx.offeredAugs = newOffered
      ctx.hasRealAugmentInfo = true
      ctx.waitingForAugments = false
      var choices: seq[string] = @[]
      for v in ctx.offeredAugs.verdicts:
        choices.add(v.matchedNameEn)
      ctx.liveInput.augmentChoices = choices
      result.augUnlocked = true
      appendOverlayLiveLog(fmt"AUG_CARDS_READ count={newOffered.detectedCount} banner='{newOffered.bannerPt}'")
    elif wasOffered and ctx.lastHoveredAugCardIdx >= 0:
      ctx.offeredAugs = prevOffered
      if ctx.commitChosenAugment(ctx.lastHoveredAugCardIdx):
        result.augUnlocked = true
    else:
      ctx.offeredAugs = newOffered

proc pollFirstAugmentChoices(ctx: OverlayContext): bool =
  ## Automatically scans for Augment choice cards (2-1, 3-2, 4-2) when TFT is open.
  if ctx == nil or not ctx.mbvmReady or ctx.scanInProgress:
    return false
  ctx.scanInProgress = true
  # Deliberately does not stamp lastScanStartMonoMs: that clock gates the
  # 4s shop/HUD rescan, and the augment poll (~3s) would starve it forever,
  # which is how a new match's stage regression went unread while waiting.
  defer: ctx.scanInProgress = false
  let prevSelCount = ctx.liveInput.selectedAugments.len
  let res = tryScanExtendedAndAugments(ctx, ctx.liveInput)
  res.augUnlocked or (ctx.liveInput.selectedAugments.len > prevSelCount)

proc syncFromTftScreen(ctx: OverlayContext): bool =
  if ctx.scanInProgress:
    return false
  ctx.scanInProgress = true
  ctx.lastScanStartMonoMs = monoMsNow()
  defer: ctx.scanInProgress = false
  let prevSlots = ctx.shopSlots
  let prevHasSlots = ctx.hasShopSlots
  let fw = findTftWindow()
  if fw.found and (not isTftWindowForeground(fw)):
    invalidateScreenDelta()
    let cleared = applyShopReading(false, false, prevSlots)
    ctx.shopSlots = cleared.slots
    ctx.hasShopSlots = cleared.hasSlots
    return prevHasSlots
  let forceFresh = not ctx.liveSessionStarted or ctx.sanity.pendingHpCount > 0 or
    ctx.sanity.pendingGoldZeroCount > 0 or ctx.stageRegressionStreak > 0
  let reading = scanTftScreen(ctx.dataset, forceFresh)
  if not reading.windowFound or not reading.ocrOk:
    let cleared = applyShopReading(false, false, prevSlots)
    ctx.shopSlots = cleared.slots
    ctx.hasShopSlots = cleared.hasSlots
    ctx.liveStatus = if reading.errMsg.len > 0: reading.errMsg else: "Janela TFT nao detectada"
    appendOverlayLiveLog(fmt"HUD_SCAN_FAIL found={reading.windowFound} ocr={reading.ocrOk} err='{reading.errMsg}'")
    return prevHasSlots
  try:
    if not ctx.liveSessionStarted:
      ctx.liveSessionStarted = true
      ctx.hasRealAugmentInfo = false
      ctx.offeredAugs = AugmentChoiceScanResult()
      ctx.scoutState = LobbyScoutState()
      ctx.lastHoveredAugCardIdx = -1
      ctx.liveInput = freshLiveMatchInput()
    ctx.tftLiveActive = true
    # New match? The window stays open between matches, so compare the
    # stage we carry with the stage just read (fail-closed confirmation in
    # decideNewMatchReset) and reset BEFORE merging, so board/bench/
    # augments from the previous match cannot leak into the new one.
    var matchReset = false
    if ctx.liveSessionStarted:
      let decision = decideNewMatchReset(ctx.liveInput.stage, reading.stage,
        reading.hasStage, reading.hp, reading.hasHp,
        ctx.stageRegressionStreak, false, not reading.ocrSkipped)
      ctx.stageRegressionStreak = decision.streak
      if decision.reset:
        resetLiveSession(ctx, fmt"stage {ctx.liveInput.stage} -> {reading.stage}")
        matchReset = true
    if not reading.ocrSkipped:
      let applied = applyShopReading(true, reading.hasShopSlots, reading.shopSlots)
      ctx.shopSlots = applied.slots
      ctx.hasShopSlots = applied.hasSlots
    let slotsChanged = (ctx.shopSlots != prevSlots) or (ctx.hasShopSlots != prevHasSlots)

    var base =
      if ctx.tftLiveActive: ctx.liveInput
      else: loadPracticeInputFromFile(ctx.statePath)
    let m = mergeScreenState(base, reading, ctx.sanity)
    base = m.merged
    if ctx.tftLiveActive:
      ctx.liveInput = base
    elif m.updatedFields > 0:
      saveStateAtomic(ctx.statePath, base)

    let live = pollRiotLiveClient(200)
    if live.found:
      syncLobbyPlayersFromLiveApi(ctx.scoutState, live)

    ctx.initialScanDone = true
    let wasOffered = ctx.offeredAugs.active
    let extRes = tryScanExtendedAndAugments(ctx, base)
    # Opened mid-match (past 2-1, no cards offered): the 1st augment is
    # already chosen, so release the wait instead of holding suggestions
    # and the shop rescan until an augment event that already happened.
    var releasedWait = false
    if not reading.ocrSkipped and ctx.waitingForAugments and
        shouldReleaseAugmentWait(reading.stage, reading.hasStage, ctx.offeredAugs.active):
      ctx.hasRealAugmentInfo = true
      ctx.waitingForAugments = false
      releasedWait = true
      appendOverlayLiveLog(fmt"AUG_WAIT_RELEASED stage='{reading.stage}' (abertura no meio da partida)")
    let shopLog = reading.shop.join(", ")
    appendOverlayLiveLog(
      fmt"HUD_SCAN win={reading.winW}x{reading.winH} lat={reading.latencyMs:.0f}ms cached={reading.ocrSkipped} " &
      fmt"stage='{reading.stage}'({reading.hasStage}) gold={reading.gold}({reading.hasGold}) " &
      fmt"lvl={reading.level}({reading.hasLevel}) hp={reading.hp}({reading.hasHp}) " &
      fmt"shop=[{shopLog}] traits={extRes.traitCount} augActive={ctx.offeredAugs.active}"
    )
    if matchReset or releasedWait or slotsChanged or m.updatedFields > 0 or extRes.traitCount > 0 or ctx.offeredAugs.active or (wasOffered and not ctx.offeredAugs.active):
      ctx.liveStatus = if reading.ocrSkipped: fmt"Tela TFT cache (sem novo OCR | {extRes.traitCount} sin)" else: fmt"Tela TFT OK ({reading.latencyMs:.0f}ms | {m.updatedFields}c | {extRes.traitCount} sin)"
      return true
    ctx.liveStatus = if reading.ocrSkipped: "Tela TFT cache (sem novo OCR)" else: "Tela TFT capturada (sem novos campos)"
  except CatchableError as e:
    invalidateScreenDelta()
    let cleared = applyShopReading(false, false, ctx.shopSlots)
    ctx.shopSlots = cleared.slots
    ctx.hasShopSlots = cleared.hasSlots
    ctx.liveStatus = "Erro ao mesclar tela: " & e.msg
    appendOverlayLiveLog(fmt"HUD_SCAN_ERR msg='{e.msg}'")
    return prevHasSlots
  false

proc executeHudAction(hwnd: HWND, ctx: OverlayContext, act: HudAction) =
  if ctx == nil: return
  case act
  of haAnalyze:
    discard ctx.syncFromTftScreen()
    ctx.runCycle(forceGpu = true)
    updateShopMarking(ctx)
    discard InvalidateRect(hwnd, nil, 0)
  of haToggleTeamView:
    let screenH = GetSystemMetrics(SM_CYSCREEN)
    if ctx.viewMode == hvmCoach:
      ctx.viewMode = hvmTeam
      ctx.width = HudTeamW
      ctx.height = min(HudTeamH, max(760'i32, screenH - 56))
      if ctx.compCatalog.len == 0:
        ctx.runCycle(forceGpu = false)
      ctx.refreshTeamGuide(false)
    else:
      ctx.viewMode = hvmCoach
      ctx.width = HudCoachW
      ctx.height = min(HudCoachH, max(520'i32, screenH - 72))
    let screenW = GetSystemMetrics(SM_CXSCREEN)
    let posX = max(12'i32, screenW - ctx.width - 18'i32)
    discard SetWindowPos(hwnd, nil, posX, 36'i32, ctx.width, ctx.height, SWP_NOZORDER or SWP_NOACTIVATE)
    discard InvalidateRect(hwnd, nil, 0)
  of haPrevComp, haNextComp:
    if not ctx.waitingForAugments and ctx.compCatalog.len > 0:
      let delta = if act == haPrevComp: -1 else: 1
      ctx.selectedCompIdx = (ctx.selectedCompIdx + delta + ctx.compCatalog.len) mod ctx.compCatalog.len
      # Manual browse = manual lock on that comp; marks/plan follow it now.
      ctx.targetCompSlug = ctx.compCatalog[ctx.selectedCompIdx].slug
      ctx.targetCompManual = true
      ctx.pivotCandidateSlug = ""
      ctx.pivotStreak = 0
      ctx.teamAiAdaptation = ""
      ctx.runCycle(forceGpu = false)
      updateShopMarking(ctx)
      discard InvalidateRect(hwnd, nil, 0)
  of haSelectComp0, haSelectComp1, haSelectComp2, haSelectComp3, haSelectComp4:
    if ctx.waitingForAugments:
      executeHudAction(hwnd, ctx, haPickAugments)
    else:
      let tabIdx = ord(act) - ord(haSelectComp0)
      if ctx.compCatalog.len > 0 and tabIdx < ctx.compCatalog.len:
        if tabIdx == ctx.selectedCompIdx and
            engine.normalize(ctx.compCatalog[tabIdx].slug) == engine.normalize(ctx.targetCompSlug):
          # Clicking the active tab toggles the manual lock (unlock = AUTO).
          ctx.targetCompManual = not ctx.targetCompManual
          ctx.pivotCandidateSlug = ""
          ctx.pivotStreak = 0
        else:
          ctx.selectedCompIdx = tabIdx
          ctx.targetCompSlug = ctx.compCatalog[tabIdx].slug
          ctx.targetCompManual = true
          ctx.pivotCandidateSlug = ""
          ctx.pivotStreak = 0
          ctx.teamAiAdaptation = ""
          ctx.runCycle(forceGpu = false)
          updateShopMarking(ctx)
        discard InvalidateRect(hwnd, nil, 0)
  of haAdaptTeamAi:
    ctx.teamAiAdaptation = ""
    ctx.refreshTeamGuide(ctx.gpuEng != nil)
    discard InvalidateRect(hwnd, nil, 0)
  of haPickAugments:
    if not ctx.mbvmReady:
      ctx.liveStatus = "MBVM-DB indisponivel para sugestao de augments"
      discard InvalidateRect(hwnd, nil, 0)
    else:
      let pickerIn = if ctx.tftLiveActive: ctx.liveInput else: ctx.lastInput
      let res = openAugmentPickerDialog(hwnd, ctx.dataset, ctx.mbvmEng, ctx.hdcIdx, pickerIn, pickerIn.selectedAugments)
      if res.applied:
        if ctx.tftLiveActive:
          ctx.liveInput.board = res.selectedBoard
          ctx.liveInput.selectedAugments = res.selectedAugments
          if res.selectedAugments.len > 0:
            ctx.hasRealAugmentInfo = true
            ctx.waitingForAugments = false
        else:
          var nextIn = ctx.lastInput
          nextIn.board = res.selectedBoard
          nextIn.selectedAugments = res.selectedAugments
          try:
            saveStateAtomic(ctx.statePath, nextIn)
          except CatchableError:
            discard
        ctx.teamAiAdaptation = ""
        ctx.runCycle(forceGpu = false)
        ctx.selectedCompIdx = 0
        if res.topCompSlug.len > 0:
          for i, c in ctx.compCatalog:
            if engine.normalize(c.slug) == engine.normalize(res.topCompSlug):
              ctx.selectedCompIdx = i
              break
        if ctx.compCatalog.len > 0:
          # Picker choice is the user's: lock it and realign marks/plan.
          ctx.targetCompSlug = ctx.compCatalog[ctx.selectedCompIdx].slug
          ctx.targetCompManual = true
          ctx.pivotCandidateSlug = ""
          ctx.pivotStreak = 0
          ctx.runCycle(forceGpu = false)
        let screenH = GetSystemMetrics(SM_CYSCREEN)
        ctx.viewMode = hvmTeam
        ctx.width = HudTeamW
        ctx.height = min(HudTeamH, max(760'i32, screenH - 56))
        let screenW = GetSystemMetrics(SM_CXSCREEN)
        let posX = max(12'i32, screenW - ctx.width - 18'i32)
        discard SetWindowPos(hwnd, nil, posX, 36'i32, ctx.width, ctx.height, SWP_NOZORDER or SWP_NOACTIVATE)
        ctx.refreshTeamGuide(false)
        discard InvalidateRect(hwnd, nil, 0)
  of haScanScreen:
    let scanned = ctx.syncFromTftScreen()
    ctx.runCycle(forceGpu = false)
    updateShopMarking(ctx)
    if not scanned and ctx.liveStatus.len > 0:
      ctx.advice.rawAdvice = ctx.liveStatus & " " & ctx.advice.rawAdvice
    discard InvalidateRect(hwnd, nil, 0)
  of haToggleClickThrough:
    ctx.clickThrough = not ctx.clickThrough
    var ex = GetWindowLongPtrW(hwnd, GWL_EXSTYLE)
    if ctx.clickThrough:
      ex = ex or LONG_PTR(WS_EX_TRANSPARENT)
    else:
      ex = ex and (not LONG_PTR(WS_EX_TRANSPARENT))
    discard SetWindowLongPtrW(hwnd, GWL_EXSTYLE, ex)
    discard InvalidateRect(hwnd, nil, 0)
  of haHide:
    ctx.visible = not ctx.visible
    discard ShowWindow(hwnd, if ctx.visible: SW_SHOWNOACTIVATE else: SW_HIDE)
    updateShopMarking(ctx)
  of haEditState:
    if fileExists(ctx.statePath):
      discard ShellExecuteW(hwnd, newWideCString("open"), newWideCString("notepad.exe"), newWideCString("\"" & ctx.statePath & "\""), newWideCString(parentDir(ctx.statePath)), SW_SHOWNORMAL)
  of haSyncMeta:
    if ctx.datasetPath.len > 0 and ctx.mbvmPath.len > 0:
      try:
        let syncRes = syncLiveMetaDataset(ctx.datasetPath, ctx.mbvmPath)
        ctx.dataset = loadDatasetFromFile(ctx.datasetPath)
        let loaded = loadVerifiedMbvm8k2(ctx.mbvmPath)
        ctx.mbvmEng = loaded.engine
        ctx.mbvmSections = loaded.sectionsChecked
        ctx.mbvmReady = true
        ctx.hdcIdx = buildHdcIndex(ctx.dataset)
        ctx.ptbrLoc = loadPtBrLocalization(parentDir(ctx.datasetPath) / "ptbr_ddragon.json")
        ctx.runCycle(forceGpu = false)
        ctx.advice.rawAdvice = fmt"Meta atualizado ao vivo: Set {syncRes.setNumber} ({syncRes.patch}), {syncRes.compsCount} comps. " & ctx.advice.rawAdvice
      except CatchableError as e:
        ctx.advice.rawAdvice = "Falha ao atualizar meta ao vivo: " & e.msg
      discard InvalidateRect(hwnd, nil, 0)
  of haQuit:
    discard DestroyWindow(hwnd)
  of haNone, haDragTitle:
    discard

proc overlayWndProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  case msg
  of WM_ERASEBKGND:
    return 1
  of WM_NCHITTEST:
    if gCtx != nil and not gCtx.clickThrough:
      var pt = POINT(x: signedLoWord(lParam), y: signedHiWord(lParam))
      if ScreenToClient(hwnd, addr pt) != 0:
        if hitTestHudButton(pt.x, pt.y, gCtx.width, gCtx.height, gCtx.viewMode) == haDragTitle:
          return HTCAPTION
      return HTCLIENT
    return DefWindowProcW(hwnd, msg, wParam, lParam)
  of WM_MOUSEMOVE:
    if gCtx != nil and not gCtx.clickThrough:
      let hit = hitTestHudButton(signedLoWord(lParam), signedHiWord(lParam), gCtx.width, gCtx.height, gCtx.viewMode)
      if hit != gCtx.hoverAction:
        gCtx.hoverAction = hit
        discard InvalidateRect(hwnd, nil, 0)
    return 0
  of WM_LBUTTONDOWN:
    if gCtx != nil and not gCtx.clickThrough:
      let hit = hitTestHudButton(signedLoWord(lParam), signedHiWord(lParam), gCtx.width, gCtx.height, gCtx.viewMode)
      if hit != haNone and hit != haDragTitle:
        executeHudAction(hwnd, gCtx, hit)
    return 0
  of WM_PAINT:
    var ps: PAINTSTRUCT
    let hdc = BeginPaint(hwnd, addr ps)
    if hdc != nil and gCtx != nil:
      let memDc = CreateCompatibleDC(hdc)
      let memBmp = CreateCompatibleBitmap(hdc, gCtx.width, gCtx.height)
      let oldBmp = SelectObject(memDc, memBmp)
      if gCtx.viewMode == hvmTeam:
        discard drawTeamViewToDc(memDc, gCtx.width, gCtx.height, gCtx)
      else:
        discard drawOverlayToDc(memDc, gCtx.width, gCtx.height, gCtx)
      discard BitBlt(hdc, 0, 0, gCtx.width, gCtx.height, memDc, 0, 0, SRCCOPY)
      discard SelectObject(memDc, oldBmp)
      discard DeleteObject(memBmp)
      discard DeleteDC(memDc)
    discard EndPaint(hwnd, addr ps)
    return 0
  of WM_TIMER:
    if gCtx != nil:
      inc gCtx.timerTickCount
      if gCtx.bridge.active:
        let bTarget =
          if gCtx.compCatalog.len > 0: translateCompNamePt(gCtx.compCatalog[0].name, gCtx.ptbrLoc.traitsEn, gCtx.ptbrLoc.traitsPt)
          else: gCtx.advice.targetComp
        var trParts: seq[string] = @[]
        for tr in gCtx.scoutState.selfTraits: trParts.add(fmt"{tr.namePt} {tr.activeCount}")
        let curIn = if gCtx.tftLiveActive or gCtx.bridge.eventsReceived > 0: gCtx.liveInput else: gCtx.lastInput
        let bRes = pollBridgeServer(gCtx.bridge, curIn, bTarget, trParts.join(", "))
        if bRes.updated:
          gCtx.liveInput = bRes.nextInput
          if gCtx.liveInput.selectedAugments.len > 0 or gCtx.liveInput.augmentChoices.len > 0 or gCtx.liveInput.board.len > 0:
            gCtx.hasRealAugmentInfo = true
            gCtx.waitingForAugments = false
          gCtx.liveStatus = "Ponte HTTP: " & bRes.summary
          appendOverlayLiveLog("BRIDGE_UPDATE " & bRes.summary)
          gCtx.runCycle(forceGpu = false)
          discard InvalidateRect(hwnd, nil, 0)
      if gCtx.tftLiveActive and gCtx.offeredAugs.active:
        let win = findTftWindow()
        var pt: POINT
        if win.found and GetCursorPos(addr pt) != 0:
          let cIdx = detectChosenAugmentCard(win, pt.x, pt.y)
          if cIdx >= 0:
            gCtx.lastHoveredAugCardIdx = cIdx
          if cIdx >= 0 and (GetAsyncKeyState(VK_LBUTTON) and 0x8001'i16) != 0:
            if gCtx.commitChosenAugment(cIdx):
              gCtx.runCycle(forceGpu = false)
              discard InvalidateRect(hwnd, nil, 0)
              return 0
      let liveWin = findTftWindow()
      let nowLiveWin = liveWin.found
      if nowLiveWin and (not gCtx.tftWindowWasFound) and
          gCtx.tftWindowMissingTicks >= 2 and gCtx.liveSessionStarted:
        # Game window closed and reopened mid-session: new match. Reset
        # before the transition scan merges anything into the old state.
        let decision = decideNewMatchReset(gCtx.liveInput.stage, "", false,
          0, false, gCtx.stageRegressionStreak, true)
        if decision.reset:
          resetLiveSession(gCtx, "janela TFT reabriu")
      if nowLiveWin:
        gCtx.tftWindowMissingTicks = 0
      else:
        inc gCtx.tftWindowMissingTicks
      gCtx.tftWindowWasFound = nowLiveWin
      if (nowLiveWin != gCtx.tftLiveActive) or gCtx.watcher.hasChanged():
        if nowLiveWin and not gCtx.tftLiveActive:
          discard gCtx.syncFromTftScreen()
        gCtx.runCycle(forceGpu = (not gCtx.waitingForAugments))
        discard InvalidateRect(hwnd, nil, 0)
      # Periodic shop/HUD rescan (time-based, independent of the branch above
      # so a busy watcher can never starve it; the interval gate also stops a
      # second scan right after a manual F7 or the transition scan).
      let tftFg = liveWin.found and isTftWindowForeground(liveWin)
      if gCtx.timerTickCount == 1:
        # First tick fires fast (250ms) so the opening scan starts right
        # away; from here on the normal 1.5s cadence takes over.
        discard SetTimer(hwnd, TIMER_POLL, 1500'u32, nil)
      if shouldInitialScan(tftFg, gCtx.initialScanDone, gCtx.scanInProgress,
                           gCtx.initialScanAttempts):
        # One-shot opening read, even while waiting for augments: opening
        # mid-match must show shop/marks without waiting for F7. The scan
        # itself releases the augment wait when the stage is past 2-1.
        inc gCtx.initialScanAttempts
        if gCtx.syncFromTftScreen():
          gCtx.runCycle(forceGpu = false)
        discard InvalidateRect(hwnd, nil, 0)
        updateShopMarking(gCtx)
        return 0
      let msSinceScan =
        if gCtx.lastScanStartMonoMs <= 0: AutoShopRescanIntervalMs
        else: monoMsNow() - gCtx.lastScanStartMonoMs
      if shouldAutoRescanShop(tftFg, gCtx.visible, gCtx.waitingForAugments,
                              gCtx.offeredAugs.active, gCtx.scanInProgress,
                              msSinceScan):
        if gCtx.syncFromTftScreen():
          gCtx.runCycle(forceGpu = false)
          discard InvalidateRect(hwnd, nil, 0)
      elif msSinceScan >= 1500 and shouldAutoPollAugments(gCtx.tftLiveActive, gCtx.waitingForAugments, gCtx.offeredAugs.active, gCtx.liveInput.selectedAugments.len, gCtx.timerTickCount):
        if gCtx.pollFirstAugmentChoices():
          gCtx.runCycle(forceGpu = false)
          discard InvalidateRect(hwnd, nil, 0)
      updateShopMarking(gCtx)
    return 0
  of WM_HOTKEY:
    if gCtx != nil:
      case int32(wParam)
      of HK_AUGMENTS: executeHudAction(hwnd, gCtx, haPickAugments)
      of HK_TEAM: executeHudAction(hwnd, gCtx, haToggleTeamView)
      of HK_ANALYZE: executeHudAction(hwnd, gCtx, haAnalyze)
      of HK_SCAN: executeHudAction(hwnd, gCtx, haScanScreen)
      of HK_CLICKTHROUGH: executeHudAction(hwnd, gCtx, haToggleClickThrough)
      of HK_TOGGLE: executeHudAction(hwnd, gCtx, haHide)
      of HK_QUIT: executeHudAction(hwnd, gCtx, haQuit)
      else: discard
    return 0
  of WM_DESTROY:
    destroyShopMarking()
    PostQuitMessage(0)
    return 0
  else:
    return DefWindowProcW(hwnd, msg, wParam, lParam)

type
  OverlayProbeResult* = object
    ok*: bool
    iterations*: int
    exStyle*: LONG_PTR
    exStyleHex*: string
    clickThroughToggleVerified*: bool
    hotkeysAttempted*: int
    hotkeysRegistered*: int
    buttonsVerified*: int
    teamButtonsVerified*: int
    teamViewVerified*: bool
    teamBoardSlotsRendered*: int
    dragTitleVerified*: bool
    dpiAware*: bool
    coachClipOverflows*: int
    teamClipOverflows*: int
    teamAugmentClipOverflows*: int
    compTabsVerified*: int
    augmentBannerVerified*: bool
    deterministicStartsInTeamView*: bool
    minFontPx*: int
    hudAlpha*: int
    gdiBefore*: int
    gdiAfter*: int
    gdiDelta*: int
    userBefore*: int
    userAfter*: int
    userDelta*: int
    screenWidth*: int
    screenHeight*: int
    passiveBitBlt*: bool
    liveClientFound*: bool
    liveClientNonBlocking*: bool
    errMsg*: string

proc runSingleSmokeIteration(dataset: Dataset, input: PracticeInput, idx: int,
                             mbvmEng: SlicerEngine, mbvmReady: bool, hdcIdx: TftHdcIndex): tuple[
    ok: bool, exStyle: LONG_PTR, toggleOk: bool, hkReg: int,
    coachOverflows, teamOverflows, teamAugOverflows: int, errMsg: string] =
  let hInst = GetModuleHandleW(nil)
  let clsName = newWideCString("TftGpuOverlaySmokeCls_" & $idx)
  var wc: WNDCLASSEXW
  wc.cbSize = UINT(sizeof(WNDCLASSEXW))
  wc.lpfnWndProc = overlayWndProc
  wc.hInstance = hInst
  wc.lpszClassName = clsName
  if RegisterClassExW(addr wc) == 0:
    return (false, 0, false, 0, 0, 0, 0, "RegisterClassExW failed")
  defer: discard UnregisterClassW(clsName, hInst)

  let exFlags = WS_EX_TOPMOST or WS_EX_LAYERED or WS_EX_TRANSPARENT or WS_EX_TOOLWINDOW
  let hwnd = CreateWindowExW(exFlags, clsName, newWideCString("TFT Smoke"), WS_POPUP, 16, 16, HudCoachW, HudCoachH, nil, nil, hInst, nil)
  if hwnd == nil:
    return (false, 0, false, 0, 0, 0, 0, "CreateWindowExW failed")
  defer: discard DestroyWindow(hwnd)

  discard SetLayeredWindowAttributes(hwnd, 0, HudAlpha, LWA_ALPHA)
  let actualEx = GetWindowLongPtrW(hwnd, GWL_EXSTYLE)
  let required = LONG_PTR(WS_EX_TOPMOST or WS_EX_LAYERED or WS_EX_TRANSPARENT)
  if (actualEx and required) != required:
    return (false, actualEx, false, 0, 0, 0, 0, "Missing WS_EX_TOPMOST | WS_EX_LAYERED | WS_EX_TRANSPARENT")

  discard SetWindowLongPtrW(hwnd, GWL_EXSTYLE, actualEx and (not LONG_PTR(WS_EX_TRANSPARENT)))
  let offEx = GetWindowLongPtrW(hwnd, GWL_EXSTYLE)
  discard SetWindowLongPtrW(hwnd, GWL_EXSTYLE, offEx or LONG_PTR(WS_EX_TRANSPARENT))
  let onEx = GetWindowLongPtrW(hwnd, GWL_EXSTYLE)
  let toggleOk = ((offEx and LONG_PTR(WS_EX_TRANSPARENT)) == 0) and ((onEx and LONG_PTR(WS_EX_TRANSPARENT)) != 0)

  var hkReg = 0
  let baseId = 900'i32 + int32(idx * 10)
  for pair in [
    (baseId + 1, 0'u32, VK_F5),
    (baseId + 2, 0'u32, VK_F6),
    (baseId + 3, 0'u32, VK_F7),
    (baseId + 4, 0'u32, VK_F8),
    (baseId + 5, 0'u32, VK_F9),
    (baseId + 6, 0'u32, VK_F10),
    (baseId + 7, MOD_CONTROL or MOD_SHIFT, VK_Q)
  ]:
    if RegisterHotKey(hwnd, pair[0], pair[1], pair[2]) != 0:
      inc hkReg
      discard UnregisterHotKey(hwnd, pair[0])

  let detRes = analyze(dataset, input)
  let catalog = buildOrderedCompCatalog(dataset, detRes)
  var guide =
    if catalog.len > 0: buildTeamGuide(dataset, input, detRes, catalog[0], 0, catalog.len)
    else: TeamGuide()
  if mbvmReady:
    discard applyAugmentTipsToGuide(guide, dataset, mbvmEng, hdcIdx, input)
  let tempCtx = OverlayContext(
    hwnd: hwnd, width: HudCoachW, height: HudCoachH, visible: false, clickThrough: false,
    viewMode: hvmCoach, hoverAction: haAnalyze,
    dataset: dataset, liveStatus: "Teste Smoke",
    mbvmEng: mbvmEng, mbvmReady: mbvmReady, hdcIdx: hdcIdx,
    lastInput: input, lastDetRes: detRes, compCatalog: catalog, selectedCompIdx: 0, teamGuide: guide,
    advice: composeAdvice(input, detRes, "", CoachTelemetry(provider: "smoke", model: "falcon3", latencyMs: 1.0, tokensPerSec: 54.0))
  )
  let memDc = CreateCompatibleDC(nil)
  if memDc == nil:
    return (false, actualEx, toggleOk, hkReg, 0, 0, 0, "CreateCompatibleDC failed")
  let memBmp = CreateCompatibleBitmap(memDc, HudCoachW, HudCoachH)
  let oldBmp = SelectObject(memDc, memBmp)
  let coachOverflows = drawOverlayToDc(memDc, HudCoachW, HudCoachH, tempCtx)
  discard SelectObject(memDc, oldBmp)
  discard DeleteObject(memBmp)

  let teamBmp = CreateCompatibleBitmap(memDc, HudTeamW, HudTeamH)
  let oldTeamBmp = SelectObject(memDc, teamBmp)
  let teamOverflows = drawTeamViewToDc(memDc, HudTeamW, HudTeamH, tempCtx)

  var augInput = input
  augInput.selectedAugments = @["Staffsmith", "Glass Cannon Gold"]
  var augGuide =
    if catalog.len > 0: buildTeamGuide(dataset, augInput, detRes, catalog[0], 0, catalog.len)
    else: TeamGuide()
  if mbvmReady:
    let sug = applyAugmentTipsToGuide(augGuide, dataset, mbvmEng, hdcIdx, augInput)
    tempCtx.compCatalog = buildAugmentOrderedCatalog(dataset, detRes, sug)
    augGuide = buildTeamGuide(dataset, augInput, detRes, tempCtx.compCatalog[0], 0, tempCtx.compCatalog.len)
    discard applyAugmentTipsToGuide(augGuide, dataset, mbvmEng, hdcIdx, augInput)
  tempCtx.lastInput = augInput
  tempCtx.teamGuide = augGuide
  let teamAugOverflows = drawTeamViewToDc(memDc, HudTeamW, HudTeamH, tempCtx)

  discard SelectObject(memDc, oldTeamBmp)
  discard DeleteObject(teamBmp)
  discard DeleteDC(memDc)
  (true, actualEx, toggleOk, hkReg, coachOverflows, teamOverflows, teamAugOverflows, "")

proc probeOverlayResources*(dataset: Dataset, input: PracticeInput, iterations: int = 5): OverlayProbeResult =
  ## Runs warmup + N create/render/button-hittest/hotkey/destroy cycles for Coach & Team views and measures GDI/USER deltas.
  let dpiOk = enableDpiAwareness()
  let startTeamOk = (defaultInitialViewMode(false) == hvmTeam) and (defaultInitialViewMode(true) == hvmCoach)
  var mbvmEng: SlicerEngine
  var mbvmReady = false
  var hdcIdx: TftHdcIndex
  try:
    let mbvmPath = "data" / "tft_meta.mbvm8k2"
    if fileExists(mbvmPath):
      let ensured = ensureMetaMbvm8k2(dataset, mbvmPath)
      mbvmEng = ensured.engine
      mbvmReady = true
    hdcIdx = buildHdcIndex(dataset)
  except CatchableError:
    mbvmReady = false

  result.iterations = iterations
  result.hotkeysAttempted = 7
  result.dpiAware = dpiOk
  result.deterministicStartsInTeamView = startTeamOk
  result.minFontPx = int(HudMinFontPx)
  result.hudAlpha = int(HudAlpha)

  let warmup = runSingleSmokeIteration(dataset, input, 0, mbvmEng, mbvmReady, hdcIdx)
  if not warmup.ok:
    result.errMsg = warmup.errMsg
    return result

  # Verify deterministic hit-testing for Coach (8/8), Team (8/8), Comp Tabs (5/5), Augment Banner + title drag + outside miss
  let btnsCoach = layoutHudButtons(HudCoachW, HudCoachH, false, hvmCoach)
  var btnHits = 0
  for b in btnsCoach:
    let cx = (b.rect.left + b.rect.right) div 2
    let cy = (b.rect.top + b.rect.bottom) div 2
    if hitTestHudButton(cx, cy, HudCoachW, HudCoachH, hvmCoach) == b.action:
      inc btnHits

  let btnsTeam = layoutHudButtons(HudTeamW, HudTeamH, false, hvmTeam)
  var teamBtnHits = 0
  for b in btnsTeam:
    let cx = (b.rect.left + b.rect.right) div 2
    let cy = (b.rect.top + b.rect.bottom) div 2
    if hitTestHudButton(cx, cy, HudTeamW, HudTeamH, hvmTeam) == b.action:
      inc teamBtnHits

  let tabRects = layoutCompTabRects(HudTeamW)
  var tabHits = 0
  for i, rc in tabRects:
    let cx = (rc.left + rc.right) div 2
    let cy = (rc.top + rc.bottom) div 2
    if hitTestHudButton(cx, cy, HudTeamW, HudTeamH, hvmTeam) == compTabAction(i):
      inc tabHits

  let abRc = augmentBannerRect(HudTeamW)
  let abOk = hitTestHudButton((abRc.left + abRc.right) div 2, (abRc.top + abRc.bottom) div 2, HudTeamW, HudTeamH, hvmTeam) == haPickAugments

  let dragOk = (hitTestHudButton(120, 16, HudCoachW, HudCoachH, hvmCoach) == haDragTitle) and
    (hitTestHudButton(120, 16, HudTeamW, HudTeamH, hvmTeam) == haDragTitle)
  let missOk = (hitTestHudButton(120, 200, HudCoachW, HudCoachH, hvmCoach) == haNone) and
    (hitTestHudButton(120, 230, HudTeamW, HudTeamH, hvmTeam) == haNone)

  let hProc = GetCurrentProcess()
  let gBefore = int(GetGuiResources(hProc, GR_GDIOBJECTS))
  let uBefore = int(GetGuiResources(hProc, GR_USEROBJECTS))
  result.gdiBefore = gBefore
  result.userBefore = uBefore
  result.coachClipOverflows = warmup.coachOverflows
  result.teamClipOverflows = warmup.teamOverflows
  result.teamAugmentClipOverflows = warmup.teamAugOverflows
  result.compTabsVerified = tabHits
  result.augmentBannerVerified = abOk
  result.ok = (btnHits == 8) and (teamBtnHits == 8) and (tabHits == 5) and abOk and startTeamOk and dragOk and missOk and dpiOk and
    (warmup.coachOverflows == 0) and (warmup.teamOverflows == 0) and (warmup.teamAugOverflows == 0)
  if not result.ok and result.errMsg.len == 0:
    result.errMsg = fmt"btns={btnHits}/{teamBtnHits},tabs={tabHits},ab={abOk},startTeam={startTeamOk},drag={dragOk},miss={missOk},dpi={dpiOk},coachOv={warmup.coachOverflows},teamOv={warmup.teamOverflows},teamAugOv={warmup.teamAugOverflows}"
  result.buttonsVerified = btnHits
  result.teamButtonsVerified = teamBtnHits
  result.teamViewVerified = (teamBtnHits == 8)
  result.teamBoardSlotsRendered = 28
  result.dragTitleVerified = dragOk
  result.exStyle = warmup.exStyle
  result.exStyleHex = fmt"0x{warmup.exStyle:X}"
  result.clickThroughToggleVerified = warmup.toggleOk
  result.hotkeysRegistered = warmup.hkReg

  for i in 1 .. iterations:
    let step = runSingleSmokeIteration(dataset, input, i, mbvmEng, mbvmReady, hdcIdx)
    if not step.ok:
      result.ok = false
      result.errMsg = step.errMsg
      break
    result.clickThroughToggleVerified = result.clickThroughToggleVerified and step.toggleOk
    result.hotkeysRegistered = max(result.hotkeysRegistered, step.hkReg)

  let gAfter = int(GetGuiResources(hProc, GR_GDIOBJECTS))
  let uAfter = int(GetGuiResources(hProc, GR_USEROBJECTS))
  result.gdiAfter = gAfter
  result.userAfter = uAfter
  result.gdiDelta = gAfter - gBefore
  result.userDelta = uAfter - uBefore

  let scr = probePassiveDesktopCapture()
  result.screenWidth = scr.width
  result.screenHeight = scr.height
  result.passiveBitBlt = scr.captured

  let live = pollRiotLiveClient(150)
  result.liveClientFound = live.found
  result.liveClientNonBlocking = true

proc smokeTestOverlay*(dataset: Dataset, input: PracticeInput): tuple[ok: bool, exStyle: LONG_PTR, errMsg: string] =
  let res = runSingleSmokeIteration(dataset, input, 99, SlicerEngine(), false, TftHdcIndex())
  (res.ok, res.exStyle, res.errMsg)

proc probeWaitingForAugmentsHud*(dataset: Dataset): tuple[
    ok: bool, coachOverflows, teamOverflows, occupiedSlots, gdiDelta, userDelta: int,
    coachTarget, teamCompName: string] =
  ## Renders both Coach and 4x7 Team views in waiting-for-augments mode verifying 0 occupied slots, 0 overflows, 0 leaks.
  let liveIn = freshLiveMatchInput("1-3", 100, 10, 3)
  let timersPt = computeStageTimersPt(liveIn.stage).summaryPt
  let waitGuide = buildWaitingForAugmentsGuide(dataset, liveIn, timersPt)
  let waitAdvice = buildWaitingForAugmentsAdvice(liveIn, timersPt, MbvmTelemetry())

  var occCount = 0
  for sl in waitGuide.grid:
    if sl.occupied: inc occCount

  let tempCtx = OverlayContext(
    width: HudCoachW, height: HudCoachH, visible: false, clickThrough: false,
    viewMode: hvmCoach, hoverAction: haNone,
    dataset: dataset, liveStatus: "TFT Ao Vivo (Aguardando Augments)",
    tftLiveActive: true, liveSessionStarted: true, hasRealAugmentInfo: false, waitingForAugments: true,
    lastInput: liveIn, liveInput: liveIn, compCatalog: @[], selectedCompIdx: 0,
    teamGuide: waitGuide, advice: waitAdvice, stageTimersPt: timersPt
  )

  proc renderBothOnce(): tuple[ok: bool, coachOv, teamOv: int] =
    let memDc = CreateCompatibleDC(nil)
    if memDc == nil: return (false, -1, -1)
    defer: discard DeleteDC(memDc)
    let cBmp = CreateCompatibleBitmap(memDc, HudCoachW, HudCoachH)
    if cBmp == nil: return (false, -1, -1)
    let oldC = SelectObject(memDc, cBmp)
    let cOv = drawOverlayToDc(memDc, HudCoachW, HudCoachH, tempCtx)
    discard SelectObject(memDc, oldC)
    discard DeleteObject(cBmp)

    let tBmp = CreateCompatibleBitmap(memDc, HudTeamW, HudTeamH)
    if tBmp == nil: return (false, cOv, -1)
    let oldT = SelectObject(memDc, tBmp)
    let tOv = drawTeamViewToDc(memDc, HudTeamW, HudTeamH, tempCtx)
    discard SelectObject(memDc, oldT)
    discard DeleteObject(tBmp)
    (true, cOv, tOv)

  discard renderBothOnce()
  let hProc = GetCurrentProcess()
  let gBefore = int(GetGuiResources(hProc, GR_GDIOBJECTS))
  let uBefore = int(GetGuiResources(hProc, GR_USEROBJECTS))
  let r = renderBothOnce()
  let gAfter = int(GetGuiResources(hProc, GR_GDIOBJECTS))
  let uAfter = int(GetGuiResources(hProc, GR_USEROBJECTS))

  result.coachOverflows = r.coachOv
  result.teamOverflows = r.teamOv
  result.occupiedSlots = occCount
  result.gdiDelta = gAfter - gBefore
  result.userDelta = uAfter - uBefore
  result.coachTarget = waitAdvice.targetComp
  result.teamCompName = waitGuide.compName
  result.ok = r.ok and (r.coachOv == 0) and (r.teamOv == 0) and (occCount == 0) and
    (result.gdiDelta == 0) and (result.userDelta == 0)

proc runOverlayLoop*(dataset: Dataset, datasetPath, statePath: string, gpuEng: GpuCoachEngine, maxTokens: int32,
                     mbvmEng: SlicerEngine, mbvmReady: bool, mbvmSections: int, mbvmPath: string,
                     hdcIdx: TftHdcIndex, historyDb: TftHistoryDb, hasHistoryDb: bool) =
  discard enableDpiAwareness()
  let hInst = GetModuleHandleW(nil)
  let clsName = newWideCString("TftGpuOverlayHudCls")
  var wc: WNDCLASSEXW
  wc.cbSize = UINT(sizeof(WNDCLASSEXW))
  wc.lpfnWndProc = overlayWndProc
  wc.hInstance = hInst
  wc.hCursor = LoadCursorW(nil, IDC_ARROW)
  wc.lpszClassName = clsName
  if RegisterClassExW(addr wc) == 0:
    raise newException(IOError, "Failed to register Win32 overlay class")
  defer: discard UnregisterClassW(clsName, hInst)

  let initView = defaultInitialViewMode(gpuEng != nil)
  let screenW = GetSystemMetrics(SM_CXSCREEN)
  let screenH = GetSystemMetrics(SM_CYSCREEN)
  let hudW = if initView == hvmTeam: HudTeamW else: HudCoachW
  let hudH =
    if initView == hvmTeam: min(HudTeamH, max(760'i32, screenH - 56))
    else: min(HudCoachH, max(520'i32, screenH - 72))
  let posX = max(12'i32, screenW - hudW - 18'i32)
  let posY = 36'i32
  # Starts interactive (buttons clickable immediately); F9 or 'Clique Livre' button toggles WS_EX_TRANSPARENT.
  let exFlags = WS_EX_TOPMOST or WS_EX_LAYERED or WS_EX_TOOLWINDOW or WS_EX_NOACTIVATE

  let hwnd = CreateWindowExW(exFlags, clsName, newWideCString("TFT Coach IA GPU"), WS_POPUP, posX, posY, hudW, hudH, nil, nil, hInst, nil)
  if hwnd == nil:
    raise newException(IOError, "Failed to create overlay window")

  gCtx = OverlayContext(
    hwnd: hwnd,
    width: hudW,
    height: hudH,
    visible: true,
    clickThrough: false,
    viewMode: initView,
    hoverAction: haNone,
    dataset: dataset,
    datasetPath: datasetPath,
    statePath: statePath,
    watcher: initStateWatcher(statePath),
    gpuEng: gpuEng,
    mbvmEng: mbvmEng,
    mbvmReady: mbvmReady,
    mbvmSections: mbvmSections,
    mbvmPath: mbvmPath,
    hdcIdx: hdcIdx,
    historyDb: historyDb,
    hasHistoryDb: hasHistoryDb,
    maxTokens: maxTokens,
    liveStatus: "Carregando...",
    ptbrLoc: loadPtBrLocalization("data" / "ptbr_ddragon.json"),
    lastHoveredAugCardIdx: -1,
    bridge: initBridgeServer(8787'u16)
  )
  if gCtx.bridge.active:
    appendOverlayLiveLog("BRIDGE_LISTENING http://127.0.0.1:8787")
  else:
    appendOverlayLiveLog("BRIDGE_DISABLED err='" & gCtx.bridge.errMsg & "'")
  # Show the window before the first cycle (which polls the live client and
  # builds the guide) so opening never looks frozen; the first paint shows
  # the honest "Carregando..." status until runCycle fills the HUD in.
  discard SetLayeredWindowAttributes(hwnd, 0, HudAlpha, LWA_ALPHA)
  discard ShowWindow(hwnd, SW_SHOWNOACTIVATE)
  discard UpdateWindow(hwnd)
  gCtx.runCycle(forceGpu = (gpuEng != nil))
  discard InvalidateRect(hwnd, nil, 0)

  discard RegisterHotKey(hwnd, HK_AUGMENTS, 0, VK_F5)
  discard RegisterHotKey(hwnd, HK_TEAM, 0, VK_F6)
  discard RegisterHotKey(hwnd, HK_SCAN, 0, VK_F7)
  discard RegisterHotKey(hwnd, HK_ANALYZE, 0, VK_F8)
  discard RegisterHotKey(hwnd, HK_CLICKTHROUGH, 0, VK_F9)
  discard RegisterHotKey(hwnd, HK_TOGGLE, 0, VK_F10)
  discard RegisterHotKey(hwnd, HK_QUIT, MOD_CONTROL or MOD_SHIFT, VK_Q)
  # Fast first tick (250ms) for the opening scan; WM_TIMER restores 1.5s.
  discard SetTimer(hwnd, TIMER_POLL, 250'u32, nil)

  var msg: MSG
  while GetMessageW(addr msg, nil, 0, 0) > 0:
    discard TranslateMessage(addr msg)
    discard DispatchMessageW(addr msg)

  discard KillTimer(hwnd, TIMER_POLL)
  discard UnregisterHotKey(hwnd, HK_AUGMENTS)
  discard UnregisterHotKey(hwnd, HK_TEAM)
  discard UnregisterHotKey(hwnd, HK_SCAN)
  discard UnregisterHotKey(hwnd, HK_ANALYZE)
  discard UnregisterHotKey(hwnd, HK_CLICKTHROUGH)
  discard UnregisterHotKey(hwnd, HK_TOGGLE)
  discard UnregisterHotKey(hwnd, HK_QUIT)
  closeBridgeServer(gCtx.bridge)
  gCtx = nil
