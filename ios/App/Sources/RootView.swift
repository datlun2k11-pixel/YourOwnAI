// RootView — chat-first shell per the UI spec (main screen = chat).
// The conversation drawer overlays from the leading edge.

import SwiftUI

struct RootView: View {
    @StateObject private var model = ChatViewModel()
    @ObservedObject private var appearance = AppearanceStore.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            NavigationStack {
                ChatView(model: model)
            }
            if model.sidebarOpen {
                ConversationSidebar(model: model)
                    .zIndex(2)
            }
            undoToast
        }
        .preferredColorScheme(appearance.scheme.colorScheme)
        .tint(appearance.accentColor)
        .dynamicTypeSize(...appearance.maxDynamicTypeSize)
        .onAppear {
            model.loadConversations()
            ModelSwitcherStore.shared.autoRefreshIfNeeded(for: ProfileStore.shared.profiles)
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                ModelSwitcherStore.shared.autoRefreshIfNeeded(for: ProfileStore.shared.profiles)
            }
        }
        .alert(
            "Run command?",
            isPresented: Binding(
                get: { model.toolAwaitingApproval != nil },
                set: { if !$0 { model.toolAwaitingApproval = nil } }
            )
        ) {
            Button("Allow", role: .destructive) { model.approveTool() }
            Button("Always Allow") {
                AppSettings.askBeforeRun = false
                model.approveTool()
            }
            Button("Deny", role: .cancel) { model.denyTool() }
        } message: {
            Text(model.toolAwaitingApproval?.command ?? "")
                .font(.system(.body, design: .monospaced))
        }
    }

    @ViewBuilder
    private var undoToast: some View {
        if let deletion = model.pendingDeletion {
            VStack {
                Spacer()
                HStack {
                    Text("Deleted “\(deletion.summary.title)”")
                        .font(.footnote)
                        .lineLimit(1)
                    Spacer()
                    Button("Undo") {
                        model.undoDelete()
                        Haptics.impact(.light)
                    }
                    .font(.footnote.bold())
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal, 16)
                .padding(.bottom, 90)
            }
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .zIndex(3)
        }
    }
}

#Preview {
    RootView()
}
