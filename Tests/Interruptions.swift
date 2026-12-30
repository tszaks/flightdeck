import AppKit

extension Tests {
    static func interruptions() {
        for kind in ["approval", "clarify"] {
            let service = FakeFinn()
            let request = Model(index: [], backend: service, files: FakeFiles())
            request.attach(Attachment(label: "example", content: "text for initial turn only"))
            request.search("Review")
            request.ask()
            service.pending = Control(
                kind: kind, id: "event", generation: 1, message: "Proceed?", choices: ["once", "deny"])
            service.events[0](.result("Needs input", "s", 3))
            let reply = kind == "approval" ? "deny" : "first two"
            request.search(reply)
            request.enter()
            check(service.replies == [reply], "send only the typed reply for attached " + kind)
        }
        let concurrent = FakeFinn()
        let original = Model(index: [], backend: concurrent, files: FakeFiles())
        let board = Desk(original)
        original.search("First request")
        original.ask()
        original.search("Second request")
        original.ask()
        check(
            concurrent.questions == ["First request", "Second request"] && original.running
                && board.active !== original, "explicit second Ask gets an independent task")
        original.stop()
        board.active.stop()

        let fake = FakeFinn()
        let m = Model(index: [], backend: fake, files: FakeFiles())
        let desk = Desk(m)
        m.search("Do the first task")
        m.ask()
        m.search("once")
        desk.newTask()
        fake.pending = Control(
            kind: "approval", id: "id", generation: 11, message: "Proceed?", choices: ["once", "deny"])
        fake.events[0](.result("Approval needed", "s", 3))
        desk.select(m)
        check(m.control != nil && m.query.isEmpty, "late approval never receives an unrelated draft")
        m.enter()
        check(fake.replies.isEmpty, "Return after a late approval cannot accept prior text")
        let f = FakeFinn()
        let a = Model(index: [], backend: f, files: FakeFiles())
        let tasks = Desk(a)
        a.search("Work")
        a.ask()
        a.search("research proposal")
        f.pending =
            fake.pending
            ?? Control(kind: "approval", id: "id", generation: 11, message: "Proceed?", choices: ["once", "deny"])
        f.events[0](.result("Approval needed", "s", 3))
        check(
            tasks.models.contains { $0.query == "research proposal" || $0.pausedDraft == "research proposal" },
            "prompt preserves ongoing search in separate draft")
        let b = Model(index: [], backend: FakeFinn(), files: FakeFiles())
        let view = Desk(b)
        b.local.clips = ["one", "two", "three"]
        b.openTool("clipboard")
        b.move(1)
        b.local.record("four", types: [])
        check(b.visibleItems[b.toolIndex].title == "two", "new clipboard entries never change explicit selection")
        view.update()
        check(b.visibleItems[b.toolIndex].title == "two", "unrelated activity never changes clipboard selection")
        b.back()
        b.search("hello")
        b.contextMenu()
        b.attach(Attachment(label: "sample", content: "do not lose me"))
        b.openTool("tasks")
        b.back()
        check(
            b.attachment?.content == "do not lose me" && b.query == "hello",
            "temporary task view preserves attachment")
        let c = Model(index: [], backend: FakeFinn(), files: FakeFiles())
        let work = Desk(c)
        c.search("draft")
        work.newTask()
        work.active.openTool("tasks")
        check(
            work.active.visibleItems.contains { $0.title.contains("draft") },
            "draft remains reachable from activity")
        work.clearFinished()
        check(work.models.contains { $0 === c }, "clear finished keeps drafts")
        let stream = FakeFinn()
        let answer = Model(index: [], backend: stream, files: FakeFiles())
        answer.search("chart")
        answer.ask()
        for part in ["Report\n", "``", "`fin", "nlight\n", "{\"title\":\"partial\"}"] {
            stream.events[0](.delta(part))
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        check(answer.answer == "Report\n", "stream keeps the caption")
        check(!answer.answer.contains("partial"), "raw card markup stays out of streaming answers")
        stream.events[0](.result(Tests.sampleCard, "a", 0))
        check(answer.card != nil, "full card delivered")
        let delayedFiles = FakeFiles()
        let guardFinn = FakeFinn()
        let privateQuery = Model(index: [], backend: guardFinn, files: delayedFiles)
        privateQuery.search("payroll")
        privateQuery.enter()
        check(guardFinn.questions.isEmpty, "a fast Return must wait for pending file suggestions")
        delayedFiles.callbacks.last?([Hit(name: "Payroll.pdf", kind: .file)])
        check(privateQuery.selected?.name == "Payroll.pdf", "file is preferred after lookup completes")
        let disabled = Model(index: [], backend: FakeFinn(), files: FakeFiles())
        disabled.search("a@b.com")
        check(disabled.requiresExplicitAsk, "private email local by default")
        disabled.search("What happened in 2026?")
        check(!disabled.requiresExplicitAsk, "ordinary dated questions still work")
    }
}
