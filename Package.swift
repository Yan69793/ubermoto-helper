// swift-tools-version:5.9
// Pacote só para rodar os testes de Core fora do Xcode (workflow core.yml, runner macOS comum).
// O app continua sendo gerado pelo project.yml (XcodeGen). Este arquivo não entra no build do iPhone.
import PackageDescription

let package = Package(
    name: "UberMotoCore",
    platforms: [.macOS(.v13), .iOS(.v17)],
    products: [
        .library(name: "UberMotoCore", targets: ["UberMotoCore"]),
    ],
    targets: [
        .target(
            name: "UberMotoCore",
            path: "UberMotoHelper/Core"
        ),
        // Só os testes que dependem apenas de Core. RiskZonesTests usa o JSON do bundle do app e
        // OfferRecordTests usa SwiftData: os dois ficam só no XCTest do simulador (ios.yml).
        .testTarget(
            name: "UberMotoCoreTests",
            dependencies: ["UberMotoCore"],
            path: "UberMotoHelperTests",
            sources: [
                "OfferParserTests.swift",
                "RecentOffersTests.swift",
                "OfferCalculatorTests.swift",
                "ReturnTripTests.swift",
                "CaptureMetricsTests.swift",
                "OfferConsensusTests.swift",
                "DropTrackerTests.swift",
                "TripParserTests.swift",
                "WazeLinkTests.swift",
                "CaptureFailureTests.swift",
                "ShiftStatsTests.swift",
                "NavigationParserTests.swift",
                "DestinationQueueTests.swift",
                "ChainedRideTests.swift",
                "RideTimingTests.swift",
                "SigningExpiryTests.swift",
                "OfferCoverageTests.swift",
                "HomoglyphsTests.swift",
                "DriverLimitsTests.swift",
                "LalamoveParserTests.swift",
                "WorkPaceTests.swift",
                "WatchLogTests.swift",
                "CaptureNoticeTests.swift",
                "ReadingCheckTests.swift",
                "StreetLearningTests.swift",
            ]
        ),
    ]
)
