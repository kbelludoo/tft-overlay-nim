## Conservative offline gate for byte-identical, complete HUD bands.
## A cached OCR result is display data, never a new observation.
const
  DeltaMaxPulosSeguidos* = 8
  DeltaMaxCaptureBytes* = 8*1024*1024
  DeltaMaxBands* = 16

type
  AssinaturaFaixa* = seq[uint8] # exact BGR pixel bytes (no stride padding)
  DeltaIdentity* = object
    windowId*: uint64
    processId*: uint32
    generation*: uint64
    winW*, winH*: int32
  DeltaGate* = object
    ultimasAssinaturas: seq[AssinaturaFaixa]
    temCache*: bool
    identity: DeltaIdentity
    pulosSeguidos*, totalScans*, totalPulos*: int

proc validIdentity(id: DeltaIdentity): bool =
  id.windowId != 0 and id.processId != 0 and id.generation != 0 and
    id.winW > 0 and id.winH > 0

proc validGeometry(dataLen, largura, alturaTotal, faixaAltura, rowStride: int): bool =
  if dataLen <= 0 or dataLen > DeltaMaxCaptureBytes or
     largura <= 0 or alturaTotal <= 0 or faixaAltura <= 0 or
     largura > (high(int)-3) div 3 or rowStride <= 0: return false
  let expected = ((largura*3+3) div 4)*4
  rowStride == expected and alturaTotal <= high(int) div rowStride and
    dataLen == rowStride*alturaTotal and alturaTotal mod faixaAltura == 0

proc assinaturaFaixa*(data: openArray[uint8], largura, alturaTotal: int,
                      faixaIdx, faixaAltura, rowStride: int): AssinaturaFaixa =
  if not validGeometry(data.len, largura, alturaTotal, faixaAltura, rowStride) or
     faixaIdx < 0 or faixaIdx >= alturaTotal div faixaAltura: return @[]
  let bytes = largura*3
  result = newSeq[uint8](bytes*faixaAltura)
  for y in 0..<faixaAltura:
    let src = (faixaIdx*faixaAltura+y)*rowStride
    let dst = y*bytes
    for i in 0..<bytes:
      result[dst+i] = data[src+i]

proc assinaturasDasFaixas*(data: openArray[uint8], largura, alturaTotal: int,
                           qtdFaixas, faixaAltura, rowStride: int): seq[AssinaturaFaixa] =
  if not validGeometry(data.len, largura, alturaTotal, faixaAltura, rowStride) or
     qtdFaixas notin 1..DeltaMaxBands or
     qtdFaixas != alturaTotal div faixaAltura: return @[]
  result = newSeq[AssinaturaFaixa](qtdFaixas)
  for i in 0..<qtdFaixas:
    result[i] = assinaturaFaixa(data, largura, alturaTotal, i, faixaAltura, rowStride)

proc validSignatures(s: openArray[AssinaturaFaixa]): bool =
  if s.len notin 1..DeltaMaxBands: return false
  var total = 0
  for faixa in s:
    if faixa.len == 0 or faixa.len > DeltaMaxCaptureBytes-total: return false
    total += faixa.len
  true

proc faixaMudou*(antes, depois: AssinaturaFaixa): bool =
  antes.len == 0 or antes != depois

proc invalidar*(gate: var DeltaGate) =
  gate.temCache = false
  gate.pulosSeguidos = 0
  gate.ultimasAssinaturas = @[]

proc decidir*(gate: var DeltaGate, assinaturas: openArray[AssinaturaFaixa],
              id: DeltaIdentity): tuple[pularOcr: bool, faixasMudadas: int] =
  if gate.totalScans < high(int): inc gate.totalScans
  if not validIdentity(id) or not validSignatures(assinaturas):
    gate.invalidar()
    return (false, assinaturas.len)
  if not gate.temCache or id != gate.identity or
     assinaturas.len != gate.ultimasAssinaturas.len:
    gate.invalidar()
    return (false, assinaturas.len)
  var mudadas = 0
  for i in 0..<assinaturas.len:
    if faixaMudou(gate.ultimasAssinaturas[i], assinaturas[i]): inc mudadas
  if mudadas > 0 or gate.pulosSeguidos >= DeltaMaxPulosSeguidos:
    gate.invalidar() # only a subsequent genuinely good OCR can re-arm
    return (false, mudadas)
  inc gate.pulosSeguidos
  if gate.totalPulos < high(int): inc gate.totalPulos
  (true, 0)

proc registrarLeituraBoa*(gate: var DeltaGate,
                          assinaturas: openArray[AssinaturaFaixa], id: DeltaIdentity) =
  if not validIdentity(id) or not validSignatures(assinaturas):
    gate.invalidar()
    return
  gate.ultimasAssinaturas = @assinaturas
  gate.temCache = true
  gate.identity = id
  gate.pulosSeguidos = 0
