## Tactical enhancements inspired by tft-synapse (stage countdowns, contextual placement
## learning + CSV export) and tftkit (zero-waste flex synergy solver) in pure Nim 2.2+.

import std/[algorithm, json, math, os, sets, strformat, strutils, tables, times]
import ./models, ./engine, ./mbvm_store

type
  StageTimerInfo* = object
    ok*: bool
    stage*: string
    nextAugmentStage*: string
    roundsToAugment*: int
    nextCarouselStage*: string
    roundsToCarousel*: int
    nextPveStage*: string
    roundsToPve*: int
    summaryPt*: string

  FlexCandidate* = object
    comp*: string
    slug*: string
    tier*: string
    matchedBoard*: int
    wasteCount*: int
    efficiencyPct*: int
    shopMatches*: seq[string]
    missingCore*: seq[string]
    score*: int

  FlexSolverResult* = object
    level*: int
    boardCount*: int
    bestComp*: string
    bestSlug*: string
    wasteCount*: int
    efficiencyPct*: int
    candidates*: seq[FlexCandidate]
    summaryPt*: string

var gMatchSeqCounter = 0'i64

proc stageToLinearIdx(stage: string): tuple[ok: bool, idx: int] =
  let parts = stage.strip().split('-')
  if parts.len != 2:
    return (false, -1)
  try:
    let s = parseInt(parts[0].strip())
    let r = parseInt(parts[1].strip())
    if s < 1 or s > 8 or r < 1:
      return (false, -1)
    if s == 1:
      if r > 4: return (false, -1)
      return (true, r - 1)
    if r > 7:
      return (false, -1)
    (true, 4 + (s - 2) * 7 + (r - 1))
  except ValueError:
    (false, -1)

proc computeStageTimersPt*(stage: string): StageTimerInfo =
  ## Computes deterministic round countdowns to next Augment, Carousel, and PvE in PT-BR.
  result.stage = stage.strip()
  let parsed = stageToLinearIdx(stage)
  if not parsed.ok:
    result.ok = false
    result.roundsToAugment = -1
    result.roundsToCarousel = -1
    result.roundsToPve = -1
    result.summaryPt = "Estagio invalido (use formato S-R)"
    return result

  const augEvents = [(4, "2-1"), (12, "3-2"), (19, "4-2")]
  const carEvents = [(0, "1-1"), (7, "2-4"), (14, "3-4"), (21, "4-4"), (28, "5-4"), (35, "6-4"), (42, "7-4")]
  const pveEvents = [(1, "1-2"), (2, "1-3"), (3, "1-4"), (10, "2-7"), (17, "3-7"), (24, "4-7"), (31, "5-7"), (38, "6-7"), (45, "7-7")]

  proc findNext(cur: int, evs: openArray[(int, string)]): tuple[st: string, dist: int] =
    for (ei, lbl) in evs:
      if ei >= cur:
        return (lbl, ei - cur)
    ("-", -1)

  let augN = findNext(parsed.idx, augEvents)
  let carN = findNext(parsed.idx, carEvents)
  let pveN = findNext(parsed.idx, pveEvents)

  result.ok = true
  result.nextAugmentStage = augN.st
  result.roundsToAugment = augN.dist
  result.nextCarouselStage = carN.st
  result.roundsToCarousel = carN.dist
  result.nextPveStage = pveN.st
  result.roundsToPve = pveN.dist

  var items: seq[tuple[dist: int, txt: string]] = @[]
  if augN.dist == 0:
    items.add((0, fmt"AGORA: Augment {augN.st}!"))
  elif augN.dist > 0:
    items.add((augN.dist, fmt"Augment {augN.st} ({augN.dist}r)"))
  if carN.dist == 0:
    items.add((0, fmt"AGORA: Carrossel {carN.st}!"))
  elif carN.dist > 0:
    items.add((carN.dist, fmt"Carrossel {carN.st} ({carN.dist}r)"))
  if pveN.dist == 0:
    items.add((0, fmt"AGORA: PvE {pveN.st}!"))
  elif pveN.dist > 0:
    items.add((pveN.dist, fmt"PvE {pveN.st} ({pveN.dist}r)"))

  items.sort(proc(a, b: tuple[dist: int, txt: string]): int = cmp(a.dist, b.dist))
  var parts: seq[string] = @[]
  for it in items:
    parts.add(it.txt)
  if parts.len == 0:
    result.summaryPt = "Reta final da partida"
  elif items[0].dist == 0:
    result.summaryPt = parts.join(" | ")
  else:
    result.summaryPt = "Prox: " & parts.join(" | ")

# --- Contextual Placement Learning & CSV Export (tft-synapse inspired) ---

proc recordMatchOutcome*(db: var TftHistoryDb, compName, compSlug: string, placement: int,
                         augments: openArray[string], stage: string = "4-2") =
  ## Persists match outcome (1..8) into CRC32C NIMDB2 history for contextual bandit weighting.
  if placement < 1 or placement > 8:
    raise newException(ValueError, fmt"Placement must be between 1 and 8 (got {placement})")
  if compSlug.strip().len == 0 and compName.strip().len == 0:
    raise newException(ValueError, "Comp name/slug required to record match outcome")

  inc gMatchSeqCounter
  let ts = getTime().toUnix()
  let slugKey = if compSlug.strip().len > 0: engine.normalize(compSlug) else: engine.normalize(compName)
  var augArr = newJArray()
  for ag in augments:
    let clean = ag.strip()
    if clean.len > 0: augArr.add(%clean)

  let payload = %*{
    "timestamp": ts,
    "comp": compName.strip(),
    "slug": compSlug.strip(),
    "placement": placement,
    "stage": stage.strip(),
    "augments": augArr
  }
  let recKey = fmt"match_rec:{ts}_{gMatchSeqCounter}:{slugKey}"
  db.set(recKey, $payload)
  db.saveAtomic()

proc computeContextualBonus*(db: TftHistoryDb): Table[string, float64] =
  ## Computes regularized contextual placement rewards (+top4 / -bot4) per comp and augment.
  result = initTable[string, float64]()
  var sums = initTable[string, float64]()
  var counts = initTable[string, int]()

  proc addObs(k: string, reward: float64) =
    if k.len == 0: return
    sums[k] = sums.getOrDefault(k, 0.0) + reward
    counts[k] = counts.getOrDefault(k, 0) + 1

  for k, rec in db.records:
    if rec.deleted or not k.startsWith("match_rec:"):
      continue
    try:
      let node = parseJson(rec.value)
      if node.kind != JObject or not node.hasKey("placement"):
        continue
      let pl = node["placement"].getInt()
      if pl < 1 or pl > 8:
        continue
      let reward = 4.5 - float64(pl) # 1st=+3.5, 4th=+0.5, 5th=-0.5, 8th=-3.5
      let slug = if node.hasKey("slug"): engine.normalize(node["slug"].getStr()) else: ""
      let compNm = if node.hasKey("comp"): engine.normalize(node["comp"].getStr()) else: ""
      if slug.len > 0: addObs("comp:" & slug, reward)
      if compNm.len > 0 and compNm != slug: addObs("comp:" & compNm, reward)
      if node.hasKey("augments") and node["augments"].kind == JArray:
        for agNode in node["augments"]:
          let na = engine.normalize(agNode.getStr())
          if na.len > 0:
            addObs("aug:" & na, reward)
    except CatchableError:
      continue

  for k, cnt in counts:
    let mean = sums[k] / float64(cnt)
    let reg = float64(cnt) / (float64(cnt) + 2.0) # shrinkage prevents 1-game overfitting
    let bonus = clamp(round(mean * reg * 5.0), -18.0, 18.0)
    if bonus != 0.0:
      result[k] = bonus

proc csvEscape(s: string): string =
  if ',' in s or '"' in s or '\n' in s or '\r' in s:
    "\"" & s.replace("\"", "\"\"") & "\""
  else:
    s

proc exportHistoryCsv*(db: TftHistoryDb, outCsvPath: string): tuple[ok: bool, rows: int] =
  ## Atomically exports recorded match outcomes from NIMDB2 history to CSV.
  var rows: seq[tuple[ts: int64, line: string]] = @[]
  for k, rec in db.records:
    if rec.deleted or not k.startsWith("match_rec:"):
      continue
    try:
      let node = parseJson(rec.value)
      if node.kind != JObject: continue
      let ts = if node.hasKey("timestamp"): node["timestamp"].getBiggestInt() else: rec.updatedAt
      let compNm = if node.hasKey("comp"): node["comp"].getStr() else: ""
      let slug = if node.hasKey("slug"): node["slug"].getStr() else: ""
      let pl = if node.hasKey("placement"): node["placement"].getInt() else: 0
      let st = if node.hasKey("stage"): node["stage"].getStr() else: ""
      var augs: seq[string] = @[]
      if node.hasKey("augments") and node["augments"].kind == JArray:
        for a in node["augments"]: augs.add(a.getStr())
      let augJoined = augs.join("; ")
      let line = fmt"{ts},{csvEscape(compNm)},{csvEscape(slug)},{pl},{csvEscape(st)},{csvEscape(augJoined)}"
      rows.add((ts, line))
    except CatchableError:
      continue

  rows.sort(proc(a, b: tuple[ts: int64, line: string]): int = cmp(a.ts, b.ts))
  var outLines = @["timestamp,comp,slug,placement,stage,augments"]
  for r in rows:
    outLines.add(r.line)

  let dir = parentDir(outCsvPath)
  if dir.len > 0 and not dirExists(dir):
    createDir(dir)
  let tmpPath = outCsvPath & ".tmp"
  writeFile(tmpPath, outLines.join("\n") & "\n")
  moveFile(tmpPath, outCsvPath)
  (true, rows.len)

# --- Zero-Waste Flex Synergy Solver (tftkit inspired) ---

proc solveBestFlexAdditions*(dataset: Dataset, input: PracticeInput, maxSuggestions: int = 3): FlexSolverResult =
  ## Finds lowest-waste Set 19 boards and immediate shop hits for current board + level (< 0.2ms).
  result.level = clamp(if input.level > 0: input.level else: max(3, input.board.len), 1, 10)
  result.boardCount = input.board.len
  if dataset.comps.len == 0:
    result.summaryPt = "Solver Flex: dataset vazio."
    return result

  var boardSet = initHashSet[string]()
  for u in input.board:
    let k = engine.normalize(u.name)
    if k.len > 0: boardSet.incl(k)

  var shopList: seq[tuple[name, norm: string]] = @[]
  var seenShop = initHashSet[string]()
  for s in input.shop:
    let k = engine.normalize(s)
    if k.len > 0 and not seenShop.contains(k):
      seenShop.incl(k)
      shopList.add((s.strip(), k))

  var cands: seq[FlexCandidate] = @[]
  for comp in dataset.comps:
    var compUnits = initHashSet[string]()
    var coreNorms: seq[tuple[name, norm: string]] = @[]
    for u in comp.coreUnits:
      let k = engine.normalize(u.name)
      if k.len > 0:
        compUnits.incl(k)
        coreNorms.add((u.name, k))
    for u in comp.optionalUnits:
      let k = engine.normalize(u.name)
      if k.len > 0: compUnits.incl(k)

    var matched = 0
    for b in boardSet:
      if compUnits.contains(b):
        inc matched
    let waste = max(0, boardSet.len - matched)
    let eff = if boardSet.len > 0: (matched * 100) div boardSet.len else: 100

    var shopMatches: seq[string] = @[]
    for sh in shopList:
      if compUnits.contains(sh.norm):
        shopMatches.add(sh.name)

    var missingCore: seq[string] = @[]
    for cn in coreNorms:
      if not boardSet.contains(cn.norm):
        missingCore.add(cn.name)
        if missingCore.len >= 3: break

    let tierBonus =
      case comp.tier.strip().toUpperAscii()
      of "S": 10
      of "A": 7
      of "B": 4
      else: 1
    let sc = matched * 28 + shopMatches.len * 18 - waste * 12 + tierBonus

    cands.add(FlexCandidate(
      comp: comp.name,
      slug: comp.slug,
      tier: comp.tier,
      matchedBoard: matched,
      wasteCount: waste,
      efficiencyPct: eff,
      shopMatches: shopMatches,
      missingCore: missingCore,
      score: sc
    ))

  cands.sort(proc(a, b: FlexCandidate): int =
    result = cmp(b.score, a.score)
    if result == 0: result = cmp(a.wasteCount, b.wasteCount)
    if result == 0: result = cmp(a.comp, b.comp)
  )

  let lim = min(max(1, maxSuggestions), cands.len)
  for i in 0 ..< lim:
    result.candidates.add(cands[i])

  let top = result.candidates[0]
  result.bestComp = top.comp
  result.bestSlug = top.slug
  result.wasteCount = top.wasteCount
  result.efficiencyPct = top.efficiencyPct

  let wasteLabel =
    if top.wasteCount == 0: "0 desperdicio"
    else: fmt"{top.wasteCount} desperdicio(s)"
  if top.shopMatches.len > 0:
    let shopStr = top.shopMatches[0 .. min(1, top.shopMatches.len - 1)].join(", ")
    result.summaryPt = fmt"Solver Flex (Nv.{result.level}): {wasteLabel} -> {top.comp} (loja: {shopStr})"
  elif top.missingCore.len > 0:
    let missStr = top.missingCore[0 .. min(1, top.missingCore.len - 1)].join(", ")
    result.summaryPt = fmt"Solver Flex (Nv.{result.level}): {wasteLabel} -> {top.comp} (buscar: {missStr})"
  else:
    result.summaryPt = fmt"Solver Flex (Nv.{result.level}): {wasteLabel} -> {top.comp} ({top.efficiencyPct}%)"
