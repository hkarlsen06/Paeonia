import SwiftUI

extension PaeoniaBannerCenter: PaeoniaNoticeHost {
    func show(_ notice: PaeoniaNotice) {
        let timing: PaeoniaBannerTiming = notice.isUntilOnline ? .untilOnline : .standard
        switch notice.style {
        case .error: show(.error(message: notice.message, timing: timing))
        case .info: show(.info(message: notice.message, timing: timing))
        }
    }

    func showingNotices(over content: AnyView) -> AnyView {
        AnyView(content.paeoniaBanner(self))
    }
}
