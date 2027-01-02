## Testes de caixa-preta do delta de tela (src/delta_tela.nim).
## Puro, sem Win32: roda em Linux direto e em Windows via Wine.
## Imprime PASS/FAIL por caso e total; sai 1 se algo falhar.
import std/strformat
import ../src/delta_tela

var total = 0
var passed = 0
proc check(name: string, cond: bool) =
  inc total
  if cond:
    inc passed
    echo "PASS ", name
  else:
    echo "FAIL ", name

const
  W = 960
  BandH = 140
  Bandas = 5
  H = BandH * Bandas
  Stride = ((W * 3 + 3) div 4) * 4

let id = DeltaIdentity(windowId: 1, processId: 2, generation: 1, winW: 1920, winH: 1080)
let smaller = DeltaIdentity(windowId: 1, processId: 2, generation: 1, winW: 1280, winH: 720)

proc quadroBase(): seq[uint8] =
  result = newSeq[uint8](Stride * H)
  for i in 0 ..< result.len:
    result[i] = uint8((i * 31 + (i shr 9)) mod 251)

proc pintar(q: var seq[uint8], faixa: int, cor: uint8) =
  for y in faixa * BandH ..< (faixa + 1) * BandH:
    for x in 0 ..< W:
      let i = y * Stride + x * 3
      q[i] = cor
      q[i + 1] = cor xor 0x5A
      q[i + 2] = 255 - cor

let base = quadroBase()
let hBase = assinaturasDasFaixas(base, W, H, Bandas, BandH, Stride)

check("5 assinaturas geradas", hBase.len == 5)
check("assinatura nao vazia", hBase[0].len > 0 and hBase[4].len > 0)
check("quadro identico, assinaturas identicas",
  assinaturasDasFaixas(base, W, H, Bandas, BandH, Stride) == hBase)

var mudouLoja = base
pintar(mudouLoja, 4, 200)
let hLoja = assinaturasDasFaixas(mudouLoja, W, H, Bandas, BandH, Stride)
check("so a faixa da loja muda", hLoja[4] != hBase[4] and
  hLoja[0] == hBase[0] and hLoja[1] == hBase[1] and
  hLoja[2] == hBase[2] and hLoja[3] == hBase[3])

var ruido = base
for i in 0 ..< ruido.len:
  ruido[i] = uint8(min(255, int(ruido[i]) + 3))
let hRuido = assinaturasDasFaixas(ruido, W, H, Bandas, BandH, Stride)
var algumaFaixaMudou = false
for i in 0 ..< Bandas:
  if faixaMudou(hBase[i], hRuido[i]):
    algumaFaixaMudou = true
check("mudanca de brilho nao pode servir OCR antigo", algumaFaixaMudou)

check("faixa fora do quadro devolve vazia",
  assinaturaFaixa(base, W, H, 99, BandH, Stride).len == 0)

# --- Porteiro ---
var gate: DeltaGate
check("sem cache, nunca pula", gate.decidir(hBase, id) == (false, 5))
gate.registrarLeituraBoa(hBase, id)
check("HUD parado pula o OCR", gate.decidir(hBase, id) == (true, 0))
check("loja mudou, faz OCR e conta 1 faixa",
  gate.decidir(hLoja, id) == (false, 1))
check("resolucao trocou, faz OCR",
  gate.decidir(hBase, smaller) == (false, 5))
check("hashes vazios, faz OCR", gate.decidir(@[], id) == (false, 0))

var gate2: DeltaGate
gate2.registrarLeituraBoa(hBase, id)
var pulos = 0
for _ in 1 .. 20:
  if gate2.decidir(hBase, id).pularOcr:
    inc pulos
  else:
    gate2.registrarLeituraBoa(hBase, id)  # OCR de ressync deu bom
check("ressync forca OCR a cada 8 pulos (20 scans, >=17 pulos)", pulos >= 17)
check("contadores batem", gate2.totalScans == 20 and gate2.totalPulos == pulos)

gate2.invalidar()
check("depois de invalidar, faz OCR",
  gate2.decidir(hBase, id).pularOcr == false)

# Benchmark sintetico: 100 scans com HUD parado.
var gate3: DeltaGate
gate3.registrarLeituraBoa(hBase, id)
var pulos100 = 0
for _ in 1 .. 100:
  if gate3.decidir(hBase, id).pularOcr:
    inc pulos100
  else:
    gate3.registrarLeituraBoa(hBase, id)
echo fmt"benchmark: {pulos100}/100 OCRs pulados com HUD parado"
check("benchmark pula >= 85 de 100", pulos100 >= 85)

echo fmt"TOTAL {passed}/{total} verdes"
if passed != total:
  quit(1)
