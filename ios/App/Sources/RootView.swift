// RootView — chat-first shell per the UI spec (main screen = chat).

import SwiftUI

struct RootView: View {
    var body: some View {
        NavigationStack {
            ChatView()
        }
    }
}

#Preview {
    RootView()
}
