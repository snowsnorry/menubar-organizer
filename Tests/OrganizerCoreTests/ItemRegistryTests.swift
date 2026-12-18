import XCTest
@testable import OrganizerCore

final class ItemRegistryTests: XCTestCase {
    private func item(_ bundle: String = "org.app", _ id: String? = nil, accessible: Bool = true) -> DiscoveredItem {
        DiscoveredItem(bundleID: bundle, identifier: id, name: bundle, isDirectlyAccessible: accessible)
    }

    func testNewAppsAreVisibleAndMissingEntriesReturnToTheirSavedGroup() throws {
        let saved = LayoutDocument(entries: [.init(id: "app:org.app", bundleID: "org.app", name: "Old", group: .hidden)])
        let missing = try ItemRegistry.reconcile([item("org.new")], with: saved)
        XCTAssertEqual(missing.items.first?.availability, .absent)
        XCTAssertEqual(missing.layout.entries.last?.group, .visible)
        let returned = try ItemRegistry.reconcile([item()], with: missing.layout)
        XCTAssertEqual(returned.items.first?.availability, .available)
        XCTAssertEqual(ItemRegistry.eligibleHiddenApplications(in: returned), ["org.app"])
    }

    func testOrganizerCanMoveWithinAlwaysShowButCannotBeHidden() throws {
        let organizer = item(ItemRegistry.organizerBundleID)
        let snapshot = try ItemRegistry.reconcile([item("org.other"), organizer], with: LayoutDocument())
        let own = try XCTUnwrap(snapshot.items.first { $0.entry.bundleID == ItemRegistry.organizerBundleID })
        XCTAssertTrue(own.canReorder)
        XCTAssertFalse(own.canSetVisibility)
        let reordered = try LayoutEditor.reorder(own.id, at: 0, in: snapshot.layout)
        XCTAssertEqual(reordered.entries.first?.id, own.id)
        XCTAssertThrowsError(try LayoutEditor.setVisibility(.hidden, for: own.id, in: reordered))
        XCTAssertThrowsError(try LayoutEditor.setVisibility(.alwaysHidden, for: own.id, in: reordered))

        let old = LayoutDocument(entries: [LayoutEntry(id: own.id, bundleID: ItemRegistry.organizerBundleID,
            name: "Menubar Organizer", group: .hidden)])
        let recovered = try ItemRegistry.reconcile([organizer], with: old)
        XCTAssertEqual(recovered.layout.entries.first?.group, .visible)
        XCTAssertTrue(ItemRegistry.eligibleHiddenApplications(in: recovered).isEmpty)
    }

    func testOrganizerUsesObservedPositionWhenDiscoveredAndOnNextLaunch() throws {
        let own = item(ItemRegistry.organizerBundleID)
        let observations = [item("org.first"), own, item("org.last")]
        let discovered = try ItemRegistry.reconcile(observations, with: LayoutDocument())
        XCTAssertEqual(discovered.layout.entries.map(\.bundleID),
                       ["org.first", ItemRegistry.organizerBundleID, "org.last"])

        let savedAtEnd = try LayoutEditor.reorder(discovered.items[1].id, at: 2, in: discovered.layout)
        let restored = try ItemRegistry.adoptingObservedOrganizerPosition(observations, in: savedAtEnd)
        XCTAssertEqual(restored.entries.map(\.bundleID),
                       ["org.first", ItemRegistry.organizerBundleID, "org.last"])
        XCTAssertEqual(try ReorderPlanner.plan(from: observations.compactMap(ItemRegistry.observationID),
                                               to: restored.entries.map(\.id)), [])
    }

    func testFallbackCollapsesLinkedIconsButDuplicateExplicitIDsAreAmbiguous() throws {
        let linked = try ItemRegistry.reconcile([item(), item("org.app", "")], with: LayoutDocument())
        XCTAssertEqual(linked.items.count, 1)
        XCTAssertEqual(linked.items[0].linkedIconCount, 2)
        XCTAssertFalse(linked.items[0].canReorder)
        let duplicate = try ItemRegistry.reconcile([item("org.app", "one"), item("org.app", "one")], with: LayoutDocument())
        XCTAssertEqual(duplicate.items[0].availability, .ambiguous)
        XCTAssertFalse(duplicate.items[0].canSetVisibility)
    }

    func testAmbiguousSiblingKeepsWholeApplicationVisible() throws {
        var snapshot = try ItemRegistry.reconcile([item("org.app", "one"), item("org.app", "two"), item("org.app", "two")], with: LayoutDocument())
        snapshot.layout = try LayoutEditor.setVisibility(.hidden, for: snapshot.items[0].id, in: snapshot.layout)
        snapshot = try ItemRegistry.reconcile([item("org.app", "one"), item("org.app", "two"), item("org.app", "two")], with: snapshot.layout)
        XCTAssertTrue(ItemRegistry.eligibleHiddenApplications(in: snapshot).isEmpty)
    }

    func testOverflowDisablesReorderButPreservesVisibilityPreference() throws {
        let original = try ItemRegistry.reconcile([item()], with: LayoutDocument())
        let hidden = try LayoutEditor.setVisibility(.hidden, for: original.items[0].id, in: original.layout)
        let overflow = try ItemRegistry.reconcile([item(accessible: false)], with: hidden)
        XCTAssertEqual(overflow.items[0].availability, .overflow)
        XCTAssertFalse(overflow.items[0].canReorder)
        XCTAssertEqual(ItemRegistry.eligibleHiddenApplications(in: overflow), ["org.app"])
        let returned = try ItemRegistry.reconcile([item()], with: overflow.layout)
        XCTAssertTrue(returned.items[0].canReorder)
        XCTAssertEqual(returned.layout, hidden)
    }

    func testProtectedAndUnknownOwnersAreNotAddedToPersistentLayout() throws {
        let snapshot = try ItemRegistry.reconcile([item("com.apple.controlcenter"),
            DiscoveredItem(bundleID: nil, identifier: "one", name: "Unknown")], with: LayoutDocument())
        XCTAssertTrue(snapshot.layout.entries.isEmpty)
        XCTAssertEqual(snapshot.items.first?.availability, .unsupported)
        XCTAssertEqual(snapshot.unknownOwnerCount, 1)
    }

    func testCrossGroupMoveCarriesAllLinkedApplicationIconsAndReorderDoesNot() throws {
        let snapshot = try ItemRegistry.reconcile([item("org.app", "a"), item("org.other"), item("org.app", "b")], with: LayoutDocument())
        let hidden = try LayoutEditor.setVisibility(.hidden, for: snapshot.items[2].id, in: snapshot.layout)
        XCTAssertEqual(hidden.entries(in: .hidden).map(\.id), [snapshot.items[0].id, snapshot.items[2].id])
        XCTAssertEqual(hidden.entries(in: .visible).map(\.bundleID), ["org.other"])
        let reordered = try LayoutEditor.reorder(snapshot.items[2].id, at: 0, in: hidden)
        XCTAssertEqual(reordered.entries(in: .hidden).map(\.id), [snapshot.items[2].id, snapshot.items[0].id])
        XCTAssertThrowsError(try LayoutEditor.reorder(snapshot.items[2].id, at: 8, in: hidden))
    }

    func testDirectUserOrderCanBeAdoptedWithoutMovingAbsentSlots() throws {
        let document = LayoutDocument(entries: ["a", "missing", "b"].map {
            LayoutEntry(id: $0, bundleID: "org.\($0)", name: $0)
        })
        let adopted = try LayoutEditor.adoptObservedOrder(["b", "a"], in: document)
        XCTAssertEqual(adopted.entries.map(\.id), ["b", "missing", "a"])
        XCTAssertThrowsError(try LayoutEditor.adoptObservedOrder(["b", "b"], in: document))
    }

    func testSettingsInsertionUsesDisplayedNeighborAcrossReadOnlySavedRows() {
        let ids = ["focus", "vpn", "input", "battery", "clock", "organizer"]
        let destination = ids.map { LayoutEntry(id: $0, bundleID: "org.\($0)", name: $0) }
        let displayed = ["input", "battery", "organizer"]

        XCTAssertEqual(LayoutEditor.insertionIndex(in: destination, displayedIDs: displayed,
                                                   precedingIDs: []), 2)
        XCTAssertEqual(LayoutEditor.insertionIndex(in: destination, displayedIDs: displayed,
                                                   precedingIDs: ["input", "battery"]), 5)
        XCTAssertEqual(LayoutEditor.insertionIndex(in: destination, displayedIDs: displayed,
                                                   precedingIDs: Set(displayed)), 6)
    }

    func testNewSiblingInheritsApplicationWideVisibility() throws {
        let saved = LayoutDocument(entries: [LayoutEntry(id: ItemRegistry.key(bundleID: "org.app", identifier: "a"),
            bundleID: "org.app", name: "App", group: .hidden)])
        let result = try ItemRegistry.reconcile([item("org.app", "a"), item("org.app", "b")], with: saved)
        XCTAssertEqual(result.layout.entries.map(\.group), [.hidden, .hidden])
    }

    func testUnknownOwnerDoesNotBlockHidingAndConflictingSavedOwnerCannotHideAnotherApp() throws {
        let saved = LayoutDocument(entries: [.init(id: "app:org.app", bundleID: "org.app", name: "App", group: .hidden)])
        let unknown = try ItemRegistry.reconcile([item(), .init(bundleID: nil, identifier: nil, name: "Unknown")], with: saved)
        XCTAssertEqual(ItemRegistry.eligibleHiddenApplications(in: unknown), ["org.app"])
        let conflicting = LayoutDocument(entries: [.init(id: "app:org.app", bundleID: "org.other", name: "Other", group: .hidden)])
        let result = try ItemRegistry.reconcile([item()], with: conflicting)
        XCTAssertEqual(result.items[0].availability, .unsupported)
        XCTAssertTrue(ItemRegistry.eligibleHiddenApplications(in: result).isEmpty)
    }
    func testSystemPresentationIDsSeparateIconsWithoutPersistingTransientIdentity() throws {
        let observations = [
            item("org.a"),
            DiscoveredItem(bundleID: "com.apple.controlcenter", identifier: nil, name: "Wi-Fi", presentationID: "display2:x100"),
            item("org.b"),
            DiscoveredItem(bundleID: "com.apple.controlcenter", identifier: nil, name: "Clock", presentationID: "display2:x200"),
            DiscoveredItem(bundleID: "com.apple.controlcenter", identifier: nil, name: "Battery", presentationID: "display2:x300")
        ]
        let snapshot = try ItemRegistry.reconcile(observations, with: LayoutDocument())
        XCTAssertEqual(snapshot.items.map(\.entry.name), ["org.a", "Wi-Fi", "org.b", "Clock", "Battery"])
        XCTAssertEqual(Set(snapshot.items.map(\.id)).count, 5)
        let system = snapshot.items.filter { $0.entry.bundleID.hasPrefix("com.apple.") }
        XCTAssertEqual(system.map(\.presentationSlot), [1, 2, 2])
        XCTAssertTrue(system.allSatisfy { !$0.canReorder && !$0.canSetVisibility && $0.linkedIconCount == 1 })
        XCTAssertEqual(snapshot.layout.entries.map(\.bundleID), ["org.a", "org.b"])
        let encoded = String(decoding: try JSONEncoder().encode(snapshot.layout), as: UTF8.self)
        XCTAssertFalse(encoded.contains("display2"))
        XCTAssertFalse(encoded.contains("system-presentation"))
    }

    func testSystemSlotsSurviveDraftReorderHideAndRepeatedPublication() throws {
        let observations = [item("org.a"),
            DiscoveredItem(bundleID: "com.apple.controlcenter", identifier: nil, name: "Wi-Fi", presentationID: "wifi"),
            item("org.b"),
            DiscoveredItem(bundleID: "com.apple.controlcenter", identifier: nil, name: "Clock", presentationID: "clock"),
            DiscoveredItem(bundleID: "com.apple.controlcenter", identifier: nil, name: "Battery", presentationID: "battery")]
        let snapshot = try ItemRegistry.reconcile(observations, with: LayoutDocument())
        let reordered = try LayoutEditor.reorder("app:org.b", at: 0, in: snapshot.layout)
        let merged = ItemRegistry.mergingDraft(snapshot.items, with: reordered)
        XCTAssertEqual(merged.map(\.entry.name), ["org.b", "Wi-Fi", "org.a", "Clock", "Battery"])
        XCTAssertEqual(ItemRegistry.mergingDraft(merged, with: reordered), merged)
        let hidden = try LayoutEditor.setVisibility(.hidden, for: "app:org.b", in: reordered)
        let hiddenRows = ItemRegistry.mergingDraft(merged, with: hidden)
        XCTAssertEqual(hiddenRows.filter { $0.entry.group == .visible }.map(\.entry.name), ["Wi-Fi", "org.a", "Clock", "Battery"])
        XCTAssertEqual(ItemRegistry.mergingDraft(hiddenRows, with: snapshot.layout).map(\.entry.name),
                       ["org.a", "Wi-Fi", "org.b", "Clock", "Battery"])
    }

    func testPresentationIdentityDoesNotChangeEditableFallbackGrouping() throws {
        let snapshot = try ItemRegistry.reconcile([
            DiscoveredItem(bundleID: "org.app", identifier: nil, name: "First", presentationID: "one"),
            DiscoveredItem(bundleID: "org.app", identifier: nil, name: "Second", presentationID: "two")
        ], with: LayoutDocument())
        XCTAssertEqual(snapshot.items.count, 1)
        XCTAssertEqual(snapshot.items.first?.id, "app:org.app")
        XCTAssertEqual(snapshot.items.first?.linkedIconCount, 2)
    }

    func testSystemOnlyInventoryKeepsObservedOrderWhenNoEditableRowsExist() throws {
        let snapshot = try ItemRegistry.reconcile([
            DiscoveredItem(bundleID: "com.apple.controlcenter", identifier: nil, name: "Clock", presentationID: "one"),
            DiscoveredItem(bundleID: "com.apple.controlcenter", identifier: nil, name: "Battery", presentationID: "two")
        ], with: LayoutDocument())
        XCTAssertEqual(snapshot.items.map(\.entry.name), ["Clock", "Battery"])
        XCTAssertTrue(snapshot.layout.entries.isEmpty)
    }

    func testPositionKeySystemItemCanBeReorderedAndHidden() throws {
        let input = DiscoveredItem(bundleID: "com.apple.TextInputMenuAgent", identifier: nil,
            name: "Input Sources", isSupported: true, presentationID: "old-process:0",
            positionTableKey: "status:com.apple.TextInputMenuAgent::Item-0")
        let snapshot = try ItemRegistry.reconcile([item("org.razer"), input, item("org.next")],
            with: LayoutDocument())
        XCTAssertEqual(snapshot.items.map(\.entry.name), ["org.razer", "Input Sources", "org.next"])
        XCTAssertEqual(snapshot.layout.entries.map(\.name), ["org.razer", "Input Sources", "org.next"])
        XCTAssertTrue(snapshot.items[1].canReorder)
        XCTAssertTrue(snapshot.items[1].canSetVisibility)
        let movedRazer = try LayoutEditor.reorder("app:org.razer", at: 2, in: snapshot.layout)
        XCTAssertEqual(ItemRegistry.mergingDraft(snapshot.items, with: movedRazer).map(\.entry.name),
                       ["Input Sources", "org.next", "org.razer"])
        let movedSystem = try LayoutEditor.reorder(snapshot.items[1].id, at: 2, in: snapshot.layout)
        XCTAssertEqual(movedSystem.entries.map(\.name), ["org.razer", "org.next", "Input Sources"])
        let hiddenSystem = try LayoutEditor.setVisibility(.hidden, for: snapshot.items[1].id, in: snapshot.layout)
        XCTAssertEqual(hiddenSystem.entries(in: .hidden).map(\.id), [snapshot.items[1].id])
        XCTAssertEqual(ItemRegistry.eligibleHiddenApplications(in: try ItemRegistry.reconcile([input], with: hiddenSystem)),
                       ["Input"])
        var restarted = input
        restarted.presentationID = "new-process:0"
        let refreshed = try ItemRegistry.reconcile([item("org.razer"), item("org.next"), restarted], with: movedSystem)
        XCTAssertEqual(refreshed.layout.entries.map(\.name), ["org.razer", "org.next", "Input Sources"])
    }

    func testTimeMachineCanBeReorderedAndHiddenByExactIdentity() throws {
        let timeMachine = DiscoveredItem(bundleID: "com.apple.systemuiserver", identifier: nil,
            name: "Time Machine", positionTableKey: "status:com.apple.systemuiserver::com.apple.menuextra.TimeMachine")
        let initial = try ItemRegistry.reconcile([timeMachine], with: LayoutDocument())
        XCTAssertEqual(initial.items[0].id, ItemRegistry.timeMachinePositionID)
        XCTAssertTrue(initial.items[0].canReorder)
        XCTAssertTrue(initial.items[0].canSetVisibility)
        let hidden = try LayoutEditor.setVisibility(.hidden, for: ItemRegistry.timeMachinePositionID, in: initial.layout)
        XCTAssertEqual(ItemRegistry.systemVisibilityTarget(for: hidden.entries[0]), "TimeMachine")
        XCTAssertEqual(ItemRegistry.eligibleHiddenApplications(in: try ItemRegistry.reconcile([timeMachine], with: hidden)),
                       ["TimeMachine"])
        let disappeared = try ItemRegistry.reconcile([], with: hidden)
        XCTAssertEqual(disappeared.items[0].availability, .absent)
        XCTAssertTrue(disappeared.items[0].canSetVisibility)
        XCTAssertTrue(ItemRegistry.eligibleHiddenApplications(in: disappeared).isEmpty)
        let revealed = try ItemRegistry.recoveringUnsupportedVisibility(in: hidden)
        XCTAssertEqual(revealed.entries[0].group, .hidden)
        XCTAssertTrue(try ItemRegistry.reconcile([timeMachine], with: revealed).items[0].canSetVisibility)

        var second = hidden
        second.entries.append(LayoutEntry(id: "system-position:legacy-extra", bundleID: "com.apple.systemuiserver",
                                          name: "Legacy extra", group: .hidden))
        let recoveredBoth = try ItemRegistry.recoveringUnsupportedVisibility(in: second)
        XCTAssertEqual(recoveredBoth.entries.first(where: { $0.id == ItemRegistry.timeMachinePositionID })?.group, .hidden)
        XCTAssertEqual(recoveredBoth.entries.first(where: { $0.id == "system-position:legacy-extra" })?.group, .visible)
        XCTAssertNil(ItemRegistry.systemVisibilityTarget(for: LayoutEntry(id: "system-position:legacy-extra",
            bundleID: "com.apple.systemuiserver", name: "Legacy extra")))
    }

    func testSupportedModuleTargetsUseExactPositionKeysAndIndependentGroups() throws {
        let targets = [("Battery", 0), ("Bluetooth", 1), ("Displays", 3),
                       ("KeyboardBrightness", 4), ("Sound", 5), ("WiFi", 6),
                       ("ScreenMirroring", 7)]
        for (name, _) in targets {
            let entry = LayoutEntry(id: "system-position:module:\(name)", bundleID: "com.apple.controlcenter", name: name)
            XCTAssertEqual(ItemRegistry.systemVisibilityTarget(for: entry), name == "Displays" ? "Display" : name)
            XCTAssertNil(ItemRegistry.systemVisibilityTarget(for: LayoutEntry(id: entry.id,
                bundleID: "com.apple.systemuiserver", name: name)))
        }
        XCTAssertNotNil(ItemRegistry.systemVisibilityTarget(for: LayoutEntry(
            id: "system-position:module:FocusModes", bundleID: "com.apple.controlcenter", name: "Focus")))
        for name in ["Clock", "BentoBox-0"] {
            XCTAssertNil(ItemRegistry.systemVisibilityTarget(for: LayoutEntry(
                id: "system-position:module:\(name)", bundleID: "com.apple.controlcenter", name: name)))
        }

        let battery = DiscoveredItem(bundleID: "com.apple.controlcenter", identifier: nil,
            name: "Battery", positionTableKey: "module:Battery")
        let clock = DiscoveredItem(bundleID: "com.apple.controlcenter", identifier: nil,
            name: "Clock", positionTableKey: "module:Clock")
        let focus = DiscoveredItem(bundleID: "com.apple.controlcenter", identifier: nil,
            name: "Focus", positionTableKey: "module:FocusModes")
        let initial = try ItemRegistry.reconcile([battery, clock, focus], with: LayoutDocument())
        XCTAssertEqual(initial.items.map(\.canSetVisibility), [true, false, true])
        XCTAssertFalse(initial.items[1].canReorder)
        XCTAssertTrue(initial.items[1].isPinnedSystemItem)
        let hidden = try LayoutEditor.setVisibility(.hidden, for: "system-position:module:Battery", in: initial.layout)
        XCTAssertEqual(hidden.entries(in: .hidden).map(\.id), ["system-position:module:Battery"])
        XCTAssertEqual(hidden.entries(in: .visible).map(\.id),
                       ["system-position:module:Clock", "system-position:module:FocusModes"])
        XCTAssertNoThrow(try hidden.validated())
        let refreshed = try ItemRegistry.reconcile([battery, clock, focus], with: hidden)
        XCTAssertEqual(ItemRegistry.eligibleHiddenApplications(in: refreshed), ["Battery"])
        XCTAssertNoThrow(try LayoutEditor.setVisibility(.hidden, for: "system-position:module:FocusModes", in: hidden))
        XCTAssertThrowsError(try LayoutEditor.setVisibility(.hidden, for: "system-position:module:Clock", in: hidden))
        XCTAssertThrowsError(try LayoutEditor.reorder("system-position:module:Clock", at: 0, in: hidden))
    }

    func testSystemItemsDisabledOutsideTheAppLeaveVisibleListButKeepSavedPositions() throws {
        let display = DiscoveredItem(bundleID: "com.apple.MenuBarAgent", identifier: nil,
            name: "Displays", positionTableKey: "module:Displays")
        let mirroring = DiscoveredItem(bundleID: "com.apple.MenuBarAgent", identifier: nil,
            name: "Screen Mirroring", positionTableKey: "module:ScreenMirroring")
        let initial = try ItemRegistry.reconcile([display, mirroring], with: LayoutDocument())
        let disabled = try ItemRegistry.reconcile([], with: initial.layout)
        XCTAssertEqual(disabled.layout.entries.map(\.id), initial.layout.entries.map(\.id))
        XCTAssertTrue(disabled.items.allSatisfy(\.isUnavailableVisibleSystemItem))

        let restored = try ItemRegistry.reconcile([display, mirroring], with: disabled.layout)
        XCTAssertFalse(restored.items.contains(where: \.isUnavailableVisibleSystemItem))
        XCTAssertEqual(restored.items.map(\.id), initial.items.map(\.id))

        let hidden = try LayoutEditor.setVisibility(.hidden, for: initial.items[0].id, in: initial.layout)
        let hiddenMissing = try ItemRegistry.reconcile([], with: hidden)
        XCTAssertFalse(try XCTUnwrap(hiddenMissing.items.first { $0.id == initial.items[0].id })
            .isUnavailableVisibleSystemItem)

        let missingApp = try ItemRegistry.reconcile([], with: LayoutDocument(entries: [
            LayoutEntry(id: "app:org.example", bundleID: "org.example", name: "Example")
        ]))
        XCTAssertFalse(missingApp.items[0].isUnavailableVisibleSystemItem)
    }

    func testHiddenSystemModulesSurviveDelayedRediscoveryWhenHidingAnotherApp() throws {
        let saved = LayoutDocument(entries: [
            LayoutEntry(id: "system-position:module:Bluetooth", bundleID: "com.apple.MenuBarAgent",
                        name: "Bluetooth", group: .hidden),
            LayoutEntry(id: "system-position:module:KeyboardBrightness", bundleID: "com.apple.MenuBarAgent",
                        name: "Keyboard Brightness", group: .hidden),
            LayoutEntry(id: ItemRegistry.timeMachinePositionID, bundleID: "com.apple.systemuiserver",
                        name: "Time Machine", group: .hidden),
            LayoutEntry(id: "app:us.zoom.xos", bundleID: "us.zoom.xos",
                        name: "Zoom", group: .hidden)
        ])
        // Immediately after releasing the old filter, the system icons may
        // still be absent even though Zoom has become observable.
        let snapshot = try ItemRegistry.reconcile([
            DiscoveredItem(bundleID: "us.zoom.xos", identifier: nil, name: "Zoom")
        ], with: saved)
        XCTAssertEqual(ItemRegistry.eligibleHiddenApplications(in: snapshot),
                       ["Bluetooth", "KeyboardBrightness", "us.zoom.xos"])
    }

    func testPinnedSystemItemsStayOutOfEditableRowsAndRecoverOldLayouts() throws {
        let clock = DiscoveredItem(bundleID: "com.apple.MenuBarAgent", identifier: nil,
            name: "Clock", positionTableKey: "module:Clock")
        let controlCenter = DiscoveredItem(bundleID: "com.apple.MenuBarAgent", identifier: nil,
            name: "Control Center", presentationID: "control-center", isPinnedSystemItem: true)
        let snapshot = try ItemRegistry.reconcile([clock, controlCenter], with: LayoutDocument())
        XCTAssertTrue(snapshot.items.allSatisfy(\.isPinnedSystemItem))
        let mixed = try ItemRegistry.reconcile([clock, item("org.a"), controlCenter, item("org.b")],
                                                with: LayoutDocument())
        XCTAssertEqual(ItemRegistry.settingsRows(mixed.items).map(\.displayName),
                       ["org.a", "org.b", "Control Center", "Clock"])
        XCTAssertTrue(snapshot.items.filter(\.isUnsupportedInSettings).allSatisfy { !$0.canReorder && !$0.canSetVisibility })
        XCTAssertEqual(snapshot.layout.entries.map(\.id), ["system-position:module:Clock"])

        let old = LayoutDocument(entries: [LayoutEntry(id: "system-position:module:Clock",
            bundleID: "com.apple.MenuBarAgent", name: "Clock", group: .hidden)])
        let recovered = try ItemRegistry.recoveringUnsupportedVisibility(in: old)
        XCTAssertEqual(recovered.entries[0].group, .visible)
    }

    func testWeatherRequiresProtectedHelperForVisibilityAndKeepsPositionFallback() throws {
        let weather = DiscoveredItem(bundleID: "com.apple.weather.menu", identifier: nil, name: "Weather",
                                     positionTableKey: ItemRegistry.weatherPositionKey)
        let snapshot = try ItemRegistry.reconcile([item("org.first"), weather, item("org.last")], with: LayoutDocument())
        var row = snapshot.items[1]
        row.registered = false
        XCTAssertFalse(row.canReorder)
        row.hasVerifiedPosition = true
        XCTAssertTrue(row.canReorder)
        XCTAssertFalse(row.canSetVisibility)
        XCTAssertTrue(row.visibilityChoices.isEmpty)
        XCTAssertEqual(row.entry.policyKey, "Weather")
        let moved = try LayoutEditor.reorder(row.id, at: 2, in: snapshot.layout)
        XCTAssertEqual(MenuPolicy.order(moved), ["app:org.first", "app:org.last", row.id])
        let hidden = try LayoutEditor.setVisibility(.alwaysHidden, for: "app:org.last", in: moved)
        XCTAssertEqual(MenuPolicy.order(hidden), ["app:org.first", row.id])
        let rearranged = try LayoutEditor.adoptObservedOrder([row.id, "app:org.first"], in: hidden)
        XCTAssertEqual(rearranged.entries.map(\.id), [row.id, "app:org.last", "app:org.first"])
        for availability in [ItemAvailability.absent, .ambiguous, .unsupported, .overflow] {
            row.availability = availability
            XCTAssertFalse(row.canReorder)
        }
        row.registered = true
        row.availability = .available
        XCTAssertEqual(row.visibilityChoices, [.visible, .hidden, .alwaysHidden])
        XCTAssertThrowsError(try LayoutEditor.setVisibility(.activity, for: row.id, in: moved))
        for choice in row.visibilityChoices {
            let saved = try LayoutEditor.setVisibility(choice, for: row.id, in: moved)
            var offline = try ItemRegistry.reconcile([], with: saved).items[2]
            offline.registered = true
            XCTAssertEqual(offline.entry.visibility, choice)
            XCTAssertTrue(offline.canSetVisibility)
            XCTAssertTrue(offline.canReorder)
            XCTAssertEqual(MenuPolicy.order(saved).contains(row.id), choice != .alwaysHidden)
        }
    }

    func testUnverifiedSystemIdentitiesCannotUseWeatherPosition() throws {
        for (bundle, key) in [
            ("com.apple.campo", ItemRegistry.weatherPositionKey),
            ("com.apple.weather.menu", "status:com.apple.weather.menu::Weather"),
            ("com.apple.campo", "status:com.apple.campo::Item-0")
        ] {
            let item = DiscoveredItem(bundleID: bundle, identifier: nil, name: "Weather", positionTableKey: key)
            let snapshot = try ItemRegistry.reconcile([item], with: LayoutDocument())
            var row = try XCTUnwrap(snapshot.items.first)
            row.hasVerifiedPosition = true
            XCTAssertFalse(row.canReorder)
            XCTAssertFalse(row.canSetVisibility)
            XCTAssertTrue(MenuPolicy.order(snapshot.layout).isEmpty)
            XCTAssertThrowsError(try LayoutEditor.reorder(row.id, at: 0, in: snapshot.layout))
        }
    }

    func testAccessibilityLiveActivityHasNoPositionOrVisibilitySwitch() throws {
        let activity = DiscoveredItem(bundleID: "com.apple.MenuBarAgent",
            identifier: "live-activity-pill-com.apple.accessibility.AXVisualSupportAgent",
            name: "Accessibility", isSupported: false, systemServiceID: "accessibility")
        let snapshot = try ItemRegistry.reconcile([activity], with: LayoutDocument())
        let row = try XCTUnwrap(snapshot.items.first)
        XCTAssertTrue(row.isLiveActivity)
        XCTAssertTrue(ItemRegistry.settingsRows(snapshot.items).isEmpty)
        XCTAssertFalse(row.canReorder)
        XCTAssertFalse(row.canSetVisibility)
        XCTAssertTrue(snapshot.layout.entries.isEmpty)
    }

    func testSettingsOmitLiveActivitiesRegardlessOfNameAndKeepRegularIcons() throws {
        let activity = DiscoveredItem(bundleID: "com.apple.MenuBarAgent",
            identifier: "live-activity-pill-org.example.delivery", name: "Delivery",
            isSupported: false, presentationID: "123:1")
        let timer = DiscoveredItem(bundleID: "com.apple.controlcenter",
            identifier: "live-activity-pill-com.apple.timer", name: "Timer",
            isSupported: false, systemServiceID: "timer")
        let clock = DiscoveredItem(bundleID: "com.apple.MenuBarAgent",
            identifier: "Clock", name: "Clock", positionTableKey: "module:Clock")
        let regular = DiscoveredItem(bundleID: "org.example.delivery", identifier: "delivery", name: "Delivery")
        let base = try ItemRegistry.reconcile([regular, clock], with: LayoutDocument())
        let snapshot = try ItemRegistry.reconcile([activity, regular, timer, clock], with: base.layout)
        XCTAssertEqual(snapshot.items.filter(\.isLiveActivity).count, 2)
        XCTAssertEqual(ItemRegistry.settingsRows(snapshot.items), ItemRegistry.settingsRows(base.items))
        XCTAssertEqual(snapshot.layout, base.layout)
    }

    func testSingleIconOwnersRequireTheirExactPositionIdentity() throws {
        let owners = [
            ("com.apple.TextInputMenuAgent", "status:com.apple.TextInputMenuAgent::Item-0"),
            ("com.apple.weather.menu", "status:com.apple.weather.menu::Item-0"),
            ("com.apple.campo", "status:com.apple.campo::Item-0")
        ]
        for (bundle, key) in owners {
            let item = DiscoveredItem(bundleID: bundle, identifier: nil, name: bundle, positionTableKey: key)
            let snapshot = try ItemRegistry.reconcile([item], with: LayoutDocument())
            if bundle != "com.apple.TextInputMenuAgent" {
                XCTAssertFalse(snapshot.items[0].canSetVisibility)
                continue
            }
            XCTAssertTrue(snapshot.items[0].canSetVisibility)
            let hidden = try LayoutEditor.setVisibility(.hidden, for: snapshot.items[0].id, in: snapshot.layout)
            XCTAssertEqual(ItemRegistry.eligibleHiddenApplications(in: try ItemRegistry.reconcile([item], with: hidden)), ["Input"])
            XCTAssertNil(ItemRegistry.systemVisibilityTarget(for: LayoutEntry(
                id: "system-position:status:\(bundle)::Other", bundleID: bundle, name: "Other")))
        }
    }

    func testVPNAndTimeMachineHaveIndependentLegacyTargets() throws {
        let vpn = DiscoveredItem(bundleID: "com.apple.systemuiserver", identifier: nil,
            name: "VPN", positionTableKey: "status:com.apple.systemuiserver::com.apple.menuextra.vpn")
        let timeMachine = DiscoveredItem(bundleID: "com.apple.systemuiserver", identifier: nil,
            name: "Time Machine", positionTableKey:
                "status:com.apple.systemuiserver::com.apple.menuextra.TimeMachine")
        let snapshot = try ItemRegistry.reconcile([vpn, timeMachine], with: LayoutDocument())
        XCTAssertFalse(snapshot.items[0].isUnsupportedInSettings)
        XCTAssertTrue(snapshot.items[0].canReorder)
        XCTAssertTrue(snapshot.items[0].canSetVisibility)
        XCTAssertTrue(snapshot.items[1].canReorder)
        XCTAssertTrue(snapshot.items[1].canSetVisibility)
        let hidden = try LayoutEditor.setVisibility(.hidden, for: ItemRegistry.timeMachinePositionID, in: snapshot.layout)
        XCTAssertEqual(ItemRegistry.eligibleHiddenApplications(in:
            try ItemRegistry.reconcile([vpn, timeMachine], with: hidden)), ["TimeMachine"])
        let vpnHidden = try LayoutEditor.setVisibility(.hidden, for: ItemRegistry.vpnPositionID, in: snapshot.layout)
        XCTAssertEqual(ItemRegistry.eligibleHiddenApplications(in:
            try ItemRegistry.reconcile([vpn, timeMachine], with: vpnHidden)), ["VPN"])
        let ambiguous = try ItemRegistry.reconcile([vpn, vpn, timeMachine], with: vpnHidden)
        XCTAssertTrue(ItemRegistry.eligibleHiddenApplications(in: ambiguous).isEmpty)
    }

    func testUnsupportedSectionKeepsSavedGroupsButLocksKnownAndUnknownIcons() throws {
        let focus = DiscoveredItem(bundleID: "com.apple.MenuBarAgent", identifier: nil,
            name: "Focus", positionTableKey: "module:FocusModes")
        let airDrop = DiscoveredItem(bundleID: "com.apple.MenuBarAgent", identifier: nil,
            name: "AirDrop", isSupported: false, presentationID: "airdrop")
        let user = DiscoveredItem(bundleID: "com.apple.MenuBarAgent", identifier: nil,
            name: "User", isSupported: false, presentationID: "user")
        let vpn = DiscoveredItem(bundleID: "com.apple.systemuiserver", identifier: nil,
            name: "VPN", isSupported: false, positionTableKey: "status:com.apple.systemuiserver::com.apple.menuextra.vpn")
        let unknown = DiscoveredItem(bundleID: "com.apple.unknown", identifier: nil,
            name: "Unknown", isSupported: false, presentationID: "unknown")
        let saved = LayoutDocument(entries: [
            LayoutEntry(id: "system-position:module:FocusModes", bundleID: "com.apple.MenuBarAgent",
                        name: "Focus", group: .visible),
            LayoutEntry(id: "system-position:status:com.apple.systemuiserver::com.apple.menuextra.vpn",
                        bundleID: "com.apple.systemuiserver", name: "VPN", group: .visible)
        ])
        let snapshot = try ItemRegistry.reconcile([focus, airDrop, user, vpn, unknown], with: saved)
        XCTAssertEqual(snapshot.layout, saved)
        XCTAssertEqual(Set(snapshot.items.filter(\.isUnsupportedInSettings).map(\.entry.name)),
                       ["AirDrop", "User", "VPN", "Unknown"])
        XCTAssertTrue(snapshot.items.filter(\.isUnsupportedInSettings).allSatisfy { !$0.canReorder && !$0.canSetVisibility })
        XCTAssertEqual(snapshot.layout.entries.count, 2)
    }

    func testStandardUnsupportedItemsHaveStableRowsWithoutVisibleIcons() throws {
        let descriptions: [(String, String, String)] = [
            ("com.apple.MenuBarAgent", "module:AudioVideoModule", "Audio and Video Controls"),
            ("com.apple.MenuBarAgent", "module:AirDrop", "AirDrop"),
            ("com.apple.MenuBarAgent", "module:UserSwitcher", "User"),
            ("com.apple.MenuBarAgent", "module:FocusModes", "Focus"),
            ("com.apple.systemuiserver", "status:com.apple.systemuiserver::com.apple.menuextra.vpn", "VPN")
        ]
        let placeholders = descriptions.map { bundle, key, name in
            DiscoveredItem(bundleID: bundle, identifier: nil, name: name,
                isDirectlyAccessible: false, isSupported: false, positionTableKey: key)
        }
        let snapshot = try ItemRegistry.reconcile(placeholders, with: LayoutDocument())
        XCTAssertTrue(snapshot.layout.entries.isEmpty)
        XCTAssertEqual(snapshot.items.map(\.id), descriptions.map { "system-position:\($0.1)" })
        XCTAssertTrue(snapshot.items.allSatisfy {
            $0.isUnsupportedInSettings && !$0.canReorder && !$0.canSetVisibility
        })
    }

    func testReadOnlySystemServicesKeepOneRowWhenObserved() throws {
        for (service, name) in [("nowPlaying", "Now Playing"),
                                ("timer", "Timer"),
                                ("accessibility", "Accessibility")] {
            let placeholder = DiscoveredItem(bundleID: "com.apple.MenuBarAgent", identifier: nil,
                name: name, isSupported: false, systemServiceID: service)
            let observed = DiscoveredItem(bundleID: "com.apple.controlcenter", identifier: nil,
                name: name, isSupported: false, presentationID: "123:1", systemServiceID: service)
            let absent = try ItemRegistry.reconcile([placeholder], with: LayoutDocument())
            let present = try ItemRegistry.reconcile([observed], with: absent.layout)
            XCTAssertEqual(absent.items.map(\.id), ["system-service:\(service)"])
            XCTAssertEqual(present.items.map(\.id), ["system-service:\(service)"])
            XCTAssertTrue(absent.layout.entries.isEmpty)
            XCTAssertTrue(present.layout.entries.isEmpty)
            XCTAssertTrue(present.items[0].isUnsupportedInSettings)
            XCTAssertFalse(present.items[0].canReorder)
            XCTAssertFalse(present.items[0].canSetVisibility)
        }
    }

    func testSavedFocusRemainsListedWhenTemporarilyAbsent() throws {
        let hiddenFocus = LayoutEntry(id: "system-position:module:FocusModes",
            bundleID: "com.apple.MenuBarAgent", name: "Focus", group: .hidden)
        let snapshot = try ItemRegistry.reconcile([], with: LayoutDocument(entries: [hiddenFocus]))
        XCTAssertEqual(snapshot.layout.entries[0].group, .hidden)
        XCTAssertEqual(snapshot.items[0].availability, .absent)
        XCTAssertFalse(snapshot.items[0].isUnsupportedInSettings)
        XCTAssertFalse(snapshot.items[0].canReorder)
        XCTAssertTrue(snapshot.items[0].canSetVisibility)
    }

    func testObservedFocusMergesWithSavedRow() throws {
        let saved = LayoutDocument(entries: [LayoutEntry(
            id: "system-position:module:FocusModes", bundleID: "com.apple.MenuBarAgent", name: "Focus")])
        let observed = DiscoveredItem(bundleID: "com.apple.MenuBarAgent", identifier: nil,
            name: "Focus", presentationID: "123:1", positionTableKey: "module:FocusModes")
        let snapshot = try ItemRegistry.reconcile([observed], with: saved)
        XCTAssertEqual(snapshot.items.map(\.id), ["system-position:module:FocusModes"])
        XCTAssertFalse(snapshot.items[0].isUnsupportedInSettings)
        XCTAssertTrue(snapshot.items[0].canReorder)
        XCTAssertTrue(snapshot.items[0].canSetVisibility)
    }

    func testReadOnlyModulesStayListedAcrossExpandedAndCollapsedSnapshots() throws {
        let expanded = [
            DiscoveredItem(bundleID: "com.apple.MenuBarAgent", identifier: nil,
                name: "Audio and Video Controls", isSupported: false, presentationID: "123:1",
                positionTableKey: "module:AudioVideoModule"),
            DiscoveredItem(bundleID: "com.apple.MenuBarAgent", identifier: nil,
                name: "AirDrop", isSupported: false, presentationID: "123:2",
                positionTableKey: "module:AirDrop"),
            DiscoveredItem(bundleID: "com.apple.MenuBarAgent", identifier: nil,
                name: "User", isSupported: false, presentationID: "123:3",
                positionTableKey: "module:UserSwitcher")
        ]
        let collapsed = [
            DiscoveredItem(bundleID: "com.apple.MenuBarAgent", identifier: nil,
                name: "Audio and Video Controls", isDirectlyAccessible: false, isSupported: false,
                positionTableKey: "module:AudioVideoModule"),
            DiscoveredItem(bundleID: "com.apple.MenuBarAgent", identifier: nil,
                name: "AirDrop", isDirectlyAccessible: false, isSupported: false,
                positionTableKey: "module:AirDrop"),
            DiscoveredItem(bundleID: "com.apple.MenuBarAgent", identifier: nil,
                name: "User", isDirectlyAccessible: false, isSupported: false,
                positionTableKey: "module:UserSwitcher")
        ]
        let first = try ItemRegistry.reconcile(expanded, with: LayoutDocument())
        let second = try ItemRegistry.reconcile(collapsed, with: first.layout)
        XCTAssertTrue(first.layout.entries.isEmpty)
        XCTAssertTrue(second.layout.entries.isEmpty)
        XCTAssertEqual(first.items.map(\.id), second.items.map(\.id))
        XCTAssertEqual(second.items.map(\.entry.name), ["Audio and Video Controls", "AirDrop", "User"])
        XCTAssertTrue(second.items.allSatisfy { $0.isUnsupportedInSettings &&
            !$0.canReorder && !$0.canSetVisibility })
    }

    func testSiriHasIndependentVisibilityAndOrderWhenItSharesSystemUIServer() throws {
        let siri = DiscoveredItem(bundleID: "com.apple.systemuiserver", identifier: nil, name: "Siri",
                                  positionTableKey: ItemRegistry.siriPositionKey)
        let vpn = DiscoveredItem(bundleID: siri.bundleID, identifier: nil, name: "VPN",
                                 positionTableKey: "status:com.apple.systemuiserver::com.apple.menuextra.vpn")
        let snapshot = try ItemRegistry.reconcile([siri, vpn], with: LayoutDocument())
        let row = try XCTUnwrap(snapshot.items.first)
        XCTAssertEqual(row.id, ItemRegistry.siriPositionID)
        XCTAssertEqual(row.visibilityChoices, [.visible, .hidden, .alwaysHidden])
        XCTAssertTrue(row.canReorder)
        XCTAssertThrowsError(try LayoutEditor.setVisibility(.activity, for: row.id, in: snapshot.layout))
        let moved = try LayoutEditor.reorder(row.id, at: 1, in: snapshot.layout)
        let hidden = try LayoutEditor.setVisibility(.hidden, for: row.id, in: moved)
        XCTAssertEqual(hidden.entries.map(\.group), [.visible, .hidden])
        XCTAssertEqual(MenuPolicy.order(hidden), [ItemRegistry.vpnPositionID, row.id])
        let present = try ItemRegistry.reconcile([vpn, siri], with: hidden)
        XCTAssertEqual(present.items.filter { $0.id == row.id }.count, 1)
        XCTAssertFalse(try ItemRegistry.reconcile([siri, siri], with: hidden).items.last!.canSetVisibility)
        let wrongOwner = LayoutEntry(id: row.id, bundleID: "com.apple.campo", name: "Siri")
        XCTAssertNil(wrongOwner.policyKey)
    }

    func testUnsupportedSiriCanBeOmittedWithoutDroppingSystemInventory() throws {
        let siri = DiscoveredItem(bundleID: "com.apple.MenuBarAgent", identifier: "siri",
            name: "Siri", isSupported: false, presentationID: "siri", isOmittedFromSettings: true)
        let snapshot = try ItemRegistry.reconcile([siri], with: LayoutDocument())
        XCTAssertEqual(snapshot.items.count, 1)
        XCTAssertTrue(snapshot.items[0].isOmittedFromSettings)
        XCTAssertFalse(snapshot.items[0].canReorder)
        XCTAssertFalse(snapshot.items[0].canSetVisibility)
        let previous = LayoutDocument(entries: [LayoutEntry(
            id: "system-position:status:com.apple.Siri::Item-0",
            bundleID: "com.apple.Siri", name: "Siri")])
        XCTAssertTrue(try ItemRegistry.recoveringUnsupportedVisibility(in: previous).entries.isEmpty)
    }

}
