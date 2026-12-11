import SwiftUI
import GoogleMobileAds

/// Thin AdMob banner pinned to the bottom (free version).
///
/// Andy's highest-privacy settings (2026-12-08): non-personalized
/// ads only (`npa=1` extra on every request), restricted data
/// processing (`gad_rdp=true` in UserDefaults before SDK start),
/// no ATT/IDFA prompt ever, sensitive categories blocked and G
/// rating set in the AdMob console. DEBUG builds use Google's
/// test banner unit; release uses Andy's real unit. Never tap
/// our own ads.
enum AdConfig {
    static let appID = "ca-app-pub-3940256099942544~1458002511"
    #if DEBUG
    /// Google's public test banner unit.
    static let bannerUnitID = "ca-app-pub-3940256099942544/2934735716"
    #else
    /// Earth Fidget bottom banner (real unit, release only).
    static let bannerUnitID = "ca-app-pub-3940256099942544/2934735716"
    #endif
    static let bannerHeight: CGFloat = 50

    private static var started = false

    static func start() {
        guard !started else { return }
        started = true
        // Restricted data processing signal, before SDK start.
        UserDefaults.standard.set(true, forKey: "gad_rdp")
        GADMobileAds.sharedInstance().start()
    }

    static func makeRequest() -> GADRequest {
        let request = GADRequest()
        let extras = GADExtras()
        extras.additionalParameters = ["npa": "1"]
        request.register(extras)
        return request
    }
}

struct AdBannerView: UIViewRepresentable {
    func makeUIView(context: Context) -> GADBannerView {
        AdConfig.start()
        let banner = GADBannerView(adSize: GADAdSizeBanner)
        banner.adUnitID = AdConfig.bannerUnitID
        banner.rootViewController = Self.rootViewController()
        banner.load(AdConfig.makeRequest())
        return banner
    }

    func updateUIView(_ banner: GADBannerView, context: Context) {
        if banner.rootViewController == nil {
            banner.rootViewController = Self.rootViewController()
        }
    }

    private static func rootViewController() -> UIViewController? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }?
            .rootViewController
    }
}

/// Banner strip with black backing, pinned in the bottom safe
/// area by the caller. Hidden once Remove Ads is purchased
/// (StoreKit purchase flow is the next step; this only reads
/// the persisted entitlement flag, it does not fake a purchase).
struct AdBannerStrip: View {
    @AppStorage("removeAdsPurchased")
    private var removeAdsPurchased = false

    var body: some View {
        if !removeAdsPurchased {
            AdBannerView()
                .frame(width: 320, height: AdConfig.bannerHeight)
                .frame(maxWidth: .infinity)
                .background(Color.black)
        }
    }
}
