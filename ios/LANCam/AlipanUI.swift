import UIKit
import AuthenticationServices

@MainActor
final class AlipanLogin: NSObject, ASWebAuthenticationPresentationContextProviding {
    private let anchor: UIWindow
    private var session: ASWebAuthenticationSession?
    init(anchor: UIWindow) { self.anchor = anchor }
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { anchor }
    func authorize(_ auth: AlipanAuthorization) async throws -> URL {
        defer { session = nil }
        return try await withCheckedThrowingContinuation { continuation in
            let web = ASWebAuthenticationSession(url: auth.url,
                callbackURLScheme: URL(string: auth.configuration.redirectURI)?.scheme) { url, error in
                if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
                    continuation.resume(throwing: CancellationError())
                } else if error != nil {
                    continuation.resume(throwing: AlipanFailure.authorization)
                } else if let url = url {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(throwing: AlipanFailure.authorization)
                }
            }
            web.presentationContextProvider = self
            // Keep provider cookies isolated from Safari and other accounts.
            web.prefersEphemeralWebBrowserSession = true
            session = web
            if !web.start() { continuation.resume(throwing: AlipanFailure.authorization) }
        }
    }
}

extension CameraUIModel {
    func loginAlipan(anchor: UIWindow) async -> Bool {
        guard !locked, settings.usesAlipan else { return false }
        checking = true
        error = ""
        defer { checking = false }
        do {
            let auth = try AlipanAuthorization()
            let login = AlipanLogin(anchor: anchor)
            let callback = try await login.authorize(auth)
            let client = AlipanClient()
            let token = try await client.exchange(auth, callback: callback)
            let identity = try await client.drive(token: token)
            let target: AlipanDestination
            if let previous = settings.alipan, previous.accountID == identity.accountID {
                target = previous
            } else {
                target = AlipanDestination(accountID: identity.accountID, accountName: identity.accountName,
                    driveID: identity.driveID, folderID: identity.rootID, folderName: "授权目录")
            }
            var candidate = settings
            candidate.alipan = target
            try candidate.validateDestination(pending: Spool.shared.sessions())
            try await client.check(target: target, token: token)
            // A wrong account, cancelled browser or failed request never replaces old credentials.
            try token.save(account: target.credentialAccount)
            settings = candidate
            settings.save()
            return true
        } catch is CancellationError {
            return false
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }
}

@MainActor
final class AlipanFolderViewController: UITableViewController {
    private let target: AlipanDestination
    private let token: AlipanToken
    private let onSelect: (AlipanDestination) -> Void
    private let client = AlipanClient()
    private var folders: [AlipanFolder] = []
    private var nextMarker = ""
    private var loadedMarkers = Set<String>()
    private var loaded = false
    private var loading = false
    private var failed = false
    private var task: Task<Void, Never>?

    init(target: AlipanDestination, token: AlipanToken, onSelect: @escaping (AlipanDestination) -> Void) {
        self.target = target; self.token = token; self.onSelect = onSelect
        super.init(style: .insetGrouped)
        title = target.folderName
    }
    required init?(coder: NSCoder) { fatalError("Use init(target:token:onSelect:)") }
    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.accessibilityIdentifier = "alipan-folders"
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "保存到此目录", style: .done, target: self, action: #selector(selectFolder))
        navigationItem.rightBarButtonItem?.accessibilityIdentifier = "alipan-select-folder"
        toolbarItems = [UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(close))]
        navigationController?.setToolbarHidden(false, animated: false)
        load()
    }
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isMovingFromParent || navigationController?.isBeingDismissed == true { task?.cancel() }
    }
    @objc private func close() { task?.cancel(); dismiss(animated: true) }
    @objc private func selectFolder() {
        guard loaded, !failed else { return }
        onSelect(target)
        dismiss(animated: true)
    }
    private func load() {
        guard !loading else { return }
        loading = true; failed = false
        navigationItem.rightBarButtonItem?.isEnabled = false
        tableView.reloadData()
        task = Task { [weak self] in
            guard let self = self else { return }
            do {
                guard !self.loadedMarkers.contains(self.nextMarker) else { throw AlipanFailure.response }
                let marker = self.nextMarker
                let page = try await self.client.folders(target: self.target, token: self.token, marker: marker)
                try Task.checkCancellation()
                self.loadedMarkers.insert(marker)
                self.folders.append(contentsOf: page.folders)
                self.nextMarker = page.nextMarker
                self.loaded = true
                self.tableView.backgroundView = nil
            } catch is CancellationError {
                self.loading = false; return
            } catch {
                self.failed = true
                let label = CameraFormController.label(error.localizedDescription, style: .caption1)
                label.textAlignment = .center
                self.tableView.backgroundView = label
            }
            self.loading = false
            self.navigationItem.rightBarButtonItem?.isEnabled = self.loaded && !self.failed
            self.tableView.reloadData()
        }
    }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        folders.count + ((loading || failed || !nextMarker.isEmpty || !loaded) ? 1 : 0)
    }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.textLabel?.font = .preferredFont(forTextStyle: .body)
        cell.textLabel?.adjustsFontForContentSizeCategory = true
        cell.textLabel?.numberOfLines = 0
        if indexPath.row < folders.count {
            cell.textLabel?.text = folders[indexPath.row].name
            cell.imageView?.image = UIImage(systemName: "folder")
            cell.accessoryType = .disclosureIndicator
        } else {
            cell.textLabel?.text = loading ? "正在读取目录…" : (failed ? "重试" : "加载更多目录")
        }
        return cell
    }
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard !loading else { return }
        guard indexPath.row < folders.count else { load(); return }
        let folder = folders[indexPath.row]
        var child = target
        child.folderID = folder.id; child.folderName = folder.name
        navigationController?.pushViewController(AlipanFolderViewController(target: child, token: token, onSelect: onSelect), animated: true)
    }
}
