import WidgetKit
import SwiftUI

@main
struct PaeoniaWidgetBundle: WidgetBundle {
    var body: some Widget {
        PaeoniaWidget()
        PaeoniaPhotoWidget()
        DaysTogetherHomeWidget()
        CountdownHomeWidget()
        StreakHomeWidget()
        DailyQuestionHomeWidget()
        DaysTogetherLockScreenWidget()
        NextCountdownLockScreenWidget()
        TheirTimeLockScreenWidget()
        DistanceLockScreenWidget()
        StreakLockScreenWidget()
        DailyQuestionLockScreenWidget()
        YourMoveLockScreenWidget()
        GameLiveActivityWidget()
    }
}
