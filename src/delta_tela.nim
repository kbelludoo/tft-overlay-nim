## Delta de tela (shadow framebuffer + diff), ideia do PaintICMP do
## GambiarraLabs aplicada ao overlay: guardar a assinatura de cada faixa
## do HUD capturado e só rodar OCR de novo quando alguma faixa mudou de
## verdade. Módulo puro, sem Win32: recebe bytes e decide. Fail-closed
## por desenho: sem cache válido, com janela trocada ou na
## ressincronização periódica, a decisão é sempre fazer OCR.
##
## A assinatura é amostragem quantizada, não hash exato: animação e
## brilho do HUD mexem pixel sem mudar texto, e hash exato acusaria
## "mudou" em todo scan. Uma amostra só conta como mudada se o nível
## quantizado andar 2 ou mais; uma faixa só conta como mudada se mais
## de 1% das amostras dela mudarem.

const
  DeltaMaxPulosSeguidos* = 8
    ## Depois de 8 scans pulados seguidos (~32 s no auto-rescan de 4 s),
    ## força um OCR completo para ressincronizar e nunca servir leitura
    ## velha para sempre.
  DeltaPassoAmostra* = 4
    ## Amostra 1 a cada 4 pixels em x e y: faixa de 960x140 vira ~8.400
    ## amostras por canal, barato o bastante para rodar a cada captura.
  DeltaQuantizacao* = 4
    ## Desloca cada canal 4 bits (16 níveis por canal).
  DeltaLimiarNivel* = 2
    ## Amostra muda se o nível quantizado andar pelo menos isto.
  DeltaLimiarFaixaPct* = 1
    ## Faixa muda se mais de 1% das amostras dela mudarem.

type
  AssinaturaFaixa* = seq[uint8]
    ## Níveis quantizados amostrados de uma faixa, canal a canal.

  DeltaGate* = object
    ## Estado do porteiro entre scans. Um por fluxo de leitura.
    ultimasAssinaturas: seq[AssinaturaFaixa]
    temCache*: bool
    winW, winH: int32
    pulosSeguidos*: int
    totalScans*: int
    totalPulos*: int

proc assinaturaFaixa*(data: openArray[uint8], largura, alturaTotal: int,
                      faixaIdx, faixaAltura, rowStride: int): AssinaturaFaixa =
  ## Amostra quantizada dos pixels de uma faixa do BMP composto
  ## (24-bit BGR, top-down). Faixa fora do quadro devolve assinatura
  ## vazia, que nunca casa com cache válido e portanto força OCR.
  if largura <= 0 or faixaAltura <= 0 or rowStride <= 0 or faixaIdx < 0:
    return @[]
  let y0 = faixaIdx * faixaAltura
  let y1 = min(y0 + faixaAltura, alturaTotal)
  if y0 >= alturaTotal or y1 <= y0:
    return @[]
  result = newSeqOfCap[uint8](((largura div DeltaPassoAmostra) + 1) *
    ((faixaAltura div DeltaPassoAmostra) + 1) * 3)
  var y = y0
  while y < y1:
    let baseLinha = y * rowStride
    var x = 0
    while x < largura:
      let i = baseLinha + x * 3
      if i + 2 < data.len:
        for c in 0 .. 2:
          result.add uint8(data[i + c] shr DeltaQuantizacao)
      x += DeltaPassoAmostra
    y += DeltaPassoAmostra

proc assinaturasDasFaixas*(data: openArray[uint8], largura, alturaTotal: int,
                           qtdFaixas, faixaAltura, rowStride: int):
    seq[AssinaturaFaixa] =
  result = newSeq[AssinaturaFaixa](max(0, qtdFaixas))
  for i in 0 ..< qtdFaixas:
    result[i] = assinaturaFaixa(data, largura, alturaTotal, i, faixaAltura,
                                rowStride)

proc faixaMudou*(antes, depois: AssinaturaFaixa): bool =
  ## True se mais de DeltaLimiarFaixaPct% das amostras andaram
  ## DeltaLimiarNivel níveis ou mais. Tamanhos diferentes = mudou.
  if antes.len == 0 or antes.len != depois.len:
    return true
  var mudadas = 0
  for i in 0 ..< antes.len:
    if abs(int(antes[i]) - int(depois[i])) >= DeltaLimiarNivel:
      inc mudadas
  mudadas * 100 > antes.len * DeltaLimiarFaixaPct

proc decidir*(gate: var DeltaGate, assinaturas: openArray[AssinaturaFaixa],
              winW, winH: int32): tuple[pularOcr: bool, faixasMudadas: int] =
  ## Decide se o OCR pode ser pulado neste scan. Só pula com cache válido,
  ## mesma janela, zero faixas mudadas e abaixo do limite de pulos.
  inc gate.totalScans
  if not gate.temCache or assinaturas.len == 0 or
     assinaturas.len != gate.ultimasAssinaturas.len or
     winW != gate.winW or winH != gate.winH:
    return (false, assinaturas.len)
  var mudadas = 0
  for i in 0 ..< assinaturas.len:
    if faixaMudou(gate.ultimasAssinaturas[i], assinaturas[i]):
      inc mudadas
  if mudadas > 0:
    return (false, mudadas)
  if gate.pulosSeguidos >= DeltaMaxPulosSeguidos:
    return (false, 0)  # ressincronização forçada
  inc gate.pulosSeguidos
  inc gate.totalPulos
  (true, 0)

proc registrarLeituraBoa*(gate: var DeltaGate,
                          assinaturas: openArray[AssinaturaFaixa],
                          winW, winH: int32) =
  ## Chamado só depois de um OCR que deu certo: vira o novo cache.
  gate.ultimasAssinaturas = @assinaturas
  gate.temCache = assinaturas.len > 0
  gate.winW = winW
  gate.winH = winH
  gate.pulosSeguidos = 0

proc invalidar*(gate: var DeltaGate) =
  ## Falha de captura/OCR ou janela sumiu: próximo scan faz OCR completo.
  gate.temCache = false
  gate.pulosSeguidos = 0
