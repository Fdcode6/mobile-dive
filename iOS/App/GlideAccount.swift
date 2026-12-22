// Adapted for Dive Browser from JuanQuenga/skydive-ios (Apache-2.0). See NOTICE.
import Foundation
import Security
import Observation

struct GlideError: LocalizedError {
    let message: String
    /// The owner's sign-in needs attention, as opposed to the connection.
    var account = false
    init(_ message: String) { self.message = message }
    static func account(_ message: String) -> Self {
        var error = Self(message)
        error.account = true
        return error
    }
    var errorDescription: String? { message }
}

struct GlideSession: Codable {
    let access: String
    let refresh: String?
    let accountID: String?
    let expires: Date?
}

struct SessionVault {
    private var query: [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrService as String:(Bundle.main.bundleIdentifier ?? "Glide") + ".chatgpt",
         kSecAttrAccount as String:"session"]
    }
    func read() -> GlideSession? {
        var q = query
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary,&item) == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(GlideSession.self,from:data)
    }
    func write(_ session:GlideSession) throws {
        let attributes:[String:Any] = [kSecValueData as String:try JSONEncoder().encode(session),
            kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(query as CFDictionary,attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes){ _,v in v } as CFDictionary,nil)
        }
        guard status == errSecSuccess else { throw GlideError.account("Unlock your phone to save your sign-in.") }
    }
    func clear() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw GlideError.account("Couldn’t remove the saved sign-in. Unlock your iPhone and try again.")
        }
    }
}

@MainActor @Observable final class GlideAccount {
    private let issuer = "https://auth.openai.com"
    private let client = "app_EMoamEEZ73f0CkXaXp7hrann"
    private let http = URLSession(configuration: .ephemeral)
    private let vault = SessionVault()
    private var session = SessionVault().read()
    private(set) var lastInstructions:PilotInstructions?
    func restoreIfNeeded() {
        if session == nil && !busy { session = vault.read() }
    }
    private(set) var busy = false
    var signedIn: Bool { session != nil }

    private func post(_ path: String, _ values: [String:String], form: Bool = false) async throws -> [String:Any]? {
        var request = URLRequest(url: URL(string: issuer + path)!, timeoutInterval: 18)
        request.httpMethod = "POST"
        if form {
            var parts = URLComponents()
            parts.queryItems = values.map { URLQueryItem(name:$0.key,value:$0.value) }
            request.httpBody = parts.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B").data(using:.utf8)
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField:"Content-Type")
        } else {
            request.httpBody = try JSONEncoder().encode(values)
            request.setValue("application/json", forHTTPHeaderField:"Content-Type")
        }
        let (data,response) = try await http.data(for:request)
        try Task.checkCancellation()
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if path.hasSuffix("deviceauth/token"), [403,404].contains(status) { return nil }
        if values["grant_type"] == "refresh_token", [400,401].contains(status) {
            try logout()
            throw GlideError.account("Your sign-in expired. Connect ChatGPT again.")
        }
        guard status == 200, let json = try JSONSerialization.jsonObject(with:data) as? [String:Any] else {
            throw GlideError.account("Sign-in failed (HTTP \(status)). Try signing in again.")
        }
        return json
    }

    private(set) var browserURL: URL?
    func browserLogin() async throws {
        guard !busy else { return }
        busy = true
        defer { busy = false; browserURL = nil }
        let session = try BrowserLogin()
        let grant = try await session.wait { [weak self] in
            guard let self else { return }
            self.browserURL = session.authorizeURL(client:self.client)
        }
        browserURL = nil
        try await exchange(grant,verifier:session.verifier,redirect:BrowserLogin.redirect)
    }

    /// The owner's own OpenRouter account, for calls with Claude.
    func routerLogin() async throws {
        guard !busy else { return }
        busy = true
        defer { busy = false; browserURL = nil }
        let session = try BrowserLogin(.openRouter)
        let code = try await session.wait { [weak self] in
            self?.browserURL = RouterLogin.address(callback:session.callback,verifier:session.verifier)
        }
        browserURL = nil
        try RouterVault.write(try await RouterLogin.key(code:code,verifier:session.verifier))
    }

    private func exchange(_ auth:String, verifier:String, redirect:String) async throws {
        guard let result = try await post("/oauth/token", ["grant_type":"authorization_code","code":auth,
                    "redirect_uri":redirect,"client_id":client,"code_verifier":verifier],form:true),
                  let access = result["access_token"] as? String, !access.isEmpty else {
                throw GlideError.account("OpenAI did not complete sign-in.")
            }
            var accountID: String?
            if let token = result["id_token"] as? String {
                let parts = token.split(separator:".")
                if parts.count == 3 {
                    var payload = parts[1].replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/")
                    while payload.count % 4 != 0 { payload += "=" }
                    if let bytes = Data(base64Encoded:payload),
                       let fields = try? JSONSerialization.jsonObject(with:bytes) as? [String:Any] {
                        accountID = (fields["https://api.openai.com/auth"] as? [String:Any])?["chatgpt_account_id"] as? String
                    }
                }
            }
            try save(result,access:access,accountID:accountID,previous:nil)
    }
    private func save(_ result:[String:Any],access:String,accountID:String?,previous:GlideSession?) throws {
        let saved = GlideSession(access:access,refresh:result["refresh_token"] as? String ?? previous?.refresh,
            accountID:accountID,expires:(result["expires_in"] as? Double).map { Date().addingTimeInterval($0) })
        try vault.write(saved)
        session = saved
    }
    func logout() throws {
        lastInstructions=nil
        try vault.clear()
        session = nil
    }
    private func renew(_ old: GlideSession) async throws {
        guard let refresh = old.refresh, !refresh.isEmpty else {
            try logout()
            throw GlideError.account("Your sign-in expired. Connect ChatGPT again.")
        }
        guard let result = try await post("/oauth/token",["grant_type":"refresh_token","client_id":client,"refresh_token":refresh]),
              let access = result["access_token"] as? String, !access.isEmpty,
              self.session?.access == old.access else { throw GlideError.account("Couldn’t renew your sign-in. Try again.") }
        try save(result,access:access,accountID:old.accountID,previous:old)
    }
    func answer(_ sdp: String, width: Int, height: Int, folds: Bool = false, earlier: String? = nil) async throws -> String {
        if let current = session, let expiry = current.expires, expiry.timeIntervalSinceNow < 90 {
            try await renew(current)
        }
        guard let current = session else { throw GlideError.account("Sign in first.") }
        var request = URLRequest(url:URL(string:"https://chatgpt.com/realtime/sd")!, timeoutInterval:24)
        request.httpMethod = "POST"
        request.setValue("Bearer " + current.access, forHTTPHeaderField:"Authorization")
        request.setValue(current.accountID, forHTTPHeaderField:"ChatGPT-Account-Id")
        request.setValue("application/json", forHTTPHeaderField:"Content-Type")
        request.setValue("MobileDive/1.0 (iOS) SkydiveEvents/1",forHTTPHeaderField:"User-Agent")
        request.setValue("mobiledive",forHTTPHeaderField:"originator")
        // Freefall's macOS command vocabulary maps mouse motion to touch coordinates.
        let computer: [String:Any] = ["platform":"macos","reasoning_effort":"low","command_extensions":["hangup"],
            "drawing":["supported":["ink","annotations.clear"]],"previews":["label_text"],
            "timing":["sleep_mode":"relative","client_monotonic":true,"client_action_freshness":true]]
        let instructions = PilotInstructions(width:width,height:height,folds:folds,earlier:earlier,aloud:SpeechChoice.aloud)
        let session: [String:Any] = ["type":"skydive","computer":computer,"context":instructions.text]
        let body: [String:Any] = ["session":session,"transport":["type":"webrtc","dcid":0,"sdp":sdp]]
        request.httpBody = try JSONSerialization.data(withJSONObject:body)
        lastInstructions=instructions
        var (data,response) = try await http.data(for:request)
        try Task.checkCancellation()
        if (response as? HTTPURLResponse)?.statusCode == 401 {
            try await renew(current)
            guard let renewed = self.session else { throw GlideError.account("Sign in again.") }
            request.setValue("Bearer " + renewed.access,forHTTPHeaderField:"Authorization")
            (data,response) = try await http.data(for:request)
            try Task.checkCancellation()
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 || status == 201,
              let json = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
              let transport = json["transport"] as? [String:Any], let answer = transport["sdp"] as? String, !answer.isEmpty else {
            throw FlightFault.declined(status,data)
        }
        return answer
    }
}
