import AppKit
import SwiftUI

/// The AI command bar: a Spotlight-style text field rendered in the notch.
///
/// Parses locally first (math, conversions, timers, text transforms, media
/// controls, dev helpers) with live on-device preview; unrecognized queries
/// stream directly from the user's configured AI endpoint with full scrollable
/// output, command history (Up/Down), cancel button, and copy action.
struct CommandBarView: View {
    @Bindable var viewModel: CommandBarViewModel
    @FocusState private var isFocused: Bool
    @State private var copied = false
    @State private var copyTask: Task<Void, Never>?

    private let hints = ["timer 10m coffee", "20% of 80", "100 c to f", "uuid"]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            inputRow

            if let result = viewModel.result {
                resultRow(result)
            } else if showHints {
                hintRow
            }
        }
        .animation(.easeOut(duration: 0.15), value: viewModel.result)
        .animation(.easeOut(duration: 0.15), value: viewModel.isLoading)
        .onAppear { isFocused = true }
        .onDisappear { copyTask?.cancel() }
        .onChange(of: viewModel.input) { _, _ in
            copied = false
            viewModel.previewLocal()
        }
    }

    private var inputRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkle.magnifyingglass")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            TextField("Type a command or ask AI…", text: $viewModel.input)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .foregroundStyle(.primary)
                .focused($isFocused)
                .onSubmit { Task { await viewModel.submit() } }
                .onKeyPress(.upArrow) {
                    viewModel.recallPreviousHistory()
                    return .handled
                }
                .onKeyPress(.downArrow) {
                    viewModel.recallNextHistory()
                    return .handled
                }
                .accessibilityLabel("AI Command Bar")

            if viewModel.isLoading {
                ProgressView()
                    .controlSize(.small)
                Button { viewModel.cancelInFlight() } label: {
                    Image(systemName: "stop.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Cancel request")
                .accessibilityLabel("Cancel AI request")
            } else if !viewModel.conversation.isEmpty {
                Button { viewModel.clearHistory() } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("Clear conversation context")
                .accessibilityLabel("Clear conversation context")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(.white.opacity(0.08))
        )
    }

    private var showHints: Bool {
        isFocused && viewModel.input.isEmpty && !viewModel.isLoading
    }

    private func resultRow(_ result: CommandResult) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: result.handledLocally ? "lock.fill" : "cloud")
                .font(.system(size: 9))
                .foregroundStyle(result.handledLocally ? .green : .orange)
                .padding(.top, 3)
                .help(result.handledLocally ? "Resolved on-device" : "From your AI endpoint")
                .accessibilityLabel(result.handledLocally ? "On-device result" : "Remote AI result")

            ScrollView(.vertical, showsIndicators: true) {
                Text(result.output)
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 220)
            .fixedSize(horizontal: false, vertical: true)

            Button(action: copy) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 11))
                    .foregroundStyle(copied ? Color.green : Color.secondary)
            }
            .buttonStyle(.plain)
            .help("Copy result")
            .accessibilityLabel("Copy result")
        }
        .transition(.opacity)
    }

    private var hintRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(hints, id: \.self) { hint in
                    Button {
                        viewModel.input = hint == "100 c to f" ? "convert 100 c to f" : hint
                    } label: {
                        Text(hint)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(.white.opacity(0.06)))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .transition(.opacity)
    }

    private func copy() {
        guard let output = viewModel.result?.output else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(output, forType: .string)
        copied = true
        copyTask?.cancel()
        copyTask = Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            copied = false
        }
    }
}

#Preview {
    CommandBarView(viewModel: CommandBarViewModel())
        .frame(width: 340)
        .padding()
        .background(Color.black)
}
