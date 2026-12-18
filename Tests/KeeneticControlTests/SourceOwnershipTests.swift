import XCTest
@testable import KeeneticControl

final class SourceOwnershipTests: XCTestCase {
    private func source(_ prefix: String, title: String = "Test source") -> CustomSource {
        CustomSource(title: title, descriptionPrefix: prefix, urls: ["https://example.invalid/list.txt"])
    }

    func testEqualPrefixesRemainOneStableConflictGroup() {
        let sources = [source("my list", title: "C"), source("MY_LIST", title: "A"),
                       source("my-list", title: "B"), source("separate", title: "D")]
        XCTAssertEqual(CustomSource.conflictingSourceTitles(sources.map(\.spec)), ["A / B / C"])
    }

    func testNumberedPrefixConflictsInBothCatalogOrders() {
        for part in ["my list 2", "MY_LIST:2", "my-list_02", "my list 1"] {
            let a = source("my list", title: "A"), b = source(part, title: "B")
            XCTAssertEqual(CustomSource.conflictingSourceTitles([a.spec, b.spec]), ["A / B"])
            XCTAssertEqual(CustomSource.conflictingSourceTitles([b.spec, a.spec]), ["A / B"])
            XCTAssertNotNil(Planner.sourceGroupNumber(description: part, spec: a.spec))
            XCTAssertThrowsError(try CustomSource.validate(a, existing: [b]))
            XCTAssertThrowsError(try CustomSource.validate(b, existing: [a]))
        }
    }

    func testConflictingPartsAreGroupedWithoutDuplicatePairs() {
        let sources = [source("example 2", title: "Part 2"), source("example", title: "Base"),
                       source("example 3", title: "Part 3")]
        XCTAssertEqual(CustomSource.conflictingSourceTitles(sources.map(\.spec)), ["Base / Part 2 / Part 3"])
    }

    func testSeparatorVariantsCannotHideOverlappingOwnership() {
        let a = source("my-list", title: "A"), b = source("my list 2", title: "B")
        let sharedDescription = "my-list 2"
        XCTAssertNotNil(Planner.sourceGroupNumber(description: sharedDescription, spec: a.spec))
        XCTAssertNotNil(Planner.sourceGroupNumber(description: sharedDescription, spec: b.spec))
        XCTAssertEqual(CustomSource.conflictingSourceTitles([a.spec, b.spec]), ["A / B"])
        XCTAssertThrowsError(try CustomSource.validate(a, existing: [b]))
        XCTAssertThrowsError(try CustomSource.validate(b, existing: [a]))
    }

    func testDistinctNamesWithSharedPrefixRemainValid() throws {
        for prefix in ["kinopub-alt", "kinopub2", "kinopub v2", "kinopub alternate 2"] {
            let candidate = source(prefix)
            XCTAssertTrue(CustomSource.conflictingSourceTitles(
                [SourceCatalog.spec(for: "kinopub")!, candidate.spec]).isEmpty)
            XCTAssertNoThrow(try CustomSource.validate(candidate, existing: []))
        }
        XCTAssertTrue(CustomSource.conflictingSourceTitles([
            source("my list 2").spec, source("my list 3").spec]).isEmpty)
    }

    func testNewSourceCannotClaimFuturePartOfBuiltInSource() {
        let candidate = source("KinoPub-2")
        XCTAssertThrowsError(try CustomSource.validate(candidate, existing: []))
        XCTAssertFalse(CustomSource.conflictingSourceTitles(SourceCatalog.all + [candidate.spec]).isEmpty)
    }

    func testBuiltInNamesRecognizeExistingListsAndReserveBothOpenAIPrefixes() throws {
        let openAI = try XCTUnwrap(SourceCatalog.spec(for: "openai"))
        let oldPart = FqdnGroup(ident: "domain-list0", descriptionText: "haritos90-openai_2")
        XCTAssertEqual(openAI.title, "OpenAI")
        XCTAssertEqual(Planner.sourceGroupNumber(description: oldPart.descriptionText, spec: openAI), 2)
        XCTAssertEqual(Planner.displayName(for: oldPart), "OpenAI 2")
        XCTAssertEqual(Planner.canonicalDescription(spec: openAI, number: 2, totalParts: 1), "OpenAI 2")
        for prefix in ["OpenAI 2", "Haritos90 OpenAI", "haritos90-openai_3"] {
            XCTAssertThrowsError(try CustomSource.validate(source(prefix), existing: []))
        }
        for (key, name) in [("kinopub", "KinoPub"), ("telegram", "Telegram"), ("meta", "Meta")] {
            let spec = try XCTUnwrap(SourceCatalog.spec(for: key))
            XCTAssertEqual(spec.title, name)
            XCTAssertEqual(Planner.canonicalDescription(spec: spec, number: 1, totalParts: 1), name)
            XCTAssertEqual(Planner.displayName(for: FqdnGroup(ident: "saved", descriptionText: key)), name)
        }
    }

    func testRussiaBlocklistsShowTheirSourceAndRecognizeOldDescriptions() throws {
        let cases = [
            ("hoaxisr", ["hoaxisr ru block", "Hoaxizer unavailable in Russia"], "Hoaxisr Russia"),
            ("itdog_inside", ["itdog ru inside"], "IT dog Russia Inside"),
            ("haritos90_russia_all", ["haritos90 russia all", "Russia All", "Haritos Russia All"], "Haritos Russia")
        ]
        for (key, oldNames, title) in cases {
            let spec = try XCTUnwrap(SourceCatalog.spec(for: key))
            XCTAssertEqual(spec.title, title)
            XCTAssertEqual(Planner.canonicalDescription(spec: spec, number: 2, totalParts: 3), "\(title) 2")
            for oldName in oldNames {
                let part = FqdnGroup(ident: "part", descriptionText: "\(oldName) 2")
                XCTAssertEqual(Planner.sourceGroupNumber(description: part.descriptionText, spec: spec), 2)
                XCTAssertEqual(Planner.displayName(for: part), "\(title) 2")
            }
        }
    }

    func testImportRenamesLegacyOpenAIListOnlyWhenRoutesUseItsID() throws {
        let spec = try XCTUnwrap(SourceCatalog.spec(for: "openai"))
        let data = SourceData(
            spec: spec, entries: ["openai.com"], fromCache: false, fetchedAt: nil,
            skipped: [], duplicates: 0, subnetsV4: [], subnetsV6: [])
        var group = FqdnGroup(ident: "domain-list0", descriptionText: "haritos90-openai",
                              includes: ["openai.com"])
        var reserved = Set<String>()
        group.routeLines = ["dns-proxy route object-group domain-list0 ISP"]
        let renamed = Planner.planImport(groups: [group.ident: group], data: data, chunkSize: 300,
                                         removeStale: false, reservedIDs: &reserved)
        XCTAssertEqual(renamed.commands, ["object-group fqdn domain-list0 description \"OpenAI\""])
        group.routeLines = ["dns-proxy route object-group haritos90-openai ISP"]
        let preserved = Planner.planImport(groups: [group.ident: group], data: data, chunkSize: 300,
                                           removeStale: false, reservedIDs: &reserved)
        XCTAssertTrue(preserved.commands.isEmpty)
    }

    func testTransferMatchesLegacyAndCurrentBuiltInNames() {
        let reference = FqdnGroup(ident: "reference", descriptionText: "haritos90 openai 1",
                                  includes: ["openai.com", "chatgpt.com"])
        let current = FqdnGroup(ident: "current", descriptionText: "OpenAI", includes: ["openai.com"])
        var reserved = Set<String>()
        let plan = Planner.planSync(reference: [reference.ident: reference], current: [current.ident: current],
                                    chunkSize: 300, reservedIDs: &reserved)
        XCTAssertEqual(plan.adds, ["current": ["chatgpt.com"]])
        XCTAssertTrue(plan.createdGroups.isEmpty)
    }

    func testEditorStillAllowsEditingSameSourceButRejectsRenamingIntoOtherPart() throws {
        var edited = source("my list")
        XCTAssertNoThrow(try CustomSource.validate(edited, existing: [edited]))
        let another = source("another", title: "Another")
        edited.descriptionPrefix = "another 2"
        XCTAssertThrowsError(try CustomSource.validate(edited, existing: [edited, another]))
    }
}
