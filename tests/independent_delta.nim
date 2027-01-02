import ../src/delta_tela
const W=960; const H=140; const Stride=W*3
let id=DeltaIdentity(windowId: 1,processId: 2,generation: 1,winW:1920,winH:1080)
let base=newSeq[uint8](Stride*H)
let orig=assinaturaFaixa(base,W,H,0,H,Stride)
proc decision(s: AssinaturaFaixa): bool =
  var gate: DeltaGate
  gate.registrarLeituraBoa([orig],id)
  gate.decidir([s],id).pularOcr
var glyph=base
for y in 8..<32:
  for x in 8..<24:
    for c in 0..2:glyph[y*Stride+x*3+c]=255
doAssert not decision(assinaturaFaixa(glyph,W,H,0,H,Stride))
echo "PASS localized glyph change forces fresh OCR"
var stripe=base
for y in 0..<H:
  for x in 0..<W:
    if x mod 4 != 0:
      for c in 0..2:stripe[y*Stride+x*3+c]=255
doAssert not decision(assinaturaFaixa(stripe,W,H,0,H,Stride))
echo "PASS off-grid 75% pixel change forces fresh OCR"
var quant=base
for i in 0..<quant.len:quant[i]=31
doAssert not decision(assinaturaFaixa(quant,W,H,0,H,Stride))
echo "PASS all intensity change forces fresh OCR"
let partial=newSeq[uint8](Stride*4)
doAssert assinaturaFaixa(partial,W,H,0,H,Stride).len==0
doAssert assinaturaFaixa(base,W,H,0,H,W).len==0
doAssert assinaturaFaixa(base,high(int),H,0,H,Stride).len==0
doAssert assinaturasDasFaixas(base,W,H,2,H,Stride).len==0
doAssert assinaturaFaixa(base,W,H,0,H-1,Stride).len==0
var g:DeltaGate
g.registrarLeituraBoa([newSeq[uint8](0)],id)
doAssert not g.temCache and not g.decidir([orig],id).pularOcr
echo "PASS invalid complete geometry/stride/partial/empty and overflow rejected"
var id2=id
for i in 0..2:
  id2=id
  case i
  of 0:id2.windowId=9
  of 1:id2.processId=9
  else:id2.generation=9
  g.registrarLeituraBoa([orig],id)
  doAssert not g.decidir([orig],id2).pularOcr
  doAssert not g.decidir([orig],id).pularOcr
echo "PASS same size distinct HWND/PID/generation invalidates cache"
var noId=id
noId.windowId=0
g.registrarLeituraBoa([orig],noId)
doAssert not g.temCache
var pads=newSeq[uint8](24)
let p0=assinaturaFaixa(pads,3,2,0,2,12)
pads[9]=255;pads[10]=20;pads[11]=30
pads[21]=255;pads[22]=20;pads[23]=30
doAssert p0==assinaturaFaixa(pads,3,2,0,2,12)
pads[8]=1
doAssert p0!=assinaturaFaixa(pads,3,2,0,2,12)
echo "PASS only BMP stride padding ignored"
var sig = @[1'u8,2,3]
g.registrarLeituraBoa([sig],id)
sig[0]=9
doAssert not g.decidir([sig],id).pularOcr
echo "PASS registered bytes independent of caller mutation"
g.registrarLeituraBoa([orig],id)
for i in 1..DeltaMaxPulosSeguidos:
  doAssert g.decidir([orig],id).pularOcr
doAssert not g.decidir([orig],id).pularOcr and not g.temCache
doAssert not g.decidir([orig],id).pularOcr
echo "PASS forced resync cannot re-arm without fresh OCR"

var excessive = newSeq[uint8](DeltaMaxCaptureBytes+1)
g.registrarLeituraBoa([excessive],id)
doAssert not g.temCache
doAssert assinaturaFaixa(excessive,1,excessive.len div 4,0,1,4).len==0
var tooMany = newSeq[AssinaturaFaixa](DeltaMaxBands+1)
for part in tooMany.mitems: part = @[1'u8]
g.registrarLeituraBoa(tooMany,id)
doAssert not g.temCache
g.totalScans=high(int);g.totalPulos=high(int)
g.registrarLeituraBoa([orig],id)
doAssert g.decidir([orig],id).pularOcr
doAssert g.totalScans==high(int) and g.totalPulos==high(int)
echo "PASS total bytes/bands bounded, counters saturate"
