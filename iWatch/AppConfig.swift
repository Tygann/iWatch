import Foundation

struct AppConfig {
    let traktClientId: String
    let traktClientSecret: String
    let traktRedirectURI: String

    var accountBackend: AccountBackend.Configuration? = nil

    static func load() -> AppConfig {
        // 1) Read from Info.plist (build settings or manual entries)
        let info = Bundle.main.infoDictionary ?? [:]
        func readInfo(_ key: String) -> String? {
            (info[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        }

        // 2) Fallback to Secrets.plist at app bundle root
        let secretsDict: [String: Any]? = {
            if let url = Bundle.main.url(forResource: "Secrets", withExtension: "plist"),
               let data = try? Data(contentsOf: url),
               let dict = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] {
                return dict
            }
            return nil
        }()
        func readSecret(_ key: String) -> String? {
            (secretsDict?[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
        }

        let traktId = readInfo("TRAKT_CLIENT_ID") ?? readSecret("TRAKT_CLIENT_ID") ?? ""
        let traktSecret = readInfo("TRAKT_CLIENT_SECRET") ?? readSecret("TRAKT_CLIENT_SECRET") ?? ""
        let configuredRedirect = readInfo("TRAKT_REDIRECT_URI")
            ?? readSecret("TRAKT_REDIRECT_URI")
            ?? TraktOAuthRedirect.httpsURI
        let traktRedirectURI = TraktOAuthRedirect.migratingLegacy(configuredRedirect)

        #if DEBUG
        if traktId.isEmpty { print("[AppConfig] WARNING: TRAKT_CLIENT_ID is missing.") }
        if traktRedirectURI.isEmpty { print("[AppConfig] WARNING: TRAKT_REDIRECT_URI is missing.") }
        #endif

        return AppConfig(
            traktClientId: traktId,
            traktClientSecret: traktSecret,
            traktRedirectURI: traktRedirectURI,
            accountBackend: AccountBackend.Configuration(
                url: readInfo("SUPABASE_URL") ?? readSecret("SUPABASE_URL"),
                publishableKey: readInfo("SUPABASE_PUBLISHABLE_KEY") ?? readSecret("SUPABASE_PUBLISHABLE_KEY")
            )
        )
    }
}

private extension String {
    var nonEmpty: String? { self.isEmpty ? nil : self }
}

enum TraktOAuthRedirect {
    static let httpsURI = "https://tylerkeegan.com/iwatch/oauth/trakt"

    static func migratingLegacy(_ uri: String) -> String {
        switch uri {
        case "com.tyler.iWatch://oauth/callback", "com.tyler.iwatch://oauth/callback": httpsURI
        default: uri
        }
    }
}
