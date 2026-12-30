import XCTest
@testable import LumettoCore

final class EntitlementAndVaultTests: XCTestCase {
    // MARK: - StoreKit 2 Entitlements (Plan 002)

    func testProFeatureGateKeysMatchServer() {
        XCTAssertEqual(
            Set(ProFeature.allCases.map(\.rawValue)),
            Set(["smart_scheduling", "busy_mirroring", "vault_integration", "ai_assistant"])
        )
        XCTAssertEqual(
            Set(ProProductID.allIDs),
            Set(["app.lumetto.pro.monthly", "app.lumetto.pro.yearly", "app.lumetto.pro.lifetime"])
        )
    }

    func testEntitlementLinksUseHTTPS() {
        for url in [EntitlementStore.privacyPolicyURL, EntitlementStore.termsOfUseURL, EntitlementStore.supportURL] {
            XCTAssertEqual(url.scheme, "https")
            XCTAssertEqual(url.host, "lumetto.dev")
        }
        XCTAssertEqual(EntitlementStore.manageSubscriptionsURL.scheme, "https")
        XCTAssertEqual(EntitlementStore.manageSubscriptionsURL.host, "apps.apple.com")
    }

    func testStoreKitEntitlementsUnlockAllProFeatures() {
        // Free without an active StoreKit purchase
        for feature in ProFeature.allCases {
            XCTAssertFalse(EntitlementEvaluator.hasFeature(feature, storeKitActiveProductIDs: []))
        }

        // Any active StoreKit Pro product unlocks all 4 features
        for productID in ProProductID.allIDs {
            for feature in ProFeature.allCases {
                XCTAssertTrue(EntitlementEvaluator.hasFeature(
                    feature,
                    storeKitActiveProductIDs: [productID]
                ))
            }
        }
    }

    // MARK: - Generic Local Vault Engine (Plan 003)

    func testLocalVaultExclusionsSymlinkEscapeAndNonDestructivePrepNote() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("lumetto-vault-test-\(UUID().uuidString)", isDirectory: true)
        let outside = fm.temporaryDirectory.appendingPathComponent("lumetto-outside-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        defer {
            try? fm.removeItem(at: tmp)
            try? fm.removeItem(at: outside)
        }

        // Allowed notes
        let projects = tmp.appendingPathComponent("Projects", isDirectory: true)
        try fm.createDirectory(at: projects, withIntermediateDirectories: true)
        try "# Roadmap\n- [ ] Ship v1.0\nDiscuss budget with Alex.".write(
            to: projects.appendingPathComponent("2026-03-09 - Roadmap.md"),
            atomically: true, encoding: .utf8
        )

        // Excluded folders
        for dir in [".obsidian", ".git", "private", "backups", "templates", "node_modules"] {
            let d = tmp.appendingPathComponent(dir, isDirectory: true)
            try fm.createDirectory(at: d, withIntermediateDirectories: true)
            try "# Secret \(dir)\nsecret-token".write(to: d.appendingPathComponent("secret.md"), atomically: true, encoding: .utf8)
        }

        // Symlink escape pointing outside the vault root
        let outsideFile = outside.appendingPathComponent("leak.md")
        try "# Leak\nshould-never-be-indexed".write(to: outsideFile, atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(at: tmp.appendingPathComponent("escape.md"), withDestinationURL: outsideFile)

        let engine = LocalVaultEngine(defaults: UserDefaults(suiteName: "VaultTests-\(UUID().uuidString)")!)
        let indexed = engine.indexNotes(in: tmp)
        XCTAssertEqual(indexed.map(\.relPath), ["Projects/2026-03-09 - Roadmap.md"])

        // Search finds allowed note and never returns excluded or symlinked files
        let hits = engine.search(query: "budget", in: tmp)
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits[0].title, "Roadmap")
        XCTAssertTrue(engine.search(query: "secret-token", in: tmp).isEmpty)
        XCTAssertTrue(engine.search(query: "should-never-be-indexed", in: tmp).isEmpty)

        // Reading outside vault throws
        XCTAssertThrowsError(try engine.readNote(relPath: "../leak.md", in: tmp))
        XCTAssertThrowsError(try engine.readNote(relPath: "private/secret.md", in: tmp))

        // Non-destructive prep note creation (O_CREAT | O_EXCL): second creation MUST NOT overwrite first!
        let first = try engine.createPrepNote(title: "Design Review", date: "2026-03-10", body: "# First Draft", itemKey: "event:local:1", in: tmp)
        let second = try engine.createPrepNote(title: "Design Review", date: "2026-03-10", body: "# Second Draft", itemKey: "event:local:1", in: tmp)
        XCTAssertEqual(first.relPath, "Meeting Notes/2026-03-10 - Design Review.md")
        XCTAssertEqual(second.relPath, "Meeting Notes/2026-03-10 - Design Review-2.md")
        XCTAssertEqual(try engine.readNote(relPath: first.relPath, in: tmp).content, "# First Draft")
        XCTAssertEqual(try engine.readNote(relPath: second.relPath, in: tmp).content, "# Second Draft")

        // Blank prep note uses streamlined Goal / numbered agenda / Good to know template.
        let blank = try engine.createPrepNote(title: "Quick Check-in", date: "2026-03-11", body: nil, itemKey: "event:local:2", in: tmp)
        let blankContent = try XCTUnwrap(try engine.readNote(relPath: blank.relPath, in: tmp).content)
        XCTAssertTrue(blankContent.contains("Goal:"))
        XCTAssertTrue(blankContent.contains("\n1. "))
        XCTAssertTrue(blankContent.contains("Good to know:"))
        XCTAssertFalse(blankContent.contains("## Context"))
    }

    func testDemoPrepDraftUsesStreamlinedFormat() {
        let draft = DemoDataSource().demoPrepDraft(
            eventTitle: "Kaltura Workflow",
            eventDate: "2026-12-30",
            eventTimeRange: "2:00 PM – 3:00 PM (60 min)",
            attendees: ["Josh", "Melissa"]
        )
        XCTAssertTrue(draft.contains("Kaltura Workflow: 2026-12-30, 2:00 PM – 3:00 PM (60 min), with Josh, Melissa"))
        XCTAssertTrue(draft.contains("Goal:"))
        XCTAssertTrue(draft.contains("\n1. "))
        XCTAssertTrue(draft.contains("Good to know:"))
        XCTAssertFalse(draft.contains("## Context"))
        XCTAssertFalse(draft.contains("## Questions"))
    }

    func testNoteToDosGenericWithoutHardcodedPersonalName() {
        let md = """
        # Sync
        ## Action Items
        - [ ] Send revised proposal
        - [x] Already done
        - Alex: Book conference room
        """
        let generic = NoteToDos.find(in: md, meeting: false, owner: "")
        XCTAssertTrue(generic.contains { $0.title == "Send revised proposal" })
        XCTAssertFalse(generic.contains { $0.title.contains("Already done") })

        let alexOnly = NoteToDos.find(in: md, meeting: true, owner: "Alex")
        XCTAssertEqual(alexOnly.map(\.title), ["Book conference room"])
    }
}
