import SwiftUI

/// Someone about to be ignored, to ask about first.
struct IgnoreRequest: Identifiable, Equatable {
    let userID: String
    let name: String
    var id: String { userID }
}

extension View {
    /// Asks whether to ignore someone, and does: from a message's menu, or a member's in Room Info.
    func ignoreQuestion(_ request: Binding<IgnoreRequest?>, account: AccountSession?) -> some View {
        alert("Ignore \(request.wrappedValue?.name ?? "them")?",
              isPresented: Binding(get: { request.wrappedValue != nil }, set: { if !$0 { request.wrappedValue = nil } }),
              presenting: request.wrappedValue) { person in
            Button("Ignore", role: .destructive) {
                FailureAlert.run("Couldn’t ignore \(person.name).") { try await account?.ignore(person.userID) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text(IgnoreWording.explanation)
        }
    }
}
