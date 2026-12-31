## MBVM-DB integration layer for TFT GPU AI Overlay.
## Imports directly from C:/Users/kbell/Downloads/mbvm-db/src (csr, hdc, mbvm8k2, slice)
## with zero external dependencies under Nim 2.2+ (--mm:orc).

import std/[algorithm, json, math, memfiles, monotimes, os, sets, streams, strformat, strutils, tables, times]
import csr, hdc, mbvm8k2, slice
import ./models, ./engine

export slice.SlicerEngine

type
  HdcPivotMatch* = object
    comp*: string
    slug*: string
    hammingDist*: int
    similarity*: float64

  TftHdcIndex* = object
    entries*: seq[tuple[comp, slug: string, vec: Hypervector]]

  HistoryRecord* = object
    key*: string
    value*: string
    updatedAt*: int64
    deleted*: bool

  TftHistoryDb* = object
    filePath*: string
    records*: Table[string, HistoryRecord]

const
  HistoryMagic = "NIMDB2"

# --- 1. Meta Graph Compilation into MBVM8K2 (CSR + MMAP + CRC32C) ---

proc compileMetaToMbvm8k2*(dataset: Dataset): tuple[symbols: seq[SymbolEntry], graph: CSRGraph] =
  ## Compiles TFT comps, units, items, and augments into a bidirectional CSR graph.
  var symbols: seq[SymbolEntry] = @[]
  var keyToId = initTable[string, int32]()
  var adj: seq[seq[GraphEdge]] = @[]

  proc ensureNode(key, name, pkg, kind, sig: string, fields: seq[string] = @[]): int32 =
    if keyToId.hasKey(key):
      return keyToId[key]
    let id = int32(symbols.len)
    keyToId[key] = id
    symbols.add(SymbolEntry(
      id: id,
      name: name,
      pkg: pkg,
      kind: kind,
      signature: sig,
      fields: fields
    ))
    adj.add(@[])
    id

  proc addBidir(a, b: int32, rel: RelationType) =
    if a < 0 or b < 0 or a == b: return
    for e in adj[a]:
      if e.target == b and e.rel == rel: return
    adj[a].add(GraphEdge(target: b, rel: rel))
    adj[b].add(GraphEdge(target: a, rel: rel))

  for comp in dataset.comps:
    let compId = ensureNode(
      "comp:" & comp.slug,
      comp.name,
      "comp",
      "type",
      fmt"{comp.name} [{comp.tier} | {comp.playstyle}]",
      @[comp.tier, comp.playstyle]
    )

    for u in comp.coreUnits:
      let cost = unitCost(u.name)
      let uId = ensureNode(
        "unit:" & engine.normalize(u.name),
        u.name,
        "unit",
        "proc",
        fmt"{u.name} ({cost}g)",
        @[fmt"cost:{cost}"]
      )
      addBidir(compId, uId, RelComposition)

    for p in comp.itemPriority:
      let holderId = ensureNode(
        "unit:" & engine.normalize(p.holder),
        p.holder,
        "unit",
        "proc",
        fmt"{p.holder} ({unitCost(p.holder)}g)"
      )
      for it in p.items:
        let itId = ensureNode(
          "item:" & engine.normalize(it),
          it,
          "item",
          "proc",
          it
        )
        addBidir(compId, itId, RelDependency)
        addBidir(holderId, itId, RelDependency)

    for ag in comp.augments:
      let agId = ensureNode(
        "aug:" & engine.normalize(ag),
        ag,
        "augment",
        "proc",
        ag
      )
      addBidir(compId, agId, RelGeneralizes)

    for eu in comp.earlyUnits:
      let euId = ensureNode(
        "unit:" & engine.normalize(eu.name),
        eu.name,
        "unit",
        "proc",
        fmt"{eu.name} ({unitCost(eu.name)}g)"
      )
      addBidir(compId, euId, RelComposition)

    for ou in comp.optionalUnits:
      let ouId = ensureNode(
        "unit:" & engine.normalize(ou.name),
        ou.name,
        "unit",
        "proc",
        fmt"{ou.name} ({unitCost(ou.name)}g)"
      )
      addBidir(compId, ouId, RelComposition)

    for lu in comp.levelUpUnits:
      let luId = ensureNode(
        "unit:" & engine.normalize(lu),
        lu,
        "unit",
        "proc",
        fmt"{lu} ({unitCost(lu)}g)"
      )
      addBidir(compId, luId, RelComposition)

    for car in comp.carousel:
      let itId = ensureNode(
        "item:" & engine.normalize(car),
        car,
        "item",
        "proc",
        car
      )
      addBidir(compId, itId, RelDependency)

    for ac in comp.anomaliedChampions:
      let acId = ensureNode(
        "unit:" & engine.normalize(ac),
        ac,
        "unit",
        "proc",
        fmt"{ac} ({unitCost(ac)}g)"
      )
      addBidir(compId, acId, RelComposition)

    for ap in comp.augmentPriority:
      let apNorm = engine.normalize(ap)
      if apNorm.len > 0:
        let apId = ensureNode(
          "augtype:" & apNorm,
          ap.toUpperAscii(),
          "augtype",
          "proc",
          ap.toUpperAscii()
        )
        addBidir(compId, apId, RelGeneralizes)

  for ag in dataset.augments:
    let k = "aug:" & engine.normalize(ag.name)
    if k.len > 4:
      discard ensureNode(
        k,
        ag.name,
        "augment",
        "proc",
        fmt"{ag.name} [{ag.tier} | {ag.stage}]",
        @[ag.tier, ag.stage, fmt"t{ag.augmentTier}"]
      )

  let graph = initCSRGraph(symbols.len, adj)
  (symbols, graph)

proc verifyMbvm8k2Crc32c*(filePath: string): tuple[ok: bool, sectionsChecked: int, fileBytes: int64, errMsg: string] =
  ## Verifies header bounds and CRC32C checksum for every mapped section (fail-closed).
  if not fileExists(filePath):
    return (false, 0, 0, "MBVM8K2 file not found: " & filePath)

  let sz = getFileSize(filePath)
  var f: Mbvm8k2File
  try:
    f = openMbvm8k2(filePath)
  except CatchableError as e:
    return (false, 0, sz, e.msg)
  defer: f.close()

  if f.header.fileLength != uint64(f.mf.size):
    return (false, 0, sz, fmt"File length mismatch: header={f.header.fileLength} actual={f.mf.size}")
  if f.sections.len == 0:
    return (false, 0, sz, "MBVM8K2 container has 0 sections")

  let baseAddr = cast[uint](f.mf.mem)
  var checked = 0
  for secId, sec in f.sections:
    if sec.offset + sec.length > uint64(f.mf.size):
      return (false, checked, sz, fmt"Section {secId} out of file bounds")
    var computed: uint32 = 0
    if sec.length > 0:
      let p = cast[ptr UncheckedArray[byte]](baseAddr + uint(sec.offset))
      computed = crc32c(toOpenArray(p, 0, int(sec.length) - 1))
    else:
      var empty: array[0, byte]
      computed = crc32c(empty)
    if computed != sec.crc32c:
      return (false, checked, sz, fmt"CRC32C mismatch in section {secId}: expected=0x{sec.crc32c:08X} computed=0x{computed:08X}")
    inc checked

  (true, checked, sz, "")

proc saveMbvm8k2Atomic*(filePath: string, symbols: openArray[SymbolEntry], graph: CSRGraph) =
  ## Crash-safe atomic write: writes .tmp, verifies CRC32C, then atomically renames.
  let dir = parentDir(filePath)
  if dir.len > 0 and not dirExists(dir):
    createDir(dir)
  let tmpPath = filePath & ".tmp"
  saveMbvm8k2(tmpPath, symbols, graph)
  let ver = verifyMbvm8k2Crc32c(tmpPath)
  if not ver.ok:
    if fileExists(tmpPath): removeFile(tmpPath)
    raise newException(ValueError, "Post-write MBVM8K2 CRC32C verification failed: " & ver.errMsg)
  moveFile(tmpPath, filePath)

proc loadVerifiedMbvm8k2*(filePath: string): tuple[engine: SlicerEngine, sectionsChecked: int] =
  ## Verifies CRC32C of all sections via MMAP and loads the CSR SlicerEngine fail-closed.
  let ver = verifyMbvm8k2Crc32c(filePath)
  if not ver.ok:
    raise newException(ValueError, "MBVM8K2 integrity check failed: " & ver.errMsg)
  let loaded = loadMbvm8k2(filePath)
  (buildEngineFromLoaded(loaded), ver.sectionsChecked)

proc ensureMetaMbvm8k2*(dataset: Dataset, filePath: string): tuple[engine: SlicerEngine, sectionsChecked: int, rebuilt: bool] =
  if fileExists(filePath):
    let ver = verifyMbvm8k2Crc32c(filePath)
    if ver.ok:
      let loaded = loadMbvm8k2(filePath)
      return (buildEngineFromLoaded(loaded), ver.sectionsChecked, false)
  let (syms, graph) = compileMetaToMbvm8k2(dataset)
  saveMbvm8k2Atomic(filePath, syms, graph)
  let res = loadVerifiedMbvm8k2(filePath)
  (res.engine, res.sectionsChecked, true)

proc sliceTftContext*(eng: SlicerEngine, anchors: openArray[string], tokenBudget: int = 80): tuple[summary: string, nodeCount: int, latencyMs: float64] =
  ## Executes zero-alloc CSR BFS sliceBudget around anchor units/comps in microseconds.
  let t0 = getMonoTime()
  var seen = initHashSet[int32]()
  var relatedComps: seq[string] = @[]
  var relatedItems: seq[string] = @[]
  var totalNodes = 0

  for anchor in anchors:
    if anchor.strip().len == 0: continue
    let sliced = eng.sliceBudget(anchor, tokenBudget)
    for sym in sliced:
      if not seen.contains(sym.id):
        seen.incl(sym.id)
        inc totalNodes
        if sym.pkg == "comp" and relatedComps.len < 2:
          relatedComps.add(sym.name)
        elif sym.pkg == "item" and relatedItems.len < 3:
          relatedItems.add(sym.name)

  let t1 = getMonoTime()
  let ms = float64((t1 - t0).inNanoseconds) / 1_000_000.0
  var parts: seq[string] = @[]
  if relatedComps.len > 0:
    parts.add("Graph comps: " & relatedComps.join(", "))
  if relatedItems.len > 0:
    parts.add("Key items: " & relatedItems.join(", "))
  var summary = parts.join("; ")
  if summary.len > 130:
    summary = summary[0 ..< 130]
  (summary, totalNodes, ms)

# --- 2. HDC 8K Hypervectors (8192-bit POPCNT similarity & pivot ranking) ---

proc splitMix64(x: var uint64): uint64 {.inline.} =
  x += 0x9E3779B97F4A7C15'u64
  var z = x
  z = (z xor (z shr 30)) * 0xBF58476D1CE4E5B9'u64
  z = (z xor (z shr 27)) * 0x94D049BB133111EB'u64
  z xor (z shr 31)

var gFeatureHvCache = initTable[string, Hypervector]()

proc featureHypervector*(token: string): Hypervector =
  ## Deterministically maps a normalized feature token into an 8,192-bit binary hypervector (memoized).
  if gFeatureHvCache.hasKey(token):
    return gFeatureHvCache[token]
  var h: uint64 = 0xCBF29CE484222325'u64
  for ch in token:
    h = (h xor uint64(ord(ch))) * 0x100000001B3'u64
  if h == 0'u64: h = 0x123456789ABCDEF0'u64
  for w in 0 ..< HdcWords:
    result[w] = splitMix64(h)
  if gFeatureHvCache.len >= 4096:
    gFeatureHvCache.clear()
  gFeatureHvCache[token] = result

proc bundleHypervectors*(vecs: openArray[Hypervector]): Hypervector =
  ## Bit-parallel majority-vote binary superposition across feature hypervectors.
  if vecs.len == 0: return
  if vecs.len == 1: return vecs[0]
  let half = vecs.len div 2
  if vecs.len <= 31:
    for w in 0 ..< HdcWords:
      var c0, c1, c2, c3, c4: uint64
      for v in vecs:
        var carry = v[w]
        var t = c0 xor carry; carry = c0 and carry; c0 = t
        t = c1 xor carry; carry = c1 and carry; c1 = t
        t = c2 xor carry; carry = c2 and carry; c2 = t
        t = c3 xor carry; carry = c3 and carry; c3 = t
        c4 = c4 xor carry
      let cBits = [c0, c1, c2, c3, c4]
      var gt = 0'u64
      var eq = not 0'u64
      for bit in countdown(4, 0):
        if ((half shr bit) and 1) != 0:
          eq = eq and cBits[bit]
        else:
          gt = gt or (eq and cBits[bit])
          eq = eq and (not cBits[bit])
      result[w] = gt or (eq and vecs[0][w])
  else:
    for w in 0 ..< HdcWords:
      var word = 0'u64
      for b in 0 ..< 64:
        let mask = 1'u64 shl b
        var ones = 0
        for v in vecs:
          if (v[w] and mask) != 0'u64: inc ones
        if ones > half or (ones == half and (vecs[0][w] and mask) != 0'u64):
          word = word or mask
      result[w] = word

proc buildHdcIndex*(dataset: Dataset): TftHdcIndex =
  for comp in dataset.comps:
    var vecs: seq[Hypervector] = @[]
    for u in comp.coreUnits:
      vecs.add(featureHypervector("unit:" & engine.normalize(u.name)))
    for p in comp.itemPriority:
      for it in p.items:
        vecs.add(featureHypervector("item:" & engine.normalize(it)))
    for ag in comp.augments:
      let agVec = featureHypervector("aug:" & engine.normalize(ag))
      vecs.add(agVec)
      vecs.add(agVec)
    for ap in comp.augmentPriority:
      vecs.add(featureHypervector("augtype:" & engine.normalize(ap)))
    for car in comp.carousel:
      vecs.add(featureHypervector("item:" & engine.normalize(car)))
    result.entries.add((comp: comp.name, slug: comp.slug, vec: bundleHypervectors(vecs)))

proc rankPivotsHdc*(idx: TftHdcIndex, input: PracticeInput, topK: int = 3): tuple[matches: seq[HdcPivotMatch], latencyMs: float64] =
  let t0 = getMonoTime()
  var qVecs: seq[Hypervector] = @[]
  for u in input.board:
    qVecs.add(featureHypervector("unit:" & engine.normalize(u.name)))
    for it in u.items:
      qVecs.add(featureHypervector("item:" & engine.normalize(it)))
  for u in input.bench:
    qVecs.add(featureHypervector("unit:" & engine.normalize(u.name)))
  for it in input.completedItems:
    qVecs.add(featureHypervector("item:" & engine.normalize(it)))
  for ag in input.selectedAugments:
    qVecs.add(featureHypervector("aug:" & engine.normalize(ag)))

  let qHv = bundleHypervectors(qVecs)
  var allMatches: seq[HdcPivotMatch] = @[]
  for e in idx.entries:
    let dist = hammingDistance(qHv, e.vec)
    let sim = cosineSimilarityEquivalent(qHv, e.vec)
    allMatches.add(HdcPivotMatch(comp: e.comp, slug: e.slug, hammingDist: dist, similarity: sim))

  allMatches.sort(proc(a, b: HdcPivotMatch): int =
    result = cmp(a.hammingDist, b.hammingDist)
    if result == 0: result = cmp(a.comp, b.comp)
  )
  if allMatches.len > topK:
    allMatches.setLen(topK)
  let t1 = getMonoTime()
  (allMatches, float64((t1 - t0).inNanoseconds) / 1_000_000.0)

# --- 3. Crash-Safe Binary Match History DB (NIMDB2 with CRC32C + Compaction) ---

proc encodeHistoryPayload(records: Table[string, HistoryRecord]): seq[byte] =
  proc appendU32(buf: var seq[byte], v: uint32) =
    let a = cast[array[4, byte]](v)
    for b in a: buf.add(b)
  proc appendI64(buf: var seq[byte], v: int64) =
    let a = cast[array[8, byte]](v)
    for b in a: buf.add(b)

  appendU32(result, uint32(records.len))
  for k, rec in records:
    result.add(if rec.deleted: 1'u8 else: 0'u8)
    appendU32(result, uint32(rec.key.len))
    for ch in rec.key: result.add(byte(ch))
    appendU32(result, uint32(rec.value.len))
    for ch in rec.value: result.add(byte(ch))
    appendI64(result, rec.updatedAt)

proc openHistoryDb*(filePath: string): TftHistoryDb =
  ## Loads binary history DB verifying magic header and CRC32C fail-closed.
  result.filePath = filePath
  result.records = initTable[string, HistoryRecord]()
  if not fileExists(filePath):
    return result

  let raw = readFile(filePath)
  if raw.len < 14:
    raise newException(ValueError, "Corrupted NIMDB2 header (too small): " & filePath)
  if raw[0 ..< 6] != HistoryMagic:
    raise newException(ValueError, "Invalid NIMDB2 magic in " & filePath)

  let expectedCrc = cast[ptr uint32](unsafeAddr raw[6])[]
  let payloadLen = cast[ptr uint32](unsafeAddr raw[10])[]
  if 14 + int(payloadLen) != raw.len:
    raise newException(ValueError, "Corrupted NIMDB2 payload length in " & filePath)

  var actualCrc: uint32 = 0
  if payloadLen > 0'u32:
    let p = cast[ptr UncheckedArray[byte]](unsafeAddr raw[14])
    actualCrc = crc32c(toOpenArray(p, 0, int(payloadLen) - 1))
  else:
    var empty: array[0, byte]
    actualCrc = crc32c(empty)

  if actualCrc != expectedCrc:
    raise newException(ValueError, fmt"NIMDB2 CRC32C mismatch: expected=0x{expectedCrc:08X} actual=0x{actualCrc:08X}")

  var pos = 14
  template readU32(): uint32 =
    if pos + 4 > raw.len: raise newException(ValueError, "Unexpected EOF in NIMDB2")
    let v = cast[ptr uint32](unsafeAddr raw[pos])[]
    pos += 4
    v
  template readI64(): int64 =
    if pos + 8 > raw.len: raise newException(ValueError, "Unexpected EOF in NIMDB2")
    let v = cast[ptr int64](unsafeAddr raw[pos])[]
    pos += 8
    v
  template readBytesStr(n: int): string =
    if pos + n > raw.len: raise newException(ValueError, "Unexpected EOF in NIMDB2 string")
    var s = newString(n)
    for i in 0 ..< n: s[i] = raw[pos + i]
    pos += n
    s

  let totalRecs = readU32()
  for _ in 0 ..< int(totalRecs):
    if pos >= raw.len: raise newException(ValueError, "Unexpected EOF in NIMDB2 record")
    let delFlag = (uint8(raw[pos]) != 0'u8)
    inc pos
    let kLen = int(readU32())
    let key = readBytesStr(kLen)
    let vLen = int(readU32())
    let val = readBytesStr(vLen)
    let ts = readI64()
    result.records[key] = HistoryRecord(key: key, value: val, updatedAt: ts, deleted: delFlag)

proc set*(db: var TftHistoryDb, key, value: string) =
  db.records[key] = HistoryRecord(
    key: key,
    value: value,
    updatedAt: getTime().toUnix(),
    deleted: false
  )

proc get*(db: TftHistoryDb, key: string): tuple[found: bool, value: string] =
  if db.records.hasKey(key) and not db.records[key].deleted:
    return (true, db.records[key].value)
  (false, "")

proc delete*(db: var TftHistoryDb, key: string): bool =
  if db.records.hasKey(key) and not db.records[key].deleted:
    db.records[key].deleted = true
    return true
  false

proc activeCount*(db: TftHistoryDb): int =
  for _, rec in db.records:
    if not rec.deleted: inc result

proc saveAtomic*(db: TftHistoryDb) =
  let dir = parentDir(db.filePath)
  if dir.len > 0 and not dirExists(dir):
    createDir(dir)

  let payload = encodeHistoryPayload(db.records)
  let crc =
    if payload.len > 0: crc32c(payload)
    else:
      var empty: array[0, byte]
      crc32c(empty)
  let payloadLen = uint32(payload.len)

  let tmpPath = db.filePath & ".tmp"
  var fs = newFileStream(tmpPath, fmWrite)
  if fs == nil:
    raise newException(IOError, "Failed to open NIMDB2 temp file for write: " & tmpPath)
  fs.write(HistoryMagic)
  var c = crc
  var l = payloadLen
  fs.writeData(addr c, 4)
  fs.writeData(addr l, 4)
  if payload.len > 0:
    fs.writeData(unsafeAddr payload[0], payload.len)
  fs.flush()
  fs.close()

  # Verify temp file before atomic swap
  discard openHistoryDb(tmpPath)
  moveFile(tmpPath, db.filePath)

proc compact*(db: var TftHistoryDb): tuple[beforeBytes, afterBytes: int64, removedCount: int] =
  ## Reclaims disk space by purging tombstoned records and atomically rewriting NIMDB2.
  let beforeSz = if fileExists(db.filePath): getFileSize(db.filePath) else: 0'i64
  var cleaned = initTable[string, HistoryRecord]()
  var removed = 0
  for k, rec in db.records:
    if rec.deleted:
      inc removed
    else:
      cleaned[k] = rec
  db.records = cleaned
  db.saveAtomic()
  let afterSz = if fileExists(db.filePath): getFileSize(db.filePath) else: 0'i64
  (beforeSz, afterSz, removed)

# --- 4. MBVM-DB Augment Catalog Search & Augment-Driven Comp Advisor ---

type
  AugmentEval* = object
    query*: string
    matchedName*: string
    tier*: string
    augmentTierPt*: string
    stage*: string
    verdictPt*: string
    matchingComps*: seq[string]

  AugmentCompSuggestion* = object
    comp*: string
    slug*: string
    tier*: string
    playstyle*: string
    score*: int
    matchedAugments*: seq[string]
    matchedAugTypes*: seq[string]
    hdcSimilarity*: float64
    csrHits*: int
    reasonPt*: string

  AugmentSuggestionResult* = object
    inputAugments*: seq[string]
    stage*: string
    latencyMs*: float64
    augmentRanking*: seq[AugmentEval]
    compSuggestions*: seq[AugmentCompSuggestion]

proc augmentTierLabelPt*(t: int64): string =
  case t
  of 1: "Prata"
  of 2: "Ouro"
  of 3: "Prismatico"
  else: "Geral"

proc tierScoreVal(tier: string): int =
  case tier.strip().toUpperAscii()
  of "S": 4
  of "A": 3
  of "B": 2
  of "C": 1
  else: 0

proc stripAugTierSuffix(s: string): string =
  result = s.strip().toLowerAscii()
  if not result.endsWith(" of gold"):
    for suf in [" gold", " silver", " prismatic", " iii", " ii", " i"]:
      if result.endsWith(suf) and result.len > suf.len:
        result = result[0 ..< result.len - suf.len]
        break
  if not result.endsWith("ofgold"):
    for suf in ["gold", "silver", "prismatic"]:
      if result.endsWith(suf) and result.len > suf.len:
        result = result[0 ..< result.len - suf.len]
        break

proc inferAugCategoryTags*(name, apiName: string): seq[string] =
  let low = (name & " " & apiName).toLowerAscii()
  let econBase = stripAugTierSuffix(name) & " " & stripAugTierSuffix(apiName)
  if "gold" in econBase or "econ" in low or "treasure" in low or "hedge" in low or "invest" in low or
     "spoils" in low or "spoon" in low or "gamble" in low or "commerce" in low or "capital" in low or
     "levelup" in low or "shopping" in low or "rich" in low or "ticket" in low or "patient" in low:
    result.add("ECON")
  if "item" in low or "smith" in low or "wand" in low or "sword" in low or "belt" in low or
     "glove" in low or "pandora" in low or "grabbag" in low or "forge" in low or "relic" in low or
     "component" in low or "anvil" in low:
    result.add("ITEMS")
  if "crown" in low or "crest" in low or "circlet" in low or "emblem" in low or "trait" in low or
     "tour" in low or "branching" in low:
    result.add("EMBLEM")
  if "cybernetic" in low or "ascension" in low or "cannon" in low or "blessing" in low or
     "lotus" in low or "stats" in low or "giant" in low or "line" in low or "healing" in low:
    result.add("COMBAT")

proc sameAlnumIgnoreCase(a, b: string): bool {.inline.} =
  var i = 0
  var j = 0
  while i < a.len or j < b.len:
    while i < a.len and not (a[i] in {'a'..'z', 'A'..'Z', '0'..'9'}): inc i
    while j < b.len and not (b[j] in {'a'..'z', 'A'..'Z', '0'..'9'}): inc j
    if i >= a.len or j >= b.len:
      return i >= a.len and j >= b.len
    let ca = if a[i] in {'A'..'Z'}: chr(ord(a[i]) + 32) else: a[i]
    let cb = if b[j] in {'A'..'Z'}: chr(ord(b[j]) + 32) else: b[j]
    if ca != cb: return false
    inc i
    inc j
  true

proc resolveAugmentRecordUncached(dataset: Dataset, rawQuery, stage: string): tuple[found: bool, rec: AugmentRecord] =
  let q = engine.normalize(rawQuery)
  if q.len == 0:
    return (false, AugmentRecord())
  let stLow = stage.strip().toLowerAscii()
  var bestScore = -1
  # Pass 1: Zero-allocation exact alphanumeric match
  for ag in dataset.augments:
    if sameAlnumIgnoreCase(ag.name, q) or sameAlnumIgnoreCase(ag.apiName, q):
      let stBonus = if stLow.len > 0 and cmpIgnoreCase(ag.stage, stLow) == 0: 15 else: 0
      let sc = 100 + stBonus + tierScoreVal(ag.tier) * 3
      if sc > bestScore:
        bestScore = sc
        result = (true, ag)
  if result.found or q.len < 3:
    return result

  # Pass 2: Substring fallback only when exact match is absent
  for ag in dataset.augments:
    var matchLvl = 0
    let nName = engine.normalize(ag.name)
    if q in nName:
      matchLvl = 50
    elif nName.len >= 3 and nName in q:
      matchLvl = 30
    else:
      let nApi = engine.normalize(ag.apiName)
      if q in nApi:
        matchLvl = 50
    if matchLvl == 0: continue
    let stBonus = if stLow.len > 0 and cmpIgnoreCase(ag.stage, stLow) == 0: 15 else: 0
    let sc = matchLvl + stBonus + tierScoreVal(ag.tier) * 3
    if sc > bestScore:
      bestScore = sc
      result = (true, ag)

type
  CompSuggestCache = object
    normName: string
    normSlug: string
    augNorms: seq[string]
    augPriosUp: seq[string]
    coreUnitNorms: seq[string]
    augSet: HashSet[string]

var gResolveAugCache = initTable[string, tuple[found: bool, rec: AugmentRecord]]()
var gCsrAnchorHitsCache = initTable[string, seq[string]]()
var gCompCache: seq[CompSuggestCache] = @[]
var gCompCacheKey = -1

proc resolveAugmentRecord(dataset: Dataset, rawQuery, stage: string): tuple[found: bool, rec: AugmentRecord] =
  ## Memoized resolver: the dataset is immutable for the process lifetime, so
  ## repeated advisor queries reuse the previous resolution (steady-state P99).
  let key = $dataset.comps.len & '\x00' & $dataset.augments.len & '\x00' & stage & '\x00' & rawQuery
  if gResolveAugCache.hasKey(key):
    return gResolveAugCache[key]
  result = resolveAugmentRecordUncached(dataset, rawQuery, stage)
  gResolveAugCache[key] = result

proc searchAugmentsCatalog*(dataset: Dataset, query: string, limit: int = 40): seq[AugmentRecord] =
  ## Deduplicates Set 19 augments keeping highest tier, filters by substring, sorted by tier desc then name asc.
  let q = engine.normalize(query)
  var bestByKey = initTable[string, AugmentRecord]()
  for ag in dataset.augments:
    let k = engine.normalize(ag.name)
    if k.len == 0: continue
    if q.len > 0 and (not (q in k)) and (not (q in engine.normalize(ag.apiName))):
      continue
    if not bestByKey.hasKey(k) or tierScoreVal(ag.tier) > tierScoreVal(bestByKey[k].tier):
      bestByKey[k] = ag

  for _, v in bestByKey:
    result.add(v)
  result.sort(proc(a, b: AugmentRecord): int =
    result = cmp(tierScoreVal(b.tier), tierScoreVal(a.tier))
    if result == 0: result = cmp(a.name, b.name)
  )
  if limit > 0 and result.len > limit:
    result.setLen(limit)

proc suggestByAugments*(dataset: Dataset, eng: SlicerEngine, hdcIdx: TftHdcIndex, input: PracticeInput,
                        augments: openArray[string], stage: string = "", topK: int = 5,
                        histBonus: Table[string, float64] = initTable[string, float64](),
                        contestedPenalties: Table[string, float64] = initTable[string, float64]()): AugmentSuggestionResult =
  ## Fail-closed MBVM-DB (CSR + HDC 8K POPCNT) augment evaluator & team advisor (P99 <= 2.0ms).
  let t0 = getMonoTime()
  result.stage = if stage.strip().len > 0: stage.strip() else: input.stage

  var cleanQueries: seq[string] = @[]
  var seenQ = initHashSet[string]()
  for raw in augments:
    let trimmed = raw.strip()
    let norm = engine.normalize(trimmed)
    if norm.len > 0 and not seenQ.contains(norm):
      seenQ.incl(norm)
      cleanQueries.add(trimmed)
  result.inputAugments = cleanQueries

  if cleanQueries.len == 0 or dataset.comps.len == 0:
    result.latencyMs = float64((getMonoTime() - t0).inNanoseconds) / 1_000_000.0
    return result

  # Pre-normalized per-comp lookup tables (dataset is immutable): eliminates per-query
  # string normalization and enables O(1) augment membership checks (steady-state P99 budget).
  if gCompCacheKey != dataset.comps.len or gCompCache.len != dataset.comps.len:
    gCompCache.setLen(0)
    for comp in dataset.comps:
      var entry = CompSuggestCache(normName: engine.normalize(comp.name), normSlug: engine.normalize(comp.slug))
      for ag in comp.augments:
        let na = engine.normalize(ag)
        entry.augNorms.add(na)
        if na.len > 0: entry.augSet.incl(na)
      for ap in comp.augmentApiNames:
        let nap = engine.normalize(ap)
        if nap.len > 0: entry.augSet.incl(nap)
      for pr in comp.augmentPriority:
        entry.augPriosUp.add(pr.strip().toUpperAscii())
      for u in comp.coreUnits:
        entry.coreUnitNorms.add(engine.normalize(u.name))
      gCompCache.add(entry)
    gCompCacheKey = dataset.comps.len

  var qVecs: seq[Hypervector] = @[]
  for u in input.board:
    qVecs.add(featureHypervector("unit:" & engine.normalize(u.name)))
  for it in input.completedItems:
    qVecs.add(featureHypervector("item:" & engine.normalize(it)))

  var csrCompHits = initCountTable[string]()
  var queryMatchNames: seq[string] = @[]
  var queryMatchNorms: seq[string] = @[]
  var queryRawNorms: seq[string] = @[]
  var queryApiNorms: seq[string] = @[]
  var queryExactFound: seq[bool] = @[]
  var queryCategories: seq[string] = @[]
  var evalList: seq[tuple[ev: AugmentEval, sortScore: int]] = @[]
  var primaryCsrAnchor = ""
  var primaryTierScore = -1

  for qRaw in cleanQueries:
    let resRec = resolveAugmentRecord(dataset, qRaw, result.stage)
    let matchedName = if resRec.found: resRec.rec.name else: qRaw
    let recTier = if resRec.found and resRec.rec.tier.len > 0: resRec.rec.tier else: "B"
    let recStage = if resRec.found and resRec.rec.stage.len > 0: resRec.rec.stage else: "All"
    let recAugTierPt = if resRec.found: augmentTierLabelPt(resRec.rec.augmentTier) else: "Geral"
    let recApi = if resRec.found: resRec.rec.apiName else: qRaw
    queryMatchNames.add(matchedName)
    let nMatch = engine.normalize(matchedName)
    let nQuery = engine.normalize(qRaw)
    let nApi = engine.normalize(recApi)
    queryMatchNorms.add(nMatch)
    queryRawNorms.add(nQuery)
    queryApiNorms.add(nApi)
    queryExactFound.add(resRec.found)

    let augVec = featureHypervector("aug:" & nMatch)
    qVecs.add(augVec)
    qVecs.add(augVec)

    let cats = inferAugCategoryTags(matchedName, recApi)
    for cat in cats:
      if not (cat in queryCategories):
        queryCategories.add(cat)
      qVecs.add(featureHypervector("augtype:" & engine.normalize(cat)))

    let tv = tierScoreVal(recTier)
    if tv > primaryTierScore:
      primaryTierScore = tv
      primaryCsrAnchor = matchedName

    var matchingCompNames: seq[string] = @[]
    for cIdx in 0 ..< dataset.comps.len:
      var hitsComp = (nMatch.len > 0 and gCompCache[cIdx].augSet.contains(nMatch)) or
                     (nQuery.len > 0 and gCompCache[cIdx].augSet.contains(nQuery)) or
                     (nApi.len > 0 and gCompCache[cIdx].augSet.contains(nApi))
      if not hitsComp and (not resRec.found) and nMatch.len >= 4:
        for agNorm in gCompCache[cIdx].augNorms:
          if nMatch in agNorm:
            hitsComp = true
            break
      if hitsComp:
        matchingCompNames.add(dataset.comps[cIdx].name)

    let sortSc = tv * 30 + matchingCompNames.len * 4
    evalList.add((
      ev: AugmentEval(
        query: qRaw,
        matchedName: matchedName,
        tier: recTier,
        augmentTierPt: recAugTierPt,
        stage: recStage,
        verdictPt: "",
        matchingComps: matchingCompNames
      ),
      sortScore: sortSc
    ))

  if primaryCsrAnchor.len > 0:
    let anchorKey = $eng.symbols.len & '\x00' & primaryCsrAnchor
    if gCsrAnchorHitsCache.hasKey(anchorKey):
      for cname in gCsrAnchorHitsCache[anchorKey]:
        csrCompHits.inc(cname)
    else:
      var cachedComps: seq[string] = @[]
      let sliced = eng.slice(primaryCsrAnchor, maxDepth = 1)
      for sym in sliced:
        if sym.pkg == "comp":
          let nName = engine.normalize(sym.name)
          cachedComps.add(nName)
          csrCompHits.inc(nName)
      if gCsrAnchorHitsCache.len >= 512:
        gCsrAnchorHitsCache.clear()
      gCsrAnchorHitsCache[anchorKey] = cachedComps

  evalList.sort(proc(a, b: tuple[ev: AugmentEval, sortScore: int]): int =
    result = cmp(b.sortScore, a.sortScore)
    if result == 0: result = cmp(a.ev.matchedName, b.ev.matchedName)
  )
  for idx, item in evalList:
    var ev = item.ev
    let tv = tierScoreVal(ev.tier)
    ev.verdictPt =
      if idx == 0: "MELHOR"
      elif tv >= 3 or ev.matchingComps.len >= 2: "ALTERNATIVA"
      else: "EVITAR"
    result.augmentRanking.add(ev)

  let qHv = bundleHypervectors(qVecs)
  let alignedHdc = (hdcIdx.entries.len == dataset.comps.len)
  var hdcSimBySlug: Table[string, float64]
  if not alignedHdc:
    hdcSimBySlug = initTable[string, float64]()
    for e in hdcIdx.entries:
      hdcSimBySlug[engine.normalize(e.slug)] = cosineSimilarityEquivalent(qHv, e.vec)

  var ownedUnits = initHashSet[string]()
  for u in input.board: ownedUnits.incl(engine.normalize(u.name))
  for u in input.bench: ownedUnits.incl(engine.normalize(u.name))

  var rankedComps = newSeqOfCap[tuple[sug: AugmentCompSuggestion, ownedHits, histDelta, contestedDelta: int]](dataset.comps.len)
  for cIdx in 0 ..< dataset.comps.len:
    var sc = tierBaseline(dataset.comps[cIdx].tier)
    var matchedAugs: seq[string] = @[]
    for idx, qName in queryMatchNames:
      let nM = queryMatchNorms[idx]
      let nQ = queryRawNorms[idx]
      let nA = queryApiNorms[idx]
      var hasAug = (nM.len > 0 and gCompCache[cIdx].augSet.contains(nM)) or
                   (nQ.len > 0 and gCompCache[cIdx].augSet.contains(nQ)) or
                   (nA.len > 0 and gCompCache[cIdx].augSet.contains(nA))
      if not hasAug and (not queryExactFound[idx]) and nM.len >= 4:
        for agNorm in gCompCache[cIdx].augNorms:
          if nM in agNorm:
            hasAug = true
            break
      if hasAug and not (qName in matchedAugs):
        matchedAugs.add(qName)
        sc += 40

    var matchedTypes: seq[string] = @[]
    for apUp in gCompCache[cIdx].augPriosUp:
      if apUp in queryCategories and not (apUp in matchedTypes):
        matchedTypes.add(apUp)
        sc += 12

    let csrCount = csrCompHits.getOrDefault(gCompCache[cIdx].normName, 0)
    sc += min(3, csrCount) * 8

    let sim =
      if alignedHdc: cosineSimilarityEquivalent(qHv, hdcIdx.entries[cIdx].vec)
      else: hdcSimBySlug.getOrDefault(engine.normalize(dataset.comps[cIdx].slug), 0.5)
    sc += int(round(sim * 25.0))

    var ownedHits = 0
    for uNorm in gCompCache[cIdx].coreUnitNorms:
      if ownedUnits.contains(uNorm):
        inc ownedHits
    sc += ownedHits * 3

    var histDelta = 0
    if histBonus.len > 0:
      var hVal = histBonus.getOrDefault("comp:" & gCompCache[cIdx].normSlug, 0.0)
      if hVal == 0.0:
        hVal = histBonus.getOrDefault("comp:" & gCompCache[cIdx].normName, 0.0)
      for idx in 0 ..< queryMatchNorms.len:
        let nM = queryMatchNorms[idx]
        if gCompCache[cIdx].augSet.contains(nM):
          hVal += histBonus.getOrDefault("aug:" & nM, 0.0)
      histDelta = int(round(hVal))
      sc += histDelta

    var contestedDelta = 0
    if contestedPenalties.len > 0:
      var cPen = contestedPenalties.getOrDefault(gCompCache[cIdx].normSlug, 0.0)
      if cPen == 0.0:
        cPen = contestedPenalties.getOrDefault(gCompCache[cIdx].normName, 0.0)
      contestedDelta = int(round(cPen))
      sc += contestedDelta

    rankedComps.add((
      sug: AugmentCompSuggestion(
        comp: dataset.comps[cIdx].name,
        slug: dataset.comps[cIdx].slug,
        tier: dataset.comps[cIdx].tier,
        playstyle: dataset.comps[cIdx].playstyle,
        score: sc,
        matchedAugments: matchedAugs,
        matchedAugTypes: matchedTypes,
        hdcSimilarity: sim,
        csrHits: csrCount,
        reasonPt: ""
      ),
      ownedHits: ownedHits,
      histDelta: histDelta,
      contestedDelta: contestedDelta
    ))

  rankedComps.sort(proc(a, b: tuple[sug: AugmentCompSuggestion, ownedHits, histDelta, contestedDelta: int]): int =
    result = cmp(b.sug.score, a.sug.score)
    if result == 0: result = cmp(b.sug.matchedAugments.len, a.sug.matchedAugments.len)
    if result == 0: result = cmp(a.sug.comp, b.sug.comp)
  )
  let lim = if topK > 0: min(topK, rankedComps.len) else: rankedComps.len
  for i in 0 ..< lim:
    var item = rankedComps[i].sug
    let oHits = rankedComps[i].ownedHits
    let hDelta = rankedComps[i].histDelta
    let cDelta = rankedComps[i].contestedDelta
    var parts: seq[string] = @[]
    if item.matchedAugments.len > 0:
      parts.add("Augments diretos: " & item.matchedAugments.join(", "))
    if item.matchedAugTypes.len > 0:
      parts.add("Prioridade: " & item.matchedAugTypes.join("/"))
    if item.csrHits > 0:
      parts.add(fmt"Grafo CSR ({item.csrHits} conexoes)")
    if oHits > 0:
      parts.add(fmt"{oHits} pecas na mesa")
    if hDelta != 0:
      let signStr = if hDelta > 0: "+" else: ""
      parts.add(fmt"Historico: {signStr}{hDelta}")
    if cDelta < 0:
      parts.add(fmt"Contestado ({cDelta})")
    if parts.len == 0:
      parts.add(fmt"Tier {item.tier} | {item.playstyle}")
    item.reasonPt = parts.join(" | ")
    result.compSuggestions.add(item)

  let t1 = getMonoTime()
  result.latencyMs = float64((t1 - t0).inNanoseconds) / 1_000_000.0

proc augmentSuggestionToJson*(r: AugmentSuggestionResult): JsonNode =
  var rankArr = newJArray()
  for ev in r.augmentRanking:
    rankArr.add(%*{
      "query": ev.query,
      "matched_name": ev.matchedName,
      "tier": ev.tier,
      "augment_tier_pt": ev.augmentTierPt,
      "stage": ev.stage,
      "verdict_pt": ev.verdictPt,
      "matching_comps": ev.matchingComps
    })
  var compsArr = newJArray()
  for cs in r.compSuggestions:
    compsArr.add(%*{
      "comp": cs.comp,
      "slug": cs.slug,
      "tier": cs.tier,
      "playstyle": cs.playstyle,
      "score": cs.score,
      "matched_augments": cs.matchedAugments,
      "matched_aug_types": cs.matchedAugTypes,
      "hdc_similarity": cs.hdcSimilarity,
      "csr_hits": cs.csrHits,
      "reason_pt": cs.reasonPt
    })
  %*{
    "input_augments": r.inputAugments,
    "stage": r.stage,
    "latency_ms": r.latencyMs,
    "augment_ranking": rankArr,
    "comp_suggestions": compsArr
  }

proc formatAugmentSuggestionCli*(r: AugmentSuggestionResult): string =
  var lines: seq[string] = @[]
  lines.add("================================================================================")
  lines.add(fmt" SUGESTAO POR APRIMORAMENTOS (MBVM-DB CSR + HDC 8K) | Estagio {r.stage} | {r.latencyMs:.3f} ms")
  lines.add("================================================================================")
  lines.add(" AVALIACAO DOS APRIMORAMENTOS:")
  for ev in r.augmentRanking:
    let compsTxt = if ev.matchingComps.len > 0: ev.matchingComps.join(", ") else: "Flex geral"
    lines.add(fmt"  - [{ev.verdictPt:<11}] {ev.matchedName} (Tier {ev.tier} | {ev.augmentTierPt} | {ev.stage}) -> {compsTxt}")
  lines.add("")
  lines.add(" TOP EQUIPES SUGERIDAS:")
  for i, cs in r.compSuggestions:
    lines.add(fmt"  #{i + 1} {cs.comp} [Tier {cs.tier} | {cs.playstyle}] | Score {cs.score} | HDC {cs.hdcSimilarity:.3f} -> {cs.reasonPt}")
  lines.add("================================================================================")
  lines.join("\n")
