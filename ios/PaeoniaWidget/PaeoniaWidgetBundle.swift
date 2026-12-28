import WidgetKit
import SwiftUI

@main
struct PaeoniaWidgetBundle: WidgetBundle {
    var body: some Widget {
        PaeoniaWidget()
        DaysTogetherHomeWidget()
        CountdownHomeWidget()
        FlowerHomeWidget()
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
        CameraControl()
#if DEBUG
        CallButtonTestWidget()
#endif
    }
}
