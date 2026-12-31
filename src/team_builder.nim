## Pure Nim 2.2+ Set 19 visual 4x7 team builder & PT-BR guide formatter (zero external deps).
## Builds full board positioning, item builds, early game, augments, stage plans,
## ordered comp catalog navigation, and RX 6600 transition adaptation.

import std/[json, sets, strformat, strutils, tables]
import ./models, ./engine, ./i18n_pt, ./mbvm_store, ./tactical_extras, ./lobby_scout

type
  BoardSlot* = object
    row*: int
    col*: int
    boardIndex*: int
    occupied*: bool
    name*: string
    stars*: uint8
    cost*: int
    itemsPt*: seq[string]
    owned*: bool

  CarryItems* = object
    holder*: string
    cost*: int
    itemsPt*: seq[string]

  TeamGuide* = object
    compName*: string
    compNamePt*: string
    slug*: string
    metaTitle*: string
    mainChampion*: string
    tier*: string
    playstyle*: string
    playstylePt*: string
    difficulty*: string
    patch*: string
    setNumber*: int64
    compRankIndex*: int
    totalComps*: int
    fitLabelPt*: string
    grid*: array[28, BoardSlot]
    occupiedCount*: int
    earlyUnits*: seq[string]
    optionalUnits*: seq[string]
    levelUpUnits*: seq[string]
    maxCapSwaps*: seq[string]
    carouselPt*: seq[string]
    anomaliedChampions*: seq[string]
    carryItems*: seq[CarryItems]
    augments*: seq[string]
    augmentsPt*: seq[string]
    augmentPriorityPt*: seq[string]
    stage2Pt*: string
    stage3Pt*: string
    stage4Pt*: string
    tipPt*: string
    ownedCoreCount*: int
    totalCoreCount*: int
    missingCore*: seq[string]
    aiAdaptation*: string
    activeAugmentsBannerPt*: string
    augmentTipsPt*: string
    stageTimersPt*: string
    flexSolverPt*: string

proc shortItemTag*(itemPt: string): string =
  ## Compact 3-7 char tag so item builds remain readable inside 4x7 hex cells.
  let low = itemPt.strip().toLowerAscii()
  if "shojin" in low: return "Shojin"
  if "rabadon" in low: return "Rabadon"
  if "manopla" in low or "jeweled" in low: return "Manop"
  if "gargol" in low: return "Garg"
  if "sterak" in low: return "Sterak"
  if "morello" in low: return "Morelo"
  if "luvas do ladrao" in low or "thief" in low: return "Luvas"
  if "warmog" in low: return "Warmog"
  if "gume" in low or "infinity" in low: return "Gume"
  if "sussurro" in low or "whisper" in low: return "Sussur"
  if "guinsoo" in low: return "Guins"
  if "sedenta" in low or "bloodthirster" in low: return "Sedenta"
  if "centelha" in low or "ionic" in low: return "Centel"
  if "efeito azul" in low or "blue" in low: return "Blue"
  if "titanica" in low or "titan" in low: return "Titan"
  if "solar" in low or "sunfire" in low: return "Solar"
  if "gigantes" in low or "giant" in low: return "MatGig"
  if "mercurio" in low or "quicksilver" in low: return "Mercur"
  if "espinhoso" in low or "bramble" in low: return "Espinh"
  if "limiar" in low or "edge of night" in low: return "Limiar"
  if "justica" in low or "hand of justice" in low: return "Justic"
  if "arcanjo" in low or "archangel" in low: return "Arcanj"
  if "nashor" in low: return "Nashor"
  if "redencao" in low or "redemption" in low: return "Redenc"
  if "hextec" in low or "gunblade" in low: return "Hextec"
  if "coracao" in low or "steadfast" in low: return "Corac"
  if "vazio" in low or "void" in low: return "Vazio"
  let clean = itemPt.strip()
  if clean.len <= 6: clean else: clean[0 ..< 6]

proc translateAugmentPrioPt*(prio: string): string =
  case prio.strip().toUpperAscii()
  of "ECON": "ECONOMIA"
  of "ITEMS", "ITEM": "ITENS"
  of "EMBLEM", "TRAIT": "EMBLEMA"
  of "COMBAT": "COMBATE"
  else: prio.strip().toUpperAscii()

proc localizeStageNotePt*(raw: string): string =
  ## Translates TFTAcademy stage notes / tips to readable PT-BR while keeping champion names intact.
  let s0 = raw.strip()
  if s0.len == 0:
    return "-"
  var s = s0
  const reps = [
    ("Open with any upgraded AP opener and slam items for", "Abra com qualquer abertura AP 2* e monte itens para"),
    ("Open with", "Abra com"),
    ("Level to 8 and roll for", "Suba para o nivel 8 e rolete por"),
    ("Level to 9 and roll for", "Suba para o nivel 9 e rolete por"),
    ("Level to 8", "Suba para o nivel 8"),
    ("Level to 9", "Suba para o nivel 9"),
    ("Once stable, push 9 for", "Apos estabilizar, suba para o 9 buscando"),
    ("Once stable", "Apos estabilizar"),
    ("Late game drop", "No fim de jogo troque"),
    ("Add more", "Adicione mais"),
    ("and frontline as you level up.", "e linha de frente conforme sobe de nivel."),
    ("frontliner", "tanque de linha de frente"),
    ("frontline", "linha de frente"),
    ("slam items for", "feche itens para"),
    ("slam flexibly and sell them later.", "feche itens flexiveis e venda depois."),
    ("This comp doesn't need any 1 or 2 costs end game so you can", "Esta comp nao precisa de custos 1 ou 2 no fim de jogo;"),
    ("so it's okay to drop", "entao vale trocar"),
    ("Make sure to hold", "Garanta segurar"),
    ("before your rolldown.", "antes do seu rolldown."),
    ("If good", "Se vier boa sinergia de"),
    ("it may be worth fielding", "vale manter em campo"),
    ("earlier", "mais cedo"),
    ("later.", "depois."),
    ("for strong 5 costs.", "por custos 5 fortes."),
    ("Strongest board", "Tabuleiro mais forte"),
    ("Play for win streak", "Jogue por sequencia de vitorias"),
    ("Economy", "Economia"),
    ("Slow roll at level", "Faca slow roll no nivel")
  ]
  for (srcTxt, dstTxt) in reps:
    s = s.replace(srcTxt, dstTxt)
  s.splitWhitespace().join(" ")

proc ptUnitNames(units: seq[UnitRef], maxN: int): string =
  var names: seq[string] = @[]
  for i, u in units:
    if i >= maxN: break
    if u.name.len > 0: names.add(u.name)
  names.join(", ")

proc ptMainItems(comp: Comp): string =
  ## PT-BR item build for the primary carrier, falling back to the first item plan.
  var its: seq[string] = @[]
  for ip in comp.itemPriority:
    if engine.normalize(ip.holder) == engine.normalize(comp.mainChampion):
      for it in ip.items: its.add(translateItemPt(it))
      break
  if its.len == 0 and comp.itemPriority.len > 0:
    for it in comp.itemPriority[0].items: its.add(translateItemPt(it))
  its.join(" + ")

proc ptSwapText(swaps: seq[string], maxN: int = 3): string =
  var parts: seq[string] = @[]
  for i, raw in swaps:
    if i >= maxN: break
    let s = raw.strip()
    if s.len == 0: continue
    if "->" in s:
      let seg = s.split("->")
      if seg.len == 2:
        parts.add("troque " & seg[0].strip() & " por " & seg[1].strip())
    else:
      parts.add("mantenha " & s)
  parts.join("; ")

proc buildStagePlanPt*(stage: int, comp: Comp, input: PracticeInput): string =
  ## Deterministic PT-BR stage plan derived from structured comp data.
  ## Never reuses raw English stage notes, guaranteeing 100% PT-BR output.
  let main = if comp.mainChampion.len > 0: comp.mainChampion else: comp.name
  let items = ptMainItems(comp)
  let itemsClause = if items.len > 0: items else: "itens de dano"
  let early = ptUnitNames(comp.earlyUnits, 3)
  let core = ptUnitNames(comp.coreUnits, 5)
  let raw = case stage
    of 2: comp.stage2
    of 3: comp.stage3
    else: comp.stage4
  let low = raw.toLowerAscii()
  var clauses: seq[string] = @[]

  case stage
  of 2:
    if early.len > 0:
      clauses.add("Abra com " & early & ".")
    else:
      clauses.add("Abra com uma base forte de custo baixo.")
    clauses.add(fmt"Priorize {itemsClause} em {main}.")
    if "slow roll" in low:
      clauses.add("Preserve economia e faca slow roll no nivel 5-6.")
    elif "win streak" in low:
      clauses.add("Jogue por sequencia de vitorias mantendo o tabuleiro mais forte.")
    else:
      clauses.add("Mantenha pelo menos 50 de ouro enquanto sobe de nivel.")
    if comp.carousel.len > 0:
      clauses.add("No carrossel, busque " & translateItemPt(comp.carousel[0]) & ".")
  of 3:
    if core.len > 0:
      clauses.add("Estabilize no nivel 6-7 com " & core & ".")
    else:
      clauses.add("Estabilize no nivel 6-7 com a base da composicao.")
    clauses.add(fmt"Feche os itens de {main} ({itemsClause}).")
    if "level to 7" in low or "level 7" in low or "level to 6" in low:
      clauses.add("Se estiver rico, suba de nivel mais cedo para ganhar tempo.")
    if "3*" in raw or "3 star" in low:
      clauses.add("Procure os 3 estrelas dos custos baixos antes de subir.")
    clauses.add("Guarde ouro para o nivel 8 se a vida estiver saudavel.")
  else:
    var targets: seq[string] = @[]
    if main.len > 0: targets.add(main & " 2")
    for i, lu in comp.levelUpUnits:
      if i >= 2: break
      if lu.len > 0: targets.add(lu)
    if targets.len > 0:
      clauses.add("Suba para o nivel 8 e rolete por " & targets.join(", ") & ".")
    else:
      clauses.add("Suba para o nivel 8 e rolete pelas pecas principais.")
    let swapTxt = ptSwapText(comp.maxCapSwaps)
    if swapTxt.len > 0:
      clauses.add("No fim de jogo, " & swapTxt & ".")
    let flex = ptUnitNames(comp.optionalUnits, 3)
    if flex.len > 0:
      clauses.add("Alternativas de fim de jogo: " & flex & ".")
    clauses.add("Se estabilizar, pressione para o nivel 9 buscando custos 5.")
  clauses.join(" ")

proc buildTipPt*(comp: Comp): string =
  ## Deterministic PT-BR tip: carrier, items, anomaly highlight and augment priority.
  let main = if comp.mainChampion.len > 0: comp.mainChampion else: comp.name
  let items = ptMainItems(comp)
  result = fmt"Carregador principal: {main}"
  if items.len > 0:
    result.add(" com " & items)
  result.add(".")
  if comp.anomaliedChampions.len > 0:
    result.add(" Destaque: " & comp.anomaliedChampions.join(", ") & ".")
  if comp.augmentPriority.len > 0:
    var prios: seq[string] = @[]
    for ap in comp.augmentPriority:
      prios.add(translateAugmentPrioPt(ap))
    result.add(" Prioridade de aprimoramentos: " & prios.join(" > ") & ".")

proc compKey(c: Comp): string =
  if c.slug.len > 0: engine.normalize(c.slug) else: engine.normalize(c.name)

proc buildOrderedCompCatalog*(dataset: Dataset, res: PracticeResult): seq[Comp] =
  ## Orders catalog starting with ranked best-fit candidates, followed by all remaining dataset comps.
  var seen = initHashSet[string]()
  var byKey = initTable[string, Comp]()
  for c in dataset.comps:
    let k = compKey(c)
    if k.len > 0 and not byKey.hasKey(k):
      byKey[k] = c

  for cand in res.candidates:
    let kCand = if cand.slug.len > 0: engine.normalize(cand.slug) else: engine.normalize(cand.comp)
    if byKey.hasKey(kCand) and not seen.contains(kCand):
      result.add(byKey[kCand])
      seen.incl(kCand)

  for c in dataset.comps:
    let k = compKey(c)
    if k.len > 0 and not seen.contains(k):
      result.add(c)
      seen.incl(k)

proc buildAugmentOrderedCatalog*(dataset: Dataset, res: PracticeResult, augSug: AugmentSuggestionResult): seq[Comp] =
  ## Orders catalog by active-augment recommendation first, then deterministic fit + remaining comps.
  var seen = initHashSet[string]()
  var byKey = initTable[string, Comp]()
  for c in dataset.comps:
    let k = compKey(c)
    if k.len > 0 and not byKey.hasKey(k):
      byKey[k] = c

  for cs in augSug.compSuggestions:
    let kCand = if cs.slug.len > 0: engine.normalize(cs.slug) else: engine.normalize(cs.comp)
    if byKey.hasKey(kCand) and not seen.contains(kCand):
      result.add(byKey[kCand])
      seen.incl(kCand)

  for c in buildOrderedCompCatalog(dataset, res):
    let k = compKey(c)
    if k.len > 0 and not seen.contains(k):
      result.add(c)
      seen.incl(k)

proc findCompByQuery*(dataset: Dataset, query: string): tuple[found: bool, comp: Comp] =
  ## Fail-closed comp lookup by slug or name.
  let q = engine.normalize(query)
  if q.len == 0:
    return (false, Comp())
  for c in dataset.comps:
    if engine.normalize(c.slug) == q or engine.normalize(c.name) == q:
      return (true, c)
  for c in dataset.comps:
    if q in engine.normalize(c.slug) or q in engine.normalize(c.name):
      return (true, c)
  (false, Comp())

proc buildTeamAdaptPrompt*(input: PracticeInput, guide: TeamGuide, mbvmHint: string = ""): string =
  ## Compact English prompt strictly budgeted for MAX_CONTEXT = 512 on RX 6600.
  var ownedStr = ""
  for idx, u in input.board:
    if idx > 0: ownedStr.add(",")
    ownedStr.add(u.name)
    if idx >= 4: break
  var missStr = ""
  for idx, m in guide.missingCore:
    if idx > 0: missStr.add(",")
    missStr.add(m)
    if idx >= 3: break
  var base = fmt"TFT Set 19 | Stage {input.stage} HP:{input.hp} Gold:{input.gold} Lvl:{input.level}. Board:[{ownedStr}]. Target:{guide.compName} ({guide.playstyle}). Missing:[{missStr}]. Give 2 short sentences how to transition and itemize."
  if mbvmHint.len > 0 and base.len + 36 < 280:
    let trimmedHint = if mbvmHint.len > 48: mbvmHint[0 ..< 48] else: mbvmHint
    base.add(" Ctx:" & trimmedHint)
  if base.len > 280:
    base = base[0 ..< 280]
  base

var gDefaultPtLoc: PtBrLocalization
var gHasDefaultPtLoc = false

proc resolveTeamPtLoc(loc: PtBrLocalization): PtBrLocalization =
  if loc.augmentsPt.len > 0 or loc.traitsPt.len > 0:
    return loc
  if not gHasDefaultPtLoc:
    gDefaultPtLoc = loadPtBrLocalization("data/ptbr_ddragon.json")
    gHasDefaultPtLoc = true
  gDefaultPtLoc

proc buildDeterministicTeamAdaptationPt*(input: PracticeInput, guide: TeamGuide, mbvmTopPivot: string = ""): string =
  ## Concise PT-BR fallback transition directive tailored to player state + target comp.
  let compDisp = if guide.compNamePt.len > 0: guide.compNamePt else: guide.compName
  let styleDisp = if guide.playstylePt.len > 0: guide.playstylePt else: translatePlaystylePt(guide.playstyle)
  let missPreview =
    if guide.missingCore.len == 0: "Todas as pecas centrais encontradas!"
    else:
      let sliceEnd = min(guide.missingCore.len - 1, 3)
      "Buscar: " & guide.missingCore[0 .. sliceEnd].join(", ")
  var carryTip = "fechar itens do carregador principal"
  if guide.carryItems.len > 0:
    let c0 = guide.carryItems[0]
    let its = c0.itemsPt.join(" + ")
    carryTip = fmt"priorizar {its} em {c0.holder}"
  let econAdvice =
    if guide.playstyle.toLowerAscii().contains("reroll"):
      fmt"estilo {styleDisp}: preserve economia e rolete no nivel ideal da comp."
    elif input.gold >= 40:
      fmt"com {input.gold} de ouro no estagio {input.stage}, suba de nivel e estabilize."
    else:
      fmt"recupere economia no estagio {input.stage} antes de roletar forte."
  var line = fmt"Para {compDisp}: voce tem {guide.ownedCoreCount}/{guide.totalCoreCount} pecas ({missPreview}). Foque em {carryTip}; {econAdvice}"
  if mbvmTopPivot.len > 0 and engine.normalize(mbvmTopPivot) != engine.normalize(guide.compName):
    let loc = resolveTeamPtLoc(PtBrLocalization())
    let pivotDisp = translateCompNamePt(mbvmTopPivot, loc.traitsEn, loc.traitsPt)
    line.add(fmt" Pivote alternativo MBVM: {pivotDisp}.")
  line

proc buildAugmentCategoryCuesPt(categories: openArray[string], guide: TeamGuide): string =
  ## Shared concise PT-BR tactical cues per augment category so tips never overflow the card.
  let mainCarry =
    if guide.carryItems.len > 0: guide.carryItems[0].holder
    elif guide.mainChampion.len > 0: guide.mainChampion
    else: "carregador principal"
  let carryItemsStr =
    if guide.carryItems.len > 0 and guide.carryItems[0].itemsPt.len > 0:
      guide.carryItems[0].itemsPt[0 .. min(1, guide.carryItems[0].itemsPt.len - 1)].join(" + ")
    else:
      "itens centrais"
  let flexUnit = if guide.optionalUnits.len > 0: guide.optionalUnits[0] else: "peca flexivel"
  var cues: seq[string] = @[]
  for cat in categories:
    case cat
    of "ECON":
      cues.add("Economia: use o ouro/XP extra para subir de nivel antes.")
    of "ITEMS":
      cues.add(fmt"Itens: feche {carryItemsStr} em {mainCarry}.")
    of "EMBLEM":
      cues.add(fmt"Emblema: encaixe {flexUnit} no tabuleiro 4x7.")
    of "COMBAT":
      cues.add(fmt"Combate: jogue por vitorias e proteja {mainCarry}.")
    else:
      discard
    if cues.len >= 2: break
  cues.join(" ")

proc defaultAugmentTipsForGuide(dataset: Dataset, input: PracticeInput, guide: TeamGuide, loc: PtBrLocalization): tuple[banner, tips: string] =
  let compDisp = if guide.compNamePt.len > 0: guide.compNamePt else: guide.compName
  let augList = if guide.augmentsPt.len > 0: guide.augmentsPt else: guide.augments
  if input.selectedAugments.len == 0:
    let idealTxt =
      if augList.len > 0: augList[0 .. min(2, augList.len - 1)].join(", ")
      else: "Economia ou Combate"
    let prioStr =
      if guide.augmentPriorityPt.len > 0: guide.augmentPriorityPt.join(" > ")
      else: "ITENS > COMBATE"
    var boardNames: seq[string] = @[]
    for u in input.board:
      if u.name.len > 0 and not (u.name in boardNames):
        boardNames.add(u.name)
      if boardNames.len >= 3: break
    let banner = "PECAS/APRIMORAMENTOS: nenhum aprimoramento ativo - clique aqui ou aperte [F5]"
    var tips =
      if boardNames.len > 0:
        let bJoined = boardNames.join(", ")
        fmt"Suas pecas ({bJoined}) encaixam {guide.ownedCoreCount}/{guide.totalCoreCount} em {compDisp}. Busque {idealTxt} ({prioStr})."
      else:
        fmt"Sem aprimoramentos ativos. Para {compDisp}, busque {idealTxt} ({prioStr})."
    if guide.missingCore.len > 0 and tips.len < 190:
      tips.add(fmt" Buscar: {guide.missingCore[0]}.")
    return (banner, tips)

  var cats: seq[string] = @[]
  var augsPt: seq[string] = @[]
  for ag in input.selectedAugments:
    augsPt.add(translateAugmentPt(loc, dataset, ag))
    for c in inferAugCategoryTags(ag, ag):
      if not (c in cats): cats.add(c)
  let cues = buildAugmentCategoryCuesPt(cats, guide)
  let banner = "APRIMORAMENTOS: " & augsPt.join(" + ") & " (clique p/ editar - F5)"
  let augJoined = augsPt.join(", ")
  var tips = fmt"Ativos para {compDisp}: {augJoined}."
  if cues.len > 0:
    tips.add(" " & cues)
  (banner, tips)

proc buildAugmentDrivenTipsPt*(dataset: Dataset, eng: SlicerEngine, hdcIdx: TftHdcIndex,
                               input: PracticeInput, guide: TeamGuide, mbvmTopPivot: string = "",
                               histBonus: Table[string, float64] = initTable[string, float64](),
                               loc: PtBrLocalization = PtBrLocalization()): tuple[
                                 activeBannerPt, tipsPt: string, compOrderSlugs: seq[string],
                                 matchedCount: int, categoriesPt: seq[string], sug: AugmentSuggestionResult] =
  ## Builds personalized PT-BR tactical tips & reordered comp slugs from active augments via MBVM-DB.
  let effLoc = resolveTeamPtLoc(loc)
  if input.selectedAugments.len == 0 or dataset.comps.len == 0:
    let defPair = defaultAugmentTipsForGuide(dataset, input, guide, effLoc)
    return (defPair.banner, defPair.tips, @[], 0, @[], AugmentSuggestionResult())

  let sug = suggestByAugments(dataset, eng, hdcIdx, input, input.selectedAugments, input.stage, 5, histBonus)
  var compOrderSlugs: seq[string] = @[]
  for cs in sug.compSuggestions:
    compOrderSlugs.add(cs.slug)

  var rawCats: seq[string] = @[]
  var categoriesPt: seq[string] = @[]
  var badges: seq[string] = @[]
  let normGuideComp = engine.normalize(guide.compName)
  let guideDisp = if guide.compNamePt.len > 0: guide.compNamePt else: translateCompNamePt(guide.compName, effLoc.traitsEn, effLoc.traitsPt)
  var matchedCount = 0

  for ev in sug.augmentRanking:
    let augPt = translateAugmentPt(effLoc, dataset, ev.matchedName)
    badges.add(fmt"{augPt} [{ev.tier}]")
    for mc in ev.matchingComps:
      if engine.normalize(mc) == normGuideComp:
        inc matchedCount
        break
    for cat in inferAugCategoryTags(ev.matchedName, ev.query):
      if not (cat in rawCats):
        rawCats.add(cat)
        categoriesPt.add(translateAugmentPrioPt(cat))

  if matchedCount == 0:
    for cs in sug.compSuggestions:
      if engine.normalize(cs.comp) == normGuideComp or engine.normalize(cs.slug) == engine.normalize(guide.slug):
        matchedCount = max(cs.matchedAugments.len, cs.matchedAugTypes.len)
        break

  let topCompRaw = if sug.compSuggestions.len > 0: sug.compSuggestions[0].comp else: guide.compName
  let topCompDisp = translateCompNamePt(topCompRaw, effLoc.traitsEn, effLoc.traitsPt)
  let badgesJoined = badges.join(" | ")
  let activeBanner =
    fmt"APRIMORAMENTOS: {badgesJoined} -> Topo: {topCompDisp} (clique p/ editar - F5)"

  var tips =
    if matchedCount > 0:
      fmt"Boa sinergia com {guideDisp} ({matchedCount} encaixe(s))."
    elif sug.compSuggestions.len > 0 and engine.normalize(topCompRaw) != normGuideComp:
      fmt"Seus aprimoramentos favorecem {topCompDisp} (clique na Aba 1 para pivotar)."
    else:
      fmt"Para {guideDisp}: adapte economia e itens aos aprimoramentos ativos."

  let cues = buildAugmentCategoryCuesPt(rawCats, guide)
  if cues.len > 0:
    tips.add(" " & cues)
  elif mbvmTopPivot.len > 0 and engine.normalize(mbvmTopPivot) != normGuideComp:
    let pivotDisp = translateCompNamePt(mbvmTopPivot, effLoc.traitsEn, effLoc.traitsPt)
    tips.add(fmt" Pivote alternativo MBVM: {pivotDisp}.")

  if tips.len < 200:
    if guide.missingCore.len > 0:
      tips.add(fmt" Mesa {guide.ownedCoreCount}/{guide.totalCoreCount} pecas (buscar {guide.missingCore[0]}).")
    elif guide.totalCoreCount > 0:
      tips.add(fmt" Mesa {guide.ownedCoreCount}/{guide.totalCoreCount} pecas centrais.")

  (activeBanner, tips, compOrderSlugs, matchedCount, categoriesPt, sug)

proc collectOwnedSet(input: PracticeInput): HashSet[string] =
  result = initHashSet[string]()
  for u in input.board:
    let k = engine.normalize(u.name)
    if k.len > 0: result.incl(k)
  for u in input.bench:
    let k = engine.normalize(u.name)
    if k.len > 0: result.incl(k)
  for u in input.shop:
    discard u # only board/bench count as owned

proc buildTeamGuide*(dataset: Dataset, input: PracticeInput, res: PracticeResult, comp: Comp,
                     rankIdx, totalComps: int, aiAdaptation: string = "",
                     loc: PtBrLocalization = PtBrLocalization()): TeamGuide =
  ## Builds complete 4x7 board layout + PT-BR build guide from dataset comp and current player state.
  let effLoc = resolveTeamPtLoc(loc)
  result.metaTitle = comp.metaTitle
  result.mainChampion = comp.mainChampion
  result.compName = comp.name
  result.compNamePt = translateCompNamePt(comp.name, effLoc.traitsEn, effLoc.traitsPt)
  result.slug = comp.slug
  result.tier = comp.tier
  result.playstyle = comp.playstyle
  result.playstylePt = translatePlaystylePt(comp.playstyle)
  result.difficulty = comp.difficulty
  result.patch = if comp.patch.len > 0: comp.patch else: dataset.patch
  result.setNumber = if comp.setNumber > 0: comp.setNumber else: dataset.setNumber
  result.compRankIndex = rankIdx
  result.totalComps = max(1, totalComps)

  result.fitLabelPt = "Opcao do Meta"
  for c in res.candidates:
    if engine.normalize(c.slug) == engine.normalize(comp.slug) or engine.normalize(c.comp) == engine.normalize(comp.name):
      result.fitLabelPt = translateFitPt(c.fit)
      break

  for i in 0 ..< 28:
    result.grid[i] = BoardSlot(
      row: i div 7,
      col: i mod 7,
      boardIndex: i,
      occupied: false,
      stars: 0'u8,
      cost: 0,
      itemsPt: @[],
      owned: false
    )

  let ownedSet = collectOwnedSet(input)
  let sourceUnits = if comp.positioning.len > 0: comp.positioning else: comp.coreUnits

  for u in sourceUnits:
    var targetIdx = -1
    if u.hasBoardIndex and u.boardIndex >= 0 and u.boardIndex < 28 and not result.grid[u.boardIndex].occupied:
      targetIdx = u.boardIndex
    else:
      for idx in 0 ..< 28:
        if not result.grid[idx].occupied:
          targetIdx = idx
          break
    if targetIdx >= 0:
      var itemsTranslated: seq[string] = @[]
      for it in u.items:
        itemsTranslated.add(translateItemPt(it))
      let isOwned = ownedSet.contains(engine.normalize(u.name))
      result.grid[targetIdx] = BoardSlot(
        row: targetIdx div 7,
        col: targetIdx mod 7,
        boardIndex: targetIdx,
        occupied: true,
        name: u.name,
        stars: if u.stars > 0'u8: u.stars else: 1'u8,
        cost: unitCost(u.name),
        itemsPt: itemsTranslated,
        owned: isOwned
      )
      inc result.occupiedCount

  let coreSource = if comp.coreUnits.len > 0: comp.coreUnits else: sourceUnits
  result.totalCoreCount = coreSource.len
  for u in coreSource:
    if ownedSet.contains(engine.normalize(u.name)):
      inc result.ownedCoreCount
    else:
      result.missingCore.add(u.name)

  for ip in comp.itemPriority:
    var itsPt: seq[string] = @[]
    for it in ip.items:
      itsPt.add(translateItemPt(it))
    result.carryItems.add(CarryItems(
      holder: ip.holder,
      cost: unitCost(ip.holder),
      itemsPt: itsPt
    ))

  if result.carryItems.len == 0:
    for u in sourceUnits:
      if u.items.len > 0:
        var itsPt: seq[string] = @[]
        for it in u.items: itsPt.add(translateItemPt(it))
        result.carryItems.add(CarryItems(holder: u.name, cost: unitCost(u.name), itemsPt: itsPt))

  for eu in comp.earlyUnits:
    if eu.items.len > 0:
      var itsPt: seq[string] = @[]
      for it in eu.items: itsPt.add(translateItemPt(it))
      let itsJoined = itsPt.join(", ")
      result.earlyUnits.add(fmt"{eu.name} ({itsJoined})")
    else:
      result.earlyUnits.add(eu.name)

  for ou in comp.optionalUnits:
    result.optionalUnits.add(ou.name)
  result.levelUpUnits = comp.levelUpUnits
  result.maxCapSwaps = comp.maxCapSwaps
  for car in comp.carousel:
    result.carouselPt.add(translateItemPt(car))
  result.anomaliedChampions = comp.anomaliedChampions

  result.augments = comp.augments
  for ag in comp.augments:
    result.augmentsPt.add(translateAugmentPt(effLoc, dataset, ag))
  for ap in comp.augmentPriority:
    result.augmentPriorityPt.add(translateAugmentPrioPt(ap))

  result.stage2Pt = buildStagePlanPt(2, comp, input)
  result.stage3Pt = buildStagePlanPt(3, comp, input)
  result.stage4Pt = buildStagePlanPt(4, comp, input)
  result.tipPt = buildTipPt(comp)

  result.aiAdaptation =
    if aiAdaptation.strip().len > 0: aiAdaptation.strip()
    else: buildDeterministicTeamAdaptationPt(input, result)
  let augDef = defaultAugmentTipsForGuide(dataset, input, result, effLoc)
  result.activeAugmentsBannerPt = augDef.banner
  result.augmentTipsPt = augDef.tips
  result.stageTimersPt = computeStageTimersPt(input.stage).summaryPt
  result.flexSolverPt = solveBestFlexAdditions(dataset, input, 3).summaryPt

proc applyAugmentTipsToGuide*(guide: var TeamGuide, dataset: Dataset, eng: SlicerEngine, hdcIdx: TftHdcIndex,
                              input: PracticeInput, mbvmTopPivot: string = "",
                              histBonus: Table[string, float64] = initTable[string, float64](),
                              loc: PtBrLocalization = PtBrLocalization()): AugmentSuggestionResult =
  ## Populates activeAugmentsBannerPt and augmentTipsPt via MBVM-DB CSR+HDC engine.
  let res = buildAugmentDrivenTipsPt(dataset, eng, hdcIdx, input, guide, mbvmTopPivot, histBonus, loc)
  guide.activeAugmentsBannerPt = res.activeBannerPt
  guide.augmentTipsPt = res.tipsPt
  res.sug

proc teamGuideToJson*(g: TeamGuide): JsonNode =
  var gridArr = newJArray()
  for s in g.grid:
    gridArr.add(%*{
      "row": s.row,
      "col": s.col,
      "board_index": s.boardIndex,
      "occupied": s.occupied,
      "name": s.name,
      "stars": int(s.stars),
      "cost": s.cost,
      "items_pt": s.itemsPt,
      "owned": s.owned
    })
  var carriesArr = newJArray()
  for c in g.carryItems:
    carriesArr.add(%*{
      "holder": c.holder,
      "cost": c.cost,
      "items_pt": c.itemsPt
    })
  %*{
    "comp_name": g.compName,
    "comp_name_pt": g.compNamePt,
    "meta_title": g.metaTitle,
    "main_champion": g.mainChampion,
    "slug": g.slug,
    "tier": g.tier,
    "playstyle": g.playstyle,
    "playstyle_pt": g.playstylePt,
    "difficulty": g.difficulty,
    "set_number": g.setNumber,
    "patch": g.patch,
    "comp_rank_index": g.compRankIndex,
    "total_comps": g.totalComps,
    "fit_label_pt": g.fitLabelPt,
    "occupied_count": g.occupiedCount,
    "grid": gridArr,
    "early_units": g.earlyUnits,
    "optional_units": g.optionalUnits,
    "level_up_units": g.levelUpUnits,
    "max_cap_swaps": g.maxCapSwaps,
    "carousel_pt": g.carouselPt,
    "anomalied_champions": g.anomaliedChampions,
    "carry_items": carriesArr,
    "augments": g.augments,
    "augments_pt": g.augmentsPt,
    "augment_priority": g.augmentPriorityPt,
    "stage_2": g.stage2Pt,
    "stage_3": g.stage3Pt,
    "stage_4": g.stage4Pt,
    "tip": g.tipPt,
    "owned_core_count": g.ownedCoreCount,
    "total_core_count": g.totalCoreCount,
    "missing_core": g.missingCore,
    "ai_adaptation": g.aiAdaptation,
    "active_augments_banner_pt": g.activeAugmentsBannerPt,
    "augment_tips_pt": g.augmentTipsPt,
    "stage_timers_pt": g.stageTimersPt,
    "flex_solver_pt": g.flexSolverPt
  }

proc formatTeamGuideCli*(g: TeamGuide): string =
  let compDisp = if g.compNamePt.len > 0: g.compNamePt else: g.compName
  let styleDisp = if g.playstylePt.len > 0: g.playstylePt else: g.playstyle
  var lines: seq[string] = @[]
  lines.add("================================================================================")
  lines.add(fmt" EQUIPE TFT Set {g.setNumber} ({g.patch}) | {compDisp} [Tier {g.tier} | {styleDisp} | {g.compRankIndex + 1}/{g.totalComps}]")
  lines.add(fmt" Encaixe: {g.fitLabelPt} | Sua mesa: {g.ownedCoreCount}/{g.totalCoreCount} pecas centrais")
  lines.add("================================================================================")
  lines.add(" TABULEIRO 4x7 (L1 frente -> L4 fundo):")
  for r in 0 ..< 4:
    var rowCells: seq[string] = @[]
    if r == 1 or r == 3:
      rowCells.add("  ")
    for c in 0 ..< 7:
      let sl = g.grid[r * 7 + c]
      if sl.occupied:
        let okTag = if sl.owned: "*" else: ""
        rowCells.add(fmt"[{sl.name}{okTag} {sl.stars}*]")
      else:
        rowCells.add("[   .   ]")
    lines.add(fmt"  L{r + 1}: " & rowCells.join(" "))
  lines.add("")
  lines.add(" ITENS POR CAMPEAO:")
  for ci in g.carryItems:
    let itemStr = ci.itemsPt.join(", ")
    lines.add(fmt"  - {ci.holder}: {itemStr}")
  lines.add("")
  let earlyStr = g.earlyUnits.join(", ")
  let flexStr = g.optionalUnits.join(", ")
  let augList = if g.augmentsPt.len > 0: g.augmentsPt else: g.augments
  let augStr = if augList.len > 0: augList[0 .. min(4, augList.len - 1)].join(", ") else: "-"
  let prioStr = g.augmentPriorityPt.join(" > ")
  let carStr = if g.carouselPt.len > 0: g.carouselPt.join(" > ") else: "-"
  let swapStr = if g.maxCapSwaps.len > 0: g.maxCapSwaps.join(" | ") elif g.levelUpUnits.len > 0: g.levelUpUnits.join(", ") else: "-"
  let anomStr = if g.anomaliedChampions.len > 0: g.anomaliedChampions.join(", ") else: "-"
  lines.add(" EARLY GAME:    " & earlyStr)
  lines.add(" FLEX / NV. 9:  " & flexStr)
  lines.add(" CARROSSEL:     " & carStr)
  lines.add(" TROCAS NV. 9:  " & swapStr)
  lines.add(" DESTAQUE:      " & anomStr)
  lines.add(fmt" APRIMORAMENTOS ({prioStr}): {augStr}")
  lines.add("")
  lines.add(" PLANO DE JOGO:")
  lines.add("  - Estagio 2: " & g.stage2Pt)
  lines.add("  - Estagio 3: " & g.stage3Pt)
  lines.add("  - Estagio 4: " & g.stage4Pt)
  lines.add("  - Dica:      " & g.tipPt)
  lines.add("")
  lines.add(" " & g.activeAugmentsBannerPt)
  lines.add(" TIMERS:                 " & g.stageTimersPt)
  lines.add(" SOLVER FLEX:            " & g.flexSolverPt)
  lines.add(" DICAS POR APRIMORAMENTOS: " & g.augmentTipsPt)
  lines.add(" ADAPTACAO IA (RX 6600): " & g.aiAdaptation)
  lines.add("================================================================================")
  lines.join("\n")
