import CoreImage
import Metal
import Foundation
func now()->Double{Double(DispatchTime.now().uptimeNanoseconds)/1e6}
let dev=MTLCreateSystemDefaultDevice()!, q=dev.makeCommandQueue()!
let u=URL(fileURLWithPath:CommandLine.arguments[1])
for cache in [false,true] {
let ctx=CIContext(mtlCommandQueue:q,options:[.workingColorSpace:CGColorSpace(name:CGColorSpace.extendedLinearSRGB)!,.workingFormat:CIFormat.RGBAh,.cacheIntermediates:cache])
for sc in [Float(2048.0/6000),1] {
 let g=CIRAWFilter(imageURL:u)!; g.scaleFactor=sc; let e=g.outputImage!.extent
 let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba16Float,width:Int(e.width),height:Int(e.height),mipmapped:false); d.usage=[.shaderRead,.shaderWrite,.renderTarget]; d.storageMode = .private
 let t=dev.makeTexture(descriptor:d)!
 func go(){ let cb=q.makeCommandBuffer()!; ctx.render(g.outputImage!,to:t,commandBuffer:cb,bounds:e,colorSpace:CGColorSpace(name:CGColorSpace.extendedSRGB)!); cb.commit(); cb.waitUntilCompleted() }
 var r=[Double]()
 for i in 0..<24 { g.exposure=Float(i)*0.1037-1.2; let a=now(); go(); r.append(now()-a) }
 var w=[Double]()
 let T=g.neutralTemperature
 for i in 0..<24 { g.neutralTemperature=T+Float(i)*41.3-400; let a=now(); go(); w.append(now()-a) }
 let m=r.dropFirst(4).sorted(), n=w.sorted()
 print("cache",cache,"scale",sc,"first",Int(r[0]),"exposure p50/p95",Int(m[10]),Int(m[18]),"wb p50/p95",Int(n[12]),Int(n[22]))
}}
