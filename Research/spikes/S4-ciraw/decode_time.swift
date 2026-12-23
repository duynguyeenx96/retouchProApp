import CoreImage
import ImageIO
import Foundation
func now()->Double{Double(DispatchTime.now().uptimeNanoseconds)/1e6}
let ctx=CIContext(options:[.workingColorSpace:CGColorSpace(name:CGColorSpace.extendedLinearSRGB)!,.workingFormat:CIFormat.RGBAh,.cacheIntermediates:false])
let u=URL(fileURLWithPath:CommandLine.arguments[1])
for px in [2048,6000]{ for _ in 0..<2 { let t=now(); let s=CGImageSourceCreateWithURL(u as CFURL,nil)!
 let i=CGImageSourceCreateThumbnailAtIndex(s,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceShouldCacheImmediately:true,kCGImageSourceThumbnailMaxPixelSize:px] as CFDictionary)!
 print("imageio",px,i.width,i.height,"bpc",i.bitsPerComponent,i.colorSpace?.name ?? "" as CFString,"float",i.bitmapInfo.contains(.floatComponents),Int(now()-t),"ms") } }
let f=CIRAWFilter(imageURL:u)!
print("decoder",f.decoderVersion.rawValue,"T",f.neutralTemperature,"tint",f.neutralTint,"baseline",f.baselineExposure,"exp",f.exposure,"edr",f.extendedDynamicRangeAmount,"boost",f.boostAmount,"boostSh",f.boostShadowAmount,"shadowBias",f.shadowBias,"nr",f.luminanceNoiseReductionAmount,f.colorNoiseReductionAmount,"sharp",f.sharpnessAmount,"hlrec",f.isHighlightRecoverySupported, f.isHighlightRecoveryEnabled,"supportedDec",CIRAWFilter.supportedCameraModels.count)
for (sc) in [Float(2048.0/6000),1]{ for _ in 0..<2 { let t=now(); let g=CIRAWFilter(imageURL:u)!; g.scaleFactor=sc; let o=g.outputImage!
 let i=ctx.createCGImage(o,from:o.extent,format:.RGBAh,colorSpace:CGColorSpace(name:CGColorSpace.extendedSRGB)!,deferred:false)!
 print("ciraw",sc,i.width,i.height,Int(now()-t),"ms") } }
