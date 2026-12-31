## Official Riot Games TFT REST API client (pure Nim 2.2+, --mm:orc, winhttp.dll, zero external deps).
## Reads RIOT_API_KEY strictly from runtime environment; never persists or logs API credentials.

import std/[algorithm, json, strformat, strutils, tables, times]
import ./models, ./engine, ./mbvm_store, ./tactical_extras, ./lobby_scout, ./i18n_pt, ./http_bridge

type
  HINTERNET = pointer
  INTERNET_PORT = uint16
  DWORD = uint32
  BOOL = int32

  RiotHttpResponse* = object
    statusCode*: int
    body*: string

  RiotAccountInfo* = object
    puuid*: string
    gameName*: string
    tagLine*: string

  RiotMatchParticipantSummary* = object
    matchId*: string
    puuid*: string
    placement*: int
    level*: int
    goldLeft*: int
    lastRound*: int
    compName*: string
    compNamePt*: string
    compSlug*: string
    augments*: seq[string]
    augmentsPt*: seq[string]
    units*: seq[string]
    traits*: seq[TraitReading]

  RiotSyncReport* = object
    riotId*: string
    puuid*: string
    routing*: string
    requestedCount*: int
    fetchedIdsCount*: int
    newlyRecorded*: int
    skippedExisting*: int
    errorCount*: int
    summaries*: seq[RiotMatchParticipantSummary]
    warnings*: seq[string]

  RiotLobbyParticipant* = object
    puuid*: string
    riotId*: string
    tier*: string
    rank*: string
    leaguePoints*: int
    wins*: int
    losses*: int
    hasRank*: bool

  RiotLobbyReport* = object
    riotId*: string
    puuid*: string
    region*: string
    routing*: string
    inGame*: bool
    gameId*: int64
    gameMode*: string
    queueId*: int
    gameLengthSec*: int64
    statusMessagePt*: string
    participants*: seq[RiotLobbyParticipant]

const
  WINHTTP_ACCESS_TYPE_NO_PROXY = 1'u32
  WINHTTP_FLAG_SECURE = 0x00800000'u32
  WINHTTP_QUERY_STATUS_CODE = 19'u32
  WINHTTP_QUERY_FLAG_NUMBER = 0x20000000'u32
  WINHTTP_NO_HEADER_LEN = 0xFFFFFFFF'u32
  MaxRiotPayloadBytes = 4_000_000
  MaxLeagueLookupsPerLobby = 8
  MaxSyncMatchesAllowed = 20

proc WinHttpOpen(pszAgentW: WideCString, dwAccessType: DWORD, pszProxyW, pszProxyBypassW: WideCString, dwFlags: DWORD): HINTERNET {.stdcall, dynlib: "winhttp.dll", importc.}
proc WinHttpConnect(hSession: HINTERNET, pswzServerName: WideCString, nServerPort: INTERNET_PORT, dwReserved: DWORD): HINTERNET {.stdcall, dynlib: "winhttp.dll", importc.}
proc WinHttpOpenRequest(hConnect: HINTERNET, pwszVerb, pwszObjectName, pwszVersion, pwszReferrer: WideCString, ppwszAcceptTypes: pointer, dwFlags: DWORD): HINTERNET {.stdcall, dynlib: "winhttp.dll", importc.}
proc WinHttpSetTimeouts(hInternet: HINTERNET, nResolveTimeout, nConnectTimeout, nSendTimeout, nReceiveTimeout: int32): BOOL {.stdcall, dynlib: "winhttp.dll", importc.}
proc WinHttpSendRequest(hRequest: HINTERNET, lpszHeaders: WideCString, dwHeadersLength: DWORD, lpOptional: pointer, dwOptionalLength, dwTotalLength: DWORD, dwContext: pointer): BOOL {.stdcall, dynlib: "winhttp.dll", importc.}
proc WinHttpReceiveResponse(hRequest: HINTERNET, lpReserved: pointer): BOOL {.stdcall, dynlib: "winhttp.dll", importc.}
proc WinHttpQueryHeaders(hRequest: HINTERNET, dwInfoLevel: DWORD, pwszName: WideCString, lpBuffer: pointer, lpdwBufferLength, lpdwIndex: ptr DWORD): BOOL {.stdcall, dynlib: "winhttp.dll", importc.}
proc WinHttpQueryDataAvailable(hRequest: HINTERNET, lpdwNumberOfBytesAvailable: ptr DWORD): BOOL {.stdcall, dynlib: "winhttp.dll", importc.}
proc WinHttpReadData(hRequest: HINTERNET, lpBuffer: pointer, dwNumberOfBytesToRead: DWORD, lpdwNumberOfBytesRead: ptr DWORD): BOOL {.stdcall, dynlib: "winhttp.dll", importc.}
proc WinHttpCloseHandle(hInternet: HINTERNET): BOOL {.stdcall, dynlib: "winhttp.dll", importc.}

proc urlEncodeRiot*(s: string): string =
  ## RFC 3986 percent-encoding for Riot ID path segments (spaces as %20, UTF-8 safe).
  const unreserved = {'A'..'Z', 'a'..'z', '0'..'9', '-', '_', '.', '~'}
  result = newStringOfCap(s.len * 3)
  for ch in s:
    if ch in unreserved:
      result.add(ch)
    else:
      result.add('%')
      result.add(toHex(ord(ch), 2))

proc parseRiotId*(riotId: string): tuple[ok: bool, gameName, tagLine, errMsg: string] =
  ## Splits "GameName#TAG" strictly into non-empty gameName and tagLine.
  let raw = riotId.strip()
  let hashIdx = raw.find('#')
  if hashIdx <= 0 or hashIdx >= raw.len - 1:
    return (false, "", "", "Riot ID invalido. Use o formato Nome#TAG (ex: Jogador#BR1).")
  let gName = raw[0 ..< hashIdx].strip()
  let tLine = raw[hashIdx + 1 .. ^1].strip()
  if gName.len == 0 or tLine.len == 0 or '#' in tLine:
    return (false, "", "", "Riot ID invalido. Informe exatamente um '#' separando Nome e TAG.")
  (true, gName, tLine, "")

proc defaultRoutingForRegion*(region: string): string =
  ## Maps platform region (e.g. br1, euw1, kr) to Riot regional routing cluster.
  case region.toLowerAscii().strip()
  of "br1", "na1", "la1", "la2":
    "americas"
  of "euw1", "eun1", "tr1", "ru", "me1":
    "europe"
  of "kr", "jp1":
    "asia"
  of "oc1", "ph2", "sg2", "th2", "tw2", "vn2":
    "sea"
  else:
    "americas"

proc riotHttpsGet*(host, path, apiKey: string, timeoutMs: int32 = 15000): RiotHttpResponse =
  ## Performs fail-closed HTTPS GET to Riot API sending X-Riot-Token header via winhttp.dll.
  if apiKey.strip().len == 0:
    raise newException(ValueError, "Variavel de ambiente RIOT_API_KEY nao definida.")
  if host.strip().len == 0 or not path.startsWith("/"):
    raise newException(ValueError, "Host ou path invalido para requisicao Riot API.")

  let hSess = WinHttpOpen(newWideCString("TftGpuOverlay/1.0"), WINHTTP_ACCESS_TYPE_NO_PROXY, nil, nil, 0)
  if hSess == nil:
    raise newException(IOError, "WinHttpOpen falhou ao iniciar sessao Riot API")
  defer: discard WinHttpCloseHandle(hSess)
  discard WinHttpSetTimeouts(hSess, timeoutMs, timeoutMs, timeoutMs, timeoutMs)

  let hConn = WinHttpConnect(hSess, newWideCString(host.strip()), 443'u16, 0)
  if hConn == nil:
    raise newException(IOError, "WinHttpConnect falhou para " & host)
  defer: discard WinHttpCloseHandle(hConn)

  let hReq = WinHttpOpenRequest(hConn, newWideCString("GET"), newWideCString(path), nil, nil, nil, WINHTTP_FLAG_SECURE)
  if hReq == nil:
    raise newException(IOError, "WinHttpOpenRequest falhou para " & path)
  defer: discard WinHttpCloseHandle(hReq)

  let headerStr = "X-Riot-Token: " & apiKey.strip() & "\r\nAccept: application/json\r\n"
  if WinHttpSendRequest(hReq, newWideCString(headerStr), WINHTTP_NO_HEADER_LEN, nil, 0, 0, nil) == 0:
    raise newException(IOError, "Falha de envio HTTPS para " & host & path)
  if WinHttpReceiveResponse(hReq, nil) == 0:
    raise newException(IOError, "Falha ao receber resposta HTTPS de " & host & path)

  var statusDword: DWORD = 0
  var statusSize: DWORD = DWORD(sizeof(DWORD))
  if WinHttpQueryHeaders(
    hReq,
    WINHTTP_QUERY_STATUS_CODE or WINHTTP_QUERY_FLAG_NUMBER,
    nil,
    addr statusDword,
    addr statusSize,
    nil
  ) == 0:
    raise newException(IOError, "Nao foi possivel ler HTTP status code de " & path)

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
    if payload.len > MaxRiotPayloadBytes:
      raise newException(ValueError, "Resposta Riot API excedeu limite de 4 MB em " & path)

  RiotHttpResponse(statusCode: int(statusDword), body: payload)

proc formatHttpStatusError(statusCode: int, context: string): string =
  case statusCode
  of 400: fmt"Requisicao invalida (HTTP 400) em {context}."
  of 401: fmt"Chave Riot API ausente/nao autorizada (HTTP 401) em {context}. Verifique RIOT_API_KEY."
  of 403: fmt"Chave Riot API expirada ou sem permissao (HTTP 403) em {context}. Gere nova chave no portal Riot."
  of 404: fmt"Recurso nao encontrado (HTTP 404) em {context}."
  of 429: fmt"Limite de requisicoes da Riot API atingido (HTTP 429) em {context}. Aguarde alguns segundos."
  else: fmt"Erro HTTP {statusCode} da Riot API em {context}."

proc resolveRiotPuuid*(gameName, tagLine, routing, apiKey: string): RiotAccountInfo =
  ## Resolves Riot ID (gameName#tagLine) to PUUID via Account-v1.
  let host = routing.strip() & ".api.riotgames.com"
  let path = "/riot/account/v1/accounts/by-riot-id/" & urlEncodeRiot(gameName) & "/" & urlEncodeRiot(tagLine)
  let resp = riotHttpsGet(host, path, apiKey)
  if resp.statusCode != 200:
    raise newException(IOError, formatHttpStatusError(resp.statusCode, "account-v1 (" & gameName & "#" & tagLine & ")"))
  let node = parseJson(resp.body)
  let puuid = node{"puuid"}.getStr("").strip()
  if puuid.len == 0:
    raise newException(ValueError, "Account-v1 retornou PUUID vazio.")
  RiotAccountInfo(
    puuid: puuid,
    gameName: node{"gameName"}.getStr(gameName),
    tagLine: node{"tagLine"}.getStr(tagLine)
  )

proc buildRiotTraitReadings(traitsNode: JsonNode, loc: PtBrLocalization): seq[TraitReading] =
  result = @[]
  if traitsNode == nil or traitsNode.kind != JArray:
    return
  for tr in traitsNode:
    if tr.kind != JObject:
      continue
    let tierCur = tr{"tier_current"}.getInt(0)
    let numUnits = tr{"num_units"}.getInt(0)
    if tierCur <= 0 and numUnits <= 0:
      continue
    let rawName = tr{"name"}.getStr("").strip()
    if rawName.len == 0:
      continue
    let clean = cleanGepEntityName(rawName)
    var ptName = loc.traitsPt.getOrDefault(rawName, "")
    var enName = loc.traitsEn.getOrDefault(rawName, "")
    if ptName.len == 0 and enName.len == 0:
      for k, v in loc.traitsEn:
        if engine.normalize(v) == engine.normalize(clean):
          ptName = loc.traitsPt.getOrDefault(k, v)
          enName = v
          break
    if ptName.len == 0: ptName = clean
    if enName.len == 0: enName = clean
    result.add(TraitReading(
      apiName: rawName,
      namePt: ptName,
      nameEn: enName,
      activeCount: max(1, numUnits),
      tierMax: max(1, tr{"tier_total"}.getInt(1)),
      rawText: rawName
    ))
  result.sort(proc(a, b: TraitReading): int = cmp(b.activeCount, a.activeCount))

proc extractParticipantSummary*(matchId: string, pNode: JsonNode, dataset: Dataset,
                                loc: PtBrLocalization): RiotMatchParticipantSummary =
  ## Extracts placement, units, augments, traits and infers closest meta comp from a Match-v1 participant node.
  if pNode == nil or pNode.kind != JObject:
    raise newException(ValueError, "Participant JSON invalido em match " & matchId)

  let puuid = pNode{"puuid"}.getStr("").strip()
  let placement = pNode{"placement"}.getInt(0)
  let level = pNode{"level"}.getInt(0)
  let goldLeft = pNode{"gold_left"}.getInt(0)
  let lastRound = pNode{"last_round"}.getInt(0)

  var augClean: seq[string] = @[]
  var augPt: seq[string] = @[]
  let augsNode = pNode{"augments"}
  if augsNode != nil and augsNode.kind == JArray:
    for a in augsNode:
      let raw = a.getStr("").strip()
      if raw.len == 0: continue
      let clean = cleanGepEntityName(raw)
      if clean.len > 0:
        augClean.add(clean)
        augPt.add(translateAugmentPt(loc, dataset, clean))

  var ownedBoard: seq[OwnedUnit] = @[]
  var unitNames: seq[string] = @[]
  var compItems: seq[string] = @[]
  let unitsNode = pNode{"units"}
  if unitsNode != nil and unitsNode.kind == JArray:
    for u in unitsNode:
      if u.kind != JObject: continue
      let cName = cleanGepEntityName(u{"character_id"}.getStr(""))
      if cName.len == 0: continue
      let stars = uint8(clamp(u{"tier"}.getInt(1), 1, 3))
      var uItems: seq[string] = @[]
      let itemsNode = u{"itemNames"}
      if itemsNode != nil and itemsNode.kind == JArray:
        for it in itemsNode:
          let ic = cleanGepEntityName(it.getStr(""))
          if ic.len > 0:
            uItems.add(ic)
            compItems.add(ic)
      ownedBoard.add(OwnedUnit(name: cName, stars: stars, items: uItems))
      unitNames.add(cName & " " & $stars & "*")

  let traitReadings = buildRiotTraitReadings(pNode{"traits"}, loc)

  var input = PracticeInput(
    stage: "4-2",
    hp: 100,
    gold: goldLeft,
    level: clamp(level, 1, 10),
    xp: 0,
    board: ownedBoard,
    bench: @[],
    components: @[],
    completedItems: compItems,
    selectedAugments: augClean,
    augmentChoices: @[],
    shop: @[],
    carouselChoices: @[]
  )
  let detRes = engine.analyze(dataset, input)
  var compSlug = ""
  var compName = ""
  if detRes.candidates.len > 0 and detRes.candidates[0].heuristicScore > 0:
    compSlug = detRes.candidates[0].slug
    compName = detRes.candidates[0].comp
  let trInf = inferCompFromTraits(traitReadings, dataset, loc)
  if trInf.found and (compSlug.len == 0 or trInf.overlap >= 6):
    if compSlug.len == 0 or (detRes.candidates.len > 0 and detRes.candidates[0].heuristicScore < 18):
      compSlug = trInf.slug
      compName = trInf.name

  var compNamePt = ""
  if compName.len > 0:
    compNamePt = translateCompNamePt(compName, loc.traitsEn, loc.traitsPt)
  else:
    if traitReadings.len > 0:
      compName = "Custom (" & traitReadings[0].nameEn & ")"
      compNamePt = "Custom (" & traitReadings[0].namePt & ")"
      compSlug = "custom-" & engine.normalize(traitReadings[0].nameEn)
    else:
      compName = "Unknown"
      compNamePt = "Desconhecida"
      compSlug = "unknown"

  RiotMatchParticipantSummary(
    matchId: matchId,
    puuid: puuid,
    placement: placement,
    level: level,
    goldLeft: goldLeft,
    lastRound: lastRound,
    compName: compName,
    compNamePt: compNamePt,
    compSlug: compSlug,
    augments: augClean,
    augmentsPt: augPt,
    units: unitNames,
    traits: traitReadings
  )

proc findParticipantInMatch(matchJson: JsonNode, puuid: string): JsonNode =
  let info = matchJson{"info"}
  if info == nil or info.kind != JObject:
    return newJNull()
  let parts = info{"participants"}
  if parts == nil or parts.kind != JArray:
    return newJNull()
  for p in parts:
    if p.kind == JObject and p{"puuid"}.getStr("") == puuid:
      return p
  newJNull()

proc syncRiotMatchHistory*(gameName, tagLine, routing: string, count: int, apiKey: string,
                           dataset: Dataset, loc: PtBrLocalization, db: var TftHistoryDb): RiotSyncReport =
  ## Syncs recent Riot TFT matches for gameName#tagLine into match_history.nimdb, deduplicating by matchId.
  let safeCount = clamp(count, 1, MaxSyncMatchesAllowed)
  let acc = resolveRiotPuuid(gameName, tagLine, routing, apiKey)
  result = RiotSyncReport(
    riotId: acc.gameName & "#" & acc.tagLine,
    puuid: acc.puuid,
    routing: routing.strip(),
    requestedCount: safeCount
  )

  let host = routing.strip() & ".api.riotgames.com"
  let idsPath = "/tft/match/v1/matches/by-puuid/" & urlEncodeRiot(acc.puuid) & "/ids?start=0&count=" & $safeCount
  let idsResp = riotHttpsGet(host, idsPath, apiKey)
  if idsResp.statusCode != 200:
    raise newException(IOError, formatHttpStatusError(idsResp.statusCode, "tft-match-v1/ids"))

  let idsJson = parseJson(idsResp.body)
  if idsJson.kind != JArray:
    raise newException(ValueError, "tft-match-v1/ids nao retornou lista JSON")
  result.fetchedIdsCount = idsJson.len

  for idNode in idsJson:
    let matchId = idNode.getStr("").strip()
    if matchId.len == 0:
      continue
    let seenKey = "riot_seen:" & matchId
    if db.records.hasKey(seenKey) and not db.records[seenKey].deleted:
      inc result.skippedExisting
      continue

    let mPath = "/tft/match/v1/matches/" & urlEncodeRiot(matchId)
    let mResp = riotHttpsGet(host, mPath, apiKey)
    if mResp.statusCode != 200:
      inc result.errorCount
      result.warnings.add(formatHttpStatusError(mResp.statusCode, matchId))
      continue

    try:
      let mJson = parseJson(mResp.body)
      let pNode = findParticipantInMatch(mJson, acc.puuid)
      if pNode.kind != JObject:
        inc result.errorCount
        result.warnings.add(fmt"PUUID nao encontrado na partida {matchId}.")
        continue
      let summary = extractParticipantSummary(matchId, pNode, dataset, loc)
      if summary.placement in 1..8:
        recordMatchOutcome(db, summary.compName, summary.compSlug, summary.placement, summary.augments, stage = "4-2")
        let seenPayload = %*{
          "puuid": acc.puuid,
          "placement": summary.placement,
          "comp_slug": summary.compSlug,
          "comp_pt": summary.compNamePt,
          "synced_at": getTime().toUnix()
        }
        db.set(seenKey, $seenPayload)
        db.saveAtomic()
        inc result.newlyRecorded
        result.summaries.add(summary)
      else:
        inc result.errorCount
        result.warnings.add(fmt"Placement fora de 1..8 ({summary.placement}) na partida {matchId}.")
    except CatchableError as e:
      inc result.errorCount
      result.warnings.add(fmt"Falha ao processar {matchId}: {e.msg}")

proc fetchLeagueRankForPuuid(puuid, region, apiKey: string): tuple[hasRank: bool, tier, rank: string, lp, wins, losses: int] =
  let host = region.strip() & ".api.riotgames.com"
  let path = "/tft/league/v1/by-puuid/" & urlEncodeRiot(puuid)
  let resp = riotHttpsGet(host, path, apiKey)
  if resp.statusCode != 200:
    return (false, "", "", 0, 0, 0)
  let arr = parseJson(resp.body)
  if arr.kind != JArray or arr.len == 0:
    return (false, "", "", 0, 0, 0)
  var chosen = newJNull()
  for entry in arr:
    if entry.kind == JObject and entry{"queueType"}.getStr("") == "RANKED_TFT":
      chosen = entry
      break
  if chosen.kind != JObject:
    for entry in arr:
      if entry.kind == JObject:
        chosen = entry
        break
  if chosen.kind != JObject:
    return (false, "", "", 0, 0, 0)
  (
    true,
    chosen{"tier"}.getStr(""),
    chosen{"rank"}.getStr(""),
    chosen{"leaguePoints"}.getInt(0),
    chosen{"wins"}.getInt(0),
    chosen{"losses"}.getInt(0)
  )

proc scoutRiotActiveLobby*(gameName, tagLine, region, routing, apiKey: string): RiotLobbyReport =
  ## Checks active TFT game via Spectator-TFT-v5 and fetches participant ranked tiers (404 handled cleanly).
  let acc = resolveRiotPuuid(gameName, tagLine, routing, apiKey)
  result = RiotLobbyReport(
    riotId: acc.gameName & "#" & acc.tagLine,
    puuid: acc.puuid,
    region: region.strip(),
    routing: routing.strip(),
    inGame: false
  )

  let host = region.strip() & ".api.riotgames.com"
  let specPath = "/lol/spectator/tft/v5/active-games/by-puuid/" & urlEncodeRiot(acc.puuid)
  let resp = riotHttpsGet(host, specPath, apiKey)
  if resp.statusCode == 404:
    result.statusMessagePt = "Jogador nao esta em partida TFT ativa no momento (HTTP 404)."
    return
  if resp.statusCode != 200:
    raise newException(IOError, formatHttpStatusError(resp.statusCode, "spectator-tft-v5"))

  let node = parseJson(resp.body)
  result.inGame = true
  result.gameId = node{"gameId"}.getBiggestInt(0)
  result.gameMode = node{"gameMode"}.getStr("TFT")
  result.queueId = node{"queueId"}.getInt(0)
  result.gameLengthSec = node{"gameLength"}.getBiggestInt(0)
  result.statusMessagePt = fmt"Partida TFT ativa encontrada (gameId={result.gameId})."

  let parts = node{"participants"}
  if parts != nil and parts.kind == JArray:
    var leagueCalls = 0
    for idx, p in parts.getElems():
      if idx >= 16 or p.kind != JObject:
        break
      let pPuuid = p{"puuid"}.getStr("").strip()
      let rId = p{"riotId"}.getStr(p{"summonerName"}.getStr("Jogador"))
      var lpInfo = RiotLobbyParticipant(puuid: pPuuid, riotId: rId)
      if pPuuid.len > 0 and leagueCalls < MaxLeagueLookupsPerLobby:
        inc leagueCalls
        try:
          let rk = fetchLeagueRankForPuuid(pPuuid, region, apiKey)
          lpInfo.hasRank = rk.hasRank
          lpInfo.tier = rk.tier
          lpInfo.rank = rk.rank
          lpInfo.leaguePoints = rk.lp
          lpInfo.wins = rk.wins
          lpInfo.losses = rk.losses
        except CatchableError:
          discard
      result.participants.add(lpInfo)

proc syncReportToJson*(rep: RiotSyncReport): JsonNode =
  var sums = newJArray()
  for s in rep.summaries:
    sums.add(%*{
      "match_id": s.matchId,
      "placement": s.placement,
      "level": s.level,
      "comp_slug": s.compSlug,
      "comp_pt": s.compNamePt,
      "augments_pt": s.augmentsPt,
      "units": s.units
    })
  %*{
    "ok": true,
    "riot_id": rep.riotId,
    "puuid": rep.puuid,
    "routing": rep.routing,
    "requested_count": rep.requestedCount,
    "fetched_ids_count": rep.fetchedIdsCount,
    "newly_recorded": rep.newlyRecorded,
    "skipped_existing": rep.skippedExisting,
    "error_count": rep.errorCount,
    "summaries": sums,
    "warnings": rep.warnings
  }

proc lobbyReportToJson*(rep: RiotLobbyReport): JsonNode =
  var pArr = newJArray()
  for p in rep.participants:
    pArr.add(%*{
      "riot_id": p.riotId,
      "puuid": p.puuid,
      "has_rank": p.hasRank,
      "tier": p.tier,
      "rank": p.rank,
      "lp": p.leaguePoints,
      "wins": p.wins,
      "losses": p.losses
    })
  %*{
    "ok": true,
    "riot_id": rep.riotId,
    "puuid": rep.puuid,
    "region": rep.region,
    "routing": rep.routing,
    "in_game": rep.inGame,
    "game_id": rep.gameId,
    "game_mode": rep.gameMode,
    "queue_id": rep.queueId,
    "game_length_sec": rep.gameLengthSec,
    "status_message_pt": rep.statusMessagePt,
    "participants": pArr
  }

proc formatSyncReportPt*(rep: RiotSyncReport): string =
  var lines = @[
    fmt"[RIOT SYNC] {rep.riotId} | routing={rep.routing} | novas={rep.newlyRecorded} | ja_salvas={rep.skippedExisting} | erros={rep.errorCount}"
  ]
  for s in rep.summaries:
    let augStr = if s.augmentsPt.len > 0: s.augmentsPt.join(", ") else: "sem augments"
    lines.add(fmt"  - #{s.placement} [{s.matchId}] Comp: {s.compNamePt} (Nv.{s.level}) | Augments: {augStr}")
  for w in rep.warnings:
    lines.add("  [AVISO] " & w)
  lines.join("\n")

proc formatLobbyReportPt*(rep: RiotLobbyReport): string =
  var lines = @[
    fmt"[RIOT LOBBY] {rep.riotId} | regiao={rep.region} | em_jogo={rep.inGame}",
    "  " & rep.statusMessagePt
  ]
  for p in rep.participants:
    if p.hasRank:
      lines.add(fmt"  - {p.riotId}: {p.tier} {p.rank} ({p.leaguePoints} LP | {p.wins}V/{p.losses}D)")
    else:
      lines.add(fmt"  - {p.riotId}: Sem elo ranqueado visivel")
  lines.join("\n")
