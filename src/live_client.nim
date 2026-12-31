## Vanguard-safe local game telemetry & passive screen capture (Windows).
## Reads ONLY:
##   1) Riot local Live Client Data API (https://127.0.0.1:2999/liveclientdata/allgamedata)
##   2) Local state.json file mtime polling
##   3) Passive Win32 desktop GDI screen capture (zero game memory reads / zero injection)

import std/[json, os, times]

type
  HINTERNET = pointer
  INTERNET_PORT = uint16
  DWORD = uint32
  BOOL = int32
  HDC = pointer
  HBITMAP = pointer
  HGDIOBJ = pointer

  ScreenInfo* = object
    width*: int
    height*: int
    captured*: bool
    errorMsg*: string

  LobbyPlayerTelemetry* = object
    summonerName*: string
    hp*: int
    level*: int
    isDead*: bool

  LivePollResult* = object
    found*: bool
    source*: string
    gold*: int
    level*: int
    hp*: int
    gameTimeSec*: float
    activePlayerName*: string
    lobbyPlayers*: seq[LobbyPlayerTelemetry]
    errorMsg*: string

const
  WINHTTP_ACCESS_TYPE_NO_PROXY = 1'u32
  WINHTTP_FLAG_SECURE = 0x00800000'u32
  WINHTTP_OPTION_SECURITY_FLAGS = 31'u32
  SECURITY_FLAG_IGNORE_UNKNOWN_CA = 0x00000100'u32
  SECURITY_FLAG_IGNORE_CERT_DATE_INVALID = 0x00002000'u32
  SECURITY_FLAG_IGNORE_CERT_CN_INVALID = 0x00001000'u32
  SECURITY_FLAG_IGNORE_CERT_WRONG_USAGE = 0x00000200'u32
  SM_CXSCREEN = 0'i32
  SM_CYSCREEN = 1'i32
  SRCCOPY = 0x00CC0020'u32

proc WinHttpOpen(pszAgentW: WideCString, dwAccessType: DWORD, pszProxyW, pszProxyBypassW: WideCString, dwFlags: DWORD): HINTERNET {.stdcall, dynlib: "winhttp.dll", importc.}
proc WinHttpConnect(hSession: HINTERNET, pswzServerName: WideCString, nServerPort: INTERNET_PORT, dwReserved: DWORD): HINTERNET {.stdcall, dynlib: "winhttp.dll", importc.}
proc WinHttpOpenRequest(hConnect: HINTERNET, pwszVerb, pwszObjectName, pwszVersion, pwszReferrer: WideCString, ppwszAcceptTypes: pointer, dwFlags: DWORD): HINTERNET {.stdcall, dynlib: "winhttp.dll", importc.}
proc WinHttpSetOption(hInternet: HINTERNET, dwOption: DWORD, lpBuffer: pointer, dwBufferLength: DWORD): BOOL {.stdcall, dynlib: "winhttp.dll", importc.}
proc WinHttpSetTimeouts(hInternet: HINTERNET, nResolveTimeout, nConnectTimeout, nSendTimeout, nReceiveTimeout: int32): BOOL {.stdcall, dynlib: "winhttp.dll", importc.}
proc WinHttpSendRequest(hRequest: HINTERNET, lpszHeaders: WideCString, dwHeadersLength: DWORD, lpOptional: pointer, dwOptionalLength, dwTotalLength: DWORD, dwContext: pointer): BOOL {.stdcall, dynlib: "winhttp.dll", importc.}
proc WinHttpReceiveResponse(hRequest: HINTERNET, lpReserved: pointer): BOOL {.stdcall, dynlib: "winhttp.dll", importc.}
proc WinHttpQueryDataAvailable(hRequest: HINTERNET, lpdwNumberOfBytesAvailable: ptr DWORD): BOOL {.stdcall, dynlib: "winhttp.dll", importc.}
proc WinHttpReadData(hRequest: HINTERNET, lpBuffer: pointer, dwNumberOfBytesToRead: DWORD, lpdwNumberOfBytesRead: ptr DWORD): BOOL {.stdcall, dynlib: "winhttp.dll", importc.}
proc WinHttpCloseHandle(hInternet: HINTERNET): BOOL {.stdcall, dynlib: "winhttp.dll", importc.}

proc GetSystemMetrics(nIndex: int32): int32 {.stdcall, dynlib: "user32.dll", importc.}
proc GetDC(hwnd: pointer): HDC {.stdcall, dynlib: "user32.dll", importc.}
proc ReleaseDC(hwnd: pointer, hdc: HDC): int32 {.stdcall, dynlib: "user32.dll", importc.}
proc CreateCompatibleDC(hdc: HDC): HDC {.stdcall, dynlib: "gdi32.dll", importc.}
proc CreateCompatibleBitmap(hdc: HDC, cx, cy: int32): HBITMAP {.stdcall, dynlib: "gdi32.dll", importc.}
proc SelectObject(hdc: HDC, h: HGDIOBJ): HGDIOBJ {.stdcall, dynlib: "gdi32.dll", importc.}
proc BitBlt(hdc: HDC, x, y, cx, cy: int32, hdcSrc: HDC, x1, y1: int32, rop: DWORD): BOOL {.stdcall, dynlib: "gdi32.dll", importc.}
proc DeleteObject(ho: HGDIOBJ): BOOL {.stdcall, dynlib: "gdi32.dll", importc.}
proc DeleteDC(hdc: HDC): BOOL {.stdcall, dynlib: "gdi32.dll", importc.}

proc pollRiotLiveClient*(timeoutMs: int32 = 450): LivePollResult =
  ## Queries Riot local Live Client Data API (127.0.0.1:2999) fail-closed.
  let hSess = WinHttpOpen(newWideCString("TftGpuOverlay/1.0"), WINHTTP_ACCESS_TYPE_NO_PROXY, nil, nil, 0)
  if hSess == nil:
    return LivePollResult(found: false, source: "riot-live-api", errorMsg: "WinHttpOpen failed")
  defer: discard WinHttpCloseHandle(hSess)
  discard WinHttpSetTimeouts(hSess, timeoutMs, timeoutMs, timeoutMs, timeoutMs)

  let hConn = WinHttpConnect(hSess, newWideCString("127.0.0.1"), 2999'u16, 0)
  if hConn == nil:
    return LivePollResult(found: false, source: "riot-live-api", errorMsg: "WinHttpConnect failed")
  defer: discard WinHttpCloseHandle(hConn)

  let hReq = WinHttpOpenRequest(hConn, newWideCString("GET"), newWideCString("/liveclientdata/allgamedata"), nil, nil, nil, WINHTTP_FLAG_SECURE)
  if hReq == nil:
    return LivePollResult(found: false, source: "riot-live-api", errorMsg: "WinHttpOpenRequest failed")
  defer: discard WinHttpCloseHandle(hReq)

  # Self-signed Riot local certificate on 127.0.0.1:2999 ONLY
  var secFlags = SECURITY_FLAG_IGNORE_UNKNOWN_CA or
    SECURITY_FLAG_IGNORE_CERT_DATE_INVALID or
    SECURITY_FLAG_IGNORE_CERT_CN_INVALID or
    SECURITY_FLAG_IGNORE_CERT_WRONG_USAGE
  discard WinHttpSetOption(hReq, WINHTTP_OPTION_SECURITY_FLAGS, addr secFlags, DWORD(sizeof(secFlags)))

  if WinHttpSendRequest(hReq, nil, 0, nil, 0, 0, nil) == 0:
    return LivePollResult(found: false, source: "riot-live-api", errorMsg: "League client not in active match")
  if WinHttpReceiveResponse(hReq, nil) == 0:
    return LivePollResult(found: false, source: "riot-live-api", errorMsg: "No response from Live Client API")

  var payload = ""
  while true:
    var avail: DWORD = 0
    if WinHttpQueryDataAvailable(hReq, addr avail) == 0 or avail == 0:
      break
    var buf = newString(int(avail))
    var readBytes: DWORD = 0
    if WinHttpReadData(hReq, addr buf[0], avail, addr readBytes) == 0 or readBytes == 0:
      break
    buf.setLen(int(readBytes))
    payload.add(buf)
    if payload.len > 2_000_000:
      break

  if payload.len == 0:
    return LivePollResult(found: false, source: "riot-live-api", errorMsg: "Empty Live Client payload")

  try:
    let doc = parseJson(payload)
    result.found = true
    result.source = "riot-live-api"
    if doc.hasKey("activePlayer") and doc["activePlayer"].kind == JObject:
      let ap = doc["activePlayer"]
      if ap.hasKey("summonerName"):
        result.activePlayerName = ap["summonerName"].getStr()
      if ap.hasKey("currentGold"):
        result.gold = int(ap["currentGold"].getFloat())
      if ap.hasKey("level"):
        result.level = ap["level"].getInt()
      if ap.hasKey("championStats") and ap["championStats"].kind == JObject:
        let cs = ap["championStats"]
        if cs.hasKey("currentHealth"):
          result.hp = int(cs["currentHealth"].getFloat())
    if doc.hasKey("gameData") and doc["gameData"].kind == JObject:
      let gd = doc["gameData"]
      if gd.hasKey("gameTime"):
        result.gameTimeSec = gd["gameTime"].getFloat()
    if doc.hasKey("allPlayers") and doc["allPlayers"].kind == JArray:
      for pl in doc["allPlayers"]:
        if pl.kind != JObject: continue
        var name = ""
        if pl.hasKey("summonerName") and pl["summonerName"].kind == JString:
          name = pl["summonerName"].getStr()
        elif pl.hasKey("riotIdGameName") and pl["riotIdGameName"].kind == JString:
          name = pl["riotIdGameName"].getStr()
        if name.len == 0: continue
        var lv = 0
        if pl.hasKey("level") and pl["level"].kind in {JInt, JFloat}:
          lv = if pl["level"].kind == JInt: pl["level"].getInt() else: int(pl["level"].getFloat())
        var dead = false
        if pl.hasKey("isDead") and pl["isDead"].kind == JBool:
          dead = pl["isDead"].getBool()
        var plHp = -1
        if pl.hasKey("currentHealth") and pl["currentHealth"].kind in {JInt, JFloat}:
          plHp = int(pl["currentHealth"].getFloat())
        elif pl.hasKey("hp") and pl["hp"].kind in {JInt, JFloat}:
          plHp = int(pl["hp"].getFloat())
        result.lobbyPlayers.add(LobbyPlayerTelemetry(
          summonerName: name,
          hp: plHp,
          level: lv,
          isDead: dead
        ))
  except CatchableError as e:
    result = LivePollResult(found: false, source: "riot-live-api", errorMsg: "Malformed Live Client JSON: " & e.msg)

proc probePassiveDesktopCapture*(): ScreenInfo =
  ## Passive GDI desktop BitBlt check (Vanguard-safe: zero game memory access).
  let w = GetSystemMetrics(SM_CXSCREEN)
  let h = GetSystemMetrics(SM_CYSCREEN)
  if w <= 0 or h <= 0:
    return ScreenInfo(width: 0, height: 0, captured: false, errorMsg: "Invalid screen metrics")
  let hdcScreen = GetDC(nil)
  if hdcScreen == nil:
    return ScreenInfo(width: int(w), height: int(h), captured: false, errorMsg: "GetDC(nil) failed")
  defer: discard ReleaseDC(nil, hdcScreen)
  let hdcMem = CreateCompatibleDC(hdcScreen)
  if hdcMem == nil:
    return ScreenInfo(width: int(w), height: int(h), captured: false, errorMsg: "CreateCompatibleDC failed")
  defer: discard DeleteDC(hdcMem)
  let hBmp = CreateCompatibleBitmap(hdcScreen, min(w, 64'i32), min(h, 64'i32))
  if hBmp == nil:
    return ScreenInfo(width: int(w), height: int(h), captured: false, errorMsg: "CreateCompatibleBitmap failed")
  defer: discard DeleteObject(hBmp)
  let old = SelectObject(hdcMem, hBmp)
  let ok = BitBlt(hdcMem, 0, 0, min(w, 64'i32), min(h, 64'i32), hdcScreen, 0, 0, SRCCOPY)
  discard SelectObject(hdcMem, old)
  ScreenInfo(
    width: int(w),
    height: int(h),
    captured: ok != 0,
    errorMsg: if ok != 0: "" else: "BitBlt failed"
  )

type
  StateFileWatcher* = object
    path*: string
    lastMod*: Time
    initialized*: bool

proc initStateWatcher*(path: string): StateFileWatcher =
  result.path = path
  if fileExists(path):
    result.lastMod = getLastModificationTime(path)
    result.initialized = true

proc hasChanged*(w: var StateFileWatcher): bool =
  if not fileExists(w.path): return false
  let mt = getLastModificationTime(w.path)
  if not w.initialized or mt != w.lastMod:
    w.lastMod = mt
    w.initialized = true
    return true
  false
