import SlidePilotCore
import Testing

@MainActor
struct TrialStartOffersTests {
    // PRO-03, PRO-04: each feature's start offer is due once per launch, independently.
    @Test func eachFeatureIsDueOnce() {
        let offers = TrialStartOffers()
        #expect(offers.isDue(.audienceOutput))
        #expect(offers.isDue(.remoteControl))
        offers.markShown(.audienceOutput)
        #expect(!offers.isDue(.audienceOutput))
        #expect(offers.isDue(.remoteControl))
        offers.markShown(.remoteControl)
        #expect(!offers.isDue(.remoteControl))
    }
}
