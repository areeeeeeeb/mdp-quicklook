import SwiftUI

/// Host app. It carries the Quick Look extensions and declares the .mdp file type;
/// opening it once is enough for macOS to register both.
@main
struct MDPQuickLookApp: App {
    var body: some Scene {
        WindowGroup {
            VStack(alignment: .leading, spacing: 12) {
                Text("You're all set!").font(.title).bold()
                Text("Your FireAlpaca and MediBang Paint files will now show previews and thumbnails in Finder. Select an .mdp file and press Space to try it.")
                Text("Not seeing anything? Make sure MDPQuickLook is switched on in your Quick Look extension settings.")
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Open Extension Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.ExtensionsPreferences")!)
                    }
                    Spacer()
                    Button("Got It") { NSApp.terminate(nil) }.keyboardShortcut(.defaultAction)
                }
                .padding(.top, 4)
                Text("You can close this now. Just keep the app in your Applications folder so previews keep working.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .padding(24)
            .frame(width: 460)
            .fixedSize()
        }
        .windowResizability(.contentSize)
    }
}
