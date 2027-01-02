## Black-box tests: level/HP OCR parsers, shop slot mapping, card geometry/verdicts.
## Compile for Windows and run under Wine; prints PASS/FAIL per case and totals.
import std/[strformat, strutils]
import ../src/screen_reader
import ../src/overlay_win32
import ../src/models
import ../src/engine

var total = 0
var passed = 0
proc check(name: string, cond: bool) =
  inc total
  if cond:
    inc passed
    echo "PASS ", name
  else:
    echo "FAIL ", name

# --- Level parser ---
check("level Nv.3", parseLevelFromOcr("Nv.3") == (true, 3))
check("level Nv. 8", parseLevelFromOcr("Nv. 8") == (true, 8))
check("level Nivel 5 acento", parseLevelFromOcr("Nível 5") == (true, 5))
check("level NIVEL 10 acento caixa alta", parseLevelFromOcr("NÍVEL 10") == (true, 10))
check("level Lvl 7", parseLevelFromOcr("Lvl 7") == (true, 7))
check("level Nv. 8 2/10 xp depois", parseLevelFromOcr("Nv. 8 2/10") == (true, 8))
check("level linha mesclada odds+xp", parseLevelFromOcr("3 0/6 75% 25% 0% 0% 0%") == (true, 3))
check("level numero solto", parseLevelFromOcr("6") == (true, 6))
check("level rejeita so xp", not parseLevelFromOcr("0/6").ok)
check("level rejeita so odds", not parseLevelFromOcr("75% 25% 0% 0% 0%").ok)
check("level rejeita Nv sem digito so xp", not parseLevelFromOcr("Nv. 2/10").ok)
check("level rejeita botao comprar", not parseLevelFromOcr("Comprar EXP 4").ok)
check("level rejeita botao atualizar", not parseLevelFromOcr("Atualizar 2").ok)
check("level rejeita 11", not parseLevelFromOcr("Nv. 11").ok)
check("level rejeita 0", not parseLevelFromOcr("Nv. 0").ok)
check("level rejeita vazio", not parseLevelFromOcr("").ok)
check("level rejeita dois numeros soltos", not parseLevelFromOcr("3 5").ok)

# --- HP parser (strict fallback) ---
check("hp 82 puro", parseHpFromOcr("82") == (true, 82))
check("hp 100 puro", parseHpFromOcr("100") == (true, 100))
check("hp 10 puro", parseHpFromOcr("10") == (true, 10))
check("hp espacos", parseHpFromOcr("  45 ") == (true, 45))
check("hp rejeita digito unico", not parseHpFromOcr("7").ok)
check("hp rejeita dano 412", not parseHpFromOcr("412").ok)
check("hp rejeita dano 260", not parseHpFromOcr("260").ok)
check("hp rejeita rotulo", not parseHpFromOcr("HP 82").ok)
check("hp rejeita nome+hp", not parseHpFromOcr("Roberto 82").ok)
check("hp rejeita fracao", not parseHpFromOcr("82/100").ok)
check("hp rejeita vazio", not parseHpFromOcr("").ok)

# --- HP median-height pick ---
let hpLines = @[
  OcrLine(text: "100", h: 30.0),   # tallest (own badge / other player)
  OcrLine(text: "82", h: 18.0),
  OcrLine(text: "64", h: 19.0),
  OcrLine(text: "45", h: 17.0),
  OcrLine(text: "412", h: 22.0),   # damage, rejected by parser
  OcrLine(text: "3", h: 12.0),     # badge digit, rejected
  OcrLine(text: "SOGU", h: 18.0),
]
check("hp mediana nao pega mais alta", pickHpFromOcrLines(hpLines) == (true, 82))
check("hp mediana sem candidatos", not pickHpFromOcrLines(@[OcrLine(text: "412", h: 20.0)]).ok)
check("hp mediana candidato unico", pickHpFromOcrLines(@[OcrLine(text: "57", h: 15.0)]) == (true, 57))

# --- Regression: stage/gold/shop compact ---
check("stage 2-1", parseStageFromOcr("2-1") == (true, "2-1"))
check("gold 50", parseGoldFromOcr("50") == (true, 50))
check("gold rejeita stage", not parseGoldFromOcr("2-1").ok)

# --- Level region calibration ---
let regs720 = computeHudRegions(1280, 720)
let lvlReg = regs720[2]
check("regiao nivel cobre Nv.3 x", lvlReg.x <= int32(0.145 * 1280) and lvlReg.x + lvlReg.w >= int32(0.172 * 1280))
check("regiao nivel exclui XP x0.215", lvlReg.x + lvlReg.w < int32(0.215 * 1280))
check("regiao nivel cobre y0.815", lvlReg.y <= int32(0.815 * 720) and lvlReg.y + lvlReg.h >= int32(0.815 * 720))
let regs1080 = computeHudRegions(1920, 1080)
check("regiao nivel 1080p exclui XP", regs1080[2].x + regs1080[2].w < int32(0.215 * 1920))

# --- Shop card geometry ---
let c0 = shopCardRect(1280, 720, 0)
check("carta0 x0.250 y0.860", c0.left == 320 and c0.top == 619)
check("carta0 largura ~0.098", abs((c0.right - c0.left) - 125) <= 1)
let c4 = shopCardRect(1280, 720, 4)
check("carta4 x0.670", c4.left == 857)
check("carta passo 0.105", abs((shopCardRect(1280, 720, 1).left - c0.left) - 134) <= 1)
check("carta clamp idx", shopCardRect(1280, 720, 9) == c4)
check("slot frac nome carta0", shopSlotIndexForClientXFrac(0.255) == 0)
check("slot frac nome carta4", shopSlotIndexForClientXFrac(0.675) == 4)
check("slot frac fora esquerda", shopSlotIndexForClientXFrac(0.100) == -1)
check("slot frac fora direita", shopSlotIndexForClientXFrac(0.900) == -1)

# --- Shop slots from OCR words (empty cards stay empty) ---
proc wordAt(name: string, clientXFrac: float): OcrLine =
  OcrLine(text: name, x: shopCompositeXForClientXFrac(clientXFrac, 1280, 720), y: 600.0, w: 60.0, h: 20.0)
let known = @["Camille", "Yunara", "Olaf", "Miss Fortune", "Sett"]
let shopLine = OcrLine(text: "Camille Yunara Yunara", x: 0.0, y: 600.0, w: 900.0, h: 20.0,
                       words: @[wordAt("Camille", 0.255), wordAt("Yunara", 0.360), wordAt("Yunara", 0.675)])
let slots = parseShopSlotsFromOcrLines(@[shopLine], known, 1280, 720)
check("slots vazios preservados", slots == ["Camille", "Yunara", "", "", "Yunara"])
let pairLine = OcrLine(text: "Miss Fortune", x: 0.0, y: 600.0, w: 200.0, h: 20.0,
                       words: @[wordAt("Miss", 0.465), wordAt("Fortune", 0.495)])
let pairSlots = parseShopSlotsFromOcrLines(@[pairLine], known, 1280, 720)
check("slots nome composto carta2", pairSlots[2] == "Miss Fortune")
let legacyLine = OcrLine(text: "Camille Olaf", x: 10.0, y: 600.0, w: 300.0, h: 20.0)
let legacySlots = parseShopSlotsFromOcrLines(@[legacyLine], known, 1280, 720)
check("slots fallback legado sequencial", legacySlots[0] == "Camille" and legacySlots[1] == "Olaf")

# --- Composite parse end-to-end (synthetic lines, band 140) ---
let compLines = @[
  OcrLine(text: "2-1", y: 10.0, h: 24.0),
  OcrLine(text: "50", y: 150.0, h: 24.0),
  OcrLine(text: "Nv.3", y: 290.0, h: 24.0),
  OcrLine(text: "100", y: 430.0, h: 30.0),
  OcrLine(text: "82", y: 455.0, h: 18.0),
  OcrLine(text: "64", y: 480.0, h: 17.0),
  OcrLine(text: "45", y: 505.0, h: 19.0),
  shopLine,
]
var shopLineBand = shopLine
shopLineBand.y = 570.0
let reading = parseCompositeOcr(compLines[0 .. 6] & @[shopLineBand], BandH, known, 1280, 720)
check("composite stage", reading.hasStage and reading.stage == "2-1")
check("composite gold", reading.hasGold and reading.gold == 50)
check("composite nivel", reading.hasLevel and reading.level == 3)
check("composite hp mediana", reading.hasHp and reading.hp == 82)
check("composite slots", reading.hasShopSlots and reading.shopSlots == ["Camille", "Yunara", "", "", "Yunara"])

# --- Verdict alignment + labels ---
let decisions = @[
  ChoiceDecision(name: "Camille", verdict: "BUY", reason: ""),
  ChoiceDecision(name: "Yunara", verdict: "SKIP", reason: ""),
  ChoiceDecision(name: "Yunara", verdict: "OPTIONAL", reason: ""),
]
let verdicts = shopSlotVerdicts(slots, decisions)
check("vereditos alinhados aos slots", verdicts == ["BUY", "SKIP", "", "", "OPTIONAL"])
check("label comprar", shopMarkLabel("BUY") == "COMPRAR")
check("label segurar", shopMarkLabel("OPTIONAL") == "SEGURAR")
check("label pular sem marca", shopMarkLabel("SKIP") == "" and shopMarkLabel("") == "")

# --- Stale marks: fresh reading replaces, failure clears, empty never marked ---
let oldSlots = ["Qiyana", "Gragas", "Yunara", "", "Sett"]
let freshSlots = ["", "Ziggs", "Draven", "Lillia", "Nasus"]
let appliedFresh = applyShopReading(true, true, freshSlots)
check("leitura nova substitui slots velhos", appliedFresh.hasSlots and appliedFresh.slots == freshSlots)
let freshDecisions = @[
  ChoiceDecision(name: "Ziggs", verdict: "SKIP", reason: ""),
  ChoiceDecision(name: "Draven", verdict: "BUY", reason: ""),
  ChoiceDecision(name: "Lillia", verdict: "OPTIONAL", reason: ""),
  ChoiceDecision(name: "Nasus", verdict: "SKIP", reason: ""),
]
let freshVerdicts = shopSlotVerdicts(appliedFresh.slots, freshDecisions)
check("slot vazio novo sem marca", freshVerdicts[0] == "" and shopMarkLabel(freshVerdicts[0]) == "")
check("marcas novas nos slots certos", freshVerdicts == ["", "SKIP", "BUY", "OPTIONAL", "SKIP"])
let appliedFail = applyShopReading(false, true, oldSlots)
check("falha de leitura limpa slots", not appliedFail.hasSlots and appliedFail.slots == ["", "", "", "", ""])
check("falha de leitura sem nenhuma marca",
  shopSlotVerdicts(appliedFail.slots, freshDecisions) == ["", "", "", "", ""])
let appliedNoShop = applyShopReading(true, false, oldSlots)
check("loja ausente limpa slots", not appliedNoShop.hasSlots and appliedNoShop.slots == ["", "", "", "", ""])
let appliedEmptyShop = applyShopReading(true, true, ["", "", "", "", ""])
check("loja toda vazia sem marca",
  shopSlotVerdicts(appliedEmptyShop.slots, freshDecisions) == ["", "", "", "", ""])

# --- Auto-rescan decision (pure) ---
check("autoscan intervalo padrao 4s", AutoShopRescanIntervalMs == 4000)
check("autoscan dispara apos intervalo", shouldAutoRescanShop(true, true, false, false, false, 4000))
check("autoscan dispara bem depois", shouldAutoRescanShop(true, true, false, false, false, 60000))
check("autoscan espera intervalo", not shouldAutoRescanShop(true, true, false, false, false, 3999))
check("autoscan espera logo apos scan", not shouldAutoRescanShop(true, true, false, false, false, 0))
check("autoscan pausa sem foco TFT", not shouldAutoRescanShop(false, true, false, false, false, 60000))
check("autoscan pausa HUD oculto F10", not shouldAutoRescanShop(true, false, false, false, false, 60000))
check("autoscan le mesmo aguardando augment", shouldAutoRescanShop(true, true, true, false, false, 60000))
check("autoscan pausa augment oferecido", not shouldAutoRescanShop(true, true, false, true, false, 60000))
check("autoscan nao enfileira scan", not shouldAutoRescanShop(true, true, false, false, true, 60000))
check("autoscan intervalo customizado", shouldAutoRescanShop(true, true, false, false, false, 3000, 3000) and
  not shouldAutoRescanShop(true, true, false, false, false, 2999, 3000))

# --- Augment poll decision (pure): only while cards are offered ---
# Outside the offered cards the 4s rescan already reads the cards, so the
# poll must stay off (waiting for 2-1 included); with cards offered the
# rescan pauses and the poll is the only reader, every 2nd tick.
check("poll augment ofertado dispara tick par", shouldAutoPollAugments(true, false, true, 1, 0))
check("poll augment ofertado espera tick impar", not shouldAutoPollAugments(true, false, true, 1, 1))
check("poll augment ofertado aguardando dispara", shouldAutoPollAugments(true, true, true, 0, 2))
check("poll augment normal desligado", not shouldAutoPollAugments(true, false, false, 1, 0) and
  not shouldAutoPollAugments(true, false, false, 1, 4))
check("poll augment aguardando 2-1 desligado", not shouldAutoPollAugments(true, true, false, 0, 0) and
  not shouldAutoPollAugments(true, true, false, 0, 2))
check("poll augment 3 escolhidos desligado", not shouldAutoPollAugments(true, false, false, 3, 0))
check("poll augment sem TFT desligado", not shouldAutoPollAugments(false, false, true, 1, 0))
check("poll augment tick invalido desligado", not shouldAutoPollAugments(true, false, true, 1, -2))

# --- Opening decision: release augment wait / initial scan (pure) ---
check("abertura estagio 1-3 mantem espera", not shouldReleaseAugmentWait("1-3", true, false))
check("abertura estagio 2-1 mantem espera", not shouldReleaseAugmentWait("2-1", true, false))
check("abertura estagio 2-2 libera espera", shouldReleaseAugmentWait("2-2", true, false))
check("abertura estagio 3-2 libera espera", shouldReleaseAugmentWait("3-2", true, false))
check("abertura estagio 4-5 libera espera", shouldReleaseAugmentWait("4-5", true, false))
check("abertura sem leitura valida mantem", not shouldReleaseAugmentWait("3-2", false, false))
check("abertura estagio vazio mantem", not shouldReleaseAugmentWait("", true, false))
check("abertura estagio invalido mantem", not shouldReleaseAugmentWait("9-9", true, false))
check("abertura augment oferecido bloqueia", not shouldReleaseAugmentWait("3-2", true, true))
check("abertura augment oferecido 2-1 bloqueia", not shouldReleaseAugmentWait("2-1", true, true))
check("parse estagio ok", parseStageOrdinal("3-2") == (true, 3, 2))
check("parse estagio lixo", not parseStageOrdinal("abc").ok)
check("scan inicial dispara com TFT na frente", shouldInitialScan(true, false, false, 0))
check("scan inicial nao repete apos feito", not shouldInitialScan(true, true, false, 0))
check("scan inicial espera foco TFT", not shouldInitialScan(false, false, false, 0))
check("scan inicial nao enfileira", not shouldInitialScan(true, false, true, 0))
check("scan inicial desiste apos tentativas", not shouldInitialScan(true, false, false, MaxInitialScanAttempts))
check("scan inicial ultima tentativa ainda vai", shouldInitialScan(true, false, false, MaxInitialScanAttempts - 1))

# --- New match reset decision (pure, fail-closed) ---
check("reset partida nova 4-1 -> 1-2 hp100 imediato",
  decideNewMatchReset("4-1", "1-2", true, 100, true, 0, false) == (true, 0))
check("regression from reused OCR never advances confirmation",
  decideNewMatchReset("4-1", "2-3", true, 64, true, 1, false, false) == (false, 1))
check("reused stage-one reading cannot trigger immediate new match",
  decideNewMatchReset("4-1", "1-2", true, 100, true, 0, false, false) == (false, 0))
check("reset regressao unica sem hp100 so arma streak",
  decideNewMatchReset("4-1", "2-3", true, 64, true, 0, false) == (false, 1))
check("reset regressao confirmada segunda leitura",
  decideNewMatchReset("4-1", "2-3", true, 64, true, 1, false) == (true, 0))
check("reset ocr errado isolado nao reseta",
  not decideNewMatchReset("3-5", "3-2", true, 80, true, 0, false).reset)
check("reset progressao normal nao reseta e limpa streak",
  decideNewMatchReset("3-2", "3-3", true, 80, true, 1, false) == (false, 0))
check("reset mesmo estagio nao reseta",
  decideNewMatchReset("4-1", "4-1", true, 100, true, 0, false) == (false, 0))
check("reset sem leitura valida mantem streak",
  decideNewMatchReset("4-1", "", false, 0, false, 1, false) == (false, 1))
check("reset estagio lido invalido mantem",
  not decideNewMatchReset("4-1", "9-9", true, 100, true, 0, false).reset)
check("reset janela reabriu com sessao avancada",
  decideNewMatchReset("4-1", "", false, 0, false, 0, true) == (true, 0))
check("reset janela reabriu no inicio nao precisa",
  not decideNewMatchReset("1-1", "", false, 0, false, 0, true).reset)
check("reset 2-3 -> 1-2 hp100 aguarda confirmacao",
  decideNewMatchReset("2-3", "1-2", true, 100, true, 0, false) == (false, 1))
check("reset 2-3 -> 1-3 confirmado reseta",
  decideNewMatchReset("2-3", "1-3", true, 100, true, 1, false) == (true, 0))

# --- Post-reset session state ---
let ctxReset = OverlayContext(
  waitingForAugments: false, hasRealAugmentInfo: true,
  liveSessionStarted: true, hasShopSlots: true,
  shopSlots: ["Qiyana", "Gragas", "", "", "Sett"],
  stageRegressionStreak: 1)
ctxReset.liveInput = freshLiveMatchInput("4-1", 57, 63, 6)
ctxReset.liveInput.selectedAugments = @["Pandora"]
ctxReset.offeredAugs.active = true
resetLiveSession(ctxReset, "teste")
check("pos-reset waiting volta true", ctxReset.waitingForAugments and not ctxReset.hasRealAugmentInfo)
check("pos-reset input fresco", ctxReset.liveInput.stage == "1-1" and ctxReset.liveInput.hp == 100 and
  ctxReset.liveInput.gold == 0 and ctxReset.liveInput.level == 1)
check("pos-reset augments limpos", ctxReset.liveInput.selectedAugments.len == 0 and not ctxReset.offeredAugs.active)
check("pos-reset marcas limpas", not ctxReset.hasShopSlots and
  ctxReset.shopSlots == ["", "", "", "", ""])
check("pos-reset streak zerado", ctxReset.stageRegressionStreak == 0)

# --- HP/gold sanity merge (print 2026-12-27: stage 2-2, HP 100, gold 8) ---
proc sanityReading(stage: string, hp, gold, level: int): ScreenReading =
  ScreenReading(hasStage: true, stage: stage, hasHp: true, hp: hp,
                hasGold: true, gold: gold, hasLevel: true, level: level)

var san1 = ScreenSanityState(pendingHp: -1)
let base100 = PracticeInput(stage: "2-2", hp: 100, gold: 8, level: 4)
let mAbsurd = mergeScreenState(base100, sanityReading("2-2", 30, 0, 4), san1)
check("sanidade hp 100->30 estagio 2 rejeitado", mAbsurd.merged.hp == 100)
check("sanidade ouro 8->0 isolado nao apaga", mAbsurd.merged.gold == 8)
let mAbsurd2 = mergeScreenState(mAbsurd.merged, sanityReading("2-2", 30, 0, 4), san1)
check("sanidade hp absurdo 2a leitura ainda rejeitado", mAbsurd2.merged.hp == 100)
check("sanidade ouro zero 2a leitura ainda mantem", mAbsurd2.merged.gold == 8)
let mAbsurd3 = mergeScreenState(mAbsurd2.merged, sanityReading("2-3", 29, 0, 4), san1)
check("sanidade hp confirmado 3 leituras aceita", mAbsurd3.merged.hp == 29)
check("sanidade ouro zero confirmado aceita", mAbsurd3.merged.gold == 0)

var san2 = ScreenSanityState(pendingHp: -1)
check("sanidade queda plausivel 100->92 aceita",
  mergeScreenState(base100, sanityReading("2-3", 92, 10, 4), san2).merged.hp == 92)
check("sanidade queda plausivel 57->46 estagio 4 aceita",
  mergeScreenState(PracticeInput(stage: "4-1", hp: 57, gold: 20, level: 7),
    sanityReading("4-2", 46, 22, 7), san2).merged.hp == 46)
check("sanidade subida absurda 46->100 rejeitada",
  mergeScreenState(PracticeInput(stage: "4-2", hp: 46, gold: 22, level: 7),
    sanityReading("4-3", 100, 24, 7), san2).merged.hp == 46)
check("sanidade ouro positivo aceita e limpa pendencia",
  mergeScreenState(base100, sanityReading("2-3", 100, 12, 4), san2).merged.gold == 12)
check("sanidade ouro zero com nivel subindo aceita (gasto XP)",
  mergeScreenState(base100, sanityReading("2-3", 100, 0, 5), san2).merged.gold == 0)
var san3 = ScreenSanityState(pendingHp: -1)
discard mergeScreenState(base100, sanityReading("2-2", 30, 8, 4), san3)
check("sanidade leitura boa depois limpa candidato hp",
  mergeScreenState(base100, sanityReading("2-3", 94, 10, 4), san3).merged.hp == 94 and
  san3.pendingHp == -1)
check("sanidade teto queda estagio 2", maxPlausibleHpDrop(2) == 15)
check("sanidade stageMajor parse", stageMajorOf("2-2") == 2 and stageMajorOf("lixo") == 0)

# --- Trava de comp alvo / histerese (print 2026-12-27: Ahri Yuumi -> Xayah Flex) ---
check("comp primeira sugestao adotada",
  decideCompTarget("", "ahri-yuumi", 0, "", 0, false) == ("ahri-yuumi", "", 0, true))
check("comp mesmo candidato mantem e zera streak",
  decideCompTarget("ahri-yuumi", "ahri-yuumi", 99, "xayah-flex", 2, false) ==
    ("ahri-yuumi", "", 0, false))
check("comp margem pequena nao troca em 10 leituras",
  block:
    var cur = "ahri-yuumi"; var ss = ""; var st = 0; var trocas = 0
    for i in 1 .. 10:
      let d = decideCompTarget(cur, "xayah-flex", CompPivotMargin - 1, ss, st, false)
      cur = d.targetSlug; ss = d.streakSlug; st = d.streak
      if d.switched: inc trocas
    cur == "ahri-yuumi" and trocas == 0)
check("comp margem sustentada 3 leituras troca 1 vez",
  block:
    var cur = "ahri-yuumi"; var ss = ""; var st = 0; var trocas = 0
    for i in 1 .. 3:
      let d = decideCompTarget(cur, "xayah-flex", CompPivotMargin, ss, st, false)
      cur = d.targetSlug; ss = d.streakSlug; st = d.streak
      if d.switched: inc trocas
    cur == "xayah-flex" and trocas == 1 and st == 0)
check("comp streak interrompido nao troca",
  block:
    let d1 = decideCompTarget("ahri-yuumi", "xayah-flex", 40, "", 0, false)
    let d2 = decideCompTarget(d1.targetSlug, "draven-kaisa", 40, d1.streakSlug, d1.streak, false)
    let d3 = decideCompTarget(d2.targetSlug, "xayah-flex", 40, d2.streakSlug, d2.streak, false)
    d3.targetSlug == "ahri-yuumi" and not d3.switched and d3.streak == 1)
check("comp trava manual nunca troca",
  block:
    var cur = "ahri-yuumi"; var ss = ""; var st = 0; var trocas = 0
    for i in 1 .. 10:
      let d = decideCompTarget(cur, "xayah-flex", 50, ss, st, true)
      cur = d.targetSlug; ss = d.streakSlug; st = d.streak
      if d.switched: inc trocas
    cur == "ahri-yuumi" and trocas == 0)
check("comp candidato vazio mantem alvo",
  decideCompTarget("ahri-yuumi", "", 99, "xayah-flex", 2, false) ==
    ("ahri-yuumi", "", 0, false))
check("comp rotulo hud trava/auto/sem alvo",
  compLockLabel(true, true) == "COMP TRAVADA" and
  compLockLabel(false, true) == "AUTO" and compLockLabel(true, false) == "")
let ctxLock = OverlayContext(targetCompSlug: "ahri-yuumi", targetCompManual: true,
  pivotCandidateSlug: "xayah-flex", pivotStreak: 2, liveSessionStarted: true)
resetLiveSession(ctxLock, "teste trava")
check("comp reset limpa trava e streak",
  ctxLock.targetCompSlug == "" and not ctxLock.targetCompManual and
  ctxLock.pivotCandidateSlug == "" and ctxLock.pivotStreak == 0)
# Marcas seguem a comp alvo travada, nao o topo instantaneo do catalogo.
let compTravada = Comp(name: "Ahri Yuumi", slug: "ahri-yuumi",
  coreUnits: @[UnitRef(name: "Ahri"), UnitRef(name: "Yuumi")])
let compTopo = Comp(name: "Xayah Flex", slug: "xayah-flex",
  coreUnits: @[UnitRef(name: "Xayah")])
let shopInput = PracticeInput(stage: "2-7", hp: 79, gold: 30, level: 5,
  shop: @["Ahri", "Xayah", "", "", ""])
let verdictsTravada = shopSlotVerdicts(["Ahri", "Xayah", "", "", ""],
  engine.shopPlan(compTravada, shopInput))
let verdictsTopo = shopSlotVerdicts(["Ahri", "Xayah", "", "", ""],
  engine.shopPlan(compTopo, shopInput))
check("marcas seguem comp travada (Ahri COMPRAR, Xayah nao)",
  verdictsTravada[0] == "BUY" and verdictsTravada[1] != "BUY" and
  verdictsTopo[1] == "BUY" and verdictsTopo[0] != "BUY")
let resMargem = PracticeResult(candidates: @[
  CandidatePlan(slug: "xayah-flex", heuristicScore: 80),
  CandidatePlan(slug: "ahri-yuumi", heuristicScore: 60),
  CandidatePlan(slug: "outra", heuristicScore: 55)])
check("margem candidato vs alvo nos candidatos",
  compScoreMargin(resMargem, "ahri-yuumi", "xayah-flex") == 20)
check("margem candidato fora do ranking e zero",
  compScoreMargin(resMargem, "ahri-yuumi", "comp-de-augment") == 0)
check("margem alvo fora do ranking usa ultimo candidato",
  compScoreMargin(resMargem, "comp-antiga", "xayah-flex") == 25)


# --- Coach directive: cenarios reais de 2026-12-27 ---
let compFast8 = Comp(name: "Ahri Yuumi", slug: "ahri-yuumi",
  playstyle: "4-Cost Fast 8",
  coreUnits: @[UnitRef(name: "Ahri"), UnitRef(name: "Yuumi")])
let compReroll2 = Comp(name: "Renegade Reroll", slug: "renegade",
  playstyle: "2-Cost Reroll",
  coreUnits: @[UnitRef(name: "Qiyana"), UnitRef(name: "Gragas"), UnitRef(name: "Evelynn")])
let compReroll3 = Comp(name: "Draven Kai'Sa", slug: "draven-kaisa",
  playstyle: "3-Cost Reroll",
  coreUnits: @[UnitRef(name: "Draven"), UnitRef(name: "Kai'Sa"), UnitRef(name: "Braum")])
proc owned(n: int): seq[OwnedUnit] =
  for i in 0 ..< n: result.add(OwnedUnit(name: "Peca" & $i))

let d22 = coachDirective(compFast8, PracticeInput(stage: "2-2", hp: 100,
  gold: 8, level: 4, xp: 2, board: owned(4),
  shop: @["Lux", "Karthus", "", "", ""]))
echo "DIRETIVA 2-2 HP100: ", d22.headline, " || ", d22.reason, " || ", d22.shopNote
check("diretiva 2-2 hp100 segura ouro sem estabilizar/rolar",
  "Segura o ouro ate 50g" in d22.headline and
  "estabiliz" notin d22.headline.toLowerAscii() and d22.priority == 3)
check("diretiva loja sem core diz nao compra nada",
  d22.shopNote == "Nao compra nada dessa loja.")

let d35 = coachDirective(compReroll3, PracticeInput(stage: "3-5", hp: 57,
  gold: 65, level: 6, xp: 20, board: owned(6),
  shop: @["Kayn", "Draven", "Katarina", "Lillia", ""]))
echo "DIRETIVA 3-5: ", d35.headline, " || ", d35.reason, " || ", d35.shopNote
check("diretiva 3-5 sobe pro 7 e rola ate 30",
  "Sobe pro 7 agora (16g)" in d35.headline and "rola ate 30g" in d35.headline)
check("diretiva loja com core manda comprar nome e custo",
  d35.shopNote == "Compra Draven (3g) da loja.")

let d37 = coachDirective(compFast8, PracticeInput(stage: "3-7", hp: 25,
  gold: 4, level: 8, xp: 13, board: owned(8),
  shop: @["Jax", "Bardo", "Ziggs", "", ""]))
echo "DIRETIVA 3-7 HP25: ", d37.headline, " || ", d37.reason, " || ", d37.shopNote
check("diretiva 3-7 hp25 nao vai pro 9, rola tudo no 4-1",
  "Nao vai pro 9" in d37.headline and "rola tudo no 4-1" in d37.headline and
  d37.priority == 1)

let d42 = coachDirective(compFast8, PracticeInput(stage: "4-2", hp: 12,
  gold: 17, level: 8, xp: 13, board: owned(7), bench: owned(2),
  shop: @["Renekton", "Ziggs", "Shyvana", "Samira", ""]))
echo "DIRETIVA 4-2 HP12 7/8: ", d42.headline, " || ", d42.reason, " || ", d42.shopNote
check("diretiva 4-2 hp12 alerta tabuleiro incompleto gasta tudo",
  d42.priority == 1 and "ALERTA: tabuleiro 7/8" in d42.headline and
  "banco agora" in d42.headline and "gasta os 17g" in d42.headline)

# Fronteiras
let dFlex = coachDirective(Comp(), PracticeInput(stage: "1-2", hp: 100,
  gold: 2, level: 2))
check("diretiva 1-2 flexivel ate 2-1", "flexivel ate o 2-1" in dFlex.headline)
let dAllIn = coachDirective(compFast8, PracticeInput(stage: "4-5", hp: 10,
  gold: 34, level: 8, board: owned(8)))
check("diretiva hp10 all-in rola tudo",
  dAllIn.priority == 1 and "ALL-IN" in dAllIn.headline and "34g" in dAllIn.headline)
let dCheio = coachDirective(compFast8, PracticeInput(stage: "4-2", hp: 12,
  gold: 17, level: 8, board: owned(8), bench: owned(1)))
check("diretiva tabuleiro cheio hp12 sem alerta de peca faltando",
  "tabuleiro 7/8" notin dCheio.headline and dCheio.priority == 1)
let dDesconhecido = coachDirective(compFast8, PracticeInput(stage: "3-2",
  hp: 80, gold: 40, level: 6))
check("diretiva board desconhecido nao inventa tabuleiro incompleto",
  "tabuleiro" notin dDesconhecido.headline.toLowerAscii())
let dReroll2Slow = coachDirective(compReroll2, PracticeInput(stage: "3-2",
  hp: 78, gold: 62, level: 6, board: owned(6)))
check("diretiva reroll 2-custo slow roll nivel 6 acima de 50",
  "Slow roll no nivel 6" in dReroll2Slow.headline and "12g" in dReroll2Slow.headline)
let dReroll2Sobe = coachDirective(compReroll2, PracticeInput(stage: "3-2",
  hp: 70, gold: 54, level: 5, xp: 10, board: owned(5)))
check("diretiva reroll 2-custo sobe pro 6 no 3-2",
  "Sobe pro 6 agora" in dReroll2Sobe.headline)
let dReroll3Pressao = coachDirective(compReroll3, PracticeInput(stage: "4-1",
  hp: 44, gold: 58, level: 7, board: owned(7)))
check("diretiva reroll 3-custo hp baixo rola ate 30 no 7",
  "Rola ate 30g no nivel 7" in dReroll3Pressao.headline)
let dFast8 = coachDirective(compFast8, PracticeInput(stage: "3-2", hp: 82,
  gold: 52, level: 5, xp: 14, board: owned(5)))
check("diretiva fast8 sobe de nivel sem rolar fundo",
  "Sobe pro 6 agora" in dFast8.headline and "rola ate" notin dFast8.headline)
let dFast8Roll = coachDirective(compFast8, PracticeInput(stage: "4-1",
  hp: 48, gold: 44, level: 8, board: owned(8)))
check("diretiva fast8 nivel 8 hp medio rola ate 20",
  "Rola ate 20g no nivel 8" in dFast8Roll.headline)
let dCompraSegura = coachDirective(compReroll2, PracticeInput(stage: "2-5",
  hp: 90, gold: 24, level: 5, board: owned(5),
  shop: @["Qiyana", "Lux", "", "", ""]))
check("diretiva compra core e segura resto",
  "Compra Qiyana (2g)" in dCompraSegura.headline and
  "segura o resto ate 50g" in dCompraSegura.headline)
let dSemOuroCore = coachDirective(compReroll3, PracticeInput(stage: "3-5",
  hp: 60, gold: 2, level: 7, board: owned(7),
  shop: @["Draven", "", "", "", ""]))
check("diretiva core na loja sem ouro avisa sem mandar comprar",
  "sem ouro pra ela: Draven (3g)" in dSemOuroCore.shopNote)
check("diretiva faixa guia geometria topo",
  directiveBannerRect(860).top == 58 and directiveBannerRect(860).bottom == 106 and
  directiveBannerRect(860).bottom < layoutHudButtons(860, 920, false, hvmTeam)[0].rect.top)
check("diretiva headline curta com numeros",
  d35.headline.len <= 90 and d42.headline.len <= 90 and
  "HP 57" in d35.reason and "65g" in d35.reason)


echo fmt"TOTAL {passed}/{total} verdes"
if passed != total:
  quit(1)
