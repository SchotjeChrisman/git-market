import GitMarketCore
import SwiftUI

struct SettingsView: View {
    private static let intervalChoices = [1, 3, 6, 12, 24]

    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Settings").font(.title2)
            Picker("Check for updates every", selection: $model.checkIntervalHours) {
                ForEach(Self.intervalChoices, id: \.self) { Text($0 == 1 ? "hour" : "\($0) hours").tag($0) }
            }
            SigningSection(chosenTeam: $model.signingTeam)
            tokenSection
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460, height: 500)
    }

    private var tokenSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Access tokens").font(.headline)
            Text("Optional. They raise rate limits and let release lists of private repositories load; private downloads are not supported yet. Stored in the macOS Keychain.")
                .font(.caption).foregroundStyle(.secondary)
            if model.hosts.isEmpty {
                Text("Add an app first; its host will show up here.").foregroundStyle(.secondary)
            }
            ForEach(model.hosts, id: \.self) { TokenRow(host: $0) }
        }
    }
}

private struct SigningSection: View {
    @Binding var chosenTeam: String?

    @State private var identities: [SigningIdentity] = []
    @State private var hasLoaded = false
    @State private var errorText: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Sign apps with", selection: $chosenTeam) {
                Text("Nothing, keep them as published").tag(String?.none)
                ForEach(teams, id: \.self) { Text(label(for: $0)).tag(String?.some($0)) }
            }
            Text("Apps without an Apple developer team ask for the keychain password after every update. Signing them with your own certificate stops that. The first signed update still asks once per keychain item, and codesign may ask once to use the certificate; choose Always Allow. Create an Apple Development certificate in Xcode under Settings, Accounts, Manage Certificates.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let errorText { Text(errorText).font(.caption).foregroundStyle(.red) }
        }
        .task { await load() }
    }

    /// One entry per team, because a renewal leaves two certificates for a while. The chosen team stays listed without one.
    private var teams: [String] {
        Set(identities.map(\.team)).union([chosenTeam].compactMap { $0 }).sorted()
    }

    private func label(for team: String) -> String {
        if let identity = identities.first(where: { $0.team == team }) { return "\(identity.name), team \(team)" }
        return hasLoaded ? "Team \(team) (no valid certificate)" : "Team \(team)"
    }

    private func load() async {
        do {
            identities = try await SigningIdentityFinder().findAll()
            hasLoaded = true
        } catch {
            errorText = ErrorDescription.text(for: error)
        }
    }
}

private struct TokenRow: View {
    let host: String
    private let keychain = KeychainTokenStore()

    @State private var token = ""
    @State private var hasStoredToken = false
    @State private var errorText: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(host).frame(width: 130, alignment: .leading)
                SecureField(hasStoredToken ? "Token saved" : "Token", text: $token)
                Button("Save", action: save).disabled(token.isEmpty)
                Button("Remove", action: remove).disabled(!hasStoredToken)
            }
            if let errorText { Text(errorText).font(.caption).foregroundStyle(.red) }
        }
        .onAppear(perform: refresh)
    }

    private func refresh() {
        do {
            hasStoredToken = try keychain.token(for: host) != nil
        } catch {
            errorText = "Keychain: \(error)"
        }
    }

    private func save() {
        do {
            try keychain.save(token, for: host)
            token = ""
            errorText = nil
            refresh()
        } catch {
            errorText = "Keychain: \(error)"
        }
    }

    private func remove() {
        do {
            try keychain.delete(host: host)
            errorText = nil
            refresh()
        } catch {
            errorText = "Keychain: \(error)"
        }
    }
}
