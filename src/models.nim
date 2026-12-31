## Domain models and fail-closed JSON parsers/serializers mirroring HamieXD/tft-ai-coach.

import std/[json, os, strutils]

type
  UnitRef* = object
    apiName*: string
    name*: string
    stars*: uint8
    boardIndex*: int
    hasBoardIndex*: bool
    items*: seq[string]

  ItemPriority* = object
    holder*: string
    holderApiName*: string
    items*: seq[string]

  Comp* = object
    name*: string
    slug*: string
    patch*: string
    setNumber*: int64
    tier*: string
    playstyle*: string
    difficulty*: string
    metaTitle*: string
    mainChampion*: string
    mainChampionCost*: int
    coreUnits*: seq[UnitRef]
    optionalUnits*: seq[UnitRef]
    augments*: seq[string]
    augmentApiNames*: seq[string]
    augmentPriority*: seq[string]
    earlyUnits*: seq[UnitRef]
    itemPriority*: seq[ItemPriority]
    positioning*: seq[UnitRef]
    carousel*: seq[string]
    levelUpUnits*: seq[string]
    maxCapSwaps*: seq[string]
    anomaliedChampions*: seq[string]
    stage2*: string
    stage3*: string
    stage4*: string
    tips*: seq[string]
    sourceUrl*: string
    fetchedAt*: string

  ItemRecord* = object
    name*: string
    apiName*: string
    tier*: string
    itemType*: string
    components*: seq[string]
    patch*: string
    setNumber*: int64
    sourceUrl*: string
    fetchedAt*: string

  AugmentRecord* = object
    name*: string
    apiName*: string
    tier*: string
    augmentTier*: int64
    stage*: string
    patch*: string
    setNumber*: int64
    sourceUrl*: string
    fetchedAt*: string

  Dataset* = object
    patch*: string
    setNumber*: int64
    fetchedAt*: string
    sourceUpdatedAt*: string
    comps*: seq[Comp]
    items*: seq[ItemRecord]
    augments*: seq[AugmentRecord]

  OwnedUnit* = object
    name*: string
    stars*: uint8
    items*: seq[string]

  PracticeInput* = object
    stage*: string
    hp*: int
    gold*: int
    level*: int
    xp*: int
    board*: seq[OwnedUnit]
    bench*: seq[OwnedUnit]
    components*: seq[string]
    completedItems*: seq[string]
    selectedAugments*: seq[string]
    augmentChoices*: seq[string]
    shop*: seq[string]
    carouselChoices*: seq[string]

  Evidence* = object
    source*: string
    recordType*: string
    recordId*: string
    patch*: string
    sourceUrl*: string

  CandidatePlan* = object
    rank*: int
    comp*: string
    slug*: string
    fit*: string
    heuristicScore*: int
    why*: seq[string]
    evidence*: seq[Evidence]

  ItemDecision* = object
    item*: string
    decision*: string
    holderNow*: string
    intendedHolder*: string
    why*: string
    consumes*: seq[string]
    opportunityCost*: string

  ChoiceDecision* = object
    name*: string
    verdict*: string
    reason*: string

  PracticeResult* = object
    patch*: string
    setNumber*: int64
    candidates*: seq[CandidatePlan]
    econPlan*: string
    econAlternative*: string
    itemPlan*: seq[ItemDecision]
    augmentPlan*: seq[ChoiceDecision]
    shopPlan*: seq[ChoiceDecision]
    levelRollPlan*: string
    risks*: seq[string]
    evidence*: seq[Evidence]
    disclaimer*: string

  LiveShopAction* = object
    name*: string
    action*: string
    cost*: int
    reason*: string

  LiveItemSlam* = object
    item*: string
    targetUnit*: string
    why*: string

  CoachTelemetry* = object
    provider*: string
    model*: string
    deviceName*: string
    promptTokens*: int
    generatedTokens*: int
    latencyMs*: float64
    tokensPerSec*: float64
    cpuLaunches*: int
    retryCount*: int
    weightsCached*: bool
    fallbackUsed*: bool
    errorReason*: string

  MbvmTelemetry* = object
    metaDbPath*: string
    crcVerified*: bool
    sectionsChecked*: int
    sliceNodeCount*: int
    sliceLatencyMs*: float64
    hdcTopPivot*: string
    hdcSimilarity*: float64
    hdcLatencyMs*: float64
    historyRecords*: int
    sliceSummary*: string

  CoachDirective* = object
    ## One prioritized, numeric instruction for the current game moment.
    ## priority: 1 = survival, 2 = level/roll timing, 3 = economy/items.
    priority*: int
    kind*: string
    headline*: string
    reason*: string
    shopNote*: string

  LiveCoachAdvice* = object
    timestamp*: string
    stage*: string
    hp*: string
    gold*: string
    level*: string
    targetComp*: string
    compConfidence*: string
    econAction*: string
    econDetails*: string
    directivePriority*: int
    directiveKind*: string
    directiveHeadline*: string
    directiveReason*: string
    directiveShopNote*: string
    shopActions*: seq[LiveShopAction]
    itemSlams*: seq[LiveItemSlam]
    positioningTips*: seq[string]
    rawAdvice*: string
    telemetry*: CoachTelemetry
    mbvm*: MbvmTelemetry

proc getStrOr(node: JsonNode, key: string, defaultVal = ""): string =
  if node.kind != JObject or not node.hasKey(key): return defaultVal
  let v = node[key]
  case v.kind
  of JString: v.getStr()
  of JInt: $v.getInt()
  of JFloat: $v.getFloat()
  of JBool: $v.getBool()
  else: defaultVal

proc getIntOr(node: JsonNode, key: string, defaultVal = 0): int =
  if node.kind != JObject or not node.hasKey(key): return defaultVal
  let v = node[key]
  case v.kind
  of JInt: int(v.getBiggestInt())
  of JFloat: int(v.getFloat())
  of JString:
    try: parseInt(v.getStr().strip())
    except ValueError: defaultVal
  else: defaultVal

proc getStrSeq(node: JsonNode, key: string): seq[string] =
  if node.kind != JObject or not node.hasKey(key): return @[]
  let arr = node[key]
  if arr.kind != JArray: return @[]
  for item in arr:
    if item.kind == JString:
      result.add(item.getStr())

proc parseUnitRef(node: JsonNode): UnitRef =
  if node.kind != JObject:
    raise newException(ValueError, "Expected JSON object for UnitRef")
  result.apiName = getStrOr(node, "api_name")
  result.name = getStrOr(node, "name")
  let st = getIntOr(node, "stars", 1)
  result.stars = uint8(max(0, min(255, st)))
  if node.hasKey("board_index") and node["board_index"].kind == JInt:
    result.hasBoardIndex = true
    result.boardIndex = int(node["board_index"].getBiggestInt())
  result.items = getStrSeq(node, "items")

proc parseUnitRefSeq(node: JsonNode, key: string): seq[UnitRef] =
  if node.kind != JObject or not node.hasKey(key): return @[]
  let arr = node[key]
  if arr.kind != JArray: return @[]
  for item in arr:
    result.add(parseUnitRef(item))

proc parseItemPrioritySeq(node: JsonNode, key: string): seq[ItemPriority] =
  if node.kind != JObject or not node.hasKey(key): return @[]
  let arr = node[key]
  if arr.kind != JArray: return @[]
  for item in arr:
    if item.kind != JObject:
      raise newException(ValueError, "Expected JSON object for ItemPriority")
    result.add(ItemPriority(
      holder: getStrOr(item, "holder"),
      holderApiName: getStrOr(item, "holder_api_name"),
      items: getStrSeq(item, "items")
    ))

proc parseComp(node: JsonNode): Comp =
  if node.kind != JObject:
    raise newException(ValueError, "Expected JSON object for Comp")
  result.name = getStrOr(node, "name")
  result.slug = getStrOr(node, "slug")
  result.patch = getStrOr(node, "patch")
  result.setNumber = int64(getIntOr(node, "set_number"))
  result.tier = getStrOr(node, "tier")
  result.playstyle = getStrOr(node, "playstyle")
  result.difficulty = getStrOr(node, "difficulty")
  result.metaTitle = getStrOr(node, "meta_title")
  result.mainChampion = getStrOr(node, "main_champion")
  result.mainChampionCost = getIntOr(node, "main_champion_cost")
  result.coreUnits = parseUnitRefSeq(node, "core_units")
  result.optionalUnits = parseUnitRefSeq(node, "optional_units")
  result.augments = getStrSeq(node, "augments")
  result.augmentApiNames = getStrSeq(node, "augment_api_names")
  result.augmentPriority = getStrSeq(node, "augment_priority")
  result.earlyUnits = parseUnitRefSeq(node, "early_units")
  result.itemPriority = parseItemPrioritySeq(node, "item_priority")
  result.positioning = parseUnitRefSeq(node, "positioning")
  result.carousel = getStrSeq(node, "carousel")
  result.levelUpUnits = getStrSeq(node, "level_up_units")
  result.maxCapSwaps = getStrSeq(node, "max_cap_swaps")
  result.anomaliedChampions = getStrSeq(node, "anomalied_champions")
  result.stage2 = getStrOr(node, "stage_2")
  result.stage3 = getStrOr(node, "stage_3")
  result.stage4 = getStrOr(node, "stage_4")
  result.tips = getStrSeq(node, "tips")
  result.sourceUrl = getStrOr(node, "source_url")
  result.fetchedAt = getStrOr(node, "fetched_at")

proc parseDatasetJson*(raw: string): Dataset =
  ## Parses a TFTAcademy-compatible Dataset JSON string fail-closed.
  var root: JsonNode
  try:
    root = parseJson(raw)
  except JsonParsingError as e:
    raise newException(ValueError, "Invalid dataset JSON: " & e.msg)
  if root.kind != JObject:
    raise newException(ValueError, "Dataset root must be a JSON object")

  result.patch = getStrOr(root, "patch")
  result.setNumber = int64(getIntOr(root, "set_number"))
  result.fetchedAt = getStrOr(root, "fetched_at")
  result.sourceUpdatedAt = getStrOr(root, "source_updated_at")

  if root.hasKey("comps"):
    if root["comps"].kind != JArray:
      raise newException(ValueError, "Dataset 'comps' must be a JSON array")
    for c in root["comps"]:
      result.comps.add(parseComp(c))

  if root.hasKey("items") and root["items"].kind == JArray:
    for it in root["items"]:
      if it.kind != JObject:
        raise newException(ValueError, "Dataset item entry must be a JSON object")
      result.items.add(ItemRecord(
        name: getStrOr(it, "name"),
        apiName: getStrOr(it, "api_name"),
        tier: getStrOr(it, "tier"),
        itemType: getStrOr(it, "item_type"),
        components: getStrSeq(it, "components"),
        patch: getStrOr(it, "patch"),
        setNumber: int64(getIntOr(it, "set_number")),
        sourceUrl: getStrOr(it, "source_url"),
        fetchedAt: getStrOr(it, "fetched_at")
      ))

  if root.hasKey("augments") and root["augments"].kind == JArray:
    for ag in root["augments"]:
      if ag.kind != JObject:
        raise newException(ValueError, "Dataset augment entry must be a JSON object")
      result.augments.add(AugmentRecord(
        name: getStrOr(ag, "name"),
        apiName: getStrOr(ag, "api_name"),
        tier: getStrOr(ag, "tier"),
        augmentTier: int64(getIntOr(ag, "augment_tier")),
        stage: getStrOr(ag, "stage", "All"),
        patch: getStrOr(ag, "patch"),
        setNumber: int64(getIntOr(ag, "set_number")),
        sourceUrl: getStrOr(ag, "source_url"),
        fetchedAt: getStrOr(ag, "fetched_at")
      ))

proc parseOwnedUnits(node: JsonNode, key: string): seq[OwnedUnit] =
  if node.kind != JObject or not node.hasKey(key): return @[]
  let arr = node[key]
  if arr.kind != JArray:
    raise newException(ValueError, "Field '" & key & "' must be a JSON array")
  for item in arr:
    if item.kind != JObject:
      raise newException(ValueError, "OwnedUnit must be a JSON object")
    let st = getIntOr(item, "stars", 1)
    result.add(OwnedUnit(
      name: getStrOr(item, "name"),
      stars: uint8(max(0, min(255, st))),
      items: getStrSeq(item, "items")
    ))

proc parsePracticeInputJson*(raw: string): PracticeInput =
  ## Parses a PracticeInput JSON string fail-closed.
  var root: JsonNode
  try:
    root = parseJson(raw)
  except JsonParsingError as e:
    raise newException(ValueError, "Invalid state JSON: " & e.msg)
  if root.kind != JObject:
    raise newException(ValueError, "State root must be a JSON object")

  result.stage = getStrOr(root, "stage", "2-1")
  result.hp = getIntOr(root, "hp", 100)
  result.gold = getIntOr(root, "gold", 0)
  result.level = getIntOr(root, "level", 3)
  result.xp = getIntOr(root, "xp", 0)
  result.board = parseOwnedUnits(root, "board")
  result.bench = parseOwnedUnits(root, "bench")
  result.components = getStrSeq(root, "components")
  result.completedItems = getStrSeq(root, "completed_items")
  result.selectedAugments = getStrSeq(root, "selected_augments")
  result.augmentChoices = getStrSeq(root, "augment_choices")
  result.shop = getStrSeq(root, "shop")
  result.carouselChoices = getStrSeq(root, "carousel_choices")

proc loadDatasetFromFile*(path: string): Dataset =
  if not fileExists(path):
    raise newException(IOError, "Dataset file not found: " & path)
  parseDatasetJson(readFile(path))

proc loadPracticeInputFromFile*(path: string): PracticeInput =
  if not fileExists(path):
    raise newException(IOError, "State file not found: " & path)
  parsePracticeInputJson(readFile(path))

proc toJson*(e: Evidence): JsonNode =
  %*{
    "source": e.source,
    "record_type": e.recordType,
    "record_id": e.recordId,
    "patch": e.patch,
    "source_url": e.sourceUrl
  }

proc toJson*(c: CandidatePlan): JsonNode =
  var whyArr = newJArray()
  for w in c.why: whyArr.add(%w)
  var evArr = newJArray()
  for e in c.evidence: evArr.add(e.toJson())
  %*{
    "rank": c.rank,
    "comp": c.comp,
    "slug": c.slug,
    "fit": c.fit,
    "heuristic_score": c.heuristicScore,
    "why": whyArr,
    "evidence": evArr
  }

proc toJson*(d: ItemDecision): JsonNode =
  var consArr = newJArray()
  for c in d.consumes: consArr.add(%c)
  %*{
    "item": d.item,
    "decision": d.decision,
    "holder_now": d.holderNow,
    "intended_holder": d.intendedHolder,
    "why": d.why,
    "consumes": consArr,
    "opportunity_cost": d.opportunityCost
  }

proc toJson*(c: ChoiceDecision): JsonNode =
  %*{
    "name": c.name,
    "verdict": c.verdict,
    "reason": c.reason
  }

proc toJson*(r: PracticeResult): JsonNode =
  var candArr = newJArray()
  for c in r.candidates: candArr.add(c.toJson())
  var itemArr = newJArray()
  for it in r.itemPlan: itemArr.add(it.toJson())
  var augArr = newJArray()
  for ag in r.augmentPlan: augArr.add(ag.toJson())
  var shopArr = newJArray()
  for sh in r.shopPlan: shopArr.add(sh.toJson())
  var riskArr = newJArray()
  for rk in r.risks: riskArr.add(%rk)
  var evArr = newJArray()
  for ev in r.evidence: evArr.add(ev.toJson())
  %*{
    "patch": r.patch,
    "set_number": r.setNumber,
    "candidates": candArr,
    "econ_plan": r.econPlan,
    "econ_alternative": r.econAlternative,
    "item_plan": itemArr,
    "augment_plan": augArr,
    "shop_plan": shopArr,
    "level_roll_plan": r.levelRollPlan,
    "risks": riskArr,
    "evidence": evArr,
    "disclaimer": r.disclaimer
  }

proc toJson*(t: CoachTelemetry): JsonNode =
  %*{
    "provider": t.provider,
    "model": t.model,
    "device_name": t.deviceName,
    "prompt_tokens": t.promptTokens,
    "generated_tokens": t.generatedTokens,
    "latency_ms": t.latencyMs,
    "tokens_per_sec": t.tokensPerSec,
    "cpu_launches": t.cpuLaunches,
    "retry_count": t.retryCount,
    "weights_cached": t.weightsCached,
    "fallback_used": t.fallbackUsed,
    "error_reason": t.errorReason
  }

proc toJson*(m: MbvmTelemetry): JsonNode =
  %*{
    "meta_db_path": m.metaDbPath,
    "crc_verified": m.crcVerified,
    "sections_checked": m.sectionsChecked,
    "slice_node_count": m.sliceNodeCount,
    "slice_latency_ms": m.sliceLatencyMs,
    "hdc_top_pivot": m.hdcTopPivot,
    "hdc_similarity": m.hdcSimilarity,
    "hdc_latency_ms": m.hdcLatencyMs,
    "history_records": m.historyRecords,
    "slice_summary": m.sliceSummary
  }

proc toJson*(a: LiveCoachAdvice): JsonNode =
  var shopArr = newJArray()
  for s in a.shopActions:
    shopArr.add(%*{"name": s.name, "action": s.action, "cost": s.cost, "reason": s.reason})
  var slamArr = newJArray()
  for it in a.itemSlams:
    slamArr.add(%*{"item": it.item, "target_unit": it.targetUnit, "why": it.why})
  var posArr = newJArray()
  for p in a.positioningTips:
    posArr.add(%p)
  %*{
    "timestamp": a.timestamp,
    "stage": a.stage,
    "hp": a.hp,
    "gold": a.gold,
    "level": a.level,
    "target_comp": a.targetComp,
    "comp_confidence": a.compConfidence,
    "econ_action": a.econAction,
    "econ_details": a.econDetails,
    "directive_priority": a.directivePriority,
    "directive_kind": a.directiveKind,
    "directive_headline": a.directiveHeadline,
    "directive_reason": a.directiveReason,
    "directive_shop_note": a.directiveShopNote,
    "shop_actions": shopArr,
    "item_slams": slamArr,
    "positioning_tips": posArr,
    "raw_advice": a.rawAdvice,
    "telemetry": a.telemetry.toJson(),
    "mbvm": a.mbvm.toJson()
  }
