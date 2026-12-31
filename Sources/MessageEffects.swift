import SwiftUI

// Drawn locally from the effect's name. Reduce Motion leaves only the label.
struct ScreenEffect: Equatable, Identifiable {
    let id = UUID()
    let name: String
    let text: String
    static let length: TimeInterval = 3.2
    static let names: Set<String> = ["Echo","Spotlight","Balloons","Confetti","Love","Lasers",
                                     "Fireworks","Shooting Star","Celebration"]
}

struct BubbleEffect: ViewModifier {
    struct Pose { var scale: CGFloat = 1; var angle = 0.0 }
    let name: String?
    let plays: Int

    func body(content:Content) -> some View {
        content.keyframeAnimator(initialValue:Pose(),trigger:plays) { view,pose in
            view.scaleEffect(pose.scale).rotationEffect(.degrees(pose.angle))
        } keyframes: { _ in
            KeyframeTrack(\.scale) {
                switch name {
                case "Slam":
                    MoveKeyframe(2.6)
                    CubicKeyframe(0.9,duration:0.2)
                    SpringKeyframe(1,duration:0.35)
                case "Loud":
                    CubicKeyframe(1.45,duration:0.25)
                    LinearKeyframe(1.45,duration:0.5)
                    SpringKeyframe(1,duration:0.35)
                case "Gentle":
                    MoveKeyframe(0.55)
                    LinearKeyframe(0.55,duration:0.5)
                    CubicKeyframe(1,duration:1)
                default: LinearKeyframe(1,duration:0.01)
                }
            }
            KeyframeTrack(\.angle) {
                let shake = name == "Loud" ? 3.0 : 0
                LinearKeyframe(shake,duration:0.1)
                LinearKeyframe(-shake,duration:0.15)
                LinearKeyframe(shake,duration:0.15)
                LinearKeyframe(-shake,duration:0.15)
                LinearKeyframe(shake,duration:0.15)
                LinearKeyframe(0,duration:0.08)
            }
        }
    }
}

struct EffectOverlay: View {
    let effect: ScreenEffect
    var frozen: TimeInterval? = nil
    @State private var start = Date()

    // Stable pseudo-random positions, so a frame depends only on the time.
    private static func noise(_ index:Int,_ salt:Double) -> Double {
        let value = sin(Double(index) * 12.9898 + salt * 78.233) * 43758.5453
        return value - floor(value)
    }

    var body: some View {
        TimelineView(.animation(paused:frozen != nil)) { tick in
            Canvas { context,size in
                draw(&context,size,min(1,max(0,(frozen ?? tick.date.timeIntervalSince(start)) / ScreenEffect.length)))
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }

    private func draw(_ context:inout GraphicsContext,_ size:CGSize,_ t:Double) {
        let fade = min(1,(1-t) * 4)
        let colors: [Color] = [.red,.orange,.yellow,.green,.blue,.purple,.pink]
        func dot(_ x:Double,_ y:Double,_ radius:Double,_ color:Color,_ alpha:Double) {
            context.fill(Path(ellipseIn:CGRect(x:x-radius,y:y-radius,width:radius*2,height:radius*2)),with:.color(color.opacity(alpha)))
        }
        switch effect.name {
        case "Confetti","Celebration":
            let gold = effect.name == "Celebration"
            for i in 0..<110 {
                let fall = t * 1.7 - Self.noise(i,2) * 0.7
                guard fall > 0 else { continue }
                let x = (Self.noise(i,1) + sin(t*9 + Double(i)) * 0.015) * size.width
                if gold { dot(x,fall*size.height,1.5 + Self.noise(i,3)*2,.yellow,fade * (0.4 + 0.6*abs(sin(t*20 + Double(i))))) }
                else {
                    var piece = context
                    piece.translateBy(x:x,y:fall*size.height)
                    piece.rotate(by:.radians(t*12 + Double(i)))
                    piece.fill(Path(CGRect(x:-4,y:-2.5,width:8,height:5)),with:.color(colors[i % colors.count].opacity(fade)))
                }
            }
        case "Balloons":
            for i in 0..<14 {
                let y = size.height * (1.2 + Self.noise(i,2) * 0.5 - t * 2)
                let balloon = Text("🎈").font(.system(size:38 + Self.noise(i,3) * 34))
                context.draw(balloon,at:CGPoint(x:(Self.noise(i,1) + sin(t*5 + Double(i)) * 0.02) * size.width,y:y))
            }
        case "Love":
            let grow = min(1,t*2.2)
            context.opacity = fade
            context.draw(Text("❤️").font(.system(size:20 + 150*grow)),
                         at:CGPoint(x:size.width/2,y:size.height * (0.55 - max(0,t-0.55))))
        case "Lasers":
            context.blendMode = .plusLighter
            for i in 0..<12 {
                let angle = Double(i) / 12 * .pi * 2 + t * 3
                var beam = Path()
                beam.move(to:CGPoint(x:size.width/2,y:size.height/2))
                beam.addLine(to:CGPoint(x:size.width/2 + cos(angle)*size.width,y:size.height/2 + sin(angle)*size.width))
                context.stroke(beam,with:.color(colors[i % colors.count].opacity(0.75*fade)),lineWidth:3)
            }
        case "Fireworks":
            for burst in 0..<5 {
                let age = (t - Double(burst) * 0.15) / 0.4
                guard (0...1).contains(age) else { continue }
                let x = (0.15 + 0.7*Self.noise(burst,1))*size.width, y = (0.15 + 0.5*Self.noise(burst,2))*size.height
                for i in 0..<30 {
                    let angle = Double(i) / 30 * .pi * 2, reach = (1 - pow(1-age,3)) * (60 + 40*Self.noise(i,burst == 0 ? 3 : 4))
                    dot(x + cos(angle)*reach,y + sin(angle)*reach + age*age*30,2.4,colors[burst % colors.count],1-age)
                }
            }
        case "Shooting Star":
            for i in 0..<40 {
                let p = t*1.5 - Double(i)*0.008
                guard p > 0 else { continue }
                dot(p*size.width,size.height*(0.2 + 0.35*p),i == 0 ? 6 : 4*(1-Double(i)/40),.yellow,fade*(1-Double(i)/40))
            }
        case "Echo":
            for i in 0..<34 {
                let age = t*2 - Self.noise(i,3)
                guard (0...1).contains(age) else { continue }
                var copy = context
                copy.opacity = sin(age * .pi) * 0.8
                copy.draw(Text(verbatim:String(effect.text.prefix(40))).font(.system(size:12 + 12*Self.noise(i,4))).foregroundStyle(.blue),
                          at:CGPoint(x:Self.noise(i,1)*size.width,y:(Self.noise(i,2)*1.2 - age*0.2)*size.height))
            }
        case "Spotlight":
            let center = CGPoint(x:size.width*(0.5 + 0.22*sin(t*7)),y:size.height*0.62)
            var shade = Path(CGRect(origin:.zero,size:size))
            shade.addEllipse(in:CGRect(x:center.x-110,y:center.y-70,width:220,height:140))
            context.fill(shade,with:.color(.black.opacity(0.65*min(fade,t*5))),style:FillStyle(eoFill:true))
        default: break
        }
    }
}

struct StickerLayer: View {
    let stickers: [NativeMessage.Sticker]
    var body: some View {
        GeometryReader { area in
            ForEach(stickers.indices,id:\.self) { index in
                let item = stickers[index]
                let side = max(26,120*item.scale)
                Thumbnail(url:item.asset.url,fit:true).frame(width:side,height:side)
                    .rotationEffect(.radians(item.rotation))
                    .position(x:area.size.width*item.x,y:area.size.height*item.y)
            }
        }.allowsHitTesting(false).accessibilityElement(children:.ignore)
            .accessibilityLabel(stickers.count == 1 ? "Sticker" : "\(stickers.count) stickers")
    }
}
