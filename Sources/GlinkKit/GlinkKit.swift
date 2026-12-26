@_exported import GlinkCore
import SwiftUI
import UniformTypeIdentifiers

#if canImport(AppKit)
import AppKit
#endif

// MARK: - Internal UI Helpers

enum GlinkUIHelpers {
    static var allowedUploadContentTypes: [UTType] {
        var types: [UTType] = [.png, .jpeg, .gif, .webP, .mpeg4Movie, .quickTimeMovie]
        if let avif = UTType(mimeType: "image/avif") {
            types.append(avif)
        }
        if let webm = UTType(mimeType: "video/webm") {
            types.append(webm)
        }
        return types
    }

    static func mimeType(for url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "avif": return "image/avif"
        case "mp4", "m4v": return "video/mp4"
        case "webm": return "video/webm"
        case "mov", "qt": return "video/quicktime"
        default:
            if let utType = UTType(filenameExtension: ext),
               let mime = utType.preferredMIMEType {
                return mime
            }
            return "application/octet-stream"
        }
    }

    static func readSecurityScopedFile(_ url: URL) throws -> (data: Data, fileName: String, mimeType: String) {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }
        let data = try Data(contentsOf: url)
        let name = url.lastPathComponent.isEmpty ? "attachment" : url.lastPathComponent
        return (data, name, mimeType(for: url))
    }

    #if canImport(AppKit)
    @MainActor
    static func readClipboardImage() -> (data: Data, fileName: String, mimeType: String)? {
        let pasteboard = NSPasteboard.general

        if let pngData = pasteboard.data(forType: .png), !pngData.isEmpty {
            return (pngData, "screenshot-\(Int(Date().timeIntervalSince1970)).png", "image/png")
        }

        if let tiffData = pasteboard.data(forType: .tiff),
           let bitmap = NSBitmapImageRep(data: tiffData),
           let pngData = bitmap.representation(using: .png, properties: [:]),
           !pngData.isEmpty {
            return (pngData, "screenshot-\(Int(Date().timeIntervalSince1970)).png", "image/png")
        }

        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           let first = urls.first {
            let mime = mimeType(for: first)
            if GlinkUploadConstraints.allowedMIMETypes.contains(mime),
               let data = try? Data(contentsOf: first),
               !data.isEmpty {
                return (data, first.lastPathComponent, mime)
            }
        }

        return nil
    }
    #endif

    static func color(fromHex hex: String?) -> Color? {
        guard let raw = hex?.trimmingCharacters(in: .whitespacesAndNewlines),
              raw.hasPrefix("#") else {
            return nil
        }
        let digits = String(raw.dropFirst())
        let expanded: String
        if digits.count == 3 {
            expanded = digits.map { "\($0)\($0)" }.joined()
        } else if digits.count == 6 {
            expanded = digits
        } else {
            return nil
        }
        guard let value = UInt64(expanded, radix: 16) else { return nil }
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b)
    }

    static func statusTint(statusLabel: String, statusColor: String?, closed: Bool) -> Color {
        if let custom = color(fromHex: statusColor) {
            return custom
        }
        if closed {
            return .secondary
        }
        let lower = statusLabel.lowercased()
        if lower.contains("progress") {
            return .orange
        }
        if lower.contains("done") || lower.contains("shipped") || lower.contains("complete") {
            return .green
        }
        return .secondary
    }

    static func unreadReasonLabel(_ reason: String?) -> String? {
        guard let reason = reason?.trimmingCharacters(in: .whitespacesAndNewlines),
              !reason.isEmpty else {
            return nil
        }
        switch reason {
        case GlinkOwnerActivityKind.ownerReply.rawValue:
            return "New reply"
        case GlinkOwnerActivityKind.statusChange.rawValue:
            return "Status updated"
        default:
            return reason
        }
    }
}

/// Keep the label and progress indicator paired with their fill, independent of host tint.
struct GlinkActionButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize

    var prominent: Bool = true

    func makeBody(configuration: Configuration) -> some View {
        let primary: Color = colorScheme == .dark ? .white : .black
        let inverse: Color = colorScheme == .dark ? .black : .white
        let foreground = prominent ? inverse : primary
        let compact = controlSize == .small || controlSize == .mini

        configuration.label
            .foregroundStyle(foreground)
            .tint(foreground)
            .font(controlSize == .mini ? .caption : compact ? .callout : .body)
            .fontWeight(.medium)
            #if os(macOS)
            // Native macOS spinners can follow the appearance instead of the tint.
            .environment(\.colorScheme, foreground == .white ? .dark : .light)
            .padding(.horizontal, compact ? 8 : 12)
            .padding(.vertical, compact ? 3 : 5)
            #else
            .padding(.horizontal, compact ? 12 : 16)
            .padding(.vertical, compact ? 6 : 9)
            #endif
            .background(prominent ? primary : primary.opacity(0.1), in: Capsule())
            .contentShape(Capsule())
            .compositingGroup()
            .opacity(!isEnabled ? 0.6 : configuration.isPressed ? 0.75 : 1)
    }
}

// MARK: - Shared Pill & Inline Desktop OTP Views

struct GlinkPill: View {
    let text: String
    let tint: Color

    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(0.14), in: Capsule())
    }
}

struct GlinkDesktopAuthInlineView: View {
    @Bindable var store: GlinkStore
    var onAuthenticated: (() -> Void)?

    @State private var email: String = ""
    @State private var challengeId: String?
    @State private var code: String = ""
    @State private var isBusy: Bool = false
    @State private var localError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(challengeId == nil ? "Verify Email" : "Enter 6-Digit Code")
                .font(.headline)

            if challengeId == nil {
                TextField("Email address", text: $email)
                    .textFieldStyle(.roundedBorder)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.emailAddress)
                    #endif
                    .autocorrectionDisabled()
                    .disabled(isBusy)
                    .onSubmit {
                        Task { await sendCode() }
                    }

                HStack {
                    Spacer()
                    Button {
                        Task { await sendCode() }
                    } label: {
                        if isBusy {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Text("Send Code")
                        }
                    }
                    .buttonStyle(GlinkActionButtonStyle())
                    .disabled(isBusy || !isValidEmail(email))
                }
            } else {
                Text(email)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                TextField("123456", text: $code)
                    .textFieldStyle(.roundedBorder)
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
                    .autocorrectionDisabled()
                    .disabled(isBusy)
                    .onSubmit {
                        Task { await verifyCode() }
                    }

                HStack(spacing: 8) {
                    Button("Change Email") {
                        challengeId = nil
                        code = ""
                        localError = nil
                    }
                    .buttonStyle(.borderless)
                    .disabled(isBusy)

                    Button("Resend") {
                        Task { await sendCode() }
                    }
                    .buttonStyle(.borderless)
                    .disabled(isBusy)

                    Spacer()

                    Button {
                        Task { await verifyCode() }
                    } label: {
                        if isBusy {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Text("Verify")
                        }
                    }
                    .buttonStyle(GlinkActionButtonStyle())
                    .disabled(isBusy || code.trimmingCharacters(in: .whitespacesAndNewlines).count < 6)
                }
            }

            if let localError {
                Text(localError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(14)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
    }

    private func isValidEmail(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.contains("@") && trimmed.contains(".") && trimmed.count >= 5
    }

    private func sendCode() async {
        guard isValidEmail(email) else { return }
        isBusy = true
        localError = nil
        defer { isBusy = false }

        do {
            let start = try await store.startDesktopAuth(email: email)
            challengeId = start.challengeId
            code = ""
        } catch {
            localError = error.localizedDescription
        }
    }

    private func verifyCode() async {
        guard let challengeId else { return }
        let trimmedCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCode.isEmpty else { return }

        isBusy = true
        localError = nil
        defer { isBusy = false }

        do {
            _ = try await store.confirmDesktopAuth(
                challengeId: challengeId,
                email: email,
                code: trimmedCode
            )
            self.challengeId = nil
            self.code = ""
            onAuthenticated?()
        } catch {
            localError = error.localizedDescription
        }
    }
}
