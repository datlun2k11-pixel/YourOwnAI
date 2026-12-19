// Placeholder chat surface for M0; the full streaming chat lands in M1.

import SwiftUI

struct ChatPlaceholderView: View {
    @State private var draft = ""

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Welcome to YourOwnAI")
                        .font(.largeTitle.bold())
                        .padding(.top, 32)
                    Text("Your keys, your models, your data — everything runs on-device. Settings and streaming chat arrive in M1; the sandbox already works.")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
            }
            HStack(spacing: 12) {
                TextField("Message", text: $draft, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...5)
                Button {
                    draft = ""
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                }
                .disabled(draft.isEmpty)
            }
            .padding()
        }
        .navigationTitle("Chat")
        .navigationBarTitleDisplayMode(.large)
    }
}

#Preview {
    NavigationStack { ChatPlaceholderView() }
}
