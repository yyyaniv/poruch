import SwiftUI

@main
struct PoruchRecipientApp: App {
    @StateObject private var model: FamilyModel
    init() {
        let media = StandModel(role: .recipient)
        let value = FamilyModel(role: .recipient, media: media)
        _model = StateObject(wrappedValue: value)
        #if DEBUG
        AutoTest.start(model: value)
        #endif
    }
    var body: some Scene {
        WindowGroup {
            FamilyView(model: model)
                .preferredColorScheme(.light)
        }
    }
}
