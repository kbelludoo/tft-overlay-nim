## Deterministic TFT tactical engine ported with exact parity to
## HamieXD/tft-ai-coach (oracle/tft-ai-coach/src-tauri/src/engine.rs).

import std/[algorithm, sets, strformat, strutils, tables, times]
import ./models, ./i18n_pt

proc normalize*(value: string): string =
  ## Keeps only ASCII alphanumeric characters, lowercased.
  result = newStringOfCap(value.len)
  for ch in value:
    if ch in {'a'..'z', '0'..'9'}:
      result.add(ch)
    elif ch in {'A'..'Z'}:
      result.add(chr(ord(ch) + 32))

proc tierBaseline*(tier: string): int =
  case tier.toUpperAscii()
  of "S": 9
  of "A": 7
  of "B": 5
  of "C": 3
  else: 1

proc fitLabel*(score: int): string =
  if score >= 25: "Excellent Fit"
  elif score >= 17: "Good Fit"
  elif score >= 10: "Possible"
  else: "Poor Fit"

proc economyFit*(comp: Comp, input: PracticeInput): int =
  let style = comp.playstyle.toLowerAscii()
  if "reroll" in style:
    if input.level <= 7 and input.gold >= 30: 5
    elif input.level >= 8: -3
    else: 1
  elif "fast 8" in style or "fast 9" in style:
    if input.gold >= 40: 5
    elif input.gold < 20: -3
    else: 1
  else:
    2

proc economyReason*(comp: Comp, input: PracticeInput): string =
  let style = comp.playstyle.toLowerAscii()
  if "reroll" in style:
    fmt"{comp.playstyle} is a reroll line; level {input.level} and {input.gold} gold determine whether its roll window is affordable."
  elif "fast" in style:
    fmt"{comp.playstyle} needs level access; current bank is {input.gold} gold."
  else:
    fmt"Current economy is compared with TFTAcademy's {comp.playstyle} plan."

proc economyPlan*(comp: Comp, input: PracticeInput): tuple[primary, alternative, levelRoll: string] =
  let weak = input.hp < 55
  let style = comp.playstyle.toLowerAscii()
  if "reroll" in style:
    let levelTarget =
      if "1-cost" in style: 5
      elif "2-cost" in style: 6
      else: 7
    let primary =
      if input.gold >= 50:
        fmt"Hold 50 gold and slow roll at level {levelTarget} for the comp's reroll core."
      else:
        fmt"Rebuild toward 50 gold at level {levelTarget}; buy only core pairs and immediate upgrades."
    let alternative =
      if weak:
        "If board strength is failing, roll 10-20 gold for upgrades, then stop before destroying recovery economy."
      else:
        "Preserve streak and delay rolling when board is already stable."
    let levelRoll = fmt"TFTAcademy style: {comp.playstyle}. Target level {levelTarget}; roll only in its efficient shop window."
    return (primary, alternative, levelRoll)
  else:
    let target = if "fast 9" in style: 9 else: 8
    let primary =
      if input.gold >= 40 and not weak:
        fmt"Hold economy and level toward {target}; do not spend only to chase minor upgrades."
      else:
        fmt"Stabilize enough to protect HP, then resume leveling toward {target}."
    let alternative =
      if weak:
        "Roll one controlled interval now; stopping at 20-30 gold preserves a recovery path."
      else:
        "Roll earlier only when several core pairs make the expected board gain high."
    let levelRoll = fmt"TFTAcademy style: {comp.playstyle}. Main access point is level {target}."
    return (primary, alternative, levelRoll)

proc itemPlan*(comp: Comp, input: PracticeInput): seq[ItemDecision] =
  ## Never emits CRAFT NOW without verified client recipe metadata.
  var decisions: seq[ItemDecision] = @[]
  var owned = initHashSet[string]()
  for v in input.completedItems:
    owned.incl(normalize(v))
  let firstHolder =
    if comp.itemPriority.len > 0: comp.itemPriority[0].holder
    else: ""

  for component in input.components:
    decisions.add(ItemDecision(
      item: component,
      decision: "HOLD",
      holderNow: "Uncommitted",
      intendedHolder: firstHolder,
      why: "Raw component has option value. TFTAcademy's tier-list endpoint does not provide recipe metadata, so the coach will not claim a legal craft without verification.",
      consumes: @[component],
      opportunityCost: "Holding preserves TFTAcademy's core carry and frontline craft paths."
    ))

  let prioLimit = min(3, comp.itemPriority.len)
  for pi in 0 ..< prioLimit:
    let prio = comp.itemPriority[pi]
    let itemLimit = min(3, prio.items.len)
    for ii in 0 ..< itemLimit:
      let item = prio.items[ii]
      let alreadyOwned = owned.contains(normalize(item))
      decisions.add(ItemDecision(
        item: item,
        decision: "FLEXIBLE",
        holderNow: if alreadyOwned: prio.holder else: "Strong temporary holder, if available",
        intendedHolder: prio.holder,
        why:
          if alreadyOwned:
            "Already owned and matches TFTAcademy's comp-specific item assignment."
          else:
            "TFTAcademy target item. Craft only after current-client recipe validation confirms entered components.",
        consumes: @[],
        opportunityCost: "Confirm recipe against current client data before consuming scarce carry components."
      ))

  if decisions.len > 8:
    decisions.setLen(8)
  decisions

proc augmentPlan*(dataset: Dataset, comp: Comp, input: PracticeInput): seq[ChoiceDecision] =
  let stageKey = if input.stage in ["2-1", "3-2", "4-2"]: input.stage else: "All"
  var globalMap = initTable[string, AugmentRecord]()
  for ag in dataset.augments:
    if ag.stage == stageKey:
      globalMap[normalize(ag.name)] = ag
  if globalMap.len == 0:
    for ag in dataset.augments:
      if ag.stage == "All":
        globalMap[normalize(ag.name)] = ag

  var compSpecific = initHashSet[string]()
  for name in comp.augments:
    compSpecific.incl(normalize(name))

  var weighted: seq[tuple[weight: int, decision: ChoiceDecision]] = @[]
  for name in input.augmentChoices:
    let key = normalize(name)
    let isSpecific = compSpecific.contains(key)
    let hasGeneric = globalMap.hasKey(key)
    var weight = if isSpecific: 100 else: 0
    if hasGeneric:
      let t = globalMap[key].tier.toUpperAscii()
      let tierBonus =
        case t
        of "S": 20
        of "A": 15
        of "B": 10
        else: 5
      weight += tierBonus

    let reason =
      if isSpecific:
        let prioTxt = comp.augmentPriority.join(" / ")
        fmt"Comp-specific TFTAcademy augment; outranks generic tier. {name} priority context: {prioTxt}."
      elif hasGeneric:
        let ag = globalMap[key]
        fmt"TFTAcademy global {ag.tier} tier at {ag.stage} (augment tier {ag.augmentTier}). No comp-specific match."
      else:
        "Not found in current TFTAcademy comp or global augment records; treat as AI inference only."

    let verdict =
      if isSpecific: "BEST"
      elif weight >= 15: "ALTERNATIVE"
      else: "AVOID"
    weighted.add((weight, ChoiceDecision(name: name, verdict: verdict, reason: reason)))

  weighted.sort(proc(a, b: tuple[weight: int, decision: ChoiceDecision]): int =
    cmp(b.weight, a.weight)
  )
  for entry in weighted:
    result.add(entry.decision)

proc shopPlan*(comp: Comp, input: PracticeInput): seq[ChoiceDecision] =
  var core = initHashSet[string]()
  for u in comp.coreUnits:
    core.incl(normalize(u.name))
  var early = initHashSet[string]()
  for u in comp.earlyUnits:
    early.incl(normalize(u.name))

  var ownedCounts = initTable[string, int]()
  for u in input.board:
    let k = normalize(u.name)
    ownedCounts[k] = ownedCounts.getOrDefault(k, 0) + 1
  for u in input.bench:
    let k = normalize(u.name)
    ownedCounts[k] = ownedCounts.getOrDefault(k, 0) + 1

  for name in input.shop:
    if name.strip().len == 0:
      continue
    let key = normalize(name)
    if ownedCounts.getOrDefault(key, 0) >= 2:
      result.add(ChoiceDecision(
        name: name,
        verdict: "BUY",
        reason: "Completes a pair/triple; immediate upgrade value can justify bench cost."
      ))
    elif core.contains(key):
      result.add(ChoiceDecision(
        name: name,
        verdict: if input.gold > 10: "BUY" else: "OPTIONAL",
        reason: "Core unit for best-fit comp; still preserve economy threshold."
      ))
    elif early.contains(key):
      result.add(ChoiceDecision(
        name: name,
        verdict: "OPTIONAL",
        reason: "TFTAcademy early unit or transition piece; buy only if it improves board now."
      ))
    else:
      result.add(ChoiceDecision(
        name: name,
        verdict: "SKIP",
        reason: "No current pair, core, or documented transition value. Preserve gold and bench space."
      ))

proc compEvidence(comp: Comp): Evidence =
  Evidence(
    source: "TFTAcademy",
    recordType: "comp guide",
    recordId: comp.slug,
    patch: comp.patch,
    sourceUrl: comp.sourceUrl
  )

proc analyze*(dataset: Dataset, input: PracticeInput): PracticeResult =
  ## Deterministic heuristic scoring & tactical plan matching oracle engine.rs.
  if dataset.patch.strip().len == 0:
    raise newException(ValueError, "No TFTAcademy dataset patch. Refresh data first")
  if dataset.comps.len == 0:
    raise newException(ValueError, "No composition candidates in active dataset")

  var owned: seq[OwnedUnit] = @[]
  for u in input.board: owned.add(u)
  for u in input.bench: owned.add(u)

  var normalizedItems = initHashSet[string]()
  for v in input.completedItems:
    normalizedItems.incl(normalize(v))
  var normalizedAugments = initHashSet[string]()
  for v in input.selectedAugments:
    normalizedAugments.incl(normalize(v))

  var candidates: seq[CandidatePlan] = @[]
  for comp in dataset.comps:
    var score = tierBaseline(comp.tier)
    var why: seq[string] = @[]

    var compUnits = initHashSet[string]()
    for u in comp.coreUnits:
      compUnits.incl(normalize(u.name))

    var unitPoints = 0
    for unit in owned:
      if compUnits.contains(normalize(unit.name)):
        let extraStars = if unit.stars > 1'u8: int(unit.stars) - 1 else: 0
        unitPoints += 3 + extraStars * 3
    if unitPoints > 0:
      score += min(18, unitPoints)
      why.add(fmt"Owned units and upgrades add {unitPoints} heuristic fit points.")

    var wantedItems = initHashSet[string]()
    for p in comp.itemPriority:
      for it in p.items:
        wantedItems.incl(normalize(it))
    var itemHits = 0
    for it in normalizedItems:
      if wantedItems.contains(it):
        inc itemHits
    if itemHits > 0:
      score += itemHits * 5
      why.add(fmt"{itemHits} completed item(s) match this comp's TFTAcademy item plan.")

    var wantedAugments = initHashSet[string]()
    for ag in comp.augments:
      wantedAugments.incl(normalize(ag))
    var augmentHits = 0
    for ag in normalizedAugments:
      if wantedAugments.contains(ag):
        inc augmentHits
    if augmentHits > 0:
      score += augmentHits * 7
      why.add(fmt"{augmentHits} selected augment(s) are comp-specific TFTAcademy recommendations.")

    score += economyFit(comp, input)
    why.add(economyReason(comp, input))
    if why.len == 1:
      why.add("No strong unit, item, or augment commitment yet; keep this as a flexible line.")

    candidates.add(CandidatePlan(
      rank: 0,
      comp: comp.name,
      slug: comp.slug,
      fit: fitLabel(score),
      heuristicScore: score,
      why: why,
      evidence: @[compEvidence(comp)]
    ))

  candidates.sort(proc(a, b: CandidatePlan): int =
    result = cmp(b.heuristicScore, a.heuristicScore)
    if result == 0:
      result = cmp(a.comp, b.comp)
  )
  if candidates.len > 3:
    candidates.setLen(3)
  for idx in 0 ..< candidates.len:
    candidates[idx].rank = idx + 1

  var bestIdx = -1
  for i, c in dataset.comps:
    if c.slug == candidates[0].slug:
      bestIdx = i
      break
  if bestIdx < 0:
    raise newException(ValueError, "Best candidate comp missing from dataset")
  let best = dataset.comps[bestIdx]

  let (econPrimary, econAlt, levelRoll) = economyPlan(best, input)
  let itemsRes = itemPlan(best, input)
  let augRes = augmentPlan(dataset, best, input)
  let shopRes = shopPlan(best, input)

  var risks: seq[string] = @[]
  if input.hp < 45:
    risks.add("Low HP reduces time available to greed for perfect items or levels.")
  if input.gold < 20 and input.stage.startsWith("4"):
    risks.add("Low Stage 4 economy may prevent a complete stabilization roll-down.")
  if candidates.len >= 2 and (candidates[0].heuristicScore - candidates[1].heuristicScore) <= 4:
    risks.add("Top lines are close. Avoid committing until another upgrade, item, or augment breaks the tie.")
  if input.components.len == 0 and input.completedItems.len == 0:
    risks.add("No item input supplied; item-fit scoring is incomplete.")

  var allEv: seq[Evidence] = @[]
  for cand in candidates:
    for ev in cand.evidence:
      allEv.add(ev)

  PracticeResult(
    patch: dataset.patch,
    setNumber: dataset.setNumber,
    candidates: candidates,
    econPlan: econPrimary,
    econAlternative: econAlt,
    itemPlan: itemsRes,
    augmentPlan: augRes,
    shopPlan: shopRes,
    levelRollPlan: levelRoll,
    risks: risks,
    evidence: allEv,
    disclaimer: "Heuristic fit, not a statistical win probability. TFTAcademy facts are labeled by source; plan trade-offs are deterministic AI Coach inference."
  )

proc estimatePromptTokens*(text: string): int =
  ## Deterministic language-model token estimator (~4 chars per token).
  ## Mirrors the documented GPT/Llama rule of thumb and is a strict upper bound here.
  if text.len == 0: return 0
  (text.len + 3) div 4

proc buildCompactPrompt*(input: PracticeInput, res: PracticeResult, mbvmHint: string = "", maxChars: int = 620): string =
  ## Builds a natural-language tactical prompt (<= 280 est. tokens) for RX 6600 MAX_CONTEXT=512.
  let top1 = if res.candidates.len > 0: res.candidates[0] else: CandidatePlan(comp: "Flex", fit: "Possible", heuristicScore: 0)
  let top2Name = if res.candidates.len > 1: res.candidates[1].comp else: "a flexible pivot"

  var buys: seq[string] = @[]
  for s in res.shopPlan:
    if s.verdict == "BUY": buys.add(s.name)
    elif s.verdict == "OPTIONAL": buys.add(s.name & " (optional)")

  let buyText = if buys.len > 0: buys.join(", ") else: "none"
  let riskText = if res.risks.len > 0: res.risks[0] else: "Healthy board economy."
  let hintPart = if mbvmHint.strip().len > 0: fmt" {mbvmHint.strip()}." else: ""

  let body = fmt(
    "In Teamfight Tactics at stage {input.stage} with {input.hp} HP, {input.gold} gold, and level {input.level}, " &
    "our strongest composition is {top1.comp} ({top1.fit}) with backup {top2Name}. " &
    "Our economy plan is to {res.econPlan} " &
    "Recommended shop buys are {buyText}. Key risk: {riskText}{hintPart} " &
    "In two short plain sentences without numbering or lists, explain the best play this turn and one backup pivot."
  )
  if body.len <= maxChars:
    return body
  result = body[0 ..< maxChars]

proc buildBitNetPrompt*(input: PracticeInput, res: PracticeResult, maxChars: int = 320): string =
  ## Concise natural-language prompt tailored for BitNet-b1.58-2B greedy decoding.
  let top1 = if res.candidates.len > 0: res.candidates[0].comp else: "Flex"
  let top2 = if res.candidates.len > 1: res.candidates[1].comp else: "Flex"
  let body = fmt(
    "In Teamfight Tactics stage {input.stage} with {input.hp} HP, {input.gold} gold at level {input.level}, " &
    "my best comp is {top1} and my backup is {top2}. " &
    "Should I level, roll, or save gold this round? Reply in two short sentences."
  )
  if body.len <= maxChars:
    return body
  result = body[0 ..< maxChars]

proc finalizeAdviceText*(raw: string): string =
  ## Normalizes whitespace and trims at the last complete sentence boundary when truncated.
  let cleaned = raw.splitWhitespace().join(" ").strip()
  if cleaned.len == 0:
    return ""
  if cleaned[^1] in {'.', '!', '?'}:
    return cleaned
  var lastTerm = -1
  for i in countdown(cleaned.len - 1, 0):
    if cleaned[i] in {'.', '!', '?'}:
      lastTerm = i
      break
  if lastTerm >= 24:
    return cleaned[0 .. lastTerm]
  cleaned

proc isDegenerateOutput*(text: string): bool =
  ## Detects looping/degenerate outputs (e.g. "1. 1. 1.") by counting unique alpha words.
  var uniqueWords = initHashSet[string]()
  for tok in text.splitWhitespace():
    let norm = normalize(tok)
    var hasAlpha = false
    for ch in norm:
      if ch in {'a'..'z'}:
        hasAlpha = true
        break
    if hasAlpha and norm.len >= 3:
      uniqueWords.incl(norm)
  uniqueWords.len < 6

proc unitCost*(name: string): int =
  ## Returns champion gold cost for current dataset units (Set 19 + common Set 13/14 units).
  case normalize(name)
  of "jinx", "mordekaiser", "jayce", "sevika", "rumble", "sona", "zeri", "kaisa", "lucian", "ezreal", "xayah", "rakan", "morgana", "lissandra", "irelia", "udyr", "hwei", "wukong", "azir", "galio", "ornn", "pyke": 5
  of "illaoi", "zoe", "ekko", "vi", "corki", "garen", "ambessa", "heimerdinger", "twitch", "ahri", "alune", "vayne", "syndra", "ashe", "kayn", "lee", "leesin", "nautilus", "annie", "lillia", "sylas", "kaisa19", "drmundo", "kalista", "viego": 4
  of "nami", "swain", "blitzcrank", "twistedfate", "loris", "yone", "amumu", "bard", "diana", "soraka", "tahmkench", "thresh", "tristana", "volibear", "aphelios", "malzahar", "neeko", "gragas": 3
  of "sett", "vander", "nocturne", "akali", "camille", "aatrox", "gnar", "janna", "kindred", "lux", "neeko2", "qiyana", "riven", "senna", "shen", "teemo", "yorick", "zyra": 2
  of "vex", "violet", "powder", "draven", "darius", "caitlyn", "chogath", "garen1", "jax", "khazix", "kobuko", "kogmaw", "malphite", "reksai", "sivir", "yasuo", "leona": 1
  else: 3

proc coachStageParts*(stage: string): tuple[major, minor: int] =
  ## Parses "3-5" into (3, 5); unknown stages return (0, 0).
  let parts = stage.strip().split('-')
  if parts.len != 2:
    return (0, 0)
  try:
    (parseInt(parts[0].strip()), parseInt(parts[1].strip()))
  except ValueError:
    (0, 0)

proc xpToNextLevel*(level: int): int =
  ## XP needed to go from `level` to level+1 (standard TFT curve).
  case level
  of 1: 2
  of 2: 2
  of 3: 6
  of 4: 10
  of 5: 20
  of 6: 36
  of 7: 48
  of 8: 76
  of 9: 84
  else: 0

proc goldToLevelUp*(input: PracticeInput, targetLevel: int): int =
  ## Gold to buy XP from the current level/XP up to `targetLevel`
  ## (4 XP per 4 gold purchase, rounded up per purchase).
  if targetLevel <= input.level:
    return 0
  var xpLeft = max(0, xpToNextLevel(input.level) - input.xp)
  for lvl in (input.level + 1) ..< targetLevel:
    xpLeft += xpToNextLevel(lvl)
  ((xpLeft + 3) div 4) * 4

proc rollLevelForComp*(comp: Comp): int =
  ## Efficient roll level from the comp playstyle: 1-cost reroll rolls at 5,
  ## 2-cost at 6, 3-cost at 7; fast lines level to 8 (or 9).
  let style = comp.playstyle.toLowerAscii()
  if "1-cost" in style: 5
  elif "2-cost" in style: 6
  elif "3-cost" in style: 7
  elif "fast 9" in style: 9
  else: 8

proc coachShopCost(name: string): int =
  ## Set 19 costs for the core units seen live; falls back to unitCost.
  case normalize(name)
  of "draven", "kaisa", "braum", "evelynn": 3
  of "qiyana", "gragas": 2
  else: unitCost(name)

proc coachDirective*(comp: Comp, input: PracticeInput): CoachDirective =
  ## Prioritized, numeric instruction for this exact game moment, in PT-BR.
  ## Priority: survival (critical HP / incomplete board) > level/roll timing
  ## of the target comp > economy/interest > items. Pure and testable: the
  ## same state always yields the same directive, with no GPU involved.
  let (major, minor) = coachStageParts(input.stage)
  let style = comp.playstyle.toLowerAscii()
  let isReroll = "reroll" in style
  let rollLevel = rollLevelForComp(comp)
  let stateTag = fmt"{input.stage} | HP {input.hp} | {input.gold}g | Nv.{input.level}"

  # Shop note: named core buy, unaffordable core, or explicit "buy nothing".
  var coreNames = initHashSet[string]()
  for u in comp.coreUnits:
    coreNames.incl(normalize(u.name))
  var buys: seq[string] = @[]
  var coreUnaffordable = ""
  var shopKnown = false
  for name in input.shop:
    if name.strip().len == 0:
      continue
    shopKnown = true
    if coreNames.contains(normalize(name)):
      let cost = coachShopCost(name)
      if input.gold >= cost:
        buys.add(fmt"{name} ({cost}g)")
      elif coreUnaffordable.len == 0:
        coreUnaffordable = fmt"{name} ({cost}g)"
  let shopNote =
    if not shopKnown: ""
    elif buys.len > 0: "Compra " & buys.join(", ") & " da loja."
    elif coreUnaffordable.len > 0:
      fmt"Peca central na loja sem ouro pra ela: {coreUnaffordable}."
    else: "Nao compra nada dessa loja."
  let itemNote =
    if input.components.len >= 2 and input.hp <= 45:
      " Fecha item agora com os componentes."
    else: ""

  proc finish(priority: int, kind, headline, why: string): CoachDirective =
    CoachDirective(priority: priority, kind: kind, headline: headline,
      reason: stateTag & " - " & why & itemNote, shopNote: shopNote)

  # Before the first augment there is no comp to commit to yet.
  if major <= 1 or (major == 2 and minor < 1):
    return finish(3, "flex",
      "Joga flexivel ate o 2-1: segura pares e componentes",
      "sem comp travada ainda; preserva HP e ouro pra escolha do augment.")

  # 1) Survival: known incomplete board.
  if input.board.len > 0 and input.board.len < input.level:
    let missing = input.level - input.board.len
    let fill =
      if input.bench.len > 0: fmt"coloca {missing} peca(s) do banco agora"
      else: "compra uma peca barata pra completar agora"
    if input.hp <= 40:
      return finish(1, "sobrevivencia",
        fmt"ALERTA: tabuleiro {input.board.len}/{input.level} - {fill} e gasta os {input.gold}g",
        "com esse HP a proxima derrota pode eliminar; juros nao importam agora.")
    return finish(2, "sobrevivencia",
      fmt"Tabuleiro {input.board.len}/{input.level}: {fill}",
      "peca faltando e dano gratis todo combate.")

  # 1) Survival: critical HP.
  if input.hp <= 15:
    if input.gold >= 10:
      return finish(1, "sobrevivencia",
        fmt"ALL-IN: rola os {input.gold}g agora e fecha os itens",
        "HP critico; guardar ouro nao salva a partida.")
    return finish(1, "sobrevivencia",
      "Fecha itens e posiciona o mais forte: sem ouro pra rolar",
      "HP critico; cada ponto de forca agora vale a partida.")
  if input.hp <= 30 and major >= 3:
    if input.level >= 8:
      let quando = if major == 3 and minor >= 7: "no 4-1" else: "agora"
      return finish(1, "sobrevivencia",
        fmt"Nao vai pro 9: rola tudo {quando} pra estabilizar e fecha itens",
        "HP baixo nao paga nivel 9; forca de tabuleiro primeiro.")
    if input.level >= 7:
      return finish(1, "sobrevivencia",
        fmt"Rola ate 10g agora atras de upgrade: HP {input.hp} nao espera",
        "estabiliza o tabuleiro antes de pensar em economia.")
    let lvlCost = goldToLevelUp(input, 7)
    if input.gold >= lvlCost + 10:
      return finish(1, "sobrevivencia",
        fmt"Sobe pro 7 ({lvlCost}g) e rola ate 20g pra estabilizar",
        "HP baixo pede peca mais forte ja, nao juros.")
    return finish(1, "sobrevivencia",
      fmt"Rola ate 10g agora pra estabilizar: HP {input.hp} nao espera",
      "sem ouro pra nivel + roll; upgrade imediato primeiro.")
  if input.hp <= 30 and major == 2:
    return finish(1, "sobrevivencia",
      fmt"Rola ate 10g agora pra parar de sangrar: HP {input.hp}",
      "perder cedo demais fecha a partida antes da comp existir.")

  # 2) Level/roll timing of the target comp.
  let stageTarget =
    if major >= 5: 9
    elif major == 4 and minor >= 5: 9
    elif major == 4: 8
    elif major == 3 and minor >= 5: 7
    elif major == 3 and minor >= 2: 6
    elif major == 2 and minor >= 5: 5
    elif major == 2: 4
    else: input.level
  let cap =
    # Reroll under HP pressure stays at its roll level and rolls first;
    # healthy reroll may push to 8 from stage 4 on.
    if isReroll and (major < 4 or input.hp < 55): rollLevel
    elif isReroll: 8
    else: rollLevel
  let desired = min(stageTarget, cap)
  if input.level < desired:
    let lvlCost = goldToLevelUp(input, desired)
    let timingPoint =
      (major == 3 and minor in [2, 5]) or (major == 4 and minor == 1) or
      (major == 2 and minor in [1, 5])
    if input.gold >= lvlCost and
        (input.hp < 75 or input.gold >= 50 or timingPoint):
      let afterGold = input.gold - lvlCost
      if input.hp < 65 and afterGold >= 30:
        return finish(2, "timing",
          fmt"Sobe pro {desired} agora ({lvlCost}g) e rola ate 30g atras das pecas da comp",
          "HP caindo: guardar acima de 50 perde mais HP do que rende.")
      return finish(2, "timing",
        fmt"Sobe pro {desired} agora ({lvlCost}g) no timing da comp",
        "nivel no tempo certo abre a janela de pecas da comp.")
    if input.gold < lvlCost:
      return finish(3, "economia",
        fmt"Segura ouro pro nivel {desired}: faltam {lvlCost - input.gold}g, nao rola",
        "comprar XP no timing vale mais que roll fora da janela.")

  # 2) Reroll window.
  if isReroll and input.level == rollLevel:
    if input.hp < 55 and input.gold > 30:
      return finish(2, "reroll",
        fmt"Rola ate 30g no nivel {rollLevel} atras do core 3 estrelas",
        "HP pressionado: slow roll puro nao estabiliza a tempo.")
    if input.gold > 50:
      return finish(2, "reroll",
        fmt"Slow roll no nivel {rollLevel}: gasta ate {input.gold - 50}g mantendo 50 de juros",
        "janela eficiente do reroll; core 3 estrelas e o plano.")
    return finish(3, "economia",
      fmt"Segura ate 50g no nivel {rollLevel} e so compra core/par",
      "abaixo de 50 o reroll perde juros e folego.")

  # 2) Fast line at its level: roll to stabilize, then push.
  if not isReroll and input.level >= 8 and major >= 4:
    if input.hp < 60 and input.gold > 20:
      return finish(2, "timing",
        "Rola ate 20g no nivel 8 atras de 4-custo 2 estrelas",
        "estabiliza no 8 antes de pensar no 9.")
    if input.level == 8 and input.gold >= 50 and input.hp >= 60:
      let lvlCost = goldToLevelUp(input, 9)
      if input.gold >= lvlCost:
        return finish(2, "timing",
          fmt"Sobe pro 9 ({lvlCost}g): HP e ouro permitem o teto da comp",
          "board estavel e economia cheia pagam o nivel 9.")
      return finish(3, "economia",
        fmt"Segura ate o nivel 9: faltam {lvlCost - input.gold}g, rola so acima de 50g",
        "nao queima a economia do 9 em roll lateral.")

  # 3) Economy: healthy HP early/mid game means interest, not rolling.
  if input.gold < 50:
    if buys.len > 0:
      return finish(3, "economia",
        fmt"Compra {buys[0]} e segura o resto ate 50g: nao rola",
        "HP saudavel paga juros; roll cedo so atrasa a comp.")
    return finish(3, "economia",
      "Segura o ouro ate 50g: joga pelos juros, nao rola",
      "HP saudavel; economia cheia decide o meio de jogo.")
  finish(3, "economia",
    "Mantem 50g de juros e sobe de nivel no timing da comp",
    "economia no teto; gasta so o excedente em core/par.")


proc composeAdvice*(input: PracticeInput, res: PracticeResult, aiSummary: string, telemetry: CoachTelemetry, mbvm: MbvmTelemetry = MbvmTelemetry(), targetComp: Comp = Comp()): LiveCoachAdvice =
  ## Merges deterministic tactical plan with local GPU LLM directive in PT-BR.
  let best = if res.candidates.len > 0: res.candidates[0] else: CandidatePlan()
  let econPt = translateEconPt(res.econPlan, res.levelRollPlan, input.gold, input.hp)

  var shopActions: seq[LiveShopAction] = @[]
  for s in res.shopPlan:
    shopActions.add(LiveShopAction(
      name: s.name,
      action: translateShopActionPt(s.verdict),
      cost: unitCost(s.name),
      reason: translateShopReasonPt(s.reason)
    ))

  var slams: seq[LiveItemSlam] = @[]
  for it in res.itemPlan:
    if it.decision == "FLEXIBLE" and slams.len < 4:
      slams.add(LiveItemSlam(
        item: translateItemPt(it.item),
        targetUnit: it.intendedHolder,
        why: translateItemWhyPt(it.why)
      ))

  var posTips: seq[string] = @[]
  for r in res.risks:
    posTips.add(translateRiskPt(r))

  let directive = coachDirective(targetComp, input)
  let finalizedAi = finalizeAdviceText(aiSummary)
  let cleanSummary = buildPtBrDirective(input, res, finalizedAi, econPt.detailsPt)

  LiveCoachAdvice(
    timestamp: now().format("HH:mm:ss"),
    stage: input.stage,
    hp: $input.hp,
    gold: $input.gold,
    level: $input.level,
    targetComp: best.comp,
    compConfidence: fmt"{translateFitPt(best.fit)} ({best.heuristicScore} pts)",
    econAction: econPt.actionPt,
    econDetails: econPt.detailsPt,
    directivePriority: directive.priority,
    directiveKind: directive.kind,
    directiveHeadline: directive.headline,
    directiveReason: directive.reason,
    directiveShopNote: directive.shopNote,
    shopActions: shopActions,
    itemSlams: slams,
    positioningTips: posTips,
    rawAdvice: cleanSummary,
    telemetry: telemetry,
    mbvm: mbvm
  )
