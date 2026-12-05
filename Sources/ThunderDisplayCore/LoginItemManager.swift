import Foundation
import ServiceManagement

/// Manages macOS Launch-at-Login registration via `SMAppService.mainApp`.
@MainActor
public enum TDLoginItemManager {
    public static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    public static var statusDescription: String {
        switch SMAppService.mainApp.status {
        case .enabled: return "활성화됨"
        case .requiresApproval: return "시스템 설정에서 승인 필요"
        case .notRegistered: return "미등록"
        case .notFound: return ".app 번들로 실행 시 지원"
        @unknown default: return "알 수 없음"
        }
    }

    public static func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}
