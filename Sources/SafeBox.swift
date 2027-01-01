import CryptoKit
import LocalAuthentication
import Security
import SwiftUI
import AppKit

struct SafeEntry: Identifiable, Equatable {
    var url: URL
    var name: String
    var size: Int64
    var id: String { url.lastPathComponent }
}
enum SafeStore {
    struct KeyInfo: Codable {
        let wrapped: Data
        let peer: Data
        let marker: Data
    }
    struct Meta: Codable {
        let name: String
        let quarantine: Data?
    }
    static let label = Data("local.macsense.desktop.vault.1".utf8)
    static let cap = 128 * 1024 * 1024
    static func unlock(_ folder: URL, create: Bool) async throws -> SymmetricKey {
        guard !testing, SecureEnclave.isAvailable else { throw LabFailure("На этом Mac недоступен Secure Enclave.") }
        let auth = LAContext()
        auth.localizedReason = "Откройте личный сейф MacSense"
        defer { auth.invalidate() }
        guard
            try await auth.evaluatePolicy(
                .deviceOwnerAuthentication, localizedReason: "Доступ к зашифрованным копиям MacSense")
        else { throw LabFailure("Доступ не подтверждён.") }
        let fm = FileManager.default
        let control = folder.appendingPathComponent("control.json")
        let privateKey: SecureEnclave.P256.KeyAgreement.PrivateKey
        let peer: P256.KeyAgreement.PublicKey
        let existing: KeyInfo?
        if create {
            guard !fm.fileExists(atPath: control.path),
                let acl = SecAccessControlCreateWithFlags(
                    nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .userPresence], nil)
            else { throw LabFailure("Нельзя заменить существующий ключ.") }
            try fm.createDirectory(
                at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            guard (try fm.contentsOfDirectory(atPath: folder.path)).filter({ $0.hasSuffix(".msbox") }).isEmpty else {
                throw LabFailure("Найдены файлы от другого сейфа. Новая запись заблокирована.")
            }
            privateKey = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: acl, authenticationContext: auth)
            peer = P256.KeyAgreement.PrivateKey().publicKey
            existing = nil
        } else {
            let info = try JSONDecoder().decode(KeyInfo.self, from: Data(contentsOf: control))
            privateKey = try SecureEnclave.P256.KeyAgreement.PrivateKey(
                dataRepresentation: info.wrapped, authenticationContext: auth)
            peer = try P256.KeyAgreement.PublicKey(x963Representation: info.peer)
            existing = info
        }
        let secret = try privateKey.sharedSecretFromKeyAgreement(with: peer)
        let key = secret.hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: peer.x963Representation, sharedInfo: label, outputByteCount: 32)
        if let existing {
            let clear = try AES.GCM.open(AES.GCM.SealedBox(combined: existing.marker), using: key)
            guard clear == label else { throw LabFailure("Проверка ключа не пройдена.") }
        } else {
            guard let marker = try AES.GCM.seal(label, using: key).combined else {
                throw LabFailure("Не удалось создать сейф.")
            }
            let info = KeyInfo(wrapped: privateKey.dataRepresentation, peer: peer.x963Representation, marker: marker)
            try JSONEncoder().encode(info).write(to: control, options: .withoutOverwriting)
        }
        return key
    }
    static func store(_ source: URL, folder: URL, key: SymmetricKey) throws -> SafeEntry {
        guard let stamp = FileStamp(source), stamp.size <= cap, !source.path.hasPrefix(folder.path + "/") else {
            throw LabFailure("Выберите отдельный локальный файл до 128 МиБ.")
        }
        let url = folder.appendingPathComponent(UUID().uuidString + ".msbox")
        let details = try source.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties
        let quarantine = try details.map {
            try PropertyListSerialization.data(fromPropertyList: $0, format: .binary, options: 0)
        }
        let header = try JSONEncoder().encode(Meta(name: source.lastPathComponent, quarantine: quarantine))
        let data = try Data(contentsOf: source)
        guard FileStamp(source) == stamp, data.count == stamp.size,
            let name = try AES.GCM.seal(header, using: key, authenticating: Data(url.lastPathComponent.utf8)).combined,
            name.count <= 65536,
            let payload = try AES.GCM.seal(data, using: key, authenticating: name).combined
        else { throw LabFailure("Файл изменился или шифрование недоступно.") }
        let raw = withUnsafeBytes(of: UInt32(name.count).bigEndian) { Data($0) } + name + payload
        try raw.write(to: url, options: .withoutOverwriting)
        return SafeEntry(url: url, name: source.lastPathComponent, size: stamp.size)
    }
    static func read(_ url: URL, key: SymmetricKey, body: Bool) throws -> (SafeEntry, Data?, Data?) {
        let failure = LabFailure("Копия повреждена или не относится к этому сейфу.")
        guard let stamp = FileStamp(url), stamp.size <= cap + 65600 else { throw failure }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        guard let prefix = try input.read(upToCount: 4), prefix.count == 4 else { throw failure }
        let length = prefix.reduce(0) { $0 * 256 + Int($1) }
        guard length >= 28, length <= 65536, stamp.size >= length + 32, let header = try input.read(upToCount: length),
            header.count == length
        else { throw failure }
        let meta = try AES.GCM.open(
            AES.GCM.SealedBox(combined: header), using: key, authenticating: Data(url.lastPathComponent.utf8))
        let details = try JSONDecoder().decode(Meta.self, from: meta)
        guard Unpack.components(details.name) == [details.name] else { throw failure }
        let entry = SafeEntry(url: url, name: details.name, size: stamp.size - Int64(length) - 32)
        guard body else { return (entry, nil, nil) }
        guard let encrypted = try input.readToEnd() else { throw failure }
        let clear = try AES.GCM.open(AES.GCM.SealedBox(combined: encrypted), using: key, authenticating: header)
        return (entry, clear, details.quarantine)
    }
    static func export(_ row: SafeEntry, folder: URL, key: SymmetricKey) throws -> JobOutput {
        let (entry, data, quarantine) = try read(row.url, key: key, body: true)
        guard entry == row, let data else { throw LabFailure("Обновите список.") }
        return try WorkFolder.write(in: folder, title: "Из сейфа") { out in
            let url = out.appendingPathComponent(row.name)
            try data.write(to: url, options: .withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            if let quarantine {
                try (url as NSURL).setResourceValue(
                    PropertyListSerialization.propertyList(from: quarantine, format: nil),
                    forKey: .quarantinePropertiesKey)
            }
            return "Сохранена незашифрованная копия."
        }
    }
}
@MainActor final class SafeBox: ObservableObject {
    @Published private(set) var unlocked = false
    @Published private(set) var busy = false
    @Published var entries = [SafeEntry]()
    @Published var message = ""
    @Published var result: URL?
    private var master: SymmetricKey?
    private var timer: Task<Void, Never>?
    private var generation = 0
    var folder: URL {
        let root =
            testing
            ? URL(fileURLWithPath: ProcessInfo.processInfo.environment["MS_QA"] ?? NSTemporaryDirectory())
            : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return root.appendingPathComponent("MacSense/Vault", isDirectory: true)
    }
    var exists: Bool { FileManager.default.fileExists(atPath: folder.appendingPathComponent("control.json").path) }
    func lock() {
        generation += 1; timer?.cancel(); timer = nil; master = nil; unlocked = false; entries = []; result = nil;
        message = ""
    }
    func resetClock() {
        timer?.cancel()
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(120)) } catch { return }
            self?.lock()
        }
    }
    func unlock() {
        guard !testing, !busy, !unlocked else { return }
        message = ""; busy = true
        let ticket = generation, dir = folder, create = !exists
        Task {
            defer { busy = false }
            do {
                let (key, list, missing) = try await Task.detached(priority: .userInitiated) {
                    let key = try await SafeStore.unlock(dir, create: create)
                    let urls = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
                        .filter { $0.pathExtension == "msbox" }
                    let rows = urls.compactMap { try? SafeStore.read($0, key: key, body: false).0 }.sorted {
                        $0.name.localizedStandardCompare($1.name) == .orderedAscending
                    }
                    return (key, rows, urls.count - rows.count)
                }.value
                guard ticket == generation else { return }
                master = key; entries = list; unlocked = true
                if missing > 0 { message = "Нечитаемых записей • \(missing). Они оставлены на месте." }
                resetClock()
            } catch { if ticket == generation { message = "Не удалось открыть сейф. " + error.localizedDescription } }
        }
    }
    func choose(_ row: SafeEntry? = nil) {
        guard let key = master, !busy, !testing else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = row != nil; panel.canChooseFiles = row == nil;
        panel.canCreateDirectories = row != nil
        panel.prompt = row == nil ? "Зашифровать копию" : "Сохранить без шифрования"
        let ticket = generation, dir = folder
        guard panel.runModal() == .OK, let url = panel.url, ticket == generation else { return }
        message = ""; result = nil; busy = true; resetClock()
        Task {
            defer { busy = false }
            do {
                if let row {
                    let out = try await Task.detached(priority: .userInitiated) {
                        try SafeStore.export(row, folder: url, key: key)
                    }.value
                    guard ticket == generation else { return }
                    result = out.url; message = out.message
                } else {
                    let created = try await Task.detached(priority: .userInitiated) {
                        try SafeStore.store(url, folder: dir, key: key)
                    }.value
                    guard ticket == generation else { return }
                    entries.insert(created, at: 0); message = "Копия зашифрована. Оригинал остался на месте."
                }
                resetClock()
            } catch { if ticket == generation { message = error.localizedDescription } }
        }
    }
    func remove(_ entry: SafeEntry) {
        guard !testing, unlocked, !busy, entries.contains(entry),
            entry.url.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path
        else { return }
        do {
            try FileManager.default.trashItem(at: entry.url, resultingItemURL: nil);
            entries.removeAll { $0.id == entry.id }; message = "Зашифрованная копия в Корзине."
        } catch { message = error.localizedDescription }
    }
}
struct SafePanel: View {
    @ObservedObject var box: SafeBox
    @State private var removal: SafeEntry?
    var body: some View {
        Paper("Личный сейф", "lock.shield") {
            HStack(spacing: 18) {
                Image(systemName: box.unlocked ? "lock.open.fill" : "touchid").font(.system(size: 44)).foregroundStyle(
                    Color.accentMS
                ).frame(width: 82, height: 82).background(Color.accentMS.opacity(0.08), in: .rect(cornerRadius: 20))
                VStack(alignment: .leading, spacing: 4) {
                    Text(box.unlocked ? "Сейф открыт" : "Touch ID или пароль Mac").font(.headline)
                    Hint(
                        "Содержимое и имена файлов зашифрованы. Сейф привязан к этому Mac. Он закроется через две минуты без операций, при выходе из раздела или переходе в сон."
                    )
                }
                Spacer()
                if box.busy {
                    ProgressView().controlSize(.small)
                } else if box.unlocked {
                    Act("Закрыть", "lock") { box.lock() }
                } else {
                    Act(box.exists ? "Открыть" : "Создать", "touchid", true) { box.unlock() }.disabled(
                        !SecureEnclave.isAvailable)
                }
            }
            if !SecureEnclave.isAvailable { Hint("Для работы сейфа нужен Mac с Secure Enclave.") }
            Hint(
                "Храните отдельную резервную копию. После сброса Mac или утраты ключа восстановление невозможно. При добавлении создаём копию, исходный файл остаётся доступен как раньше."
            )
            if box.unlocked {
                Act("Добавить файл", "plus", true) { box.choose() }.disabled(box.busy)
                Hint("Обычные локальные файлы до 128 МиБ. При выгрузке создаётся открытая копия в выбранной папке.")
                ForEach(box.entries) { row in
                    HStack {
                        Image(systemName: "lock.doc"); Text(row.name).lineLimit(1).truncationMode(.middle); Spacer()
                        Text(bytes(row.size)); Button("Выгрузить") { box.choose(row) }
                        Button {
                            removal = row
                        } label: {
                            Image(systemName: "trash")
                        }.help("Убрать зашифрованную копию")
                    }.disabled(box.busy)
                }
            }
            if !box.message.isEmpty { Hint(box.message) }
            if let result = box.result { Button("Показать в Finder") { NSWorkspace.shared.open(result) } }
        }.onDisappear { box.lock() }.onChange(of: box.unlocked) { if !box.unlocked { removal = nil } }
            .alert(
                "Перенести зашифрованную копию в Корзину?",
                isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }), presenting: removal
            ) { entry in
                Button("Отмена", role: .cancel) {}
                Button("В Корзину", role: .destructive) { box.remove(entry) }
            } message: { entry in
                Text(entry.name)
            }
    }
}
