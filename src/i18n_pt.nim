## Brazilian Portuguese (PT-BR) localization helpers for TFT GPU AI Overlay.
## Deterministic analyze() remains 100% parity-compatible with the Rust oracle;
## all user-facing projections (LiveCoachAdvice, HUD, Launcher, CLI) render in PT-BR.

import std/[strformat, strutils, tables]
import ./models

proc translateItemPt*(name: string): string =
  case name.strip().toLowerAscii()
  of "spear of shojin": "Lanca de Shojin"
  of "jeweled gauntlet": "Manopla Adornada"
  of "rabadon's deathcap": "Capuz de Rabadon"
  of "infinity edge": "Gume do Infinito"
  of "last whisper": "Ultimo Sussurro"
  of "warmog's armor": "Armadura de Warmog"
  of "gargoyle stoneplate": "Placa Gargolitica"
  of "guinsoo's rageblade": "Lamina da Furia de Guinsoo"
  of "bloodthirster": "Sedenta por Sangue"
  of "ionic spark": "Centelha Ionica"
  of "blue buff": "Efeito Azul"
  of "titan's resolve": "Determinacao Titanica"
  of "sterak's gage": "Sinal de Sterak"
  of "thief's gloves": "Luvas do Ladrao"
  of "sunfire cape": "Capa de Fogo Solar"
  of "giant slayer": "Mata-Gigantes"
  of "quicksilver": "Mercurio"
  of "bramble vest": "Colete Espinhoso"
  of "edge of night": "Limiar da Noite"
  of "hand of justice": "Mao da Justica"
  of "archangel's staff": "Cajado do Arcanjo"
  of "nashor's tooth": "Dente de Na'Shor"
  of "redemption": "Redencao"
  of "morellonomicon": "Morellonomicon"
  of "steadfast heart": "Coracao Inabalavel"
  of "void staff": "Cajado do Vazio"
  of "hextech gunblade": "Pistola Laminar Hextec"
  of "b.f. sword": "Espada G.p.C."
  of "recurve bow": "Arco Recurvo"
  of "tear of the goddess": "Lagrima da Deusa"
  of "sparring gloves": "Luvas do Lutador"
  of "giant's belt": "Cinto do Gigante"
  of "chain vest": "Cota de Malha"
  of "needlessly large rod": "Bastao Grande"
  of "negatron cloak": "Capa Negatron"
  else: name

proc translateFitPt*(fit: string): string =
  case fit
  of "Excellent Fit": "Encaixe Excelente"
  of "Good Fit": "Bom Encaixe"
  of "Possible": "Possivel"
  of "Poor Fit": "Encaixe Fraco"
  else: fit

proc translateShopActionPt*(action: string): string =
  case action.toUpperAscii()
  of "BUY": "COMPRAR"
  of "HOLD", "OPTIONAL": "SEGURAR"
  of "SKIP": "PULAR"
  else: action

proc translateShopReasonPt*(reason: string): string =
  let low = reason.toLowerAscii()
  if "pair/triple" in low:
    "Completa par ou trio; o upgrade imediato compensa o espaco no banco."
  elif "core unit" in low:
    "Peca central da comp recomendada; compre respeitando seu limite de economia."
  elif "early unit" in low:
    "Peca de transicao/inicio; compre apenas se fortalecer o tabuleiro agora."
  else:
    "Sem par ou valor central para a comp agora. Preserve ouro e espaco no banco."

proc translateItemWhyPt*(why: string): string =
  let low = why.toLowerAscii()
  if "already owned" in low:
    "Item ja montado e alinhado com a prioridade oficial da comp."
  elif "raw component" in low:
    "Componente bruto flexivel. Segure para fechar o item principal do carregador."
  else:
    "Item alvo prioritario da comp; monte assim que confirmar os componentes."

proc translateEconPt*(econPlan, levelRollPlan: string, gold, hp: int): tuple[actionPt, detailsPt, levelRollPt: string] =
  let low = econPlan.toLowerAscii()
  if "slow roll" in low:
    let lvl =
      if "level 5" in low: "5"
      elif "level 6" in low: "6"
      else: "7"
    let details =
      if gold >= 50:
        fmt"Segure 50 de ouro e faca slow roll no nivel {lvl} pelas pecas da comp."
      else:
        fmt"Recupere economia ate 50 de ouro no nivel {lvl}; compre apenas pares centrais."
    return ("SLOW ROLL", details, fmt"Plano de Reroll: nivel alvo {lvl}; rolete apenas acima de 50 de ouro.")
  elif "stabilize" in low:
    return (
      "ESTABILIZAR",
      "Rolete o necessario para proteger sua Vida e depois volte a subir de nivel.",
      "Estabilize o tabuleiro antes de retomar a economia."
    )
  else:
    let target = if "level 9" in low or "9;" in low: "9" else: "8"
    return (
      "GUARDAR OURO / NIVEL",
      fmt"Mantenha a economia e suba para o nivel {target}; evite gastar ouro com upgrades secundarios.",
      fmt"Estilo Fast {target}: o ponto principal de rolagem e no nivel {target}."
    )

proc translateRiskPt*(risk: string): string =
  let low = risk.toLowerAscii()
  if "low hp" in low:
    "Vida baixa reduz o tempo disponivel para guardar ouro ou buscar itens perfeitos."
  elif "stage 4" in low:
    "Economia baixa no Estagio 4 pode impedir uma rolagem completa para estabilizar."
  elif "close" in low:
    "As melhores opcoes estao empatadas; espere um upgrade ou item antes de travar a comp."
  elif "no item" in low:
    "Nenhum item informado ainda; a pontuacao de encaixe de itens esta incompleta."
  else:
    risk

proc looksPortuguese*(text: string): bool =
  let low = " " & text.toLowerAscii() & " "
  var hits = 0
  for marker in [" para ", " ouro", " nivel", " estagio", " compre", " segure", " tabuleiro", " vida", " voce ", " nao ", " melhor ", " economia", " itens"]:
    if marker in low: inc hits
  hits >= 2

proc buildPtBrDirective*(input: PracticeInput, res: PracticeResult, rawAiText: string, econDetailsPt: string): string =
  ## Ensures the player always sees a clear, actionable PT-BR tactical directive in the HUD.
  let cleaned = rawAiText.strip()
  if cleaned.len > 15 and looksPortuguese(cleaned):
    return cleaned

  let top1 = if res.candidates.len > 0: res.candidates[0].comp else: "Flex"
  let top2 = if res.candidates.len > 1: res.candidates[1].comp else: ""

  var buys: seq[string] = @[]
  for s in res.shopPlan:
    if s.verdict == "BUY": buys.add(s.name)
  let buyJoin = buys.join(", ")
  let buyPart =
    if buys.len > 0: fmt"Priorize comprar {buyJoin} na loja."
    else: "Pule a loja atual para preservar juros."

  let pivotPart =
    if top2.len > 0: fmt" Se nao vierem as pecas, pivote para {top2}."
    else: ""

  let aiFlavor =
    if "roll" in cleaned.toLowerAscii() and input.hp < 50:
      "Como sua Vida esta pressionada, rolete um pouco para estabilizar o tabuleiro."
    elif "level" in cleaned.toLowerAscii() or "hold" in cleaned.toLowerAscii() or "save" in cleaned.toLowerAscii():
      econDetailsPt
    else:
      econDetailsPt

  fmt"Foco em {top1} (Estagio {input.stage}, {input.gold} de ouro). {aiFlavor} {buyPart}{pivotPart}"

proc translatePlaystylePt*(playstyle: string): string =
  ## Translates TFT comp playstyle tags into Brazilian Portuguese.
  let clean = playstyle.strip()
  if clean.len == 0:
    return "Flexivel"
  let low = clean.toLowerAscii()
  case low
  of "fast 8": "Nivel 8 Rapido"
  of "fast 9": "Nivel 9 Rapido"
  of "4-cost fast 8": "Nivel 8 Rapido (Custo 4)"
  of "4-cost fast 9": "Nivel 9 Rapido (Custo 4)"
  of "1-cost reroll": "Reroll Custo 1"
  of "2-cost reroll": "Reroll Custo 2"
  of "3-cost reroll": "Reroll Custo 3"
  of "slow roll": "Slow Roll (50g)"
  of "reroll": "Reroll"
  of "standard": "Padrao"
  of "flex": "Flexivel"
  else:
    if "fast 8" in low: "Nivel 8 Rapido"
    elif "fast 9" in low: "Nivel 9 Rapido"
    elif "slow roll" in low: "Slow Roll (50g)"
    elif "reroll" in low: clean.replace("Cost", "Custo")
    else: clean

proc replaceWholeWordInsensitive(text, wordEn, wordPt: string): string =
  if wordEn.len == 0 or wordPt.len == 0 or cmpIgnoreCase(wordEn, wordPt) == 0:
    return text
  let lowText = text.toLowerAscii()
  let lowWord = wordEn.toLowerAscii()
  var pos = 0
  var start = 0
  while true:
    let idx = lowText.find(lowWord, start)
    if idx < 0:
      result.add(text[pos .. ^1])
      break
    let beforeOk = (idx == 0) or (not (text[idx - 1] in {'a'..'z', 'A'..'Z', '0'..'9'}))
    let afterIdx = idx + wordEn.len
    let afterOk = (afterIdx >= text.len) or (not (text[afterIdx] in {'a'..'z', 'A'..'Z', '0'..'9'}))
    if beforeOk and afterOk:
      result.add(text[pos ..< idx])
      result.add(wordPt)
      pos = afterIdx
      start = afterIdx
    else:
      start = idx + 1

proc translateCompNamePt*(name: string, traitsEn: Table[string, string] = initTable[string, string](),
                          traitsPt: Table[string, string] = initTable[string, string]()): string =
  ## Translates English trait/style terms inside composition titles while preserving champion names.
  result = name.strip()
  if result.len == 0:
    return result
  const staticPairs = [
    ("Arcanist", "Arcanista"),
    ("Juggernauts", "Colossos"),
    ("Juggernaut", "Colosso"),
    ("Juggs", "Colossos"),
    ("Bodyguard", "Guarda-costas"),
    ("Choreographer", "Coreografo"),
    ("Ocean Song", "Pop Praiano"),
    ("Virtuosos", "Musica Classica"),
    ("Trickshot", "Disparador Elusivo"),
    ("Swiftstriker", "Acelerado"),
    ("Strikers", "Acelerados"),
    ("Mosher", "Dizimador"),
    ("Renegade", "Renegado"),
    ("Prodigy", "Prodigio"),
    ("Manager", "Empresario"),
    ("Frontman", "Lider de Banda"),
    ("Encore", "Bis"),
    ("Composer", "Compositor"),
    ("Disco", "Discoteca"),
    ("Goth", "Gotica"),
    ("Producer", "Produtora"),
    ("Slayer", "Dizimador"),
    ("Max Cap", "Cap Maximo"),
    ("Lucky", "Sortuda")
  ]
  for (enW, ptW) in staticPairs:
    result = replaceWholeWordInsensitive(result, enW, ptW)
  for api, enVal in traitsEn:
    if traitsPt.hasKey(api):
      let ptVal = traitsPt[api]
      if enVal.len > 2 and ptVal.len > 0 and cmpIgnoreCase(enVal, ptVal) != 0:
        result = replaceWholeWordInsensitive(result, enVal, ptVal)
