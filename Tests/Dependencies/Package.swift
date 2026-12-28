// swift-tools-version: 6.0
import PackageDescription
let package = Package(
  name: "CheckDependencies",
  platforms: [.macOS(.v15)],
  dependencies: [.package(url: "https://github.com/weichsel/ZIPFoundation", exact: "0.9.21")],
  targets: [.target(name: "CheckDependencies", dependencies: ["ZIPFoundation"])])
