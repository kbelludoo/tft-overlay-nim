## Pure Nim 2.2+ PT-BR Localization, Left-Sidebar Trait OCR Parser, Enemy Scout Memory,
## Contested Lobby Strategy, and 3-Card Offered Augment Ranker (zero external dependencies).

import std/[algorithm, json, monotimes, os, sets, strformat, strutils, tables, times]
import ./models, ./engine, ./mbvm_store, ./live_client, ./i18n_pt, ./screen_reader

type
  DamageProfile* = enum
    dpUnknown = "DESCONHECIDO"
    dpAP = "AP"
    dpAD = "AD"
    dpMixed = "MISTO"

  PtBrLocalization* = object
    version*: string
    traitsPt*: Table[string, string]     # apiName -> PT-BR display name
    traitsEn*: Table[string, string]     # apiName -> EN display name
    augmentsPt*: Table[string, string]   # apiName -> PT-BR display name
    loadedFromFile*: bool

  TraitReading* = object
    apiName*: string
    namePt*: string
    nameEn*: string
    activeCount*: int
    tierMax*: int
    rawText*: string

  OpponentIntel* = object
    name*: string
    hp*: int
    level*: int
    alive*: bool
    traits*: seq[TraitReading]
    inferredCompSlug*: string
    inferredCompName*: string
    damageProfile*: DamageProfile
    lastScoutedStage*: string

  LobbyScoutState* = object
    selfName*: string
    selfTraits*: seq[TraitReading]
    opponents*: seq[OpponentIntel]
    isScoutingEnemy*: bool
    viewingPlayer*: string
    lobbyApCount*: int
    lobbyAdCount*: int
    aliveEnemies*: int
    lowHpEnemies*: int

  ContestedInfo* = object
    compSlug*: string
    compName*: string
    contestCount*: int
    contesters*: seq[string]
    penalty*: float64

  LobbyStrategyAdvice* = object
    contestedBySlug*: Table[string, ContestedInfo]
    contestedWarningPt*: string
    defensiveItemPt*: string
    lobbyTempoPt*: string
    pivotSuggestionPt*: string
    summaryPt*: string

  OfferedAugmentVerdict* = object
    slotIdx*: int          # 0, 1, 2 -> Card 1, 2, 3
    matchedNameEn*: string
    matchedNamePt*: string
    apiName*: string
    tier*: string
    score*: int
    verdictPt*: string     # MELHOR ESCOLHA / BOA OPCAO / EVITAR
    topComp*: string
    topCompSlug*: string
    contestedNotePt*: string
    reasonPt*: string

  AugmentChoiceScanResult* = object
    active*: bool
    detectedCount*: int
    bestSlot*: int
    verdicts*: seq[OfferedAugmentVerdict]
    bannerPt*: string
    latencyMs*: float64

proc stripAccentsNorm*(s: string): string =
  ## Accent-insensitive lowercase normalization retaining spaces between words.
  const replPairs = [
    ("á", "a"), ("à", "a"), ("ã", "a"), ("â", "a"), ("ä", "a"),
    ("Á", "a"), ("À", "a"), ("Ã", "a"), ("Â", "a"), ("Ä", "a"),
    ("é", "e"), ("è", "e"), ("ê", "e"), ("ë", "e"),
    ("É", "e"), ("È", "e"), ("Ê", "e"), ("Ë", "e"),
    ("í", "i"), ("ì", "i"), ("î", "i"), ("ï", "i"),
    ("Í", "i"), ("Ì", "i"), ("Î", "i"), ("Ï", "i"),
    ("ó", "o"), ("ò", "o"), ("õ", "o"), ("ô", "o"), ("ö", "o"),
    ("Ó", "o"), ("Ò", "o"), ("Õ", "o"), ("Ô", "o"), ("Ö", "o"),
    ("ú", "u"), ("ù", "u"), ("û", "u"), ("ü", "u"),
    ("Ú", "u"), ("Ù", "u"), ("Û", "u"), ("Ü", "u"),
    ("ç", "c"), ("Ç", "c")
  ]
  var tmp = s
  for (src, dst) in replPairs:
    if src in tmp:
      tmp = tmp.replace(src, dst)
  tmp = tmp.toLowerAscii()
  var lastSpace = true
  for ch in tmp:
    if ch in {'a'..'z', '0'..'9'}:
      result.add(ch)
      lastSpace = false
    elif not lastSpace:
      result.add(' ')
      lastSpace = true
  result = result.strip()

proc editDistance*(a, b: string): int =
  ## Standard DP Levenshtein edit distance.
  let n = a.len
  let m = b.len
  if n == 0: return m
  if m == 0: return n
  var prev = newSeq[int](m + 1)
  var curr = newSeq[int](m + 1)
  for j in 0 .. m: prev[j] = j
  for i in 1 .. n:
    curr[0] = i
    for j in 1 .. m:
      let cost = if a[i - 1] == b[j - 1]: 0 else: 1
      curr[j] = min(min(curr[j - 1] + 1, prev[j] + 1), prev[j - 1] + cost)
    swap(prev, curr)
  prev[m]

proc loadPtBrLocalization*(path: string = "data/ptbr_ddragon.json"): PtBrLocalization =
  ## Loads official Riot Data Dragon PT-BR catalog with built-in Set 19 offline fallback.
  result.version = "offline-set19"
  result.traitsPt = initTable[string, string]()
  result.traitsEn = initTable[string, string]()
  result.augmentsPt = initTable[string, string]()

  const fallbackTraits = [
    ("DA_Akali_TrueDamage19_UniqueTrait", "Freestyle", "Freestyle"),
    ("DA_Alistar19_UniqueTrait", "Country", "Country"),
    ("DA_Amumu19_UniqueTrait", "Emo", "Emo"),
    ("DA_Arcanist19", "Arcanista", "Arcanist"),
    ("DA_BaronNashor19_UniqueTrait", "Banda de um Monstro So", "One Monster Band"),
    ("DA_Bodyguard19", "Guarda-costas", "Bodyguard"),
    ("DA_Choreographer19", "Coreografo", "Choreographer"),
    ("DA_Collab19", "Collab", "Collab"),
    ("DA_DemonVision19", "Rock", "Rock"),
    ("DA_DrMundo19_UniqueTrait", "Magnata das Gravacoes", "Record Mogul"),
    ("DA_EDM19", "EDM", "EDM"),
    ("DA_Encore19", "Bis", "Encore"),
    ("DA_Frontman19", "Lider de Banda", "Frontman"),
    ("DA_Garen19_UniqueTrait", "Synthwave", "Synthwave"),
    ("DA_GlitterBomb19", "Hyperpop", "Hyperpop"),
    ("DA_Gwen19_UniqueTrait", "Coracao Melodico", "Melodic Heart"),
    ("DA_Heartsteel19", "Heartsteel", "Heartsteel"),
    ("DA_Heavenscale19", "Gu Feng", "Gu Feng"),
    ("DA_Hitmaker19", "Hitmaker", "Hitmaker"),
    ("DA_Illbeats19", "Illbeats", "Illbeats"),
    ("DA_IonicSpark19", "Ionic Spark", "Ionic Spark"),
    ("DA_Janna19_UniqueTrait", "Abencoada pelo Vento", "Windblessed"),
    ("DA_Jazz19", "Jazz", "Jazz"),
    ("DA_Juggernaut19", "Colosso", "Juggernaut"),
    ("DA_KDA19", "K/DA", "K/DA"),
    ("DA_Malzahar19_UniqueTrait", "Compositor", "Composer"),
    ("DA_Manager19", "Empresario", "Manager"),
    ("DA_MissFortune19_UniqueTrait", "8-bit", "8-bit"),
    ("DA_Mosher19", "Dizimador", "Mosher"),
    ("DA_MysticInstrument19", "Instrumento Mistico", "Mystic Instrument"),
    ("DA_Nidalee19_UniqueTrait", "Mariachi", "Mariachi"),
    ("DA_Nunu19_UniqueTrait", "Discoteca", "Disco"),
    ("DA_OceanSong19", "Pop Praiano", "Ocean Song"),
    ("DA_Pentakill19", "Pentakill", "Pentakill"),
    ("DA_Prodigy19", "Prodigio", "Prodigy"),
    ("DA_Rakan19_UniqueTrait", "Boy Band", "Boy Band"),
    ("DA_Rell19_UniqueTrait", "Mestra das Batidas", "Beatmaster"),
    ("DA_Renegade19", "Renegado", "Renegade"),
    ("DA_RnB19", "R&B", "R&B"),
    ("DA_Seraphine19_IndieTrait", "Indie", "Indie"),
    ("DA_Seraphine19_RisingStarTrait", "Estrela em Ascensao", "Rising Star"),
    ("DA_Seraphine19_SuperstarTrait", "Superestrela", "Superstar"),
    ("DA_Sona19_UniqueTrait", "Produtora", "Producer"),
    ("DA_Swiftstriker19", "Acelerado", "Swiftstriker"),
    ("DA_Teemo19_UniqueTrait", "Hypador", "Hyper"),
    ("DA_Trickshot19", "Disparador Elusivo", "Trickshot"),
    ("DA_TrueDamage19", "True Damage", "True Damage"),
    ("DA_TwistedFate19_UniqueTrait", "Dancarino de Tango", "Tango Dancer"),
    ("DA_Virtuosos19", "Musica Classica", "Virtuosos"),
    ("DA_Zeri19_UniqueTrait", "Gotica", "Goth")
  ]
  for (api, ptName, enName) in fallbackTraits:
    result.traitsPt[api] = ptName
    result.traitsEn[api] = enName

  const fallbackAugs = [
    ("DA_19_AimHigh", "Pense Grande"),
    ("DA_19_ArcanistCirclet", "Tiara de Arcanista"),
    ("DA_19_ArcanistCrown", "Coroa de Arcanista"),
    ("DA_19_ChoreographerCirclet", "Tiara de Coreografo"),
    ("DA_19_ChoreographerCrown", "Coroa de Coreografo"),
    ("DA_19_DemonVisionCirclet", "Tiara de Rock"),
    ("DA_MissedConnections", "Conexoes Perdidas"),
    ("DA_GroupHugI", "Abraco Coletivo I"),
    ("DA_KnowledgeDownloadI", "Download de Conhecimento I"),
    ("DA_GlassCannonGold", "Canhao de Vidro"),
    ("DA_Staffsmith", "Ferreiro de Cajados")
  ]
  for (api, ptName) in fallbackAugs:
    result.augmentsPt[api] = ptName

  if path.len > 0 and fileExists(path):
    try:
      let doc = parseJson(readFile(path))
      if doc.kind == JObject:
        if doc.hasKey("version") and doc["version"].kind == JString:
          result.version = doc["version"].getStr()
        if doc.hasKey("traits_pt") and doc["traits_pt"].kind == JObject:
          for k, v in doc["traits_pt"]:
            if v.kind == JString and v.getStr().strip().len > 0:
              result.traitsPt[k] = v.getStr().strip()
              if not result.traitsEn.hasKey(k):
                result.traitsEn[k] = v.getStr().strip()
        if doc.hasKey("augments_pt") and doc["augments_pt"].kind == JObject:
          for k, v in doc["augments_pt"]:
            if v.kind == JString and v.getStr().strip().len > 0:
              result.augmentsPt[k] = v.getStr().strip()
        result.loadedFromFile = true
    except CatchableError:
      discard

proc extractCountRatio(line: string): tuple[hasCount: bool, active, tierMax: int, textOnly: string] =
  let trimmed = line.strip()
  var nums: seq[int] = @[]
  var curNum = ""
  var alphaBuf = ""
  var hadSlash = false
  for ch in trimmed:
    if ch in {'0'..'9'}:
      curNum.add(ch)
    else:
      if curNum.len > 0:
        try: nums.add(parseInt(curNum))
        except ValueError: discard
        curNum = ""
      if ch == '/':
        hadSlash = true
      elif ch in {'a'..'z', 'A'..'Z', ' ', '-', '&'} or ord(ch) >= 128:
        alphaBuf.add(ch)
  if curNum.len > 0:
    try: nums.add(parseInt(curNum))
    except ValueError: discard

  result.textOnly = alphaBuf.strip()
  # Keep special trait tokens like "8-bit" intact if line literally starts with "8-bit"
  if "8-bit" in trimmed.toLowerAscii() or "8bit" in trimmed.toLowerAscii():
    result.textOnly = "8-bit"
  if nums.len >= 2 and hadSlash and nums[0] >= 1 and nums[0] <= 12 and nums[1] >= nums[0] and nums[1] <= 15:
    result.hasCount = true
    result.active = nums[0]
    result.tierMax = nums[1]
  elif nums.len >= 1 and nums[0] >= 1 and nums[0] <= 12 and not ("8-bit" in trimmed.toLowerAscii()):
    result.hasCount = true
    result.active = nums[0]
    result.tierMax = 0

proc matchTraitCandidate(normText: string, loc: PtBrLocalization): tuple[matched: bool, apiName, namePt, nameEn: string] =
  if normText.len < 2:
    return (false, "", "", "")
  let compactQuery = normText.replace(" ", "")

  # Exact pass first (PT-BR and EN)
  for api, ptNm in loc.traitsPt:
    let np = stripAccentsNorm(ptNm)
    if np == normText or np.replace(" ", "") == compactQuery:
      return (true, api, ptNm, loc.traitsEn.getOrDefault(api, ptNm))
  for api, enNm in loc.traitsEn:
    let ne = stripAccentsNorm(enNm)
    if ne == normText or ne.replace(" ", "") == compactQuery:
      return (true, api, loc.traitsPt.getOrDefault(api, enNm), enNm)

  # Substring & strict Levenshtein fallback
  var bestDist = 99
  var bestApi = ""
  for api, ptNm in loc.traitsPt:
    let enNm = loc.traitsEn.getOrDefault(api, ptNm)
    for cand in [stripAccentsNorm(ptNm), stripAccentsNorm(enNm)]:
      if cand.len >= 4 and (cand in normText or (normText.len >= 5 and normText in cand)):
        return (true, api, ptNm, enNm)
      if cand.len >= 6 and normText.len >= 5:
        let d = editDistance(compactQuery, cand.replace(" ", ""))
        if d <= 1 and d < bestDist:
          bestDist = d
          bestApi = api
  if bestApi.len > 0:
    let ptNm = loc.traitsPt.getOrDefault(bestApi, bestApi)
    let enNm = loc.traitsEn.getOrDefault(bestApi, ptNm)
    return (true, bestApi, ptNm, enNm)
  (false, "", "", "")

proc parseTraitsFromOcr*(lines: openArray[string], loc: PtBrLocalization): seq[TraitReading] =
  ## Parses left-sidebar trait lines (e.g. "Arcanista 4/6", "K/DA 3/5") fail-closed.
  var byApi = initTable[string, TraitReading]()
  for idx, raw in lines:
    let trimmed = raw.strip()
    if trimmed.len < 2: continue
    let parsed = extractCountRatio(trimmed)
    let normTxt = stripAccentsNorm(parsed.textOnly)
    let m = matchTraitCandidate(normTxt, loc)
    if not m.matched: continue
    var act = if parsed.hasCount: parsed.active else: 1
    var tMax = parsed.tierMax
    if not parsed.hasCount and idx + 1 < lines.len:
      let nxt = extractCountRatio(lines[idx + 1])
      if nxt.hasCount and stripAccentsNorm(nxt.textOnly).len <= 1:
        act = nxt.active
        tMax = nxt.tierMax
    elif not parsed.hasCount and idx > 0:
      let prv = extractCountRatio(lines[idx - 1])
      if prv.hasCount and stripAccentsNorm(prv.textOnly).len <= 1:
        act = prv.active
        tMax = prv.tierMax
    let tr = TraitReading(
      apiName: m.apiName,
      namePt: m.namePt,
      nameEn: m.nameEn,
      activeCount: max(1, act),
      tierMax: tMax,
      rawText: trimmed
    )
    if not byApi.hasKey(m.apiName) or tr.activeCount > byApi[m.apiName].activeCount:
      byApi[m.apiName] = tr

  for _, tr in byApi:
    result.add(tr)
  result.sort(proc(a, b: TraitReading): int =
    result = cmp(b.activeCount, a.activeCount)
    if result == 0: result = cmp(a.namePt, b.namePt)
  )

proc parseTraitsFromOcrLines*(lines: openArray[OcrLine], loc: PtBrLocalization): seq[TraitReading] =
  ## Parses left-sidebar trait OcrLines, recovering numeric counts on the same horizontal row when split by WinRT OCR.
  var byApi = initTable[string, TraitReading]()
  for idx, ln in lines:
    let trimmed = ln.text.strip()
    if trimmed.len < 2: continue
    let parsed = extractCountRatio(trimmed)
    let normTxt = stripAccentsNorm(parsed.textOnly)
    let m = matchTraitCandidate(normTxt, loc)
    if not m.matched: continue
    var act = if parsed.hasCount: parsed.active else: 1
    var tMax = parsed.tierMax
    var foundRowCount = parsed.hasCount

    if not foundRowCount:
      let maxDy = max(20.0, ln.h * 1.3)
      var bestScore = 1e9
      for j, other in lines:
        if j == idx: continue
        let dy = abs(other.y - ln.y)
        let dx = abs(other.x - ln.x)
        if dy <= maxDy and dx <= 180.0:
          let cand = extractCountRatio(other.text)
          if cand.hasCount and stripAccentsNorm(cand.textOnly).len <= 1:
            let sc = dy * 4.0 + dx * 0.1
            if sc < bestScore:
              bestScore = sc
              act = cand.active
              tMax = cand.tierMax
              foundRowCount = true

    if (not foundRowCount) and idx + 1 < lines.len:
      let nxt = extractCountRatio(lines[idx + 1].text)
      if nxt.hasCount and stripAccentsNorm(nxt.textOnly).len <= 1:
        act = nxt.active
        tMax = nxt.tierMax
        foundRowCount = true
    if (not foundRowCount) and idx > 0:
      let prv = extractCountRatio(lines[idx - 1].text)
      if prv.hasCount and stripAccentsNorm(prv.textOnly).len <= 1:
        act = prv.active
        tMax = prv.tierMax

    let tr = TraitReading(
      apiName: m.apiName,
      namePt: m.namePt,
      nameEn: m.nameEn,
      activeCount: max(1, act),
      tierMax: tMax,
      rawText: trimmed
    )
    if not byApi.hasKey(m.apiName) or tr.activeCount > byApi[m.apiName].activeCount:
      byApi[m.apiName] = tr

  for _, tr in byApi:
    result.add(tr)
  result.sort(proc(a, b: TraitReading): int =
    result = cmp(b.activeCount, a.activeCount)
    if result == 0: result = cmp(a.namePt, b.namePt)
  )

proc classifyCompDamageProfile*(c: Comp): DamageProfile =
  ## Classifies a comp as AP, AD, or Mixed from its item_priority carry items.
  var apScore = 0
  var adScore = 0
  for ip in c.itemPriority:
    for it in ip.items:
      let low = it.toLowerAscii()
      if "rabadon" in low or "jeweled" in low or "archangel" in low or "void staff" in low or
         "morello" in low or "blue buff" in low or "nashor" in low:
        inc apScore
      if "infinity edge" in low or "deathblade" in low or "last whisper" in low or "guinsoo" in low or
         "kraken" in low or "bloodthirster" in low or "sterak" in low or "titan" in low or
         "giant slayer" in low or "red buff" in low or "edge of night" in low:
        inc adScore
  if apScore > adScore and apScore > 0: dpAP
  elif adScore > apScore and adScore > 0: dpAD
  elif apScore > 0 and adScore > 0: dpMixed
  else: dpUnknown

proc compTraitKeys(c: Comp, loc: PtBrLocalization): HashSet[string] =
  ## Derives canonical Set 19 trait API names linked to a comp from its metadata and core units.
  let blob = stripAccentsNorm(c.slug & " " & c.name & " " & c.metaTitle & " " & c.augments.join(" ") & " " & c.augmentApiNames.join(" "))
  for api, ptNm in loc.traitsPt:
    let np = stripAccentsNorm(ptNm)
    let ne = stripAccentsNorm(loc.traitsEn.getOrDefault(api, ptNm))
    let strippedApi = stripAccentsNorm(api.replace("DA_", "").replace("19", "").replace("_UniqueTrait", ""))
    if (np.len >= 4 and np in blob) or (ne.len >= 4 and ne in blob) or (strippedApi.len >= 4 and strippedApi in blob):
      result.incl(api)

  # Map anchor carries/core champions to Set 19 traits
  for u in c.coreUnits:
    let un = engine.normalize(u.name)
    case un
    of "ahri", "alune":
      result.incl("DA_Arcanist19")
      result.incl("DA_KDA19")
      result.incl("DA_Virtuosos19")
    of "neeko", "seraphine", "sona":
      result.incl("DA_KDA19")
      result.incl("DA_Arcanist19")
    of "vayne", "graves", "draven":
      result.incl("DA_Swiftstriker19")
      result.incl("DA_Juggernaut19")
      result.incl("DA_OceanSong19")
    of "malzahar":
      result.incl("DA_Prodigy19")
    of "zeri":
      result.incl("DA_Zeri19_UniqueTrait")
    of "jhin", "jinx", "yuumi", "bard":
      result.incl("DA_Jazz19")
    of "kayle", "karthus", "olaf":
      result.incl("DA_Pentakill19")
    of "akali", "akalikda", "akalitruedamage":
      result.incl("DA_TrueDamage19")
      result.incl("DA_KDA19")
    of "yone":
      result.incl("DA_Heartsteel19")
    of "ziggs":
      result.incl("DA_GlitterBomb19")
    of "qiyana", "samira":
      result.incl("DA_Renegade19")
    of "ezreal", "lucian":
      result.incl("DA_Encore19")
    of "xayah":
      result.incl("DA_Heavenscale19")
    of "gwen":
      result.incl("DA_IonicSpark19")
    of "viego", "ksante", "garen":
      result.incl("DA_Bodyguard19")
    else: discard

proc tierScoreVal(tier: string): int =
  case tier.strip().toUpperAscii()
  of "S": 5
  of "A": 4
  of "B": 3
  of "C": 2
  of "X": 1
  else: 0

proc inferCompFromTraits*(traits: openArray[TraitReading], dataset: Dataset, loc: PtBrLocalization): tuple[found: bool, slug, name: string, overlap: int] =
  ## Infers the closest meta comp from active sidebar traits (weighted by active trait count).
  if traits.len == 0 or dataset.comps.len == 0:
    return (false, "", "", 0)
  var traitWeights = initTable[string, int]()
  for tr in traits:
    traitWeights[tr.apiName] = max(1, tr.activeCount)

  var bestScore = 0
  var bestComp: Comp
  for c in dataset.comps:
    let keys = compTraitKeys(c, loc)
    let titleBlob = stripAccentsNorm(c.slug & " " & c.name)
    let mainNorm = engine.normalize(c.mainChampion)
    var sc = 0
    for k in keys:
      if traitWeights.hasKey(k):
        sc += traitWeights[k]
        let ptN = stripAccentsNorm(loc.traitsPt.getOrDefault(k, ""))
        let enN = stripAccentsNorm(loc.traitsEn.getOrDefault(k, ""))
        if (ptN.len >= 4 and ptN in titleBlob) or (enN.len >= 4 and enN in titleBlob):
          sc += 2
        if k == traits[0].apiName:
          if (k == "DA_Arcanist19" and mainNorm == "ahri") or
             (k == "DA_Prodigy19" and mainNorm == "malzahar") or
             (k == "DA_KDA19" and mainNorm == "neeko"):
            sc += 4
    if sc > bestScore or (sc == bestScore and sc > 0 and tierScoreVal(c.tier) > tierScoreVal(bestComp.tier)):
      bestScore = sc
      bestComp = c
  if bestScore <= 0:
    return (false, "", "", 0)
  (true, bestComp.slug, bestComp.name, bestScore)

proc rerankCatalogBySelfTraits*(baseCatalog: seq[Comp], selfTraits: openArray[TraitReading],
                                loc: PtBrLocalization): tuple[catalog: seq[Comp], topScore: int, matchedTraitsPt: seq[string]] =
  ## Re-ranks baseCatalog using live active self-traits read from the TFT left sidebar.
  if selfTraits.len == 0 or baseCatalog.len == 0:
    return (baseCatalog, 0, @[])

  type ScoredEntry = object
    comp: Comp
    origIdx: int
    score: int
    matchedPt: seq[string]

  var entries: seq[ScoredEntry] = @[]
  for idx, c in baseCatalog:
    let baseBonus = max(0, 18 - idx * 2)
    let keys = compTraitKeys(c, loc)
    let titleBlob = stripAccentsNorm(c.slug & " " & c.name)
    var traitPts = 0
    var matched: seq[string] = @[]
    for tr in selfTraits:
      if keys.contains(tr.apiName):
        traitPts += max(1, tr.activeCount) * 14
        let ptN = stripAccentsNorm(tr.namePt)
        let enN = stripAccentsNorm(tr.nameEn)
        if (ptN.len >= 3 and ptN in titleBlob) or (enN.len >= 3 and enN in titleBlob):
          traitPts += 6
        matched.add(fmt"{tr.namePt} {tr.activeCount}")
    let tot = if traitPts > 0: baseBonus + traitPts else: baseBonus
    entries.add(ScoredEntry(comp: c, origIdx: idx, score: tot, matchedPt: matched))

  entries.sort(proc(a, b: ScoredEntry): int =
    result = cmp(b.score, a.score)
    if result == 0: result = cmp(a.origIdx, b.origIdx)
  )

  for e in entries:
    result.catalog.add(e.comp)
  result.topScore = entries[0].score
  result.matchedTraitsPt = entries[0].matchedPt

proc parseLobbyPlayersFromOcr*(lines: openArray[string]): seq[tuple[name: string, hp: int]] =
  ## Parses right-sidebar scoreboard OCR lines into (playerName, hp) pairs fail-closed.
  for raw in lines:
    let cleaned = raw.strip()
    if cleaned.len < 3: continue
    var lastDigits = ""
    var i = cleaned.len - 1
    while i >= 0 and cleaned[i] in {'0'..'9'}:
      lastDigits = cleaned[i] & lastDigits
      dec i
    if lastDigits.len == 0: continue
    try:
      let hpVal = parseInt(lastDigits)
      if hpVal < 0 or hpVal > 100: continue
      let pName = cleaned[0 .. i].strip(chars = {' ', '-', ':', '|'})
      if pName.len >= 2:
        result.add((pName, hpVal))
    except ValueError:
      discard

proc recomputeLobbyCounts(state: var LobbyScoutState) =
  state.lobbyApCount = 0
  state.lobbyAdCount = 0
  state.aliveEnemies = 0
  state.lowHpEnemies = 0
  for op in state.opponents:
    if op.alive:
      inc state.aliveEnemies
      if op.hp >= 1 and op.hp <= 20:
        inc state.lowHpEnemies
      case op.damageProfile
      of dpAP: inc state.lobbyApCount
      of dpAD: inc state.lobbyAdCount
      of dpMixed:
        inc state.lobbyApCount
        inc state.lobbyAdCount
      of dpUnknown: discard

proc syncLobbyPlayersFromLiveApi*(state: var LobbyScoutState, live: LivePollResult) =
  ## Merges Riot Live Client Data API (127.0.0.1:2999) allPlayers HP/level telemetry into scout memory.
  if not live.found: return
  if live.activePlayerName.strip().len > 0:
    state.selfName = live.activePlayerName.strip()
  let selfNorm = stripAccentsNorm(state.selfName)
  for pl in live.lobbyPlayers:
    let nm = pl.summonerName.strip()
    if nm.len == 0: continue
    if selfNorm.len > 0 and stripAccentsNorm(nm) == selfNorm: continue
    var foundIdx = -1
    for idx, op in state.opponents:
      if stripAccentsNorm(op.name) == stripAccentsNorm(nm):
        foundIdx = idx
        break
    if foundIdx >= 0:
      if pl.hp >= 0: state.opponents[foundIdx].hp = pl.hp
      if pl.level > 0: state.opponents[foundIdx].level = pl.level
      state.opponents[foundIdx].alive = not pl.isDead
    else:
      state.opponents.add(OpponentIntel(
        name: nm,
        hp: if pl.hp >= 0: pl.hp else: 100,
        level: pl.level,
        alive: not pl.isDead,
        damageProfile: dpUnknown
      ))
  recomputeLobbyCounts(state)

proc recordScoutSnapshot*(state: var LobbyScoutState, ownerName: string, traits: openArray[TraitReading],
                          stage: string, dataset: Dataset, loc: PtBrLocalization) =
  ## Persists either own active traits or a manually scouted enemy's traits + inferred comp in session memory.
  let cleanOwner = ownerName.strip()
  let isSelf = (cleanOwner.len == 0) or (state.selfName.len > 0 and stripAccentsNorm(cleanOwner) == stripAccentsNorm(state.selfName))
  if isSelf:
    if traits.len > 0:
      state.selfTraits = @traits
    state.isScoutingEnemy = false
    state.viewingPlayer = state.selfName
    return

  let inf = inferCompFromTraits(traits, dataset, loc)
  var dmg = dpUnknown
  if inf.found:
    let infNorm = engine.normalize(inf.slug)
    for c in dataset.comps:
      if engine.normalize(c.slug) == infNorm:
        dmg = classifyCompDamageProfile(c)
        break

  var foundIdx = -1
  let ownerNorm = stripAccentsNorm(cleanOwner)
  for idx, op in state.opponents:
    if stripAccentsNorm(op.name) == ownerNorm:
      foundIdx = idx
      break

  if foundIdx >= 0:
    state.opponents[foundIdx].traits = @traits
    if inf.found:
      state.opponents[foundIdx].inferredCompSlug = inf.slug
      state.opponents[foundIdx].inferredCompName = inf.name
      state.opponents[foundIdx].damageProfile = dmg
    if stage.strip().len > 0:
      state.opponents[foundIdx].lastScoutedStage = stage.strip()
    if state.opponents[foundIdx].hp <= 0:
      state.opponents[foundIdx].hp = 70
    state.opponents[foundIdx].alive = true
  else:
    state.opponents.add(OpponentIntel(
      name: cleanOwner,
      hp: 75,
      level: 0,
      alive: true,
      traits: @traits,
      inferredCompSlug: inf.slug,
      inferredCompName: inf.name,
      damageProfile: dmg,
      lastScoutedStage: stage.strip()
    ))

  state.isScoutingEnemy = true
  state.viewingPlayer = cleanOwner
  recomputeLobbyCounts(state)

proc buildLobbyStrategy*(state: LobbyScoutState, dataset: Dataset, selfHp, selfGold: int, targetCompSlug: string = ""): LobbyStrategyAdvice =
  ## Aggregates enemy scout memory into contested-comp penalties, AP/AD defense, and HP tempo advice in PT-BR.
  result.contestedBySlug = initTable[string, ContestedInfo]()
  for op in state.opponents:
    if not op.alive or op.inferredCompSlug.len == 0: continue
    let key = engine.normalize(op.inferredCompSlug)
    if key.len == 0: continue
    var info = result.contestedBySlug.getOrDefault(key, ContestedInfo(
      compSlug: op.inferredCompSlug,
      compName: op.inferredCompName,
      contestCount: 0,
      contesters: @[],
      penalty: 0.0
    ))
    inc info.contestCount
    info.contesters.add(op.name)
    info.penalty = -min(30.0, float64(info.contestCount) * 10.0)
    result.contestedBySlug[key] = info

  let targetKey = engine.normalize(targetCompSlug)
  # Pick best uncontested fallback comp
  var freeCompName = ""
  var bestFreeScore = -1
  for c in dataset.comps:
    let k = engine.normalize(c.slug)
    if not result.contestedBySlug.hasKey(k):
      let ts = tierScoreVal(c.tier)
      if ts > bestFreeScore:
        bestFreeScore = ts
        freeCompName = c.name
  if freeCompName.len > 0:
    result.pivotSuggestionPt = fmt"Pivo livre sugerido: {freeCompName}"

  if targetKey.len > 0 and result.contestedBySlug.hasKey(targetKey):
    let ci = result.contestedBySlug[targetKey]
    let who = ci.contesters.join(", ")
    result.contestedWarningPt = fmt"CONTESTADA ({ci.contestCount}x por {who}): {ci.compName} | {result.pivotSuggestionPt}"
  elif result.contestedBySlug.len > 0:
    var topCi: ContestedInfo
    for _, ci in result.contestedBySlug:
      if ci.contestCount > topCi.contestCount:
        topCi = ci
    result.contestedWarningPt = fmt"Comp mais contestada: {topCi.compName} ({topCi.contestCount}x)"
  else:
    result.contestedWarningPt = "Lobby ainda sem scout de sinergias inimigas"

  if state.lobbyApCount > state.lobbyAdCount:
    result.defensiveItemPt = fmt"Lobby AP ({state.lobbyApCount} vs {state.lobbyAdCount}): priorize Garra de Dragao / Capa Negatron"
  elif state.lobbyAdCount > state.lobbyApCount:
    result.defensiveItemPt = fmt"Lobby AD ({state.lobbyAdCount} vs {state.lobbyApCount}): priorize Colete Espinhoso / Cota de Malha"
  else:
    result.defensiveItemPt = "Lobby misto: priorize Placa Gargolitica / Warmog"

  if state.lowHpEnemies >= 2:
    result.lobbyTempoPt = fmt"Ritmo Top 4: {state.lowHpEnemies} inimigos <=20 HP (preserve vida e ouro)"
  elif selfHp in 1..30 and state.aliveEnemies >= 4:
    result.lobbyTempoPt = fmt"Lobby saudavel ({state.aliveEnemies} vivos) e HP critico ({selfHp}): antecipe roll-down"
  else:
    result.lobbyTempoPt = fmt"Ritmo equilibrado ({state.opponents.len} inimigos mapeados, {selfGold}g)"

  result.summaryPt = fmt"{result.contestedWarningPt} | {result.defensiveItemPt} | {result.lobbyTempoPt}"

proc toPenaltyTable*(adv: LobbyStrategyAdvice): Table[string, float64] =
  result = initTable[string, float64]()
  for k, ci in adv.contestedBySlug:
    result[k] = ci.penalty

type
  CachedAugEntry = object
    nameEn, namePt, apiName, tier: string
    enNorm, enCompact: string
    ptNorm, ptCompact: string

var
  gAugCacheKey = ""
  gAugEntries: seq[CachedAugEntry] = @[]
  gAugExactTable = initTable[string, int]()
  gAugPtCacheKey = ""
  gAugPtMap = initTable[string, string]()

proc stripAugApiPrefix(apiKey: string): string =
  result = apiKey.strip()
  for pref in [
    "DA_Component_", "DA_Augment19_", "DA_Augment18_", "DA_Augment17_", "DA_Augment16_",
    "DA_19_", "DA_18_", "DA_17_", "DA_16_", "DA_",
    "TFT_Augment_", "TFT19_", "TFT18_", "TFT17_", "TFT16_", "TFT_"
  ]:
    if result.startsWith(pref):
      result = result[pref.len .. ^1]
      break

proc ensureAugPtIndex(loc: PtBrLocalization, dataset: Dataset) =
  let key = fmt"{loc.version}:{loc.augmentsPt.len}:{dataset.augments.len}"
  if gAugPtCacheKey == key and gAugPtMap.len > 0:
    return
  gAugPtMap.clear()
  for apiKey, ptName in loc.augmentsPt:
    let cleanPt = ptName.strip()
    if cleanPt.len == 0: continue
    let fullNorm = stripAccentsNorm(apiKey).replace(" ", "")
    if fullNorm.len >= 3 and not gAugPtMap.hasKey(fullNorm):
      gAugPtMap[fullNorm] = cleanPt
    let ptNorm = stripAccentsNorm(cleanPt).replace(" ", "")
    if ptNorm.len >= 3 and not gAugPtMap.hasKey(ptNorm):
      gAugPtMap[ptNorm] = cleanPt
    let stripped = stripAugApiPrefix(apiKey)
    let strippedNorm = stripAccentsNorm(stripped).replace(" ", "")
    if strippedNorm.len >= 3:
      gAugPtMap[strippedNorm] = cleanPt
    let uIdx = stripped.rfind('_')
    if uIdx >= 0 and uIdx + 1 < stripped.len:
      let tailNorm = stripAccentsNorm(stripped[uIdx + 1 .. ^1]).replace(" ", "")
      if tailNorm.len >= 3 and not gAugPtMap.hasKey(tailNorm):
        gAugPtMap[tailNorm] = cleanPt
  for ag in dataset.augments:
    if ag.apiName.len > 0 and loc.augmentsPt.hasKey(ag.apiName):
      let enNorm = stripAccentsNorm(ag.name).replace(" ", "")
      let cleanPt = loc.augmentsPt[ag.apiName].strip()
      if enNorm.len >= 3 and cleanPt.len > 0:
        gAugPtMap[enNorm] = cleanPt
  gAugPtCacheKey = key

proc translateAugmentPt*(loc: PtBrLocalization, dataset: Dataset, nameEn: string): string =
  ## Translates an English augment name to PT-BR using DDragon augments_pt (with suffix/tier fallback).
  let clean = nameEn.strip()
  if clean.len == 0:
    return clean
  ensureAugPtIndex(loc, dataset)
  let q = stripAccentsNorm(clean).replace(" ", "")
  if q.len == 0:
    return clean
  if gAugPtMap.hasKey(q):
    return gAugPtMap[q]

  for (sfx, ptAdd) in [
    ("iiplus", " II+"), ("iiiplus", " III+"), ("iplus", " I+"),
    ("plusplus", "++"), ("plus", "+"),
    ("prismatic", ""), ("gold", ""), ("silver", ""),
    ("iii", " III"), ("ii", " II"), ("i", " I"),
    ("3", " III"), ("2", " II"), ("1", "")
  ]:
    if q.len > sfx.len + 3 and q.endsWith(sfx):
      let baseQ = q[0 ..< (q.len - sfx.len)]
      if gAugPtMap.hasKey(baseQ):
        let basePt = gAugPtMap[baseQ]
        if ptAdd.len > 0 and not basePt.endsWith(ptAdd.strip()):
          return basePt & ptAdd
        return basePt
  clean

proc ensureAugBilingualCache(dataset: Dataset, loc: PtBrLocalization) =
  let key = fmt"{dataset.augments.len}:{loc.augmentsPt.len}:{loc.version}"
  if gAugCacheKey == key and gAugEntries.len > 0:
    return
  gAugEntries.setLen(0)
  gAugExactTable.clear()
  ensureAugPtIndex(loc, dataset)
  var idxByApi = initTable[string, int]()
  for ag in dataset.augments:
    let apiKey = if ag.apiName.len > 0: ag.apiName else: ag.name
    if idxByApi.hasKey(apiKey):
      let existingIdx = idxByApi[apiKey]
      if tierScoreVal(ag.tier) > tierScoreVal(gAugEntries[existingIdx].tier):
        gAugEntries[existingIdx].tier = ag.tier
      continue
    let enNorm = stripAccentsNorm(ag.name)
    let enComp = enNorm.replace(" ", "")
    var ptRaw = loc.augmentsPt.getOrDefault(ag.apiName, "")
    if ptRaw.len == 0:
      let tr = translateAugmentPt(loc, dataset, ag.name)
      if cmpIgnoreCase(tr, ag.name) != 0:
        ptRaw = tr
    let ptNorm = stripAccentsNorm(ptRaw)
    let ptComp = ptNorm.replace(" ", "")
    let dispPt = if ptRaw.len > 0: ptRaw else: ag.name
    let entryIdx = gAugEntries.len
    idxByApi[apiKey] = entryIdx
    gAugEntries.add(CachedAugEntry(
      nameEn: ag.name, namePt: dispPt, apiName: ag.apiName, tier: ag.tier,
      enNorm: enNorm, enCompact: enComp, ptNorm: ptNorm, ptCompact: ptComp
    ))
    if enComp.len >= 3 and not gAugExactTable.hasKey(enComp):
      gAugExactTable[enComp] = entryIdx
    if ptComp.len >= 3 and not gAugExactTable.hasKey(ptComp):
      gAugExactTable[ptComp] = entryIdx
  gAugCacheKey = key

proc matchAugmentNameBilingual*(rawText: string, dataset: Dataset, loc: PtBrLocalization): tuple[
    matched: bool, nameEn, namePt, apiName, tier: string, distance: int] =
  ## Matches an OCR augment title against both EN TFTAcademy and PT-BR DDragon names (fail-closed, O(1) exact hit).
  let q = stripAccentsNorm(rawText)
  if q.len < 3:
    return (false, "", "", "", "", 99)
  ensureAugBilingualCache(dataset, loc)
  let qCompact = q.replace(" ", "")
  let wantPlus = rawText.strip().endsWith("+")
  if gAugExactTable.hasKey(qCompact):
    let e = gAugEntries[gAugExactTable[qCompact]]
    return (true, e.nameEn, e.namePt, e.apiName, e.tier, 0)
  if qCompact.len < 4:
    return (false, "", "", "", "", 99)

  var bestDist = 99
  var bestIdx = -1
  let maxAllowed = if qCompact.len >= 7: 2 else: 1
  for idx, e in gAugEntries:
    for (cand, cCompact) in [(e.enNorm, e.enCompact), (e.ptNorm, e.ptCompact)]:
      if cCompact.len < 4: continue
      if cand.len >= 6 and (cand in q or q in cand):
        let d = abs(cCompact.len - qCompact.len)
        if d <= 2 and (d < bestDist or (d == bestDist and wantPlus and e.namePt.endsWith("+") and not gAugEntries[bestIdx].namePt.endsWith("+"))):
          bestDist = d
          bestIdx = idx
      if abs(cCompact.len - qCompact.len) <= maxAllowed:
        let d = editDistance(qCompact, cCompact)
        if d <= maxAllowed:
          let betterTier = d == bestDist and tierScoreVal(e.tier) > tierScoreVal(gAugEntries[bestIdx].tier)
          let betterPlus = d == bestDist and wantPlus and e.namePt.endsWith("+") and not gAugEntries[bestIdx].namePt.endsWith("+")
          if d < bestDist or betterPlus or (betterTier and not (wantPlus and gAugEntries[bestIdx].namePt.endsWith("+"))):
            bestDist = d
            bestIdx = idx

  if bestIdx >= 0:
    let e = gAugEntries[bestIdx]
    return (true, e.nameEn, e.namePt, e.apiName, e.tier, bestDist)
  (false, "", "", "", "", 99)

proc rankOfferedAugmentChoices*(cardLines: array[3, seq[string]], dataset: Dataset, eng: SlicerEngine,
                                hdcIdx: TftHdcIndex, input: PracticeInput, loc: PtBrLocalization,
                                scout: LobbyScoutState,
                                histBonus: Table[string, float64] = initTable[string, float64]()): AugmentChoiceScanResult =
  ## Matches up to 3 center augment choice cards from OCR and ranks them using MBVM-DB + scout state (< 5ms).
  let t0 = getMonoTime()
  defer:
    result.latencyMs = float64((getMonoTime() - t0).inNanoseconds) / 1_000_000.0

  if dataset.augments.len == 0 or dataset.comps.len == 0:
    return

  var matchedSlots: array[3, tuple[ok: bool, nameEn, namePt, apiName, tier: string, dist: int]]
  var detCount = 0
  for slot in 0 ..< 3:
    var best = (ok: false, nameEn: "", namePt: "", apiName: "", tier: "", dist: 99)
    let lines = cardLines[slot]
    for i in 0 ..< lines.len:
      let m1 = matchAugmentNameBilingual(lines[i], dataset, loc)
      if m1.matched and (not best.ok or m1.distance < best.dist):
        best = (true, m1.nameEn, m1.namePt, m1.apiName, m1.tier, m1.distance)
      if i + 1 < lines.len:
        let m2 = matchAugmentNameBilingual(lines[i] & " " & lines[i + 1], dataset, loc)
        if m2.matched and (not best.ok or m2.distance < best.dist):
          best = (true, m2.nameEn, m2.namePt, m2.apiName, m2.tier, m2.distance)
    matchedSlots[slot] = best
    if best.ok: inc detCount

  result.detectedCount = detCount
  # Fail-closed: require at least 2 augment cards matched so regular gameplay HUD text never triggers false positives
  if detCount < 2:
    result.active = false
    return

  let lobbyAdv = buildLobbyStrategy(scout, dataset, input.hp, input.gold)
  let cPenalties = toPenaltyTable(lobbyAdv)
  var selfTraitSet = initHashSet[string]()
  for tr in scout.selfTraits:
    selfTraitSet.incl(tr.apiName)

  for slot in 0 ..< 3:
    let m = matchedSlots[slot]
    if not m.ok: continue
    let queryAugs = input.selectedAugments & @[m.nameEn]
    let sug = suggestByAugments(dataset, eng, hdcIdx, input, queryAugs, input.stage, 3, histBonus, cPenalties)
    let tierBon =
      case m.tier.toUpperAscii()
      of "S": 20
      of "A": 12
      of "B": 4
      else: -4
    let topComp = if sug.compSuggestions.len > 0: sug.compSuggestions[0] else: AugmentCompSuggestion(comp: "Flex", score: 45)
    var selfTraitBon = 0
    if selfTraitSet.len > 0 and topComp.slug.len > 0:
      let tNorm = engine.normalize(topComp.slug)
      for c in dataset.comps:
        if engine.normalize(c.slug) == tNorm:
          for k in compTraitKeys(c, loc):
            if selfTraitSet.contains(k):
              selfTraitBon += 10
              break
          break
    var cNote = ""
    let slugKey = engine.normalize(topComp.slug)
    if slugKey.len > 0 and lobbyAdv.contestedBySlug.hasKey(slugKey):
      let ci = lobbyAdv.contestedBySlug[slugKey]
      cNote = fmt"Contestado ({ci.contestCount}x)"
    let totalSc = topComp.score + tierBon + selfTraitBon
    let topCompPt = translateCompNamePt(topComp.comp, loc.traitsEn, loc.traitsPt)
    result.verdicts.add(OfferedAugmentVerdict(
      slotIdx: slot,
      matchedNameEn: m.nameEn,
      matchedNamePt: m.namePt,
      apiName: m.apiName,
      tier: if m.tier.len > 0: m.tier else: "B",
      score: totalSc,
      verdictPt: "BOA OPCAO",
      topComp: topCompPt,
      topCompSlug: topComp.slug,
      contestedNotePt: cNote,
      reasonPt: topComp.reasonPt
    ))

  result.verdicts.sort(proc(a, b: OfferedAugmentVerdict): int =
    result = cmp(b.score, a.score)
    if result == 0: result = cmp(a.slotIdx, b.slotIdx)
  )
  if result.verdicts.len > 0:
    result.active = true
    result.bestSlot = result.verdicts[0].slotIdx
    for idx in 0 ..< result.verdicts.len:
      result.verdicts[idx].verdictPt =
        if idx == 0: "MELHOR ESCOLHA"
        elif idx == result.verdicts.len - 1 and result.verdicts.len >= 3: "EVITAR"
        else: "BOA OPCAO"
    var bParts: seq[string] = @[]
    for idx, v in result.verdicts:
      let tag = if idx == 0: "#1" else: fmt"#{idx + 1}"
      let cTag = if v.contestedNotePt.len > 0: fmt" [{v.contestedNotePt}]" else: ""
      bParts.add(fmt"{tag} [Carta {v.slotIdx + 1}] {v.matchedNamePt} ({v.tier} -> {v.topComp}{cTag})")
    result.bannerPt = "APRIMORAMENTOS NA TELA: " & bParts.join(" | ")
