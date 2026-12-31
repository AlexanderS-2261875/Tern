#if DEBUG
import AppKit
import Carbon.HIToolbox
import AVFoundation
import PDFKit
import WebKit
import TernCore

/// Drives the real app and saves pictures of its window. Only in debug builds:
/// TERN_SMOKE=<demo folder> TERN_SHOTS=<output folder> swift run Tern
/// TERN_ONLY=readme takes the pictures of the README. TERN_ONLY=notebook, pdf, graph, completion, moves, windows, groups, media, rdf, screen or safety runs one part.
enum SmokeTest {
    static func startIfRequested(_ model: AppModel) {
        let variables = ProcessInfo.processInfo.environment
        guard let demo = variables["TERN_SMOKE"], let shots = variables["TERN_SHOTS"] else { return }
        Task {
            if variables["TERN_ONLY"] == "notebook" {
                await runNotebook(model, demo: URL(filePath: demo), shots: URL(filePath: shots))
            } else if variables["TERN_ONLY"] == "pdf" {
                await runPDF(model, demo: URL(filePath: demo), shots: URL(filePath: shots))
            } else if variables["TERN_ONLY"] == "readme" {
                await runReadme(model, demo: URL(filePath: demo), shots: URL(filePath: shots))
            } else if variables["TERN_ONLY"] == "moves" {
                await runMoves(model, demo: URL(filePath: demo), shots: URL(filePath: shots))
            } else if variables["TERN_ONLY"] == "completion" {
                await runGraphCompletion(model, shots: URL(filePath: shots))
            } else if variables["TERN_ONLY"] == "graph" {
                await runGraph(model, demo: URL(filePath: demo), shots: URL(filePath: shots))
            } else if variables["TERN_ONLY"] == "safety" {
                await runSafety(model, demo: URL(filePath: demo))
            } else if variables["TERN_ONLY"] == "screen" {
                await runFullScreen(model, demo: URL(filePath: demo), shots: URL(filePath: shots))
            } else if variables["TERN_ONLY"] == "media" {
                await runMedia(model, demo: URL(filePath: demo), shots: URL(filePath: shots))
            } else if variables["TERN_ONLY"] == "groups" {
                await runGroups(model, demo: URL(filePath: demo), shots: URL(filePath: shots))
            } else if variables["TERN_ONLY"] == "rdf" {
                await runRDF(model, demo: URL(filePath: demo), shots: URL(filePath: shots))
            } else if variables["TERN_ONLY"] == "windows" {
                await runWindows(model, demo: URL(filePath: demo), shots: URL(filePath: shots))
            } else {
                await run(model, demo: URL(filePath: demo), shots: URL(filePath: shots))
            }
            // Leaving like this skips the normal quit, so the next run would bring back what this one typed.
            model.workspace?.all.flatMap(\.allDocuments).forEach { $0.discardDraft() }
            Drafts.finish()
            exit(0)
        }
    }

    private static func pause(_ milliseconds: Int) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }

    private static func shot(_ name: String, _ folder: URL) async {
        await pause(500)
        guard let view = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil })?.contentView?.superview,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return print("NO WINDOW") }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        // Floating panels are windows of their own, so draw them on top.
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        for panel in view.window?.childWindows ?? [] where panel.isVisible {
            guard let content = panel.contentView, let picture = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { continue }
            content.cacheDisplay(in: content.bounds, to: picture)
            print("     panel corner alpha \(picture.colorAt(x: 0, y: 0)?.alphaComponent ?? -1), window opaque \(panel.isOpaque)")
            picture.draw(in: panel.frame.offsetBy(dx: -view.window!.frame.minX, dy: -view.window!.frame.minY))
        }
        NSGraphicsContext.restoreGraphicsState()
        try? bitmap.representation(using: .png, properties: [:])?.write(to: folder.appending(path: "\(name).png"))
    }

    private static func check(_ what: String, _ passed: Bool, _ detail: Any = "") {
        print(passed ? "ok   \(what)" : "FAIL \(what) \(detail)")
    }

    private static func waitForRun(_ model: AppModel) async {
        await pause(100)
        while model.runner.isRunning { await pause(50) }
        await pause(200)
    }

    /// The graphs of a lecture on RDF, to be laid beside what Tern makes of them.
    private static let lecture: [(name: String, text: String)] = [
        ("slide-06", "@prefix : <http://uhasselt.be/> .\n:John_Doe a :Lecturer ; :has_name \"John Doe\" ; :teaches :INFO_H_509 .\n:INFO_H_509 :title \"XML Technologies\" ; a :course ."),
        ("slide-04", "@prefix : <http://e.org/> .\n:vincent_donofrio :has_name \"Vincent D'Onofrio\" ; :starred_in :thirteenth_floor, :law_and_order .\n:law_and_order a :tv_show .\n:thirteenth_floor a :movie ; :released_in \"1999\" ; :same_plot_as :the_matrix .\n:the_matrix a :movie ; :released_in \"1999\" ."),
        ("slide-09", "<http://uniprot.org/#genome> <http://uhasselt.be/#occurs_in> <http://webster.com/#molecular_biology> ; <http://uhasselt.be/#encoded_by> <tag:DNA> ."),
        ("slide-13", "@prefix ex: <http://www.example.org/> .\nex:staffid85740 ex:address [ ex:street \"1501 Grant Avenue\" ; ex:city \"Bedford\" ; ex:state \"Massachusetts\" ; ex:postalcode \"0173\" ] ."),
        ("slide-15", "@prefix ex: <http://www.example.org/> . @prefix uh: <http://uhasselt.be/> . @prefix xsd: <http://www.w3.org/2001/XMLSchema#> .\nuh:webinf ex:title \"Web Information Systems\"@en, \"Webinformatiesystemen\"@nl .\nex:staffid85740 ex:age \"27\"^^xsd:integer ."),
        ("slide-18", "@prefix uh: <http://uhasselt.be/> . @prefix rdf: <http://www.w3.org/1999/02/22-rdf-syntax-ns#> .\nuh:course509 uh:students [ a rdf:Bag ; rdf:_1 uh:amy ; rdf:_2 uh:mohamed ; rdf:_3 uh:john ] ."),
        ("slide-19", "@prefix uh: <http://uhasselt.be/> .\nuh:course509 uh:students ( uh:amy uh:mohamed uh:john ) ."),
        ("slide-20", "@prefix ex: <http://www.example.org/> . @prefix rdf: <http://www.w3.org/1999/02/22-rdf-syntax-ns#> .\nex:item10245 ex:weight 2.4 .\nex:triple123 a rdf:Statement ; rdf:subject ex:item10245 ; rdf:predicate ex:weight ; rdf:object 2.4 ; ex:createdBy ex:staffid85740 ."),
        ("slide-59", "@prefix ex: <http://www.example.org/> . @prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> .\nex:vegetableThaiCurry ex:thaiDishBasedOn ex:coconutMilk .\nex:sebastian a ex:AllergicToNuts ; ex:eats ex:vegetableThaiCurry .\nex:AllergicToNuts rdfs:subClassOf ex:Pitiable .\nex:thaiDishBasedOn rdfs:domain ex:Thai ; rdfs:range ex:Nutty ; rdfs:subPropertyOf ex:hasIngredient .\nex:hasIngredient a rdfs:ContainerMembershipProperty ."),
        ("slide-65", "@prefix dbr: <http://dbpedia.org/resource/> . @prefix dbo: <http://dbpedia.org/ontology/> . @prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> . @prefix xsd: <http://www.w3.org/2001/XMLSchema#> .\ndbr:Bob_Dylan a dbo:Person ; rdfs:label \"Bob Dylan\"@en ; dbo:birthName \"Robert Allen Zimmerman\"@en ; dbo:birthDate \"1941-05-24\"^^xsd:date ; dbo:birthPlace <http://dbpedia.org/resource/Duluth,_Minnesota> ; dbo:award dbr:2016_Nobel_Prize_in_Literature ; dbo:spouse dbr:Sara_Dylan, dbr:Carolyn_Dennis ."),
        ("slide-67", "@prefix dbr: <http://dbpedia.org/resource/> . @prefix dbo: <http://dbpedia.org/ontology/> . @prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> . @prefix owl: <http://www.w3.org/2002/07/owl#> .\ndbr:Bob_Dylan a dbo:Person . dbo:Person rdfs:subClassOf dbo:Animal . dbo:Animal rdfs:subClassOf dbo:Eukaryote . dbo:Eukaryote rdfs:subClassOf dbo:Species . dbo:Species rdfs:subClassOf owl:Thing .\n<http://dbpedia.org/resource/Duluth,_Minnesota> a dbo:City . dbo:City rdfs:subClassOf dbo:Settlement . dbo:Settlement rdfs:subClassOf dbo:PopulatedPlace . dbo:PopulatedPlace rdfs:subClassOf dbo:Place . dbo:Place rdfs:subClassOf owl:Thing ."),
        ("slide-74", "@prefix dbr: <http://dbpedia.org/resource/> . @prefix dbo: <http://dbpedia.org/ontology/> . @prefix ex: <http://e.org/> . @prefix rdf: <http://www.w3.org/1999/02/22-rdf-syntax-ns#> . @prefix xsd: <http://www.w3.org/2001/XMLSchema#> .\ndbr:Bob_Dylan dbo:spouse dbr:Sara_Dylan .\n[] a rdf:Statement ; rdf:subject dbr:Bob_Dylan ; rdf:predicate dbo:spouse ; rdf:object dbr:Sara_Dylan ; ex:start \"1965-11-22\"^^xsd:date ; ex:end \"1977-06-29\"^^xsd:date ."),
        ("both-ways", "@prefix ex: <http://e.org/> . @prefix foaf: <http://xmlns.com/foaf/0.1/> .\nex:ann foaf:knows ex:bob ; ex:likes ex:bob ; ex:trusts ex:ann . ex:bob foaf:knows ex:ann ."),
    ]

    private static func runLecture(_ shots: URL) async {
        for (name, text) in lecture {
            let viewer = RDFGraphViewer()
            viewer.pane.appearance = NSAppearance(named: .aqua)
            viewer.show(text, .turtle)
            for _ in 0..<200 where viewer.places.isEmpty { await pause(20) }
            guard let picture = viewer.pane.picture()?.tiffRepresentation, let data = NSBitmapImageRep(data: picture)?.representation(using: .png, properties: [:]) else { check(name, false); continue }
            try? data.write(to: shots.appending(path: "rdf-\(name).png"))
        }
    }

    /// Prefixes that declare themselves, and the graph beside the text.
    private static func runRDF(_ model: AppModel, demo: URL, shots: URL) async {
        let file = demo.appending(path: "smoke.ttl")
        await runLecture(shots)
        try? "# Demo\n\n@prefix ex: <http://example.org/> .\n\n".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        NSApp.appearance = NSAppearance(named: .aqua)
        model.open(file)
        await pause(500)
        let document = model.active!, view = document.editor.textView
        model.window?.makeFirstResponder(view)
        func type(_ text: String, in other: CodeTextView? = nil) async {
            for character in text {
                (other ?? view).insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0))
                await pause(15)
            }
        }
        view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
        await type("ex:Person a rdfs:")
        await pause(300)
        check("a used prefix declares itself", view.string == "# Demo\n\n@prefix ex: <http://example.org/> .\n@prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> .\n\nex:Person a rdfs:", view.string)
        check("the caret stays", view.selectedRange().location == view.string.utf16.count)
        check("completion goes on", document.editor.assist.shownCompletions.contains { $0.label == "rdfs:Class" }, document.editor.assist.shownCompletions.map(\.label))
        await shot("rdf-1-prefix", shots)
        await type("Cla")
        await pause(200)
        document.editor.assist.accept()
        check("completion is accepted", view.string.hasSuffix("a rdfs:Class"), view.string.suffix(30))
        await type(" .\nex:Student owl")
        await pause(300)
        await type(":")
        view.undoManager?.undo()
        await pause(100)
        check("undo takes the declaration back", !view.string.contains("@prefix owl"), view.string)
        document.editor.assist.dismiss()
        view.setSelectedRange((view.string as NSString).range(of: "ex:Student[^\\n]*", options: .regularExpression))
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("ex:Student a owl:Class ; rdfs:subClassOf ex:Person .\nex:ann a ex:Student ; foaf:name \"Ann\" ; foaf:knows ex:bob ; ex:born \"1999-01-02\"^^xsd:date .\nex:bob a ex:Person ; foaf:knows ex:ann ; ex:address [ ex:city \"Ghent\" ; ex:zip 9000 ] ; ex:likes ( ex:tea ex:cake ) .\n", forType: .string)
        view.paste(nil)
        await pause(1200)
        check("pasted prefixes are declared", ["owl", "foaf", "xsd"].allSatisfy { view.string.contains("@prefix \($0): <") } && document.problems.isEmpty, document.problems)
        view.setSelectedRange(NSRange(location: 8, length: 0))
        await type("\n")
        view.setSelectedRange(NSRange(location: 8, length: 0))
        await type("@prefix sk")
        await pause(300)
        check("declaring offers known names", document.editor.assist.shownCompletions.first?.label == "skos:", document.editor.assist.shownCompletions.map(\.label))
        document.editor.assist.accept()
        check("accepting writes the rest", view.string.contains("@prefix skos: <http://www.w3.org/2004/02/skos/core#> ."), view.string.prefix(120))
        await type("\n@prefix prov:")
        check("the colon writes the rest", view.string.contains("@prefix prov: <http://www.w3.org/ns/prov#> ."), view.string.prefix(200))
        await type("\n@prefix my: <http://my#> .\n")
        check("angle brackets close", view.string.contains("@prefix my: <http://my#> .\n"), view.string.prefix(260))
        await pause(900)
        check("no problems left", document.problems.isEmpty, document.problems)

        check("a turtle file has a graph", model.canPreview)
        model.togglePreview()
        let viewer = document.rdf
        /// Laying a graph out takes a while in a debug build.
        func wait(_ isDone: () -> Bool) async {
            for _ in 0..<200 where !isDone() { await pause(50) }
            await pause(300)
        }
        await wait { !viewer.places.isEmpty }
        check("the graph shows", viewer.pane.window != nil && viewer.graph.nodes.contains { $0.label == "ex:ann" }, viewer.graph.nodes.map(\.label))
        await shot("rdf-2-graph", shots)
        let before = Dictionary(zip(viewer.graph.nodes.map(\.label), viewer.places)) { first, _ in first }
        view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
        await type("ex:eve foaf:knows ex:ann .\n")
        await wait { viewer.graph.nodes.contains { $0.label == "ex:eve" } }
        check("the graph follows typing", viewer.graph.nodes.contains { $0.label == "ex:eve" })
        let after = Dictionary(zip(viewer.graph.nodes.map(\.label), viewer.places)) { first, _ in first }
        check("and what was there stays", ["ex:ann", "ex:bob", "ex:Person"].allSatisfy { hypot(after[$0]!.x - before[$0]!.x, after[$0]!.y - before[$0]!.y) < 60 })
        // A click on a node finds it in the text.
        if let bob = viewer.graph.nodes.firstIndex(where: { $0.label == "ex:bob" }), let window = viewer.pane.window {
            let place = viewer.pane.convert(viewer.point(of: bob), to: nil)
            func event(_ type: NSEvent.EventType) -> NSEvent {
                .mouseEvent(with: type, location: place, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            viewer.pane.mouseMoved(with: event(.mouseMoved))
            check("pointing lights a node up", viewer.hovered == bob)
            await shot("rdf-3-hover", shots)
            viewer.pane.mouseDown(with: event(.leftMouseDown))
            viewer.pane.mouseUp(with: event(.leftMouseUp))
            await pause(200)
            let line = (view.string as NSString).substring(with: (view.string as NSString).lineRange(for: view.selectedRange()))
            check("a click finds it in the text", line.hasPrefix("ex:bob a"), line)
            viewer.pane.mouseExited(with: event(.mouseMoved))
        } else { check("ex:bob is in the graph", false) }
        viewer.showsTypes = false
        viewer.arrange()
        NSApp.appearance = NSAppearance(named: .darkAqua)
        await wait { viewer.graph.nodes.contains { !$0.types.isEmpty } }
        await shot("rdf-4-dark", shots)
        let picture = viewer.pane.picture()
        check("a picture can be copied", (picture?.size.width ?? 0) > 100)
        if let data = picture?.tiffRepresentation { try? data.write(to: shots.appending(path: "rdf-5-picture.tiff")) }

        let big = demo.appending(path: "big.ttl")
        try? ("@prefix ex: <http://e/> .\n" + (0..<3000).map { "ex:n\($0) ex:part ex:n\($0 / 4) ." }.joined(separator: "\n")).write(to: big, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: big) }
        model.open(big)
        model.togglePreview()
        for _ in 0..<200 where model.active!.rdf.graph.nodes.isEmpty { await pause(100) }
        check("a big file shows its first part", model.active!.rdf.graph.nodes.count == 400 && model.active!.rdf.graph.total == 3000)
        await shot("rdf-6-big", shots)
        // Far down, the line added at the top must not move the text under the caret.
        let long = model.active!.editor.textView
        model.active!.editor.goTo(line: 1500)
        await pause(400)
        long.setSelectedRange(NSRange(location: NSMaxRange((long.string as NSString).lineRange(for: long.selectedRange())) - 1, length: 0))
        await type(" ", in: long)
        await type("rdfs", in: long)
        let spot = long.firstRect(forCharacterRange: long.selectedRange(), actualRange: nil).minY
        await type(":", in: long)
        await pause(300)
        let moved = long.firstRect(forCharacterRange: long.selectedRange(), actualRange: nil).minY
        check("text stays put in a long file", long.string.contains("@prefix rdfs: <") && abs(spot - moved) < 1.5, "\(spot) \(moved)")
        while long.undoManager?.canUndo == true { long.undoManager?.undo() }
        await pause(100)
        model.close(model.active!)
        await pause(300)
        check("closing the graph's tab is safe", model.active === document)
        model.togglePreview()
        await pause(200)
        check("the graph closes", viewer.pane.window == nil)
    }

    /// What must hold when things go wrong: a crash, a stubborn program, text that changes during a rename.
    private static func runSafety(_ model: AppModel, demo: URL) async {
        let first = demo.appending(path: "one"), second = demo.appending(path: "two")
        for folder in [first, second] { try? FileManager.default.removeItem(at: folder) }
        func write(_ url: URL, _ text: String) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
        func append(_ text: String, to document: Document) {
            let view = document.editor.textView
            view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
            view.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        let note = first.appending(path: "note.txt"), book = first.appending(path: "book.ipynb"), other = second.appending(path: "other.txt")
        write(note, "kept\n")
        write(book, "{\"cells\": [{\"cell_type\": \"code\", \"execution_count\": null, \"id\": \"a\", \"metadata\": {}, \"outputs\": [], \"source\": [\"x = 1\"]}], \"metadata\": {}, \"nbformat\": 4, \"nbformat_minor\": 5}")
        write(other, "other\n")

        // Unsaved text is on disk within seconds, and a new start brings it back.
        model.open(first)
        model.open(note)
        append("typed", to: model.active!)
        model.open(book)
        let viewer = model.active!.notebook!
        viewer.editor(for: viewer.cells[0]).textView.insertText("y = 2\n", replacementRange: NSRange(location: 0, length: 0))
        await pause(2800)
        let unsaved = try? model.fileToShare(note)
        check("sharing from the tree sends unsaved text", unsaved != note && unsaved.flatMap { try? String(contentsOf: $0, encoding: .utf8) } == "kept\ntyped", unsaved as Any)
        check("a new file can be shared", (try? Document().fileToShare())?.lastPathComponent == "Untitled.py")
        let kept = Drafts.all()
        check("unsaved text and cells are kept aside", kept.count == 2, kept.map(\.path))
        write(note, "changed elsewhere\n")
        let fresh = Workspace()
        fresh.main.restore()
        await pause(500)
        let back = fresh.main.allDocuments
        let text = back.first { $0.name == "note.txt" }, cells = back.first { $0.name == "book.ipynb" }
        check("a new start brings the text back, unsaved", text?.editor.text == "kept\ntyped" && text?.isDirty == true, text?.editor.text ?? "none")
        check("saving it would ask about the newer file", text?.changedOnDisk == true)
        check("and the cells", cells?.notebook?.cells.first?.source == "y = 2\nx = 1" && cells?.isDirty == true)
        fresh.main.discardAll()
        fresh.stop()
        model.discardAll()
        check("nothing is kept once it is let go", Drafts.all().isEmpty, Drafts.all().count)

        // A tab of a project in the background closes there, and leaves the project in front alone.
        write(note, "kept\n")
        model.open(first)
        model.open(note)
        let behind = model.active!
        model.open(second)
        model.open(other)
        model.close(behind)
        check("a background tab closes", !model.allDocuments.contains { $0 === behind } && model.active?.name == "other.txt", model.active?.name ?? "none")

        // A renamed picture is still followed.
        let picture = second.appending(path: "a.svg")
        write(picture, "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"10\" height=\"10\"/>")
        model.open(picture)
        model.submit(.rename(model.active!.url!), "b.svg")
        write(second.appending(path: "b.svg"), "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"30\" height=\"10\"/>")
        model.active!.reloadIfChanged()
        check("a renamed picture still follows its file", (model.active?.viewer?.pixels).map { $0.width == $0.height * 3 } == true, "\(String(describing: model.active?.viewer?.pixels))")

        // Stop ends a program that ignores being asked.
        let run = Task { await model.runner.run([Command(URL(filePath: "/bin/sh"), ["-c", "trap '' TERM; while :; do /bin/sleep 0.1; done"], in: demo)], title: "stubborn") }
        await pause(500)
        model.runner.stop()
        await pause(4200)
        check("Stop ends a program that ignores it", !model.runner.isRunning)
        if !model.runner.isRunning { _ = await run.value }

        // Another tab changed and was not checked yet; the server must still place the edits right.
        let helper = second.appending(path: "helper.py"), main = second.appending(path: "main.py")
        write(helper, "def greet():\n    return 1\n")
        write(main, "from helper import greet\n\nprint(greet())\n")
        model.open(helper)
        let library = model.active!
        model.open(main)
        // Knowing the installed Pythons can start the server anew.
        for _ in 0..<150 where model.interpreters.isEmpty { await pause(100) }
        await pause(300)
        for _ in 0..<150 where model.active?.server?.state != .ready || library.server == nil { await pause(100) }
        await pause(800)
        library.editor.textView.insertText("# a new first line\n", replacementRange: NSRange(location: 0, length: 0))
        model.active!.editor.goTo(line: 3, column: 7)
        await model.renameSymbol(to: "welcome")
        check("rename places edits in text only just typed", library.editor.text == "# a new first line\ndef welcome():\n    return 1\n"
            && model.active?.editor.text == "from helper import welcome\n\nprint(welcome())\n", "\(library.editor.text)\n\(model.active?.name ?? "") \(model.active?.editor.text ?? "") \(model.allDocuments.map(\.name))")
        model.discardAll()

        // A page may not send the reader to a website by itself.
        let page = HTMLPage()
        page.show("<meta http-equiv=\"refresh\" content=\"0;url=http://127.0.0.1:8765/x.html\">hello", folder: demo)
        await pause(2000)
        check("HTML cannot leave the page by itself", page.view.url?.host() == nil, page.view.url as Any)
        Drafts.finish()
    }

    /// Completion in a graph, with real key presses and clicks.
    private static func runGraphCompletion(_ model: AppModel, shots: URL) async {
        NSApp.appearance = NSAppearance(named: .aqua)
        await pause(1000)
        model.newGraph()
        await pause(700)
        guard let graph = model.active?.graph, let window = NSApp.windows.first(where: \.isVisible) else { return check("a new graph opens", false) }
        func editor() -> NSTextView? { window.firstResponder as? NSTextView }
        func key(_ code: UInt16, _ characters: String) async {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                window.sendEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                  context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!)
            }
            await pause(60)
        }
        func type(_ text: String) async {
            for letter in text { await key(0, String(letter)) }
            await pause(200)
        }
        func plane(_ view: NSView?) -> GraphCanvas.Plane? { view.flatMap { ($0 as? GraphCanvas.Plane) ?? $0.subviews.lazy.compactMap(plane).first } }
        func fields(_ view: NSView?) -> [FormulaField.Field] { view.map { ($0 as? FormulaField.Field).map { [$0] } ?? $0.subviews.flatMap(fields) } ?? [] }
        /// From the graph's own coordinates, which count down from its top left corner.
        func place(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
            let right = plane(window.contentView)!, frame = right.convert(right.bounds, to: nil)
            return NSPoint(x: frame.minX - 341 + x, y: frame.maxY - y)
        }
        func click(_ point: NSPoint) async {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
                await pause(40)
            }
            await pause(300)
        }
        func isBesideItsLine() -> Bool {
            guard let field = fields(window.contentView).first(where: { $0.currentEditor() != nil }) else { return false }
            let frame = field.convert(field.bounds, to: nil), corner = place(graph.fieldFrame.minX, graph.fieldFrame.maxY)
            return abs(frame.minY - corner.y) < 6 && abs(frame.minX - corner.x) < 6
        }
        let (down, tab, back, left, escape) = (("\u{F701}", UInt16(125)), ("\t", UInt16(48)), ("\u{7F}", UInt16(51)), ("\u{F702}", UInt16(123)), ("\u{1B}", UInt16(53)))
        func press(_ key_: (String, UInt16)) async { await key(key_.1, key_.0); await pause(200) }

        await type("y = si")
        check("typing two letters offers functions", graph.suggestions.first?.name == "sin", graph.suggestions.map(\.name))
        check("the list is beside its line", isBesideItsLine(), graph.fieldFrame)
        await press(down)
        check("the down arrow chooses the next", graph.suggested == 1, graph.suggested)
        await press(escape)
        check("Escape closes it and stays in the line", graph.suggestions.isEmpty && editor() != nil)
        await type("n")
        await press(tab)
        check("Tab accepts", graph.lines[0].text == "y = sin()" && editor()?.selectedRange().location == 8, "\(graph.lines[0].text) \(String(describing: editor()?.selectedRange()))")
        await type("x) + 1")
        check("typing the closing parenthesis steps over it", graph.lines[0].text == "y = sin(x) + 1", graph.lines[0].text)

        // Lines that wait empty, then a click into one of them.
        let first = graph.insert(), second = graph.insert()
        await pause(500)
        check("empty lines are there", graph.lines.count == 3 && graph.focused == second)
        let waiting = fields(window.contentView).first { $0.stringValue.isEmpty && $0.currentEditor() == nil }
        if let waiting { await click(waiting.convert(NSPoint(x: 30, y: 10), to: nil)) }
        check("a click goes into the line", graph.focused == first, graph.lines.map(\.text))
        await type("ga")
        check("the list follows to that line", isBesideItsLine(), graph.fieldFrame)
        await shot("completion-1-line", shots)
        let list = graph.fieldFrame
        await click(place(list.minX + 60, list.maxY + 6 + 113 + 4 + 13 + 26))
        check("a click takes the second suggestion", graph.lines[1].text.hasPrefix("gamma_pdf(") || graph.lines[1].text.hasPrefix("gamma("), "\(graph.lines[1].text) \(graph.suggestions.map(\.name))")
        check("and typing goes on in the line", editor() != nil && graph.focused == first)

        // Moving away from the word must not leave a list that would replace the wrong part.
        graph.focused = second
        await pause(300)
        await type("2*co")
        await press(left)
        await press(left)
        await press(left)
        check("moving the caret away closes the list", graph.suggestions.isEmpty, graph.suggestions.map(\.name))
        editor()?.moveToEndOfDocument(nil)
        await type("s")
        await press(tab)
        check("accepts at the end again", graph.lines.last?.text == "2*cos()", graph.lines.last?.text ?? "")
        // The name in front of parentheses that are there already.
        editor()?.setSelectedRange(NSRange(location: 2, length: 3))
        await type("tan")
        await press(tab)
        check("keeps the parentheses that are there", graph.lines.last?.text == "2*tan()" && editor()?.selectedRange().location == 6, "\(graph.lines.last?.text ?? "") \(String(describing: editor()?.selectedRange()))")
        editor()?.moveToEndOfDocument(nil)
        graph.insert(text: "beta = 2")
        graph.focused = second
        await pause(300)
        editor()?.selectAll(nil)
        await type("3*beta")
        check("a name of one's own is left alone", graph.suggestions.isEmpty, graph.suggestions.map(\.name))
        editor()?.selectAll(nil)
        await type("s")
        check("one letter opens nothing", graph.suggestions.isEmpty)
        // The rows must follow the word: the picture has to show range on top, not radians.
        editor()?.selectAll(nil)
        await type("ra")
        await pause(300)
        await type("n")
        check("the list narrows to range", graph.suggestions.first?.name == "range", graph.suggestions.map(\.name))
        await shot("completion-3-narrowed", shots)
        await press(escape)
        editor()?.selectAll(nil)
        await type("s")
        editor()?.complete(nil)
        await pause(200)
        check("until asked for", graph.suggestions.first?.name == "sin", graph.suggestions.map(\.name))
        await press(escape)
        editor()?.moveToEndOfDocument(nil)
        editor()?.selectAll(nil)
        await press(back)
        await type("sqrt")
        await press(("(", 0))
        check("typing on past a full name closes the list", graph.suggestions.isEmpty && editor()?.string == "sqrt(", editor()?.string ?? "")
        await shot("completion-2-end", shots)
    }

    /// Types formulas into a graph the way a person would.
    /// The pictures in the README, twice as sharp as the screen. The demo folder needs `notes` and `website` in it.
    private static func runReadme(_ model: AppModel, demo: URL, shots: URL) async {
        NSApp.appearance = NSAppearance(named: .aqua)
        await pause(1000)
        let notes = demo.appending(path: "notes")
        func file(_ name: String, _ text: String) -> URL {
            let url = notes.appending(path: name).standardizedFileURL
            try? text.write(to: url, atomically: true, encoding: .utf8)
            return url
        }
        func picture(_ name: String) async {
            await pause(900)
            guard let view = model.window?.contentView?.superview,
                  let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width) * 2, pixelsHigh: Int(view.bounds.height) * 2, bitsPerSample: 8,
                                                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return check(name, false) }
            bitmap.size = view.bounds.size
            view.cacheDisplay(in: view.bounds, to: bitmap)
            // Pages of a notebook are web views, which draw elsewhere.
            func pages(_ view: NSView) -> [WKWebView] { (view as? WKWebView).map { [$0] } ?? view.subviews.flatMap(pages) }
            for page in pages(view) {
                let shown = page.visibleRect.intersection(page.bounds)
                guard !shown.isEmpty else { continue }
                let configuration = WKSnapshotConfiguration()
                configuration.rect = shown
                configuration.snapshotWidth = NSNumber(value: Double(shown.width) * 2)
                guard let image = try? await page.takeSnapshot(configuration: configuration) else { continue }
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
                image.draw(in: page.convert(shown, to: nil))
                NSGraphicsContext.restoreGraphicsState()
            }
            let saved: ()? = try? bitmap.representation(using: .png, properties: [:])?.write(to: shots.appending(path: "\(name).png"))
            check("picture \(name)", saved != nil)
        }
        _ = file("walk.py", """
        import random
        from statistics import mean


        def walk(steps: int) -> list[int]:
            \"""Where a coin-tossing walker stands after each step.\"""
            place, path = 0, []
            for _ in range(steps):
                place += random.choice([-1, 1])
                path.append(place)
            return path


        ends = [abs(walk(100)[-1]) for _ in range(1000)]
        print(f"On average {mean(ends):.1f} steps from home")

        """)
        model.open(demo.appending(path: "website"))
        model.open(notes)
        for project in model.projects where !["notes", "website"].contains(project.name) { model.close(project) }

        // Wide enough for the names of the files.
        func split(_ view: NSView?) -> NSSplitView? { view.flatMap { ($0 as? NSSplitView) ?? $0.subviews.lazy.compactMap(split).first } }
        split(model.window?.contentView)?.setPosition(200, ofDividerAt: 0)
        await pause(300)

        // Graphs.
        let waves = file("waves.graph", """
        y = a*sin(x) for a in range(1, 4)
        y = 6*exp(-x**2/8)
        y = x**2/4 - 6 for x in range(-6, 7)
        (x + 6)**2 + (y - 6)**2 <= 4
        f(x) = sqrt(x) if x > 0 else -x/2
        integral(exp(-t**2), t, 0, x) + sum(1/n**2 for n in range(1, 10))
        k = 2.5
        y = k*cos(x/2) - 7
        """)
        model.open(waves)
        await pause(900)
        guard let graph = model.active?.graph else { return check("a graph opens", false) }
        check("every formula can be read", graph.lines.allSatisfy { graph.results[$0.id]?.error == nil }, graph.results.values.compactMap(\.error?.message))
        graph.focused = nil
        await picture("graph")

        model.newGraph()
        await pause(800)
        for letter in "y = gau" {
            (model.window?.firstResponder as? NSTextView)?.insertText(String(letter), replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        await pause(400)
        check("completion shows", model.active?.graph?.suggestions.first?.name == "normal")
        await picture("graph-completion")
        model.discardAll()

        // A notebook, with only what Python brings itself.
        func cell(_ kind: String, _ id: String, _ source: String) -> [String: Any] {
            var cell: [String: Any] = ["cell_type": kind, "id": id, "metadata": [String: String](), "source": source]
            if kind == "code" { (cell["outputs"], cell["execution_count"]) = ([String](), NSNull()) }
            return cell
        }
        let content: [String: Any] = ["metadata": [String: String](), "nbformat": 4, "nbformat_minor": 5, "cells": [
            cell("markdown", "a", "# Random walks\n\nToss a coin, step **left** or **right**. How far from home after 100 steps?"),
            cell("code", "b", "import random\nfrom itertools import accumulate\n\nrandom.seed(4)\nwalks = [list(accumulate(random.choices([-1, 1], k=100))) for _ in range(5)]\nprint('Ends:', [walk[-1] for walk in walks])"),
            cell("code", "c", """
            from IPython.display import HTML

            rows = ''.join(f'<tr><td>{n}</td><td>{min(w)}</td><td>{max(w)}</td><td>{w[-1]}</td></tr>' for n, w in enumerate(walks))
            HTML(f'<table><tr><th>walk</th><th>min</th><th>max</th><th>end</th></tr>{rows}</table>')
            """)]]
        let notebookFile = notes.appending(path: "walks.ipynb").standardizedFileURL
        try? JSONSerialization.data(withJSONObject: content).write(to: notebookFile)
        model.open(notebookFile)
        await pause(2000)
        guard let document = model.active, let notebook = document.notebook else { return check("a notebook opens", false) }
        model.run()
        await pause(500)
        for _ in 0..<300 where notebook.isBusy { await pause(100) }
        check("the notebook ran", notebook.cells.last?.outputs.first?["data"]["text/html"].text.contains("<table") == true, notebook.kernel)
        _ = model.save(document)
        notebook.selected = notebook.cells[0].id
        await pause(1000)
        await picture("notebook")
        model.discardAll()

        // The editor. Without a run: its output would show the path of the demo folder.
        model.open(notes.appending(path: "walk.py"))
        await pause(3000)
        await picture("editor")
        model.workspace?.all.forEach { $0.discardAll() }
    }

    private static func runGraph(_ model: AppModel, demo: URL, shots: URL) async {
        NSApp.appearance = NSAppearance(named: .aqua)
        await pause(1000)
        model.open(demo)
        model.newGraph()
        await pause(700)
        guard let document = model.active, let graph = document.graph else { return check("a new graph opens", false) }
        func editor() -> NSTextView? { NSApp.windows.first(where: \.isVisible)?.firstResponder as? NSTextView }
        func type(_ text: String) async {
            for letter in text { editor()?.insertText(String(letter), replacementRange: NSRange(location: NSNotFound, length: 0)) }
            await pause(250)
        }
        func press(_ command: Selector) async {
            editor()?.doCommand(by: command)
            await pause(300)
        }
        let enter = #selector(NSResponder.insertNewline(_:))
        check("a new graph is ready to type in", editor() != nil)
        await shot("graph-1-empty", shots)
        await type("y = x**2/4 for x in range(-4, 5)")
        check("typing reaches the line", graph.lines[0].text == "y = x**2/4 for x in range(-4, 5)", graph.lines[0].text)
        check("a range draws its nine values", graph.drawings.first?.drawing.dots.count == 9, graph.drawings.count)
        await press(enter)
        guard graph.lines.count == 2, graph.focused == graph.lines[1].id, editor() != nil else { return check("Return starts the next line", false) }
        check("Return starts the next line", true)
        await type("y = 5gau")
        check("completion finds a formula by its meaning", graph.suggestions.first?.name == "normal", graph.suggestions.map(\.name))
        await shot("graph-2-completing", shots)
        await press(enter)
        check("accepting fills it in", graph.lines[1].text == "y = 5normal(x, mu, sigma)", graph.lines[1].text)
        check("and adds its sliders", graph.lines.dropFirst(2).map(\.text) == ["mu = 0", "sigma = 1"], graph.lines.map(\.text))
        check("the field shows it", editor()?.string == graph.lines[1].text, editor()?.string ?? "no editor")
        await shot("graph-3-accepted", shots)
        await press(enter)
        await type("y = k*sin(x) - 3")
        let id = graph.lines[2].id
        check("an unknown name offers a slider", graph.results[id]?.error?.missing == ["k"])
        graph.define(["k"], after: id)
        await pause(300)
        check("and works once it is there", graph.results[id]?.error == nil && graph.drawings.count == 3, graph.lines.map(\.text))
        let slider = graph.lines[3].id
        graph.beginSliding()
        graph.setNumber(2.5, of: slider)
        check("a slider changes its line", graph.lines[3].text == "k = 2.5", graph.lines[3].text)
        await press(#selector(NSResponder.cancelOperation(_:)))
        graph.takeKeyboard()
        await pause(200)
        // The window may be behind others here, so this asks it directly.
        let window = NSApp.windows.first(where: \.isVisible)
        func send(_ name: String) { _ = window?.firstResponder?.tryToPerform(Selector((name)), with: nil) }
        let edit = NSApp.mainMenu?.items.compactMap(\.submenu).flatMap(\.items).first { $0.keyEquivalent == "z" && $0.keyEquivalentModifierMask == .command }
        check("the menu's Undo reaches the graph", edit?.action == Selector(("undo:")) && edit?.target == nil, "\(String(describing: edit?.action))")
        check("the plane has the keyboard", window?.firstResponder is GraphCanvas.Plane)
        send("undo:")
        check("undo takes the slider back", graph.lines[3].text == "k = 1", graph.lines[3].text)
        send("redo:")
        for text in ["(x + 6)**2 + (y - 6)**2 <= 4", "integral(exp(-t**2), t, 0, x) + sum(1/n**2 for n in range(1, 10))", "f(x) = sqrt(x) if x > 0 else -x/2", "diff(f(x), x)", "1/3 + 2**5"] { graph.insert(text: text) }
        await pause(600)
        check("everything can be read", graph.lines.allSatisfy { graph.results[$0.id]?.error == nil }, graph.results.values.compactMap(\.error?.message))
        graph.focused = nil
        await pause(300)
        func plane(_ view: NSView?) -> GraphCanvas.Plane? { view.flatMap { ($0 as? GraphCanvas.Plane) ?? $0.subviews.lazy.compactMap(plane).first } }
        let canvas = plane(NSApp.windows.first(where: \.isVisible)?.contentView)
        if let canvas {
            canvas.probe(at: CGPoint(x: canvas.bounds.midX + 4, y: canvas.bounds.midY + 4))
            check("the pointer finds a point", graph.probe != nil)
        }
        await shot("graph-4-many", shots)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        await shot("graph-5-dark", shots)
        graph.probe = nil
        check("an axis takes a Python range", graph.setAxis(isX: true, "range(-2*pi, 2*pi)") && abs(graph.x.upperBound - 2 * .pi) < 1e-6, graph.x)
        graph.fit()
        await pause(400)
        await shot("graph-6-fit", shots)
        let url = demo.appending(path: "demo.graph")
        try? document.write(to: url)
        check("saves", !document.isDirty && document.name == "demo.graph")
        let again = try? Document(contentsOf: url)
        check("and opens the same", again?.graph?.lines.map(\.text) == graph.lines.map(\.text) && again?.isDirty == false)
        graph.load("1-(1-s^r)^b\ns = range(0.1, 1, 0.1)\nr = 5\nb = 2  #: range(-10, 10)")
        graph.setText("b = 20", of: graph.lines[3].id)
        check("a number typed past the end moves the slider's end", graph.lines[3].slider?.high == 100)
        check("a number in a file has a slider", graph.lines[2].slider != nil)
        await pause(400)
        graph.fit()
        await pause(400)
        check("fitting listed values finds their width", graph.x.lowerBound > -0.1 && graph.x.upperBound < 1.1, graph.x)
        await shot("graph-7-list", shots)
        let started = Date()
        for _ in 0..<60 {
            graph.pan(5, 2)
            await pause(1)
        }
        await pause(100)
        print("     60 moves took \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        print("     unsaved at the end: \(document.isDirty)")
        // Closing would ask about the changes, and nobody is there to answer.
        model.discardAll()
    }

    /// Runs cells on a real kernel. TERN_NOTEBOOK names a notebook to take a picture of as well.
    private static func runNotebook(_ model: AppModel, demo: URL, shots: URL) async {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        await pause(1200)
        /// Drawing views into a picture leaves cells out, so this draws the layers, then the web views on top.
        func shot(_ name: String, _ folder: URL) async {
            await pause(700)
            guard let view = NSApp.windows.first(where: \.isVisible)?.contentView?.superview,
                  let context = CGContext(data: nil, width: Int(view.bounds.width), height: Int(view.bounds.height), bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return print("NO WINDOW") }
            // A window in the background may not have drawn everything yet; this makes it.
            if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) { view.cacheDisplay(in: view.bounds, to: bitmap) }
            await pause(300)
            view.effectiveAppearance.performAsCurrentDrawingAppearance { view.layer?.render(in: context) }
            func pages(_ view: NSView) -> [WKWebView] { (view as? WKWebView).map { [$0] } ?? view.subviews.flatMap(pages) }
            for page in pages(view) {
                // A view's visible rectangle can reach past its own edges.
                let shown = page.visibleRect.intersection(page.bounds)
                guard !shown.isEmpty else { continue }
                let configuration = WKSnapshotConfiguration()
                configuration.rect = shown
                guard let picture = try? await page.takeSnapshot(configuration: configuration),
                      let image = picture.cgImage(forProposedRect: nil, context: nil, hints: nil) else { continue }
                context.draw(image, in: page.convert(shown, to: nil))
            }
            guard let image = context.makeImage() else { return }
            try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: folder.appending(path: "\(name).png"))
        }
        let url = demo.appending(path: "demo.ipynb")
        func code(_ id: String, _ source: String) -> String {
            "{\"cell_type\": \"code\", \"execution_count\": null, \"id\": \"\(id)\", \"metadata\": {}, \"outputs\": [], \"source\": [\"\(source)\"]}"
        }
        let cells = ["{\"cell_type\": \"markdown\", \"id\": \"m\", \"metadata\": {}, \"source\": [\"# Clustering\\n\", \"A **small** notebook.\\n\", \"\\n\", \"| a | b |\\n\", \"|---|---|\\n\", \"| 1 | 2 |\"]}",
                     code("a", "x = 6\\nprint('hello', x * 7)"), code("b", "import pandas as pd\\npd.DataFrame({'n': [1, 2], 'sum': [3, 4]})"),
                     code("c", "import matplotlib.pyplot as plt\\nplt.figure(figsize=(5, 2.4))\\nplt.plot([1, 4, 9, 16])\\nplt.show()"),
                     code("d", "1 / 0"), code("e", "print('not reached')")]
        try? "{\"cells\": [\(cells.joined(separator: ","))], \"metadata\": {}, \"nbformat\": 4, \"nbformat_minor\": 5}".write(to: url, atomically: true, encoding: .utf8)
        model.open(demo)
        model.open(url)
        await pause(2000)
        guard let document = model.active, let notebook = document.notebook else { return check("a notebook opens as cells", false) }
        check("a notebook opens as cells", notebook.cells.count == 6 && !document.isDirty)
        await shot("nb-1-opened", shots)
        func finished() async {
            for _ in 0..<1800 where notebook.isBusy { await pause(100) }
            await pause(800)
        }
        func text(_ i: Int) -> String { notebook.cells[i].outputs.map { $0["text"].text + $0["data"]["text/plain"].text + ($0["ename"].string ?? "") }.joined() }
        model.run()
        await finished()
        check("Run All prints", text(1) == "hello 42\n", "\(text(1)) \(notebook.kernel)")
        check("shows a table", notebook.cells[2].outputs.first?["data"]["text/html"].text.contains("<table") == true, notebook.cells[2].outputs)
        check("shows a plot", notebook.cells[3].outputs.contains { $0["data"]["image/png"] != .null }, notebook.cells[3].outputs.count)
        check("stops at the first error", text(4) == "ZeroDivisionError" && notebook.cells[5].outputs.isEmpty, text(4) + text(5))
        check("numbers the runs", notebook.cells[1].executionCount == 1 && notebook.cells[4].executionCount == 4)
        check("new outputs make the tab unsaved", document.isDirty)
        notebook.selected = notebook.cells[0].id
        await shot("nb-2-ran", shots)

        let first = notebook.cells[1].id
        notebook.edit(first)
        await pause(300)
        let view = notebook.editor(for: notebook.cells[1]).textView
        check("the cell takes the keyboard", view.window?.firstResponder === view)
        view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
        view.insertText("\nx + 1", replacementRange: NSRange(location: NSNotFound, length: 0))
        let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .shift, timestamp: 0, windowNumber: view.window!.windowNumber,
                                   context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
        view.keyDown(with: key)
        await finished()
        check("Shift-Return runs the edited cell, variables kept", text(1) == "hello 42\n7", text(1))
        check("and moves on", notebook.selected == notebook.cells[2].id)

        notebook.insert(.code, at: 6)
        let added = notebook.editor(for: notebook.cells[6]).textView
        added.insertText("import time\ntime.sleep(60)", replacementRange: NSRange(location: 0, length: 0))
        notebook.run(notebook.cells[6].id)
        await pause(1500)
        check("a long cell shows as running", model.isRunning)
        await shot("nb-3-running", shots)
        model.stop()
        await finished()
        check("Stop interrupts it", !model.isRunning && text(6) == "KeyboardInterrupt" && notebook.kernel == .ready, "\(text(6)) \(notebook.kernel)")

        notebook.delete(notebook.cells[6].id)
        check("saves", model.save(document) && !document.isDirty)
        let saved = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        check("the file holds code and outputs", (try? Notebook(saved))?.cells.count == 6 && saved.contains("x + 1") && saved.contains("image/png"))
        notebook.delete(first)
        notebook.undoDelete()
        check("a deleted cell comes back", notebook.cells[1].id == first && !document.isDirty)

        if let path = ProcessInfo.processInfo.environment["TERN_NOTEBOOK"] {
            model.open(URL(filePath: path))
            await pause(2500)
            await shot("nb-4-real", shots)
            NSApp.appearance = NSAppearance(named: .aqua)
            await pause(1500)
            await shot("nb-5-light", shots)
        }
        model.close(document)
    }

    /// Marks up a PDF with real clicks and reads the saved file back.
    private static func runPDF(_ model: AppModel, demo: URL, shots: URL) async {
        let url = demo.appending(path: "paper.pdf")
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let context = CGContext(url as CFURL, mediaBox: &box, nil) else { return check("makes a PDF", false) }
        for page in 1...3 {
            context.beginPDFPage(nil)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            for line in 0..<12 {
                ("Page \(page), line \(line): the quick brown fox jumps over the lazy dog." as NSString)
                    .draw(at: NSPoint(x: 60, y: 760 - line * 22), withAttributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.black])
            }
            context.endPDFPage()
        }
        NSGraphicsContext.current = nil
        context.closePDF()

        model.open(url)
        await pause(1200)
        guard let document = model.active, let viewer = document.pdf, let first = viewer.pdf?.page(at: 0) else { return check("a PDF opens in its own view", false) }
        check("a PDF opens in its own view", viewer.pageCount == 3, viewer.pageCount)
        let layer = viewer.pane.layerView
        /// How much of what the pages show is ink; a blank stretch of paper has none.
        func ink() -> Int {
            let pages = viewer.pane.view
            guard let picture = pages.bitmapImageRepForCachingDisplay(in: pages.bounds) else { return 0 }
            pages.cacheDisplay(in: pages.bounds, to: picture)
            try? picture.representation(using: .png, properties: [:])?.write(to: shots.appending(path: "13-pdf-pages.png"))
            var found = 0
            for x in stride(from: 0, to: picture.pixelsWide, by: 3) {
                for y in stride(from: 0, to: picture.pixelsHigh, by: 3) where (picture.colorAt(x: x, y: y)?.brightnessComponent ?? 1) < 0.5 { found += 1 }
            }
            return found
        }
        check("opens at the top of page 1", ink() > 8000 && viewer.page == 1, "\(ink()) on page \(viewer.page)")
        func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint { layer.convert(viewer.pane.view.convert(NSPoint(x: x, y: y), from: first), from: viewer.pane.view) }
        func mouse(_ type: NSEvent.EventType, _ place: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: layer.convert(place, to: nil), modifierFlags: [], timestamp: 0, windowNumber: layer.window!.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        func drag(_ from: NSPoint, _ to: NSPoint) async {
            layer.mouseDown(with: mouse(.leftMouseDown, from))
            layer.mouseDragged(with: mouse(.leftMouseDragged, NSPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2 + 6)))
            layer.mouseDragged(with: mouse(.leftMouseDragged, to))
            layer.mouseUp(with: mouse(.leftMouseUp, to))
            await pause(150)
        }
        func types() -> [String] { first.annotations.compactMap(\.type) }

        for (tool, y) in [(PDFViewer.Tool.highlight, 765.0), (.underline, 743.0), (.strikethrough, 721.0)] {
            viewer.choose(tool)
            await drag(point(62, y), point(330, y))
        }
        check("highlight, underline and strike through", types() == ["Highlight", "Underline", "StrikeOut"], types())
        check("marking makes the tab unsaved", document.isDirty)
        for (tool, from, to) in [(PDFViewer.Tool.pen, NSPoint(x: 80, y: 420), NSPoint(x: 220, y: 380)), (.rectangle, NSPoint(x: 260, y: 440), NSPoint(x: 380, y: 370)),
                                 (.oval, NSPoint(x: 400, y: 440), NSPoint(x: 520, y: 370)), (.arrow, NSPoint(x: 100, y: 300), NSPoint(x: 240, y: 340))] {
            viewer.choose(tool)
            await drag(point(from.x, from.y), point(to.x, to.y))
        }
        check("draws ink, shapes and an arrow", Array(types().suffix(4)) == ["Ink", "Square", "Circle", "Line"], types())
        viewer.choose(.text)
        await drag(point(300, 300), point(300, 300))
        if let field = layer.subviews.first as? NSTextField { field.stringValue = "Check this" }
        viewer.pane.finishTyping()
        check("adds a text box", first.annotations.last?.contents == "Check this", types())
        await shot("13-pdf", shots)
        let count = first.annotations.count
        await pause(100)
        viewer.undo()
        check("undo removes the last mark", first.annotations.count == count - 1, first.annotations.count)
        viewer.redo()
        check("redo brings it back", first.annotations.count == count, first.annotations.count)
        await pause(100)
        viewer.choose(.select)
        let before = first.annotations.first { $0.type == "Square" }!.bounds
        await drag(point(before.minX + 2, before.midY), point(before.minX + 42, before.midY))
        let after = first.annotations.first { $0.type == "Square" }!.bounds
        check("a shape can be moved", abs(after.minX - before.minX - 40) < 2, "\(before) \(after)")
        await pause(100)
        viewer.choose(.eraser)
        await drag(point(after.minX + 2, after.midY), point(after.minX + 2, after.midY))
        check("the eraser removes a mark", !types().contains("Square"), types())

        func highlight(_ page: PDFPage?) -> [CGFloat] {
            guard let color = page?.annotations.first(where: { $0.type == "Highlight" })?.color.usingColorSpace(.deviceRGB) else { return [] }
            return [color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent].map { ($0 * 100).rounded() }
        }
        let fresh = highlight(first)
        let onDisk = try? Data(contentsOf: url)
        let copy = try? document.fileToShare()
        let sent = copy.flatMap { PDFDocument(url: $0) }?.page(at: 0)
        check("sharing sends unsaved marks along", copy != url && copy?.lastPathComponent == "paper.pdf" && highlight(sent) == fresh, copy as Any)
        check("and saves nothing", document.isDirty && document.url == url.standardizedFileURL && (try? Data(contentsOf: url)) == onDisk)
        check("saves", model.save(document) && !document.isDirty)
        let saved = PDFDocument(url: url)?.page(at: 0)
        check("a highlight looks the same once reopened", !fresh.isEmpty && highlight(saved) == fresh, "\(fresh) \(highlight(saved))")
        check("a saved file is shared itself", (try? document.fileToShare()) == url.resolvingSymlinksInPath())
        check("AirDrop takes it", NSSharingService(named: .sendViaAirDrop)?.canPerform(withItems: [url]) == true)
        model.share(document, under: model.shareAnchor)
        await pause(900)
        check("the Share button is in the window", model.shareAnchor?.window === model.window && model.window != nil)
        // What another reader makes of the saved page.
        if let picture = saved?.thumbnail(of: NSSize(width: 1190, height: 1684), for: .cropBox).tiffRepresentation, let bitmap = NSBitmapImageRep(data: picture) {
            try? bitmap.representation(using: .png, properties: [:])?.write(to: shots.appending(path: "13-pdf-saved.png"))
        }
        let kinds = saved?.annotations.compactMap(\.type).filter { $0 != "Popup" } ?? []
        check("the saved file keeps the marks and text", kinds.count == 7 && saved?.string?.contains("quick brown fox") == true, kinds)
        await pause(100)
        viewer.query = "lazy dog"
        viewer.find()
        check("search finds every line", viewer.matches?.count == 36, "\(String(describing: viewer.matches))")
        viewer.go(to: 3)
        await pause(400)
        check("jumps to a page", viewer.page == 3, viewer.page)
        model.close(document)
        try? FileManager.default.removeItem(at: url)
    }

    /// Everything that needs the language server.
    private static func runPython(_ model: AppModel, demo: URL, shots: URL) async {
        let folder = demo.appending(path: "ingest")
        func write(_ name: String, _ text: String) -> URL {
            let url = folder.appending(path: name)
            try? text.write(to: url, atomically: true, encoding: .utf8)
            return url
        }
        let helper = write("helper.py", "def greet(name: str, times: int = 1) -> str:\n    \"\"\"Say hello.\"\"\"\n    return f\"Hello {name!r:>{times}} {name.upper()}\" * times\n")
        let main = write("main.py", "from helper import greet\n\nprint(greet(\"Ada\"))\nprint(greet(\"Bob\", 2))\n")
        model.open(helper)
        model.open(main)
        let document = model.active!, editor = document.editor, view = editor.textView
        for _ in 0..<100 where document.server?.state != .ready { await pause(100) }
        check("new tab has the keyboard", view.window?.firstResponder === view, view.window?.firstResponder as Any)
        check("language server starts", document.server?.state == .ready)
        await pause(700)
        check("clean file has no problems", document.problems.isEmpty, document.problems)
        func type(_ text: String) async {
            for character in text {
                if character == "\n" { view.insertNewline(nil) } else { view.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0)) }
                await pause(30)
            }
            await pause(250)
        }
        func press(_ code: UInt16, _ characters: String) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: view.window!.windowNumber, context: nil,
                                         characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
            view.keyDown(with: event)
        }
        func labels() -> [String] { editor.assist.shownCompletions.map(\.label) }

        view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
        await type("text = \"a\"\ntext.spl")
        check("no warning while the list is open", document.problems.isEmpty, document.problems)
        check("members complete while typing", labels().first == "split", labels().prefix(5))
        await shot("a-completion", shots)
        press(48, "\t")
        await pause(400)
        check("tab accepts and adds a call", view.string.hasSuffix("text.split()"), view.string.suffix(30))
        check("argument hint appears", !editor.assist.panels.isEmpty)
        await shot("b-signature", shots)
        await type(")")
        press(36, "\r")
        await type("gre")
        check("own functions complete", labels().first == "greet", labels().prefix(5))
        press(53, "\u{1B}")
        check("escape closes the list", !editor.assist.isCompleting)
        await type("\nPurePa")
        let offered = editor.assist.shownCompletions.first { $0.label == "PurePath" }
        check("offers automatic imports", offered?.source == "pathlib", labels().prefix(5))
        if editor.assist.shownCompletions.first?.label == "PurePath" {
            press(36, "\r")
            await pause(200)
            check("import is added", view.string.contains("from pathlib import PurePath") && view.string.hasSuffix("\nPurePath"), view.string)
            view.undoManager?.undo()
            await pause(200)
            check("undo takes back the completion and its import", !view.string.contains("pathlib") && view.string.hasSuffix("\nPurePa"), view.string)
            check("undo leaves the caret, not a selection", view.selectedRange() == NSRange(location: view.string.utf16.count, length: 0), view.selectedRange())
            view.undoManager?.redo()
            await pause(200)
            check("redo brings both back", view.string.contains("from pathlib import PurePath") && view.string.hasSuffix("\nPurePath"), view.string)
            view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
        }
        await type("\nx: int = \"no\"\nprint(f\"{gre")
        check("completes inside f-strings", labels().first == "greet", labels().prefix(5))
        press(53, "\u{1B}")
        await type("et(text)}\")")
        await pause(1200)
        check("type errors are reported", document.problems.contains { $0.severity == .warning && $0.message.contains("int") }, document.problems)
        await type("\ndef broken(a)\n")
        press(53, "\u{1B}")
        await pause(1500)
        let text = view.string as NSString
        let colon = document.problems.first { $0.message.contains("':'") }
        check("a missing colon is an error", colon?.severity == .error, document.problems)
        check("its underline is on text", colon.map { text.substring(with: $0.range) == ")" } == true, colon.map { text.substring(with: $0.range) } ?? "")
        await shot("b2-problems", shots)
        let (caret, before) = (view.selectedRange(), view.string)
        func replace(_ range: NSRange, _ text: String) { view.insertText(text, replacementRange: range) }
        replace(NSRange(location: 0, length: 0), "\n")
        let moved = document.problems.first { $0.message.contains("':'") }
        check("underlines move with their text", moved?.range.location == (colon?.range.location ?? 0) + 1, document.problems)
        replace(NSRange(location: 0, length: 1), "")
        let header = (view.string as NSString).range(of: "def broken(a)")
        if header.location != NSNotFound {
            replace(NSRange(location: NSMaxRange(header), length: 0), " ")
            check("the line being typed drops its underline", !document.problems.contains { $0.message.contains("':'") }, document.problems)
            replace(NSRange(location: NSMaxRange(header), length: 1), "")
        }
        check("the text is as before", view.string == before, view.string)
        view.setSelectedRange(caret)
        await pause(900)
        view.undoManager?.undo()
        await type(" # gre")
        check("stays quiet in comments", !editor.assist.isCompleting)

        let call = (view.string as NSString).range(of: "greet(\"Ada").location
        view.setSelectedRange(NSRange(location: call + 2, length: 0))
        await pause(500)
        await editor.assist.showHover(at: call + 2)
        check("hover explains", !editor.assist.panels.isEmpty)
        await shot("c-hover", shots)
        if let popup = editor.assist.panels.last {
            editor.assist.pointer = { NSPoint(x: popup.frame.midX, y: popup.frame.midY) }
            view.onHover(nil)
            await pause(900)
            check("hover stays under the pointer", popup.isVisible)
            editor.assist.pointer = { NSPoint(x: popup.frame.maxX + 200, y: popup.frame.minY - 200) }
            await pause(900)
            check("hover closes once the pointer leaves", !popup.isVisible)
            editor.assist.pointer = { NSEvent.mouseLocation }
        }
        editor.assist.dismiss()

        // Command and right click, as a real event at the function's place on screen.
        let glyphs = view.layoutManager!.glyphRange(forCharacterRange: NSRange(location: call + 2, length: 1), actualCharacterRange: nil)
        var point = view.layoutManager!.boundingRect(forGlyphRange: glyphs, in: view.textContainer!)
        point = point.offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
        let click = NSEvent.mouseEvent(with: .rightMouseDown, location: view.convert(NSPoint(x: point.midX, y: point.midY), to: nil), modifierFlags: .command, timestamp: 0,
                                       windowNumber: view.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        view.rightMouseDown(with: click)
        await pause(500)
        if case .locations(_, let found)? = model.palette {
            check("command right click lists usages", found.count >= 3, found)
            let items = await model.paletteItems(model.palette!)
            await shot("d-usages", shots)
            if let second = items.first(where: { $0.title.contains("Bob") }) {
                model.choose(second)
                await pause(200)
                check("choosing a usage jumps there", document.line == found[items.firstIndex { $0.id == second.id }!].line, document.line)
            } else { check("usages show their line", false, items.map(\.title)) }
        } else { check("command right click lists usages", false) }

        model.goBack()
        await pause(200)
        check("go back returns", NSLocationInRange(view.selectedRange().location, NSRange(location: call, length: 6)), view.selectedRange())
        model.goToDefinition()
        await pause(500)
        check("definition opens the other file", model.active?.name == "helper.py" && model.active?.line == 1, model.active?.name ?? "")
        await pause(700)
        await shot("e-fstring", shots)
        model.showSymbols()
        await pause(400)
        if case .symbols(let symbols)? = model.palette { check("lists symbols", symbols.first?.name == "greet", symbols) } else { check("lists symbols", false) }
        model.palette = nil
        model.active!.editor.goTo(line: 1, column: 6)
        await pause(100)
        await model.renameSymbol(to: "welcome")
        check("rename changes both files", view.string.contains("import welcome") && !view.string.contains("greet(\"") && model.active!.editor.text.contains("def welcome"), view.string)
        let other = model.active!
        other.editor.textView.undoManager?.undo()
        check("rename can be undone", other.editor.text.contains("def greet"))

        model.newDocument()
        model.active!.editor.textView.insertText("x = {  'a':1 }", replacementRange: NSRange(location: 0, length: 0))
        model.format()
        for _ in 0..<40 where !model.active!.editor.text.contains("\"a\": 1") { await pause(100) }
        check("formats with ruff", model.active!.editor.text == "x = {\"a\": 1}\n", model.active!.editor.text)

        model.newDocument()
        model.active!.editor.textView.insertText("import os\n\n\ndef add(item, items=[]):\n    total = 1\n    return itme\n", replacementRange: NSRange(location: 0, length: 0))
        await pause(2000)
        let found = model.active!.problems.map(\.message)
        check("ruff and ty report together", found.contains { $0.contains("imported but unused") } && found.contains { $0.contains("mutable") || $0.contains("data structures") } && found.filter { $0.contains("itme") }.count == 1, found)
        await shot("b3-lint", shots)

        let script = write("script.py", "# /// script\n# dependencies = [\"six\"]\n# ///\nimport six\n\nsix.\n")
        model.open(script)
        await pause(1500)
        let scripted = model.active!
        check("script choice", model.currentChoice == .script)
        model.sync()
        await waitForRun(model)
        await pause(2000)
        check("script environment is found", model.environment(for: scripted) != nil)
        scripted.editor.goTo(line: 6, column: 5)
        await pause(200)
        scripted.editor.assist.complete()
        await pause(500)
        let names = scripted.editor.assist.shownCompletions.map(\.label)
        check("script packages complete", names.contains("PY3"), names.prefix(5))
        scripted.editor.assist.dismiss()
        model.showsOutput = false
        for name in ["helper.py", "main.py", "script.py"] { try? FileManager.default.removeItem(at: folder.appending(path: name)) }
    }

    /// Drags a tab out into its own window, works in both, and puts it back.
    /// Text files between windows, beside every other kind of tab: each time the editor must be there, and take typing.
    private static func runMoves(_ model: AppModel, demo: URL, shots: URL) async {
        guard let workspace = model.workspace else { return check("has a workspace", false) }
        let folder = demo.appending(path: "moves")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func file(_ name: String, _ text: String) -> URL {
            let url = folder.appending(path: name).standardizedFileURL
            try? text.write(to: url, atomically: true, encoding: .utf8)
            return url
        }
        let code = String(repeating: "print('hello')\n", count: 80)
        let python = file("code.py", code), graph = file("curve.graph", "y = x\n"), other = file("other.py", code)
        let picture = file("a.svg", "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"10\" height=\"10\"/>")
        let paper = folder.appending(path: "paper.pdf").standardizedFileURL
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        if let context = CGContext(paper as CFURL, mediaBox: &box, nil) {
            context.beginPDFPage(nil)
            context.endPDFPage()
            context.closePDF()
        }
        await pause(1000)
        model.open(folder)

        func works(_ document: Document, in owner: AppModel?, _ what: String) {
            let (pane, view) = (document.editor.pane, document.editor.textView)
            let host = pane.superview
            let isShown = pane.window != nil && pane.window === owner?.window && host?.window != nil && !pane.isHiddenOrHasHiddenAncestor
                && pane.frame == host?.bounds && pane.frame.width > 300 && pane.frame.height > 200 && !view.visibleRect.isEmpty
            let before = document.editor.text
            view.window?.firstResponder?.tryToPerform(#selector(NSResponder.insertText(_:)), with: "#")
            let isTyped = document.editor.text != before
            check(what, isShown && isTyped, "pane \(pane.frame) in \(String(describing: host.map { Swift.type(of: $0) })) \(host?.bounds ?? .zero), window right \(pane.window != nil && pane.window === owner?.window), typed \(isTyped), focus \(String(describing: owner?.window?.firstResponder.map { Swift.type(of: $0) }))")
        }

        for (name, neighbours) in [("a graph", [graph]), ("a PDF", [paper]), ("a picture", [picture]), ("code", [other]), ("all kinds", [graph, paper, other]), ("nothing", [])] {
            model.discardAll()
            await pause(200)
            model.open(python)
            for url in neighbours { model.open(url) }
            await pause(300)
            guard let document = model.documents.first(where: { $0.name == "code.py" }) else { check("opens", false); continue }
            // Dragging a tab presses on it first, which brings it to the front; a file from the tree stays behind.
            for isInFront in [true, false] {
                if isInFront { model.activate(document) } else if let last = model.documents.last { model.activate(last) }
                await pause(300)
                if isInFront { workspace.moveToNewWindow(document, at: NSPoint(x: 500, y: 700)) } else { workspace.drop(python, from: model, at: NSPoint(x: 5000, y: 5000)) }
                await pause(700)
                let owner = workspace.others.last
                works(document, in: owner, "beside \(name), \(isInFront ? "in front" : "behind"): the editor shows in its new window and takes typing")
                if let owner, let window = owner.window {
                    window.setContentSize(NSSize(width: 820, height: 560))
                    await pause(200)
                    works(document, in: owner, "beside \(name): and after resizing")
                }
                workspace.move(document, to: model)
                await pause(500)
                works(document, in: model, "beside \(name): and back in the main window")
            }
        }
        // The real thing: the mouse takes a tab out of the window.
        for (name, neighbours) in [("a graph and a PDF", [graph, paper]), ("code", [other])] {
            model.discardAll()
            await pause(200)
            model.open(python)
            for url in neighbours { model.open(url) }
            await pause(400)
            guard let main = model.window, let document = model.documents.first else { continue }
            let from = NSPoint(x: model.sidebarWidth + 50, y: main.frame.height - 26), to = NSPoint(x: from.x + 200, y: from.y - 300)
            for (step, type) in ([.leftMouseDown] + Array(repeating: .leftMouseDragged, count: 8) + [.leftMouseUp] as [NSEvent.EventType]).enumerated() {
                let t = CGFloat(min(step, 8)) / 8
                NSApp.postEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: main.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!, atStart: false)
                await pause(40)
            }
            await pause(900)
            check("the mouse drags it out", workspace.others.count == 1 && document.name == "code.py", workspace.others.count)
            works(document, in: workspace.others.last, "dragged by its tab beside \(name): shows and takes typing")
            workspace.move(document, to: model)
            await pause(500)
            works(document, in: model, "and back beside \(name)")
        }
        // A file that was not open yet, straight out of the tree.
        model.discardAll()
        model.open(graph)
        await pause(300)
        workspace.drop(python, from: model, at: NSPoint(x: 5000, y: 5000))
        await pause(700)
        if let document = workspace.others.last?.active { works(document, in: workspace.others.last, "a file dragged from the tree shows and takes typing") } else { check("a file dragged from the tree opens", false) }
        workspace.all.forEach { $0.discardAll() }
        try? FileManager.default.removeItem(at: folder)
    }

    /// In full screen macOS puts the title bar in a window of its own, over the top of this one. The tabs must stay clear of it.
    private static func runFullScreen(_ model: AppModel, demo: URL, shots: URL) async {
        let folder = demo.appending(path: "screen")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = ["one.md", "two.md"].map { folder.appending(path: $0).standardizedFileURL }
        for file in files { try? "text\n".write(to: file, atomically: true, encoding: .utf8) }
        await pause(1200)
        model.open(folder)
        for file in files { model.open(file) }
        await pause(600)
        func fill(_ window: NSWindow, _ on: Bool) async {
            // macOS refuses it to an app that is not in front, and at times for no clear reason.
            for _ in 0..<3 where window.styleMask.contains(.fullScreen) != on {
                NSApp.activate()
                window.makeKeyAndOrderFront(nil)
                await pause(500)
                window.toggleFullScreen(nil)
                await pause(2500)
            }
        }
        /// Whether something lies over the first tab.
        func isCovered(_ model: AppModel) -> Bool {
            guard let window = model.window, let place = model.documents.first.flatMap({ model.tabPlaces[$0.id] }) else { return true }
            let onScreen = NSRect(x: window.frame.minX + place.minX, y: window.frame.maxY - place.maxY, width: place.width, height: place.height)
            for other in NSApp.windows where other !== window && other.isVisible && other.alphaValue > 0 {
                guard other.frame.intersects(onScreen) else { continue }
                // The window of the title bar stays, but is clear once the bar in it is hidden.
                if let bar = window.standardWindowButton(.closeButton), bar.window === other, bar.isHiddenOrHasHiddenAncestor { continue }
                print("     \(type(of: other)) \(other.frame) tab \(onScreen)")
                return true
            }
            return false
        }
        guard let window = model.window else { return check("has a window", false) }
        let before = model.tabPlaces[model.documents[0].id]?.minY
        await fill(window, true)
        check("fills the screen", window.styleMask.contains(.fullScreen))
        check("nothing covers the tabs", !isCovered(model))
        let place = model.tabPlaces[model.documents[0].id] ?? .zero
        check("the tabs are at the top", place.minY >= 0 && place.maxY < 60, place)
        // What a click on the first tab would reach.
        let middle = NSPoint(x: window.frame.minX + place.midX, y: window.frame.maxY - place.midY)
        let hit = NSWindow.windowNumber(at: middle, belowWindowWithWindowNumber: 0)
        check("a click reaches the tabs", hit == window.windowNumber, NSApp.window(withWindowNumber: hit).map { "\(type(of: $0)), clicks pass: \($0.ignoresMouseEvents)" } ?? "window \(hit) of another app: \((CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(hit)) as? [[String: Any]])?.first?[kCGWindowOwnerName as String] ?? "unknown")")
        NSApp.deactivate()
        await pause(400)
        NSApp.activate()
        await pause(800)
        check("nor after going to another app", !isCovered(model))
        let buttons = FullScreenButtons.places(for: model)
        check("the window buttons are in the row", model.buttonPlaces.count == 3 && buttons.allSatisfy { $0.minX > 0 && $0.maxX < 90 && $0.minY > 0 && $0.maxY < 52 }, buttons)
        // The word macOS sends when the pointer is at the top edge.
        func menuBar(_ kind: Int) {
            var event: EventRef?
            CreateEvent(nil, OSType(kEventClassMenu), UInt32(kind), 0, EventAttributes(kEventAttributeNone), &event)
            if let event { SendEventToEventTarget(event, GetApplicationEventTarget()) }
        }
        menuBar(kEventMenuBarShown)
        check("hears of the menu bar", MenuBarWatch.isShown)
        if CGPreflightPostEventAccess(), let home = CGEvent(source: nil)?.location {
            // The real pointer, if this may move it: macOS then fills the strip of the title bar.
            func move(_ y: CGFloat) async {
                for step in 0..<8 {
                    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: 700 + step, y: Int(y)), mouseButton: .left)?.post(tap: .cghidEventTap)
                    await pause(20)
                }
                await pause(1200)
            }
            await move(300)
            await move(0)
            let strip = window.standardWindowButton(.closeButton)?.window
            check("nothing slides in with the menu bar", MenuBarWatch.isShown && strip !== window && strip?.contentView?.isHidden == true)
            await move(300)
            CGWarpMouseCursorPosition(home)
            menuBar(kEventMenuBarShown)
        } else { print("     not allowed to move the pointer") }
        // A screen with a notch has room for the menu bar above the window, so make as if this one has none.
        model.menuBarOverlap = 24
        await pause(600)
        check("the tabs go below the menu bar", abs((model.tabPlaces[model.documents[0].id]?.minY ?? 0) - place.minY - 24) < 1)
        await shot("18a-menu-bar", shots)
        menuBar(kEventMenuBarHidden)
        await pause(600)
        check("and come back up", model.menuBarOverlap == 0 && abs((model.tabPlaces[model.documents[0].id]?.minY ?? 0) - place.minY) < 1, "\(model.menuBarOverlap) \(model.tabPlaces[model.documents[0].id] ?? .zero)")
        await shot("18-full-screen", shots)
        /// A real click, at a place from the top left of the window.
        func click(_ point: CGPoint) async {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: point.x, y: window.frame.height - point.y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { NSApp.postEvent(event, atStart: false) }
            }
            await pause(1200)
        }
        let lights = buttons
        let sidebarButton = CGPoint(x: lights[2].maxX + 26, y: lights[2].midY)
        await click(sidebarButton)
        let moved = model.tabPlaces[model.documents[0].id] ?? .zero
        check("its button hides the sidebar, and the tabs move up", moved.minX < place.minX && moved.minX > sidebarButton.x + 14, moved)
        await click(sidebarButton)
        check("and shows it again", abs((model.tabPlaces[model.documents[0].id]?.minX ?? 0) - place.minX) < 1)
        await click(CGPoint(x: lights[2].midX, y: lights[2].midY))
        await pause(1500)
        check("the green button leaves full screen", !window.styleMask.contains(.fullScreen))
        await fill(window, false)
        check("the title bar is back", window.standardWindowButton(.closeButton)?.window === window && window.standardWindowButton(.closeButton)?.isHiddenOrHasHiddenAncestor == false)
        check("the tabs return to their place", !window.styleMask.contains(.fullScreen) && model.tabPlaces[model.documents[0].id]?.minY == before, model.tabPlaces[model.documents[0].id] ?? .zero)
        await shot("18b-back", shots)

        // Half a screen, as beside another app.
        let paper = folder.appending(path: "paper.pdf").standardizedFileURL, book = folder.appending(path: "book.ipynb").standardizedFileURL
        var box = CGRect(x: 0, y: 0, width: 400, height: 560)
        if let pdf = CGContext(paper as CFURL, mediaBox: &box, nil) {
            for _ in 0..<3 { pdf.beginPDFPage(nil); pdf.fill(CGRect(x: 40, y: 400, width: 300, height: 12)); pdf.endPDFPage() }
            pdf.closePDF()
        }
        try? #"{"cells":[{"cell_type":"code","execution_count":null,"id":"a","metadata":{},"outputs":[],"source":["1+1"]}],"metadata":{},"nbformat":4,"nbformat_minor":5}"#.write(to: book, atomically: true, encoding: .utf8)
        let normal = window.frame
        func splits(_ view: NSView) -> [NSSplitView] { (view as? NSSplitView).map { [$0] } ?? view.subviews.flatMap(splits) }
        /// Whether everything is inside the window. What does not fit is cut off at both sides.
        func fits() -> Bool {
            guard let split = window.contentView.flatMap({ splits($0).first }) else { return false }
            let frame = split.convert(split.bounds, to: nil)
            let pane = model.active?.pdf?.pane.view.convert(model.active?.pdf?.pane.view.bounds ?? .zero, to: nil) ?? .zero
            let isInside = frame.minX > -1 && frame.maxX < window.frame.width + 1 && pane.minX > -1 && pane.maxX < window.frame.width + 1
            if !isInside { print("     window \(window.frame.width) split \(frame) pane \(pane)") }
            return isInside
        }
        func showsSidebar() -> Bool {
            guard let split = window.contentView.flatMap({ splits($0).first }), let side = split.arrangedSubviews.first else { return false }
            return !split.isSubviewCollapsed(side) && !side.isHidden && side.convert(side.bounds, to: nil).maxX > 100
        }
        for (name, file) in [("pdf", paper), ("notebook", book)] {
            model.open(file)
            for width in [1180, 750, 640] {
                window.setFrame(NSRect(x: 60, y: 120, width: width, height: 760), display: true)
                await pause(900)
                check("a \(name) fits in \(width)", window.frame.width == CGFloat(width) && fits(), window.frame.width)
                check(width < 820 ? "without the sidebar" : "with the sidebar", showsSidebar() == (width >= 820), model.tabPlaces[model.documents[0].id] ?? .zero)
                let front = model.active.flatMap { model.tabPlaces[$0.id] } ?? .zero
                check("the tab in front is in sight", front.minX > 0 && front.maxX < CGFloat(width) - 100, front)
                await shot("18c-\(name)-\(width)", shots)
            }
        }
        // The sidebar on purpose, in the narrowest window.
        model.open(paper)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        await pause(400)
        NSApp.sendAction(#selector(NSSplitViewController.toggleSidebar(_:)), to: nil, from: nil)
        await pause(1200)
        check("a pdf fits beside the sidebar in 640", showsSidebar() && fits(), model.tabPlaces[model.documents[0].id] ?? .zero)
        await shot("18d-pdf-sidebar-640", shots)
        window.setFrame(normal, display: true)
        await pause(600)

        model.workspace?.moveToNewWindow(model.documents[1], at: NSPoint(x: 500, y: 700))
        await pause(1500)
        guard let other = model.workspace?.others.first, let small = other.window else { return check("a second window", false) }
        await fill(small, true)
        check("nor in a window of its own", small.styleMask.contains(.fullScreen) && !isCovered(other))
        await fill(small, false)
        model.close(model.project)
        try? FileManager.default.removeItem(at: folder)
    }

    /// A video that turns from red to blue halfway, so a frame says where it is from.
    private static func makeVideo(_ url: URL, seconds: Int) async throws {
        let (width, height) = (640, 360)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<seconds * 10 {
            while !input.isReadyForMoreMediaData { await pause(5) }
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
            guard let buffer else { continue }
            CVPixelBufferLockBaseAddress(buffer, [])
            let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
            context.setFillColor(frame < seconds * 5 ? CGColor(srgbRed: 0.8, green: 0.1, blue: 0.1, alpha: 1) : CGColor(srgbRed: 0.1, green: 0.1, blue: 0.8, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: frame * (width - 40) / (seconds * 10), y: 160, width: 40, height: 40))
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10))
        }
        input.markAsFinished()
        await writer.finishWriting()
    }

    private static func runMedia(_ model: AppModel, demo: URL, shots: URL) async {
        let folder = demo.appending(path: "media")
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func file(_ name: String) -> URL { folder.appending(path: name).standardizedFileURL }
        let (video, sound, foreign, notes) = (file("lecture.mp4"), file("talk.wav"), file("old.mkv"), file("notes.md"))
        do {
            try await makeVideo(video, seconds: 40)
            let format = AVAudioFormat(standardFormatWithSampleRate: 22050, channels: 1)!, buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 22050 * 20)!
            buffer.frameLength = buffer.frameCapacity
            // Loud first, then silent, then loud.
            for index in 0..<Int(buffer.frameLength) {
                let second = Double(index) / 22050
                buffer.floatChannelData![0][index] = (8..<12).contains(second) ? 0 : Float(sin(second * 1400) * abs(sin(second * 1.3)) * 0.8)
            }
            try AVAudioFile(forWriting: sound, settings: format.settings).write(from: buffer)
        } catch { return check("sample recordings", false, error) }
        try? Data([0x1A, 0x45, 0xDF, 0xA3]).write(to: foreign)
        try? "# Notes\n".write(to: notes, atomically: true, encoding: .utf8)
        try? "1\n00:00:09,000 --> 00:00:14,000\nA limit is <i>not</i> a value\n".write(to: file("lecture.srt"), atomically: true, encoding: .utf8)
        let settings = Preferences.shared
        (settings.mediaRate, settings.mediaVolume, settings.mediaCaptions) = (1, 1, true)
        settings.mediaPositions = MediaPositions()
        await pause(1200)
        model.open(folder)
        model.open(video)
        guard let media = model.active?.media else { return check("a video opens in the player", false) }
        media.setMuted(true)
        for _ in 0..<50 where media.state == .loading { await pause(100) }
        check("a video opens in the player", media.state == .ready && media.hasVideo && media.videoSize == CGSize(width: 640, height: 360) && abs(media.duration - 40) < 0.2, "\(media.state) \(media.duration)")
        await pause(500)
        check("it waits to be played", !media.isPlaying && media.time == 0)
        check("it takes the keys", model.window?.firstResponder === media.pane)

        func key(_ text: String, code: UInt16 = 0) {
            model.window?.firstResponder?.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: model.window!.windowNumber,
                                                                       context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!)
        }
        key(" ")
        await pause(1500)
        check("Space plays", media.isPlaying && media.time > 0.5 && media.time < 2.5, media.time)
        key("l")
        await pause(600)
        check("L skips ahead", media.time > 10 && media.time < 14, media.time)
        check("subtitles beside the file are shown", media.captionText == "A limit is not a value", media.captionText ?? "none")
        let shown = media.pane.video.displayedPixelBuffer().map { CIImage(cvPixelBuffer: $0) }.flatMap { CIContext().createCGImage($0, from: $0.extent) }
        let red = shown.map { NSBitmapImageRep(cgImage: $0) }?.colorAt(x: 10, y: 10)
        check("the picture is on screen", (red?.redComponent ?? 0) > 0.6 && (red?.blueComponent ?? 1) < 0.4, String(describing: red))
        await shot("17-video", shots)
        key("c")
        check("C hides them", media.captionText == nil && media.captionChoice == .off)
        key("c")
        key(">")
        key(">")
        check("> plays faster", media.rate == 1.5 && media.player.rate == 1.5, media.player.rate)
        let before = media.time, clock = ContinuousClock.now
        await pause(2000)
        let passed = Double(clock.duration(to: .now).components.attoseconds) / 1e18 + Double(clock.duration(to: .now).components.seconds)
        check("and that much faster", abs((media.time - before) / passed - 1.5) < 0.2, (media.time - before) / passed)
        key(" ")
        check("Space pauses", !media.isPlaying && media.player.rate == 0)
        key("9")
        await pause(500)
        check("a digit jumps", abs(media.time - 36) < 0.2, media.time)
        let there = media.player.currentTime().seconds
        key(",")
        await pause(500)
        check("a comma goes one frame back", abs(there - media.player.currentTime().seconds - 0.1) < 0.03, there - media.player.currentTime().seconds)
        await media.copyFrame()?.value
        let copied = NSImage(pasteboard: .general)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        let color = copied.map { NSBitmapImageRep(cgImage: $0) }?.colorAt(x: 10, y: 10)
        check("the frame is copied in full size", copied?.width == 640 && (color?.blueComponent ?? 0) > 0.6 && (color?.redComponent ?? 1) < 0.4, "\(copied?.width ?? 0) \(String(describing: color))")
        for step in 0..<60 { media.seek(to: Double(step) / 2) }
        await pause(900)
        check("fast dragging ends where it should", abs(media.player.currentTime().seconds - 29.5) < 0.1, media.player.currentTime().seconds)
        media.showPreview(at: 5)
        for _ in 0..<30 where media.preview == nil { await pause(50) }
        check("the timeline shows a small picture", media.preview != nil)
        media.showPreview(at: nil)

        media.setRate(2)
        media.seek(to: 3)
        await pause(300)
        media.startSection()
        media.seek(to: 5)
        await pause(300)
        media.endSection()
        media.play()
        await pause(3000)
        check("a section repeats", media.isPlaying && (2.9...5.4).contains(media.time), media.time)
        await shot("17b-video-section", shots)
        media.clearSection()
        media.setRate(1)

        media.toggleFullScreen()
        await pause(900)
        let screen = NSApp.windows.first { $0.isVisible && $0.styleMask == .borderless && $0.frame == NSScreen.main?.frame }
        check("full screen covers the screen", screen != nil && media.isFullScreen)
        if let view = screen?.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: shots.appending(path: "17c-video-screen.png"))
        }
        screen?.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: screen!.windowNumber, context: nil,
                                               characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53)!)
        await pause(300)
        check("Escape leaves it, still playing", !media.isFullScreen && screen?.isVisible == false && media.isPlaying)

        // It goes on while another tab is in front, for taking notes.
        media.seek(to: 12)
        model.open(notes)
        await pause(1200)
        check("it plays on behind another tab", media.isPlaying && media.time > 12.5 && MediaViewer.current === media && model.playback === media, media.time)
        await shot("17d-playing-behind", shots)
        model.active!.editor.textView.setSelectedRange(NSRange(location: 8, length: 0))
        model.insertTime()
        check("the time goes into the notes", model.active!.editor.text.hasPrefix("# Notes\n[0:1") && model.active!.editor.text.hasSuffix("] "), model.active!.editor.text)
        model.active!.editor.textView.undoManager?.undo()

        model.open(sound)
        guard let talk = model.active?.media else { return check("a sound opens in the player", false) }
        talk.setMuted(true)
        for _ in 0..<50 where talk.state == .loading { await pause(100) }
        await pause(800)
        check("a sound opens in the player", talk.state == .ready && !talk.hasVideo && abs(talk.duration - 20) < 0.1, talk.duration)
        let bars = talk.bars
        check("its shape is drawn", bars.count == 600 && bars[0..<230].max()! > 0.6 && bars[250..<350].max()! < 0.05 && bars[370...].max()! > 0.6, bars.max() ?? -1)
        talk.play()
        await pause(1000)
        check("only one plays at a time", talk.isPlaying && !media.isPlaying && media.player.rate == 0)
        talk.seek(to: 11)
        await pause(300)
        await shot("17e-audio", shots)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        await pause(400)
        await shot("17f-audio-dark", shots)
        NSApp.appearance = NSAppearance(named: .aqua)
        talk.seek(to: 19.5)
        await pause(1500)
        check("it stops at the end", !talk.isPlaying && talk.time > 19.9, talk.time)
        talk.repeats = true
        talk.seek(to: 19.5)
        talk.play()
        await pause(1500)
        check("or starts again", talk.isPlaying && talk.time < 3, talk.time)
        talk.pause()

        model.open(foreign)
        for _ in 0..<50 where model.active?.media?.state == .loading { await pause(100) }
        if case .failed(let reason)? = model.active?.media?.state { check("a file macOS cannot play says so", reason.contains("MKV"), reason) } else { check("a file macOS cannot play says so", false) }
        await shot("17g-cannot-play", shots)

        // Closed and opened again, it goes on where it was.
        media.seek(to: 21)
        await pause(300)
        let owner = model.documents.first { $0.media === media }!
        check("saving a recording writes nothing", model.save(owner) && !owner.isDirty)
        model.close(owner)
        check("closing its tab stops it", !media.isPlaying && media.player.currentItem == nil)
        model.open(video)
        for _ in 0..<50 where model.active?.media?.state == .loading { await pause(100) }
        await pause(300)
        let again = model.active?.media
        check("it goes on where it was", again !== media && abs((again?.time ?? 0) - 21) < 0.2 && again?.isPlaying == false, again?.time ?? -1)

        // The tab in a window of its own.
        again?.setMuted(true)
        again?.play()
        model.workspace?.moveToNewWindow(model.active!, at: NSPoint(x: 500, y: 700))
        await pause(1500)
        let other = model.workspace?.others.first
        check("it plays on in another window", again?.isPlaying == true && other?.active?.media === again && again?.pane.window === other?.window && again?.pane.window != nil)
        for document in model.documents { document.discardDraft() }
        (settings.mediaRate, settings.mediaVolume) = (1, 1)
        try? FileManager.default.removeItem(at: folder)
    }

    private static func runGroups(_ model: AppModel, demo: URL, shots: URL) async {
        let folder = demo.appending(path: "groups")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = ["graphs.md", "sorting.py", "limits.md", "todo.txt"].map { folder.appending(path: $0).standardizedFileURL }
        for file in files { try? "one\n".write(to: file, atomically: true, encoding: .utf8) }
        await pause(1500)
        model.open(folder)
        for file in files { model.open(file) }
        await pause(800)
        func names() -> [String] { model.documents.map(\.name) }
        let documents = model.documents
        let (graphs, sorting, limits, todo) = (documents[0], documents[1], documents[2], documents[3])

        model.prompt = .newGroup(graphs)
        await shot("16-group-prompt", shots)
        model.prompt = nil
        model.submit(.newGroup(graphs), "Algorithms")
        model.submit(.newGroup(limits), "Calculus")
        check("groups get their own colors", model.groups.map(\.color) == [.blue, .green], model.groups)
        await shot("16b-groups", shots)

        // Real drags, along the row of tabs.
        guard let window = model.window, let content = window.contentView else { return check("has a window", false) }
        func post(_ type: NSEvent.EventType, _ x: CGFloat) {
            NSApp.postEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: content.bounds.height - 26), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!, atStart: false)
        }
        /// A point along a tab or the name of a group, from 0 at its left to 1 at its right.
        func at(_ id: UUID?, _ along: CGFloat) -> CGFloat { id.flatMap { model.tabPlaces[$0] }.map { $0.minX + $0.width * along } ?? 0 }
        func drag(_ from: UUID?, to: CGFloat, picture: String? = nil) async {
            let start = at(from, 0.4)
            post(.leftMouseDown, start)
            await pause(100)
            for step in 1...8 {
                post(.leftMouseDragged, start + (to - start) * CGFloat(step) / 8)
                await pause(40)
            }
            if let picture { await shot(picture, shots) }
            post(.leftMouseUp, to)
            await pause(600)
        }
        func groupNames() -> [String?] { model.documents.map { model.group(of: $0)?.name } }
        func id(_ name: String) -> UUID? { model.groups.first { $0.name == name }?.id }

        await drag(graphs.id, to: at(todo.id, 1) + 60)
        check("dragged behind everything, a tab leaves its group", names() == ["sorting.py", "limits.md", "todo.txt", "graphs.md"] && groupNames() == [nil, "Calculus", nil, nil], names())
        await drag(graphs.id, to: at(sorting.id, 0.1), picture: "16e-drag-between")
        check("let go between tabs, it moves there", names() == ["graphs.md", "sorting.py", "limits.md", "todo.txt"] && model.groups.count == 1, names())
        await drag(sorting.id, to: at(graphs.id, 0.5), picture: "16f-drag-merge")
        check("let go on a tab, the two become a group", names() == ["graphs.md", "sorting.py", "limits.md", "todo.txt"] && groupNames() == ["Group", "Group", "Calculus", nil], groupNames())
        if case .renameGroup(let group) = model.prompt { check("and it asks for a name", group.name == "Group") } else { check("and it asks for a name", false) }
        let field = window.firstResponder as? NSTextView
        check("with the old one selected", field?.string == "Group" && field?.selectedRange().length == 5, field?.selectedRange() ?? "no field")
        await shot("16g-merged", shots)
        model.prompt = nil
        model.submit(.renameGroup(model.group(of: graphs)!), "Algorithms")
        await pause(300)
        await drag(graphs.id, to: at(sorting.id, 0.9))
        check("tabs change places within a group", names() == ["sorting.py", "graphs.md", "limits.md", "todo.txt"] && groupNames() == ["Algorithms", "Algorithms", "Calculus", nil], names())
        await drag(todo.id, to: at(id("Calculus"), 0.6))
        check("dragged onto the name, a tab joins", groupNames().last == "Calculus", groupNames())
        await drag(todo.id, to: at(id("Algorithms"), 0.1))
        check("dragged before a group, it stays outside", names().first == "todo.txt" && groupNames().first == .some(nil), names())
        await drag(id("Calculus"), to: at(todo.id, 0.2))
        check("a group moves with its tabs", names() == ["limits.md", "todo.txt", "sorting.py", "graphs.md"] && groupNames() == ["Calculus", nil, "Algorithms", "Algorithms"], names())
        await drag(id("Calculus"), to: at(sorting.id, 0.9))
        check("a group does not go into another", names() == ["todo.txt", "limits.md", "sorting.py", "graphs.md"] || names() == ["todo.txt", "sorting.py", "graphs.md", "limits.md"], names())
        check("dragging folds nothing", model.groups.allSatisfy { !$0.isCollapsed })
        model.move(model.group(of: limits)!, to: .end)
        model.move(todo, to: .end)
        await pause(300)
        check("back in order", names() == ["sorting.py", "graphs.md", "limits.md", "todo.txt"], names())

        model.activate(todo)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] { post(type, at(id("Algorithms"), 0.5)) }
        await pause(500)
        check("a click folds the group", model.group(of: graphs)?.isCollapsed == true && model.tabItems.compactMap(\.document?.name) == ["limits.md", "todo.txt"])
        await shot("16c-group-folded", shots)
        model.activateNeighbor(1)
        check("next tab skips folded ones", model.active === limits, model.active?.name ?? "")
        model.open(files[1])
        check("opening a file of a folded group shows it", model.tabItems.compactMap(\.document?.name) == ["sorting.py", "limits.md", "todo.txt"])
        NSApp.appearance = NSAppearance(named: .darkAqua)
        await pause(400)
        await shot("16d-groups-dark", shots)
        NSApp.appearance = NSAppearance(named: .aqua)

        // What a new start brings back.
        let again = AppModel(python: model.python)
        again.restore()
        check("groups come back", again.groups == model.groups && again.documents.map(\.name) == names()
              && again.documents.map { again.group(of: $0)?.name } == model.documents.map { model.group(of: $0)?.name }, again.groups)
        again.discardAll()
        again.shutDown()

        model.ungroup(model.group(of: limits)!)
        check("ungrouping keeps the tabs", model.groups.count == 1 && model.documents.count == 4)
        model.close(model.groups[0])
        check("closing a group closes its tabs", names() == ["limits.md", "todo.txt"] && model.groups.isEmpty, names())
        model.close(model.project)
        try? FileManager.default.removeItem(at: folder)
    }

    private static func runWindows(_ model: AppModel, demo: URL, shots: URL) async {
        guard let workspace = model.workspace else { return check("has a workspace", false) }
        Preferences.shared.pdfDark = false
        let echoed = await Shell.capture(Command(URL(filePath: "/bin/cat"), [], in: URL(filePath: "/")), input: "hello")
        check("commands still run and report", echoed?.status == 0 && echoed.map { String(decoding: $0.output, as: UTF8.self) } == "hello", echoed?.status ?? -1)
        let failed = await Shell.capture(Command(URL(filePath: "/usr/bin/false"), [], in: URL(filePath: "/")))
        check("a failing command reports its status", failed?.status == 1, failed?.status ?? -1)
        let folder = demo.appending(path: "windows")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let files = ["first.py", "second.md", "third.txt"].map { folder.appending(path: $0).standardizedFileURL }
        for file in files { try? "one\n".write(to: file, atomically: true, encoding: .utf8) }
        await pause(1500)
        model.open(folder)
        for file in files { model.open(file) }
        await pause(1000)

        let first = model.documents[0]
        model.activate(first)
        await pause(300)
        first.editor.textView.insertText("edited ", replacementRange: NSRange(location: 0, length: 0))
        workspace.moveToNewWindow(first, at: NSPoint(x: 500, y: 700))
        await pause(1500)
        guard let second = workspace.others.first, let window = second.window else { return check("a new window opens", false, workspace.others.count) }
        check("a new window opens", window.isVisible && window !== model.window)
        check("the tab moved", second.documents.map(\.name) == ["first.py"] && model.documents.map(\.name) == ["second.md", "third.txt"],
              "\(second.documents.map(\.name)) \(model.documents.map(\.name))")
        check("it appears where it was dropped", abs(window.frame.minX - 340) < 2, window.frame)
        func hasSidebar(_ view: NSView?) -> Bool { view.map { $0 is NSSplitView || $0.subviews.contains { hasSidebar($0) } } ?? false }
        check("only the main window has a sidebar", hasSidebar(model.window?.contentView) && !hasSidebar(window.contentView))
        check("the editor is in the new window", first.editor.textView.window === window)
        // Started from a script the app may not be let to the front, so say what AppKit would.
        func focus(_ window: NSWindow?) { NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window) }
        focus(model.window)
        check("menus follow the main window", workspace.front === model)
        focus(window)
        check("menus follow the new window", workspace.front === second)
        first.editor.textView.undoManager?.undo()
        await pause(100)
        check("undo history comes along", first.editor.text == "one\n" && !first.isDirty, first.editor.text)
        first.editor.textView.insertText("kept ", replacementRange: NSRange(location: 0, length: 0))
        await pause(100)
        check("saves from the new window", second.save(first) && (try? String(contentsOf: files[0], encoding: .utf8))?.hasPrefix("kept ") == true)

        model.window?.makeKeyAndOrderFront(nil)
        await pause(300)
        model.open(files[0])
        await pause(300)
        check("opening it again makes no second copy", model.documents.count == 2 && second.active === first, model.documents.map(\.name))

        workspace.openInNewWindow(files[1], from: model, at: NSPoint(x: 900, y: 650))
        await pause(1500)
        check("a second file gets a third window", workspace.others.count == 2 && model.documents.map(\.name) == ["third.txt"], workspace.others.count)

        await shot("14-main-window", shots)
        for (index, other) in workspace.others.enumerated() {
            guard let view = other.window?.contentView?.superview, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: shots.appending(path: "14-window-\(index).png"))
        }

        // A real drag of the only tab left, out of the main window.
        func drag(_ window: NSWindow, _ from: NSPoint, _ to: NSPoint) async {
            func post(_ type: NSEvent.EventType, _ place: NSPoint) {
                NSApp.postEvent(NSEvent.mouseEvent(with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!, atStart: false)
            }
            post(.leftMouseDown, from)
            await pause(100)
            for step in 1...8 {
                let t = CGFloat(step) / 8
                post(.leftMouseDragged, NSPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t))
                await pause(40)
            }
            post(.leftMouseUp, to)
            await pause(1500)
        }
        guard let main = model.window else { return check("the main window is known", false) }
        NSApp.activate()
        main.makeKeyAndOrderFront(nil)
        await pause(500)
        let before = main.frame
        let tab = NSPoint(x: model.sidebarWidth + 50, y: main.frame.height - 26)
        await drag(main, tab, NSPoint(x: tab.x + 200, y: tab.y - 300))
        check("dragging a tab down opens it in a window", workspace.others.count == 3 && model.documents.isEmpty, "\(workspace.others.count) \(model.documents.map(\.name))")
        check("the drag did not move the main window", main.frame == before, main.frame)

        if let third = workspace.others.last, let document = third.documents.first {
            workspace.move(document, to: model)
            await pause(800)
            check("a tab can go back, closing the empty window", model.documents.map(\.name) == ["third.txt"] && workspace.others.count == 2, workspace.others.count)
        }
        window.standardWindowButton(.closeButton)?.performClick(nil)
        await pause(800)
        check("the close button closes only that window", workspace.others.count == 1 && !window.isVisible && model.window?.isVisible == true, workspace.others.count)
        workspace.others.first?.window?.performClose(nil)
        await pause(800)
        check("closing loses no window state", workspace.others.isEmpty && workspace.front === model, workspace.others.count)
        // A file from the tree. The system's drag cannot be scripted, so: a click, then where a drag would end.
        main.makeKeyAndOrderFront(nil)
        await pause(300)
        let row = NSPoint(x: 60, y: main.frame.height - 71)
        await drag(main, row, row)
        check("a click in the tree still opens the file", model.active?.name == "first.py", model.active?.name ?? "")
        let count = workspace.others.count
        workspace.drop(files[0], from: model, at: main.convertPoint(toScreen: row))
        check("let go over the tree, nothing happens", workspace.others.count == count)
        workspace.drop(files[0], from: model, at: NSPoint(x: main.frame.midX, y: main.frame.midY))
        await pause(1200)
        check("let go over the content, it opens in a window", workspace.others.count == count + 1 && workspace.others.last?.documents.map(\.name) == ["first.py"],
              workspace.others.map { $0.documents.map(\.name) })
        workspace.others.last?.window?.performClose(nil)
        await pause(800)

        // A PDF keeps its tools in a window of its own.
        let paper = folder.appending(path: "paper.pdf").standardizedFileURL
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        if let context = CGContext(paper as CFURL, mediaBox: &box, nil) {
            context.beginPDFPage(nil)
            context.fill([CGRect(x: 60, y: 700, width: 300, height: 20)])
            context.endPDFPage()
            context.closePDF()
        }
        model.open(paper)
        await pause(1200)
        if let document = model.active, let viewer = document.pdf {
            workspace.moveToNewWindow(document)
            await pause(1500)
            let other = workspace.others.last
            check("a PDF moves with its pages", other?.window != nil && viewer.pane.window === other?.window && viewer.pageCount == 1,
                  "others \(workspace.others.count), window \(String(describing: other?.window)), pane \(String(describing: viewer.pane.window)), main \(String(describing: model.window)), pages \(viewer.pageCount)")
            // Back and forth between windows, as dragging a tab does. The pages must come along each time.
            func ink() -> Int {
                let pages = viewer.pane.view
                guard let picture = pages.bitmapImageRepForCachingDisplay(in: pages.bounds) else { return 0 }
                pages.cacheDisplay(in: pages.bounds, to: picture)
                var found = 0
                for x in stride(from: 0, to: picture.pixelsWide, by: 4) {
                    for y in stride(from: 0, to: picture.pixelsHigh, by: 4) where (picture.colorAt(x: x, y: y)?.brightnessComponent ?? 1) < 0.2 { found += 1 }
                }
                return found
            }
            for round in 1...4 {
                if round % 2 == 1 {
                    workspace.move(document, to: model)
                } else {
                    workspace.moveToNewWindow(document, at: NSPoint(x: 300 + 40 * round, y: 600))
                }
                await pause(900)
                let size = viewer.pane.frame.size, host = viewer.pane.superview?.bounds.size ?? .zero
                check("round \(round): the pane fills its window", viewer.pane.window != nil && size.width > 300 && size == host, "\(size) \(host)")
                check("round \(round): the pages are drawn", viewer.pane.view.frame.width > 200 && ink() > 300, ink())
            }
            // How a ring looks, close up.
            if let page = viewer.pdf?.page(at: 0) {
                let ring = PDFAnnotation(bounds: NSRect(x: 80, y: 600, width: 200, height: 120), forType: .circle, withProperties: nil)
                ring.color = PDFViewer.inkColors[0].1
                let border = PDFBorder()
                border.lineWidth = 2.5
                ring.border = border
                viewer.add([(ring, page)], named: "Oval")
                // PDFKit's own drawing of the page, four times as large as on paper.
                let scale: CGFloat = 4, box = page.bounds(for: .mediaBox)
                if let context = CGContext(data: nil, width: Int(box.width * scale), height: Int(box.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                           space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                    context.setFillColor(.white)
                    context.fill(CGRect(x: 0, y: 0, width: box.width * scale, height: box.height * scale))
                    context.scaleBy(x: scale, y: scale)
                    page.draw(with: .mediaBox, to: context)
                    if let image = context.makeImage()?.cropping(to: CGRect(x: 40 * scale, y: (842 - 740) * scale, width: 280 * scale, height: 160 * scale)) {
                        try? image.pngData?.write(to: shots.appending(path: "15-ring.png"))
                    }
                }
                func scales(_ layer: CALayer?) -> [CGFloat] { (layer.map { [$0.contentsScale] + ($0.sublayers ?? []).flatMap(scales) } ?? []) }
                let seen = Set(scales(viewer.pane.layer))
                print("     layer scales in the PDF pane: \(seen.sorted()), window scale \(viewer.pane.window?.backingScaleFactor ?? 0)")
                viewer.zoom(to: 3)
                viewer.pane.view.go(to: NSRect(x: 60, y: 560, width: 260, height: 200), on: page)
                await pause(1200)
                func effects(_ layer: CALayer) -> [CGFloat] {
                    (String(describing: type(of: layer)).hasSuffix("AnnotationEffect") ? [layer.contentsScale] : []) + (layer.sublayers ?? []).flatMap(effects)
                }
                let marks = viewer.pane.view.layer.map(effects) ?? []
                check("marks are drawn at the zoom, as the pages are", !marks.isEmpty && marks.allSatisfy { $0 >= 3 * (viewer.pane.window?.backingScaleFactor ?? 1) - 0.1 }, marks)
                viewer.zoom(to: 2)
                await pause(600)
                let after = Set(scales(viewer.pane.layer))
                check("no layer draws below the screen's scale", after.allSatisfy { $0 >= (viewer.pane.window?.backingScaleFactor ?? 1) }, after.sorted())
                // The same ring as the reader sees it, zoomed in.
                viewer.zoom(to: 2)
                await pause(500)
                viewer.pane.view.go(to: NSRect(x: 60, y: 560, width: 260, height: 200), on: page)
                await pause(800)
                let live = viewer.pane.view
                if let picture = live.bitmapImageRepForCachingDisplay(in: live.bounds) {
                    live.cacheDisplay(in: live.bounds, to: picture)
                    try? picture.representation(using: .png, properties: [:])?.write(to: shots.appending(path: "15-ring-live.png"))
                }
                viewer.zoom(to: 1)
            }
            viewer.choose(.highlight)
            viewer.toggleDark()
            check("dark pages filter the pane, not the file", viewer.pane.contentFilters.count == 3)
            if let view = other?.window?.contentView?.superview, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                await pause(500)
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try? bitmap.representation(using: .png, properties: [:])?.write(to: shots.appending(path: "14-pdf-window.png"))
            }
            // What is really on screen, filters included.
            viewer.toggleDark()
            check("and back to light", viewer.pane.contentFilters.isEmpty)
        } else {
            check("a PDF opens", false)
        }
        try? FileManager.default.removeItem(at: folder)
    }

    private static func run(_ model: AppModel, demo: URL, shots: URL) async {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        await pause(1500)
        model.open(demo)
        await pause(1500)
        NSApp.appearance = NSAppearance(named: .aqua)
        await shot("0-welcome", shots)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        await runPython(model, demo: demo, shots: shots)
        NSApp.appearance = NSAppearance(named: .aqua)
        check("finds both environments", model.environments.map(\.name) == ["api", "ingest"], model.environments)

        model.open(demo.appending(path: "ingest/load.py"))
        model.setExpanded(demo.appending(path: "ingest"), true)
        model.setExpanded(demo.appending(path: "knowledge"), true)
        await pause(1500)
        let load = model.active!
        check("load.py uses ingest", model.currentChoice.environment?.name == "ingest" && model.currentChoice.environment?.minorVersion == "3.13", model.currentChoice)
        check("missing import is reported", load.problems.map(\.fix) == [.addPackage("rdflib")], load.problems)
        await shot("1-python", shots)

        model.open(demo.appending(path: "api/server.py"))
        let server = model.active!
        check("server.py switches to api", model.currentChoice.environment?.name == "api" && model.currentChoice.environment?.minorVersion == "3.14", model.currentChoice)
        await pause(800)
        model.run()
        await pause(1500)
        model.runner.send("Ada")
        await waitForRun(model)
        let output = (model.runner.output.scrollView.documentView as! NSTextView)
        check("runs with input on 3.14", output.string.contains("Hi Ada from 3.14"), output.string)
        var links = 0
        output.textStorage!.enumerateAttribute(.link, in: NSRange(location: 0, length: output.textStorage!.length)) { value, _, _ in links += value == nil ? 0 : 1 }
        check("traceback is clickable", links == 1, links)
        await shot("2-run", shots)

        model.selectEnvironment(model.environments.first { $0.name == "ingest" })
        check("manual choice applies", !model.isAutomatic && model.currentChoice.environment?.name == "ingest")
        model.activate(load)
        check("other project stays automatic", model.isAutomatic && model.currentChoice.environment?.name == "ingest")
        model.activate(server)
        model.selectEnvironment(nil)
        check("back to automatic", model.isAutomatic && model.currentChoice.environment?.name == "api")

        model.activate(load)
        if let other = model.interpreters.first(where: { $0.minorVersion == "3.14" }) {
            model.usePython(other)
            await waitForRun(model)
            check("changes the project's Python", load.choice.environment?.minorVersion == "3.14", output.string)
        }
        model.submit(.addPackage("rdflib"), "rdflib")
        await waitForRun(model)
        await pause(1500)
        check("adding the package clears the warning", load.problems.isEmpty, "\(load.problems) \(output.string)")
        let importing = load.editor
        importing.textView.setSelectedRange(NSRange(location: 0, length: 0))
        importing.textView.insertText("import rdfl\n", replacementRange: NSRange(location: 0, length: 0))
        importing.textView.setSelectedRange(NSRange(location: 11, length: 0))
        importing.assist.complete()
        await pause(600)
        check("new package completes on import", importing.assist.shownCompletions.first?.label == "rdflib", importing.assist.shownCompletions.map(\.label).prefix(5))
        importing.assist.dismiss()
        importing.textView.undoManager?.undo()

        let loop = demo.appending(path: "ingest/loop.py")
        try? "while True: print('x' * 80)\n".write(to: loop, atomically: true, encoding: .utf8)
        model.open(loop)
        model.run()
        await pause(2000)
        let before = ContinuousClock.now
        await pause(50)
        print("     main thread wait during endless output: \(ContinuousClock.now - before)")
        model.runner.stop()
        await waitForRun(model)
        check("stops an endless program", output.string.contains("Stopped after"), output.string.suffix(200))
        model.close(model.active!)

        var shortcuts: [String: [String]] = [:]
        func collect(_ menu: NSMenu) {
            for item in menu.items {
                if let submenu = item.submenu { collect(submenu) }
                if !item.keyEquivalent.isEmpty { shortcuts["\(item.keyEquivalentModifierMask.rawValue) \(item.keyEquivalent)", default: []].append(item.title) }
            }
        }
        NSApp.mainMenu.map(collect)
        let clashes = shortcuts.values.filter { $0.count > 1 }
        check("no clashing shortcuts", clashes.isEmpty, clashes)
        print("     menus:", NSApp.mainMenu!.items.map { "\($0.title): \($0.submenu!.items.map(\.title).filter { !$0.isEmpty })" }.joined(separator: "\n            "))

        model.open(demo.appending(path: "knowledge/people.ttl"))
        await pause(800)
        let turtle = model.active!
        check("skos is undeclared", turtle.problems.count == 1 && turtle.problems[0].message.contains("skos:"), turtle.problems)
        await shot("3-turtle", shots)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        await shot("4-turtle-dark", shots)
        if let fix = turtle.problems.first?.fix { model.apply(fix, in: turtle) }
        await pause(900)
        check("declaring skos fixes it", turtle.problems.isEmpty, turtle.problems)
        check("edit marks it unsaved", turtle.isDirty)
        turtle.editor.textView.undoManager?.undo()
        await pause(100)
        check("undo restores the file", !turtle.isDirty)

        model.showsOutput = false
        model.open(demo.appending(path: "web/index.html"))
        await shot("5-html-dark", shots)
        model.palette = .files
        await pause(600)
        await shot("6-quickopen", shots)
        let names = await AppModel.files(under: demo)
        check("quick open lists relative paths", names.contains("web/index.html") && !names.contains { $0.contains(".venv") }, names)
        model.palette = nil
        model.prompt = .addPackage("")
        await pause(600)
        await shot("6b-prompt", shots)
        model.prompt = nil
        NSApp.appearance = NSAppearance(named: .aqua)
        model.prompt = .goToLine
        await pause(600)
        await shot("6c-prompt-light", shots)
        model.prompt = nil

        model.toggleTerminal()
        for _ in 0..<50 where !model.terminal.isRunning { await pause(100) }
        await pause(1500)
        model.terminal.send("echo tern-$((6*7)) && tty\r")
        for _ in 0..<50 where !model.terminal.screen.visibleText.contains("tern-42") { await pause(100) }
        let shown = model.terminal.screen.visibleText
        check("terminal runs commands in its own tty", shown.contains("tern-42") && shown.contains("/dev/ttys"), shown)
        check("terminal has job control", !shown.contains("job control") && !shown.contains("tty pgrp"), shown)
        check("terminal has the keyboard", model.terminal.view.window?.firstResponder === model.terminal.view)
        model.terminal.send("printf '\\e[31mred\\e[0m \\e[1;34mbold blue\\e[0m \\e[7minverse\\e[0m\\n'; ls -G\r")
        await pause(800)
        await shot("8-terminal", shots)

        // The Markdown preview shows the file as a page and follows the text.
        let notes = demo.appending(path: "notes.md")
        try? "# Tern notes\n\nA *small* editor with a [link](https://example.org).\n\n- [x] preview\n- [ ] more\n\n| Key | Does |\n| --- | --- |\n| ⇧⌘M | Preview |\n\n```python\ndef greet(name):\n    return f\"Hello {name}\"  # friendly\n```\n\n> Quoted.\n"
            .write(to: notes, atomically: true, encoding: .utf8)
        let picture = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                       colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        try? picture.representation(using: .png, properties: [:])?.write(to: demo.appending(path: "pic.png"))
        if let handle = try? FileHandle(forWritingTo: notes) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data("\n<p align=\"center\"><img src=\"pic.png\" width=\"32\"></p>\n\n![Picture](./pic.png)\n".utf8))
            try? handle.close()
        }
        model.open(notes)
        await pause(300)
        model.togglePreview()
        await pause(1500)
        func previewHTML() async -> String {
            ((try? await MarkdownPreview.current?.callAsyncJavaScript("return document.getElementById('content').innerHTML", arguments: [:], in: nil, contentWorld: .page)) as? String) ?? ""
        }
        let page = await previewHTML()
        check("markdown preview shows pictures beside the file", page.components(separatedBy: "src=\"data:image/png;base64,").count == 3)
        check("markdown preview shows the page", page.contains("<h1 id=\"tern-notes\">") && page.contains("<table>") && page.contains("t-keyword"), page.prefix(200))
        let notesView = model.active!.editor.textView
        notesView.insertText("## Added while open\n\n", replacementRange: NSRange(location: 0, length: 0))
        await pause(800)
        check("markdown preview follows typing", await previewHTML().contains("Added while open"))
        await shot("8a-markdown", shots)
        model.togglePreview()
        await pause(200)
        check("markdown preview closes", MarkdownPreview.current?.window == nil)
        for file in [notes, demo.appending(path: "pic.png")] { try? FileManager.default.removeItem(at: file) }

        // Search in all files finds text by its content.
        model.open(demo.appending(path: "ingest/load.py"))
        await pause(300)
        let seedView = model.active!.editor.textView
        seedView.setSelectedRange((seedView.string as NSString).range(of: "graph"))
        model.palette = .search
        let hits = await model.searchProject("GRAPH")
        check("search in all files finds lines", hits.contains { $0.subtitle.hasPrefix("ingest/load.py:") && $0.location.line > 0 } && !hits.contains { $0.subtitle.contains(".venv") },
              hits.map(\.subtitle))
        await pause(600)
        await shot("8b-search", shots)
        model.palette = nil
        await pause(200)
        model.terminal.send("exit\r")
        for _ in 0..<50 where model.terminal.isRunning { await pause(100) }
        await pause(200)
        check("exit closes the terminal", !model.terminal.isRunning && model.panel == nil)

        // Jumping to a line far down has to bring it into view, also with a panel taking up room.
        let long = demo.appending(path: "long.py")
        try? (1...300).map { "line_\($0) = \($0)" }.joined(separator: "\n").write(to: long, atomically: true, encoding: .utf8)
        model.open(long)
        await pause(500)
        func shownLines() -> [Int] {
            var shown: [Int] = []
            model.active!.editor.enumerateVisibleLines { line, _, _, _ in shown.append(line) }
            return shown
        }
        for (target, withPanel) in [(250, false), (42, true), (290, true), (3, true)] {
            model.panel = withPanel ? .output : nil
            await pause(300)
            model.go(to: .init(url: long, line: target, column: 1))
            await pause(300)
            let shown = shownLines()
            check("jump to line \(target) shows it", shown.dropFirst().dropLast().contains(target), "\(shown.first ?? 0)-\(shown.last ?? 0)")
        }
        // The same into a file that is not open yet: its editor has no size when the jump is asked for.
        let other = demo.appending(path: "other.py")
        try? (1...300).map { "other_\($0) = \($0)" }.joined(separator: "\n").write(to: other, atomically: true, encoding: .utf8)
        model.go(to: .init(url: other, line: 200, column: 1))
        await pause(800)
        let opened = shownLines()
        check("jump into an unopened file shows the line", model.active?.url?.lastPathComponent == "other.py" && opened.dropFirst().dropLast().contains(200),
              "\(opened.first ?? 0)-\(opened.last ?? 0)")
        // And into a file that is open in another tab.
        for target in [20, 280] {
            model.open(long)
            await pause(500)
            model.go(to: .init(url: other, line: target, column: 1))
            await pause(800)
            let shown = shownLines()
            check("jump into a background tab shows line \(target)", model.active?.url?.lastPathComponent == "other.py" && shown.dropFirst().dropLast().contains(target),
                  "\(shown.first ?? 0)-\(shown.last ?? 0)")
        }
        // Through the usages list, into a file in a closed folder, with the terminal open.
        let nested = demo.appending(path: "web/deep/nested.py")
        try? FileManager.default.createDirectory(at: nested.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? (1...300).map { "nested_\($0) = \($0)" }.joined(separator: "\n").write(to: nested, atomically: true, encoding: .utf8)
        model.showTerminal()
        await pause(800)
        model.palette = .locations("Usages", [.init(url: nested, line: 142, column: 1), .init(url: long, line: 1, column: 1)])
        await pause(300)
        model.choose(await model.paletteItems(model.palette!)[0])
        await pause(800)
        let viaList = shownLines()
        check("jump from the usages list shows the line", model.active?.url?.lastPathComponent == "nested.py" && viaList.dropFirst().dropLast().contains(142),
              "\(viaList.first ?? 0)-\(viaList.last ?? 0)")
        check("jump puts the line in the middle", abs((viaList.first ?? 0) + (viaList.last ?? 0) - 284) <= 4, "\(viaList.first ?? 0)-\(viaList.last ?? 0)")
        await shot("9-jump", shots)
        model.terminal.stop()
        try? FileManager.default.removeItem(at: nested.deletingLastPathComponent())
        model.panel = nil
        for file in [long, other] { try? FileManager.default.removeItem(at: file) }

        // A second project keeps its own tabs, tree and shell, and the first comes back as it was.
        let shop = demo.deletingLastPathComponent().appending(path: "shop")
        try? FileManager.default.createDirectory(at: shop, withIntermediateDirectories: true)
        try? "price = 3\n".write(to: shop.appending(path: "prices.py"), atomically: true, encoding: .utf8)
        let first = model.project, firstTabs = model.documents.count, firstActive = model.active?.url
        model.open(shop)
        await pause(600)
        check("a second project opens beside the first", model.projects.count == 2 && model.folder?.lastPathComponent == "shop" && model.documents.isEmpty
              && model.rows.map(\.url.lastPathComponent) == ["prices.py"], "\(model.projects.count) \(model.rows.count)")
        model.open(shop.appending(path: "prices.py"))
        model.showTerminal()
        for _ in 0..<50 where !model.terminal.isRunning { await pause(100) }
        await pause(1200)
        model.terminal.send("pwd\r")
        for _ in 0..<50 where !model.terminal.screen.visibleText.contains("/shop") { await pause(100) }
        check("each project has its own shell", model.terminal.screen.visibleText.contains("/shop") && model.terminal !== first.terminal)
        model.showsProjects = true
        await pause(900)
        await shot("10-projects", shots)
        model.showsProjects = false
        model.hidePanel()
        model.switchTo(first)
        await pause(600)
        check("switching back restores the tabs", model.project === first && model.documents.count == firstTabs && model.active?.url == firstActive
              && model.rows.contains { $0.url.lastPathComponent == "ingest" }, "\(model.documents.count)/\(firstTabs)")
        model.switchToNeighbor(1)
        check("next project", model.folder?.lastPathComponent == "shop" && model.active?.url?.lastPathComponent == "prices.py")
        model.close(model.project)
        await pause(300)
        check("closing a project returns to the other", model.projects.count == 1 && model.project === first && model.documents.count == firstTabs)
        try? FileManager.default.removeItem(at: shop)

        // Plugins show up when the project uses their tool, and take the place of the file tree.
        let compose = demo.appending(path: "compose.yaml")
        check("no Docker plugin without Docker files", !model.plugins.isShown(.docker, in: model.folder))
        try? "services:\n  db:\n    image: postgres:17\n".write(to: compose, atomically: true, encoding: .utf8)
        check("Docker plugin appears with a compose file", model.plugins.isShown(.docker, in: model.folder))
        model.plugins.selected = .docker
        await pause(2500)
        check("Docker plugin reports", model.plugins.statuses[.docker] != nil, "\(String(describing: model.plugins.statuses[.docker]?.note))")
        print("     docker: \(model.plugins.statuses[.docker]?.note ?? "\(model.plugins.statuses[.docker]?.sections.count ?? 0) groups")")
        await shot("11-plugin-docker", shots)
        let sample = [
            #"{"ID":"a","Names":"demo-db-1","Image":"postgres:17","State":"running","Status":"Up 2 hours","Ports":"0.0.0.0:5432->5432/tcp","Labels":"com.docker.compose.project=demo,com.docker.compose.project.working_dir=\#(demo.path)"}"#,
            #"{"ID":"b","Names":"demo-web-1","Image":"demo-web","State":"exited","Status":"Exited (1) 3 minutes ago","Ports":"","Labels":"com.docker.compose.project=demo,com.docker.compose.project.working_dir=\#(demo.path)"}"#,
            #"{"ID":"c","Names":"blog-web-1","Image":"nginx:alpine","State":"running","Status":"Up 1 day","Ports":"0.0.0.0:8080->80/tcp","Labels":"com.docker.compose.project=blog"}"#,
        ].joined(separator: "\n")
        model.plugins.preview(Plugin.docker.status(output: sample, succeeded: true, folder: model.folder), for: .docker)
        await pause(500)
        await shot("11b-plugin-docker-sample", shots)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        await pause(400)
        await shot("11c-plugin-docker-dark", shots)
        NSApp.appearance = NSAppearance(named: .aqua)
        model.plugins.selected = .tailscale
        await pause(2500)
        let devices = model.plugins.statuses[.tailscale]
        print("     tailscale: \(devices?.note ?? "\(devices?.sections.map { "\($0.title) \($0.items.count)" } ?? [])")")
        model.plugins.selected = .docker
        let earlier = model.terminal.screen.visibleText
        model.perform(.init("Echo", "terminal", .terminal("echo plugin-$((40+2))")), for: .docker)
        for _ in 0..<60 where !model.terminal.screen.visibleText.contains("plugin-42") { await pause(100) }
        check("a plugin action runs in the terminal", model.terminal.screen.visibleText.contains("plugin-42") && model.panel == .terminal, earlier)
        model.hidePanel()
        model.perform(.init("Copy", "doc.on.doc", .copy("tern-copied")), for: .docker)
        check("a plugin action copies", NSPasteboard.general.string(forType: .string) == "tern-copied")
        model.plugins.toggle(.docker, in: model.folder)
        check("hiding a plugin returns to the files", !model.plugins.isShown(.docker, in: model.folder) && model.plugins.selected == nil)
        model.plugins.toggle(.docker, in: model.folder)
        try? FileManager.default.removeItem(at: compose)

        // Pictures open in the viewer instead of as text.
        let pictures = demo.appending(path: "pictures")
        try? FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: true)
        func drawing(_ size: Int, _ paint: (CGContext) -> Void) -> CGImage {
            let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            paint(context)
            return context.makeImage()!
        }
        func store(_ images: [CGImage], _ name: String, _ type: String) -> URL {
            let url = pictures.appending(path: name)
            let destination = CGImageDestinationCreateWithURL(url as CFURL, type as CFString, images.count, nil)!
            for image in images { CGImageDestinationAddImage(destination, image, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.2]] as CFDictionary) }
            CGImageDestinationFinalize(destination)
            return url
        }
        let sprite = store([drawing(16) { context in
            context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 8, width: 8, height: 8))
            context.setFillColor(CGColor(srgbRed: 0.06, green: 0.55, blue: 0.55, alpha: 1))
            context.fillEllipse(in: CGRect(x: 6, y: 1, width: 9, height: 9))
        }], "sprite.png", "public.png")
        let photo = store([drawing(1600) { context in
            let colors = [CGColor(srgbRed: 0.05, green: 0.2, blue: 0.3, alpha: 1), CGColor(srgbRed: 0.95, green: 0.6, blue: 0.3, alpha: 1)] as CFArray
            context.drawLinearGradient(CGGradient(colorsSpace: nil, colors: colors, locations: nil)!, start: .zero, end: CGPoint(x: 1600, y: 1600), options: [])
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.9))
            context.fillEllipse(in: CGRect(x: 1000, y: 1000, width: 300, height: 300))
        }], "photo.jpg", "public.jpeg")
        let moving = store((0..<3).map { step in drawing(64) { context in
            context.setFillColor(CGColor(srgbRed: 0.06, green: 0.55, blue: 0.55, alpha: 1))
            context.fill(CGRect(x: step * 20, y: 20, width: 20, height: 20))
        } }, "moving.gif", "com.compuserve.gif")
        let vector = pictures.appending(path: "logo.svg")
        try? ##"<svg xmlns="http://www.w3.org/2000/svg" width="120" height="80"><rect x="10" y="10" width="100" height="60" rx="14" fill="#0F8B8D"/><circle cx="60" cy="40" r="18" fill="#fff"/></svg>"##.write(to: vector, atomically: true, encoding: .utf8)
        let icon = URL(filePath: FileManager.default.currentDirectoryPath).appending(path: "Support/icon.png")
        model.open(sprite)
        await pause(600)
        let small = model.active?.viewer
        check("a picture opens in the viewer", small?.pixels == CGSize(width: 16, height: 16), "\(String(describing: small?.pixels))")
        check("a small picture is not blown up", small?.zoom == 1 && small?.isFitted == true, "\(String(describing: small?.zoom))")
        small?.zoom(to: 16)
        await pause(300)
        check("zooming in", small?.zoom == 16 && small?.isFitted == false, "\(String(describing: small?.zoom))")
        await shot("12-image-pixels", shots)
        model.changeFontSize(by: -1)
        check("⌘− zooms out a step", small?.zoom == 12, "\(String(describing: small?.zoom))")
        model.changeFontSize(by: nil)
        check("⌘0 fits again", small?.zoom == 1 && small?.isFitted == true, "\(String(describing: small?.zoom))")
        check("saving a picture writes nothing", model.save(model.active!) && (try? Data(contentsOf: sprite).count) ?? 0 > 60)
        model.open(photo)
        await pause(600)
        let large = model.active?.viewer
        check("a large picture is fitted", (large?.zoom ?? 1) < 1 && large?.isFitted == true, "\(String(describing: large?.zoom))")
        await shot("12b-image-photo", shots)
        model.open(moving)
        await pause(300)
        check("a GIF knows its frames", model.active?.viewer?.frames == 3, "\(String(describing: model.active?.viewer?.frames))")
        let firstFrame = model.active?.viewer?.pane.currentImage
        await pause(700)
        check("a GIF moves", model.active?.viewer?.pane.currentImage !== firstFrame)
        model.open(vector)
        await pause(400)
        check("an SVG opens", model.active?.viewer?.pixels == CGSize(width: 480, height: 320), "\(String(describing: model.active?.viewer?.pixels))")
        await shot("12c-image-svg", shots)
        model.open(icon)
        await pause(400)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        await pause(400)
        await shot("12d-image-icon-dark", shots)
        NSApp.appearance = NSAppearance(named: .aqua)
        model.active?.viewer?.copy()
        check("copying a picture", NSPasteboard.general.canReadObject(forClasses: [NSImage.self]))
        try? drawing(8) { $0.setFillColor(.black); $0.fill(CGRect(x: 0, y: 0, width: 8, height: 8)) }.pngData?.write(to: sprite)
        for document in model.documents where document.viewer != nil { model.close(document) }
        try? FileManager.default.removeItem(at: pictures)

        model.newDocument()
        let scratch = model.active!, view = scratch.editor.textView
        func type(_ text: String) {
            for character in text {
                if character == "\n" { view.insertNewline(nil) } else { view.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0)) }
            }
        }
        type("def f(a):\nreturn f\"x\" + str([1])\n")
        check("typing closes and indents", scratch.editor.text == "def f(a):\n    return f\"x\" + str([1])\n", scratch.editor.text.debugDescription)
        type("\"\"\"doc\"\"\"")
        check("triple quotes", scratch.editor.text.hasSuffix("\n\"\"\"doc\"\"\""), scratch.editor.text.debugDescription)
        type(" # don't")
        check("apostrophes in words", scratch.editor.text.hasSuffix("# don't"), scratch.editor.text.debugDescription)

        await runPDF(model, demo: demo, shots: shots)

        // A large graph must stay responsive.
        let big = demo.appending(path: "big.ttl")
        var text = "@prefix ex: <http://example.org/> .\n"
        for i in 0..<60_000 { text += "ex:s\(i) a ex:Thing ; ex:value \(i) ; ex:label \"Item \(i)\"@en .\n" }
        try? text.write(to: big, atomically: true, encoding: .utf8)
        let clock = ContinuousClock()
        print("     big file: \(text.utf8.count / 1000) kB, open \(clock.measure { model.open(big) })")
        await pause(3000)
        let bigView = model.active!.editor.textView
        print("     big file: go to end \(clock.measure { model.active!.editor.goTo(line: 59_000) })")
        await pause(500)
        print("     big file: keystroke \(clock.measure { bigView.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0)) })")
        await pause(5000)
        check("big file reports the error", model.active!.problems.count == 1, "\(model.active!.problems.count), completion list open: \(model.active!.editor.assist.isCompleting)")
        await shot("7-big", shots)
        try? FileManager.default.removeItem(at: big)
    }
}
private extension CGImage {
    var pngData: Data? { NSBitmapImageRep(cgImage: self).representation(using: .png, properties: [:]) }
}
#endif
