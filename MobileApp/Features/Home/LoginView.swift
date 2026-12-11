import SwiftUI

struct LoginView: View {
  @EnvironmentObject private var config: EnvironmentConfig
  @EnvironmentObject private var authStore: AuthStore
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.verticalSizeClass) private var verticalSize

  @StateObject private var viewModel = LoginViewModel()
  @State private var serverURLText: String = ""
  @State private var showConnection = false
  @FocusState private var focusedField: Field?
  private enum Field { case login, password, server, database }

  var body: some View {
    ScrollView {
      VStack(spacing: 26) {
        VStack(spacing: 10) {
          // Testers can still hold the title to switch to their staging server.
          Text("Homestead Gristmill")
            .font(.system(.title, design: .serif, weight: .bold))
            .foregroundStyle(WorkplaceTheme.accent)
            .accessibilityAddTraits(.isHeader)
            .onLongPressGesture(minimumDuration: 2) { showConnection = true }
          Text("Sign in with your staff account.")
            .font(.subheadline).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .padding(.top, verticalSize == .compact || typeSize.isAccessibilitySize ? 0 : 48)

        VStack(spacing: 0) {
          HStack(spacing: 12) {
            fieldIcon("person")
            TextField("Email or username", text: $viewModel.login,
                      prompt: Text("Email or username").foregroundColor(.secondary))
              .textInputAutocapitalization(.never).autocorrectionDisabled()
              .textContentType(.username)
              .focused($focusedField, equals: .login).submitLabel(.next)
              .onSubmit { focusedField = .password }
              .accessibilityIdentifier("login.username")
          }
          .frame(minHeight: 56)
          Divider()
          HStack(spacing: 12) {
            fieldIcon("lock")
            SecureField("Password", text: $viewModel.password,
                        prompt: Text("Password").foregroundColor(.secondary))
              .textContentType(.password)
              .focused($focusedField, equals: .password).submitLabel(.go)
              .onSubmit { login() }
              .accessibilityIdentifier("login.password")
          }
          .frame(minHeight: 56)
        }
        .padding(.horizontal, 16).padding(.vertical, 2)
        .background(WorkplaceTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .disabled(viewModel.isLoading)

        if showConnection || config.isCustomServer { connectionSettings.disabled(viewModel.isLoading) }

        VStack(spacing: 12) {
          if let error = viewModel.errorMessage {
            WorkplaceNotice(title: "Couldn’t sign in", message: error, symbol: "exclamationmark.circle", tint: WorkplaceTheme.danger)
          }
          Button(action: login) {
            HStack {
              if viewModel.isLoading { ProgressView().tint(.white).accessibilityHidden(true) }
              Text(viewModel.isLoading ? "Signing in…" : "Sign in").fontWeight(.semibold)
              if !viewModel.isLoading { Image(systemName: "arrow.right").accessibilityHidden(true) }
            }.frame(maxWidth: .infinity, minHeight: 28)
          }
          .workplaceProminentControl()
          .disabled(!viewModel.canSubmit)
          .accessibilityIdentifier("login.submit")
        }
      }
      .frame(maxWidth: 420)
      .padding(24)
      .frame(maxWidth: .infinity)
    }
    .background(WorkplaceTheme.paper.ignoresSafeArea())
    .tint(WorkplaceTheme.accent)
    .scrollDismissesKeyboard(.interactively)
    .onChange(of: viewModel.errorMessage) { _, message in
      if let message { UIAccessibility.post(notification: .announcement, argument: "Couldn’t sign in. \(message)") }
    }
    .onAppear {
      if serverURLText.isEmpty {
        serverURLText = config.baseURL?.absoluteString ?? ""
      }
      if config.isCustomServer { showConnection = true }
    }
    .sheet(isPresented: $viewModel.showCompanyPicker) {
      NavigationStack {
        List {
          if viewModel.isLoading { ProgressView("Opening your workplace…") }
          if let message = viewModel.errorMessage {
            WorkplaceNotice(title: "Couldn’t open this workplace", message: message,
                            symbol: "exclamationmark.circle", tint: WorkplaceTheme.danger)
          }
          ForEach(viewModel.pendingCompanies) { company in
            Button {
              Task {
                await viewModel.selectCompany(
                  companyId: company.id,
                  serverURL: config.baseURL,
                  authStore: authStore
                )
              }
            } label: { WorkplaceActionLabel(title: company.name, subtitle: "Continue to this workplace", symbol: "building.2") }
            .disabled(viewModel.isLoading)
          }
        }
        .workplaceScreen().navigationTitle("Choose your workplace")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("Cancel", role: .cancel) { viewModel.showCompanyPicker = false }.disabled(viewModel.isLoading)
          }
        }
        .interactiveDismissDisabled(viewModel.isLoading)
      }
    }
  }

  @ViewBuilder private func fieldIcon(_ symbol: String) -> some View {
    if !typeSize.isAccessibilitySize {
      Image(systemName: symbol).foregroundStyle(WorkplaceTheme.accent).frame(width: 22).accessibilityHidden(true)
    }
  }

  private var connectionSettings: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Connection settings").font(.headline)
      TextField("Server URL", text: $serverURLText)
        .textInputAutocapitalization(.never).keyboardType(.URL).autocorrectionDisabled()
        .accessibilityLabel("Server URL")
        .focused($focusedField, equals: .server).submitLabel(.next)
        .onSubmit { focusedField = .database }
        .frame(minHeight: 44)
      Divider()
      TextField("Database", text: $config.database)
        .textInputAutocapitalization(.never).autocorrectionDisabled()
        .focused($focusedField, equals: .database).submitLabel(.done)
        .onSubmit { focusedField = nil }
        .frame(minHeight: 44)
      if config.isCustomServer {
        Button("Use the Homestead Gristmill server") {
          config.useProductionServer()
          serverURLText = config.baseURL?.absoluteString ?? ""
          showConnection = false
        }.frame(minHeight: 44)
      }
      Text(config.isCustomServer
        ? "This device signs in to a server other than Homestead Gristmill."
        : "Only change these to test against another server.")
        .font(.footnote).foregroundStyle(.secondary)
    }
    .padding(16)
    .background(WorkplaceTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
  }

  private func login() {
    guard viewModel.canSubmit else { return }
    focusedField = nil
    // The server fields only apply when someone opened them on purpose.
    if showConnection || config.isCustomServer {
      var urlString = serverURLText.trimmingCharacters(in: .whitespacesAndNewlines)
      if urlString.isEmpty {
        config.useProductionServer()
      } else {
        if !urlString.lowercased().hasPrefix("http://") && !urlString.lowercased().hasPrefix("https://") {
          urlString = "https://" + urlString
        }
        if let url = URL(string: urlString), url.host != nil {
          config.baseURL = url
        } else {
          viewModel.errorMessage = "Check the server address and try again."
          focusedField = .server
          return
        }
      }
      if config.database.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        config.database = EnvironmentConfig.productionDatabase
      }
    }
    Task {
      await viewModel.submit(
        serverURL: config.baseURL,
        database: config.database,
        authStore: authStore
      )
    }
  }
}
