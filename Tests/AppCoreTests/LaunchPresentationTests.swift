import Testing
@testable import AppCore

struct LaunchPresentationTests {
    @Test func normalDoubleClickShowsMainWindow() {
        #expect(LaunchPresentation.shouldShowMainWindow(
            arguments: ["AgentHelperApp"],
            launchedAsLoginItem: false,
            launchedViaURL: false
        ))
    }

    @Test func loginItemIsSilentByDefaultButCanShow() {
        #expect(!LaunchPresentation.shouldShowMainWindow(
            arguments: ["AgentHelperApp"],
            launchedAsLoginItem: true,
            launchedViaURL: false,
            silentAtLogin: true
        ))
        #expect(LaunchPresentation.shouldShowMainWindow(
            arguments: ["AgentHelperApp"],
            launchedAsLoginItem: true,
            launchedViaURL: false,
            silentAtLogin: false
        ))
        // Explicit --login-item marker (used by launch agents) behaves the same.
        #expect(!LaunchPresentation.shouldShowMainWindow(
            arguments: ["AgentHelperApp", "--login-item"],
            launchedAsLoginItem: false,
            launchedViaURL: false
        ))
    }

    @Test func toolBackgroundLaunchIsSilentByDefaultButCanShow() {
        #expect(!LaunchPresentation.shouldShowMainWindow(
            arguments: ["AgentHelperApp", "--background"],
            launchedAsLoginItem: false,
            launchedViaURL: false,
            silentForToolRequests: true
        ))
        #expect(LaunchPresentation.shouldShowMainWindow(
            arguments: ["AgentHelperApp", "--background"],
            launchedAsLoginItem: false,
            launchedViaURL: false,
            silentForToolRequests: false
        ))
    }

    @Test func urlLaunchStaysSilentAndShowFlagWins() {
        #expect(!LaunchPresentation.shouldShowMainWindow(
            arguments: ["AgentHelperApp"],
            launchedAsLoginItem: false,
            launchedViaURL: true
        ))
        #expect(LaunchPresentation.shouldShowMainWindow(
            arguments: ["AgentHelperApp", "--show"],
            launchedAsLoginItem: false,
            launchedViaURL: true,
            silentAtLogin: true,
            silentForToolRequests: true
        ))
    }
}
