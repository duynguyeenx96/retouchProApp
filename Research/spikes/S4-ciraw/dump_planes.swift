import CoreImage
import ImageIO
import Foundation
// Writes linear extended-sRGB float RGBA planes at 1/4 size (area averaged).
let lin=CGColorSpace(name:CGColorSpace.extendedLinearSRGB)!
let ctx=CIContext(options:[.workingColorSpace:lin,.workingFormat:CIFormat.RGBAf,.cacheIntermediates:false])
let W=1000,H=1500
func dump(_ im:CIImage,_ name:String){
 let o=im.transformed(by:.init(translationX:-im.extent.minX,y:-im.extent.minY)); let e=o.extent; let land=e.width>e.height
 let w=land ? H:W, h=land ? W:H
 let f=CIFilter(name:"CILanczosScaleTransform",parameters:["inputImage":o.clampedToExtent(),"inputScale":Double(h)/e.height,"inputAspectRatio":1.0])!.outputImage!
 var b=[Float](repeating:0,count:w*h*4)
 ctx.render(f,toBitmap:&b,rowBytes:w*16,bounds:CGRect(x:0,y:0,width:w,height:h),format:.RGBAf,colorSpace:lin)
 try! b.withUnsafeBytes{Data($0)}.write(to:URL(fileURLWithPath:name+"_\(w)x\(h).f32"))
}
let u=URL(fileURLWithPath:CommandLine.arguments[1]), out=CommandLine.arguments[2]
let s=CGImageSourceCreateWithURL(u as CFURL,nil)!
let i=CGImageSourceCreateThumbnailAtIndex(s,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:6000] as CFDictionary)!
dump(CIImage(cgImage:i),out+"_io")
func raw(_ n:String,_ c:(CIRAWFilter)->Void){let g=CIRAWFilter(imageURL:u)!;c(g);dump(g.outputImage!,out+"_"+n)}
raw("def"){_ in}
raw("edr"){$0.extendedDynamicRangeAmount=2}
raw("m2"){$0.exposure = -2}
raw("p2"){$0.exposure = 2}
raw("cold"){$0.neutralTemperature = $0.neutralTemperature*0.65}
