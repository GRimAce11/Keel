import Foundation
import Testing
@testable import KeelKit

@Suite("Runtime trap checks")
struct RuntimeTrapTests {

    private func hazards(_ source: String) -> [IsolationHazard] {
        SwiftSourceAnalyzer().analyze(source: source, path: "Player.swift").isolationHazards
    }

    @Test("A closure on a main-actor type is recorded, a @Sendable one is not")
    func closures() {
        let found = hazards("""
            @MainActor final class Player {
                func setUp() {
                    center.playCommand.addTarget { _ in .success }
                    center.pauseCommand.addTarget { @Sendable _ in .success }
                    _ = MPMediaItemArtwork(boundsSize: size) { _ in image }
                    node.installTap(onBus: 0, bufferSize: 1024, format: nil) { _, _ in }
                    button.addTarget(self, action: #selector(tap), for: .touchUpInside)
                }
            }
            """)
        #expect(found.map(\.api) == [.remoteCommand, .artwork, .audioTap])
        #expect(found.map(\.line) == [3, 5, 6])
        #expect(found.allSatisfy { $0.explicitlyMainActor && $0.typeName == "Player" })
    }

    @Test("Code already off the main actor is skipped")
    func offMain() {
        let found = hazards("""
            actor Engine {
                func setUp() { node.installTap(onBus: 0, bufferSize: 1, format: nil) { _, _ in } }
            }
            @MainActor final class Player {
                nonisolated func setUp() { center.playCommand.addTarget { _ in .success } }
                func later() {
                    BGTaskScheduler.shared.register(forTaskWithIdentifier: "a", using: .main) { _ in }
                }
            }
            """)
        #expect(found.isEmpty)
    }

    @Test("Delegate methods and audio session selectors")
    func methods() {
        let found = hazards("""
            final class Bridge: NSObject, WCSessionDelegate {
                func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {}
                nonisolated func sessionDidDeactivate(_ session: WCSession) {}
                func observe() {
                    center.addObserver(self, selector: #selector(interrupted(_:)),
                                       name: AVAudioSession.interruptionNotification, object: nil)
                }
                @objc func interrupted(_ note: Notification) {}
            }
            """)
        #expect(found.map(\.api) == [.watchSessionDelegate, .audioSessionSelector])
    }

    @Test("Only a class-only -keep rule is reported")
    func keepRules() {
        let found = KeepRules.classOnlyRules(in: """
            # -keep class Comment
            -keep class com.acme.A
            -keep,allowobfuscation class * extends com.acme.Base
            -keep,allowshrinking class com.acme.B
            -keepnames class com.acme.C
            -keep interface com.acme.D
            -keep class com.acme.E
            {
                *;
            }
            """, path: "app/proguard-rules.pro")
        #expect(found.map(\.line) == [2, 3])
    }

    @Test("The plugin version is read from a catalog or a literal")
    func pluginVersion() {
        let catalog = """
            [versions]
            agp = "9.0.1"
            [plugins]
            android-application = { id = "com.android.application", version.ref = "agp" }
            """
        #expect(KeepRules.pluginMajorVersion(catalog: catalog, builds: []) == 9)
        #expect(KeepRules.pluginMajorVersion(
            catalog: "", builds: [#"id("com.android.application") version "8.13.0" apply false"#]) == 8)
        #expect(KeepRules.minifies("    isMinifyEnabled = true"))
        #expect(KeepRules.minifies("    optimization {\n        enable = true\n    }"))
        #expect(!KeepRules.minifies("    optimization {\n        enable = false\n    }"))
        #expect(KeepRules.optsOut("android.r8.strictFullModeForKeepRules=false"))
    }
}
