## Live TFTAcademy HTTPS meta sync (pure Nim + winhttp.dll, zero external dependencies).
## Synchronizes data/meta_dataset.json & data/tft_meta.mbvm8k2 to the active live TFT Set & Patch.

import std/[json, os, strformat, strutils, tables, times]
import ./models, ./mbvm_store

type
  HINTERNET = pointer
  INTERNET_PORT = uint16
  DWORD = uint32
  BOOL = int32

const
  WINHTTP_ACCESS_TYPE_NO_PROXY = 1'u32
  WINHTTP_FLAG_SECURE = 0x00800000'u32
  MaxHttpPayloadBytes = 4_000_000

proc WinHttpOpen(pszAgentW: WideCString, dwAccessType: DWORD, pszProxyW, pszProxyBypassW: WideCString, dwFlags: DWORD): HINTERNET {.stdcall, dynlib: "winhttp.dll", importc.}
proc WinHttpConnect(hSession: HINTERNET, pswzServerName: WideCString, nServerPort: INTERNET_PORT, dwReserved: DWORD): HINTERNET {.stdcall, dynlib: "winhttp.dll", importc.}
proc WinHttpOpenRequest(hConnect: HINTERNET, pwszVerb, pwszObjectName, pwszVersion, pwszReferrer: WideCString, ppwszAcceptTypes: pointer, dwFlags: DWORD): HINTERNET {.stdcall, dynlib: "winhttp.dll", importc.}
proc WinHttpSetTimeouts(hInternet: HINTERNET, nResolveTimeout, nConnectTimeout, nSendTimeout, nReceiveTimeout: int32): BOOL {.stdcall, dynlib: "winhttp.dll", importc.}
proc WinHttpSendRequest(hRequest: HINTERNET, lpszHeaders: WideCString, dwHeadersLength: DWORD, lpOptional: pointer, dwOptionalLength, dwTotalLength: DWORD, dwContext: pointer): BOOL {.stdcall, dynlib: "winhttp.dll", importc.}
proc WinHttpReceiveResponse(hRequest: HINTERNET, lpReserved: pointer): BOOL {.stdcall, dynlib: "winhttp.dll", importc.}
proc WinHttpQueryDataAvailable(hRequest: HINTERNET, lpdwNumberOfBytesAvailable: ptr DWORD): BOOL {.stdcall, dynlib: "winhttp.dll", importc.}
proc WinHttpReadData(hRequest: HINTERNET, lpBuffer: pointer, dwNumberOfBytesToRead: DWORD, lpdwNumberOfBytesRead: ptr DWORD): BOOL {.stdcall, dynlib: "winhttp.dll", importc.}
proc WinHttpCloseHandle(hInternet: HINTERNET): BOOL {.stdcall, dynlib: "winhttp.dll", importc.}

proc httpGetHttps*(host, path: string, timeoutMs: int32 = 15000): string =
  ## Performs fail-closed HTTPS GET over winhttp.dll with strict 4 MB ceiling.
  let hSess = WinHttpOpen(newWideCString("TftGpuOverlay/1.0"), WINHTTP_ACCESS_TYPE_NO_PROXY, nil, nil, 0)
  if hSess == nil:
    raise newException(IOError, "WinHttpOpen failed")
  defer: discard WinHttpCloseHandle(hSess)
  discard WinHttpSetTimeouts(hSess, timeoutMs, timeoutMs, timeoutMs, timeoutMs)

  let hConn = WinHttpConnect(hSess, newWideCString(host), 443'u16, 0)
  if hConn == nil:
    raise newException(IOError, "WinHttpConnect failed for " & host)
  defer: discard WinHttpCloseHandle(hConn)

  let hReq = WinHttpOpenRequest(hConn, newWideCString("GET"), newWideCString(path), nil, nil, nil, WINHTTP_FLAG_SECURE)
  if hReq == nil:
    raise newException(IOError, "WinHttpOpenRequest failed for " & path)
  defer: discard WinHttpCloseHandle(hReq)

  if WinHttpSendRequest(hReq, nil, 0, nil, 0, 0, nil) == 0:
    raise newException(IOError, "HTTPS send failed for " & host & path)
  if WinHttpReceiveResponse(hReq, nil) == 0:
    raise newException(IOError, "HTTPS response failed for " & host & path)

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
    if payload.len > MaxHttpPayloadBytes:
      raise newException(ValueError, "HTTPS payload exceeded 4MB limit for " & path)

  if payload.len == 0:
    raise newException(IOError, "Empty HTTPS response for " & host & path)
  payload

type
  PtBrDDragonSyncResult* = object
    version*: string
    traitsCount*: int
    augmentsCount*: int
    outPath*: string

proc syncPtBrDDragon*(outPath: string = "data/ptbr_ddragon.json"): PtBrDDragonSyncResult =
  ## Fetches official Riot Data Dragon PT-BR Set 19 traits & augments and writes atomically.
  let versRaw = httpGetHttps("ddragon.leagueoflegends.com", "/api/versions.json", 12000)
  let versDoc = parseJson(versRaw)
  if versDoc.kind != JArray or versDoc.len == 0 or versDoc[0].kind != JString:
    raise newException(ValueError, "Invalid DDragon versions.json payload")
  let ver = versDoc[0].getStr().strip()
  if ver.len == 0:
    raise newException(ValueError, "Empty DDragon version string")

  let traitsRaw = httpGetHttps("ddragon.leagueoflegends.com", fmt"/cdn/{ver}/data/pt_BR/tft-trait.json", 12000)
  let augsRaw = httpGetHttps("ddragon.leagueoflegends.com", fmt"/cdn/{ver}/data/pt_BR/tft-augments.json", 15000)

  let traitsDoc = parseJson(traitsRaw)
  let augsDoc = parseJson(augsRaw)
  if traitsDoc.kind != JObject or not traitsDoc.hasKey("data") or traitsDoc["data"].kind != JObject:
    raise newException(ValueError, "Invalid DDragon pt_BR tft-trait.json")
  if augsDoc.kind != JObject or not augsDoc.hasKey("data") or augsDoc["data"].kind != JObject:
    raise newException(ValueError, "Invalid DDragon pt_BR tft-augments.json")

  var traitsPt = newJObject()
  var tCount = 0
  for k, v in traitsDoc["data"]:
    if v.kind == JObject and v.hasKey("name") and v["name"].kind == JString:
      let nm = v["name"].getStr().strip()
      if nm.len > 0:
        traitsPt[k] = %nm
        inc tCount

  var augsPt = newJObject()
  var aCount = 0
  for k, v in augsDoc["data"]:
    if v.kind == JObject and v.hasKey("name") and v["name"].kind == JString:
      let nm = v["name"].getStr().strip()
      if nm.len > 0:
        augsPt[k] = %nm
        inc aCount

  if tCount < 10 or aCount < 50:
    raise newException(ValueError, fmt"Incomplete DDragon PT-BR catalog (traits={tCount}, augments={aCount})")

  let fetchedAt = now().utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'")
  let doc = %*{
    "version": ver,
    "fetched_at": fetchedAt,
    "traits_pt": traitsPt,
    "augments_pt": augsPt
  }
  let outDir = parentDir(outPath)
  if outDir.len > 0 and not dirExists(outDir): createDir(outDir)
  let tmpPath = outPath & ".tmp"
  writeFile(tmpPath, pretty(doc, 2))
  moveFile(tmpPath, outPath)

  PtBrDDragonSyncResult(
    version: ver,
    traitsCount: tCount,
    augmentsCount: aCount,
    outPath: outPath
  )

proc splitCamelCase(s: string): string =
  for i, ch in s:
    if i > 0 and ch in {'A'..'Z'} and s[i - 1] in {'a'..'z', '0'..'9'}:
      result.add(' ')
    result.add(ch)

proc humanizeApiName*(apiName: string): string =
  ## Converts TFTAcademy API identifiers (e.g. DA_19_Ahri, DA_Alune19, DA_SpearOfShojin) into display names.
  var s = apiName.strip()
  for pref in [
    "DA_Component_", "DA_Augment19_", "DA_Augment18_", "DA_Augment17_", "DA_Augment16_",
    "DA_KDA19_", "DA_IonicSpark19_", "DA_DemonVision19_", "DA_Classical19_",
    "DA_19_", "DA_18_", "DA_17_", "DA_16_", "DA_",
    "TFT_Item_", "TFT_Augment_", "TFT19_", "TFT18_", "TFT17_", "TFT16_", "TFT_"
  ]:
    if s.startsWith(pref):
      s = s[pref.len .. ^1]
      break

  s = s.replace("_", " ")
  # Strip trailing set digits (16..29) from champion names like Alune19 -> Alune
  for suffix in ["19", "18", "17", "16", "15", "14"]:
    if s.endsWith(suffix) and s.len > suffix.len + 1:
      s = s[0 ..< (s.len - suffix.len)]
      break

  case s.toLowerAscii()
  of "drmundo": return "Dr. Mundo"
  of "jarvaniv": return "Jarvan IV"
  of "leesin": return "Lee Sin"
  of "masteryi": return "Master Yi"
  of "missfortune": return "Miss Fortune"
  of "tahmkench": return "Tahm Kench"
  of "twistedfate": return "Twisted Fate"
  of "xinzhao": return "Xin Zhao"
  of "kogmaw": return "Kog'Maw"
  of "reksai": return "Rek'Sai"
  of "khazix": return "Kha'Zix"
  of "chogath": return "Cho'Gath"
  of "velkoz": return "Vel'Koz"
  of "rabadonsdeathcap": return "Rabadon's Deathcap"
  of "thiefsgloves": return "Thief's Gloves"
  of "warmogsarmor": return "Warmog's Armor"
  of "guinsoosrageblade": return "Guinsoo's Rageblade"
  of "titansresolve": return "Titan's Resolve"
  of "steraksgage": return "Sterak's Gage"
  of "archangelsstaff": return "Archangel's Staff"
  of "nashorstooth": return "Nashor's Tooth"
  of "jeweledgauntlet": return "Jeweled Gauntlet"
  of "spearofshojin": return "Spear of Shojin"
  of "infinityedge": return "Infinity Edge"
  of "lastwhisper": return "Last Whisper"
  of "gargoylestoneplate": return "Gargoyle Stoneplate"
  else: discard

  splitCamelCase(s).splitWhitespace().join(" ").strip()

proc parseLivePatchAndSet*(dataJsonRaw: string): tuple[patch: string, setNumber: int64] =
  let root = parseJson(dataJsonRaw)
  var patch = ""
  if root.hasKey("nodes") and root["nodes"].kind == JArray:
    for node in root["nodes"]:
      if node.kind == JObject and node.hasKey("data") and node["data"].kind == JArray:
        for item in node["data"]:
          if item.kind == JString:
            let val = item.getStr().strip()
            if val.len >= 3 and val[0] in {'1'..'9'} and '.' in val:
              patch = val
              break
      if patch.len > 0: break
  if patch.len == 0:
    raise newException(ValueError, "Could not detect active patch from TFTAcademy __data.json")
  let dotPos = patch.find('.')
  let majorStr = if dotPos > 0: patch[0 ..< dotPos] else: patch
  let setNum = int64(parseInt(majorStr))
  (patch, setNum)

proc toUnitRefJson(uNode: JsonNode): JsonNode =
  let apiName = if uNode.hasKey("apiName") and uNode["apiName"].kind == JString: uNode["apiName"].getStr() else: ""
  let stars = if uNode.hasKey("stars") and uNode["stars"].kind == JInt: max(1, uNode["stars"].getInt()) else: 2
  var itemsArr = newJArray()
  if uNode.hasKey("items") and uNode["items"].kind == JArray:
    for it in uNode["items"]:
      if it.kind == JString:
        itemsArr.add(%humanizeApiName(it.getStr()))
  var obj = %*{
    "api_name": apiName,
    "name": humanizeApiName(apiName),
    "stars": stars,
    "items": itemsArr
  }
  if uNode.hasKey("boardIndex") and uNode["boardIndex"].kind == JInt:
    obj["board_index"] = uNode["boardIndex"]
  obj

proc syncLiveMetaDataset*(outDatasetPath, outMbvmPath: string): tuple[patch: string, setNumber: int64, compsCount, itemsCount, augmentsCount: int] =
  ## Fetches live Set & Patch from TFTAcademy HTTPS API, writes dataset atomically, and rebuilds MBVM8K2.
  let dataRaw = httpGetHttps("tftacademy.com", "/tierlist/comps/__data.json")
  let (patch, setNum) = parseLivePatchAndSet(dataRaw)
  let fetchedAt = now().format("yyyy-MM-dd'T'HH:mm:ss'Z'")

  let compsRaw = httpGetHttps("tftacademy.com", fmt"/api/tierlist/comps?set={setNum}")
  let itemsRaw = httpGetHttps("tftacademy.com", fmt"/api/tierlist/items?set={setNum}")
  let augsRaw = httpGetHttps("tftacademy.com", fmt"/api/tierlist/augments?set={setNum}")

  let compsDoc = parseJson(compsRaw)
  let itemsDoc = parseJson(itemsRaw)
  let augsDoc = parseJson(augsRaw)

  if not compsDoc.hasKey("guides") or compsDoc["guides"].kind != JArray:
    raise newException(ValueError, "Unexpected comps API response (missing guides[])")

  var compsArr = newJArray()
  var sourceUpdatedAt = ""
  for g in compsDoc["guides"]:
    if g.kind != JObject: continue
    if g.hasKey("isPublic") and g["isPublic"].kind == JBool and not g["isPublic"].getBool():
      continue
    let slug = if g.hasKey("compSlug") and g["compSlug"].kind == JString: g["compSlug"].getStr() else: ""
    if slug.len == 0: continue
    let gSet = if g.hasKey("set") and g["set"].kind == JInt: g["set"].getBiggestInt() else: 0'i64
    if gSet != setNum: continue

    let updated = if g.hasKey("updated") and g["updated"].kind == JString: g["updated"].getStr() else: ""
    if updated > sourceUpdatedAt: sourceUpdatedAt = updated

    var coreArr = newJArray()
    var itemPrioArr = newJArray()
    if g.hasKey("finalComp") and g["finalComp"].kind == JArray:
      for u in g["finalComp"]:
        if u.kind != JObject: continue
        let uRef = toUnitRefJson(u)
        coreArr.add(uRef)
        if uRef["items"].len > 0:
          itemPrioArr.add(%*{
            "holder": uRef["name"].getStr(),
            "holder_api_name": uRef["api_name"].getStr(),
            "items": uRef["items"]
          })

    var earlyArr = newJArray()
    if g.hasKey("earlyComp") and g["earlyComp"].kind == JArray:
      for u in g["earlyComp"]:
        if u.kind == JObject:
          earlyArr.add(toUnitRefJson(u))

    var optArr = newJArray()
    for field in ["maxCap", "altBuilds"]:
      if g.hasKey(field) and g[field].kind == JArray:
        for u in g[field]:
          if u.kind == JObject:
            optArr.add(toUnitRefJson(u))

    var augsList = newJArray()
    var augApiList = newJArray()
    var seenCompAugs = initTable[string, bool]()
    proc pushCompAug(apiName: string) =
      let clean = apiName.strip()
      if clean.len > 0 and not seenCompAugs.hasKey(clean):
        seenCompAugs[clean] = true
        augApiList.add(%clean)
        augsList.add(%humanizeApiName(clean))
    if g.hasKey("augments") and g["augments"].kind == JArray:
      for ag in g["augments"]:
        if ag.kind == JObject and ag.hasKey("apiName") and ag["apiName"].kind == JString:
          pushCompAug(ag["apiName"].getStr())
    if g.hasKey("overlayAugments") and g["overlayAugments"].kind == JArray:
      for ag in g["overlayAugments"]:
        if ag.kind == JString:
          pushCompAug(ag.getStr())
        elif ag.kind == JObject and ag.hasKey("apiName") and ag["apiName"].kind == JString:
          pushCompAug(ag["apiName"].getStr())

    var augPrio = newJArray()
    if g.hasKey("augmentTypes") and g["augmentTypes"].kind == JArray:
      for t in g["augmentTypes"]:
        if t.kind == JString: augPrio.add(t)

    var carouselArr = newJArray()
    if g.hasKey("carousel") and g["carousel"].kind == JArray:
      for item in g["carousel"]:
        if item.kind == JObject and item.hasKey("apiName") and item["apiName"].kind == JString:
          carouselArr.add(%humanizeApiName(item["apiName"].getStr()))
        elif item.kind == JString:
          carouselArr.add(%humanizeApiName(item.getStr()))

    var levelUpArr = newJArray()
    if g.hasKey("levelUpUnits") and g["levelUpUnits"].kind == JArray:
      for u in g["levelUpUnits"]:
        if u.kind == JObject and u.hasKey("apiName") and u["apiName"].kind == JString:
          levelUpArr.add(%humanizeApiName(u["apiName"].getStr()))

    var maxCapSwapsArr = newJArray()
    if g.hasKey("maxCap") and g["maxCap"].kind == JArray:
      for u in g["maxCap"]:
        if u.kind == JObject and u.hasKey("apiName") and u["apiName"].kind == JString:
          let nextName = humanizeApiName(u["apiName"].getStr())
          var preds: seq[string] = @[]
          if u.hasKey("predecessors") and u["predecessors"].kind == JArray:
            for pr in u["predecessors"]:
              if pr.kind == JString:
                let pn = humanizeApiName(pr.getStr())
                if pn.len > 0: preds.add(pn)
          if preds.len > 0:
            let pStr = preds.join("/")
            maxCapSwapsArr.add(%fmt"{pStr} -> {nextName}")
          else:
            maxCapSwapsArr.add(%nextName)

    var anomArr = newJArray()
    if g.hasKey("anomaliedChampions"):
      let ac = g["anomaliedChampions"]
      if ac.kind == JObject and ac.hasKey("apiName") and ac["apiName"].kind == JString:
        anomArr.add(%humanizeApiName(ac["apiName"].getStr()))
      elif ac.kind == JArray:
        for u in ac:
          if u.kind == JObject and u.hasKey("apiName") and u["apiName"].kind == JString:
            anomArr.add(%humanizeApiName(u["apiName"].getStr()))
          elif u.kind == JString:
            anomArr.add(%humanizeApiName(u.getStr()))

    var mainChamp = ""
    var mainChampCost = 0
    if g.hasKey("mainChampion") and g["mainChampion"].kind == JObject:
      let mc = g["mainChampion"]
      if mc.hasKey("apiName") and mc["apiName"].kind == JString:
        mainChamp = humanizeApiName(mc["apiName"].getStr())
      if mc.hasKey("cost") and mc["cost"].kind == JInt:
        mainChampCost = mc["cost"].getInt()

    let metaTitle = if g.hasKey("metaTitle") and g["metaTitle"].kind == JString: g["metaTitle"].getStr() else: ""

    var s2 = ""
    var s3 = ""
    var s4 = ""
    var tipsArr = newJArray()
    if g.hasKey("augmentsTip") and g["augmentsTip"].kind == JString and g["augmentsTip"].getStr().len > 0:
      tipsArr.add(g["augmentsTip"])
    if g.hasKey("tips") and g["tips"].kind == JArray:
      for tp in g["tips"]:
        if tp.kind == JObject:
          let st = if tp.hasKey("stage") and tp["stage"].kind == JString: tp["stage"].getStr() else: ""
          let tx = if tp.hasKey("tip") and tp["tip"].kind == JString: tp["tip"].getStr() else: ""
          if st.toLowerAscii() == "stage 2": s2 = tx
          elif st.toLowerAscii() == "stage 3": s3 = tx
          elif st.toLowerAscii() == "stage 4": s4 = tx
          elif tx.len > 0: tipsArr.add(%tx)

    let title = if g.hasKey("title") and g["title"].kind == JString: g["title"].getStr() else: slug
    let tier = if g.hasKey("tier") and g["tier"].kind == JString: g["tier"].getStr() else: "A"
    let style = if g.hasKey("style") and g["style"].kind == JString: g["style"].getStr() else: "Fast 8"
    let diff = if g.hasKey("difficulty") and g["difficulty"].kind == JString: g["difficulty"].getStr() else: "MEDIUM"

    compsArr.add(%*{
      "name": title,
      "slug": slug,
      "patch": patch,
      "set_number": setNum,
      "tier": tier,
      "playstyle": style,
      "difficulty": diff,
      "meta_title": metaTitle,
      "main_champion": mainChamp,
      "main_champion_cost": mainChampCost,
      "core_units": coreArr,
      "optional_units": optArr,
      "augments": augsList,
      "augment_api_names": augApiList,
      "augment_priority": augPrio,
      "early_units": earlyArr,
      "item_priority": itemPrioArr,
      "positioning": coreArr,
      "carousel": carouselArr,
      "level_up_units": levelUpArr,
      "max_cap_swaps": maxCapSwapsArr,
      "anomalied_champions": anomArr,
      "stage_2": s2,
      "stage_3": s3,
      "stage_4": s4,
      "tips": tipsArr,
      "source_url": fmt"https://tftacademy.com/tierlist/comps/{slug}",
      "fetched_at": fetchedAt
    })

  var itemsArr = newJArray()
  var seenItems = initTable[string, bool]()
  if itemsDoc.hasKey("items_tierlists") and itemsDoc["items_tierlists"].kind == JArray:
    for tl in itemsDoc["items_tierlists"]:
      if tl.kind != JObject: continue
      let iType = if tl.hasKey("type") and tl["type"].kind == JString: tl["type"].getStr() else: "craftables"
      if tl.hasKey("tier") and tl["tier"].kind == JObject:
        for tierKey, listNode in tl["tier"]:
          if listNode.kind == JArray:
            for itemNode in listNode:
              if itemNode.kind == JString:
                let api = itemNode.getStr()
                if not seenItems.hasKey(api):
                  seenItems[api] = true
                  itemsArr.add(%*{
                    "name": humanizeApiName(api),
                    "api_name": api,
                    "tier": tierKey,
                    "item_type": iType,
                    "components": [],
                    "patch": patch,
                    "set_number": setNum,
                    "source_url": fmt"https://tftacademy.com/api/tierlist/items?set={setNum}",
                    "fetched_at": fetchedAt
                  })

  var augsArr = newJArray()
  var seenAugs = initTable[string, bool]()
  if augsDoc.hasKey("augments_tierlists") and augsDoc["augments_tierlists"].kind == JArray:
    for tl in augsDoc["augments_tierlists"]:
      if tl.kind != JObject: continue
      let augTier = if tl.hasKey("augmenttier") and tl["augmenttier"].kind == JInt: tl["augmenttier"].getInt() else: 2
      let st = if tl.hasKey("stage") and tl["stage"].kind == JString: tl["stage"].getStr() else: "All"
      if tl.hasKey("tier") and tl["tier"].kind == JObject:
        for tierKey, listNode in tl["tier"]:
          if listNode.kind == JArray:
            for augNode in listNode:
              if augNode.kind == JString:
                let api = augNode.getStr()
                let dedupKey = api & "@" & st
                if not seenAugs.hasKey(dedupKey):
                  seenAugs[dedupKey] = true
                  augsArr.add(%*{
                    "name": humanizeApiName(api),
                    "api_name": api,
                    "tier": tierKey,
                    "augment_tier": augTier,
                    "stage": st,
                    "patch": patch,
                    "set_number": setNum,
                    "source_url": fmt"https://tftacademy.com/api/tierlist/augments?set={setNum}",
                    "fetched_at": fetchedAt
                  })

  if compsArr.len < 5 or itemsArr.len == 0 or augsArr.len == 0:
    raise newException(ValueError, fmt"Incomplete live TFTAcademy sync (comps={compsArr.len}, items={itemsArr.len}, augs={augsArr.len})")

  let dsJson = %*{
    "patch": patch,
    "set_number": setNum,
    "fetched_at": fetchedAt,
    "source_updated_at": sourceUpdatedAt,
    "comps": compsArr,
    "items": itemsArr,
    "augments": augsArr
  }
  let serialized = pretty(dsJson, 2)
  let parsedDataset = parseDatasetJson(serialized)

  let dsDir = parentDir(outDatasetPath)
  if dsDir.len > 0 and not dirExists(dsDir): createDir(dsDir)
  let tmpDs = outDatasetPath & ".tmp"
  writeFile(tmpDs, serialized)
  moveFile(tmpDs, outDatasetPath)

  let (syms, graph) = compileMetaToMbvm8k2(parsedDataset)
  saveMbvm8k2Atomic(outMbvmPath, syms, graph)

  try:
    let ptOut = if dsDir.len > 0: dsDir / "ptbr_ddragon.json" else: "data/ptbr_ddragon.json"
    discard syncPtBrDDragon(ptOut)
  except CatchableError:
    discard

  (patch, setNum, compsArr.len, itemsArr.len, augsArr.len)
