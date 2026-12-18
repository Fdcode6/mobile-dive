// Regenerate the Mac dashboard artwork and the full-bleed icon from the iOS shader.
// Run from the repository root with xcrun swift Phone/Live/Design/Render.swift.
import Metal
import CoreGraphics
import ImageIO

let live = URL(fileURLWithPath: "Phone/Live")
let device = MTLCreateSystemDefaultDevice()!
let queue = device.makeCommandQueue()!
let shader = try String(contentsOf: live.appendingPathComponent("iOS/App/Orb.metal"), encoding:.utf8)
let kernel = """
kernel void still(texture2d<float,access::write> out [[texture(0)]],
                  constant int &mode [[buffer(0)]], uint2 coord [[thread_position_in_grid]]) {
    float width = float(out.get_width());
    float2 uv = 2.f * (float2(coord)+0.5f) / width - 1.f;
    bool icon = mode == 1;
    float4 ink = dive::orb(uv*(icon?0.89f:1.f), 0.2f, 0.65f, mode == 2 ? 1.f : 0.f, 1.f,
                            1.65f/width,!icon);
    if (icon) {
        float3 base = mix(float3(0.012,0.03,0.106), float3(0.06,0.20,0.44),
                          dive::spot(uv+float2(0.15,0.18),0.94,0.91));
        base += float3(0.09,0.17,0.26)*dive::spot(uv+float2(0.42,1.1),1.1,0.50);
        ink = float4(ink.rgb+(1.f-ink.a)*base,1);
    }
    out.write(ink,coord);
}
"""
let library = try device.makeLibrary(source:shader+"\n"+kernel, options:nil)
let renderer = try device.makeComputePipelineState(function:library.makeFunction(name:"still")!)

func draw(_ index: Int32, pixels: Int, path: String) throws {
    var mode = index
    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba8Unorm,
                    width:pixels,height:pixels,mipmapped:false)
    desc.usage = .shaderWrite
    let target = device.makeTexture(descriptor:desc)!
    let buffer = queue.makeCommandBuffer()!
    let e = buffer.makeComputeCommandEncoder()!
    e.setComputePipelineState(renderer)
    e.setTexture(target,index:0)
    e.setBytes(&mode,length:4,index:0)
    e.dispatchThreads(.init(width:pixels,height:pixels,depth:1),threadsPerThreadgroup:.init(width:16,height:16,depth:1))
    e.endEncoding()
    buffer.commit()
    buffer.waitUntilCompleted()
    precondition(buffer.status == .completed)
    let alpha: CGImageAlphaInfo = mode == 1 ? .noneSkipLast : .premultipliedLast
    let context = CGContext(data:nil,width:pixels,height:pixels,bitsPerComponent:8,bytesPerRow:4*pixels,
        space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:alpha.rawValue)!
    target.getBytes(context.data!,bytesPerRow:4*pixels,from:MTLRegionMake2D(0,0,pixels,pixels),mipmapLevel:0)
    let dest = CGImageDestinationCreateWithURL(live.appendingPathComponent(path) as CFURL,"public.png" as CFString,1,nil)!
    CGImageDestinationAddImage(dest,context.makeImage()!,nil)
    precondition(CGImageDestinationFinalize(dest))
}
try draw(0,pixels:512,path:"Design/Orb.png")
try draw(1,pixels:1024,path:"iOS/App/Assets.xcassets/AppIcon.appiconset/Icon.png")
