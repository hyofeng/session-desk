import SwiftUI

@main
struct SessionDeskApp: App {
    var body: some Scene {
        Window("Session Desk", id: "library") {
            LibraryView()
                .frame(minWidth: 980, minHeight: 570)
        }
        .defaultSize(width: 1310, height: 830)
        .windowToolbarStyle(.unified)
        .commands {
            SidebarCommands()
            SessionSearchCommands()
        }
    }
}

extension FocusedValues {
    @Entry var sessionSearchFocus: FocusState<Bool>.Binding?
}

private struct SessionSearchCommands: Commands {
    @FocusedValue(\.sessionSearchFocus) private var searchFocus

    var body: some Commands {
        CommandGroup(after: .textEditing) {
            Button("查找对话") { searchFocus?.wrappedValue = true }
                .keyboardShortcut("f")
                .disabled(searchFocus == nil)
        }
    }
}
