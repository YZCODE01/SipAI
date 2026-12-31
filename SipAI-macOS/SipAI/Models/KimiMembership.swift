import Foundation

/// The membership a Kimi Code login is on, in kimi's own words.
///
/// `GET /api/v1/oauth/userinfo` on kimi's local server answers
/// `{"code":0,"data":{"kind":"ok","userInfo":{…}}}` — kimi's parse of the
/// account behind the login. Its `userLevelName` is the membership's
/// name, the one kimi's own web UI shows beside the account; Moonshot
/// names its plans (and reshuffles them), so the name is shown as kimi
/// gives it and never mapped to anything of SipAI's.
///
/// Two fields are read: that name, and `email` — the account's label where
/// the user gave it none (`AgentAccounts.label`), kept in memory and never
/// written anywhere. The same object also carries the account's nickname
/// and phone number, which are not read.
enum KimiMembership {
    nonisolated static func levelName(userInfoBody body: Data) -> String? {
        field("userLevelName", userInfoBody: body)
    }

    /// The e-mail kimi's schema reports for the account (optional there).
    nonisolated static func email(userInfoBody body: Data) -> String? {
        guard let email = field("email", userInfoBody: body), email.contains("@") else { return nil }
        return email
    }

    nonisolated private static func field(_ name: String, userInfoBody body: Data) -> String? {
        guard let root = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              (root["code"] as? NSNumber)?.intValue == 0,
              let data = root["data"] as? [String: Any],
              (data["kind"] as? String) == "ok",
              let info = data["userInfo"] as? [String: Any],
              let value = (info[name] as? String)?
                  .trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty
        else { return nil }
        return value
    }
}
