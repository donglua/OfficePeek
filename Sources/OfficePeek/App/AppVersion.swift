import Foundation

/// 应用版本展示文案：以打包后的 Info.plist 为唯一来源，避免界面里出现手写版本号。
enum AppVersion {
    static var displayString: String {
        guard let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "dev"
        }
        return "v\(version)"
    }
}
