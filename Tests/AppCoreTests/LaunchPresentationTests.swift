import Testing
@testable import AppCore

struct LaunchPresentationTests {
    @Test func normalDoubleClickShowsMainWindow() {
        #expect(LaunchPresentation.shouldShowMainWindow(
            arguments: ["SuperAgentApp"],
            launchedAsLoginItem: false,
            launchedViaURL: false
        ))
    }

    @Test func loginItemIsSilentByDefaultButCanShow() {
        #expect(!LaunchPresentation.shouldShowMainWindow(
            arguments: ["SuperAgentApp"],
            launchedAsLoginItem: true,
            launchedViaURL: false,
            silentAtLogin: true
        ))
        #expect(LaunchPresentation.shouldShowMainWindow(
            arguments: ["SuperAgentApp"],
            launchedAsLoginItem: true,
            launchedViaURL: false,
            silentAtLogin: false
        ))
        // Explicit --login-item marker (used by launch agents) behaves the same.
        #expect(!LaunchPresentation.shouldShowMainWindow(
            arguments: ["SuperAgentApp", "--login-item"],
            launchedAsLoginItem: false,
            launchedViaURL: false
        ))
    }

    @Test func toolBackgroundLaunchIsSilentByDefaultButCanShow() {
        #expect(!LaunchPresentation.shouldShowMainWindow(
            arguments: ["SuperAgentApp", "--background"],
            launchedAsLoginItem: false,
            launchedViaURL: false,
            silentForToolRequests: true
        ))
        #expect(LaunchPresentation.shouldShowMainWindow(
            arguments: ["SuperAgentApp", "--background"],
            launchedAsLoginItem: false,
            launchedViaURL: false,
            silentForToolRequests: false
        ))
    }

    @Test func urlLaunchStaysSilentAndShowFlagWins() {
        #expect(!LaunchPresentation.shouldShowMainWindow(
            arguments: ["SuperAgentApp"],
            launchedAsLoginItem: false,
            launchedViaURL: true
        ))
        #expect(LaunchPresentation.shouldShowMainWindow(
            arguments: ["SuperAgentApp", "--show"],
            launchedAsLoginItem: false,
            launchedViaURL: true,
            silentAtLogin: true,
            silentForToolRequests: true
        ))
    }
}
