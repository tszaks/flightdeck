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
        check(MessageAction.tapback("❤️").resolve(["Heart","Ha ha!"]) == "Heart", "native heart")
        check(MessageAction.tapback("x").resolve(["Delete…"]) == nil, "ignore unrecognized actions")
        check(MessageAction.tapback("❤️").resolve(["Heart","Heart"]) == nil, "ambiguous actions refused")
        check(MessageAction.sendLater.resolve(["Send","Send now"]) == nil, "never substitute Send for Send Later")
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
        check(BubbleIdentity("hi",false,"7:15\u{202F}PM") == BubbleIdentity("hi",false,"7:15 PM"),
              "localized space in minute text")
    }
}
