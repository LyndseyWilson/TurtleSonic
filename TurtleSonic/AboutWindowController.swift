//
//  AboutWindowController.swift
//  TurtleSonic
//
//  Owns the single, reusable "About TurtleSonic" window, opened from the right-click
//  menu. Same lifecycle as `AppsWindowController`: TurtleSonic is an `LSUIElement`
//  agent, so `show()` activates the app first; re-opening focuses the existing window,
//  and closing only hides it.
//

import AppKit
import SwiftUI

@MainActor
final class AboutWindowController {
    private var window: NSWindow?
    private let updater = UpdateService()

    func show() {
        let window = window ?? makeWindow()
        self.window = window
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func makeWindow() -> NSWindow {
        let hosting = NSHostingController(
            rootView: AboutView(info: AboutInfo(infoDictionary: Bundle.main.infoDictionary), updater: updater)
                .preferredColorScheme(.dark)
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: AboutView.width, height: 400),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "About TurtleSonic"
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentViewController = hosting
        // Size the window to the content's natural height (rather than a fixed number)
        // so no text is ever clipped, whatever the text size or wrapping.
        window.setContentSize(hosting.view.fittingSize)
        window.center()
        return window
    }
}

/// "Check for Updates", its status line, and the "Update to x.y.z" button that appears
/// when a newer release exists. The status area has a fixed height so the window doesn't
/// jump (or clip) as the state changes.
private struct UpdateSection: View {
    let updater: UpdateService

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Button("Check for Updates") {
                    Task { await updater.checkForUpdates() }
                }
                .disabled(!updater.canCheck)

                if case .available(let info) = updater.state {
                    Button("Update to \(info.version.description)") {
                        Task { await updater.installUpdate() }
                    }
                    .buttonStyle(.borderedProminent)
                }

                if updater.isBusy {
                    ProgressView().controlSize(.small)
                }
            }

            VStack(spacing: 4) {
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(statusIsError ? Color.red : Color.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                if case .available(let info) = updater.state, let url = info.releasePageURL {
                    Link("Release notes", destination: url)
                        .font(.caption)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .top)
        }
    }

    private var statusIsError: Bool {
        if case .failed = updater.state { return true }
        return false
    }

    private var statusText: String {
        switch updater.state {
        case .notConfigured:
            return "Update checking isn't set up yet: this build has no GitHub repository configured."
        case .idle:
            return ""
        case .checking:
            return "Checking for updates…"
        case .upToDate(let version):
            return "You're up to date. TurtleSonic \(version) is the latest version."
        case .available(let info):
            return "TurtleSonic \(info.version.description) is available. You have \(updater.currentVersion)."
        case .downloading(let version):
            return "Downloading TurtleSonic \(version)…"
        case .installing(let version):
            return "Installing TurtleSonic \(version). The app will restart."
        case .failed(let message):
            return message
        }
    }
}

struct AboutView: View {
    static let width: CGFloat = 420
    let info: AboutInfo
    let updater: UpdateService

    var body: some View {
        VStack(spacing: 10) {
            // Drawn from the bundled artwork (full-bleed turquoise square) with our own
            // rounded corners, rather than `NSApp.applicationIconImage`, so the window
            // doesn't depend on how the system composes or caches the running app's icon.
            Image(nsImage: Bundle.main.image(forResource: "AppIcon") ?? NSApp.applicationIconImage)
                .resizable()
                .frame(width: 72, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: 72 * 0.2237, style: .continuous))

            Text(info.name)
                .font(.title2.weight(.semibold))

            Text(info.versionLine)
                .font(.callout)
                .foregroundStyle(.secondary)

            if !info.copyright.isEmpty {
                Text(info.copyright)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider().padding(.vertical, 4)

            UpdateSection(updater: updater)

            Divider().padding(.vertical, 4)

            VStack(alignment: .leading, spacing: 6) {
                Text("License")
                    .font(.headline)
                Text(AboutInfo.licenseName)
                    .font(.callout)
                Text(AboutInfo.licenseNotice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack {
                    Button("View Full License") { openFullLicense() }
                    Link("gnu.org", destination: AboutInfo.licenseURL)
                        .font(.caption)
                    if let sourceURL = updater.repositoryWebURL {
                        Link("Source Code", destination: sourceURL)
                            .font(.caption)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .leading, spacing: 4) {
                Text("Third-Party Software")
                    .font(.headline)
                Text(AboutInfo.thirdPartyNotice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
        }
        .padding(20)
        .frame(width: Self.width)
    }

    /// Opens the bundled copy of the full GPL text, falling back to the web version if
    /// the resource is somehow missing from the app bundle.
    private func openFullLicense() {
        if let url = Bundle.main.url(
            forResource: AboutInfo.bundledLicenseFileName,
            withExtension: AboutInfo.bundledLicenseFileExtension
        ) {
            NSWorkspace.shared.open(url)
        } else {
            NSWorkspace.shared.open(AboutInfo.licenseURL)
        }
    }
}
