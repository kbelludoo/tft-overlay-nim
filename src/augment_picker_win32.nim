## Native Win32 modal Augment Picker & MBVM-DB Team Advisor dialog (zero external GUI deps).
## Triggered from the HUD ("Augments (F5)") to pick up to 3 Set 19 augments, inspect
## real-time CSR+HDC ranking, apply selection to state, and jump straight to the #1 4x7 Team View.

import std/[algorithm, sets, strformat, strutils, tables]
import ./models, ./engine, ./mbvm_store, ./team_builder, ./lobby_scout, ./screen_reader, ./i18n_pt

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

const
  WS_OVERLAPPED = 0x00000000'u32
  WS_CAPTION = 0x00C00000'u32
  WS_SYSMENU = 0x00080000'u32
  WS_VISIBLE = 0x10000000'u32
  WS_CHILD = 0x40000000'u32
  WS_TABSTOP = 0x00010000'u32
  WS_BORDER = 0x00800000'u32
  WS_VSCROLL = 0x00200000'u32
  WS_EX_TOPMOST = 0x00000008'u32

  BS_PUSHBUTTON = 0x00000000'u32
  ES_MULTILINE = 0x0004'u32
  ES_READONLY = 0x0800'u32
  ES_AUTOHSCROLL = 0x0080'u32
  ES_AUTOVSCROLL = 0x0040'u32
  LBS_NOTIFY = 0x0001'u32

  WM_DESTROY = 0x0002'u32
  WM_CLOSE = 0x0010'u32
  WM_SETFONT = 0x0030'u32
  WM_COMMAND = 0x0111'u32

  BN_CLICKED = 0'u
  LBN_DBLCLK = 2'u
  EN_CHANGE = 0x0300'u

  LB_ADDSTRING = 0x0180'u32
  LB_RESETCONTENT = 0x0184'u32
  LB_GETCURSEL = 0x0188'u32
  LB_SETCURSEL = 0x0186'u32

  SW_SHOWNORMAL = 1'i32
  SM_CXSCREEN = 0'i32
  SM_CYSCREEN = 1'i32
  COLOR_WINDOW = 5
  DEFAULT_CHARSET = 1'u32
  CLEARTYPE_QUALITY = 5'u32
  FW_NORMAL = 400'i32
  FW_BOLD = 700'i32
  GR_GDIOBJECTS = 0'u32
  GR_USEROBJECTS = 1'u32
  IDC_ARROW = cast[WideCString](32512)

  ID_LBL_TITLE = 400'i32
  ID_SEARCH = 401'i32
  ID_LIST_CAT = 402'i32
  ID_BTN_ADD = 403'i32
  ID_BTN_CLEAR = 404'i32
  ID_LBL_SEL = 405'i32
  ID_PREVIEW = 406'i32
  ID_BTN_APPLY = 407'i32
  ID_BTN_CANCEL = 408'i32
  ID_CHAMP_TITLE = 410'i32
  ID_CHAMP_SEARCH = 411'i32
  ID_CHAMP_LIST = 412'i32
  ID_BTN_ADD_CHAMP = 413'i32
  ID_BTN_CLR_CHAMP = 414'i32
  ID_LBL_SEL_CHAMPS = 415'i32
  ID_BTN_SCAN_AUGS = 416'i32

proc GetModuleHandleW(lpModuleName: WideCString): HINSTANCE {.stdcall, dynlib: "kernel32.dll", importc.}
proc GetCurrentProcess(): HANDLE {.stdcall, dynlib: "kernel32.dll", importc.}
proc GetGuiResources(hProcess: HANDLE, uiFlags: UINT): UINT {.stdcall, dynlib: "user32.dll", importc.}
proc RegisterClassExW(lpwcx: ptr WNDCLASSEXW): ATOM {.stdcall, dynlib: "user32.dll", importc.}
proc UnregisterClassW(lpClassName: WideCString, hInstance: HINSTANCE): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc CreateWindowExW(dwExStyle: DWORD, lpClassName, lpWindowName: WideCString, dwStyle: DWORD, X, Y, nWidth, nHeight: int32, hWndParent: HWND, hMenu: HMENU, hInstance: HINSTANCE, lpParam: pointer): HWND {.stdcall, dynlib: "user32.dll", importc.}
proc DestroyWindow(hwnd: HWND): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc ShowWindow(hwnd: HWND, nCmdShow: int32): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc UpdateWindow(hwnd: HWND): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc EnableWindow(hwnd: HWND, bEnable: BOOL): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc SetActiveWindow(hwnd: HWND): HWND {.stdcall, dynlib: "user32.dll", importc.}
proc DefWindowProcW(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall, dynlib: "user32.dll", importc.}
proc PostQuitMessage(nExitCode: int32) {.stdcall, dynlib: "user32.dll", importc.}
proc GetMessageW(lpMsg: ptr MSG, hwnd: HWND, wMsgFilterMin, wMsgFilterMax: UINT): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc TranslateMessage(lpMsg: ptr MSG): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc DispatchMessageW(lpMsg: ptr MSG): LRESULT {.stdcall, dynlib: "user32.dll", importc.}
proc SendMessageW(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall, dynlib: "user32.dll", importc.}
proc PostMessageW(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc SetWindowTextW(hwnd: HWND, lpString: WideCString): BOOL {.stdcall, dynlib: "user32.dll", importc.}
proc GetWindowTextW(hwnd: HWND, lpString: WideCString, nMaxCount: int32): int32 {.stdcall, dynlib: "user32.dll", importc.}
proc GetSystemMetrics(nIndex: int32): int32 {.stdcall, dynlib: "user32.dll", importc.}
proc LoadCursorW(hInstance: HINSTANCE, lpCursorName: WideCString): HCURSOR {.stdcall, dynlib: "user32.dll", importc.}
proc CreateFontW(cHeight, cWidth, cEscapement, cOrientation, cWeight: int32, bItalic, bUnderline, bStrikeOut, iCharSet, iOutPrecision, iClipPrecision, iQuality, iPitchAndFamily: DWORD, pszFaceName: WideCString): HFONT {.stdcall, dynlib: "gdi32.dll", importc.}
proc DeleteObject(ho: HGDIOBJ): BOOL {.stdcall, dynlib: "gdi32.dll", importc.}

type
  PickerState = ref object
    hwnd: HWND
    hSearch, hList, hLblSel, hPreview: HWND
    hChampSearch, hChampList, hLblSelChamps: HWND
    fontNorm, fontBold: HFONT
    dataset: Dataset
    eng: SlicerEngine
    hdcIdx: TftHdcIndex
    ptbrLoc: PtBrLocalization
    input: PracticeInput
    filtered: seq[AugmentRecord]
    filteredChamps: seq[tuple[name: string, cost: int]]
    selected: seq[string]
    selectedChamps: seq[string]
    topCompSlug: string
    applied: bool
    isModalLoop: bool

var gPicker: PickerState

proc searchChampionsCatalog*(dataset: Dataset, query: string): seq[tuple[name: string, cost: int]] =
  ## Collects deduplicated Set 19 champions from dataset comps filtered by substring query.
  let q = engine.normalize(query)
  var seen = initHashSet[string]()
  for c in dataset.comps:
    for grp in [c.coreUnits, c.earlyUnits, c.optionalUnits]:
      for u in grp:
        let nm = u.name.strip()
        let k = engine.normalize(nm)
        if k.len < 2 or seen.contains(k): continue
        seen.incl(k)
        if q.len == 0 or q in k:
          result.add((nm, unitCost(nm)))
  result.sort(proc(a, b: tuple[name: string, cost: int]): int =
    result = cmp(a.name, b.name)
  )

proc buildSelectedBoard(input: PracticeInput, selectedChamps: openArray[string]): seq[OwnedUnit] =
  var seen = initHashSet[string]()
  for raw in selectedChamps:
    let k = engine.normalize(raw)
    if k.len == 0 or seen.contains(k): continue
    seen.incl(k)
    var matched = false
    for existing in input.board:
      if engine.normalize(existing.name) == k:
        result.add(existing)
        matched = true
        break
    if not matched:
      result.add(OwnedUnit(name: raw, stars: 1'u8, items: @[]))

proc populateChampsCatalog(st: PickerState, query: string) =
  st.filteredChamps = searchChampionsCatalog(st.dataset, query)
  discard SendMessageW(st.hChampList, LB_RESETCONTENT, 0, 0)
  for ch in st.filteredChamps:
    let line = if ch.cost > 0: fmt"[{ch.cost}g] {ch.name}" else: ch.name
    let wObj = newWideCString(line)
    let wPtr: WideCString = wObj
    discard SendMessageW(st.hChampList, LB_ADDSTRING, 0, cast[LPARAM](wPtr))
  if st.filteredChamps.len > 0:
    discard SendMessageW(st.hChampList, LB_SETCURSEL, 0, 0)

proc populateCatalog(st: PickerState, query: string) =
  let allAugs = searchAugmentsCatalog(st.dataset, "", 0)
  let qEn = engine.normalize(query)
  let qPt = stripAccentsNorm(query).replace(" ", "")
  st.filtered = @[]
  for ag in allAugs:
    let ptName = translateAugmentPt(st.ptbrLoc, st.dataset, ag.name)
    if qEn.len > 0:
      let enMatch = (qEn in engine.normalize(ag.name)) or (qEn in engine.normalize(ag.apiName))
      let ptMatch = (qPt.len > 0) and (qPt in stripAccentsNorm(ptName).replace(" ", ""))
      if not (enMatch or ptMatch):
        continue
    st.filtered.add(ag)
    if st.filtered.len >= 180:
      break
  discard SendMessageW(st.hList, LB_RESETCONTENT, 0, 0)
  for ag in st.filtered:
    let tLbl = augmentTierLabelPt(ag.augmentTier)
    let ptName = translateAugmentPt(st.ptbrLoc, st.dataset, ag.name)
    let line = fmt"[{ag.tier} | {tLbl} | {ag.stage}] {ptName}"
    # newWideCString returns WideCStringObj; convert explicitly to the raw
    # WideCString pointer (cast[LPARAM] on the object would pass its `bytes` field).
    let wObj = newWideCString(line)
    let wPtr: WideCString = wObj
    discard SendMessageW(st.hList, LB_ADDSTRING, 0, cast[LPARAM](wPtr))
  if st.filtered.len > 0:
    discard SendMessageW(st.hList, LB_SETCURSEL, 0, 0)

proc refreshPreview(st: PickerState) =
  let champText =
    if st.selectedChamps.len == 0: "Pecas (0/10): nenhuma (clique + Adicionar Peca na esquerda)"
    else: fmt"Pecas ({st.selectedChamps.len}/10): " & st.selectedChamps.join(", ")
  discard SetWindowTextW(st.hLblSelChamps, newWideCString(champText))

  var selDisp: seq[string] = @[]
  for s in st.selected:
    selDisp.add(translateAugmentPt(st.ptbrLoc, st.dataset, s))
  let selText =
    if st.selected.len == 0: "Aprimoramentos (0/3): nenhum (clique + Adicionar Aprim. na direita)"
    else: fmt"Aprimoramentos ({st.selected.len}/3): " & selDisp.join("  |  ")
  discard SetWindowTextW(st.hLblSel, newWideCString(selText))

  var liveIn = st.input
  liveIn.board = buildSelectedBoard(st.input, st.selectedChamps)
  liveIn.selectedAugments = st.selected
  let det = analyze(st.dataset, liveIn)

  if st.selected.len == 0 and st.selectedChamps.len == 0:
    st.topCompSlug = ""
    let msg = "Escolha suas pecas em mesa na coluna da esquerda e/ou aprimoramentos na coluna da direita para ranquear as comps e gerar dicas taticas combinadas em PT-BR."
    discard SetWindowTextW(st.hPreview, newWideCString(msg))
    return

  var lines: seq[string] = @[]
  if st.selected.len > 0:
    let res = suggestByAugments(st.dataset, st.eng, st.hdcIdx, liveIn, st.selected, liveIn.stage, 5)
    st.topCompSlug = if res.compSuggestions.len > 0: res.compSuggestions[0].slug else: ""
    lines.add(fmt"PECAS + APRIMORAMENTOS MBVM-DB ({res.latencyMs:.2f} ms | Estagio {res.stage}):")
    for ev in res.augmentRanking:
      let augPt = translateAugmentPt(st.ptbrLoc, st.dataset, ev.matchedName)
      var compsPt: seq[string] = @[]
      for idx in 0 .. min(2, ev.matchingComps.len - 1):
        compsPt.add(translateCompNamePt(ev.matchingComps[idx], st.ptbrLoc.traitsEn, st.ptbrLoc.traitsPt))
      let compsTxt = if compsPt.len > 0: compsPt.join(", ") else: "Flexivel"
      lines.add(fmt" - [{ev.verdictPt}] {augPt} ({ev.tier}, {ev.augmentTierPt}) -> {compsTxt}")
    lines.add("TOP EQUIPES (PECAS + APRIMORAMENTOS):")
    for i, cs in res.compSuggestions:
      let compPt = translateCompNamePt(cs.comp, st.ptbrLoc.traitsEn, st.ptbrLoc.traitsPt)
      let stylePt = translatePlaystylePt(cs.playstyle)
      lines.add(fmt" #{i + 1} {compPt} [{cs.tier} | {stylePt}] Nota {cs.score} | {cs.reasonPt}")
    if st.topCompSlug.len > 0:
      let found = findCompByQuery(st.dataset, st.topCompSlug)
      if found.found:
        let guide = buildTeamGuide(st.dataset, liveIn, det, found.comp, 0, st.dataset.comps.len, "", st.ptbrLoc)
        let tipRes = buildAugmentDrivenTipsPt(st.dataset, st.eng, st.hdcIdx, liveIn, guide, "", initTable[string, float64](), st.ptbrLoc)
        lines.add("")
        lines.add("DICA PERSONALIZADA: " & tipRes.tipsPt)
  else:
    st.topCompSlug = if det.candidates.len > 0: det.candidates[0].slug else: ""
    let champsJoined = st.selectedChamps.join(", ")
    lines.add(fmt"TOP EQUIPES PARA SUAS PECAS EM MESA ({champsJoined}):")
    for i, cand in det.candidates:
      let compPt = translateCompNamePt(cand.comp, st.ptbrLoc.traitsEn, st.ptbrLoc.traitsPt)
      lines.add(fmt" #{i + 1} {compPt} [Nota {cand.heuristicScore} | {translateFitPt(cand.fit)}]")
    if st.topCompSlug.len > 0:
      let found = findCompByQuery(st.dataset, st.topCompSlug)
      if found.found:
        let guide = buildTeamGuide(st.dataset, liveIn, det, found.comp, 0, st.dataset.comps.len, "", st.ptbrLoc)
        let tipRes = buildAugmentDrivenTipsPt(st.dataset, st.eng, st.hdcIdx, liveIn, guide, "", initTable[string, float64](), st.ptbrLoc)
        lines.add("")
        lines.add("DICA PERSONALIZADA: " & tipRes.tipsPt)
  discard SetWindowTextW(st.hPreview, newWideCString(lines.join("\r\n")))

proc addSelectedChampFromList(st: PickerState) =
  let idx = SendMessageW(st.hChampList, LB_GETCURSEL, 0, 0)
  if idx < 0 or idx >= st.filteredChamps.len:
    return
  let chosen = st.filteredChamps[idx].name
  let normChosen = engine.normalize(chosen)
  for existing in st.selectedChamps:
    if engine.normalize(existing) == normChosen:
      st.refreshPreview()
      return
  if st.selectedChamps.len < 10:
    st.selectedChamps.add(chosen)
  st.refreshPreview()

proc addSelectedFromList(st: PickerState) =
  let idx = SendMessageW(st.hList, LB_GETCURSEL, 0, 0)
  if idx < 0 or idx >= st.filtered.len:
    return
  let chosen = st.filtered[idx].name
  if not (chosen in st.selected):
    if st.selected.len >= 3:
      st.selected[2] = chosen
    else:
      st.selected.add(chosen)
  st.refreshPreview()

proc pickerWndProcImpl(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  case msg
  of WM_COMMAND:
    if gPicker != nil:
      let id = int32(wParam and 0xFFFF'u)
      let code = uint((wParam shr 16) and 0xFFFF'u)
      case id
      of ID_CHAMP_SEARCH:
        if code == EN_CHANGE:
          var buf = newWideCString("", 256)
          discard GetWindowTextW(gPicker.hChampSearch, buf, 256)
          gPicker.populateChampsCatalog($buf)
      of ID_CHAMP_LIST:
        if code == LBN_DBLCLK:
          gPicker.addSelectedChampFromList()
      of ID_BTN_ADD_CHAMP:
        if code == BN_CLICKED:
          gPicker.addSelectedChampFromList()
      of ID_BTN_CLR_CHAMP:
        if code == BN_CLICKED:
          gPicker.selectedChamps = @[]
          gPicker.refreshPreview()
      of ID_SEARCH:
        if code == EN_CHANGE:
          var buf = newWideCString("", 256)
          discard GetWindowTextW(gPicker.hSearch, buf, 256)
          gPicker.populateCatalog($buf)
      of ID_LIST_CAT:
        if code == LBN_DBLCLK:
          gPicker.addSelectedFromList()
      of ID_BTN_ADD:
        if code == BN_CLICKED:
          gPicker.addSelectedFromList()
      of ID_BTN_CLEAR:
        if code == BN_CLICKED:
          gPicker.selected = @[]
          gPicker.refreshPreview()
      of ID_BTN_APPLY:
        if code == BN_CLICKED:
          gPicker.applied = true
          discard PostMessageW(hwnd, WM_CLOSE, 0, 0)
      of ID_BTN_CANCEL:
        if code == BN_CLICKED:
          gPicker.applied = false
          discard PostMessageW(hwnd, WM_CLOSE, 0, 0)
      of ID_BTN_SCAN_AUGS:
        if code == BN_CLICKED:
          let ext = scanTftExtended()
          if not ext.windowFound or not ext.ocrOk:
            let errNote = if ext.errMsg.len > 0: ext.errMsg else: "Janela TFT nao encontrada."
            discard SetWindowTextW(gPicker.hPreview, newWideCString("LEITOR DE 3 AUGMENTS: " & errNote))
          else:
            let loc = if gPicker.ptbrLoc.augmentsPt.len > 0: gPicker.ptbrLoc else: loadPtBrLocalization("data/ptbr_ddragon.json")
            let scanRes = rankOfferedAugmentChoices(ext.bands.augCardLines, gPicker.dataset, gPicker.eng, gPicker.hdcIdx, gPicker.input, loc, LobbyScoutState())
            if not scanRes.active or scanRes.verdicts.len == 0:
              discard SetWindowTextW(gPicker.hPreview, newWideCString("Nenhuma tela de escolha de Aprimoramento visivel agora. Abra as opcoes de Aprimoramento no TFT e tente novamente."))
            else:
              var msgLines = @[fmt"LEITURA AUTOMATICA DE 3 CARTAS ({scanRes.latencyMs:.2f}ms | {scanRes.detectedCount} detectadas):"]
              for idx, v in scanRes.verdicts:
                msgLines.add(fmt" #{idx + 1} [{v.verdictPt}] Carta {v.slotIdx + 1}: {v.matchedNamePt} ({v.tier} | Nota {v.score}) -> {v.topComp}")
              discard SetWindowTextW(gPicker.hPreview, newWideCString(msgLines.join("\r\n")))
              let topPt = scanRes.verdicts[0].matchedNamePt
              discard SetWindowTextW(gPicker.hSearch, newWideCString(topPt))
              gPicker.populateCatalog(topPt)
      else: discard
    return 0
  of WM_CLOSE:
    # Keep an explicit apply decision; only cancel/close clears it.
    if gPicker != nil and not gPicker.applied:
      gPicker.applied = false
    discard DestroyWindow(hwnd)
    return 0
  of WM_DESTROY:
    if gPicker != nil and gPicker.isModalLoop:
      PostQuitMessage(0)
    return 0
  else:
    return DefWindowProcW(hwnd, msg, wParam, lParam)

var gPickerWndErr = ""

proc pickerWndProc(hwnd: HWND, msg: UINT, wParam: WPARAM, lParam: LPARAM): LRESULT {.stdcall.} =
  ## Never lets a Nim exception unwind through user32 frames (would corrupt the stack):
  ## captures it for diagnostics and falls back to the default window procedure.
  try:
    result = pickerWndProcImpl(hwnd, msg, wParam, lParam)
  except Defect as e:
    gPickerWndErr = "wndproc defect: " & e.msg
    result = 0
  except CatchableError as e:
    gPickerWndErr = "wndproc error: " & e.msg
    result = DefWindowProcW(hwnd, msg, wParam, lParam)

proc createPickerWindow(st: PickerState, hInst: HINSTANCE, clsName: WideCString, parent: HWND, showWin: bool): tuple[ok: bool, controlsCount: int] =
  let sw = GetSystemMetrics(SM_CXSCREEN)
  let sh = GetSystemMetrics(SM_CYSCREEN)
  let winW = 760'i32
  let winH = 560'i32
  let x = max(20'i32, (sw - winW) div 2)
  let y = max(20'i32, (sh - winH) div 2)

  let style = WS_OVERLAPPED or WS_CAPTION or WS_SYSMENU
  let hwnd = CreateWindowExW(WS_EX_TOPMOST, clsName, newWideCString("MBVM-DB Set 19 - Pecas em Mesa & Aprimoramentos (F5)"), style, x, y, winW, winH, parent, nil, hInst, nil)
  if hwnd == nil:
    return (false, 0)
  st.hwnd = hwnd

  st.fontNorm = CreateFontW(15, 0, 0, 0, FW_NORMAL, 0, 0, 0, DEFAULT_CHARSET, 0, 0, CLEARTYPE_QUALITY, 0, newWideCString("Segoe UI"))
  st.fontBold = CreateFontW(15, 0, 0, 0, FW_BOLD, 0, 0, 0, DEFAULT_CHARSET, 0, 0, CLEARTYPE_QUALITY, 0, newWideCString("Segoe UI"))

  var count = 0
  proc addCtrl(cls, text: string, ctrlStyle: DWORD, cx, cy, cw, ch: int32, id: int32, bold = false): HWND =
    let h = CreateWindowExW(0, newWideCString(cls), newWideCString(text), WS_CHILD or WS_VISIBLE or ctrlStyle, cx, cy, cw, ch, hwnd, cast[HMENU](id), hInst, nil)
    if h != nil:
      inc count
      discard SendMessageW(h, WM_SETFONT, cast[WPARAM](if bold: st.fontBold else: st.fontNorm), 1)
    h

  # Left column: Board Pieces
  discard addCtrl("STATIC", "1) Pecas na Sua Mesa (ate 10):", 0, 14, 10, 354, 20, ID_CHAMP_TITLE, bold = true)
  st.hChampSearch = addCtrl("EDIT", "", WS_BORDER or WS_TABSTOP or ES_AUTOHSCROLL, 14, 32, 354, 24, ID_CHAMP_SEARCH)
  st.hChampList = addCtrl("LISTBOX", "", WS_BORDER or WS_VSCROLL or WS_TABSTOP or LBS_NOTIFY, 14, 62, 354, 152, ID_CHAMP_LIST)
  discard addCtrl("BUTTON", "+ Adicionar Peca", BS_PUSHBUTTON or WS_TABSTOP, 14, 220, 166, 28, ID_BTN_ADD_CHAMP, bold = true)
  discard addCtrl("BUTTON", "Limpar Pecas", BS_PUSHBUTTON or WS_TABSTOP, 188, 220, 180, 28, ID_BTN_CLR_CHAMP)
  st.hLblSelChamps = addCtrl("STATIC", "Pecas (0/10):", 0, 14, 254, 354, 22, ID_LBL_SEL_CHAMPS, bold = true)

  # Right column: Augments
  discard addCtrl("STATIC", "2) Aprimoramentos (ate 3 - 839 no MBVM-DB):", 0, 384, 10, 358, 20, ID_LBL_TITLE, bold = true)
  st.hSearch = addCtrl("EDIT", "", WS_BORDER or WS_TABSTOP or ES_AUTOHSCROLL, 384, 32, 358, 24, ID_SEARCH)
  st.hList = addCtrl("LISTBOX", "", WS_BORDER or WS_VSCROLL or WS_TABSTOP or LBS_NOTIFY, 384, 62, 358, 152, ID_LIST_CAT)
  discard addCtrl("BUTTON", "+ Adicionar Aprim.", BS_PUSHBUTTON or WS_TABSTOP, 384, 220, 172, 28, ID_BTN_ADD, bold = true)
  discard addCtrl("BUTTON", "Limpar Aprim.", BS_PUSHBUTTON or WS_TABSTOP, 564, 220, 178, 28, ID_BTN_CLEAR)
  st.hLblSel = addCtrl("STATIC", "Aprimoramentos (0/3):", 0, 384, 254, 358, 22, ID_LBL_SEL, bold = true)

  # Unified Preview + Actions
  st.hPreview = addCtrl("EDIT", "", WS_BORDER or WS_VSCROLL or ES_MULTILINE or ES_AUTOVSCROLL or ES_READONLY, 14, 282, 728, 192, ID_PREVIEW)
  discard addCtrl("BUTTON", "Aplicar Pecas e Aprimoramentos no Guia 4x7", BS_PUSHBUTTON or WS_TABSTOP, 14, 482, 320, 32, ID_BTN_APPLY, bold = true)
  discard addCtrl("BUTTON", "Cancelar", BS_PUSHBUTTON or WS_TABSTOP, 346, 482, 120, 32, ID_BTN_CANCEL)
  discard addCtrl("BUTTON", "Ler Opcoes de Aprimoramento", BS_PUSHBUTTON or WS_TABSTOP, 478, 482, 264, 32, ID_BTN_SCAN_AUGS, bold = true)

  st.populateChampsCatalog("")
  st.populateCatalog("")
  st.refreshPreview()
  if showWin:
    discard ShowWindow(hwnd, SW_SHOWNORMAL)
    discard UpdateWindow(hwnd)
    discard SetActiveWindow(hwnd)
  (true, count)

proc cleanupPickerFonts(st: PickerState) =
  if st.fontNorm != nil:
    discard DeleteObject(st.fontNorm)
    st.fontNorm = nil
  if st.fontBold != nil:
    discard DeleteObject(st.fontBold)
    st.fontBold = nil

proc openAugmentPickerDialog*(parent: HWND, dataset: Dataset, eng: SlicerEngine, hdcIdx: TftHdcIndex,
                              input: PracticeInput, initialSelected: openArray[string]): tuple[
                                applied: bool, selectedAugments: seq[string], selectedBoard: seq[OwnedUnit], topCompSlug: string] =
  ## Opens native Win32 unified Pieces & Augments modal dialog and returns chosen board, augments & #1 comp slug.
  let hInst = GetModuleHandleW(nil)
  let clsName = newWideCString("TftMbvmAugPickerCls")
  var wc: WNDCLASSEXW
  wc.cbSize = UINT(sizeof(WNDCLASSEXW))
  wc.lpfnWndProc = pickerWndProc
  wc.hInstance = hInst
  wc.hCursor = LoadCursorW(nil, IDC_ARROW)
  wc.hbrBackground = cast[HBRUSH](COLOR_WINDOW + 1)
  wc.lpszClassName = clsName
  if RegisterClassExW(addr wc) == 0:
    return (false, @[], @[], "")
  defer: discard UnregisterClassW(clsName, hInst)

  var initSel: seq[string] = @[]
  for s in initialSelected:
    if s.strip().len > 0 and initSel.len < 3:
      initSel.add(s.strip())

  var initChamps: seq[string] = @[]
  for u in input.board:
    if u.name.strip().len > 0 and initChamps.len < 10:
      initChamps.add(u.name.strip())

  let st = PickerState(
    dataset: dataset, eng: eng, hdcIdx: hdcIdx, ptbrLoc: loadPtBrLocalization("data/ptbr_ddragon.json"),
    input: input, selected: initSel, selectedChamps: initChamps, applied: false, isModalLoop: true
  )
  gPicker = st
  defer:
    cleanupPickerFonts(st)
    gPicker = nil

  if parent != nil:
    discard EnableWindow(parent, 0)
  defer:
    if parent != nil:
      discard EnableWindow(parent, 1)

  let created = createPickerWindow(st, hInst, clsName, parent, showWin = true)
  if not created.ok:
    return (false, @[], @[], "")

  var msg: MSG
  while GetMessageW(addr msg, nil, 0, 0) > 0:
    discard TranslateMessage(addr msg)
    discard DispatchMessageW(addr msg)

  let boardOut = buildSelectedBoard(input, st.selectedChamps)
  (st.applied, st.selected, boardOut, st.topCompSlug)

proc probeAugmentPickerResources*(dataset: Dataset, eng: SlicerEngine, hdcIdx: TftHdcIndex,
                                  input: PracticeInput, iterations: int = 3): tuple[ok: bool,
                                  controlsCount, catalogCount, champCatalogCount, gdiDelta, userDelta: int,
                                  topCompSlug: string, applied: bool, selected, selectedChamps: seq[string], errMsg: string] =
  ## Headless probe: runs warmup + N hidden Win32 unified picker create/filter/add/suggest/apply/destroy cycles verifying 0 GDI/USER leaks.
  let hInst = GetModuleHandleW(nil)
  let hProc = GetCurrentProcess()

  proc runOnce(idx: int): tuple[ok: bool, ctrls, catLen, champLen: int, topSlug: string, applied: bool,
                                selected, selChamps: seq[string], err: string] =
    gPickerWndErr = ""
    let clsName = newWideCString("TftMbvmAugPickerProbe_" & $idx)
    var wc: WNDCLASSEXW
    wc.cbSize = UINT(sizeof(WNDCLASSEXW))
    wc.lpfnWndProc = pickerWndProc
    wc.hInstance = hInst
    wc.hbrBackground = cast[HBRUSH](COLOR_WINDOW + 1)
    wc.lpszClassName = clsName
    if RegisterClassExW(addr wc) == 0:
      return (false, 0, 0, 0, "", false, @[], @[], "RegisterClassExW failed")
    defer: discard UnregisterClassW(clsName, hInst)

    let st = PickerState(
      dataset: dataset, eng: eng, hdcIdx: hdcIdx, ptbrLoc: loadPtBrLocalization("data/ptbr_ddragon.json"),
      input: input, selected: @["Staffsmith", "Glass Cannon Gold"], selectedChamps: @["Ahri"],
      applied: false, isModalLoop: false
    )
    gPicker = st
    defer:
      cleanupPickerFonts(st)
      gPicker = nil

    let created = createPickerWindow(st, hInst, clsName, nil, showWin = false)
    if not created.ok:
      return (false, 0, 0, 0, "", false, @[], @[], "CreateWindowExW failed")
    let totalCat = st.filtered.len
    let totalChamps = st.filteredChamps.len
    st.populateChampsCatalog("olaf")
    if st.filteredChamps.len > 0:
      st.addSelectedChampFromList()
    st.populateCatalog("staff")
    st.refreshPreview()
    let suggestOk = st.topCompSlug.len > 0
    let topSlug = st.topCompSlug
    discard SendMessageW(st.hwnd, WM_COMMAND, cast[WPARAM](int(ID_BTN_APPLY)), 0)
    let appliedOk = st.applied
    discard DestroyWindow(st.hwnd)
    var sel: seq[string] = @[]
    for s in st.selected: sel.add(s)
    var selC: seq[string] = @[]
    for c in st.selectedChamps: selC.add(c)
    if not suggestOk:
      return (false, created.controlsCount, totalCat, totalChamps, topSlug, appliedOk, sel, selC,
              "topCompSlug empty after refreshPreview")
    if gPickerWndErr.len > 0:
      return (false, created.controlsCount, totalCat, totalChamps, topSlug, appliedOk, sel, selC, gPickerWndErr)
    (true, created.controlsCount, totalCat, totalChamps, topSlug, appliedOk, sel, selC, "")

  let warmup = runOnce(0)
  if not warmup.ok:
    return (false, warmup.ctrls, warmup.catLen, warmup.champLen, 0, 0, warmup.topSlug, warmup.applied, warmup.selected, warmup.selChamps, warmup.err)

  let gBefore = int(GetGuiResources(hProc, GR_GDIOBJECTS))
  let uBefore = int(GetGuiResources(hProc, GR_USEROBJECTS))

  var allOk = true
  var errMsg = ""
  var lastSlug = warmup.topSlug
  var lastApplied = warmup.applied
  var lastSelected = warmup.selected
  var lastChamps = warmup.selChamps
  for i in 1 .. iterations:
    let step = runOnce(i)
    if step.ok:
      lastSlug = step.topSlug
      lastApplied = step.applied
      lastSelected = step.selected
      lastChamps = step.selChamps
    else:
      allOk = false
      errMsg = step.err
      break

  let gAfter = int(GetGuiResources(hProc, GR_GDIOBJECTS))
  let uAfter = int(GetGuiResources(hProc, GR_USEROBJECTS))
  (allOk, warmup.ctrls, warmup.catLen, warmup.champLen, gAfter - gBefore, uAfter - uBefore, lastSlug, lastApplied, lastSelected, lastChamps, errMsg)
