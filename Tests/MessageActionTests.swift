import AppKit

extension Tests {
    static func messageActions() {
        let anchor = BubbleIdentity("Are we meeting after lunch?",false,"2:38 PM")
        let first = BubbleIdentity("OK",true,"2:39 PM")
        let last = BubbleIdentity("See you at the cafe",false,"2:40 PM")
        let history = [anchor, first,last]
        func index(_ rows:[BubbleIdentity]) -> Int? { BubbleIdentity.match(1,history:history,visible:rows) }
        check(index(history) == 1, "exact visible bubble and context")
        check(index([first,last]) == 0, "unique following context")
        check(index([first]) == nil, "a short text alone cannot authorize a reaction")
        check(index([anchor,first,first,last]) == nil, "refuse repeated visible bubble")
        check(BubbleIdentity.match(1,history:[anchor,first,first,last],visible:history) == nil,
              "refuse same minute duplicates even if only one is on screen")
        check(index([anchor, .init("OK",false,"2:39 PM")]) == nil, "sender mismatch")
        check(index([anchor, .init("OK",true,"2:40 PM")]) == nil, "stale timestamp")
        check(index([last,first,anchor]) == nil, "neighbor order changed")
        check(index([anchor,.init("OK!",true,"2:39 PM")]) == nil,"edited after selection")
        check(MessageAction.reply.resolve(["Reply…","Copy"]) == "Reply…", "native reply action")
        check(MessageAction.edit.resolve(["Edit","Delete…"]) == "Edit", "edit uses the named action")
        check(MessageAction.undoSend.resolve(["Delete…","Remove","Undo"]) == nil,"delete never substitutes for undo send")
        check(TapbackPicker.title("👍",selected:"👍") == "Remove Thumbs up","mark my selected reaction")
        check(TapbackPicker.title("👍",selected:nil) == "Thumbs up","Finn's reaction is not removable by me")
        check(MessageAction.tapbackDetails.resolve(["Tapback Details…","Heart"]) == "Tapback Details…",
              "details opens its own native action")
        check(MessageAction.tapbackDetails.resolve(["Heart","Add Emoji as Tapback"]) == nil,
              "never react when inspecting Tapbacks")
        check(MessageAction.tapback("❤️").resolve(["Heart","Ha ha!"]) == "Heart", "native heart")
        check(MessageAction.tapback("x").resolve(["Delete…"]) == nil, "ignore unrecognized actions")
        check(MessageAction.tapback("❤️").resolve(["Heart","Heart"]) == nil, "ambiguous actions refused")
        check(MessageAction.sendLater.resolve(["Send","Send now"]) == nil, "never substitute Send for Send Later")
        let target = BubbleIdentity("a verified message",false,"4:20 PM")
        func accepts(_ mode:String="Reply transcript",_ placeholder:String="Reply",_ value:String="",
                     _ bubbles:[BubbleIdentity]?=nil)->Bool {
            ReplyContext.matches(target, transcript:mode, placeholder:placeholder, draft:value, bubbles:bubbles ?? [target])
        }
        check(ReplyContext.sendIndex(["add","Send reply"]) == 1,"single named reply send")
        check(ReplyContext.sendIndex(["Send","Send Reply"]) == nil,"ambiguous send refused")
        check(ReplyContext.sendIndex(["Send edit","Send Later","Send now","Audio"]) == nil,"unrelated controls refused")
        check(accepts(),"verified empty reply target")
        check(ReplyContext.matches(target,transcript:"Reply transcript",placeholder:"Reply",draft:"café",
                                   bubbles:[target],expected:"café"), "verify exact reply draft")
        check(!ReplyContext.matches(target,transcript:"Reply transcript",placeholder:"Reply",draft:"cafe\u{301}",
                                    bubbles:[target],expected:"café"), "do not clear the draft on changed readback")
        check(!accepts("Messages","iMessage"),"main chat is never a reply target")
        check(!accepts("Reply transcript","iMessage"),"wait for the real reply composer")
        check(!accepts("Reply transcript","Reply","already typing"),"never replace a Messages draft")
        check(!accepts("Reply transcript","Reply","",[target,target]),"ambiguous reply refused")
        check(!accepts("Reply transcript","Reply","",[first]),"changed reply target refused")
        func editing(_ original:String = "hello", new:String = "updated", field:String = "updated",
                     hasCancel:Bool = true,hasSend:Bool = true,unique:Bool = true) -> Bool {
            NativeEditGate.canCommit(original:original,replacement:new,readback:field,
                                     cancel:hasCancel,send:hasSend,unique:unique)
        }
        check(editing(),"exact replacement read back inside an edit")
        check(!editing(field:"hello"),"editor ignored the replacement")
        check(!editing(field:"UPDATEd"),"edited text changed before submission")
        check(!editing(new:"  ",field:"  "),"empty edit refused")
        check(!editing(new:"hello",field:"hello"),"unchanged edit refused")
        check(!editing(hasCancel:false) && !editing(hasSend:false),"require both native edit controls")
        check(!editing(unique:false),"multiple editor fields refused")
        let time = Date(timeIntervalSince1970:2000)
        func message(_ seconds:Double, mine:Bool = true) -> NativeMessage {
            NativeMessage(id:Int(seconds)+10,outgoing:mine,date:2000-seconds,read:nil,delivery:"Sent",edited:false,
                          reply:nil,badges:"",files:[])
        }
        check(MessageAction.undoSend.allowed(on:message(119),now:time),"recent sent message")
        check(!MessageAction.undoSend.allowed(on:message(120),now:time),"undo expires")
        check(!MessageAction.undoSend.allowed(on:message(10,mine:false),now:time),"cannot retract incoming message")
        check(MessageAction.edit.allowed(on:message(899),now:time),"edit before deadline")
        check(!MessageAction.edit.allowed(on:message(900),now:time),"edit expires")
        check(!MessageAction.edit.allowed(on:message(-1),now:time),"refuse inconsistent clock")
        let model = Model(index:[],backend:FakeFinn(),files:FakeFiles())
        let desk = Desk(model)
        desk.local.messagesReader = { _ in }
        let fake = model.backend as! FakeFinn
        fake.readHistory = { _,done in
            done(ThreadHistory(session:"dm",source:"photon",turns:[
                .init(question:"The first test message",answer:"",pair:nil,native:message(30)),
                .init(question:"The next test message",answer:"",pair:nil,native:message(20))
            ],imessage:true,nativeChat:2,recipient:"+10000000001"))
        }
        desk.messageFinn()
        let thread = desk.active
        thread.messagesApplication = { .current }
        thread.performMessageAction = { target in
            guard target.target == 1, target.action == .reply else { return .unknown }
            return .noTarget
        }
        thread.nativeAction(.reply,turn:thread.currentExchange)
        RunLoop.main.run(until:Date().addingTimeInterval(0.08))
        check(thread.notice.contains("verify that bubble") && !thread.performingNativeAction,
              "unverified target reports failure, never sends to the conversation")
        check(fake.questions.isEmpty && fake.homeSends.isEmpty && fake.replies.isEmpty,"no fallback message on refusal")
        let photo = "/fixture/one/Example.jpg"
        fake.readHistory = { _,done in
            done(ThreadHistory(session:"dm",source:"photon",turns:[
                .init(question:"Here is the photo",answer:"",pair:nil,native:message(30)),
                .init(question:"",answer:"",pair:nil,images:[photo],native:message(20))
            ],imessage:true,nativeChat:2,recipient:"+10000000001"))
        }
        thread.restoreThread("dm")
        thread.performMessageAction = { request in
            guard request.action == .tapback("👍"), request.target == 1,
                  request.history.last?.body == "Example.jpg" else { return .unknown }
            return .invoked
        }
        thread.warning = ""
        thread.nativeAction(.tapback("👍"),turn:thread.currentExchange)
        RunLoop.main.run(until:Date().addingTimeInterval(0.1))
        check(thread.notice.isEmpty,"uncaptioned photo reaches the native Tapback action")
        check(fake.homeSends.isEmpty,"photo reaction never sends a text")
        let fileURL = URL(fileURLWithPath:photo)
        let targetPhoto = AttachmentTarget(url:fileURL,standalone:true)
        check(targetPhoto.matches(location:nil,filename:"Example.jpg",link:false),"standalone filename match")
        check(!targetPhoto.matches(location:nil,filename:"Example.jpg",link:true),"exclude web preview with matching filename")
        check(!targetPhoto.matches(location:URL(fileURLWithPath:"/fixture/two/Example.jpg"),filename:"Example.jpg",link:false),
              "different path wins over matching name")
        check(!targetPhoto.matches(location:URL(string:"https://example.org/Example.jpg"),filename:"Example.jpg",link:true),
              "remote link with matching name is not the attachment")
        check(targetPhoto.describedFilename("Finn, Example.jpg, 1 image, 4:20 PM",sender:"Finn",time:"4:20 PM") == "Example.jpg",
              "exact file descriptor")
        check(targetPhoto.describedFilename("Finn, Example.jpg, example.org, 1 image, 4:20 PM",sender:"Finn",time:"4:20 PM") == nil,
              "web preview with filename title rejected")
        check(targetPhoto.describedFilename("Finn, 1 image, 4:20 PM",sender:"Finn",time:"4:20 PM") == nil,
              "generic image label never authorizes a reaction")
        let album = AttachmentTarget(url:fileURL,standalone:false)
        check(!album.matches(location:nil,filename:"Example.jpg",link:false) &&
              album.matches(location:fileURL,filename:nil,link:true),"album item requires exact file URL")
        let photoIdentity = BubbleIdentity(attachment:fileURL,turn:thread.currentExchange)!
        let anchorPhoto = [anchor,photoIdentity]
        check(BubbleIdentity.match(1,history:anchorPhoto,visible:anchorPhoto) == 1,"verified adjacent text authorizes media")
        check(BubbleIdentity.match(1,history:anchorPhoto,visible:[anchor,photoIdentity,photoIdentity]) == nil,
              "repeated photo refused")
        check(BubbleIdentity.match(1,history:anchorPhoto,visible:[anchor,.init("Example.jpg",true,photoIdentity.minute)]) == nil,
              "a text filename cannot receive a photo reaction")
        var reacted = thread.currentExchange
        reacted.native?.reactionRevision = 30
        reacted.native?.parts = [.init(photo:0,badges:"👍",myTapback:"👍")]
        let removal = Model.TapbackExpectation(reacted,glyph:"👍",url:fileURL)!
        let change = Model.TapbackExpectation(reacted,glyph:"❤️",url:fileURL)!
        check(!removal.confirmed(reacted) && !change.confirmed(reacted),"a tap alone cannot confirm its own result")
        reacted.native?.reactionRevision = 31
        reacted.native?.parts = [.init(photo:0,badges:"❤️")]
        check(removal.confirmed(reacted) && !change.confirmed(reacted),"Finn's heart cannot confirm my heart")
        reacted.native?.parts = [.init(photo:0,badges:"❤️❤️",myTapback:"❤️")]
        check(change.confirmed(reacted) && !removal.confirmed(reacted),"matching owned attachment Tapback confirms replacement")
        reacted.images = []
        check(!removal.confirmed(reacted),"a vanished attachment cannot confirm removal")
        let oldPhoto = thread.currentExchange
        fake.readHistory = { _,done in
            done(ThreadHistory(session:"dm",source:"photon",turns:[
                .init(question:"Here is the photo",answer:"",pair:nil,native:message(30)),
                .init(question:"",answer:"",pair:nil,images:["/fixture/two/Example.jpg"],native:message(20))
            ],imessage:true,nativeChat:2,recipient:"+10000000001"))
        }
        thread.restoreThread("dm")
        thread.nativeAction(.tapback("👍"),turn:oldPhoto,attachmentURL:fileURL)
        check(!thread.performingNativeAction && thread.notice.contains("verify this attachment"),
              "changed attachment with identical filename cannot receive an old action")
        let later = "Tomorrow morning 🌤️\nSecond line"
        func schedule(_ value:String?, _ placeholder:String = "Send Later", close:Bool = true, pickers:Int = 2) -> Bool {
            ScheduleContext.matches(placeholder:placeholder,close:close,pickers:pickers,value:value,expected:later)
        }
        check(schedule(later),"accept exact schedule readback")
        check(!schedule(nil) && !schedule(later+" "), "refuse missing or changed schedule text")
        check(!schedule(later,"iMessage") && !schedule(later,"Reply"), "refuse ordinary and reply fields")
        check(!schedule(later,close:false) && !schedule(later,pickers:1), "require complete schedule controls")
        thread.editField(later)
        thread.performMessageAction = { request in
            request.action == .sendLater && request.draft == later ? .invoked : .unknown
        }
        thread.scheduleInMessages()
        thread.enter()
        thread.ask()
        RunLoop.main.run(until:Date().addingTimeInterval(0.1))
        check(thread.query.isEmpty && !thread.performingNativeAction,"verified Send Later moves the chat draft")
        thread.editField(later)
        thread.performMessageAction = { _ in .occupied }
        thread.scheduleInMessages()
        RunLoop.main.run(until:Date().addingTimeInterval(0.1))
        check(thread.query == later && thread.notice.contains("existing draft"),"occupied Messages preserves both drafts")
        thread.performMessageAction = { _ in .invoked }
        thread.scheduleInMessages()
        thread.editField("Newer draft")
        RunLoop.main.run(until:Date().addingTimeInterval(0.1))
        check(thread.query == "Newer draft","late success preserves a newer draft")
        check(fake.questions.isEmpty && fake.homeSends.isEmpty && fake.replies.isEmpty,"scheduling never sends now")
        check(BubbleIdentity("hi",false,"7:15\u{202F}PM") == BubbleIdentity("hi",false,"7:15 PM"),
              "localized space in minute text")
    }
}
