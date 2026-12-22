import CryptoKit
import Foundation

@main
struct ForkDistributionRegressionTests {
    static func main() {
        let primaryKey = UpdateEnvironment.primaryFeedURLKey
        let fallbackKey = UpdateEnvironment.fallbackFeedURLKey
        let publicKey = UpdateEnvironment.publicKeyKey
        let forkFeed = "https://github.com/kains2866/miuz/releases/latest/download/appcast.xml"
        let fallbackFeed = "https://github.com/kains2866/miuz/releases/download/feed/appcast.xml"
        let signingKey = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        let configured = [primaryKey: forkFeed, fallbackKey: fallbackFeed, publicKey: signingKey]
        var failures = 0

        func expect(_ condition: Bool, _ message: String) {
            guard !condition else { return }
            failures += 1
            print("FAIL: \(message)")
        }

        func resolve(_ info: [String: String]) -> UpdateEnvironment? {
            try? UpdateEnvironment.resolve(info: info)
        }

        expect(resolve(configured)?.primaryFeedURL.absoluteString == forkFeed, "Accept a configured fork feed")
        expect(resolve([primaryKey: forkFeed, publicKey: signingKey]) != nil, "Allow a single fork feed")
        expect(resolve([publicKey: signingKey]) == nil, "Require a configured feed")
        expect(resolve([primaryKey: forkFeed]) == nil, "Require a signing key")
        expect(resolve([primaryKey: forkFeed, publicKey: "not-an-ed25519-key"]) == nil, "Reject malformed signing keys")
        expect(resolve([primaryKey: forkFeed, publicKey: Data([0]).base64EncodedString()]) == nil, "Reject a decoded key with the wrong length")

        let distribution = "https://github.com/kains2866/miuz-releases/releases"
        let distributionFeed = "\(distribution)/latest/download/appcast.xml"
        let distributionEnvironment = resolve([primaryKey: distributionFeed, publicKey: signingKey])
        expect(distributionEnvironment?.primaryFeedURL.absoluteString == distributionFeed, "Accept the miuz distribution feed")
        expect(distributionEnvironment?.releasesURL.absoluteString == distribution, "Manual downloads use the configured distribution repository")
        expect(resolve([primaryKey: distributionFeed, fallbackKey: fallbackFeed, publicKey: signingKey]) == nil, "Keep fallback in the same distribution repository")
        expect(resolve([primaryKey: "\(distribution)/download/test/appcast.xml", publicKey: signingKey]) == nil, "Keep the test tag out of production feeds")
        for (asset, version, isDelta, accepted) in [
            ("\(distribution)/download/v2.6.2/miuz-2.6.2-macOS-arm64.zip", "2.6.2", false, true),
            ("\(distribution)/download/v2.6.2/miuz-2.6.2-macOS-arm64.zip", "2.6.2", true, false),
            ("\(distribution)/download/v2.6.1/miuz-2.6.1-macOS-arm64.zip", "2.6.2", false, false),
            ("\(distribution)/download/v2.6.2/miuz-2.6.2-macOS-arm64.dmg", "2.6.2", false, false),
            ("\(distribution)/latest/download/miuz-2.6.2-macOS-arm64.zip", "2.6.2", false, false),
            ("\(distribution)/download/v2.6.2/miuz-2.6.2-macOS-arm64.zip?redirect=elsewhere", "2.6.2", false, false),
            ("https://github.com/kains2866/miuz/releases/download/v2.6.2/miuz-2.6.2-macOS-arm64.zip", "2.6.2", false, false),
        ] {
            expect(distributionEnvironment?.acceptsUpdateAsset(URL(string: asset), version: version, isDelta: isDelta) == accepted,
                   "Enforce the configured repository, release tag and archive name for \(asset)")
        }

        let testFeed = "https://github.com/kains2866/miuz/releases/download/test/appcast.xml"
        var testConfiguration = [
            UpdateEnvironment.releaseChannelKey: "test",
            UpdateEnvironment.testPrimaryFeedURLKey: testFeed,
            UpdateEnvironment.testPublicKeyKey: signingKey,
            UpdateEnvironment.bundleIdentifierKey: "com.kains.miuz.test",
            UpdateEnvironment.displayNameKey: "miuz Test",
            primaryKey: testFeed,
            publicKey: signingKey,
        ]
        expect(resolve(testConfiguration)?.releaseChannel == .test, "Allow a signed test feed before production is configured")
        testConfiguration[UpdateEnvironment.productionPublicKeyKey] = ""
        expect(resolve(testConfiguration)?.publicKey == signingKey, "Allow an empty production key in a test build")
        var loopbackConfiguration = testConfiguration
        let loopbackFeed = "http://127.0.0.1:31415/test/appcast.xml"
        loopbackConfiguration[primaryKey] = loopbackFeed
        loopbackConfiguration[UpdateEnvironment.testPrimaryFeedURLKey] = loopbackFeed
        #if DEBUG
        let loopbackEnvironment = resolve(loopbackConfiguration)
        expect(loopbackEnvironment?.primaryFeedURL.absoluteString == loopbackFeed, "Allow loopback only for an isolated Debug test build")
        let loopbackZIP = URL(string: "http://127.0.0.1:31415/test/miuz-2.6.2-macOS-arm64.zip")
        expect(loopbackEnvironment?.acceptsUpdateAsset(loopbackZIP, version: "2.6.2", isDelta: false) == true, "Allow the matching loopback archive")
        expect(loopbackEnvironment?.acceptsUpdateAsset(loopbackZIP, version: "2.6.3", isDelta: false) == false, "Reject a mismatched loopback archive")
        #else
        expect(resolve(loopbackConfiguration) == nil, "Reject loopback even in the test channel of a Release build")
        #endif
        loopbackConfiguration[UpdateEnvironment.releaseChannelKey] = "production"
        expect(resolve(loopbackConfiguration) == nil, "Reject loopback in the production channel")

        testConfiguration[UpdateEnvironment.productionPublicKeyKey] = signingKey
        expect(resolve(testConfiguration) == nil, "Reject reuse when a production signing key exists")

        expect(ForkProjectLinks.issues.absoluteString == "https://github.com/kains2866/miuz/issues", "Feedback opens the forum without diagnostic parameters")
        expect(ForkProjectLinks.releases.absoluteString == "https://github.com/kains2866/miuz/releases", "Manual updates can open fork Releases")
        let forkPackage = URL(string: "https://github.com/kains2866/miuz/releases/download/v2.5.1/miuz.dmg")
        let forkDelta = URL(string: "https://github.com/kains2866/miuz/releases/download/v2.5.1/miuz.delta")
        let upstreamPackage = URL(string: "https://github.com/kmgcc/Muci/releases/download/v2.5.1/Muci.dmg")
        let legacyEnvironment = resolve(configured)
        expect(legacyEnvironment?.acceptsUpdateAsset(forkPackage, version: "2.5.1", isDelta: false) == true, "Accept a full fork update package")
        expect(legacyEnvironment?.acceptsUpdateAsset(forkDelta, version: "2.5.1", isDelta: true) == false, "Reject a selected fork delta with an unchecked full fallback")
        expect(legacyEnvironment?.acceptsUpdateAsset(upstreamPackage, version: "2.5.1", isDelta: false) == false, "Reject a full upstream update package")
        expect(legacyEnvironment?.acceptsUpdateAsset(nil, version: "2.5.1", isDelta: false) == false, "Require an update package")
        for foreignFeed in [
            "https://player.kmgccc.cn/api/v1/updates/muci/appcast.xml",
            "https://kmgcc.github.io/Muci/appcast.xml",
            "https://github.com/kmgcc/Muci/releases/latest/download/appcast.xml",
            "https://github.com/kains2866/miuz/../Other/releases/latest/download/appcast.xml",
            "\(forkFeed)?redirect=elsewhere",
            "https://github.com:444/kains2866/miuz/releases/latest/download/appcast.xml",
        ] {
            var primary = configured
            primary[primaryKey] = foreignFeed
            expect(resolve(primary) == nil, "Reject foreign or malformed primary feed \(foreignFeed)")

            var fallback = configured
            fallback[fallbackKey] = foreignFeed
            expect(resolve(fallback) == nil, "Reject foreign or malformed fallback \(foreignFeed)")
        }

        let suite = "ForkDistributionRegressionTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        expect(!CrashReportPreferences.automaticUploadEnabled(defaults: defaults), "A fresh install cannot upload crashes")
        defaults.set(true, forKey: CrashReportPreferences.automaticUploadKey)
        expect(!CrashReportPreferences.automaticUploadEnabled(defaults: defaults), "An existing opt-in cannot upload crashes")
        expect(defaults.bool(forKey: CrashReportPreferences.automaticUploadKey), "The stored opt-in is preserved")

        guard failures == 0 else { exit(EXIT_FAILURE) }
        print("Fork distribution regression checks passed")
    }
}
