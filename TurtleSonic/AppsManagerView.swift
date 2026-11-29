//
//  AppsManagerView.swift
//  TurtleSonic
//
//  The "Include / Exclude Apps" window content: every installed app with a three-way
//  Auto / Include / Exclude selector. Dark-themed to match the popover.
//

import SwiftUI

struct AppsManagerView: View {
    let model: AppsManagerModel

    @State private var showResetConfirmation = false

    var body: some View {
        @Bindable var model = model

        VStack(spacing: 0) {
            header
            Divider().overlay(Color.white.opacity(0.1))
            controls(model: $model)
            Divider().overlay(Color.white.opacity(0.1))
            content
            Divider().overlay(Color.white.opacity(0.1))
            footer
        }
        .frame(minWidth: 460, minHeight: 420)
        .background(Color(nsColor: .windowBackgroundColor))
        .alert("Reset all apps to Auto?", isPresented: $showResetConfirmation) {
            Button("Reset", role: .destructive) { model.resetAllToAuto() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every Include and Exclude choice will be removed. Apps are then listed by automatic detection only.")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Include / Exclude Apps")
                .font(.headline)
            Text("Auto lists an app once it is recognised as audio-capable or has played sound. Include always lists it while running. Exclude never lists or adjusts it.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
    }

    private func controls(model: Bindable<AppsManagerModel>) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search by name or bundle ID", text: model.searchText)
                    .textFieldStyle(.plain)
                    .accessibilityLabel("Search apps")
                if !model.wrappedValue.searchText.isEmpty {
                    Button {
                        model.wrappedValue.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.08)))

            Picker("Show", selection: model.filter) {
                ForEach(AppsManagerModel.Filter.allCases) { filter in
                    Text(filter.rawValue).tag(filter)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 210)
            .accessibilityLabel("Filter apps")
        }
        .padding(10)
    }

    @ViewBuilder
    private var content: some View {
        let apps = model.filteredApps
        if model.isLoading && model.allApps.isEmpty {
            VStack { Spacer(); ProgressView("Scanning installed apps…"); Spacer() }
                .frame(maxWidth: .infinity)
        } else if apps.isEmpty {
            VStack(spacing: 6) {
                Spacer()
                Image(systemName: "magnifyingglass")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                Text("No matching apps")
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .frame(maxWidth: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(apps) { app in
                        AppsManagerRow(app: app, model: model)
                        Divider().overlay(Color.white.opacity(0.06))
                    }
                }
            }
        }
    }

    private var footer: some View {
        HStack {
            Text("\(model.filteredApps.count) of \(model.allApps.count) apps")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            HStack(spacing: 4) {
                Circle().fill(Color.blue).frame(width: 6, height: 6)
                Text("running")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button("Reset all to Auto") {
                showResetConfirmation = true
            }
            .controlSize(.small)
            .disabled(model.overriddenCount == 0)
        }
        .padding(10)
    }
}

private struct AppsManagerRow: View {
    let app: ManagedApp
    let model: AppsManagerModel

    @State private var icon: NSImage?

    private var override: AppOverride { model.override(for: app) }

    private var selection: Binding<AppOverride> {
        Binding(
            get: { model.override(for: app) },
            set: { model.setOverride($0, for: app) }
        )
    }

    private var caption: String {
        switch override {
        case .auto: AppVisibilityPolicy.autoCaption(for: app.verdict)
        case .include: "Always shown while running"
        case .exclude: "Never shown or adjusted"
        }
    }

    private var tint: Color {
        switch override {
        case .auto: .clear
        case .include: Color.green.opacity(0.14)
        case .exclude: Color.red.opacity(0.14)
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: icon ?? NSImage(size: NSSize(width: 28, height: 28)))
                .resizable()
                .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(app.name)
                        .lineLimit(1)
                    if model.isRunning(app) {
                        Circle()
                            .fill(Color.blue)
                            .frame(width: 6, height: 6)
                            .help("Running")
                            .accessibilityLabel("Running")
                    }
                }
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(override == .auto ? Color.secondary : Color.primary.opacity(0.8))
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Picker("Treatment of \(app.name)", selection: selection) {
                Text("Auto").tag(AppOverride.auto)
                Text("Include").tag(AppOverride.include)
                Text("Exclude").tag(AppOverride.exclude)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .frame(width: 190)
            .accessibilityLabel("Treatment of \(app.name)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(tint)
        .task(id: app.id) {
            icon = app.path.map { NSWorkspace.shared.icon(forFile: $0) }
        }
    }
}
