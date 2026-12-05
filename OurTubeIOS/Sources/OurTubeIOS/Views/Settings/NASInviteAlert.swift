import OurTubeIOSCore
import SwiftUI

extension View {
    /// Asks what to do with a `ourtube://nas` invite: set up everything, just connect, or not now.
    /// Shows the server host only, never the token. A second alert reports a refused token, an
    /// unreachable server (with "Save anyway") and the final result.
    public func nasInviteAlert(_ controller: NASInviteController, settings: SettingsStore) -> some View {
        let choosing = Binding(
            get: { controller.state == .pending },
            set: { NASInviteAlertText.setChoosing($0, controller: controller) })
        let reporting = Binding(
            get: { NASInviteAlertText.isReport(controller.state) },
            set: { NASInviteAlertText.setReporting($0, controller: controller) })
        return
            self
            .overlay {
                if controller.state == .verifying {
                    ProgressView("Checking the server")
                        .padding()
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .alert("Use this NAS server?", isPresented: choosing, presenting: controller.pending) { _ in
                Button("Set up everything") {
                    controller.beginAccept(choice: .setUpEverything, into: settings)
                }
                Button("Just connect") {
                    controller.beginAccept(choice: .justConnect, into: settings)
                }
                Button("Not now", role: .cancel) { controller.decline() }
            } message: { invite in
                Text(NASInviteController.confirmMessage(for: invite))
            }
            .alert(NASInviteAlertText.title(controller.state), isPresented: reporting) {
                if controller.state == .unreachable {
                    Button("Save anyway") { controller.saveAnyway(into: settings) }
                    Button("Cancel", role: .cancel) { controller.decline() }
                } else {
                    Button("OK", role: .cancel) { controller.dismissResult() }
                }
            } message: {
                Text(NASInviteAlertText.message(controller))
            }
    }
}

// MARK: - NASInviteAlertText

/// Wording of the result alert, kept out of the view so it can be read in one place.
@MainActor
enum NASInviteAlertText {
    /// Binding setters run when SwiftUI closes an alert, which also happens after a button tap that has
    /// already moved the controller on. They must not change controller state: every way out of the
    /// alert is a button that calls the controller itself ("Not now", "OK", "Cancel").
    static func setChoosing(_ presented: Bool, controller: NASInviteController) {}

    static func setReporting(_ presented: Bool, controller: NASInviteController) {}

    static func isReport(_ state: NASInviteController.State) -> Bool {
        switch state {
        case .failed, .unreachable, .done: return true
        case .idle, .pending, .verifying: return false
        }
    }

    static func title(_ state: NASInviteController.State) -> String {
        switch state {
        case .failed: return "Invite not accepted"
        case .unreachable: return "Server not reachable"
        case .done: return "Connected"
        case .idle, .pending, .verifying: return ""
        }
    }

    static func message(_ controller: NASInviteController) -> String {
        switch controller.state {
        case .failed(let message): return message
        case .unreachable:
            return controller.pending.map(NASInviteController.unreachableMessage(for:)) ?? ""
        case .done(let name):
            return name.map { "Signed in as \($0)." } ?? "The NAS server is saved."
        case .idle, .pending, .verifying: return ""
        }
    }
}
