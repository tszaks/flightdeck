import AppKit
import SwiftUI

// The linked conversation should read the way Messages shows it.
enum ParityTests {
    private static func check(_ value:Bool,_ label:String) { Tests.check(value,label) }

    static func run() throws {
        rules()
        dates()
        try conversation()
        try shared()
        try effects()
    }

    private static func dates() {
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = .current
        // Wednesday
        let sent = calendar.date(from:DateComponents(year:2024,month:12,day:18,hour:21,minute:10))!
        func at(_ year:Int,_ month:Int,_ day:Int,_ hour:Int = 0) -> Date {
            calendar.date(from:DateComponents(year:year,month:month,day:day,hour:hour))!
        }
        func resolve(_ text:String) -> MessageEvent? { MessageEvent.resolve(text,sent:sent,calendar:calendar) }
        check(resolve("tomorrow at 7 pm")?.start == at(2024,12,19,19),"tomorrow counts from the message")
        check(resolve("yesterday")?.start == at(2024,12,17) && resolve("yesterday")?.allDay == true,"a day without a time is all day")
        check(resolve("Friday at 3 PM")?.start == at(2024,12,20,15) && resolve("Wednesday")?.start == at(2024,12,18),"weekday on or after the message")
        check(resolve("Jan 4")?.start == at(2025,1,4) && resolve("November 30")?.start == at(2024,11,30),"closest year when none is written")
        check(resolve("March 3, 2022")?.start == at(2022,3,3),"written year wins")
        check(["next Thursday","last week","in 3 days","2 years ago","soon"].allSatisfy { resolve($0) == nil },"uncertain dates stay plain text")
        let file = resolve("tomorrow at 7 pm")!.calendarFile("Dinner, then; a walk\r\nATTENDEE:mailto:x@example.com",calendar:calendar)
        check(file.contains("SUMMARY:Dinner\\, then\\; a walk") && !file.contains("\nATTENDEE") &&
              file.components(separatedBy:"BEGIN:VEVENT").count == 2,"message text cannot add calendar properties")
        for (action,label) in [(MessageAction.forward,"Forward…"),(.delete,"Delete…"),(.sticker,"Attach Sticker…")] {
            check(action.resolve(["Heart",label,"Copy"]) == label && action.resolve(["Undo Send","Copy"]) == nil &&
                  action.finishesInMessages,"exact native control only: " + label)
        }
        check(MessageAction.undoSend.resolve(["Delete…"]) == nil,"Undo Send never becomes Delete")
    }

    private static func shared() throws {
        let k = Keyboard()
        let desk = Desk(k.model)
        desk.local.messagesReader = { _ in }
        let row = NativeMessage(id:9,outgoing:false,date:1734574200,read:nil,delivery:nil,edited:false,reply:nil,badges:"",files:[])
        var dated = row
        dated.styles = [[7,16,16],[0,6,16]]
        k.finn.readHistory = { _,done in
            done(ThreadHistory(session:"dm",source:"photon",turns:[
                .init(question:"",answer:"Dinner tomorrow at 7 pm works",pair:nil,native:dated)
            ],imessage:true,nativeChat:1,recipient:"+10000000001"))
        }
        k.finn.onFind = { _,done in
            done(MessageMatches(chat:1,hits:[
                .init(id:9,before:0,outgoing:false,excerpt:"",date:1734574200,title:"Harbor.jpg"),
                .init(id:8,before:0,outgoing:true,excerpt:"",date:1734570000,title:"Trail map.png")],more:false))
        }
        desk.messageFinn()
        let model = desk.active
        let links = model.currentExchange.messageLinks
        check(links.map(\.label) == ["tomorrow at 7 pm"] && links[0].kind == .date,"only words that name a day are actionable")
        var opened = [URL]()
        model.openDestination = { opened.append($0); return true }
        model.openMessageEvent(links[0],in:model.currentExchange)
        let mode = try FileManager.default.attributesOfItem(atPath:opened[0].path)[.posixPermissions] as? Int
        check(opened.count == 1 && opened[0].pathExtension == "ics" && mode == 0o600,"event opens in Calendar from a private file")
        try FileManager.default.removeItem(at:opened[0])
        model.openMessageFind()
        RunLoop.main.run(until:Date().addingTimeInterval(0.25))
        check(k.finn.foundScopes.isEmpty,"opening Find reads nothing")
        model.findInMessages("",scope:.photos)
        RunLoop.main.run(until:Date().addingTimeInterval(0.3))
        check(k.finn.foundScopes == [.photos] && model.messageFind?.results.count == 2,"browse photos without a search term")
        try Proof.render(model,"scroll-shared")
        model.findInMessages("map")
        check(model.messageFind?.scope == .photos,"typing keeps the filter")
        model.closeMessageFind()
        check(k.finn.homeSends.isEmpty && k.finn.questions.isEmpty,"browsing never sends")
    }

    private static func effects() throws {
        let k = Keyboard()
        k.model.play("Confetti",text:"Hi")
        let first = k.model.screenEffect
        k.model.play("Unknown",text:"Hi")
        check(first != nil && k.model.screenEffect == first,"only known effects play")
        let sheet = VStack(spacing:4) {
            ForEach(ScreenEffect.names.sorted(),id:\.self) { name in
                EffectOverlay(effect:.init(name:name,text:"See you soon"),frozen:1.2).frame(width:420,height:150).background(.gray.opacity(0.25))
            }
        }
        let host = NSHostingView(rootView:sheet)
        host.frame = NSRect(x:0,y:0,width:420,height:1390)
        host.layoutSubtreeIfNeeded()
        let image = host.bitmapImageRepForCachingDisplay(in:host.bounds)!
        host.cacheDisplay(in:host.bounds,to:image)
        try image.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"dist/proof/effects.png"))
    }

    private static func rules() {
        check(["👋","❤️","👍🏽🎉","👨‍👩‍👧","🇯🇵🇫🇷🇧🇷"].allSatisfy(MessageStyle.jumbo),"emoji alone are large")
        check(!["","1","#","OK","👋 hi","👋👋👋👋","©"].contains(where:MessageStyle.jumbo),"text, digits and long runs stay in a bubble")
        let value = NSMutableAttributedString(string:"Meet at seven")
        MessageStyle.apply([[8,5,3],[0,4,4],[10,99,1],[-1,2,1],[Int.max,1,1],[1]],to:value)
        let bold = value.attribute(.inlinePresentationIntent,at:9,effectiveRange:nil) as? NSNumber
        check(bold?.uintValue == InlinePresentationIntent([.stronglyEmphasized,.emphasized]).rawValue,"bold italic range")
        check(value.attribute(.underlineStyle,at:0,effectiveRange:nil) != nil &&
              value.attribute(.inlinePresentationIntent,at:0,effectiveRange:nil) == nil,"underline alone, invalid ranges ignored")
        check(MessageTime.header(100,after:nil) == 100 && MessageTime.header(3700,after:100) == 3700 &&
              MessageTime.header(3699,after:100) == nil && MessageTime.header(nil,after:1) == nil,"time after an hour of quiet")
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = TimeZone(identifier:"America/New_York")!
        let now = calendar.date(from:DateComponents(year:2026,month:3,day:9,hour:0,minute:30))!
        check(MessageTime.day(now.addingTimeInterval(-3600),now:now,calendar:calendar) == "Yesterday" &&
              MessageTime.day(now,now:now,calendar:calendar) == "Today","days follow the calendar, not 24 hours")
    }

    private static func conversation() throws {
        let folder = URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent(".build/parity")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let picture = folder.appendingPathComponent("river.pluginPayloadAttachment")
        let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:580,pixelsHigh:304,bitsPerSample:8,
            samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:bitmap)
        NSColor.systemTeal.setFill()
        NSRect(x:0,y:0,width:580,height:304).fill()
        NSGraphicsContext.restoreGraphicsState()
        try bitmap.representation(using:.png,properties:[:])!.write(to:picture)
        let asset = TrayAsset.snapshot(picture)!

        func item(_ id:Int,_ outgoing:Bool,_ date:Double,read:Double? = nil,delivery:String? = nil,
                  files:[NativeMessage.File] = []) -> NativeMessage {
            NativeMessage(id:id,outgoing:outgoing,date:date,read:read,delivery:delivery,edited:false,reply:nil,badges:"",files:files)
        }
        let start = Date().timeIntervalSince1970-9000
        var link = item(1,false,start)
        link.link = .init(title:"River path guide",summary:"",site:"",image:asset,icon:nil)
        var styled = item(2,false,start+20)
        styled.styles = [[8,5,1]]
        styled.stickers = [.init(asset:asset,x:0.95,y:0.95,scale:0.3,rotation:0.2)]
        let emoji = item(3,true,start+4000,read:start+4100,delivery:"Read")
        var ordered = item(4,true,start+4020,delivery:"Delivered",
                           files:[.init(name:"Route.pdf",mime:"application/pdf",path:nil)])
        ordered.parts = [.init(file:0)]
        ordered.layout = [.init(text:"Here’s the route",styles:[],badges:"👍"),.init(part:0),.init(text:"Bring water",styles:[[0,5,2]],badges:"")]
        let k = Keyboard()
        let desk = Desk(k.model)
        desk.local.messagesReader = { _ in }
        k.finn.readHistory = { _,done in
            done(ThreadHistory(session:"dm",source:"photon",turns:[
                .init(question:"",answer:"https://example.com/river",pair:nil,native:link),
                .init(question:"",answer:"Meet at seven",pair:nil,native:styled),
                .init(question:"👋",answer:"",pair:nil,native:emoji),
                .init(question:"Here’s the routeBring water",answer:"",pair:nil,native:ordered)
            ],imessage:true,nativeChat:1,recipient:"+10000000001"))
        }
        desk.messageFinn()
        let model = desk.active
        check(model.transcript.map { $0.header != nil } == [true,false,true] && model.currentExchange.header == nil,
              "times appear at the start and after a gap")
        check(model.latestRead == 3 && model.latestOutgoing == 4,"last read and last delivered messages both keep a receipt")
        let card = model.transcript[0].linkCard
        check(card?.url.absoluteString == "https://example.com/river" && card?.link.title == "River path guide",
              "card opens the address in the message")
        var mixed = model.transcript[0]
        mixed = ConversationTurn(id:mixed.id,question:"",answer:"See https://example.com/river",displayText:"",card:nil,
                                 checked:[],links:[],height:0,native:link)
        check(mixed.linkCard == nil,"text around a link is never hidden by its card")
        let last = model.currentExchange
        let pieces = last.native!.layout!.enumerated().map { last.piece($1,last:$0 == 2) }
        check(pieces[0]?.question == "Here’s the route" && pieces[0]?.native?.badges == "👍" && pieces[1] == nil &&
              pieces[2]?.native?.styles == [[0,5,2]] && pieces[2]?.answer == "","text pieces keep their own reactions and styles")
        check(BubbleIdentity(last) == nil,"a mixed message never becomes a text action target")
        try Proof.render(model,"scroll-parity",height:760)
        try media()
    }

    private static func media() throws {
        var secret = NativeMessage(id:5,outgoing:false,date:100,read:nil,delivery:nil,edited:false,reply:nil,badges:"",files:[])
        secret.effect = "Invisible Ink"
        // The recording is gone but Messages kept what was said.
        var expired = NativeMessage(id:4,outgoing:false,date:105,read:nil,delivery:nil,edited:false,reply:nil,badges:"",
            files:[.init(name:"Attachment",mime:"application/octet-stream",path:nil,transcript:"Running ten minutes late")])
        expired.parts = [.init(file:0)]
        var text = NativeMessage(id:6,outgoing:true,date:110,read:nil,delivery:"Delivered",edited:false,reply:nil,badges:"",files:[])
        text.service = "SMS"
        let k = Keyboard()
        let desk = Desk(k.model)
        desk.local.messagesReader = { _ in }
        k.finn.readHistory = { _,done in
            done(ThreadHistory(session:"dm",source:"photon",turns:[
                .init(question:"",answer:"Surprise dinner on Friday",pair:nil,native:secret),
                .init(question:"",answer:"",pair:nil,native:expired),
                .init(question:"See you there",answer:"",pair:nil,native:text)
            ],imessage:true,nativeChat:1,recipient:"+10000000001"))
        }
        desk.messageFinn()
        let plain = desk.active.currentExchange.mediaHeight
        check(plain == 0,"a receipt and its service share one line")
        try Proof.render(desk.active,"scroll-parity-effects")
    }
}
