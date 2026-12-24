import CoreGraphics
import CoreImage
import CoreVideo
import Foundation

/// Two screens, folds and turns. Pictures are drawn here. No phone is used.
@main struct Screens {
    static let outer=ScreenPose(id:1,width:1398,height:2034,turn:0,screens:2)
    static func inner(_ turn:Int)->ScreenPose {ScreenPose(id:2,width:1878,height:2670,turn:turn,screens:2)}
    static func near(_ a:CGPoint,_ b:CGPoint,_ within:CGFloat=0.004)->Bool {abs(a.x-b.x)<within && abs(a.y-b.y)<within}
    static var count=0
    static func check(_ ok:Bool,_ what:String) {
        guard ok else {fatalError("Failed: \(what)")}
        count+=1
    }

    static func main() async throws {
        poses()
        plans()
        pictures()
        cursor()
        try await calls()
        print("Passed \(count) screen, fold and touch checks.")
    }

    static func poses() {
        let said=#"{"ok":true,"id":2,"width":1878,"height":2670,"turn":1,"screens":2}"#
        check((try? JSONDecoder().decode(ScreenPose.self,from:Data(said.utf8)))==inner(1),"the device's answer is read")
        check((try? JSONDecoder().decode(ScreenPose.self,from:Data(#"{"ok":false,"reason":"timeout"}"#.utf8)))==nil,"a failure is no screen")
        check(inner(1).upright==CGSize(width:2670,height:1878) && outer.upright==CGSize(width:1398,height:2034),"upright sizes")
        check(inner(1).size(within:1536)==CGSize(width:1536,height:1080),"an open phone is wide")
        check(outer.size(within:1536)==CGSize(width:1056,height:1536),"a closed one is tall")
        check(ScreenPose(id:1,width:1206,height:2622,turn:0,screens:1).folds==false,"other phones don't fold")
        // Measured on an open iPhone Duo: where raw panel points landed.
        for (panel,seen) in [((0.25,0.25),(713.0,167.0)),((0.75,0.25),(713,501)),((0.25,0.75),(237,167))] {
            let at=inner(1).touch(CGPoint(x:seen.0/951,y:seen.1/669))
            check(near(at,CGPoint(x:panel.0,y:panel.1)),"a tap lands where it was measured")
        }
    }

    static func plans() {
        func plan(_ w:CGFloat,_ h:CGFloat,_ pose:ScreenPose,marked:Int=0,content:[CGRect]=[],dark:Bool=false)->ScreenFit.Plan {
            ScreenFit.plan(CGSize(width:w,height:h),marked:marked,content:content,pose:pose){_ in dark}
        }
        func whole(_ w:CGFloat,_ h:CGFloat)->CGRect {CGRect(x:0,y:0,width:w,height:h)}
        check(plan(1398,2034,outer) == .init(crop:whole(1398,2034),turn:0),"closed, the frame is the screen")
        for turn in 0..<4 {check(plan(2007,2853,inner(turn)) == .init(crop:whole(2007,2853),turn:turn),"open, iOS leaves the panel's frame unturned")}
        check(plan(2853,2007,inner(1)).turn==0,"a frame iOS turned already stays")
        check(plan(2007,2853,inner(3),marked:3).turn==3,"iOS says how it is turned")
        // The part in use, in points with a scale, beside its misreading.
        let part=CGRect(x:0,y:0,width:466,height:678)
        let scaled=part.applying(CGAffineTransform(scaleX:3,y:3))
        check(plan(2853,2034,outer,content:[scaled,part]).crop==scaled,"the attached part is used in pixels")
        check(plan(1398,2034,outer,content:[scaled.applying(.init(scaleX:3,y:3)),scaled]).crop==scaled,"one already in pixels too")
        check(plan(1398,2034,outer,content:[CGRect(x:0,y:0,width:90,height:131)]).crop==whole(1398,2034),"a tiny part is a misreading")
        // Closed after it was open: the outer screen with bars at the sides.
        let bars=plan(2853,2007,outer,dark:true)
        check(bars.turn==0 && ScreenFit.alike(bars.crop.size,outer.panel) && bars.crop.midX==1426.5,"black bars are cut off")
        check(plan(2853,2007,outer,dark:false) == .init(crop:whole(2853,2007),turn:0),"without bars it was stretched")
        check(plan(1398,2034,inner(1),dark:true).crop.width==1398,"open after it was closed")
        check(ScreenFit.note(CGSize(width:2853,height:2034),marked:0,content:[scaled,part],plan:.init(crop:scaled,turn:0)) ==
            "2853x2034 marked 0 part 466x678 at 0,0 · used 1398x2034 at 0,0 turned 0","a report says what iOS shared")
        check(!ScreenFit.alike(outer.panel,inner(0).panel),"the two screens are told apart")
    }

    /// Paint a spot on the panel where a tap would land. The upright picture
    /// must show it where the tap was aimed, however iOS delivers the frame.
    static func pictures() {
        let media=Media()
        let aims=[CGPoint(x:0.2,y:0.3),CGPoint(x:0.8,y:0.15),CGPoint(x:0.35,y:0.9)]
        for pose in [outer,inner(0),inner(1),inner(2),inner(3)] {
            for aim in aims {
                let panel=spot(pose.touch(aim),CGSize(width:pose.width/3,height:pose.height/3))
                func find(_ image:CIImage,_ shape:Media.Shape,_ what:String) {
                    let out=media.screen(image,shape,pose:pose)
                    let size=pose.size(within:1536)
                    check(out.extent==CGRect(origin:.zero,size:size),"\(what) has the screen's size")
                    let seen=brightest(media.renderer.createCGImage(out,from:out.extent,format:.RGBA8,colorSpace:media.space)!)
                    check(near(seen,aim,0.012),"\(what) turned \(pose.turn): \(seen) for \(aim)")
                }
                find(panel,.init(),"the panel's frame")
                let edge=CGRect(x:0,y:0,width:1400,height:1400)
                let fit=ScreenFit.fitted(panel.extent.size,in:edge)
                let barred=panel.transformed(by:CGAffineTransform(scaleX:fit.width/panel.extent.width,y:fit.height/panel.extent.height)
                    .concatenating(CGAffineTransform(translationX:fit.minX,y:fit.minY)))
                    .composited(over:CIImage(color:.black).cropped(to:edge))
                find(barred,.init(),"a frame with bars")
                if pose.turn != 0 {find(panel,.init(marked:pose.turn),"a marked frame")}
            }
        }
    }
    static func spot(_ at:CGPoint,_ size:CGSize)->CIImage {
        let context=CGContext(data:nil,width:Int(size.width),height:Int(size.height),bitsPerComponent:8,bytesPerRow:0,
            space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red:0.3,green:0.3,blue:0.3,alpha:1))
        context.fill(CGRect(origin:.zero,size:size))
        context.setFillColor(CGColor(red:1,green:1,blue:1,alpha:1))
        context.fill(CGRect(x:at.x*size.width-7,y:(1-at.y)*size.height-7,width:14,height:14))
        return CIImage(cgImage:context.makeImage()!)
    }
    /// The middle of the white pixels, as fractions from the top left.
    static func brightest(_ image:CGImage)->CGPoint {
        let w=image.width,h=image.height
        var bytes=[UInt8](repeating:0,count:w*h)
        bytes.withUnsafeMutableBytes {
            let context=CGContext(data:$0.baseAddress,width:w,height:h,bitsPerComponent:8,bytesPerRow:w,
                space:CGColorSpaceCreateDeviceGray(),bitmapInfo:0)!
            context.draw(image,in:CGRect(x:0,y:0,width:w,height:h))
        }
        var x=0.0,y=0.0,n=0.0
        for row in 0..<h {for column in 0..<w where bytes[row*w+column]>200 {x+=Double(column)+0.5;y+=Double(row)+0.5;n+=1}}
        return n==0 ? CGPoint(x:-1,y:-1) : CGPoint(x:x/n/Double(w),y:y/n/Double(h))
    }

    static func cursor() {
        func tap(_ cursor:inout PilotCursor,_ body:[String:Any])->CGPoint? {
            guard case .action(.tap(let p))?=try? cursor.decode(body.merging(["type":"computer.click"]){a,_ in a},now:0) else {return nil}
            return p
        }
        var plain=PilotCursor(width:1056,height:1536)
        check(near(tap(&plain,["x":528,"y":384])!,CGPoint(x:0.5,y:0.25)),"whole picture")
        // The call began closed and the phone was opened.
        let area=ScreenFit.area(of:inner(1).size(within:1536),in:CGSize(width:1056,height:1536))
        check(area.width==1 && abs(area.midY-0.5)<0.001 && area.height<0.5,"the open screen gets bars above and below")
        var open=plain.showing(area)
        check(tap(&open,["x":528,"y":100])==nil && tap(&open,["x":528,"y":1500])==nil,"a tap on a bar is refused")
        check(near(tap(&open,["x":528,"y":768])!,CGPoint(x:0.5,y:0.5)),"the middle stays the middle")
        let top=Double(area.minY*1536)
        check(near(tap(&open,["x":264,"y":top+1])!,CGPoint(x:0.25,y:0),0.01),"the bar's edge is the screen's")
        _=try? open.decode(["type":"computer.move","x":528,"y":768],now:0)
        let moved=tap(&open,["x":["relative":105.6],"y":["relative":0]])!
        check(near(moved,CGPoint(x:0.6,y:0.5)),"relative moves are in picture pixels")
        check(open.idle.area==area && open.idle.point==nil,"a fresh cursor keeps the screen's place")
        let poseStore = UserDefaults(suiteName: "dive.pose.test.\(UUID().uuidString)")!
        check(ScreenPose.remembered(in: poseStore) == nil, "no remembered pose before first hardware read")
        inner(1).remember(in: poseStore)
        check(ScreenPose.remembered(in: poseStore) == inner(1) && ScreenPose.remembered(in: poseStore)?.folds == true, "remembered foldable pose persists across background control launches")
        open=open.idle
        if case .action(.drag(let a,let b,_))?=try? open.decode(["type":"computer.scroll","dy":-20],now:0) {
            check(near(a,CGPoint(x:0.5,y:0.85)) && near(b,CGPoint(x:0.5,y:0.15)),"scrolls use the whole screen")
        } else {check(false,"scroll")}
    }

    /// What the model sees and where its tap goes agree after a fold too.
    static func calls() async throws {
        let canvas=(w:1056,h:1536)
        for pose in [outer,inner(1),inner(0)] {
            let size=pose.size(within:1536),aim=CGPoint(x:0.7,y:0.2)
            let picture=CIContext().createCGImage(spot(aim,size),from:CGRect(origin:.zero,size:size))!
            let sent=await SkydiveRenderer(width:canvas.w,height:canvas.h).prepare(picture,time:Date(),compareWith:nil)!
            let image=CIContext().createCGImage(CIImage(cvPixelBuffer:sent.buffer),from:CGRect(x:0,y:0,width:canvas.w,height:canvas.h))!
            let seen=brightest(image)
            var cursor=PilotCursor(width:canvas.w,height:canvas.h).showing(ScreenFit.area(of:size,in:CGSize(width:canvas.w,height:canvas.h)))
            guard case .action(.tap(let p))?=try? cursor.decode(["type":"computer.click","x":Double(seen.x)*1056,"y":Double(seen.y)*1536],now:0) else {
                return check(false,"tap in a call")
            }
            check(near(p,aim,0.012),"seen and tapped in the same place: \(p)")
        }
        for size in [CGSize(width:1536,height:1080),CGSize(width:1056,height:1536)] {
            let half=CIImage(color:.white).cropped(to:CGRect(x:0,y:0,width:size.width/2,height:size.height))
                .composited(over:CIImage(color:.black).cropped(to:CGRect(origin:.zero,size:size)))
            check(ScreenFrame.hasContrast(CIContext().createCGImage(half,from:half.extent)!),"a wide screen is a screen")
        }
    }
}

final class Media {
    let renderer=CIContext(options:[.useSoftwareRenderer:true,.cacheIntermediates:false])
    let space=CGColorSpace(name:CGColorSpace.sRGB)!
    var said=""
    func described(_ text:String){said=text}
    // The test script inserts the production functions here.
}
