import Combine
import Darwin
import Foundation
import Testing

@testable import Herm

struct LocalTerminalSessionTests {
    @MainActor
    @Test func terminalMigrationDoesNotAllocateAnUnusedWorkspace() {
        let store = TerminalWorkspaceStore()
        let key = "unused-terminal-\(UUID())"
        #expect(store.separateShells(key: key) { $0.uuidString }.isEmpty)
        #expect(store.existingWorkspace(key: key) == nil)
        let terminal = store.workspace(key: key)
        #expect(store.separateShells(key: key) { $0.uuidString }.isEmpty)
        #expect(store.existingWorkspace(key: key) === terminal)
        #expect(terminal.selected.workingDirectory == nil)
    }

    @Test func terminalBatchPreservesBytesAndReachesEOF() throws {
        let pipe = Pipe()
        let bytes = Data((0..<2048).map { UInt8(truncatingIfNeeded: $0) })
        try pipe.fileHandleForWriting.write(contentsOf: bytes)
        try pipe.fileHandleForWriting.close()
        #expect(LocalTerminalSession.readOutput(pipe.fileHandleForReading.fileDescriptor) == bytes)
        #expect(LocalTerminalSession.readOutput(pipe.fileHandleForReading.fileDescriptor)?.isEmpty == true)
    }

    @Test func nonblockingTerminalReadDistinguishesWaitingFromEOF() throws {
        let pipe = Pipe()
        let fd = pipe.fileHandleForReading.fileDescriptor
        try #require(fcntl(fd, F_SETFL, O_NONBLOCK) == 0)
        #expect(LocalTerminalSession.readOutput(fd) == nil)
        try pipe.fileHandleForWriting.write(contentsOf: Data("ready".utf8))
        #expect(LocalTerminalSession.readOutput(fd) == Data("ready".utf8))
        try pipe.fileHandleForWriting.close()
        #expect(LocalTerminalSession.readOutput(fd)?.isEmpty == true)
    }

    @Test func burstIsDeliveredInOrderAcrossBoundedReads() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let bytes = Data((0..<24_576).map { UInt8(truncatingIfNeeded: $0) })
        try bytes.write(to: url)
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var delivered = Data()
        while let batch = LocalTerminalSession.readOutput(file.fileDescriptor), !batch.isEmpty {
            #expect(batch.count <= 8_192)
            delivered.append(batch)
        }
        #expect(delivered == bytes)
    }

    @Test func outputSummaryPreservesUTF8AcrossBatches() {
        let decoder = LocalTerminalSession.OutputDecoder()
        for byte in "🧪".utf8.dropLast() {
            #expect(decoder.decode(Data([byte])).isEmpty)
        }
        #expect(decoder.decode(Data("🧪".utf8.suffix(1))) == "🧪")
        #expect(decoder.decode(Data([0xE2])).isEmpty)
        #expect(decoder.decode(Data()) == "�")
    }

    @MainActor @Test func terminalRendererAppliesCursorMovementAndColors() {
        let terminal = LocalTerminalSession()
        terminal.emulator.view.feed(text: "hello\r\u{1b}[31mworld\u{1b}[0m")
        let line = terminal.emulator.view.getTerminal().getLine(row: 0)?.translateToString(trimRight: true)
        #expect(line == "world")
    }

    @MainActor @Test func coveredTerminalPreservesParserStateAndScrollbackWhenRevealed() {
        let session = LocalTerminalSession()
        let view = session.emulator.view
        let terminal = view.getTerminal()
        terminal.resize(cols: 40, rows: 3)
        view.receiveOutput(Array("First\r\nSecond\r\nThird\r\nFourth\r\n\u{1b}[".utf8)[...])
        #expect(terminal.getScrollInvariantLine(row: 0)?.translateToString(trimRight: true) == "First")

        view.presentsOutput = true
        view.receiveOutput(Array("31mFifth\u{1b}[0m".utf8)[...])
        #expect(terminal.getLine(row: 2)?.translateToString(trimRight: true) == "Fifth")
        #expect(terminal.getScrollInvariantLine(row: 0)?.translateToString(trimRight: true) == "First")
    }

    @MainActor @Test func remoteOutputSlicesPreserveOrderAndTerminalParserState() async {
        let delivery = TerminalOutputDelivery()
        let sessions = (0..<3).map { _ in LocalTerminalSession() }
        let size = TerminalOutputDelivery.remoteChunkSize
        var incoming = [[UInt8]]()
        for index in sessions.indices {
            let ansi = Array("\u{1b}[31m".utf8)
            let first = Array(repeating: UInt8(0), count: size - 1) + ansi
            let padding = Array(repeating: UInt8(0), count: 2 * size - first.count - 1)
            incoming.append(first + padding + Array("é sample \(index)\u{1b}[0m".utf8))
        }
        var received = Array(repeating: [UInt8](), count: sessions.count)
        let deliveries = sessions.indices.map { index in
            Task {
                await delivery.deliver(incoming[index]) { chunk in
                    #expect(chunk.count <= size)
                    received[index].append(contentsOf: chunk)
                    sessions[index].emulator.view.receiveOutput(chunk)
                    return true
                }
            }
        }
        for delivery in deliveries { await delivery.value }
        #expect(received == incoming)
        for (index, session) in sessions.enumerated() {
            let line = session.emulator.view.getTerminal().getLine(row: 0)?.translateToString(trimRight: true)
            #expect(line == "é sample \(index)")
        }
        var discarded = 0
        await delivery.deliver(incoming[0]) { _ in
            discarded += 1
            return false
        }
        #expect(discarded == 1)
    }

    @MainActor @Test func localOutputSlicesShareTheQueueAndPreserveParserState() async {
        let delivery = TerminalOutputDelivery()
        let view = LocalTerminalSession().emulator.view
        let size = TerminalOutputDelivery.localChunkSize
        let escape = Array("\u{1b}[31m".utf8)
        let start = Array(repeating: UInt8(0), count: size - 1) + escape
        let padding = Array(repeating: UInt8(0), count: 2 * size - start.count - 1)
        let bytes = start + padding + Array("é sample\u{1b}[0m".utf8)
        var order: [String] = []
        var received: [UInt8] = []
        await withCheckedContinuation { continuation in
            delivery.enqueueLocal(bytes) { slice, isLast in
                #expect(slice.count <= size)
                order.append("output")
                received.append(contentsOf: slice)
                view.receiveOutput(slice)
                #expect(isLast == (received == bytes))
                return true
            } finished: {
                continuation.resume()
            }
            delivery.enqueueLocal([]) { slice, isLast in
                #expect(slice.isEmpty)
                #expect(isLast)
                order.append("EOF")
                return true
            } finished: {
                order.append("EOF finished")
            }
        }
        #expect(order == ["output", "EOF", "EOF finished", "output", "output"])
        #expect(received == bytes)
        #expect(view.getTerminal().getLine(row: 0)?.translateToString(trimRight: true) == "é sample")

        var discarded = 0
        await withCheckedContinuation { continuation in
            delivery.enqueueLocal(bytes) { _, _ in
                discarded += 1
                return false
            } finished: {
                continuation.resume()
            }
        }
        #expect(discarded == 1)
    }

    @MainActor @Test func commandsRequireAnOpenShell() {
        let terminal = LocalTerminalSession()
        #expect(!terminal.submitCommand("pwd"))
        #expect(terminal.commandHistory.isEmpty)
        #expect(terminal.lastVerificationRun == nil)
    }

    @MainActor @Test func interactiveCommandUsesWorkingDirectoryWithoutVerificationEvidence() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let terminal = LocalTerminalSession()
        terminal.start(directory: directory.path)
        defer { terminal.close() }
        // Wait for the login shell to execute input before testing its line editor.
        // Octal escapes ensure the marker cannot be satisfied by PTY input echo.
        #expect(terminal.submitCommand("printf '\\110\\105\\122\\115\\137\\122\\105\\101\\104\\131'"))
        for _ in 0..<100 {
            if terminal.output.contains("HERM_READY") { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        try #require(terminal.output.contains("HERM_READY"))
        // Send actual keystrokes, including backspace and Return, through the PTY.
        terminal.sendInput(Array("printf inspector-test > result.txX\u{7f}t\r".utf8)[...])
        let result = directory.appendingPathComponent("result.txt")
        // The shell creates the file on redirect before printf writes, so wait for the content.
        for _ in 0..<100 {
            if (try? String(contentsOf: result, encoding: .utf8)) == "inspector-test" { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(try String(contentsOf: result, encoding: .utf8) == "inspector-test")
        #expect(terminal.lastVerificationRun == nil)
        terminal.close()
        #expect(!terminal.submitCommand("pwd"))
    }

    @MainActor @Test func missingProjectDirectoryFailsClosed() {
        let terminal = LocalTerminalSession()
        terminal.start(directory: "/tmp/hermes-terminal-directory-does-not-exist")

        #expect(terminal.state == .failed("Project directory is unavailable."))
        #expect(terminal.workingDirectory == nil)
    }

    @MainActor @Test func terminalOutputDoesNotRebuildTheSwiftUIWorkspace() async throws {
        let terminal = LocalTerminalSession()
        terminal.start(directory: FileManager.default.temporaryDirectory.path)
        #expect(terminal.submitCommand("printf '__HERM_OUTPUT_TEST__\\n'"))
        var publications = 0
        let subscription = terminal.objectWillChange.sink { publications += 1 }
        defer {
            subscription.cancel()
            terminal.close()
        }
        for _ in 0..<100 {
            if terminal.output.contains("__HERM_OUTPUT_TEST__") { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(terminal.output.contains("__HERM_OUTPUT_TEST__"))
        #expect(publications == 0)
    }

    @MainActor @Test func closingAnIdleTerminalDoesNotCreateAProcess() {
        let terminal = LocalTerminalSession()
        terminal.close()

        #expect(terminal.state == .idle)
        #expect(terminal.output.isEmpty)
    }

    @Test func verificationExitMarkerParsesOnlyNumericExitCodes() {
        #expect(LocalTerminalSession.verificationExitCode(marker: "MARK", in: "output\nMARK:0\n") == 0)
        #expect(LocalTerminalSession.verificationExitCode(marker: "MARK", in: "MARK:127\n") == 127)
        #expect(LocalTerminalSession.verificationExitCode(marker: "MARK", in: "MARK:error\n") == nil)
    }

    @Test func verificationReceiptWaitsForNewlineAndSkipsCommandEcho() throws {
        let echo = #"command; printf '\nMARK:%s\n' "$?""# + "\n"
        let partial = echo + "result\nMARK:12"
        #expect(LocalTerminalSession.verificationReceipt(marker: "MARK", in: partial) == nil)
        let complete = partial + "7\nshell prompt"
        let receipt = try #require(LocalTerminalSession.verificationReceipt(marker: "MARK", in: complete))
        #expect(receipt.exitCode == 127)
        #expect(complete[receipt.range] == "MARK:127\n")
        #expect(complete[receipt.range.upperBound...] == "shell prompt")
    }

    @Test func nonblockingInputReturnsWhenPeerStopsReading() throws {
        var fds: [Int32] = [0, 0]
        try #require(pipe(&fds) == 0)
        defer {
            Darwin.close(fds[0])
            Darwin.close(fds[1])
        }
        try #require(fcntl(fds[1], F_SETFL, O_NONBLOCK) == 0)
        let bytes = Data(repeating: 65, count: 1_048_576)
        var offset = 0
        while offset < bytes.count {
            let count = LocalTerminalSession.writeInput(bytes, from: offset, to: fds[1])
            try #require(count >= 0 && count <= 16384)
            if count == 0 { break }
            offset += count
        }
        #expect(offset > 0 && offset < bytes.count)
    }

    @Test func outputBufferPreservesNewestCompleteLines() {
        var buffer = LocalTerminalSession.OutputBuffer(maxBytes: 40, maxLines: 3)
        buffer.append("one\ntwo\nthree\nfour\n")

        #expect(buffer.text == "two\nthree\nfour\n")
        #expect(buffer.text.utf8.count <= 40)
    }

    @Test func outputBufferNeverSplitsUTF8Characters() {
        var buffer = LocalTerminalSession.OutputBuffer(maxBytes: 12, maxLines: 10)
        buffer.append("prefix\nこんにちは\n")

        #expect(String(decoding: buffer.text.utf8, as: UTF8.self) == buffer.text)
        #expect(buffer.text.utf8.count <= 12)
        #expect(!buffer.text.contains("\u{FFFD}"))
    }

    @Test func outputBufferPreservesBlankLinesAndSplitChunks() {
        var buffer = LocalTerminalSession.OutputBuffer(maxBytes: 100, maxLines: 4)
        buffer.append("one\n\n")
        buffer.append("tw")
        buffer.append("o\n\nthree")
        #expect(buffer.text == "\ntwo\n\nthree")
        buffer.removeAll()
        buffer.append("fresh\n\n")
        #expect(buffer.text == "fresh\n\n")
    }

    @Test func oversizedSingleLineRetainsAValidUnicodeSuffix() {
        var buffer = LocalTerminalSession.OutputBuffer(maxBytes: 7, maxLines: 4)
        buffer.append("aこんにちは")
        #expect(buffer.text == "ちは")
        #expect(buffer.text.utf8.count <= 7)
    }

    @Test func outputBufferClearRemovesAllContent() {
        var buffer = LocalTerminalSession.OutputBuffer()
        buffer.append("output")
        buffer.removeAll()

        #expect(buffer.text.isEmpty)
    }

    @Test func outputBufferKeepsTheSameTailAcrossRepeatedCompaction() {
        var buffer = LocalTerminalSession.OutputBuffer(maxBytes: 64, maxLines: 3)
        for index in 0..<500 {
            buffer.append("行 \(index)\n")
        }
        #expect(buffer.text == "行 497\n行 498\n行 499\n")
    }

    @Test func terminalLimitsAreExplicit() {
        #expect(LocalTerminalSession.maxOutputBytes == 256_000)
        #expect(LocalTerminalSession.maxOutputLines == 2_000)
    }

    @Test func arbitraryCommandsCannotBecomeVerificationRecipes() {
        let allowed = VerificationRecipe(
            id: "test:swift test", title: "Run tests", command: "swift test", kind: .test, workingDirectory: "/tmp",
            source: "Hermes project facts")
        let arbitrary = VerificationRecipe(
            id: "arbitrary", title: "No", command: "rm -rf .", kind: .custom, workingDirectory: "/tmp",
            source: "user input")

        #expect(LocalTerminalSession.acceptedVerificationRecipe(allowed) == allowed)
        #expect(LocalTerminalSession.acceptedVerificationRecipe(arbitrary) == nil)
    }

    @Test func sshBackendOpensTheShellOnTheRemoteHostInTheQuotedDirectory() {
        var backend = GatewayConnectionSettings()
        #expect(LocalTerminalSession.shellArguments(directory: "/tmp", backend: backend) == ["/bin/zsh", "-il"])
        backend.mode = .ssh
        backend.sshHost = "vps.example"
        backend.sshUser = "dev"
        backend.sshPort = 2222
        let arguments = LocalTerminalSession.shellArguments(directory: "/srv/it's here", backend: backend)
        #expect(arguments.first == "/usr/bin/ssh")
        #expect(!arguments.contains("-i"))
        #expect(
            Array(arguments.suffix(3)) == [
                "--", "dev@vps.example", #"cd '/srv/it'\''s here' && exec "${SHELL:-/bin/sh}" -l"#,
            ])
        #expect(arguments[arguments.firstIndex(of: "-p")! + 1] == "2222")
        #expect(
            LocalTerminalSession.shellArguments(directory: "", backend: backend).last
                == #"cd "$HOME" && exec "${SHELL:-/bin/sh}" -l"#)
    }

    @MainActor @Test func httpTerminalsKeepTheirTabIdentityUntilClosed() {
        let store = TerminalWorkspaceStore()
        var remote = GatewayConnectionSettings()
        remote.mode = .remote
        remote.remoteURL = "https://gateway.example"
        let gateway = HermesGateway(connectionSettings: remote)
        let other = HermesGateway(connectionSettings: remote)
        func terminal(_ gatewayID: String, _ profile: String, client: HermesGateway, tab: String = "")
            -> GatewayTerminalSession
        {
            let owner = "\(gatewayID):\(profile):same-chat"
            return store.gatewayTerminal(
                key: owner + tab + ":/srv", owner: owner, gateway: client, cwd: "/srv", profileID: profile)
        }

        let first = terminal("first", "default", client: gateway)
        let extra = terminal("first", "default", client: gateway, tab: ":extra:one")
        let research = terminal("first", "research", client: gateway)
        let second = terminal("second", "default", client: other)
        #expect(terminal("first", "default", client: gateway) === first)
        #expect(extra !== first)
        #expect(research !== first)
        #expect(second !== first)

        store.closeWorkspace(key: "first:default:same-chat:extra:one:/srv")
        #expect(terminal("first", "default", client: gateway, tab: ":extra:one") !== extra)
        #expect(terminal("first", "default", client: gateway) === first)

        store.closeWorkspaces(ownedBy: "first:default:same-chat")
        #expect(terminal("first", "default", client: gateway) !== first)
        #expect(terminal("first", "research", client: gateway) === research)

        store.closeGateway("first")
        #expect(terminal("first", "research", client: gateway) !== research)
        #expect(terminal("second", "default", client: other) === second)
        store.shutdown()
        #expect(terminal("second", "default", client: other) !== second)
    }

    @MainActor @Test func terminalWorkspacesDoNotUseTheMainGatewayForSecondarySSH() {
        let terminals = TerminalWorkspaceStore()
        var ssh = GatewayConnectionSettings()
        ssh.mode = .ssh
        ssh.sshHost = "remote.example"
        let remote = terminals.workspace(key: ssh.id + ":default:chat:/srv", backend: ssh)
        let local = terminals.workspace(key: "main:default:chat:/srv", backend: GatewayConnectionSettings())
        #expect(remote.selected.backend == ssh)
        #expect(local.selected.backend.mode == .local)
        terminals.closeGateway(ssh.id)
        #expect(terminals.existingWorkspace(key: ssh.id + ":default:chat:/srv") == nil)
        #expect(terminals.existingWorkspace(key: "main:default:chat:/srv") === local)
    }
}
