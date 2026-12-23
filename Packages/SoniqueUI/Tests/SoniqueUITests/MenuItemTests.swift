import AppKit
import Testing
@testable import SoniqueUI

/// Regression: menus auto-enable items whose target handles their action, so a disabled ClosureMenuItem
/// (for example an Audio Unit that can't run in the sandbox) used to stay clickable.
@MainActor
struct MenuItemTests {
    @Test func disabledClosureItemValidatesFalseAndDoesNotFire() {
        var fired = false
        let item = ClosureMenuItem("Unsafe", enabled: false) { fired = true }
        #expect(item.validateMenuItem(item) == false)
        _ = (item.target as AnyObject?)?.perform(item.action)
        #expect(fired == false)
    }

    @Test func enabledClosureItemValidatesTrueAndFires() {
        var fired = false
        let item = ClosureMenuItem("Safe") { fired = true }
        #expect(item.validateMenuItem(item))
        _ = (item.target as AnyObject?)?.perform(item.action)
        #expect(fired)
    }
}
