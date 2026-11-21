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
        RightNowHomeWidget()
        DaysTogetherLockScreenWidget()
        NextCountdownLockScreenWidget()
        TheirTimeLockScreenWidget()
        DistanceLockScreenWidget()
        StreakLockScreenWidget()
        DailyQuestionLockScreenWidget()
        YourMoveLockScreenWidget()
        TheirBatteryLockScreenWidget()
        TheirWeatherLockScreenWidget()
        GameLiveActivityWidget()
        PartnerCallControl()
        PartnerVideoCallControl()
#if DEBUG
        CallButtonTestWidget()
#endif
    }
}
