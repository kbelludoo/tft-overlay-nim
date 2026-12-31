## VRAM-resident GPU AI Coach engine for AMD Radeon RX 6600 (gfx1032)
## Directly integrates Persistent Cooperative Megakernels from
## C:\gpu.
## Strictly fail-closed (no quit() / no unhandled panics / zero OpenCL leaks).

import std/[monotimes, os, streams, strformat, strutils, tables, times, unicode]
import ./models, ./engine, ./opencl_api

const
  MaxGpuContext* = 512
  DefaultGpuRoot* = r"C:\gpu"

type
  GpuModelKind* = enum
    mkBitNet = "bitnet"
    mkFalcon3 = "falcon3"
    mkTinyLlama = "tinyllama"

  GgufMeta* = object
    tokens*: seq[string]
    scores*: seq[float32]
    tokenTypes*: seq[uint32]
    tokMap*: Table[string, int32]
    merges*: Table[string, int]
    tensors*: Table[string, tuple[offset, elems: uint64]]
    dataOffset*: uint64
    fileSize*: uint64
    bosToken*: int32
    eosToken*: int32
    eosToken2*: int32
    addSpacePrefix*: bool

  PersistentStateF3 = object
    current_token, token_position, max_tokens, eos_token, generation_finished: int32
    prompt_len, generated_count, total_engine_dispatches: int32
    bar_count, bar_sense, timed_out, reserved: int32

  PersistentStateBN = object
    current_token, token_position, max_tokens, eos_token, eos_token2: int32
    generation_finished, prompt_len, generated_count, total_engine_dispatches: int32
    bar_count, bar_sense, timed_out: int32

  TinyLayoutStruct = object
    off_embd, off_out_norm, off_lm_head: uint64
    attn_norm, attn_q, attn_k, attn_v, attn_out: array[22, uint64]
    ffn_norm, ffn_gate, ffn_up, ffn_down: array[22, uint64]

  BitNetLayoutStruct = object
    off_embd, off_out_norm: uint64
    attn_norm, attn_sub_norm: array[30, uint64]
    attn_q, attn_q_sc, attn_k, attn_k_sc, attn_v, attn_v_sc, attn_out, attn_out_sc: array[30, uint64]
    ffn_norm, ffn_sub_norm: array[30, uint64]
    ffn_gate, ffn_gate_sc, ffn_up, ffn_up_sc, ffn_down, ffn_down_sc: array[30, uint64]

  Falcon3LayoutStruct = object
    off_embd, off_out_norm, off_lm_head: uint64
    attn_norm: array[28, uint64]
    attn_q, attn_q_sc, attn_k, attn_k_sc, attn_v, attn_v_sc, attn_out, attn_out_sc: array[28, uint64]
    ffn_norm: array[28, uint64]
    ffn_gate, ffn_gate_sc, ffn_up, ffn_up_sc, ffn_down, ffn_down_sc: array[28, uint64]

  GpuCoachEngine* = ref object
    modelKind*: GpuModelKind
    gpuRoot*: string
    deviceName*: string
    wgs*: int32
    dev: cl_device_id
    ctx: cl_context
    hq: cl_command_queue
    prog: cl_program
    kPers: cl_kernel
    wBuf, bufAr, bufLy, bufSt, bufIO: cl_mem
    clPath, kernelName: string
    meta*: GgufMeta
    b2u: array[256, string]
    u2b: Table[string, uint8]
    inferenceCount*: int
    closed*: bool

var
  gOpenclAllocs = 0
  gOpenclReleases = 0

proc openclAllocCount*(): int = gOpenclAllocs
proc openclReleaseCount*(): int = gOpenclReleases
proc openclLiveObjects*(): int = gOpenclAllocs - gOpenclReleases

proc defaultMaxTokens*(kind: GpuModelKind): int32 =
  ## Conservative defaults to stay comfortably below Windows GPU TDR (~2s) while allowing complete sentences.
  case kind
  of mkFalcon3: 28'i32
  of mkBitNet: 64'i32
  of mkTinyLlama: 64'i32

proc parseModelKind*(raw: string): GpuModelKind =
  case raw.strip().toLowerAscii()
  of "bitnet", "bitnet2b": mkBitNet
  of "falcon3", "falcon": mkFalcon3
  of "tinyllama", "tiny": mkTinyLlama
  else:
    raise newException(ValueError, "Unknown GPU model: " & raw)

proc modelPaths*(gpuRoot: string, kind: GpuModelKind): tuple[ggufPath, clPath, kernelName: string, defaultWgs: int32] =
  case kind
  of mkBitNet:
    (
      gpuRoot / "models" / "bitnet-b1.58-2B-4T.i2_s.gguf",
      gpuRoot / "GPU-LLM-011" / "kernels" / "f3_persistent_bitnet2b.cl",
      "persistent_bitnet2b_megakernel",
      84'i32
    )
  of mkFalcon3:
    (
      gpuRoot / "models" / "falcon3-7b-instruct.i2_s.gguf",
      gpuRoot / "GPU-LLM-011" / "kernels" / "f3_persistent_falcon3.cl",
      "persistent_falcon3_megakernel",
      56'i32
    )
  of mkTinyLlama:
    (
      gpuRoot / "models" / "tinyllama-1.1b-chat-v1.0.Q8_0.gguf",
      gpuRoot / "GPU-LLM-011" / "kernels" / "f3_persistent_tinyllama.cl",
      "persistent_tinyllama_megakernel",
      56'i32
    )

proc validateTokenBudget*(promptLen: int, maxNew: int32, ctxLimit: int = MaxGpuContext): tuple[ok: bool, clampedNew: int32, errMsg: string] =
  ## Fail-closed enforcement of MAX_CONTEXT = 512.
  if promptLen < 1:
    return (false, 0'i32, "Prompt encoded to 0 tokens (min 1 required)")
  if promptLen >= ctxLimit:
    return (false, 0'i32, fmt"Prompt length {promptLen} >= context limit {ctxLimit}")
  if maxNew < 1:
    return (false, 0'i32, fmt"max_tokens must be >= 1 (got {maxNew})")
  let remaining = int32(ctxLimit - promptLen)
  let safeNew = min(maxNew, remaining)
  if safeNew < 1:
    return (false, 0'i32, "No context budget remaining for generation")
  (true, safeNew, "")

proc readStr(s: Stream): string =
  let n = s.readUint64()
  if n > 64_000_000'u64:
    raise newException(ValueError, "GGUF string length exceeds safety bound")
  result = newString(n)
  if n > 0:
    let got = s.readData(addr result[0], int(n))
    if got != int(n):
      raise newException(IOError, "Unexpected EOF reading GGUF string")

proc skipVal(s: Stream, vt: uint32) =
  case vt
  of 0, 1, 7: discard s.readUint8()
  of 2, 3: discard s.readUint16()
  of 4, 5, 6: discard s.readUint32()
  of 8: discard readStr(s)
  of 9:
    let et = s.readUint32()
    let ec = s.readUint64()
    for _ in 0 ..< int(ec):
      skipVal(s, et)
  of 10, 11, 12: discard s.readUint64()
  else:
    raise newException(ValueError, "Invalid GGUF metadata value type: " & $vt)

proc loadGgufMeta*(path: string, defBos, defEos, defEos2: int32): GgufMeta =
  if not fileExists(path):
    raise newException(IOError, "GGUF model not found: " & path)
  var s = openFileStream(path, fmRead)
  if s == nil:
    raise newException(IOError, "Failed to open GGUF stream: " & path)
  defer: s.close()

  let magic = s.readStr(4)
  if magic != "GGUF":
    raise newException(ValueError, "Invalid GGUF magic in " & path)
  discard s.readUint32()
  let nt = s.readUint64()
  let nkv = s.readUint64()
  result.bosToken = defBos
  result.eosToken = defEos
  result.eosToken2 = defEos2
  result.addSpacePrefix = true
  result.tokMap = initTable[string, int32]()
  result.merges = initTable[string, int]()
  result.tensors = initTable[string, tuple[offset, elems: uint64]]()

  for _ in 0 ..< int(nkv):
    let k = readStr(s)
    let vt = s.readUint32()
    if k == "tokenizer.ggml.tokens":
      discard s.readUint32()
      let ec = s.readUint64()
      for i in 0 ..< int(ec):
        let tv = readStr(s)
        result.tokens.add(tv)
        result.tokMap[tv] = int32(i)
    elif k == "tokenizer.ggml.scores":
      discard s.readUint32()
      let ec = s.readUint64()
      for _ in 0 ..< int(ec):
        result.scores.add(s.readFloat32())
    elif k == "tokenizer.ggml.token_type":
      discard s.readUint32()
      let ec = s.readUint64()
      for _ in 0 ..< int(ec):
        result.tokenTypes.add(s.readUint32())
    elif k == "tokenizer.ggml.merges":
      discard s.readUint32()
      let ec = s.readUint64()
      for i in 0 ..< int(ec):
        result.merges[readStr(s)] = i
    elif k == "tokenizer.ggml.add_space_prefix":
      result.addSpacePrefix = (s.readUint8() != 0'u8)
    elif k == "tokenizer.ggml.bos_token_id":
      result.bosToken = int32(s.readUint32())
    elif k == "tokenizer.ggml.eos_token_id":
      result.eosToken = int32(s.readUint32())
    else:
      skipVal(s, vt)

  for _ in 0 ..< int(nt):
    let nm = readStr(s)
    let nd = s.readUint32()
    var el = 1'u64
    for _ in 0 ..< int(nd):
      el *= s.readUint64()
    discard s.readUint32()
    result.tensors[nm] = (s.readUint64(), el)

  result.dataOffset = ((uint64(s.getPosition()) + 31'u64) div 32'u64) * 32'u64
  result.fileSize = uint64(getFileSize(path))

proc buildB2U(): array[256, string] =
  var cp = 256
  for b in 0 .. 255:
    if (b >= 33 and b <= 126) or (b >= 161 and b <= 172) or (b >= 174 and b <= 255):
      result[b] = Rune(b).toUTF8()
    else:
      result[b] = Rune(cp).toUTF8()
      cp.inc

proc isBpeLetter(r: Rune): bool = isAlpha(r)
proc isBpeDigit(r: Rune): bool = r.int32 >= ord('0') and r.int32 <= ord('9')
proc isBpeWs(r: Rune): bool = r.int32 in [9, 10, 11, 12, 13, 32]

proc collectSpecialTokens(m: GgufMeta): seq[string] =
  for i, tt in m.tokenTypes:
    if tt == 3'u32 and i < m.tokens.len and m.tokens[i].len > 0:
      result.add(m.tokens[i])

proc preTokenizeBpe(seg: string): seq[string] =
  let runes = toRunes(seg)
  var i = 0
  let n = runes.len
  while i < n:
    let r = runes[i]
    if r == Rune('\'') and i + 1 < n:
      let c1 = unicode.toLower(runes[i + 1])
      if c1 in [Rune('s'), Rune('t'), Rune('m'), Rune('d')]:
        result.add(runes[i].toUTF8() & runes[i + 1].toUTF8())
        i += 2
        continue
      elif i + 2 < n:
        let c2 = unicode.toLower(runes[i + 2])
        if (c1 == Rune('r') and c2 == Rune('e')) or (c1 == Rune('v') and c2 == Rune('e')) or (c1 == Rune('l') and c2 == Rune('l')):
          result.add(runes[i].toUTF8() & runes[i + 1].toUTF8() & runes[i + 2].toUTF8())
          i += 3
          continue
    if not isBpeWs(r) and not isBpeLetter(r) and not isBpeDigit(r) and i + 1 < n and isBpeLetter(runes[i + 1]):
      var j = i + 1
      while j < n and isBpeLetter(runes[j]): j.inc
      var sOut = ""
      for k in i ..< j: sOut.add(runes[k].toUTF8())
      result.add(sOut)
      i = j
      continue
    if r == Rune(' ') and i + 1 < n and isBpeLetter(runes[i + 1]):
      var j = i + 1
      while j < n and isBpeLetter(runes[j]): j.inc
      var sOut = ""
      for k in i ..< j: sOut.add(runes[k].toUTF8())
      result.add(sOut)
      i = j
      continue
    if isBpeLetter(r):
      var j = i
      while j < n and isBpeLetter(runes[j]): j.inc
      var sOut = ""
      for k in i ..< j: sOut.add(runes[k].toUTF8())
      result.add(sOut)
      i = j
      continue
    if isBpeDigit(r):
      var j = i
      while j < n and j - i < 3 and isBpeDigit(runes[j]): j.inc
      var sOut = ""
      for k in i ..< j: sOut.add(runes[k].toUTF8())
      result.add(sOut)
      i = j
      continue
    if r == Rune(' ') and i + 1 < n and not isBpeWs(runes[i + 1]) and not isBpeLetter(runes[i + 1]) and not isBpeDigit(runes[i + 1]):
      var j = i + 1
      while j < n and not isBpeWs(runes[j]) and not isBpeLetter(runes[j]) and not isBpeDigit(runes[j]): j.inc
      while j < n and runes[j] in [Rune('\r'), Rune('\n')]: j.inc
      var sOut = ""
      for k in i ..< j: sOut.add(runes[k].toUTF8())
      result.add(sOut)
      i = j
      continue
    if not isBpeWs(r) and not isBpeLetter(r) and not isBpeDigit(r):
      var j = i
      while j < n and not isBpeWs(runes[j]) and not isBpeLetter(runes[j]) and not isBpeDigit(runes[j]): j.inc
      while j < n and runes[j] in [Rune('\r'), Rune('\n')]: j.inc
      var sOut = ""
      for k in i ..< j: sOut.add(runes[k].toUTF8())
      result.add(sOut)
      i = j
      continue
    if isBpeWs(r):
      var j = i
      var hasNl = false
      while j < n and isBpeWs(runes[j]):
        if runes[j] in [Rune('\r'), Rune('\n')]: hasNl = true
        j.inc
      if hasNl:
        var lastNl = i
        for m in i ..< j:
          if runes[m] in [Rune('\r'), Rune('\n')]: lastNl = m
        var sOut = ""
        for m in i .. lastNl: sOut.add(runes[m].toUTF8())
        result.add(sOut)
        i = lastNl + 1
        continue
      elif j < n and j - i > 1:
        var sOut = ""
        for m in i ..< j - 1: sOut.add(runes[m].toUTF8())
        result.add(sOut)
        i = j - 1
        continue
      else:
        var sOut = ""
        for m in i ..< j: sOut.add(runes[m].toUTF8())
        result.add(sOut)
        i = j
        continue

proc bpeEncode*(text: string, m: GgufMeta, b2u: array[256, string]): seq[int32] =
  if text.len == 0: return @[]
  let specials = collectSpecialTokens(m)
  proc encSeg(seg: string, outIds: var seq[int32]) =
    for ch in preTokenizeBpe(seg):
      var w: seq[string] = @[]
      for b in ch: w.add(b2u[uint8(b)])
      while w.len >= 2:
        var br = int.high
        var bi = -1
        for j in 0 ..< w.len - 1:
          let p = w[j] & " " & w[j + 1]
          if m.merges.hasKey(p) and m.merges[p] < br:
            br = m.merges[p]
            bi = j
        if bi < 0: break
        let merged = w[bi] & w[bi + 1]
        var nw: seq[string] = @[]
        var k = 0
        while k < w.len:
          if k == bi:
            nw.add(merged)
            k += 2
          else:
            nw.add(w[k])
            k += 1
        w = nw
      for s in w:
        if m.tokMap.hasKey(s):
          outIds.add(m.tokMap[s])
  var pos = 0
  var segStart = 0
  while pos < text.len:
    var matchedSp = ""
    for sp in specials:
      if pos + sp.len <= text.len and text[pos ..< pos + sp.len] == sp:
        if sp.len > matchedSp.len: matchedSp = sp
    if matchedSp.len > 0:
      if pos > segStart: encSeg(text[segStart ..< pos], result)
      result.add(m.tokMap[matchedSp])
      pos += matchedSp.len
      segStart = pos
    else:
      pos.inc
  if pos > segStart:
    encSeg(text[segStart ..< pos], result)

proc spEncode*(text: string, m: GgufMeta): seq[int32] =
  if text.len == 0: return @[]
  let specials = collectSpecialTokens(m)
  proc encodeSeg(seg: string, addLead: bool, outIds: var seq[int32]) =
    if seg.len == 0: return
    let norm = if addLead: "\xE2\x96\x81" & seg.replace(" ", "\xE2\x96\x81") else: seg.replace(" ", "\xE2\x96\x81")
    var syms: seq[string] = @[]
    for r in norm.runes:
      let rs = r.toUTF8()
      if m.tokMap.hasKey(rs): syms.add(rs)
      else:
        for b in rs: syms.add(fmt"<0x{uint8(b):02X}>")
    while syms.len >= 2:
      var bestScore = -1e30f
      var bestIdx = -1
      for i in 0 ..< syms.len - 1:
        let merged = syms[i] & syms[i + 1]
        if m.tokMap.hasKey(merged):
          let id = m.tokMap[merged]
          let sc = if int(id) < m.scores.len: m.scores[id] else: -1e20f
          if sc > bestScore:
            bestScore = sc
            bestIdx = i
      if bestIdx < 0: break
      let merged = syms[bestIdx] & syms[bestIdx + 1]
      var nextSyms: seq[string] = @[]
      var k = 0
      while k < syms.len:
        if k == bestIdx:
          nextSyms.add(merged)
          k += 2
        else:
          nextSyms.add(syms[k])
          k += 1
      syms = nextSyms
    for sym in syms:
      if m.tokMap.hasKey(sym): outIds.add(m.tokMap[sym])
  var pos = 0
  var segStart = 0
  var needSpace = m.addSpacePrefix
  while pos < text.len:
    var matchedSp = ""
    for sp in specials:
      if pos + sp.len <= text.len and text[pos ..< pos + sp.len] == sp:
        if sp.len > matchedSp.len: matchedSp = sp
    if matchedSp.len > 0:
      if pos > segStart: encodeSeg(text[segStart ..< pos], needSpace, result)
      result.add(m.tokMap[matchedSp])
      pos += matchedSp.len
      segStart = pos
      needSpace = m.addSpacePrefix
    else:
      pos.inc
  if pos > segStart:
    encodeSeg(text[segStart ..< pos], needSpace, result)

proc decodeTokens*(ids: seq[int32], m: GgufMeta, u2b: Table[string, uint8], isSp: bool): string =
  for id in ids:
    if id == m.eosToken or (m.eosToken2 >= 0 and id == m.eosToken2): break
    if id < 0 or id >= int32(m.tokens.len): continue
    let s = m.tokens[id]
    if isSp:
      if s == "<0x0A>": result.add("\n")
      elif s == "<0x09>": result.add("\t")
      else: result.add(s.replace("\xE2\x96\x81", " "))
    else:
      if s == "\n" or s == "\t":
        result.add(s)
        continue
      for r in s.runes:
        let rs = r.toUTF8()
        if u2b.hasKey(rs): result.add(char(u2b[rs])) else: result.add(rs)

proc close*(eng: GpuCoachEngine) =
  ## Idempotently releases all OpenCL GPU buffers, kernels, queues, and context.
  if eng == nil or eng.closed: return
  eng.closed = true
  if eng.kPers != nil and clReleaseKernel != nil:
    discard clReleaseKernel(eng.kPers)
    eng.kPers = nil
    inc gOpenclReleases
  if eng.prog != nil and clReleaseProgram != nil:
    discard clReleaseProgram(eng.prog)
    eng.prog = nil
    inc gOpenclReleases
  for m in [addr eng.bufIO, addr eng.bufSt, addr eng.bufLy, addr eng.bufAr, addr eng.wBuf]:
    if m[] != nil and clReleaseMemObject != nil:
      discard clReleaseMemObject(m[])
      m[] = nil
      inc gOpenclReleases
  if eng.hq != nil and clReleaseCommandQueue != nil:
    discard clReleaseCommandQueue(eng.hq)
    eng.hq = nil
    inc gOpenclReleases
  if eng.ctx != nil and clReleaseContext != nil:
    discard clReleaseContext(eng.ctx)
    eng.ctx = nil
    inc gOpenclReleases

proc requireTensor(m: GgufMeta, name: string): tuple[offset, elems: uint64] =
  if not m.tensors.hasKey(name):
    raise newException(ValueError, "Missing GGUF tensor: " & name)
  m.tensors[name]

proc initGpuCoach*(gpuRoot: string, kind: GpuModelKind, wgsOverride: int32 = -1): GpuCoachEngine =
  ## Loads GGUF weights and OpenCL persistent megakernel into GPU VRAM once.
  let (ggufPath, clPath, kernelName, defWgs) = modelPaths(gpuRoot, kind)
  if not fileExists(ggufPath):
    raise newException(IOError, "GGUF file missing: " & ggufPath)
  if not fileExists(clPath):
    raise newException(IOError, "OpenCL kernel missing: " & clPath)
  if not initOpenCL():
    raise newException(IOError, "Failed to load OpenCL.dll")

  var eng = GpuCoachEngine(
    modelKind: kind,
    gpuRoot: gpuRoot,
    wgs: if wgsOverride > 0: wgsOverride else: defWgs,
    clPath: clPath,
    kernelName: kernelName
  )
  try:
    var np: cl_uint
    checkCl(clGetPlatformIDs(0, nil, addr np), "clGetPlatformIDs count")
    if np == 0:
      raise newException(IOError, "No OpenCL platforms available")
    var ps = newSeq[cl_platform_id](np)
    checkCl(clGetPlatformIDs(np, addr ps[0], nil), "clGetPlatformIDs")
    for p in ps:
      var nd: cl_uint
      if clGetDeviceIDs(p, CL_DEVICE_TYPE_GPU, 0, nil, addr nd) == CL_SUCCESS and nd > 0:
        var ds = newSeq[cl_device_id](nd)
        checkCl(clGetDeviceIDs(p, CL_DEVICE_TYPE_GPU, nd, addr ds[0], nil), "clGetDeviceIDs")
        eng.dev = ds[0]
        break
    if eng.dev == nil:
      raise newException(IOError, "No OpenCL GPU device found")

    var nameLen: csize_t
    discard clGetDeviceInfo(eng.dev, CL_DEVICE_NAME, 0, nil, addr nameLen)
    if nameLen > 0:
      var nameBuf = newString(nameLen)
      discard clGetDeviceInfo(eng.dev, CL_DEVICE_NAME, nameLen, addr nameBuf[0], nil)
      eng.deviceName = nameBuf.strip(chars = {'\0', ' ', '\t', '\r', '\n'})
    else:
      eng.deviceName = "OpenCL GPU"

    var err: cl_int
    eng.ctx = clCreateContext(nil, 1, addr eng.dev, nil, nil, addr err)
    # Driver-side resource contention (other resident contexts) can transiently fail
    # with CL_OUT_OF_HOST_MEMORY (-6); retry with backoff before failing closed.
    var ctxTries = 0
    while (err != CL_SUCCESS or eng.ctx == nil) and ctxTries < 6:
      inc ctxTries
      sleep(350)
      eng.ctx = clCreateContext(nil, 1, addr eng.dev, nil, nil, addr err)
    checkCl(err, "clCreateContext")
    if eng.ctx != nil: inc gOpenclAllocs
    eng.hq = clCreateCommandQueue(eng.ctx, eng.dev, 0, addr err)
    var qTries = 0
    while (err != CL_SUCCESS or eng.hq == nil) and qTries < 6:
      inc qTries
      sleep(350)
      eng.hq = clCreateCommandQueue(eng.ctx, eng.dev, 0, addr err)
    checkCl(err, "clCreateCommandQueue")
    if eng.hq != nil: inc gOpenclAllocs

    case kind
    of mkBitNet:
      eng.meta = loadGgufMeta(ggufPath, 128000, 128009, 128001)
      eng.meta.eosToken = 128009
      eng.meta.eosToken2 = 128001
    of mkFalcon3:
      eng.meta = loadGgufMeta(ggufPath, 11, 11, -1)
    of mkTinyLlama:
      eng.meta = loadGgufMeta(ggufPath, 1, 2, -1)

    eng.b2u = buildB2U()
    eng.u2b = initTable[string, uint8]()
    for b in 0 .. 255:
      eng.u2b[eng.b2u[b]] = uint8(b)

    # Upload GGUF weights once into VRAM
    eng.wBuf = clCreateBuffer(eng.ctx, CL_MEM_READ_WRITE, eng.meta.fileSize.csize_t, nil, addr err)
    checkCl(err, "alloc weights")
    if eng.wBuf != nil: inc gOpenclAllocs
    var fs = openFileStream(ggufPath, fmRead)
    if fs == nil:
      raise newException(IOError, "Failed to stream GGUF weights: " & ggufPath)
    defer: fs.close()
    var hostChunk = newSeq[uint8](64 * 1024 * 1024)
    var up = 0'u64
    while up < eng.meta.fileSize:
      let br = fs.readData(addr hostChunk[0], min(hostChunk.len, int(eng.meta.fileSize - up)))
      if br <= 0: break
      checkCl(clEnqueueWriteBuffer(eng.hq, eng.wBuf, 1, up.csize_t, br.csize_t, addr hostChunk[0], 0, nil, nil), "upload weights")
      up += uint64(br)
    checkCl(clFinish(eng.hq), "finish weights upload")

    # Allocate model-specific arena, state, layout, IO buffers
    eng.bufIO = clCreateBuffer(eng.ctx, CL_MEM_READ_WRITE, 4096, nil, addr err)
    checkCl(err, "alloc bufIO")
    if eng.bufIO != nil: inc gOpenclAllocs

    case kind
    of mkBitNet:
      var layout: BitNetLayoutStruct
      layout.off_embd = eng.meta.dataOffset + requireTensor(eng.meta, "token_embd.weight").offset
      layout.off_out_norm = eng.meta.dataOffset + requireTensor(eng.meta, "output_norm.weight").offset
      for l in 0 ..< 30:
        template gO(n: string): uint64 = eng.meta.dataOffset + requireTensor(eng.meta, n).offset
        template gsO(n: string): uint64 =
          let t = requireTensor(eng.meta, n)
          eng.meta.dataOffset + t.offset + (t.elems div 4)
        layout.attn_norm[l] = gO(fmt"blk.{l}.attn_norm.weight")
        layout.attn_sub_norm[l] = gO(fmt"blk.{l}.attn_sub_norm.weight")
        layout.attn_q[l] = gO(fmt"blk.{l}.attn_q.weight"); layout.attn_q_sc[l] = gsO(fmt"blk.{l}.attn_q.weight")
        layout.attn_k[l] = gO(fmt"blk.{l}.attn_k.weight"); layout.attn_k_sc[l] = gsO(fmt"blk.{l}.attn_k.weight")
        layout.attn_v[l] = gO(fmt"blk.{l}.attn_v.weight"); layout.attn_v_sc[l] = gsO(fmt"blk.{l}.attn_v.weight")
        layout.attn_out[l] = gO(fmt"blk.{l}.attn_output.weight"); layout.attn_out_sc[l] = gsO(fmt"blk.{l}.attn_output.weight")
        layout.ffn_norm[l] = gO(fmt"blk.{l}.ffn_norm.weight")
        layout.ffn_sub_norm[l] = gO(fmt"blk.{l}.ffn_sub_norm.weight")
        layout.ffn_gate[l] = gO(fmt"blk.{l}.ffn_gate.weight"); layout.ffn_gate_sc[l] = gsO(fmt"blk.{l}.ffn_gate.weight")
        layout.ffn_up[l] = gO(fmt"blk.{l}.ffn_up.weight"); layout.ffn_up_sc[l] = gsO(fmt"blk.{l}.ffn_up.weight")
        layout.ffn_down[l] = gO(fmt"blk.{l}.ffn_down.weight"); layout.ffn_down_sc[l] = gsO(fmt"blk.{l}.ffn_down.weight")
      const arenaBytes = (147200 + 30 * 2 * 512 * 640) * 4
      eng.bufAr = clCreateBuffer(eng.ctx, CL_MEM_READ_WRITE, arenaBytes.csize_t, nil, addr err); checkCl(err, "arena bn")
      if eng.bufAr != nil: inc gOpenclAllocs
      eng.bufSt = clCreateBuffer(eng.ctx, CL_MEM_READ_WRITE, sizeof(PersistentStateBN).csize_t, nil, addr err); checkCl(err, "state bn")
      if eng.bufSt != nil: inc gOpenclAllocs
      eng.bufLy = clCreateBuffer(eng.ctx, CL_MEM_READ_WRITE, sizeof(BitNetLayoutStruct).csize_t, nil, addr err); checkCl(err, "layout bn")
      if eng.bufLy != nil: inc gOpenclAllocs
      checkCl(clEnqueueWriteBuffer(eng.hq, eng.bufLy, 1, 0, sizeof(BitNetLayoutStruct).csize_t, addr layout, 0, nil, nil), "write layout bn")
    of mkFalcon3:
      var layout: Falcon3LayoutStruct
      layout.off_embd = eng.meta.dataOffset + requireTensor(eng.meta, "token_embd.weight").offset
      layout.off_out_norm = eng.meta.dataOffset + requireTensor(eng.meta, "output_norm.weight").offset
      layout.off_lm_head = eng.meta.dataOffset + requireTensor(eng.meta, "output.weight").offset
      for l in 0 ..< 28:
        template gO(n: string): uint64 = eng.meta.dataOffset + requireTensor(eng.meta, n).offset
        template gsO(n: string): uint64 =
          let t = requireTensor(eng.meta, n)
          eng.meta.dataOffset + t.offset + (t.elems div 4)
        layout.attn_norm[l] = gO(fmt"blk.{l}.attn_norm.weight")
        layout.attn_q[l] = gO(fmt"blk.{l}.attn_q.weight"); layout.attn_q_sc[l] = gsO(fmt"blk.{l}.attn_q.weight")
        layout.attn_k[l] = gO(fmt"blk.{l}.attn_k.weight"); layout.attn_k_sc[l] = gsO(fmt"blk.{l}.attn_k.weight")
        layout.attn_v[l] = gO(fmt"blk.{l}.attn_v.weight"); layout.attn_v_sc[l] = gsO(fmt"blk.{l}.attn_v.weight")
        layout.attn_out[l] = gO(fmt"blk.{l}.attn_output.weight"); layout.attn_out_sc[l] = gsO(fmt"blk.{l}.attn_output.weight")
        layout.ffn_norm[l] = gO(fmt"blk.{l}.ffn_norm.weight")
        layout.ffn_gate[l] = gO(fmt"blk.{l}.ffn_gate.weight"); layout.ffn_gate_sc[l] = gsO(fmt"blk.{l}.ffn_gate.weight")
        layout.ffn_up[l] = gO(fmt"blk.{l}.ffn_up.weight"); layout.ffn_up_sc[l] = gsO(fmt"blk.{l}.ffn_up.weight")
        layout.ffn_down[l] = gO(fmt"blk.{l}.ffn_down.weight"); layout.ffn_down_sc[l] = gsO(fmt"blk.{l}.ffn_down.weight")
      const arenaBytes = (174600 + 28 * 2 * 512 * 1024) * 4
      eng.bufAr = clCreateBuffer(eng.ctx, CL_MEM_READ_WRITE, arenaBytes.csize_t, nil, addr err); checkCl(err, "arena f3")
      if eng.bufAr != nil: inc gOpenclAllocs
      eng.bufSt = clCreateBuffer(eng.ctx, CL_MEM_READ_WRITE, sizeof(PersistentStateF3).csize_t, nil, addr err); checkCl(err, "state f3")
      if eng.bufSt != nil: inc gOpenclAllocs
      eng.bufLy = clCreateBuffer(eng.ctx, CL_MEM_READ_WRITE, sizeof(Falcon3LayoutStruct).csize_t, nil, addr err); checkCl(err, "layout f3")
      if eng.bufLy != nil: inc gOpenclAllocs
      checkCl(clEnqueueWriteBuffer(eng.hq, eng.bufLy, 1, 0, sizeof(Falcon3LayoutStruct).csize_t, addr layout, 0, nil, nil), "write layout f3")
    of mkTinyLlama:
      var layout: TinyLayoutStruct
      layout.off_embd = eng.meta.dataOffset + requireTensor(eng.meta, "token_embd.weight").offset
      layout.off_out_norm = eng.meta.dataOffset + requireTensor(eng.meta, "output_norm.weight").offset
      layout.off_lm_head = eng.meta.dataOffset + requireTensor(eng.meta, "output.weight").offset
      for l in 0 ..< 22:
        template gO(n: string): uint64 = eng.meta.dataOffset + requireTensor(eng.meta, n).offset
        layout.attn_norm[l] = gO(fmt"blk.{l}.attn_norm.weight")
        layout.attn_q[l] = gO(fmt"blk.{l}.attn_q.weight")
        layout.attn_k[l] = gO(fmt"blk.{l}.attn_k.weight")
        layout.attn_v[l] = gO(fmt"blk.{l}.attn_v.weight")
        layout.attn_out[l] = gO(fmt"blk.{l}.attn_output.weight")
        layout.ffn_norm[l] = gO(fmt"blk.{l}.ffn_norm.weight")
        layout.ffn_gate[l] = gO(fmt"blk.{l}.ffn_gate.weight")
        layout.ffn_up[l] = gO(fmt"blk.{l}.ffn_up.weight")
        layout.ffn_down[l] = gO(fmt"blk.{l}.ffn_down.weight")
      const arenaBytes = (64648 + 22 * 2 * 512 * 256) * 4
      eng.bufAr = clCreateBuffer(eng.ctx, CL_MEM_READ_WRITE, arenaBytes.csize_t, nil, addr err); checkCl(err, "arena tl")
      if eng.bufAr != nil: inc gOpenclAllocs
      eng.bufSt = clCreateBuffer(eng.ctx, CL_MEM_READ_WRITE, sizeof(PersistentStateF3).csize_t, nil, addr err); checkCl(err, "state tl")
      if eng.bufSt != nil: inc gOpenclAllocs
      eng.bufLy = clCreateBuffer(eng.ctx, CL_MEM_READ_WRITE, sizeof(TinyLayoutStruct).csize_t, nil, addr err); checkCl(err, "layout tl")
      if eng.bufLy != nil: inc gOpenclAllocs
      checkCl(clEnqueueWriteBuffer(eng.hq, eng.bufLy, 1, 0, sizeof(TinyLayoutStruct).csize_t, addr layout, 0, nil, nil), "write layout tl")

    let src = readFile(clPath)
    var cSrc = cstring(src)
    var cLen = src.len.csize_t
    eng.prog = clCreateProgramWithSource(eng.ctx, 1, cast[cstringArray](addr cSrc), addr cLen, addr err)
    checkCl(err, "clCreateProgramWithSource")
    if eng.prog != nil: inc gOpenclAllocs
    let rc = clBuildProgram(eng.prog, 1, addr eng.dev, "-cl-std=CL2.0", nil, nil)
    if rc != CL_SUCCESS:
      var ls: csize_t
      discard clGetProgramBuildInfo(eng.prog, eng.dev, CL_PROGRAM_BUILD_LOG, 0, nil, addr ls)
      var lb = newString(ls)
      if ls > 0:
        discard clGetProgramBuildInfo(eng.prog, eng.dev, CL_PROGRAM_BUILD_LOG, ls, addr lb[0], nil)
      raise newException(IOError, "OpenCL build failed: " & lb)
    eng.kPers = clCreateKernel(eng.prog, cstring(kernelName), addr err)
    checkCl(err, "clCreateKernel")
    if eng.kPers != nil: inc gOpenclAllocs

    return eng
  except CatchableError as e:
    eng.close()
    raise e

proc rebuildExecution(eng: GpuCoachEngine) =
  ## Recreates command queue, program and kernel on the existing OpenCL context,
  ## reusing the VRAM-resident weights (no GGUF reload / re-upload).
  if eng == nil or eng.closed:
    raise newException(ValueError, "GpuCoachEngine is closed or nil")
  if eng.ctx == nil:
    raise newException(IOError, "OpenCL context is not available for recovery")
  if eng.kPers != nil and clReleaseKernel != nil:
    discard clReleaseKernel(eng.kPers)
    eng.kPers = nil
    inc gOpenclReleases
  if eng.prog != nil and clReleaseProgram != nil:
    discard clReleaseProgram(eng.prog)
    eng.prog = nil
    inc gOpenclReleases
  if eng.hq != nil and clReleaseCommandQueue != nil:
    discard clReleaseCommandQueue(eng.hq)
    eng.hq = nil
    inc gOpenclReleases
  var err: cl_int
  eng.hq = clCreateCommandQueue(eng.ctx, eng.dev, 0, addr err)
  var qTries = 0
  while (err != CL_SUCCESS or eng.hq == nil) and qTries < 4:
    inc qTries
    sleep(300)
    eng.hq = clCreateCommandQueue(eng.ctx, eng.dev, 0, addr err)
  checkCl(err, "retry clCreateCommandQueue")
  if eng.hq != nil: inc gOpenclAllocs
  let src = readFile(eng.clPath)
  var cSrc = cstring(src)
  var cLen = src.len.csize_t
  eng.prog = clCreateProgramWithSource(eng.ctx, 1, cast[cstringArray](addr cSrc), addr cLen, addr err)
  checkCl(err, "retry clCreateProgramWithSource")
  if eng.prog != nil: inc gOpenclAllocs
  let rc = clBuildProgram(eng.prog, 1, addr eng.dev, "-cl-std=CL2.0", nil, nil)
  if rc != CL_SUCCESS:
    var ls: csize_t
    discard clGetProgramBuildInfo(eng.prog, eng.dev, CL_PROGRAM_BUILD_LOG, 0, nil, addr ls)
    var lb = newString(ls)
    if ls > 0:
      discard clGetProgramBuildInfo(eng.prog, eng.dev, CL_PROGRAM_BUILD_LOG, ls, addr lb[0], nil)
    raise newException(IOError, "OpenCL rebuild failed: " & lb)
  eng.kPers = clCreateKernel(eng.prog, cstring(eng.kernelName), addr err)
  checkCl(err, "retry clCreateKernel")
  if eng.kPers != nil: inc gOpenclAllocs

proc countPromptTokensForKind*(gpuRoot: string, kind: GpuModelKind, compactPrompt: string): int =
  ## Tokenizes the chat prompt exactly like the resident engine (BOS + template) using
  ## only the GGUF tokenizer metadata. No GPU context is created. Returns -1 if the
  ## model file is missing, so callers can fail closed.
  let (ggufPath, _, _, _) = modelPaths(gpuRoot, kind)
  if not fileExists(ggufPath):
    return -1
  let meta =
    case kind
    of mkBitNet: loadGgufMeta(ggufPath, 128000, 128009, 128001)
    of mkFalcon3: loadGgufMeta(ggufPath, 11, 11, -1)
    of mkTinyLlama: loadGgufMeta(ggufPath, 1, 2, -1)
  let b2u = buildB2U()
  case kind
  of mkBitNet:
    1 + bpeEncode(fmt"User: {compactPrompt}<|eot_id|>Assistant:", meta, b2u).len
  of mkFalcon3:
    bpeEncode(
      fmt"<|system|>\nYou are a concise TFT coach. Give 2 short actionable sentences.\n<|user|>\n{compactPrompt}\n<|assistant|>\n",
      meta, b2u
    ).len
  of mkTinyLlama:
    1 + spEncode(
      fmt"<|system|>\nYou are a concise TFT coach.</s>\n<|user|>\n{compactPrompt}</s>\n<|assistant|>\n",
      meta
    ).len

proc encodeChatPrompt*(eng: GpuCoachEngine, compactPrompt: string): seq[int32] =
  case eng.modelKind
  of mkBitNet:
    @[128000'i32] & bpeEncode(fmt"User: {compactPrompt}<|eot_id|>Assistant:", eng.meta, eng.b2u)
  of mkFalcon3:
    bpeEncode(
      fmt"<|system|>\nYou are a concise TFT coach. Give 2 short actionable sentences.\n<|user|>\n{compactPrompt}\n<|assistant|>\n",
      eng.meta, eng.b2u
    )
  of mkTinyLlama:
    @[1'i32] & spEncode(
      fmt"<|system|>\nYou are a concise TFT coach.</s>\n<|user|>\n{compactPrompt}</s>\n<|assistant|>\n",
      eng.meta
    )

proc generateAdvice*(eng: GpuCoachEngine, compactPrompt: string, maxNew: int32 = -1): tuple[text: string, telemetry: CoachTelemetry] =
  ## Runs 1 CPU launch on the persistent megakernel already resident in RX 6600 VRAM.
  if eng == nil or eng.closed:
    raise newException(ValueError, "GpuCoachEngine is closed or nil")

  let reqNew = if maxNew > 0: maxNew else: defaultMaxTokens(eng.modelKind)
  let pToks = eng.encodeChatPrompt(compactPrompt)
  let budget = validateTokenBudget(pToks.len, reqNew, MaxGpuContext)
  if not budget.ok:
    raise newException(ValueError, budget.errMsg)

  var pt = pToks
  checkCl(clEnqueueWriteBuffer(eng.hq, eng.bufIO, 1, 0, (pt.len * 4).csize_t, addr pt[0], 0, nil, nil), "write prompt tokens")

  let maxPos = min(int32(pt.len) - 1 + budget.clampedNew, int32(MaxGpuContext))
  if eng.modelKind == mkBitNet:
    var st = PersistentStateBN(
      current_token: pt[0],
      token_position: 0,
      max_tokens: maxPos,
      eos_token: 128009'i32,
      eos_token2: 128001'i32,
      prompt_len: int32(pt.len)
    )
    checkCl(clEnqueueWriteBuffer(eng.hq, eng.bufSt, 1, 0, sizeof(st).csize_t, addr st, 0, nil, nil), "write state bn")
  else:
    var st = PersistentStateF3(
      current_token: pt[0],
      token_position: 0,
      max_tokens: maxPos,
      eos_token: eng.meta.eosToken,
      prompt_len: int32(pt.len)
    )
    checkCl(clEnqueueWriteBuffer(eng.hq, eng.bufSt, 1, 0, sizeof(st).csize_t, addr st, 0, nil, nil), "write state f3")

  checkCl(clSetKernelArg(eng.kPers, 0, 8, addr eng.bufSt), "arg 0")
  checkCl(clSetKernelArg(eng.kPers, 1, 8, addr eng.bufAr), "arg 1")
  checkCl(clSetKernelArg(eng.kPers, 2, 8, addr eng.wBuf), "arg 2")
  checkCl(clSetKernelArg(eng.kPers, 3, 8, addr eng.bufLy), "arg 3")
  checkCl(clSetKernelArg(eng.kPers, 4, 8, addr eng.bufIO), "arg 4")

  var gw: csize_t = (eng.wgs * 128).csize_t
  var lw: csize_t = 128.csize_t
  var genCount = 0'i32
  var totalSteps = 0'i32
  var timedOut = 0'i32
  var genFinished = 0'i32
  var barCount = 0'i32
  var barSense = 0'i32
  var attemptsUsed = 0
  var ms = 0.001

  for attempt in 0 .. 2:
    if attempt >= 1:
      if attempt == 1:
        sleep(200)
      else:
        sleep(350)
        rebuildExecution(eng)
      checkCl(clEnqueueWriteBuffer(eng.hq, eng.bufIO, 1, 0, (pt.len * 4).csize_t, addr pt[0], 0, nil, nil), "write prompt tokens retry")
      if eng.modelKind == mkBitNet:
        var stRetry = PersistentStateBN(
          current_token: pt[0],
          token_position: 0,
          max_tokens: maxPos,
          eos_token: 128009'i32,
          eos_token2: 128001'i32,
          prompt_len: int32(pt.len)
        )
        checkCl(clEnqueueWriteBuffer(eng.hq, eng.bufSt, 1, 0, sizeof(stRetry).csize_t, addr stRetry, 0, nil, nil), "write state bn retry")
      else:
        var stRetry = PersistentStateF3(
          current_token: pt[0],
          token_position: 0,
          max_tokens: maxPos,
          eos_token: eng.meta.eosToken,
          prompt_len: int32(pt.len)
        )
        checkCl(clEnqueueWriteBuffer(eng.hq, eng.bufSt, 1, 0, sizeof(stRetry).csize_t, addr stRetry, 0, nil, nil), "write state f3 retry")

    checkCl(clSetKernelArg(eng.kPers, 0, 8, addr eng.bufSt), "arg 0")
    checkCl(clSetKernelArg(eng.kPers, 1, 8, addr eng.bufAr), "arg 1")
    checkCl(clSetKernelArg(eng.kPers, 2, 8, addr eng.wBuf), "arg 2")
    checkCl(clSetKernelArg(eng.kPers, 3, 8, addr eng.bufLy), "arg 3")
    checkCl(clSetKernelArg(eng.kPers, 4, 8, addr eng.bufIO), "arg 4")

    checkCl(clFinish(eng.hq), "pre-launch sync")
    let t0 = getMonoTime()
    checkCl(clEnqueueNDRangeKernel(eng.hq, eng.kPers, 1, nil, addr gw, addr lw, 0, nil, nil), "launch persistent megakernel")
    checkCl(clFinish(eng.hq), "post-launch sync")
    let t1 = getMonoTime()
    ms = max(0.001, float64((t1 - t0).inMicroseconds) / 1000.0)

    if eng.modelKind == mkBitNet:
      var stOut: PersistentStateBN
      checkCl(clEnqueueReadBuffer(eng.hq, eng.bufSt, 1, 0, sizeof(stOut).csize_t, addr stOut, 0, nil, nil), "read state bn")
      genCount = stOut.generated_count
      totalSteps = stOut.token_position
      timedOut = stOut.timed_out
      genFinished = stOut.generation_finished
      barCount = stOut.bar_count
      barSense = stOut.bar_sense
    else:
      var stOut: PersistentStateF3
      checkCl(clEnqueueReadBuffer(eng.hq, eng.bufSt, 1, 0, sizeof(stOut).csize_t, addr stOut, 0, nil, nil), "read state f3")
      genCount = stOut.generated_count
      totalSteps = stOut.token_position
      timedOut = stOut.timed_out
      genFinished = stOut.generation_finished
      barCount = stOut.bar_count
      barSense = stOut.bar_sense

    inc attemptsUsed
    if timedOut == 0 and genCount > 0:
      break

  if timedOut != 0:
    raise newException(IOError, fmt"GPU persistent barrier timed out (attempts={attemptsUsed}, gen={genCount}, pos={totalSteps}, bar_count={barCount}, bar_sense={barSense}, prompt={pt.len}, max_tokens={maxPos})")
  if genCount <= 0:
    raise newException(IOError, fmt"GPU persistent kernel returned 0 tokens (attempts={attemptsUsed}, finished={genFinished}, pos={totalSteps}, bar_count={barCount}, bar_sense={barSense}, prompt={pt.len}, max_tokens={maxPos}, wgs={eng.wgs}, device={eng.deviceName})")

  var outToks: seq[int32] = @[]
  if genCount > 0:
    let safeGen = min(genCount, int32(MaxGpuContext))
    outToks = newSeq[int32](safeGen)
    checkCl(clEnqueueReadBuffer(eng.hq, eng.bufIO, 1, 512 * 4, (safeGen * 4).csize_t, addr outToks[0], 0, nil, nil), "read out tokens")

  let isSp = (eng.modelKind == mkTinyLlama)
  let decoded = finalizeAdviceText(decodeTokens(outToks, eng.meta, eng.u2b, isSp))
  let cachedBefore = eng.inferenceCount > 0
  inc eng.inferenceCount

  let tokPerSec = if ms > 0.0 and totalSteps > 0: float64(totalSteps) * 1000.0 / ms else: 0.0
  let tel = CoachTelemetry(
    provider: "rx6600-gpu-native",
    model: $eng.modelKind,
    deviceName: eng.deviceName,
    promptTokens: pt.len,
    generatedTokens: outToks.len,
    latencyMs: ms,
    tokensPerSec: tokPerSec,
    cpuLaunches: 1,
    retryCount: max(0, attemptsUsed - 1),
    weightsCached: cachedBefore,
    fallbackUsed: false,
    errorReason: ""
  )
  (decoded, tel)
