## Pure Nim 2.2+ zero-dependency non-blocking local HTTP Bridge (127.0.0.1:8787).
## Accepts live game state from:
##   1) Direct JSON POST /state (external scripts, mobile/2nd-monitor panel)
##   2) Overwolf TFT Game Events Provider (GEP) companion app (board, bench, store, augments, me, match_info)

import std/[json, nativesockets, net, os, sets, strformat, strutils, times]
import ./models, ./engine

type
  BridgeServer* = object
    sock: Socket
    active*: bool
    port*: uint16
    eventsReceived*: int
    lastSource*: string
    lastSummary*: string
    errMsg*: string

const
  MaxBridgeBodyBytes = 262_144
  OverwolfLogPath = "data/overwolf_events.log"

proc appendOverwolfEventLog(line: string) =
  try:
    let dir = parentDir(OverwolfLogPath)
    if dir.len > 0 and not dirExists(dir): createDir(dir)
    if fileExists(OverwolfLogPath) and getFileSize(OverwolfLogPath) > 262_144:
      writeFile(OverwolfLogPath, "")
    let ts = now().format("HH:mm:ss")
    let f = open(OverwolfLogPath, fmAppend)
    try:
      f.writeLine(fmt"[{ts}] {line}")
    finally:
      f.close()
  except CatchableError:
    discard

proc cleanGepEntityName*(raw: string): string =
  ## Normalizes Riot/Overwolf internal TFT identifiers (e.g. TFT19_Ahri, TFT_Item_SpearOfShojin) into display names.
  var s = raw.strip()
  if s.len == 0:
    return ""
  for pref in [
    "TFT_Item_", "TFT_Augment_", "TFT19_Augment_", "TFT18_Augment_",
    "TFT19_", "TFT18_", "TFT17_", "TFT16_", "TFT_",
    "DA_Component_", "DA_Augment19_", "DA_19_", "DA_"
  ]:
    if s.startsWith(pref) or s.toLowerAscii().startsWith(pref.toLowerAscii()):
      s = s[pref.len .. ^1]
      break
  s = s.replace("_", " ").strip()
  var spaced = ""
  for i, ch in s:
    if i > 0 and ch in {'A'..'Z'} and s[i - 1] in {'a'..'z', '0'..'9'}:
      spaced.add(' ')
    spaced.add(ch)
  spaced.splitWhitespace().join(" ")

proc parseJsonStringOrNode(n: JsonNode): JsonNode =
  if n == nil:
    return newJNull()
  if n.kind == JString:
    let t = n.getStr().strip()
    if t.startsWith("{") or t.startsWith("["):
      try:
        return parseJson(t)
      except CatchableError:
        discard
  n

proc parseUnitListFlexible(node: JsonNode): seq[OwnedUnit] =
  let resolved = parseJsonStringOrNode(node)
  var itemsList: seq[JsonNode] = @[]
  if resolved.kind == JArray:
    for el in resolved: itemsList.add(el)
  elif resolved.kind == JObject:
    for _, v in resolved:
      let sub = parseJsonStringOrNode(v)
      if sub.kind in {JObject, JString}:
        itemsList.add(sub)
      elif sub.kind == JArray:
        for el in sub: itemsList.add(el)

  for el in itemsList:
    if el.kind == JString:
      let nm = cleanGepEntityName(el.getStr())
      if nm.len >= 2:
        result.add(OwnedUnit(name: nm, stars: 1'u8, items: @[]))
    elif el.kind == JObject:
      var rawName = ""
      for k in ["name", "character_id", "characterId", "champion", "id"]:
        if el.hasKey(k) and el[k].kind == JString and el[k].getStr().strip().len > 0:
          rawName = el[k].getStr()
          break
      let nm = cleanGepEntityName(rawName)
      if nm.len < 2: continue
      var stars = 1'u8
      for sk in ["stars", "level", "tier"]:
        if el.hasKey(sk) and el[sk].kind in {JInt, JFloat}:
          let sv = if el[sk].kind == JInt: el[sk].getInt() else: int(el[sk].getFloat())
          if sv in 1..4:
            stars = uint8(sv)
            break
      var its: seq[string] = @[]
      for ik in ["items", "itemNames", "equipped_items"]:
        if el.hasKey(ik) and el[ik].kind == JArray:
          for itNode in el[ik]:
            let itRaw =
              if itNode.kind == JString: itNode.getStr()
              elif itNode.kind == JObject and itNode.hasKey("name") and itNode["name"].kind == JString: itNode["name"].getStr()
              else: ""
            let itClean = cleanGepEntityName(itRaw)
            if itClean.len > 0: its.add(itClean)
          break
      result.add(OwnedUnit(name: nm, stars: stars, items: its))

proc addShopName(res: var seq[string], raw: string) =
  let nm = cleanGepEntityName(raw)
  if nm.len >= 2 and res.len < 5:
    res.add(nm)

proc parseShopFlexible(node: JsonNode): seq[string] =
  let resolved = parseJsonStringOrNode(node)
  if resolved.kind == JArray:
    for el in resolved:
      if el.kind == JString: addShopName(result, el.getStr())
      elif el.kind == JObject:
        for k in ["name", "champion", "character_id", "id"]:
          if el.hasKey(k) and el[k].kind == JString:
            addShopName(result, el[k].getStr())
            break
  elif resolved.kind == JObject:
    for _, v in resolved:
      let sub = parseJsonStringOrNode(v)
      if sub.kind == JString:
        addShopName(result, sub.getStr())
      elif sub.kind == JObject:
        for k in ["name", "champion", "character_id", "id"]:
          if sub.hasKey(k) and sub[k].kind == JString:
            addShopName(result, sub[k].getStr())
            break
      elif sub.kind == JArray:
        for el in sub:
          if el.kind == JString: addShopName(result, el.getStr())
          elif el.kind == JObject and el.hasKey("name") and el["name"].kind == JString:
            addShopName(result, el["name"].getStr())

proc addAugName(res: var seq[string], seen: var HashSet[string], raw: string, maxLen: int) =
  let nm = cleanGepEntityName(raw)
  let k = engine.normalize(nm)
  if k.len >= 3 and (not seen.contains(k)) and res.len < maxLen:
    seen.incl(k)
    res.add(nm)

proc parseAugListFlexible(node: JsonNode, maxLen: int = 3): seq[string] =
  let resolved = parseJsonStringOrNode(node)
  var seen = initHashSet[string]()
  if resolved.kind == JArray:
    for el in resolved:
      if el.kind == JString: addAugName(result, seen, el.getStr(), maxLen)
      elif el.kind == JObject:
        for k in ["name", "augment_name", "id"]:
          if el.hasKey(k) and el[k].kind == JString:
            addAugName(result, seen, el[k].getStr(), maxLen)
            break
  elif resolved.kind == JObject:
    for _, v in resolved:
      let sub = parseJsonStringOrNode(v)
      if sub.kind == JString: addAugName(result, seen, sub.getStr(), maxLen)
      elif sub.kind == JObject:
        for k in ["name", "augment_name", "id"]:
          if sub.hasKey(k) and sub[k].kind == JString:
            addAugName(result, seen, sub[k].getStr(), maxLen)
            break
      elif sub.kind == JArray:
        for el in sub:
          if el.kind == JString: addAugName(result, seen, el.getStr(), maxLen)
          elif el.kind == JObject and el.hasKey("name") and el["name"].kind == JString:
            addAugName(result, seen, el["name"].getStr(), maxLen)

proc getIntField(obj: JsonNode, keys: openArray[string]): tuple[ok: bool, val: int] =
  if obj == nil or obj.kind != JObject:
    return (false, 0)
  for k in keys:
    if obj.hasKey(k):
      let v = obj[k]
      if v.kind == JInt: return (true, v.getInt())
      if v.kind == JFloat: return (true, int(v.getFloat()))
      if v.kind == JString:
        try: return (true, parseInt(v.getStr().strip()))
        except ValueError: discard
  (false, 0)

proc applyBridgePayload*(base: PracticeInput, body: string): tuple[
    ok: bool, merged: PracticeInput, updatedFields: int, summary: string, errMsg: string] =
  ## Merges direct JSON state or Overwolf GEP payloads into PracticeInput safely.
  let trimmed = body.strip()
  if trimmed.len == 0:
    return (false, base, 0, "", "Empty JSON body")
  var doc: JsonNode
  try:
    doc = parseJson(trimmed)
  except CatchableError as e:
    return (false, base, 0, "", "Invalid JSON: " & e.msg)
  if doc.kind != JObject:
    return (false, base, 0, "", "Payload must be a JSON object")

  var merged = base
  var updated = 0
  var tags: seq[string] = @[]

  # 1) Direct fields
  if doc.hasKey("stage") and doc["stage"].kind == JString and doc["stage"].getStr().strip().len > 0:
    merged.stage = doc["stage"].getStr().strip()
    inc updated
    tags.add("stage=" & merged.stage)
  let fHp = getIntField(doc, ["hp", "health"])
  if fHp.ok and fHp.val in 0..100:
    merged.hp = fHp.val
    inc updated
    tags.add("hp=" & $merged.hp)
  let fGold = getIntField(doc, ["gold"])
  if fGold.ok and fGold.val in 0..500:
    merged.gold = fGold.val
    inc updated
    tags.add("gold=" & $merged.gold)
  let fLvl = getIntField(doc, ["level"])
  if fLvl.ok and fLvl.val in 1..11:
    merged.level = fLvl.val
    inc updated
    tags.add("lvl=" & $merged.level)
  let fXp = getIntField(doc, ["xp"])
  if fXp.ok and fXp.val >= 0:
    merged.xp = fXp.val
    inc updated

  if doc.hasKey("board"):
    let b = parseUnitListFlexible(doc["board"])
    if b.len > 0 or (doc["board"].kind == JArray and doc["board"].len == 0):
      merged.board = b
      inc updated
      tags.add("board=" & $b.len)
  if doc.hasKey("bench"):
    let bn = parseUnitListFlexible(doc["bench"])
    if bn.len > 0 or (doc["bench"].kind == JArray and doc["bench"].len == 0):
      merged.bench = bn
      inc updated
      tags.add("bench=" & $bn.len)
  if doc.hasKey("shop"):
    let sh = parseShopFlexible(doc["shop"])
    if sh.len > 0:
      merged.shop = sh
      inc updated
      tags.add("shop=" & $sh.len)
  if doc.hasKey("selected_augments"):
    let augs = parseAugListFlexible(doc["selected_augments"], 3)
    if augs.len > 0:
      merged.selectedAugments = augs
      inc updated
      tags.add("augs=" & $augs.len)
  if doc.hasKey("augment_choices"):
    let chc = parseAugListFlexible(doc["augment_choices"], 3)
    if chc.len > 0:
      merged.augmentChoices = chc
      inc updated
      tags.add("choices=" & $chc.len)
  if doc.hasKey("components") and doc["components"].kind == JArray:
    var comps: seq[string] = @[]
    for el in doc["components"]:
      if el.kind == JString and el.getStr().strip().len > 0:
        comps.add(cleanGepEntityName(el.getStr()))
    merged.components = comps
    inc updated
  if doc.hasKey("completed_items") and doc["completed_items"].kind == JArray:
    var cits: seq[string] = @[]
    for el in doc["completed_items"]:
      if el.kind == JString and el.getStr().strip().len > 0:
        cits.add(cleanGepEntityName(el.getStr()))
    merged.completedItems = cits
    inc updated

  # 2) Overwolf GEP wrapper (`info` / `feature` / `data` / `events`)
  var infoNode: JsonNode = nil
  if doc.hasKey("info") and doc["info"].kind == JObject:
    infoNode = doc["info"]
  elif doc.hasKey("data") and doc["data"].kind == JObject:
    infoNode = doc["data"]
  elif doc.hasKey("me") or doc.hasKey("store") or doc.hasKey("match_info") or doc.hasKey("augments"):
    infoNode = doc

  if infoNode != nil and infoNode.kind == JObject:
    let snippet = if trimmed.len > 500: trimmed[0 ..< 500] & "..." else: trimmed
    appendOverwolfEventLog("GEP_PAYLOAD " & snippet)

    if infoNode.hasKey("me") and infoNode["me"].kind == JObject:
      let me = infoNode["me"]
      let mg = getIntField(me, ["gold", "currentGold"])
      if mg.ok and mg.val in 0..500:
        merged.gold = mg.val; inc updated; tags.add("gep_gold=" & $mg.val)
      let ml = getIntField(me, ["level"])
      if ml.ok and ml.val in 1..11:
        merged.level = ml.val; inc updated; tags.add("gep_lvl=" & $ml.val)
      let mh = getIntField(me, ["health", "hp"])
      if mh.ok and mh.val in 0..100:
        merged.hp = mh.val; inc updated; tags.add("gep_hp=" & $mh.val)
      let mxp = getIntField(me, ["xp"])
      if mxp.ok and mxp.val >= 0:
        merged.xp = mxp.val; inc updated

    if infoNode.hasKey("match_info") and infoNode["match_info"].kind == JObject:
      let mi = infoNode["match_info"]
      for sk in ["stage", "round", "round_num"]:
        if mi.hasKey(sk) and mi[sk].kind == JString and "-" in mi[sk].getStr():
          merged.stage = mi[sk].getStr().strip()
          inc updated; tags.add("gep_stage=" & merged.stage)
          break

    if infoNode.hasKey("board"):
      let bNode =
        if infoNode["board"].kind == JObject and infoNode["board"].hasKey("board_pieces"):
          infoNode["board"]["board_pieces"]
        else:
          infoNode["board"]
      let b = parseUnitListFlexible(bNode)
      if b.len > 0:
        merged.board = b; inc updated; tags.add("gep_board=" & $b.len)

    if infoNode.hasKey("bench"):
      let bnNode =
        if infoNode["bench"].kind == JObject and infoNode["bench"].hasKey("bench_pieces"):
          infoNode["bench"]["bench_pieces"]
        else:
          infoNode["bench"]
      let bn = parseUnitListFlexible(bnNode)
      if bn.len > 0:
        merged.bench = bn; inc updated; tags.add("gep_bench=" & $bn.len)

    if infoNode.hasKey("store"):
      let stNode =
        if infoNode["store"].kind == JObject and infoNode["store"].hasKey("shop_pieces"):
          infoNode["store"]["shop_pieces"]
        else:
          infoNode["store"]
      let sh = parseShopFlexible(stNode)
      if sh.len > 0:
        merged.shop = sh; inc updated; tags.add("gep_shop=" & $sh.len)

    if infoNode.hasKey("augments"):
      let augObj = parseJsonStringOrNode(infoNode["augments"])
      if augObj.kind == JObject:
        for ck in ["augment_choices", "augments_choices", "choices", "offered"]:
          if augObj.hasKey(ck):
            let chc = parseAugListFlexible(augObj[ck], 3)
            if chc.len > 0:
              merged.augmentChoices = chc; inc updated; tags.add("gep_choices=" & $chc.len)
        for ak in ["selected_augments", "me", "chosen", "augments"]:
          if augObj.hasKey(ak):
            let sel = parseAugListFlexible(augObj[ak], 3)
            if sel.len > 0:
              merged.selectedAugments = sel; inc updated; tags.add("gep_augs=" & $sel.len)
      else:
        let sel = parseAugListFlexible(augObj, 3)
        if sel.len > 0:
          merged.selectedAugments = sel; inc updated; tags.add("gep_augs=" & $sel.len)

  let sumStr = if tags.len > 0: tags.join(", ") else: "payload recebido"
  (true, merged, updated, sumStr, "")

proc initBridgeServer*(port: uint16 = 8787'u16): BridgeServer =
  ## Initializes a non-blocking HTTP bridge bound strictly to loopback 127.0.0.1.
  result.port = port
  try:
    let sock = newSocket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
    sock.setSockOpt(OptReuseAddr, true)
    sock.bindAddr(Port(port), "127.0.0.1")
    sock.listen(16)
    sock.getFd().setBlocking(false)
    result.sock = sock
    result.active = true
  except CatchableError as e:
    result.active = false
    result.errMsg = e.msg

proc closeBridgeServer*(srv: var BridgeServer) =
  if srv.active and srv.sock != nil:
    try:
      srv.sock.close()
    except CatchableError:
      discard
  srv.active = false
  srv.sock = nil

proc sendHttpResponse(client: Socket, statusLine, contentType, body: string) =
  let hdrs =
    "HTTP/1.1 " & statusLine & "\r\n" &
    "Content-Type: " & contentType & "\r\n" &
    "Content-Length: " & $body.len & "\r\n" &
    "Access-Control-Allow-Origin: *\r\n" &
    "Access-Control-Allow-Methods: GET, POST, OPTIONS\r\n" &
    "Access-Control-Allow-Headers: Content-Type\r\n" &
    "Connection: close\r\n\r\n"
  try:
    client.send(hdrs & body)
  except CatchableError:
    discard

proc buildBridgeUiHtml(port: uint16): string =
  """<!doctype html><html lang="pt-BR"><head><meta charset="utf-8"><title>TFT Overlay Ponte HTTP</title>
<style>body{font-family:Segoe UI,sans-serif;background:#0a0e18;color:#eaf2ff;padding:20px;max-width:740px;margin:auto}
h2{color:#fad069}textarea{width:100%;height:180px;background:#141b2a;color:#eaf2ff;border:1px solid #485c7e;padding:10px;font-family:monospace}
button{background:#18625c;color:#fff;border:1px solid #fad069;padding:10px 18px;font-weight:bold;cursor:pointer;margin-top:8px}
pre{background:#141b2a;padding:10px;border:1px solid #485c7e;overflow:auto}</style></head>
<body><h2>TFT Overlay - Ponte HTTP Local (127.0.0.1:""" & $port & """)</h2>
<p>Envie um JSON via <code>POST /state</code> (ou use o app Overwolf em <code>overwolf-bridge/</code>).</p>
<textarea id="inp">{"stage":"4-1","hp":82,"gold":62,"level":7,"board":[{"name":"Ahri","stars":2,"items":["Spear of Shojin"]},{"name":"Alune","stars":2}],"selected_augments":["Staffsmith"]}</textarea><br>
<button onclick="sendState()">Enviar Estado para o Overlay</button>
<button onclick="loadState()">Ver Estado Atual</button>
<pre id="out">Pronto.</pre>
<script>
async function sendState(){const r=await fetch('/state',{method:'POST',headers:{'Content-Type':'application/json'},body:document.getElementById('inp').value});document.getElementById('out').textContent=await r.text();}
async function loadState(){const r=await fetch('/state');document.getElementById('out').textContent=await r.text();}
</script></body></html>"""

proc pollBridgeServer*(srv: var BridgeServer, currentInput: PracticeInput,
                       targetCompPt: string, selfTraitsSummary: string): tuple[
                         updated: bool, nextInput: PracticeInput, summary: string] =
  ## Non-blocking poll (0ms selectRead): processes up to 4 pending HTTP requests per tick.
  result.nextInput = currentInput
  if (not srv.active) or srv.sock == nil:
    return
  var handled = 0
  while handled < 4:
    var readFds = @[srv.sock.getFd()]
    var ready = 0
    try:
      ready = selectRead(readFds, 0)
    except CatchableError:
      break
    if ready <= 0:
      break

    var client = newSocket()
    try:
      srv.sock.accept(client)
    except CatchableError:
      try: client.close() except CatchableError: discard
      break

    inc handled
    try:
      client.getFd().setBlocking(true)
      let reqLine = client.recvLine(timeout = 120).strip()
      if reqLine.len == 0:
        continue
      let parts = reqLine.splitWhitespace()
      if parts.len < 2:
        sendHttpResponse(client, "400 Bad Request", "application/json", """{"ok":false,"error":"malformed request"}""")
        continue
      let meth = parts[0].toUpperAscii()
      let path = parts[1].split('?')[0]

      var contentLen = 0
      var hdrLines = 0
      while hdrLines < 40:
        let hl = client.recvLine(timeout = 120)
        if hl == "\r\n" or hl == "":
          break
        let colon = hl.find(':')
        if colon > 0:
          let k = hl[0 ..< colon].strip().toLowerAscii()
          let v = hl[colon + 1 .. ^1].strip()
          if k == "content-length":
            try: contentLen = parseInt(v)
            except ValueError: contentLen = 0
        inc hdrLines

      var body = ""
      if contentLen > 0 and contentLen <= MaxBridgeBodyBytes:
        body = client.recv(contentLen, timeout = 150)
      elif contentLen > MaxBridgeBodyBytes:
        sendHttpResponse(client, "413 Payload Too Large", "application/json", """{"ok":false,"error":"payload too large"}""")
        continue

      if meth == "OPTIONS":
        sendHttpResponse(client, "204 No Content", "text/plain", "")
      elif meth == "GET" and path == "/health":
        let resp = %*{
          "ok": true,
          "port": int(srv.port),
          "events_received": srv.eventsReceived,
          "last_source": srv.lastSource,
          "last_summary": srv.lastSummary
        }
        sendHttpResponse(client, "200 OK", "application/json; charset=utf-8", $resp)
      elif meth == "GET" and path == "/state":
        var bArr = newJArray()
        for u in result.nextInput.board:
          bArr.add(%*{"name": u.name, "stars": int(u.stars), "items": u.items})
        let resp = %*{
          "stage": result.nextInput.stage,
          "hp": result.nextInput.hp,
          "gold": result.nextInput.gold,
          "level": result.nextInput.level,
          "board": bArr,
          "shop": result.nextInput.shop,
          "selected_augments": result.nextInput.selectedAugments,
          "augment_choices": result.nextInput.augmentChoices,
          "target_comp_pt": targetCompPt,
          "self_traits": selfTraitsSummary,
          "events_received": srv.eventsReceived
        }
        sendHttpResponse(client, "200 OK", "application/json; charset=utf-8", pretty(resp, 2))
      elif meth == "GET" and path == "/":
        sendHttpResponse(client, "200 OK", "text/html; charset=utf-8", buildBridgeUiHtml(srv.port))
      elif meth == "POST" and path == "/state":
        let applied = applyBridgePayload(result.nextInput, body)
        if not applied.ok:
          sendHttpResponse(client, "400 Bad Request", "application/json; charset=utf-8", $(%*{"ok": false, "error": applied.errMsg}))
        else:
          inc srv.eventsReceived
          srv.lastSource = if "\"info\"" in body or "\"match_info\"" in body: "overwolf-gep" else: "http-json"
          srv.lastSummary = applied.summary
          result.nextInput = applied.merged
          if applied.updatedFields > 0:
            result.updated = true
            result.summary = applied.summary
          let resp = %*{
            "ok": true,
            "updated_fields": applied.updatedFields,
            "summary": applied.summary,
            "events_received": srv.eventsReceived
          }
          sendHttpResponse(client, "200 OK", "application/json; charset=utf-8", $resp)
      else:
        sendHttpResponse(client, "404 Not Found", "application/json", """{"ok":false,"error":"not found"}""")
    except CatchableError:
      discard
    finally:
      try: client.close() except CatchableError: discard
