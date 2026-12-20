// swift-tools-version:5.9
// The desk host of QuickDesk for iOS: the Desk-API v1 of Matgate/MatDesk as a host speaks it (a Swift port of Matgate's Mat.Agent DeskHost/DeskHandshake and of
// Mat.Remote.Contracts/Desk), the picture (H.264 with VideoToolbox, tiles), and the bridge between the app and its broadcast extension. No UIKit: tested with
// `swift test` on the Mac (scripts/build.sh package).
import PackageDescription

let package = Package(
    name: "DeskHost",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "DeskHost", targets: ["DeskHost"]),
    ],
    targets: [
        .target(name: "DeskHost"),
        .testTarget(name: "DeskHostTests", dependencies: ["DeskHost"]),
    ]
)
