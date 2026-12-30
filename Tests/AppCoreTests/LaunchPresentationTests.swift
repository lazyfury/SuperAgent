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

    @Test func loginItemMarkerIsReadFromOpenApplicationPropData() {
        let loginItem: UInt32 = 0x6C676E20
        let serviceItem: UInt32 = 0x73766320
        #expect(LaunchPresentation.launchedAsLoginItem(
            arguments: ["SuperAgentApp"],
            propData: loginItem,
            loginItemValue: loginItem,
            serviceItemValue: serviceItem
        ))
        #expect(LaunchPresentation.launchedAsLoginItem(
            arguments: ["SuperAgentApp"],
            propData: serviceItem,
            loginItemValue: loginItem,
            serviceItemValue: serviceItem
        ))
        #expect(!LaunchPresentation.launchedAsLoginItem(
            arguments: ["SuperAgentApp"],
            propData: 0,
            loginItemValue: loginItem,
            serviceItemValue: serviceItem
        ))
        #expect(!LaunchPresentation.launchedAsLoginItem(
            arguments: ["SuperAgentApp"],
            propData: nil,
            loginItemValue: loginItem,
            serviceItemValue: serviceItem
        ))
        #expect(LaunchPresentation.launchedAsLoginItem(
            arguments: ["SuperAgentApp", "--login-item"],
            propData: nil,
            loginItemValue: loginItem,
            serviceItemValue: serviceItem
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
