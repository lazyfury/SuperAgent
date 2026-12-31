import AgentHookKit
import AppCore
import Foundation
import Testing
@testable import WorldFeedFeature

@MainActor
private final class FakeWorldFeedPresenter: WorldFeedPresenting {
    var updates: [[WorldFeedMessage]] = []
    var lastMessages: [WorldFeedMessage] = []

    func show(_ messages: [WorldFeedMessage]) {
        lastMessages = messages
        updates.append(messages)
    }
}

private final class WorldFeedTestClock {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    func advance(_ seconds: TimeInterval) { now.addTimeInterval(seconds) }
}

@MainActor
private func makeWorldFeedStack(storeURL: URL? = nil) -> (WorldFeedController, FakeWorldFeedPresenter, SettingsStore, WorldFeedTestClock, String) {
    let suite = "WorldFeedTests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    let settings = SettingsStore(defaults: defaults)
    let presenter = FakeWorldFeedPresenter()
    let clock = WorldFeedTestClock()
    let controller = WorldFeedController(
        presenter: presenter,
        settings: settings,
        now: { clock.now },
        storeURL: storeURL
    )
    return (controller, presenter, settings, clock, suite)
}

@MainActor
struct WorldFeedControllerTests {
    @Test func submitNormalizesAndPushesMessagesBottomUp() {
        let (controller, presenter, settings, clock, suite) = makeWorldFeedStack()
        defer { UserDefaults().removePersistentDomain(forName: suite) }

        let first = controller.submit(WorldFeedPostRequest(
            message: "  Stage 1 complete  ",
            title: "  Build  ",
            agent: "pi",
            session: "  task-a  ",
            progress: 150,
            kind: .progress
        ))
        let firstMessage = first!
        #expect(firstMessage.message == "Stage 1 complete")
        #expect(firstMessage.title == "Build")
        #expect(firstMessage.agent == "pi")
        #expect(firstMessage.session == "task-a")
        #expect(firstMessage.displayLabel == "pi·task-a")
        #expect(firstMessage.progress == 100)
        #expect(firstMessage.kind == .progress)
        #expect(firstMessage.createdAt == clock.now.timeIntervalSince1970)
        #expect(firstMessage.expiresAt == clock.now.timeIntervalSince1970 + settings.worldFeedDefaultTTL)
        #expect(controller.messages.map(\.id) == [firstMessage.id])
        #expect(controller.visible.map(\.id) == [firstMessage.id])
        #expect(presenter.lastMessages.map(\.id) == [firstMessage.id])

        let second = controller.submit(WorldFeedPostRequest(
            message: "Stage 2 running", agent: "codex", progress: 40, kind: .info, ttlSeconds: 5
        ))!
        #expect(second.expiresAt == clock.now.timeIntervalSince1970 + 5)
        // messages newest first; visible oldest first (newest last / bottom).
        #expect(controller.messages.map(\.id) == [second.id, firstMessage.id])
        #expect(controller.visible.map(\.id) == [firstMessage.id, second.id])
        #expect(presenter.lastMessages.map(\.id) == [firstMessage.id, second.id])

        #expect(controller.submit(WorldFeedPostRequest(message: "   \n")) == nil)
    }

    @Test func visibleHonorsMaxVisibleAndExpiry() {
        let (controller, presenter, settings, clock, suite) = makeWorldFeedStack()
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        settings.worldFeedMaxVisible = 2

        let first = controller.submit(WorldFeedPostRequest(message: "one", agent: "pi", ttlSeconds: 10))!
        let second = controller.submit(WorldFeedPostRequest(message: "two", agent: "pi", ttlSeconds: 10))!
        let third = controller.submit(WorldFeedPostRequest(message: "three", agent: "pi", ttlSeconds: 10))!
        // Only the newest two active messages are visible, oldest of those first.
        #expect(controller.visible.map(\.id) == [second.id, third.id])
        #expect(controller.messages.count == 3)
        _ = first

        clock.advance(11)
        controller.tick()
        #expect(controller.visible.isEmpty)
        #expect(presenter.lastMessages.isEmpty)
        #expect(controller.messages.count == 3, "history keeps expired messages")

        let fourth = controller.submit(WorldFeedPostRequest(message: "four", agent: "pi", ttlSeconds: 10))!
        #expect(controller.visible.map(\.id) == [fourth.id])
    }

    @Test func overlayDisabledHidesOverlayButKeepsHistory() {
        let (controller, presenter, settings, _, suite) = makeWorldFeedStack()
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        settings.worldFeedOverlayEnabled = false

        let message = controller.submit(WorldFeedPostRequest(message: "hidden", agent: "pi"))!
        #expect(controller.messages.map(\.id) == [message.id])
        #expect(controller.visible.isEmpty)
        #expect(presenter.lastMessages.isEmpty)

        settings.worldFeedOverlayEnabled = true
        controller.refreshVisible()
        #expect(controller.visible.map(\.id) == [message.id])
        #expect(presenter.lastMessages.map(\.id) == [message.id])
    }

    @Test func filtersByAgentKindAndQuery() {
        let (controller, _, _, _, suite) = makeWorldFeedStack()
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        _ = controller.submit(WorldFeedPostRequest(message: "Build finished", title: "Build", agent: "pi", session: "s1", kind: .success))
        _ = controller.submit(WorldFeedPostRequest(message: "Tests failed: 2 errors", agent: "codex", session: "s2", kind: .error))
        _ = controller.submit(WorldFeedPostRequest(message: "Deploying preview", agent: "pi", session: "s3", kind: .progress))
        #expect(controller.availableAgents == ["codex", "pi"])
        #expect(controller.availableSessionKeys == ["codex·s2", "pi·s1", "pi·s3"])
        #expect(controller.filteredMessages.count == 3)
        #expect(!controller.hasActiveFilters)

        controller.filterAgent = "pi"
        #expect(controller.filteredMessages.map(\.message) == ["Deploying preview", "Build finished"])
        #expect(controller.hasActiveFilters)

        // Filter by a single concurrent session label.
        controller.filterSessionKey = "pi·s1"
        #expect(controller.filteredMessages.map(\.message) == ["Build finished"])

        controller.filterSessionKey = nil
        controller.filterKind = .success
        #expect(controller.filteredMessages.map(\.message) == ["Build finished"])

        controller.filterAgent = nil
        controller.filterKind = nil
        controller.filterQuery = "FAILED"
        #expect(controller.filteredMessages.map(\.agent) == ["codex"])

        controller.filterQuery = "s3"
        #expect(controller.filteredMessages.map(\.message) == ["Deploying preview"])

        controller.filterQuery = "  build  "
        #expect(controller.filteredMessages.map(\.message) == ["Build finished"])

        controller.filterSessionKey = "pi·s3"
        controller.filterQuery = ""
        #expect(controller.filteredMessages.map(\.message) == ["Deploying preview"])

        controller.clearFilters()
        #expect(controller.filteredMessages.count == 3)
        #expect(controller.filterSessionKey == nil)
        #expect(!controller.hasActiveFilters)
    }

    @Test func clearRemoveAndPersistence() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorldFeedPersistence-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let storeURL = dir.appendingPathComponent("world-feed.json")

        let (controller, _, _, clock, suite) = makeWorldFeedStack(storeURL: storeURL)
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let first = controller.submit(WorldFeedPostRequest(message: "persisted one", agent: "pi", ttlSeconds: 30))!
        let second = controller.submit(WorldFeedPostRequest(message: "persisted two", agent: "codex", ttlSeconds: 30))!

        let attrs = try FileManager.default.attributesOfItem(atPath: storeURL.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)

        // A fresh controller loads the persisted history.
        let presenter = FakeWorldFeedPresenter()
        let reloaded = WorldFeedController(
            presenter: presenter,
            settings: SettingsStore(defaults: UserDefaults(suiteName: suite)!),
            now: { clock.now },
            storeURL: storeURL
        )
        #expect(reloaded.messages.map(\.id) == [second.id, first.id])
        #expect(reloaded.visible.map(\.id) == [first.id, second.id])

        reloaded.remove(id: second.id)
        #expect(reloaded.messages.map(\.id) == [first.id])
        #expect(reloaded.visible.map(\.id) == [first.id])

        reloaded.clearHistory()
        #expect(reloaded.messages.isEmpty)
        #expect(reloaded.visible.isEmpty)
        #expect(presenter.lastMessages.isEmpty)

        let afterClear = WorldFeedController(settings: nil, storeURL: storeURL)
        #expect(afterClear.messages.isEmpty)
    }
}

struct WorldFeedSessionTagTests {
    @Test func tagIsShortDeterministicAndDistinct() {
        let a = WorldFeedSessionTag.tag(forPID: 12345)
        #expect(a == WorldFeedSessionTag.tag(forPID: 12345))
        #expect(a.count == 3)
        #expect(WorldFeedSessionTag.tag(forPID: 12346) != a)
        #expect(WorldFeedSessionTag.tag(forPID: 0) == "000")
        #expect(WorldFeedSessionTag.tag(forPID: 1) == "001")
    }
}

@MainActor
struct WorldFeedToolTests {
    @Test func metadataAndStatus() {
        let (controller, _, settings, _, suite) = makeWorldFeedStack()
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let tool = WorldFeedTool(controller: controller, settings: settings)
        #expect(tool.id == "world-feed")
        #expect(tool.symbol == "text.bubble.fill")
        #expect(!tool.status.isActive)
        #expect(tool.popoverSize == WorldFeedPopoverView.contentSize)

        _ = controller.submit(WorldFeedPostRequest(message: "Stage 1 done", agent: "pi", kind: .success))
        #expect(tool.status.isActive)
        #expect(tool.status.text == "Stage 1 done")
    }

    @Test func handlesWorldFeedIPCRequests() async {
        let (controller, _, settings, _, suite) = makeWorldFeedStack()
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let tool = WorldFeedTool(controller: controller, settings: settings)

        let response = await tool.handleHookRequest(IPCRequest(
            op: "world-feed",
            tool: "world-feed",
            action: "post",
            worldFeed: WorldFeedPostRequest(
                message: "  Implementing overlay  ",
                title: "Stage 3",
                agent: "opencode",
                progress: 75,
                kind: .progress,
                ttlSeconds: 15
            )
        ))
        #expect(response.ok)
        let posted = response.worldFeedMessage
        #expect(posted?.message == "Implementing overlay")
        #expect(posted?.title == "Stage 3")
        #expect(posted?.agent == "opencode")
        #expect(posted?.progress == 75)
        #expect(posted?.kind == .progress)
        #expect(posted?.expiresAt == posted!.createdAt + 15)
        #expect(controller.visible.count == 1)

        let missing = await tool.handleHookRequest(IPCRequest(op: "world-feed", action: "post"))
        #expect(!missing.ok)
        let wrongOp = await tool.handleHookRequest(IPCRequest(op: "human"))
        #expect(!wrongOp.ok)
        let unknownAction = await tool.handleHookRequest(IPCRequest(op: "world-feed", action: "dance"))
        #expect(!unknownAction.ok)
        let empty = await tool.handleHookRequest(IPCRequest(
            op: "world-feed", action: "post", worldFeed: WorldFeedPostRequest(message: "   ")
        ))
        #expect(!empty.ok)

        let cleared = await tool.handleHookRequest(IPCRequest(op: "world-feed", action: "clear"))
        #expect(cleared.ok)
        #expect(controller.messages.isEmpty)
    }
}
