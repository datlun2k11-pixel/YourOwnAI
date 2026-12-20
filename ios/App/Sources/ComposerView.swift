// ComposerView — pass-4 floating composer card: multiline text area on top,
// toolbar row below. Left cluster: model pill. Right cluster: approval-mode
// chip, Send (morphs into Stop while streaming). Attach (+), thinking toggle
// and context chip land in later milestones so no control is ever inert.

import SwiftUI

struct ComposerView: View {
    @ObservedObject var model: ChatViewModel
    @Binding var draft: String
    var onSubmit: () -> Void
    var onSwitchModel: () -> Void
    @AppStorage("yoa.askBeforeRun.v1") private var askBeforeRun = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            messageField
            toolbarRow
        }
        .background(DS.cardSurface, in: RoundedRectangle(cornerRadius: 22))
        .overlay(
            RoundedRectangle(cornerRadius: 22)
                .stroke(Color(.systemGray4).opacity(0.5), lineWidth: 0.5)
        )
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 8)
    }

    private var messageField: some View {
        TextField("Message", text: $draft, axis: .vertical)
            .lineLimit(1...6)
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 2)
            .submitLabel(.send)
            .onSubmit { onSubmit() }
    }

    private var toolbarRow: some View {
        HStack(spacing: 6) {
            modelPill
            Spacer(minLength: 4)
            approvalChip
            if model.effectiveCaps.thinking {
                thinkingMenu
            }
            sendButton
        }
        .padding(.horizontal, 6)
        .padding(.bottom, 4)
    }

    // MARK: - left cluster

    private var modelPill: some View {
        Button {
            Haptics.impact(.light)
            onSwitchModel()
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(Color(hue: profileHue(pill.profileID), saturation: 0.55, brightness: 0.75))
                    .frame(width: 8, height: 8)
                Text(shortModelName)
                    .font(.footnote.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: 170, minHeight: 36)
            .background(Color(.secondarySystemFill), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .frame(minHeight: 44)
        .accessibilityLabel("Model: \(pill.model). Switch model")
    }

    // MARK: - right cluster

    private var approvalChip: some View {
        Button {
            askBeforeRun.toggle()
            Haptics.selection()
        } label: {
            Image(systemName: askBeforeRun ? "checkmark.shield" : "bolt.shield")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(askBeforeRun ? Color.accentColor : Color.orange)
                .frame(width: 36, height: 36)
                .background(Color(.secondarySystemFill), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .frame(minHeight: 44)
        .accessibilityLabel(
            askBeforeRun
                ? "Commands need approval. Tap to run automatically"
                : "Commands run automatically. Tap to require approval"
        )
    }

    private var sendButton: some View {
        Group {
            if model.isGenerating {
                Button(action: model.stop) {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(Color.red, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .frame(minHeight: 44)
                .accessibilityLabel("Stop generating")
                .transition(.scale.combined(with: .opacity))
            } else {
                Button(action: onSubmit) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(
                            canSend ? Color.accentColor : Color(.systemGray3),
                            in: Circle()
                        )
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .frame(minHeight: 44)
                .disabled(!canSend)
                .accessibilityLabel("Send message")
                .transition(.scale.combined(with: .opacity))
            }
        }
        .animation(Motion.spring(response: 0.3, damping: 0.8), value: model.isGenerating)
    }

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !model.isGenerating
    }

    // MARK: - thinking mode (pass 4c)

    private var thinkingMenu: some View {
        Menu {
            Button("Off") { model.setThinkingEffort(nil) }
            Button("Low") { model.setThinkingEffort("low") }
            Button("Medium") { model.setThinkingEffort("medium") }
            Button("High") { model.setThinkingEffort("high") }
        } label: {
            Image(systemName: "brain.head.profile")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(thinkingIsOn ? Color.accentColor : Color.secondary)
                .frame(width: 36, height: 36)
                .contentShape(Circle())
        }
        .frame(minHeight: 44)
        .accessibilityLabel("Thinking mode: \(thinkingEffortLabel)")
    }

    private var thinkingIsOn: Bool {
        model.thinkingEffort != nil
    }

    private var thinkingEffortLabel: String {
        switch model.thinkingEffort {
        case "low": "Low"
        case "medium": "Medium"
        case "high": "High"
        default: "Off"
        }
    }

    // MARK: - helpers

    private var pill: EffectiveModelPill {
        model.effectiveModelPill
    }

    /// Short display name: last path segment of long ids ("openai/gpt-4o"
    /// → "gpt-4o"), capped for the SE-width pill.
    private var shortModelName: String {
        let full = pill.model
        let part = full.split(separator: "/").last.map(String.init) ?? full
        return part.count > 22 ? String(part.prefix(21)) + "…" : part
    }
}
