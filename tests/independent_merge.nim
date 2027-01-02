import ../src/screen_reader
import ../src/models
var base = PracticeInput(stage:"3-2",hp:90,gold:50,level:6)
var sanity = ScreenSanityState(pendingHp: -1)
var read = ScreenReading(ocrOk:true,hasStage:true,stage:"3-2",hasHp:true,hp:10,hasGold:true,gold:0,hasLevel:true,level:6)
doAssert not cacheableHudReading(read)
read.hasShopSlots=true;read.rawLines = @["synthetic"]
doAssert cacheableHudReading(read)
var oversized=read
oversized.rawLines = @[newString(65537)]
doAssert not cacheableHudReading(oversized)
let first=mergeScreenState(base,read,sanity)
doAssert first.merged.hp==90 and first.merged.gold==50
doAssert sanity.pendingHpCount==1 and sanity.pendingGoldZeroCount==1
read.ocrSkipped=true
let cached1=mergeScreenState(first.merged,read,sanity)
let cached2=mergeScreenState(cached1.merged,read,sanity)
doAssert cached2.merged.hp==90 and cached2.merged.gold==50 and cached2.updatedFields==0
doAssert sanity.pendingHpCount==1 and sanity.pendingGoldZeroCount==1
echo "PASS cached reuse never advances HP/gold evidence or changes state"
read.ocrSkipped=false
let fresh2=mergeScreenState(cached2.merged,read,sanity)
doAssert fresh2.merged.hp==90 and fresh2.merged.gold==50
let fresh3=mergeScreenState(fresh2.merged,read,sanity)
doAssert fresh3.merged.hp==10 and fresh3.merged.gold==0
echo "PASS three genuine fresh reads still confirm"
