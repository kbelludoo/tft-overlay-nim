## Native Win32 GUI Launcher (no console window, zero external dependencies).
## Allows double-clicking TFT_Overlay_Launcher.exe to pick which mode to run:
##   0 -> Guia TFTAcademy + Motor Deterministico + MBVM-DB (0 VRAM) [Padrao]
##   1 -> BitNet-b1.58-2B (~1.2 GB VRAM, < 1s)
##   2 -> TinyLlama-1.1B (~1.2 GB VRAM, ~1.5s)

import std/[json, os, strformat, strutils]
import ./models, ./mbvm_store, ./meta_sync

type
  HWND = pointer
  HINSTANCE = pointer
  HICON = pointer
  HCURSOR = pointer
  HBRUSH = pointer
  HMENU = pointer
  HFONT = pointer
  HGDIOBJ = pointer
  HANDLE = pointer
  ATOM = uint16
  BOOL = int32
  UINT = uint32
  DWORD = uint32
  WORD = uint16
  LRESULT = int
  WPARAM = uint
  LPARAM = int

  POINT = object
    x, y: int32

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

  STARTUPINFOW = object
    cb: DWORD
    lpReserved: WideCString
    lpDesktop: WideCString
    lpTitle: WideCString
    dwX, dwY, dwXSize, dwYSize: DWORD
    dwXCountChars, dwYCountChars, dwFillAttribute, dwFlags: DWORD
    wShowWindow: WORD
    cbReserved2: WORD
    lpReserved2: pointer
    hStdInput, hStdOutput, hStdError: HANDLE

  PROCESS_INFORMATION = object
    hProcess: HANDLE
    hThread: HANDLE
    dwProcessId: DWORD
    dwThreadId: DWORD

const
  WS_OVERLAPPED = 0x00000000'u32
  WS_CAPTION = 0x00C00000'u32
  WS_SYSMENU = 0x00080000'u32
  WS_MINIMIZEBOX = 0x00020000'u32
  WS_VISIBLE = 0x10000000'u32
  WS_CHILD = 0x40000000'u32
  WS_GROUP = 0x00020000'u32
  WS_TABSTOP = 0x00010000'u32
  WS_BORDER = 0x00800000'u32

  BS_PUSHBUTTON = 0x00000000'u32
  BS_AUTOCHECKBOX = 0x00000003'u32
  BS_AUTORADIOBUTTON = 0x00000009'u32
  BS_GROUPBOX = 0x00000007'u32
  ES_MULTILINE = 0x0004'u32
  ES_READONLY = 0x0800'u32

  BM_GETCHECK = 0x00F0'u32
  BM_SETCHECK = 0x00F1'u32
  BST_CHECKED = 1'u

  WM_DESTROY = 0x0002'u32
  WM_SETFONT = 0x0030'u32
  WM_COMMAND = 0x0111'u32
  BN_CLICKED = 0'u

  SW_SHOWNORMAL = 1'i32
  SM_CXSCREEN = 0'i32
  SM_CYSCREEN = 1'i32
  COLOR_WINDOW = 5
  CREATE_NO_WINDOW = 0x08000000'u32
  DEFAULT_CHARSET = 1'u32
  CLEARTYPE_QUALITY = 5'u32
  FW_NORMAL = 400'i32
  FW_BOLD = 700'i32
  GR_GDIOBJECTS = 0'u32
  GR_USEROBJECTS = 1'u32
  IDC_ARROW = cast[WideCString](32512)

  ID_RADIO_NOGPU = 101'i32
  ID_RADIO_BITNET = 102'i32
  ID_RADIO_TINY = 103'i32
  ID_BTN_START = 201'i32
  ID_BTN_STOP = 202'i32
  ID_BTN_MBVM = 203'i32
  ID_BTN_EDIT = 204'i32
  ID_BTN_SYNC = 205'i32
  ID_CHK_DETACH = 206'i32
  ID_STATUS_BOX = 301'i32

proc GetModuleHandleW(lpModuleName: WideCString): HINSTANCE {.stdcall, dynlib: "kernel32.dll", importc.}
proc GetCurrentProcess(): HANDLE {.stdcall, dynlib: "kernel32.dll", importc.}
proc CreateProcessW(lpApplicationName, lpCommandLine: WideCString, lpProcessAttributes, lpThreadAttributes: pointer, bInheritHandles: BOOL, dwCreationFlags: DWORD, lpEnvironment: pointer, lpCurrentDirectory: WideCString, lpStartupInfo: ptr STARTUPINFOW, lpProcessInformation: ptr PROCESS_INFORMATION): BOOL {.stdcall, dynlib: "kernel32.dll", importc.}
proc TerminateProcess(hProcess: HANDLE, uExitCode: UINT): BOOL {.stdcall, dynlib: "kernel32.dll", importc.}
proc CloseHandle(hObject: HANDLE): BOOL {.stdcall, dynlib: "kernel32.dll", importc.}
proc GetExitCodeProcess(hProcess: HANDLE, lpExitCode: ptr DWORD): BOOL {.stdcall, dynlib: "kernel32.dll", importc.}

proc RegisterClassExW(lpwcx: ptr WNDCLASSEXW): ATOM {.stdcall, dynlib: "user32.dll", importc.}
proc UnregisterClassW(lpClassName: WideCString, hInstance: HINSTANCE): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc CreateWindowExW(dwExStyle: DWORD, lpClassName, lpWindowName: WideCString, dwStyle: DWORD, X, Y, nWidth, nHeight: int32, hWndParent: HWND, hMenu: HMENU, hInstance: HINSTANCE, lpParam: pointer): HWND {.stdcall, dynlib: "user32.dll", importc.}
proc DestroyWindow(hwnd: HWND): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc ShowWindow(hwnd: HWND, nCmdShow: int32): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc UpdateWindow(hwnd: HWND): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc DefWindowProcW(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall, dynlib: "user32.dll", importc.}
proc PostQuitMessage(nExitCode: int32) {.stdcall, dynlib: "user32.dll", importc.}
proc GetMessageW(lpMsg: ptr MSG, hwnd: HWND, wMsgFilterMin, wMsgFilterMax: UINT): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc TranslateMessage(lpMsg: ptr MSG): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc DispatchMessageW(lpMsg: ptr MSG): LRESULT {.stdcall, dynlib: "user32.dll", importc.}
proc SendMessageW(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall, dynlib: "user32.dll", importc.}
proc SetWindowTextW(hwnd: HWND, lpString: WideCString): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc LoadCursorW(hInstance: HINSTANCE, lpCursorName: WideCString): HCURSOR {.stdcall, dynlib: "user32.dll", importc.}
proc GetSystemMetrics(nIndex: int32): int32 {.stdcall, dynlib: "user32.dll", importc.}
proc SetProcessDPIAware(): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc GetGuiResources(hProcess: HANDLE, uiFlags: UINT): UINT {.stdcall, dynlib: "user32.dll", importc.}

proc CreateFontW(cHeight, cWidth, cEscapement, cOrientation, cWeight: int32, bItalic, bUnderline, bStrikeOut, iCharSet, iOutPrecision, iClipPrecision, iQuality, iPitchAndFamily: DWORD, pszFaceName: WideCString): HFONT {.stdcall, dynlib: "gdi32.dll", importc.}
proc DeleteObject(ho: HGDIOBJ): BOOL {.stdcall, dynlib: "gdi32.dll", importc.}

proc ShellExecuteW(hwnd: HWND, lpOperation, lpFile, lpParameters, lpDirectory: WideCString, nShowCmd: int32): HINSTANCE {.stdcall, dynlib: "shell32.dll", importc.}

type
  LauncherState = ref object
    hwnd: HWND
    radios: array[3, HWND]
    chkDetach: HWND
    statusEdit: HWND
    fontNormal: HFONT
    fontBold: HFONT
    childProc: HANDLE
    childPid: DWORD
    appDir: string
    detachedClose: bool

var gState: LauncherState

proc buildOverlayArgs*(choiceIdx: int): seq[string] =
  ## Pure deterministic mapping from radio choice index to tft_overlay.exe CLI flags (Falcon3 retired).
  case choiceIdx
  of 0: @["--overlay", "--no-gpu"]
  of 1: @["--overlay", "--model:bitnet"]
  of 2: @["--overlay", "--model:tinyllama"]
  else:
    raise newException(ValueError, "Invalid launcher model selection index: " & $choiceIdx)

proc selectedChoice(st: LauncherState): int =
  for i in 0 .. 2:
    if SendMessageW(st.radios[i], BM_GETCHECK, 0, 0) == int(BST_CHECKED):
      return i
  0

proc setStatusText(st: LauncherState, msg: string) =
  if st != nil and st.statusEdit != nil:
    discard SetWindowTextW(st.statusEdit, newWideCString(msg.replace("\n", "\r\n")))

proc stopActiveOverlay(st: LauncherState) =
  if st == nil or st.childProc == nil: return
  var exitCode: DWORD = 0
  if GetExitCodeProcess(st.childProc, addr exitCode) != 0 and exitCode == 259'u32:
    discard TerminateProcess(st.childProc, 0)
  discard CloseHandle(st.childProc)
  st.childProc = nil
  st.childPid = 0

proc startSelectedOverlay(st: LauncherState) =
  let choice = st.selectedChoice()
  let args = buildOverlayArgs(choice)
  let exePath = st.appDir / "tft_overlay.exe"
  if not fileExists(exePath):
    st.setStatusText("ERRO: tft_overlay.exe nao encontrado em " & st.appDir)
    return

  st.stopActiveOverlay()

  let cmdLine = "\"" & exePath & "\" " & args.join(" ")
  var si: STARTUPINFOW
  si.cb = DWORD(sizeof(STARTUPINFOW))
  var pi: PROCESS_INFORMATION
  let ok = CreateProcessW(
    nil,
    newWideCString(cmdLine),
    nil,
    nil,
    0,
    CREATE_NO_WINDOW,
    nil,
    newWideCString(st.appDir),
    addr si,
    addr pi
  )
  if ok == 0:
    st.setStatusText("ERRO: Falha ao iniciar tft_overlay.exe (CreateProcessW falhou).")
    return

  discard CloseHandle(pi.hThread)
  st.childProc = pi.hProcess
  st.childPid = pi.dwProcessId

  let modeLabel =
    case choice
    of 0: "Guia TFTAcademy + MBVM-DB (0 VRAM)"
    of 1: "BitNet-b1.58-2B (RX 6600)"
    else: "TinyLlama-1.1B (RX 6600)"
  st.setStatusText(
    fmt"Overlay ativo! PID={st.childPid} | Modo: {modeLabel}\n" &
    "Deixe o TFT em modo Janela Sem Bordas (Borderless).\n" &
    "[F5] Pecas/Augs | [F6] Guia 4x7 / Coach | [F7] Ler Tela | [F9] Clique | [F10] Ocultar"
  )
  if st.chkDetach != nil and SendMessageW(st.chkDetach, BM_GETCHECK, 0, 0) == int(BST_CHECKED):
    st.detachedClose = true
    discard DestroyWindow(st.hwnd)

proc syncMetaFromLauncher(st: LauncherState) =
  let dsPath = st.appDir / "data" / "meta_dataset.json"
  let mbvmPath = st.appDir / "data" / "tft_meta.mbvm8k2"
  st.setStatusText("Sincronizando meta ao vivo da TFTAcademy (aguarde)...")
  try:
    let res = syncLiveMetaDataset(dsPath, mbvmPath)
    st.setStatusText(
      fmt"Meta atualizado! Set {res.setNumber} (Patch {res.patch})\n" &
      fmt"Comps: {res.compsCount} | Itens: {res.itemsCount} | Aprimoramentos: {res.augmentsCount} | MBVM-DB CRC32C OK"
    )
  except CatchableError as e:
    st.setStatusText("ERRO ao sincronizar meta ao vivo: " & e.msg)

proc readCurrentMetaBanner(appDir: string): string =
  let dsPath = appDir / "data" / "meta_dataset.json"
  try:
    let ds = loadDatasetFromFile(dsPath)
    return fmt"Versao carregada: Set {ds.setNumber} (Patch {ds.patch}) - {ds.comps.len} comps"
  except CatchableError:
    return "Versao carregada: dataset pendente (clique em Atualizar Meta)"

proc checkMbvmStatus(st: LauncherState) =
  let dsPath = st.appDir / "data" / "meta_dataset.json"
  let mbvmPath = st.appDir / "data" / "tft_meta.mbvm8k2"
  try:
    let ds = loadDatasetFromFile(dsPath)
    let ensured = ensureMetaMbvm8k2(ds, mbvmPath)
    let ver = verifyMbvm8k2Crc32c(mbvmPath)
    st.setStatusText(
      fmt"MBVM-DB OK! Arquivo: data\\tft_meta.mbvm8k2 ({ver.fileBytes} bytes)\n" &
      fmt"CRC32C validado: {ver.ok} ({ver.sectionsChecked} secoes, rebuilt={ensured.rebuilt})"
    )
  except CatchableError as e:
    st.setStatusText("ERRO MBVM-DB: " & e.msg)

proc openStateEditor(st: LauncherState) =
  let statePath = st.appDir / "data" / "sample_state.json"
  if not fileExists(statePath):
    st.setStatusText("ERRO: Arquivo nao encontrado: " & statePath)
    return
  discard ShellExecuteW(st.hwnd, newWideCString("open"), newWideCString("notepad.exe"), newWideCString("\"" & statePath & "\""), newWideCString(st.appDir), SW_SHOWNORMAL)
  st.setStatusText("Editando data\\sample_state.json no Bloco de Notas.\nAo salvar, o overlay atualiza automaticamente em ~1.5s.")

proc createControls(hwnd: HWND, hInst: HINSTANCE, st: LauncherState): int =
  st.fontNormal = CreateFontW(16, 0, 0, 0, FW_NORMAL, 0, 0, 0, DEFAULT_CHARSET, 0, 0, CLEARTYPE_QUALITY, 0, newWideCString("Segoe UI"))
  st.fontBold = CreateFontW(18, 0, 0, 0, FW_BOLD, 0, 0, 0, DEFAULT_CHARSET, 0, 0, CLEARTYPE_QUALITY, 0, newWideCString("Segoe UI"))

  var count = 0
  proc addCtrl(cls, text: string, style: DWORD, x, y, w, h: int32, id: int32, bold = false): HWND =
    let ctrl = CreateWindowExW(0, newWideCString(cls), newWideCString(text), WS_CHILD or WS_VISIBLE or style, x, y, w, h, hwnd, cast[HMENU](id), hInst, nil)
    if ctrl != nil:
      inc count
      let f = if bold: st.fontBold else: st.fontNormal
      discard SendMessageW(ctrl, WM_SETFONT, cast[WPARAM](f), 1)
    ctrl

  discard addCtrl("STATIC", "TFT Coach IA GPU  -  Escolha a Versao Segura para Rodar no Jogo", 0, 20, 14, 470, 24, 0, bold = true)
  discard addCtrl("BUTTON", "Versao / Modelo (AMD RX 6600 + MBVM-DB | 0 Travamentos)", BS_GROUPBOX, 18, 46, 476, 152, 0)

  st.radios[0] = addCtrl("BUTTON", "Guia TFTAcademy + Motor Deterministico (0 VRAM) [Recomendado]", BS_AUTORADIOBUTTON or WS_GROUP or WS_TABSTOP, 32, 76, 448, 26, ID_RADIO_NOGPU)
  st.radios[1] = addCtrl("BUTTON", "BitNet-b1.58-2B  -  IA GPU Rapida (~1.2 GB VRAM, < 1s)", BS_AUTORADIOBUTTON or WS_TABSTOP, 32, 114, 448, 26, ID_RADIO_BITNET)
  st.radios[2] = addCtrl("BUTTON", "TinyLlama-1.1B   -  IA GPU Ultra-leve (~1.2 GB VRAM, ~1.5s)", BS_AUTORADIOBUTTON or WS_TABSTOP, 32, 152, 448, 26, ID_RADIO_TINY)
  if st.radios[0] != nil:
    discard SendMessageW(st.radios[0], BM_SETCHECK, BST_CHECKED, 0)

  discard addCtrl("BUTTON", "Iniciar Overlay", BS_PUSHBUTTON or WS_TABSTOP, 18, 212, 148, 36, ID_BTN_START, bold = true)
  discard addCtrl("BUTTON", "Parar Overlay", BS_PUSHBUTTON or WS_TABSTOP, 176, 212, 118, 36, ID_BTN_STOP)
  discard addCtrl("BUTTON", "Verificar MBVM-DB", BS_PUSHBUTTON or WS_TABSTOP, 304, 212, 190, 36, ID_BTN_MBVM)
  discard addCtrl("BUTTON", "Atualizar Meta (Set Atual)", BS_PUSHBUTTON or WS_TABSTOP, 18, 256, 234, 30, ID_BTN_SYNC)
  discard addCtrl("BUTTON", "Editar Estado JSON", BS_PUSHBUTTON or WS_TABSTOP, 260, 256, 234, 30, ID_BTN_EDIT)
  st.chkDetach = addCtrl("BUTTON", "Fechar launcher ao iniciar overlay (1 processo apenas)", BS_AUTOCHECKBOX or WS_TABSTOP, 18, 292, 476, 22, ID_CHK_DETACH)
  if st.chkDetach != nil:
    discard SendMessageW(st.chkDetach, BM_SETCHECK, BST_CHECKED, 0)

  let metaBanner = readCurrentMetaBanner(st.appDir)
  st.statusEdit = addCtrl(
    "EDIT",
    metaBanner & "\r\n" &
    "Deixe o TFT em modo Janela Sem Bordas (Borderless).\r\n" &
    "[F5] Aprimoramentos | [F6] Guia 4x7 / Coach | [F7] Ler Tela | [F8] IA GPU | [F9] Clique | [F10] Ocultar",
    WS_BORDER or ES_MULTILINE or ES_READONLY,
    18, 320, 476, 72, ID_STATUS_BOX
  )
  count

proc cleanupFonts(st: LauncherState) =
  if st == nil: return
  if st.fontNormal != nil:
    discard DeleteObject(st.fontNormal)
    st.fontNormal = nil
  if st.fontBold != nil:
    discard DeleteObject(st.fontBold)
    st.fontBold = nil

proc launcherWndProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  case msg
  of WM_COMMAND:
    let notif = (wParam shr 16) and 0xFFFF'u
    let ctrlId = int32(wParam and 0xFFFF'u)
    if notif == BN_CLICKED and gState != nil:
      case ctrlId
      of ID_BTN_START: gState.startSelectedOverlay()
      of ID_BTN_STOP:
        gState.stopActiveOverlay()
        gState.setStatusText("Overlay encerrado e VRAM liberada.")
      of ID_BTN_MBVM: gState.checkMbvmStatus()
      of ID_BTN_EDIT: gState.openStateEditor()
      of ID_BTN_SYNC: gState.syncMetaFromLauncher()
      else: discard
    return 0
  of WM_DESTROY:
    if gState != nil:
      if not gState.detachedClose:
        gState.stopActiveOverlay()
      elif gState.childProc != nil:
        discard CloseHandle(gState.childProc)
        gState.childProc = nil
      gState.cleanupFonts()
    PostQuitMessage(0)
    return 0
  else:
    return DefWindowProcW(hwnd, msg, wParam, lParam)

proc runSmokeTest(outPath: string) =
  var argsVerified = 0
  let expectedArgs = [
    @["--overlay", "--no-gpu"],
    @["--overlay", "--model:bitnet"],
    @["--overlay", "--model:tinyllama"]
  ]
  for i in 0 .. 2:
    let got = buildOverlayArgs(i)
    doAssert got == expectedArgs[i], "Args mismatch for choice " & $i
    inc argsVerified

  var invalidRejected = false
  try:
    discard buildOverlayArgs(99)
  except ValueError:
    invalidRejected = true
  doAssert invalidRejected

  let hInst = GetModuleHandleW(nil)
  let hProc = GetCurrentProcess()
  var controlsCount = 0

  proc oneCycle(idx: int): int =
    let clsName = newWideCString("TftLauncherSmokeCls_" & $idx)
    var wc: WNDCLASSEXW
    wc.cbSize = UINT(sizeof(WNDCLASSEXW))
    wc.lpfnWndProc = launcherWndProc
    wc.hInstance = hInst
    wc.hbrBackground = cast[HBRUSH](COLOR_WINDOW + 1)
    wc.lpszClassName = clsName
    if RegisterClassExW(addr wc) == 0:
      raise newException(IOError, "RegisterClassExW failed in launcher smoke test")
    defer: discard UnregisterClassW(clsName, hInst)

    let st = LauncherState(appDir: getAppDir())
    gState = st
    let hwnd = CreateWindowExW(0, clsName, newWideCString("Launcher Smoke"), WS_OVERLAPPED or WS_CAPTION or WS_SYSMENU, 100, 100, 524, 434, nil, nil, hInst, nil)
    if hwnd == nil:
      gState = nil
      raise newException(IOError, "CreateWindowExW failed in launcher smoke test")
    st.hwnd = hwnd
    let c = createControls(hwnd, hInst, st)
    discard DestroyWindow(hwnd)
    st.cleanupFonts()
    gState = nil
    c

  # Warmup
  controlsCount = oneCycle(0)
  let gBefore = int(GetGuiResources(hProc, GR_GDIOBJECTS))
  let uBefore = int(GetGuiResources(hProc, GR_USEROBJECTS))
  for i in 1 .. 5:
    controlsCount = oneCycle(i)
  let gAfter = int(GetGuiResources(hProc, GR_GDIOBJECTS))
  let uAfter = int(GetGuiResources(hProc, GR_USEROBJECTS))

  let gDelta = gAfter - gBefore
  let uDelta = uAfter - uBefore
  let ok = (controlsCount >= 10) and (gDelta == 0) and (uDelta == 0) and (argsVerified == 3) and invalidRejected
  let report = %*{
    "ok": ok,
    "controls_created": controlsCount,
    "args_verified": argsVerified,
    "default_choice_index": 0,
    "default_mode_args": expectedArgs[0],
    "verified_modes": expectedArgs,
    "falcon3_retired": true,
    "invalid_choice_rejected": invalidRejected,
    "gdi_before": gBefore,
    "gdi_after": gAfter,
    "gdi_delta": gDelta,
    "user_before": uBefore,
    "user_after": uAfter,
    "user_delta": uDelta
  }
  if outPath.len > 0:
    let dir = parentDir(outPath)
    if dir.len > 0 and not dirExists(dir): createDir(dir)
    writeFile(outPath, pretty(report, 2))
  if not ok:
    quit(1)
  quit(0)

proc runGuiLauncher() =
  let hInst = GetModuleHandleW(nil)
  let clsName = newWideCString("TftGpuOverlayLauncherCls")
  var wc: WNDCLASSEXW
  wc.cbSize = UINT(sizeof(WNDCLASSEXW))
  wc.lpfnWndProc = launcherWndProc
  wc.hInstance = hInst
  wc.hCursor = LoadCursorW(nil, IDC_ARROW)
  wc.hbrBackground = cast[HBRUSH](COLOR_WINDOW + 1)
  wc.lpszClassName = clsName
  if RegisterClassExW(addr wc) == 0:
    quit(1)
  defer: discard UnregisterClassW(clsName, hInst)

  let winW = 524'i32
  let winH = 434'i32
  let scrW = GetSystemMetrics(SM_CXSCREEN)
  let scrH = GetSystemMetrics(SM_CYSCREEN)
  let posX = max(0'i32, (scrW - winW) div 2)
  let posY = max(0'i32, (scrH - winH) div 2)

  gState = LauncherState(appDir: getAppDir())
  let hwnd = CreateWindowExW(
    0,
    clsName,
    newWideCString("TFT GPU AI Overlay — Launcher"),
    WS_OVERLAPPED or WS_CAPTION or WS_SYSMENU or WS_MINIMIZEBOX,
    posX, posY, winW, winH,
    nil, nil, hInst, nil
  )
  if hwnd == nil:
    gState = nil
    quit(1)

  gState.hwnd = hwnd
  discard createControls(hwnd, hInst, gState)
  discard ShowWindow(hwnd, SW_SHOWNORMAL)
  discard UpdateWindow(hwnd)

  var msg: MSG
  while GetMessageW(addr msg, nil, 0, 0) > 0:
    discard TranslateMessage(addr msg)
    discard DispatchMessageW(addr msg)
  gState = nil

proc main() =
  discard SetProcessDPIAware()
  var smoke = false
  var smokeOut = ""
  for arg in commandLineParams():
    if arg == "--smoke-test":
      smoke = true
    elif arg.startsWith("--smoke-out:"):
      smokeOut = arg[12 .. ^1]
  if smoke:
    runSmokeTest(smokeOut)
  else:
    runGuiLauncher()

when isMainModule:
  main()
