import Foundation

/// Pay-as-you-go API providers report an account balance instead of rolling
/// windows, so their snapshots carry the balance as text, not a percentage.
enum BalanceQuota {
    struct Credential {
        let key: String
        let isExternal: Bool

        func markingSource(in snapshot: [String: Any]) -> [String: Any] {
            guard isExternal else { return snapshot }
            var snapshot = snapshot
            snapshot["uses_external_credentials"] = true
            return snapshot
        }
    }

    struct KeyLookup: Sendable {
        let storageKey: String
        let names: [String]
        var aliases: [String] = []
        var accepts: @Sendable (String) -> Bool = { _ in true }

        func resolve(
            store: ProviderKeyStore = .init(), environment: [String: String] = ProcessInfo.processInfo.environment,
            readsHermesEnvironment: Bool = GatewayConnectionStore.isLocalBackend,
            fileKey: () throws -> String? = { nil }
        ) throws -> Credential? {
            if let key = store.savedKey(storageKey), accepts(key) { return Credential(key: key, isExternal: false) }
            let config = readsHermesEnvironment ? try hermesEnvironment(environment) : nil
            if let config, let key = names.lazy.compactMap({ envValue($0, in: config) }).first(where: accepts) {
                return Credential(key: key, isExternal: false)
            }
            if let key = (names + aliases).lazy.compactMap({ nonemptyKey(environment[$0]) }).first(where: accepts) {
                return Credential(key: key, isExternal: true)
            }
            if let config, let key = aliases.lazy.compactMap({ envValue($0, in: config) }).first(where: accepts) {
                return Credential(key: key, isExternal: true)
            }
            if let key = try fileKey(), accepts(key) { return Credential(key: key, isExternal: true) }
            return nil
        }
    }

    private static func hermesEnvironment(_ environment: [String: String]) throws -> String? {
        let root =
            environment["HERMES_HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".hermes", isDirectory: true)
        do {
            return try String(contentsOf: root.appendingPathComponent(".env"), encoding: .utf8)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        } catch {
            throw BalanceQuotaError.unavailable("Hermes provider configuration could not be read.")
        }
    }

    private static func nonemptyKey(_ value: String?) -> String? {
        let key = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return key.isEmpty ? nil : key
    }

    static func openCodeAuthFiles(home: URL, dataHome: String?) -> [URL] {
        let data =
            dataHome.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? home.appendingPathComponent(".local/share", isDirectory: true)
        return [data, home.appendingPathComponent(".config", isDirectory: true)]
            .map { $0.appendingPathComponent("opencode/auth.json") }
    }

    static func externalFileKey(files: [(URL, [String])], fields: [String] = ["key"]) throws -> String? {
        var unreadable = false
        for (file, providers) in files {
            do {
                let contents = try Data(contentsOf: file)
                guard let entries = try JSONSerialization.jsonObject(with: contents) as? [String: Any] else {
                    unreadable = true
                    continue
                }
                let candidates = providers.isEmpty ? [entries] : providers.compactMap { entries[$0] as? [String: Any] }
                for candidate in candidates {
                    if let key = fields.lazy.compactMap({ nonemptyKey(candidate[$0] as? String) }).first { return key }
                }
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                continue
            } catch {
                unreadable = true
            }
        }
        if unreadable { throw BalanceQuotaError.unavailable("Local quota account data could not be read.") }
        return nil
    }

    static func envValue(_ name: String, in text: String) -> String? {
        for line in text.split(whereSeparator: \.isNewline) {
            var line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("export ") { line = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
            guard line.hasPrefix(name + "=") else { continue }
            let value = line.dropFirst(name.count + 1).trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            return value.isEmpty ? nil : value
        }
        return nil
    }

    static func money(_ amount: Double, currency: String = "USD") -> String {
        let symbol = currency == "USD" ? "$" : currency == "CNY" ? "¥" : "\(currency) "
        return "\(symbol)\(String(format: "%.2f", amount))"
    }

    static func fetch(_ url: URL, key: String, provider: String) async throws -> [String: Any] {
        switch await QuotaHTTP.getJSON(url: url, headers: ["Authorization": "Bearer \(key)"]) {
        case .success(let value): return value
        case .failure(.network): throw BalanceQuotaError.unavailable("\(provider) balance could not be reached.")
        case .failure(.status(let code)):
            throw BalanceQuotaError.unavailable(
                code == 401 || code == 403
                    ? "\(provider) authentication was rejected." : "\(provider) balance returned HTTP \(code).")
        case .failure(.invalidResponse):
            throw BalanceQuotaError.unavailable("\(provider) returned an invalid balance snapshot.")
        }
    }

    static func snapshot(provider: String, displayName: String, windows: [[String: Any]], detail: String, now: Date)
        -> [String: Any]
    {
        [
            "provider": provider, "display_name": displayName, "updated_at": QuotaJSON.iso8601String(from: now),
            "windows": windows, "safe_detail": detail,
        ]
    }

    static func requireWindows(_ snapshot: [String: Any], provider: String) throws -> [String: Any] {
        guard let windows = snapshot["windows"] as? [[String: Any]], !windows.isEmpty else {
            throw BalanceQuotaError.unavailable("No \(provider) balance was returned.")
        }
        return snapshot
    }
}

enum BalanceQuotaError: LocalizedError {
    case unavailable(String)
    var errorDescription: String? {
        switch self {
        case .unavailable(let message): message
        }
    }
}

/// DeepSeek API balance (`/user/balance`).
enum DeepSeekQuotaService {
    static let keyLookup = BalanceQuota.KeyLookup(storageKey: "deepseek", names: ["DEEPSEEK_API_KEY"])

    static func read() async throws -> [String: Any] {
        guard let credential = try keyLookup.resolve() else { return [:] }
        let object = try await BalanceQuota.fetch(
            URL(string: "https://api.deepseek.com/user/balance")!, key: credential.key, provider: "DeepSeek")
        return try credential.markingSource(in: BalanceQuota.requireWindows(normalize(object), provider: "DeepSeek"))
    }

    static func normalize(_ object: [String: Any], now: Date = .now) -> [String: Any] {
        let available = object["is_available"] as? Bool ?? true
        let infos = object["balance_infos"] as? [[String: Any]] ?? []
        let windows: [[String: Any]] = infos.prefix(2).compactMap { info in
            guard let currency = info["currency"] as? String, let total = QuotaJSON.number(info["total_balance"]) else {
                return nil
            }
            var row: [String: Any] = [
                "id": "balance-\(currency.lowercased())", "label": "Balance",
                "remaining_display": BalanceQuota.money(total, currency: currency),
            ]
            let toppedUp = QuotaJSON.number(info["topped_up_balance"]) ?? total
            let granted = QuotaJSON.number(info["granted_balance"]) ?? 0
            row["limit_display"] =
                granted > 0
                ? "\(BalanceQuota.money(toppedUp, currency: currency)) topped up · \(BalanceQuota.money(granted, currency: currency)) granted"
                : "Topped up"
            if currency == "USD" { row["amount"] = total }
            // An unavailable account cannot make calls, so surface it as exhausted.
            if !available { row["remaining_percent"] = 0 }
            return row
        }
        return BalanceQuota.snapshot(
            provider: "deepseek", displayName: "DeepSeek", windows: windows, detail: "Pay-as-you-go", now: now)
    }
}

/// Kimi (Moonshot open platform) balance (`/v1/users/me/balance`).
// ponytail: international platform only; Kimi Code plan keys and api.moonshot.cn accounts aren't read.
enum KimiQuotaService {
    static let keyLookup = BalanceQuota.KeyLookup(
        storageKey: "kimi", names: ["KIMI_API_KEY"], aliases: ["MOONSHOT_API_KEY"],
        accepts: { !$0.hasPrefix("sk-kimi-") })

    static func read() async throws -> [String: Any] {
        guard let credential = try keyLookup.resolve() else { return [:] }
        let object = try await BalanceQuota.fetch(
            URL(string: "https://api.moonshot.ai/v1/users/me/balance")!, key: credential.key, provider: "Kimi")
        return try credential.markingSource(in: BalanceQuota.requireWindows(normalize(object), provider: "Kimi"))
    }

    static func normalize(_ object: [String: Any], now: Date = .now) -> [String: Any] {
        let data = object["data"] as? [String: Any] ?? object
        var windows: [[String: Any]] = []
        if let available = QuotaJSON.number(data["available_balance"]) {
            var row: [String: Any] = [
                "id": "balance", "label": "Balance", "remaining_display": BalanceQuota.money(available),
                "amount": available,
            ]
            if let voucher = QuotaJSON.number(data["voucher_balance"]), voucher > 0 {
                row["limit_display"] = "incl. \(BalanceQuota.money(voucher)) voucher"
            }
            // Moonshot rejects calls once the available balance is not positive.
            if available <= 0 { row["remaining_percent"] = 0 }
            windows.append(row)
        }
        return BalanceQuota.snapshot(
            provider: "kimi", displayName: "Kimi", windows: windows, detail: "Pay-as-you-go", now: now)
    }
}

/// OpenRouter account credits (`/api/v1/credits`) plus the key's own spend
/// limit (`/api/v1/key`) when one is set.
enum OpenRouterQuotaService {
    static let keyLookup = BalanceQuota.KeyLookup(storageKey: "openrouter", names: ["OPENROUTER_API_KEY"])

    static func read() async throws -> [String: Any] {
        guard let credential = try keyLookup.resolve() else { return [:] }
        let credits = try? await BalanceQuota.fetch(
            URL(string: "https://openrouter.ai/api/v1/credits")!, key: credential.key, provider: "OpenRouter")
        let keyInfo = try await BalanceQuota.fetch(
            URL(string: "https://openrouter.ai/api/v1/key")!, key: credential.key, provider: "OpenRouter")
        let snapshot = try BalanceQuota.requireWindows(
            normalize(credits: credits, key: keyInfo), provider: "OpenRouter")
        return credential.markingSource(in: snapshot)
    }

    static func normalize(credits: [String: Any]?, key: [String: Any], now: Date = .now) -> [String: Any] {
        var windows: [[String: Any]] = []
        let creditData = credits?["data"] as? [String: Any]
        if let total = QuotaJSON.number(creditData?["total_credits"]),
            let used = QuotaJSON.number(creditData?["total_usage"])
        {
            let left = max(0, total - used)
            var row: [String: Any] = [
                "id": "credits", "label": "Credits", "remaining_display": BalanceQuota.money(left),
                "limit_display": "of \(BalanceQuota.money(total))", "amount": left,
            ]
            if total > 0 { row["remaining_percent"] = min(100, left / total * 100) }
            windows.append(row)
        }
        let keyData = key["data"] as? [String: Any] ?? key
        if let limit = QuotaJSON.number(keyData["limit"]), limit > 0 {
            let left =
                QuotaJSON.number(keyData["limit_remaining"])
                ?? max(0, limit - (QuotaJSON.number(keyData["usage"]) ?? 0))
            windows.append([
                "id": "key-limit", "label": "Key limit", "remaining_percent": max(0, min(100, left / limit * 100)),
                "limit_display": "\(BalanceQuota.money(left)) of \(BalanceQuota.money(limit))",
            ])
        } else if windows.isEmpty, let usage = QuotaJSON.number(keyData["usage"]) {
            windows.append([
                "id": "usage", "label": "Key usage", "remaining_display": "\(BalanceQuota.money(usage)) spent",
            ])
        }
        let detail = (keyData["is_free_tier"] as? Bool) == true ? "Free tier" : "Pay-as-you-go"
        return BalanceQuota.snapshot(
            provider: "openrouter", displayName: "OpenRouter", windows: windows, detail: detail, now: now)
    }
}
