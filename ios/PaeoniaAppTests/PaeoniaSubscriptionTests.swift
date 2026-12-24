import Foundation
import Testing
@testable import PaeoniaApp

@Suite("Paeonia subscription products")
struct PaeoniaSubscriptionTests {
    @Test func configuredTrialIsShownOnlyWhenStoreKitSaysTheAccountIsEligible() {
        let configuredTrial = PaeoniaFreeTrial(value: 14, unit: .day)

        #expect(
            PaeoniaStoreKitOfferEligibility.freeTrial(
                configuredOffer: configuredTrial,
                isEligible: false
            ) == nil
        )
        #expect(
            PaeoniaStoreKitOfferEligibility.freeTrial(
                configuredOffer: configuredTrial,
                isEligible: true
            ) == configuredTrial
        )
    }
}

@MainActor
@Suite("Paywall presentation")
struct PaywallPresentationTests {
    @Test func yearlySavingsRoundDownAndSkipSmallSavings() {
        // 12 x 49 = 588, and 399 is 32.1 % less.
        #expect(PaywallPlanOption.savingsPercent(monthly: 49, yearly: 399) == 32)
        // 12 x 10 = 120, and 115 is only 4.2 % less.
        #expect(PaywallPlanOption.savingsPercent(monthly: 10, yearly: 115) == nil)
        #expect(PaywallPlanOption.savingsPercent(monthly: 49, yearly: 600) == nil)
        #expect(PaywallPlanOption.savingsPercent(monthly: nil, yearly: 399) == nil)
        #expect(PaywallPlanOption.savingsPercent(monthly: 0, yearly: 399) == nil)
    }

    /// Without a trial, the terms by the button were only the price, with nothing about renewing.
    @Test(arguments: [
        (.yearly, nil),
        (.yearly, PaeoniaFreeTrial(value: 14, unit: .day)),
        (.monthly, PaeoniaFreeTrial(value: 14, unit: .day)),
    ] as [(PaeoniaBillingPeriod, PaeoniaFreeTrial?)])
    func termsByTheButtonSayThatThePlanRenews(period: PaeoniaBillingPeriod, trial: PaeoniaFreeTrial?) throws {
        let price = PaywallPrice(amount: 249, format: .currency(code: "NOK"))
        let terms = try #require(
            PaywallPresentation(
                billingPeriod: period,
                product: nil,
                freeTrial: trial,
                isPurchasing: false,
                isLoading: false,
                price: price
            ).billingDisclosure
        )
        let pricePerPeriod = "\(price.text) \(String(localized: period.perPeriodLabel))"

        #expect(terms.contains(pricePerPeriod))
        // The words after the price say that it goes on until the person cancels.
        #expect(!terms.hasSuffix(pricePerPeriod))
        // A trial is named when the plan has one, and never when it has none.
        #expect(terms.hasPrefix(pricePerPeriod) == (trial == nil))
        if let trial {
            #expect(terms.contains(trial.localizedDurationText))
        }
    }
}
