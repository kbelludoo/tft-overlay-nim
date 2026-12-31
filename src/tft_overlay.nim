## Unified CLI entrypoint for TFT GPU AI Overlay + MBVM-DB (Nim 2.2+, --mm:orc, zero external deps).

import std/[json, os, osproc, strformat, strutils, tables]
import ./models, ./engine, ./gpu_coach, ./live_client, ./overlay_win32, ./mbvm_store, ./meta_sync, ./i18n_pt, ./screen_reader, ./team_builder, ./tactical_extras, ./lobby_scout, ./riot_api

type
  CliMode = enum
    cmAnalyze
    cmOverlay
    cmBenchmarkGpu
    cmBuildMbvm
    cmCompactHistory
    cmSyncMeta
    cmSyncPtBr
    cmSyncRiot
    cmScoutLobby
    cmScanScreen
    cmScanAugments
    cmScoutEnemy
    cmTeam
    cmSuggestAugments
    cmRecordMatch
    cmExportCsv

proc printHelp() =
  echo """
TFT Coach IA GPU + MBVM-DB (Nim 2.2+ | RX 6600 OpenCL 2.0 + CSR/HDC 8K/NIMDB2)

Uso:
  tft_overlay.exe [modo] [opcoes]

Modos:
  --analyze                  Analisa o estado atual (padrao) com MBVM-DB + IA na RX 6600
  --team                     Exibe equipe completa (tabuleiro 4x7, itens, early, plano e IA)
  --suggest-augments:<csv>   Sugere melhores augments e equipes Set 19 via MBVM-DB CSR+HDC
  --overlay                  Abre o HUD transparente clique-livre no Windows (Vanguard-safe)
  --scan-screen              Le passivamente a janela do TFT (estagio, ouro, nivel, vida e loja)
  --scan-augments            Le passivamente as 3 cartas de Augment e sinergias na janela do TFT
  --scout-enemy:<nome>:<csv> Infere comp e perfil AP/AD de inimigo por suas sinergias ativas
  --sync-meta                Baixa o meta ao vivo (Set e Patch atuais) da TFTAcademy e recompila MBVM8K2
  --sync-ptbr                Baixa o catalogo oficial PT-BR (Data Dragon) de sinergias e augments
  --sync-riot:<Nome#TAG>     Sincroniza ultimas partidas TFT via Riot API para match_history.nimdb (usa RIOT_API_KEY)
  --scout-lobby:<Nome#TAG>   Consulta partida ativa (Spectator-TFT-v5) e elos do lobby via Riot API (usa RIOT_API_KEY)
  --benchmark-gpu            Roda 2 inferencias consecutivas com modelo residente na RX 6600
  --build-mbvm               Compila o dataset meta em .mbvm8k2 (MMAP + CRC32C)
  --compact-history          Compacta o banco binario de historico (remove tombstones)
  --record-match:<comp>:<N>[:augs]  Registra colocacao (1..8) no historico contextual
  --export-csv:<arquivo.csv> Exporta historico de partidas do NIMDB2 para CSV

Opcoes:
  --comp:<nome>              Comp alvo (slug ou nome) usada com --team (ex: set-19-ahri-alune)
  --stage:<estagio>          Estagio dos aprimoramentos (ex: 2-1, 3-2, 4-2)
  --dataset:<path>           Caminho do dataset meta JSON (padrao: data/meta_dataset.json)
  --state:<path>     Caminho do estado do jogo JSON (padrao: data/sample_state.json)
  --mbvm:<path>      Caminho do grafo binario MBVM8K2 (padrao: data/tft_meta.mbvm8k2)
  --history:<path>   Caminho do historico binario NIMDB2 (padrao: data/match_history.nimdb)
  --riot-region:<r>  Regiao de plataforma Riot para --scout-lobby (padrao: br1)
  --riot-routing:<r> Cluster regional Riot (padrao: automatico pela regiao, ex: americas)
  --riot-count:<N>   Quantidade de partidas recentes para --sync-riot (1..20, padrao: 10)
  --gpu-root:<dir>   Pasta do motor GPU (padrao: C:\gpu)
  --model:<nome>     bitnet | tinyllama (padrao: bitnet)
  --max-tokens:<N>   Limite de tokens gerados pela GPU (padrao: 64 bitnet/tinyllama)
  --no-gpu           Usa apenas o motor deterministico + MBVM-DB sem OpenCL
  --wait-augments    Nao sugere composicoes se selected_augments/augment_choices estiverem vazios
  --json             Saida estruturada em JSON (para --analyze)
  --help, -h         Exibe esta ajuda
"""

proc printHumanAdvice(advice: LiveCoachAdvice, res: PracticeResult) =
  let econPt = translateEconPt(res.econPlan, res.levelRollPlan, parseInt(advice.gold), parseInt(advice.hp))
  echo "================================================================================"
  echo fmt" TFT COACH IA GPU | Set {res.setNumber} ({res.patch}) | Estagio {advice.stage} | Vida {advice.hp} | Ouro {advice.gold} | Nivel {advice.level}"
  echo "================================================================================"
  echo fmt" Comp Alvo:    {advice.targetComp} [{advice.compConfidence}]"
  echo fmt" Economia:     {advice.econAction} -> {advice.econDetails}"
  echo fmt" Nivel/Roll:   {econPt.levelRollPt}"
  echo ""
  echo " Decisoes de Loja:"
  for s in advice.shopActions:
    echo fmt"   - [{s.action:<8}] {s.name} ({s.cost}g): {s.reason}"
  echo ""
  echo " Contexto MBVM-DB & Pivot HDC 8K:"
  let m = advice.mbvm
  echo fmt"   - Banco Meta: {m.metaDbPath} | CRC32C={m.crcVerified} ({m.sectionsChecked} secoes)"
  echo fmt"   - Slice CSR:  {m.sliceNodeCount} nos em {m.sliceLatencyMs:.3f} ms | {m.sliceSummary}"
  echo fmt"   - HDC 8K:     pivot={m.hdcTopPivot} (sim={m.hdcSimilarity:.3f}, {m.hdcLatencyMs:.3f} ms) | historico={m.historyRecords} regs"
  echo ""
  echo " Riscos:"
  if advice.positioningTips.len == 0:
    echo "   - Nenhum risco critico detectado."
  else:
    for r in advice.positioningTips:
      echo "   - ", r
  echo ""
  let tel = advice.telemetry
  echo fmt" Telemetria GPU: provedor={tel.provider} modelo={tel.model} disp={tel.deviceName}"
  echo fmt"                 prompt_toks={tel.promptTokens} gen_toks={tel.generatedTokens} latencia={tel.latencyMs:.2f}ms vel={tel.tokensPerSec:.1f} tok/s cache={tel.weightsCached} fallback={tel.fallbackUsed}"
  if tel.errorReason.len > 0:
    echo fmt"                 erro={tel.errorReason}"
  echo ""
  echo " Diretiva Tatica (PT-BR):"
  echo "   ", advice.rawAdvice
  echo "================================================================================"

proc prepareMbvmContext(dataset: Dataset, input: PracticeInput, detRes: PracticeResult,
                        mbvmPath, historyPath: string, persistHistory: bool): tuple[
                          eng: SlicerEngine, ready: bool, sections: int, hdcIdx: TftHdcIndex,
                          histDb: TftHistoryDb, tel: MbvmTelemetry] =
  let ensured = ensureMetaMbvm8k2(dataset, mbvmPath)
  let hdcIdx = buildHdcIndex(dataset)
  var anchors: seq[string] = @[]
  if detRes.candidates.len > 0: anchors.add(detRes.candidates[0].comp)
  for u in input.board:
    if anchors.len < 3: anchors.add(u.name)
  let sl = sliceTftContext(ensured.engine, anchors, 80)
  let hdcRes = rankPivotsHdc(hdcIdx, input, 3)

  var histDb = openHistoryDb(historyPath)
  if persistHistory:
    let topName = if detRes.candidates.len > 0: detRes.candidates[0].comp else: "Flex"
    histDb.set("stage:" & input.stage, fmt"{topName}|hp={input.hp}|gold={input.gold}")
    histDb.saveAtomic()

  var tel = MbvmTelemetry(
    metaDbPath: mbvmPath,
    crcVerified: true,
    sectionsChecked: ensured.sectionsChecked,
    sliceNodeCount: sl.nodeCount,
    sliceLatencyMs: sl.latencyMs,
    hdcLatencyMs: hdcRes.latencyMs,
    historyRecords: histDb.activeCount(),
    sliceSummary: sl.summary
  )
  if hdcRes.matches.len > 0:
    tel.hdcTopPivot = hdcRes.matches[0].comp
    tel.hdcSimilarity = hdcRes.matches[0].similarity

  (ensured.engine, true, ensured.sectionsChecked, hdcIdx, histDb, tel)

proc main() =
  if paramCount() == 0:
    let launcherPath = getAppDir() / "TFT_Overlay_Launcher.exe"
    if fileExists(launcherPath):
      discard startProcess(launcherPath, workingDir = getAppDir(), options = {poDaemon})
      quit(0)

  var mode = cmAnalyze
  var datasetPath = "data" / "meta_dataset.json"
  var statePath = "data" / "sample_state.json"
  var mbvmPath = "data" / "tft_meta.mbvm8k2"
  var historyPath = "data" / "match_history.nimdb"
  var gpuRoot = DefaultGpuRoot
  var compQuery = ""
  var augQueryCsv = ""
  var recordMatchSpec = ""
  var csvOutPath = ""
  var scoutEnemySpec = ""
  var riotIdSpec = ""
  var riotRegion = "br1"
  var riotRouting = ""
  var riotCount = 10
  var stageArg = ""
  var modelKind = mkBitNet
  var maxTokens = -1'i32
  var noGpu = false
  var waitAugments = false
  var asJson = false

  for arg in commandLineParams():
    if arg in ["--help", "-h"]:
      printHelp()
      quit(0)
    elif arg == "--analyze":
      mode = cmAnalyze
    elif arg == "--team":
      mode = cmTeam
    elif arg == "--overlay":
      mode = cmOverlay
    elif arg == "--benchmark-gpu":
      mode = cmBenchmarkGpu
    elif arg == "--build-mbvm":
      mode = cmBuildMbvm
    elif arg == "--compact-history":
      mode = cmCompactHistory
    elif arg == "--sync-meta":
      mode = cmSyncMeta
    elif arg == "--sync-ptbr":
      mode = cmSyncPtBr
    elif arg.startsWith("--sync-riot:"):
      mode = cmSyncRiot
      riotIdSpec = arg[12 .. ^1]
    elif arg.startsWith("--scout-lobby:"):
      mode = cmScoutLobby
      riotIdSpec = arg[14 .. ^1]
    elif arg.startsWith("--riot-region:"):
      riotRegion = arg[14 .. ^1]
    elif arg.startsWith("--riot-routing:"):
      riotRouting = arg[15 .. ^1]
    elif arg.startsWith("--riot-count:"):
      try:
        riotCount = parseInt(arg[13 .. ^1])
      except ValueError:
        stderr.writeLine "[FAIL-CLOSED] Valor invalido em --riot-count: ", arg
        quit(1)
    elif arg == "--scan-screen":
      mode = cmScanScreen
    elif arg == "--scan-augments":
      mode = cmScanAugments
    elif arg.startsWith("--scout-enemy:"):
      mode = cmScoutEnemy
      scoutEnemySpec = arg[14 .. ^1]
    elif arg == "--no-gpu":
      noGpu = true
    elif arg == "--wait-augments":
      waitAugments = true
    elif arg == "--json":
      asJson = true
    elif arg.startsWith("--comp:"):
      compQuery = arg[7 .. ^1]
    elif arg.startsWith("--suggest-augments:"):
      mode = cmSuggestAugments
      augQueryCsv = arg[19 .. ^1]
    elif arg.startsWith("--record-match:"):
      mode = cmRecordMatch
      recordMatchSpec = arg[15 .. ^1]
    elif arg.startsWith("--export-csv:"):
      mode = cmExportCsv
      csvOutPath = arg[13 .. ^1]
    elif arg.startsWith("--stage:"):
      stageArg = arg[8 .. ^1]
    elif arg.startsWith("--dataset:"):
      datasetPath = arg[10 .. ^1]
    elif arg.startsWith("--state:"):
      statePath = arg[8 .. ^1]
    elif arg.startsWith("--mbvm:"):
      mbvmPath = arg[7 .. ^1]
    elif arg.startsWith("--history:"):
      historyPath = arg[10 .. ^1]
    elif arg.startsWith("--gpu-root:"):
      gpuRoot = arg[11 .. ^1]
    elif arg.startsWith("--model:"):
      try:
        modelKind = parseModelKind(arg[8 .. ^1])
      except ValueError as e:
        stderr.writeLine "[FAIL-CLOSED] ", e.msg
        quit(1)
    elif arg.startsWith("--max-tokens:"):
      try:
        maxTokens = int32(parseInt(arg[13 .. ^1]))
      except ValueError:
        stderr.writeLine "[FAIL-CLOSED] Invalid --max-tokens value: ", arg
        quit(1)
    else:
      stderr.writeLine "[FAIL-CLOSED] Unknown flag: ", arg
      quit(2)

  if maxTokens <= 0:
    maxTokens = defaultMaxTokens(modelKind)

  if mode == cmCompactHistory:
    try:
      var histDb = openHistoryDb(historyPath)
      let comp = histDb.compact()
      echo fmt"[MBVM-DB COMPACT] path={historyPath} before={comp.beforeBytes}B after={comp.afterBytes}B removed={comp.removedCount} active={histDb.activeCount()}"
      quit(0)
    except CatchableError as e:
      stderr.writeLine "[FAIL-CLOSED] ", e.msg
      quit(1)

  if mode == cmSyncMeta:
    try:
      let syncRes = syncLiveMetaDataset(datasetPath, mbvmPath)
      echo fmt"[META SYNC] Set={syncRes.setNumber} Patch={syncRes.patch} Comps={syncRes.compsCount} Itens={syncRes.itemsCount} Augments={syncRes.augmentsCount} -> {datasetPath} & {mbvmPath}"
      quit(0)
    except CatchableError as e:
      stderr.writeLine "[FAIL-CLOSED] ", e.msg
      quit(1)

  if mode == cmSyncPtBr:
    try:
      let ptOut = parentDir(datasetPath) / "ptbr_ddragon.json"
      let res = syncPtBrDDragon(if ptOut.len > 0: ptOut else: "data/ptbr_ddragon.json")
      if asJson:
        echo pretty(%*{
          "ok": true,
          "version": res.version,
          "traits_count": res.traitsCount,
          "augments_count": res.augmentsCount,
          "out_path": res.outPath
        }, 2)
      else:
        echo fmt"[PT-BR DDRAGON] ver={res.version} traits={res.traitsCount} augments={res.augmentsCount} -> {res.outPath}"
      quit(0)
    except CatchableError as e:
      stderr.writeLine "[FAIL-CLOSED] ", e.msg
      quit(1)

  if mode == cmScoutLobby:
    let apiKey = getEnv("RIOT_API_KEY").strip()
    if apiKey.len == 0:
      stderr.writeLine "[FAIL-CLOSED] Defina RIOT_API_KEY no ambiente antes de usar --scout-lobby."
      quit(1)
    let parsedId = parseRiotId(riotIdSpec)
    if not parsedId.ok:
      stderr.writeLine "[FAIL-CLOSED] ", parsedId.errMsg
      quit(1)
    let effRouting = if riotRouting.strip().len > 0: riotRouting.strip() else: defaultRoutingForRegion(riotRegion)
    try:
      let rep = scoutRiotActiveLobby(parsedId.gameName, parsedId.tagLine, riotRegion, effRouting, apiKey)
      if asJson:
        echo pretty(lobbyReportToJson(rep), 2)
      else:
        echo formatLobbyReportPt(rep)
      quit(0)
    except CatchableError as e:
      stderr.writeLine "[FAIL-CLOSED] ", e.msg
      quit(1)

  var dataset: Dataset
  var input: PracticeInput
  try:
    dataset = loadDatasetFromFile(datasetPath)
    if mode notin [cmBuildMbvm, cmSyncRiot]:
      input = loadPracticeInputFromFile(statePath)
  except CatchableError as e:
    stderr.writeLine "[FAIL-CLOSED] ", e.msg
    quit(1)

  if mode == cmSyncRiot:
    let apiKey = getEnv("RIOT_API_KEY").strip()
    if apiKey.len == 0:
      stderr.writeLine "[FAIL-CLOSED] Defina RIOT_API_KEY no ambiente antes de usar --sync-riot."
      quit(1)
    let parsedId = parseRiotId(riotIdSpec)
    if not parsedId.ok:
      stderr.writeLine "[FAIL-CLOSED] ", parsedId.errMsg
      quit(1)
    let effRouting = if riotRouting.strip().len > 0: riotRouting.strip() else: defaultRoutingForRegion(riotRegion)
    try:
      let ptPath = parentDir(datasetPath) / "ptbr_ddragon.json"
      let loc = loadPtBrLocalization(if ptPath.len > 0: ptPath else: "data/ptbr_ddragon.json")
      var histDb = openHistoryDb(historyPath)
      let rep = syncRiotMatchHistory(parsedId.gameName, parsedId.tagLine, effRouting, riotCount, apiKey, dataset, loc, histDb)
      if asJson:
        echo pretty(syncReportToJson(rep), 2)
      else:
        echo formatSyncReportPt(rep)
      quit(0)
    except CatchableError as e:
      stderr.writeLine "[FAIL-CLOSED] ", e.msg
      quit(1)

  if mode == cmBuildMbvm:
    try:
      let (syms, graph) = compileMetaToMbvm8k2(dataset)
      saveMbvm8k2Atomic(mbvmPath, syms, graph)
      let ver = verifyMbvm8k2Crc32c(mbvmPath)
      echo fmt"[MBVM-DB BUILD] path={mbvmPath} symbols={syms.len} edges={graph.edgeCount} sections={ver.sectionsChecked} bytes={ver.fileBytes} crc32c_ok={ver.ok}"
      quit(0)
    except CatchableError as e:
      stderr.writeLine "[FAIL-CLOSED] ", e.msg
      quit(1)

  if mode == cmScanScreen:
    let reading = scanTftScreen(dataset)
    if asJson:
      let outObj = %*{
        "window_found": reading.windowFound,
        "window_title": reading.windowTitle,
        "win_w": reading.winW,
        "win_h": reading.winH,
        "captured": reading.captured,
        "ocr_ok": reading.ocrOk,
        "has_stage": reading.hasStage,
        "stage": reading.stage,
        "has_gold": reading.hasGold,
        "gold": reading.gold,
        "has_level": reading.hasLevel,
        "level": reading.level,
        "has_hp": reading.hasHp,
        "hp": reading.hp,
        "shop": reading.shop,
        "latency_ms": reading.latencyMs,
        "err_msg": reading.errMsg
      }
      echo pretty(outObj, 2)
    else:
      echo fmt"[SCAN TELA TFT] janela={reading.windowFound} ({reading.windowTitle} {reading.winW}x{reading.winH}) ocr={reading.ocrOk} latencia={reading.latencyMs:.1f}ms"
      if reading.hasStage: echo "  Estagio: ", reading.stage
      if reading.hasGold:  echo "  Ouro:    ", reading.gold
      if reading.hasLevel: echo "  Nivel:   ", reading.level
      if reading.hasHp:    echo "  Vida:    ", reading.hp
      if reading.shop.len > 0: echo "  Loja:    ", reading.shop.join(", ")
      if reading.errMsg.len > 0: echo "  Obs:     ", reading.errMsg
    quit(0)

  if mode == cmRecordMatch:
    let parts = recordMatchSpec.split(':')
    if parts.len < 2:
      stderr.writeLine "[FAIL-CLOSED] Formato esperado: --record-match:<comp_slug>:<1..8>[:aug1,aug2]"
      quit(1)
    let found = findCompByQuery(dataset, parts[0])
    if not found.found:
      stderr.writeLine "[FAIL-CLOSED] Comp nao encontrada: ", parts[0]
      quit(1)
    var placement = 0
    try:
      placement = parseInt(parts[1].strip())
    except ValueError:
      stderr.writeLine "[FAIL-CLOSED] Colocacao invalida: ", parts[1]
      quit(1)
    var augs: seq[string] = @[]
    if parts.len >= 3:
      for a in parts[2].split(','):
        if a.strip().len > 0: augs.add(a.strip())
    try:
      var histDb = openHistoryDb(historyPath)
      recordMatchOutcome(histDb, found.comp.name, found.comp.slug, placement, augs, input.stage)
      let bonus = computeContextualBonus(histDb)
      let cBonus = bonus.getOrDefault("comp:" & engine.normalize(found.comp.slug), 0.0)
      if asJson:
        echo pretty(%*{"ok": true, "comp": found.comp.name, "slug": found.comp.slug, "placement": placement, "comp_bonus": cBonus, "active_records": histDb.activeCount()}, 2)
      else:
        echo fmt"[HISTORICO] Partida registrada: {found.comp.name} (#{placement}) | bonus={cBonus:.1f} | registros={histDb.activeCount()}"
      quit(0)
    except CatchableError as e:
      stderr.writeLine "[FAIL-CLOSED] ", e.msg
      quit(1)

  if mode == cmExportCsv:
    if csvOutPath.strip().len == 0:
      stderr.writeLine "[FAIL-CLOSED] Caminho CSV vazio em --export-csv:<arquivo.csv>"
      quit(1)
    try:
      let histDb = openHistoryDb(historyPath)
      let exp = exportHistoryCsv(histDb, csvOutPath.strip())
      if asJson:
        echo pretty(%*{"ok": exp.ok, "rows": exp.rows, "path": csvOutPath.strip()}, 2)
      else:
        echo fmt"[CSV EXPORT] rows={exp.rows} path={csvOutPath.strip()}"
      quit(0)
    except CatchableError as e:
      stderr.writeLine "[FAIL-CLOSED] ", e.msg
      quit(1)

  if mode == cmScoutEnemy:
    let parts = scoutEnemySpec.split(':')
    if parts.len < 2 or parts[0].strip().len < 2 or parts[1].strip().len == 0:
      stderr.writeLine "[FAIL-CLOSED] Formato esperado: --scout-enemy:<nome>:<trait1,trait2>"
      quit(1)
    let enemyName = parts[0].strip()
    var traitLines: seq[string] = @[]
    for rawTr in parts[1].split(','):
      if rawTr.strip().len > 0: traitLines.add(rawTr.strip())
    if traitLines.len == 0:
      stderr.writeLine "[FAIL-CLOSED] Nenhuma sinergia informada em --scout-enemy"
      quit(1)
    let loc = loadPtBrLocalization(parentDir(datasetPath) / "ptbr_ddragon.json")
    let parsedTraits = parseTraitsFromOcr(traitLines, loc)
    if parsedTraits.len == 0:
      stderr.writeLine "[FAIL-CLOSED] Nenhuma sinergia valida reconhecida em: ", parts[1]
      quit(1)
    var st = LobbyScoutState(selfName: "Self")
    recordScoutSnapshot(st, enemyName, parsedTraits, input.stage, dataset, loc)
    let targetSlug = if parts.len >= 3: parts[2].strip() else: parsedTraits[0].namePt
    let adv = buildLobbyStrategy(st, dataset, input.hp, input.gold, if st.opponents.len > 0: st.opponents[0].inferredCompSlug else: targetSlug)
    let op = st.opponents[0]
    if asJson:
      echo pretty(%*{
        "ok": true,
        "enemy": op.name,
        "traits_count": op.traits.len,
        "inferred_comp": op.inferredCompName,
        "inferred_slug": op.inferredCompSlug,
        "damage_profile": $op.damageProfile,
        "contested_warning_pt": adv.contestedWarningPt,
        "defensive_item_pt": adv.defensiveItemPt,
        "lobby_tempo_pt": adv.lobbyTempoPt
      }, 2)
    else:
      echo fmt"[SCOUT INIMIGO] {op.name} -> {op.inferredCompName} ({op.damageProfile}) | {adv.contestedWarningPt} | {adv.defensiveItemPt}"
    quit(0)

  let detRes = analyze(dataset, input)
  var mbvmCtx: tuple[eng: SlicerEngine, ready: bool, sections: int, hdcIdx: TftHdcIndex, histDb: TftHistoryDb, tel: MbvmTelemetry]
  try:
    mbvmCtx = prepareMbvmContext(dataset, input, detRes, mbvmPath, historyPath, persistHistory = (mode == cmAnalyze))
  except CatchableError as e:
    stderr.writeLine "[FAIL-CLOSED] MBVM-DB error: ", e.msg
    quit(1)

  if mode == cmBenchmarkGpu:
    if noGpu:
      stderr.writeLine "[FAIL-CLOSED] --benchmark-gpu cannot be combined with --no-gpu"
      quit(1)
    let eng = initGpuCoach(gpuRoot, modelKind)
    defer: eng.close()
    let prompt =
      if modelKind == mkBitNet: buildBitNetPrompt(input, detRes)
      else: buildCompactPrompt(input, detRes, mbvmCtx.tel.sliceSummary)
    let r1 = eng.generateAdvice(prompt, maxTokens)
    let r2 = eng.generateAdvice(prompt, maxTokens)
    echo fmt"[GPU BENCH] device={eng.deviceName} model={modelKind}"
    echo fmt"  Run 1 (cold kernel/first pass): prompt={r1.telemetry.promptTokens} gen={r1.telemetry.generatedTokens} ms={r1.telemetry.latencyMs:.2f} tok/s={r1.telemetry.tokensPerSec:.1f} cached={r1.telemetry.weightsCached}"
    echo fmt"  Run 2 (VRAM-resident):          prompt={r2.telemetry.promptTokens} gen={r2.telemetry.generatedTokens} ms={r2.telemetry.latencyMs:.2f} tok/s={r2.telemetry.tokensPerSec:.1f} cached={r2.telemetry.weightsCached}"
    echo fmt"  MBVM-DB: crc={mbvmCtx.tel.crcVerified} slice={mbvmCtx.tel.sliceLatencyMs:.3f}ms hdc={mbvmCtx.tel.hdcTopPivot}"
    echo "  Sample output: ", r2.text
    quit(0)

  if mode == cmScanAugments:
    let ext = scanTftExtended()
    let loc = loadPtBrLocalization(parentDir(datasetPath) / "ptbr_ddragon.json")
    let traits = if ext.ocrOk: parseTraitsFromOcr(ext.bands.traitLines, loc) else: @[]
    var sc = LobbyScoutState(selfTraits: traits)
    let augScan =
      if ext.ocrOk:
        rankOfferedAugmentChoices(ext.bands.augCardLines, dataset, mbvmCtx.eng, mbvmCtx.hdcIdx, input, loc, sc)
      else:
        AugmentChoiceScanResult()
    if asJson:
      var trArr = newJArray()
      for t in traits:
        trArr.add(%*{"name_pt": t.namePt, "api": t.apiName, "count": t.activeCount})
      var vArr = newJArray()
      for v in augScan.verdicts:
        vArr.add(%*{
          "card": v.slotIdx + 1,
          "name_pt": v.matchedNamePt,
          "name_en": v.matchedNameEn,
          "tier": v.tier,
          "score": v.score,
          "verdict_pt": v.verdictPt,
          "top_comp": v.topComp
        })
      echo pretty(%*{
        "window_found": ext.windowFound,
        "ocr_ok": ext.ocrOk,
        "traits": trArr,
        "augments_active": augScan.active,
        "detected_count": augScan.detectedCount,
        "verdicts": vArr,
        "banner_pt": augScan.bannerPt,
        "err_msg": ext.errMsg
      }, 2)
    else:
      echo fmt"[SCAN AUGMENTS] janela={ext.windowFound} ocr={ext.ocrOk} sinergias={traits.len} cartas={augScan.detectedCount}"
      if augScan.bannerPt.len > 0: echo "  ", augScan.bannerPt
      if ext.errMsg.len > 0: echo "  Obs: ", ext.errMsg
    quit(0)

  if mode == cmSuggestAugments:
    var augList: seq[string] = @[]
    for part in augQueryCsv.split(','):
      let clean = part.strip()
      if clean.len > 0:
        augList.add(clean)
    if augList.len == 0:
      stderr.writeLine "[FAIL-CLOSED] Nenhum aprimoramento informado em --suggest-augments:<csv>"
      quit(1)
    let augRes = suggestByAugments(dataset, mbvmCtx.eng, mbvmCtx.hdcIdx, input, augList, stageArg, 5)
    if augRes.compSuggestions.len == 0:
      stderr.writeLine "[FAIL-CLOSED] Nenhuma equipe encontrada para os aprimoramentos informados."
      quit(1)
    if asJson:
      echo pretty(augmentSuggestionToJson(augRes), 2)
    else:
      echo formatAugmentSuggestionCli(augRes)
      let topSlug = augRes.compSuggestions[0].slug
      let topFound = findCompByQuery(dataset, topSlug)
      if topFound.found:
        let guide = buildTeamGuide(dataset, input, detRes, topFound.comp, 0, dataset.comps.len)
        echo formatTeamGuideCli(guide)
    quit(0)

  if mode == cmTeam:
    let holdingComps = waitAugments and input.selectedAugments.len == 0 and input.augmentChoices.len == 0
    if holdingComps:
      let waitGuide = buildWaitingForAugmentsGuide(dataset, input, computeStageTimersPt(input.stage).summaryPt)
      if asJson:
        var obj = teamGuideToJson(waitGuide)
        obj["waiting_for_augments"] = %true
        echo pretty(obj, 2)
      else:
        echo "[AGUARDANDO 1o APRIMORAMENTO (2-1)] TFT ativo antes do 1o Augment."
        echo "Na escolha de 2-1 o overlay le automaticamente (ou aperte F7 / F5) para liberar as sugestoes."
      quit(0)

    let catalog = buildOrderedCompCatalog(dataset, detRes)
    if catalog.len == 0:
      stderr.writeLine "[FAIL-CLOSED] Dataset vazio sem composicoes."
      quit(1)
    var selComp = catalog[0]
    var selIdx = 0
    if compQuery.len > 0:
      let found = findCompByQuery(dataset, compQuery)
      if not found.found:
        stderr.writeLine "[FAIL-CLOSED] Comp nao encontrada: ", compQuery
        quit(1)
      selComp = found.comp
      for i, c in catalog:
        if engine.normalize(c.slug) == engine.normalize(selComp.slug) or engine.normalize(c.name) == engine.normalize(selComp.name):
          selIdx = i
          break
    var guide = buildTeamGuide(dataset, input, detRes, selComp, selIdx, catalog.len)
    if mbvmCtx.ready:
      discard applyAugmentTipsToGuide(guide, dataset, mbvmCtx.eng, mbvmCtx.hdcIdx, input, mbvmCtx.tel.hdcTopPivot)
    if not noGpu:
      try:
        let eng = initGpuCoach(gpuRoot, modelKind)
        defer: eng.close()
        let prompt = buildTeamAdaptPrompt(input, guide, mbvmCtx.tel.sliceSummary)
        let (gen, _) = eng.generateAdvice(prompt, maxTokens)
        if gen.strip().len > 0:
          guide.aiAdaptation = gen.strip()
      except CatchableError:
        discard
    if asJson:
      echo pretty(teamGuideToJson(guide), 2)
    else:
      echo formatTeamGuideCli(guide)
    quit(0)

  if mode == cmOverlay:
    var eng: GpuCoachEngine = nil
    if not noGpu:
      try:
        eng = initGpuCoach(gpuRoot, modelKind)
      except CatchableError as e:
        stderr.writeLine "[WARN] GPU init failed, starting overlay in deterministic fallback mode: ", e.msg
    defer:
      if eng != nil: eng.close()
    let scr = probePassiveDesktopCapture()
    if not asJson:
      echo fmt"[*] Launching Win32 click-through HUD (screen={scr.width}x{scr.height}, passiveCapture={scr.captured}, mbvm_crc={mbvmCtx.ready})"
    runOverlayLoop(dataset, datasetPath, statePath, eng, maxTokens, mbvmCtx.eng, mbvmCtx.ready, mbvmCtx.sections, mbvmPath, mbvmCtx.hdcIdx, mbvmCtx.histDb, true)
    quit(0)

  # cmAnalyze
  let holdingComps = waitAugments and input.selectedAugments.len == 0 and input.augmentChoices.len == 0
  if holdingComps:
    let waitAdvice = buildWaitingForAugmentsAdvice(input, computeStageTimersPt(input.stage).summaryPt, mbvmCtx.tel)
    if asJson:
      echo pretty(%*{
        "waiting_for_augments": true,
        "target_comp": waitAdvice.targetComp,
        "suggested_comps": [],
        "live_advice": waitAdvice.toJson()
      }, 2)
    else:
      echo "[AGUARDANDO APRIMORAMENTOS] ", waitAdvice.rawAdvice
    quit(0)

  var aiText = ""
  var tel = CoachTelemetry(
    provider: "deterministic-only",
    model: "none",
    deviceName: "CPU",
    fallbackUsed: true
  )
  if not noGpu:
    try:
      let eng = initGpuCoach(gpuRoot, modelKind)
      defer: eng.close()
      let prompt =
        if modelKind == mkBitNet: buildBitNetPrompt(input, detRes)
        else: buildCompactPrompt(input, detRes, mbvmCtx.tel.sliceSummary)
      let (gen, gpuTel) = eng.generateAdvice(prompt, maxTokens)
      aiText = gen
      tel = gpuTel
    except CatchableError as e:
      tel = CoachTelemetry(
        provider: "rx6600-gpu-native",
        model: $modelKind,
        deviceName: "unavailable",
        fallbackUsed: true,
        errorReason: e.msg
      )

  var bestComp = Comp()
  if detRes.candidates.len > 0:
    for c in dataset.comps:
      if engine.normalize(c.slug) == engine.normalize(detRes.candidates[0].slug):
        bestComp = c
        break
  let advice = composeAdvice(input, detRes, aiText, tel, mbvmCtx.tel, bestComp)
  if asJson:
    var sugArr = newJArray()
    for cand in detRes.candidates:
      sugArr.add(%cand.comp)
    let outObj = %*{
      "waiting_for_augments": false,
      "target_comp": advice.targetComp,
      "suggested_comps": sugArr,
      "practice_result": detRes.toJson(),
      "live_advice": advice.toJson()
    }
    echo pretty(outObj, 2)
  else:
    printHumanAdvice(advice, detRes)

when isMainModule:
  main()
