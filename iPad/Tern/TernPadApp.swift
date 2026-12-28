import SwiftUI

@main
struct TernPadApp: App {
    @State private var library = Library()

    var body: some Scene {
        WindowGroup { LibraryView(library: library) }
    }
}
