// Render the shared icon source at macOS optical size. The iPhone asset
// remains opaque and full-bleed so iOS can apply its own mask.
import AppKit
import QuartzCore
import ImageIO

let args = CommandLine.arguments
guard args.count == 3, let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[1]) as CFURL, nil),
      let glyph = CGImageSourceCreateImageAtIndex(source, 0, nil),
      let context = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
else { exit(1) }
let body = CALayer()
body.frame = CGRect(x: 100, y: 100, width: 824, height: 824)
body.cornerCurve = .continuous
body.cornerRadius = 184
body.masksToBounds = true
body.borderWidth = 2
body.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor
body.contents = glyph
let root = CALayer()
root.frame = CGRect(x: 0, y: 0, width: 1024, height: 1024)
root.addSublayer(body)
context.setShadow(offset: CGSize(width: 0, height: -14), blur: 27,
                  color: NSColor.black.withAlphaComponent(0.35).cgColor)
root.render(in: context)
guard let image = context.makeImage(),
      let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: args[2]) as CFURL,
                                                "public.png" as CFString, 1, nil)
else { exit(1) }
CGImageDestinationAddImage(dest, image, nil)
guard CGImageDestinationFinalize(dest) else { exit(1) }
