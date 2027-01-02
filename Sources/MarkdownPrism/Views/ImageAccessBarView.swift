import SwiftUI

/// The strip above the preview when the sandbox keeps the document's images
/// from being read, with the one action that fixes it.
struct ImageAccessBarView: View {
    let onGrantAccess: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "photo")
                .foregroundStyle(.secondary)

            Text("Images in this document need access to their folder.")
                .lineLimit(1)

            Button("Grant Access\u{2026}", action: onGrantAccess)

            Spacer(minLength: 8)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .help("Dismiss")
        }
        .font(.system(size: 12))
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }
}
